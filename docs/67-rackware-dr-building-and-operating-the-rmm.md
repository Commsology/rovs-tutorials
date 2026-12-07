# Build the RackWare RMM network and VPC address on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="Run by this series' RackWare proof of concept on rovs-test-cluster. Part 1 (build the RMM) run 18-19 September 2026, licence in use by 20 September. Part 2: OADP backup run 19 September 2026 and its record read back from the cluster on 27 September; a VirtualMachineSnapshot of the RMM was taken. NOT run: any restore (same cluster or another cluster), the snapshot rollback, and rwadm backup/restore. Part 3 (second sync node) run 23-25 September 2026." -->
<!-- style: v1 danger=2 reason="answering No to installer question 5 or 9 makes a later recovery fail; an enabled node breaks passthrough direct syncs and strands the target" -->

Build the network and VPC address for a RackWare RMM on ROVS: a VPC subnet, a localnet network, a security group and a virtual network interface.

The RackWare DR chapters [64](64-end-to-end-rackware-dr-across-clusters.md), [65](65-rackware-dr-quiesce-and-primary-udn.md) and [66](66-end-to-end-rackware-rovs-to-vpc-server.md) all start with an RMM that already runs. This series builds that RMM and operates it. [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) explains what RackWare does and what it costs. The series is only the procedure.

By the end of this page you have a VPC subnet, an OpenShift network on it, a security group, and a virtual network interface that holds the RMM's address, attached to the cluster. You have written down the interface's MAC address.

![Diagram: a VPC subnet with a security group and a virtual network interface that holds 192.168.200.10, attached to the ROVS cluster on VLAN 200, and the localnet network on the cluster.](images/67/rmm-network.drawio.svg)

[Download the diagram](images/67/rmm-network.drawio.svg) to edit it in draw.io.

The diagram shows the VPC `rovs-prod` in zone `eu-de-3`. The subnet `rackware-spike-subnet`, `192.168.200.0/24`, holds the virtual network interface `vni-rackware-rmm`. The interface holds the reserved IP `rip-rackware-rmm`, `192.168.200.10`, and its MAC address appears only after the attach. The security group `rackware-spike-sg` is attached to the interface. It allows all outbound traffic; SSH, HTTPS and ping from the address range of your admin VPN, the range the VPN translates client traffic into; and any traffic from `192.168.200.0/24`. The interface is attached to the cluster on VLAN 200, not to one worker. On the cluster, the workers are in the same zone as the subnet, and the localnet network `cudn-rackware-spike` uses the bridge name `vpc-vlans`, VLAN access id 200, no IP address management, and the namespaces `rackware-spike` and `rackware-spike-dr`.

## Terms used in this tutorial

- **RMM** (RackWare Management Module): the RackWare server that this series builds as a virtual machine on a ROVS cluster.
- **Localnet**: the kind of OpenShift network that gives a virtual machine a real VPC address. See [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md).
- **CUDN** (ClusterUserDefinedNetwork): the OpenShift network object. Step 7 creates one.
- **VNI** (virtual network interface): the VPC interface for each machine. It holds that machine's reserved address and MAC ([14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md)).
- **OADP**: Red Hat's backup operator for OpenShift, built on Velero.
- **Sync node**: a second machine that does RackWare's copying.

## The series

- [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md): this page. Steps 1 to 10 of the build.
- [84 -- Build the RackWare RMM virtual machine on ROVS](84-rackware-rmm-virtual-machine.md): the RMM as a virtual machine on a ROVS cluster, with a ZFS pool and the OpenShift rescue image.
- [85 -- Install RackWare on the RMM and apply a licence](85-rackware-rmm-install-and-licence.md): the installer, the licence, and what to check afterwards.
- [86 -- Back up the RackWare RMM to Object Storage with OADP on ROVS](86-back-up-the-rackware-rmm.md): back up the RMM to Object Storage with OADP.
- [87 -- Restore the RackWare RMM from an OADP backup on ROVS](87-restore-the-rackware-rmm.md): restore the RMM onto the DR cluster from the OADP backup, with the licence kept valid.
- [88 -- Add a second RackWare sync node to the RackWare RMM on ROVS](88-add-a-second-rackware-sync-node.md): a second machine that does RackWare's copying.
- [89 -- Recover a machine from a RackWare node image on ROVS](89-recover-a-machine-from-a-rackware-node-image.md): recovering a machine from an image held on that second machine.

## Before you start

- Cluster admin, with `oc` working. See [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).
- The IBM Cloud CLI, logged in, with the `ks` and `cos` plugins.
- A Red Hat subscription. The commands read `RHEL_ORG_ID` and `RHEL_ACTIVATION_KEY` from `.env`.
- RackWare FTP credentials, as `rackware_ftp_server`, `rackware_ftp_user` and `rackware_ftp_password` in `.env`.
- The VPN connected.

## How the network works

A virtual machine on OpenShift normally sits on an internal network that nothing outside the cluster can reach. To give it a real VPC address you use **localnet** ([23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md)). Localnet needs three pieces, and you build each one:

- a **VPC subnet** to take the addresses from;
- an **OpenShift network** that carries traffic out to that subnet on a VLAN;
- a **VPC virtual network interface** for each machine, which holds that machine's reserved address and MAC ([14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md)).

**RackWare cannot create the virtual network interface.** You build it yourself, in steps 8 to 10.

## Values

These are the values of the build described here. Step 7 holds some of them literally, in YAML. The next pages, [84 -- Build the RackWare RMM virtual machine on ROVS](84-rackware-rmm-virtual-machine.md) and [85 -- Install RackWare on the RMM and apply a licence](85-rackware-rmm-install-and-licence.md), hold others in YAML and in the checksum commands. Change them there too.

```sh
CLUSTER=<your-cluster>       # cluster id: from 'ibmcloud ks cluster get --cluster $CLUSTER'
ZONE=eu-de-3
VPC=rovs-prod
PREFIX_CIDR=192.168.200.0/24
SUBNET=rackware-spike-subnet
SG=rackware-spike-sg
VPN=<your VPN server name>
VPN_NAT=<admin_vpn_range>       # the address range of your admin VPN: the range it translates client traffic into; put your own here
VLAN=200
NS=rackware-spike              NS_DR=rackware-spike-dr
VNI=vni-rackware-rmm
RMM=192.168.200.10
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }        # run on the RMM
```

## Build the network

### Step 1: Find the zone your workers are in

A localnet network can only use a VPC subnet in the same zone as the workers.

```sh
ibmcloud ks worker ls --cluster $CLUSTER
```

The output listed every worker in one zone. All three were in `eu-de-3`.
<!-- ev: worker-zone -->

### Step 2: Reserve an address range in the VPC

IBM Cloud does not let you create a subnet in a range the VPC does not know. Add the range first.

```sh
ibmcloud is vpc-address-prefix-create cidr-192-168-200-0-24 \
    $VPC $ZONE $PREFIX_CIDR
```

The output shows `Has subnets: false` and the CIDR you asked for.

### Step 3: Create the subnet

```sh
ibmcloud is subnet-create $SUBNET $VPC \
    --zone $ZONE --ipv4-cidr-block $PREFIX_CIDR \
    --resource-group-name Default
```

The output shows the subnet's details, ending with the VPC and resource group.

### Step 4: Check the VPN can reach the new range

```sh
ibmcloud is vpn-server-routes $VPN
```

The output shows a route that covers your range. In the account used, a route for `192.168.0.0/16` already existed, so nothing changed.
<!-- ev: vpn-route -->

If your range is not covered, add a route for it before you continue.

### Step 5: Find the bridge name the cluster uses

The OpenShift network must name the physical bridge that carries VLAN traffic off the worker ([22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md)).

```sh
oc get nncp
```

In one run, the output showed `br-eth1` and `vpc-vlans`, both `Available`. You want the **localnet** name, `vpc-vlans`. Confirm it on a network that already exists:

```sh
oc get net-attach-def -A
oc get net-attach-def <one of them> -n <its namespace> -o yaml | grep physicalNetworkName
```

### Step 6: Create the namespaces

One for the RMM and the source machine, one for the recovered machine.

```sh
oc create namespace $NS
oc create namespace $NS_DR
```

### Step 7: Create the OpenShift network

```sh
oc apply -f - <<'EOF'
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: cudn-rackware-spike
spec:
  namespaceSelector:
    matchExpressions:
    - key: kubernetes.io/metadata.name
      operator: In
      values:
      - rackware-spike
      - rackware-spike-dr
  network:
    topology: Localnet
    localnet:
      role: Secondary
      physicalNetworkName: vpc-vlans
      ipam:
        mode: Disabled
      vlan:
        mode: Access
        access:
          id: 200
EOF
```

- **`ipam: Disabled`**: OpenShift gives out no addresses. Each machine sets its own, and it must match the VPC interface you make in step 9.
- **You choose the VLAN number.** It does not come from the subnet. It must be unique for each VPC subnet, and between 1 and 500. 200 was chosen to match `192.168.200.0/24`, only so a person can remember it.
- **Both namespaces are listed**, so the same network appears in each.

```sh
oc get net-attach-def -A | grep rackware
```

The output shows `cudn-rackware-spike` two times, one for each namespace.

## Give the machine a real address

### Step 8: Create a security group for the RMM

Do not use the VPC's default security group. On the account used, the default had 28 rules and 22 other users, including `inbound tcp 443 from 0.0.0.0/0`, and anyone may change it.
<!-- ev: default-sg -->

Create a group for the RMM one time:

```sh
SG=$(ibmcloud is security-group-create rackware-spike-sg rovs-prod \
       --resource-group-name Default --output JSON \
     | python3 -c "import sys,json;print(json.load(sys.stdin)['id'])")

ibmcloud is security-group-rule-add "$SG" outbound any --remote 0.0.0.0/0            --name outbound-all
ibmcloud is security-group-rule-add "$SG" inbound  tcp --port-min 22  --port-max 22  --remote "$VPN_NAT" --name ssh-from-vpn
ibmcloud is security-group-rule-add "$SG" inbound  tcp --port-min 443 --port-max 443 --remote "$VPN_NAT" --name https-from-vpn
ibmcloud is security-group-rule-add "$SG" inbound  icmp --icmp-type 8                --remote "$VPN_NAT" --name ping-from-vpn
ibmcloud is security-group-rule-add "$SG" inbound  any --remote 192.168.200.0/24      --name from-our-subnet
```

Direction and protocol are **positional**, not flags. `--direction inbound` is refused. The protocol for "everything" is `any`, not `all`. `$VPN_NAT` is the address range of your admin VPN, the range the VPN translates client traffic into; check yours with `ibmcloud is vpn-server-routes <name>`.

### Step 9: Create the VPC interface

```sh
ibmcloud is virtual-network-interface-create --name vni-rackware-rmm \
    --subnet rackware-spike-subnet --vpc rovs-prod \
    --auto-delete false \
    --enable-infrastructure-nat true \
    --rip-address 192.168.200.10 --rip-auto-delete false \
    --rip-name rip-rackware-rmm \
    --sgs rackware-spike-sg \
    --resource-group-name Default --output JSON
```

These commands leave out `--allow-ip-spoofing`. The machine sends only from its own address, so the flag is not needed: a VM of that shape with its own VNI at the defaults (spoofing off) reached the VPC gateway, a second endpoint and the internet, and was reached back ([measured in 52 -- Multi-network VM topologies](52-multi-network-vm-topologies.md#when-each-vni-flag-is-needed-measured)). Leaving it out also removes the need for the IAM **IP Spoofing Operator** role.
<!-- ev: spoofing-off -->

The output has no MAC address yet. The interface gets its MAC when you attach it in step 10. You read it at the end of step 10.

### Step 10: Attach the interface to the cluster

```sh
ibmcloud ks vni attach baremetal --cluster-id <cluster id> \
    --vni <vni id> --vlan 200
```

Use `--cluster-id`, not `--worker`. Both succeed. But `--worker` ties the interface to one worker, so the machine has a network only while it runs there. A machine pinned this way and moved to another worker is running, and nothing can reach it.
<!-- ev: worker-attach -->

Check which one you got:

```sh
ibmcloud ks vni ls --cluster-id <cluster id> --output json \
  | python3 -c "
import sys,json
for e in json.load(sys.stdin)['data']['node']['networkAttachments']['edges']:
    n=e['node']; v=n['virtualNetworkInterface']
    print(v['name'], 'vlan', n['vlanID'], 'float', n['canFloat'])
"
```

The output shows `float True`. If it says `False`:

```sh
ibmcloud ks vni detach --worker <worker id> --vni <vni id> -f
ibmcloud ks vni attach baremetal --cluster-id <cluster id> --vni <vni id> --vlan 200
```

Now read the MAC address. The next page, [84 -- Build the RackWare RMM virtual machine on ROVS](84-rackware-rmm-virtual-machine.md), needs it. It appears only after the attach, as in [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md#part-1-a-dr-network-and-a-linux-target).

```sh
ibmcloud is virtual-network-interface <vni id> --output JSON
```

Write down `mac_address` from the output.

## Which RackWare build these results are for

The network and address steps were run with RackWare RMM `7.7.4.19`. Behaviour differs between RMM builds; do not carry these results to another one.
<!-- ev: rmm-runs -->

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [84 -- Build the RackWare RMM virtual machine on ROVS](84-rackware-rmm-virtual-machine.md) -- the RMM as a virtual machine on the address built here.
- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- uses this RMM to fail machines over to a second cluster and back.
- [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md) -- Warm and Hot targets, Pilot Light with the RMM inside the cluster, and recovery points.
- [69 -- Prepare a Windows source for RackWare RMM on ROVS](69-rackware-dr-windows-sources-and-testing-a-dr-copy.md) -- protecting Windows machines, and testing a DR copy.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what these results mean for a DR design, and what it costs.
