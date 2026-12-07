# Bubble test a Hot Windows target with RackWare on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="Run by this series' RackWare proof of concept on rovs-test-cluster: Part 4 on 25 September. Not run: a bubble test of a busy target; a bubble test of Windows copies, or of more than two machines together." -->
<!-- style: v1 -->

Test a Hot Windows target in RackWare on ROVS without touching it: boot a copy of its disk on a network that can reach nothing, then check the copy.

By the end of this page you have proof that a Windows Hot target boots and holds current data, from an isolated copy of its disk. The real target, the source and the RMM are not touched.

!!! danger "Never recover Windows from a TNG image version"
    **On RMM `7.7.4.19`, a TNG image of Windows (an image made by a sync run with `--tng`) can hold registry hives that their own logs cannot bring up to date.** The recovered machine then stops at boot with `0x74`, or RackWare's preparation fails. This was reproduced on demand. Some TNG recoveries boot anyway, by chance. **Recover Windows only from a version made by a sync without `--tng`.** Also, a sync without TNG followed by a sync with TNG fails on `DataStore.edb` every time. [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#rpo-is-an-engine-choice) explains what TNG is and what this costs.

![Diagram: a copy of the Hot Windows target's disk runs as win-bubble on the pod network, and a NetworkPolicy lets it reach only bubble-probe.](images/125/windows-bubble-test.drawio.svg)

[Download the diagram](images/125/windows-bubble-test.drawio.svg) to edit it in draw.io.

The diagram shows the namespace `rackware-spike-dr`. The Hot target `win-tgt`, with the disk `win-tgt-root`, is not touched. The VolumeSnapshot `win-tgt-root-bubble` is restored into the PVC `win-bubble-root`, 40 Gi, and the VM `win-bubble` boots from it. The copy has one interface, on the pod network. The NetworkPolicy `win-bubble-isolate`, created before the copy, lets it talk only to and from pods labelled `app=bubble-probe`. The pod `bubble-probe` is the only peer it may reach. Four things are blocked from the copy: `win-src` at `192.168.200.40:22`, the RMM at `192.168.200.10:22`, the RMM pod at `172.17.1.232:22` and the internet at `1.1.1.1:443`.

## Terms used in this tutorial

- **RMM**: the RackWare server that holds the images and runs the `rw` commands. [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md) starts the series that builds it.
- **Source** and **target**: a source is a machine RackWare protects. A new source uses one licence slot; a target never does.
- **Hot target**: a target built before the disaster, running all the time, and updated after every sync. See [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#hot-warm-and-pilot-light-on-rovs).
- **Image** and **version**: an image is a directory on the RMM under `/srv/images/`, named by a UUID, with one `.img` file for each volume. Each sync adds a version to it. A recovery with no `--version` uses the newest version.
- **Stage 1** and **stage 2**: stage 1 is a sync from a source into an image. Stage 2 is a sync from an image onto a target.
- **TNG**: a RackWare sync option, selected with `--tng`. A TNG sync prints `[TNG Delta Sync]` next to the volume. [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#rpo-is-an-engine-choice) explains what it is.
- **Bubble test**: a test of a Hot target that does not touch it. You boot a copy of its disks on a network that can reach nothing.
- **Probe**: the pod `bubble-probe`, the only thing a bubble copy may reach.
- **CSI snapshot**: a `VolumeSnapshot` of a disk, taken with a snapshot class for the target's storage. A disk restored from it is a PVC.

## What the test showed

RackWare takes no part in the test. The target `win-tgt` runs Windows Server 2022. The copy reached the sign-in screen about 90 s after start, with Secure Boot on and a new MAC address. Every isolation check passed.

<!-- ev: part4-bubble -->

!!! warning "The copy boots from what the target's disk holds now"
    If the last write to the target came from a TNG version, the copy can stop at boot with `0x74`, for the same reason a recovery would. **Keep every Windows sync without `--tng`.** See the danger box "Never recover Windows from a TNG image version" at the top of this page.

### What is different on Windows

[124 -- Bubble test a Hot Linux target with RackWare on ROVS](124-rackware-bubble-test-a-hot-linux-target.md) explains the method: why a RackWare test failover does nothing on a Hot target, and why the copy uses the pod network. This page covers what is different.

| | Linux (124) | Windows (this page) |
|---|---|---|
| How you get in | SSH from the probe pod, with a key copied into the pod | **The console (VNC), administrator sign-in, PowerShell.** No key goes into the cluster |
| Disks | Two, snapshotted one after the other | One, `win-tgt-root` |
| Inbound check | The copy's own firewall does not matter | **The copy's Windows firewall blocks the probe too.** Turn it off inside the copy, or the inbound check proves nothing |

Table: Differences between the Linux and Windows bubble tests

### Before you start

- A running Windows target that RackWare keeps in sync, such as `win-tgt`. [120 -- Build a Windows target on a DR cluster with RackWare](120-rackware-build-a-windows-target-on-the-dr-cluster.md#part-4-a-windows-target-on-the-dr-cluster), Part 4, and [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md) build one.
- `oc` and `virtctl`, signed in to the cluster that holds the target.
- `WIN_ADMIN_PASSWORD` in `.env`: the target's administrator password. The copy has the same one.

### Values

```sh
CTX=<your-cluster>/<cluster id>/admin             # cluster that holds the target
NS=rackware-spike-dr
TGT=win-tgt         TGT_IP=192.168.200.41
COPY=win-bubble
SRC_IP=192.168.200.40                               # win-src, production
RMM=192.168.200.10  RMM_POD=172.17.1.232            # the RMM's VLAN and pod addresses
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }                 # run on the RMM
```

The manifest in Step 2 uses these names. If yours differ, change the manifest first: the policy's `kubevirt.io/domain` label, the snapshot's source disk, the restored disk's size, and the machine's CPU, memory and firmware. **The copy must match the target's CPU, memory, firmware and disk bus**, or Windows may not boot from the copied disk.

## Build the copy and sign in

### Step 1: Record the real target

```sh
oc --context $CTX get vmi $TGT -n $NS -o wide
r "rw host show $TGT"
```

Write down the machine's age and RackWare's view of it. Step 7 compares them.

**Take the snapshot between sync cycles.** A stage 2 onto the target during the snapshot gives a half-written copy. Check that no sync is running on `$TGT` before Step 2.

### Step 2: Apply the policy, snapshot, disk, probe and copy

Save this as `29-win-bubble.yaml`. It is the manifest that was run.

```yaml
# Isolate a bubble copy of win-tgt. The policy is applied before the copy exists.
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: win-bubble-isolate
  namespace: rackware-spike-dr
spec:
  podSelector:
    matchLabels:
      kubevirt.io/domain: win-bubble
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
metadata: {name: win-tgt-root-bubble, namespace: rackware-spike-dr}
spec:
  volumeSnapshotClassName: ocs-storagecluster-rbdplugin-snapclass
  source: {persistentVolumeClaimName: win-tgt-root}
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: win-bubble-root, namespace: rackware-spike-dr}
spec:
  storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  accessModes: [ReadWriteMany]
  volumeMode: Block
  resources: {requests: {storage: 40Gi}}
  dataSource: {apiGroup: snapshot.storage.k8s.io, kind: VolumeSnapshot, name: win-tgt-root-bubble}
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
# Same CPU, memory, firmware and disk bus as win-tgt; one pod-network card with a new MAC,
# no localnet card, so nothing clashes with the real target.
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: win-bubble
  namespace: rackware-spike-dr
spec:
  runStrategy: Always
  template:
    metadata:
      labels: {kubevirt.io/domain: win-bubble}
    spec:
      domain:
        cpu: {cores: 2}
        memory: {guest: 6Gi}
        machine: {type: pc-q35-rhel9.6.0}
        features: {acpi: {}, apic: {}, smm: {}}
        firmware: {bootloader: {efi: {secureBoot: true}}}
        devices:
          disks:
          - {name: rootdisk, bootOrder: 1, disk: {bus: sata}}
          inputs:
          - {name: tablet, type: tablet, bus: usb}
          interfaces:
          - {name: default, masquerade: {}, model: e1000e}
      networks:
      - {name: default, pod: {}}
      volumes:
      - {name: rootdisk, persistentVolumeClaim: {claimName: win-bubble-root}}
```

```sh
oc --context $CTX apply -f 29-win-bubble.yaml
```

The file creates, in this order:

| Object | Name | What it does |
|---|---|---|
| NetworkPolicy | `win-bubble-isolate` | Lets the copy talk only to pods labelled `app=bubble-probe`, in and out |
| VolumeSnapshot | `win-tgt-root-bubble` | Snapshot of the target's disk |
| PersistentVolumeClaim | `win-bubble-root` | A new 40 GiB disk restored from the snapshot |
| Pod | `bubble-probe` | The only thing the copy may reach |
| VirtualMachine | `win-bubble` | The copy: one pod-network interface with a new MAC, **no VLAN interface**, a USB tablet |

Table: Objects the manifest creates

**The policy must exist before the copy starts.** It comes first in the file. The first four objects were applied, then the machine was created.

Check the snapshot and the machine:

```sh
oc --context $CTX get volumesnapshot win-tgt-root-bubble -n $NS    # readyToUse: true
oc --context $CTX get vmi $COPY -n $NS -o wide                     # Running; note the IP
oc --context $CTX get pod bubble-probe -n $NS -o wide              # Running; note the IP
```

The copy is `Running` on a pod-network address, not on `192.168.200.x`. Write down the copy's address and the probe's address.

### Step 3: Open the copy's console and sign in

`virtctl vnc` cannot open a viewer on macOS (`no supported VNC app found for darwin`). Open the port only. `virtctl` uses your current context; check that it is the cluster in `$CTX` with `oc config current-context`.

```sh
virtctl vnc $COPY -n $NS --proxy-only &           # prints {"port":NNNNN}
```

Connect a VNC client to that port on your own machine.

<!-- ev: vnc-client -->

The sign-in screen appeared about 90 s after the machine started.

Sign in as the administrator with the password from `.env` (`WIN_ADMIN_PASSWORD`). Send Ctrl+Alt+Del first. A desktop appears. Open PowerShell from the desktop for steps 4 to 6. The sequence: Ctrl+Alt+Delete, the password, Enter (the desktop appeared in about 15 s), then Win+R, `powershell`, Enter.

## Check the copy

### Step 4: Check the data on the copy

In PowerShell on the copy:

```
reg query "HKLM\SYSTEM\test26"
```

Then list `C:\t27`.

The output shows `0x1f40` (8000) and `from-target.txt`: the registry value and the file that `win-tgt` held at the time. Both were present.

<!-- ev: part4-bubble -->

For your own machine, check your application here, not only files.

### Step 5: Check the copy cannot reach anything

From PowerShell on the copy. Put the probe's address from Step 2 in the last entry:

```powershell
$t = '192.168.200.40:22','192.168.200.10:22','172.17.1.232:22','1.1.1.1:443','<probe IP>:22'
$t | % { $h, $p = $_ -split ':'; Test-NetConnection $h -Port $p -WarningAction 0 } | ft RemoteAddress, RemotePort, PingSucceeded, TcpTestSucceeded
```

Each blocked address takes about a minute to time out, so this takes about four minutes.

| Destination | Why | Expect | Result |
|---|---|---|---|
| `$SRC_IP` port 22 | Production source | Fails | Timed out |
| `$RMM` port 22 | The RMM on the VLAN | Fails | Timed out |
| `$RMM_POD` port 22 | The RMM on the pod network | Fails | Timed out |
| `1.1.1.1` port 443 | The internet | Fails | Timed out |
| The probe's address, port 22 | **The allowed path: the control** | `PingSucceeded True` | `PingSucceeded True`, `TcpTestSucceeded False` (nothing listens on 22) |

Table: Outbound isolation checks

<!-- ev: part4-bubble -->

**The last row matters most. Read its `PingSucceeded` column.** `Test-NetConnection` reports a refused port as `TcpTestSucceeded False`, the same as a blocked one; `PingSucceeded True` shows the packets arrived. Without it, the other four rows could fail for a reason that is not the policy.

### Step 6: Check nothing can reach the copy except the probe

**First turn off the Windows firewall inside the copy only.** With it on, the probe cannot reach the copy either, so a blocked RMM proves nothing about the policy. In PowerShell on the copy:

```powershell
Set-NetFirewallProfile -All -Enabled False
Get-NetFirewallProfile | ft Name, Enabled          # Domain, Private, Public: False
```

**Never run it on the real target.** The change goes with the copy.

From the probe, which the policy allows:

```sh
COPY_IP=$(oc --context $CTX get vmi $COPY -n $NS -o jsonpath='{.status.interfaces[0].ipAddress}')
oc --context $CTX exec bubble-probe -n $NS -- sh -c "(echo > /dev/tcp/$COPY_IP/22) && echo OPEN"
oc --context $CTX exec bubble-probe -n $NS -- sh -c "(echo > /dev/tcp/$COPY_IP/445) && echo OPEN"
```

The output shows `OPEN` twice.

From the RMM, which the policy does not allow:

```sh
r "nc -zv -w 5 $COPY_IP 22"
r "nc -zv -w 5 $COPY_IP 445"
```

The output shows `Ncat: TIMEOUT.` twice. In one run, the probe reached ports 22 and 445; the RMM could not.

<!-- ev: part4-bubble -->

## Check the target, clean up and troubleshoot

### Step 7: Check the real target was not touched

```sh
oc --context $CTX get vmi $TGT -n $NS -o wide
r "rw host show $TGT"
```

The output matches Step 1: the machine was not restarted, and RackWare's view is unchanged. In one run, `win-tgt` was still running from before the test, and RackWare's view was unchanged.

<!-- ev: part4-bubble -->

### Step 8: Delete the copy and everything with it

Close the console port first: stop the `virtctl vnc` job you started in Step 3.

**Delete the copy first, then the rest.** Deleting the manifest in one go removes the network policy first, in file order, so the copy would run without isolation for a few seconds while it shuts down.

```sh
oc --context $CTX delete vm $COPY -n $NS
oc --context $CTX delete -f 29-win-bubble.yaml --ignore-not-found
oc --context $CTX get vm,pvc,volumesnapshot,pod,networkpolicy -n $NS | grep -E 'bubble'   # nothing
```

This deletes the copy, then its disk, the snapshot, the policy and the probe. The second command took about 32 s, waiting for the disk. The copy's firewall change goes with the copy. Everything created was deleted. No SSH key was copied into the cluster at any point.

<!-- ev: part4-bubble -->

### If something goes wrong

| You see | It means | Do |
|---|---|---|
| `no supported VNC app found for darwin` | `virtctl vnc` looks for a viewer that macOS does not have | Use `--proxy-only`, as in Step 3 |
| Clicks highlight buttons but do nothing | The machine has no tablet, so pointer positions do not map | Keep the `tablet` input in the manifest, or use the keyboard only |
| The password is rejected at the console | Shifted punctuation can arrive unshifted (`!` as `1`) | Try the password with those characters unshifted |
| The copy stops at `0x74` or `BAD_SYSTEM_CONFIG_INFO` | The target's disk came from a TNG version | Recover the target from a version made without `--tng`, then run the test again |
| The copy boots to a "RackWare Microkernel" entry or `0xc000000f` | A stage 2 was running when the snapshot was taken | Delete everything (Step 8) and take the snapshot between cycles |
| The probe cannot reach the copy on 22 or 445 | The copy's own Windows firewall is on | Step 6: turn it off inside the copy only |
| The copy reaches `$SRC_IP`, `$RMM`, `$RMM_POD` or the internet | The policy is not isolating the copy | **Stop. Delete the copy now (Step 8).** Check that the policy's `kubevirt.io/domain` label matches the machine |
| The restored disk stays `Pending` | The snapshot is not ready, or the size is smaller than the source disk | Wait for `readyToUse: true`; set the size to at least the target disk's size |

Table: Symptoms, causes and actions

### Several machines in one bubble

Several Linux machines in one bubble passed: two copies carried the label `bubble-set: b`, and one `NetworkPolicy` admitted only the probe and pods with that label. The probe reached each copy and the copies reached each other on TCP 22. Both copies were blocked from the pod network, the internet and the production source.

<!-- ev: bubble-several -->

## Where these come from

[58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) explains what TNG is and what it costs.
<!-- ev: series-level-sources -->

## Next steps

- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what TNG is, and what these results mean for a DR design.
- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- fail a Windows machine over to a second cluster, and back.
- [65 -- Pause an application for RackWare DR snapshots](65-rackware-dr-quiesce-and-primary-udn.md) -- application-consistent syncs, including on Windows.
- [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md) -- the RMM these parts assume.
- [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md) -- recovery onto a pre-built machine.
- [82 -- Fail over and relocate a ROVS VM with Regional DR](82-regional-dr-fail-over-and-relocate.md#test-failover-there-is-no-built-in-mode-but-you-can-build-one-from-the-replica) -- the same kind of isolated test for ODF Regional DR.
