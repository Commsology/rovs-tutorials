# Understand VPC networking for ROVS on IBM Cloud
<!-- evidence: cited -->
<!-- style: v1 -->

IBM Cloud VPC networking is the base for ROVS. This overview maps VPC subnets, gateways and virtual network interfaces to the VMware concepts you know.

![Diagram: a VPC subnet, a dynamic VNI and a VLAN attachment on VLAN 250 reach the carrier VNI on a ROVS worker's eth1, then the OVS bridge br-eth1, a localnet CUDN and the VM.](images/10/vpc-to-vm.drawio.svg)

[Download the diagram](images/10/vpc-to-vm.drawio.svg) to edit it in draw.io.

The diagram shows the path from a VPC subnet, `172.16.250.0/24`, to a VM. In the VPC, you create a dynamic VNI that holds a reserved IP, a MAC address and security groups. You attach it to the cluster with a VLAN attachment, VLAN 250, pinned or floating. The VLAN-tagged traffic reaches the ROVS bare metal worker over the carrier VNI on `eth1`, which IBM creates. The pre-configured OVS bridge `br-eth1` and its bridge mapping hand the VLAN to OVN. You create the localnet CUDN, on VLAN 250, and the VM's vNIC connects to it. The worker also has a primary static VNI on `eth0`, which IBM creates. It carries the pod network, overlay UDNs and communication with the cluster master.

## Terms used in this tutorial

- **VPC** (Virtual Private Cloud): software-defined networking across IBM Cloud infrastructure, with a private network boundary per VPC.
- **VNI** (virtual network interface): the VPC-side network interface that holds an address on a subnet and its security groups.
- **Static VNI**: a VNI that IBM creates and attaches to a worker when it provisions the worker.
- **Dynamic VNI**: a VNI that you create and attach to the cluster as a VLAN attachment.
- **VLAN attachment**: the link that connects a VNI to a bare metal worker on a VLAN ID.
- **CUDN** (ClusterUserDefinedNetwork): a network the cluster defines for VMs and pods. A **localnet** CUDN maps to a VLAN on the physical network.
- **OVS** (Open vSwitch): the virtual switch on each worker.
- **OVN** (Open Virtual Network): the OpenShift network layer that builds on OVS.
- **UDN** (UserDefinedNetwork): a network that the cluster defines for pods and VMs. An overlay UDN carries traffic inside the cluster.
- **ROKS**: Red Hat OpenShift on IBM Cloud. A typical ROKS cluster needs only the primary interface on its workers.
- **NMState**: the tool a standard OpenShift cluster uses to configure host networking.
- **NodeNetworkConfigurationPolicy**: the NMState resource that defines host network settings, such as an OVS bridge and bridge mapping.
- **SNAT** (source network address translation): rewriting the source address of outbound traffic.

## Where these come from

The VPC fundamentals on this page (subnets, reserved addresses, gateways and floating IPs) are from [About networking for VPC](https://cloud.ibm.com/docs/vpc?topic=vpc-about-networking-for-vpc). The two-static-VNIs-per-worker model and the rule against modifying them are from [Understanding Virtual Network Interfaces in VPC clusters](https://cloud.ibm.com/docs/openshift?topic=openshift-vpc-vni).
<!-- ev: no-tested-statements -->

## IBM Cloud VPC networking model

IBM Cloud VPC provides software-defined networking across IBM Cloud infrastructure. It has these structural layers:

- **Regions** are geographic areas, such as `us-south` or `eu-de`, that contain multiple data centers.
- **Zones** are isolated data centers within a region, such as `us-south-1`, `us-south-2` and `us-south-3`. Zones have independent power, cooling and networking, which gives fault isolation.
- **VPCs** are logically isolated network spaces that span all zones in a region. A VPC is your private network boundary.
- **Address prefixes** are CIDR ranges you assign to a VPC in each zone. They define the IP space available for subnets in that zone.
- **Subnets** are IP ranges carved from address prefixes. Each subnet lives in exactly one zone and provides the L2/L3 network that resources attach to.

![Diagram: a region holds zones, a zone holds address prefixes, and an address prefix holds subnets.](images/10/vpc-nesting.drawio.svg)

[Download the diagram](images/10/vpc-nesting.drawio.svg) to edit it in draw.io.

The diagram shows the region `us-south`. In the zone `us-south-1`, the address prefix `10.240.0.0/18` holds two subnets: `10.240.0.0/24`, named `cluster-nodes`, and `10.240.1.0/24`, named `vm-workloads`. A second address prefix, `172.16.250.0/24`, holds the subnet `172.16.250.0/24`, named `vm-localnet-1`. The zones `us-south-2` and `us-south-3` have layers of their own, which the diagram does not detail.
## How VPC networking underpins ROVS

ROVS clusters run on bare metal workers in an IBM Cloud VPC. When IBM provisions a worker, it creates and attaches two static VNIs to it:

| Static VNI | Host interface | Carries |
|---|---|---|
| Primary | `eth0` | Cluster traffic: the pod network, overlay UDNs and communication with the cluster master |
| Secondary (carrier) | `eth1` | VM traffic: a carrier for the dynamic VNI attachments you create |

Table: The two static VNIs on each ROVS worker

A typical ROKS cluster needs only the primary interface on its workers. With ROVS, you also create dynamic VNIs and attach them to the cluster with `ibmcloud ks vni attach baremetal`, so that VMs can communicate directly on VPC subnets. Their traffic reaches the worker over the `eth1` carrier, tagged with a VLAN ID.

IBM states that modifying a static VNI is unsupported: no floating IPs, no security group changes and no property edits. Changing them can break cluster connectivity. If you see two VNIs per worker that you did not create, leave them alone.

On a standard OpenShift cluster you install NMState and build the OVS bridge and bridge mapping yourself with NodeNetworkConfigurationPolicies. On ROVS the add-on ships both, already configured. You create the CUDN and the VNI attachment, and you do not create the bridge. See [22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md).

## Traffic flow from a VPC subnet to a VM

Network traffic reaches a VM on ROVS through several layers.

The path runs in five steps:

1. You create a VNI on a VPC subnet and attach it to the cluster as a VLAN attachment with a specific VLAN ID, using `ibmcloud ks vni attach baremetal`.
2. The VLAN-tagged traffic reaches the worker over the static carrier VNI on `eth1`.
3. The pre-configured OVS bridge on `eth1` and its bridge mapping hand the VLAN to OVN. You do not build this on ROVS.
4. A localnet CUDN references the bridge mapping by name in `physicalNetworkName` and carries the matching VLAN ID.
5. The VM's virtual NIC connects to the CUDN's network, which gives it a presence on the VPC subnet.

Both sides must agree on the VLAN ID. The attachment's `--vlan` and the CUDN's `vlan.access.id` are the same number, or nothing flows. The VLAN range is 1-500, practically 2-500, and the VNI's zone must match the worker's zone.

The VM gets a real VPC IP address. It is reachable from other VPC resources and can use VPC networking features such as security groups, floating IPs and load balancers.

## VMware to VPC concept mapping

The table is an approximate mapping for orientation, not an IBM statement.

| VMware concept | VPC equivalent | Notes |
|---|---|---|
| Port group (vDS) | VPC subnet | Both define an L2 segment with an IP range. A VPC subnet is zone-scoped. |
| NSX DFW rules | Security groups | VPC security groups are stateful L4 firewalls attached at the VNI level. They do not inspect L7 traffic and are not distributed across the fabric like NSX DFW. |
| NAT gateway | Public gateway | Provides outbound SNAT for all resources on a subnet. One per zone per VPC. |
| 1:1 NAT (public IP) | Floating IP | Maps a public IP directly to a VNI for inbound access. |
| IPAM / IP reservation | Reserved IP | Pre-allocates a specific IP from a subnet before it is assigned to a VNI. |
| vNIC on a port group | VNI + VLAN attachment | A VNI is the virtual NIC on the VPC side. The VLAN attachment connects it to the bare metal worker. |
| NSX load balancer | VPC load balancer | An application (L7) or network (L4) load balancer distributes traffic to VMs. |
| Static routes (NSX/physical) | VPC routes | Custom routing table entries direct traffic to specific next hops. |

Table: VMware concepts and their VPC equivalents

Three differences matter when you move from VMware:

- VPC security groups operate at the VNI level, per NIC, and are not distributed across the whole fabric. Traffic between VMs on the same node that share a VLAN attachment can bypass security groups.
- VPC subnets are zone-scoped. There is no equivalent of a stretched L2 network across zones.
- Public gateways provide outbound-only connectivity. Inbound traffic needs a floating IP or a load balancer.

## VPC networking resources in this series

The table lists each VPC networking resource that the series covers and the tutorial for it.

| Resource | Purpose | Tutorial |
|---|---|---|
| Address prefix | Defines available CIDR ranges in a zone | [11 -- Create VPC address prefixes and subnets for ROVS](11-subnets-and-address-prefixes.md) |
| Subnet | Zone-specific IP range that resources attach to | [11 -- Create VPC address prefixes and subnets for ROVS](11-subnets-and-address-prefixes.md) |
| Public gateway | Outbound SNAT for a subnet | [12 -- Create and attach a public gateway in IBM Cloud VPC](12-public-gateways.md) |
| Reserved IP | Pre-allocated IP from a subnet | [13 -- Reserve private IPs and floating IPs for ROVS VMs](13-reserved-and-floating-ips.md) |
| Floating IP | Public IP mapped 1:1 to a VNI | [13 -- Reserve private IPs and floating IPs for ROVS VMs](13-reserved-and-floating-ips.md) |
| Virtual Network Interface (VNI) | VPC-side virtual NIC for a VM | [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md) |
| VLAN attachment | Connects a VNI to a bare metal worker on a specific VLAN | [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md) |
| Security group | L4 stateful firewall rules attached to VNIs | [15 -- Control VM traffic with VPC security groups on ROVS](15-security-groups.md) |
| Load balancer | Distributes traffic across multiple VMs | [16 -- Distribute traffic to ROVS VMs with a VPC load balancer](16-vpc-load-balancers.md) |
| VPC route | Custom routing table entries for directing traffic | [17 -- Add custom VPC routes for Layer 2 networks on ROVS](17-vpc-routing.md) |

Table: VPC networking resources and the tutorials that cover them

## Next steps

The following tutorials walk through each of these resources in detail, with CLI commands and examples for ROVS deployments. Start with [11 -- Create VPC address prefixes and subnets for ROVS](11-subnets-and-address-prefixes.md) to set up the network that your VMs use.
