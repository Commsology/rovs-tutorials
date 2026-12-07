# Fail over and back a Windows VM with RackWare on ROVS
<!-- evidence: executed cluster=rovs-dr date=2026-09-27 source-cluster=rovs-test-cluster rmm=7.7.4.19 note="run by this series' RackWare proof of concept on these two clusters, 25 September 2026,; the DR namespace, both targets and the secondary CUDN were read back from rovs-dr on 2026-09-25" -->
<!-- style: v1 -->

Fail a Windows VM over to the DR cluster and back with RackWare RMM, check the data at each end, protect the source again, then remove the DR environment.

By the end of this page you have a Windows source failed over to the DR target with current data, changes made there brought home, and the source protected again.

This is Part 5 of a series. It needs the Windows target that Part 4 builds, and the Windows source `win-src` registered with RackWare. The series list and the diagram of both clusters are on [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md). Every time on this page comes from a same-region link, so the times are a best case. The warning on [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) says why.

![Diagram: a Windows source fails over to win-dr2 on the DR cluster in 487 s and fails back in 644 s, through four phases.](images/121/windows-failover-failback.drawio.svg)

[Download the diagram](images/121/windows-failover-failback.drawio.svg) to edit it in draw.io.

The diagram shows the source cluster, with `win-src` at `192.168.200.40` and the image `win-src-IMG3` on the RMM, and the DR cluster, with `win-dr2` at `192.168.210.21`. The failover took 487 s and the failback 644 s. It also shows the four failback phases and the state of the source in each. In phase 1, stage 1 runs from the DR machine for about 5 minutes, and the source is still running Windows. In phase 2, it reboots into WinPE in about 20 s, and the source is down. In phase 3, RackWare writes the disk in about 3.5 minutes. Port 22 answers, but that is WinPE, not Windows. In phase 4, it reboots back in about 1.5 minutes, and the source is down. Failback overwrites the source: anything written on it after the last image refresh is lost.

## Terms used in this tutorial

- **RMM**: RackWare's management machine. Here it stays on the source cluster, holds the images, and reaches the DR targets over SSH.
- **Image**: RackWare's copy of a source, held on the RMM. A failover recovers the image, not the live machine.
- **Failover group**: the RackWare object that drives a failover and names a source's target. Failover is driven by a failover group, not by the DR policy.
- **Pilot Light**: the pattern in which RackWare creates the recovered machine itself during the failover.
- **TNG**: a RackWare sync option (`--tng`). A TNG image of Windows can leave the recovered machine unbootable; Part 5 recovers Windows without it.
- **neoramfs** and **WinPE**: the boot environments RackWare uses while it writes a Linux disk (`neoramfs`) or a Windows disk (WinPE).

## Part 5: Fail a Windows Machine Over, and Back

You end with a Windows source failed over to a target on the DR cluster with current data, changes made there brought home, and the source protected again.

The failover took 487 s. The failback took 644 s, with the source out of service for about 5m 14s. On one cluster: 431 s and 562 s.
<!-- ev: part-5-timings -->

Before you start, finish [Part 4](120-rackware-build-a-windows-target-on-the-dr-cluster.md#part-4-a-windows-target-on-the-dr-cluster): the target built, running, and discovered by RackWare.

!!! danger "Two warnings before anything else"
    **Never recover Windows from an image version made with TNG** on this build. A TNG image of Windows can hold registry hives that cannot be brought up to date, and the recovered machine then fails to boot. Every sync in this part runs **without** `--tng`.

    **Failback overwrites the source.** Anything written on it after the last image refresh is lost.

### Values

```sh
RMM=192.168.200.10
SRC=win-src     SRC_IP=192.168.200.40
TGT=win-dr2     TGT_IP=192.168.210.21
USUAL_TGT=win-tgt
IMG=win-src-IMG3
GROUP=win-fg
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }
win() { r "ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null SYSTEM@$1 \"$2\""; }
```

`win` runs a command on a Windows machine through RackWare's SSH service. Its shell is bash-like: use `ls /cygdrive/c/...`, not `dir`.

Every Windows Server 2022 recovery needs one filter line, or the copy of `C:` fails on a file in `C:\ProgramData\Microsoft\Windows\AppRepository`, which every installation has, and the failed attempt leaves the target unbootable. On the RMM, `/opt/rackware/win-apprepository.filter` holds one rule:

```
- C:\ProgramData\Microsoft\Windows\AppRepository\
```

The group was created on one cluster, with the filter set on the source host so that a failover picks it up:

```sh
r "rw host config-stage2 $SRC --filter-file /opt/rackware/win-apprepository.filter
   rw failover-group add $GROUP
   rw failover-group add-host $GROUP --origin $SRC --image <image>"
```

### Step 1: Snapshot the source's disk

A way back if the failback goes wrong. See [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md).

```sh
oc --context <source cluster context> apply -f - <<EOF
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshot
metadata: {name: $SRC-root-before, namespace: rackware-spike}
spec:
  volumeSnapshotClassName: ocs-storagecluster-rbdplugin-snapclass
  source: {persistentVolumeClaimName: $SRC-root}
EOF
```

Wait until `readyToUse` is `true`.

### Step 2: Mark the source, then refresh the image

```sh
win $SRC_IP 'reg add "HKLM\SYSTEM\test26" /v v /t REG_DWORD /d 9000 /f; mkdir -p /cygdrive/c/t36; echo from-source > /cygdrive/c/t36/from-source.txt'
r "time rw image sync $SRC --image $IMG"          # no --tng
```

The refresh took 161 s.

### Step 3: Point the source at the DR target and check the group

```sh
r "rw host modify $SRC --target $TGT"
r "rw failover-group show $GROUP"
```

The output shows `Idle`, target `$TGT`. Check every sync profile the group names with `rw syncprofile show <name>`; `default` is a reserved word and reports not-found while working. A genuinely missing profile makes a failover fail while reporting success.

### Step 4: Fail over

```sh
r "rw failover-group failover $GROUP"
r "rw failover-group show $GROUP"          # repeat until 'Fld Ovr'
```

The failover took 487 s. Then check:

```sh
win $TGT_IP 'hostname; reg query "HKLM\SYSTEM\test26"; ls /cygdrive/c/t36; ipconfig | grep IPv4'
```

The output shows the source's Windows name, `0x2328` (9000), `from-source.txt`, and `$TGT_IP`, the DR address, taken from VPC by DHCP.

### Step 5: Work at the DR site

For the test, change something only there:

```sh
win $TGT_IP 'reg add "HKLM\SYSTEM\test26" /v v /t REG_DWORD /d 9500 /f; echo from-dr2 > /cygdrive/c/t36/from-dr2.txt'
```

### Step 6: Fail back

```sh
r "rw failover-group fallback $GROUP"
r "rw failover-group show $GROUP"          # repeat until 'Idle'
```

The failback took 644 s. The phases, in order:

| Phase | Source |
|---|---|
| Stage 1 from the DR machine, about 5 minutes | **Still running Windows** |
| Reboot into WinPE, about 20 s | Down |
| RackWare writes the disk, about 3.5 minutes | **Port 22 answers -- this is WinPE, not Windows** |
| Reboot back, about 1.5 minutes | Down |

Table: Failback phases and the state of the source

Do not treat port 22 answering as "the server is back". Check the hostname and a service.

### Step 7: Check the source

```sh
win $SRC_IP 'hostname; reg query "HKLM\SYSTEM\test26"; ls /cygdrive/c/t36; ipconfig | grep IPv4'
```

The output shows `0x251c` (9500), both files, and the source's own addresses.

`Host key verification failed` here is expected: the source's SSH host key changed during the failback. The `win` helper already bypasses the check. For your own shell: `ssh-keygen -R $SRC_IP` on the RMM.

### Step 8: Protect the source again

```sh
r "rw host modify $SRC --target $USUAL_TGT"
r "time rw image sync $SRC --image $IMG"      # no --tng
```

The refresh took 157 s, with no errors. Delete the step 1 snapshot once you are satisfied.

### If something goes wrong

| You see | Do |
|---|---|
| Failover returns in a second with `Fld Ovr` | The target already holds the newest version. Refresh (step 2) first if you wanted current data |
| The recovered Windows does not boot | Check the version was made without TNG. Recover from one that was |
| The source does not boot after failback | Restore its disk from the step 1 snapshot |

Table: Part 5 symptoms and what to do

---

## Removing It All

In reverse order, on the DR cluster and in its resource group:

1. Both machines and their disks, and the imported `win2k22-golden` volume.
2. `rw host delete dr2-tgt` and `rw host delete win-dr2` on the RMM.
3. Each interface -- `ibmcloud ks vni detach`, then `ibmcloud is virtual-network-interface-delete` -- and its reserved address.
4. The secondary CUDN, then the namespace.
5. The security group, the subnet, the address prefix.

Put each source back on its usual target, as [Part 2 step 10](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md#step-10-put-the-source-back-on-its-usual-target) and Part 5 step 8 do.

---

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what these results mean for a DR design, and what it costs.
- [65 -- Pause an application for RackWare DR snapshots](65-rackware-dr-quiesce-and-primary-udn.md) -- application-consistent syncs, and a target with no VPC interface, on one cluster.
- [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md) -- the volume-replication alternative, built and failed over end to end.
- [18 -- Reach ROVS VMs over Transit Gateway and Direct Link](18-transit-gateway-and-direct-link.md) -- the connection between the two VPCs.
