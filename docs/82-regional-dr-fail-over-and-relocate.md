# Fail over and relocate a ROVS VM with Regional DR
<!-- evidence: executed cluster=rovs-prod date=2026-10-27 -->
<!-- style: v1 -->

Part 4 of 4. Fail a protected ROVS VM over to the DR cluster, prove its data came with it, relocate it back, and boot a test copy from the replica.

![Diagram: the ten steps of a failover and a relocate driven from the hub, and the five steps of a hand-built test copy on the DR cluster.](images/82/failover-relocate.drawio.svg)

[Download the diagram](images/82/failover-relocate.drawio.svg) to edit it in draw.io.

The diagram has three rows of numbered steps, marked as a hub action, something you do, or a result. In the failover, you patch the DRPC `dr-test` on the hub with the action `Failover` and the DR cluster as `failoverCluster`. The VM `dr-vm-1` is `Running` on the DR cluster 81 seconds later. The DRPC stops at `WaitOnUserToCleanUp`. You delete the VM, and every disk the VM does not own, on production. Replication reverses, and the DR cluster shows `Protected` as the new primary about 5 minutes after the cleanup begins. In the relocate, you patch the DRPC with the action `Relocate` and the production cluster as `preferredCluster`. The DRPC runs `PreparingFinalSync` and stops at `WaitOnUserToCleanUp` again. You delete the VM on the DR cluster. The VM is `Running` on production about 2 minutes 15 seconds after the relocate begins, and the DRPC shows `Protected` again two minutes later. The third row builds a test copy by hand on the DR cluster. No DRPC, Ramen or ACM step runs. You clone the newest `non_primary` snapshot of the read-only replicated Ceph image into `testfo-VM_NAME` and flatten it. You give it a PV and a PVC, `testfo-root`, in the namespace `dr-testfo`, and boot the VM `testfo-VM_NAME` with no network. Production still shows `Protected=True`.

## Terms used in this tutorial

- **DRPC** (DRPlacementControl): the resource on the hub that holds the DR state of one protected application, in the application's namespace. Its `action` field starts a failover or a relocate.
- **Hub**: the cluster that runs RHACM and holds the DRPC. The commands in this page use `KC_HUB`, `KC_DR` and `KC_PROD` for the kubeconfig files of the hub, the DR cluster and the production cluster.
- **Ramen**: the DR component that acts on the DRPC. For a discovered application it deletes nothing on the old primary cluster.
- **WaitOnUserToCleanUp**: the DRPC state in which Ramen waits for you to delete the application on the old primary cluster.
- **RBD mirroring**: the snapshot-based asynchronous replication of Ceph block images between the two clusters that Regional DR uses.
- **RPO** (recovery point objective): the window of data loss. With Regional DR it is proportional to the replication interval.
- **RTO** (recovery time objective): the time from the start of a failover until the application is available.
- **Crash-consistent**: a recovered disk is in the state a power cut leaves.
- **Ceph tools pod**: the `rook-ceph-tools` pod, which provides the `rbd` command on the DR cluster. ROVS does not run it by default.
- **Group snapshot**: the one Ceph snapshot that each replication interval takes across all the protected disks in a namespace.

## Before you begin

- Complete [81 -- Protect a ROVS virtual machine with ODF Regional DR](81-regional-dr-protect-a-vm.md). You need a VM that the DRPC reports as `Protected`.
- The commands use the namespace `dr-test`, the VM `dr-vm-1` and the DRPC `dr-test` in the namespace `openshift-dr-ops`. Replace `KEY` with the path to the VM's SSH private key.
- The test copy in "Test failover: there is no built-in mode, but you can build one from the replica" needs a VM that is already protected (Part 3, Step 4, in [81 -- Protect a ROVS virtual machine with ODF Regional DR](81-regional-dr-protect-a-vm.md)). In that section, set `APP_NAMESPACE`, `VM_DISK_PVC`, `IMAGE_NAME`, `GROUP_NAME` and `VM_NAME` to your own values: the protected VM's namespace, its disk's PVC, the disk's Ceph image name from step 2, the Ceph group name, and the VM's name. The namespace `dr-testfo` and the deny-all `NetworkPolicy` are yours to create; this series has no commands for them.

## Step 1: Fail over and prove the data came with it

A VM that starts on the DR cluster proves the definition moved. It does not prove the disk did. Put a marker in the guest and read it on the other side.

!!! danger "Failover loses the writes made after the last completed mirror sync"
    With a 5-minute replication interval, a failover loses up to 5 minutes of writes.

Write a line to a file in the VM before a mirror sync, and another line after it:

```bash
virtctl ssh cloud-user@vm/dr-vm-1 -n dr-test -i KEY --local-ssh-opts="-o IdentitiesOnly=yes" \
  -c 'echo "line3 $(date -u +%FT%TZ) before-sync" | sudo tee -a /var/dr-marker; sudo sync'
# ...wait for lastGroupSyncTime to pass that time, then:
virtctl ssh cloud-user@vm/dr-vm-1 -n dr-test -i KEY --local-ssh-opts="-o IdentitiesOnly=yes" \
  -c 'echo "line4 $(date -u +%FT%TZ) after-sync" | sudo tee -a /var/dr-marker; sudo sync'
```

`IdentitiesOnly=yes` matters if your SSH agent holds several keys. Without it, `virtctl ssh` fails with a bare `exit status 255`.

Then fail over, from the hub:

```bash
KUBECONFIG=$KC_HUB oc patch drpc dr-test -n openshift-dr-ops --type merge \
  -p '{"spec":{"action":"Failover","failoverCluster":"<your-dr-cluster>"}}'

KUBECONFIG=$KC_DR oc get vm -n dr-test         # Running
```

<!-- ev: failover-81s -->
The VM is `Running` on the DR cluster 81 seconds after the patch. Its marker file holds every line written before the sync. The line written two minutes after that sync is gone. That is the data loss a 5-minute interval allows.

The DRPC then stops at `WaitOnUserToCleanUp`. For a discovered application, Ramen does not delete anything on the old primary; you do. Run this only if the old primary still exists. After a real region loss it does not exist, and you clean up when the region returns:

```bash
KUBECONFIG=$KC_PROD oc delete vm -n dr-test dr-vm-1
```

<!-- ev: unowned-disk-cleanup -->
Delete every protected disk that the VMs do not own, too. A disk created as its own DataVolume and hot-plugged into a VM is not deleted with the VM. The DRPC waits at `WaitOnUserToCleanUp` with `PeerReady=False` until you delete the disk by hand:

```bash
KUBECONFIG=$KC_PROD oc delete dv -n dr-test dr-vm-1-data2
```

The same applies on the DR cluster before a relocate.

<!-- ev: relocate-215s -->
Replication then reverses. The old disk takes about 2.5 minutes to go, and the DR cluster shows `Protected` as the new primary about 5 minutes after the cleanup begins. Do not relocate until the DRPC shows `Protected` again.

## Step 2: Relocate back without losing anything

Relocate is the planned move home. It makes a final sync before switching, so writes made on the DR cluster come back. To check this, write a line on the DR cluster two minutes after its last sync. The line is on production after the relocate.

```bash
KUBECONFIG=$KC_HUB oc patch drpc dr-test -n openshift-dr-ops --type merge \
  -p '{"spec":{"action":"Relocate","preferredCluster":"<your-cluster>"}}'
```

The DRPC runs `PreparingFinalSync`, then stops at `WaitOnUserToCleanUp` again. Delete the VM on the DR cluster:

```bash
KUBECONFIG=$KC_DR oc delete vm -n dr-test dr-vm-1
KUBECONFIG=$KC_DR oc get pods -n dr-test        # no virt-launcher pod left
```

If a `virt-launcher` pod hangs in `Error` or `Terminating`, it keeps the disk mounted and the relocate waits forever. If the pod does not go away by itself, delete it:

```bash
oc delete pod -n dr-test -l kubevirt.io=virt-launcher --force --grace-period=0
```

<!-- ev: relocate-215s -->
The VM is `Running` on production about 2 minutes 15 seconds after the relocate begins, with the line written on the DR side intact, and `Protected` again two minutes later. Failover, cleanup and relocate together take twelve minutes.

## Failover and relocate

Failover is an administrator action, not an automatic response. Each protected application has its own `DRPlacementControl` (DRPC) resource in its namespace on the hub. Failing over means setting that resource's `action` and `failoverCluster`. The ACM console buttons do this for you.

| Action | What it does | When |
|---|---|---|
| **Failover application** | Unplanned move of the application and its state to the secondary cluster | The primary region is unavailable |
| **Relocate application** | Planned move back to the previously deployed cluster. The Ramen project's usage guide says a final data replication is performed before the application starts on the target ([Ramen usage guide](https://github.com/RamenDR/ramen/blob/main/docs/usage.md)). Red Hat says relocation ensures no data loss because all peer clusters are available | The primary is healthy again, at a time you choose |

Table: The two DRPC actions
<!-- ev: relocate-final-sync -->

To inspect what protection an application has, run these on the hub:

```bash
# On the hub -- inspect what protection an application currently has
oc get drpc -A
oc describe drpc APP_DRPC -n APP_NAMESPACE
```

The data loss on failover is bounded by the replication interval: with a 5-minute policy, up to 5 minutes of writes.

### A transient Error pod is not a failed failover

<!-- ev: test-status-on-the-page -->
In a failover of three VMs together, one `virt-launcher` pod briefly showed `0/1 Error` on the DR cluster while the other two came straight up `Running`. It was not a sign of data loss or a broken failover. It settled to `Running` within a few minutes, like the others. Check the VM's own boot and application state once it settles, not the pod status alone.

### Recovery is crash-consistent, not application-consistent

Red Hat notes that VMs "typically act similarly to pod-based workloads during both relocate and failover", and that on restart the operating system can perform crash recovery.

As an approximate mapping for orientation, not a Red Hat statement, this is closer to a vSphere host power-cut than to a quiesced snapshot. A filesystem journal replays. A database runs its own recovery. An application that was mid-write may need attention. Application-level consistency needs consistency groups plus quiescing on top, which is additional design work. Replication does not provide it.

A DR test therefore includes starting the application and checking it, not only confirming that the VM booted.

### Test failover and relocate with a real VM

Red Hat's documented test is to deploy a sample application, assign the DR policy, fail it over, verify the pods moved, then relocate it back and verify they moved back.

Running the same test with a real VM that carries real data, and timing it, gives the measured failover-to-application-available duration. That duration is the actual RTO. Relocate is part of the test, because coming back is half of the runbook.

## Replication interval and data loss

Regional DR is snapshot-based asynchronous RBD mirroring. Red Hat's OpenShift Virtualization documentation states the consequence: because it "uses snapshot-based replication intervals, the window of data loss is proportional to the replication interval length."

The minimum interval Red Hat documents is one minute. The units are minutes, hours or days. Red Hat publishes no default, because the console makes you choose. The worked examples in both Red Hat's and IBM's documentation use 5 or 10 minutes.

A policy's interval is fixed once created. To offer more than one RPO tier, create more than one `DRPolicy`, each with its own name and interval, over the same pair of clusters. For example, `eu-de-us-east-5m` for the tier-one VMs and `eu-de-us-east-1h` for everything else. Because the interval cannot change afterwards, decide the tiers before you create the first policy.

The observed RPO is the interval plus the time each snapshot takes to transfer. ODF reports it: read `LastGroupSyncTime` and the console's Recovery Point Objective view.

## Test failover: there is no built-in mode, but you can build one from the replica

ODF Regional DR has no test failover. SRM and Zerto can start a copy of a protected VM at the recovery site while production keeps running. A `DRPlacementControl` accepts only `Failover` or `Relocate` in its `action` field. When Red Hat's DR guide says "test failover", it means a real failover of a sample application.

<!-- ev: test-failover-copy -->
You can build a test copy by hand from the replicated disk. The copy VM boots on the DR cluster with no network. Its files match production. Production stays `Protected`, and a new replicated snapshot arrives while the copy runs. From the clone to a booted copy takes under five minutes.

On the DR cluster, each protected disk is a read-only Ceph image. Every replication interval adds a snapshot to it. You clone the newest of those snapshots into a new, writable image, and boot a VM from the clone in a namespace of its own.

### 1. Turn on the Ceph tools pod on the DR cluster

ROVS does not run the Ceph tools pod by default. On ODF 4.21 the setting is on the `StorageCluster`. The older `OCSInitialization` field no longer exists, and patching it prints a warning and changes nothing.

```bash
oc -n openshift-storage patch storagecluster ocs-storagecluster --type merge \
  -p '{"spec":{"enableCephTools":true}}'
oc -n openshift-storage wait pod -l app=rook-ceph-tools --for=condition=Ready --timeout=120s
```

### 2. Find the disk's image name

Read it on the production cluster, from the VM's PV:

```bash
oc get pv "$(oc -n APP_NAMESPACE get pvc VM_DISK_PVC -o jsonpath='{.spec.volumeName}')" \
  -o jsonpath='{.spec.csi.volumeAttributes.imageName}{"\n"}'
```

### 3. Clone the newest replicated snapshot, then flatten the clone

Run this on the DR cluster. Two details matter:

- `rbd` uses the old clone method by default here, because the Ceph cluster allows `luminous` clients. The old method needs a protected snapshot, and you cannot protect a snapshot on a read-only replica. It fails with `parent snapshot must be protected`. `--rbd-default-clone-format 2` asks for the newer method for this one command, and changes no cluster setting.
- The tools pod has a 256 MiB memory limit. A default `rbd flatten` is killed for running out of memory (`OOMKilled`). With two parallel operations, a 20 GiB disk with 2 GiB used flattened in five seconds.

```bash
oc -n openshift-storage exec deploy/rook-ceph-tools -- sh -c '
  P=ocs-storagecluster-cephblockpool; I=$P/IMAGE_NAME
  SID=$(rbd snap ls --all $I | awk "/non_primary/{id=\$1} END{print id}")
  rbd clone --rbd-default-clone-format 2 --snap-id $SID $I $P/testfo-VM_NAME
  rbd flatten --no-progress --rbd-concurrent-management-ops 2 $P/testfo-VM_NAME'
```

Flatten the clone. An unflattened clone depends on a replication snapshot that the mirror daemon deletes at the next interval. The pool mirrors only images that are marked for it, so the new image does not replicate back to production.

For a VM with several disks, clone every disk from the same group snapshot. ODF 4.21 replicates all the protected disks in a namespace as one Ceph group, and each replication interval takes one group snapshot across all of them. Each disk's replicated snapshot name ends with that group snapshot's ID, so you can match them. Take the newest group snapshot that is `created` and `copied`, not one still `creating`:

```bash
oc -n openshift-storage exec deploy/rook-ceph-tools -- sh -c '
  P=ocs-storagecluster-cephblockpool; G=$P/GROUP_NAME        # csi-vol-group-..., from "rbd info" of any disk
  GS=$(rbd group snap ls $G | awk "/non-primary/ && / created / && /copied/ {id=\$1} END{print id}")
  for img in $(rbd group image list $G | cut -d/ -f2); do
    SID=$(rbd snap ls --all $P/$img | awk -v g="$GS" "\$2 ~ g\"\$\" {print \$1}")
    rbd clone --rbd-default-clone-format 2 --snap-id $SID $P/$img $P/testfo-$img
    rbd flatten --no-progress --rbd-concurrent-management-ops 2 $P/testfo-$img
  done'
```

### 4. Give the clone a PV and a PVC in a new namespace

Use a namespace that no DR placement manages, so Ramen leaves it alone. The PV is a static ceph-csi volume. Copy the secret, pool and map options from your RBD `StorageClass`. `volumeHandle` must be the clone's exact image name. With a wrong name the PVC still binds, and the VM's pod then waits with `MapVolume.SetUpDevice failed ... image not found`.

```yaml
apiVersion: v1
kind: PersistentVolume
metadata:
  name: testfo-VM_NAME
spec:
  capacity: {storage: 20Gi}             # the source disk's size
  accessModes: [ReadWriteMany]
  volumeMode: Block
  persistentVolumeReclaimPolicy: Retain
  storageClassName: ""
  claimRef: {namespace: dr-testfo, name: testfo-root}
  csi:
    driver: openshift-storage.rbd.csi.ceph.com
    volumeHandle: testfo-VM_NAME
    nodeStageSecretRef: {name: rook-csi-rbd-node, namespace: openshift-storage}
    volumeAttributes:
      clusterID: openshift-storage
      pool: ocs-storagecluster-cephblockpool
      staticVolume: "true"
      imageFeatures: layering,deep-flatten,exclusive-lock,object-map,fast-diff
      mounter: rbd
      mapOptions: krbd:rxbounce
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: testfo-root, namespace: dr-testfo}
spec:
  accessModes: [ReadWriteMany]
  volumeMode: Block
  storageClassName: ""
  volumeName: testfo-VM_NAME
  resources: {requests: {storage: 20Gi}}
```

### 5. Boot the copy with no network

Set `autoattachPodInterface: false` and give the VM no networks, so it cannot take production's address or talk to production's services. A deny-all `NetworkPolicy` in the namespace adds a second barrier. Do not attach the production VM's cloud-init disk. The copy is a new instance to cloud-init, so it runs the first-boot commands again, and those commands would overwrite the file that proves which data the copy holds.

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata: {name: testfo-VM_NAME, namespace: dr-testfo}
spec:
  runStrategy: Always
  template:
    spec:
      domain:
        cpu: {cores: 1}
        memory: {guest: 2Gi}
        devices:
          autoattachPodInterface: false
          disks:
          - {name: root, disk: {bus: virtio}}
      networks: []
      volumes:
      - name: root
        persistentVolumeClaim: {claimName: testfo-root}
```

With no network there is no SSH. Check the copy through its serial console log (`oc logs <virt-launcher pod> -c guest-console-log`) and the `AgentConnected` condition on the VMI. To see files, give the copy its own one-line cloud-init script that writes them to the kernel log, which appears in the console log:

```yaml
      - name: cloudinit
        cloudInitNoCloud:
          userData: |
            #cloud-config
            runcmd:
            - ["sh", "-c", "while read l; do echo \"TESTFO $l\" > /dev/kmsg; done < /var/dr-marker"]
```

Three details apply to this script. Writing to `/dev/ttyS0` works once and can fail the next time with `write error: Input/output error`; `/dev/kmsg` works. A plain `runcmd` line containing a colon followed by a space is read as a YAML key and the command fails; the list form in this script avoids that. And cloud-init runs the script once per instance, which KubeVirt ties to the VM's name, so to run a changed script, create the VM under a new name.

### 6. Check production, then clean up

On the hub, the DRPC must still show `Protected=True`. On the DR cluster, `rbd snap ls --all` must show a newer `non_primary` snapshot than the one you cloned. Then delete the namespace, the PV (its reclaim policy is `Retain`), the image (`rbd rm`), and turn the tools pod off again.

## What the hand-built test copy gives you, and what it does not

<!-- ev: test-failover-two-disk -->
With a two-disk VM, the copy is the last completed sync, and both disks come from the same moment. A line written to both disks before a sync was in both copies. A line written to both disks after the sync was in neither.

- **It tests the data, not the runbook.** No DRPC, Ramen or ACM step runs. A real failover can still fail in ways this test cannot show.
- **Networking is yours.** A copy with no network proves the guest boots and the data is there. To test the application you need an isolated network for it, and ROVS has no ready-made isolated test network like SRM's.
- **Several VMs are only consistent if they share a group.** The group snapshot covers the protected disks of one DR-protected namespace.

## Where these come from

- IBM: [ODF Regional DR setup for Red Hat OpenShift on IBM Cloud](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_roks) and [verify](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_verify).
- Ramen project: [usage guide](https://github.com/RamenDR/ramen/blob/main/docs/usage.md), the steps of a relocate.
- Red Hat: [Configuring ODF disaster recovery for OpenShift workloads](https://docs.redhat.com/en/documentation/red_hat_openshift_data_foundation/4.21/html/configuring_openshift_data_foundation_disaster_recovery_for_openshift_workloads/index), version 4.21.

## Next steps

After Step 2 the VM runs on production and is `Protected` again. Clean up a test copy as step 6 of the test failover describes.

- [83 -- Running Regional DR on ROVS: known problems and their fixes](83-regional-dr-operations.md): known problems and their fixes.
- [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md): the choice of DR design, and the other parts of this series.
