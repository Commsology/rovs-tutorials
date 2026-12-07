# Recover a VM onto a RackWare target built in advance
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="All three parts run by this series' RackWare proof of concept with the source, the RMM and the target on the one cluster rovs-test-cluster. Part 2 (Pilot Light: failover, card move, record correction) run 20 September 2026. Part 1 (failover onto a machine built in advance, and failback) and Part 3 (retention, file restore, writing an older version onto a machine) run 21 September 2026. NOT run: failback from the machine RackWare created on one cluster (Part 2; it was run once on the DR cluster, 8 October 2026); the automation after the stage 2 hook (Part 2); retention by time window, what happens when the version count is exceeded, and file restore onto Windows (Part 3)." -->
<!-- style: v1 -->

Recover a Linux VM onto a RackWare target that you built in advance on the same ROVS cluster, with one command, then check that the recovery worked.

This page recovers a Linux machine with RackWare RMM on one ROVS cluster, onto a machine you build in advance (the Warm and Hot patterns). One command recovers the machine. [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) explains what these patterns cost and when to use them. This page is the procedure.

By the end of this page you have a source machine recovered onto a target you built yourself, with its identity and data from the source and its own address. The page [93 -- Fail back to the original source with RackWare](93-rackware-fail-back-to-the-original-source.md) writes the changes made on the target back to the source.

![Diagram: on one cluster, stage 1 copies rackware-src into the image rackware-src-IMG and stage 2 writes it onto the target rackware-warm, which has a VNI on VLAN 200; network option B uses custom routes and a primary UDN.](images/68/warm-target.drawio.svg)

[Download the diagram](images/68/warm-target.drawio.svg) to edit it in draw.io.

The diagram shows two ways to give the target an address. In network A, the localnet, which this page uses, the source `rackware-src`, at `192.168.200.20` in the namespace `rackware-spike`, and the target `rackware-warm`, at `192.168.200.30` in the namespace `rackware-spike-dr`, are on one ROVS cluster. Stage 1 refreshes the image `rackware-src-IMG` from the source, and stage 2 writes the change onto the target. The target's card is on the localnet `cudn-rackware-spike` and carries the MAC address of the VNI `vni-rackware-warm`. In the VPC `rovs-prod`, that VNI holds the reserved IP `192.168.200.30` on the subnet `rackware-spike-subnet`, with the security group `rackware-spike-sg`, and is attached to the cluster on VLAN 200. The RMM, at `192.168.200.10`, reaches the target over SSH on port 22, and the failover group is `spike-fg`. The failover took 2 minutes 9 seconds to 2 minutes 23 seconds on one cluster. In network B, the primary user-defined network, three custom VPC routes, one per zone, name a worker as the next hop. The cluster has a `ClusterUserDefinedNetwork` and a `RouteAdvertisements` object, and the target machine uses the `l2bridge` binding and takes its address from OVN's DHCP server.

## Terms used in this tutorial

- **Hot** and **Warm** target: a target built before the disaster and kept up to date. On ROVS it must also be running, because RackWare cannot start a stopped machine.
- **Pilot Light**: no target exists before the disaster, and RackWare creates it during the failover. See [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#hot-warm-and-pilot-light-on-rovs).
- **RMM** (RackWare Management Module): the RackWare machine on which the `rw` commands in this tutorial run.
- **Image**: the copy of the source that stage 1 refreshes.
- **Stage 1 and stage 2**: stage 1 refreshes the image from the source. Stage 2 writes the change into the target.
- **Failover group**: the RackWare object that starts the failover.
- **VNI** (virtual network interface): the VPC interface that holds the target's reserved address.
- **Primary user-defined network**: network option B in "Choose the network".

## The series

- [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md): this page. Build a target in advance, fail over to it and check the recovery.
- [93 -- Fail back to the original source with RackWare](93-rackware-fail-back-to-the-original-source.md): end the failover, fail back to the original source and remove the target.
- [94 -- Prepare a RackWare Pilot Light recovery on ROVS](94-rackware-pilot-light-set-up-and-prepare.md): Pilot Light, where RackWare creates the machine during the failover: preparation.
- [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md): the Pilot Light failover and the move onto a localnet.
- [96 -- Keep recovery points of a machine with RackWare](96-rackware-recovery-points-and-versions.md): several recovery points of one machine.
- [97 -- Restore files and older versions with RackWare](97-rackware-restore-files-and-older-versions.md): single files from an older version, and a whole machine put back to an older version.

## Before you start

An RMM built and licensed, and a Linux source it protects, with an image that stage 1 has written at least once. [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md) starts the build of the RMM. No licence slot is used if the source is already registered. Targets never count.

| Thing you need | Why |
|---|---|
| An RMM that can reach the DR network over SSH | RackWare talks to the target directly, on port 22 |
| A free address on the DR subnet | The target keeps it through the recovery |
| The RMM's public key | The target must trust it |
| A source already protected, with an image | Stage 1 must have run at least once |
| A failover group for the source | [94 -- Prepare a RackWare Pilot Light recovery on ROVS](94-rackware-pilot-light-set-up-and-prepare.md), "Step 6: Record the namespace as empty, and prepare the failover group", shows the commands if you do not have one |

Table: What you need before step 1

## What the run was on

Source, RMM and target were all on one ROVS cluster, with RackWare RMM `7.7.4.19`. There was no second cluster and no cross-region network. The source was a RHEL 9.8 machine with one 30 GiB disk, about 3 GB used. Every time on this page is a best case.
<!-- ev: one-cluster-runs -->

For the same patterns across two clusters, see [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md). Behaviour differs between RMM builds. Do not carry these results to another one.

## What you get, and what it costs

Pilot Light ([94 -- Prepare a RackWare Pilot Light recovery on ROVS](94-rackware-pilot-light-set-up-and-prepare.md) and [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md)) exists because RackWare puts a machine it creates on the pod network. When you build the machine, that problem does not arise. Neither does the four-phase card swap, the change to RackWare's code, or the failover hook.

| | Warm or Hot (this page) | Pilot Light |
|---|---|---|
| Who builds the target | You, in advance | RackWare, during the failover |
| Steps during a recovery | **One command** | A failover, then three more phases |
| Rescue image uploaded to the cluster | No | Yes, and it needs a patched RMM |
| RMM needs a pod-network card | **No** | Yes |
| Machine restarted at the cluster level | No | Yes |
| Measured failover time, one cluster | **2m 09s to 2m 23s** | 5m 36s, plus the later phases |
| Cost when idle | **A machine running in the DR site** | Storage only |

Table: Warm or Hot compared with Pilot Light, measured on one cluster
<!-- ev: warm-failover-time -->

**The cost is the machine, and it has to be running.** RackWare `7.7.4.19` does not start a stopped target on OpenShift, and the failover does not run. Step 7 has the symptom. [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#a-warm-target-cannot-be-powered-off) has what that does to the cost: on ROVS, Warm and Hot are the same build. The only difference is how often you run step 8.

## Choose the network

There are two ways to give the target an address that the outside world can reach. Both were run and both worked. Everything from step 4 onwards is the same.

| | **A. Localnet** (steps 1 to 3 below) | **B. Primary user-defined network** ([65 -- Recover RackWare DR onto a primary UDN and back](122-rackware-recover-onto-a-primary-udn-and-back.md#part-2-recover-onto-a-primary-udn-and-back)) |
|---|---|---|
| IBM Cloud work **per machine** | **One virtual network interface, created before the recovery** | **None** |
| IBM Cloud work **per network, once** | None | Three custom routes, one per zone |
| Cluster work per network, once | None | A `ClusterUserDefinedNetwork` and a `RouteAdvertisements` object |
| Measured failover, one cluster | 2m 09s to 2m 23s | **1m 52s** |
| Supported for virtual machines | **Yes** | An open question; 65 quotes the vendor page |
| Single point of entry | No | **Yes**: the one worker that the route names |

Table: Network choice A, localnet, compared with network choice B, primary user-defined network

This page uses A. A has no support question, no dependency on a shared resource, and no single worker to lose. B is cheaper and faster, but it needs a rule on a security group the provider manages, and its support for virtual machines is an open question: see [65 -- Recover RackWare DR onto a primary UDN and back](122-rackware-recover-onto-a-primary-udn-and-back.md#part-2-recover-onto-a-primary-udn-and-back), which quotes the vendor page.

If you use B, replace steps 1 to 3 below with steps 1 to 5 under "Part 2: Recover onto a Primary UDN, and Back" in [65 -- Recover RackWare DR onto a primary UDN and back](122-rackware-recover-onto-a-primary-udn-and-back.md#part-2-recover-onto-a-primary-udn-and-back), then continue here from step 4. Give the machine `binding: {name: l2bridge}`, not `masquerade`. The guest then holds the network's own address, and takes the address, gateway, resolver and MTU from OVN's DHCP server.

## Values

These are the names from the run. The source and the target are on the same cluster.

```sh
set -a && . ./.env && set +a          # wherever you keep IBMCLOUD_API_KEY
ibmcloud login --apikey "$IBMCLOUD_API_KEY" -q

RMM=192.168.200.10
SRC=rackware-src        SRC_IP=192.168.200.20   SRC_NS=rackware-spike
TGT=rackware-warm       TGT_IP=192.168.200.30   DR_NS=rackware-spike-dr
IMG=rackware-src-IMG
GROUP=spike-fg
POLICY=spike-dr         SCHEDULE=s1
CLUSTER_ID=$(ibmcloud oc cluster get --cluster <your-cluster> --output json | jq -r .id)
VLAN=200
VPC=rovs-prod           SUBNET=rackware-spike-subnet   SG=rackware-spike-sg
NET=cudn-rackware-spike                         # the localnet, named plainly
KEY=~/.ssh/rackware_key                         # the key you use to reach the RMM
r() { ssh -i $KEY root@$RMM "$@"; }             # run on the RMM
```

## Build the target

### Step 1: Reserve the target's address in VPC

The target sits on a localnet. A VPC virtual network interface holds its address. The machine's card must carry that interface's MAC.

```sh
VNI_JSON=$(ibmcloud is virtual-network-interface-create --name vni-$TGT \
    --subnet $SUBNET --vpc $VPC \
    --auto-delete false --enable-infrastructure-nat true \
    --rip-address $TGT_IP --rip-auto-delete false --rip-name rip-$TGT \
    --sgs $SG --resource-group-name Default --output JSON)

VNI_ID=$(echo "$VNI_JSON" | python3 -c "import sys,json;print(json.load(sys.stdin)['id'])")

ibmcloud ks vni attach baremetal --cluster-id $CLUSTER_ID --vni "$VNI_ID" --vlan $VLAN
```

These commands leave out `--allow-ip-spoofing`. The machine sends only from its own address, so the flag is not needed: a VM of that shape with its own VNI at the defaults (spoofing off) reached the VPC gateway, a second endpoint and the internet, and was reached back ([measured in 52](52-multi-network-vm-topologies.md#when-each-vni-flag-is-needed-measured)). Leaving it out also removes the need for the IAM **IP Spoofing Operator** role.
<!-- ev: spoofing-off -->

The MAC does not exist yet. `virtual-network-interface-create` returns no `mac_address`. It appears only after the attach. Read it back:

```sh
VNI_MAC=$(ibmcloud is virtual-network-interface "$VNI_ID" --output JSON \
  | python3 -c "import sys,json;print(json.load(sys.stdin)['mac_address'])")
echo "$VNI_MAC"
```

The output shows a MAC. You cannot choose it; VPC assigns it.

Use `--cluster-id`, not `--worker`. With `--worker` the interface is tied to one worker. The machine then has no network at all if it runs on any other worker.

Do not use the VPC's default security group. In the VPC used it had 28 rules and 22 other users.
<!-- ev: default-sg -->

### Step 2: Get the RMM's public key

```sh
r "cat /root/.ssh/id_rsa.pub"
```

The output shows one `ssh-rsa` line ending `root@rackware-rmm`. Step 3 needs it.

### Step 3: Build the target machine

Match the source's shape. The run used RHEL 9 from `DataSource rhel9`, 2 cores, 4 GiB and a 30 GiB root disk, the same as the source. These rules matter:

| Rule | Why |
|---|---|
| **Root disk not smaller than the source's** | A larger image into a smaller disk fails silently at `Pending` |
| **Same firmware type as the source** (BIOS or UEFI) | RackWare rewrites the bootloader in place |
| **One card, on the DR network, carrying the MAC from step 1** | No pod-network card is needed |
| **Address by DHCP** | VPC supplies the reserved address, the gateway, the default route and the resolvers. A static card gets no default route |
| **Do not pin the MAC inside the guest** | `match: macaddress` writes `HWADDR=`, which breaks the machine if the card ever moves. Match by name |
| **Use the right binding** | `bridge` for a localnet, `l2bridge` for a primary user-defined network. Never `masquerade` for a recovered machine: the guest would not see its own address |
| **Both public keys in `root`'s authorised keys** | Yours, and the RMM's from step 2 |

Table: Rules for the target machine and the reason for each

Name the network plainly, not with its namespace:

```yaml
networks:
- multus:
    networkName: cudn-<your network>     # NOT "<namespace>/cudn-<your network>"
  name: net-0
```

A name with the namespace in it is refused by Multus namespace isolation. The launcher pod stays at `Init:0/1`, and the machine never starts. The refusal reads:

```
namespace isolation enabled, annotation violates permission, pod is in
namespace rackware-spike-dr but refers to target namespace rackware-spike
```

The network configuration in cloud-init:

```yaml
networkData: |
  version: 2
  ethernets:
    id0:
      match:
        name: "e*"
      dhcp4: true
```

The run also wrote a marker file, `/srv/PREBUILT-TARGET-MARKER`, into the target. The recovery must remove it. That proves the disk was overwritten, not only booted.

The full manifest of `rackware-warm`, read from the cluster (RMM `7.7.4.19`, namespace `rackware-spike-dr`). Replace the two keys with yours. The network `cudn-rackware-spike` is the localnet this run used.

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: rackware-warm
  namespace: rackware-spike-dr
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: rackware-warm-root
    spec:
      sourceRef:
        kind: DataSource
        name: rhel9
        namespace: openshift-virtualization-os-images
      storage:
        resources:
          requests:
            storage: 30Gi
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  template:
    metadata:
      labels:
        kubevirt.io/domain: rackware-warm
    spec:
      architecture: amd64
      domain:
        cpu:
          cores: 2
        firmware:
          bootloader:
            bios: {}
        machine:
          type: pc-q35-rhel9.6.0
        memory:
          guest: 4Gi
        devices:
          disks:
          - name: rootdisk
            bootOrder: 1
            disk:
              bus: virtio
          - name: cloudinit
            disk:
              bus: virtio
          - name: rackware-warm-lvm
            serial: rackware-warm-lvm
            disk:
              bus: scsi
          interfaces:
          - name: net-0
            bridge: {}
            model: virtio
            macAddress: "02:00:05:D1:45:93"      # the MAC from step 1
      networks:
      - name: net-0
        multus:
          networkName: cudn-rackware-spike
      volumes:
      - name: rootdisk
        dataVolume:
          name: rackware-warm-root
      - name: rackware-warm-lvm
        dataVolume:
          name: rackware-warm-lvm
          hotpluggable: true
      - name: cloudinit
        cloudInitNoCloud:
          networkData: |
            version: 2
            ethernets:
              id0:
                match:
                  name: "e*"
                dhcp4: true
          userData: |
            #cloud-config
            hostname: rackware-warm
            ssh_pwauth: false
            disable_root: false
            users:
            - name: root
              ssh_authorized_keys:
              - <your public key>
              - <the RMM's public key from step 2>
            packages:
            - lvm2
            runcmd:
            - touch /srv/PREBUILT-TARGET-MARKER
            - sync
```

The second disk, `rackware-warm-lvm`, is a separate blank 40 GiB `DataVolume` (`source: blank`, `volumeMode: Block`, `ReadWriteMany`, the same storage class), created on its own. Keep it only if your source has a second disk. The `rackware-warm` manifest is the one the machine on this page ran on.

Check the machine before you go on:

```sh
oc get vmi $TGT -n $DR_NS
ssh -i $KEY root@$TGT_IP "hostname; ip -4 addr show; ip route; ls /srv"
```

The output shows `Running`, the reserved address, a default route, and the marker in `/srv`. In one run the hostname was `rackware-warm`, the address `192.168.200.30/24` and the gateway `192.168.200.1`.
<!-- ev: target-checks -->

## Connect RackWare to the target

### Step 4: Check the RMM can reach it

```sh
r "ssh -o StrictHostKeyChecking=no root@$TGT_IP hostname"
```

The output shows the target's own hostname. Nothing after this step works if this fails.

If the RMM warns about a changed host key, clear the old entry first. The run needed this, because the RMM held an old key for `192.168.200.30`:
<!-- ev: host-key -->

```sh
r "ssh-keygen -R $TGT_IP"
```

### Step 5: Tell RackWare about the target

Two commands. No cloud user, and no `--target-ap-type`. RackWare calls a target found by its address an *Existing System*.

```sh
r "rw host discover $TGT_IP -n $TGT --os linux --type target --source $SRC
   rw host modify $SRC --target $TGT --sync-type stage12"
```

Read it back. The `-j` goes before the command:

```sh
r "rw host show $SRC | head -6"                              # Target Host: rackware-warm
r "rw -j host show $SRC | grep -i -e ap_type -e sync_type"
```

The output shows `sync_type: HOST_SYNC_TYPE_STAGE12` and no `ap_type` line at all. If `ap_type` is there, RackWare will try to create its own machine.

`--target-ap-type pre` is not this pattern. RackWare's GUI Operations Guide v1.05, page 36, says `pre` still creates the target. Do not set `dyn` either.

The run confirmed the first: `pre` set `ap_type: AP_PP` and cleared `Target Host`. RackWare accepted `dyn` with `HOST_SYNC_TYPE_STAGE12` still in place, a combination RackWare's GUI Operations Guide (v1.05, page 32) says cannot exist: "If the Provisioning Type is Dynamic Provisioning, then the only sync type possible is Stage 1 Only."
<!-- ev: ap-type -->

The failover group and the DR policy update themselves. You do not need `rw failover-group modify-host`.

If you changed the source's target, run one image sync before you rely on a failover. On `7.7.4.19` a failover can read the target and the profile from the image's old copy of the source's settings, and fail silently. Step 8 does the sync.

### Step 6: Check the failover group is healthy

Two things. Both can silently block a failover.

```sh
r "rw failover-group show $GROUP"
```

It must say `Idle`. A group at `Fld Ovr` or `Prt Fld Ovr` will not start a new failover. Clear it:

```sh
r "rw failover-group complete-failover $GROUP"
```

Every sync profile the group names must exist. Read the `Failover Profile` and `Fallback Profile` lines, then:

```sh
r "rw syncprofile show <each profile name>"
```

If one answers `SYNC_PROFILE_ERROR_NOT_FOUND`, the group cannot fail over, and the failure looks exactly like success.

`default` is the exception. It is a reserved word that means "no profile", not an object. `rw syncprofile show default` answers with the following error, and the failover worked anyway:
<!-- ev: default-profile -->

```
RSP_SYNC_PROFILE_ERROR  SYNC_PROFILE_ERROR_NOT_FOUND
Details: No sync profile named default was found.
```

Check every other name. Repair one that is really missing:

```sh
r "rw failover-group modify-host $GROUP --origin $SRC \
    --failover-profile default --fallback-profile default"
```

`modify-host` takes `--origin`, not `--host`. The group must be `Idle` first.

### Step 7: Make sure the target is running

```sh
oc get vm $TGT -n $DR_NS
```

The output shows `Running`, not `Stopped`. If it is stopped:

```sh
virtctl start $TGT -n $DR_NS
```

A stopped target gives you this, and nothing else happens:

```
FailoverGroup <group> failover not completed. No syncs were started: it is
possible none of the (specified) hosts needed to sync, or the hosts were running
syncs when the failover was issued.
```

The group is then left at `Pndng FlOvr`, and needs `complete-failover` before you can try again.

With the machine started, the same command then succeeded in 2m 23s.
<!-- ev: stopped-target -->

A cluster account on the target does not help, because RackWare has no power control for OpenShift ([58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#a-warm-target-cannot-be-powered-off)).

Never use `oc delete vmi` to restart a machine. Use `virtctl restart`.

## Fail over and check the recovery

### Step 8: Keep the target up to date

This step is the whole Hot pattern. With `sync_type stage12`, one command runs both stages. It refreshes the image from the source and writes the change into the target:

```sh
r "rw drpolicy sync $POLICY --stage1 --schedule $SCHEDULE"
```

The schedule name is required. The option is `--stage1` even though both stages run. In one run it took from 10:35:04 to 10:37:12, about 2 minutes.
<!-- ev: stage-times -->

For stage 1 alone, without touching the target:

```sh
r "rw image sync $SRC --image $IMG"
```

In one run this took 12 seconds, with 2.93 GB scanned and 35 MB sent.
<!-- ev: stage-times -->

`rw host capture` cannot refresh an image. It answers `SYNC_ERROR_IMAGE_EXISTS`.

### Step 9: Fail over

```sh
date -u +%T
r "rw failover-group failover $GROUP"
```

Watch it:

```sh
watch -n 10 "ssh -i $KEY root@$RMM 'rw failover-group show $GROUP'"
```

The status shows `Failing Ovr`, then `FlOvr Rlsng`, then `Fld Ovr`, in about two and a half minutes for a small change. In one run the failover took 2m 09s to 2m 23s for a change, and 94 s of sync for the first full write.
<!-- ev: warm-failover-time -->

There is nothing to watch in the cluster. No machine is created, no disk is claimed, and no image is uploaded. `oc get dv,pvc --watch` showed nothing for the whole failover. For detail, read the RMM's newest job log:
<!-- ev: no-cluster-objects -->

```sh
r "tail -f \$(ls -t /var/log/rackware/by-jobid/*.log | head -1)"
```

If it returns in about one second saying `failed over`, nothing happened. The target already holds the newest image version. That is correct behaviour, but it looks the same as a real failover. Run step 8 first if you want to be sure something is copied.

### Step 10: Check the recovery

```sh
ssh -i $KEY root@$TGT_IP "hostname; cat /etc/machine-id; uptime; ls /srv; md5sum /srv/testdata/*.bin"
```

| Check | What you want |
|---|---|
| Hostname | The **source's** hostname. In one run: `rackware-src` |
| `/etc/machine-id` | The **source's** machine ID. In one run it matched |
| Address | Unchanged: still the one you reserved |
| Uptime | A minute or two. It was rebooted during the sync |
| Marker from step 3 | **Gone** |
| Your data | Present, and the same as the source. In one run, `block-01.bin` had md5 `125e73674c9e9c3ca0ccd84a0556557e` on both |
| Cluster objects | The same machine and the same claim; no new DataVolume |

Table: What to check on the recovered target
<!-- ev: target-recovered -->

There is nothing else to do. No card swap, no VPC work, and no `rw host modify --new-host`.

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [93 -- Fail back to the original source with RackWare](93-rackware-fail-back-to-the-original-source.md) -- end the failover and write the changes made on the target back to the source.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what these patterns mean for a DR design, and what they cost.
- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- the same Warm and Hot pattern, across two clusters.
- [65 -- Pause an application for RackWare DR snapshots](65-rackware-dr-quiesce-and-primary-udn.md) -- application-consistent recovery points, and network option B.
- [66 -- Fail over a Linux ROVS VM to a VPC server with RackWare](66-end-to-end-rackware-rovs-to-vpc-server.md) -- Pilot Light where it works without workarounds.
- [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md) -- the RMM these procedures run on.
- [69 -- Prepare a Windows source for RackWare RMM on ROVS](69-rackware-dr-windows-sources-and-testing-a-dr-copy.md) -- Windows sources, and bubble tests.
