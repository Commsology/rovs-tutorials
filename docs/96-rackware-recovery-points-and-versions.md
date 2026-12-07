# Keep recovery points of a machine with RackWare
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="All three parts run by this series' RackWare proof of concept with the source, the RMM and the target on the one cluster rovs-test-cluster. Part 2 (Pilot Light: failover, card move, record correction) run 20 September 2026. Part 1 (failover onto a machine built in advance, and failback) and Part 3 (retention, file restore, writing an older version onto a machine) run 21 September 2026. NOT run: failback from the machine RackWare created on one cluster (Part 2; it was run once on the DR cluster, 8 October 2026); the automation after the stage 2 hook (Part 2); retention by time window, what happens when the version count is exceeded, and file restore onto Windows (Part 3)." -->
<!-- style: v1 -->

Keep several versions of a machine in a RackWare image: apply a retention policy, capture versions, list them and read the space they use.

By the end of this page you have a retention policy applied to an image, a list of its versions, and the space the versions use. You can then restore from a version, as [97 -- Restore files and older versions with RackWare](97-rackware-restore-files-and-older-versions.md) shows.

![Diagram: The RMM at 192.168.200.10 keeps the image rackware-src-IMG of rackware-src. A retention policy applied to the image limits the number of versions that each capture adds.](images/96/retention-and-versions.drawio.svg)

[Download the diagram](images/96/retention-and-versions.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The retention policy `keep5` keeps five versions.
2. `rw retention-policy apply` applies it to the existing image.
3. Each capture adds a version, a ZFS snapshot. You list them and read the space they use.

## Terms used in this tutorial

- **RMM** (RackWare Management Module): the RackWare server. [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md) starts the series that builds it as a virtual machine on a ROVS cluster.
- **Image**: RackWare's copy of a machine, kept on the RMM's ZFS pool.
- **Version**: one point-in-time copy inside the image. A version is a ZFS snapshot, and versions share blocks.
- **Retention policy**: the setting that tells RackWare how many versions to keep.
- **Source**: the Linux machine that RackWare protects.
- **DR policy** and **failover group**: the RackWare objects that protect the source. A DR policy holds the schedule. A failover group is what you run a failover on.
- **Stage 1**: the copy of the machine from the source into the image.
- **Pilot Light**: no target machine exists before the disaster, and RackWare creates it during the failover.

## Before you begin

- The RMM built and licensed, with the source protected by a DR policy and a failover group.
- A Linux source.
- For the last part of [97 -- Restore files and older versions with RackWare](97-rackware-restore-files-and-older-versions.md), a recovered machine to write the older version onto. [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md) and [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md) each produce one.

## What this gives you

RackWare keeps its copy of a machine as an image on the RMM's ZFS pool. From any version in the image you can:

| Job | Where |
|---|---|
| Get single files back, onto the machine | [97 -- Restore files and older versions with RackWare](97-rackware-restore-files-and-older-versions.md) |
| Get single files back, onto the RMM | [97 -- Restore files and older versions with RackWare](97-rackware-restore-files-and-older-versions.md) |
| Put a whole machine back to that point in time | [97 -- Restore files and older versions with RackWare](97-rackware-restore-files-and-older-versions.md) |

Table: What a version lets you do, and the page that shows it

Versions are small. They are ZFS snapshots that share blocks. Step 6 shows the space four versions used.

A failover always recovers the newest version. You cannot point a whole-machine recovery at an older version in one move. The option that looks as though it chooses a version is ignored. It is a two-step job: recover the machine, then write the version you want onto it. [97 -- Restore files and older versions with RackWare](97-rackware-restore-files-and-older-versions.md) explains.

## Values

```sh
RMM=192.168.200.10
SRC_IP=192.168.200.20
IMG=rackware-src-IMG
POLICY=spike-dr             SCHEDULE=s1
GROUP=spike-fg
RET=keep5                   # the retention policy
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }        # run on the RMM
s() { ssh -i $KEY root@$SRC_IP "$@"; }     # run on the source
```

Do not put a whole `ssh` command in a shell variable (for example `R="ssh ... root@$RMM"`, then `$R "..."`). On the cluster used, that did not expand as a command, and the step silently did nothing. Use the functions `r` and `s` from the Values, or write the command out each time.
<!-- ev: ssh-variable -->

## Step 1: Optional: put markers on the source that you can tell apart

Do this to prove the procedure on a test machine. Each version then holds different content.

```sh
s "mkdir -p /srv/backuptest && \
   echo 'this is version ONE' > /srv/backuptest/marker.txt && \
   dd if=/dev/urandom of=/srv/backuptest/only-in-v1.bin bs=1M count=8 && \
   sync && md5sum /srv/backuptest/*"
```

Keep the output. A restore must give the same checksums. After the first capture (Step 4), change the markers and capture again, as the run did:

```sh
s "echo 'this is version TWO' > /srv/backuptest/marker.txt && \
   rm -f /srv/backuptest/only-in-v1.bin && \
   dd if=/dev/urandom of=/srv/backuptest/only-in-v2.bin bs=1M count=8 && \
   sync && md5sum /srv/backuptest/*"
```

A third change to the marker file:

```sh
s "echo 'this is version THREE' > /srv/backuptest/marker.txt && sync && cat /srv/backuptest/marker.txt"
```

The oldest version now holds `only-in-v1.bin`, which the source no longer has.

## Step 2: Create a retention policy

Do Steps 2 and 3 once per image. Keeping a number of versions is simplest:

```sh
r "rw retention-policy create $RET --number 5"
```

`--number` cannot be combined with the time-window options.

## Step 3: Apply it to the image

```sh
r "rw retention-policy apply $RET --image $IMG
   rw retention-policy show $RET"
```

It works on an image that already exists. The installer warns that "Old images WILL NOT have Sync Backup and Data Retention features". That warning did not apply in one run, and no new capture was needed.
<!-- ev: apply-existing-image -->

## Step 4: Capture -- each capture now adds a version

Check that the failover group is `Idle` first:

```sh
r "rw failover-group show $GROUP | sed -n '1p'"
```

If it says anything other than `Idle`, the capture silently does nothing. It reports `1 DR host(s) started syncing.`, the machine never leaves `Discovered`, no version appears, and no error is logged anywhere. This was seen on the cluster used. Clear the group first:

```sh
r "rw failover-group complete-failover $GROUP --delete-provisioned-targets"
```

That command is for a group whose last failover created its machine, as in [94 -- Prepare a RackWare Pilot Light recovery on ROVS](94-rackware-pilot-light-set-up-and-prepare.md) and [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md). For a machine you built, as in [93 -- Fail back to the original source with RackWare](93-rackware-fail-back-to-the-original-source.md), leave out `--delete-provisioned-targets`, as that page does when it ends the failover.

Then capture:

```sh
r "rw drpolicy sync $POLICY --stage1 --schedule $SCHEDULE"
r "rw image show"          # wait for the image to reach CAPTURED
```

With the group `Idle`, a capture made a version in 22 s.
<!-- ev: capture-22s -->

## Step 5: List the versions

```sh
r "rw image list-versions $IMG"
```

Expect one line per version, newest first. After four captures, the list was:
<!-- ev: list-versions -->

```
09/21 03:15:50  00000027-0000-4000-8000-000000000027 ( Complete )  NO   1149
09/21 03:15:37  00000028-0000-4000-8000-000000000028 ( Complete )  NO   1145
09/21 02:36:00  00000029-0000-4000-8000-000000000029 ( Complete )  NO   985
09/20 02:34:13  0000002a-0000-4000-8000-00000000002a ( Complete )  NO   36
```

Copy the version identifier you want. Every command on [97 -- Restore files and older versions with RackWare](97-rackware-restore-files-and-older-versions.md) needs it. Set it once:

```sh
VER=00000029-0000-4000-8000-000000000029     # the tested "version ONE"; use your own
```

The time shown is the start of the sync that made the version, in the RMM's local time.

If only one version exists, retention is not working. Stop, and check Steps 3 and 4.

## Step 6: See the summary and the space used

```sh
r "rw image show $IMG | grep -iA4 'Retention Policy Info'; zpool list | tail -1"
```

Expect:

```
Retention Policy Info :
    Applied Policy Name      : keep5
    Total Versions Retained  : 4
    Latest Version Timestamp : Mon Sep 21 03:15:50 2026
    Oldest Version Timestamp : Sun Sep 20 02:34:13 2026
```

Four versions of a machine using 2.4 GB took 2.00 GB of pool in total, in one run on RMM `7.7.4.19`.
<!-- ev: pool-space -->

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [97 -- Restore files and older versions with RackWare](97-rackware-restore-files-and-older-versions.md) -- restore single files from a version, and put a whole machine back to an older version.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what these patterns mean for a DR design, and what they cost.
- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- the same Warm and Hot pattern, across two clusters.
- [65 -- Pause an application for RackWare DR snapshots](65-rackware-dr-quiesce-and-primary-udn.md) -- application-consistent recovery points, and network option B.
- [66 -- Fail over a Linux ROVS VM to a VPC server with RackWare](66-end-to-end-rackware-rovs-to-vpc-server.md) -- Pilot Light where it works without workarounds.
- [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md) -- the RMM these procedures run on.
- [69 -- Prepare a Windows source for RackWare RMM on ROVS](69-rackware-dr-windows-sources-and-testing-a-dr-copy.md) -- Windows sources, and bubble tests.
