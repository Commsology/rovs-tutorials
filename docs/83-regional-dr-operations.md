# Running Regional DR on ROVS: known problems and their fixes
<!-- evidence: executed cluster=rovs-prod date=2026-10-27 -->
<!-- style: v1 danger=2 reason="a worker reload can silently break replication; adding a disk to a protected VM stops replication and leaves the DR copy stale or missing until it is resynced" -->

Problems that break a working Regional DR configuration on ROVS after you built it, each with its cause and fix, plus who owns the DR stack and what it costs.

This page follows [Part 4: fail over and relocate](82-regional-dr-fail-over-and-relocate.md). The landing page, [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md), compares the designs.

![Diagram: A production cluster and a DR cluster, each with a cephblockpool and a Submariner gateway node, joined by mirroring and Submariner links. A hub cluster runs RHACM. The VM's objects are copied to an S3 store by OADP.](images/83/regional-dr-problem-map.drawio.svg)

[Download the diagram](images/83/regional-dr-problem-map.drawio.svg) to edit it in draw.io.

The diagram shows where each known problem on this page occurs. The VM with the DR label keeps its disks in a replication group in the production cluster's `cephblockpool`, and ODF mirrors that group to the DR cluster. Submariner connects the two clusters through their gateway nodes. OADP copies the VM's Kubernetes objects to an S3 store. The hub cluster runs RHACM.

1. Submariner gateway labels go missing after a worker reload.
2. Replication stops after you add a disk to a protected VM.
3. The DRPC shows `Protected=False` when the guest freeze fails before the OADP copy.
4. The ACM console stops updating when the `multiclusterhub-operator` on the hub stops reconciling.

## Terms used on this page

- **Submariner**: the add-on that connects the two clusters' networks. It routes between clusters through gateway nodes.
- **Gateway node**: a worker that carries the label `submariner.io/gateway=true`. Submariner needs the label to route between clusters.
- **Ramen**: the disaster recovery operator. It adds protected disks to a replication group and decides whether a Failover or Relocate can go ahead.
- **DRPC** (`DRPlacementControl`): the resource that protects one application. Its `Protected` condition says whether the application is protected.
- **VRG** (`VolumeReplicationGroup`): the resource on a cluster that holds the volumes of one protected application. Its `ClusterDataProtected` condition says whether their data is protected.
- **Mirroring identity**: the identity under which ODF's storage driver mirrors a replication group and its disks to the DR cluster.
- **OADP**: the OpenShift API for Data Protection. In Regional DR it copies the VM's Kubernetes objects, such as the `VirtualMachine` and its `DataVolume`s, to S3.
- **vTPM** (virtual TPM): a TPM that KubeVirt gives a VM. A persistent vTPM keeps its state in a separate state volume.

## Why are Submariner gateway labels missing after a worker reload?

### What's happening

IBM documents that worker node upgrades can remove node labels, including the Submariner gateway labels that inter-cluster connectivity needs. See [Why is Submariner connectivity lost or gateway labels missing after an upgrade?](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-odf-rdr-submariner). When the labels go, Submariner cannot route between clusters, and ODF-DR replication and failover are disrupted.

A same-version reload of a passive gateway worker kept the label, and its gateway pod rejoined as the standby. <!-- ev: reload-passive-label --> A fix-pack reload of a passive gateway worker kept the label too. <!-- ev: reload-fixpack-label --> A reload of the active gateway worker moved the gateway role to the standby worker within about two minutes. DR syncs kept landing every 5 minutes while the worker was down, and the label was there when it came back. <!-- ev: reload-active-label -->

### Why it's happening

Fix packs for VPC bare metal workers are applied by reload (`ibmcloud ks worker reload`), and IBM applies them on a schedule. See [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md).

A reload of the active gateway worker is also a gateway failover. On Submariner 0.23.1 that breaks the cross-cluster routes as well, unless the [workaround CronJob](80-regional-dr-connect-clusters.md#step-3-fix-the-submariner-routing) is in place. With the label gone, nothing moves the gateway role to another worker, and the cluster runs on one gateway until you relabel.

!!! danger "A worker reload can silently break replication"
    Replication can be silently broken for weeks. The cluster is healthy, the VMs are running, and nothing complains until you fail over and find the secondary's data is a month old.

    Mirroring health on the `cephblockpool` degrades whatever the cause.

### How to fix it

After any worker reload, replace or upgrade on a Regional DR managed cluster, list the labels, reapply any that are missing, and confirm the gateway pods recover:

```bash
# After any worker reload, replace or upgrade on a Regional DR managed cluster
oc get nodes --show-labels | grep submariner

# Reapply where missing
oc label node NODE_NAME submariner.io/gateway=true

# Confirm the gateway pods recover
oc get pods -n submariner-operator
```

## Why did replication stop after I added a disk to a protected VM?

### What's happening

A blank 2 GiB disk added to a protected VM with the DR label, and hot-plugged into the running VM, was added to the VM's replication group within a minute. ODF's storage driver switched mirroring off and on for the whole group (`mirroring is disabled on the volume group`, then `enabled`, one second apart). <!-- ev: hotplug-add-disk -->

On the DR cluster, the existing disk's copy went to `split-brain` and its mirror daemon stuck in `stopping replay`. Production logged `image mirroring is not enabled`, then `rbd image/group status not found`, every few seconds. Replication stopped, and nothing more was copied until the manual recovery in the fix section.

!!! danger "Adding a disk can leave the DR copy stale or missing"
    Until the resync finishes, the DR copy is either stale or does not exist, and a full copy of every disk in the group follows. For large disks the full copy takes hours, not seconds.

### Why it's happening

The mirroring switch gave the group and the existing disk new mirroring identities on production. The DR cluster still held the copy under the old identities, so it could not continue the replication.

Other changes to the protected disks cause the same switch. <!-- ev: delete-protected-disk --> <!-- ev: add-vm-remove-label -->

| Change on production | Existing disk on DR | Replication |
|---|---|---|
| Add a disk to the protected VM | New identity, copied again in full | Stopped until the manual recovery |
| Delete a protected disk | New identity, copied again in full (the root disk, 2 GB used, 15 seconds) | Recovered by itself, `up+replaying` about 40 seconds after the delete |
| Add a second VM with a disk labelled `app=dr-test` | New identity, copied again in full | Recovered by itself. One sync was skipped |
| Remove the DR label from a disk | New identity, copied again in full. DR's copy of the unlabelled disk was deleted | Recovered by itself. One sync was skipped |
| Delete a VM whose disks are no longer protected | Unchanged | Unaffected |

Table: What each change to the protected disks did to replication

Removing the label also removed Ramen's own labels from the PVC and took the disk out of the group. The VM kept running on production with its disk no longer protected.

Repeating the hot-plug of a labelled blank disk into the running VM did not break replication. Both disks got new identities, DR copied them again in full at once, and no resync or mirror-daemon restart was needed. <!-- ev: hotplug-repeat -->

### How to fix it

Flag the group for resync on the DR cluster, then restart the mirror daemon. The mirror daemon was stuck and did not act on the flag by itself. DR then dropped its stale copy, took on the new identities and copied both disks again. With 2 GiB used, that took 15 seconds.

```bash
oc -n openshift-storage exec deploy/rook-ceph-tools -- \
  rbd mirror group resync ocs-storagecluster-cephblockpool/GROUP_NAME
oc -n openshift-storage delete pod -l app=rook-ceph-rbd-mirror
```

Adding a disk is a DR event: until the resync finishes, the DR copy is either stale or does not exist.

Growing a protected disk does not break replication. Editing the PVC of the 2 GiB data disk to 3 GiB did not change the group's or the disk's mirroring identities. The running guest saw 3 GiB without a restart, and at the next sync the DR copy was 3 GiB. The DRPC stayed `Protected=True`. You still grow the filesystem in the guest yourself. <!-- ev: resize-protected -->

## Why is a detached disk still copied to the DR cluster?

### What's happening

Detaching a disk from the VM does not remove it from DR. The data disk was unmounted in the guest and hot-unplugged (`virtctl removevolume --persist`). Its PVC kept the DR label, stayed in the replication group and was still copied at every sync. After a failover it would come back as a PVC that no VM uses. <!-- ev: detach-disk -->

### How to fix it

To stop protecting a disk, delete its PVC or remove the label that the DRPC selects on.

## Why does a failover bring back a VM that never starts?

### What's happening

When the DR label is removed from one disk of a labelled VM and the namespace is then failed over, the VM comes back on the DR cluster with its `DataVolume` but no PVC. The VM stays in `Provisioning` with the `DataVolume` `Pending` (`No PVC found`). It does not boot from an empty disk. <!-- ev: label-removed-failover -->

### Why it's happening

The restored `DataVolume` carries `cdi.kubevirt.io/storage.prePopulated`, so CDI waits for an existing disk and does not import a new one.

The disk's only copy was on production. The failover's cleanup step deletes the VMs there, and the disk belonged to the VM, so it was deleted with it. In this case, removing the DR label and then failing over lost that disk.

The VM definitions are captured every 5 minutes (`captureInterval: 5m0s`). A VM deleted on the DR cluster before a Relocate came back on production in the same stuck state, because the last capture still held it.

### How to fix it

Deleting the VM again on production, after the Relocate, removes it.

## Why is my Relocate stuck at Initiating after a disk resize?

### What's happening

A `Filesystem`-mode PVC that is waiting for its resize to finish can block a Relocate. The PVC was a 1 GiB `Filesystem`-mode volume that no pod used. Until a pod mounts it, the PVC shows `Resizing` and `FileSystemResizePending`, with the message "Waiting for user to (re-)start a pod to finish file system resize of volume on node." <!-- ev: resize-blocks-relocate -->

| Case | What Ramen did |
|---|---|
| The PVC was already protected, then grown to 2 GiB | The Ramen log showed `Requeuing due to failure to upload PV/PVC object to S3 store(s)` with `resize is in progress for pvc ibm-resize-fs`. The VRG still reported `ClusterDataProtected=True(Uploaded)`. A Relocate started at that point reached `WaitOnUserToCleanUp`, so the resize did not stop it. That Relocate later stopped for another reason: replication was down. |
| The PVC was grown **before** it joined the group, then given the label `app=dr-test` | After 90 seconds the VRG reported `ClusterDataProtected=False(Uploading)`. The DRPC showed `Protected=False(Progressing)`. The Ramen log repeated the same error nine times in two minutes. |
| Relocate started in that state | The DRPC stayed in `Initiating`. The message was "current cluster (the lab DR cluster) has not completed protection actions". |
| A pod mounted the PVC | Within 60 seconds the PVC showed 2 GiB and no resize condition. The VRG moved to `ClusterDataProtected=True(Uploaded)`. About one minute later the DRPC moved to `Relocating` and `WaitOnUserToCleanUp`. |

Table: What Ramen did in each resize case

### Why it's happening

A `Filesystem`-mode volume finishes its resize only when a pod mounts it. Until then Ramen cannot upload the PVC object.

### How to fix it

The VRG condition `ClusterDataProtected` and the Ramen log show what holds the Relocate. `oc get pvc -o yaml` shows the resize condition. Mounting the volume clears it.

## Why did my VM with a virtual TPM come up with a new TPM after a failover?

### What's happening

A virtual TPM's state volume is not protected by an ordinary label selector. Two CentOS Stream 9 VMs, each with a persistent vTPM (`devices.tpm.persistent: true`), sat in one protected namespace, and the DRPC selected PVCs with `app=dr-vtpm`. Each VM saved a hash of its TPM's endorsement key (`tpm2_createek`), which stays the same only while the TPM's state survives. <!-- ev: vtpm-label -->

- **The state volume carries one label, `persistent-state-for=<vm>`.** KubeVirt copies no other label onto it, so the DRPC selector did not choose it. The VRG did not list the state volume of `vtpm-a`. Read it with `oc get pvc -n NAMESPACE --show-labels`.
- **The VM that kept the default came up with a new TPM.** `vtpm-a` failed over with a new, empty state volume. Its endorsement key hash was `f1f92b8a...` on production and `9e9d0767...` on the DR cluster. Anything bound to that TPM, such as a BitLocker key or a sealed secret, would not unlock.
- **The state volume replicates if you add the selector label by hand.** On `vtpm-b` the state volume got `app=dr-vtpm`. The VRG then listed it, and after the failover the endorsement key hash was the same on both clusters, `b6c34a8c...`. A label added by hand is lost if KubeVirt recreates the volume.
- **The labelled volume blocked the failover.** The state volume is 11 MiB. Its request was 11114906 bytes, and the storage driver rounded the capacity up to 11Mi. Ramen read the difference as an unfinished resize. The Ramen log said `resize is in progress for pvc persistent-state-for-vtpm-b-...`, the VRG stayed at `ClusterDataProtected=False`, and a Failover patched at that point was held with "cannot start failover because workload is not protected". This is the same Ramen check as in the `Filesystem`-mode resize case, but here the volume was already mounted by a running VM, and the error stayed.

### Why it's happening

KubeVirt puts only `persistent-state-for=<vm>` on the state volume, so an `app=...` selector does not choose it. Once the volume is labelled, Ramen reads the gap between its request (11114906 bytes) and its capacity (11Mi) as an unfinished resize.

### How to fix it

Label the state volume by hand with the selector label (`app=dr-vtpm`). Then set its request equal to its capacity: `oc patch pvc <pvc-name> -n <namespace> -p '{"spec":{"resources":{"requests":{"storage":"11Mi"}}}}'` was accepted with no resize condition, the DRPC became `Protected=True`, the held Failover went ahead, and both VMs were created on the DR cluster 52 seconds after the patch. On the DR cluster the restored volume showed 12226397 bytes as both request and capacity.

A restart does not undo the fix. After `virtctl restart`, and again after `virtctl stop` and `virtctl start`, the same volume (same UID) still had the label and a request of `11Mi`. <!-- ev: vtpm-restart-recreate-failover --> A VM that is deleted and created again loses the fix. Deleting the VM deleted its state volume, and the same manifest applied again made a new state volume with a new name and UID, no `app=dr-vtpm` label, and the original request of 11114906 bytes. The label and the request are set again after every re-creation, and the TPM state of the first VM is gone.

A labelled state volume survives a Failover and a Relocate, and the TPM keeps its identity. The endorsement key hash was the same on production, after a Failover to the DR cluster, and after a Relocate back. Two things were needed by hand:

- **The root disk could not be a snapshot clone.** A `DataVolume` from the `centos-stream9` `DataSource` was a snapshot clone, and the group stayed unready for 40 minutes with the error "parent image ... is not enabled for mirroring". A container disk has no volume to mirror, so the group became ready in about two minutes.
- **The state volume on the DR cluster had to be deleted before the Relocate could finish.** After the VM on the DR cluster was deleted, the `DRPlacementControl` stayed at `WaitOnUserToCleanUp` until the state volume there (`oc delete pvc persistent-state-for-...`) was deleted too. The VM does not own it on the DR cluster. The volume's request was rewritten at each move (`11114906` on the first start, `11Mi` set by hand, then `12226397` on the DR cluster and `13337887` back on production) and the group stayed `Protected` throughout.

## Why did a BitLocker guest ask for the recovery key after a Relocate?

### What's happening

A Windows Server 2022 guest with BitLocker on `C:` (a TPM protector and a recovery password) unlocked on its own after a Failover. After a Relocate back to production, it stopped at the BitLocker screen "Enter the recovery key for this drive". <!-- ev: bitlocker -->

- **Failover: unlocked on its own.** `Get-BitLockerVolume` showed `FullyEncrypted`, protection `On`, `Unlocked`, with the protectors `Tpm` and `RecoveryPassword`. The endorsement key hash was the same as before, and a file written before the sync was there.
- **Relocate back to production: the recovery screen.** Ramen restored the two disks and the Secret on production, but no `VirtualMachine`. The VM was created again by hand from the same manifest, bound the restored disks, and stopped at the recovery screen. The guest agent never connected. The recovery key typed into the console started Windows, and the disk was intact. The endorsement key hash was different (`1f2d2437...` against `10941ca5...` before), so the TPM on production was a new one, not the one the disk's TPM protector was sealed to.

## Why does the DRPC show Protected=False after I added a filesystem to the guest?

### What's happening

Regional DR copies each VM's Kubernetes objects, such as the `VirtualMachine` and its `DataVolume`s, through OADP. Before each copy, OADP asks the guest agent to freeze the guest's filesystems. If the freeze fails, the copy fails, and the DRPC reports `Protected=False` with `KubeObjectsCaptureError: recipe reconcile failed for more than max attempts`.

### Why it's happening

A disk was formatted and mounted at `/mnt/data` without restoring its SELinux label, so it was `unlabeled_t`. The guest agent could not open it: <!-- ev: fsfreeze -->

```
guest-fsfreeze-freeze: failed to open /mnt/data: Permission denied
```

### How to fix it

Read OADP's log for `Freezing VMI failed` to find the failing guest:

```bash
oc -n openshift-adp logs deploy/velero | grep -o 'Freezing VMI failed.\{0,300\}'
```

Then run `restorecon -Rv /mnt/data` in the guest. The next copy succeeded, and the DRPC returned to `Protected=True` within a minute.

## Why can't one worker reach the other cluster from its host network?

### What's happening

Host-network traffic to the other cluster fails from one worker, but only while it is not a gateway. As a gateway, it uses a different table and works. <!-- ev: table-150 -->

- **Pod traffic from the same worker works.** So do replication and the worker's own Ceph traffic, which does not use table `150`.
- **The health check does not always show it.** Submariner's health check reported `error` for this worker at one time, and `connected` while the host path failed at another.

Nothing in this series' DR path uses host networking to reach the other cluster, so the effect was nil. It matters for a host-network workload that does.

### Why it's happening

Submariner 0.23.1 gives every worker that is not a gateway a routing table, `150`, for host-network traffic to the other cluster. Its default route points at the worker's OVN management gateway, the `.1` address of the worker's pod subnet. On five of the six workers it did. On the one worker whose pod subnet is the first in the range, `172.23.0.0/24`, it pointed at `172.23.0.0`, the network address itself.

A `.0` route is not always a failure. On a retest, the same worker still had `default via 172.23.0.0` in table `150`, and a host-network connection to the DR cluster's gateway succeeded every time over three minutes. The worker had resolved `172.23.0.0` to OVN's router address (`0a:58:a9:fe:01:01`), so the packets reached OVN anyway. <!-- ev: table-150-retest -->

### How to fix it

A `.0` route is not always a failure, so judge by the host path itself, not by the route. Check the table `150` route on every worker:

```bash
for n in $(oc get nodes -o name); do
  echo "$n $(oc debug -q $n -- chroot /host ip route show table 150 2>/dev/null)"
done
# "via ...1" is what the other workers get; "via <x>.<y>.<z>.0" is the route that failed here
```

## Why has the ACM console stopped updating?

### What's happening

In one build, the `multiclusterhub-operator` on the hub stopped reconciling and the ACM console showed stale status. This is a hub-side symptom, not a managed-cluster one. It shows up as the ACM console looking wrong or stale everywhere, not as any one application's DR status.

### Why it's happening

In that build the cause was a stuck leader-election lease.

### How to fix it

In that build, deleting the lease made the operator re-acquire it.

```bash
oc delete lease multicloudhub-operator-lock -n open-cluster-management
oc logs -n open-cluster-management deployment/multiclusterhub-operator --tail=20 -f
```

## The DR stack is yours, including its updates

IBM states that for the optional Regional DR operators, "You are responsible for managing these operators, including but not limited to updating, monitoring, recovery, and re-installation." See [the IBM upgrade page](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_upgrade).

The ODF Multicluster Orchestrator version must track the ODF version on the managed clusters, and ODF on a ROVS cluster moves when the add-on moves. Upgrading a Regional DR environment has its own ordering constraints, so it is a change with a plan, not an operator update.

## Everything here is separately licensed

| Component | Licence |
|---|---|
| **RHACM** | Separate purchase. It appears in **neither** the OVE nor the OCP entitlement column. |
| OADP | Included with OpenShift, but you own its operation |
| Veeam Kasten | BYOL; the embedded edition is non-production, unsupported, and capped at five worker nodes |
| The second cluster's OVE licence | Full per-instance-hour bare metal charge, running continuously |
| Cloud Object Storage | Capacity plus operations, for backups and for Thanos if you also run RHACM observability |

Table: The licence of each Regional DR component

The second cluster is the dominant cost and it is a running cost, not a capital one.

## Where these come from

- IBM: [Why is Submariner connectivity lost or gateway labels missing after an upgrade?](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-odf-rdr-submariner)
- IBM, ODF Regional DR for Red Hat OpenShift on IBM Cloud: [setup](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_roks), [verify](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_verify) and [upgrade](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_upgrade)
- IBM: [the ROVS limitations page](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations)
- Red Hat: [Configuring ODF disaster recovery for OpenShift workloads](https://docs.redhat.com/en/documentation/red_hat_openshift_data_foundation/4.21/html/configuring_openshift_data_foundation_disaster_recovery_for_openshift_workloads/index), version 4.21
- Red Hat: [Installing and upgrading Red Hat Advanced Cluster Management](https://docs.redhat.com/en/documentation/red_hat_advanced_cluster_management_for_kubernetes/2.16/html-single/install/index), version 2.16

## Next steps

- [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md): the landing page, which compares the designs and links every part.
- [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md): how worker reloads and fix packs are applied.
