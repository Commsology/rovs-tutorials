# Recover a machine from a RackWare node image on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="Run by this series' RackWare proof of concept on rovs-test-cluster. Part 1 (build the RMM) run 18-19 September 2026, licence in use by 20 September. Part 2: OADP backup run 19 September 2026 and its record read back from the cluster on 27 September; a VirtualMachineSnapshot of the RMM was taken. NOT run: any restore (same cluster or another cluster), the snapshot rollback, and rwadm backup/restore. Part 3 (second sync node) run 23-25 September 2026." -->
<!-- style: v1 danger=2 reason="answering No to installer question 5 or 9 makes a later recovery fail; an enabled node breaks passthrough direct syncs and strands the target" -->

Capture a source into a RackWare sync node's ZFS pool, sync to it, and recover a machine from that image on a ROVS cluster, with timings from one run.

By the end of this page you have captured and synced a source onto the sync node, spread syncs across the RMM and the node, and recovered a machine from an image that lives on the node. Everything on this page about capacity was measured here, not taken from RackWare. RackWare's manuals describe a node only as a place where an image is stored.

![Diagram: the sync node pulls from the source and holds the image, and sends the data to the target during a recovery, while the RMM only directs.](images/89/node-image-recovery.drawio.svg)

[Download the diagram](images/89/node-image-recovery.drawio.svg) to edit it in draw.io.

The diagram shows the RMM (4 vCPU, 31 GB RAM, 496 GB pool) directing the sync node `node2` at `172.17.2.90`, which has the pool `rwzpool2` (100 GiB) and the image `rackware-src2-N2`. The source `rackware-src2` at `172.17.2.153` is captured and synced into `node2`; the capture ran at 46.9 MB/s. The source `rackware-src` syncs into an image on the RMM. In the recovery, `node2` sends the data to the target `src2-tgt` in the namespace `rackware-spike-dr`, at up to 322 MB/s. The RMM received at most 27 kB/s during the capture and at most 90 kB/s during the recovery, so no data passed through it.

## Terms used in this tutorial

- **RMM** (RackWare Management Module): the RackWare server that this series builds as a virtual machine on a ROVS cluster. It is also a node, named `RMM`.
- **Sync node**: a second machine that does RackWare's copying. It pulls from the source directly, writes into its own ZFS pool, and uses its own CPU.
- **Source**: the machine RackWare protects. The licence counts source servers.
- **Target**: the machine a recovery writes to.
- **Image**: the copy of a source that RackWare keeps, on the RMM or on a node.

## Before you start

- [88 -- Add a second RackWare sync node to the RackWare RMM on ROVS](88-add-a-second-rackware-sync-node.md) leaves you with `node2` added to RackWare and taken out of automatic selection. This page needs both.
- A Linux source that RackWare already protects, with its data on LVM. Here that is `rackware-src2`. [119 -- Fail over Linux VMs and Direct Assign with RackWare on ROVS](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md#part-2-fail-a-linux-machine-over-and-back) shows a protected source in use.
- A free licence slot, **if** the source you put on the node is new to this RMM. See Step 1.

## Values

```sh
RMM=192.168.200.10
NS=rackware-spike                     # namespace of the node and the source
NODE=node2        NODE_VM=rackware-node2   NODE_IP=172.17.2.90   POOL=rwzpool2
SRC=rackware-src2 SRC_IP=172.17.2.153
IMG=rackware-src2-N2                  # the image that lives on the node
TGT=src2-tgt      TGT_NS=rackware-spike-dr   TGT_IP=<read in Step 4>
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }        # run on the RMM
```

Every sync machine in the tests had 4 vCPU. `node2` had 16 GiB RAM and a 100 GiB pool. The RMM had 31 GB RAM and a 496 GB pool. `node2`, `rackware-src2` and `src2-tgt` were on the pod network only, so their addresses are pod addresses.

## Put an image on the node

### Step 1: Capture a source into an image on the node

Check the licence first if the source is new to this RMM.

```sh
r "rw rmm show"
```

The licence counts **source servers**. The first operation on a new source uses a slot. Later operations on the same source are free. Targets and sync nodes used no slot, and `rw node add` said nothing about a licence. `rackware-src2` was already registered, so this step used no slot.

```sh
r "rw host capture $SRC --image $IMG --node $NODE"
```

Expect, near the start:

```
Capturing rackware-src2: Querying utilities on the node
Capturing rackware-src2: Updating utilities on the node
```

Then check in the job log that the node did the work. The command prints the job log's path.

```sh
r "grep -a 'Using node' /var/log/rackware/by-jobid/<jobid>.log"
```

Expect `Using node node2 for image capture.`

The capture took 326 s for 12.7 GB. The 10.5 GB data volume arrived at 46.9 MB/s; on the RMM a capture ran at 44.2 MB/s. The RMM received at most 27 kB/s and averaged 98.9% CPU idle, so no data passed through it.
<!-- ev: node-image-timings -->

The capture ties the source to the new image. This was seen on `win-src`. Syncs into the source's old image on the RMM are then refused (see [If something goes wrong](#if-something-goes-wrong-with-a-node)).
<!-- ev: capture-ties-source -->

### Step 2: Sync to the node

```sh
r "rw image sync $SRC --image $IMG --node $NODE"
```

Always name `--node` for a sync into a node image. The node is disabled for automatic selection (see [88 -- Add a second RackWare sync node to the RackWare RMM on ROVS](88-add-a-second-rackware-sync-node.md)), and every node sync in the tests named it.

The sync took 135 s for 5 GB changed, against 136 s for the same sync on the RMM. The RMM spent about 2% of its CPU directing it (98.0% average idle).
<!-- ev: node-image-timings -->

### Step 3: Spread syncs across the RMM and the node

Start the syncs at the same moment: those whose image is on the RMM without `--node`, those whose image is on the node with it.

```sh
r "( rw image sync rackware-src  --image rackware-src-IMG > /root/a.txt 2>&1 ) &
   ( rw image sync $SRC --image $IMG --node $NODE      > /root/b.txt 2>&1 ) &
   wait"
```

In the tests, 5 GB was changed on each source first by rewriting 500 of its 10 MB files with random bytes.

The table shows what was measured, with 5 GB changed per source and no errors in any job.

| Run | Syncs on RMM / node2 | Sync times | RMM busy, average | node2 busy, average |
|---|---|---|---|---|
| RMM alone | 1 / 0 | 143 s | 14% | -- |
| RMM alone | 3 / 0 | 146 to 166 s | 51% | -- |
| Split | 2 / 2 | 145 to 170 s | 33% | 30% |
| Split | 3 / 2 | 144 to 170 s | 48% | 27% |
| RMM alone | 5 / 0 | 151 to 171 s, median 158 s | 72%, lowest idle 7% | -- |

Table: Sync times and CPU load with syncs on the RMM alone and split across the RMM and node2

- **Each machine's load followed only the syncs it carried.** With three on the RMM and five running in all, the RMM's load matched the run where it carried three and nothing else ran.
- In one run, five syncs on the 4-vCPU RMM slowed each by 6% to 20% and left 7% CPU idle at the lowest point. 
  <!-- ev: five-concurrent-syncs -->

- **Capacity was added one machine at a time, for two machines.** `node3` was built but never synced, because the licence had no slots left.
- Every figure is from one cluster. Nothing crossed a region.

A 4-vCPU sync machine carried five concurrent syncs, in one run.
<!-- ev: node-image-timings -->

## Recover from the node image

### Step 4: Build and register a target for the recovery

The target is RHEL 9, BIOS, 30 GiB root, a **blank** 25 GiB disk that RackWare lays out itself, pod network only. Put your RMM's key in it, as in Step 1 of [88 -- Add a second RackWare sync node to the RackWare RMM on ROVS](88-add-a-second-rackware-sync-node.md).

The manifest:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: src2-tgt
  namespace: rackware-spike-dr
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: src2-tgt-root
    spec:
      sourceRef:
        kind: DataSource
        name: rhel9
        namespace: openshift-virtualization-os-images
      storage:
        resources:
          requests:
            storage: 30Gi
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  - metadata:
      name: src2-tgt-data
    spec:
      source:
        blank: {}
      storage:
        resources:
          requests:
            storage: 25Gi
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  template:
    metadata:
      labels:
        kubevirt.io/domain: src2-tgt
    spec:
      domain:
        cpu:
          cores: 2
        memory:
          guest: 4Gi
        devices:
          disks:
          - bootOrder: 1
            disk:
              bus: virtio
            name: rootdisk
          - disk:
              bus: virtio
            name: datadisk
            serial: ol7data
          - disk:
              bus: virtio
            name: cloudinit
          interfaces:
          - masquerade: {}
            model: virtio
            name: default
      networks:
      - name: default
        pod: {}
      volumes:
      - dataVolume:
          name: src2-tgt-root
        name: rootdisk
      - dataVolume:
          name: src2-tgt-data
        name: datadisk
      - cloudInitNoCloud:
          networkData: |
            version: 2
            ethernets:
              eth0:
                dhcp4: true
          userData: |
            #cloud-config
            hostname: src2-tgt
            ssh_pwauth: false
            disable_root: false
            users:
            - name: root
              ssh_authorized_keys:
              - <your public key>
              - <the RMM's public key>
        name: cloudinit
```

Save the manifest as `src2-tgt.yaml`, with the keys filled in.

```sh
oc apply -f src2-tgt.yaml
oc get vmi $TGT -n $TGT_NS -w
```

Write its address into `TGT_IP`. Then register it as the source's target:

```sh
r "rw host discover $TGT_IP -n $TGT --os linux --type target --source $SRC"
r "rw host modify $SRC --target $TGT --sync-type stage12"
```

A target uses no licence slot.

### Step 5: Put fresh data into the node image

Write a marker file on the source, so you can prove the recovery carried new data. A marker command such as the one in [119 -- Fail over Linux VMs and Direct Assign with RackWare on ROVS](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md#step-1-record-the-source) does this. Then:

```sh
r "rw image sync $SRC --image $IMG --node $NODE"
```

### Step 6: Recover from the node image

```sh
date -u +%T
r "rw image sync $IMG --target $TGT"
```

Do not add `--node`. RackWare found the image's node by itself, although `node2` is disabled for automatic selection. That setting governs choosing a node for a new sync, not reading an image that already lives on one.

Expect, at the end:

```
Syncing src2-tgt: src2-tgt booted successfully
Image sync done:
Image:  rackware-src2-N2
Target: src2-tgt
```

The recovery took 158 s with no errors. `node2` sent the data, at up to 322 MB/s. The RMM received at most 90 kB/s. The 10.5 GB data volume took 39 s, about 270 MB/s. So a node also takes the recovery load off the RMM.
<!-- ev: node-image-timings -->

### Step 7: Check the recovered machine

The recovered machine now has the source's SSH host key, so the RMM's saved key for `$TGT_IP` no longer matches. Turn the saved-key check off for this one command:

```sh
r "ssh -o StrictHostKeyChecking=no root@$TGT_IP 'hostname; vgs; ls /srv'"
```

Expect hostname `rackware-src2`, the volume group `vg_bulk` that RackWare built on the blank disk (`lv_bulk`, 14 GB in the test), and your marker file.

## If something goes wrong with a node

| You see | It means | Do |
|---|---|---|
| A passthrough sync fails in about 35 s, the job log shows `node-forward ... root@172.17.2.90`, and the target is left in `neoramfs` | RackWare picked the node by itself | Take the node out of automatic selection, as in [88 -- Add a second RackWare sync node to the RackWare RMM on ROVS](88-add-a-second-rackware-sync-node.md). Then run a stage 2 from the image to bring the target back; that took 102 to 106 s in the test |
| `Discover ended with error DISC_HOST_ERROR_LICENSE` | No source slots left. `rw rmm show` reads `0/10 remain` | Reuse a source already registered. **Deleting a host does not return its slot.** Re-registering the same server (same name and address) is free |
| `Sync validation failed: Attempted a stage 1 sync with an unknown source.` on the recovery | The stage 2 command was changed on the way, for example by a script that builds stage 1 commands | Run `rw image sync $IMG --target $TGT` exactly as written |
| `Attempted a stage 1 sync with unrelated source and image` | The source is tied to a different image, after a capture into a new image or a host delete | `rw host modify <host> --image <image>`, then sync again |
| `Host key verification failed` from the RMM to the recovered target | The recovered target carries the source's SSH host key | Step 7 |

Table: Errors seen with a sync node and what to do about each

## Afterwards

An enabled node breaks passthrough direct syncs, so keep the node disabled for automatic selection while it exists.

To remove a node, first delete the images that live on it. Then remove it from RackWare and delete the machine.

In one run on RMM 7.7.4.19, `rw image delete <image> --force` removed an image on the node, and `rw node delete <node>` then removed the node. The command removed the node from RackWare's database and did not delete the machine. Delete the machine with `oc delete` on its `VirtualMachine`.
<!-- ev: node-removal -->

Removing a node frees no licence slot, because a node never used one.

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- uses this RMM to fail machines over to a second cluster and back.
- [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md) -- Warm and Hot targets, Pilot Light with the RMM inside the cluster, and recovery points.
- [69 -- Prepare a Windows source for RackWare RMM on ROVS](69-rackware-dr-windows-sources-and-testing-a-dr-copy.md) -- protecting Windows machines, and testing a DR copy.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what these results mean for a DR design, and what it costs.
- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) -- OADP and snapshots for ordinary virtual machines.
