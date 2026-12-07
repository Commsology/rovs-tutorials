# Look up KubeVirt YAML and commands for ROVS VMs
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-10 -->
<!-- style: v1 -->

Annotated YAML skeletons and commands for the KubeVirt and CDI custom resources you will use most often on OpenShift Virtualization Service (ROVS).

Every field, value and command on this page was checked in a scratch namespace.
<!-- ev: scratch-namespace -->

The `DataSource` and `DataImportCron` skeletons were admitted by `oc apply --dry-run=server` but not left running, because their registry URL is a placeholder. Enum values (`runStrategy`, `evictionStrategy`, `sourceRef.kind`) were read off `oc explain` on this cluster.

For the command-line equivalents of these objects, `oc`, `virtctl`, `ibmcloud ks` and `ibmcloud is`, see [90 -- CLI Cheatsheet](90-cli-cheatsheet.md). This page is the YAML companion to it.

![Diagram: A DataImportCron keeps a DataSource fresh. A DataVolume refers to the DataSource through sourceRef, and a VirtualMachine uses the DataVolume through dataVolumeTemplates. KubeVirt creates a VirtualMachineInstance when the VM starts. Snapshot, restore and migration objects refer to the VM or its instance.](images/92/kubevirt-object-map.drawio.svg)

[Download the diagram](images/92/kubevirt-object-map.drawio.svg) to edit it in draw.io.

The diagram shows how the objects on this page refer to each other. An arrow points from the object that holds the reference to the object it names.

## Terms used in this tutorial

- **VMI** (`VirtualMachineInstance`): the live, largely read-only running state of a VM. KubeVirt creates it when the VM starts.
- **DataVolume**: a CDI resource that manages disk lifecycle: import, clone, upload, provision.
- **DataSource**: a stable pointer to whichever PVC currently holds a golden image.
- **DataImportCron**: keeps a `DataSource` pointer fresh on a schedule.
- **SSP operator**: reconciles `openshift-virtualization-os-images`. It is add-on managed on ROVS.
- **CUDN** (ClusterUserDefinedNetwork): renders a NAD of the same name into each matched namespace.
- **NAD** (NetworkAttachmentDefinition): the object a CUDN renders into each matched namespace.
- **RWX**: the `ReadWriteMany` access mode, which live migration requires.

## Two things to get right before you copy anything

!!! danger "Two things to get right before you copy anything from here"
    **Storage class.** VM disks belong on **`ocs-storagecluster-ceph-rbd-virtualization`**. Name it explicitly in every manifest. The generic `ocs-storagecluster-ceph-rbd` is the *cluster* default and will accept your PVC without complaint. It grants `ReadWriteMany` and `Block` just as the virtualization class does, so no access-mode check will catch the mistake. The difference is `mapOptions: krbd:rxbounce`, which only the virtualization class sets, and it is the only class IBM has validated for VM workloads. Audit by class **name**, not by access mode. See [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md).

    **`runStrategy`, not `running`.** `spec.running` is deprecated and mutually exclusive with `runStrategy`. Use `runStrategy` in anything new.

    ```bash
    oc get sc ocs-storagecluster-ceph-rbd-virtualization -o jsonpath='{.parameters.mapOptions}'
    # krbd:rxbounce
    ```

The VMware column in the next table is an approximate mapping for orientation, not an IBM statement.

| KubeVirt / CDI resource | API group | VMware equivalent |
|---|---|---|
| `VirtualMachine` | `kubevirt.io/v1` | `vim.VirtualMachine` — the persistent VM object |
| `VirtualMachineInstance` | `kubevirt.io/v1` | The running VM's live state |
| `DataVolume` | `cdi.kubevirt.io/v1beta1` | `vim.VirtualDisk` plus its datastore file |
| `DataSource` | `cdi.kubevirt.io/v1beta1` | Content Library item |
| `DataImportCron` | `cdi.kubevirt.io/v1beta1` | Scheduled Content Library subscription sync |
| `VirtualMachineSnapshot` | `snapshot.kubevirt.io/v1beta1` | VM snapshot |
| `VirtualMachineRestore` | `snapshot.kubevirt.io/v1beta1` | Revert to snapshot |
| `VirtualMachineInstanceMigration` | `kubevirt.io/v1` | vMotion task |
| `VirtualMachineClusterPreference` | `instancetype.kubevirt.io/v1beta1` | Guest OS type / VM compatibility settings |
| `VirtualMachineClusterInstancetype` | `instancetype.kubevirt.io/v1beta1` | VM sizing policy |

Table: KubeVirt and CDI resources with their API groups and approximate VMware equivalents

Confirm the group and version served on your own cluster before writing a manifest. These have moved between releases:

```bash
oc api-resources | grep -E 'kubevirt.io|cdi.kubevirt.io'
```

## VirtualMachine

The desired-state declaration for a VM. KubeVirt reconciles a running `VirtualMachineInstance` to match it.

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: app-vm-01
  namespace: project-1
  labels:
    app: billing
    team: platform
spec:
  # runStrategy controls when the VM should be running.
  # Allowed values, read from `oc explain vm.spec.runStrategy` on 4.21:
  #   Always          = VMI should always be running
  #   Halted          = VMI should never be running
  #   Manual          = start/stop explicitly via virtctl or the API
  #   RerunOnFailure  = runs initially and is restarted if a failure occurs,
  #                     but NOT restarted after successful completion
  #   Once            = runs once, never restarted, whatever the outcome
  # Mutually exclusive with the deprecated `running` field.
  runStrategy: Always

  dataVolumeTemplates:
    - metadata:
        name: app-vm-01-rootdisk
      spec:
        storage:
          # Name it. Do not rely on a default.
          storageClassName: ocs-storagecluster-ceph-rbd-virtualization
          accessModes: [ReadWriteMany]   # RWX is required for live migration
          volumeMode: Block              # Block, capital B, in YAML
          resources:
            requests:
              storage: 30Gi
        # Preferred source on ROVS: clone from a DataSource the cluster already
        # ships. Captured from
        # `oc get datasource -n openshift-virtualization-os-images`:
        #   centos-stream9  centos-stream10  fedora
        #   rhel7  rhel8  rhel9  rhel10
        #   win10  win11  win2k16  win2k19  win2k22  win2k25
        # Listed is not the same as usable. Measured on this cluster, seven of
        # the thirteen report Ready=False with `message: PVC not found`:
        #   win10 win11 win2k16 win2k19 win2k22 win2k25   and   rhel7
        # The six Windows ones are placeholders because Red Hat cannot
        # redistribute Windows media. rhel7 is not a licensing matter: there is
        # no rhel7 DataImportCron here, so nothing ever populates its PVC (the
        # six crons cover centos-stream9/10, fedora and rhel8/9/10).
        # So do not filter on "not Windows". Check the condition before you build:
        #   oc get datasource <name> -n openshift-virtualization-os-images \
        #     -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}'
        sourceRef:
          kind: DataSource
          name: rhel9
          namespace: openshift-virtualization-os-images
        # Alternatives -- see the DataVolume section below:
        # source:
        #   registry: {...}   # pull an OCI container disk
        #   http: {...}       # fetch a qcow2 or raw image over HTTP
        #   pvc: {...}        # clone an existing PVC
        #   blank: {}         # empty data disk

  template:
    metadata:
      labels:
        # Optional but worth setting: KubeVirt propagates kubevirt.io/domain
        # to the VMI and the virt-launcher pod, which makes
        # `oc logs -l kubevirt.io/domain=app-vm-01` work. Without it the pod
        # carries only the automatic labels (see the note below).
        kubevirt.io/domain: app-vm-01
        app: billing
    spec:
      # evictionStrategy controls what happens on a node drain.
      # Allowed values on 4.21:
      #   LiveMigrate            = migrate instead of shutting down (needs RWX)
      #   LiveMigrateIfPossible  = migrate if migratable, otherwise behave as None
      #   None                   = shut down and restart per runStrategy
      # Unset is NOT the same as None on ROVS: the HyperConverged CR sets
      # LiveMigrate cluster-wide and an unset VM inherits it (measured).
      #   External               = block eviction and signal an external controller
      evictionStrategy: LiveMigrate

      domain:
        cpu:
          cores: 2
          sockets: 1
          threads: 1
          # dedicatedCpuPlacement: true   # pin to physical CPUs; blocks live migration
        memory:
          guest: 4Gi
          # hugepages:
          #   pageSize: 2Mi               # latency-sensitive workloads

        # Hyper-V enlightenments -- include for Windows guests.
        # features:
        #   hyperv:
        #     relaxed: {}
        #     vapic: {}
        #     spinlocks:
        #       spinlocks: 8191

        # Do NOT pin `machine: type:`. Not because it blocks live migration --
        # every worker accepts the same q35*/pc-q35* globs, so it does not --
        # but because a pinned value freezes the guest-visible chipset instead
        # of following the cluster default forward across upgrades. The webhook
        # writes the default in either way. See docs/38.

        devices:
          disks:
            - name: rootdisk
              disk:
                bus: virtio              # virtio is fastest; Windows needs VirtIO drivers first
              # bootOrder: 1
            - name: cloudinit
              disk:
                bus: virtio
          interfaces:
            - name: default
              masquerade: {}             # NAT via the primary pod network
            - name: vlan250
              bridge: {}                 # direct L2 onto a CUDN secondary network
          rng: {}                        # virtual RNG -- recommended for all guests
          # autoattachPodInterface: false  # drop the pod network entirely

      networks:
        - name: default
          pod: {}
        - name: vlan250
          multus:
            # ALWAYS use <namespace>/<name>. A CUDN renders a
            # NetworkAttachmentDefinition of the same name into every namespace
            # its namespaceSelector matches; the bare name is ambiguous.
            networkName: project-1/vlan250

      volumes:
        - name: rootdisk
          dataVolume:
            name: app-vm-01-rootdisk
        - name: cloudinit
          cloudInitConfigDrive:          # configDrive; use noCloud for simple cases
            userData: |
              #cloud-config
              hostname: app-vm-01

      # Zone affinity. ROVS live migration is same-zone only -- a VM cannot
      # migrate across zones. Pin deliberately, or leave it to the scheduler.
      # affinity:
      #   nodeAffinity:
      #     requiredDuringSchedulingIgnoredDuringExecution:
      #       nodeSelectorTerms:
      #         - matchExpressions:
      #             - key: topology.kubernetes.io/zone
      #               operator: In
      #               values: [eu-de-3]
```

### Instance types and preferences instead of hand-written CPU and memory

Rather than spelling out `domain.cpu` and `domain.memory`, a VM can reference a `VirtualMachineClusterInstancetype` for sizing and a `VirtualMachineClusterPreference` for guest-OS-specific settings. This is the closest KubeVirt equivalent to a vSphere guest OS type plus a sizing policy (an approximate mapping for orientation, not an IBM statement). See [34 -- Create VM templates and instance types on ROVS](34-vm-templates-and-instancetypes.md).

```yaml
spec:
  instancetype:
    kind: VirtualMachineClusterInstancetype
    name: u1.medium
  preference:
    kind: VirtualMachineClusterPreference
    name: rhel.9
```

## VirtualMachineInstance (VMI)

The live, largely read-only running state of a VM. KubeVirt creates it when the VM starts. Do not create VMIs directly.

```bash
# Watch VMI status
oc get vmi app-vm-01 -n project-1 -w

# Phase
oc get vmi app-vm-01 -n project-1 -o jsonpath='{.status.phase}'
# Pending -> Scheduling -> Scheduled -> Running -> Succeeded/Failed

# All interface addresses (pod network plus CUDN attachments)
oc get vmi app-vm-01 -n project-1 \
  -o jsonpath='{range .status.interfaces[*]}{.name}: {.ipAddress}{"\n"}{end}'

# Which node it is running on
oc get vmi app-vm-01 -n project-1 -o jsonpath='{.status.nodeName}'

# Every condition and its status, in one line each
oc get vmi app-vm-01 -n project-1 \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}{"\n"}{end}'
```

### VMI status conditions

These are the condition types seen across running VMIs.

| Condition | Meaning |
|---|---|
| `Ready` | The VMI is running and its virt-launcher pod is ready. It does **not** require the guest agent. |
| `LiveMigratable` | The VMI is eligible for live migration — RWX storage, no host devices, no pinned CPUs. |
| `StorageLiveMigratable` | The VMI's volumes specifically permit live migration. Separate from `LiveMigratable`. |
| `DataVolumesReady` | Every `DataVolume` the VMI depends on has been provisioned (`reason: AllDVsReady`). |
| `AgentConnected` | The QEMU guest agent is running inside the guest and reachable. This is the guest-health signal, not `Ready`. |
| `Paused` | Present **only while the VMI is paused**. `virtctl pause vm <name>` adds it with `status: True`; `virtctl unpause` removes it. Do not test for `Paused=False` — test for the condition's absence. |

Table: VMI status condition types and what each means

Captured from a scratch VM on a shared ROVS test cluster while paused:

```
$ oc get vmi scratch-w3a-vm1 \
    -o jsonpath='{range .status.conditions[*]}{.type}={.status} {end}'
Ready=False DataVolumesReady=True LiveMigratable=True StorageLiveMigratable=True \
AgentConnected=True Paused=True
```

Note that a paused VMI reports `Ready=False`. A health check that alerts on `Ready=False` will fire on every deliberately paused VM.

### There is no IsMigratable condition

Older material lists one. It does not exist. The migration-eligibility conditions are `LiveMigratable` and `StorageLiveMigratable`.

## DataVolume

A CDI resource that manages disk lifecycle: import, clone, upload, provision.

```yaml
apiVersion: cdi.kubevirt.io/v1beta1
kind: DataVolume
metadata:
  name: app-vm-01-datadisk
  namespace: project-1
spec:
  storage:
    storageClassName: ocs-storagecluster-ceph-rbd-virtualization
    accessModes: [ReadWriteMany]
    volumeMode: Block
    resources:
      requests:
        storage: 100Gi

  source:
    # Option 1: blank data disk
    blank: {}

    # Option 2: clone from an existing PVC (same or another namespace)
    # pvc:
    #   namespace: project-1
    #   name: golden-rhel9-v20260901

    # Option 3: import from an OCI container registry
    # registry:
    #   url: "docker://registry.example.com/rhel9-golden:v20260901"
    #   pullMethod: pod       # "pod" is the default; "node" uses the node's image cache
    #   secretRef: registry-pull-secret

    # Option 4: import a qcow2 or raw image over HTTP
    # http:
    #   url: "https://cloud.centos.org/centos/9-stream/x86_64/images/CentOS-Stream-GenericCloud-9-latest.x86_64.qcow2"
```

Or reference a DataSource instead of a raw source, the preferred form for anything golden-image based:

```yaml
spec:
  sourceRef:
    kind: DataSource            # currently the only supported kind
    name: rhel9
    namespace: openshift-virtualization-os-images   # defaults to this DataVolume's namespace
```

```bash
# Watch import progress
oc get dv app-vm-01-datadisk -n project-1 -w

# Phase: ImportScheduled -> ImportInProgress -> Succeeded
oc get dv app-vm-01-datadisk -n project-1 -o jsonpath='{.status.phase}'

# Percentage complete during an import
oc get dv app-vm-01-datadisk -n project-1 -o jsonpath='{.status.progress}'
```

### Omitting storageClassName in a DataVolume

Omitting `storageClassName` in a `DataVolume` is *not* the hazard people assume. A `DataVolume` that omits it resolves to the **virt** default, which is the class annotated `storageclass.kubevirt.io/is-default-virt-class`. On ROVS that class is `ocs-storagecluster-ceph-rbd-virtualization`. So an omission in a `dataVolumeTemplates` block actually lands correctly. A plain `PersistentVolumeClaim` that omits it lands on the *cluster* default, `ocs-storagecluster-ceph-rbd`, which is the wrong class for a VM disk.

Name the class anyway. The annotation can change, and a named class tells the next reader which class the disk uses.

```bash
oc get sc -o custom-columns=\
NAME:.metadata.name,\
CLUSTER_DEFAULT:.metadata.annotations.'storageclass\.kubernetes\.io/is-default-class',\
VIRT_DEFAULT:.metadata.annotations.'storageclass\.kubevirt\.io/is-default-virt-class'
```

## DataSource and DataImportCron

A `DataSource` is a stable pointer to whichever PVC currently holds a golden image. A `DataImportCron` keeps that pointer fresh on a schedule. Together they are roughly equivalent to a vSphere Content Library subscription (an approximate mapping for orientation, not an IBM statement). See [39 -- Build a golden image on ROVS and publish it as a DataSource](39-golden-images-and-datasources.md).

### Create your own images in your own namespace

`openshift-virtualization-os-images` is reconciled by the SSP operator, which is add-on managed on ROVS. Objects you create there can be reverted or garbage-collected. **Read** the Red Hat DataSources from it; **write** your own into a namespace you control, and point `sourceRef.namespace` at that namespace.

```yaml
# DataSource -- a named pointer to a golden-image PVC
apiVersion: cdi.kubevirt.io/v1beta1
kind: DataSource
metadata:
  name: rhel9-hardened
  namespace: platform-images        # your namespace, not the OS-images namespace
spec:
  source:
    pvc:
      namespace: platform-images
      name: rhel9-hardened-v20260901
```

```yaml
# DataImportCron -- refresh the DataSource on a schedule
apiVersion: cdi.kubevirt.io/v1beta1
kind: DataImportCron
metadata:
  name: rhel9-hardened-cron
  namespace: platform-images
spec:
  schedule: "0 2 * * 1"              # 02:00 every Monday
  managedDataSource: rhel9-hardened  # the DataSource this cron owns and updates
  importsToKeep: 3                   # retain the last three PVC versions
  garbageCollect: Outdated           # delete versions beyond importsToKeep
  template:
    spec:
      source:
        registry:
          url: "docker://registry.example.com/rhel9-hardened:latest"
          pullMethod: pod
          secretRef: registry-pull-secret
      storage:
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
        accessModes: [ReadWriteMany]
        volumeMode: Block
        resources:
          requests:
            storage: 30Gi
```

```bash
# What the cluster ships out of the box
oc get datasource -n openshift-virtualization-os-images

# Your own
oc get datasource,dataimportcron -n platform-images

# Did the cron's last import succeed?
oc get dataimportcron rhel9-hardened-cron -n platform-images \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.message}{"\n"}{end}'
```

### The Red Hat guest image path, confirmed from the cluster

`registry.redhat.io/rhel9/rhel-guest-image` is correct, and a `latest` tag exists. This was confirmed without Red Hat credentials, by reading what the cluster itself already resolves. ROVS ships the RHEL `DataImportCron`s pointing at an ImageStream rather than a registry URL:
<!-- ev: guest-image-path -->

```
$ oc get dataimportcron rhel9-image-cron -n openshift-virtualization-os-images \
    -o jsonpath='{.spec.template.spec.source}'
{"registry":{"imageStream":"rhel9-guest","pullMethod":"node"}}

$ oc get imagestream rhel9-guest -n openshift-virtualization-os-images \
    -o jsonpath='{range .status.tags[*]}{.tag}{" "}{.items[0].dockerImageReference}{"\n"}{end}'
latest registry.redhat.io/rhel9/rhel-guest-image@sha256:7005186c...
```

Prefer `sourceRef` to the cluster's own `DataSource`s over any registry URL on ROVS. The images are already imported, the pull secret is already in place, and the digest in that output shows the cluster pins the tag to a digest for you.

## VirtualMachineSnapshot and VirtualMachineRestore

```yaml
# Take a snapshot
apiVersion: snapshot.kubevirt.io/v1beta1
kind: VirtualMachineSnapshot
metadata:
  name: app-vm-01-snap-20260901
  namespace: project-1
spec:
  source:
    apiGroup: kubevirt.io
    kind: VirtualMachine
    name: app-vm-01
```

```yaml
# Restore from a snapshot. The target VM must be stopped.
apiVersion: snapshot.kubevirt.io/v1beta1
kind: VirtualMachineRestore
metadata:
  name: app-vm-01-restore
  namespace: project-1
spec:
  target:
    apiGroup: kubevirt.io
    kind: VirtualMachine
    name: app-vm-01
  virtualMachineSnapshotName: app-vm-01-snap-20260901
```

```bash
oc apply -f app-vm-01-snap.yaml

oc wait vmsnapshot app-vm-01-snap-20260901 -n project-1 \
  --for=condition=Ready --timeout=300s

oc get vmsnapshot,vmsnapshotcontent,vmrestore -n project-1
```

Both objects were exercised end to end on a scratch VM on a shared ROVS test cluster. The snapshot completed in about a second on `ocs-storagecluster-ceph-rbd-virtualization`:

```
NAME                      SOURCEKIND       SOURCENAME        PHASE       READYTOUSE   CREATIONTIME
scratch-w3a-vm1-snap-01   VirtualMachine   scratch-w3a-vm1   Succeeded   true         0s
```

After stopping the VM, the restore reported `COMPLETE=true` within 25 seconds:

```
NAME                      TARGETKIND       TARGETNAME        COMPLETE   RESTORETIME
scratch-w3a-vm1-restore   VirtualMachine   scratch-w3a-vm1   true       25s
```

### A restore renames the VM's disk

Before the restore, the VM's PVC and DataVolume were `scratch-w3a-vm1-rootdisk`. Afterwards they were `restore-3ee4aa2f-…-rootdisk`, and the VM's `dataVolumeTemplates` had been rewritten to point at the new name.
<!-- ev: restore-renames-disk -->

Anything that addresses a VM's disk by a name it derived itself breaks after the first restore. Examples are a backup script, a monitoring rule, or an `oc get dv <vm>-rootdisk`. Read the name from `.spec.template.spec.volumes[].dataVolume.name`.

### There is no virtctl snapshot command

`virtctl` 1.9.0, the client that ships with OpenShift Virtualization 4.21, has **no `snapshot` subcommand**; `virtctl --help` does not list one. Snapshots and restores are created as YAML with `oc apply`, or from the web console. If you have a script calling `virtctl snapshot create`, it is failing.

## VirtualMachineInstanceMigration

Trigger a live migration of a running VMI onto another node.

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachineInstanceMigration
metadata:
  name: app-vm-01-migration
  namespace: project-1
spec:
  vmiName: app-vm-01
```

```bash
oc apply -f migration.yaml

oc get vmim app-vm-01-migration -n project-1 -w
# Phases: Pending -> Scheduling -> PreparingTarget -> TargetReady
#         -> Running -> Succeeded

# The shorthand -- creates the same object for you
virtctl migrate app-vm-01 -n project-1
virtctl migrate-cancel app-vm-01 -n project-1
```

### Object name created by virtctl migrate

Write the YAML yourself and the object is called whatever `metadata.name` says, which is why the `oc get vmim app-vm-01-migration` works.

In one run, `virtctl migrate` generated its own name instead of one derived from the VM:
<!-- ev: migrate-generated-name -->

```
$ virtctl migrate scratch-w3a-vm1 -n scratch-w3a-cli
$ oc get vmim -n scratch-w3a-cli
NAME                        PHASE       VMI
kubevirt-migrate-vm-b24c2   Succeeded   scratch-w3a-vm1
```

`oc describe vmim scratch-w3a-vm1` returned `NotFound`. Take the name from the `NAME` column, or match on `.spec.vmiName`. The whole migration, a live RWX-backed VM moving between two workers, completed in well under a minute.

### Live migration on ROVS is same-zone only

A VM cannot live-migrate to a worker in a different zone, and a VNI attachment cannot float between zones either. Size each zone's worker pool so a drain has somewhere to go inside that zone. See [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md).

Migration also requires `ReadWriteMany` storage. Check before you drain:

```bash
oc get vmi -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}: {range .status.conditions[?(@.type=="LiveMigratable")]}{.status} {.reason}{end}{"\n"}{end}'
```

## Common Commands Reference

Every command here was run against `virtctl` 1.9.0 and a 4.21.27 cluster. Where a form changed in 4.21, the old one is noted.

```bash
# ── VM lifecycle (bare VM name) ─────────────────────────────────
virtctl start    app-vm-01 -n project-1
virtctl stop     app-vm-01 -n project-1
virtctl stop     app-vm-01 -n project-1 --force --grace-period=0   # immediate power off; both flags required
virtctl restart  app-vm-01 -n project-1
virtctl pause    vm app-vm-01 -n project-1     # note the `vm` argument
virtctl unpause  vm app-vm-01 -n project-1

# ── Console (targets the VMI, bare name) ────────────────────────
virtctl console  app-vm-01 -n project-1
virtctl vnc      app-vm-01 -n project-1

# ── SSH and port-forward (REQUIRE a vm/ or vmi/ type prefix) ─────
virtctl -n project-1 ssh cloud-user@vm/app-vm-01
virtctl -n project-1 ssh cloud-user@vm/app-vm-01 -i ~/.ssh/id_rsa
virtctl -n project-1 ssh -l cloud-user vm/app-vm-01
virtctl port-forward vm/app-vm-01 2222:22 -n project-1

# ── Disk operations ─────────────────────────────────────────────
virtctl image-upload dv golden-rhel9 \
  --size=30Gi \
  --image-path=./rhel9.qcow2 \
  --storage-class=ocs-storagecluster-ceph-rbd-virtualization \
  --access-mode=ReadWriteMany \
  --volume-mode=block \
  -n platform-images

# ── Migration ───────────────────────────────────────────────────
virtctl migrate        app-vm-01 -n project-1
virtctl migrate-cancel app-vm-01 -n project-1

# ── Guest introspection (needs the QEMU guest agent) ────────────
virtctl guestosinfo app-vm-01 -n project-1
virtctl fslist      app-vm-01 -n project-1
virtctl userlist    app-vm-01 -n project-1

# ── Diagnostics ─────────────────────────────────────────────────
oc get vm,vmi,dv,vmsnapshot,vmim -n project-1
oc describe vmi app-vm-01 -n project-1
oc logs -l vm.kubevirt.io/name=app-vm-01 -n project-1 -c compute --tail=100
oc logs -n openshift-cnv -l kubevirt.io=virt-handler --tail=50
```

### Which virt-launcher label to select on

KubeVirt sets only three labels on every launcher pod: **`vm.kubevirt.io/name`**, `vmi.kubevirt.io/id` and `kubevirt.io=virt-launcher`. A count across all 34 launcher pods on a live cluster matched the selectors as follows:

| Selector | Matched |
|---|---|
| `vm.kubevirt.io/name` | **34 of 34** |
| `kubevirt.io/domain` | 25 of 34 |
| `kubevirt.io/vm` | **0** — this label does not exist |

Table: Launcher pods matched by each label selector

All counts on this page come from one day. The counts of 34, 39 and 33 come from different checks, and the denominator moved during a test run as scratch VMs were created and destroyed. The numbers in this section say 39, and a later count, with the scratch VMs gone, said 33. Compare the ratios, not the totals. At 33 launcher pods, `vm.kubevirt.io/name` matched 33 of 33, `kubevirt.io/domain` 24 of 33, `app` 4 of 33 and `kubevirt.io/vm` 0 of 33, and 27 of 33 had a single container.
<!-- ev: launcher-labels -->

`kubevirt.io/domain` is present **only if you put it on the VM's template metadata**, as the `VirtualMachine` skeleton does. A VM created without it has none, so `oc logs -l kubevirt.io/domain=…` silently returns nothing for that VM.

### app=<vm-name> is not a KubeVirt label

KubeVirt does not set `app=<vm-name>`. Only **10 of 39** launcher pods carried any `app` label at all (4 of 33 at the later count). Where present, it was copied up from the VM template's own labels: a scratch VM whose template said `app: cheatsheet-test` produced a launcher pod labelled `app: cheatsheet-test`, not `app: <vm-name>`. Templates that happen to set `app: <vm-name>` are why the pattern looks universal. Never select on it.

The `compute` container is the QEMU process. 33 of 39 launcher pods had `compute` alone (27 of 33 at the later count), so `oc logs` without `-c` works for most. The other 6 were Windows VMs carrying a second container for the virtio driver disk (`volumewindows-drivers-disk`), where `-c compute` is required.

### virtctl ssh requires a vm/ or vmi/ prefix on 4.21

The bare `user@vmname` form is a **hard error**: `target must contain type and name separated by '/'`. Adding `--username`/`-l` does not help; the prefix is still required. `virtctl port-forward` takes the same `type/name[/namespace]` target syntax. `start`, `stop`, `restart`, `console`, `vnc` and `migrate` still take a bare name.

See [90 -- CLI Cheatsheet](90-cli-cheatsheet.md#console-and-remote-access) for the full note and the Red Hat citation.

### --volume-mode is lowercase on the command line and capitalised in YAML

`virtctl image-upload --volume-mode` accepts **`block`** or **`filesystem`**, per its own help text: *"Specify the VolumeMode (block/filesystem) used to create the PVC."* The YAML enum is **`Block`** or **`Filesystem`**. Passing `Block` to the flag, or `block` to the manifest, fails.

### app=virt-handler returns nothing

KubeVirt labels its node agent `kubevirt.io=virt-handler`, not `app=virt-handler`. This was verified on the live cluster: the `app=` form matches no pods in `openshift-cnv`. The same applies to OVN: the label is `app=ovnkube-node`, and `app=ovnkube-master` has been retired (see [91 -- Debug OVN-Kubernetes and OVS networking on ROVS](91-ovn-debug-cheatsheet.md)).

## ROVS Constraints That Change These Manifests

| Constraint | Effect on your YAML |
|---|---|
| VM disks must use `ocs-storagecluster-ceph-rbd-virtualization` | Name `storageClassName` explicitly in every `dataVolumeTemplates`, `DataVolume` and `DataImportCron`. The reason is `krbd:rxbounce` and IBM support, **not** migration. A VM on the generic class migrates fine ([41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md)). |
| Live migration is same-zone only | Zone affinity is a real constraint, not an optimisation. A VM can only move to another worker in its zone, so a zone needs at least two workers. |
| Live migration needs RWX | `accessModes: [ReadWriteMany]` with `volumeMode: Block`, plus an effective `evictionStrategy: LiveMigrate`. On ROVS the `HyperConverged` CR already sets `LiveMigrate` cluster-wide and an unset VM inherits it ([41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md#eviction-strategy)). Write it on the VM anyway. |
| A CUDN renders a NAD of the same name into each matched namespace | Write `networkName: <namespace>/<cudn-name>`, never the bare name. |
| Worker nodes are IBM's, not yours | Anything that attaches a VPC network to a worker goes through `ibmcloud ks vni attach baremetal`, not `ibmcloud is bare-metal-server-*`. See [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md). |
| `openshift-virtualization-os-images` is add-on reconciled | Read DataSources from it; write your own into your own namespace. |
| Machine type should not be pinned | Omit `domain.machine.type`; the webhook writes the cluster default in regardless. A VM submitted with no `machine` block came back as `{"type":"pc-q35-rhel9.6.0"}` on both the VM and the VMI. Pinning does **not** block migration, because every worker accepts `q35*`/`pc-q35*`; it freezes the guest chipset across cluster upgrades. |
| Three operators are add-on managed | OpenShift Virtualization, NMState and Node Maintenance. Everything else, such as MTV and OADP, you install and own. |

Table: ROVS constraints and their effect on KubeVirt manifests

## Where these come from

The resources listed here are sourced in [30 -- Create your first VM on ROVS with the console and oc](30-your-first-vm.md#where-these-come-from).

## Next steps

- **[90 -- CLI Cheatsheet](90-cli-cheatsheet.md)** -- The command-line companion to this page: `oc`, `virtctl`, `ibmcloud ks` and `ibmcloud is`.
- **[91 -- Debug OVN-Kubernetes and OVS networking on ROVS](91-ovn-debug-cheatsheet.md)** -- Tracing a VM's connectivity down to the OVS flow level.
- **[34 -- Create VM templates and instance types on ROVS](34-vm-templates-and-instancetypes.md)** -- Replacing hand-written CPU and memory blocks with instance types and preferences.
- **[39 -- Build a golden image on ROVS and publish it as a DataSource](39-golden-images-and-datasources.md)** -- The full DataImportCron pipeline these skeletons sit inside.
- **[43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md)** -- What `VirtualMachineSnapshot` does and does not protect you from.
