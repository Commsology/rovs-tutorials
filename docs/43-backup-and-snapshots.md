# Protect ROVS VMs with snapshots and pick a backup tool
<!-- evidence: executed cluster=rovs-prod date=2026-09-17 -->
<!-- style: v1 danger=3 reason="a snapshot taken while the VM runs cannot be restored; a file-system backup of a ROVS VM completes with an empty disk; a Kasten export to object storage fails after the local backup succeeds, leaving no off-cluster copy" -->

Take CSI snapshots of ROVS VMs, restore one, time it, and compare snapshots, OADP, Kasten and IBM Cloud Backup and Recovery to choose how to protect VMs.

By the end of this page you have taken, restored and timed a VM snapshot, and you can choose between snapshots, OADP, Kasten and IBM Cloud Backup and Recovery.

## The series

This chapter is split into four pages:

- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) -- what backup covers on ROVS, VM snapshots with timings, and a comparison of the options.
- [105 -- Back up ROVS VMs with OADP and IBM Cloud Object Storage](105-oadp-backup-for-rovs-vms.md) -- Red Hat's backup component, the empty-disk trap, and the CSI snapshot method that works.
- [106 -- Back up ROVS VMs with Veeam Kasten K10 and IBM COS](106-kasten-k10-backup-for-rovs-vms.md) -- licensing, the dashboard, install, the pre-flight checker, export to object storage, and policies.
- [107 -- Back up ROVS VMs with IBM Cloud Backup and Recovery](107-ibm-cloud-backup-and-recovery-for-rovs-vms.md) -- connecting the cluster, backing up and restoring VMs, VPC File disks, live copy, large restores and unregistration.

This chapter is about protecting data. Turning that protection into a recovery posture -- cross-region replication, failover, RTO and RPO targets, and what a second cluster costs -- is [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md).

The results in this chapter come from runs on ROVS clusters: VM snapshots on a shared ROVS test cluster, and OADP, Veeam Kasten and IBM Cloud Backup and Recovery on the lab production cluster, with some runs on the lab DR and hub clusters.
<!-- ev: chapter-run-dates -->

![Diagram: In a ROVS cluster with ODF, the VirtualMachineSnapshot my-snapshot captures the VM my-vm. The VirtualMachineRestore my-vm-restore writes it back to the VM.](images/43/vm-snapshot-restore.drawio.svg)

[Download the diagram](images/43/vm-snapshot-restore.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The `VirtualMachineSnapshot` `my-snapshot` of `my-vm`.
2. The `VirtualMachineRestore` `my-vm-restore`. The VM must be stopped, and the snapshot must be an offline one.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **ODF** (OpenShift Data Foundation): the storage that runs on local NVMe in your workers. On ROVS with ODF, VM disks are on `ocs-storagecluster-ceph-rbd-virtualization`.
- **VPC File**: File Storage for VPC. A cluster can be built with it instead of ODF.
- **CSI** (Container Storage Interface): the mechanism behind VolumeSnapshots. VM snapshots use the CSI VolumeSnapshot mechanism.
- **QEMU guest agent**: the agent running inside a VM. The backups use it to freeze the guest's file systems.
- **OADP** (OpenShift API for Data Protection): Red Hat's backup component for OpenShift, based on the Velero open-source project. It provides namespace-level backup and restore of Kubernetes resources and persistent volumes.
- **Kasten K10**: Veeam Kasten, formerly Kasten K10, an enterprise Kubernetes backup platform.
- **ODF Regional DR**: a disaster-recovery design in which ODF replicates the volumes and RHACM orchestrates failover. IBM's design material uses OADP to capture the resource definitions.
- **RTO** (recovery time objective): the time within which service must be back. The measured restore time is your actual RTO.

## Where these come from

IBM statements on this page come from
[ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads)
and
[Backing up and restoring applications](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-backup),
IBM statements about IBM Cloud Backup and Recovery come from
[Protecting VMs running on OpenShift Virtualization](https://cloud.ibm.com/docs/backup-recovery?topic=backup-recovery-protecting-namespace-ocpvirt-vm)
and
[Recover VMs for OpenShift Virtualization](https://cloud.ibm.com/docs/backup-recovery?topic=backup-recovery-recover-restore-ocpvirt-vm),
Red Hat statements come from the
[4.21 virtualization backup and restore guide](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/backup-and-restore).

## What backup covers on ROVS

IBM scopes this area explicitly: on OpenShift Virtualization Service, **"backup and restore [is] limited to ODF and OpenShift Virtualization features"**, and **VM snapshots are supported but limited by storage capacity**. ROVS has no backup service to switch on. IBM's managed backup service, IBM Cloud Backup and Recovery, offers OpenShift Virtualization VM backup only as a preview in `au-syd`, and it does not name ROVS. It did back up and restore a VM on a ROVS cluster in `eu-de`, as the section [IBM Cloud Backup and Recovery](107-ibm-cloud-backup-and-recovery-for-rovs-vms.md#ibm-cloud-backup-and-recovery) shows. Until IBM supports it, protection is something you build on top of the storage and the virtualisation stack.

Two consequences follow:

- **Third-party backup products are yours to install.** Only the three add-on managed operators (Virtualization, NMState, Node Maintenance) are blocked from OperatorHub. OADP and Veeam Kasten install normally.
- **ODF runs on local NVMe in your workers**, and IBM warns of data unavailability after node failures. Snapshots living on the same Ceph cluster as the VMs they protect are a rollback mechanism, not a backup. Get a copy off the cluster.

IBM names three backup products for VM workloads on ODF: Veeam Kasten, Trilio for Kubernetes and Veritas NetBackup. Kasten is the only one for which IBM publishes a full install-and-use tutorial in the Virtualization Solutions documentation, which is why this chapter follows it ([ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads)).

If your cluster was built with File Storage for VPC rather than ODF, the snapshot workflow in [VM snapshots](#vm-snapshots) does not apply. See [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md).

## VM snapshots

VM snapshots capture the state of a VM's disks at a point in time. They are useful for quick rollback before making changes -- applying a patch, testing a configuration, or upgrading software.

### Requirements

VM snapshots use the CSI (Container Storage Interface) VolumeSnapshot mechanism. Your StorageClass must support VolumeSnapshots. On ROVS with ODF -- where VM disks are on `ocs-storagecluster-ceph-rbd-virtualization` -- the following VolumeSnapshotClasses are available:

```bash
# List available VolumeSnapshotClasses
oc get volumesnapshotclass

# The output lists entries like:
# ocs-storagecluster-cephfsplugin-snapclass
# ocs-storagecluster-rbdplugin-snapclass
```

### Create a snapshot

A snapshot is a `VirtualMachineSnapshot` object. A widely copied snippet uses `virtctl snapshot create`, but `virtctl` has no `snapshot` subcommand; this was verified on 1.9.0. Red Hat's 4.21 procedure is object-based too: *"You can create a virtual machine (VM) snapshot for an offline or online VM by creating a `VirtualMachineSnapshot` object."* ([Creating a VM snapshot](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/backup-and-restore))

```bash
# Create a snapshot by applying a VirtualMachineSnapshot object.
# There is no `virtctl snapshot` subcommand -- checked on virtctl 1.9.0.
cat <<'EOF' | oc apply -f -
apiVersion: snapshot.kubevirt.io/v1beta1
kind: VirtualMachineSnapshot
metadata:
  name: my-snapshot
spec:
  source:
    apiGroup: kubevirt.io
    kind: VirtualMachine
    name: my-vm
EOF
```

This creates a `VirtualMachineSnapshot` resource that references VolumeSnapshots for each of the VM's disks. The snapshot is crash-consistent by default. For application-consistent snapshots, the QEMU guest agent must be running inside the VM -- KubeVirt will freeze the guest filesystems before taking the snapshot.

List the snapshots of a VM and check a snapshot's status:

```bash
# List snapshots for a VM
oc get vmsnapshot -l vm.kubevirt.io/name=my-vm

# Check snapshot status
oc describe vmsnapshot my-snapshot
```

### Restore a snapshot

Restoring replaces the VM's current disk contents with the snapshot data. The VM must be stopped before restoring.

```bash
# Restore the VM to a previous snapshot (VM must be stopped)
cat <<'EOF' | oc apply -f -
apiVersion: snapshot.kubevirt.io/v1beta1
kind: VirtualMachineRestore
metadata:
  name: my-vm-restore
spec:
  target:
    apiGroup: kubevirt.io
    kind: VirtualMachine
    name: my-vm
  virtualMachineSnapshotName: my-snapshot
EOF
```

!!! danger "You can only restore from an *offline* snapshot"
    Red Hat 4.21: *"You can only restore from an offline VM snapshot."* An online snapshot -- one taken while the VM was running -- is **not a restore source**. A backup routine that only ever snapshots running VMs produces snapshots you cannot restore from, and nothing tells you until you try. The VM configuration (CPU, memory, network) is also reverted to the state captured in the snapshot.

The restore run in this chapter used a snapshot taken while the VM was stopped. A restore from an online snapshot was not attempted.
<!-- ev: snapshot-rules-not-rechecked -->

### A deleted file came back after a restore

A full round trip was run against `scratch-t3-vm`, not only a snapshot taken and left alone:

1. A file was written inside the guest over `virtctl ssh` and its SHA-256 recorded. The digest recorded for the run is one hex character short of a valid SHA-256, so it is not reprinted here. Read this as "a digest was recorded", not as the exact value.
2. The VM was stopped (`virtctl stop`). A restore needs this, since only an offline snapshot can be restored from.
3. The snapshot `scratch-t3-snap` was taken while the VM was stopped. `readyToUse: true` came in 3.5s.
4. The VM was started, the file was confirmed present over SSH, then deleted and confirmed gone (`ls`: `No such file or directory`).
5. The VM was stopped again and a `VirtualMachineRestore` was applied against `scratch-t3-snap`. `status.complete: true` came in 2.4s.
6. The VM was started and SSH showed the file back, and `sha256sum` matched step 1 exactly.
<!-- ev: run-summary -->

The restore replaced the disk contents with the snapshot's, not only the parts that changed. The deleted file's return is direct evidence of that, not an inference from the object's status field.

### Delete a snapshot

```bash
# Delete a snapshot (the VM and its current disks are not affected)
oc delete vmsnapshot my-snapshot
```

## How long a snapshot and a restore took

The timings come from a shell loop that polled the object's own status field once a second (`readyToUse` for the snapshot, `status.complete` for the restore). The loop was bracketed by `date +%s.%N` before the `oc apply` and after the loop exited. The precision is roughly ±1 second from the polling interval, not sub-second.

| Operation | Storage | Time | What was timed |
|---|---|---|---|
| Snapshot create → `readyToUse: true` | Boot disk on `ocs-storagecluster-ceph-rbd-virtualization` (size not recorded separately from the VM's 2Gi guest memory) | **3.5s** | From `oc apply` of the `VirtualMachineSnapshot` to the polling loop first seeing `readyToUse: true` |
| Restore apply → `status.complete: true` | Same disk | **2.4s** | From `oc apply` of the `VirtualMachineRestore` to the polling loop first seeing `complete: true` |

Table: Snapshot and restore times for one small test disk

Both numbers are for one small, mostly-empty test disk on RBD block storage with no other snapshot activity on the cluster at the time. Do not extrapolate these to a large or busy disk -- CSI snapshot and restore time scales with the data actually written since the pool's last checkpoint, and Ceph load from other tenants' workloads was not controlled for. Time your own disks before relying on either number for a maintenance window or an RTO figure.

## Key differences from VMware snapshots

Roughly equivalent to VMware snapshots (an approximate mapping for orientation, not an IBM statement). The differences:

| VMware snapshots | KubeVirt snapshots |
|---|---|
| Chain of delta VMDKs (redo logs) | CSI VolumeSnapshots (copy-on-write at the storage layer) |
| Performance degrades with snapshot depth | No delta chain -- each snapshot is an independent point-in-time |
| Memory state can be included | Disk-only (no memory state) |
| VM can be running during restore | VM must be stopped to restore |
| "Snapshot Manager" in vCenter | `oc apply -f vmsnapshot.yaml` / `oc get vmsnapshot` |

Table: VMware snapshots compared with KubeVirt snapshots (an approximate mapping for orientation, not an IBM statement)

## Compare the backup options

| Feature | VM snapshots | OADP | Kasten K10 |
|---|---|---|---|
| Scope | Single VM | Namespace | Namespace (application-centric) |
| Scheduling | Manual only | Manual or CronJob | Built-in policy engine |
| Retention management | Manual deletion | Manual or basic rules | Full GFS rotation |
| Off-cluster export | No | Yes (object storage) | Yes (object storage, NFS, S3) |
| Application consistency | Yes (with guest agent) | Basic (CSI snapshots) | Yes (guest agent freeze + Kanister) |
| Restore granularity | Full VM restore | Namespace or resource-level | Namespace, application, or resource-level |
| VMware equivalent | VMware snapshots | vSphere Replication | Veeam Backup & Replication |

Table: Backup options compared (the VMware row is an approximate mapping for orientation, not an IBM statement)

VM snapshots are for quick rollback before changes: short-term, same-cluster, and **not a backup**. They live on the same Ceph cluster as the VM, so they do not survive what they would need to survive.

Veeam Kasten is IBM's documented path for production VM protection: scheduled backups, retention policies, application-consistent freeze, and export off the cluster. It needs an enterprise licence beyond five worker nodes.

OADP is for the Kubernetes-metadata side of a disaster-recovery design, typically alongside ODF Regional DR and RHACM. See [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md).

Whatever you choose, make sure at least one copy leaves the cluster, **and leaves the region**. ODF on local NVMe means the storage fails with the workers, and a backup in the same region does not survive the event most DR plans are written for.

Rehearse the restore and time it. The measured time to restore a real VM and get its application answering is your actual RTO. [53](53-disaster-recovery.md) has the rehearsal procedure.

## Key differences from VMware backup

| VMware backup concept | ROVS equivalent |
|---|---|
| Changed Block Tracking (CBT) | Not available -- uses CSI VolumeSnapshots (copy-on-write) |
| Instant VM Recovery | No equivalent -- restore creates new PVCs from snapshot data |
| VSS quiescing | QEMU guest agent filesystem freeze |
| Veeam VBR | Kasten K10 |
| vSphere API for Data Protection (VADP) | CSI snapshot interface |
| Per-VM backup job | Namespace-level by default (can filter with label selectors) |

Table: VMware backup concepts and their ROVS equivalents (an approximate mapping for orientation, not an IBM statement)

## Next steps

- [105 -- Back up ROVS VMs with OADP and IBM Cloud Object Storage](105-oadp-backup-for-rovs-vms.md) -- install OADP, connect it to IBM Cloud Object Storage, and back up and restore a VM.
- [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md) -- turning these backups into a recovery posture: RTO and RPO targets, cross-region replication with ODF Regional DR and RHACM, the rehearsal procedure, and what a second cluster actually costs.
- [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md) -- why a snapshot on the same Ceph cluster protects against a mistake and not against a failure.
- [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) -- storage classes, snapshot classes, and what changes if the cluster was built with File Storage for VPC.
