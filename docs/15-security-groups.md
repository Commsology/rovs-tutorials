# Control VM traffic with VPC security groups on ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-10-19 -->
<!-- style: v1 danger=2 reason="an empty security group drops all of a VM's traffic; detaching a floating VNI to change its groups interrupts the VM's network" -->

Create a VPC security group, add rules, attach it to a VNI, and see what it does not filter, including traffic between VMs on the same ROVS worker.

![Diagram: a server whose VNI has a security group with no inbound rule, a client on the server's worker whose traffic succeeds, and a client on another worker whose traffic is blocked.](images/15/same-worker-bypass.drawio.svg)

[Download the diagram](images/15/same-worker-bypass.drawio.svg) to edit it in draw.io.

The diagram shows three Fedora VMs on one localnet network, VLAN 315, on the VPC subnet `10.250.1.0/26`. Each VM has its own VNI, pinned to a worker. The server's VNI has a security group with no inbound rule. `client1`, at `10.250.1.21`, runs on the server's worker, Worker A. Its ping and HTTP requests are switched in OVS, never reach the VPC fabric and succeed. `client2` runs on another worker, Worker B. Its ping and HTTP requests cross the VPC fabric and are blocked. Both clients' security groups allow all traffic.

## Terms used in this tutorial

- **Security group**: a stateful L4 firewall in a VPC. It is attached to VNIs and controls inbound and outbound traffic at the network interface level.
- **VNI** (virtual network interface): a VPC network interface that holds an address on a subnet and its security groups.
- **L4**: layer 4 of the network model. A rule matches on IP addresses and ports.
- **Stateful**: return traffic for an allowed connection is allowed without a rule of its own.
- **NSX DFW** (NSX Distributed Firewall): the VMware firewall that this tutorial compares security groups with.
- **Network ACL** (access control list): a firewall attached at the subnet level. It supports allow and deny rules.
- **OVS** (Open vSwitch): the virtual switch on each worker.
- **Floating attachment**: a VNI attached to the cluster with `--cluster-id`. It is cluster-scoped and not tied to one worker.
- **Static VNI**: one of the two VNIs that IBM manages on each bare metal worker.
- **Localnet**: a secondary network type that maps a network to a VLAN on the physical network. A **CUDN** (ClusterUserDefinedNetwork) is a network the cluster defines for VMs and pods.
- **NetworkPolicy**, **MultiNetworkPolicy**, **AdminNetworkPolicy**, **EgressFirewall**: Kubernetes and OpenShift objects that filter traffic inside the cluster. [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md) covers them.

## Before you begin

- Install the IBM Cloud CLI with the `is` (VPC infrastructure) plugin.
- Have an existing VPC.
- Understand VNIs and VLAN attachments. See [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md).

## What security groups are

A VPC security group is a set of stateful firewall rules that control inbound and outbound traffic at the network interface level. Each rule specifies:

- **Direction**: inbound or outbound.
- **Protocol**: `tcp`, `udp`, `icmp`, `icmp_tcp_udp` or `any`. IBM has added `ah`, `gre`,
  `ip_in_ip`, `l2tp`, `rsvp`, `sctp`, `vrrp` and `number_<N>`, but warns those newer values *"can
  break your existing Kubernetes and OpenShift clusters"*. On a ROVS cluster, stay on
  TCP, UDP, ICMP and `any`. Sources:
  [VPC CLI reference](https://cloud.ibm.com/docs/cli?topic=cli-vpc-reference) and
  [the 2025-12-09 rule migration notice](https://cloud.ibm.com/docs/vpc?topic=vpc-2025-12-09-migration-security-group-network-acl-rules).
- **Port range**: for TCP and UDP, the destination port or port range.
- **Source or destination**: a CIDR block, another security group, or any (0.0.0.0/0).

Security groups are stateful. If you allow inbound TCP traffic on port 443, the return traffic for established connections is allowed without an explicit outbound rule.

### How security groups compare with VMware

VPC security groups are similar to NSX Distributed Firewall (DFW) rules, with differences. This comparison is an approximate mapping for orientation, not an IBM statement.

| Feature | NSX DFW | VPC Security Groups |
|---|---|---|
| Layer | L2-L7 | L4 only (IP + port) |
| Attachment point | VM vNIC, distributed across all hosts | VNI (VPC network interface) |
| Stateful | Yes | Yes |
| L7 inspection | Yes (App-ID, URL filtering) | No |
| Micro-segmentation | Full fabric-level enforcement | Per-VNI enforcement |

Table: NSX DFW compared with VPC security groups

The biggest difference is scope. NSX DFW rules are enforced everywhere in the fabric, while VPC security groups operate at the VNI level. See [Limitations](#limitations) for the implications.

### The default security group

Every VPC has a default security group. If you do not specify a security group when creating a VNI, the default security group is applied. The default security group's initial rules are:

- **Inbound:** `inbound-icmp-tcp-udp-from-this-security-group` allows inbound **ICMP, TCP and
  UDP** from any member of this security group.
- **Outbound:** `outbound-icmp-tcp-udp` allows outbound **ICMP, TCP and UDP** to any destination.

These rules cover three protocols, not "all traffic". GRE,
ESP, AH, SCTP and VRRP are not permitted by them. If you are carrying a tunnelled or clustering
protocol between VMs, add an explicit rule. Source:
[Updating the default security group](https://cloud.ibm.com/docs/vpc?topic=vpc-updating-the-default-security-group).

VMs in the default security group can talk to each other freely and can reach any destination. External inbound traffic is blocked unless another rule permits it.

### The default names you did not choose

IBM generates a four-word name for the default security group. For example: `pencil-quicken-entertain-elope`, `unequaled-numerate-legend-sandbox` and `habitant-wincing-figure-tanning`. The default **network ACL** and the default **routing table** got names of the same kind: `helium-encircle-coherent-factor` and `mute-snowflake-renderer-entrench`.
<!-- ev: default-sg-names -->

Each VPC has three unnamed objects, and none of the names says which VPC it belongs to.

`ibmcloud is vpc-create` has no flag for any of the three. The Terraform provider does. In the `IBM-Cloud/ibm` v2.6.1 schema, all three are optional arguments on `ibm_is_vpc`:

```hcl
resource "ibm_is_vpc" "main" {
  name                        = "my-vpc"
  default_security_group_name = "my-vpc-default-sg"
  default_network_acl_name    = "my-vpc-default-acl"
  default_routing_table_name  = "my-vpc-default-egress"
}
```

If the VPC already exists, all three can be renamed afterwards with `ibmcloud is
security-group-update`, `network-acl-update` and `vpc-routing-table-update`. Renaming them
changes nothing about their behaviour.

## Step 1: Create a security group

Create the group in your VPC:

```bash
vpc_name="my-vpc"
sg_name="vm-web-sg"

ibmcloud is security-group-create $sg_name $vpc_name \
  --resource-group-name default
```

## Step 2: Add rules

A new group has no rules. Add the rules the VMs need.

### Allow inbound SSH (TCP 22)

```bash
ibmcloud is security-group-rule-add $sg_name inbound tcp \
  --port-min 22 --port-max 22 \
  --remote 10.0.0.0/8
```

This allows SSH access from any `10.0.0.0/8` address (typical for VPC internal traffic).

### Allow inbound HTTPS (TCP 443)

```bash
ibmcloud is security-group-rule-add $sg_name inbound tcp \
  --port-min 443 --port-max 443 \
  --remote 0.0.0.0/0
```

This allows HTTPS from anywhere. It suits a VM that has a floating IP or sits behind a load balancer.

### Allow inbound ICMP (ping)

```bash
ibmcloud is security-group-rule-add $sg_name inbound icmp \
  --icmp-type 8 --icmp-code 0 \
  --remote 0.0.0.0/0
```

### Allow all outbound

```bash
ibmcloud is security-group-rule-add $sg_name outbound any
```

### Allow inbound from another security group

```bash
app_sg_name="vm-app-sg"

ibmcloud is security-group-rule-add $sg_name inbound tcp \
  --port-min 3306 --port-max 3306 \
  --remote $app_sg_name
```

This allows MySQL traffic from VMs in the `vm-app-sg` security group. It suits tiered architectures.

## Step 3: List the rules

```bash
ibmcloud is security-group-rules $sg_name
```

Example output:

```
ID                                          Direction   Protocol   Remote          Port Min   Port Max
r1a2b3c4-5678-90ab-cdef-111111111111   inbound     tcp        10.0.0.0/8      22         22
r2b3c4d5-6789-01ab-cdef-222222222222   inbound     tcp        0.0.0.0/0       443        443
r3c4d5e6-7890-12ab-cdef-333333333333   inbound     icmp       0.0.0.0/0       -          -
r4d5e6f7-8901-23ab-cdef-444444444444   outbound    all        0.0.0.0/0       -          -
```

## Step 4: Delete a rule

```bash
rule_id="r1a2b3c4-5678-90ab-cdef-111111111111"
ibmcloud is security-group-rule-delete $sg_name $rule_id
```

## Step 5: Assign security groups to a VNI

Security groups are assigned when you **create the VNI**, with `--sgs`. The command that attaches the VNI to the cluster takes no security group flag at all (see [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md)):

```bash
# --rip takes the reserved IP's ID and must NOT be combined with --subnet.
# Established on the localnet chain in Tutorials 14, 31 and 60 -- not re-tested here.
# IBM's own CLI example shows the two together; it was rejected on test (9 Sep 2026).
# the subnet is inferred from the reserved IP. See Tutorial 14.
rip_id=$(ibmcloud is subnet-reserved-ips $vm_subnet_name --output JSON \
  | jq -r --arg n "${vm_name}-rip" '.[] | select(.name==$n) | .id')

ibmcloud is virtual-network-interface-create \
  --name ${vm_name}-vni \
  --vpc $vpc_name \
  --rip $rip_id \
  --sgs $sg_name \
  --auto-delete false
```

!!! danger "A new security group has no rules, and denies everything"
    `ibmcloud is security-group-create` creates an **empty** security group, and a VNI carrying it drops all traffic in both directions. A VM behind it boots, takes the right address, and cannot ping its own subnet gateway. Confirm the group has rules before you bind it to a VNI:

    ```bash
    ibmcloud is security-group-rules $sg_name    # "No rules were found." is the warning sign
    ```

You can specify multiple security groups as a comma-separated list of names or IDs:

```bash
--sgs "vm-web-sg,vm-mgmt-sg"
```

The effective rules are the union of all attached security groups. A target can carry at most
**five** user-created security groups. The default security group does not count towards that
limit ([VPC quotas](https://cloud.ibm.com/docs/vpc?topic=vpc-quotas)).

## Step 6: Change the security groups on an existing VNI

To add or remove security groups on a VNI that is unattached, or pinned to a worker with `--worker`:

```bash
vni_id="a1b2c3d4-5678-90ab-cdef-1234567890ab"

ibmcloud is security-group-target-add $sg_name $vni_id --trt virtual_network_interface

# and to remove one
ibmcloud is security-group-target-remove $old_sg_name $vni_id --trt virtual_network_interface
```

On a VNI pinned to a worker with a VM using it, a VM on another worker reached the VM within 15 seconds after `security-group-target-add` of an open group. After `security-group-target-remove`, it was blocked again within 15 seconds. The VM kept running throughout.
<!-- ev: sg-target-add-remove -->

### Security groups are changed from the group's side

`ibmcloud is virtual-network-interface-update` has **no** security-group option. It takes only
`--name`, `--allow-ip-spoofing`, `--auto-delete`, `--enable-infrastructure-nat` and
`--protocol-state-filtering-mode`.
<!-- ev: sources-and-cli-versions -->

You attach the *target to the group*, not the group to the target. See
[Adding a security group to a VNI](https://cloud.ibm.com/docs/vpc?topic=vpc-vni-add-sg) and the
[VPC CLI reference](https://cloud.ibm.com/docs/cli?topic=cli-vpc-reference).

!!! danger "This does not work on a floating attachment"
    A VNI attached to the cluster with `--cluster-id`, a floating, cluster-scoped attachment, has **immutable properties**. Security group assignments, the VNI name, floating IP addresses and the infrastructure NAT setting cannot be changed while it is attached. To change them:

    ```bash
    ibmcloud ks vni detach --worker <WORKER_ID> --vni $vni_id
    ibmcloud is security-group-target-add $sg_name $vni_id --trt virtual_network_interface
    ibmcloud ks vni attach baremetal --cluster-id $cluster_id --vni $vni_id --vlan $vlan_id
    ```

    IBM publishes this as a known issue and describes the restriction as temporary. Plan security groups **before** you attach, because detaching interrupts the VM's network.

Each bare metal worker carries two IBM-managed static VNIs. Changing their security groups is unsupported and can break cluster connectivity. Only edit VNIs you created.

## Complete example: a web tier security group

This workflow creates a security group for web-tier VMs:

```bash
# Variables
vpc_name="my-vpc"
sg_name="vm-web-sg"

# Create the security group
ibmcloud is security-group-create $sg_name $vpc_name

# Allow SSH from VPC internal
ibmcloud is security-group-rule-add $sg_name inbound tcp \
  --port-min 22 --port-max 22 \
  --remote 10.0.0.0/8

# Allow HTTP
ibmcloud is security-group-rule-add $sg_name inbound tcp \
  --port-min 80 --port-max 80 \
  --remote 0.0.0.0/0

# Allow HTTPS
ibmcloud is security-group-rule-add $sg_name inbound tcp \
  --port-min 443 --port-max 443 \
  --remote 0.0.0.0/0

# Allow ICMP ping
ibmcloud is security-group-rule-add $sg_name inbound icmp \
  --icmp-type 8 --icmp-code 0 \
  --remote 0.0.0.0/0

# Allow all outbound
ibmcloud is security-group-rule-add $sg_name outbound any

# Verify
ibmcloud is security-group-rules $sg_name
```

## Limitations

### Same-worker traffic bypasses security groups

IBM states that some traffic between VMs on the same worker does not reach the VPC fabric: *"some network switching occurs within OVS on the worker node and never reaches the VPC infrastructure. Security group rules are applied only to traffic that traverses the VPC network fabric. Traffic between virtual servers on the same worker node can bypass VPC security controls."*

!!! warning "VM-to-VM traffic on the same worker never reaches the VPC fabric"
    IBM says a security group can be bypassed here. In one run on this page it was. This is a hole in the tenant boundary, not a footnote.

The test used three Fedora VMs on one localnet network (VLAN 315, subnet `10.250.1.0/26`), each with its own
VNI pinned to a worker. The server's VNI had a security group with **no inbound rule**. `client1`
ran on the server's worker; `client2` ran on another worker. Both clients' groups allowed all
traffic. Each client sent `ping` and an HTTP request to the server's VPC address, and the server's
own log recorded each request's source address.

| Server's inbound rules | `client1`, same worker | `client2`, other worker |
|---|---|---|
| none | **ping and HTTP succeed** | blocked |
| `inbound any` from `10.250.1.0/26` | succeed | succeed |
| none again | **succeed** | blocked |

Table: Ping and HTTP results by the server's inbound rules

The server logged `client1`'s requests from `10.250.1.21`, its VPC address, so that traffic
did not take some other path. **A security group with no inbound rule did not stop a VM on the
same worker.** It did stop the same request from the other worker. This was one run. In the first seconds
after the rule was added, a `ping` from `client2` still failed while an HTTP request passed. From
then on both passed.
<!-- ev: same-worker-bypass -->

Two consequences follow.

Security groups are not a tenant boundary on their own. Two VMs belonging to different tenants, scheduled onto the same bare metal worker and attached to the same network, can talk to each other regardless of what your security groups say. Whether they land on the same worker is a scheduling decision you do not directly control.

The behaviour is inconsistent. The same pair of VMs is filtered when the scheduler puts them on different workers and unfiltered when it puts them on the same one. A rule set that appears to work in testing can silently stop applying after a live migration or a node drain.

To control traffic between VMs on the same node you need in-cluster enforcement, and on ROVS that means the **primary** network: Kubernetes `NetworkPolicy` on the default pod network or on a `role: Primary` UDN. There is no equivalent on a cluster as delivered for a **secondary** CUDN interface. `MultiNetworkPolicy` is off by default on ROVS, and `NetworkPolicy`, `AdminNetworkPolicy` and `EgressFirewall` are measured inert against one (see [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#what-actually-polices-a-secondary-cudn-nothing)).

### Network policies are not a complete substitute

IBM states that on ROVS, Kubernetes network policies are *"supported with some limitations"* and does not enumerate which. The page lists no limitation. Security groups plus NetworkPolicies together are therefore not a drop-in replacement for the NSX distributed firewall. Design segmentation that does not depend on either alone, and validate the enforcement you actually get.

One concrete limitation is settled. `MultiNetworkPolicy`, the only in-cluster mechanism for secondary networks, is **off by default** on ROVS and its CRD is not served. This was verified on a live ROVS cluster. It worked once turned on, but IBM says turning it on is not officially supported on ROVS. See [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs) for how to check and what enabling it costs you.

Ten standard `NetworkPolicy` behaviours were exercised on a live ROVS cluster and all behaved
normally. One limitation applies: a reconciled `AdminNetworkPolicy` from IBM allows outbound
**TCP 2040** from every namespace to any address, and no `NetworkPolicy` can override it.
<!-- ev: network-policy-limits -->

A security group sits outside the cluster, and IBM's admin policy has
no say over it. See
[26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#one-limitation-found-and-measured-you-cannot-block-outbound-tcp-2040).

### L4 only

Security groups only inspect L4 headers (IP addresses and ports). They cannot filter based on:

- Application-layer content (HTTP headers, URLs, payloads).
- Domain names or FQDNs.
- User identity.

L7 filtering needs a component that reads application data, such as a firewall or proxy running as a VM or pod in your cluster.

### No deny rules

Security groups are allow-only. You cannot create explicit deny rules. Traffic that does not match any allow rule is implicitly denied.

VPC network ACLs, attached at the subnet level, support both allow and deny rules with ordered rule evaluation.

## Where these come from

IBM statements on this page come from [Designing your network](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-network-design) and [the ROVS limitations page](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations). Two are verbatim, and they are the reason this chapter warns against treating a
security group as a tenant boundary: *"Traffic between virtual servers on the same worker node
can bypass VPC security controls"* and *"Security group rules are applied only to traffic that
traverses the VPC network fabric."* The network-policy caveat is IBM's *"Kubernetes network
policies supported with some limitations"*, unexpanded on their page, and measured in
[26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md).

## Next steps

To distribute traffic across multiple VMs, see [16 -- Distribute traffic to ROVS VMs with a VPC load balancer](16-vpc-load-balancers.md).
