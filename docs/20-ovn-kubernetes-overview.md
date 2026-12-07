# Understand OVN-Kubernetes networking on a ROVS cluster
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-11 -->
<!-- style: v1 -->

OVN-Kubernetes is the only network plugin on ROVS. Learn its MTU values, per-node architecture, pod network and the three VM network topologies.

OVN-Kubernetes is the Container Network Interface (CNI) plugin that connects every pod and VM on an OpenShift Virtualization Service (ROVS) cluster. It provides the software-defined networking layer of the platform. If you have worked with vDS and NSX-T in VMware, OVN-Kubernetes combines the roles of both into a single integrated networking stack. This comparison is an approximate mapping for orientation, not an IBM statement.

![Diagram: three nodes, each running ovnkube-node with nbdb, sbdb, northd, ovnkube-controller, ovn-controller and OVS, joined by Geneve tunnels and the OVN interconnect.](images/20/ovn-per-node.drawio.svg)

[Download the diagram](images/20/ovn-per-node.drawio.svg) to edit it in draw.io.

The diagram shows three nodes, A, B and C. On each, `ovnkube-node` runs `nbdb`, `sbdb`, `northd` and `ovnkube-controller`. `ovn-controller` programs OVS, the virtual switch. Geneve tunnels and the OVN interconnect join the OVS instances on the nodes.

## Terms used in this tutorial

- **ROVS** (Red Hat OpenShift Virtualization Service on IBM Cloud): the managed offering this series is about.
- **CNI** (Container Network Interface): the plugin that connects every pod and VM to the network.
- **OVN** (Open Virtual Network): an open-source project that builds on OVS to provide logical networking abstractions. OVN-Kubernetes is the OpenShift integration layer that maps Kubernetes networking concepts onto OVN's logical network model.
- **OVS** (Open vSwitch): the virtual switch that handles packet forwarding on each node.
- **MTU** (maximum transmission unit): the largest packet size an interface carries.
- **Geneve**: the overlay encapsulation protocol that OVN-Kubernetes uses between nodes.
- **CUDN** (ClusterUserDefinedNetwork): a network that VMs attach to. A CUDN creates a logical switch.
- **NetworkAttachmentDefinition**: the object a CUDN generates; its `.spec.config` holds the network settings.
- **Multus**: the meta-CNI plugin that gives pods and VMs interfaces beyond `eth0`.
- **Interconnect mode**: the OVN-Kubernetes mode in which every node runs its own databases, and OVN's interconnect transit switch stitches the per-node zones together.

## OVN-Kubernetes as the CNI

OVN-Kubernetes replaced the older OpenShiftSDN plugin as the default CNI for new clusters. On IBM Cloud the position differs between cluster types:

- **On ROVS, OVN-Kubernetes is the only option.** The CNI is fixed at cluster creation and cannot be changed. Calico is not available.
- **On a standard Red Hat OpenShift on IBM Cloud cluster, Calico is the default and OVN-Kubernetes is the opt-in.** That is the reverse of ROVS. `ibmcloud ks cluster create vpc-gen2 --cni` accepts `Calico` (default) or `OVNKubernetes`, and OVN is selectable only on VPC clusters with RHCOS worker nodes at 4.20 and later. The `--cni` help text reads *"Calico is set by default"*, and IBM's [Cluster networking plugins](https://cloud.ibm.com/docs/openshift?topic=openshift-cni) page agrees.

Either way there is nothing to install or enable on a ROVS cluster.

OVN (Open Virtual Network) is an open-source project that builds on OVS (Open vSwitch) to provide logical networking abstractions. OVN-Kubernetes is the OpenShift integration layer that maps Kubernetes networking concepts onto OVN's logical network model.

## MTU on ROVS

ROVS fixes the MTU at cluster build time.

| Layer | MTU |
|---|---|
| Worker node interfaces | **9000** |
| OVN (pod, overlay UDN and Geneve-encapsulated traffic) | **8900** |

Table: MTU by layer on ROVS

The MTU figures were the same on two independently built ROVS clusters: 9000 on the worker interfaces and 8900 for OVN.
<!-- ev: mtu-second-cluster -->

Interface by interface, on a worker, the values were identical on all three workers of the second cluster:

| Interface | What it is | MTU |
|---|---|---|
| `eth0` | physical NIC on the worker subnet | **9000** |
| `eth1` | physical NIC, the carrier `br-eth1` is built on for VM networks | **9000** |
| `br-ex` | OVS interface holding the node IP | **9000** |
| `br-int` | OVS integration bridge, where pod and VM traffic lands | **8900** |
| `ovn-k8s-mp0` | the node's management port into the overlay | **8900** |
| inside a VM's `virt-launcher` pod | what your guest actually gets | **8900** |

Table: MTU by interface on a worker

`br-eth1` itself reports no MTU, because it is the bridge object rather than an interface with an address. It takes its size from `eth1` underneath it.

**The 100-byte gap is the Geneve header**, and the last row is the one that matters to you: a VM on the overlay sees 8900, not 9000.

!!! danger "These values must not be changed"
    IBM documents both figures as pre-configured and states they must not be changed ([ROVS limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations)). Do not patch the cluster network operator's MTU, and do not force a smaller MTU inside guests on the assumption that a 1500-byte underlay is in play. It is not.

The practical consequence is that the Geneve header on this platform comes out of a jumbo-frame budget rather than a 1500-byte one, so a VM on the overlay still gets an 8900-byte MTU. That is a statement about packet size, not throughput: on one worker, a Layer 2 secondary network carried about a third of the pod network's throughput ([21 -- Choose and configure CUDN and UDN networks on ROVS](21-understanding-cudn-and-udn.md#same-node-throughput-a-secondary-segment-ran-at-about-a-third-of-the-pod-network)).

Both figures are directly checkable. Both were read from a live ROVS cluster. The OVN figure comes off the cluster network operator, and the node figure off the NodeNetworkState the NMState operator publishes for each worker, so no `oc debug node` is required:
<!-- ev: mtu-live-cluster -->

```
$ oc get network.operator.openshift.io cluster \
    -o jsonpath='{.spec.defaultNetwork.ovnKubernetesConfig.mtu}'
8900

$ oc get nns <worker-node-name> -o json | jq -r \
    '.status.currentState.interfaces[] | select(.name|test("^eth|^br-ex|^ovn-k8s-mp0"))
     | "\(.name) \(.type) \(.mtu)"'
br-ex   ovs-interface  9000
eth0    ethernet       9000
eth1    ethernet       9000
ovn-k8s-mp0  ovs-interface  8900
```

Widen that filter to catch `br-int` as well, and read the guest side straight out of a running VM's launcher pod. That is the number your VM actually gets:

```bash
oc get nns -o json | jq -r '.items[].status.currentState.interfaces[]
  | select(.name|test("^eth|^br-|^ovn-k8s-mp0")) | select(.mtu)
  | "\(.name) \(.type) \(.mtu)"'
# br-int  ovs-interface  8900

oc exec -n "$vm_namespace" "$(oc get pods -n "$vm_namespace" -o name \
  | grep virt-launcher | head -1)" -c compute -- cat /sys/class/net/eth0/mtu
# 8900
```

`eth1` is the carrier the localnet path uses, and it is 9000. `ovn-k8s-mp0` is OVN's management port, and it is 8900. The two figures in the table describe two different interfaces on the same node.

The same split shows up in the NetworkAttachmentDefinitions (NADs) the CUDNs generate. These blocks are the `.spec.config` of two CUDNs:

```
$ oc get net-attach-def scratch-w3c-ln -n scratch-w3c-net -o jsonpath='{.spec.config}'
{"cniVersion":"1.1.0","mtu":9000,"name":"cluster_udn_scratch-w3c-ln",
 "netAttachDefName":"scratch-w3c-net/scratch-w3c-ln","physicalNetworkName":"vpc-vlans",
 "role":"secondary","topology":"localnet","type":"ovn-k8s-cni-overlay","vlanID":360}

$ oc get net-attach-def scratch-w3c-l2 -n scratch-w3c-net -o jsonpath='{.spec.config}'
{"cniVersion":"1.1.0","name":"cluster_udn_scratch-w3c-l2",
 "netAttachDefName":"scratch-w3c-net/scratch-w3c-l2","role":"secondary",
 "topology":"layer2","type":"ovn-k8s-cni-overlay"}
```

A **localnet** CUDN's generated NetworkAttachmentDefinition carries `"mtu": 9000` explicitly. The localnet path is bridged onto the 9000-byte underlay and is not Geneve-encapsulated, so it does not pay the overlay tax. A **Layer 2 secondary** CUDN's NAD carries **no `mtu` key at all**, which is not the same as having no MTU. The API documents the fallback: an omitted `mtu` inherits the cluster's OVN-Kubernetes value ([ClusterUserDefinedNetwork API](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/network_apis/clusteruserdefinednetwork-k8s-ovn-org-v1)). The interface arrived at **8900**, not 1400.

Inside a CentOS Stream 9 guest on a `role: Secondary` Layer 2 CUDN, `eth0` came up at **8900** unasked, inherited from the cluster's OVN MTU. The largest ICMP payload that crossed between two such VMs on different workers was **8872** bytes (8900 minus the 20-byte IP and 8-byte ICMP headers), and 8873 failed locally before the packet left the guest. The captured `ping -M do -s` runs are in [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md#what-a-guest-actually-gets-measured).
<!-- ev: guest-mtu-8900 -->

A pod carrying one interface on each topology shows both numbers side by side. This is `ip -o link` inside the router pod of [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md), which has `ext` on the localnet CUDN and `int1` on the Layer 2 CUDN:

```
$ oc exec deploy/scratch-w3c-rtr -n scratch-w3c-net -- ip -o link | awk '{print $2, $5}'
lo:    65536
eth0@if49770:  8900     # default pod network -- Geneve
ext@if49771:   9000     # localnet CUDN -- bridged onto the 9000-byte underlay
int1@if49772:  8900     # Layer 2 secondary CUDN -- inherits the cluster OVN MTU
```

## Architecture

### ROVS runs OVN in interconnect mode

Most OVN-Kubernetes diagrams draw one Northbound database and one Southbound database for the whole cluster, with a control-plane Deployment in front of them. **That is not what runs on ROVS.** Since OpenShift 4.14 OVN-Kubernetes defaults to *interconnect* mode: **every node runs its own `nbdb`, `sbdb` and `northd`**, as containers inside its own `ovnkube-node` pod, and the per-node zones are stitched together by OVN's interconnect transit switch.

On a ROVS cluster, the `openshift-ovn-kubernetes` namespace held one DaemonSet and no deployments, and the DaemonSet had eight containers:
<!-- ev: interconnect-mode -->

```
$ oc get ds,deploy -n openshift-ovn-kubernetes
NAME                        DESIRED  CURRENT  READY  UP-TO-DATE  AVAILABLE  AGE
daemonset.apps/ovnkube-node    3        3        3        3          3       39d
(no deployments)

$ oc get ds ovnkube-node -n openshift-ovn-kubernetes \
    -o jsonpath='{range .spec.template.spec.containers[*]}{.name}{"\n"}{end}'
ovn-controller
ovn-acl-logging
kube-rbac-proxy-node
kube-rbac-proxy-ovn-metrics
northd
nbdb
sbdb
ovnkube-controller
```

The namespace held **one DaemonSet and nothing else**: no `ovnkube-control-plane` Deployment, no separate database pods. If you go looking for one and do not find it, the cluster is not broken. Select these pods with `app=ovnkube-node`, and reach a database with `oc exec -c nbdb` / `-c sbdb` against the pod on the node you care about.

This is how the components fit together on ROVS:

The diagram at the top of this page shows the components on each node.

### Key components

- **OVN Northbound Database (`nbdb`, per node)** holds the logical network topology: logical switches, logical routers, logical ports, ACLs. The OVN-Kubernetes controller translates Kubernetes resources (pods, services, network policies) into entries in this database. Conceptually it is similar to what NSX Manager stores, but in interconnect mode each node holds its own, covering its own zone.
- **OVN Southbound Database (`sbdb`, per node)** holds the physical binding information: which logical port lives on which chassis. The `ovn-controller` in the same pod reads from this database to know what flows to program into OVS.
- **northd (per node)** compiles the logical topology in `nbdb` down into the logical flows in `sbdb`.
- **ovn-controller (per node)** runs on every node as part of the `ovnkube-node` pod. It reads the southbound database, computes the OpenFlow rules needed for its local OVS instance, and programs them. Think of it as the local agent that makes the logical topology real on each physical host.
- **OVS (Open vSwitch) (per node)** is the virtual switch that actually handles packet forwarding on each node. OVS uses OpenFlow rules programmed by `ovn-controller` to forward, encapsulate, and decapsulate traffic. OVS is the equivalent of a vSwitch on an ESXi host.

## The default pod network

Every pod (and every VM) in your cluster gets a primary network interface (`eth0`) connected to the default pod network. Here is how it works:

- Each node gets a subnet carved from the cluster CIDR. **Read yours off the cluster rather than assuming the OpenShift default of `10.128.0.0/14`**. ROVS sets it at creation, and on one ROVS cluster it was `172.17.0.0/17` with `hostPrefix: 24`. **Neither this range nor the service range can be changed after the cluster is created, and four `172.x` ranges are prohibited outright**: `172.16.0.0/16`, `172.18.0.0/16`, `172.19.0.0/16` and `172.20.0.0/16`. See [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md) for the permitted list and the recorded rejection:

    ```bash
    oc get network.operator.openshift.io cluster -o jsonpath='{.spec.clusterNetwork}{"\n"}'
    # [{"cidr":"172.17.0.0/17","hostPrefix":24}]
    ```

- Each pod on that node gets an IP from the node's subnet.
- Traffic between pods on the same node is switched locally by OVS.
- Traffic between pods on different nodes is encapsulated in **Geneve tunnels** and sent across the underlay network.

This is the primary cluster network. It provides L3 connectivity between all pods and is always available. You do not need to configure anything to use it.

You choose the pod and service subnets when you create the cluster. Another ROVS cluster ran `172.23.0.0/17`, the range it was ordered with. Read the `172.17.0.0/17` pod CIDR in this section as a worked example, not as a property of ROVS.

Kubernetes Services get their virtual IPs from a separate range, the **service subnet**. It is also set at cluster creation, and it is worth reading off your own cluster rather than assuming a default:

```bash
oc get network.operator.openshift.io cluster -o jsonpath='{.spec.serviceNetwork}{"\n"}'
# ["172.21.0.0/16"]
```

On one ROVS cluster the pod CIDR was `172.17.0.0/17` and the service CIDR was `172.21.0.0/16`. `ibmcloud ks cluster get --cluster <your-cluster>` printed the same two ranges as `Pod Subnet:` and `Service Subnet:`.
<!-- ev: mtu-and-cidr -->

## Logical constructs in OVN

OVN models the cluster network using logical constructs that map closely to physical networking concepts:

- **Logical Switches**: OVN creates a logical switch for each node. Every pod on that node has a logical port on the node's switch. These are analogous to port groups on a vDS.
- **Logical Routers**: OVN creates a cluster-wide logical router (`ovn_cluster_router`) that connects all the per-node logical switches. This provides L3 routing between pods on different nodes. There is also a `GR_<node>` gateway router per node for north-south traffic.
- **Per-Node Gateways**: each node has a gateway router that handles traffic leaving the cluster (for example, to the internet or to VPC resources). This is how pods reach external services.
- **Load Balancers**: OVN implements Kubernetes Services as load balancers in the logical network. When you create a Service, OVN programs the northbound database with load balancer rules that distribute traffic to backend pods.

## Secondary networks via Multus

The default pod network gives every pod a single interface (`eth0`). But VMs often need multiple network interfaces, just as a vSphere VM can connect to multiple port groups.

OpenShift uses **Multus** as a meta-CNI plugin that allows pods and VMs to have additional network interfaces beyond `eth0`. These additional interfaces are called **secondary networks**.

On ROVS there are two secondary-network topologies you will actually use, plus a third pattern that turns an overlay into a routed segment.

!!! note "Linux bridge is not part of this story"
    Some OpenShift Virtualization documentation describes a Multus `cnv-bridge` Linux-bridge secondary network. That is a different CNI, not an OVN-Kubernetes topology. Every network in this series is an OVN-Kubernetes (C)UDN.

    IBM's ROVS networking topics (`virt-sol-openshift-network-design`, `udn-prerequisites`, `localnet-udn-examples`, the Layer 2 primary and secondary UDN example pages, and `openshift-vni-virtualization`) describe only OVN (C)UDNs and the OVS bridge that localnet maps onto. A search of those topics found no `cnv-bridge` procedure. **That is a search result, not a guarantee of silence**: IBM renames topics and its navtitles often share no words with their slugs. If you find one, it is new to this series, not a contradiction of it.
<!-- ev: no-cnv-bridge-found -->

### OVN Layer 2 overlay

A Geneve-based overlay L2 segment stretched across all cluster nodes.

- **Scope**: Cluster-wide. VMs on any node can communicate at Layer 2.
- **Encapsulation**: Geneve tunnels between nodes (same technology as the default pod network).
- **Use case**: Isolated L2 segments for VMs that need to communicate across nodes without external connectivity. Good for application tiers that use their own IP scheme.
- **External connectivity**: No direct external connectivity. Requires a router pattern for north-south traffic.

### OVN localnet

Bridges OVN's logical network to a physical/VPC network via an OVS bridge mapping.

- **Scope**: Cluster-wide (via the physical network).
- **Encapsulation**: None between node and physical network. The OVS bridge maps directly to a physical interface.
- **Use case**: VMs that need routable VPC IPs and direct connectivity to VPC subnets, other VPC resources, or the internet.
- **External connectivity**: Yes, via the VPC network, **but only once a VNI is attached to the cluster on that VLAN**. Without the attachment, a localnet CUDN still works *within a single worker node*, because that switching happens inside OVS and never reaches the VPC. Two workloads on the same localnet CUDN on **different** nodes could not even ARP for each other. The captured runs are in [25](101-layer2-router-pod-verify-and-operate.md#what-the-vni-attachment-actually-buys-you).
- **Role**: always `Secondary`. Localnet cannot be a primary network, and the API rejects anything else; see [21](21-understanding-cudn-and-udn.md#cudn-topologies). Pods *can* attach, but with IPAM disabled they get an interface and no address; see [21](21-understanding-cudn-and-udn.md#pods-on-localnet).

### OVN Layer 2 primary with route advertisement

The same Layer 2 overlay, but set as the namespace's **primary** network and advertised into the VPC over BGP, with VPC static routes pointing the overlay subnet at the worker node IPs.

- **Scope**: Cluster-wide.
- **Encapsulation**: Geneve.
- **Use case**: routed VM segments that need external connectivity without a privileged router pod, and migrations where MTV must preserve a VM's static IP (which requires a Layer 2 primary network).
- **External connectivity**: Yes, via BGP route advertisement plus VPC routes.

See [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md) for both this pattern and the router-pod alternative.

## Comparison: Layer 2 overlay, Layer 2 primary with BGP and localnet

| Feature | OVN Layer 2 Overlay (Secondary) | OVN Layer 2 Primary + BGP | OVN Localnet |
|---|---|---|---|
| **Scope** | Cluster-wide | Cluster-wide | Cluster-wide (via VPC subnet) |
| **Encapsulation** | Geneve | Geneve | None (VLAN on the physical path) |
| **Multi-node L2** | Yes | Yes | Yes (via the VPC subnet) |
| **External connectivity** | No (isolated) | Yes, via BGP + VPC routes | Yes (VPC-routable) |
| **IP management** | OVN IPAM or manual | OVN IPAM (DHCP, persistent leases) | VPC DHCP, keyed on the VNI's MAC |
| **Role** | Secondary | Primary | Secondary only |
| **Needs VPC resources** | No | VPC routing table + routes | VNI + cluster VLAN attachment |
| **Node-level config** | None | Cluster network operator patch | OVS bridge + mapping -- **pre-configured on ROVS**, manual only on a standard cluster |
| **Best for** | Isolated multi-node L2 segments | Routed VM segments; MTV static-IP preservation | VMs needing VPC network access |

Table: The three VM network topologies compared

IBM's CNI page says Layer 2 and Layer 3 UDNs are not supported with workloads that use DHCP. The Layer 2 primary column in the comparison table was measured with DHCP working; [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md#ibms-cni-page-says-layer-2-udn-does-not-support-dhcp-workloads) sets the two side by side.

### Subnets that OVN reserves

IBM's comparison of Calico and OVN lists three further subnets that OVN uses and says your VPC subnets must not overlap them: the join subnet `100.64.0.0/16`, the masquerade subnet `169.254.64.0/18` and the transit subnet `100.88.0.0/16`. *"If there is a subnet overlap, pod to pod networking will fail."* ([IBM: Selecting a container network interface](https://cloud.ibm.com/docs/openshift?topic=openshift-cni)). That page is written for VPC clusters in general and does not mention ROVS.

## VMware comparison

If you are coming from VMware, this table maps OVN-Kubernetes concepts to ones you already know. It is an approximate mapping for orientation, not an IBM statement.

| VMware Concept | OVN-Kubernetes Equivalent | Notes |
|---|---|---|
| **vDS (vSphere Distributed Switch)** | **OVS (Open vSwitch)** | OVS is the data-plane switch on each node, like a vDS provides the data plane on each ESXi host. |
| **NSX Manager** | **`nbdb` / `sbdb` / `northd`, but one set per node, not one per cluster** | The closest equivalent in role, not in shape. NSX Manager is a central cluster; on ROVS these run in interconnect mode as containers inside every `ovnkube-node` pod, each covering its own zone. There is no central control plane to point at. |
| **NSX Transport Node Agent** | **ovn-controller** | The per-host agent that programs local switch rules, here from the node's own southbound database, not from a central topology. |
| **Port Groups** | **Logical Switches / CUDNs** | A CUDN creates a logical switch that VMs attach to, like adding a port group to a vDS. |
| **VXLAN (NSX overlay)** | **Geneve** | Both are overlay encapsulation protocols. Geneve is the modern successor, supporting flexible TLV headers. |
| **VLAN-backed Port Group** | **Localnet CUDN** | A localnet CUDN maps to a physical VLAN via an OVS bridge, like a VLAN-backed port group on a vDS. |
| **NSX Logical Switch (overlay)** | **Layer 2 CUDN** | An overlay L2 segment stretched across hosts. NSX uses VXLAN/Geneve; OVN uses Geneve. |
| **Physical Uplink on vDS** | **`eth1` on the OVS bridge (via NNCP)** | An NNCP creates an OVS bridge consuming the carrier interface, like adding an uplink to a vDS. On ROVS this is pre-configured by IBM. |
| **NSX Distributed Firewall** | **Kubernetes NetworkPolicies** | Both are east-west microsegmentation enforced in the virtual switch, but NSX covers every vNIC, while a `NetworkPolicy` covers only the **primary** network. A VM's secondary CUDN interface has no policy enforcement on ROVS ([26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md)). |

Table: VMware concepts and their OVN-Kubernetes equivalents

The key mental model shift: in VMware, you manage the network fabric (vDS, NSX) and the compute platform (vSphere) as separate products. In OpenShift, OVN-Kubernetes is an integral part of the platform. Networking is declared through Kubernetes resources and managed by the cluster itself.

The second shift is the one this table is most likely to undo if you read it quickly: **do not go looking for an NSX Manager equivalent to log into or to troubleshoot.** Every row in the table that mentions a database means a database on each node. [Key components](#key-components) sets that out, and [91 -- Debug OVN-Kubernetes and OVS networking on ROVS](91-ovn-debug-cheatsheet.md) is written around it.

## Where these come from

- [Cluster networking plugins](https://cloud.ibm.com/docs/openshift?topic=openshift-cni)
- [ROVS limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations)
- [ClusterUserDefinedNetwork API](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/network_apis/clusteruserdefinednetwork-k8s-ovn-org-v1)

## Next steps

With the OVN-Kubernetes architecture in view, the following tutorials walk through creating networks for your VMs:

- **[21 -- Choose and configure CUDN and UDN networks on ROVS](21-understanding-cudn-and-udn.md)**: the resources that define secondary networks.
- **[22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md)**: reading the bridge and localnet names that ROVS created for you.
- **[23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md)**: connecting VMs to VPC networks.
- **[24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md)**: creating isolated overlay segments.
- **[25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md)**: giving overlay VMs external connectivity.
- **[26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md)**: controlling traffic between workloads.
