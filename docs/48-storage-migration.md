# Migrate running VM disks between storage classes on ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-10-22 -->
<!-- style: v1 danger=4 reason="the console default deletes the source volume, deleteSource removes the only rollback, a ReadWriteOnce plan leaves a VM that cannot be evacuated, and the VM disk reference is switched before the new disk exists" -->

Move a running VM's disks to another storage class on ROVS with the built-in storage migration API, then check that the disks moved and the source is kept.

<!-- ev: opening-run -->

Roughly equivalent to Storage vMotion (an approximate mapping for orientation, not an IBM statement).

![Diagram: a running VM moves from a source PVC to a target PVC on another storage class, through three migration phases, with the source kept or deleted.](images/48/storage-migration-flow.drawio.svg)

[Download the diagram](images/48/storage-migration-flow.drawio.svg) to edit it in draw.io.

The diagram shows one running VM. Its disk is on the source PVC `wrongclass-a`, StorageClass `ocs-storagecluster-ceph-rbd`. Within seconds of the migration starting, the VM's disk reference points at the target PVC `wrongclass-a-mig-2ds8`, StorageClass `ocs-storagecluster-ceph-rbd-virtualization`, and live storage migration moves the data. The migration goes through three phases: `WaitForLiveMigrationToComplete`, `CleanupMigrationResources` and `Completed`. Afterwards, `retentionPolicy: keepSource` keeps the source PVC, which is the CLI default. `deleteSource`, shown dashed, deletes it and removes the only rollback. The console deletes the source by default.

## Terms used in this tutorial

- **Storage migration**: moving a running VM's disks from one storage class to another. It is native to OpenShift Virtualization from 4.21.
- **StorageClass**: the class a PVC or DataVolume is created on, such as `ocs-storagecluster-ceph-rbd-virtualization`.
- **PVC** (PersistentVolumeClaim): the claim that holds a VM disk.
- **DataVolume**: an object that CDI turns into a PVC. CDI clones a source PVC into a new one on the class you name.
- **VMI** (VirtualMachineInstance): the running copy of a VM.
- **CRD** (CustomResourceDefinition): the definition of an API object type, such as `VirtualMachineStorageMigrationPlan`.
- **ODF** (OpenShift Data Foundation): the storage on local NVMe, replicated three ways, that serves the `ocs-storagecluster` classes from a Ceph pool.
- **File Storage for VPC**: network-attached file storage. Its volumes are `Filesystem` mode, not `Block`.
- **RWX** and **RWO**: the `ReadWriteMany` and `ReadWriteOnce` access modes.
- **MTC** (Migration Toolkit for Containers): the tool that earlier OpenShift versions used for storage migration, driven through `MigPlan` and `MigMigration`. IBM's storage migration page still carries its installation steps.
- **MTV** (Migration Toolkit for Virtualization): the tool that brings VMs in from vSphere, from an OVA or from another hypervisor. It maps source datastores to destination storage classes at import time.
- **MigrationPolicy**: a cluster-scoped, customer-owned object that sets live-migration limits for the VMs it selects by namespace or VMI labels.
- **HyperConverged CR**: the OpenShift Virtualization configuration object that the add-on owns.
- **Cluster default** and **virt default**: the two default storage classes described in [Name the storage class explicitly](#name-the-storage-class-explicitly).

## Use the built-in storage migration, not MTC

IBM's page [Migrating virtual machine storage in Red Hat OpenShift Virtualization on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-storage-migration-vms) now says: *"In Red Hat OpenShift Virtualization 4.21 and later, storage migration is fully native."* and *"MTC is no longer required for storage migrations."* (read 29 October 2026). On 10 September 2026 the same page told you to install the **Migration Toolkit for Containers (MTC)** and drive the migration through `MigPlan` / `MigMigration`, and its current text still contains those installation and console steps among the native ones. **Do not follow them on a ROVS cluster.** There are three independent reasons, strongest first:

- **MTC is end-of-life for this purpose.** Red Hat's OpenShift Virtualization 4.21 release notes, `CNV-50822`: *"MTC is end-of-life and no longer needed in OpenShift Virtualization version 4.21 to support live storage migration."* The 4.21 and 4.22 MTC documentation books both return 404, and MTC's own documentation caps its migration targets at OpenShift 4.20. There is no version of this tool that targets the platform ROVS runs on.
- **MTC blocks the cluster version ROVS requires.** Red Hat: *"With this update, MTC prevents ... clusters from upgrading to version 4.21 and later to maintain compatibility and stability. To upgrade your cluster beyond version 4.20, uninstall MTC first."* (MTC 1.8.13 release notes, `MIG-1872`; unchanged through 1.8.16.) **ROVS floors at OpenShift 4.21.** Installing MTC would pin the cluster to a version lower than its own minimum.
- **MTC was not installed and was not installable.** The ROVS `openshift-virtualization` add-on installs exactly three operators: OpenShift Virtualization, NMState and Node Maintenance. On the live cluster there was no `openshift-migration` namespace and no MTC `ClusterServiceVersion`, and `oc api-resources --api-group=migration.openshift.io` returned nothing. All **666** package manifests across the cluster's **seven** catalogue sources were listed, and MTC had no package manifest in any of them. The only related entry was the unsupported community `konveyor-operator`.

<!-- ev: no-mtc -->

From OpenShift Virtualization 4.21, storage-class migration is **native to OpenShift Virtualization** and needs no extra operator. On the same live 4.21.27 ROVS cluster:

```
$ oc get pods -n openshift-cnv | grep migration
kubevirt-migration-controller-695fcd58fb-9js5g   1/1   Running
kubevirt-migration-operator-69b8976bf-pmfwf      1/1   Running

$ oc get migcontroller -n openshift-cnv
NAME                                    AGE
migcontroller-kubevirt-hyperconverged   36d

$ oc api-resources --api-group=migrations.kubevirt.io
virtualmachinestoragemigrationplans   migrations.kubevirt.io/v1alpha1   true   VirtualMachineStorageMigrationPlan
virtualmachinestoragemigrations       migrations.kubevirt.io/v1alpha1   true   VirtualMachineStorageMigration
migrationpolicies                     migrations.kubevirt.io/v1alpha1   false  MigrationPolicy
```

The `MigController` carried the labels `app.kubernetes.io/managed-by: hco-operator` and `app.kubernetes.io/part-of: hyperconverged-cluster`, version `4.21.16`. It arrives with the ROVS add-on's HyperConverged operator, so you install nothing.

<!-- ev: opening-run -->

## Where these come from

IBM statements on this page come from **[Migrating VM storage](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-storage-migration-vms)**
and its [known issues](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-known-issues-storage-migration)
and [troubleshooting](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-troubleshooting-storage-migration)
pages; Red Hat statements come from the [OpenShift Virtualization 4.21 storage
guide](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/storage).

**Read the IBM page with care.** It describes the native `VirtualMachineStorageMigrationPlan` route, but it still carries steps for the Migration Toolkit for Containers (installing the operator, creating a `MigCluster`, a plan in the MTC console), which cannot be installed on ROVS at all. Those steps do not transfer. Where this tutorial uses the native API, it says so and marks what is not established about it.

## Compare with VMware

Table: VMware concepts and their OpenShift Virtualization equivalents (an approximate mapping for orientation, not an IBM statement)

| VMware concept | OpenShift Virtualization equivalent |
|---|---|
| Storage vMotion | **Storage migration**, `VirtualMachineStorageMigration` |
| Migrating to a different datastore | Migrating to a different **StorageClass** |
| "Change both compute resource and storage" | Implicit. The VM **is live migrated to a different node** as part of the operation |
| Storage DRS / datastore rebalance | No equivalent. There is no automatic placement engine; you decide and you initiate. |
| Migrating VM to a datastore the cluster cannot see | Migrating onto `ocs-storagecluster-ceph-rbd`, see [Name the storage class explicitly](#name-the-storage-class-explicitly) |
| vMotion bandwidth limit on the vMotion network | `bandwidthPerMigration` on a `MigrationPolicy` |
| Consolidating/removing the source VMDK after the move | **Manual.** The source PVC is kept by default. |

The one place the mapping breaks: in vSphere, Storage vMotion moves storage and leaves compute where it is. Here, storage migration **also moves the VM to a different worker node**. Red Hat states this as a prerequisite: *"The cluster must have a node available for live migration. As part of the storage class migration, the VM is live migrated to a different node."*

Because ROVS live migration is **same-zone only**, that spare node has to be in the same zone as the VM. On a three-node single-zone cluster with one worker already in maintenance, a storage migration has nowhere to go.

## Why you would do this

Table: Reasons to move a VM's disks and what each looks like on ROVS

| Reason | What it looks like on ROVS |
|---|---|
| **The VM is on a class IBM has not validated for VMs** | The most common and most urgent case. `ocs-storagecluster-ceph-rbd` sets no `krbd:rxbounce` and IBM calls it *"not explicitly validated for virtual machine workload operations"*. **Access mode will not find these VMs**, see [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class). |
| **Moving between ODF and File Storage for VPC** | Local NVMe versus network-attached file storage. Different performance, different cost, and File Storage for VPC has no snapshots or cloning. |
| **Rebalancing** | Moving heavy VMs off a pool that is running hot, or off a class you are retiring. |
| **A migration landed on the wrong class** | Something named the wrong class. On the cluster used, the cause was MTV storage maps that named `ocs-storagecluster-ceph-rbd` **explicitly**, see [Name the storage class explicitly](#name-the-storage-class-explicitly). |

## Name the storage class explicitly

The risk is a wrong name, not a missing one. A ROVS cluster has **two** default-storage-class annotations, and they point at **different classes**. On the live 4.21.27 cluster:

```
$ oc get sc -o custom-columns='NAME:.metadata.name,\
CLUSTER-DEFAULT:.metadata.annotations.storageclass\.kubernetes\.io/is-default-class,\
VIRT-DEFAULT:.metadata.annotations.storageclass\.kubevirt\.io/is-default-virt-class'

NAME                                         CLUSTER-DEFAULT   VIRT-DEFAULT
localblock                                   <none>            <none>
ocs-storagecluster-ceph-rbd                  true              <none>
ocs-storagecluster-ceph-rbd-virtualization   <none>            true
ocs-storagecluster-cephfs                    <none>            <none>
```

- `storageclass.kubernetes.io/is-default-class` is the **cluster default**, `ocs-storagecluster-ceph-rbd`. It is used when a plain `PersistentVolumeClaim` omits `storageClassName`.
- `storageclass.kubevirt.io/is-default-virt-class` is the **virt default**, `ocs-storagecluster-ceph-rbd-virtualization`. CDI uses it when a **DataVolume** omits `storageClassName`.

**A DataVolume that omits the class lands on the correct class, not the wrong one.** Two DataVolumes on the live cluster had no `storageClassName` anywhere in their spec, and both bound to `-virtualization`:

```
$ oc get dv rhel9-vm-02-volume -n my-vms -o jsonpath='{.spec.storage}'
{"resources":{"requests":{"storage":"30Gi"}}}          # no storageClassName

$ oc get pvc rhel9-vm-02-volume -n my-vms -o jsonpath='{.spec.storageClassName}'
ocs-storagecluster-ceph-rbd-virtualization
```

A **plain PVC** is the case where omission does bite. A server-side dry run of a PVC with no class on the same cluster resolved to `ocs-storagecluster-ceph-rbd`.

### Leave the cluster default alone

The cluster default is `ocs-storagecluster-ceph-rbd`, and that is correct: every non-VM PVC on the cluster, including monitoring and logging, is meant to land there. Making the virtualization class the cluster default puts every incidental PVC on the class meant for VM disks. [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md#rhacm-multi-cluster-observability) says the same. Leave both annotations alone and name the class where it matters.

### Look for a wrongly named class

The real hazard is an explicitly named wrong class, in an MTV storage map, a hand-written PVC, a cheatsheet someone copied, or a storage-migration plan. That is what happened on the cluster used. The three VM PVCs in the `my-vms` namespace that sit on the generic class came from MTV storage maps that name it by hand:

```
$ oc get storagemaps -A -o jsonpath='...'
ttt-vmware-storage-map                   -> ocs-storagecluster-ceph-rbd-virtualization
vmware-storage-map                       -> ocs-storagecluster-ceph-rbd-virtualization
wave-0-pilot-web-vm-01-storage           -> ocs-storagecluster-ceph-rbd
wave-0-pilot-rhel9-vm-02-storage         -> ocs-storagecluster-ceph-rbd
```

The last two storage maps are exactly what this tutorial fixes. Read every storage map, every DataVolume and every PVC manifest for the class it *names*. Reviewing them for a *missing* field will not find this.

### A plan that omits the class

For this API specifically, the CRD says only: *"The target storage class to use for the PVC. If not provided, the PVC will use the default storage class."* The CRD does not say which default that means. A plan whose `destinationPVC` named `accessModes` and `volumeMode` but no `storageClassName` produced a PVC on `ocs-storagecluster-ceph-rbd-virtualization`. The controller drives CDI, so it resolved like a DataVolume rather than like a plain PVC:

<!-- ev: omit-class -->

```
# plan spec as applied -- no storageClassName
$ oc get virtualmachinestoragemigrationplan plan-omit-class -n scratch-w2a-storage \
    -o jsonpath='{.spec.virtualMachines[0].targetMigrationPVCs}'
[{"destinationPVC":{"accessModes":["ReadWriteMany"],"volumeMode":"Block"},"volumeName":"rootdisk"}]

# the PVC the controller created
wrongclass-b-mig-sjkc   ocs-storagecluster-ceph-rbd-virtualization   Block   [ReadWriteMany]
```

**Name it anyway.** The behaviour just described was measured on 4.21.27 against an alpha API with no compatibility promise, and it is not what the CRD text says. Being explicit costs one line and removes the question.

## Before you begin

A VM is already on the cluster, for example from [37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md). This tutorial covers what comes afterwards, when the disk is on the wrong class.

Other teams' names in the captured output on this page are replaced with this series' example names (`my-vms`, `web-vm-01`, `rhel9-vm-02`). Only the names changed. Every other value is as captured.

Red Hat's stated prerequisites for storage-class migration, with what each means on ROVS. Red Hat's side is the [Virtualization storage guide](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/storage); IBM's is [Storage migration for VMs](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-storage-migration-vms). Both were checked 9 September 2026.

Table: Red Hat's prerequisites for storage-class migration and what each means on ROVS

| Prerequisite | On ROVS |
|---|---|
| A DataVolume or PVC available for migration | Any VM disk. |
| A node available for live migration | ROVS live migration is **same-zone only**, so the spare node must be in the VM's zone. IBM's production floor for ODF rep3 is six nodes; a three-node lab cluster has very little room. |
| **The VM must be running** | Yes, see [Does the VM have to be stopped?](#does-the-vm-have-to-be-stopped). This is the opposite of what a VMware administrator expects to be told. |
| OpenShift Virtualization 4.18 or later | ROVS floors at 4.21, so this is always satisfied. IBM's tutorial says 4.18+; 4.17 does not support live migration at all. |

One prerequisite is easy to skip past because it is on IBM's list and not Red Hat's: **confirm the VM reports `StorageLiveMigratable`**. IBM: *"Check the `StorageLiveMigratable` status condition of the VM object to confirm migration capability."* ([Storage migration for VMs](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-storage-migration-vms))

## Step 1: Confirm the VM can storage live migrate

Set the variables the steps use:

```bash
# Cluster and workload
cluster_name="my-rovs-cluster"
vm_namespace="my-project"
vm_name="my-first-vm"

# The volume name AS IT APPEARS IN THE VM SPEC -- not the PVC name.
# Read it in step 2; they are usually different.
volume_name="rootdisk"

# Destination. Name this explicitly. Every time.
target_storage_class="ocs-storagecluster-ceph-rbd-virtualization"

# Plan name -- one plan drives one or more VMs
plan_name="move-to-virtualization-class"
```

The VM object publishes a condition specifically for storage live migration. Check it before you plan anything.

```bash
oc get vm "$vm_name" -n "$vm_namespace" \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status}{"\t"}{.reason}{"\t"}{.message}{"\n"}{end}'
```

A VM that was ready to go looked like this. The output is from a running CentOS Stream 9 VM immediately before its storage migration:

<!-- ev: vm-conditions -->

```
Ready=True DataVolumesReady=True LiveMigratable=True StorageLiveMigratable=True AgentConnected=True
```

The two migration conditions mean different things, and you need both.

Table: What the two migration conditions gate

| Condition | What it gates |
|---|---|
| `LiveMigratable` | The VM can move to another node at all, the compute half. |
| `StorageLiveMigratable` | The VM's **disks** can be moved between storage while it runs. |

If `StorageLiveMigratable` is `False`, read its `reason` and `message` before going further. A stopped VM shows neither condition; that is expected, not a fault.

### The conditions do not show the storage class

These conditions do not tell you the VM is on the right class, and the wrong class is not what stops a VM evacuating. A running VM whose only disk was an RWX Block PVC on the **generic** `ocs-storagecluster-ceph-rbd` class reported:

<!-- ev: generic-class-conditions -->

```
Ready=True DataVolumesReady=True LiveMigratable=True StorageLiveMigratable=True AgentConnected=True
```

The conditions were identical to a VM on the correct class. `virtctl migrate` on that VM also **succeeded**, moving it between two workers in the same zone, before any storage migration was run. So the generic class does not strand a VM. The reason not to use it is the missing `mapOptions: krbd:rxbounce` and IBM's supportability position, see [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class).

The thing that *does* silently strand a VM is the **access mode you name in the plan**, not the class you name. See [the ReadWriteOnce trap in Step 6](#step-6-verify-the-result).

The conditions gate whether a migration *can run*. They say nothing about whether the class is one IBM supports for VMs. Read the storage class name yourself in Step 2.

### Check the whole VM, not just the boot disk

Every disk attached to the VM participates. A VM with a compliant boot disk and one non-compliant data disk is a VM you cannot storage-migrate as a unit. List them all:

```bash
oc get vm "$vm_name" -n "$vm_namespace" \
  -o jsonpath='{range .spec.template.spec.volumes[*]}{.name}{" -> "}{.persistentVolumeClaim.claimName}{.dataVolume.name}{"\n"}{end}'
```

## Step 2: Find the volume names and their current classes

The plan refers to volumes by their **name in the VM spec** (`rootdisk`, `vol-0`, `datadisk`), not by PVC name. Getting this wrong is the most common reason a plan does nothing.

```bash
# Volume name -> PVC name
oc get vm "$vm_name" -n "$vm_namespace" \
  -o jsonpath='{range .spec.template.spec.volumes[*]}{.name}{" -> "}{.persistentVolumeClaim.claimName}{.dataVolume.name}{"\n"}{end}'

# PVC name -> storage class, volume mode, access mode, size
oc get pvc -n "$vm_namespace" \
  -o custom-columns='NAME:.metadata.name,SC:.spec.storageClassName,MODE:.spec.volumeMode,AM:.spec.accessModes,SIZE:.status.capacity.storage'
```

Sample from the live cluster, showing both a correct and an incorrect VM in the same namespace:

```
NAME                                               SC                                           MODE    AM                SIZE
rhel9-vm-02-volume                                 ocs-storagecluster-ceph-rbd-virtualization   Block   [ReadWriteMany]   30Gi
wave-0-pilot-web-vm-01-plan-vm-1141-5p799          ocs-storagecluster-ceph-rbd                  Block   [ReadWriteMany]   40Gi
```

**Look at the `MODE` and `AM` columns.** They are identical. The second row is the VM that needs migrating, and nothing in its access mode or volume mode says so. Only the `SC` column does. This is why the audit in [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#how-to-audit-for-it) filters on storage class name.

## Step 3: Migrate through the console

For one VM, or a handful in one namespace, the console is the sane choice. **It is also the only path Red Hat documents.** The CRDs in Step 4 appear nowhere in the 4.21 documentation, see [What is known about this API](#what-is-known-about-this-api). Red Hat's 4.21 procedure:

1. Go to **Virtualization** > **VirtualMachines**.
2. Click the Options menu (⋮) beside the VM and select **Migration** > **Storage**. (From the **VirtualMachine details** page the path is **Actions** > **Migration** > **Storage**.)

    ![The VirtualMachine row's Options menu open, with Migration highlighted and its submenu showing two entries: "Compute -- Migrate VirtualMachine to a different Node" and "Storage -- Migrate VirtualMachine storage to a different StorageClass". Delete is greyed out with the reason "The VirtualMachine is running".](images/48/migration-menu.jpg)

3. On **Migration details**, choose **The entire VirtualMachine** or **Selected volumes**. If you pick selected volumes, tick the disks. Click **Next**.

    ![Step 1 of the Migrate VirtualMachine storage wizard, "Migration details", for VM ch37-src-1. The plan name is filled in automatically as migplan-ch37-src-1-zcv1t3, "The entire VirtualMachine" is selected, and a note reads "Total storage to migrate is 10 GiB".](images/48/wizard-migration-details.jpg)

4. On **Source and target StorageClass**, pick the target class. **Pick `ocs-storagecluster-ceph-rbd-virtualization`, not whatever is listed first.** Then read the next step before you click **Next**.

    ![Step 2 of the wizard, "Source and target StorageClass". The source is ocs-storagecluster-ceph-rbd-virtualization. The target list has pre-selected ocs-storagecluster-ceph-rbd, tagged "default" -- the wrong class for VM disks. The checkbox "Keep original volumes at source after successful migration" is unticked.](images/48/wizard-source-and-target.jpg)

5. **Tick "Keep original volumes at source after successful migration" unless you mean to lose the source copy.** See the danger box after this list. Click **Next**.
6. On **Review**, check the affected disks, the target class and the **Post-migration cleanup** line, then click **Migrate VirtualMachine storage**.

    ![Step 3 of the wizard, "Review". It lists VirtualMachine ch37-src-1, target StorageClass ocs-storagecluster-ceph-rbd tagged (default), "Migrating 1 out of 1: vol-0", and "Post-migration cleanup: Decommission source volumes".](images/48/wizard-review-decommission.jpg)

7. Stay on the page to watch progress.

!!! danger "The console deletes the source volume by default. The CLI keeps it."
    The two routes in this tutorial ship **opposite defaults**, and the console's is the destructive one.

    The `VirtualMachineStorageMigrationPlan` CRD on the live cluster defines `retentionPolicy` with
    `default: keepSource`, described as *"When \"keepSource\" (default), the source is preserved."*
    So a plan written by hand, as in Step 4, keeps the old PVC.

    The console wizard leaves **Keep original volumes at source after successful migration**
    unticked, and its Review step then states **Post-migration cleanup: Decommission source
    volumes**. Click through the wizard accepting what it offers and the source volume is destroyed
    on success. IBM's page now says the same: the UI default is `deleteSource`, the `keepSource` option is off by default in the wizard, and the field cannot be changed after the plan is created.

    In one run the wizard was opened against a running VM on the lab production cluster,
    OpenShift 4.21.27, and the CRD's own schema was read. The wizard was cancelled at Review; no
    migration was run to produce this note.
    <!-- ev: console-default-delete -->

    This matters most when you are migrating to a class you have not used before. If the target
    turns out to be wrong for the workload, the untouched original is the thing that saves you,
    and by default the console has already removed it.

For several VMs at once, 4.21 adds a bulk path: select multiple VMs **in the same namespace** in the VirtualMachines list, then **Actions** > **Migrate storage**. The same wizard follows. **View storage migrations** shows current and previous migrations; **Stop** interrupts one in flight.

The console can report a completed migration that did not happen. See [The console can report a migration that did not happen](#the-console-can-report-a-migration-that-did-not-happen), and check the result yourself after every console migration.

## Step 4: Migrate through the CLI

Two objects drive the CLI route: a **plan** describing what moves where, and a **migration** that executes it. The split is deliberate, because you can review the plan before anything happens.

### The plan

```yaml
apiVersion: migrations.kubevirt.io/v1alpha1
kind: VirtualMachineStorageMigrationPlan
metadata:
  name: move-to-virtualization-class
  namespace: my-project
spec:
  # keepSource (default) or deleteSource. Immutable once set.
  retentionPolicy: keepSource
  virtualMachines:
  - name: my-first-vm
    targetMigrationPVCs:
    - volumeName: rootdisk              # the name in the VM spec, not the PVC name
      destinationPVC:
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
        accessModes:
        - ReadWriteMany
        volumeMode: Block
```

Table: Fields of the destinationPVC and plan

| Field | Notes |
|---|---|
| `spec.virtualMachines[].name` | The VM. Several VMs may share one plan. |
| `targetMigrationPVCs[].volumeName` | **Required.** The volume's name inside `spec.template.spec.volumes`. |
| `destinationPVC.storageClassName` | **Name it.** Omitted, it resolved to the **virt** default (measured, see [A plan that omits the class](#a-plan-that-omits-the-class)), which happens to be the right class. That is an observed behaviour of an alpha controller, not a documented contract. |
| `destinationPVC.accessModes` | **`ReadWriteMany`. This is the field that can strand the VM.** Naming `ReadWriteOnce` here completes without error and leaves a VM that cannot be evacuated, see [Step 6](#step-6-verify-the-result). `Auto` takes it from the storage profile. |
| `destinationPVC.volumeMode` | `Block` for ODF VM disks, or `Auto`. The CRD warns *"If empty, it will be set to filesystem"*, but a plan omitting `volumeMode` produced a `Block` PVC on `ocs-storagecluster-ceph-rbd-virtualization`, matching the storage profile's first claim property set. Do not rely on either behaviour; name it. |
| `destinationPVC.name` | Optional. Left out, the new PVC is named after the source with a `-mig-xxxx` suffix. |
| `spec.retentionPolicy` | `keepSource` (default) or `deleteSource`. **Cannot be changed once set**, because the CRD enforces `self == oldSelf`. |

### The migration

```yaml
apiVersion: migrations.kubevirt.io/v1alpha1
kind: VirtualMachineStorageMigration
metadata:
  name: move-to-virtualization-class
  namespace: my-project
spec:
  virtualMachineStorageMigrationPlanRef:
    name: move-to-virtualization-class
    namespace: my-project
```

### Apply

```bash
# Validate first -- server-side dry run creates nothing
oc create -f storage-migration-plan.yaml --dry-run=server
oc create -f storage-migration.yaml --dry-run=server

# Then for real
oc apply -f storage-migration-plan.yaml
oc get virtualmachinestoragemigrationplan "$plan_name" -n "$vm_namespace"

oc apply -f storage-migration.yaml
```

The plan and migration YAML in this step were applied on ROVS 4.21.27, not just dry-run. The controller acted on them: `wrongclass-a`'s `rootdisk` moved from `ocs-storagecluster-ceph-rbd` to `ocs-storagecluster-ceph-rbd-virtualization` in about 90 seconds, the VM stayed `Running` throughout with no new VMI, and the `-mig-xxxx` naming rule produced `wrongclass-a-mig-2ds8`.

<!-- ev: cli-run -->

The `retentionPolicy` immutability rule was enforced when a completed plan was patched:

<!-- ev: retention-immutable -->

```
$ oc patch virtualmachinestoragemigrationplan move-to-virtualization-class \
    -n scratch-w2a-storage --type merge -p '{"spec":{"retentionPolicy":"deleteSource"}}'
The VirtualMachineStorageMigrationPlan "move-to-virtualization-class" is invalid:
spec.retentionPolicy: Invalid value: "string": retentionPolicy value cannot be changed once set
```

None of that is evidence that this path is **supported**. Read [What is known about this API](#what-is-known-about-this-api) before you build a runbook on it.

## Step 5: Watch the migration

```bash
# Plan readiness and how many VMs are done
oc get virtualmachinestoragemigrationplan -n "$vm_namespace"

# Migration phase and per-VM progress
oc get virtualmachinestoragemigration -n "$vm_namespace" -w
```

The plan prints `Ready`, `Progressing` and `Completed VMs`. The migration prints `Plan`, `Phase` and `Age`.

The phase sequence for one VM with a 30 Gi disk, start to finish in about 90 seconds, was:

<!-- ev: phase-sequence -->

```
WaitForLiveMigrationToComplete   ->   CleanupMigrationResources   ->   Completed
```

While it runs, the VM gains a `VolumesChange=True` condition and the new PVC appears alongside the old one:

```
$ oc get pvc -n scratch-w2a-storage
wrongclass-a            ocs-storagecluster-ceph-rbd                  Block   [ReadWriteMany]
wrongclass-a-mig-2ds8   ocs-storagecluster-ceph-rbd-virtualization   Block   [ReadWriteMany]
```

### A completed plan reports READY=False

A completed plan reports `READY=False` and a `Critical` condition. That is success, not failure. On a plan whose only VM migrated cleanly, the plan showed:

<!-- ev: completed-plan-ready-false -->

```
$ oc get virtualmachinestoragemigrationplan -n scratch-w2a-storage
NAME                           READY   PROGRESSING   COMPLETED VMS   AGE
move-to-virtualization-class   False   False         1/1             2m2s

conditions:
- type: Ready                        status: "False"  message: all storage migrations completed
- type: Progressing                  status: "False"  message: all storage migrations completed
- type: NotAllVirtualMachinesReady   status: "True"   category: Critical
  reason: NotReady
  message: No virtual machines are ready for storage migration
```

`Ready` means *ready to migrate something*, and there is nothing left to migrate, so it goes False. The `Critical` condition says the same thing in alarming language. **Judge success from `COMPLETED VMS`, the migration's `Phase: Completed`, and the PVC's storage class.** Do not judge it from `READY`.

The plan's `status.completedMigrations` is the useful record. For each VM it carries the `volumeName`, the full source PVC spec (including the class it came from) and the destination PVC the controller actually created.

```bash
oc get virtualmachinestoragemigrationplan "$plan_name" -n "$vm_namespace" \
  -o jsonpath='{.status.completedMigrations[*].targetMigrationPVCs}'
```

The underlying node-to-node move shows up as a normal VMI migration, so the usual live-migration view works, **but only while it is running**:

```bash
oc get virtualmachineinstancemigration -n "$vm_namespace"
```

The `VirtualMachineInstanceMigration` object was deleted during `CleanupMigrationResources`, so after the migration completed this returned `No resources found`. Do not read that as "the VM never moved". It did move: check `.status.nodeName` on the VMI instead, which was observed to change across the operation.

<!-- ev: vmim-deleted -->

## Step 6: Verify the result

```bash
# The VM's volumes now point at new PVCs
oc get vm "$vm_name" -n "$vm_namespace" \
  -o jsonpath='{range .spec.template.spec.volumes[*]}{.name}{" -> "}{.persistentVolumeClaim.claimName}{.dataVolume.name}{"\n"}{end}'

# Those PVCs are on the class you asked for
oc get pvc -n "$vm_namespace" \
  -o custom-columns='NAME:.metadata.name,SC:.spec.storageClassName,MODE:.spec.volumeMode,AM:.spec.accessModes'

# And the VM is still evacuable
oc get vm "$vm_name" -n "$vm_namespace" \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status} {end}{"\n"}'
```

After a successful migration the VM's `dataVolumeTemplates` was rewritten too, not only `spec.template.spec.volumes`. The template was renamed to the new `-mig-xxxx` DataVolume and given the destination's class, access mode and volume mode:

<!-- ev: datavolumetemplates -->

```
$ oc get vm wrongclass-a -n scratch-w2a-storage -o jsonpath='{.spec.dataVolumeTemplates}'
[{"metadata":{"name":"wrongclass-a-mig-2ds8"},
  "spec":{"sourceRef":{"kind":"DataSource","name":"centos-stream9",
                       "namespace":"openshift-virtualization-os-images"},
          "storage":{"accessModes":["ReadWriteMany"],
                     "resources":{"requests":{"storage":"30Gi"}},
                     "storageClassName":"ocs-storagecluster-ceph-rbd-virtualization",
                     "volumeMode":"Block"}}}]
```

In the console: **VirtualMachine details** > **Configuration** > **Storage**, and check the **Storage class** column on every disk.

**Do not skip the last check.** Confirm the storage class on **every** disk by name. The condition flags read healthy either way, because a VM left on the generic class still reports `LiveMigratable=True`. The class name is the only thing that tells you the migration achieved anything.

!!! danger "The trap: `ReadWriteOnce` in the plan completes successfully and leaves a VM you cannot evacuate"
    Nothing about this failure mode looks like a failure. A plan naming the *correct* storage class but `accessModes: [ReadWriteOnce]` gave:
    <!-- ev: rwo-trap -->

    ```
    $ oc get virtualmachinestoragemigration plan-rwo-trap -n scratch-w2a-storage
    NAME            PLAN            PHASE       AGE
    plan-rwo-trap   plan-rwo-trap   Completed   82s

    $ oc get pvc -n scratch-w2a-storage
    wrongclass-a-mig-p7wf   ocs-storagecluster-ceph-rbd-virtualization   Block   [ReadWriteOnce]
    ```

    `Completed`. No error, no warning, right storage class. And the VM:

    ```
    $ oc get vm wrongclass-a -n scratch-w2a-storage \
        -o jsonpath='{range .status.conditions[*]}{.type}={.status} {end}'
    Ready=True DataVolumesReady=True LiveMigratable=False StorageLiveMigratable=True AgentConnected=True

    LiveMigratable=False | DisksNotLiveMigratable | cannot migrate VMI: PVC wrongclass-a-mig-p7wf
    is not shared, live migration requires that all PVCs must be shared (using ReadWriteMany access mode)
    ```

    ```
    $ virtctl migrate wrongclass-a -n scratch-w2a-storage
    Error migrating VirtualMachine Internal error occurred: admission webhook
    "migration-create-validator.kubevirt.io" denied the request: Cannot migrate VMI,
    Reason: DisksNotLiveMigratable, ...
    ```

    Three things follow from this:

    - **`StorageLiveMigratable` stayed `True`.** A check on that condition alone clears the VM. Check `LiveMigratable`.
    - The VM keeps running quite happily. You discover the problem when IBM reloads the worker underneath it.
    - **It is recoverable, and without downtime.** A second plan naming `ReadWriteMany` moved it back and `LiveMigratable` returned to `True`, in about 90 seconds. You are then paying for a third copy of the disk until you clean up.

    Name `accessModes: [ReadWriteMany]` on every `destinationPVC`, and re-read `LiveMigratable` after every migration.

You can also confirm the VM has dropped out of the rxbounce metric:

```
kubevirt_ssp_vm_rbd_block_volume_without_rxbounce{name="<vm>"} == 0
```

## Step 7: Clean up the source

Red Hat states that the source is not deleted automatically:

> When you migrate a virtual machine disk from one storage class to another, the source persistent volume claim (PVC) is not automatically deleted after the migration completes. After you verify that the migration was successful, you must manually delete the source PVC.

That note is on Red Hat's 4.21 page for bulk migration in the web console. Red Hat's unreleased documentation source (the `main` branch of `openshift-docs`, not the 4.21 branch) says the opposite for the console: *"The system automatically decommissions the migration source volumes once the migration completes"*, unless you select *Keep original volumes at source after successful migration* ([`virt-migrating-storage-class-ui.adoc`](https://github.com/openshift/openshift-docs/blob/main/modules/virt-migrating-storage-class-ui.adoc), read 29 October 2026). The 4.21 branch of that file has no such sentence. The wizard on the cluster behaved as the `main` text says.
<!-- ev: rh-source-pvc-quote -->

IBM says the same about DataVolumes: *"The system does not automatically delete old data volumes (DVs) and PVCs ... The system retains these resources for rollback purposes."*

So after a successful migration you are paying for two copies of every disk. On ODF that is local NVMe, replicated three ways. The cost is real, and [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) explains why staying under about 70% cluster utilisation matters.

It is worse than two copies if you migrate more than once. Every migration keeps its source, and the source of the second migration is the target of the first. One VM after three migrations under `keepSource` had:

<!-- ev: migrate-three-times -->

```
$ oc get pvc -n scratch-w2a-storage | grep wrongclass-a
wrongclass-a            ocs-storagecluster-ceph-rbd                  Block   [ReadWriteMany]   30Gi
wrongclass-a-mig-2ds8   ocs-storagecluster-ceph-rbd-virtualization   Block   [ReadWriteMany]   30Gi
wrongclass-a-mig-p7wf   ocs-storagecluster-ceph-rbd-virtualization   Block   [ReadWriteOnce]   30Gi
wrongclass-a-mig-hhrz   ocs-storagecluster-ceph-rbd-virtualization   Block   [ReadWriteMany]   30Gi
```

That is four 30 Gi claims for one 30 Gi disk, of which only the last is attached. If you have to correct a migration, clean up between attempts.

```bash
# What is still on the old class
oc get pvc -n "$vm_namespace" \
  -o custom-columns='NAME:.metadata.name,SC:.spec.storageClassName'

# Confirm nothing references it before deleting
oc describe pvc <old-pvc> -n "$vm_namespace" | grep -i "used by"

# Then, once you are certain
oc delete pvc <old-pvc> -n "$vm_namespace"
# If a DataVolume owns the PVC, delete the DataVolume instead -- deleting the
# PVC alone will have CDI recreate it.
oc delete dv <old-dv> -n "$vm_namespace"
```

!!! danger "`retentionPolicy: deleteSource` removes your only rollback"
    Setting `deleteSource` on the plan deletes the source DataVolume (or, if there is no DataVolume, the source PVC) as each VM completes. It saves the manual step and the duplicate capacity, and it removes the thing you would roll back to.

    The field is **immutable once set**, so this is decided at plan-creation time and cannot be softened later. Use `keepSource` (the default) for anything you care about, verify, then delete by hand.

## Run several plans, or one plan across namespaces

OpenShift Virtualization 4.21 relaxed the same-namespace restriction that earlier releases state, and ships `MultiNamespaceVirtualMachineStorageMigrationPlan` / `MultiNamespaceVirtualMachineStorageMigration` CRDs to match. Those CRDs are present on the live ROVS cluster.

IBM's page no longer says *"VM storage migrations stay in the same namespace"* or *"only one migration plan per namespace at a time"*, which reflected the MTC-based method. It says several plans can exist in a namespace and advises deleting completed ones before starting a new migration.

### Several plans in one namespace

The one-plan-per-namespace limit does not apply to the native API. Six `VirtualMachineStorageMigrationPlan` objects were created in one namespace and all six completed, two of them running concurrently against different VMs:

<!-- ev: six-plans -->

```
$ oc get virtualmachinestoragemigration -n scratch-w2a-storage
NAME                           PLAN                           PHASE       AGE
move-to-virtualization-class   move-to-virtualization-class   Completed   41m
plan-omit-class                plan-omit-class                Completed   38m
plan-omit-volumemode           plan-omit-volumemode           Completed   35m
plan-rwo-recover               plan-rwo-recover               Completed   32m
plan-rwo-trap                  plan-rwo-trap                  Completed   35m
plan-second-in-ns              plan-second-in-ns              Completed   38m
```

Nothing rejected the second plan and nothing serialised them behind each other. Two concurrent migrations both sat in `WaitForLiveMigrationToComplete` at the same time and both finished.

### One plan across namespaces

"Multi-namespace" does not mean what the name suggests. It was executed once, one plan across two namespaces, on a ROVS cluster this project owns, and it worked. Read what it does before you plan around it.

`MultiNamespaceVirtualMachineStorageMigrationPlan` lets **one plan cover VMs that live in several namespaces**. It does **not** move a VM's storage *into a different namespace*. The schema is unambiguous: `destinationPVC` has `name`, `storageClassName`, `volumeMode` and `accessModes`, and **no namespace field**:

```yaml
spec:
  retentionPolicy: keepSource        # or deleteSource
  namespaces:
    - name: ch48-a                   # a namespace the plan reaches into
      virtualMachines:
        - name: vm-a
          targetMigrationPVCs:
            - volumeName: root       # the VM's volume name
              destinationPVC:
                name: vm-a-root-migrated
                storageClassName: ocs-storagecluster-ceph-rbd
                volumeMode: Block
                accessModes: ["ReadWriteMany"]
    - name: ch48-b                   # ...and a second one, in the same plan
      virtualMachines: [...]
```

The new PVC is created **in the VM's own namespace**. If your plan says "move this VM's disk to another project", this API does not do that, and no amount of YAML will make it.

The run used two Fedora VMs, one in each of two namespaces, each with a 30 GiB disk on `ocs-storagecluster-ceph-rbd-virtualization`. It used one plan and one migration object. Both VMs completed, each getting a new PVC on the target class in its own namespace, and **both VMs stayed running throughout**. The `VirtualMachineInstance` start time was unchanged afterwards, so there was no restart. The `MultiNamespaceVirtualMachineStorageMigration` object goes in `openshift-cnv` and reported per-namespace phases:

<!-- ev: multi-namespace -->

```
status:
  namespaces:
    - name: ch48-a   phase: Completed   completedMigrations: ["vm-a"]
    - name: ch48-b   phase: Completed   completedMigrations: ["vm-b"]
```

Note `retentionPolicy: keepSource` is the default, so **the old PVCs are still there and still billed** after a successful migration. Clean them up yourself, or set `deleteSource` knowingly.

## What is known about this API

The CLI route uses CRDs in group `migrations.kubevirt.io/v1alpha1`, installed by the ROVS add-on's HyperConverged operator.

### Measured

- The CRDs exist on a ROVS 4.21.27 cluster in group `migrations.kubevirt.io/**v1alpha1**`.
- The `kubevirt-migration-controller` pod is running in `openshift-cnv`.
- The schema is as shown in Step 4.
- **The controller works.** Six plans and six migrations were applied on that cluster and all six completed, moving three running VMs' disks between storage classes with no VM restart.
- A normal cluster administrator on ROVS **can** create a cluster-scoped `MigrationPolicy`. `oc apply` succeeded and the object persisted.

### What to do with that

[Step 3, the console route](#step-3-migrate-through-the-console), is the documented path. Red Hat documents this feature as two web console procedures and no CLI or YAML variant.
<!-- ev: crd-not-documented -->
 Use it for anything that needs a documented, supported path. Treat Step 4 as a path no vendor documents, on an alpha API: the schema facts in it were measured, but neither vendor documents these CRDs.

## Does the VM have to be stopped?

**No, and in fact it must be running.** This inverts the usual expectation.

Table: What happens for a running and a stopped VM

| VM state | What happens |
|---|---|
| **Running** | The supported case. Red Hat: *"When performing this action on a running VM, the operation of the VM is not interrupted and the data on the migrated disks remains accessible."* The VM is live migrated to another node as part of the operation. |
| **Stopped** | Not the documented path. The prerequisite is *"The VM must be running."* |

Across three VMs and six migrations, no VM restarted. Each `VirtualMachineInstance` kept the same UID and the same creation timestamp from before the first migration to after the last, and every VM reported `Running` throughout.

<!-- ev: no-restart -->

There is still a brief interruption. IBM flags it as an `important` note: *"Even with live migration enabled, expect a brief (approximately 1-second) connection loss during the cutover phase."*

One second is not zero. For a VM behind a load balancer with a two-second health-check interval, nobody notices. For a clustered database with a sub-second heartbeat, schedule it.

### Storage migration consumes a live migration

Because the operation moves the VM to another node, everything in [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md) applies: the destination must be in the **same zone**, the disks must be RWX, and the cluster needs somewhere to put the VM.

On a three-node single-zone ROVS cluster with one worker draining for a fix pack, a storage migration has two candidate nodes and one of them is the source. Do not plan bulk storage migrations into a maintenance window.

## Throttle storage migration with a MigrationPolicy

Storage migration moves the whole disk across the cluster network while the VM keeps writing to it. On ODF that competes with Ceph replication traffic for the same links.

The cluster-wide live-migration settings live on the `HyperConverged` CR. On the live cluster:

```
liveMigrationConfig:
  parallelMigrationsPerCluster: 5
  parallelOutboundMigrationsPerNode: 2
  completionTimeoutPerGiB: 150
  progressTimeout: 150
  allowAutoConverge: false
  allowPostCopy: false
```

### Do not edit the HyperConverged CR on ROVS

That object carries the label `app.kubernetes.io/created-by: addon-openshift-virtualization`, checked on the live cluster. It belongs to the add-on, which **cannot be disabled and has no configuration options**. Edits are liable to be reverted on the next add-on reconcile or update, and you would be modifying an IBM-managed resource.

Use a **`MigrationPolicy`** instead. It is cluster-scoped, customer-owned, and selects VMs by namespace or VMI labels:

```yaml
apiVersion: migrations.kubevirt.io/v1alpha1
kind: MigrationPolicy
metadata:
  name: storage-migration-throttle
spec:
  bandwidthPerMigration: 512Mi
  completionTimeoutPerGiB: 300
  selectors:
    namespaceSelector:
      kubernetes.io/metadata.name: my-project
```

`oc apply` of exactly this object succeeded on ROVS 4.21.27 as a normal cluster administrator, and the object persisted with its spec intact. ROVS RBAC did not stand in the way. Available fields: `bandwidthPerMigration`, `completionTimeoutPerGiB`, `allowAutoConverge`, `allowPostCopy`, `allowWorkloadDisruption`, `selectors`.

<!-- ev: migrationpolicy-apply -->

This also gives you a lever for IBM's documented `bandwidthPerMigration: 0Mi` failure (see [Troubleshooting](#troubleshooting)) without touching an IBM-managed CR.

### The policy is honoured, and the effect is large

The same VM and the same 40 GiB volume were migrated twice on the lab production cluster. The first run had no `MigrationPolicy` on the cluster. The second ran back again with one selecting its namespace and setting `bandwidthPerMigration: 10Mi`.

<!-- ev: bandwidth-cap -->

Table: Migration time with and without a bandwidth cap

| Run | Policy | Elapsed | Effective rate |
|---|---|---|---|
| A | none | **~95 seconds** | ~430 MiB/s |
| B | `bandwidthPerMigration: 10Mi` | **69 min 52 s** | **9.77 MiB/s** |

Run B's figures come from the live-migration metrics rather than a stopwatch: `kubevirt_vmi_migration_start_time_seconds` 06:34:20 to `kubevirt_vmi_migration_end_time_seconds` 07:44:12. **9.77 MiB/s against a 10 MiB/s cap** is the cap doing exactly what it says, and it applied to the storage copy, not only to the memory transfer of the compute live migration.

Sampled mid-run, `rate(kubevirt_vmi_migration_data_processed_bytes[2m])` sat between 4.6 and 8.7 MiB/s, never exceeding the cap.

### The copy is the whole volume, not the used space

The guest had **13 GiB** written to a **40 GiB** disk. `kubevirt_vmi_migration_data_total_bytes` reported **40 GiB**, and the elapsed time matches the full volume at the capped rate, not the used portion.

<!-- ev: whole-volume-copy -->

Size your window off the provisioned capacity. A 2 TiB disk that is 5% full is a 2 TiB copy. At `10Mi` that is around 58 hours; at an unthrottled ~430 MiB/s it is around 80 minutes. The policy is a real lever and a real risk in both directions.

These metrics are only visible if the KubeVirt `ServiceMonitor` exists. It was found to be missing on ROVS, see [02a -- Check storage, templates and health of a ROVS cluster](02a-check-storage-templates-and-health-of-a-rovs-cluster.md#exploring-the-virtualization-console-tab).

## Known issues

IBM maintains a running list at [Storage migration known issues and limitations](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-known-issues-storage-migration). **Check it before a bulk migration. It is versioned and it changes.**

That page is written against MTC, which is not what you are running (see [Use the built-in storage migration, not MTC](#use-the-built-in-storage-migration-not-mtc)). All **three** of its entries describe MTC objects or the MTC console. The last two rows below come from the **UI limitations** section of IBM's main [storage migration tutorial](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-storage-migration-vms) rather than from the known-issues page. The **Carries over?** column says, for each, whether the constraint applies to the native `migrations.kubevirt.io` API on ROVS.

Table: IBM's published storage migration issues and whether each carries over to the native API

| Issue (as IBM publishes it) | What it means | Carries over to the native API? | What to do |
|---|---|---|---|
| **"An existing MigPlan exists for this namespace"** | Only one migration plan per namespace at a time; no plan editing, no history. | **No.** `MigPlan` does not exist here (`oc api-resources --api-group=migration.openshift.io` returned nothing), and `VirtualMachineStorageMigrationPlan` enforces no such rule: six plans coexisted in one namespace and two ran concurrently, all completing. IBM's recovery step (**Migration** > **Storage migrations** > ⋮ > **Delete MigPlan**) points at a console menu ROVS does not have. | Ignore IBM's recovery step. Delete a stale plan with `oc delete virtualmachinestoragemigrationplan <name> -n <ns>`. You may run more than one, but each still keeps its source PVC, see [Step 7](#step-7-clean-up-the-source). |
| **Non-default `NodeSelector` warning** | Source pods carry hardcoded `nodeSelector` fields; the operator strips them so scheduling can succeed. | **MTC-only.** Describes MTC's Rsync transfer pods. The native controller drives KubeVirt volume migration, not Rsync pods. | Nothing. |
| **Volume capacity mismatch warning** | *"The storage class API does not report which access modes it supports or whether a capacity mismatch exists."* Migration may fail where requested and actual capacity differ, or where the disk is near 100% full. | **Yes.** This is a property of the Kubernetes StorageClass API, not of MTC. It applies to any tool. | Confirm the destination class supports the access modes you asked for and has capacity. Grow the disk before migrating if the guest filesystem is nearly full. |
| **Unreliable progress indicators** | The percentage bar and elapsed time in the UI are not always accurate. | **Yes, in some runs.** Written about the MTC UI. The ROVS console's "Storage migration completed" dialog was wrong in some runs: see [The console can report a migration that did not happen](#the-console-can-report-a-migration-that-did-not-happen). | Judge completion from the CR status and the PVC storage class, not the bar. |
| **`default` namespace not listed in the MTC UI** | A limitation of the MTC UI specifically. | **MTC-only.** There is no MTC UI on ROVS. | Nothing. |

IBM's known-issues text names the wrong tool. The **existing MigPlan** entry attributes the restriction to *"The Migration Toolkit for Virtualization (MTV)"*. MTV does not own `MigPlan`; `MigPlan` is MTC's. The rest of IBM's page is consistent with MTC, so read that entry as MTC and treat the tool name as an editorial slip.

## The console can report a migration that did not happen

The console showed "Storage migration completed" for migrations that had moved nothing.

Clicking **Migrate VirtualMachine storage** produced this, six seconds later, for a 30 GiB disk:

<!-- ev: console-false-complete -->

![The wizard's final screen: a large green tick above the words "Storage migration completed", with a Close button and a "View storage migrations" link.](images/48/migration-completed-dialog.jpg)

**Nothing had moved.** Checked immediately and again three minutes later:

- the disk was still on the source StorageClass, with the same `PersistentVolume` behind it
- no target PVC had been created
- no `VirtualMachineInstanceMigration` existed, so the VM had never been live migrated
- the `VirtualMachineStorageMigration` agreed with the dialog: `phase: Completed`

The plan object was self-contradictory and is the only place the failure showed:

```
completedOutOf:     1/1
completedMigrations[0].sourcePVCs:  []          <- nothing was migrated
inProgressMigrations:               1 entry     <- still listed as running
conditions:  Ready=False        "all storage migrations completed"
             Progressing=False  "all storage migrations completed"
```

`Ready=False` was the only honest signal, and the console does not show it.

### Check the result after a console migration

```bash
oc get pvc -n <namespace>
oc get virtualmachineinstancemigration -n <namespace>
```

A real migration creates a second PVC named `<original>-mig-xxxx` on the target class, and the phases run `WaitForLiveMigrationToComplete` -> `CleanupMigrationResources` -> `Completed`. A migration that goes straight to `Completed` in seconds did nothing.

### The API itself is sound, and deleteSource really does delete

Three further migrations were run by hand on the same VM and the same cluster, and all three worked: the target PVC appeared, the VM live migrated onto it, and the phases ran in order.

<!-- ev: deletesource-measured -->

One of them used `retentionPolicy: deleteSource`, the value the console sends. **The source PVC was destroyed on success**, as the CRD says it would be.

A second console-driven migration, run later on the same VM, also worked correctly. So that failure is not "the console is broken". It is "the console will tell you a migration succeeded without checking that it did".

## Console migrations in later runs

In one run a Fedora VM (30 Gi, `ocs-storagecluster-ceph-rbd`) was created fresh in a new namespace. The console wizard moved it to `ocs-storagecluster-ceph-rbd-virtualization` and showed "Storage migration completed" after about 8 seconds. **It had moved nothing**: the PVC was unchanged, no `<name>-mig-xxxx` PVC existed, and there was no `VirtualMachineInstanceMigration`. So the failure was not limited to the VM that first showed it. Three more observations from that run:

<!-- ev: console-false-complete-oct -->

- The controller log (`kubevirt-migration-controller` in `openshift-cnv`) showed the phases `BeginLiveMigration`, `WaitForLiveMigrationToComplete`, `CleanupMigrationResources` and `Completed` finishing within the same second, then the line `Healing empty CompletedMigrations for completed plan`. The plan and the migration object were both created in the same second.
- The same VM, with a plan and a migration applied together in one `oc apply`, moved correctly (about 2.5 minutes for 30 Gi). So creating both objects at once does not cause it.
- A second console run on that VM, started minutes later, also moved correctly.

`Reconciler error ... the object has been modified` lines also appeared in runs that worked, so they do not mark the failure.

In another run two more new VMs were created in a second new namespace. The console migration of the first (`a1`) completed in about 8 s and moved nothing: no new volume, no `VirtualMachineInstanceMigration`, and the same `Healing empty CompletedMigrations` line. The console migration of the second (`a2`), started about 80 s later in the same namespace, moved the disk to the new class (about 2 minutes for 30 Gi, old volume removed).

In a third run a new namespace got two new VMs. A plan and migration written by hand (`oc apply`) moved the first VM (`c1`) in about 90 s. The console migration of the second VM (`c2`), started about a minute later, **moved the disk at once**: a new volume on the target class appeared within 9 s, and there was no false "completed".

So the first console-started migration did nothing in the two namespaces where it was the first plan, and worked in the third, where a hand-made plan already existed. A later console run worked in each namespace where one had been tried. That fits "the first plan in a namespace" but does not prove it: the VM, the order and the console were not varied one at a time.

It did not happen in a later run, in two more new namespaces. It was the same cluster, console and target class. In each namespace the VM was created with `oc apply`, was `Running` about 30 s later, and was the first thing the console migrated there (the namespace also held a second, idle VM). Both console migrations moved the disk: the `<name>-mig-xxxx` volume appeared within 10 s, the phases ran in order, and the migration finished in about 80 s for 30 Gi, with the new volume on `ocs-storagecluster-ceph-rbd-virtualization`. No `Healing empty CompletedMigrations` line appeared. The migration controller pod was the same one that was running during the earlier runs. So the false "completed" is not a rule about the first plan in a namespace: it happened in 2 of 2 new namespaces in the earlier runs and in 0 of 2 in the later one.

<!-- ev: console-false-complete-oct -->

A namespace made through the console did not reproduce it either. In a further run, on the same cluster and console, with the migration controller pod unchanged, the project was created with the console's **Create Project** button, and a Fedora VM (30 Gi, `ocs-storagecluster-ceph-rbd`) was created in it with `oc apply`. The console migrated it to `ocs-storagecluster-ceph-rbd-virtualization` about a minute after the VM was `Running`, as the first plan in the namespace. The `<name>-mig-xxxx` volume appeared within 13 seconds, the live migration ran, the plan showed `1/1` after about 55 seconds, the VM then used the new volume, and the source volume was deleted. No `Healing empty CompletedMigrations` line appeared in the controller log, which was captured for the whole run.

<!-- ev: console-false-complete-oct -->

The false "completed" was seen only in the earlier runs, in 2 of 2 new namespaces, and not in the 4 runs since. The cause was not found and no further runs are planned. Check the result yourself after every console migration, as described in [Check the result after a console migration](#check-the-result-after-a-console-migration).

## Troubleshooting

IBM publishes [Troubleshooting storage migration in IBM Cloud VPC](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-troubleshooting-storage-migration). It has two entries, and one of them does not apply to you.

### Live migration failed with size mismatch

```
Failed Live migration failed error that is encountered during the MigrateToURI3 libvirt
api call: ... The sum of offset (0) and size (0) must be smaller or equal to the actual
size of the containing file ...
```

IBM's stated causes:

- The destination PVC is smaller than the source disk.
- Migrating between different storage operators.
- `spec.liveMigrationConfig.bandwidthPerMigration: 0Mi`.

What to do:

1. Confirm the destination storage class on the VM.
2. Check whether the migration actually succeeded despite the error. Verify the PVC and the VM's volume references, not just the message.
3. Confirm the destination has capacity.
4. Adjust `bandwidthPerMigration` through a `MigrationPolicy`, not on the `HyperConverged` CR.

The second cause is the ROVS-relevant one. **ODF to File Storage for VPC is a different storage operator**, and File Storage for VPC volumes are `Filesystem` mode, not `Block`. Treat that direction as materially riskier than moving between the two ODF RBD classes, which share a Ceph pool. The next section covers what changing volume mode and operator does.

### Calico network policy forbidden (during rollback)

```
networkpolicies.projectcalico.org is forbidden: Operation on Calico tiered policy is forbidden.
```

**This one cannot happen on ROVS.** ROVS is **OVN-Kubernetes only**. Calico is not an available CNI on a Virtualization Service cluster, so there are no Calico tiered policies to restore and no `calico-tier-getter` ClusterRole in play. IBM's page covers the wider IBM Cloud VPC estate, where Calico is the ROKS default. It is noted here so you do not waste time on it.

## Change volume mode or storage operator during a migration

### Changing volumeMode works

The controller changes `volumeMode` live, and the VM does not restart. It was executed on a ROVS cluster this project owns: a running Fedora VM's disk was migrated from `ocs-storagecluster-ceph-rbd` (`Block`) to `ocs-storagecluster-cephfs` (`Filesystem`) by setting `volumeMode: Filesystem` on `destinationPVC`.

<!-- ev: volumemode-change -->

```
NAME                 MODE         SC                                           STATUS
vm-a-root-fs         Filesystem   ocs-storagecluster-cephfs                    Bound
```

It took **97 seconds** end to end, moving through `BeginLiveMigration`, `WaitForLiveMigrationToComplete`, `CleanupMigrationResources` and `Completed`. The `VirtualMachineInstance` start time was the same before and after, so the guest never stopped.

This settles the mechanism: a `Block` to `Filesystem` change was performed correctly by the controller, not merely accepted by the API. It does **not** settle the ODF to File Storage for VPC case, because both classes here are ODF and share a Ceph cluster. The riskier part of that migration is the change of storage *operator*, which this test did not cross.

!!! danger "The VM's disk reference is switched **before** the new disk exists. Plan for this."
    This is the most important thing on the page, and it is not documented anywhere.

    **The controller rewrites the VM's `volumes` entry to point at the target PVC within seconds of
    the migration starting, long before that PVC has been provisioned, let alone filled.** On a ROVS
    cluster, 15 seconds after the migration began, the VM's spec already
    read `vm-a-root-vpcfile`, and the migration then sat in `WaitForLiveMigrationToComplete`
    indefinitely because that PVC could never bind.
    <!-- ev: disk-reference-before -->

    While that is happening, **everything looks fine**. The `VirtualMachineInstance` keeps running,
    because it is still holding the *old* disk open, and `vmi.status.volumeStatus` still names the
    original PVC. `oc get vm` says `Running`. Nothing is degraded.

    **The VM will not boot again.** The moment anything restarts it, such as a node drain, a maintenance
    window or a crash, it comes up against a `Pending` PVC that will never bind.

    Check the VM spec, not the VM's health, after a storage migration:

    ```bash
    # What the definition says it will boot from next time
    oc get vm "$vm" -n "$ns" \
      -o jsonpath='{.spec.template.spec.volumes[0].persistentVolumeClaim.claimName}{.spec.template.spec.volumes[0].dataVolume.name}{"\n"}'

    # What it is actually running on right now
    oc get vmi "$vm" -n "$ns" \
      -o jsonpath='{.status.volumeStatus[0].persistentVolumeClaimInfo.claimName}{"\n"}'
    ```

    **If those two disagree and the first one is `Pending`, repair it before anything restarts the
    VM.** Point the VM back at a disk that exists. The migration also leaves the original
    `dataVolumeTemplates` entry behind, and admission rejects the edit unless you remove it in the
    same patch:

    ```bash
    oc patch vm "$vm" -n "$ns" --type=json -p '[
      {"op":"remove","path":"/spec/dataVolumeTemplates"},
      {"op":"replace","path":"/spec/template/spec/volumes/0",
       "value":{"name":"root","persistentVolumeClaim":{"claimName":"THE-DISK-THAT-EXISTS"}}}
    ]'
    ```

    After that patch the VM restarted cleanly on the named disk.

### ODF to File Storage for VPC works

The riskiest direction in this tutorial, the one that crosses storage **operators** and changes `volumeMode` at the same time, was run end to end on a ROVS cluster this project owns. A running Fedora VM's 30 GiB disk moved from `ocs-storagecluster-ceph-rbd-virtualization` (ODF, `Block`) to `ibmc-vpc-file-retain-500-iops` (File Storage for VPC, `Filesystem`), and **the VM stayed running throughout**. There was no restart, and the guest never stopped.

<!-- ev: file-storage-vpc -->

Two things are worth taking from the run rather than the result.

**Prove the destination class can provision before you start.** The first attempt sat in `WaitForLiveMigrationToComplete` for 25 minutes because File Storage for VPC could not create a volume on that cluster at all. A plain `PersistentVolumeClaim`, with no VM and no migration involved, stayed `Pending` just the same. The cause was the cluster trusted profile's IAM configuration; [35 -- Use File Storage for VPC for VM disks on ROVS](103-use-file-storage-for-vpc-for-vm-disks.md#file-storage-for-vpc-the-alternative-to-odf) has the diagnosis and the policies that work. **A storage class existing is not the same as it working**, and `oc get sc` shows you the first rather than the second.

**A stalled migration does recover if the destination eventually appears.** When the storage class was fixed, the pending target volume bound and the migration completed on its own, with no intervention and no harm to the VM. That is the good news attached to the danger box in [Changing volumeMode works](#changing-volumemode-works): the VM is stranded only while the target cannot be created, not permanently, provided you fix the target before something restarts the VM.

## Alternatives: when storage migration is the wrong tool

Storage migration is the right answer for a running VM changing class inside one cluster. It is not the only route, and it is a poor fit for several common situations.

### virtctl

`virtctl` has no storage-migration verb. Checked with `virtctl` 1.9.0 against server 1.7.4 on the live cluster: `virtctl migrate` takes only `--addedNodeSelector` and `--dry-run`, and moves compute, not storage. Do not go looking for `virtctl migrate --storage-class`.

What `virtctl` does give you, for a **stopped** VM and a cold copy:

Table: virtctl commands for a cold copy of a stopped VM

| Command | Use |
|---|---|
| `virtctl vmexport` | Export a VM volume out of the cluster. |
| `virtctl image-upload` | Upload a disk image into a new DataVolume or PVC on a class you name. |
| `virtctl addvolume` / `removevolume` | Hotplug and unplug data disks, useful for a manual add-new-disk, copy-inside-the-guest, remove-old-disk sequence on a VM you cannot storage-migrate. |

Export-and-reupload is slow and needs somewhere to put the image. It is the fallback of last resort, for a VM the migration controller refuses or a copy that has to leave the cluster.

### updateVolumesStrategy on the VirtualMachine

The `spec.updateVolumesStrategy` field exists on the `VirtualMachine` CRD in 4.21, checked on the live cluster. It is the KubeVirt-level primitive the storage-migration controller drives: change the volume references in the VM spec and let KubeVirt migrate the data rather than replace the disk.

Prefer the `VirtualMachineStorageMigrationPlan` API over the raw field. It gives you plan review, status, cancellation and a retention policy, and it is the layer the console drives. The raw field is a KubeVirt internal; reach for it only when you are debugging.

That is a preference between two undocumented paths, not a support statement. See [What is known about this API](#what-is-known-about-this-api).

The accepted values of `updateVolumesStrategy` are **`Migration`** and **`Replacement`**, from the [`UpdateVolumesStrategy` constants](https://github.com/kubevirt/kubevirt/blob/main/staging/src/kubevirt.io/api/core/v1/types.go) in KubeVirt.

<!-- ev: updatevolumes-strategy -->

The CRD does not tell you that, and neither does admission. On the live 4.21.27 cluster:

```
$ oc explain vm.spec.updateVolumesStrategy
FIELD: updateVolumesStrategy <string>
DESCRIPTION:
    UpdateVolumesStrategy is the strategy to apply on volumes updates
```

There is no enum, and a server-side dry-run accepted a value that does not exist:

```
$ oc apply --dry-run=server -f vm-with-updateVolumesStrategy-NotARealValue.yaml
virtualmachine.kubevirt.io/scratch-probe-uvs created (server dry run)
```

So a typo, `Migrate` for `Migration`, say, is accepted silently and simply does not do what you meant. There is no error to notice. This is a further reason to drive storage migration through `VirtualMachineStorageMigrationPlan` rather than this field.

### MTV

Use MTV when the disks are not on this cluster yet. MTV is for getting VMs *in*, from vSphere, from an OVA, or from another hypervisor. It maps source datastores to destination storage classes at import time, which is the cheapest possible moment to get the class right. See [37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md).

MTV chooses the class on the way in; storage migration fixes the class once the VM is already here. Set the storage map correctly in MTV and you will need this tutorial far less.

### Rebuild the VM

Use this when the VM is stateless, scripted, or small enough that a fresh build on the right class is faster and cleaner than any migration. There is nothing to roll back, nothing to clean up, and no live migration consumed.

## Next steps

- [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) -- Which class, and why `ocs-storagecluster-ceph-rbd-virtualization` is the only right answer for VM disks.
- [37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md) -- Setting the storage map correctly on the way in, so you need this tutorial less.
- [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md) -- The mechanism storage migration rides on, and its same-zone constraint.
- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) -- Take one before a bulk storage migration.
- [45 -- Troubleshoot ROVS VMs, networks and storage with IBM topics](45-troubleshooting.md) -- The full symptom-to-topic map.
