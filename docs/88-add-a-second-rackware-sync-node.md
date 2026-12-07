# Add a second RackWare sync node to the RackWare RMM on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="Run by this series' RackWare proof of concept on rovs-test-cluster. Part 1 (build the RMM) run 18-19 September 2026, licence in use by 20 September. Part 2: OADP backup run 19 September 2026 and its record read back from the cluster on 27 September; a VirtualMachineSnapshot of the RMM was taken. NOT run: any restore (same cluster or another cluster), the snapshot rollback, and rwadm backup/restore. Part 3 (second sync node) run 23-25 September 2026." -->
<!-- style: v1 danger=2 reason="answering No to installer question 5 or 9 makes a later recovery fail; an enabled node breaks passthrough direct syncs and strands the target" -->

Add a second RackWare sync node to an RMM on ROVS: build the machine, install OpenZFS and a pool, add it with rw node add, then switch off auto-selection.

By the end of this page a second machine, `node2`, is registered with the RMM as a sync node. It captures and syncs sources into its own ZFS pool with its own CPU, while the RMM only directs it. [89 -- Recover a machine from a RackWare node image on ROVS](89-recover-a-machine-from-a-rackware-node-image.md) captures, syncs and recovers on the node.

The timings measured on the node are in [89 -- Recover a machine from a RackWare node image on ROVS](89-recover-a-machine-from-a-rackware-node-image.md). In one run, a 4-vCPU sync machine carried five concurrent syncs.
<!-- ev: node-capacity -->

![Diagram: the RMM directs the sync node node2 over SSH, and node2 pulls data from the source rackware-src2 into its ZFS pool rwzpool2; the target src2-tgt is shown with no connection.](images/88/sync-node.drawio.svg)

[Download the diagram](images/88/sync-node.drawio.svg) to edit it in draw.io.

The diagram shows four machines. The RMM, `192.168.200.10`, is also a node named `RMM`, with 31 GB of RAM and a 496 GB ZFS pool. It directs the second sync node, `node2`, over SSH as root. `node2` is the virtual machine `rackware-node2`, at `172.17.2.90`, with 4 vCPU, 16 GiB of RAM and a 40 GiB root disk. It pulls data directly from the source `rackware-src2`, at `172.17.2.153`, a Linux machine with its data on LVM, and writes it into its own ZFS pool, `rwzpool2`, on a blank 100 GiB disk. The image `rackware-src2-N2` lives on the node. The target `src2-tgt`, in the namespace `rackware-spike-dr`, has no connection drawn. `node2`, the source and the target are on the pod network only.

## Terms used in this tutorial

- **RMM** (RackWare Management Module): the RackWare server that this series builds as a virtual machine on a ROVS cluster.
- **Sync node**: a second machine that does RackWare's copying. It pulls from the source directly, writes into its own ZFS pool, and uses its own CPU. The RMM is also a node, named `RMM`. RackWare's manuals describe a node only as a place where an image is stored. Everything on this page about capacity was measured here, not taken from RackWare.
- **ZFS pool**: the storage that holds a node's images. `node2` has a pool named `rwzpool2` on a blank 100 GiB disk.
- **Passthrough direct sync**: a direct sync run with `--passthrough`, as in [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md).

## Before you start

- The working RMM that [85 -- Install RackWare on the RMM and apply a licence](85-rackware-rmm-install-and-licence.md) leaves you with. The pages before it back up and restore the RMM, [86 -- Back up the RackWare RMM to Object Storage with OADP on ROVS](86-back-up-the-rackware-rmm.md) and [87 -- Restore the RackWare RMM from an OADP backup on ROVS](87-restore-the-rackware-rmm.md); this page does not use them. You need the RMM's OpenZFS version and its `zfs.repo`, because the node copies both.
- A Linux source that RackWare already protects, with its data on LVM. Here that is `rackware-src2`. [119 -- Fail over Linux VMs and Direct Assign with RackWare on ROVS](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md#part-2-fail-a-linux-machine-over-and-back) shows a protected source in use.
- A free licence slot, **if** the source you put on the node is new to this RMM. See [89 -- Recover a machine from a RackWare node image on ROVS](89-recover-a-machine-from-a-rackware-node-image.md#step-1-capture-a-source-into-an-image-on-the-node).

## Values

```sh
RMM=192.168.200.10
NS=rackware-spike                     # namespace of the node and the source
NODE=node2        NODE_VM=rackware-node2   NODE_IP=172.17.2.90   POOL=rwzpool2
SRC=rackware-src2 SRC_IP=172.17.2.153
IMG=rackware-src2-N2                  # the image that lives on the node
TGT=src2-tgt      TGT_NS=rackware-spike-dr   TGT_IP=<read in step 4 of page 89>
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }        # run on the RMM
```

Every sync machine in the tests had 4 vCPU. `node2` had 16 GiB RAM and a 100 GiB pool. The RMM had 31 GB RAM and a 496 GB pool. `node2`, `rackware-src2` and `src2-tgt` were on the pod network only, so their addresses are pod addresses. This page uses `RMM`, `NS`, `NODE`, `NODE_VM`, `NODE_IP`, `POOL`, `KEY` and `r`. The lines for the source, the image and the target are used in [89 -- Recover a machine from a RackWare node image on ROVS](89-recover-a-machine-from-a-rackware-node-image.md).

## Build the node

### Step 1: Build the node machine

The machine is RHEL 8.10 (the RMM's own OS), with 4 cores, 16 GiB, a 40 GiB root disk, a **blank** 100 GiB disk for the pool, and the pod network only. **Put your own public key and your RMM's public key in the two `ssh_authorized_keys` entries.** Read the RMM's key with `r "cat /root/.ssh/id_rsa.pub"`. The node must accept passwordless SSH as root from the RMM.

This is the manifest:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: rackware-node2
  namespace: rackware-spike
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: rackware-node2-root
    spec:
      sourceRef:
        kind: DataSource
        name: rhel8
        namespace: openshift-virtualization-os-images
      storage:
        resources:
          requests:
            storage: 40Gi
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  - metadata:
      name: rackware-node2-zfs
    spec:
      source:
        blank: {}
      storage:
        resources:
          requests:
            storage: 100Gi
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  template:
    metadata:
      labels:
        kubevirt.io/domain: rackware-node2
    spec:
      domain:
        cpu:
          cores: 4
        memory:
          guest: 16Gi
        devices:
          disks:
          - bootOrder: 1
            disk:
              bus: virtio
            name: rootdisk
          - disk:
              bus: virtio
            name: zfsdisk
            serial: node2zfs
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
          name: rackware-node2-root
        name: rootdisk
      - dataVolume:
          name: rackware-node2-zfs
        name: zfsdisk
      - cloudInitNoCloud:
          networkData: |
            version: 2
            ethernets:
              eth0:
                dhcp4: true
          userData: |
            #cloud-config
            hostname: rackware-node2
            ssh_pwauth: false
            disable_root: false
            users:
            - name: root
              ssh_authorized_keys:
              - <your public key>
              - <the RMM's public key>
        name: cloudinit
```

Save the manifest as `rackware-node2.yaml`, with the keys filled in, then apply it:

```sh
oc apply -f rackware-node2.yaml
oc get vmi $NODE_VM -n $NS -w
```

**Expect** the machine `Running`, with an address. Write that address into `NODE_IP`.

The node must reach every source it will sync, because it pulls from them directly. Here the node and both sources were on the same pod network.

### Step 2: Register the node with Red Hat

The node is registered with the activation key in `.env`. This is the command run on the RMM itself ([84 -- Build the RackWare RMM virtual machine on ROVS](84-rackware-rmm-virtual-machine.md#step-6-register-with-red-hat)), pointed at the node:

```sh
set -a && . ./.env && set +a
ssh -i $KEY root@$NODE_IP \
    "subscription-manager register --org='$RHEL_ORG_ID' --activationkey='$RHEL_ACTIVATION_KEY' --force"
ssh -i $KEY root@$NODE_IP "dnf repolist"
```

**Expect** `rhel-8-for-x86_64-baseos-rpms` and `rhel-8-for-x86_64-appstream-rpms`.

### Step 3: Install OpenZFS and create the pool

Run these commands from the RMM. They copy the RMM's `zfs.repo` onto the node, install OpenZFS and create the pool:

```sh
scp /etc/yum.repos.d/zfs.repo /etc/yum.repos.d/epel.repo root@$NODE_IP:/etc/yum.repos.d/
scp /etc/pki/rpm-gpg/RPM-GPG-KEY-* root@$NODE_IP:/etc/pki/rpm-gpg/
ssh root@$NODE_IP "dnf -y install kernel-devel-\$(uname -r); dnf -y install zfs-dkms-2.2.11 zfs-2.2.11; modprobe zfs; zfs version"
ssh root@$NODE_IP 'zpool create -f $POOL /dev/vdb && zpool list $POOL'
```

The install and the pool took under 10 minutes on RMM 7.7.4.19, on the DR cluster.
<!-- ev: openzfs-pool -->

Table: What the node had after step 3

| Item | What the node had |
|---|---|
| OpenZFS | **`2.2.11`, the same version as the RMM**, package `zfs-dkms`, from the RMM's own `zfs.repo` copied onto the node |
| Build prerequisite | `kernel-devel` for the running kernel, because `zfs-dkms` compiles against it |
| Pool | `rwzpool2`, on the blank 100 GiB disk |
| RackWare software | **None.** RackWare installs its own tools on the node at the first capture |

Check that `kernel-devel` matches the running kernel, as for the RMM ([84 -- Build the RackWare RMM virtual machine on ROVS](84-rackware-rmm-virtual-machine.md#step-7-install-the-packages-the-installer-needs)):

```sh
ssh -i $KEY root@$NODE_IP "uname -r; rpm -q kernel-devel"
```

**Expect** the two versions to be identical.

A quicker way was used for a third node, `node3`: clone a working node's root disk, which already has OpenZFS built, and give the clone a new blank pool disk. You still create the new pool yourself (`rwzpool3`). A clone shares the original's hostname and SSH host key. `node3` was built, but the licence ran out before any source could be put on it, so **no sync ran on it**.
<!-- ev: node3-clone -->

This is the clone for `node3`:

```yaml
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshot
metadata: {name: node2-root-t31, namespace: rackware-spike}
spec:
  volumeSnapshotClassName: ocs-storagecluster-rbdplugin-snapclass
  source: {persistentVolumeClaimName: rackware-node2-root}
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: rackware-node3-root, namespace: rackware-spike}
spec:
  storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  accessModes: [ReadWriteMany]
  volumeMode: Block
  resources: {requests: {storage: 40Gi}}
  dataSource: {apiGroup: snapshot.storage.k8s.io, kind: VolumeSnapshot, name: node2-root-t31}
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: rackware-node3-zfs, namespace: rackware-spike}
spec:
  storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  accessModes: [ReadWriteMany]
  volumeMode: Block
  resources: {requests: {storage: 100Gi}}
---
# node3: node2's root disk (OpenZFS already built) and a blank pool disk.
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata: {name: rackware-node3, namespace: rackware-spike}
spec:
  runStrategy: Always
  template:
    metadata:
      labels: {kubevirt.io/domain: rackware-node3}
    spec:
      domain:
        cpu: {cores: 4}
        memory: {guest: 16Gi}
        devices:
          disks:
          - {name: rootdisk, bootOrder: 1, disk: {bus: virtio}}
          - {name: zfsdisk, disk: {bus: virtio}, serial: node3zfs}
          interfaces:
          - {name: default, masquerade: {}, model: virtio}
      networks:
      - {name: default, pod: {}}
      volumes:
      - {name: rootdisk, persistentVolumeClaim: {claimName: rackware-node3-root}}
      - {name: zfsdisk, persistentVolumeClaim: {claimName: rackware-node3-zfs}}
```

### Step 4: Check the RMM can reach the node

```sh
r "ssh -o StrictHostKeyChecking=accept-new root@$NODE_IP hostname"
```

**Expect** `rackware-node2`, with no password prompt.

## Add the node to RackWare

### Step 5: Add the node to RackWare

```sh
r "rw node add $NODE --flex-images --host $NODE_IP --zpool $POOL --os linux"
r "rw node show"
```

`--flex-images` means "this node syncs flex images and already has ZFS configured".

**Expect** `Added node node2.` and, at once:

```
Friendly Name  Enabled  Local  IP Address   OS Type  State  Cloud Images  Flex Images
node2          1        0      172.17.2.90  Linux    Ready  0             1
RMM            1        1                   Linux    Ready  0             1
```

### Step 6: Take the node out of automatic selection

Do this straight after Step 5, every time.

```sh
r "rw node modify $NODE --enabled no"
r "rw node show"
```

**Expect** `Enabled 0` for `node2`. `Enabled` is not an on/off switch for the node. The CLI help says it "only affects whether the node is considered for automatic node selection". The node still works when a command names it with `--node`.

!!! danger "An enabled node breaks passthrough direct syncs"
    With `node2` enabled, a passthrough direct sync with no `--node` (`rw host sync rackware-src --target rackware-warm --passthrough`) chose `node2` by itself. It built its tunnel through the node, failed after about 36 s with `SSH connection to source through passthrough tunnel (root@127.0.0.1) from 192.168.200.30 failed`, and left the target booted in `neoramfs`. `rw host release` could not get it out. With the node disabled, the same command worked in 229 s through the RMM. [119 -- Fail over Linux VMs and Direct Assign with RackWare on ROVS](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md#step-1-make-sure-no-sync-node-is-enabled-for-automatic-selection) checks for this before every direct sync.
<!-- ev: enabled-node -->

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [89 -- Recover a machine from a RackWare node image on ROVS](89-recover-a-machine-from-a-rackware-node-image.md) -- captures a source onto the node, syncs to it and recovers from the node's image.
- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- uses this RMM to fail machines over to a second cluster and back.
- [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md) -- Warm and Hot targets, Pilot Light with the RMM inside the cluster, and recovery points.
- [69 -- Prepare a Windows source for RackWare RMM on ROVS](69-rackware-dr-windows-sources-and-testing-a-dr-copy.md) -- protecting Windows machines, and testing a DR copy.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what these results mean for a DR design, and what it costs.
- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) -- OADP and snapshots for ordinary virtual machines.
