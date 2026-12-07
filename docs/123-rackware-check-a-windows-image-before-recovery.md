# Check a Windows image before recovery with RackWare
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="Run by this series' RackWare proof of concept on rovs-test-cluster: Part 2 on 24-25 September. Not run: checking an image version older than the newest." -->
<!-- style: v1 -->

Check a Windows image on the RackWare RMM with a short script that reads the registry hives, then recover only from a version made without TNG on ROVS.

By the end of this page you have a Windows image whose newest version was made without TNG, checked on the RMM with a short script, and a recovery from that version that boots.

!!! danger "Never recover Windows from a TNG image version"
    **On RMM `7.7.4.19`, a TNG image of Windows (an image made by a sync run with `--tng`) can hold registry hives that their own logs cannot bring up to date.** The recovered machine then stops at boot with `0x74`, or RackWare's preparation fails. This was reproduced on demand. Some TNG recoveries boot anyway, by chance. **Recover Windows only from a version made by a sync without `--tng`.** Also, a sync without TNG followed by a sync with TNG fails on `DataStore.edb` every time. [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#rpo-is-an-engine-choice) explains what TNG is and what this costs.

![Diagram: The RackWare RMM at 192.168.200.10 syncs win-src into the image win-src-IMG3 without TNG. A script on the RMM checks the registry hives. The checked version is recovered onto win-tgt2.](images/123/windows-image-check.drawio.svg)

[Download the diagram](images/123/windows-image-check.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The newest version of `win-src-IMG3`, made without `--tng`.
2. The script on the RMM mounts C: read-only and checks the registry hives.
3. The recovery onto `win-tgt2` uses the version you checked.

## Terms used in this tutorial

- **RMM**: the RackWare server that holds the images and runs the `rw` commands. [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md) starts the series that builds it.
- **Source** and **target**: a source is a machine RackWare protects. A new source uses one licence slot; a target never does.
- **Image** and **version**: an image is a directory on the RMM under `/srv/images/`, named by a UUID, with one `.img` file for each volume. Each sync adds a version to it. A recovery with no `--version` uses the newest version.
- **Stage 1** and **stage 2**: stage 1 is a sync from a source into an image. Stage 2 is a sync from an image onto a target.
- **TNG**: a RackWare sync option, selected with `--tng`. A TNG sync prints `[TNG Delta Sync]` next to the volume. [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#rpo-is-an-engine-choice) explains what it is.
- **Registry hive**: a file such as `SYSTEM`, with two log files, `SYSTEM.LOG1` and `SYSTEM.LOG2`.
- **WinPE**: RackWare's WinPE shows on the console during a Windows recovery. It boots with Secure Boot on.

## Results of the image check

With RackWare's TNG tracker installed on the source `win-src` (Windows Server 2022 `10.0.20348`), the runs gave these results:

| | Result |
|---|---|
| Sync without TNG | 166 s. Afterwards **every hive was finished and the check passed** |
| Recovery from that version onto `win-tgt2` | **391 s, and it booted** |
| The check on two TNG images that failed to recover | **Flagged both.** One stopped at boot with `0x74`; one failed with `SYNC_ERROR_PREPARE` after 295 s |

Table: Results of the image check

<!-- ev: part2-results -->

### Before you start

- The RMM is built and reachable: [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md).
- The Windows source is prepared and has an image: [69 -- Prepare a Windows source for RackWare RMM on ROVS](69-rackware-dr-windows-sources-and-testing-a-dr-copy.md).
- A Windows target exists, built in advance: [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md), or [120 -- Build a Windows target on a DR cluster with RackWare](120-rackware-build-a-windows-target-on-the-dr-cluster.md#part-4-a-windows-target-on-the-dr-cluster), Part 4, on a second cluster.

### Why you need the check

A Windows registry hive is a file such as `SYSTEM`, with two log files, `SYSTEM.LOG1` and `SYSTEM.LOG2`. A hive that was being written when it was copied is *unfinished*. Windows finishes it at boot by replaying its log records, in order, from the hive's last finished write.

In a TNG image, the hive and its logs are copied out of step. The run of log records can then have a gap, and the hive cannot be finished. On RMM `7.7.4.19` the result depended on which hive it was:

| Hive left unfinished | What happened |
|---|---|
| `DEFAULT` (`win-src-IMG2`) | RackWare's preparation passed. Windows stopped at boot with `0x74`, every time |
| `SYSTEM` (`win-src-IMG3`) | RackWare's preparation failed: `SYNC_ERROR_PREPARE`, "Unable to query offline registry key ...\Tcpip\Parameters\Interfaces" |
| `SYSTEM` / `SOFTWARE` (a third TNG image) | Booted. The hive's data happened to be complete |

Table: What happened to TNG images with an unfinished hive

<!-- ev: tng-windows-recovery -->

**Nothing in RackWare reports this.** The script in Step 1 reads the hive headers and their logs, and says whether each hive can be finished.

**A flag means "at risk", not "will fail".** The third TNG image in the table is flagged, and it booted.

### Values

```sh
RMM=192.168.200.10
SRC=win-src            SRC_IP=192.168.200.40
IMG=win-src-IMG3
TGT=win-tgt2
IMG_DIR=/srv/images/<image uuid>        # win-src-IMG3 on the RMM
CVOL=0xe64c29bc4c2987ff.img             # win-src's C: volume, 41 GB
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }        # run on the RMM
```

`IMG_DIR` and `CVOL` are different for every image. Step 4 shows how to find yours.

## Make the version to check

### Step 1: Put the check on the RMM

Save this script as `/root/hive-check.py` on the RMM. It needs only Python 3 and its standard library. It reads files and changes nothing.

??? example "`hive-check.py`"
    ```python
    #!/usr/bin/env python3
    """Report whether Windows registry hives can be finished from their own logs.

    Usage: hive-check.py <config-dir>   (a copy of Windows/System32/config, read-only is fine)

    A hive whose two header sequence numbers differ was being written when it was copied.
    Windows finishes it from HIVE.LOG1/LOG2 by replaying records in order, starting at the
    hive's second sequence number. If the records in the two logs do not form an unbroken run
    from there to the newest record either log holds — including the record at that number
    itself — the hive cannot be brought up to date:
    its data may still load, or may not. Written 25 September 2026.
    """
    import os
    import struct
    import sys

    HIVES = ["SYSTEM", "SOFTWARE", "DEFAULT", "SAM", "SECURITY", "DRIVERS", "COMPONENTS", "ELAM", "BBI"]


    def log_records(path):
        """First and last sequence number of the unbroken run of records in a log file."""
        try:
            data = open(path, "rb").read()
        except OSError:
            return None
        off, seqs = 512, []
        while off + 40 <= len(data) and data[off:off + 4] == b"HvLE":
            size, _flags, seq = struct.unpack("<III", data[off + 4:off + 16])
            if seqs and seq != seqs[-1] + 1:
                break
            seqs.append(seq)
            if size < 40:
                break
            off += size
        return (seqs[0], seqs[-1]) if seqs else None


    def main(d):
        bad = 0
        for h in HIVES:
            p = os.path.join(d, h)
            if not os.path.exists(p):
                continue
            s1, s2 = struct.unpack("<II", open(p, "rb").read(12)[4:12])
            logs = [log_records(p + ".LOG1"), log_records(p + ".LOG2")]
            runs = [r for r in logs if r]
            newest = max((r[1] for r in runs), default=None)
            reach = s2 - 1
            while any(r[0] <= reach + 1 <= r[1] for r in runs):
                reach = max(r[1] for r in runs if r[0] <= reach + 1 <= r[1])
            if s1 == s2:
                state = "finished"
            elif newest is not None and reach >= s2 and reach >= newest:
                state = "unfinished, logs bring it up to date"
            else:
                state = f"UNFINISHED, LOGS STOP AT {reach} OF {newest}"
                bad += 1
            print(f"{h:11} {s1}/{s2}  LOG1 {logs[0]}  LOG2 {logs[1]}  {state}")
        return 1 if bad else 0


    if __name__ == "__main__":
        sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else "."))
    ```

Copy the file to the RMM with any file copy over SSH.

### Step 2: Make a version without TNG

Run a stage 1 **without** `--tng`:

```sh
r "time rw image sync $SRC --image $IMG"          # no --tng
```

The two runs took 166 s and 181 s.

<!-- ev: part2-results -->

In the "Included in sync" list, there is **no** `[TNG Delta Sync]` tag next to `C:`. A TNG sync prints `C:  13.4633 GB   [TNG Delta Sync]`. A sync without TNG prints the size only.

The command prints a `Jobid file:` line. Keep it.

### Step 3: Confirm which version you will check and recover

```sh
r "rw image list-versions $IMG"
```

The output shows the newest version at the time of step 2, marked `( Complete )`, with the job ID of step 2. The job ID is shown in decimal. The job log's file name is the same number in hexadecimal: job `4052` is `/var/log/rackware/by-jobid/0000000000000fd4.log`.

**Write down the version ID.** A recovery with no `--version` uses the newest version. If a scheduled sync runs between this step and step 7, the newest version changes. If that sync used TNG, the version you checked is no longer the one you recover.

### Step 4: Find the image's C: volume

Each image is a directory under `/srv/images/`, named by a UUID. Each volume is one `.img` file in it. For `win-src-IMG3`:

| File | Size | Volume |
|---|---|---|
| `0xe64c29bc4c2987ff.img` | 40,999,321,600 | **`C:`** |
| `0x987e28b57e288dd6.img` | 1,468,006,400 | not identified |
| `0xd4291332.img` | 104,857,600 | not identified |

Table: Volume files of `win-src-IMG3`

To map an image name to its directory, use `zfs list`, as [65 -- Pause an application for RackWare DR snapshots](65-rackware-dr-quiesce-and-primary-udn.md#step-3-prove-the-snapshot-fell-between-the-two-scripts), Part 1 step 3, does: `zfs list`: the dataset mounted under `/srv/images/` whose size matches the image.

## Mount the image and run the check

### Step 5: Mount C: read-only and copy the registry folder

**Mount the live `.img` file, not a file under `.zfs/snapshot/`.** A read through `.zfs/snapshot` mounts the ZFS snapshot automatically. RackWare then refuses the recovery with `Snapshot ... is already mounted`, and `rw image unmount` cannot clear it.

RackWare stores `C:` as an XFS file system. Mount it with loop and `ro,norecovery,nouuid`, and unmount it straight away. Without `nouuid` the mount fails with "Filesystem has null UUID".

```sh
r "mkdir -p /mnt/check
   mount -o ro,loop,norecovery,nouuid $IMG_DIR/$CVOL /mnt/check
   ls /mnt/check/Windows/System32/config/SYSTEM*"
```

The output shows `SYSTEM`, `SYSTEM.LOG1` and `SYSTEM.LOG2`.

Copy `/mnt/check/Windows/System32/config` to a new folder on the RMM, for example `/root/check-$IMG`. Then unmount:

```sh
r "umount /mnt/check; rmdir /mnt/check"
```

The check runs on read-only copies of the image's `Windows/System32/config`, kept on the RMM.

Only the newest version can be checked this way. To check an older version you must read its ZFS snapshot, which is the `.zfs/snapshot` trap described at the start of this step.

<!-- ev: older-version-check -->

### Step 6: Run the check

```sh
r "python3 /root/hive-check.py /root/check-$IMG; echo exit=\$?"
```

Run the script from `/root/hive-check.py` on the RMM, against the copied hive folders.

The script prints one line for each hive it finds: `SYSTEM`, `SOFTWARE`, `DEFAULT`, `SAM`, `SECURITY`, `DRIVERS`, `COMPONENTS`, `ELAM`, `BBI`. Each line gives the hive's two header sequence numbers, the first and last record of the unbroken run in each log, and one of three states:

| State | It means |
|---|---|
| `finished` | The hive was not being written when it was copied |
| `unfinished, logs bring it up to date` | Windows can finish it from its logs |
| `UNFINISHED, LOGS STOP AT <n> OF <m>` | **The logs cannot finish it.** The version is at risk |

Table: States the script reports

It exits `1` if any hive is flagged, and `0` if none is.

For a version made without TNG the output shows every hive `finished`, and `exit=0`. That is the result recorded for `win-src-IMG3` after a sync without TNG.

The check gave these results on the images tested:

| Image | What the check found | Recovery |
|---|---|---|
| `win-src-IMG2`, TNG deltas | `DEFAULT` 61/60, logs hold 58 to 59 only: flagged | `0x74` at boot, every time |
| `win-src-IMG3`, one TNG delta after 150 writes to `HKEY_USERS\.DEFAULT` | `DEFAULT` 68/67, logs 65 and 70 to 74; `SYSTEM` 5986/5985, logs 5985 then 6459 to 6465: flagged | `SYNC_ERROR_PREPARE` after 295 s |
| A third image, TNG deltas | Flagged | Booted, 390 s |
| A hive set that booted | Passed | Booted |
| `win-src-IMG3` after a sync without TNG | **Every hive finished: passed** | Safe recovery point |

Table: What the check found on each image tested

<!-- ev: hive-check-images -->

## Recover the checked version

### Step 7: Recover the version you checked

Confirm that the newest version is still the one from step 3:

```sh
r "rw image list-versions $IMG"
```

Then recover it:

```sh
r "time rw image sync $IMG --target $TGT --filter-file /opt/rackware/win-apprepository.filter"
```

A recovery from a version made without TNG took 391 s and the output said "booted successfully". The target held the newest registry value written on the source.

<!-- ev: part2-results -->

To recover through a failover group instead, follow [64 -- Fail over and back a Windows VM with RackWare on ROVS](121-rackware-fail-over-windows-across-clusters.md#part-5-fail-a-windows-machine-over-and-back), Part 5. It runs every sync without `--tng`.

`rw image sync <image> --target <machine> --version <uuid>` worked on Linux.

<!-- ev: version-and-filter-file -->

### Step 8: Expect the next TNG sync to fail once

If you go back to TNG syncs after this, **the first `--tng` sync after a sync without TNG fails.** This was reproduced on the first try:

```
RSP_SYNC_ERROR  SYNC_ERROR_TNG_APPLY_DELTA  STATUS_ERROR
```

The job log names `Windows/SoftwareDistribution/DataStore/DataStore.edb`, status 22. RackWare keeps the previous version. The next `--tng` sync reports `C:` as `[Full Sync - Out-of-Sync]` (205 s in one run), and later TNG deltas are normal.

<!-- ev: tng-after-notng -->

**So each switch back to TNG costs one sync cycle.** A DR policy reports that cycle as a failure. And a Windows version made with TNG is still not one to recover from.

### Clean up

```sh
r "rm -rf /root/check-$IMG"
```

Make sure `/mnt/check` is not mounted before the next sync or recovery. Keep `/root/hive-check.py` on the RMM for the next check.

## If something goes wrong

| You see | It means | Do |
|---|---|---|
| The script prints nothing and exits `0` | It found no hive files. The path is wrong, or the copy is empty | **Do not treat this as a pass.** Point it at the folder that holds `SYSTEM`, `SOFTWARE` and their `.LOG1` and `.LOG2` files |
| `UNFINISHED, LOGS STOP AT ...` on any hive | That hive cannot be finished from its logs | Do not recover this version. Go back to step 2 and make a version without TNG |
| `C:` shows `[TNG Delta Sync]` in step 2 | The sync used TNG | Run it again without `--tng` |
| `mount` fails: "Filesystem has null UUID" | `nouuid` is missing | Add `nouuid` to the mount options |
| Recovery refused: `Snapshot ... is already mounted` | A read went through `.zfs/snapshot` and ZFS mounted the snapshot | Unmount that automatic ZFS mount. `rw image unmount` does not clear it |
| Recovery ends `SYNC_ERROR_PREPARE`, "Unable to query offline registry key ...\Tcpip\Parameters\Interfaces" | `SYSTEM` in the version could not be finished | Make a version without TNG, check it, and recover again |
| Recovery ends `SYNC_ERROR_REBOOT`, or `SYNC_ERROR_OS_BOOT_TIMEOUT` after about an hour; the console shows WinPE | Windows crashed at first boot, and RackWare's WinPE hid it. The cause is the same unfinished hive | Recover from a checked version made without TNG. One run got `SYNC_ERROR_REBOOT` in 414 s; the first such case waited 4,002 s |
| After a failed recovery, the source has no image or target | RackWare cleared them | Tie the source to its image again: `rw host modify <source> --clear-image`, then `rw host modify <source> --image <image>`. Set its target again and check `rw failover-group show <group>` |
| `SYNC_ERROR_TNG_APPLY_DELTA` on `DataStore.edb` | The first TNG sync after a sync without TNG | Nothing. The next sync falls back to a full sync of `C:` |

Table: Symptoms, causes and actions

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

Test a Hot Linux target without touching it: [124 -- Bubble test a Hot Linux target with RackWare on ROVS](124-rackware-bubble-test-a-hot-linux-target.md).
