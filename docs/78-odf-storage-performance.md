# Measure and tune ODF storage performance for ROVS VM disks
<!-- evidence: executed cluster=rovs-prod date=2026-10-29 -->
<!-- style: v1 -->

Measure the IOPS and latency of a ROVS VM disk on ODF with fio, and see which settings you can change. The figures here are from one lab run: measure your own.

IOPS and latency depend on your hardware, your ODF version and your workload. This page does not give you an expected number. It shows how to measure, what you can change, and what you cannot, and it reports what one fio run on one lab VM measured.

![Diagram: A VM running fio uses a data disk PVC on the StorageClass ocs-storagecluster-ceph-rbd-virtualization. The PVC is served by ODF on the workers, which run the Ceph daemons.](images/78/odf-tuning-path.drawio.svg)

[Download the diagram](images/78/odf-tuning-path.drawio.svg) to edit it in draw.io.

The diagram follows one disk from the VM to Ceph and marks what you can change at each point.

1. You can change the per-VM settings: IOThreads, disk bus, cache and I/O mode.
2. You can change which StorageClass a disk uses. For VM disks the answer is `ocs-storagecluster-ceph-rbd-virtualization`.
3. The ODF resource profile (`lean`, `balanced` or `performance`) is chosen at cluster creation. You can change it later with `oc` or in the console, and each change restarts the OSDs.
4. You cannot change Ceph daemon settings with `ceph config set`, because ROVS has no `rook-ceph-tools` pod.

## Terms used in this tutorial

- **ODF** (OpenShift Data Foundation): the storage whose StorageClasses, resource profile and Ceph daemons this page covers.
- **IOPS**: input/output operations per second.
- **`fio`**: the benchmark tool, run inside a Linux VM against a raw block device. It measures from inside the guest.
- **OSD** (Object Storage Daemon): a Ceph daemon. Under `performance`, every OSD reserves a fixed share of a worker.
- **Resource profile**: the setting that decides how much CPU and memory ODF reserves for the Ceph daemons. It is `lean`, `balanced` or `performance`.
- **Toolbox pod**: the pod that `ceph config set` needs. ROVS does not run one.
- **CRD** (CustomResourceDefinition): the fields of a `VirtualMachine` are in the CRD, and `oc explain` reads them.
- **CDI** (Containerized Data Importer): its storage profile for a StorageClass lists the combinations of access mode and volume mode.
- **RWX and RWO** (ReadWriteMany and ReadWriteOnce): access modes. The access mode decides whether the VM can live migrate.
- **PVC**: PersistentVolumeClaim.
- **Block mode and Filesystem mode**: in Block mode the guest's disk is the device itself. In Filesystem mode the disk is a file named `disk.img` inside the mounted volume, in raw format.
- **KubeVirt**: the upstream project. Its user guide and source are cited on this page.
- **IOThread**: a dedicated thread that handles disk I/O for the disks assigned to it.
- **virt-launcher**: the pod of a running VM. Its domain definition was read on the lab VM.
- **Read-ahead**: how many kilobytes the guest reads past a request.

## Where these come from

Unless a statement names a different source:

- ODF resource profiles: [Red Hat OpenShift Data Foundation 4.21, Planning your deployment](https://docs.redhat.com/en/documentation/red_hat_openshift_data_foundation/4.21/html-single/planning_your_deployment/index) and the IBM page [ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads).
- IOThreads, cache and disk bus: the [KubeVirt user guide, Disks and Volumes](https://kubevirt.io/user-guide/storage/disks_and_volumes/) and the KubeVirt source on `main`. The source is newer than the version inside OpenShift Virtualization 4.21.17. **A behaviour taken from the source is a statement about upstream, not a measured fact about your cluster.** The notes say where it matters.

## What this page adds to chapter 35

Read [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) first. It covers the StorageClasses, why `ocs-storagecluster-ceph-rbd-virtualization` is the only class for VM disks, access modes, Block against Filesystem mode, replication and the I/O path. This page does not repeat any of that. It adds the ODF resource profile, a benchmark procedure, and the per-VM settings that change how a VM's disk I/O is handled.

The outputs on this page come from read-only queries (`oc get`, `oc describe`, `oc explain`, `ibmcloud ks ... get`) on one ROVS cluster running OpenShift 4.21.31, ODF 4.21.11 and OpenShift Virtualization 4.21.17.
<!-- ev: read-only-queries -->

One fio VM ran on a lab cluster with ODF 4.21.13, OpenShift Virtualization 4.21.17, resource profile `performance`, a healthy Ceph cluster and other VMs running. The measured figures in this tutorial come from that run only. Every other statement about how fast something is, or how much one setting changes, comes from a cited source. The profile-change test used the same VM and disk on the same cluster.
<!-- ev: fio-lab-run -->
<!-- ev: test-status-on-the-page -->

## What you can and cannot tune on ROVS

Decide this before you read any further, because it decides which sections are for you.

Table: What you can and cannot tune on ROVS

| Layer | Can you change it? | Basis |
|---|---|---|
| Per-VM settings: IOThreads, cache, I/O mode, disk bus, volume mode, access mode | **Yes.** They are fields in your own `VirtualMachine`. | Read with `oc explain`; the fields are in the CRD. |
| Which StorageClass a disk uses | **Yes**, and for VM disks there is one right answer. | [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#which-storageclass-for-vms) |
| ODF resource profile | **Chosen at cluster creation. It can be changed afterwards, with `oc` or in the console; each change restarts the OSDs.** | [ODF resource profile](#odf-resource-profile) |
| Ceph daemon settings (`ceph config set`) | **Not available.** The command needs the toolbox pod, and ROVS does not run one. | No `rook-ceph-tools` pod on the cluster used, and its `OCSInitialization` spec is `{}`. See [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#ceph-components). |
| Network layout, MTU, node count per zone | **No** for the network; node count is a scaling decision, not a tuning one. | [35 -- Add, expand and tune VM disks with ODF on ROVS](102-add-expand-and-tune-vm-disks-with-odf.md#network-overhead) |
| Per-disk IOPS limit | **No supported field was found.** | [Limiting IOPS per disk](#limiting-iops-per-disk) |

<!-- ev: no-toolbox -->

IBM's tuning page, [Tuning ODF performance for virtualization workloads](https://cloud.ibm.com/docs/openshift?topic=openshift-odf-virt-performance), covers choosing a resource profile, raising OSD CPU and memory limits by editing `ocs-storagecluster`, setting the bulk flag on a block pool, and checking Ceph health. It runs its health checks through the `rook-ceph-tools` pod, and ROVS has no such pod, so **those commands cannot be followed as written on a ROVS cluster.** The page does not mention `ceph config set`.

## Block or Filesystem, and what to expect

[35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#block-vs-filesystem-volume-mode) explains the two modes. This section adds what Filesystem mode does to a disk, so that you know what you are testing when you compare them.

In Filesystem mode OpenShift Virtualization stores the disk as a file named `disk.img` inside the mounted volume, in raw format (KubeVirt user guide). In Block mode the guest's disk is the device itself. So Filesystem mode puts one more filesystem between the guest and Ceph.

On the lab VM, with 20 GiB disks on the same class, the Filesystem disk gave more IOPS than the Block disk on the 4k random 70/30 job: 63,110 against 47,411 read IOPS, three runs each. Its queue-depth-1 latency was slightly worse (read p50 458 µs against 376 µs), and its queue-depth-1 write p99.9 varied from 4 ms to 36 ms between runs. The Block disk was not the faster one in this run. No host-side measurement was taken.
<!-- ev: block-vs-filesystem -->

Access mode does not change the data path. It decides whether the VM can live migrate ([35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#rwo-vs-rwx)). Do not test with an RWO disk and then run the VM on an RWX one without saying so.

On the cluster used, the CDI storage profile for `ocs-storagecluster-ceph-rbd-virtualization` listed three combinations, RWX with Block first, then RWO with Block, then RWO with Filesystem:
<!-- ev: storage-profile -->

```
$ oc get storageprofile ocs-storagecluster-ceph-rbd-virtualization -o jsonpath='{.status.claimPropertySets}'
[{"accessModes":["ReadWriteMany"],"volumeMode":"Block"},
 {"accessModes":["ReadWriteOnce"],"volumeMode":"Block"},
 {"accessModes":["ReadWriteOnce"],"volumeMode":"Filesystem"}]
```

A disk that says nothing about its mode gets the first one. **Name the mode anyway** when you benchmark, so the result says what it measured.

## ODF resource profile

The resource profile sets how much CPU and memory ODF reserves for the Ceph daemons. It does not change Ceph's data path. Both vendors describe it only as a CPU and memory allocation.

The Red Hat column comes from [Planning your deployment](https://docs.redhat.com/en/documentation/red_hat_openshift_data_foundation/4.21/html-single/planning_your_deployment/index). The IBM column comes from IBM's [ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads).

Table: ODF resource profiles, Red Hat sizing and IBM's description

| Profile | Red Hat 4.21 sizing guidance | What [IBM says](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads) |
|---|---|---|
| `lean` | 24 CPU, 72 GiB | For constrained environments, testing and proofs of concept. **Not recommended for production virtualization.** |
| `balanced` | 30 CPU, 72 GiB | The default on ROKS. General-purpose. |
| `performance` | 45 CPU, 96 GiB | [Recommended](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads) for production virtualization on bare metal. |

Red Hat's figures are the CPU and memory it lists for each profile in the 4.21 planning guide; its text does not say how they scale with node count. IBM adds that the console computes the requirement from the number of OSDs, so a cluster with more NVMe drives needs more. IBM's reasoning for `performance` on bare metal is that with many NVMe drives per node, `balanced` can hit Ceph's CPU and memory limits before it saturates the drives, which caps IOPS and raises latency.

On the cluster used, the StorageCluster and the add-on options returned:
<!-- ev: resource-profile -->

```
$ oc get storagecluster ocs-storagecluster -n openshift-storage \
    -o jsonpath='{.spec.resourceProfile}  applied={.status.lastAppliedResourceProfile}'
performance  applied=performance

$ oc explain storagecluster.spec.resourceProfile
ENUM: lean, Lean, balanced, Balanced, performance, Performance

$ ibmcloud ks cluster addon options --addon openshift-data-foundation
resourceProfile    balanced
```

Three things follow.

- **The value was `performance` on the cluster used, and the add-on's own default is `balanced`.** On ROVS the order form pre-selects Performance ([35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md)); a cluster built from the CLI would get `balanced` unless you pass the parameter. Check yours rather than assuming.
- **The three names are the whole list.** The CRD accepts them in lower case or capitalised.
- **Under `performance` every OSD reserves a fixed share of a worker.** On the cluster used, the OSD pods requested 4 CPU and 8 GiB each. <!-- ev: osd-requests --> That is CPU the VMs cannot use. [44 -- Set CPU, memory, quotas and placement for ROVS VMs](44-resource-management.md#sizing-for-platform-overhead) works the sizing through.

An approximate mapping for orientation, not an IBM statement: there is no equivalent in vSphere. vSAN's overhead is inside ESXi. The nearest habit is reserving host CPU for vSAN when you size a hyper-converged cluster. Here the reservation is a visible setting.

## Can you change it after the cluster exists?

For ODF in general, **yes**. Red Hat says a profile can be chosen at deployment or afterwards, and its bare metal deployment guide names the console route: **Configure performance** in the options menu of the **StorageSystems** tab.

For a ROVS cluster, IBM's page says the profile is chosen when the StorageSystem is created and says nothing about changing it. The add-on lists `resourceProfile` as one of its own parameters, and it did not appear in the parameters `ibmcloud ks cluster addon get` printed for the cluster used. An operator owns the `StorageCluster`, so the test was whether a direct edit stayed. It stayed. On the lab cluster, `oc patch storagecluster ocs-storagecluster -n openshift-storage --type=merge -p '{"spec":{"resourceProfile":"balanced"}}'` was accepted, and `status.lastAppliedResourceProfile` followed. The Rook operator restarted all 12 OSDs, one worker's four OSDs at a time. Ceph was `HEALTH_WARN` while they were down, `HEALTH_OK` about six minutes after the patch, and the `StorageCluster` read `Ready` after eight. The OSD pods' requests changed from 4 CPU and 8 Gi to 2 CPU and 5 Gi. The add-on's own `OcsCluster` resource kept `performance` and did not revert the edit during the 28 minutes that `balanced` was in place. Patching back to `performance` took about three minutes to start and six more to settle, with the same restarts. Editing the add-on's `OcsCluster` resource also works. On the disaster recovery lab cluster, which has 24 OSDs, `oc patch ocscluster ocscluster-auto --type=merge -p '{"spec":{"resourceProfile":"balanced"}}'` was followed by the `StorageCluster`: `lastAppliedResourceProfile` read `balanced` about six minutes after the patch and the OSD requests changed from 4 CPU and 8 Gi to 2 CPU and 5 Gi. The same patch back to `performance` was followed in the same way. Ceph read `HEALTH_OK` at the end of both changes.

**The console route.** On the same disaster recovery lab cluster the profile was changed in the web console. Open **Storage**, **Data Foundation**, **View storage** on the overview, then **Actions** on the **Storage cluster** page, then **Configure performance**.

![The Storage cluster page of the Data Foundation console. The Actions menu is open and lists Add Capacity, Configure performance, Automatic capacity scaling, Attach Storage, Edit labels, Edit annotations, Edit Storage Cluster and Delete Storage Cluster.](images/78/configure-performance-menu.jpg)

The dialog offers three profiles and shows what each needs for the cluster's 24 OSDs: lean mode 56 CPUs and 135 GiB, balanced mode 72 CPUs and 177 GiB, performance mode 129 CPUs and 264 GiB. It also lists the three worker nodes it counts (96 CPUs and 376.5 GiB each).

![The Configure Performance dialog with the profile drop-down open. Lean mode: CPUs required 56, memory required 135 GiB. Balanced mode: 72 and 177 GiB. Performance mode, ticked: 129 and 264 GiB. Below, three worker nodes with 96 CPUs and 376.5 GiB each.](images/78/profile-options.jpg)

Choosing **Balanced mode** and **Save changes** changed `spec.resourceProfile` of the `StorageCluster` at once. The add-on's `OcsCluster` stayed `performance`, so the console edits the `StorageCluster` directly. The OSD pods restarted over about two and a half minutes, the `StorageCluster` read `Error` for about a minute and a half, and then `Ready` about eight minutes after the save, with Ceph `HEALTH_OK` and OSD requests of 2 CPU and 5 Gi. The add-on did not revert it in the next eight minutes. The dialog then showed balanced mode.

![The Configure Performance dialog after the change, with Balanced mode selected: the aggregate requirement is 72 CPUs and 177 GiB RAM.](images/78/balanced-saved.jpg)

Saving **Performance mode** in the same dialog took the cluster back: `Ready` with `lastAppliedResourceProfile` `performance` about five minutes after the save, OSD requests of 4 CPU and 8 Gi, 24 OSDs running, Ceph `HEALTH_OK`.
<!-- ev: profile-change-console -->
<!-- ev: profile-change-route -->
<!-- ev: profile-change-ocscluster -->

## How the resource profile changed the fio results

Neither Red Hat nor IBM gives a per-profile figure. The same fio VM and disk, with the four jobs of Step 2 under "Benchmark with fio inside a VM", were run under `performance` (twice, before and after the VM restarted) and under `balanced`, three repeats each, with other VMs running on the cluster:

| Job | `performance` | `balanced` |
|---|---|---|
| 4k random 70/30, queue depth 32, four jobs: read IOPS | 45,576 and 47,309 | 36,764 |
| same job: write IOPS | 19,564 and 20,308 | 15,789 |
| same job: p99 read latency | 3.3 ms and 3.3 ms | 22.9 ms |
| 4k random read, queue depth 1: IOPS | 2,204 and 2,245 | 2,303 |
| 4k random write, queue depth 1: IOPS | 936 and 886 | 942 |
| 1 MiB sequential read: MiB/s | 2,628 and 2,530 | 2,574 |

Table: Result of changing the ODF resource profile on one Block virtio disk

Under load `balanced` gave about 20% fewer IOPS and a p99 read latency about seven times higher. With one request at a time nothing changed. This is one VM, one disk and one cluster. It fits IBM's reasoning that `balanced` can reach Ceph's CPU limit before the drives are busy, but the run did not look at OSD CPU, so it does not show that.
<!-- ev: profile-change-effect -->

## Benchmark with fio inside a VM

Measure before you change anything, and again after each change. The tool is `fio`, run **inside a Linux VM**, against a **raw block device**. The four jobs in Step 2 ran on the lab VM described under "What this page adds to chapter 35".

!!! danger "fio writing to a raw device destroys the data on it"
    Use a **new, empty data disk** attached for the test, never the root disk and never a disk with data you want. Check the device name with `lsblk` before every run. A typo here is not recoverable.

### Step 1: Set up the test VM

- Use a lab VM with the same vCPU count and memory as the VM you are asking about, and the same guest OS family as your vSphere test.
- Add a data disk on `ocs-storagecluster-ceph-rbd-virtualization`, RWX and Block, as in [35 -- Add, expand and tune VM disks with ODF on ROVS](102-add-expand-and-tune-vm-disks-with-odf.md#adding-a-data-disk-to-a-vm). Make it large enough to take the whole test size, and larger than any cache.
- Inside the VM, install `fio` and find the device (usually `/dev/vdb`):

```bash
sudo dnf install -y fio        # RHEL family
lsblk -o NAME,SIZE,TYPE,MOUNTPOINT
```

### Step 2: Run the same four jobs everywhere

One job tells you one thing. Run these four jobs. Change nothing between platforms except the device path.

```bash
DEV=/dev/vdb   # the empty test disk. CHECK IT.

# 1. Random read and write at small blocks: the IOPS question
sudo fio --name=rand4k --filename=$DEV --direct=1 --ioengine=libaio \
  --rw=randrw --rwmixread=70 --bs=4k --iodepth=32 --numjobs=4 \
  --time_based --runtime=120 --ramp_time=20 --group_reporting

# 2. Single outstanding read: the latency question
sudo fio --name=lat-read --filename=$DEV --direct=1 --ioengine=libaio \
  --rw=randread --bs=4k --iodepth=1 --numjobs=1 \
  --time_based --runtime=120 --ramp_time=20 \
  --percentile_list=50:90:99:99.9

# 3. Single outstanding write: what a database commit feels
sudo fio --name=lat-write --filename=$DEV --direct=1 --ioengine=libaio \
  --rw=randwrite --bs=4k --iodepth=1 --numjobs=1 \
  --time_based --runtime=120 --ramp_time=20 \
  --percentile_list=50:90:99:99.9

# 4. Large sequential: the throughput question
sudo fio --name=seq1m --filename=$DEV --direct=1 --ioengine=libaio \
  --rw=read --bs=1M --iodepth=16 --numjobs=1 \
  --time_based --runtime=120 --ramp_time=20
```

`--direct=1` bypasses the guest page cache so you measure the disk, not memory. `--ramp_time` throws away the first 20 seconds. A new thin-provisioned image can have unallocated space, and reads of unwritten areas may not exercise the disk path you want to measure, so **run one write pass over the whole device first** (a sequential write job with `--size` equal to the disk) before the read jobs. Otherwise the read numbers are not about your data path.

### Step 3: Read the result

From each job, record **IOPS, bandwidth, and the completion-latency percentiles** (`clat`), especially the 99th. Averages hide what users notice.

### Step 4: Compare against your own vSphere VM

**Compare against your own vSphere VM, not against a table.** Run the identical four jobs, with the same block size, queue depth, job count, runtime and device size, in a VM with the same vCPU and memory on your current datastore. Then:

- Compare like with like. Queue depth 1 measures latency; queue depth 32 measures how much the system can absorb. A vSAN result at one and a ROVS result at the other says nothing.
- Compare the percentiles, not only the average.
- Run on a quiet cluster, and note what else was running. Ceph replicates every write ([35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#ceph-replication-and-failure-domains)), and one noisy neighbour VM moves the numbers.
- Repeat each run at least three times. If they differ by much, say so in your result.

The four jobs ran three times each against a Block `virtio`, a Filesystem `virtio` and a Block `scsi` disk, 20 GiB each, after one full write pass. The 1 MiB sequential read gave 2,558, 2,721 and 2,472 MiB/s respectively. These figures came from one VM on one lab cluster in one run. They are not expected values for yours, and the page publishes no expected figures.
<!-- ev: fio-lab-run -->

`fio` here plays the role that `vscsiStats` or HCIBench play for a VMware admin (an approximate mapping for orientation, not an IBM statement). It measures from inside the guest, so it includes everything between the guest and the disk, exactly the path the customer's application sees.

## Per-VM settings that change how disk I/O is handled

These fields live in the VM. All of them were confirmed to exist with `oc explain` on the cluster used. None of the 11 VMs on that cluster set any of them, so every one ran on the platform's defaults. The Disk bus section reports one data disk on `scsi`; the two statements are not reconciled.
<!-- ev: vm-fields-query -->

### IOThreads

By default there is **no** IOThread. The `ioThreadsPolicy` description in the CRD says so directly: omitting it disables IOThreads. Disk I/O from a device not assigned to an IOThread is handled by the hypervisor's default event loop (libvirt documentation). **That is the emulator's main loop, not "the vCPU thread"**, and it is shared by every disk of the VM.

An IOThread is a dedicated thread that handles disk I/O for the disks assigned to it. The policy has three values:

Table: The three `ioThreadsPolicy` values

| `ioThreadsPolicy` | What happens (KubeVirt user guide) |
|---|---|
| `shared` | One IOThread shared by all disks. A disk with `dedicatedIOThread: true` gets its own. |
| `auto` | A pool of IOThreads, with disks assigned round-robin. **The pool is limited to twice the vCPU count.** A disk with `dedicatedIOThread: true` always gets its own. |
| `supplementalPool` | You set the number: `ioThreads.supplementalPoolThreadCount`. |

**`auto` does not create one IOThread per vCPU.** It tries to give each disk its own thread, up to the limit of twice the vCPU count. The KubeVirt source on `main` counts every disk device in the VM, including a cloud-init disk, and takes the vCPU figure from the VM's CPU request (or limit). A VM with a root disk and a cloud-init disk therefore gets two threads, not one.

```yaml
spec:
  template:
    spec:
      domain:
        ioThreadsPolicy: auto
        cpu:
          cores: 4
        devices:
          disks:
          - name: rootdisk
            disk:
              bus: virtio
          - name: datadisk
            disk:
              bus: virtio
            dedicatedIOThread: true   # this disk never shares a thread
```

Setting `dedicatedIOThread: true` on any disk turns IOThreads on, even if you omit the policy.

The thread counts given for `auto` were read from upstream KubeVirt `main`, not from the OpenShift Virtualization 4.21.17 build.

On the lab VM, a 4-vCPU VM with four busy Block disks and one fio job per disk (4k random 70/30, queue depth 32) gave 65,053 IOPS in total with no IOThreads. After `ioThreadsPolicy: auto` and a restart it gave 97,012 IOPS, three runs each, and the ranges did not overlap. The domain showed two IOThreads, with the disks alternating between them.
<!-- ev: iothreads-effect -->

On one busy Block disk the same VM gave 43,506 IOPS in total with no IOThreads (38,012 to 46,746) and 47,039 with `auto` (45,527 to 49,086), three runs each, and the ranges overlap. With four fio jobs on that one disk it gave 67,803 (64,450 to 69,632) and 67,238 (65,997 to 68,131).
<!-- ev: iothreads-one-disk -->

### Disk bus: virtio or SCSI

The CRD lists four buses: `virtio`, `sata`, `scsi`, `usb`. The [KubeVirt user guide](https://kubevirt.io/user-guide/storage/disks_and_volumes/) recommends virtio for performance. **Use `virtio` for disks whenever the guest has the driver**, which every current Linux does and Windows does once the virtio drivers are installed ([38 -- Install Windows Server VMs on ROVS with VirtIO and RDP](38-windows-vms.md)).

On the cluster used, where a disk named a bus at all it was `virtio`, with one exception, a data disk on `scsi`. The Windows VMs and some root disks left it unset, so the bus came from their preference or the platform default.
<!-- ev: bus-usage -->

On the lab VM, a `scsi` Block disk gave about 10% fewer IOPS than a `virtio` Block disk on the 4k random 70/30 job (42,692 against 47,411 read IOPS), with queue-depth-1 latency within a few percent. A second run (one fio job, 4k random 70/30, queue depth 32, three runs each) gave 46,735 IOPS on `virtio` and 43,482 on `scsi`, 7% fewer. The virt-launcher pod used 1.06 cores on `virtio` and 1.02 on `scsi`, so `scsi` cost about 3% more host CPU for each I/O. `fio` itself used 12.2% of the guest's CPU on `virtio` and 14.7% on `scsi`. No vendor page found says how much CPU overhead SCSI adds, or whether it matters.
<!-- ev: scsi-cpu-cost -->
<!-- ev: virtio-vs-scsi -->

The CRD also has `blockMultiQueue` (default false), which gives a virtio block device multiple queues.

## Cache, I/O mode and read-ahead settings

Cache and I/O mode are disk fields in the VM. Read-ahead is a setting inside the guest.

### QEMU cache and I/O mode

The disk fields `cache` and `io` rarely need touching. What the platform does by default, per the CRD text and the KubeVirt source on `main`:

- **`cache`** defaults to `none` if the storage supports direct I/O, and to `writethrough` if not. `none` means the host does not cache guest I/O.
- **`io`** is set to `native` when the cache mode is `none` or `directsync` **and** the disk is a block device, **or** a file image that is already fully allocated. Otherwise it is left to QEMU's default.

So for a **Block-mode** disk on this class you would expect `cache: none` and `io: native` without writing either field. The source's claim that KubeVirt "sets this for Block volumes" is right, with two conditions: it is also true for a fully-allocated Filesystem image, and it depends on the code in your version. The claim was read from upstream code and checked on the lab VM.

**`cache: writeback` is a data-safety setting before it is a speed setting.** The CRD describes it as guest I/O cached on the host, which changes what the host holds in memory.

On the lab VM, `virsh dumpxml` in the virt-launcher pod showed `cache='none' io='native'` on both the `virtio` and the `scsi` Block disk. The Filesystem disk showed `cache='none'` and no `io` attribute, so it was not given `native`. No disk had an IOThread until the policy was set.
<!-- ev: cache-io-defaults -->

### Read-ahead inside the guest

Read-ahead is a Linux guest setting, not a ROVS one: how many kilobytes the guest reads past a request, which helps large sequential reads. The documented sysfs file is `/sys/block/<disk>/queue/read_ahead_kb` (Linux kernel ABI documentation).

```bash
# Inside the VM. Show, then change for this boot only. 8192 KiB = 8 MiB.
cat /sys/block/vdb/queue/read_ahead_kb
echo 8192 | sudo tee /sys/block/vdb/queue/read_ahead_kb
```

Test it for one workload with the sequential job from Step 2 of the fio procedure. A udev rule makes it persistent. A rule of the form `ACTION=="add|change", SUBSYSTEM=="block", KERNEL=="vd[a-z]", ATTR{queue/read_ahead_kb}="16384"` was still in effect after a restart of the lab VM.

On a Fedora guest the default was already 8192 KiB. A buffered 1 MiB sequential read on a `virtio` Block disk gave 630 MiB/s at 128 KiB, 1,813 MiB/s at 8192 KiB and 2,338 MiB/s at 16384 KiB, three runs each, with the cache dropped before each. On a buffered 4k random read at queue depth 1 on the same disk, the values gave 1,882 IOPS at 128 KiB, 2,198 at 8192 KiB and 2,229 at 16384 KiB, three runs each, so the larger values did not cost random reads anything in that test.
<!-- ev: read-ahead-random -->
<!-- ev: read-ahead-udev -->

Windows guests have no equivalent setting.

## Limiting IOPS per disk

vSphere gives you a per-disk IOPS cap as a storage policy or a per-VMDK limit, and some admins want the same here. No supported way was found on ROVS.

- The `VirtualMachine` disk has no throttle field. `oc explain` on the disk listed `cache`, `io`, `dedicatedIOThread`, `blockSize`, `bootOrder`, `serial` and the rest, and no IOPS or bandwidth limit. <!-- ev: no-throttle-field -->
- Ceph's own per-image limits (`rbd_qos_iops_limit` and its relatives) are documented for `librbd` only. The virtualization class maps images with the **kernel** client (`mapOptions: krbd:rxbounce`, read from the cluster used <!-- ev: map-options -->). The Ceph page does not say they apply there.
- The ODF console is not a documented route for this. No Red Hat or IBM page found says that per-PVC IOPS limits are set there. <!-- ev: per-disk-iops-limit-search -->
- Upstream KubeVirt has no such field either. Its `Disk` type in the source on `main` has no IOPS or bandwidth setting, and the word `iotune` does not appear in the repository outside the vendored libvirt library. A pull request that read `iotune` values from annotations on a `DataVolume` or PVC ([kubevirt/kubevirt #5573](https://github.com/kubevirt/kubevirt/pull/5573)) was closed without being merged. <!-- ev: kubevirt-no-iotune -->
- OpenShift 4.21 has a `VolumeAttributesClass` that changes IOPS and throughput on a PVC. Red Hat's 4.21 source says it is "Only supported with AWS Elastic Block Storage (EBS) and Google Cloud Platform (GCP) persistent disk (PD) Container Storage Interface (CSI)" ([source](https://github.com/openshift/openshift-docs/blob/enterprise-4.21/modules/storage-persistent-storage-pvc-volumeattributesclass.adoc)). ODF is not in that list. <!-- ev: vac-limitations -->
- IBM's ROVS limitations page, its ODF tuning page and its VM performance troubleshooting page do not mention a per-disk limit. <!-- ev: ibm-pages-read -->

A hard limit is not available, so keeping a noisy workload from its neighbours takes its own disks or its own cluster, with capacity sized for it ([44 -- Set CPU, memory, quotas and placement for ROVS VMs](44-resource-management.md)).

<!-- ev: iops-limit -->

## VMware comparison summary

An approximate mapping for orientation, not an IBM statement:

Table: VMware terms and their ROVS counterparts

| VMware | ROVS with ODF |
|---|---|
| Benchmark with HCIBench or `vscsiStats` | `fio` inside the guest against a raw block device |
| vSAN storage policy | StorageClass; for VM disks, `ocs-storagecluster-ceph-rbd-virtualization` |
| Paravirtual SCSI controller (PVSCSI) | `bus: virtio` |
| Multiple virtual SCSI controllers to spread I/O | IOThreads: `ioThreadsPolicy`, `dedicatedIOThread` |
| Per-VMDK IOPS limit | No supported equivalent found |
| vSAN host CPU reservation | ODF resource profile, and the CPU the OSDs reserve |
| Thick eager-zeroed VMDK | Block mode PVC (see the [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#block-vs-filesystem-volume-mode) comparison) |

## Key takeaways

Table: Key takeaways

| Concept | Summary |
|---|---|
| **Few numbers** | The figures here are one lab run, not expected values. Compare against your own vSphere VM, with the same four `fio` jobs. |
| **Measure raw, with a new disk** | `fio` on an empty data disk, `--direct=1`, a ramp-up, a full write pass first. It destroys data on that disk. |
| **Compare percentiles** | Record the 99th-percentile latency, not the average. Match queue depth on both sides. |
| **Resource profile** | `lean`, `balanced`, `performance`. [IBM recommends](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads) `performance` for production virtualization on bare metal; the cluster used ran it, and the add-on default is `balanced`. It can be changed after the cluster exists, with `oc` or in the console. |
| **No `ceph config set`** | IBM's Ceph tuning needs the toolbox pod, and ROVS has none. |
| **IOThreads** | Off by default. `auto` is a pool of up to twice the vCPU count, not one per vCPU. On four busy disks it raised total IOPS from 65k to 97k. |
| **Disk bus** | `virtio`. `scsi` gave about 10% fewer IOPS in the lab run. |
| **Cache and I/O mode** | A Block disk showed `cache: none` and `io: native` on the test cluster. `writeback` changes what the host holds in memory. |
| **Read-ahead** | A guest setting, `queue/read_ahead_kb`. The default was 8192 KiB; 16384 gave 29% more on a buffered sequential read. |
| **IOPS limits** | No supported per-disk limit found. |

## Next steps

- [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) -- The StorageClasses, volume modes and I/O path this page builds on.
- [44 -- Set CPU, memory, quotas and placement for ROVS VMs](44-resource-management.md) -- What the ODF resource profile costs in worker CPU and memory.
- [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md) -- Watching disk latency and throughput in production.
- [48 -- Migrate running VM disks between storage classes on ROVS](48-storage-migration.md) -- Moving a disk to the right class before you benchmark it.
