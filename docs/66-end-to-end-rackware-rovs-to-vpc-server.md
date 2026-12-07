# Fail over a Linux ROVS VM to a VPC server with RackWare
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-26 rmm=7.7.4.19 target-vpc=rovs-dr-vpc note="run by this series' RackWare proof of concept: KubeVirt sources on rovs-test-cluster recovered onto VPC virtual servers in rovs-dr-vpc and failed back -- Linux onto a server RackWare created; every IBM Cloud object removed afterwards" -->
<!-- style: v1 danger=2 reason="failback overwrites the source, and recovering Windows from a TNG image version can leave an unbootable machine" -->

Fail a Linux ROVS VM over to a VPC virtual server that RackWare creates at failover (Pilot Light), then fail it back to OpenShift with RackWare RMM.

By the end of this page you have a Linux ROVS VM recovered onto a VPC virtual server that RackWare created, and its changes brought back to OpenShift.

![Diagram: the RMM creates the VPC server rackware-src2-vsi at failover over a transit gateway, and the changes made there come back to rackware-src2 on the ROVS cluster at fail back.](images/66/vpc-pilot-light.drawio.svg)

[Download the diagram](images/66/vpc-pilot-light.drawio.svg) to edit it in draw.io.

The diagram shows the source `rackware-src2`, RHEL 9.8 on OpenShift Virtualization, on the ROVS cluster. The RMM, at `192.168.200.10`, holds the image `rackware-src2-IMG` and the cloud user `rackware-vpc`, which uses the service ID `rackware-rmm-vpc`. The RMM reaches the VPC subnet `rackware-dr2-subnet`, in zone `eu-de-2`, over a transit gateway. At failover, RackWare creates the server `rackware-src2-vsi` there, with the profile `bx2-2x8`, no public IP and the security group `rackware-dr2-sg`. It builds the server from the Rocky Linux 9 minimal image and then overwrites it with the source's RHEL. The failover took 10 minutes 11 seconds including creating the server. The fail back brings the changes made on the server back to `rackware-src2` and took 158 seconds. The page does not say which path the fail back data takes, so the diagram draws it as a dashed arrow.

## The series

- [66 -- Fail over a Linux ROVS VM to a VPC server with RackWare](66-end-to-end-rackware-rovs-to-vpc-server.md) -- Part 1: Pilot Light, where RackWare creates the Linux server at failover.
- [104 -- Recover a ROVS VM onto a prebuilt VPC server with RackWare](104-rackware-recover-onto-a-prebuilt-vpc-server.md) -- Part 2: a Linux server you built in advance (Warm or Hot).
- [108 -- Fail over a Windows ROVS VM to a VPC server with RackWare](108-rackware-fail-over-a-windows-vm-to-a-vpc-server.md) -- Part 3: a Windows source, and what to know before you rely on any of it.

This walkthrough has three parts:

| Part | Pattern | Result in one run (same-region link) |
|---|---|---|
| [1](#part-1-pilot-light-a-linux-source) | Linux; **RackWare creates the server** during the failover (Pilot Light) | Failover 10 min 11 s including creating it, failback 158 s |
| [2](104-rackware-recover-onto-a-prebuilt-vpc-server.md#part-2-a-server-built-in-advance-warm-or-hot) | Linux; **a server you built in advance** (Warm or Hot) | Failover 16 min 15 s for 35 GB, failback 173 s |
| [3](108-rackware-fail-over-a-windows-vm-to-a-vpc-server.md#part-3-a-windows-source) | Windows Server 2022; RackWare creates the server | Failover 23 min 44 s including creating it, failback 627 s |

Table: The three parts and the timings measured in them

It is the direction IBM's catalog describes for RackWare DR, "into IBM Cloud VPC", with a ROVS machine as the source. [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) explains how it compares with a ROVS DR site.

The runs used RMM `7.7.4.19`. For a RHEL source with its root on LVM, recovered onto a VPC server, see [Know Before You Rely on It](108-rackware-fail-over-a-windows-vm-to-a-vpc-server.md#know-before-you-rely-on-it) on page 108.
<!-- ev: vpc-runs -->

## Terms used in this tutorial

- **RMM**: the RackWare machine that the `rw` commands run on, through the `r` function in each Values block. It reaches the target over SSH.
- **Image**: the RackWare copy of the source that a failover recovers from.
- **Failover and failback**: failover recovers the source on the target. Failback brings the changes made on the target back to the source.
- **Pilot Light**: RackWare creates the target server during the failover.
- **Warm or Hot**: you build the target server in advance.
- **`sdp` disk**: a kind of VPC disk. This tutorial compares it with a `general-purpose` disk.

## What the runs used

The runs used RackWare RMM `7.7.4.19`. The sources were RHEL 9.8 and Windows Server 2022 (EFI, Secure Boot) on OpenShift Virtualization. The Linux sources had their data on LVM. The targets were VPC virtual servers in another VPC on the same transit gateway: profile `bx2-2x8`, no public IP. Both VPCs are in Frankfurt, so the timings are over a same-region link.
<!-- ev: vpc-runs -->

Pilot Light works onto a VPC virtual server, and does not work onto a ROVS cluster from outside it. On RMM `7.7.4.19`, the OpenShift machine RackWare created was put on the cluster's pod network whatever network it was given, where an RMM outside the cluster cannot reach it. A VPC virtual server gets an ordinary VPC address on the subnet you name. See [58](58-rackware-disaster-recovery.md#pilot-light-needs-an-rmm-inside-the-dr-cluster).

No RackWare licence slot is used if the source is already registered. Targets never count.

## Prerequisites

- An RMM that reaches the target subnet over SSH. In these runs the subnet was in another VPC on the same transit gateway. [64, Part 1](64-end-to-end-rackware-dr-across-clusters.md#part-1-a-dr-network-and-a-linux-target) steps 1 and 2 build it.
- A security group on that subnet that admits the RMM's subnet.
- The source already protected, with an image.
- A resource group for the DR objects.

## Part 1: Pilot Light, a Linux Source

### Values

```sh
RMM=192.168.200.10
SRC=rackware-src2      IMG=rackware-src2-IMG
GROUP=xc-vpc
REGION=eu-de  ZONE=eu-de-2
VPC=<your-dr-vpc>  SUBNET=rackware-dr2-subnet  SG=rackware-dr2-sg  RG=<your-dr-resource-group>
PROFILE=bx2-2x8
TGT_NAME=rackware-src2-vsi                 # LOWER CASE -- see step 3
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }
```

### Step 1: A service ID for RackWare, with narrow access

RackWare's GUI Operations Guide, section 19.4.1, asks for every role on VPC Infrastructure Services, including Administrator, on all resources. The service ID in this step had much less than that, and it was enough. It had the platform roles Viewer, Operator and Editor on VPC Infrastructure Services, in one resource group only, and Viewer on that resource group. With that access RackWare created the server, its two volumes and its network attachment, and used the public Rocky Linux image.
<!-- ev: vpc-runs -->

```sh
ibmcloud target -r $REGION -g $RG
RGID=$(ibmcloud resource group $RG --output json | jq -r '.[0].id')
SID=$(ibmcloud iam service-id-create rackware-rmm-vpc -d "RackWare RMM autoprovisioning" --output json | jq -r .id)
ibmcloud iam service-policy-create $SID --roles Viewer,Operator,Editor --service-name is --resource-group-id $RGID
ibmcloud iam service-policy-create $SID --roles Viewer --resource-type resource-group --resource $RGID
```

[59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md) covers service IDs and scoping.

### Step 2: Give RackWare the key, without it appearing on screen

```sh
ibmcloud iam service-api-key-create rackware-rmm-vpc-key $SID --output json | jq -r .apikey |
  ssh -i $KEY root@$RMM 'K=$(cat); rw clouduser add rackware-vpc -p ibmgen2 --apikey "$K" --region '$REGION' | tail -1'
r "rw clouduser show rackware-vpc | grep -E 'Provider|Status'"
```

The output shows `IBM Cloud Infrastructure` and `Ready`.

### Step 3: Tell RackWare to create a VPC server at failover

```sh
r "rw host modify $SRC --target-ap-type dyn --target-clouduser rackware-vpc
   rw host modify $SRC --target-friendlyname $TGT_NAME
   rw host config-ap $SRC --datacenter $REGION --zone $ZONE --vpc-name $VPC --ibm-subnet $SUBNET \
      --security-group $SG --resource-group $RG --vsi-profile-name $PROFILE \
      --image-name ibm-rocky-linux-9-7-minimal-amd64-6 --target-no-public-ip"
```

Table: Settings in the `rw host config-ap` step and what each does

| Setting | Why |
|---|---|
| `--target-friendlyname`, lower case | Without it the failover fails in 3 s and creates nothing. RackWare's default name is the source name plus `-TGT`, and IBM Cloud names must be lower case. The error: `Target friendlyname "rackware-src2-TGT" specified by user does not meet the name requirement on IBM Cloud.` |
| `--image-name`, Rocky Linux 9 minimal | For RHEL, and anything else without its own VPC image, RackWare builds the server from Rocky Linux 9 and then overwrites it. Find the current name with `ibmcloud is images --visibility public \| grep rocky-linux-9.*minimal` |
| `--target-no-public-ip` | Otherwise the server gets a floating IP |
| `--zone` | Otherwise RackWare picks the region's first zone, which may not hold your subnet |
| `--vsi-profile-name` | The profile alone does not speed up recovery. A `bx2-2x8` and a `bx2-8x32`, both with a `general-purpose` boot disk, wrote at about 50 MB/s. The fast result needed the larger profile and an `sdp` disk (see the next section). Resize afterwards if cost matters |

#### A bigger VPC profile does not help unless the disk is fast too

Recovery was fast only with the larger `bx2-8x32` profile and an `sdp` disk together. Neither change alone did much. The same 35 GB machine was recovered onto VPC servers built in advance:
<!-- ev: disk-vs-profile -->

Table: Write rate and failover time for the same 35 GB machine on four VPC targets and one OpenShift target

| Target | Data written at | Whole failover |
|---|---|---|
| VPC `bx2-2x8`, `general-purpose` disk | 45.5 MB/s | **16m 15s** |
| VPC `bx2-2x8`, `sdp` disk at 5,000 IOPS, bandwidth at its maximum | 55.7 MB/s | 14m 39s |
| VPC `bx2-8x32`, `general-purpose` disk (RHEL 9.8 source) | 49.3 MB/s | 16m 34s |
| **VPC `bx2-8x32`**, `sdp` disk | **134.8 MB/s** | **8m 23s** |
| OpenShift target, 2 cores, second cluster ([64](64-end-to-end-rackware-dr-across-clusters.md)) | 157.8 MB/s | 6m 05s |

Removing both disk limits on the small profile raised the write rate by about 22% and cut the failover by about 10%. The larger profile with the same `general-purpose` disk gained nothing: 49.3 MB/s against 49.5 MB/s. Only the larger profile with an `sdp` disk reached 134.8 MB/s.
<!-- ev: disk-vs-profile -->

Target CPU was not the limit. The target was sampled every 10 seconds during the copy. The `bx2-2x8` had a mean CPU use of 19.9% on 2 CPUs and a maximum of 58.1%. The `bx2-8x32` had a mean of 6.0% on 8 CPUs and a maximum of 45.7%. Both wrote to the boot disk at a flat 49 to 50 MB/s while network receive ran at the same median and burst to 155 MB/s and 218 MB/s. That is consistent with a boot-disk write limit.
<!-- ev: disk-vs-profile -->

For Pilot Light, an `sdp` boot disk with a larger `--vsi-profile-name` gave the fastest recovery. Resize after recovery if cost matters. Otherwise RackWare picks a profile from the source's size.

Check the settings were stored:

```sh
r "rw -j host show $SRC" | grep -E 'ap_type|vpc_name|subnet_name|friendlyname'
```

### Step 4: A failover group, and a fresh image

```sh
r "rw host modify $SRC --image $IMG
   rw failover-group add $GROUP
   rw failover-group add-host $GROUP --origin $SRC --image $IMG
   rw failover-group show $GROUP"
r "rw image sync $SRC --image $IMG"
```

Check that the group shows `$IMG`. `add-host --image` is ignored in favour of the image the host is tied to. `rw host modify --image` is the command that sets it.

Sync the image after any settings change. A failover reads its settings from the copy saved with the image, not from the host.

### Step 5: Fail over

```sh
r "rw failover-group failover $GROUP"
r "rw failover-group show $GROUP"                 # repeat until 'Fld Ovr'
ibmcloud is instances --resource-group-name $RG   # the server appears within about a minute
```

The failover took 10 min 11 s. The server existed about 75 seconds after the start. Then check that it is the source:
<!-- ev: vpc-runs -->

```sh
TGT_IP=$(ibmcloud is instance $TGT_NAME --output json | jq -r '.primary_network_attachment.primary_ip.address // .primary_network_interface.primary_ip.address')
r "ssh -o StrictHostKeyChecking=no root@$TGT_IP 'hostname; cat /etc/machine-id; cat /etc/redhat-release; lsblk'"
```

The output shows the source's hostname and machine ID, and RHEL, not Rocky. On the run, the server showed `rackware-src2`, RHEL 9.8, the same machine ID, 1,001 files in `/srv/bulk`, matching checksums, and LVM mounted.
<!-- ev: vpc-runs -->

### Step 6: Fail back

No free-extents step is needed here, unlike the OpenShift targets built in advance in [64](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md#step-6-make-the-recovered-machine-able-to-fail-back). The server RackWare built kept the source's free space in its volume group: 6 GB in `vg_bulk`.

```sh
r "rw failover-group fallback $GROUP"
r "rw failover-group show $GROUP"                 # repeat until 'Idle'
```

The failback took 158 s. The source rebooted with the same identity and both its addresses, and held the change made on the VPC server. Check it has your changes.
<!-- ev: vpc-runs -->

!!! danger "Failback overwrites the source"
    Anything written on the source after the last image sync is lost.

### Step 7: Remove everything

```sh
r "rw failover-group remove-host $GROUP --origin $SRC; rw failover-group delete $GROUP
   rw host modify $SRC --target <its usual target>
   rw host delete $TGT_NAME
   rw clouduser delete rackware-vpc -p ibmgen2"
ibmcloud is instance-delete $TGT_NAME -f          # its volumes are deleted with it
ibmcloud iam service-id-delete $SID -f            # removes its policies and key
```

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [104 -- Recover a ROVS VM onto a prebuilt VPC server with RackWare](104-rackware-recover-onto-a-prebuilt-vpc-server.md) -- Part 2: the same recovery onto a server you built in advance.
