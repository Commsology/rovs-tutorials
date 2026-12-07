# Fail over Linux VMs and Direct Assign with RackWare on ROVS
<!-- evidence: executed cluster=rovs-dr date=2026-09-27 source-cluster=rovs-test-cluster rmm=7.7.4.19 note="run by this series' RackWare proof of concept on these two clusters, 25 September 2026, and Direct Assign onto a primary-UDN target on 27 September; the DR namespace, both targets and the secondary CUDN were read back from rovs-dr on 2026-09-25" -->
<!-- style: v1 -->

Fail a Linux VM over to a second ROVS cluster and back with RackWare RMM, then bring a target up to date straight from the source with Direct Assign.

By the end of this page you have a Linux source recovered on the DR cluster and failed back, and a DR target brought up to date from the source with no image kept on the RMM.

These are Parts 2 and 3 of a series. Before you start, finish [Part 1](64-end-to-end-rackware-dr-across-clusters.md#part-1-a-dr-network-and-a-linux-target) on [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md): it builds the DR network and the Linux target `dr2-tgt` used here. The series list and the diagram of both clusters are on that page. Every time on this page was measured over a same-region link, which is a best case. The warning on [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) says why.

![Diagram: a failover from the RMM's image to dr2-tgt and a fail back to rackware-src, and Direct Assign either relayed by the RMM or direct from the source to the target.](images/119/rackware-data-paths.drawio.svg)

[Download the diagram](images/119/rackware-data-paths.drawio.svg) to edit it in draw.io.

The diagram shows the source cluster, with `rackware-src` at `192.168.200.20` and the RMM at `192.168.200.10`, and the DR cluster, with `dr2-tgt` at `192.168.210.20`, in the DR subnet `192.168.210.0/24`. In Part 2, the image `rackware-src-IMG` is held on the RMM. The image refresh copies the source into the image. The failover writes the image onto `dr2-tgt` and took 6 minutes 5 seconds. The fail back brings the changes made at the DR site back to `rackware-src` and took 2 minutes 53 seconds. The page does not say which path the fail back data takes, so the diagram draws it as a dashed arrow. In Part 3, Direct Assign keeps no image. With `--passthrough`, the data goes from the source to the RMM to the target, and a 1 GB change took 159 seconds. In plain mode, the data goes from the source to the target directly, and the same change took 136 seconds. The target opens SSH to the source, so the source's security group must admit SSH from `192.168.210.0/24`, and the source, which has `eth1` via `192.168.200.1`, needs the route `ip route add 192.168.210.0/24 via 192.168.200.1 dev eth1`.

## Terms used in this tutorial

- **RMM**: RackWare's management machine. Here it stays on the source cluster, holds the images, and reaches the DR targets over SSH.
- **Image**: RackWare's copy of a source, held on the RMM. A failover recovers the image, not the live machine.
- **Failover group**: the RackWare object that drives a failover and names a source's target. Failover is driven by a failover group, not by the DR policy.
- **Direct Assign**: bringing a target up to date straight from the source, with no image kept on the RMM.
- **Passthrough** (`--passthrough`): a Direct Assign mode in which the RMM relays the data between the source and the target.
- **UDN** (user-defined network): a network type the cluster defines. One Direct Assign run here used a primary-UDN target.
- **neoramfs** and **WinPE**: the boot environments RackWare uses while it writes a Linux disk (`neoramfs`) or a Windows disk (WinPE).

## Part 2: Fail a Linux Machine Over, and Back

You end with a Linux source recovered on the DR cluster with its identity and data, changes made there brought home, and the source put back as it was.

The failover onto an empty target (about 35 GB, including a 33 GB LVM volume) took 6m 05s, and the failback took 2m 53s. Status was polled every 15 seconds, so each time is ±15 s. On one cluster the same failover took 6m 06s, so the second cluster cost nothing in speed over a same-region link.
<!-- ev: part-2-timings -->

### Values

```sh
RMM=192.168.200.10
SRC=rackware-src            SRC_IP=192.168.200.20
TGT=dr2-tgt                 TGT_IP=192.168.210.20
IMG=rackware-src-IMG
GROUP=spike-fg
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }        # run on the RMM
```

Create the failover group on one cluster with:

```sh
r "rw failover-group add $GROUP
   rw failover-group add-host $GROUP --origin $SRC --image $IMG"
```

Failover is driven by a failover group, not by the DR policy. `rw drpolicy failover` answers `Failover not supported for Flex policies.`

### Step 1: Record the source

```sh
ssh -i $KEY root@$SRC_IP "hostname; cat /etc/machine-id; md5sum /srv/testdata/*.bin;
                           find /srv/bulk -type f | wc -l" | tee source-before.txt
```

Then write something new, so you can prove fresh data crossed:

```sh
ssh -i $KEY root@$SRC_IP "dd if=/dev/urandom of=/srv/testdata/xcluster-marker.bin bs=1M count=64;
                           sync; md5sum /srv/testdata/xcluster-marker.bin"
```

### Step 2: Check the failover group before you rely on it

```sh
r "rw failover-group show $GROUP"
```

It must say `Idle`, and name `$TGT` as the target. A group left in `Fld Ovr` or `Prt Fallen Back` will not start. Clear it with `rw failover-group complete-failover $GROUP`.

### Step 3: Refresh the image

```sh
r "rw image sync $SRC --image $IMG"
```

The refresh took 29 s for 64 MB of change. A failover recovers the image, not the live machine, so anything written after this is not carried.

### Step 4: Fail over

```sh
date -u +%T
r "rw failover-group failover $GROUP"
r "rw failover-group show $GROUP"        # repeat until 'Fld Ovr'
```

The failover took 6m 05s onto an empty target, writing the whole machine. The status goes `Failing Ovr` then `Fld Ovr`. Nothing new appears in the DR namespace: RackWare writes into the machine you built.

### Step 5: Check the recovery

```sh
r "ssh root@$TGT_IP 'hostname; cat /etc/machine-id; ip -4 -br addr; md5sum /srv/testdata/*.bin;
                     find /srv/bulk -type f | wc -l'"
```

The output shows the source's hostname and machine ID, every checksum matching step 1, the same file count, and `$TGT_IP`, not the source's address. The target keeps its own DR address, because it takes it from VPC by DHCP.

In one run, the hostname was `rackware-src`, the machine ID was the same, all six checksums matched, and `/srv/bulk` held 102,117 files on both.

### Step 6: Make the recovered machine able to fail back

Do this every time, before failing back, on any recovered Linux machine with LVM. RackWare builds the target's volume group with zero free space, and then refuses to fail back from it, without showing an error. This was seen on the DR cluster used here.

Check:

```sh
r "ssh root@$TGT_IP 'vgs; parted -s /dev/sda unit GB print free'"
```

If `VFree` is `0` and there is free space after the last partition, add it to the volume group. Read the `Start` of the free space from the `parted` output first; `35.4GB` in the next command is from the machine in one run.

```sh
r "ssh root@$TGT_IP 'parted -s -a optimal /dev/sda mkpart primary 35.4GB 100% &&
                     pvcreate -ff -y /dev/sda2 && vgextend vg_bulk /dev/sda2 && vgs'"
```

Expect `VFree` of at least 15% of the used space. In one run, `vg_bulk` was 40.00g with `VFree` 7.00g.

If you skip this, the failback in step 8 stops after about 16 seconds with the group at `Prt Fallen Back` and the host at `Pndng FlBk`, which looks like progress:

```
FailoverGroup Name: spike-fg      Status: Prt Fallen Back
rackware-src  rackware-src-IMG  dr2-tgt  Pndng FlBk  0
```

The only record is in the job log: `Sync ended with error SYNC_ERROR_INSUFFICIENT_ORIGIN_FREE_EXTENTS`. Do step 6 and run step 8 again; no reset is needed.

### Step 7: Change something at the DR site

```sh
r "ssh root@$TGT_IP 'dd if=/dev/urandom of=/srv/testdata/xfailback-marker.bin bs=1M count=48;
                     sync; md5sum /srv/testdata/xfailback-marker.bin'"
```

Write the checksum down.

### Step 8: Fail back

```sh
date -u +%T
r "rw failover-group fallback $GROUP"
r "rw failover-group show $GROUP"        # repeat until 'Idle'
```

The failback took 2m 53s. The status goes `Falling Back` then `Idle`.

!!! danger "Failback overwrites the source"
    Anything written on the source after the last image sync is lost.

### Step 9: Check the source

```sh
ssh -i $KEY root@$SRC_IP "hostname; cat /etc/machine-id; ip -4 -br addr;
                           md5sum /srv/testdata/xfailback-marker.bin; uptime"
```

The output shows the same hostname and machine ID, its own address back, the step 7 checksum, and an uptime of a minute or so.

### Step 10: Put the source back on its usual target

```sh
r "rw host modify $SRC --target rackware-warm --sync-type stage12
   rw image sync $SRC --image $IMG
   rw failover-group show $GROUP"
```

`rackware-warm` is the source's usual target on its own cluster. The refresh took 25 s.

### If something goes wrong

| You see | It means | Do |
|---|---|---|
| Failover returns in one second, `Fld Ovr` | The target already holds the newest image version | Nothing. Run step 3 first if you wanted a copy |
| `Prt Fallen Back`, `Pndng FlBk` | Zero free extents on the target | Step 6, then step 8 again |
| RMM cannot reach the target | Network | [Part 1, step 6](64-end-to-end-rackware-dr-across-clusters.md#step-6-check-the-rmm-can-reach-it) |

Table: Part 2 symptoms and what to do

---

## Part 3: Direct Assign Between the Clusters

You end with a target on the DR cluster brought up to date straight from the source, with no image kept on the RMM. This is the pattern for a target kept continuously current.

A 1 GB change took 159 s with `--passthrough` and 136 s without. On one cluster the same runs took 229 s and 147 s.
<!-- ev: part-3-timings -->

Before you start, finish [Part 1](64-end-to-end-rackware-dr-across-clusters.md#part-1-a-dr-network-and-a-linux-target).

Direct Assign keeps no recovery point. There is no image, so if the source is already corrupted, the target gets the corruption.

### Choose the mode first

| | `--passthrough` | Plain |
|---|---|---|
| Data path | Source → RMM → target | Source → target, direct |
| Network change on the source side | **None** | Source must accept SSH from the DR subnet |
| Time in one run, 1 GB | 159 s | 136 s |

Table: Direct Assign modes compared

Use `--passthrough` unless the extra 23 seconds matter. The plain mode needs the source side opened to the DR subnet, and if that is missing the sync fails and leaves the target unable to boot its own system.

### Values

```sh
RMM=192.168.200.10
SRC=rackware-src   SRC_IP=192.168.200.20
TGT=dr2-tgt        TGT_IP=192.168.210.20
DR_CIDR=192.168.210.0/24
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }
```

### Step 1: Make sure no sync node is enabled for automatic selection

With one enabled, `--passthrough` picks it by itself, fails in about 35 s and strands the target.

```sh
r "rw node show"
```

Every node other than `RMM` must show `Enabled 0`. If not: `rw node modify <node> --enabled no`.

### Step 2a: Passthrough

```sh
r "time rw host sync $SRC --target $TGT --passthrough"
```

The output shows `Passthrough forwarding up`, then each filesystem synced, then `dr2-tgt booted successfully` and `Host sync done`. In one run, 1 GB moved at 34.8 MB/s, relayed by the RMM.

### Step 2b: Plain mode -- only if you opened the network

The target opens SSH to the source. Two things must be true.

First, the source's security group admits SSH from the DR subnet:

```sh
ibmcloud is security-group-rule-add <source security group> inbound tcp \
    --port-min 22 --port-max 22 --remote $DR_CIDR --vpc <source vpc>
```

Second, a source with more than one network card routes the DR subnet out of the right one. Check which card the source would use:

```sh
ssh -i $KEY root@$SRC_IP "ip route get $TGT_IP"
```

If it names the pod-network card, the replies go the wrong way and the connection never completes, even with the firewall rule in place. On the source in one run:

```
192.168.210.20 via 10.0.2.1 dev eth0 src 10.0.2.2        <- before
192.168.210.20 via 192.168.200.1 dev eth1 src 192.168.200.20   <- after
```

Add a route:

```sh
ssh -i $KEY root@$SRC_IP "ip route add $DR_CIDR via 192.168.200.1 dev eth1"
```

That route does not survive a reboot. For a real server, add it to the card's configuration.

Prove the path before syncing. The target must be running its own system for this:

```sh
r "ssh root@$TGT_IP 'bash -c \"exec 3<>/dev/tcp/$SRC_IP/22 && head -c 20 <&3\"'"
```

The output shows `SSH-2.0-OpenSSH_...`. Then:

```sh
r "time rw host sync $SRC --target $TGT"
```

In one run, 1 GB moved at 33.7 MB/s.

### Step 3: Check the target

```sh
r "ssh root@$TGT_IP 'hostname; grep -o neoramfs /proc/cmdline; uptime'"
```

The output shows the source's hostname, no `neoramfs`, and an uptime under a minute.

### If the sync fails

Check where the target is before anything else:

```sh
r "ssh root@$TGT_IP 'hostname; cat /proc/cmdline'"
```

If the hostname is `rackware` and the command line starts `BOOT_IMAGE=/neoramfs/`, the target is stranded in RackWare's boot environment. `rw host show` still says `DISCOVERED`. It stays out of service until a sync succeeds. Fix the cause, then run step 2a, which needs no network change.

| Message | Cause |
|---|---|
| `SSH connection to root@<source> from <target> failed` | Plain mode, network not opened -- step 2b. In one run it failed after 338 s and stranded the target |
| `SSH connection to source through passthrough tunnel ... failed` | A sync node is enabled -- step 1 |
| No output for many minutes | A direct sync can hang for ever. `--cancel` is ignored; only `rwadm force-restart rackware` clears it |

Table: Direct Assign failure messages and their causes

Afterwards, remove the firewall rule and the route if you added them for step 2b.

After any direct sync, check the source's target. `rw host sync --target` changes the source's configured target to the one you synced to, and the failover group follows it, as `rw image sync --target` does. Set it back with `rw host modify <source> --target <usual target>`.

## Onto a target on a primary user-defined network

A Direct Assign onto a primary-UDN target on the DR cluster, with the source still on its localnet, gave these results:
<!-- ev: direct-assign-primary-udn -->

| Mode | Change | Time | Result |
|---|---|---|---|
| `--passthrough` | The whole machine, onto a fresh target, about 36 GB | 966 s | Booted as the source; the new 1 GiB file's checksum matched; the data volume moved at 39.6 MB/s through the RMM |
| Plain | 1 GiB | 160 s | The checksum matched; a file deleted on the source was deleted on the target |

Table: Direct Assign onto a primary-UDN target

Build the UDN target as in [65 -- Recover RackWare DR onto a primary UDN and back](122-rackware-recover-onto-a-primary-udn-and-back.md#across-two-clusters), including planning the cluster-wide change with whoever owns any cross-cluster link on the DR cluster. This run was made with the owner of the DR link watching, and the Regional DR replication on that cluster stayed healthy throughout.

Then the steps of Part 3 apply unchanged, with the UDN's range in place of the DR subnet for plain mode. The source's security group must admit SSH from the UDN's range, and the source must route that range out of its localnet card. With both in place, the target reached the source's SSH first time. The UDN target's own address reaches the source directly, with no address translation on the way.

Direct Assign with the source also on a primary user-defined network was not run. Only the target was on one. A source on a UDN needs a cluster-wide network change that was not made.
<!-- ev: udn-source-not-run -->

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [120 -- Build a Windows target on a DR cluster with RackWare](120-rackware-build-a-windows-target-on-the-dr-cluster.md) -- Part 4 builds a Windows target on the DR cluster.
