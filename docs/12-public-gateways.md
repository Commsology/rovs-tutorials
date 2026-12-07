# Create and attach a public gateway in IBM Cloud VPC
<!-- evidence: executed cluster=vpc-lab date=2026-09-11 -->
<!-- style: v1 -->

Create a VPC public gateway, attach it to a subnet, check it and detach it, so VMs on that subnet reach the internet without individual public IPs.

![Diagram: a public gateway in one zone gives the VNIs on a subnet outbound access to the internet, and a VNI with a floating IP uses the floating IP instead.](images/12/public-gateway-path.drawio.svg)

[Download the diagram](images/12/public-gateway-path.drawio.svg) to edit it in draw.io.

The diagram shows the VPC `vpc-lab` and its zone `eu-de-1`. The subnet `vm-subnet-1` holds two VNIs of VMs. Outbound traffic from the VNI with no floating IP goes to the public gateway `vm-pgw-z1`, which rewrites the source address to its SNAT IP `203.0.113.10`. The gateway and the internet are joined by a two-way arrow: connections that start inside the subnet, and their return traffic. Unsolicited inbound traffic from the internet is blocked. Outbound traffic from the VNI with a floating IP goes to the internet with the floating IP as its source.

## Terms used in this tutorial

- **Public gateway**: a VPC resource that gives all resources on a subnet outbound internet access. It has one public IP address.
- **SNAT** (Source Network Address Translation): the rewriting of the source address of outbound traffic to the gateway's public IP address.
- **VNI** (virtual network interface): a VPC network interface that holds an address on a subnet. VMs on ROVS use VNIs.
- **Floating IP**: a public IP address mapped to one VNI.
- **CRN** (Cloud Resource Name): the unique identifier of an IBM Cloud resource.

## What public gateways do

A public gateway provides SNAT for outbound internet traffic. When it is attached to a subnet, all resources on that subnet can start connections to the internet. Return traffic for those connections is allowed back in. Unsolicited inbound traffic from the internet is blocked.

Key characteristics:

- **Outbound only.** A public gateway does not allow inbound connections from the internet.
- **Subnet-level attachment.** You attach a public gateway to a subnet, and every resource on that subnet gets outbound internet access.
- **One per zone per VPC.** IBM: *"Only one public gateway per zone is allowed in a VPC, but that public gateway can be attached to multiple subnets in the zone."* ([IBM: About public gateways](https://cloud.ibm.com/docs/vpc?topic=vpc-about-public-gateways)). A second create in a zone that already had a gateway failed with `over_quota` (the error is shown under [Troubleshooting](#troubleshooting)).
- **SNAT IP.** The gateway has a public IP address. All outbound traffic from attached subnets appears to come from it.

IBM's ROVS limitations page says: *"Outbound traffic protection is disabled and cannot be enabled"* ([IBM: OpenShift Virtualization Service limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations)). IBM's general VPC cluster page documents a command to enable it on standard clusters ([IBM: Allowing outbound traffic](https://cloud.ibm.com/docs/openshift?topic=openshift-sbd-allow-outbound)); ROVS does not support it. With it disabled, the public gateway, or a Transit Gateway or Direct Link path, decides whether a VM subnet can reach the internet. Whatever egress restriction that would have given you on a standard cluster is not available here. NetworkPolicy egress rules and VPC security groups are the only egress controls.

In VMware on IBM Cloud, the closest equivalent is a NAT gateway on the NSX Edge router, or an edge services gateway (ESG) providing SNAT. This is an approximate mapping for orientation, not an IBM statement. VPC public gateways are zone-scoped and limited to one per zone in a VPC. In NSX you could configure several NAT gateways per edge cluster.

Common reasons for ROVS VMs to need one:

- **Package updates.** VMs that run `yum update` or `apt-get upgrade`, or pull container images from public registries.
- **External API access.** VMs that call external services such as monitoring endpoints, cloud APIs and SaaS webhooks.
- **Egress-only workloads.** VMs that start outbound connections and do not need to be reachable from the internet.

A VM that must be reachable from the internet needs a [floating IP](13-reserved-and-floating-ips.md) or a [VPC load balancer](16-vpc-load-balancers.md). A public gateway can be combined with floating IPs: the gateway for general outbound traffic, floating IPs for specific inbound targets.

## Before you begin

- Install the IBM Cloud CLI with the `is` (VPC infrastructure) plug-in.
- Have a VPC and at least one subnet. See [11 -- Create VPC address prefixes and subnets for ROVS](11-subnets-and-address-prefixes.md). The commands use `vm-subnet-1`, the subnet from that chapter; use it or substitute your own.

Output blocks shown with a `$` prompt are real output, with account and user names trimmed and the account ID in any CRN replaced with `<account-id>`.
<!-- ev: run-on-vpc-lab -->

## Step 1: Create a public gateway

Create the gateway in the zone of your VM subnet:

```bash
vpc_name="my-rov-vpc"
zone="us-south-1"
pgw_name="vm-pgw-z1"

ibmcloud is public-gateway-create $pgw_name $vpc_name $zone
```

The following output was captured creating `vm-pgw-z1` in `vpc-lab`, zone `eu-de-1`:

```
$ ibmcloud is public-gateway-create vm-pgw-z1 vpc-lab eu-de-1
Creating public gateway vm-pgw-z1 in resource group vpc-lab-rg...

ID               r010-00000003-0000-4000-8000-000000000003
Name             vm-pgw-z1
CRN              crn:v1:bluemix:public:is:eu-de-1:a/<account-id>::public-gateway:r010-00000003-0000-4000-8000-000000000003
Status           available
Zone             eu-de-1
Created          2026-09-11T14:15:20+01:00
Floating IP      ID                                          Name        Address
                 r010-00000004-0000-4000-8000-000000000004   vm-pgw-z1   203.0.113.10

VPC              ID                                          Name
                 r010-00000005-0000-4000-8000-000000000005   vpc-lab

Resource group   ID                                 Name
                 0123456789abcdef0123456789abcdef   vpc-lab-rg
```

The header line shows the resource group. The table includes a `CRN` row. The floating IP address in the table is the SNAT IP that all outbound traffic from attached subnets appears to come from.

## Step 2: List the public gateways

```bash
ibmcloud is public-gateways
```

## Step 3: Describe a public gateway

```bash
ibmcloud is public-gateway $pgw_name
```

## Step 4: Attach the public gateway to a subnet

Creating the gateway does not enable internet access. Attach it to one or more subnets:

```bash
subnet_name="vm-subnet-1"

ibmcloud is subnet-update $subnet_name --pgw $pgw_name
```

After this, every VNI on `vm-subnet-1`, including VNIs created for ROVS VMs, has outbound internet access. The command succeeded, and the subnet's `Public Gateway` field showed `vm-pgw-z1` immediately.

## Step 5: Verify the attachment

```bash
ibmcloud is subnet $subnet_name --output JSON | jq '.public_gateway.name'
```

The command returns the name of the attached gateway. In the lab it returned `"vm-pgw-z1"`.

## Step 6: Detach the public gateway

To remove outbound internet access from a subnet:

```bash
ibmcloud is subnet-public-gateway-detach $subnet_name    # add -f to skip the prompt
```

With `-f`, the command returned `OK / Public gateway is detached.`, and a follow-up `jq '.public_gateway'` check returned `null`.

There is no empty-string form of `--pgw`. `ibmcloud is subnet-update $subnet_name --pgw ""` does not detach the gateway. An empty value is not counted as a flag, so the command fails before it reaches the API:

```
FAILED
Incorrect Usage: Please pass at least one of the flags
```

Detaching has its own subcommand, shown above. See the [VPC CLI reference](https://cloud.ibm.com/docs/cli?topic=cli-vpc-reference).

## Complete example

Create a public gateway, attach it to a VM subnet and verify it:

```bash
# Variables
vpc_name="my-rov-vpc"
zone="us-south-1"
pgw_name="vm-pgw-z1"
subnet_name="vm-subnet-1"

# Step 1: Create the public gateway
ibmcloud is public-gateway-create $pgw_name $vpc_name $zone

# Step 2: Attach it to the VM subnet
ibmcloud is subnet-update $subnet_name --pgw $pgw_name

# Step 3: Verify
ibmcloud is subnet $subnet_name --output JSON | jq '.public_gateway.name'
```

## Multi-zone considerations

A public gateway is zone-scoped, limited to one per zone in a VPC (see [What public gateways do](#what-public-gateways-do)). A VPC with VM subnets in several zones needs a separate gateway for each zone. Repeat Steps 1 and 4 in each zone.

## Interaction with floating IPs

If a VNI has a floating IP and is on a subnet with a public gateway, the floating IP takes precedence for that VNI. Outbound traffic from that VNI uses the floating IP as its source, not the gateway. Other VNIs on the same subnet that have no floating IP continue to use the gateway.

See [13 -- Reserve private IPs and floating IPs for ROVS VMs](13-reserved-and-floating-ips.md) for more on floating IPs.

## Troubleshooting

### VMs cannot reach the internet

Check these in order:

1. Confirm the gateway is attached to the correct subnet. A result of `null` means no gateway is attached.

   ```bash
   ibmcloud is subnet $subnet_name --output JSON | jq '.public_gateway'
   ```

2. Confirm the gateway status is `available`.

   ```bash
   ibmcloud is public-gateway $pgw_name --output JSON | jq '.status'
   ```

3. Check that the security group rules on the VNI allow outbound traffic. See [15 -- Control VM traffic with VPC security groups on ROVS](15-security-groups.md).

### Public gateway limit reached

IBM allows one public gateway per zone in a VPC. The following error was returned when a second gateway was created in a zone that already had one:

```
FAILED
Error code: over_quota
Error message: Creating a new public gateway will put the user over quota. Allocated: 1, Requested: 1, Quota: 1
```

A gateway that already exists in the zone can be attached to additional subnets.

## Public gateways on worker subnets

IBM says a public gateway is needed on each subnet that worker nodes are deployed to, so that console pods can make a secure connection over the public service endpoint, and that one is not required for inbound traffic to `LoadBalancer` services or ALBs ([IBM: Configuring VPC subnets](https://cloud.ibm.com/docs/openshift?topic=openshift-vpc-subnets)). This page covers VM subnets only.
<!-- ev: pgw-worker-subnets -->

## Where these come from

- [IBM: About public gateways](https://cloud.ibm.com/docs/vpc?topic=vpc-about-public-gateways)
- [IBM: OpenShift Virtualization Service limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations)
- [IBM: Allowing outbound traffic](https://cloud.ibm.com/docs/openshift?topic=openshift-sbd-allow-outbound)
- [VPC CLI reference](https://cloud.ibm.com/docs/cli?topic=cli-vpc-reference)
- [IBM: Configuring VPC subnets](https://cloud.ibm.com/docs/openshift?topic=openshift-vpc-subnets)

## Next steps

To give individual VMs inbound connectivity from the internet, see [13 -- Reserve private IPs and floating IPs for ROVS VMs](13-reserved-and-floating-ips.md).
