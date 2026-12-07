# Fail back to the original source with RackWare
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="All three parts run by this series' RackWare proof of concept with the source, the RMM and the target on the one cluster rovs-test-cluster. Part 2 (Pilot Light: failover, card move, record correction) run 20 September 2026. Part 1 (failover onto a machine built in advance, and failback) and Part 3 (retention, file restore, writing an older version onto a machine) run 21 September 2026. NOT run: failback from the machine RackWare created on one cluster (Part 2; it was run once on the DR cluster, 8 October 2026); the automation after the stage 2 hook (Part 2); retention by time window, what happens when the version count is exceeded, and file restore onto Windows (Part 3)." -->
<!-- style: v1 -->

Fail back a recovered RackWare machine to its original source on one ROVS cluster: reverse the sync, check the source and the group, and remove the target.

![Diagram: a failover from the image rackware-src-IMG onto the target rackware-warm, then a fail back, in two stages, onto the original source rackware-src; the RMM runs the commands.](images/93/failover-failback.drawio.svg)

[Download the diagram](images/93/failover-failback.drawio.svg) to edit it in draw.io.

The diagram shows the original source `rackware-src` at `192.168.200.20`, the image `rackware-src-IMG`, and the target `rackware-warm` at `192.168.200.30`. The RMM, `192.168.200.10`, runs the `rw failover-group` commands and holds the job log. The numbers follow the job log. In the failover, step 1 is the stage 2 sync from the image to the target, addressed to `192.168.200.30`. Step 2 installs `neoramfs` to `/boot/neoramfs` on the target, which reboots into it in 6 seconds. Step 3 writes the data, step 4 rebuilds the initramfs with `dracut`, and step 5 ends the sync, and the guest boots back as `rackware-src`. In the fail back, step 6 is stage 1, from the recovered machine into the image, in 27 seconds. Step 7 is stage 2, from the image onto the original source, in 1 minute 24 seconds. In step 8 the group reports `FlBk Relsng` and the original source stops answering. In step 9 it answers again and the group is `Idle`, 5 minutes 11 seconds later.

## Terms used in this tutorial

- **RMM** (RackWare Management Module): the RackWare server that this series builds as a virtual machine on a ROVS cluster.
- **Source**: the machine RackWare protects. The **original source** is that machine before the failover.
- **Target**: the machine you built in advance, which the source was recovered onto.
- **Image**: the copy of the source that RackWare keeps. Here it is `rackware-src-IMG`.
- **Stage 1 and stage 2**: stage 1 copies a machine into the image. Stage 2 copies the image onto a machine.
- **Failover group**: the RackWare group that the `rw failover-group` commands act on. Its status reads `Idle` or `Fld Ovr`, among others.
- **neoramfs**: RackWare's own initramfs, which it installs into `/boot` and reboots into to write the disk.
- **dracut**: the tool RackWare runs to rebuild the machine's real initramfs.
- **VirtualMachineInstance**: the cluster's object for a running virtual machine.
- **LVM** (Logical Volume Manager): the volume layout that [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) says protected Linux machines must use for their data.
- **Localnet**: the kind of OpenShift network that gives a virtual machine a real VPC address. See [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md).

## Before you start

Page [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md) leaves you with the source `rackware-src` failed over onto the target `rackware-warm`. The recovered machine has been checked, and the failover group is at `Fld Ovr`. Do this page next.

You also need:

- `oc`, logged in to the cluster that holds the source and the target. See [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).
- The SSH key that reaches the RMM, and the RMM's address.
- The IBM Cloud CLI, logged in, if you remove the target at the end.

## What RackWare did to the machine

This explains the reboot and the two-minute gap in the failover on page 68.

RackWare does **not** upload a rescue image to a machine that already runs an operating system. It borrows the machine's own kernel and installs its own initramfs, called `neoramfs`, into `/boot`. It adds a GRUB entry and reboots into it, in about six seconds. It writes the disk, rebuilds the real initramfs with `dracut`, removes its GRUB entry, and reboots back.

So the machine **is** restarted, twice, from inside. The cluster never sees it stop. The VirtualMachineInstance and its claim do not change.

The job log of one failover showed this sequence (times UTC):

| Time | Step |
|---|---|
| 10:19:25 | Stage 2 sync starts, addressed to `192.168.200.30` |
| 10:19:42 | `Installing neoramfs to /boot/neoramfs` |
| 10:19:51 | `Host has finished rebooting` into `neoramfs` -- 6 seconds |
| 10:19:54 -- 10:20:03 | Data written |
| 10:20:54 | `dracut successfully` |
| 10:20:59 | `Sync ended successfully` |
| 10:21 | The guest boots back as `rackware-src` |

Table: Job log of one failover, onto the target at `192.168.200.30`
<!-- ev: neoramfs-log -->

## Values

These are the names from the run. The source and the target are on the same cluster. `VNI_ID` is the id of the virtual network interface that page 68, Step 1 created for the target's address.

```sh
RMM=192.168.200.10
SRC=rackware-src        SRC_IP=192.168.200.20   SRC_NS=rackware-spike
TGT=rackware-warm       TGT_IP=192.168.200.30   DR_NS=rackware-spike-dr
IMG=rackware-src-IMG
GROUP=spike-fg
KEY=~/.ssh/rackware_key                         # the key you use to reach the RMM
r() { ssh -i $KEY root@$RMM "$@"; }             # run on the RMM
```

## End the failover

### Step 1: Choose how to end the failover

The group stays at `Fld Ovr` and blocks new captures until you end the failover. There are two ways out:

| Command | What it does |
|---|---|
| `rw failover-group complete-failover` | Ends the failover **without** reverse syncs. The recovered machine keeps running |
| `rw failover-group fallback` | Runs the reverse syncs. **It overwrites the original source.** Steps 2 to 7 |

Table: The two ways to end a failover

To stay on the recovered machine:

```sh
r "rw failover-group complete-failover $GROUP"
```

**Do not add `--delete-provisioned-targets`.** That option is for machines RackWare created. This machine is yours.

To bring the work home, do Steps 2 to 7 instead.

## Fail back

Failback runs the same two stages in reverse: stage 1 from the recovered machine into the image, then stage 2 from the image onto the original source. It uses `neoramfs` on the original source. RackWare's own help says:

```
Failover-group fallback runs reverse syncs from the original target to the
original source. This WILL disrupt source hosts.
```

**It uses the same image in both directions.** `rackware-src-IMG` is overwritten with the recovered machine's content. After a failback, do not use the image's newest version as a recovery point of the original source.

The source in one run had no LVM. [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) says protected Linux machines must keep their data on LVM. If yours does, give the recovered machine's volume group free space before you fail back, as in [64 -- Fail over Linux VMs and Direct Assign with RackWare on ROVS](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md#step-6-make-the-recovered-machine-able-to-fail-back), Part 2, Step 6. Without it, failback stops silently.

### Step 2: Snapshot the original source

**Failback overwrites the source.** Take a cluster snapshot first, so that you can put it back:

```sh
oc apply -f - <<'EOF'
apiVersion: snapshot.kubevirt.io/v1beta1
kind: VirtualMachineSnapshot
metadata:
  name: rackware-src-before-failback
  namespace: rackware-spike
spec:
  source:
    apiGroup: kubevirt.io
    kind: VirtualMachine
    name: rackware-src
EOF

oc get vmsnapshot rackware-src-before-failback -n $SRC_NS
```

Wait for `READYTOUSE true` before you go further.

### Step 3: Record the original source

Record everything that failback could damage:

```sh
ssh -i $KEY root@$SRC_IP \
  "hostname; cat /etc/machine-id; ip -4 addr show; ip route; \
   ls -la /srv/testdata; md5sum /srv/testdata/*.bin"

oc get vm $SRC -n $SRC_NS \
  -o jsonpath='{.spec.template.spec.domain.devices.interfaces}' | python3 -m json.tool
```

**Record the cards and the addresses.** Step 6 checks them again. In one run, the source had two cards: `eth0` `10.0.2.2/24` on the pod-network card and `eth1` `192.168.200.20/24` on the localnet. It had a static route `10.0.0.0/8 via 192.168.200.1 dev eth1`.
<!-- ev: source-record -->

### Step 4: Change something on the recovered machine

This proves that data travels back. A file that exists only on the recovered machine cannot reach the source by any other route.

```sh
r "ssh -o StrictHostKeyChecking=no root@$TGT_IP \
   'dd if=/dev/urandom of=/srv/testdata/failback-marker.bin bs=1M count=48; \
    sync; md5sum /srv/testdata/failback-marker.bin; \
    echo failed-over-and-back > /srv/FAILBACK-PROOF; cat /srv/FAILBACK-PROOF'"
```

**Record that md5.** In one run it was `ba78b9105536909dd25d8026c3a66e03`.
<!-- ev: source-record -->

### Step 5: Fail back

The group must be at `Fld Ovr`. Failback reverses a failover. It does not run from `Idle`.

```sh
date -u +%FT%TZ
r "rw failover-group fallback $GROUP"
```

Watch three things, in separate terminals:

```sh
# what RackWare reports
watch -n 10 "ssh -i $KEY root@$RMM 'rw failover-group show $GROUP'"

# the RMM's own log
r "tail -f \$(ls -t /var/log/rackware/by-jobid/*.log | head -1)"

# whether the source still answers
ping -i 1 $SRC_IP
```

The failback took 7m 21s in one run (times UTC):

| Event | Time |
|---|---|
| Fallback started | 15:39:17 |
| Stage 1, recovered machine into the image | 15:39:18 -- 15:39:45, **27 s** |
| Stage 2, image onto the original source | 15:39:45 -- 15:41:09, **1m 24s** |
| Group reports `FlBk Relsng` | 15:41:10 |
| **Original source stops answering** | **15:41:27** |
| Original source answers again, group `Idle` | 15:46:38 |

Table: Timeline of one failback
<!-- ev: failback-run -->

The sync took 1m 51s. The other five and a half minutes were the original source rebooting back. Nothing in the logs explains why that reboot takes so much longer than the 6-second reboot into `neoramfs`. In the one run, the original source did not answer for 5 min 11 s.
<!-- ev: failback-run -->

In a later Linux failback, which took 7 min 43 s in all, RackWare waited 5 min 24 s for the source to come back from its rescue system. A Windows source was out of service for 6 min 10 s.
<!-- ev: failback-outage -->

**If nothing has happened after five minutes, stop and read the job log.** Do not wait for a hang to end. A hanging failover cannot be cancelled, and it clears itself only after 25 to 30 minutes.

!!! danger "Failback overwrites the source"
    Anything written on the source after the last image sync is lost.

### Step 6: Check the original source

```sh
ssh -i $KEY root@$SRC_IP \
  "hostname; cat /etc/machine-id; ls -la /srv; ls -la /srv/testdata; \
   md5sum /srv/testdata/*.bin; cat /srv/FAILBACK-PROOF; uptime"
ssh -i $KEY root@$SRC_IP "ip -4 addr show; ip route"
oc get vmi $SRC -n $SRC_NS -o wide
r "rw host show $SRC | head -8"
```

| Check | What you want |
|---|---|
| `/srv/FAILBACK-PROOF` | Present, and says `failed-over-and-back` |
| `/srv/testdata/failback-marker.bin` | Present, with the md5 from Step 4 |
| Hostname and machine ID | Unchanged from Step 3 |
| Cards and addresses | The same as Step 3. In one run: `10.0.2.2` and `192.168.200.20` |
| Default route | Present |
| Uptime | A few minutes -- it was rebooted |
| RackWare's view | `Host State : Discovered`, `DR Enabled : True`, `Health : 100%` |

Table: Checks on the original source after failback

Every check passed in one run. All four earlier test files also matched. The VirtualMachineInstance was never recreated.
<!-- ev: source-checks -->

**The source kept both cards because of the shape of this run, not by design.** The network configuration written back came from an image of `rackware-src` itself, so it always described a two-card machine. **A target built differently from its source could carry a wrong network configuration home.** If the source comes back with one card, or with no default route, record exactly what it looks like and correct it by hand.

### Step 7: Check the group is back to normal

```sh
r "rw failover-group show $GROUP"
```

**Expect** `Status: Idle`, with `rackware-src`, `rackware-src-IMG` and `rackware-warm` on the host line. **The group returns to `Idle` by itself** when the failback finishes. There is no `complete-fallback` command, and none is needed. The source is protected the original way round.

## If something goes wrong

The Steps named in the table are the Steps of page [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md).

| You see | It means | Do |
|---|---|---|
| Launcher pod at `Init:0/1`, `namespace isolation enabled, annotation violates permission` | The network is named with its namespace | Page 68, Step 3: name it plainly |
| The recovery stays at `Pending` | The target's root disk is smaller than the source's | Rebuild the target with a disk at least as large |
| The RMM cannot reach the target | Security group, routes, or an old host key | Page 68, Step 4. Nothing else works until it does |
| An `ap_type` line in `rw -j host show` | The source is set to have RackWare create its target | Page 68, Step 5: `rw host modify $SRC --target $TGT` clears it |
| `failover not completed. No syncs were started`, group `Pndng FlOvr` | The target is stopped | `complete-failover`, then page 68, Step 7, then fail over again |
| `FailoverGroup ... started failover.`, then `Pndng FlOvr` for ever; the job log says `Sync profile <name> not found` | A profile the group names was deleted, or the image holds old settings | The repair in page 68, Step 6; then `rw image sync $SRC --image $IMG` |
| `rw syncprofile show default` answers `SYNC_PROFILE_ERROR_NOT_FOUND` | Nothing. `default` is reserved | Continue |
| Failover returns in one second, `Fld Ovr` | The target already holds the newest image version | Nothing. Run page 68, Step 8 first if you wanted a copy |
| `rw host capture` answers `SYNC_ERROR_IMAGE_EXISTS` | Capture cannot refresh an image | Use `rw image sync $SRC --image $IMG` |
| A new failover is refused; group `Fld Ovr` or `Prt Fld Ovr` | The last failover was never ended | `rw failover-group complete-failover $GROUP` |
| The source is down more than about six minutes after failback | Not seen in one run | Read the job log. If the source is lost, restore it from the Step 2 snapshot, as shown after this table |

Table: Symptoms, meanings and actions

To restore the source from the Step 2 snapshot:

```sh
oc apply -f - <<'EOF'
apiVersion: snapshot.kubevirt.io/v1beta1
kind: VirtualMachineRestore
metadata:
  name: rackware-src-restore
  namespace: rackware-spike
spec:
  target:
    apiGroup: kubevirt.io
    kind: VirtualMachine
    name: rackware-src
  virtualMachineSnapshotName: rackware-src-before-failback
EOF
```

The machine must be **stopped** for a restore. Use `virtctl stop`, not `oc delete vmi`.

In one run (RMM `7.7.4.19`), a snapshot of `rackware-src` was taken and a marker file was written after it. The machine was stopped, then restored. The restore finished in **17 s**. After `virtctl start` the marker was gone, and the hostname, machine ID and checksum of `block-01.bin` matched. The snapshot used was `rackware-src-t68`, a new snapshot and not the Step 2 snapshot. RackWare's record of the host did not change.
<!-- ev: snapshot-restore -->

## Remove the target

**Only if you have finished with the target.** These are the clean-up commands:

```sh
r "rw failover-group complete-failover $GROUP
   rw host modify $SRC --target none || true
   rw host delete $TGT"
oc delete vm $TGT -n $DR_NS
oc delete dv --all -n $DR_NS
ibmcloud ks vni detach --worker <worker id> --vni "$VNI_ID" -f
ibmcloud is virtual-network-interface-delete "$VNI_ID" -f
```

Keep the RMM's and the source's own interfaces. Keep the image versions. Deleting a target does not use or return a licence slot.

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [94 -- Prepare a RackWare Pilot Light recovery on ROVS](94-rackware-pilot-light-set-up-and-prepare.md) -- recovering into a machine that RackWare creates.
- [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md) -- the Pilot Light failover, onto a localnet.
- [96 -- Keep recovery points of a machine with RackWare](96-rackware-recovery-points-and-versions.md) -- several recovery points of a machine.
- [97 -- Restore files and older versions with RackWare](97-rackware-restore-files-and-older-versions.md) -- file restore and putting an older version back.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what these patterns mean for a DR design, and what they cost.
- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- the same Warm and Hot pattern, across two clusters.
- [65 -- Pause an application for RackWare DR snapshots](65-rackware-dr-quiesce-and-primary-udn.md) -- application-consistent recovery points, and network option B.
- [66 -- Fail over a Linux ROVS VM to a VPC server with RackWare](66-end-to-end-rackware-rovs-to-vpc-server.md) -- Pilot Light where it works without workarounds.
- [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md) -- the RMM these procedures run on.
- [69 -- Prepare a Windows source for RackWare RMM on ROVS](69-rackware-dr-windows-sources-and-testing-a-dr-copy.md) -- Windows sources, and bubble tests.
