# Live migrate a running VM between ROVS worker nodes
<!-- evidence: executed cluster=rovs-prod date=2026-09-17 -->
<!-- style: v1 danger=2 reason="a pod-network VM changes IP when it migrates and a drain with the default eviction strategy reboots VMs" -->

Move a running VM between ROVS worker nodes with KubeVirt live migration, and see which storage, eviction and network settings decide the result.

Live migration moves a running VirtualMachineInstance from one worker node to another while the VM stays online. The guest OS and its applications continue running throughout the process. Users connected to the VM experience no interruption (at most a brief network blip during the final switchover; a VM on the pod network measured a few seconds of unreachability, see [A VM on the pod network gets a new IP when it migrates](#a-vm-on-the-pod-network-gets-a-new-ip-when-it-migrates)).

Roughly equivalent to vMotion in vSphere (an approximate mapping for orientation, not an IBM statement). The mechanics are similar: memory pages are iteratively copied to the destination while the VM keeps running, then a final switchover moves execution to the new node.

![Diagram: a VM's virt-launcher pod on one worker copies its memory to a new pod on a second worker in the same zone, both using the same ReadWriteMany disk, with a ClusterIP Service in front.](images/41/live-migration.drawio.svg)

[Download the diagram](images/41/live-migration.drawio.svg) to edit it in draw.io.

The diagram shows two workers in the zone `eu-de-3`. The source worker, `...-00000167`, runs the pod `virt-launcher-scratch-w2c-vm-virt-mgmhn` for the VMI `scratch-w2c-vm-virt`, at the pod IP `172.17.1.220`. The target worker, `...-0000039f`, runs a new pod, `virt-launcher-scratch-w2c-vm-virt-qzjkk`, for the same VMI, at the pod IP `172.17.0.58`. The memory is copied from the source pod to the target pod in `PreCopy` mode, and the final switchover took about one second. Both pods use the same PVC, `scratch-w2c-vm-virt`, which is `ReadWriteMany` and `Block` on `ocs-storagecluster-ceph-rbd-virtualization`, so both nodes can use the disk at the same time. A ClusterIP Service that selects `vm.kubevirt.io/name` follows the VM: its endpoint moved to the new pod, and 4 of 229 probes failed, about 3.6 seconds. A localnet VM needs a floating VNI attachment, made with `ibmcloud ks vni attach baremetal --cluster-id`, which follows it to workers in the same zone. A pinned attachment, made with `--worker`, leaves it with no network on another worker. A migration goes through five phases: scheduling, target preparation, memory copy, final switchover and cleanup.

## Terms used in this tutorial

- **VMI** (VirtualMachineInstance): the running instance of a VM. Live migration moves a VMI between worker nodes.
- **VMIM** (VirtualMachineInstanceMigration): the object that records one migration and its phase.
- **virt-launcher pod**: the pod that runs the VM on a node. A migration starts a new one on the target node.
- **RWX** and **RWO**: ReadWriteMany and ReadWriteOnce, the access modes of a PVC. Only RWX lets the source and destination nodes use the VM's disk at the same time.
- **RBD**: the Ceph block storage mode that ODF offers. Two RBD storage classes appear on this page: `ocs-storagecluster-ceph-rbd-virtualization` and the generic `ocs-storagecluster-ceph-rbd`.
- **CephFS**: the ODF file storage class `ocs-storagecluster-cephfs`.
- **Eviction strategy**: the VM setting that decides what happens to it when its node is drained. `LiveMigrate` moves it, `None` shuts it down.
- **HyperConverged CR**: the cluster resource that carries a cluster-wide default for the eviction strategy and the migration settings.
- **VNI** (virtual network interface): the IBM Cloud network interface a localnet VM reaches the VPC through, by a VLAN attachment on a worker's carrier VNI.
- **CUDN** (ClusterUserDefinedNetwork): a network defined for VMs. This page mentions localnet and Layer 2 CUDNs.
- **Drain**: `oc adm drain`, which evicts every pod from a node, one call to the eviction API per pod.

## Next steps

- [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md): watch VM health and resource use after migrations.
- [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md): update the cluster and nodes while VMs keep running.

## Where these come from

IBM statements on this page come from [ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads) and [the ROVS limitations page](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations). Red Hat statements come from the [4.21 virtualization guide](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/nodes) and its [storage chapter](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/storage).
<!-- ev: where-these-come-from -->

Both RBD classes migrate, which contradicts a widely repeated claim about the generic class. A block with a `$` prompt and the command's output is a verbatim capture. A table or a sentence with no command summarises several runs. Where a statement rests only on documentation, the text says so.
<!-- ev: scope-note -->

## Use the virtualization storage class for every VM disk

Use **`ocs-storagecluster-ceph-rbd-virtualization`** for every VM disk. Do not use the generic `ocs-storagecluster-ceph-rbd` class. It sets no `mapOptions: krbd:rxbounce` and no `mounter: rbd`, and IBM has not validated it for virtual machine workloads.

The generic class does not stop a VM live migrating. A VM whose root disk was on the generic class migrated between workers as readily as one on the virtualization class. The generic class is also not `ReadWriteOnce`: volumes on it were provisioned `ReadWriteMany`/`Block` like any other, so access mode does not identify an affected VM either.

Audit by storage class name, or on the metric `kubevirt_ssp_vm_rbd_block_volume_without_rxbounce`. The exposure to audit for is guest data corruption under Windows I/O patterns, not a stranded VM at maintenance time.

IBM does state that virtual servers using RWO PVCs cannot live migrate. That is separate: an RWO disk on any class blocks migration, and either RBD class can be asked to produce one.

## Results on a live cluster {#measured-on-a-live-cluster}

<!-- ev: both-classes-migrate -->
These results come from a three-worker ROVS cluster (`mx3d.metal.64x512`, OpenShift 4.21, OpenShift Virtualization 4.21.16 / KubeVirt v1.7.4). Two Fedora 44 VMs were built, one on each RBD class, both `ReadWriteMany`/`Block`, both on the default pod network:

```
NAME                     STORAGECLASS                                 ACCESS MODES
scratch-w2c-vm-virt      ocs-storagecluster-ceph-rbd-virtualization   RWX
scratch-w2c-vm-generic   ocs-storagecluster-ceph-rbd                  RWX
```

The positive case was proved before migrating anything. Both VMs were `Running`, both had `AgentConnected=True`, and both answered a TCP connection on port 22 from a probe pod in the same namespace, sampled every 200 ms.

### Both classes migrate

```
$ oc get vmi -n scratch-w2c-mig -o custom-columns=\
NAME:.metadata.name,PHASE:.status.phase,NODE:.status.nodeName,\
LM:'.status.conditions[?(@.type=="LiveMigratable")].status',\
SLM:'.status.conditions[?(@.type=="StorageLiveMigratable")].status'
NAME                     PHASE     NODE            LM     SLM
scratch-w2c-vm-generic   Running   ...-00000167    True   True
scratch-w2c-vm-virt      Running   ...-00000167    True   True

$ virtctl migrate scratch-w2c-vm-virt -n scratch-w2c-mig
VM scratch-w2c-vm-virt was scheduled to migrate

$ virtctl migrate scratch-w2c-vm-generic -n scratch-w2c-mig
VM scratch-w2c-vm-generic was scheduled to migrate

$ oc get vmim -n scratch-w2c-mig
NAME                        PHASE       VMI
kubevirt-migrate-vm-c8nrh   Succeeded   scratch-w2c-vm-virt
kubevirt-migrate-vm-vs6cf   Succeeded   scratch-w2c-vm-generic
```

Both moved from worker `...-00000167` to worker `...-0000039f`. Both kept the same VMI UID and the same `creationTimestamp` across the move and never left `Running`, so neither guest rebooted. Afterwards both again answered on port 22 at their new addresses.

`ocs-storagecluster-ceph-rbd-virtualization` migrated "without extra configuration", as IBM says. So did the generic class. The generic class is the wrong class for a different reason: the exposure described in the previous section.

### What a migration reports

```
$ oc get vmi scratch-w2c-vm-virt -n scratch-w2c-mig -o jsonpath='{.status.migrationState}'
{
    "completed": true,
    "mode": "PreCopy",
    "startTimestamp": "2026-09-09T14:33:29Z",
    "endTimestamp":   "2026-09-09T14:33:30Z",
    "sourceNode": "kube-...-rovspoo-00000167",
    "targetNode": "kube-...-rovspoo-0000039f",
    "sourcePod": "virt-launcher-scratch-w2c-vm-virt-mgmhn",
    "targetPod": "virt-launcher-scratch-w2c-vm-virt-qzjkk",
    "targetNodeDomainDetected": true,
    "migrationConfiguration": {
        "allowAutoConverge": false,
        "allowPostCopy": false,
        "allowWorkloadDisruption": false,
        "bandwidthPerMigration": "0",
        "completionTimeoutPerGiB": 150,
        "parallelMigrationsPerCluster": 5,
        "parallelOutboundMigrationsPerNode": 2,
        "progressTimeout": 150
    }
}
```

A 2 GiB idle Fedora guest switched over in about one second, in `PreCopy` mode.

### A VM on the pod network gets a new IP when it migrates

<!-- ev: pod-ip-changes -->
Nothing in the migration status flags this. The VM in the pod-network test moved from `172.17.1.220` to `172.17.0.58`. The guest did not reboot and its in-guest configuration did not change. The virt-launcher pod on the target node is a new pod with a new pod IP, and with `masquerade` binding that pod IP is the VM's reachable address.

A probe holding the old address saw the VM disappear permanently. Measured through a ClusterIP Service selecting `vm.kubevirt.io/name`, the same migration cost four failed probes out of 229, roughly 3.6 seconds of unreachability while the Service endpoint was reprogrammed, after which it recovered on its own. That figure summarises one probe loop: a `curl` against the Service every 15 ms or so for the duration of the migration, counting non-2xx results. It is one migration of one guest.

The pod network is not a stable address for a VM. Put a Service in front of it, or give the VM an address that does not come from the pod network: a [localnet CUDN](23-cudn-localnet-networking.md) address from the VPC subnet, or a [Layer 2 CUDN](32-vm-on-layer2.md) overlay address. Those follow the VM. The pod IP does not.

### A CephFS disk migrates too {#cephfs-migrates}

<!-- ev: cephfs-migrates -->
A Fedora VM (1 core, 2 GiB, 30 Gi root disk) was cloned from the `fedora` DataSource onto `ocs-storagecluster-cephfs` with `ReadWriteMany` and `Filesystem` mode. The clone took a few minutes. The VMI reported `LiveMigratable=True` and `StorageLiveMigratable=True` before any migration. `virtctl migrate` was run three times on the same VM. The first two are shown here; the third is described after the output.

```
NAME                        PHASE       START                  END
kubevirt-migrate-vm-q6cpv   Succeeded   2026-10-20T05:28:42Z   2026-10-20T05:28:44Z
kubevirt-migrate-vm-hwr44   Succeeded   2026-10-20T05:29:08Z   2026-10-20T05:29:10Z
```

Each run moved the VM to the other worker and took about 2 seconds. The guest agent stayed connected. The third run, after a restart, was measured through a ClusterIP Service on port 22, sampled about every 0.7 s with a 0.5 s timeout: 6 failed samples out of 1465, between 27.7 s and 31.7 s into the probe, then it recovered on its own. That is one migration of one idle guest.

This page shows no run of a CephFS disk under write load during a migration, or of a Windows guest on CephFS.
<!-- ev: cephfs-migrates -->

## Storage requirements

The VM's PVC must use ReadWriteMany (RWX) access mode. During migration, both the source and destination nodes need simultaneous access to the VM's disk. Only RWX allows this.

On ROVS this is not something you configure. It is something you select. ODF creates a storage class specifically for virtual machines.

| StorageClass | Access mode | Volume mode | Live migration | Use for VMs? |
|---|---|---|---|---|
| **`ocs-storagecluster-ceph-rbd-virtualization`** | RWX Block (what CDI picks first) | Block | Yes, no extra configuration | Yes. Use this for all VM disks. |
| `ocs-storagecluster-ceph-rbd` | The same modes: the two RBD classes have identical CDI storage profiles | Block | Also yes, see [Results on a live cluster](#measured-on-a-live-cluster) | No. It has no `krbd:rxbounce` and no `mounter: rbd`, and IBM has not validated it for VM operations. See [35](35-vm-storage-with-odf.md#why-not-the-generic-class). |
| `ocs-storagecluster-cephfs` | ReadWriteMany | Filesystem | Yes, see [A CephFS disk migrates too](#cephfs-migrates) | Possible. In one lab run a CephFS disk gave about 25% fewer 4k random IOPS than an RBD Block disk (34,368 against 45,576 read IOPS), the same sequential read, and a lower queue-depth-1 read latency (p50 300 against 402 µs) <!-- ev: cephfs-fio --> |

Table: Storage classes for VM disks and their live migration behaviour

The only parameters that differ between the two RBD classes, read off the cluster:

```
$ for s in ocs-storagecluster-ceph-rbd ocs-storagecluster-ceph-rbd-virtualization; do
    oc get sc $s -o jsonpath='{.metadata.name}{"  mapOptions="}{.parameters.mapOptions}{"  mounter="}{.parameters.mounter}{"\n"}'
  done
ocs-storagecluster-ceph-rbd                 mapOptions=              mounter=
ocs-storagecluster-ceph-rbd-virtualization  mapOptions=krbd:rxbounce mounter=rbd
```

`imageFeatures` is identical on both (`layering,deep-flatten,exclusive-lock,object-map,fast-diff`).

IBM's wording is accurate: `ocs-storagecluster-ceph-rbd-virtualization` "is pre-configured with `ReadWriteMany` support through RBD block mode. Virtual servers that use this StorageClass can live migrate without extra configuration." Read it as a statement about that class, not as a claim that the other one cannot.

A PVC that is RWO cannot live migrate, because the volume cannot be mounted on the destination node while it is still attached to the source. That is a property of the PVC, not of the generic class. On a live ROVS cluster, VMs sat on the generic class with `ReadWriteMany` / `Block` PVCs and migrated off it. Auditing by access mode, by migration condition, or by attempting a migration returns a clean bill of health. Audit by class name.

Name the class explicitly on every VM disk rather than relying on any default:

```yaml
  dataVolumeTemplates:
  - metadata:
      name: my-vm-rootdisk
    spec:
      storage:
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
        accessModes:
          - ReadWriteMany
        volumeMode: Block
        resources:
          requests:
            storage: 30Gi
```

If you build a custom storage class for VMs, the PVCs it produces must have both `accessModes: [ReadWriteMany]` and `volumeMode: Block`. That is the only combination Ceph RBD supports for multi-node access. RWX on its own is not enough.

Roughly equivalent to shared storage in vSphere, such as VMFS on a shared SAN, vSAN or NFS (an approximate mapping for orientation, not an IBM statement). vMotion also requires shared storage. The trap on ROVS is not that one RBD class fails to behave like shared storage: both are shared storage, both hand out RWX/Block, and VMs migrate off both. Only the virtualization class is validated for VMs, and no vMotion-style check tells you which class you are on. Audit by class name.

### Find a VM's disks

`kubevirt.io/vm` is not a label that matches anything. A PVC created from a `dataVolumeTemplate` carries CDI's labels, not a `kubevirt.io/vm` label. `oc get pvc -l kubevirt.io/vm=my-vm` returns `No resources found` on a healthy VM, which reads as "this VM has no disks". The same is true of `oc get pods -l kubevirt.io/vm=...`; for pods the working selector is `vm.kubevirt.io/name`.

Find a VM's disks through the VM object instead:

```bash
# The claim names this VM actually uses
oc get vm my-vm -o jsonpath=\
'{range .spec.template.spec.volumes[*]}{.dataVolume.name}{.persistentVolumeClaim.claimName}{"\n"}{end}'

# Then check their access mode and class
oc get pvc $(oc get vm my-vm -o jsonpath='{.spec.template.spec.volumes[0].dataVolume.name}') \
  -o custom-columns=NAME:.metadata.name,SC:.spec.storageClassName,ACCESS:.status.accessModes,MODE:.spec.volumeMode
```

Captured against the two test VMs:

```
$ oc get pvc -n scratch-w2c-mig -o custom-columns=\
NAME:.metadata.name,SC:.spec.storageClassName,ACCESS:.status.accessModes,MODE:.spec.volumeMode
NAME                              SC                                           ACCESS            MODE
scratch-w2c-vm-generic-rootdisk   ocs-storagecluster-ceph-rbd                  [ReadWriteMany]   Block
scratch-w2c-vm-virt-rootdisk      ocs-storagecluster-ceph-rbd-virtualization   [ReadWriteMany]   Block
```

If that command shows `ReadWriteOnce`, the VM cannot be live migrated. Fixing it means creating a new disk on the correct class and copying the data, because access mode cannot be changed on an existing PVC.

## Zone and network requirements

### Same Zone Only

On ROVS, live migration works within a single zone only. There is no cross-zone equivalent of long-distance vMotion. Moving a VM to a worker in another zone requires a shutdown, and the VM restarts on the destination.

This page has no measurement of that restriction; it rests on IBM's documentation.
<!-- ev: single-zone-cluster -->

Every migration recorded on this page ran on a cluster whose three workers are all in `eu-de-3`:

```
$ oc get nodes -o jsonpath='{range .items[*]}{.metadata.labels.topology\.kubernetes\.io/zone}{"\n"}{end}' | sort -u
eu-de-3
```

A single-zone cluster cannot demonstrate a cross-zone migration failing, and it cannot demonstrate one succeeding either. The same-zone restriction is repeated here as documented behaviour and is unverified on this cluster. If your cluster spans zones, test it before you plan maintenance around it.

This has two consequences worth planning around:

- Do not spread a set of VMs across zones expecting them to be evacuated across that spread. A worker in `us-south-1` can only hand its VMs to other workers in `us-south-1`. See [44 -- Set CPU, memory, quotas and placement for ROVS VMs](44-resource-management.md) and [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md) for the placement guidance that follows from this.
- VNIs and their VLAN attachments are zone-scoped. A floating (cluster-scoped) VNI attachment follows a VM as it migrates, but only to workers within the same zone. It cannot float between zones.

IBM also recommends single-zone deployments for virtualisation workloads generally ([Planning your OpenShift Virtualization deployment](https://cloud.ibm.com/docs/openshift?topic=openshift-virt-plan)), because cross-zone storage replication adds latency to every VM write.

### Floating VNI Attachments for Localnet VMs

A VM on a localnet CUDN reaches the VPC through a VLAN attachment on a worker's carrier VNI. If that attachment is pinned to one worker (`ibmcloud ks vni attach baremetal --worker WORKER_ID`), the VM's network only exists on that worker. The VM will either fail to migrate or arrive on a node with no path to its subnet.

For a localnet VM that must live migrate, attach the VNI at cluster scope so it can float:

```bash
# Floating attachment -- follows the workload across workers in the same zone
ibmcloud ks vni attach baremetal --cluster-id CLUSTER_ID --vni VNI_ID --vlan VLAN_ID
```

VMs on a Layer 2 CUDN have no such requirement. The overlay exists on every node, so nothing needs to move with the VM. See [32 -- Create a VM on a Layer 2 CUDN overlay network on ROVS](32-vm-on-layer2.md). This page shows no run of either the localnet or the Layer 2 case.

IBM lists a known issue: the properties of a floating VNI attachment (floating IPs, infrastructure NAT, security groups) cannot be changed once attached. Detach, change the VNI, and reattach.

## Eviction Strategy

A VM's eviction strategy decides what happens to it when its node is drained: `LiveMigrate` moves it, `None` shuts it down.

### Read the cluster default first

Check what your cluster already sets before you write it into a VM spec. On ROVS the `HyperConverged` CR carries a cluster-wide default, and on the cluster used for this page that default was `LiveMigrate`:

```
$ oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.evictionStrategy}'
LiveMigrate
```

A VM created with no `evictionStrategy` at all inherits `LiveMigrate`. Neither test VM on this page set the field, and both came up with it:

```
$ oc get vm scratch-w2c-vm-virt -o jsonpath='{.spec.template.spec.evictionStrategy}'
                                    # empty -- not set on the VM
$ oc get vmi scratch-w2c-vm-virt -o jsonpath='{.spec.evictionStrategy}'
LiveMigrate                         # inherited from the HyperConverged CR
```

So the common warning that "a VM without `evictionStrategy` gets shut down on drain" does not hold on a cluster configured this way. The value depends on the cluster: a second ROVS cluster reported `None` (its version was not recorded) (see [A VM that sets no `evictionStrategy`](46-updates-and-maintenance.md#a-vm-that-sets-no-evictionstrategy)). Read the value rather than assuming either way.

Setting it explicitly on the VM makes the VM's behaviour independent of a cluster-level setting someone else owns:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: my-vm
spec:
  template:
    spec:
      evictionStrategy: LiveMigrate
      # ...
```

The four values and their effect on a drain:

| Value | Migratable VM | VM that cannot migrate |
|---|---|---|
| `None` | Shut down and recreated, about 15 s outage | Shut down |
| `LiveMigrate` | Live migrated, PreCopy, 2 s, no restart | Eviction refused. The drain blocks. |
| `LiveMigrateIfPossible` | Live migrated, no restart | Shut down and recreated. The drain completes. |
| `External` | Eviction blocked, `EvacuationNodeName` set for an external controller | Same |

Table: Effect of each evictionStrategy value on a node drain

<!-- ev: evictionstrategy-four-values -->
`External` is for `cluster-api-provider-kubevirt`. It is not a choice for an ordinary estate. There are exactly four values. Read them off your own cluster with `oc explain virtualmachineinstance.spec.evictionStrategy`.

### A VM that cannot migrate and carries LiveMigrate

Inheriting `LiveMigrate` is fine for a VM that can migrate. For one that cannot (an RWO volume, say), Red Hat warns it stalls maintenance rather than powering the VM off: such a VM can prevent a node from draining or block an infrastructure upgrade, because it is not evicted. The migration stays `Pending` or `Scheduling` until you shut the VM down manually.

Red Hat's fix is `LiveMigrateIfPossible`, which degrades to a shutdown instead of blocking: *"You must set the eviction strategy of non-migratable VMs to `LiveMigrateIfPossible`, which does not block an upgrade, or to `None`, for VMs that should not be migrated."* ([Configuring VM eviction strategy](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/nodes); the quoted sentence is in the source module [`virt-configuring-vm-eviction-strategy-cli.adoc`](https://github.com/openshift/openshift-docs/blob/enterprise-4.21/modules/virt-configuring-vm-eviction-strategy-cli.adoc), since the rendered chapter index does not show it.)

On ROVS the consequence held, by a different mechanism than Red Hat describes. Evicting the launcher pod of a non-migratable VM carrying `LiveMigrate` was denied outright by the `virt-launcher-eviction-interceptor.kubevirt.io` admission webhook, and no migration object was created at all. There was nothing left `Pending` or `Scheduling`, but the pod did not go and the drain could not empty the node. `LiveMigrateIfPossible` let the eviction through and shut the VM down cleanly. Full evidence is in [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md#what-eviction-actually-does-to-a-non-migratable-vm).
<!-- ev: rwo-livemigrate-blocks -->

With a VM on an RWO disk, KubeVirt refused the eviction and kept saying so:

```
Warning  Migrated  virtualmachineinstance/vm-rwo
EvictionStrategy is set but vmi is not migratable; cannot migrate VMI:
PVC vm-rwo-root is not shared, live migration requires ...
```

No migration object was created and the VM kept running. One VM that cannot migrate blocks every node drain when `LiveMigrate` is the cluster-wide value. On ROVS that matters more than elsewhere, because IBM drains your workers for its own updates and replacements, so a forgotten RWO disk blocks the platform's maintenance, not just yours.

With `LiveMigrateIfPossible`, maintenance completes. The same RWO VM was shut down and recreated on another node and the drain succeeded, while a migratable VM on the same setting live-migrated with its `VirtualMachineInstance` timestamp unchanged.

The cost is that the VMs which cannot migrate are the ones that take an outage, so know which they are:

```bash
oc get vmi -A -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,\
LM:'.status.conditions[?(@.type=="LiveMigratable")].status'
```

`LiveMigrateIfPossible` migrates a VM that can migrate and shuts down one that cannot, so it never blocks a drain (see the four-value table in [Read the cluster default first](#read-the-cluster-default-first)). For the VMs where a reboot is unacceptable, set `LiveMigrate` on that VM. The drain then blocks instead, which suits a VM whose owner has to be asked first.

## Set the eviction strategy default on day 1

You cannot choose the eviction strategy when you order the cluster.
<!-- ev: evictionstrategy-addon-option -->

Three checks agreed:

- `ibmcloud ks cluster addon options --addon openshift-virtualization` returns *"No add-on installation options are available for openshift-virtualization"*;
- the installed add-on reports `options: null`;
- `ibmcloud ks cluster create vpc-gen2` has no related flag; `--offering` selects ROVS itself.

The setting does stick once the cluster exists. Much of the virtualisation stack on ROVS is reconciled and reverts your edits; this field is not. Patched and watched for seven minutes, it held and propagated down to the `KubeVirt` CR on its own:

```bash
oc patch hyperconverged kubevirt-hyperconverged -n openshift-cnv --type=merge \
  -p '{"spec":{"evictionStrategy":"LiveMigrateIfPossible"}}'
```

Set it in your cluster build script immediately after the add-ons. Until someone runs it, a drain on that new cluster reboots VMs whose strategy is `None`, which was the default there.

The value is stamped onto the `VirtualMachineInstance` when it is created. If you change the cluster default, existing VMs keep the old one until they restart, and a restart issued too soon after the patch picks up the old value anyway. Confirm `oc get vmi <name> -o jsonpath='{.spec.evictionStrategy}'` before you conclude anything.

## A VM with eviction strategy None is rebooted by a drain

<!-- ev: drain-none-vs-livemigrate -->
A drain was run for real on a ROVS cluster whose default was `None`, draining the actual worker a running VM was on. The same VM, the same node, the same command: only `evictionStrategy` changed.

| `evictionStrategy` | Migration object | `VirtualMachineInstance` | Guest |
|---|---|---|---|
| `LiveMigrate` | `kubevirt-evacuation-...`, PreCopy, 2 s | Creation timestamp unchanged | Never stopped |
| `None` | None created at all | Recreated (new timestamp) | Rebooted, roughly 15 s down |

Table: Same VM and node drained under two eviction strategies

With `None` the `VirtualMachineInstance` went `Running`, then `Scheduling`, then `Running` on another node, with a new creation timestamp. That is not a migration. It is a kill and a restart, and the only reason the VM came back is `runStrategy: Always`.

Check what your cluster defaults to. `None` is the API default (the `HyperConverged` CRD declares it) and the ROVS add-on does not change it. So IBM is not choosing to reboot your VMs; it is not choosing anything, which has the same effect on you. The value depends on the cluster: the cluster measured above reported `None` untouched, while the cluster used earlier on this page reported `LiveMigrate` because it had been set. Chapter 46 explains the difference in [A VM that sets no `evictionStrategy`](46-updates-and-maintenance.md#a-vm-that-sets-no-evictionstrategy):

```bash
oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv \
  -o jsonpath='{.spec.evictionStrategy}{"\n"}'
# None
```

On a cluster whose default is `None`, a VM that is live-migratable (`LiveMigratable=True`, `StorageLiveMigratable=True`, on `ReadWriteMany` ODF storage) still gets rebooted by a node drain unless you set the strategy yourself. Nothing warns you. The drain succeeds, the VM comes back, and the only evidence is a changed timestamp and whatever your users noticed.

Set it per VM in `spec.template.spec.evictionStrategy`, or change the cluster default on the `HyperConverged` CR. On a cluster whose default is `None`, live migration on drain is a capability you do not get unless you set it.

Whole-drain timing with `LiveMigrate`, from `oc adm drain` to the VM running on another node, was 27 seconds, of which the migration itself was 2. The drain then completed normally.

ODF went `HEALTH_WARN` while its OSDs restarted on the drained node and returned to `HEALTH_OK` within about two minutes. Drain one worker at a time on a three-worker cluster, and wait for `HEALTH_OK` in between.

Roughly equivalent to the vSphere DRS automation levels (an approximate mapping for orientation, not an IBM statement): `LiveMigrate` to "Fully Automated", `None` to "Manual" or no DRS, and an unset value to the cluster-wide DRS default.

| Eviction strategy | Behaviour on node drain |
|---|---|
| `LiveMigrate` | The VM is live-migrated to another node. If it cannot migrate, Red Hat documents the drain blocking until you intervene. |
| `LiveMigrateIfPossible` | Migrated if it can be; otherwise shut down. Does not block a drain or an upgrade. |
| `None` | The VM is shut down. |
| Not set | Inherits `spec.evictionStrategy` from the `HyperConverged` CR. That was `LiveMigrate` on the cluster used for this page and `None` on an untouched second cluster. |

Table: Behaviour on node drain by eviction strategy

## Trigger a migration manually

### Using virtctl

```bash
# Start a live migration
virtctl migrate my-vm
```

`virtctl migrate` names the migration object for you.
<!-- ev: vmim-names -->

It does not create `my-vm-migration`. It creates a `VirtualMachineInstanceMigration` with a generated name, so any follow-up command that assumes a name you chose will not find it. This listing was captured after three manual migrations and one eviction-triggered one:

```
$ oc get vmim -n scratch-w2c-mig
NAME                        PHASE       VMI
kubevirt-evacuation-phqk9   Succeeded   scratch-w2c-vm-virt
kubevirt-migrate-vm-8bf7q   Succeeded   scratch-w2c-vm-virt
kubevirt-migrate-vm-c8nrh   Succeeded   scratch-w2c-vm-virt
kubevirt-migrate-vm-vs6cf   Succeeded   scratch-w2c-vm-generic
```

`kubevirt-migrate-vm-*` is a migration you asked for; `kubevirt-evacuation-*` is one KubeVirt started because something tried to evict the launcher pod. Create the CR yourself if you need a predictable name.

### Using a VirtualMachineInstanceMigration CR

You can also create a migration request as a Kubernetes resource:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachineInstanceMigration
metadata:
  name: my-vm-migration
spec:
  vmiName: my-vm
```

Apply it and watch the status:

```bash
# Apply the migration CR
oc apply -f migration.yaml

# Watch the migration status
oc get vmim my-vm-migration -w
```

## Migrate automatically during node maintenance

The most common trigger for live migration is node maintenance. When you need to patch, reboot, or decommission a worker node, you cordon and drain it. VMs with the `LiveMigrate` eviction strategy are automatically migrated to other nodes.

The `cordon` / `drain` / `uncordon` sequence is in the next block.

```bash
# Step 1: Mark the node as unschedulable (no new VMs will be placed here)
oc adm cordon worker-node-1

# Step 2: Drain the node (evict all pods, triggering live migration for VMs)
oc adm drain worker-node-1 --ignore-daemonsets --delete-emptydir-data

# Step 3: Perform your maintenance (reboot, patch, etc.)

# Step 4: Mark the node as schedulable again
oc adm uncordon worker-node-1
```

During the drain:

- VMs with an effective `evictionStrategy` of `LiveMigrate` are live-migrated to other available nodes.
- VMs with `None` are shut down. They restart on another node only if their `runStrategy` is `Always` or `RerunOnFailure`.
- Regular pods are evicted normally (terminated and rescheduled).

The block was run as written on a three-worker cluster, on a worker that held 13 VMs, 12 of them with `LiveMigrate` or `LiveMigrateIfPossible` and one with `None`. The drain finished in 3 minutes 23 seconds. The 12 live-migrated and kept their `VirtualMachineInstance` UIDs. The VM with `evictionStrategy: None` was recreated with a new UID. Draining a worker that also held an RWO VM with `LiveMigrate` did not finish: the drain printed `VMI rwo-vm is configured with an eviction strategy but is not live-migratable` for five minutes and exited with `global timeout reached: 5m0s`. The ODF health was `HEALTH_WARN` while the OSDs on the drained worker restarted and `HEALTH_OK` about two minutes after `oc adm uncordon`.
<!-- ev: drain-run -->

Roughly equivalent to putting an ESXi host into Maintenance Mode (an approximate mapping for orientation, not an IBM statement). With DRS fully automated, VMs are vMotioned off the host. Without DRS, VMs must be manually migrated or powered off.

### Testing the drain behaviour without draining a node

A drain is a blunt instrument on a shared cluster: it moves everybody's VMs, not just yours. You do not have to run one to find out what would happen to your VM, because a drain is only a loop of calls to the eviction API, one per pod. You can make that single call yourself, against your own virt-launcher pod.

```bash
POD=$(oc get pod -l vm.kubevirt.io/name=my-vm -o jsonpath='{.items[0].metadata.name}')

cat > evict.json <<EOF
{"apiVersion":"policy/v1","kind":"Eviction",
 "metadata":{"name":"$POD","namespace":"$(oc project -q)"}}
EOF

oc create --raw "/api/v1/namespaces/$(oc project -q)/pods/$POD/eviction" -f evict.json
```

On a VM that will live migrate, the eviction is refused, and the refusal is the success case:

```
Error from server: admission webhook "virt-launcher-eviction-interceptor.kubevirt.io"
denied the request: Eviction triggered evacuation of VMI "scratch-w2c-mig/scratch-w2c-vm-virt"
```

KubeVirt sets `status.evacuationNodeName` on the VMI, creates a `kubevirt-evacuation-*` migration, and clears the field when the VM has landed elsewhere:

```
$ oc get vmi scratch-w2c-vm-virt -o custom-columns=\
UID:.metadata.uid,PHASE:.status.phase,NODE:.status.nodeName,EVAC:.status.evacuationNodeName
UID                                    PHASE     NODE           EVAC
00000025-0000-4000-8000-000000000025   Running   ...-00000167   ...-00000167
00000025-0000-4000-8000-000000000025   Running   ...-0000039f   <none>
```

Same UID, still `Running`, different node. If you get that refusal, a drain would have moved the VM rather than stopping it.

There are three outcomes, and only the first two are good news:

| What the eviction call returns | What a drain would do to that VM |
|---|---|
| Denied: *"Eviction triggered evacuation of VMI ..."* | Live-migrate it to another node. No downtime. |
| Allowed (`"status":"Success","code":201`) | Power it off. It restarts elsewhere only if `runStrategy` says so. |
| Denied: *"... is configured with an eviction strategy but is not live-migratable"* | Nothing: it cannot evict the VM, and the drain does not finish. This is the non-migratable-plus-`LiveMigrate` case; see [46](46-updates-and-maintenance.md#what-eviction-actually-does-to-a-non-migratable-vm). |

Table: The three results of a single eviction call

Read the message, not just the fact of a refusal: two of the three outcomes in the table are refusals and they mean opposite things.

### On ROVS, IBM drives worker maintenance

You do not patch the host yourself. IBM applies fix packs to VPC bare metal workers by reload (`ibmcloud ks worker reload`), and ROVS ships the Node Maintenance Operator, which cordons and drains a node through a `NodeMaintenance` custom resource.

Either way, VMs whose effective `evictionStrategy` is `LiveMigrate` and whose disks are `ReadWriteMany`/`Block` move off the worker without downtime. VMs with eviction set to `None` are powered off. VMs on an RWO PVC that still carry `LiveMigrate` are neither migrated nor powered off: their eviction is refused and they stall the drain ([46](46-updates-and-maintenance.md#what-eviction-actually-does-to-a-non-migratable-vm)). The storage class name is not one of those conditions: a VM on the generic class migrates too. It is the wrong class for [other reasons](35-vm-storage-with-odf.md#why-not-the-generic-class). See [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md).

## The migration process

A live migration goes through several phases:

1. **Scheduling**: a target node is selected that has enough resources and access to the VM's storage and networks.
2. **Target preparation**: a new virt-launcher pod is started on the target node.
3. **Memory copy (iterative)**: memory pages are copied from source to destination. Pages that change during the copy (dirty pages) are re-copied in subsequent iterations.
4. **Final switchover**: the source VM is briefly paused, the remaining dirty pages are copied, and execution resumes on the destination node.
5. **Cleanup**: the source virt-launcher pod is terminated.

The total migration time depends on:

- The VM's memory size
- The memory dirty rate (how fast the VM writes to memory)
- Network bandwidth between nodes

### Monitor a migration

```bash
# List all migration objects
oc get vmim

# Watch a specific migration
oc get vmim -w

# Get detailed migration status
oc describe vmim my-vm-migration
```

The migration object shows the current phase, source node, target node, and any error conditions.

You can also check which node a VM is running on before and after migration:

```bash
# See which node the VMI is on
oc get vmi my-vm -o wide
```

## Migration limits and tuning

KubeVirt limits the number of concurrent migrations per node and per cluster to prevent network saturation. These are configured in the HyperConverged CR:

```bash
# View current migration configuration
oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.liveMigrationConfig}' | jq .
```

The values returned on a ROVS 4.21 cluster:

```json
{
  "allowAutoConverge": false,
  "allowPostCopy": false,
  "completionTimeoutPerGiB": 150,
  "parallelMigrationsPerCluster": 5,
  "parallelOutboundMigrationsPerNode": 2,
  "progressTimeout": 150
}
```

| Setting | Value on this cluster | Description |
|---|---|---|
| `parallelMigrationsPerCluster` | 5 | Max concurrent migrations cluster-wide |
| `parallelOutboundMigrationsPerNode` | 2 | Max outbound migrations from a single node |
| `bandwidthPerMigration` | not set (unlimited) | Bandwidth limit per migration |
| `completionTimeoutPerGiB` | 150s | Max time per GiB of memory before the migration is cancelled |
| `progressTimeout` | 150s | Cancel if no progress is made for this long |
| `allowAutoConverge` | `false` | Throttle the guest's vCPUs to force convergence on a busy VM |
| `allowPostCopy` | `false` | Switch to post-copy if pre-copy will not converge |

Table: Migration settings read from the HyperConverged CR

Do not quote a default you have not read.
<!-- ev: completion-timeout -->

`completionTimeoutPerGiB` is widely documented as `800`. On this cluster it was 150, more than five times tighter. A 64 GiB VM therefore has a budget of roughly 2.7 hours rather than 14. Read your own value before sizing a maintenance window around it. `allowAutoConverge` and `allowPostCopy` are both off, so a VM that dirties memory faster than the link can copy it will time out rather than being forced to converge.

## Troubleshoot failed migrations

Common reasons a migration can fail:

| Symptom | Likely cause | Fix |
|---|---|---|
| Migration fails immediately | The PVC is RWO. Any class can produce one: it is the PVC, not the class. Being on the generic RBD class is not the cause; that class migrates. | Move the disk to `ocs-storagecluster-ceph-rbd-virtualization` with RWX Block ([48](48-storage-migration.md)). Access mode cannot be changed in place. |
| Migration stuck in `Scheduling` | No suitable target node (resources, affinity rules), or every candidate node is in another zone | Check node capacity with `oc describe node`; confirm target workers are in the same zone as the source |
| Localnet VM migrates but loses connectivity | The VLAN attachment is pinned to the source worker | Reattach the VNI at cluster scope (`--cluster-id`) so it floats |
| Migration fails on a mixed worker pool | Destination worker exposes different CPU features from the source | Keep VMs that migrate within a pool of one bare metal flavour, or set a CPU model the whole pool supports |
| Migration fails with network error | Target node cannot reach storage network | Check ODF health and node network |
| Migration cancelled (timeout) | VM has high memory dirty rate, and `allowAutoConverge`/`allowPostCopy` are both `false` | Reduce guest workload, or raise `completionTimeoutPerGiB` (150 on this cluster, not 800) |
| VM migrates cleanly but clients cannot reach it afterwards | The VM is on the pod network; its pod IP changed on the move | Not a migration fault. Front the VM with a Service, or move it to a localnet or Layer 2 CUDN |
| Migration "succeeds" but you cannot tell whether the guest survived | You never established the VM was reachable to begin with | Prove the positive case first: `AgentConnected=True` and a real connection to the guest, before migrating |

Table: Failed migration symptoms, causes and fixes

Check the reason for a failure with:

```bash
# Check migration failure reason
oc describe vmim my-vm-migration

# Check events on the VMI
oc describe vmi my-vm
```

Live migration requires the destination host to offer at least the CPU features the guest is currently using. Worker pools built from a single `openshift-vs` bare metal flavour are homogeneous and safe. If you mix flavours in one cluster, a VM started on one flavour may be refused by a worker of another. Plan migration domains along flavour boundaries.

IBM publishes dedicated troubleshooting topics for this area. Start with **Live migration fails** and **Live migration is slow** in the OpenShift Virtualization Service troubleshooting section of `cloud.ibm.com/docs/openshift`.

## Clean up

The maintenance block cordons a node so that no new pods are placed on it. A completed drain leaves the node cordoned until you uncordon it. If the drain timed out, as in the RWO example, the node is also still cordoned. Check the node status:

```bash
oc get nodes
```

A cordoned node shows `SchedulingDisabled` in the `STATUS` column. Make it schedulable again:

```bash
oc adm uncordon worker-node-1
```

Delete the migration request from the `VirtualMachineInstanceMigration` example. A finished migration object has no further use:

```bash
oc delete vmim my-vm-migration
```

Delete the `evict.json` file that the eviction test wrote in your working directory:

```bash
rm evict.json
```

The `evictionStrategy` setting on `my-vm` and the `HyperConverged` patch are not removed. This chapter uses both as the way to keep the behaviour you want during drains.

## VMware comparison summary

Table: Approximate mapping from VMware concepts to ROVS, for orientation, not an IBM statement

| VMware concept | ROVS equivalent |
|---|---|
| vMotion | `virtctl migrate my-vm` / VirtualMachineInstanceMigration CR |
| Shared datastore requirement | RWX PVC on `ocs-storagecluster-ceph-rbd-virtualization` |
| DRS automation level | `evictionStrategy: LiveMigrate` vs `None` |
| ESXi maintenance mode | `oc adm cordon` + `oc adm drain` |
| Exit maintenance mode | `oc adm uncordon` |
| vMotion network | Cluster network (dedicated migration network can be configured) |
| Concurrent vMotion limits | `parallelMigrationsPerCluster` / `parallelOutboundMigrationsPerNode` |
| Long-distance vMotion between sites | No equivalent. Migration is same-zone only; crossing a zone means a shutdown. |
| EVC (Enhanced vMotion Compatibility) baseline | No equivalent control. Keep migration domains within one bare metal flavour. |


Red Hat says: *"A dedicated Multus network for live migration is highly recommended."* ([Red Hat: live migration requirements, source](https://github.com/openshift/openshift-docs/blob/main/modules/virt-live-migration-requirements.adoc), read 29 October 2026). The steps on this page do not set one up, and it was not tested on ROVS.
<!-- ev: migration-network-rh -->
## Summary

- Use `ocs-storagecluster-ceph-rbd-virtualization` on every VM disk. The generic class is not validated by IBM for VMs and has no `krbd:rxbounce` or `mounter: rbd`. It still migrates: it is a data-correctness problem, not an evacuation problem. Access mode, migration conditions and a test migration all clear it, so audit by class name.
- Read `spec.evictionStrategy` on the `HyperConverged` CR first. It was `LiveMigrate` on the cluster used for this page, where unset VMs inherited it, and `None` on an untouched second cluster. Set it on the VM anyway, to own the behaviour.
- `completionTimeoutPerGiB` was 150 on the test cluster, not the widely quoted 800. `allowAutoConverge` and `allowPostCopy` were both off.
- A pod-network VM changes IP when it migrates. The move is transparent to the guest but not to its clients. Use a Service, or a CUDN address.
- Live migration is same-zone only, from IBM's documentation.
- A drain moves VMs whose effective eviction strategy is `LiveMigrate`. Test your own VM with a single eviction API call instead of draining a shared node. The eviction path was run; the drain was not.
- Localnet VMs need a floating (cluster-scoped) VNI attachment to keep their network after a move. Layer 2 VMs need nothing extra, because the overlay already exists on every node. This page shows no run of either case.
<!-- ev: key-takeaways -->
