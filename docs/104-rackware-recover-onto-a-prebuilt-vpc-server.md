# Recover a ROVS VM onto a prebuilt VPC server with RackWare
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-26 rmm=7.7.4.19 target-vpc=rovs-dr-vpc note="run by this series' RackWare proof of concept: KubeVirt sources on rovs-test-cluster recovered onto VPC virtual servers in rovs-dr-vpc and failed back -- Linux onto a server built in advance; every IBM Cloud object removed afterwards" -->
<!-- style: v1 danger=2 reason="failback overwrites the source, and recovering Windows from a TNG image version can leave an unbootable machine" -->

Fail a Linux ROVS VM over to a VPC virtual server you built in advance (Warm or Hot), then fail it back to OpenShift without turning on root login.

By the end of this page you have a Linux machine recovered onto a VPC virtual server you built in advance, and its changes brought back to OpenShift.

This is Part 2 of a series. Before you start, read [What the runs used](66-end-to-end-rackware-rovs-to-vpc-server.md#what-the-runs-used) and [Prerequisites](66-end-to-end-rackware-rovs-to-vpc-server.md#prerequisites) on [66 -- Fail over a Linux ROVS VM to a VPC server with RackWare](66-end-to-end-rackware-rovs-to-vpc-server.md). They apply here too.

![Diagram: RackWare fails rackware-src over from the ROVS cluster to a prebuilt VPC server and back, with the RMM logging in as vpcuser and then root.](images/104/warm-vsi-failover.drawio.svg)

[Download the diagram](images/104/warm-vsi-failover.drawio.svg) to edit it in draw.io.

The diagram shows the ROVS cluster, with the RMM at `192.168.200.10` and the source `rackware-src` at `192.168.200.20`. It also shows the VPC in `eu-de-2`, with the subnet `rackware-dr2-subnet` and the prebuilt server `rackware-warm-vsi`, profile `bx2-2x8`, in the security group `rackware-dr2-sg`. The failover from `rackware-src` to the server took 16 min 15 s for 35 GB. The failback took 173 s. A dashed line shows that the RMM logs in to the server as `vpcuser`, and as `root` after the failover.

## Terms used in this tutorial

- **RMM**: the RackWare machine that the `rw` commands run on, through the `r` function in each Values block. It reaches the target over SSH.
- **Image**: the RackWare copy of the source that a failover recovers from.
- **Failover and failback**: failover recovers the source on the target. Failback brings the changes made on the target back to the source.
- **Warm or Hot**: you build the target server in advance.
- **`sdp` disk**: a kind of VPC disk. This tutorial compares it with a `general-purpose` disk.

## Part 2: A Server Built in Advance (Warm or Hot)

By the end of this part you have a Linux machine recovered onto a VPC virtual server you built beforehand, the changes made there brought back to OpenShift, and root login never switched on on the new server.

The source was a RHEL 9.8 machine with its data on LVM, 35 GB, 102,117 files. The failover took 16 min 15 s and the failback 173 s.
<!-- ev: vpc-runs-part-2 -->

Compared with [Part 1](66-end-to-end-rackware-rovs-to-vpc-server.md#part-1-pilot-light-a-linux-source), RackWare needs no cloud account and no IAM change. But the server costs money while it waits. RackWare cannot start a stopped VPC server, so a Warm server must run.

### Values

```sh
RMM=192.168.200.10
SRC=rackware-src   SRC_IP=192.168.200.20   IMG=rackware-src-IMG   GROUP=spike-fg
USUAL_TGT=rackware-warm
TGT=rackware-warm-vsi
REGION=eu-de  ZONE=eu-de-2  VPC=<your-dr-vpc>  SUBNET=rackware-dr2-subnet
SG=rackware-dr2-sg  RG=<your-dr-resource-group>  PROFILE=bx2-2x8
IMAGE=ibm-redhat-9-8-minimal-amd64-3       # check: ibmcloud is images --visibility public | grep redhat-9
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }
```

### Step 1: A VPC SSH key holding the RMM's public key

```sh
r "cat /root/.ssh/id_rsa.pub" > /tmp/rmm.pub
ibmcloud target -r $REGION -g $RG
ibmcloud is key-create rackware-rmm-key @/tmp/rmm.pub --resource-group-name $RG
```

If RackWare has already created a server in this region, it left a VPC key named `rackware-rmm-<id>` holding the same public key. You can use that one instead.

### Step 2: Build the server

- Use the same boot firmware as the source. Check with `[ -d /sys/firmware/efi ] && echo UEFI || echo BIOS` on both.
- Add a blank data volume at least as large as each of the source's data disks.
- Choose the boot disk for the recovery, not only the profile. With the same 35 GB machine, `bx2-2x8` with a `general-purpose` disk took 16 min 15 s and `bx2-8x32` with a `general-purpose` disk took 16 min 34 s. Only `bx2-8x32` with an `sdp` disk was fast, at 8 min 23 s ([Part 1, step 3](66-end-to-end-rackware-rovs-to-vpc-server.md#step-3-tell-rackware-to-create-a-vpc-server-at-failover)).
- Make the boot volume at least as large as the source's root disk. VPC's default is 100 GB.

```sh
ibmcloud is instance-create $TGT $VPC $ZONE $PROFILE $SUBNET --image $IMAGE \
  --keys rackware-rmm-key --sgs $SG --resource-group-name $RG \
  --volume-attach '[{"volume":{"name":"'$TGT'-data","capacity":40,"profile":{"name":"general-purpose"}},"delete_volume_on_instance_delete":true}]'
TGT_IP=$(ibmcloud is instance $TGT --output json | jq -r '.primary_network_attachment.primary_ip.address // .primary_network_interface.primary_ip.address')
```

No floating IP is attached unless you add one.

### Step 3: Log in as `vpcuser`, not root

On IBM's RHEL image, the instance's SSH key goes to `vpcuser`, and `PermitRootLogin` is `no`. Do not switch root login on. RackWare supports a non-root user with full sudo (RMM 7.7 Planning guide, section 7.2.1.1), and `vpcuser` already has `(ALL) NOPASSWD: ALL`.

```sh
r "ssh -o StrictHostKeyChecking=accept-new vpcuser@$TGT_IP 'sudo -n -l | tail -1; sudo -n hostname'"
```

The output shows `(ALL) NOPASSWD: ALL` and the hostname.

### Step 4: Tell RackWare about it, as `vpcuser`

```sh
r "rw host discover $TGT_IP -n $TGT --os linux --type target --source $SRC --user vpcuser
   rw host modify $SRC --target $TGT --sync-type stage12
   rw failover-group show $GROUP"
```

The output shows `Discovered ... successfully` and the group naming `$TGT`.

### Step 5: Refresh and fail over

```sh
r "rw image sync $SRC --image $IMG"
r "rw failover-group failover $GROUP"
r "rw failover-group show $GROUP"          # until 'Fld Ovr'
```

The failover took 16 min 15 s for 35 GB on a `bx2-2x8`, after a 22 s refresh. That is about three times slower than the same whole-machine write onto an OpenShift target (365 to 381 s). On a `bx2-8x32` with the same `general-purpose` disk it took 16 min 34 s. Only a `bx2-8x32` with an `sdp` disk was fast, at 8 min 23 s. A faster disk alone on the small profile gained about 10% (see [Part 1, step 3](66-end-to-end-rackware-rovs-to-vpc-server.md#a-bigger-vpc-profile-does-not-help-unless-the-disk-is-fast-too)).
<!-- ev: disk-vs-profile-part-2 -->

Check:

```sh
r "ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@$TGT_IP 'hostname; cat /etc/machine-id; vgs'"
```

The output shows the source's hostname and machine ID. On the run, all eight checksums matched, there were 102,117 files, and the server kept its own VPC address. Root works now, because the server runs the source's system and SSH settings. `vpcuser` no longer exists.
<!-- ev: vpc-runs-part-2 -->

### Step 6: Switch RackWare's record to root, then fail back

RackWare still has `vpcuser` on record, and that user no longer exists. Without this step the failback cannot log in.

```sh
r "rw host modify $TGT --user root"
r "rw failover-group fallback $GROUP"
r "rw failover-group show $GROUP"          # until 'Idle'
```

The failback took 173 s. The source kept its identity and both its addresses, and held the change made on the VPC server. No free-extents step was needed: RackWare left 7 GB free in the volume group. Check `vgs` first anyway. On OpenShift targets built in advance it leaves none ([64, Part 2 step 6](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md#step-6-make-the-recovered-machine-able-to-fail-back)).
<!-- ev: vpc-runs-part-2 -->

### Step 7: Remove it

```sh
r "rw host modify $SRC --target $USUAL_TGT --sync-type stage12
   rw host delete $TGT"
ibmcloud is instance-delete $TGT -f        # the data volume goes with it
```

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [108 -- Fail over a Windows ROVS VM to a VPC server with RackWare](108-rackware-fail-over-a-windows-vm-to-a-vpc-server.md) -- Part 3: a Windows source.
