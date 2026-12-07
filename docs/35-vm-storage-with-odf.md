# Choose ODF storage classes for VM disks on ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-10-19 -->
<!-- style: v1 -->

Choose the storage class for VM disks on ROVS, and see how ODF stores, replicates and presents a disk to a VM, from the PVC to the failure domain.

By the end of this page you know which StorageClass to use for every VM disk and how to audit a cluster for the wrong one. You also know how ODF replicates a disk and what a lost copy does.

![Diagram: ODF on three bare metal workers, a block pool with three replicas, and what happens as copies are lost.](images/35/odf-replication.drawio.svg)

[Download the diagram](images/35/odf-replication.drawio.svg) to edit it in draw.io.

The diagram shows ODF on three bare metal workers. On the cluster checked it ran 3 MON pods, 12 OSD pods and 2 MGR pods. Each worker holds local NVMe drives with OSD pods. The block pool `ocs-storagecluster-cephblockpool` has 3 replicas, `min_size` 2 and the failure domain `host`. The diagram does not show which worker holds which replica, because the page does not say. In the diagram, four boxes show what happens as copies are lost. With 3 of 3 copies the pool is normal. With 2 of 3, I/O continues and Ceph re-replicates the missing copy. With 1 of 3, shown dashed, Ceph blocks I/O to the affected placement groups and VMs with data there hang. With 0 of 3, also dashed, those placement groups lose their data permanently.

## The series

- [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md): this page. What ODF is, which StorageClass to use for VM disks and why, how PVCs, DataVolumes and volume modes work, and how Ceph replicates a disk.
- [102 -- Add, expand and tune VM disks with ODF on ROVS](102-add-expand-and-tune-vm-disks-with-odf.md): adding and expanding a VM disk, performance, tuning ODF for VM workloads, custom StorageClasses, enabling ODF by CLI and monitoring.
- [103 -- Use File Storage for VPC for VM disks on ROVS](103-use-file-storage-for-vpc-for-vm-disks.md): the alternative to ODF: its storage classes, the IAM access its driver needs, and snapshots and clones.

OpenShift Data Foundation (ODF) provides storage for your VMs. This page explains how StorageClasses and PVCs work, and how data flows from the VM guest through QEMU and Ceph down to the physical NVMe drives.

The VMware comparisons on this page are an approximate mapping for orientation, not an IBM statement. Other teams' names in the captured output on this page are replaced with this series' example names (`web-vm-01`, `rhel9-vm-02`). Only the names changed; every other value is as captured.

## Terms used in this tutorial

- **ROVS**: OpenShift Virtualization Service on IBM Cloud.
- **ODF** (OpenShift Data Foundation): a Ceph-based software-defined storage platform that runs on your ROVS bare metal workers.
- **Ceph**: the distributed storage system that ODF is based on. ODF deploys its components as pods on your worker nodes.
- **NVMe**: the local solid-state drives in the bare metal workers. ODF pools them.
- **StorageClass**: a storage profile. It determines the Ceph pool, the replication policy and the volume characteristics.
- **PVC** (PersistentVolumeClaim): a request for storage. The PVC binds to a PersistentVolume (PV) that Ceph provisions dynamically.
- **CDI** (Containerized Data Importer): the component that creates a PVC for a DataVolume and fills it.
- **DataVolume**: an abstraction from CDI that simplifies getting data into a PVC.
- **RBD** (RADOS Block Device): the Ceph block storage that VM disks use.
- **RWO** (ReadWriteOnce): a PVC that pods on a single node can mount at a time.
- **RWX** (ReadWriteMany): a PVC that pods on multiple nodes can mount at the same time.
- **CRUSH map**: the Ceph map that determines how replicas are distributed.
- **Failure domain**: what "different" means for the CRUSH map when it places replicas on different nodes or zones.
- **rep3**: three-way replication, the ODF default.
- **`min_size`**: the minimum number of copies Ceph needs before it serves I/O.
- **CR** (custom resource): the Kubernetes object that this page reads and sets with `oc`, for example `CephBlockPool`.
- **CSI** (Container Storage Interface): the driver interface that handles the PVC-to-storage mapping.

## Where these come from

Unless a statement names a different source, every quoted IBM statement on this page is from [ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads). It covers the storage classes, the sizing figures, the `min_size` behaviour, the utilisation thresholds and the tuning guidance.

The `VMStorageClassWarning` runbook from Red Hat is cited where it is used.

## Storage on ROVS is chosen once, at cluster creation

On OpenShift Virtualization Service you select the storage option when you order the cluster, and **at least one of ODF or File Storage for VPC is mandatory**. You are not installing storage after the fact.

- **ODF** is pre-selected with **Plan: Advanced**, **Storage type: Local Storage**, and **Resource profile: Performance**. It consumes the local NVMe drives on your bare metal workers.
- **File Storage for VPC** is the alternative. See [File Storage for VPC](103-use-file-storage-for-vpc-for-vm-disks.md#file-storage-for-vpc-the-alternative-to-odf).
- **VPC Block Storage is not deployed or used on ROVS clusters at all.** If you are used to `ibmcloud-vpc-block-*` storage classes from a standard ROKS cluster, they are not part of this picture.
- Because ODF runs on **local** NVMe, IBM warns of data unavailability when a node fails. See [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md) for what actually happens and how many nodes you need.

Use **`ocs-storagecluster-ceph-rbd-virtualization`** for every VM disk.

## What ODF is

**OpenShift Data Foundation (ODF)** is a Ceph-based software-defined storage platform that runs on your ROVS bare metal workers. It pools the local NVMe drives from each worker node into a distributed storage system, providing block and file storage to the cluster.

**VMware comparison:** ODF is the equivalent of **vSAN**. Like vSAN, it takes local disks from each host and creates a shared storage pool that all hosts can access. The key difference is that ODF uses Ceph rather than a VMware proprietary stack. As with vSAN, the storage and the compute fail together.

## Ceph Components

ODF deploys several Ceph components as pods on your worker nodes.

### MON (Monitor)

- Maintains the cluster map and tracks the health of the storage cluster.
- Runs as a quorum of 3 (or 5) pods for high availability.
- **VMware comparison:** Similar to the vSAN witness/quorum function.

### OSD (Object Storage Daemon)

- Stores the actual data on local NVMe drives.
- One OSD pod per NVMe device, typically multiple per worker node.
- Handles data replication, recovery, and rebalancing.
- **VMware comparison:** Similar to a disk group in vSAN.

### MGR (Manager)

- Provides the Ceph control plane: monitoring, metrics, orchestration.
- Runs as a deployment with a standby for failover.
- **VMware comparison:** Similar to vSAN health and performance management.

### MDS (Metadata Server)

- Manages metadata for CephFS (file storage).
- Only active when CephFS is in use.
- Not involved in block storage (RBD) operations.

### List the Ceph pods

These commands list the pods of the three components that block storage uses:

```bash
# View ODF components
oc get pods -n openshift-storage -l app=rook-ceph-mon
oc get pods -n openshift-storage -l app=rook-ceph-osd
oc get pods -n openshift-storage -l app=rook-ceph-mgr
```

Those commands returned 3 MON pods, 12 OSD pods and 2 MGR pods across three bare metal workers.
<!-- ev: odf-pod-counts -->

### There is no toolbox pod, so there is no `ceph` CLI

Most ODF documentation reaches for the toolbox pod, as in `oc rsh -n openshift-storage $(oc get pod -l app=rook-ceph-tools -o name) ceph status`, for health, CRUSH map, pool detail, `ceph df` and `ceph osd perf`. On ROVS that pod did not exist:
<!-- ev: no-toolbox-pod -->

```
$ oc get pods -n openshift-storage -l app=rook-ceph-tools
No resources found in openshift-storage namespace.

$ oc get ocsinitialization -n openshift-storage -o jsonpath='{.items[0].spec}'
{}
```

The toolbox is created by setting `enableCephTools: true` on the `OCSInitialization` CR. On ROVS that object is part of the IBM-managed storage deployment and the field was unset. Every `ceph`-command example in this series and elsewhere is therefore unavailable to you unless IBM enables it. Do not plan a runbook around them.

What you do have covers most of what people use the toolbox for:

```bash
# Pool replication, min_size and failure domain -- declaratively, from the CR
oc get cephblockpool -n openshift-storage \
  -o custom-columns='NAME:.metadata.name,FD:.spec.failureDomain,SIZE:.spec.replicated.size'

# Cluster health, capacity and per-OSD latency
oc get cephcluster -n openshift-storage
# Console: Storage > Data Foundation, and the Ceph dashboards under Observe > Dashboards
```

On this cluster the pool query returned:
<!-- ev: cephblockpool-failure-domain -->

```
NAME                               FD     SIZE
builtin-mgr                        host   3
ocs-storagecluster-cephblockpool   host   3
```

## StorageClasses

StorageClasses define different storage profiles. They determine the Ceph pool, replication policy, and volume characteristics. ODF provides several StorageClasses out of the box.

### Available StorageClasses

List them with:

```bash
oc get storageclass
```

Table: The ODF StorageClasses and the use of each

| StorageClass | Type | Access modes offered | Use Case |
|---|---|---|---|
| **`ocs-storagecluster-ceph-rbd-virtualization`** | Block (RBD) | RWX Block, RWO Block, RWO Filesystem | **All VM disks.** Pre-configured for virtualisation. |
| `ocs-storagecluster-ceph-rbd` | Block (RBD) | RWX Block, RWO Block, RWO Filesystem | Container workloads. **Not** VM disks. |
| `ocs-storagecluster-cephfs` | File (CephFS) | ReadWriteMany | Shared filesystems for container workloads. |

The two RBD classes offer the **same** access modes. Their CDI storage profiles were byte-identical for both classes:
<!-- ev: storage-profiles-identical -->

```
$ oc get storageprofile <either RBD class> -o jsonpath='{.status.claimPropertySets}'
[{"accessModes":["ReadWriteMany"],"volumeMode":"Block"},
 {"accessModes":["ReadWriteOnce"],"volumeMode":"Block"},
 {"accessModes":["ReadWriteOnce"],"volumeMode":"Filesystem"}]

$ oc get storageprofile <either RBD class> -o jsonpath='{.status.cloneStrategy} {.status.dataImportCronSourceFormat}'
csi-clone snapshot
```

Access mode is not what separates the two classes. That matters a great deal for how you audit an existing estate, as the next sections show.

### Which StorageClass for VMs?

**Use `ocs-storagecluster-ceph-rbd-virtualization` for every VM disk.** IBM's wording ([ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads)): the `-virtualization` class is *"Tuned for disk I/O patterns such as random reads, writes, and sustained throughput"* and *"Validated for virtualization lifecycle operations such as start, stop, live migration, and snapshots."* The generic class is *"Optimized for containerized workloads"*, *"Not explicitly validated for virtual machine workload operations"*, and *"Supported, but not recommended for VM disks."*

The two RBD classes differ in ways that matter to VMs:

Table: How the virtualization and generic RBD classes differ

| Aspect | `...-ceph-rbd-virtualization` | `...-ceph-rbd` (generic) |
|---|---|---|
| Ceph pool | `ocs-storagecluster-cephblockpool` | The same pool |
| Access modes offered | RWX Block, RWO Block, RWO Filesystem | **Identical** |
| Kernel RBD mapping | `mapOptions: krbd:rxbounce`, `mounter: rbd` | Neither set |
| Workload tuning | VM disk access patterns: random I/O, sustained reads and writes | Containerised workloads |
| VM lifecycle operations | Validated for VM start, stop, live migration and snapshots | Not validated for VM operations |
| Supportability | Recommended for production virtualisation | Supported, but not recommended for VM disks |

Custom Ceph pools and custom classes are covered under [Custom StorageClasses](102-add-expand-and-tune-vm-disks-with-odf.md#custom-storageclasses-when-you-really-need-one).

The VMware comparison for this topic is in the table.

Table: VMware storage terms and their ODF equivalents (StorageClass)

| VMware | ODF Equivalent |
|---|---|
| SPBM storage policy | StorageClass |
| vSAN policy for VMs | **`ocs-storagecluster-ceph-rbd-virtualization`** |
| Default policy for non-VM workloads | `ocs-storagecluster-ceph-rbd` |
| NFS datastore (shared filesystem) | `ocs-storagecluster-cephfs` |

## Why the generic class must not be used for VMs {#why-not-the-generic-class}

Two reasons, and **neither of them is access mode**.

### The generic class has no `krbd:rxbounce`

VM I/O patterns need `krbd:rxbounce`. It is the only functional difference between the two classes on a live ROVS cluster: `ocs-storagecluster-ceph-rbd-virtualization` sets `mapOptions: krbd:rxbounce` and `mounter: rbd`; the generic class sets neither. Everything else (provisioner, Ceph pool, image features, reclaim policy, binding mode) is identical.

That option is not cosmetic. OpenShift Virtualization ships an alert about its absence, and the alert text is on your cluster:

```bash
# The alert is SSP's, so it lives in prometheus-k8s-rules-cnv, not KubeVirt's own rule set
oc get prometheusrule prometheus-k8s-rules-cnv -n openshift-cnv \
  -o yaml | grep -A8 VMStorageClassWarning
```

> *"When running Windows VMs using ODF storage with 'rbd' mounter or 'rbd.csi.ceph.com provisioner', VMs may cause reports of bad crc/signature errors due to certain I/O patterns. Cluster performance can be severely degraded if the number of re-transmissions due to crc errors causes network saturation."*

The problem is not a slow VM. It is a cluster-wide network problem caused by CRC retransmissions.

The alert text names **Windows** guests specifically, and the metric behind it counts every VM regardless of guest OS. Set `rxbounce` on any class carrying VM disks; do not reason about which guests are exempt.

### IBM has not validated the generic class for VM operations

IBM has not validated the generic class for VM operations, so it is not the class support will accept. IBM's own words ([ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads)) are *"Not explicitly validated for virtual machine workload operations"* and *"Supported, but not recommended for VM disks."* That is the binding constraint on a managed offering, and it does not soften just because a VM appears to work.

### Access mode does not find these VMs

Do not audit by access mode.

IBM's page states *"The generic `ocs-storagecluster-ceph-rbd` StorageClass uses the ReadWriteOnce access mode by default. Virtual servers that use RWO PVCs cannot perform live migration."* The **second** sentence is true of any RWO PVC. The **first** does not describe how PVCs actually get created on this class.

Both classes' CDI storage profiles were byte-identical and both listed `[RWX, Block]` **first**, so anything that asks for `Auto` gets RWX Block on either class. Fourteen VMs sat on the generic class, and every one of their disks was `ReadWriteMany` / `Block`:
<!-- ev: generic-class-rwx-block -->

```
$ oc get pvc -A -o custom-columns='NAME:.metadata.name,SC:.spec.storageClassName,\
AM:.spec.accessModes,MODE:.spec.volumeMode'

wave-0-pilot-web-vm-01-plan-vm-1141-5p799     ocs-storagecluster-ceph-rbd   [ReadWriteMany]   Block
wave-0-pilot-rhel9-vm-02-plan-vm-1060-vw4ww   ocs-storagecluster-ceph-rbd   [ReadWriteMany]   Block
```

An audit that filters on `RWO` clears every one of them. They are the VMs most at risk, and an access-mode check does not show them.

## How to audit for it

Run two checks. Run both.

### By storage class name

The class name is the definitive test, because the class name *is* the constraint:

```bash
# Every PVC on the cluster that is not on the virtualization class
oc get pvc -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,\
SC:.spec.storageClassName,AM:.spec.accessModes,MODE:.spec.volumeMode' \
  | grep -v ocs-storagecluster-ceph-rbd-virtualization
```

Then cross-reference the VM that owns each one:

```bash
oc get vm -A -o jsonpath='{range .items[*]}{.metadata.namespace}{"/"}{.metadata.name}{"\t"}{range .spec.template.spec.volumes[*]}{.dataVolume.name}{.persistentVolumeClaim.claimName}{" "}{end}{"\n"}{end}'
```

### By metric

OpenShift Virtualization's SSP operator already does this work for you and exports one series per VM:

```
kubevirt_ssp_vm_rbd_block_volume_without_rxbounce == 1
```

Run it in the console under **Observe** > **Metrics**. A value of `1` means that VM has an RBD block volume on a class with no `rxbounce`. On the live ROVS cluster the query returned **14** VMs across two namespaces, and each one matched a PVC that the storage-class query also flagged.
<!-- ev: metric-fourteen-vms -->

### Query the metric, not the alert

The shipped alert under-reports. `VMStorageClassWarning` is built on this metric but multiplies it by `kubevirt_vmi_info{guest_os_name="Microsoft Windows"}`, so it fires only for **Windows** VMs. A Linux VM on the generic class raises no alert at all. The alert is also a `severity: warning` with `operator_health_impact: none`, so it will not page anyone. Treat it as a floor, not as coverage.

### Red Hat scopes the symptom to Windows and the remedy to every VM

Red Hat does not state either way whether a **Linux** guest on a class without `krbd:rxbounce` suffers the same CRC errors. What its shipped [`VMStorageClassWarning` runbook](https://github.com/openshift/runbooks/blob/master/alerts/openshift-virtualization-operator/VMStorageClassWarning.md) for this alert says, verbatim, splits in two.

The problem, Windows-scoped:

> "When running VMs using ODF storage with 'rbd' mounter or 'rbd.csi.ceph.com' provisioner,
> Windows VMs may cause reports of bad crc/signature errors due to certain I/O patterns."

The mitigation, from the same [runbook](https://github.com/openshift/runbooks/blob/master/alerts/openshift-virtualization-operator/VMStorageClassWarning.md), not scoped to any guest:

> "It is recommended to create a dedicated StorageClass with "krbd:rxbounce" map option for the
> disks of virtual machines, to use a bounce buffer when receiving data. ... A bounce buffer is
> required if the stability of the destination buffer cannot be guaranteed."

The second sentence is the load-bearing one, and it is about buffer stability, not about the operating system writing to it. No Red Hat source says a Linux guest is safe without the option. The only dedicated article, *"Optimizing ODF PersistentVolumes for Windows VMs"* (`access.redhat.com/articles/6978371`), is behind the subscriber wall, so its title is evidence of scope and nothing more.

`rxbounce`, `mapOptions` and `krbd` appear **nowhere** in the OpenShift 4.21 documentation source, so the runbook is the whole of the published guidance.

Set `rxbounce` on every class carrying VM disks, which is what Red Hat's own mitigation says. Neither the alert nor its runbook says whether a Linux guest produces the errors. The runbook also confirms the trap that this page warns about: *"changing the used storage class will not have any impact on existing PVCs/VMs"*.

### If you already have VMs on the generic class

You do not have to rebuild them, and you do not have to stop them. [48 -- Migrate running VM disks between storage classes on ROVS](48-storage-migration.md) moves a **running** VM's disks onto the correct class.

### The platform does not stop you, and a VM on it live migrated in the test

A running VM on the generic class, with an RWX Block PVC, reported `LiveMigratable=True` and `StorageLiveMigratable=True`. These are the same conditions as a VM on the correct class. Nothing warns you, nothing blocks you, and no condition goes false.

A CentOS Stream 9 VM whose only disk was an RWX Block PVC on `ocs-storagecluster-ceph-rbd` was live migrated with `virtctl migrate`. It succeeded, moving between two workers in the same zone:
<!-- ev: generic-class-live-migrates -->

```
$ virtctl migrate wrongclass-a -n scratch-w2a-storage
VM wrongclass-a was scheduled to migrate

$ oc get vmim -n scratch-w2a-storage
NAME                        PHASE       VMI
kubevirt-migrate-vm-pj4v7   Succeeded   wrongclass-a
```

IBM's *"virtual servers that use RWO PVCs cannot perform live migration"* therefore describes **RWO PVCs**, not this class. The binding constraint on the generic class is the missing `krbd:rxbounce` and IBM's supportability position. Nothing about evacuation is involved. That is why this has to be audited rather than waited for: the platform gives you no signal at all.

## PersistentVolumeClaims (PVCs)

A **PVC** is a request for storage. When you create a VM with a DataVolume, CDI creates a PVC on your behalf. The PVC binds to a PersistentVolume (PV) that Ceph provisions dynamically.

```bash
# List PVCs in your project
oc get pvc -n my-project

# Describe a VM's PVC
oc describe pvc my-first-vm -n my-project
```

A VM PVC created by the manifest in [30 -- Create your first VM on ROVS with the console and oc](30-your-first-vm.md) looked like this:
<!-- ev: first-vm-pvc -->

```
$ oc get pvc my-first-vm -n my-project
NAME          STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS
my-first-vm   Bound    pvc-00000020-0000-4000-8000-000000000020   30Gi       RWX            ocs-storagecluster-ceph-rbd-virtualization
```

If a VM's PVC shows `RWO`, that VM cannot live migrate. An RWO volume cannot be mounted on the destination node while it is still attached to the source. It does **not** follow that the VM is on the generic RBD class, or that an RWX PVC is on the right one: both RBD classes offer RWX Block, and on the live cluster VMs on the generic class had RWX Block PVCs. Check the class name, not the access mode ([How to audit for it](#how-to-audit-for-it)).

**Access mode and storage class cannot be changed on an existing PVC.** The disk has to be recreated on the correct class and the data copied across.

You do not have to do that by hand, and you do not have to stop the VM to do it. [48 -- Migrate running VM disks between storage classes on ROVS](48-storage-migration.md) covers the supported route, the Storage vMotion equivalent, along with the offline alternatives for a VM that cannot be migrated live.

**VMware comparison:** A PVC is the equivalent of a **VMDK file**. It is the VM's virtual disk. The PV it binds to is like the underlying datastore extent that holds the VMDK.

## DataVolumes

A **DataVolume** is an abstraction from the Containerized Data Importer (CDI) that simplifies the process of getting data into a PVC. When you define `dataVolumeTemplates` in a VirtualMachine CR, CDI:

1. Creates a PVC with the specified StorageClass and size.
2. Spins up an importer pod that clones the golden image into the PVC.
3. Reports progress through the DataVolume's status.
4. Marks the DataVolume as `Succeeded` when the import is complete.

```bash
# Watch DataVolume progress
oc get dv -n my-project -w

# Check import progress
oc describe dv my-first-vm -n my-project | grep -A5 "Status:"
```

### Specifying a StorageClass

A DataVolume that omits `storageClassName` uses the **virt default**. That is the class annotated `storageclass.kubevirt.io/is-default-virt-class`, which on ROVS is `ocs-storagecluster-ceph-rbd-virtualization`, not the cluster default. Name it anyway; the annotation is not yours to rely on, and a plain PVC resolves differently. To use a specific class:

```yaml
dataVolumeTemplates:
- metadata:
    name: my-vm
  spec:
    sourceRef:
      kind: DataSource
      name: centos-stream9
      namespace: openshift-virtualization-os-images
    storage:
      storageClassName: ocs-storagecluster-ceph-rbd-virtualization
      resources:
        requests:
          storage: 30Gi
```

## Block vs Filesystem Volume Mode

PVCs can be provisioned in two modes.

### Block Mode

```yaml
storage:
  volumeMode: Block
```

- The PVC is presented as a raw block device to the pod.
- No filesystem between QEMU and the device.
- This is the default for `ocs-storagecluster-ceph-rbd-virtualization`.

### Filesystem Mode

```yaml
storage:
  volumeMode: Filesystem
```

- The PVC is mounted as a formatted directory.
- QEMU writes to an image file inside the directory.
- One more layer between the guest and Ceph. Measured on one lab VM, it still gave more random IOPS than Block ([figures in 78](78-odf-storage-performance.md#block-or-filesystem-and-what-to-expect)).
- Required for some use cases (for example, CephFS-backed volumes are always Filesystem mode).

To measure the difference on your own cluster rather than take it on trust, see [78 -- Measure and tune ODF storage performance for ROVS VM disks](78-odf-storage-performance.md#block-or-filesystem-and-what-to-expect).

**Use Block mode for VM disks on this class, but not for speed.** It is the class default, and RWX Block is the combination that lets a VM live migrate. In one lab run (20 GiB disks on the same class, three runs each, a 4-vCPU Fedora VM) the Filesystem disk gave 63,110 read IOPS on a 4k random 70/30 job against 47,411 for Block, with slightly worse queue-depth-1 latency. The full figures and what was not tested are in [78](78-odf-storage-performance.md#block-or-filesystem-and-what-to-expect). <!-- ev: block-vs-filesystem-measured -->

**VMware comparison:** Block mode is like a **thick-provisioned eagerzeroedthick VMDK**: the VM writes directly to the storage. Filesystem mode is more like a VMDK stored on an NFS datastore: there is an additional layer between the VM and the storage.

## The I/O Path

Understanding how I/O flows from the VM guest to the physical disk helps with performance troubleshooting.

![Diagram: seven steps from a VM guest write to the NVMe drive: VirtIO, QEMU, RBD client, Ceph CSI driver and Ceph OSD.](images/35/vm-io-path.drawio.svg)

[Download the diagram](images/35/vm-io-path.drawio.svg) to edit it in draw.io.

The diagram shows seven boxes in two rows, joined by numbered arrows: the first three inside the virt-launcher pod, the last four in ODF on the worker. The VM guest writes to `/dev/vda`. The VirtIO driver is the paravirtual disk driver in the guest. QEMU, inside the virt-launcher pod, translates guest I/O to host I/O. The RBD client, a kernel module or librbd, is the Ceph block device client. The Ceph CSI driver maps the PVC to a Ceph RBD image. The Ceph OSD writes to local NVMe and replicates to other OSDs. The NVMe drive is the physical storage.

Step by step:

1. **VM Guest**: The application inside the VM writes to a virtual disk (for example, `/dev/vda`).
2. **VirtIO Driver**: The paravirtual driver in the guest efficiently passes I/O requests to QEMU.
3. **QEMU**: Running inside the virt-launcher pod, QEMU translates the guest I/O into host-level I/O against the RBD block device.
4. **RBD**: The Ceph RBD (RADOS Block Device) client maps the PVC to a Ceph image and sends I/O operations to the appropriate OSD.
5. **Ceph CSI**: The Container Storage Interface driver handles the PVC-to-RBD mapping.
6. **Ceph OSD**: The OSD writes data to the local NVMe drive and replicates it to other OSDs according to the replication policy.
7. **NVMe**: The physical drive stores the data.

**VMware comparison:** The equivalent path in VMware is: VM Guest -> PVSCSI driver -> VMkernel -> vSAN/VMFS -> Physical disk. The number of layers is similar; the key difference is that Ceph replication happens at the OSD level rather than at the VMkernel level.

## RWO vs RWX

The access mode of a PVC determines how many nodes can mount it simultaneously.

### RWO (ReadWriteOnce)

- The PVC can be mounted by pods on a single node at a time.
- Offered by both RBD classes and by `localblock`. It is **not** a property of the generic class. See [Why the generic class must not be used for VMs](#why-not-the-generic-class).
- **Not suitable for VM disks.** A VM on an RWO PVC cannot live migrate, so it cannot be evacuated when IBM maintains the worker underneath it.

### RWX (ReadWriteMany)

- The PVC can be mounted by pods on multiple nodes simultaneously.
- **Required for live migration**: the disk must be accessible from both the source and destination node during the migration.
- It is what CDI picks first from either RBD class's storage profile, and it is also available from `ocs-storagecluster-cephfs`. Getting RWX therefore tells you nothing about which RBD class you are on.

If you build a **custom** class for VMs, its PVCs need **both** `accessModes: [ReadWriteMany]` **and** `volumeMode: Block`. That is the only combination Ceph RBD supports for multi-node access; RWX on a Filesystem-mode RBD volume is not it.

Name both in the DataVolume, so the order of the storage profile's property sets does not decide:

```yaml
dataVolumeTemplates:
- metadata:
    name: my-vm
  spec:
    sourceRef:
      kind: DataSource
      name: centos-stream9
      namespace: openshift-virtualization-os-images
    storage:
      storageClassName: ocs-storagecluster-ceph-rbd-virtualization
      accessModes:
      - ReadWriteMany
      volumeMode: Block
      resources:
        requests:
          storage: 30Gi
```

The VMware comparison for this topic is in the table.

Table: VMware disk placement and its PVC access-mode equivalent

| VMware | ODF Equivalent |
|---|---|
| VMDK on shared datastore (vMotion capable) | PVC with RWX access mode |
| VMDK on local datastore (no vMotion) | PVC with RWO access mode |

## Ceph Replication and Failure Domains

Ceph replicates data across OSDs for durability. ODF's default is **three-way replication (rep3)**: every block is stored on three different OSDs on three different nodes, so it survives up to two simultaneous disk or node failures.

The **CRUSH map** determines how replicas are distributed. The **failure domain** decides what "different" means:

Table: Failure domain by cluster topology

| Cluster topology | Failure domain | What it means |
|---|---|---|
| Single zone | `host` | The three copies land on three different worker nodes in that zone. |
| Multiple zones | `zone` | The three copies land in three different zones, so every write crosses a zone boundary. The cluster must then grow in multiples of three zones' worth of nodes. |

### The failure domain is fixed at deployment

The failure domain, and whether flexible scaling is enabled, are **determined automatically when the storage cluster is first deployed and cannot be changed afterwards**. On ROVS that means the zone layout you choose when ordering the cluster fixes your storage topology for the life of the cluster. Changing it later means rebuilding.

IBM recommends **single-zone deployments for virtualisation workloads** ([Planning your OpenShift Virtualization deployment](https://cloud.ibm.com/docs/openshift?topic=openshift-virt-plan)) because they minimise storage latency; cross-zone replication can affect VM performance. Live migration is also same-zone only. Multi-zone is a deliberate disaster-recovery choice with a real cost, not a free availability upgrade.

### Rack labels and multiples of three

You will also find advice that ROKS assigns worker nodes round-robin across three Ceph **racks** (`rack0`, `rack1`, `rack2`), and to scale in **multiples of three** to keep them balanced. That does not describe this ROVS cluster:

```
$ oc get nodes -l node-role.kubernetes.io/worker= \
    -o custom-columns='NAME:.metadata.name,RACK:.metadata.labels.topology\.kubernetes\.io/rack'
NAME                                                     RACK
kube-...-00000167                                        <none>
kube-...-000002a1                                        <none>
kube-...-0000039f                                        <none>

$ oc get storagecluster -n openshift-storage \
    -o jsonpath='{.items[0].status.failureDomain}  flexibleScaling={.items[0].spec.flexibleScaling}'
host  flexibleScaling=true
```

No rack label was set on any worker, the failure domain was `host`, and **flexible scaling was enabled**. That is the ODF mode that exists so that you do not have to add nodes in threes.
<!-- ev: no-rack-labels -->

Check your own cluster before you size a scale-out on the multiples-of-three rule; on a flexible-scaling, `host`-domain deployment it does not apply.

IBM's multiples-of-three rule applies to **multi-zone clusters only**. It warns that with four nodes *"one zone gets 2 nodes while the others get 1 each, resulting in uneven OSD weight distribution... and partially idle OSDs"*. For a single-zone cluster it says the opposite: *"You can start with 3 nodes and add nodes one at a time."* ([ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads))

### `min_size` -- what happens when copies are lost

Ceph will not serve I/O from fewer copies than `min_size`. **ODF sets `min_size=2` for rep3 pools by default.**

Table: Behaviour by number of copies available

| Copies available | Behaviour |
|---|---|
| 3 of 3 | Normal. |
| 2 of 3 | I/O continues; Ceph re-replicates the missing copy in the background. |
| 1 of 3 | **Ceph blocks all I/O to the affected placement groups.** VMs with data there hang; they do not fail over. |
| 0 of 3 | Permanent data loss for those placement groups. |

This is why three nodes is a lab configuration. One node in maintenance plus one failure leaves a single copy, and I/O blocks. **IBM's guidance ([ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads)) for production clusters running rep3 is to start with six nodes.** The full reasoning, and the impact on your HA design, is in [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md).

To read the replication size and failure domain from the CR rather than from the `ceph` CLI:

```bash
# Per-pool replication size and failure domain, from the CR rather than the ceph CLI
# -- there is no toolbox pod on ROVS, see the warning under Ceph Components
oc get cephblockpool -n openshift-storage \
  -o custom-columns='NAME:.metadata.name,FD:.spec.failureDomain,SIZE:.spec.replicated.size'

# Failure domain and whether flexible scaling is on
oc get storagecluster -n openshift-storage \
  -o jsonpath='{.items[0].status.failureDomain}{"  flexibleScaling="}{.items[0].spec.flexibleScaling}{"\n"}'
```

IBM's guidance ([ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads)) is to keep cluster utilisation under about **70%** in normal operation. ODF raises `CephOSDNearFull` at 75% on any OSD. At 85% Ceph sets the `nearfull` flag, at 90% it stops backfill and recovery to that OSD, and at 95% it marks the OSD full, **blocks all writes** and reports `HEALTH_ERR`. The headroom is not spare capacity; it is what recovery uses when a node goes away.

The VMware comparison for this topic is in the table.

Table: VMware vSAN terms and their Ceph/ODF equivalents

| VMware vSAN | Ceph/ODF |
|---|---|
| RAID-1 FTT=1 | Replication factor 2 (rep2), not created by default on ROKS |
| RAID-1 FTT=2 | **Replication factor 3 (rep3)**: the ODF default; survives two failures |
| Object inaccessible (lost quorum) | Placement group with fewer copies than `min_size`: I/O blocks and the VM hangs |
| Failure domain: host | CRUSH failure domain `host` (single-zone deployment) |
| Failure domain: rack/site | CRUSH failure domain `zone` (multi-zone deployment) |
| Erasure coding | Ceph erasure-coded pools: Developer Preview for RBD, **not supported for production VM storage** |

## Next steps

- [102 -- Add, expand and tune VM disks with ODF on ROVS](102-add-expand-and-tune-vm-disks-with-odf.md): add and expand a VM disk, tune ODF for VM workloads and monitor storage.
