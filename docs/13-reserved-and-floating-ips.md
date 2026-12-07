# Reserve private IPs and floating IPs for ROVS VMs
<!-- evidence: executed cluster=vpc-lab date=2026-09-11 -->
<!-- style: v1 -->

Reserve a private IP on a VPC subnet and bind a public floating IP to a VNI, so a ROVS VM has a known private address and can be reached from the internet.

<!-- ev: vpc-lab-run -->

A block shown with a `$` prompt or introduced as captured is real output, with account and user names trimmed and any full CRN's account ID replaced with `<account-id>`.

![Diagram: a reserved IP is bound to a VNI, a floating IP maps to the VNI, and the VNI is attached to the cluster.](images/13/ip-chain.drawio.svg)

[Download the diagram](images/13/ip-chain.drawio.svg) to edit it in draw.io.

The diagram shows the common pattern for one VM, inside a VPC. A reserved IP, `web-vm-1-rip` at `172.16.250.10`, is allocated from a subnet and bound to the VNI `web-vm-1-vni` with `--rip`. The VNI has the security group `vm-sg`. The floating IP `web-vm-1-fip` maps 1:1 to the VNI and connects it to the internet in both directions. A dashed arrow from the VNI to the ROVS cluster, a VLAN 250 attachment, marks the cluster attachment, which failed with error `E8010` in the lab VPC.

## Terms used in this tutorial

- **VPC** (Virtual Private Cloud): the IBM Cloud network that holds the subnets, VNIs and the cluster.
- **VNI** (virtual network interface): a VPC network interface that holds a private address on a subnet and its security groups.
- **Reserved IP**: a specific private IP address pre-allocated from a subnet.
- **Floating IP**: a public IP address mapped 1:1 to a VNI.
- **Floating attachment**: a VNI attached to the cluster with `--cluster-id`, so it is scoped to the cluster and not to one worker.
- **Static VNI**: one of the two IBM-managed VNIs on every bare metal worker.
- **Public gateway**: a VPC resource that gives a whole subnet shared outbound internet access through SNAT.
- **SNAT** and **DNAT**: source and destination network address translation.
- **Security group**: the rule set on a VNI that controls which traffic is allowed.

## Prerequisites

- IBM Cloud CLI with the `is` (VPC infrastructure) plugin installed.
- An existing VPC and subnet (see [11 -- Create VPC address prefixes and subnets for ROVS](11-subnets-and-address-prefixes.md)).

## Reserved IPs

A reserved IP is a specific private IP address pre-allocated from a subnet. Instead of letting IBM Cloud auto-assign an IP when you create a VNI, you reserve an address ahead of time and reference it with `--rip` when you create the VNI for a VM.

Reserved IPs give four things:

- **Predictable addresses.** When you know a VM's IP in advance, you can pre-configure DNS records, firewall rules, application configs and monitoring before the VM exists.
- **Persistent addresses.** A reserved IP persists even if the VNI or VM is deleted, unless you set auto-delete. A VM can be recreated on the same IP.
- **IP planning.** You can reserve addresses for infrastructure VMs such as DNS servers, load balancers and router pods to keep a consistent addressing scheme.
- **No conflicts.** Reserving an IP prevents IBM Cloud from assigning it to another resource.

A reserved IP is similar to a DHCP reservation, or to a static assignment tracked in an IPAM tool, in a VMware environment. In VPC it is an API resource that you create, list and delete through the CLI, and the platform enforces it. This comparison is an approximate mapping for orientation, not an IBM statement.

### Step 1: Create a reserved IP

Reserve an address on a subnet:

```bash
subnet_name="vm-subnet-1"
rip_name="web-vm-1-rip"
rip_address="172.16.250.10"

ibmcloud is subnet-reserved-ip-create $subnet_name \
  --name $rip_name \
  --address $rip_address
```

If you omit `--address`, IBM Cloud assigns the next available IP from the subnet. Specifying the address controls exactly which IP is reserved.

The command succeeded and returned `Lifecycle state pending`, then `stable` on a re-read. [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md) documents the same pending-to-stable pattern for VNIs.
<!-- ev: vpc-lab-run -->

A variable that holds a VM address with a prefix length can supply the address:

```bash
vm_name="centos-web-vm1"
vm_ip="172.16.250.10/24"
vm_subnet_name="vm-subnet-zone1"

ibmcloud is subnet-reserved-ip-create $vm_subnet_name \
  --name ${vm_name}-rip \
  --address $(echo "$vm_ip" | cut -d'/' -f1)
```

This strips the prefix length and reserves just the address. This pattern also succeeded.
<!-- ev: vpc-lab-run -->

The VNI is created with `--rip`, which takes the reserved IP's **ID**, not its name (see [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md) and the Common pattern section).

### Step 2: List the reserved IPs on a subnet

List them:

```bash
ibmcloud is subnet-reserved-ips $subnet_name
```

The output was captured on `vm-subnet-1` after reserving `web-vm-1-rip` at `172.16.250.10`:

```
$ ibmcloud is subnet-reserved-ips vm-subnet-1
ID              Name                    Address          Auto delete   Owner      Target   Target type
<id>            ibm-network-address     172.16.250.0     false         provider   -        -
<id>            ibm-default-gateway     172.16.250.1     false         provider   -        -
<id>            ibm-dns-address         172.16.250.2     false         provider   -        -
<id>            ibm-reserved-address    172.16.250.3     false         provider   -        -
<id>            web-vm-1-rip            172.16.250.10    false         user       -        -
<id>            ibm-broadcast-address   172.16.250.255   false         provider   -        -
```
<!-- ev: vpc-lab-run -->

The columns are `ID / Name / Address / Auto delete / Owner / Target / Target type`. The infrastructure-reserved addresses are separate rows, each with its own name: `ibm-network-address`, `ibm-default-gateway`, `ibm-dns-address` and `ibm-reserved-address`, plus `ibm-broadcast-address` for the last address. No row showed a `Target` of `gateway`. The gateway row's `Target` was `-`, the same as every other infrastructure row.

`Target` shows the resource (VNI) that the reserved IP is bound to, and `-` if it is unbound. It was populated only when a VNI was bound. IBM Cloud creates the infrastructure-reserved IPs automatically (the network address, the gateway, IBM's two reserved addresses and the last address), and they cannot be deleted. See [About networking for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-about-networking-for-vpc).

### Step 3: Describe a reserved IP

Show one reserved IP:

```bash
ibmcloud is subnet-reserved-ip $subnet_name $rip_name
```

### Step 4: Delete a reserved IP

Delete a reserved IP:

```bash
ibmcloud is subnet-reserved-ip-delete $subnet_name $rip_name
```

You cannot delete a reserved IP that is currently bound to a VNI. Detach and delete the VNI first.

### Auto-delete behaviour

When you attach a VNI to the cluster with `ibmcloud ks vni attach baremetal --auto-delete` (covered in [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md)), the VNI is deleted when it is removed from the cluster. **The reserved IP is not.**

A reserved IP created with `subnet-reserved-ip-create` has its own `auto_delete: false`. That property, not the attachment's flag, decides whether the address is freed. This rests on the run for [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md) on a live cluster, where an auto-delete VNI was detached and removed and the reserved IP was still on the subnet, unbound. Delete it yourself:

```bash
ibmcloud is subnet-reserved-ip-delete $subnet_name ${vm_name}-rip --force
```

To have the address released automatically, create it inline on the VNI with `--rip-address`, `--rip-name` and `--rip-auto-delete true` instead of as a separate reserved IP.

`--auto-delete` on the VNI itself must be false at creation. `ibmcloud is virtual-network-interface-create` rejects `--auto-delete true` on a VNI that has no target, and a VNI has no target until you attach it. Create the VNI with `--auto-delete false` and put `--auto-delete` on the attach command instead.

## Floating IPs

A floating IP is a public IP address mapped 1:1 to a VNI. It provides inbound and outbound internet connectivity for one VM. A public gateway provides shared outbound SNAT for a whole subnet. A floating IP gives a single VM its own dedicated public address.

Floating IPs give three things:

- **Inbound access.** A VM is reachable from the internet, for SSH, HTTPS or any service that must be reachable from outside the VPC.
- **Dedicated outbound IP.** When a VM has a floating IP, its outbound traffic uses the floating IP rather than the public gateway. This is useful if external services need to allowlist a specific source IP.
- **Direct mapping.** The floating IP maps 1:1 to the VNI's private IP through DNAT. Traffic arrives at the floating IP and is forwarded to the VNI's reserved or private IP.

A floating IP is equivalent to a 1:1 NAT rule on the NSX Edge in VMware: a public IP that maps directly to a VM's private IP for inbound and outbound traffic. In VMware you configure this as a DNAT and SNAT rule pair on the edge services gateway. In VPC it is a single API resource that handles both directions. This comparison is an approximate mapping for orientation, not an IBM statement.

### Step 5: Reserve a floating IP

Create a floating IP and bind it to an existing VNI:

```bash
fip_name="web-vm-1-fip"
vni_id="a1b2c3d4-5678-90ab-cdef-1234567890ab"

ibmcloud is floating-ip-reserve $fip_name \
  --vni $vni_id
```

This succeeded and bound immediately (see the Common pattern section). The response's `Target` showed the VNI's name and type.
<!-- ev: vpc-lab-run -->

You can also create an unbound floating IP and bind it later:

```bash
# Reserve without binding
ibmcloud is floating-ip-reserve $fip_name --zone us-south-1

# Bind to a VNI later
ibmcloud is floating-ip-update $fip_name --vni $vni_id
```

Bind only to a VNI that you created. Look it up by name:

```bash
vni_id=$(ibmcloud is virtual-network-interface web-vm-1-vni --output JSON | jq -r '.id')
echo $vni_id
```

To see every VNI currently attached to the cluster, with its worker, IP, MAC and VLAN:

```bash
ibmcloud ks vni ls --cluster-id $cluster_id
```

### Step 6: List and describe floating IPs

List the floating IPs:

```bash
ibmcloud is floating-ips
```

The list covers every floating IP in the resource group, including one you may not expect: a public gateway's own SNAT address (see [12 -- Create and attach a public gateway in IBM Cloud VPC](12-public-gateways.md)) shows up with `Target type public_gateway`.

Describe one floating IP:

```bash
ibmcloud is floating-ip $fip_name
```

### Step 7: Release a floating IP

Unbind and delete a floating IP:

```bash
ibmcloud is floating-ip-release $fip_name
```

This returned `OK / Floating IP <name> is deleted.`
<!-- ev: vpc-lab-run -->

!!! warning "Floating IPs cannot be changed on a floating VNI attachment"
    If the target VNI is attached to the cluster with `--cluster-id` (a floating, cluster-scoped attachment), you **cannot** bind, unbind or move its floating IP in place. Neither can you change its name, security groups or infrastructure NAT setting. Detach the VNI (`ibmcloud ks vni detach`), make the change, then attach it again. IBM lists this as a temporary known issue ([Known issues for networking](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-known-issues-for-networking)).

    A VNI pinned to one worker with `--worker` does not have this restriction.

!!! danger "Never bind a floating IP to a static VNI"
    Every bare metal worker has two IBM-managed static VNIs. They are visible in your account, but modifying them, including attaching a floating IP, is unsupported and can break cluster connectivity. Only bind floating IPs to VNIs you created.

    See [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md) for what the static VNIs look like.

## When to use each

Table: Which resource fits which scenario

| Scenario | Resource |
|---|---|
| VM needs a predictable private IP on the VPC subnet | Reserved IP |
| VM needs to be reachable from the internet | Floating IP |
| All VMs on a subnet need outbound internet (no inbound) | Public gateway (see [12 -- Create and attach a public gateway in IBM Cloud VPC](12-public-gateways.md)) |
| VM needs both a known private IP and a public IP | Reserved IP + Floating IP |
| VM needs a dedicated outbound source IP | Floating IP |

## Common pattern: reserved IP, VNI and floating IP

A VM that needs a predictable private address and public inbound access uses this workflow. The example uses `subnet_name="vm-subnet-z3"`, a subnet in zone `eu-de-3`.

```bash
# Variables
vpc_name="my-vpc"
subnet_name="vm-subnet-zone1"
sg_name="vm-sg"
vm_name="web-vm-1"
rip_address="172.16.250.10"
cluster_id="<cluster-id>"      # from `ibmcloud ks clusters`
vlan_id=250

# Step 1: Reserve a private IP
ibmcloud is subnet-reserved-ip-create $subnet_name \
  --name ${vm_name}-rip \
  --address $rip_address

# Step 2: Create the VNI, binding the reserved IP with --rip.
# --rip takes the reserved IP's ID and must NOT be combined with --subnet.
rip_id=$(ibmcloud is subnet-reserved-ips $subnet_name --output JSON \
  | jq -r --arg n "${vm_name}-rip" '.[] | select(.name==$n) | .id')

ibmcloud is virtual-network-interface-create \
  --name ${vm_name}-vni \
  --vpc $vpc_name \
  --rip $rip_id \
  --sgs $sg_name \
  --auto-delete false

# Step 3: Get the VNI ID
vni_id=$(ibmcloud is virtual-network-interface ${vm_name}-vni --output JSON | jq -r '.id')

# Step 4: Reserve a floating IP and bind it to the VNI, BEFORE attaching
#         it to the cluster as a floating attachment
ibmcloud is floating-ip-reserve ${vm_name}-fip --vni $vni_id

# Step 5: Attach the VNI to the cluster (see Tutorial 14)
ibmcloud ks vni attach baremetal --cluster-id $cluster_id \
  --vni $vni_id --vlan $vlan_id --auto-delete

# Step 6: Verify
ibmcloud is floating-ip ${vm_name}-fip
```

Bind the floating IP before the cluster attachment, because a floating attachment freezes the VNI's properties.

In the VPC that holds the cluster, every step of the pattern ran as written. Step 5 printed `Successfully attached VNI <vni-id> to worker node <worker>`, and `ibmcloud ks vni ls` listed the attachment as floating, on VLAN 333, with the reserved address. Step 6 showed the floating IP `available` with the VNI as its target. A VM on the localnet CUDN with the VNI's MAC took the reserved address by DHCP, and answered `ping` and SSH on the floating IP from a workstation on the internet.
<!-- ev: cluster-vpc-run -->

The VM's only interface was the localnet one, so its default route led to the VPC subnet.

Run in a VPC that does not hold the cluster, steps 1 to 4 and 6 succeed and step 5 fails:

```
FAILED
Error response from server: VNI Attachment and target cluster have different VPC IDs, could not attach. (E8010)
```
<!-- ev: vpc-lab-run -->

The `E8010` error is the rule in [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md#the-zone-matching-rule): the VNI must be in the same VPC as the cluster, but it may be on any subnet in that VPC. The lab VPC used for these commands is a standalone VPC with no cluster, so it cannot pass this check. Build your VM subnets ([11 -- Create VPC address prefixes and subnets for ROVS](11-subnets-and-address-prefixes.md)) inside the same VPC your ROVS cluster lives in, as 14 does.

If you see error `E8010`, compare the VNI's VPC with the cluster's. They must match:

- `ibmcloud is virtual-network-interface $vni_id --output JSON | jq -r '.vpc.name'`
- `ibmcloud ks cluster get --cluster $cluster_id --output json | jq -r '.vpc'` (or the `VPC` field in the non-JSON form)

<!-- ev: vpc-lab-run -->

## Security considerations

- **Floating IPs expose VMs directly to the internet.** The [security group rules](15-security-groups.md) on the VNI decide which ports and source addresses reach the VM, so set them before assigning a floating IP.
- **Reserved IPs alone do not expose anything to the internet.** They are private addresses within the VPC.
- **A floating IP overrides the public gateway** for outbound traffic on the specific VNI it is bound to. Other VNIs on the same subnet still use the public gateway.
- **Unused floating IPs still incur charges.** Release floating IPs you no longer need.

## Troubleshooting

### Cannot create a reserved IP at a specific address

The address may already be reserved or in use. Check existing reserved IPs:

```bash
ibmcloud is subnet-reserved-ips $subnet_name
```

IBM Cloud also reserves 5 addresses per subnet for infrastructure (the first 4 and the last). You cannot use these. Their names are in the listing under Step 2.

### Floating IP shows "Pending"

Floating IPs are usually available within seconds. If the status stays `pending`, check that the target VNI exists and is healthy:

```bash
ibmcloud is floating-ip $fip_name --output JSON | jq '.status'
```

### Cannot delete a reserved IP: "In use"

The reserved IP is bound to a VNI. Deleting a reserved IP that is still bound to a VNI returns:

```
FAILED
Error code: conflict_field
Error message: The specified reserved IP is in use and cannot be deleted
```
<!-- ev: vpc-lab-run -->

Detach the VNI from the cluster and delete it first:

```bash
ibmcloud ks vni ls --cluster-id $cluster_id
ibmcloud ks vni detach --worker <WORKER_ID> --vni <VNI_ID> -f
ibmcloud is virtual-network-interface-delete <VNI_ID>
```

Then delete the reserved IP. If the attachment was made with `--auto-delete`, detaching already removed both.

### VM not reachable through the floating IP

1. Confirm the floating IP is bound to the correct VNI:

   ```bash
   ibmcloud is floating-ip $fip_name --output JSON | jq '.target'
   ```

2. Check that security group rules allow inbound traffic on the required port. See [15 -- Control VM traffic with VPC security groups on ROVS](15-security-groups.md).
3. Confirm the VM is running and listening on the expected port.

## Where these come from

- [About networking for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-about-networking-for-vpc): the infrastructure-reserved addresses that cannot be deleted.
- IBM's known-issue list for floating VNI attachments and IBM's guidance on static VNIs: the two warnings in Step 7.
- [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md): the zone-matching rule, and the run in which the reserved IP outlived an auto-delete VNI.

## Quota

IBM's VPC quotas page lists 40 floating IP addresses per zone ([IBM: Quotas and service limits](https://cloud.ibm.com/docs/vpc?topic=vpc-quotas)).
<!-- ev: fip-quota-ibm -->

## Next steps

With IP addressing planned, create the [VNI and VLAN attachments](14-vni-and-vlan-attachments.md) that connect your VMs to VPC subnets.
