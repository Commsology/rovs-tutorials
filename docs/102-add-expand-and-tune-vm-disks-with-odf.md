# Add, expand and tune VM disks with ODF on ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-10-19 -->
<!-- style: v1 -->

Add a data disk to a ROVS VM, expand a VM disk while it runs, and tune ODF for VM workloads. It covers custom StorageClasses and monitoring.

By the end of this page you can add a data disk to a VM, expand a disk while the VM runs, and set the ODF tuning options that apply to VM workloads.

The VMware comparisons on this page are an approximate mapping for orientation, not an IBM statement.

![Diagram: A ROVS cluster. The VM my-vm gets a second disk from the PVC my-vm-data, and the PVC my-first-vm is resized. Both PVCs are served by ODF Ceph RBD on the workers.](images/102/data-disk-odf.drawio.svg)

[Download the diagram](images/102/data-disk-odf.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The PVC `my-vm-data` is created on the StorageClass `ocs-storagecluster-ceph-rbd-virtualization`: 100Gi, ReadWriteMany, block mode.
2. The VM `my-vm` gets it as the disk `datadisk`.
3. The PVC `my-first-vm` is expanded to 50Gi while the VM runs.

## Terms used in this tutorial

- **ROVS**: OpenShift Virtualization Service on IBM Cloud.
- **ODF** (OpenShift Data Foundation): a Ceph-based software-defined storage platform that runs on your ROVS bare metal workers.
- **Ceph**: the distributed storage system that ODF is based on. ODF deploys its components as pods on your worker nodes.
- **NVMe**: the local solid-state drives in the bare metal workers. ODF pools them.
- **StorageClass**: a storage profile. It determines the Ceph pool, the replication policy and the volume characteristics.
- **PVC** (PersistentVolumeClaim): a request for storage. The PVC binds to a PersistentVolume (PV) that Ceph provisions dynamically.
- **RBD** (RADOS Block Device): the Ceph block storage that VM disks use.
- **RWO** (ReadWriteOnce): a PVC that pods on a single node can mount at a time.
- **RWX** (ReadWriteMany): a PVC that pods on multiple nodes can mount at the same time.
- **`min_size`**: the minimum number of copies Ceph needs before it serves I/O.
- **CR** (custom resource): the Kubernetes object that this page reads and sets with `oc`, for example `CephBlockPool`.
- **VNI** (virtual network interface): a network interface in the VPC. This page mentions static VNIs only to say they must not be modified.
- **MTU** (maximum transmission unit): the largest packet size on a network. This page gives the pre-set values.

## Where these come from

Unless a statement names a different source, every quoted IBM statement on this page is from [ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads). It covers the storage classes, the sizing figures, the `min_size` behaviour, the utilisation thresholds and the tuning guidance.

## Adding a Data Disk to a VM

VMs are not limited to a single boot disk. You can add additional data disks by creating a PVC and referencing it in the VM spec.

### Create a PVC

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: my-vm-data
  namespace: my-project
spec:
  storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  accessModes:
  - ReadWriteMany
  volumeMode: Block
  resources:
    requests:
      storage: 100Gi
```

**Every** disk attached to a VM must be RWX, not just the boot disk. A single RWO data disk is enough to stop the whole VM live migrating.

```bash
oc apply -f my-vm-data-pvc.yaml
```

### Add the Disk to the VM

Edit the VM to add the new disk and volume:

```yaml
# In spec.template.spec.domain.devices.disks:
- disk:
    bus: virtio
  name: datadisk
  serial: datadisk

# In spec.template.spec.volumes:
- persistentVolumeClaim:
    claimName: my-vm-data
  name: datadisk
```

After applying the change, restart the VM for the new disk to appear:

```bash
virtctl restart my-vm -n my-project
```

Inside the VM, find the disk by its serial, not by its letter. The `serial` in the disk entry appears as `/dev/disk/by-id/virtio-<serial>`. The letter depends on the other disks: on a VM with a cloud-init disk, the cloud-init disk was `/dev/vdb` and the new data disk was `/dev/vdc`. `mkfs.xfs /dev/vdb` stopped with `/dev/vdb appears to contain an existing filesystem (iso9660)`; with `-f` it would have overwritten the cloud-init disk.
<!-- ev: data-disk-run -->

```bash
# Inside the VM:
ls -l /dev/disk/by-id/ | grep virtio
sudo mkfs.xfs /dev/disk/by-id/virtio-datadisk
sudo mkdir /data
sudo mount /dev/disk/by-id/virtio-datadisk /data
df -h /data
```

The last line of the output shows the 100 GB disk mounted on `/data`.

## Expanding a VM Disk

You can grow a VM's disk by resizing the underlying PVC. Ceph RBD supports online expansion: the PVC can be resized while the VM is running.

### Resize the PVC

Edit the PVC to request more storage:

```bash
oc patch pvc my-first-vm -n my-project --type merge -p '{"spec":{"resources":{"requests":{"storage":"50Gi"}}}}'
```

Or edit the PVC directly:

```bash
oc edit pvc my-first-vm -n my-project
```

Change the `spec.resources.requests.storage` value from `30Gi` to `50Gi` (or whatever size you need). The new size must be larger than the current size; PVCs cannot be shrunk.

### Verify the Resize

On a running VM, expanding its boot disk from 30Gi to 35Gi with the `oc patch` command from "Resize the PVC" gave this PVC status:
<!-- ev: online-expansion -->

```
$ oc get pvc my-first-vm -n my-project
NAME          STATUS   CAPACITY   ACCESS MODES   STORAGECLASS
my-first-vm   Bound    35Gi       RWX            ocs-storagecluster-ceph-rbd-virtualization
```

The new capacity was reported within about 25 seconds and the VM was not restarted. Inside the guest:

```
$ lsblk /dev/vda
vda    252:0    0   35G  0 disk
├─vda4 252:4    0 28.8G  0 part /
```

The block device grew live; the partition and filesystem did not.

### `FileSystemResizePending` does not appear on a block-mode PVC

A lot of guidance tells you to watch for that condition. On the resized block-mode PVC it never appeared: `oc describe pvc` showed no `Conditions:` section at all. That condition belongs to Filesystem-mode PVCs, where the kubelet has to grow a filesystem the node owns. On a block PVC there is no filesystem outside the guest, so there is nothing for the platform to resize and nothing to report. Judge the resize from `.status.capacity.storage` and from `lsblk` in the guest.
<!-- ev: no-resize-pending -->

### Extend the Partition Inside the Guest

The guest OS still sees the original partition size. Inside the VM, find the root partition and its filesystem first. Its number is not always 1: on the CentOS Stream 9 image the root is `/dev/vda4` (XFS), and on the Ubuntu 24.04 image it is `/dev/vda1` (ext4).

```bash
# Inside the VM: the root partition and its filesystem
findmnt -no SOURCE,FSTYPE /
```

Then grow that partition and its filesystem. For `/dev/vda4` and XFS:

```bash
sudo growpart /dev/vda 4
sudo xfs_growfs /
```

For `/dev/vda1` and ext4:

```bash
sudo growpart /dev/vda 1
sudo resize2fs /dev/vda1
```

`growpart` prints `CHANGED: partition=<n> ...`, and `df -h /` then shows the larger size. Both worked on the running VM, with no restart. `growpart` on the wrong partition prints `NOCHANGE` and changes nothing.
<!-- ev: guest-grow-run -->

**VMware comparison:** This is equivalent to editing a VM in vCenter to increase the disk size, then using diskpart (Windows) or growpart/resize2fs (Linux) inside the guest to extend the partition. The difference is that you edit the PVC rather than the VM's hardware settings.

## Performance Considerations

Several factors affect VM storage performance on ODF.

### Ceph Replication Overhead

Every write to a VM disk is replicated (typically 3x) before being acknowledged. This means:

- **Write amplification**: A 4KB guest write results in 3 x 4KB writes across different OSDs.
- **Write latency**: The write is not acknowledged until the primary OSD and at least one replica confirm the write.
- **Read performance**: Reads are served from the primary OSD only, so read latency is close to a single NVMe access.

### NVMe Backing

The bare metal workers in ROVS use local NVMe SSDs for OSD storage. For the IOPS and latency a VM disk on this storage gave, and how to measure your own, see [78 -- Measure and tune ODF storage performance for ROVS VM disks](78-odf-storage-performance.md).

Run **one OSD per NVMe drive**. IBM asks you to confirm this yourself: *"Ensure that the number of OSDs configured per node does not exceed the number of usable NVMe drives"*. It also warns that the console's own figure is unreliable here: *"The storage capacity calculation that is shown in the UI does not reflect the actual usable capacity for local storage configurations and can be disregarded."* So check it; the console does not check it for you ([ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads)).

### Network Overhead

Ceph replication traffic travels over the cluster network between nodes, so each VM write also crosses the network to the other replicas.

The usual Ceph advice to separate the public and cluster networks **does not apply here**. On ROVS the worker network configuration is fixed: the MTU is pre-set (OVN 8900, workers 9000) and must not be changed, and the static VNIs must not be modified. Network layout is not one of your tuning levers.

### Measuring and tuning

How to **measure** disk performance, what the ODF resource profile changes, and the per-VM settings (IOThreads, disk bus, cache) are in [78 -- Measure and tune ODF storage performance for ROVS VM disks](78-odf-storage-performance.md), which also says what you cannot tune on a managed cluster.

VM disks belong on **`ocs-storagecluster-ceph-rbd-virtualization`**, which is pre-tuned for VM I/O patterns, with **block volumeMode**, which avoids the overhead of a host filesystem layer. Utilisation under 70% leaves recovery room to work ([ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads)).

To find slow devices, `ceph osd perf` is the usual command, and it needs the toolbox pod, which **ROVS does not run**. Use the console instead: **Observe > Dashboards > Ceph**, or **Storage > Data Foundation > Performance**. Both read the same OSD latency metrics.

## Tuning ODF for VM Workloads

IBM publishes tuning guidance that applies directly to Virtualization Service clusters. Most of it you get by default. This section lists the settings and says which ones to leave alone.

### The resource profile

The resource profile controls how much CPU and memory is reserved for the Ceph daemons themselves (OSDs, MONs, MGR, MDS). Under-resourced daemons become a hidden bottleneck: the NVMe hardware is fast, but the software in front of it is throttled.

Table: ODF resource profiles and when each applies

| Profile | When to use |
|---|---|
| **Performance** | Allocates more CPU and memory than Balanced. For VM workloads that need high throughput and low latency: databases, high-traffic applications. |
| Balanced | General-purpose workloads. |

**On Virtualization Service clusters, Performance is selected by default.** This is one of the reasons ROVS pre-configures ODF rather than leaving it to you. You would change it during cluster creation by selecting **Edit** on the **OpenShift Data Foundation** card in the **Virtualization integrations** section. On a standard cluster where you enable the add-on yourself, the equivalent is `--param "resourceProfile=performance"` on `ibmcloud oc cluster addon enable openshift-data-foundation`.

Performance is the profile for VM workloads, as the table shows.

**VMware comparison:** The resource profile has no direct vSphere equivalent, because vSAN's daemon overhead is baked into ESXi. The closest analogue is sizing host CPU headroom for vSAN in a hyper-converged design: the storage stack competes with the VMs for the same cores, so you reserve for it deliberately.

## Custom StorageClasses: When You Really Need One {#custom-storageclasses-when-you-really-need-one}

If you build a custom class for VM disks (a dedicated pool, different replication, tailored performance), three things are easy to get wrong:

- **A custom StorageClass requires a custom CephBlockPool first**, and that pool **must** set `targetSizeRatio` (for example `0.1`). Without it, the Ceph placement-group autoscaler gives the pool a single placement group, funnelling all its I/O through one OSD. IBM: *"Without it, the pool receives 1 PG and all I/O is funneled through a single OSD"* ([ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads)). Nothing in the configuration points to the cause.
- **The PVCs must be `ReadWriteMany` and `volumeMode: Block`**, or the VMs on that class cannot live migrate.
- **The class must set `mapOptions: krbd:rxbounce` and `mounter: rbd`**, exactly as `ocs-storagecluster-ceph-rbd-virtualization` does. Omit them and every VM on your custom class shows up in `kubevirt_ssp_vm_rbd_block_volume_without_rxbounce` with the CRC and network-saturation exposure described in [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class).

Erasure-coded pools for RBD are a **Developer Preview** feature in ODF and are not supported for production. Production VM storage uses replicated pools.

## Enabling ODF by CLI: IBM's defaults are wrong for ROVS

This section is only relevant if you build by CLI, where storage is an add-on rather than an order-form choice.

Three of IBM's defaults pointed at the wrong thing, and the add-on accepted them:
<!-- ev: odf-cli-defaults -->

Table: IBM's ODF add-on defaults and what ROVS needs

| Parameter | IBM default | What ROVS needs |
|---|---|---|
| `osdStorageClassName` | `ibmc-vpc-block-metro-10iops-tier` | **`localblock`** |
| `resourceProfile` | `balanced` | `performance` |
| `autoDiscoverDevices` | `false` | `true` |

`osdStorageClassName` is the one that matters. The default provisions **VPC block storage**, which, as [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#storage-on-rovs-is-chosen-once-at-cluster-creation) says, is not deployed or used on ROVS at all. ODF on ROVS runs on the workers' local NVMe, and `localblock` is the class the Local Storage Operator creates for whole devices. IBM does document this: *"For VPC clusters with Bare Metal Servers for VPC worker nodes, select `localblock`"*. It is not the default.

`osdSize` is inert with local disks, and looks alarming. Set it to `1Gi` and you still get the whole device. The request binds to whatever device PV the Local Storage Operator made:

```
storagecluster spec:  count=12  size=1Gi  sc=localblock
actual bound PVCs:    7153Gi each
total Ceph capacity:  83.8 TiB
```

That is twelve OSDs on three workers, four per node, one per NVMe disk. Set `numOfOsd` to match your disk count, not to a size.

Encryption at rest is an add-on parameter, not a creation-time-only choice. `clusterEncryption` turns it on. The key-management parameters are all `hpcs*`: they name **Hyper Protect Crypto Services**, not Key Protect, so a cluster built with a Key Protect root key for its secrets cannot reuse that key here.

## Monitoring Storage

Keep an eye on your storage consumption. On ROVS the `ceph status` / `ceph df` route is not available, because there is no toolbox pod (see [Ceph Components](35-vm-storage-with-odf.md#ceph-components)). Health and capacity come from the CRs and the console.

```bash
# Cluster health, capacity and phase
oc get cephcluster -n openshift-storage

# PVC usage across namespaces
oc get pvc -A

# Anything ODF is complaining about
oc get events -n openshift-storage --field-selector type=Warning
```

The OpenShift console is the primary tool here, not a fallback: **Storage > Data Foundation** for capacity and health, and **Observe > Dashboards** for the Ceph cluster, pool and OSD dashboards.

## Next steps

- [103 -- Use File Storage for VPC for VM disks on ROVS](103-use-file-storage-for-vpc-for-vm-disks.md): the alternative to ODF.
