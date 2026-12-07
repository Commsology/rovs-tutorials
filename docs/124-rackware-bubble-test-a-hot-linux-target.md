# Bubble test a Hot Linux target with RackWare on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="Run by this series' RackWare proof of concept on rovs-test-cluster: Part 3 on 24 September. Not run: a bubble test of a busy target (a Linux target under a write load was snapshot-restored in Part 3 step 1, with no isolation or application check under load)." -->
<!-- style: v1 -->

Test a Hot Linux target in RackWare on ROVS without touching it: boot a copy of its disks on a network that can reach nothing, then check the copy.

By the end of this page you have proof that your Hot target boots and holds your data. You get it from a copy of the target's disks, booted on a network that can reach nothing. The real target and production replication are not touched.

![Diagram: a copy of the Hot target's disks, restored from two snapshots, runs as warm-bubble on the pod network; a NetworkPolicy lets it reach only bubble-probe and blocks the RMM, the internet and the source.](images/124/bubble-test.drawio.svg)

[Download the diagram](images/124/bubble-test.drawio.svg) to edit it in draw.io.

The diagram shows the namespace `rackware-spike-dr`. The Hot target `rackware-warm`, with the disks `rackware-warm-root` and `rackware-warm-lvm`, is not touched. Two VolumeSnapshots, `warm-root-bubble` and `warm-lvm-bubble`, are restored into the PVCs `warm-bubble-root`, 30 Gi, and `warm-bubble-lvm`, 40 Gi, and the VM `warm-bubble` boots from them. The copy has one interface, on the pod network, at the pod address `172.17.1.199`. The NetworkPolicy `warm-bubble-isolate`, created before the copy, lets the copy talk only to and from pods labelled `app=bubble-probe`, so the pod `bubble-probe` is the only peer it may reach. Connections from the copy to the RMM pod address `172.17.1.232:22`, to the internet at `1.1.1.1:443`, to `rackware-src` at `192.168.200.20:22` and to the RMM's localnet address `192.168.200.10:22` were blocked.

## Terms used in this tutorial

- **RMM**: the RackWare server that holds the images and runs the `rw` commands. [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md) starts the series that builds it.
- **Source** and **target**: a source is a machine RackWare protects. A new source uses one licence slot; a target never does.
- **Hot target**: a target built before the disaster, running all the time, and updated after every sync. See [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#hot-warm-and-pilot-light-on-rovs).
- **Image** and **version**: an image is a directory on the RMM under `/srv/images/`, named by a UUID, with one `.img` file for each volume. Each sync adds a version to it. A recovery with no `--version` uses the newest version.
- **Stage 1** and **stage 2**: stage 1 is a sync from a source into an image. Stage 2 is a sync from an image onto a target.
- **Bubble test**: a test of a Hot target that does not touch it. You boot a copy of its disks on a network that can reach nothing.
- **Probe**: the pod `bubble-probe`, the only thing a bubble copy may reach.
- **CSI snapshot**: a `VolumeSnapshot` of a disk, taken with a snapshot class for the target's storage. A disk restored from it is a PVC.

## What the test showed

RackWare takes no part in this test. Both disk snapshots were ready in about 5 s each. The copy was running within minutes, with the source's markers `19A` and `19G`, `vg_bulk/lv_bulk` mounted, and 102,117 files. Every connection to or from production was blocked.

<!-- ev: part3-bubble -->

[82 -- Fail over and relocate a ROVS VM with Regional DR](82-regional-dr-fail-over-and-relocate.md#test-failover-there-is-no-built-in-mode-but-you-can-build-one-from-the-replica) builds the same kind of test for ODF Regional DR, from the replicated Ceph image. This page does it for a RackWare Hot target, from a CSI snapshot of the target's own disks.

## Why RackWare's test failover does not test a Hot target

On a Hot target, a RackWare test failover does nothing. It does not boot, isolate or check the target. In one run:

```sh
rw failover-group failover spike-fg --test-mode      # rackware-src -> rackware-warm
```

```
FailoverGroup spike-fg test failed over.
```

It returned at once with no sync, and the group showed `Tst Fld Ovr`. RackWare's GUI Operations Guide v1.05, §12.2.1, gives the reason: "If the target host already exists and a Stage 1 Sync has not been performed since the last Stage 2 Sync, then the Status of that host will be changed to '(Test) Failed Over' without another sync being performed." A Hot target is always current, so this is always the case.

<!-- ev: part3-test-failover -->

Two other results from the same test:

- A test failover of one host did not disturb other hosts' replication. Two policies on 5-minute schedules kept exact time through it.
- For the host under test, the same guide says to pause its DR policy, because a running stage 1 makes the test's stage 2 fail.

So a Hot target needs another way to test. This page uses OpenShift Virtualization and a disk snapshot, not RackWare.

On a target that is not current, a test failover did a full stage 2. The run used group `fg50`: one Linux source, a pre-built target that is a VM on the DR cluster, and an image taken 2 days earlier (RMM `7.7.4.19`).

```sh
rw failover-group failover fg50 --host rackware-src2 --test-mode
```

- The group read `Tst Failing Ovr` for about 5 minutes, then `Tst Fld Ovr`. The host row then read `Fld Ovr`.
- The job log showed `DEPLOYING_MICROKERNEL`, then `REBOOTING_TO_MICROKERNEL`, an rsync engine run of about 3 minutes, then `REBOOTING_TO_HOST_OS`. So RackWare rewrote the target's disks.
- The target came back with the source's hostname, `rackware-src2`, and kept its own address, `192.168.210.25`. It did not take the source's address.
- The job log has no entry for the source's address.
- The test did not isolate the target. It stayed on its own network.

`rw failover-group complete-failover fg50` then returned `fg50 completed failover.` and the group went back to `Idle`. It ran no reverse sync. The target kept running the copy.

<!-- ev: part3-test-failover -->

## Prepare the bubble test

### Before you start

- A Hot target: a running Linux machine that a DR policy keeps current with a stage 2 after every stage 1. In the test this was `rackware-warm`, the target of `rackware-src`. [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md#part-1-a-dr-network-and-a-linux-target), Part 1, builds one on a second cluster.
- A CSI snapshot class for the target's storage. The test used `ocs-storagecluster-rbdplugin-snapclass`.
- Admin access to the cluster that holds the target, with a kubeconfig of your own, as in [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md#step-1-sign-in-with-a-kubeconfig-of-your-own), Part 1 step 1.
- The SSH key that opens the target.

### Values

```sh
CLUSTER=<your-cluster>
NS=rackware-spike-dr               # the namespace that holds the target
TGT=rackware-warm                  # the Hot target
TGT_ROOT_PVC=rackware-warm-root    TGT_LVM_PVC=rackware-warm-lvm
COPY=warm-bubble                   # the copy you boot
PROBE=bubble-probe                 # the only pod the copy may talk to
RMM=192.168.200.10                 RMM_POD_IP=172.17.1.232
SRC=rackware-src                   SRC_IP=192.168.200.20
GROUP=spike-fg                     POLICY=spike-dr
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }        # run on the RMM
```

The manifest in Step 3 holds these names as literals. If your names differ, edit the manifest, not only these variables.

### Step 1: Choose a time between sync cycles

**Do not take the snapshots while a stage 2 writes onto the target.** The copy would hold a half-written disk.

```sh
r "rw drpolicy show $POLICY"
r "rw failover-group show $GROUP"
```

The output shows the group at `Idle` and no sync running for `$TGT`. Also write down that `$TGT` is running and when it started, so that you can compare in Step 6. `oc get vmi $TGT -n $NS -o wide` shows the machine's age.

The two snapshots are taken one after the other, not together. On an idle target that is enough. For a busy target use one `VirtualMachineSnapshot`. On `rackware-warm` under a write load (RMM `7.7.4.19`), the snapshot was ready, two copies restored from its two `VolumeSnapshots` booted, mounted `/` and `/srv/bulk`, held 102,117 files and logged no file-system errors. Name the `VolumeSnapshots` from `oc get vmsnapshotcontent <name> -o jsonpath='{.spec.volumeBackups}'`.

<!-- ev: bubble-under-load -->

### Step 2: Read the manifest before you apply it

The manifest creates six things, in this order:

| Object | What it does |
|---|---|
| NetworkPolicy `warm-bubble-isolate` | Lets the copy's pod talk only to and from pods labelled `app=bubble-probe`. It is created **before** the copy exists |
| VolumeSnapshot `warm-root-bubble`, `warm-lvm-bubble` | Snapshots of `rackware-warm-root` and `rackware-warm-lvm` |
| PVC `warm-bubble-root` (30 Gi), `warm-bubble-lvm` (40 Gi) | New disks restored from the snapshots. They must be at least as large as the target's disks |
| Pod `bubble-probe` | A pod with an SSH client, image `registry.redhat.io/rhel9/support-tools:latest` |
| VirtualMachine `warm-bubble` | The same CPU, memory and BIOS as the target, both restored disks, and **one interface, on the pod network** |

Table: Objects the manifest creates

Three choices in it matter:

- **No localnet interface on the copy.** The target's localnet interface carries a VPC virtual network interface's MAC address. A second machine with that MAC would clash with the real target.
- **A NetworkPolicy, not a separate namespace.** Snapshots restore only in their own namespace, so the copy runs beside the real target.
- **No cloud-init disk.** The copy keeps the target's identity, so the test sees the target as it is.

Do not use a probe image that installs its SSH client at start. OpenShift runs pods as a non-root user, and `dnf install` fails with `This command has to be run with superuser privileges`. The `support-tools` image already has `ssh`.

## Apply the manifest and check the copy

### Step 3: Apply the manifest

Save this as `20-bubble.yaml`. It is the manifest that was run.

```yaml
# Isolate the bubble copy of rackware-warm. Applied before the copy exists.
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: warm-bubble-isolate
  namespace: rackware-spike-dr
spec:
  podSelector:
    matchLabels:
      kubevirt.io/domain: warm-bubble
  policyTypes: [Ingress, Egress]
  ingress:
  - from:
    - podSelector:
        matchLabels:
          app: bubble-probe
  egress:
  - to:
    - podSelector:
        matchLabels:
          app: bubble-probe
---
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshot
metadata: {name: warm-root-bubble, namespace: rackware-spike-dr}
spec:
  volumeSnapshotClassName: ocs-storagecluster-rbdplugin-snapclass
  source: {persistentVolumeClaimName: rackware-warm-root}
---
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshot
metadata: {name: warm-lvm-bubble, namespace: rackware-spike-dr}
spec:
  volumeSnapshotClassName: ocs-storagecluster-rbdplugin-snapclass
  source: {persistentVolumeClaimName: rackware-warm-lvm}
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: warm-bubble-root, namespace: rackware-spike-dr}
spec:
  storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  accessModes: [ReadWriteMany]
  volumeMode: Block
  resources: {requests: {storage: 30Gi}}
  dataSource: {apiGroup: snapshot.storage.k8s.io, kind: VolumeSnapshot, name: warm-root-bubble}
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: warm-bubble-lvm, namespace: rackware-spike-dr}
spec:
  storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  accessModes: [ReadWriteMany]
  volumeMode: Block
  resources: {requests: {storage: 40Gi}}
  dataSource: {apiGroup: snapshot.storage.k8s.io, kind: VolumeSnapshot, name: warm-lvm-bubble}
---
apiVersion: v1
kind: Pod
metadata:
  name: bubble-probe
  namespace: rackware-spike-dr
  labels: {app: bubble-probe}
spec:
  containers:
  - name: probe
    image: registry.redhat.io/rhel9/support-tools:latest
    command: ["/bin/bash", "-c", "touch /tmp/ready; sleep infinity"]
---
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: warm-bubble
  namespace: rackware-spike-dr
spec:
  runStrategy: Always
  template:
    metadata:
      labels: {kubevirt.io/domain: warm-bubble}
    spec:
      domain:
        cpu: {cores: 2}
        memory: {guest: 4Gi}
        machine: {type: pc-q35-rhel9.6.0}
        firmware: {bootloader: {bios: {}}}
        devices:
          disks:
          - {name: rootdisk, bootOrder: 1, disk: {bus: virtio}}
          - {name: lvmdisk, disk: {bus: scsi}, serial: rackware-warm-lvm}
          interfaces:
          - {name: default, masquerade: {}, model: virtio}
      networks:
      - {name: default, pod: {}}
      volumes:
      - {name: rootdisk, persistentVolumeClaim: {claimName: warm-bubble-root}}
      - {name: lvmdisk, persistentVolumeClaim: {claimName: warm-bubble-lvm}}
```

```sh
oc apply -f 20-bubble.yaml
```

Each snapshot was ready in about 5 s. The copy was running within minutes, at pod address `172.17.1.199`.

<!-- ev: part3-bubble -->

If you apply the manifest again, the VM reports `configured` and does not restart.

### Step 4: Check the copy holds the data

Put the target's SSH key into the probe pod with `oc cp`. The key goes when the pod is deleted. No Secret is created.

From a shell in the probe pod:

```sh
ssh root@172.17.1.199                  # the copy's pod address
cat /srv/bulk/marker-19g.txt
lvs
find /srv/bulk -type f | wc -l
```

In one run, the output showed a shell; the source's system; the markers last synced (`19A` and `19G`); `vg_bulk/lv_bulk` mounted; and the same file count as the source (102,117).

<!-- ev: part3-bubble -->

This checks data and mounts only. **A real DR test adds your own application checks here.**

### Step 5: Check the copy is isolated

Test TCP connections in both directions. Run each check twice: from the copy, and from the probe as a control. The probe has no policy on it, so it shows what the policy blocks.

| Destination | From the probe (control) | From the copy |
|---|---|---|
| RMM pod address `172.17.1.232:22` | open | **blocked** |
| Internet `1.1.1.1:443` | open | **blocked** |
| `rackware-src` `192.168.200.20:22` | blocked | blocked |
| RMM localnet `192.168.200.10:22` | blocked | blocked |

Table: Isolation results, from the probe and from the copy

<!-- ev: part3-bubble -->

The sync node, cloud metadata and DNS were also blocked from the copy.

Then check the other direction. From the RMM, try TCP 22 to the copy's address. Expect the attempt to time out. Only the probe can reach the copy.
<!-- ev: part3-checks -->

**If the copy can reach the RMM pod address or the internet, stop and delete the copy.** The policy is not isolating it.

In one run, the localnet addresses were not reachable from the pod network in this namespace at all. So a copy on the pod network could not reach localnet production, whatever the policy said. That is a second, separate barrier.
<!-- ev: part3-checks -->

### Step 6: Check the real target is untouched

Compare `$TGT` with what you wrote down in Step 1. Expect it to be still running, with the same start time.
<!-- ev: part3-checks -->

## Delete the test and troubleshoot

### Step 7: Delete everything the test made

Delete the VM `warm-bubble`, the PVCs `warm-bubble-root` and `warm-bubble-lvm`, the VolumeSnapshots `warm-root-bubble` and `warm-lvm-bubble`, the NetworkPolicy `warm-bubble-isolate` and the pod `bubble-probe`. Deleting the pod removes the SSH key.

In one run, `oc delete vm warm-bubble -n $NS`, then `oc delete -f 20-bubble.yaml --ignore-not-found`, removed all seven objects, and a list of the namespace's machines, disks, snapshots, pods and network policies matched the list from before the test. Deleting the manifest in one go would remove the network policy before the copy. **Do not delete `rackware-warm-root` or `rackware-warm-lvm`:** they are the real target's disks.

<!-- ev: bubble-delete -->

### If something goes wrong

| You see | It means | Do |
|---|---|---|
| `rw failover-group failover ... --test-mode` returns at once with `test failed over` | The target is current; RackWare did not sync or boot anything | Expected on a Hot target. Use this page |
| `This command has to be run with superuser privileges` in the probe | The probe image has no SSH client and cannot install one | Use `registry.redhat.io/rhel9/support-tools`, as the manifest does |
| The copy reaches `172.17.1.232:22` or `1.1.1.1:443` | The policy does not select the copy's pod | Stop. Delete the copy. Check that the policy's `podSelector` matches `kubevirt.io/domain: warm-bubble` |
| The probe also cannot reach `172.17.1.232:22` | The control has failed; the result says nothing about the policy | Fix the probe's network before you trust the copy's results |
| The copy's disk looks half-written or does not mount | A stage 2 ran during the snapshot | Delete everything (Step 7). Take the snapshots again between cycles (Step 1) |
| Applying the manifest again says `configured` | The VM already exists | Nothing. It does not restart |

Table: Symptoms, causes and actions

## Where these come from

The RackWare document this page cites is the GUI Operations Guide v1.05 (§12.2.1).
<!-- ev: series-level-sources -->

## Next steps

Do the same test for a Windows target: [125 -- Bubble test a Hot Windows target with RackWare on ROVS](125-rackware-bubble-test-a-windows-target.md).
