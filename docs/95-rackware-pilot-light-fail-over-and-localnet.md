# Fail over a RackWare Pilot Light machine onto a localnet
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="All three parts run by this series' RackWare proof of concept with the source, the RMM and the target on the one cluster rovs-test-cluster. Part 2 (Pilot Light: failover, card move, record correction) run 20 September 2026. Part 1 (failover onto a machine built in advance, and failback) and Part 3 (retention, file restore, writing an older version onto a machine) run 21 September 2026. NOT run: failback from the machine RackWare created on one cluster (Part 2; it was run once on the DR cluster, 8 October 2026); the automation after the stage 2 hook (Part 2); retention by time window, what happens when the version count is exceeded, and file restore onto Windows (Part 3)." -->
<!-- style: v1 -->

Fail over a Linux machine that RackWare creates (Pilot Light), give it a VPC address on a localnet, and correct RackWare's record, on one ROVS cluster.

By the end of this page you have a Linux machine, created by RackWare during the failover, moved onto a localnet with a VPC address and reachable over the VPN. It has the source's data and identity, and RackWare's record points at it.

This procedure works only with the RMM inside the cluster that holds the recovered machine. [94 -- Prepare a RackWare Pilot Light recovery on ROVS](94-rackware-pilot-light-set-up-and-prepare.md) explains why. [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#pilot-light-needs-an-rmm-inside-the-dr-cluster) has the run with the RMM outside the cluster, and what it means for placing RMMs and licences.

![Diagram: the four phases of a Pilot Light failover onto a localnet: RackWare creates the machine, IBM Cloud reserves 192.168.200.30, OpenShift moves the machine onto the localnet, RackWare corrects its record.](images/95/pilot-light-phases.drawio.svg)

[Download the diagram](images/95/pilot-light-phases.drawio.svg) to edit it in draw.io.

The diagram shows the four numbered phases and the tool that does each one, with the machine `rackware-src-tgt` moving from the pod network onto the localnet. In phase 1, in RackWare, the failover creates the machine in the namespace `rackware-spike-dr` and writes the disk, and the group reaches `Fld Ovr`. The machine is on the pod network at `172.17.x.x`. In phase 2, in IBM Cloud, the virtual network interface `vni-rackware-src-tgt` is created with the address `192.168.200.30` on `rackware-spike-subnet` and the security group `rackware-spike-sg`, attached to the cluster on VLAN 200, and its MAC address is read. The machine is still on the pod network. In phase 3, in OpenShift, the machine's card is replaced with `net-0`, a bridge on the localnet network `cudn-rackware-spike` with the interface's MAC address, and the machine is restarted with `virtctl`. It answers on `192.168.200.30`, on `eth0`. In phase 4, in RackWare, `rw host modify` sets the host address to `192.168.200.30`, so the record changes from `172.17.x.x` to the address on the localnet.

## Terms used in this tutorial

- **RMM** (RackWare Management Module): the RackWare server that protects the source and runs the failover.
- **Pilot Light**: no target exists before the disaster, and RackWare creates it during the failover.
- **Pod network**: the cluster's own network. Nothing outside the cluster can reach it.
- **Localnet**: the kind of OpenShift network that gives a virtual machine a real VPC address. See [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md).
- **VNI** (virtual network interface): the VPC interface for each machine. It holds that machine's reserved address and MAC.
- **Stage 1 and stage 2**: stage 1 copies the source into the image. Stage 2 writes the image onto the target.
- **`Fld Ovr`**: the status of a failover group after a failover has finished. The group stays at `Fld Ovr` until you end the failover.

## The series

- [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md): the start of the series, with a target built in advance.
- [93 -- Fail back to the original source with RackWare](93-rackware-fail-back-to-the-original-source.md): failback from a target built in advance.
- [94 -- Prepare a RackWare Pilot Light recovery on ROVS](94-rackware-pilot-light-set-up-and-prepare.md): the preparation for this page.
- [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md): this page.
- [96 -- Keep recovery points of a machine with RackWare](96-rackware-recovery-points-and-versions.md): recovery points and versions.
- [97 -- Restore files and older versions with RackWare](97-rackware-restore-files-and-older-versions.md): files and older versions.

## Before you begin

[94 -- Prepare a RackWare Pilot Light recovery on ROVS](94-rackware-pilot-light-set-up-and-prepare.md) leaves you with the following.

- **An RMM inside the DR cluster, with a pod-network card**, and routes for the cluster's own pod and service ranges on that card. Step 2 of page 94 checks them.
- A Linux source discovered in RackWare, a cloud user for the cluster, a DR policy with a schedule, and a failover group. The preparation section of page 94 has the commands that were run.
- The one-line change to RackWare's code on the RMM. Step 3 of page 94 checks it.
- A failover group at `Idle` with an empty target, and a record that the DR namespace was empty (Step 6 of page 94).

Two more things must be in place:

- A localnet network in the DR namespace (`cudn-rackware-spike`) on VLAN 200, and its VPC subnet and security group.
- The guest uses DHCP on its card, and cloud-init has not pinned the MAC.

## Values

```sh
RMM=192.168.200.10
SRC=rackware-src           SRC_IP=192.168.200.20
GROUP=spike-fg
NS=rackware-spike-dr                        # where RackWare creates the machine
TGT_VM=rackware-src-tgt                     # the machine's name in OpenShift
TGT_HOST=rackware-src-TGT                   # the same machine's name in RackWare
TGT_IP=192.168.200.30                       # a free address on the localnet subnet
NAD=cudn-rackware-spike                     # the localnet
CLUSTER_ID=$(ibmcloud oc cluster get --cluster <your-cluster> --output json | jq -r .id)
VPC=rovs-prod  SUBNET=rackware-spike-subnet  SG=rackware-spike-sg  RG=Default  VLAN=200
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }         # run on the RMM
```

Any free address on the subnet works for `TGT_IP`.

## The four phases

RackWare attaches the machine it creates to the pod network, so the recovery runs in four phases. [94 -- Prepare a RackWare Pilot Light recovery on ROVS](94-rackware-pilot-light-set-up-and-prepare.md) explains why. Phase 1 begins with the failover in Step 1.

- Phase 1: create the machine and write the disk, in RackWare. Step 1.
- Phase 2: reserve a VPC address and read its MAC, in IBM Cloud. Steps 2 and 3.
- Phase 3: move the machine onto the localnet and restart it, in OpenShift. Steps 4 to 7.
- Phase 4: correct the address in RackWare's records, in RackWare. Step 8.

If you skip phase 3, the machine runs with the right data and nobody can reach it. If you skip phase 4, failback looks for an address that no longer exists.

## Step 1: Fail over

```sh
r "rw failover-group failover $GROUP"
```

Expect `FailoverGroup spike-fg started failover.` Then watch it:

```sh
for i in $(seq 1 30); do
  T=$(date -u +%H:%M:%SZ)
  ST=$(r "rw failover-group show $GROUP | sed -n '1p' | sed 's/.*Status: *//'")
  VM=$(oc get vm -n $NS --no-headers 2>/dev/null | wc -l)
  echo "$T status=$ST vm=$VM"
  case "$ST" in "Fld Ovr"*) echo "done"; break;; "Prt Fld Ovr"*) echo "FAILED"; break;; esac
  sleep 20
done
```

In the runs, the machine existed after 22 to 45 s, started after about 90 s, and the group reached `Fld Ovr` after 4 min 51 s to 6 min 03 s.
<!-- ev: pilot-light-failover-timing -->

Record what was built:

```sh
{ echo "=== AFTER, $(date -u +%Y-%m-%dT%H:%M:%SZ) ==="
  oc get vm,vmi,pvc,dv -n $NS; } | tee after-failover.txt
```

Expect `$TGT_VM` `Running`, on a pod address (`172.17.x.x`). **The pod address is correct at this stage.**

## Step 2: Reserve an address in the VPC

Do this after Step 1, or from the stage 2 hook (see [Automate phase 2](#automate-phase-2)).

```sh
VNI_JSON=$(ibmcloud is virtual-network-interface-create --name vni-$TGT_VM \
    --subnet $SUBNET --vpc $VPC \
    --auto-delete false --enable-infrastructure-nat true \
    --rip-address $TGT_IP --rip-auto-delete false --rip-name rip-$TGT_VM \
    --sgs $SG --resource-group-name $RG --output JSON)

VNI_ID=$(echo "$VNI_JSON" | python3 -c "import sys,json;print(json.load(sys.stdin)['id'])")
echo "id=$VNI_ID"
```

If you lose the ID, read the interface back by name:

```sh
VNI_JSON=$(ibmcloud is virtual-network-interface vni-$TGT_VM --output JSON)
```

**Use the security group made for this work, not the VPC's default one.** The default had 28 rules and 22 other users, including `inbound tcp 443 from 0.0.0.0/0`, and anyone can change it. `rackware-spike-sg` allows SSH, HTTPS and ping from the VPN, anything from its own subnet, and all outbound traffic.

## Step 3: Attach the interface to the cluster, not to one worker, and read its MAC

```sh
ibmcloud ks vni attach baremetal --cluster-id $CLUSTER_ID --vni "$VNI_ID" --vlan $VLAN
```

**Use `--cluster-id`, not `--worker`.** Both succeed:

| Attached with | Result |
|---|---|
| `--cluster-id` | The interface can move between workers with the machine |
| `--worker` | The interface is tied to that worker. On any other worker the machine has **no network** |

Table: What each way of attaching the interface does

Check it. The listing calls this `canFloat`:

```sh
ibmcloud ks vni ls --cluster-id $CLUSTER_ID --output json \
  | python3 -c "
import sys,json
for e in json.load(sys.stdin)['data']['node']['networkAttachments']['edges']:
    n=e['node']; v=n['virtualNetworkInterface']
    print(v['name'], 'vlan', n['vlanID'], 'canFloat', n['canFloat'])
"
```

Expect `canFloat True` on your interface. If it says `False`, it was attached with `--worker`. Fix it:

```sh
ibmcloud ks vni detach --worker <the worker id> --vni "$VNI_ID" -f
ibmcloud ks vni attach baremetal --cluster-id $CLUSTER_ID --vni "$VNI_ID" --vlan $VLAN
```

A machine with `canFloat False` on the wrong worker shows as running and healthy in every listing, and cannot be reached.

Now read the MAC. VPC assigns it; you cannot choose it. **It appears only after the attach**, so read it here, with the command from Step 1 of [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md):

```sh
VNI_MAC=$(ibmcloud is virtual-network-interface "$VNI_ID" --output JSON \
  | python3 -c "import sys,json;print(json.load(sys.stdin)['mac_address'])")
echo "$VNI_MAC"
```

The 20 September run read the MAC from the create command's output. The 21 September run of the procedure on that page found that the create command returns no MAC. That is why this page reads it after the attach.

## Step 4: Replace the machine's card

This uses `$VNI_MAC` from Step 3:

```sh
oc patch vm $TGT_VM -n $NS --type=json -p="[
  {\"op\":\"replace\",\"path\":\"/spec/template/spec/domain/devices/interfaces\",\"value\":[
     {\"name\":\"net-0\",\"bridge\":{},\"model\":\"virtio\",\"macAddress\":\"$VNI_MAC\"}]},
  {\"op\":\"replace\",\"path\":\"/spec/template/spec/networks\",\"value\":[
     {\"name\":\"net-0\",\"multus\":{\"networkName\":\"$NAD\"}}]}
]"
```

A running machine keeps its old card until it restarts.

## Step 5: Restart it with `virtctl`, not by deleting the instance

```sh
oc get vm $TGT_VM -n $NS -o jsonpath='{.spec.runStrategy}{"\n"}'
```

Expect `RerunOnFailure`. RackWare creates machines with it. **A clean stop is not a failure, so `oc delete vmi` stops the machine permanently.** Use:

```sh
virtctl restart $TGT_VM -n $NS
```

If it is already stopped, use `virtctl start $TGT_VM -n $NS`.

## Step 6: Check it came up on the reserved address

```sh
until ping -c1 -W2000 $TGT_IP >/dev/null 2>&1; do sleep 10; done
ssh -o StrictHostKeyChecking=no -i $KEY root@$TGT_IP \
  "hostname; ip -4 -br addr; ip route | head -2"
```

The machine answered within 20 s of the restart.
<!-- ev: pilot-light-answer-after-restart -->

Expect:

1. **The source's hostname** (`rackware-src`), not the target's. The identity came across.
2. `$TGT_IP` on `eth0`, from DHCP. Nothing inside the machine was changed; VPC gave the address to the matching MAC.
3. A default route through the subnet gateway (`192.168.200.1`).

The card is `eth0`, not `eth1`, because it is now the only card. Anything in the guest that names an interface will be wrong after the move.

Ask the machine or VPC for the address, not `oc`. Address management is off on a localnet, so OpenShift knows only the MAC.

## Step 7: Check the data

```sh
ssh -i $KEY root@$SRC_IP "md5sum /srv/testdata/block-01.bin"   # source
ssh -i $KEY root@$TGT_IP "md5sum /srv/testdata/block-01.bin"   # recovered
```

Expect the same checksum. It was `125e73674c9e9c3ca0ccd84a0556557e` on both.
<!-- ev: pilot-light-checksum -->

## Step 8: Correct RackWare's record

RackWare still has the old pod address for the target. Failback would look for it there.

```sh
r "rw host show $TGT_HOST | grep -i 'host ip'
   rw host modify $TGT_HOST --new-host $TGT_IP
   rw host show $TGT_HOST | grep -i 'host ip'"
r "ssh -o StrictHostKeyChecking=no root@$TGT_IP hostname"
```

Expect `Host rackware-src-TGT (192.168.200.30) modified.`, the `Host IP` changing from a `172.17.x.x` address to `$TGT_IP`, and `rackware-src` from the last command.

## Automate phase 2

RackWare can run a script through **one** hook, on the source's stage 2:

```sh
r "rw host config-stage2 $SRC \
     --event-script /path/to/script --event-script-arguments myarg"
```

The script runs on the RMM, after the disk is written, and receives:

```
argc=5  args=myarg ImageSync Post <image name> <target name>
```

Argument 5 is the target's name, which a script needs.

The hook fired about two minutes before the failover finished, just before RackWare booted the recovered machine. In one run it fired at 3 min 34 s, and the group reached `Fld Ovr` at 5 min 36 s.
<!-- ev: pilot-light-hook-timing -->

- **Phase 2 (Steps 2 and 3) is safe in the hook.** It does not change the machine.
- **Phases 3 and 4 are not safe in the hook.** A restart then collides with RackWare's own boot.

So let the hook do phase 2 only. Run Steps 4 to 8 once the group reaches `Fld Ovr`.

**Do not use the hooks on a DR policy.** `--run-book-script` and `--event-script` on `rw drpolicy` are accepted, recorded against the failover, and never run. `rw drpolicy show` never shows them.

**Do not set a sync profile as the failover profile** unless it has a `--sync-type`. The failover then fails within one second, with no useful message.

## If something goes wrong

| You see | It means | Do |
|---|---|---|
| `Failing Ovr` for many minutes, with nothing happening | The RMM cannot reach the new machine on the pod network | Check the RMM's pod-network card and its routes (Step 2 of [94 -- Prepare a RackWare Pilot Light recovery on ROVS](94-rackware-pilot-light-set-up-and-prepare.md)). You cannot cancel it: `complete-failover` is refused while it runs. It stops after 25 to 30 minutes and leaves the machine and its disks behind |
| `Failed to find reachable IP addresses for new VM.` after 25 minutes | The RMM is outside the cluster that holds the new machine | This pattern needs the RMM inside that cluster. Use [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md) |
| `provision_vm.py:422: Failed to upload file ukernel-...iso` and `Sync ended with error SYNC_ERROR_PROVISION` | The code change is missing, or the RMM has no route to the upload service | Check line 287 (Step 3 of page 94). Check the RMM has a default route |
| Group `Prt Fld Ovr`, host `Pndng FlOvr` | The failover failed and RackWare rolled back | Read the job log (the command after this table), then [Clean up](#clean-up) |
| The machine stays `Stopped` after the card change | It was restarted with `oc delete vmi` | `virtctl start $TGT_VM -n $NS` |
| The machine runs but does not answer on `$TGT_IP` | The interface has `canFloat False`, or the MAC does not match | Step 3, then Step 4 |
| A failover fails within one second | A sync profile without `--sync-type` is set as the failover profile | Set the group's failover profile back to `default` |

Table: Pilot Light failover problems, what they mean, and what to do

Find the job log by its content, not by its number:

```sh
r "F=\$(grep -lE 'ukernel' /var/log/rackware/by-jobid/*.log | tail -1)
   grep -aiE 'error|fail|SYNC_ERROR|details' \$F | tail -15"
```

## Clean up

Clear everything before the next run. `complete-failover` leaves the machine running; you delete it.

```sh
r "rw failover-group complete-failover $GROUP --delete-provisioned-targets
   rw host delete $TGT_HOST"
oc delete vm $TGT_VM -n $NS
oc delete dv --all -n $NS
oc get vm,vmi,dv,pvc -n $NS          # expect: No resources found
```

To release the VPC address as well:

```sh
ibmcloud ks vni detach --cluster-id $CLUSTER_ID --vni "$VNI_ID" -f
ibmcloud is virtual-network-interface-delete vni-$TGT_VM -f
ibmcloud is subnet-reserved-ip-delete $SUBNET rip-$TGT_VM -f
```

## Fail back from the moved machine

Failback from the moved machine passed on the DR cluster (RMM `7.7.4.19`): `rw failover-group fallback $GROUP` after Step 8 took 39 s for stage 1 from the recovered machine and 1 min 41 s for stage 2 onto the original. A file made on the recovered machine was on the original, which kept its hostname and machine ID. The run was on the DR cluster, not on one cluster.
<!-- ev: pilot-light-failback -->

[93 -- Fail back to the original source with RackWare](93-rackware-fail-back-to-the-original-source.md) fails back from a target built in advance.

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [96 -- Keep recovery points of a machine with RackWare](96-rackware-recovery-points-and-versions.md) -- several recovery points of a machine.
- [97 -- Restore files and older versions with RackWare](97-rackware-restore-files-and-older-versions.md) -- restore files and older versions.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what these patterns mean for a DR design, and what they cost.
- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- the same Warm and Hot pattern, across two clusters.
- [65 -- Pause an application for RackWare DR snapshots](65-rackware-dr-quiesce-and-primary-udn.md) -- application-consistent recovery points, and network option B.
- [66 -- Fail over a Linux ROVS VM to a VPC server with RackWare](66-end-to-end-rackware-rovs-to-vpc-server.md) -- Pilot Light where it works without workarounds.
- [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md) -- the RMM these procedures run on.
- [69 -- Prepare a Windows source for RackWare RMM on ROVS](69-rackware-dr-windows-sources-and-testing-a-dr-copy.md) -- Windows sources, and bubble tests.
