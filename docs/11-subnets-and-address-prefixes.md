# Create VPC address prefixes and subnets for ROVS
<!-- evidence: executed cluster=vpc-lab date=2026-09-11 -->
<!-- ev: page-review-2026-11-03 -->
<!-- style: v1 -->

Create VPC address prefixes and subnets for a ROVS cluster with the IBM Cloud CLI, size them, and check them. Every VNI and VM attaches to a subnet.

The commands ran against `vpc-lab`, an empty VPC in `eu-de` created with zero address prefixes and zero subnets. Address prefixes were created in all three `eu-de` zones, and subnets were carved from them by CIDR and verified. The smallest (`/29`) and largest (`/9`) permitted prefix sizes were tried against the live API. Output blocks with a `$` prompt, or introduced as real output, are captures from `vpc-lab`, with account and user names trimmed and any full CRN's account ID replaced with `<account-id>`. Blocks marked *illustrative* are not captures.
<!-- ev: vpc-lab-run -->

![Diagram: an example single-zone layout with two address prefixes and four subnets inside one VPC.](images/11/address-space-layout.drawio.svg)

[Download the diagram](images/11/address-space-layout.drawio.svg) to edit it in draw.io.

The diagram shows an example layout in one VPC, in the zone `us-south-1`. The address prefix `10.240.0.0/18` holds three subnets: `10.240.0.0/24` named `cluster-nodes`, `10.240.1.0/24` named `vm-workloads-1` and `10.240.2.0/24` named `vm-workloads-2`. A second address prefix, `172.16.250.0/24`, holds one subnet of the same range, `vm-localnet-250`.

## Terms used in this tutorial

- **Address prefix**: a CIDR block assigned to one zone of a VPC. It sets the IP space from which subnets in that zone can be carved.
- **Subnet**: an IP range carved from an address prefix. VNIs, load balancers and VPN gateways attach to it.
- **CIDR** (Classless Inter-Domain Routing): the address-and-length notation for an IP range, such as `172.16.250.0/24`.
- **VNI** (virtual network interface): a VPC network interface that holds an address on a subnet.
- **CUDN** (ClusterUserDefinedNetwork): a network the cluster defines for VMs and pods. A **localnet** CUDN maps to a VLAN on the physical network.
- **Zone**: one of the data-centre divisions of a region, such as `eu-de-1`.

## Before you begin

- Install the IBM Cloud CLI with the `is` (VPC infrastructure) plug-in.
- Have a VPC. These tutorials assume your ROVS cluster's VPC is already provisioned.
- Have permission to create VPC networking resources.

## What address prefixes and subnets are

An address prefix is a CIDR block assigned to one zone of your VPC. It defines the IP address space available for subnets in that zone.

- Each address prefix belongs to exactly one zone, and a zone can have several.
- A prefix must not overlap any other prefix in the same VPC, including one in a different zone. IBM states the constraint VPC-wide, with no zone exemption, in [Configuring address prefixes](https://cloud.ibm.com/docs/vpc?topic=vpc-configuring-address-prefixes). Creating a second prefix in a different zone with the exact CIDR of an existing prefix failed with `Error code: cidr_conflict -- The input cidr ... conflicts with existing vpc range ...`.
- VPC creates default address prefixes when you create a VPC, unless you use `--address-prefix-management manual`.

A subnet is an IP range carved from an address prefix. VNIs, load balancers, VPN gateways and other resources bind to a subnet.

- Each subnet lives in exactly one zone, and its CIDR must fall within an existing address prefix in that zone.
- IBM Cloud reserves 5 IPs from every subnet. Listing them on a live subnet with `ibmcloud is subnet-reserved-ips vm-subnet-1` names all five: `ibm-network-address` (the network address), `ibm-default-gateway`, `ibm-dns-address`, `ibm-reserved-address`, and `ibm-broadcast-address` (the last address). The documentation source is [About networking for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-about-networking-for-vpc).
- A subnet can have a public gateway attached for outbound internet access (see [12 -- Create and attach a public gateway in IBM Cloud VPC](12-public-gateways.md)).
- A subnet's CIDR cannot be changed after creation. You delete and recreate the subnet.
- Every subnet has an associated network ACL (access control list).

An approximate mapping for orientation, not an IBM statement: an address prefix is similar to an IP pool in vCenter or an IP address range on an NSX segment, except that prefixes are scoped to a zone and vCenter IP pools are typically scoped to a cluster. A subnet is similar to a port group on a vDS with a VLAN and an IP range. VPC subnets are zonal, so there is no equivalent of a stretched L2 network across zones.

## Plan the address space

VPC subnets, VNIs and worker nodes are all zonal. A VNI inherits its zone from its subnet and can attach only to a worker in that zone. A VM that uses a localnet VNI therefore cannot live migrate to another zone, because its VNI cannot follow it. Live migration on ROVS is same-zone only.

The layout follows from this: one VM subnet in each zone that has bare metal workers, sized for the VMs in that zone, rather than one flat pool for the VPC. ROVS is available in five regions only: Dallas (`us-south`), Washington DC (`us-east`), Toronto (`ca-tor`), Montreal (`ca-mon`) and Frankfurt (`eu-de`).

A ROVS deployment typically needs at least two types of subnet:

1. A cluster node subnet, where the bare metal workers' primary interfaces live. It carries OpenShift cluster traffic: pod overlay, services and the API server.
2. VM workload subnets, where the VNIs of virtual machines attach. Each CUDN localnet typically maps to its own subnet and VLAN ID.

The diagram at the top of this page shows a layout for a single-zone deployment. Workers already have primary network interfaces on a cluster subnet. VM workloads that use localnet CUDNs get dedicated subnets:

| Subnet | Purpose | Example CIDR |
|---|---|---|
| Cluster node subnet | Primary interfaces for bare metal workers | 10.240.0.0/24 |
| VM subnet 1 | Localnet CUDN for web-tier VMs | 172.16.250.0/24 |
| VM subnet 2 | Localnet CUDN for database-tier VMs | 172.16.251.0/24 |

Table: Example subnets for a cluster and its VMs

Separate subnets keep VM traffic apart from cluster management traffic and allow different security groups and public gateway settings for each.

### Subnet sizes

IBM Cloud reserves 5 addresses per subnet, so a subnet of N addresses has N minus 5 usable.

| Subnet CIDR | Total IPs | Usable IPs | Typical use |
|---|---|---|---|
| /29 | 8 | 3 | Smallest permitted |
| /28 | 16 | 11 | Small test, a handful of VMs |
| /24 | 256 | 251 | Standard workload subnet |
| /20 | 4,096 | 4,091 | Large-scale VM deployment |
| /18 | 16,384 | 16,379 | The size of IBM's default per-zone prefix |
| /9 | 8,388,608 | 8,388,603 | Largest permitted |

Table: Subnet sizes and usable addresses

A `/29` prefix and a `/29` subnet inside it both created successfully. The subnet came back `Address available 3` and `Address total 8`. A `/28` subnet came back `11` and `16`, and a `/24` subnet came back `251` and `256`. The `/20` and `/18` rows were not created as subnets. The `/9` row was created as an address prefix only. A `/9` prefix succeeded, and a `/8` prefix, one bit larger, was rejected with `Error code: out_of_range -- Provided CIDR is outside allowed range of 9-29`. A `/30` prefix, one bit smaller than the smallest row, was rejected with the same message.
<!-- ev: subnet-size-rows -->

The `/18` size is a default, not a ceiling. IBM's VPC API states that "the prefix length of the address prefix's CIDR must be between `/9` (8,388,608 addresses) and `/29` (8 addresses)", and the same range applies to subnets: "Provision subnets of any size, as small as `/29` and up to `/9` from any IP address space." The `/18` comes from IBM's default address prefixes, the `10.240.0.0/18`-style prefix created for each zone when you accept "Create a default prefix for each zone". An earlier version of this table described `/18` as the maximum for a single prefix, which is wrong. The quota that limits going wide is 25 address prefixes per VPC.

Sources: [About subnets for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-about-subnets-vpc), [Configuring address prefixes](https://cloud.ibm.com/docs/vpc?topic=vpc-configuring-address-prefixes), [VPC quotas](https://cloud.ibm.com/docs/vpc?topic=vpc-quotas).

## Reserved ranges and VM subnets in 172.16.x

The example VM subnets sit in `172.16.x`, and `172.16.0.0/16` is on IBM's prohibited list. IBM states, from [Configuring VPC subnets](https://cloud.ibm.com/docs/openshift?topic=openshift-vpc-subnets): "The `172.16.0.0/16`, `172.18.0.0/16`, `172.19.0.0/16`, and `172.20.0.0/16` ranges are prohibited." A cluster create with `--pod-subnet 172.18.0.0/17` was rejected with `Invalid range for pod subnet CIDR. This range is reserved internally. (E0174)`.
<!-- ev: pod-subnet-range -->

See [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md#step-2-prepare-the-vpc-and-subnets) for the full permitted list, and the [reserved CIDR ranges](04-ordering-a-rovs-cluster.md#reserved-cidr-ranges).

IBM's page lists the four ranges among the limitations of VPC subnets for clusters, and again when it tells you to create a cluster subnet; it does not say the rule is limited to pod and service subnets. This page's reading is narrower, and it rests on a test, not on an IBM statement: the example rows are secondary VM subnets, and no worker node is created into them. On a live 4.21.27 ROVS cluster, the internal ranges in use are `172.17.0.0/17` (pods) and `172.21.0.0/16` (services). A working localnet VM subnet at `172.16.48.0/24` carries live VNI attachments on VLAN 221 while the workers sit on `10.243.x`.

The cluster node subnet row must still avoid all four ranges. A new estate can pick VM subnets outside them at no cost: [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md) uses `10.240.x`.

## Step 1: Set variables

```bash
region="us-south"
resource_group="my-rov-rg"
vpc_name="my-rov-vpc"

ibmcloud target -r $region
ibmcloud target -g $resource_group
```

The commands on this page use `region="eu-de"`, `resource_group="vpc-lab-rg"` and `vpc_name="vpc-lab"`. Substitute those, or your own, for the values in the variables block.

## Step 2: List the address prefixes

List the prefixes in your VPC:

```bash
ibmcloud is vpc-address-prefixes $vpc_name
```

On a VPC created with default address prefix management (automatic per-zone prefixes), the output lists a prefix for each zone. This is an illustrative example:

```
ID                                          Name             CIDR Block       Zone         Has Subnets   Is Default   Created
a1b2c3d4-5678-90ab-cdef-1234567890ab   default-prefix   10.240.0.0/18    us-south-1   true          true         2025-01-15T10:00:00+00:00
```

`vpc-lab` was created with zero prefixes. Its real output, before any prefix was created, is:

```
$ ibmcloud is vpc-address-prefixes vpc-lab
No address prefixes were found.
```

To describe one prefix, use the real name of a prefix you created. A placeholder name such as `default-prefix` is only an example, not a name the API assigns. Describing a prefix that does not exist fails:

```
$ ibmcloud is vpc-address-prefix vpc-lab default-prefix
FAILED
Error code: not_found
Error message: Address Prefix not found
Error target name: id, type: parameter
Error target value: default-prefix
```

Describe a prefix that exists:

```bash
ibmcloud is vpc-address-prefix $vpc_name vm-prefix-1   # or whatever you named it
```

## Step 3: Create an address prefix

Add an address prefix for VM workloads:

```bash
prefix_name="vm-prefix-1"
zone="us-south-1"
prefix_cidr="172.16.250.0/24"

ibmcloud is vpc-address-prefix-create \
  $prefix_name \
  $vpc_name \
  $zone \
  $prefix_cidr
```

The parameters:

- **Name** (`$prefix_name`): a human-readable name for the prefix.
- **VPC** (`$vpc_name`): the VPC to add the prefix to.
- **Zone** (`$zone`): the zone the prefix applies to.
- **CIDR** (`$prefix_cidr`): the IP range.

For a multi-zone ROVS cluster, create a prefix in each zone:

```bash
ibmcloud is vpc-address-prefix-create vm-prefix-z1 $vpc_name us-south-1 172.16.1.0/24
ibmcloud is vpc-address-prefix-create vm-prefix-z2 $vpc_name us-south-2 172.16.2.0/24
ibmcloud is vpc-address-prefix-create vm-prefix-z3 $vpc_name us-south-3 172.16.3.0/24
```

Different CIDRs per zone make it clear which zone a VM IP belongs to when you route and troubleshoot.

## Step 4: Create a subnet

Create a subnet within the prefix:

```bash
subnet_name="my-rov-vm-01"

ibmcloud is subnet-create \
  $subnet_name \
  $vpc_name \
  --zone us-south-1 \
  --ipv4-cidr-block 172.16.250.0/24
```

The parameters:

- **Name** (`$subnet_name`): a human-readable name.
- **VPC** (`$vpc_name`): the VPC the subnet belongs to.
- **--zone**: the zone for the subnet. It must match the address prefix's zone.
- **--ipv4-cidr-block**: the CIDR range. It must fall within an existing address prefix in the same zone. A CIDR with no matching prefix makes the command fail (see [Troubleshooting](#troubleshooting)).

You can instead give the total number of addresses:

```bash
ibmcloud is subnet-create \
  my-rov-vm-02 \
  $vpc_name \
  --zone us-south-1 \
  --ipv4-address-count 256
```

This carves a `/24` from an available address prefix in that zone. In the runs on `vpc-lab`, the option allocated only from a prefix marked default for its zone. Run against `vpc-lab` with `--ipv4-address-count` of 8, 16 and 256, in a zone with a wholly free `/24` address prefix created earlier on this page, the command failed every time, whatever the free space:

```
$ ibmcloud is subnet-create my-rov-vm-02 vpc-lab --zone eu-de-1 --ipv4-address-count 256
FAILED
Error code: bad_field
Error message: Cannot allocate subnet space - No matching address pool in zone
```

Marking a prefix in that zone `--default true` on `vpc-address-prefix-create` made the identical command succeed immediately. So did the zone's automatic default prefix, which was `is_default: true` from the start. The address prefixes on this page were created without `--default true`, as for a dedicated VM-workload prefix beside a cluster's existing default one. Use `--ipv4-cidr-block` unless the prefix you are carving from is the zone's default.
<!-- ev: address-count-default-prefix -->

## Step 5: Attach a public gateway (optional)

VMs on the subnet that need outbound internet access need a public gateway. See [12 -- Create and attach a public gateway in IBM Cloud VPC](12-public-gateways.md) for details.

```bash
ibmcloud is subnet-update $subnet_name --pgw my-public-gw
```

## Step 6: Run the prefix and subnet steps together

This sequence creates an address prefix and a subnet for ROVS VMs:

```bash
# Variables
vpc_name="my-rov-vpc"
zone="us-south-1"
prefix_name="vm-prefix-1"
subnet_name="vm-subnet-1"
cidr="172.16.250.0/24"

# Step 1: Create the address prefix
ibmcloud is vpc-address-prefix-create $prefix_name $vpc_name $zone $cidr

# Step 2: Create the subnet within that prefix
ibmcloud is subnet-create $subnet_name $vpc_name \
  --zone $zone \
  --ipv4-cidr-block $cidr

# Step 3: Verify
ibmcloud is vpc-address-prefixes $vpc_name
ibmcloud is subnet $subnet_name
```

Run as shown, with `eu-de-1` substituted for `us-south-1` and `vpc-lab` for `my-rov-vpc`, all three steps succeeded on the first try. The subnet came back with `Address available 251` and `Address total 256`, matching the sizing table.

For a multi-zone deployment, create a prefix and a subnet in each zone that has bare metal workers:

```bash
# Zone 1
ibmcloud is vpc-address-prefix-create vm-prefix-z1 $vpc_name us-south-1 172.16.250.0/24
ibmcloud is subnet-create vm-subnet-z1 $vpc_name --zone us-south-1 --ipv4-cidr-block 172.16.250.0/24

# Zone 2
ibmcloud is vpc-address-prefix-create vm-prefix-z2 $vpc_name us-south-2 172.16.251.0/24
ibmcloud is subnet-create vm-subnet-z2 $vpc_name --zone us-south-2 --ipv4-cidr-block 172.16.251.0/24

# Zone 3
ibmcloud is vpc-address-prefix-create vm-prefix-z3 $vpc_name us-south-3 172.16.252.0/24
ibmcloud is subnet-create vm-subnet-z3 $vpc_name --zone us-south-3 --ipv4-cidr-block 172.16.252.0/24
```

Run against `vpc-lab` across its three zones (`eu-de-1`, `eu-de-2`, `eu-de-3`), all six commands succeeded. They produced `vm-prefix-1` and `vm-subnet-1` in `eu-de-1`, `vm-prefix-z2` and `vm-subnet-z2` in `eu-de-2`, and `vm-prefix-z3` and `vm-subnet-z3` in `eu-de-3`. Each subnet was `172.16.25x.0/24` with 251 addresses available of 256. These three pairs were left in place in `vpc-lab` for later tutorials.

## Step 7: Verify

List the subnets:

```bash
ibmcloud is subnets --vpc $vpc_name
```

Get the details of one subnet:

```bash
ibmcloud is subnet $subnet_name
```

The output shows the subnet's CIDR, zone, available IP count, attached public gateway, network ACL and other metadata.

Each VPC subnet reserves 5 IPs for infrastructure use, so a `/24` provides 251 usable IPs. Read the usage as you add VMs:

```bash
ibmcloud is subnet $subnet_name --output JSON | jq '{available_ipv4_address_count, total_ipv4_address_count}'
```

Confirm the subnet falls within the expected address prefix:

```bash
ibmcloud is vpc-address-prefixes $vpc_name --output JSON | \
  jq -r '.[] | "\(.name) \(.zone.name) \(.cidr)"'

ibmcloud is subnets --vpc $vpc_name --output JSON | \
  jq -r '.[] | "\(.name) \(.zone.name) \(.ipv4_cidr_block)"'
```

These four verification commands returned what this page describes when run against `vpc-lab`.

## Naming conventions

A pattern for names that stays readable as the environment grows:

```
{cluster_name}-{purpose}-{zone_suffix}

Examples:
  my-rov-nodes-z1        (cluster node subnet in zone 1)
  my-rov-vm-01           (first VM workload subnet)
  my-rov-vm-localnet-250 (localnet subnet for VLAN 250)
```

Including the VLAN ID in the subnet name, when there is one, matches subnets to their CUDN localnet configurations (see [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md)).

## Troubleshooting

### CIDR does not fall within any address prefix

The subnet CIDR does not match any address prefix in the target zone. This is the real error, reproduced against `vpc-lab` with a CIDR that had no matching prefix in that zone:

```
FAILED
Error code: subnet_not_in_address_prefix
Error message: The specified CIDR does not fit in any of the address prefixes in the specified VPC.

Call 'GET /vpcs/{vpc_id}/address_prefixes' to list the address prefixes for the VPC. Make sure the
subnet's cidr is a subset of the cidr of one of the address prefixes.
```

List the address prefixes, and match both the CIDR and the zone to an existing prefix:

```bash
ibmcloud is vpc-address-prefixes $vpc_name
```

### CIDR conflicts with existing subnet

Two subnets in the same VPC cannot have overlapping CIDRs. This is the real error, reproduced by creating a subnet whose CIDR overlapped an existing one on `vpc-lab`:

```
FAILED
Error code: cidr_conflict
Error message: Subnet CIDR 172.16.250.0/25 conflicts with existing subnet: <subnet-id>
```

List existing subnets to find the conflict:

```bash
ibmcloud is subnets --vpc $vpc_name
```

### Subnet cannot be deleted

A subnet cannot be deleted while resources are attached to it: VNIs, load balancers, reserved IPs and others. Remove the attached resources, then delete the subnet:

```bash
# Check what reserved IPs exist on the subnet
ibmcloud is subnet-reserved-ips $subnet_name

# Delete the subnet (only after all resources are removed)
ibmcloud is subnet-delete $subnet_name
```

### Running out of IPs

When `available_ipv4_address_count` is low, you need a second subnet. Create a new address prefix and subnet with a larger CIDR, or create another subnet alongside the existing one.

## Other limits IBM documents

IBM's Transit Gateway planning page says: *"To ensure successful connectivity with the classic infrastructure, don't use prefixes in your VPCs that overlap with the `10.0.0.0/14`, `10.200.0.0/14`, `10.198.0.0/15`, and `10.254.0.0/16` blocks."* ([IBM: Planning for IBM Cloud Transit Gateway](https://cloud.ibm.com/docs/transit-gateway?topic=transit-gateway-helpful-tips)).
<!-- ev: tgw-classic-blocks -->

## Where these come from

- [Configuring address prefixes](https://cloud.ibm.com/docs/vpc?topic=vpc-configuring-address-prefixes)
- [About networking for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-about-networking-for-vpc)
- [About subnets for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-about-subnets-vpc)
- [VPC quotas](https://cloud.ibm.com/docs/vpc?topic=vpc-quotas)
- [Configuring VPC subnets](https://cloud.ibm.com/docs/openshift?topic=openshift-vpc-subnets)
- [IBM: Planning for IBM Cloud Transit Gateway](https://cloud.ibm.com/docs/transit-gateway?topic=transit-gateway-helpful-tips)

## Next steps

[12 -- Create and attach a public gateway in IBM Cloud VPC](12-public-gateways.md) configures outbound internet access for the VM subnets.
