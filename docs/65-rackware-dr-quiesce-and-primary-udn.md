# Pause an application for RackWare DR snapshots
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="Part 1 (Linux, a scheduled policy sync, MariaDB, Windows; 25-27 September) run on one cluster, rovs-test-cluster. Run by this series' RackWare proof of concept. Part 2 (the primary UDN target) is on page 122." -->
<!-- style: v1 danger=4 reason="a failed Windows pause still leaves an incomplete image, route advertisement restarts networking on every worker, failback overwrites the source, and the first cross-cluster rollout stopped DR replication" -->

Pause an application just before RackWare takes its snapshot, so each recovery point is consistent, for Linux, MariaDB and Windows Server 2022.

By the end of this page you have application-consistent recovery points, including scheduled ones, and a tested pause for a Linux machine, a MariaDB database and a Windows application.

## The series

- [65 -- Pause an application for RackWare DR snapshots](65-rackware-dr-quiesce-and-primary-udn.md) -- Part 1: pause the application for RackWare's snapshot, with MariaDB and Windows examples.
- [122 -- Recover RackWare DR onto a primary UDN and back](122-rackware-recover-onto-a-primary-udn-and-back.md) -- Part 2: recover onto a primary UDN, fail back, and repeat it across two clusters.

![Diagram: The RMM at 192.168.200.10 syncs rackware-src. A freeze script runs before RackWare takes the LVM snapshot of vg_bulk/lv_bulk, and a thaw script runs after it.](images/65/pause-for-snapshot.drawio.svg)

[Download the diagram](images/65/pause-for-snapshot.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. `q-pre.sh` freezes the application. `VITAL=y` makes the sync stop if it fails.
2. RackWare takes the snapshot of `vg_bulk/lv_bulk` while the application is paused.
3. `q-post.sh` thaws the application.

## Terms used in this tutorial

- **RMM**: the RackWare server that holds the images and runs the syncs and failovers. The `rw` commands and the job logs in this tutorial are on the RMM.
- **Image**: the copy of the source machine that RackWare keeps on the RMM. Each sync adds a version to it.
- **LVM** (Logical Volume Manager): the volume layer that gives RackWare a snapshot of the source. A volume group is LVM's pool of disk space.
- **VSS** (Volume Shadow Copy Service): the Windows snapshot service that the pause hook runs around.
- **TNG**: a RackWare sync option, set with `--tng`. Never recover Windows from a TNG image version on this build.

## What this tutorial covers

- **[Part 1](#part-1-pause-the-application-for-rackwares-snapshot)** makes each recovery point application-consistent. A script pauses the application just before RackWare's snapshot -- LVM on Linux, VSS on Windows -- and resumes it just after. This works for scheduled syncs, and was run with a real MariaDB database.
- **Part 2** is on the next page: [122 -- Recover RackWare DR onto a primary UDN and back](122-rackware-recover-onto-a-primary-udn-and-back.md). It recovers onto a target that needs **no VPC virtual network interface of its own**. It sits on a primary UDN, and VPC routes serve the whole network. Then it fails back, on one cluster and across two.

These refine the RackWare DR pattern in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) and [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md).

RackWare RMM `7.7.4.19` was used throughout. Part 2 was run on one cluster and then repeated across two clusters -- see [Across two clusters](122-rackware-recover-onto-a-primary-udn-and-back.md#across-two-clusters). The cross-cluster run needs cluster-wide changes on the DR cluster, and the first attempt at them broke Regional DR replication for about 35 minutes. Read that section before you try it.
<!-- ev: runs -->

## Part 1: Pause the Application for RackWare's Snapshot

You end with syncs whose recovery points are application-consistent, including scheduled ones. A script pauses the application just before RackWare's snapshot and resumes it just after. On Linux the sync is cancelled if the pause fails.

Table: Pause length and result for each case in Part 1

| | Pause | Result |
|---|---|---|
| RHEL 9.8, marker files, data on LVM | **0.64 s** | The image holds the freeze marker only |
| The same, run by a **scheduled DR policy sync** | 0.63 s | The same |
| **MariaDB 10.5** under about 190 inserts a second | **1.13 s** of held writes | The recovered database held exactly the rows present at the lock, and `CHECK TABLE` passed |
| **Windows Server 2022**, around the VSS snapshot | **9.1 s** | The image holds the freeze marker only. **A failed pause does not stop the sync** -- see step 7 |

The pause covers the snapshot, not the copy. The copy then runs from the snapshot while the application works normally.

### Before you start

- **The data on LVM, with at least 15% of used space free in the volume group.** Without LVM, RackWare reads the live file system and there is no snapshot to pause for.
- A freeze command and a thaw command for your application. The examples in this part write marker files; replace their bodies with your database's own commands.

### Values

```sh
RMM=192.168.200.10
SRC=rackware-src   SRC_IP=192.168.200.20
IMG=rackware-src-IMG
FSID=vg_bulk/lv_bulk          # the LVM volume the application's data is on
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }
```

### Step 1: Put the two scripts on the source

```sh
ssh -i $KEY root@$SRC_IP 'cat > /root/q-pre.sh <<"EOF"
#!/bin/sh
# FREEZE: replace with your application's flush-and-pause command.
# Exit non-zero if the pause did not happen.
echo "PRE $(date -u +%T.%N)" >> /root/quiesce.log
echo "written-by-pre $(date -u +%T.%N)" > /srv/bulk/QUIESCE-PRE-MARKER
sync
EOF
cat > /root/q-post.sh <<"EOF"
#!/bin/sh
# THAW: replace with your application's resume command.
echo "POST $(date -u +%T.%N)" >> /root/quiesce.log
echo "written-by-post $(date -u +%T.%N)" > /srv/bulk/QUIESCE-POST-MARKER
sync
EOF
chmod 755 /root/q-pre.sh /root/q-post.sh'
```

### Step 2: Sync with the two plugins

```sh
r "rw image sync $SRC --image $IMG \
  --plugin 'STATE=SYNC_STATE_TAKING_SNAPSHOT,TRANSITION=PLUGIN_PRE,ENDPOINT=PLUGIN_ORIGIN,REMOTE=y,FSID=$FSID,SCRIPT=/root/q-pre.sh,VITAL=y,TIMEOUT=120' \
  --plugin 'STATE=SYNC_STATE_TAKING_SNAPSHOT,TRANSITION=PLUGIN_POST,ENDPOINT=PLUGIN_ORIGIN,REMOTE=y,FSID=$FSID,SCRIPT=/root/q-post.sh,TIMEOUT=120'"
```

The output shows, in this order:

```
Running plugin: /root/q-pre.sh
Plugin complete.
Syncing rackware-src: Taking snapshot of rackware-src
Syncing rackware-src: Snapshot of rackware-src taken
Running plugin: /root/q-post.sh
Plugin complete.
```

Table: The parts of the sync command that matter

| Part | Why |
|---|---|
| **`STATE=SYNC_STATE_TAKING_SNAPSHOT`** | **The full internal name.** `TAKING_SNAPSHOT` is refused with `STATE= value failed to get parsed`. The manual lists no state names. |
| **`VITAL=y`** on the freeze | Without it, a failed freeze is logged and **ignored**, and the sync copies an application that was never paused. |
| `REMOTE=y`, `ENDPOINT=PLUGIN_ORIGIN` | The script is on the source and runs there. |

The job log shows where the scripts ran (RMM clock on the left, the scripts' own UTC stamps on the right):

```
13:19:27 RunPlugin: ... state=SYNC_STATE_TAKING_SNAPSHOT type=pre script=/root/q-pre.sh
13:19:27 Plugin:/root/q-pre.sh exit status 0                          PRE  17:19:27.861
13:19:27 SyncState change: SYNC_STATE_CORE_SYNC => SYNC_STATE_TAKING_SNAPSHOT
13:19:28 RunPlugin: ... state=SYNC_STATE_TAKING_SNAPSHOT type=post script=/root/q-post.sh
13:19:28 Plugin:/root/q-post.sh exit status 0                         POST 17:19:28.497
13:19:28 SyncState change: SYNC_STATE_TAKING_SNAPSHOT => SYNC_STATE_ENGINES_SYNCING
```

### Step 3: Prove the snapshot fell between the two scripts

On the RMM, mount the newest image snapshot of the volume read-only. Use `zfs list` to find the image's dataset: it is the one mounted under `/srv/images/` whose size matches the image. The volume's file is named after its file-system UUID, which `rw -j host show $SRC` lists.

```sh
r 'DS=rwzpool/<image dataset>; S=$(zfs list -H -t snapshot -o name -s creation $DS | tail -1)
   mkdir -p /mnt/check
   mount -o ro,loop,norecovery,nouuid /srv/images/<image dataset>/.zfs/snapshot/${S#*@}/<volume uuid>.img /mnt/check
   ls /mnt/check/QUIESCE-*; umount /mnt/check; rmdir /mnt/check'
```

The listing shows `QUIESCE-PRE-MARKER` only. If `QUIESCE-POST-MARKER` is there too, the snapshot was not taken between the scripts and nothing was paused.

### Step 4: Prove a failed pause stops the sync

Make the freeze fail on purpose, once:

```sh
ssh -i $KEY root@$SRC_IP 'printf "#!/bin/sh\nexit 1\n" > /root/q-fail.sh; chmod 755 /root/q-fail.sh'
r "rw image sync $SRC --image $IMG \
  --plugin 'STATE=SYNC_STATE_TAKING_SNAPSHOT,TRANSITION=PLUGIN_PRE,ENDPOINT=PLUGIN_ORIGIN,REMOTE=y,FSID=$FSID,SCRIPT=/root/q-fail.sh,VITAL=y,TIMEOUT=120'"
```

The output shows `ERROR plugin failed. Cancelling sync.` and `SYNC_ERROR_CANCELLED`, within seconds. The sync was cancelled in 4 seconds. `rw image list-versions $IMG` shows no new version, and `lvs` on the source shows no snapshot left behind.

### Step 5: Make scheduled syncs use it

A DR policy's scheduled syncs pick the pause up **if it is stored on the source**. A sync profile cannot hold it: `rw syncprofile create` has no `--plugin` option, only `--event-script`, which cannot choose when it runs.

```sh
r "rw host config-stage1 $SRC \
  --plugin 'STATE=SYNC_STATE_TAKING_SNAPSHOT,TRANSITION=PLUGIN_PRE,ENDPOINT=PLUGIN_ORIGIN,REMOTE=y,FSID=$FSID,SCRIPT=/root/q-pre.sh,VITAL=y,TIMEOUT=120' \
  --plugin 'STATE=SYNC_STATE_TAKING_SNAPSHOT,TRANSITION=PLUGIN_POST,ENDPOINT=PLUGIN_ORIGIN,REMOTE=y,FSID=$FSID,SCRIPT=/root/q-post.sh,TIMEOUT=120'"
r "rw -j host show $SRC" | grep -E 'transition|script'      # both listed
```

An unattended scheduled sync of the policy ran both scripts around the snapshot, with a 0.63 s pause, and the image held the freeze marker only. To remove the pause, run `rw host config-stage1 $SRC --clear-plugin`.

## Pause a MariaDB database or a Windows application

Steps 6 and 7 continue Part 1.

### Step 6: Pause a MariaDB database

The pause was run against MariaDB 10.5 under about 190 inserts a second. Writes were held for **1.13 s**. The recovered database held exactly the rows present at the lock -- 4,475 -- and `CHECK TABLE` returned `OK`.

The freeze takes the global read lock **in a background session that stays open**, and the thaw ends that session. These are the scripts that were run. Replace `t44.w` with any table of yours, and put them on the source in place of `q-pre.sh` and `q-post.sh`.

The freeze script is `db-pre.sh`:

```bash
#!/bin/bash
# FREEZE: take MariaDB's global read lock in a background session and keep it open.
# The session sleeps at most 120 s (the plugin TIMEOUT), so a lost thaw cannot freeze the database for long.
rm -f /run/t44.lock.out /run/t44.lock.id
nohup mysql -N --unbuffered -e "FLUSH TABLES WITH READ LOCK; SELECT 'LOCKED', CONNECTION_ID(), MAX(id) FROM t44.w; SELECT SLEEP(120);" > /run/t44.lock.out 2>&1 &
pid=$!
for i in $(seq 1 40); do grep -q LOCKED /run/t44.lock.out 2>/dev/null && break; sleep 0.5; done
if ! grep -q LOCKED /run/t44.lock.out; then
  kill $pid 2>/dev/null
  mysql -N -e "SELECT id FROM information_schema.processlist WHERE info LIKE 'SELECT SLEEP(120)%'" | xargs -r -n1 -I{} mysql -e "KILL {}"
  echo "PRE lock not taken $(date -u +%T.%N)" >> /root/t44.log
  exit 1
fi
read -r _ cid maxid < <(grep LOCKED /run/t44.lock.out)
echo "$cid" > /run/t44.lock.id
echo "$maxid $(date -u +%T.%N)" > /srv/bulk/t44-freeze-maxid
sync
echo "PRE locked conn=$cid maxid=$maxid $(date -u +%T.%N)" >> /root/t44.log
```

The thaw script is `db-post.sh`:

```bash
#!/bin/bash
# THAW: end the locking session, which releases the lock. Falls back to finding it if the ID was lost.
cid=$(cat /run/t44.lock.id 2>/dev/null)
[ -n "$cid" ] || cid=$(mysql -N -e "SELECT id FROM information_schema.processlist WHERE info LIKE 'SELECT SLEEP(120)%' LIMIT 1")
[ -n "$cid" ] && mysql -e "KILL $cid"
echo "POST released conn=$cid $(date -u +%T.%N)" >> /root/t44.log
```

Avoid three mistakes in your own scripts:

1. **`mysql` buffers output written to a file.** Without `--unbuffered`, the freeze never sees its own `LOCKED` line and times out.
2. **A freeze that fails after taking the lock must release the lock itself.** When such a freeze fails, `VITAL=y` cancels the sync, and RackWare still runs the thaw, but the thaw does not know which session to end. The lock stays held until the session's own `SLEEP` ends, and the writer's inserts time out. The freeze that was run ends its own session on failure.
3. **Keep the session's `SLEEP` no longer than the plugin `TIMEOUT`**, so that a lost thaw cannot freeze the database for long.

**What you get back is consistent at a known point, not cleanly shut down.** When the recovered database starts, InnoDB replays its redo log (`Starting crash recovery ... ready for connections`). That is normal for this method: `FLUSH TABLES WITH READ LOCK` stops writes, but it does not make InnoDB's data files clean.

The data directory must be on the LVM volume that is snapshotted. With SELinux enforcing, label the directory rather than switching SELinux off:

```sh
semanage fcontext -a -t mysqld_db_t "/srv/bulk/mariadb(/.*)?"
restorecon -R /srv/bulk/mariadb
```

### Step 7: Pause an application on Windows

On Windows Server 2022 the hook runs around the VSS snapshot. The pause was about **9 seconds**, because VSS is slower than LVM. VSS-aware applications such as SQL Server pause themselves through VSS; use the hook for everything else.
<!-- ev: windows-pause -->

- **The scripts are `.cmd` files.** Use `SCRIPT=C:\path\pre.cmd` and `FSID=C:`. The pair that was run wrote markers:

    ```bat
    @echo off
    echo PRE %DATE% %TIME% %*>> C:\t45\log.txt
    echo written-by-pre %TIME%> C:\t45\PRE-MARKER.txt
    ```

    The thaw script is the same, writing `POST` and `POST-MARKER.txt`.

- **Give the scripts the executable bit through RackWare's SSH service.** Otherwise RackWare answers `Plugin not found or is not executable:/cygdrive/c/...`. With the `win` helper from [64, Part 5](121-rackware-fail-over-windows-across-clusters.md#part-5-fail-a-windows-machine-over-and-back):

    ```sh
    win <source> 'chmod 755 /cygdrive/c/path/*.cmd'
    ```

- **Sync without `--tng`.** Never recover Windows from a TNG image version on this build.

!!! danger "On Windows, `VITAL=y` does not protect you"
    A failed pause is logged as `Cancelling sync`. **RackWare then still takes the VSS snapshot and copies data into the image, and only then fails, leaving the image `INCOMPLETE`.** On Linux, the same failure stops the sync before the snapshot. **Test your pause script by hand before relying on it, and check `rw image show` after each sync.**

### Clean up Part 1

This removes the failing script from step 4, the marker files and, if you did step 5, the stored pause.

```sh
ssh -i $KEY root@$SRC_IP 'rm -f /root/q-fail.sh /srv/bulk/QUIESCE-* /root/quiesce.log'
r "rw host config-stage1 $SRC --clear-plugin"      # if you did step 5
```

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [122 -- Recover RackWare DR onto a primary UDN and back](122-rackware-recover-onto-a-primary-udn-and-back.md) -- recover onto a target on a primary UDN that needs no VPC virtual network interface of its own, and fail back.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what these results mean for a DR design.
