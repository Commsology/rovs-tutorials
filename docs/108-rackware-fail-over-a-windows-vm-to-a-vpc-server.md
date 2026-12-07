# Fail over a Windows ROVS VM to a VPC server with RackWare
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-26 rmm=7.7.4.19 target-vpc=rovs-dr-vpc note="run by this series' RackWare proof of concept: KubeVirt sources on rovs-test-cluster recovered onto VPC virtual servers in rovs-dr-vpc and failed back -- Windows onto a server RackWare created; every IBM Cloud object removed afterwards" -->
<!-- ev: page-review-2026-11-03 -->
<!-- style: v1 danger=2 reason="failback overwrites the source, and recovering Windows from a TNG image version can leave an unbootable machine" -->

Fail a Windows ROVS VM over to a VPC virtual server that RackWare creates, then fail it back to OpenShift, and see what to know before you rely on it.

By the end of this page you have a Windows ROVS VM recovered onto a VPC virtual server that RackWare created, its changes brought back to OpenShift, and a list of what to check before you rely on this.

This is Part 3 of a series. Before you start, read [What the runs used](66-end-to-end-rackware-rovs-to-vpc-server.md#what-the-runs-used) and [Prerequisites](66-end-to-end-rackware-rovs-to-vpc-server.md#prerequisites) on [66 -- Fail over a Linux ROVS VM to a VPC server with RackWare](66-end-to-end-rackware-rovs-to-vpc-server.md). They apply here too.

![Diagram: RackWare fails win-src over to a VPC server that it creates, win-src-vsi, and back.](images/108/pilot-light-vsi.drawio.svg)

[Download the diagram](images/108/pilot-light-vsi.drawio.svg) to edit it in draw.io.

The diagram shows the ROVS cluster, with the RMM at `192.168.200.10`, the failover group `win-fg` and the source `win-src` at `192.168.200.40`. It also shows the VPC and the server `win-src-vsi`, which RackWare creates at the failover from the image `ibm-windows-server-2022-full-standard-amd64-41`. The failover took 23 min 44 s, including creating the server. The failback took 627 s. A dashed line shows the RMM directing the server.

## Terms used in this tutorial

- **RMM**: the RackWare machine that the `rw` commands run on, through the `r` function in each Values block. It reaches the target over SSH.
- **Image**: the RackWare copy of the source that a failover recovers from.
- **Failover and failback**: failover recovers the source on the target. Failback brings the changes made on the target back to the source.
- **Pilot Light**: RackWare creates the target server during the failover.
- **TNG**: an option of `rw image sync` (`--tng`). Part 3 syncs without it.

## Part 3: A Windows Source

By the end of this part you have a Windows Server machine recovered onto a VPC virtual server that RackWare creates at failover, the changes made there brought back to OpenShift, and every IBM Cloud object removed.

The source was Windows Server 2022, EFI with Secure Boot. The failover took 23 min 44 s, including creating the server; the failback took 627 s. The server was running about a minute after the start. Most of the time went on RackWare writing Windows and on Windows' first boot. RackWare's own phases were not broken down.
<!-- ev: vpc-runs-part-3 -->

This is [Part 1](66-end-to-end-rackware-rovs-to-vpc-server.md#part-1-pilot-light-a-linux-source) with three Windows differences. Do Part 1's steps [1](66-end-to-end-rackware-rovs-to-vpc-server.md#step-1-a-service-id-for-rackware-with-narrow-access) and [2](66-end-to-end-rackware-rovs-to-vpc-server.md#step-2-give-rackware-the-key-without-it-appearing-on-screen) first (the service ID and RackWare's cloud account), then come back here.

!!! danger "Three Windows differences"
    1. **Never recover from an image version made with TNG** on this build. Refresh the image **without** `--tng` just before the failover, and check that `rw image list-versions <image>` shows `NO` in the TNG column for the newest version.
    2. **The build image is IBM's Windows image**, not Rocky Linux. Find it with `ibmcloud is images --visibility public | grep windows-server-2022-full-standard`.
    3. **Licensing: RackWare overwrites IBM's licensed Windows with the source's own Windows.** The recovered server ran the source's *Windows Server 2022 Standard Evaluation*, not the licensed Windows of IBM's image, and IBM still bills the server as a Windows image. **Decide which licence the recovered Windows runs under before you rely on this for DR.**

### Values

```sh
RMM=192.168.200.10
SRC=win-src   SRC_IP=192.168.200.40   IMG=win-src-IMG3   GROUP=win-fg   USUAL_TGT=win-tgt
TGT_NAME=win-src-vsi                    # lower case
REGION=eu-de  ZONE=eu-de-2  VPC=<your-dr-vpc>  SUBNET=rackware-dr2-subnet
SG=rackware-dr2-sg  RG=<your-dr-resource-group>  PROFILE=bx2-2x8
WIN_IMAGE=ibm-windows-server-2022-full-standard-amd64-41
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }
win() { r "ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null SYSTEM@$1 \"$2\""; }
```

`win` runs a command on a Windows machine through RackWare's SSH service, as in [64, Part 5](121-rackware-fail-over-windows-across-clusters.md#part-5-fail-a-windows-machine-over-and-back). The group used there already carries the Windows filter line. Chapter 64, Part 5, explains that line.

### Step 1: Tell RackWare to create a Windows VPC server at failover

```sh
r "rw host modify $SRC --target-ap-type dyn --target-clouduser rackware-vpc
   rw host modify $SRC --target-friendlyname $TGT_NAME
   rw host config-ap $SRC --datacenter $REGION --zone $ZONE --vpc-name $VPC --ibm-subnet $SUBNET \
      --security-group $SG --resource-group $RG --vsi-profile-name $PROFILE \
      --image-name $WIN_IMAGE --target-no-public-ip"
```

### Step 2: Mark the source, then refresh without TNG

```sh
win $SRC_IP 'reg add "HKLM\SYSTEM\test26" /v v /t REG_DWORD /d 9900 /f; mkdir -p /cygdrive/c/t41; echo from-source > /cygdrive/c/t41/from-source.txt'
r "rw image sync $SRC --image $IMG"                # NO --tng
r "rw image list-versions $IMG | tail -2"          # newest version: TNG column NO
```

The refresh took 209 s. In one run, the refresh in step 5 took 149 s.
<!-- ev: vpc-runs-part-3 -->

### Step 3: Fail over

```sh
r "rw failover-group failover $GROUP"
r "rw failover-group show $GROUP"                  # until 'Fld Ovr'
```

The failover took 23 min 44 s. Then:
<!-- ev: vpc-runs-part-3 -->

```sh
TGT_IP=$(ibmcloud is instance $TGT_NAME --output json | jq -r '.primary_network_attachment.primary_ip.address // .primary_network_interface.primary_ip.address')
win $TGT_IP 'hostname; reg query "HKLM\SYSTEM\test26"; ls /cygdrive/c/t41; ipconfig | grep IPv4'
```

The output shows the source's Windows name, `0x26ac` (9900), the file, and `$TGT_IP`, taken from VPC by DHCP.

### Step 4: Fail back

```sh
win $TGT_IP 'reg add "HKLM\SYSTEM\test26" /v v /t REG_DWORD /d 9950 /f; echo from-vsi > /cygdrive/c/t41/from-vsi.txt'
r "rw failover-group fallback $GROUP"
r "rw failover-group show $GROUP"                  # until 'Idle'
win $SRC_IP 'hostname; reg query "HKLM\SYSTEM\test26"; ls /cygdrive/c/t41'
```

The failback took 627 s. The output shows `0x26de` (9950) and both files. Failback overwrites anything written on the source after the last refresh.
<!-- ev: vpc-runs-part-3 -->

### Step 5: Protect the source again, and remove the rest

```sh
r "rw host modify $SRC --target $USUAL_TGT
   rw host delete $TGT_NAME
   rw image sync $SRC --image $IMG"                # NO --tng; tested 149 s
ibmcloud is instance-delete $TGT_NAME -f
ibmcloud is keys --resource-group-name $RG         # RackWare's 'rackware-rmm-<id>' key is left behind
ibmcloud is key-delete <that key> -f               # once no server uses it
```

RackWare leaves its VPC SSH key behind. The first server it creates in a region adds a VPC key named `rackware-rmm-<id>`, holding the RMM's public key. That key is not removed when the servers are deleted. Then do [Part 1's step 7](66-end-to-end-rackware-rovs-to-vpc-server.md#step-7-remove-everything) for the cloud account and the service ID.

---

## Know Before You Rely on It

- **RackWare cannot start a stopped VPC server.** The cloud account it uses to create servers is not used to start or stop them. `rw host poweroff` ran `/sbin/poweroff` over SSH and stopped the server, but still reported `Power Off host failed ... Remote command failed.` `rw host poweron` failed with `Host 'rackware-src2-vsi' is powered off and there is no power controller to power cycle it.` A Warm VPC target must be kept running, or started by something else before a failover, exactly as on OpenShift.
- **Recovery onto a VPC server is slower than onto OpenShift unless the boot disk is fast.** The same 35 GB whole-machine write took 16 min 15 s on a `bx2-2x8` and 16 min 34 s on a `bx2-8x32`, both with a `general-purpose` disk. A `bx2-8x32` with an `sdp` disk took 8 min 23 s. Onto OpenShift targets it took 365 to 381 s. Choose the boot disk for the recovery.
- **The server's size and build image cost money while it waits** in [Part 2](104-rackware-recover-onto-a-prebuilt-vpc-server.md#part-2-a-server-built-in-advance-warm-or-hot), and in Part 3 the Windows licence is a decision, not a default.

<!-- ev: vpc-runs-part-3 -->

---

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- choosing between a VPC and a ROVS DR site.
- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- the same protection onto a second ROVS cluster.
