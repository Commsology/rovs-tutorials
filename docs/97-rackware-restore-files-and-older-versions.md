# Restore files and older versions with RackWare
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="All three parts run by this series' RackWare proof of concept with the source, the RMM and the target on the one cluster rovs-test-cluster. Part 2 (Pilot Light: failover, card move, record correction) run 20 September 2026. Part 1 (failover onto a machine built in advance, and failback) and Part 3 (retention, file restore, writing an older version onto a machine) run 21 September 2026. NOT run: failback from the machine RackWare created on one cluster (Part 2; it was run once on the DR cluster, 8 October 2026); the automation after the stage 2 hook (Part 2); retention by time window, what happens when the version count is exceeded, and file restore onto Windows (Part 3)." -->
<!-- style: v1 -->

Restore single files from an older RackWare version onto a machine or the RMM, and write a whole older version onto a recovered machine on ROVS.

![Diagram: A version of the image rackware-src-IMG on the RMM restores single files onto rackware-src, single files onto the RMM, or a whole older version onto the recovered machine rackware-src-TGT.](images/97/restore-from-version.drawio.svg)

[Download the diagram](images/97/restore-from-version.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are what this chapter restores.

1. Single files go back onto `rackware-src`, into `/srv/restored`.
2. Single files go onto the RMM, into `/srv/rackware/restored`.
3. The whole version is written onto `rackware-src-TGT` at 192.168.200.50, in `rackware-spike-dr`.

## Terms used in this tutorial

- **RMM**: the RackWare server. It keeps each machine's copy as an image on its ZFS pool.
- **Image**: RackWare's copy of a machine, kept on the RMM's ZFS pool.
- **Version**: one point-in-time copy inside an image. Versions are ZFS snapshots that share blocks.
- **Retention policy**: tells RackWare how many versions to keep.
- **Source**: the machine that RackWare protects. Here it is `rackware-src`.
- **Recovered machine**: the machine that a failover produced from the source. Step 5 writes an older version onto it.

## Before you start

[96 -- Keep recovery points of a machine with RackWare](96-rackware-recovery-points-and-versions.md) leaves you with an image that keeps several versions under a retention policy, and with `VER` set to the identifier of the version you want. This page starts from there.

- The RMM built and licensed, with the source protected by a DR policy and a failover group.
- For Step 5 only: a recovered machine to write the older version onto, from [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md) or from [94 -- Prepare a RackWare Pilot Light recovery on ROVS](94-rackware-pilot-light-set-up-and-prepare.md) and [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md).
- A Linux source.

From any version you can get single files back onto the machine (Steps 1 to 3), get single files back onto the RMM (Step 4), or put a whole machine back to that point in time (Steps 5 and 6).

## Values

```sh
RMM=192.168.200.10
SRC=rackware-src            SRC_IP=192.168.200.20
IMG=rackware-src-IMG
GROUP=spike-fg
RET=keep5                   # the retention policy
TGT=rackware-src-TGT        TGT_IP=192.168.200.50      # Steps 5 and 6 only: the recovered machine
TGT_VM=rackware-src-tgt     DR_NS=rackware-spike-dr    # its name and namespace in OpenShift
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }        # run on the RMM
s() { ssh -i $KEY root@$SRC_IP "$@"; }     # run on the source
```

**Do not put a whole `ssh` command in a shell variable** (for example `R="ssh ... root@$RMM"`, then `$R "..."`). In one run that did not expand as a command, and the step silently did nothing. Use the `r` and `s` functions in the Values block, or write the command out each time.

## Restore single files from a version

### Step 1: Look inside a version before you restore from it

```sh
r "rw image browse-version $IMG --version $VER --path /srv/backuptest"
```

The output shows real file detail:

```
Permissions  Hard links  UID   GID   Size  Modified       Name
-rw-r--r--   1           root  root  8.0M  Sep 21 01:50   only-in-v1.bin
-rw-r--r--   1           root  root  20    Sep 21 01:50   marker.txt
```

Use this to confirm that a file was present at that point in time, and to get its exact path.

### Step 2: Restore files onto the machine

**The destination directory must already exist.** The restore does not create it.

```sh
s "mkdir -p /srv/restored"
```

A new directory is safer than putting files back over the top. Use `--replace` only when you mean to overwrite in place.

Write the list of files to restore on the RMM, one full path per line:

```sh
r "printf '/srv/backuptest/only-in-v1.bin\n/srv/backuptest/marker.txt\n' > /root/restore-list.txt"
```

Restore:

```sh
r "rw image file-restore $IMG \
    --version $VER \
    --restore-list-file /root/restore-list.txt \
    --destination $SRC \
    --destination-restore-path /srv/restored"
```

The restore mounts the version, copies, unmounts, and finishes with `completed successfully`.

`--destination-restore-path` and `--replace` cannot be used together:

| Option | Effect |
|---|---|
| `--destination-restore-path <dir>` | Everything goes under that directory |
| `--replace` | Files go back where they came from, and overwrite what is there |

Table: The two restore destination options

`--replace` is refused on a system area: `/` and `/boot` on Linux. RackWare's help also refuses the Windows drive, `Program Files` and `Windows` on Windows.
<!-- ev: replace-system-areas -->

### Step 3: Check what came back

```sh
s "ls -l /srv/restored
   md5sum /srv/restored/*
   cat /srv/restored/marker.txt
   echo '--- live data, must be unchanged ---'
   ls -l /srv/backuptest/"
```

Three things show that the restore worked:

1. The deleted file is back with the checksum it had in the markers step of [96 -- Keep recovery points of a machine with RackWare](96-rackware-recovery-points-and-versions.md). In one run: `only-in-v1.bin cb0e5ee582d9b22fb58e9a57776cb1fa`.
2. `marker.txt` says `this is version ONE`, with its original time (`Sep 21 01:50`), not the time of the restore.
3. The live files under `/srv/backuptest` have not changed. In one run they still held `this is version THREE`, with `only-in-v2.bin`.

<!-- ev: file-restore-checks -->

### Step 4: Restore files onto the RMM instead

Do this when the machine is broken, or when you only want to look at a file.

```sh
r "mkdir -p /srv/rackware/restored
   rw image file-restore $IMG \
     --version $VER \
     --restore-list-file /root/restore-list.txt \
     --rmm \
     --destination-restore-path /srv/rackware/restored
   md5sum /srv/rackware/restored/*"
```

`--rmm` and `--destination` cannot be used together.

In one run the checksums matched the originals.
<!-- ev: restore-to-rmm -->

## Why a profile cannot choose the version

A sync profile accepts `--version`. A failover group accepts that profile as its failover profile. **The failover then recovers the newest version anyway, with no error and no warning.** In one run, a failover with `Failover Profile: from-v1`, set to version ONE, produced a machine that held version THREE. The machine's record shows why:

```
flex_info.host_sync_profile[0].name = from-v1
flex_info.host_sync_profile[0].deprecated_options.snapshot_version = bdb06cc6-...
```

<!-- ev: version-ignored -->

**`deprecated_options`.** RackWare's own data model marks the field as deprecated. The option is still documented on `syncprofile create` and `host modify-syncprofile`. Do not use this route. If you tried it, clean up as in [Clean up](#clean-up) on this page: a deleted profile that a group still names breaks every later failover.

## Put a whole machine back to an older version

What works is to write the version onto a machine that exists. It takes two steps: get a machine, then write the version you want onto it.

### Step 5: Write the older version onto a recovered machine

First, get a machine. Recover one with [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md), or with [94 -- Prepare a RackWare Pilot Light recovery on ROVS](94-rackware-pilot-light-set-up-and-prepare.md) and all four phases in it and in [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md). It holds the newest version. That is expected.

Second, write the version you want onto it:

```sh
r "rw image sync $IMG \
    --target $TGT \
    --version $VER"
```

The sync ends with:

```
Image sync done:
Image:  rackware-src-IMG
Target: rackware-src-TGT
```

**RackWare must reach the machine at the address it has recorded.** If you replaced the machine's card as in [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md), correct the record first (the step "Correct RackWare's record" on that page). Otherwise the sync fails with an error that does not name the cause:

```
SYNC_ERROR_DETERMINE_BOOTED_OS
Details: SSH connection to remote host root@172.17.1.59 failed (255)
```

Nothing in that error says the record is out of date. Correct it, then run the sync again:

```sh
r "rw host modify $TGT --new-host $TGT_IP"
```

### Step 6: Restart the machine and confirm which version arrived

```sh
virtctl restart $TGT_VM -n $DR_NS
```

**Wait for SSH, not for ping.** The machine answers pings while it is still restarting.

```sh
until ssh -o ConnectTimeout=6 -i $KEY root@$TGT_IP true 2>/dev/null; do sleep 10; done
ssh -i $KEY root@$TGT_IP "cat /srv/backuptest/marker.txt; ls -l /srv/backuptest/"
```

The machine now holds the older version. In one run:

```
this is version ONE
marker.txt      67280164290de25c2ec233d2d2949c66
only-in-v1.bin  cb0e5ee582d9b22fb58e9a57776cb1fa
```

A machine that held version THREE then held version ONE, including a file deleted two versions earlier. The checksums matched the originals.
<!-- ev: older-version-written -->

## If something goes wrong

| You see | It means | Do |
|---|---|---|
| `1 DR host(s) started syncing.`, the host stays `Discovered`, no new version | The failover group is not `Idle` | Run `complete-failover`, then capture again (Step 4 of [96 -- Keep recovery points of a machine with RackWare](96-rackware-recovery-points-and-versions.md)) |
| Only one version in `list-versions` | Retention is not applied to the image | Apply the retention policy (Step 3 of [96 -- Keep recovery points of a machine with RackWare](96-rackware-recovery-points-and-versions.md)), then capture again |
| File restore fails on the destination path | The directory does not exist | Create it first (Step 2) |
| `--replace` refused | The path is a system area (`/`, `/boot`) | Restore with `--destination-restore-path` instead |
| A failover with a version set in its profile recovers the newest data | The version is ignored | Step 5, the two-step method |
| `SYNC_ERROR_DETERMINE_BOOTED_OS` ... `SSH connection ... failed (255)` | RackWare holds the machine's old address | `rw host modify $TGT --new-host $TGT_IP`, then sync again |
| Every failover fails in under a second but reports success | The group names a deleted sync profile | Reset both profiles to `default` (Clean up) |
| `syncprofile create` refuses `--sync-type` | That option is on `host modify-syncprofile`, not on `syncprofile create` | Not needed on this page |
| A step run through `$R "..."` does nothing | A whole `ssh` command held in a variable does not expand | Use the `r` function, or write the command out |

Table: Symptoms, causes and actions for file restore and version restore

## Clean up

If you pointed the failover group at a sync profile, **reset both the failover profile and the fallback profile before you delete the profile.** The run reset only the failover profile. The group kept the deleted profile as its fallback profile, and every later failover failed in under a second while it reported success.
<!-- ev: deleted-profile -->

```sh
r "rw failover-group modify-host $GROUP --origin $SRC --failover-profile default --fallback-profile default"
r "rw syncprofile delete from-v1"
```

To stop keeping versions, and to remove the test files:

```sh
r "rw retention-policy remove-image $RET --image $IMG"
r "rw retention-policy delete $RET"
s "rm -rf /srv/backuptest /srv/restored"
```

Removing `/srv/rackware/restored` from the RMM after Step 4 was not recorded. Delete it by hand if you do not need the files.

Remove the recovered machine from Step 5 as in "Clean up" on [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md), or "Remove the target" on [93 -- Fail back to the original source with RackWare](93-rackware-fail-back-to-the-original-source.md).

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md) -- the first page of this series.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what these patterns mean for a DR design, and what they cost.
- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- the same Warm and Hot pattern, across two clusters.
- [65 -- Pause an application for RackWare DR snapshots](65-rackware-dr-quiesce-and-primary-udn.md) -- application-consistent recovery points, and network option B.
- [66 -- Fail over a Linux ROVS VM to a VPC server with RackWare](66-end-to-end-rackware-rovs-to-vpc-server.md) -- Pilot Light where it works without workarounds.
- [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md) -- the RMM these procedures run on.
- [69 -- Prepare a Windows source for RackWare RMM on ROVS](69-rackware-dr-windows-sources-and-testing-a-dr-copy.md) -- Windows sources, and bubble tests.
