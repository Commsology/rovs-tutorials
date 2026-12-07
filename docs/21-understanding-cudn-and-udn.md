# Choose and configure CUDN and UDN networks on ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-10-08 note="Only the topology 2 test was run here: a router pod between two Layer 2 secondary networks, with ping and iperf3 through it. The pod-network and same-segment throughput figures were measured on 20 September 2026. The rest of the chapter is cited." -->
<!-- style: v1 -->

Compare ClusterUserDefinedNetwork and UserDefinedNetwork on ROVS: scope, topologies, role, IP address management, and the topology for each VM workload.

To give VMs additional network interfaces beyond the default pod network, you create secondary networks using **ClusterUserDefinedNetwork (CUDN)** or **UserDefinedNetwork (UDN)** resources. This tutorial explains what CUDNs and UDNs are, when to use each, and the key configuration options.

![Diagram: three topologies for a VM: a secondary localnet CUDN and a VNI on a VPC subnet; a secondary Layer 2 CUDN through a router pod or VNF; a primary Layer 2 CUDN with OVN routing over BGP.](images/21/three-topologies.drawio.svg)

[Download the diagram](images/21/three-topologies.drawio.svg) to edit it in draw.io.

The diagram shows the three topologies of the comparison table, one per row. In topology 1, the VM has a real VPC subnet address through a secondary localnet CUDN and a VNI on a VPC subnet. The VPC does the routing, and the address reaches Transit Gateway and Direct Link automatically. Static IPs are possible, there is no `NetworkPolicy` on the VM interface, the scope is a single zone and nothing in the data path is a single point of failure. In topology 2, the VM has an OVN overlay (Geneve) address on a secondary Layer 2 CUDN. Traffic passes through a router pod or VNF, which is a single point of failure, out over a secondary localnet CUDN and VPC custom routes, and reaches Transit Gateway and Direct Link only through advertised custom routes. Static IPs are possible, and there is no `NetworkPolicy` on the VM interface. In topology 3, the VM has an OVN overlay address on a primary Layer 2 CUDN. OVN routing advertises the subnet over BGP, and VPC routes carry it onward. Static IPs are not possible, `NetworkPolicy` applies to the VM interface because it is the primary network, and nothing in the data path is a single point of failure.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **OVN-Kubernetes**: the component that provisions CUDNs and UDNs, creates a logical switch in OVN for each, and creates their NADs.
- **CUDN** (ClusterUserDefinedNetwork): a cluster-scoped resource. A cluster admin creates it once, and it provisions the network in every namespace that matches its selector.
- **UDN** (UserDefinedNetwork): a namespace-scoped resource. The network exists only within the namespace where it is created.
- **NAD** (NetworkAttachmentDefinition): the object in a namespace that lets a pod or VM attach to a CUDN or UDN. OVN-Kubernetes creates it for you.
- **Pod network**: the default network, which gives a pod or VM its `eth0`.
- **Primary network, secondary network**: the `role` of a CUDN or UDN. A secondary network is an additional interface alongside `eth0`. A primary network replaces the default pod network.
- **Layer 3, Layer 2, Localnet**: the three CUDN topologies. Layer 3 is a routed network with one subnet per node. Layer 2 is a Geneve-based overlay segment stretched across all cluster nodes. Localnet bridges OVN to a physical or VPC network.
- **OVS bridge mapping** (Open vSwitch): the pairing of a physical network name with an OVS bridge, written `<mapping-name>:<bridge-name>`. A localnet network needs one on each node.
- **NNCP** (NodeNetworkConfigurationPolicy): the resource used on a standard OpenShift cluster to build the OVS bridge and the bridge mapping.
- **IPAM** (IP address management): the `ipam.mode` setting, which controls how IP addresses are assigned to interfaces on the network.
- **VNI** (virtual network interface): the mechanism that gives a VM a real VPC subnet address in topology 1.
- **VNF**: the network appliance, or router, that sits in the path in topology 2.
- **Transit Gateway, Direct Link**: ways to reach a VPC address from outside the VPC. See [18 -- Reach ROVS VMs over Transit Gateway and Direct Link](18-transit-gateway-and-direct-link.md).
- **MTV**: the tool that migrates VMware VMs to the cluster. See [37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md).
- **`NetworkPolicy`**: the Kubernetes resource that restricts traffic to and from an interface. See [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md).

## ClusterUserDefinedNetwork (CUDN)

A CUDN is cluster-scoped. It is not tied to any single namespace. A cluster admin creates it once, and it provisions the network in every namespace that matches its selector.

Key characteristics:

- **Cluster-scoped** -- created without a namespace, visible to cluster admins.
- **Uses `namespaceSelector`** -- a label selector that determines which namespaces get access to this network.
- **Auto-creates NADs** -- when a namespace matches the selector, OVN-Kubernetes automatically creates a NAD in that namespace. You do not need to create NADs manually.
- **Admin-managed** -- typically created and maintained by cluster admins, not application teams.

When a CUDN is created, OVN-Kubernetes creates a logical switch in OVN -- an isolated broadcast domain. No interfaces appear on any node until a pod or VM attaches to the network through the auto-created NAD. The logical switch exists in the OVN northbound database, but no data-plane resources are consumed until they are needed.

### VMware comparison

Creating a CUDN is like a vSphere admin creating a distributed port group on a vDS. The port group exists cluster-wide, and any VM on any host can connect to it. The `namespaceSelector` is like setting permissions on who can use the port group. This comparison is an approximate mapping for orientation, not an IBM statement.

## UserDefinedNetwork (UDN)

A UDN is namespace-scoped. It defines a network that exists only within a single namespace.

Key characteristics:

- **Namespace-scoped** -- created inside a specific namespace, owned by the namespace admin.
- **No selector** -- the network is available only in the namespace where it is created.
- **Also creates a NAD** -- OVN-Kubernetes creates a NAD in the same namespace.
- **Project-level control** -- suitable for networks managed by application teams.

### When to use a CUDN or a UDN

| Scenario | Use | Reason |
|---|---|---|
| Network shared across multiple namespaces | **CUDN** | Only CUDNs support `namespaceSelector` for multi-namespace reach. |
| Admin-managed infrastructure networks | **CUDN** | Cluster admins control the network centrally. Namespace admins cannot modify or delete it. |
| Localnet network for VPC connectivity | **CUDN** | Not a preference -- a hard constraint. The namespaced `UserDefinedNetwork` has no `Localnet` topology: its `topology` field accepts only `Layer2` and `Layer3`. Localnet is CUDN-only. The API server confirms it, as the output after this table shows. |
| Single-namespace application network | **UDN** | Simpler to manage when only one namespace needs the network. |
| Developer-managed test network | **UDN** | Application teams can create and delete their own networks. |

Table: Which resource suits which scenario

The API server enforces the localnet constraint. On a ROVS cluster it returned this:

```
$ oc create --dry-run=server -f udn-localnet.yaml
The UserDefinedNetwork "probe" is invalid:
* spec.topology: Unsupported value: "Localnet": supported values: "Layer2", "Layer3"
```

VMs typically need networks that span multiple namespaces and are managed by infrastructure admins -- exactly what CUDNs are designed for. For that reason CUDNs are the usual choice for VM networking on ROVS.

## CUDN Topologies

A CUDN supports three topology types that determine how the logical network behaves.

### Layer3

Layer 3 creates a routed L3 network. Each node gets its own subnet, and OVN routes between them. Pods on different nodes communicate through L3 routing, not L2 switching. This is similar to how the default pod network works.

- Best for: container workloads that only need IP-level connectivity.
- **A VM's address changes when it moves.** The address comes from the subnet of the worker the VM runs on. Live-migrate the VM to another worker and it lands in a different subnet, so it needs a new address. That is why Layer 3 is not advised for VMs.
- **Not for VMs.** Red Hat states it plainly: *"OpenShift Virtualization only supports the `Layer2` and `Localnet` topologies."* Do not put a VM on a Layer 3 CUDN. Source: [Creating a ClusterUserDefinedNetwork CR by using the CLI](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/multiple_networks/primary-networks) ([`nw-cudn-cr.adoc`](https://github.com/openshift/openshift-docs/blob/enterprise-4.21/modules/nw-cudn-cr.adoc), line 17).

### Layer2

Layer 2 creates a Geneve-based overlay L2 segment stretched across all cluster nodes. All VMs on this network share a single broadcast domain regardless of which node they run on.

- Best for: VMs that need L2 adjacency across nodes (for example, clustered applications and DHCP-based environments).
- No physical network dependency -- purely software-defined.
- Covered in detail in [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md).

### Localnet

Localnet bridges OVN to a physical or VPC network through an OVS bridge mapping. VMs on this network get direct connectivity to a VPC subnet.

- Best for: VMs that need VPC-routable IPs and connectivity to external resources.
- Requires an OVS bridge and a bridge mapping on each node. **On ROVS the `openshift-virtualization` add-on pre-configures these** -- you do not create them. On a standard OpenShift cluster you build them yourself with NNCPs.
- **Cannot be a primary network.** Localnet is `role: Secondary` only, and the API enforces it. The API server returned this:

    ```
    $ oc create --dry-run=server -f localnet-primary.yaml
    The ClusterUserDefinedNetwork "probe" is invalid:
    * spec.network.localnet.role: Unsupported value: "Primary": supported values: "Secondary"
    ```

- **Pods can attach, but get no address automatically.** With `ipam.mode: Disabled`, OVN assigns nothing. See [Pods on a Localnet Network](#pods-on-localnet).
- Covered in detail in [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md).

**IBM's prerequisites page describes building the bridge and bridge mapping. On ROVS, check first.** IBM's [Prerequisites for configuring OVN User-Defined Networks](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-udn-prerequisites) walks through *"Applying the bridge configuration"* and *"Applying the bridge-mapping configuration"* as one-time cluster tasks, with no caveat marking them out as unnecessary on a managed ROVS cluster. On a ROVS cluster both already existed and were `Available / SuccessfullyConfigured`, created by the add-on:

```
$ oc get nncp
NAME        STATUS      REASON
br-eth1     Available   SuccessfullyConfigured
vpc-vlans   Available   SuccessfullyConfigured

$ oc get nncp vpc-vlans -o jsonpath='{.spec.desiredState.ovn.bridge-mappings}{"\n"}'
[{"bridge":"br-eth1","localnet":"vpc-vlans","state":"present"}]
```

Read them; do not re-apply them. [22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md) is written as *verify*, not *build*, for exactly this reason.

## The role field: primary or secondary

Every CUDN and UDN has a `role` field that determines how the network relates to the pod's default network.

**Secondary** is the most common role for VMs. The network provides an additional interface alongside the default `eth0`. The VM gets `eth0` on the pod network plus one or more secondary interfaces on CUDNs or UDNs. For VM workloads on ROVS, you will almost always use `role: Secondary`.

**Primary** replaces the default pod network for pods in matching namespaces. This is an advanced configuration that changes how the primary interface works. Use it with caution and only when you have a specific requirement.

!!! important "A primary UDN needs a namespace label that cannot be added later"
    Every namespace selected by a primary UDN or CUDN must carry the label:

    ```yaml
    k8s.ovn.org/primary-user-defined-network: ""
    ```

    Red Hat: *"This label cannot be updated, and can only be added when the namespace is created."*
    So you cannot label an existing namespace into a primary UDN, and `oc label` on a namespace that
    already exists will not do it. Create the namespace and the label in one object:

    ```bash
    cat <<EOF | oc apply -f -
    apiVersion: v1
    kind: Namespace
    metadata:
      name: my-primary-ns
      labels:
        k8s.ovn.org/primary-user-defined-network: ""
    EOF
    ```

    If the namespace is to use an existing cluster UDN, add whatever labels that CUDN's
    `spec.namespaceSelector` matches as well. Source:
    [Best practices for ClusterUserDefinedNetwork CRs](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/multiple_networks/primary-networks)
    ([`nw-cudn-best-practices.adoc`](https://github.com/openshift/openshift-docs/blob/enterprise-4.21/modules/nw-cudn-best-practices.adoc)).

## Pods on a Localnet Network {#pods-on-localnet}

The statement "regular pods cannot attach to a localnet UDN" is false. The pattern is documented by both vendors and works.

What is true:

- **The attachment succeeds.** A pod attached to a localnet CUDN gets an interface. It is admitted and it runs. This is the pod event stream for an ordinary Deployment, not a VM, attaching to a localnet CUDN with `ipam.mode: Disabled` on a ROVS cluster:

    ```
    $ oc get events -n scratch-w3c-net --sort-by=.lastTimestamp
    Normal  AddedInterface  pod/scratch-w3c-rtr-...  Add eth0 [172.17.2.158/24] from ovn-kubernetes
    Normal  AddedInterface  pod/scratch-w3c-rtr-...  Add ext []  from scratch-w3c-net/scratch-w3c-ln
    Normal  AddedInterface  pod/scratch-w3c-rtr-...  Add int1 [] from scratch-w3c-net/scratch-w3c-l2
    Normal  Started         pod/scratch-w3c-rtr-...  Started container scratch-w3c-rtr
    ```

- **Nothing gives it an address.** Note the empty brackets: `Add ext []`. Localnet runs with `ipam.mode: Disabled`, so OVN allocates nothing. The interface comes up, with a MAC and no IP. That empty `[]` is the whole of the "pods cannot attach" story.
- **So you assign one yourself.** Red Hat says exactly this: *"`localnet` subnets can be omitted. If omitted, users must configure static IP addresses for the pods. As a consequence, port security only prevents MAC spoofing."* ([Creating a localnet CUDN](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/multiple_networks/secondary-networks))

"Configure static IP addresses for the pods" is usually read as *run `ip addr add` in the container*, which needs `NET_ADMIN` and a startup script. It also works declaratively: an `ips` list in the Multus network-selection annotation makes the CNI configure the interface before the container starts. Against a localnet CUDN with `ipam.mode: Disabled`, this annotation:

```yaml
metadata:
  annotations:
    k8s.v1.cni.cncf.io/networks: '[{"name":"scratch-w3c-ln","interface":"ext",
                                    "ips":["192.168.199.251/24"]}]'
```

gave this event:

```
Normal  AddedInterface  pod/ln-target  Add ext [192.168.199.251/24] from scratch-w3c-net/scratch-w3c-ln
```

The address is in the brackets this time. The pod needed no capabilities and no script. Use this form for ordinary workloads. The in-container form is only needed where the workload must change its own addressing at runtime, as the router pod in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md) does.

VMs appear to "just work" only because a VM has a guest OS that takes an address by DHCP or has one configured statically inside it. A pod has neither unless you arrange it.

IBM is explicit that pods belong here too: *"An OVN Localnet network provides **virtual servers and pods** with direct VLAN access to the underlying VPC network infrastructure"*, and its own network design describes *"a **gateway pod** or virtual server that is connected to an OVN Localnet to provide ingress and egress to the VPC subnet and a VPC route"* -- which is precisely the router pattern in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md). ([Designing your network](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-network-design))

Two statements about pods and localnet are both defensible. "Pods cannot attach" is a fair description of the *outcome* if you attach one and configure nothing: an interface with no address, which fails quietly rather than refusing. "Localnet serves pods" is a fair description of what it is *for*. Only "the attachment is rejected" is false. Say which you mean.

## About `role: Secondary` and Red Hat's support statement {#role-secondary-support}

This section applies to every secondary CUDN in this series: chapters [23](23-cudn-localnet-networking.md), [24](24-cudn-layer2-networking.md), [26](26-network-policies-and-security.md), [27](27-egress-ip-and-firewall.md), [52](52-multi-network-vm-topologies.md), [55](55-ansible-for-vms.md), [60](60-end-to-end-localnet-vm.md), [61](61-end-to-end-layer2-isolated-vms.md) and [62](62-end-to-end-three-tier-app.md).

Red Hat's CUDN procedure says this about the `role` field, for both the Layer2 and the Layer3 examples:

> "`role`: Specifies `Primary` or `Secondary`. **`Primary` is the only `role` specification
> supported in 4.21.**"

— [Creating a ClusterUserDefinedNetwork CR by using the CLI](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/multiple_networks/primary-networks), 4.21. The sentence appears twice on that page, once under the Layer2 example and once under Layer3. Source module: [`nw-cudn-cr.adoc`](https://github.com/openshift/openshift-docs/blob/enterprise-4.21/modules/nw-cudn-cr.adoc).
<!-- ev: rh-role-sentence -->

Taken alone, that sentence would put every secondary CUDN in this series outside the supported envelope. Four things contradict it, three of them in Red Hat's own material:

- The same book's **support matrix for `ClusterUserDefinedNetwork` CRs** documents secondary behaviour in detail, feature by feature, rather than marking it unsupported.
- The **shipped CRD** carries validation rules that only make sense for secondary networks. The API server enforces them in both directions:

    ```
    # layer2 with role: Primary and ipam.mode: Disabled
    The ClusterUserDefinedNetwork "probe" is invalid: spec.network.layer2: Invalid value:
      "object": Disabled ipam.mode is only supported for Secondary network

    # layer2 with role: Secondary and reservedSubnets set
    The ClusterUserDefinedNetwork "probe" is invalid: spec.network.layer2: Invalid value:
      "object": reservedSubnets is only supported for Primary network
    ```

    A CRD that has a rule reserving one field *for* `Secondary` and another reserving a different field *away from* it is not a CRD in which `Secondary` is unsupported. ([openshift/ovn-kubernetes, release-4.21](https://github.com/openshift/ovn-kubernetes/blob/release-4.21/go-controller/pkg/crd/userdefinednetwork/v1/shared.go))

- **OpenShift Virtualization's own documentation** has a procedure for connecting a VM to a Layer 2 *secondary* network.
- **IBM publishes a ROVS tutorial built entirely on secondary CUDNs**: [Layer 2 secondary UDN examples for Red Hat OpenShift Virtualization](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-layer-2-secondary-udn-examples-for-red-hat-openshift-virtualization), a three-tier application on *"Cluster-User-Defined Network (CUDN) Layer 2 secondary networks"*. Checked 10 September 2026.
<!-- ev: ibm-secondary-tutorial -->

Secondary CUDNs were built and run on a ROVS cluster ([62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md) is the worked example, and [25](101-layer2-router-pod-verify-and-operate.md#what-actually-happens-when-you-run-this-measured) is another).

The configuration works, and this series uses it. Red Hat's 4.21 documentation has a sentence saying it is not supported, and a support engineer can quote it back to you.

For lab, test and internal workloads, use secondary CUDNs as this series shows. For anything where a support commitment matters, get the position in writing before you build the estate on it. If you need to stay unambiguously inside the stated envelope, a **primary** UDN is the documented path. Its cost is the namespace label that can only be set at creation, and a VM that no longer has the pod network as its default.

!!! warning "If you are migrating VMs, `Secondary` costs you IP preservation"
    MTV's **Preserve static IPs** works only on a **Layer 2 primary** UDN or CUDN. IBM states plainly that it *"does not work with secondary networks"* ([Migrate VMware VMs by using MTV](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-vsphere-openshift-migration)), and localnet networks do not support it either. If your migration plan depends on VMs keeping their existing addresses, that decision has to be made here -- before you build the network -- not at migration time. See [37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md#step-1-decide-your-target-topology-before-anything-else).

    A primary network is where the immutable namespace label in the primary UDN box becomes unavoidable: you cannot convert a namespace full of secondary-network VMs into a primary-network namespace.

## IPAM Modes

The `ipam.mode` field controls how IP addresses are assigned to interfaces on the network.

### Enabled

OVN assigns IP addresses from a configured subnet. You specify the subnet in the CUDN, and OVN hands out addresses automatically.

```yaml
ipam:
  mode: Enabled
  lifecycle: Persistent
subnets:
  - "10.10.10.0/24"
```

- OVN manages the IP pool and avoids conflicts.
- `lifecycle: Persistent` means the IP assignment persists across VM restarts.
- Good for Layer 2 networks where you want automatic IP management.

### Disabled

OVN does not assign IP addresses. You are responsible for configuring IPs on the VM's interface (through cloud-init, DHCP from an external server, or manual configuration).

```yaml
ipam:
  mode: Disabled
```

- **Typical for localnet**: the VPC DHCP server assigns IPs from the VPC subnet.
- **Common for Layer 2**: you configure static IPs through cloud-init or use your own DHCP server.
- OVN still assigns MAC addresses even when IPAM is disabled.

## Choosing a Topology {#choosing-a-topology}

Three topology and role combinations make sense for VMs. They differ in what they do well, and the choice is difficult to reverse once VMs have addresses.

### The three topologies compared

| | **1. VNIs on a VPC subnet** | **2. Layer 2 + a router or VNF** | **3. Layer 2 primary + OVN routing** |
|---|---|---|---|
| Built in | [23](23-cudn-localnet-networking.md), [31](31-vm-on-localnet.md) | [24](24-cudn-layer2-networking.md), [25 Option B](25-layer2-with-router-pattern.md), [32](32-vm-on-layer2.md) | [25 Option A](25-layer2-with-router-pattern.md) |
| CUDN shape | Secondary **localnet** | Secondary **Layer 2** (+ localnet for the router's outside leg) | **Primary** Layer 2 |
| VM address | A real **VPC subnet** address | OVN overlay (Geneve) | OVN overlay (Geneve) |
| Routing | VPC does it | Your router pod or VNF, plus VPC custom routes | OVN advertises the subnet over BGP, plus VPC routes |
| Addresses you set yourself | **Yes** | Yes | **No** -- `ipam.mode: Disabled` is secondary-only ([IPAM Modes](#ipam-modes)) |
| MTV keeps a migrated VM's address (Preserve static IPs) | **No** | **No** | **Yes** -- the only topology IBM documents it for, and the one it was tested on ([37](37-migrating-vms-with-mtv.md#what-the-setting-did-in-a-test)) |
| `NetworkPolicy` on the VM interface | **No** -- secondary | **No** -- secondary | **Yes** -- it is the primary network ([26](26-network-policies-and-security.md)) |
| Zone scope | **Single zone** -- a VNI does not float between zones ([14](14-vni-and-vlan-attachments.md)) | Overlay spans zones; live migration still does not ([41](41-live-migration.md)) | Same |
| Single point of failure | None in the data path | **The router pod** | None in the data path |
| Reaches Transit Gateway / Direct Link | **Automatically** -- it is a VPC address | Only via advertised custom routes ([18](18-transit-gateway-and-direct-link.md)) | Same |

Table: The three topologies that make sense for VMs
<!-- ev: preserve-static-ip-row -->

Read the two address rows and the `NetworkPolicy` row together, because they decide most designs. Only topology 3 gives you `NetworkPolicy` on the VM's own interface, and only topologies 1 and 2 let you set addresses yourself. A VM that MTV migrates keeps its address only on topology 3, and only under the conditions in [37](37-migrating-vms-with-mtv.md): the source VM powered on and running a VMware guest agent. A VM you must address by hand *and* police with in-cluster east-west policy has no single topology: you split the estate, accept guest firewalls, or re-address. Decide that before the migration plan, not after.

### Which topology fits which case

The table rows come from the chapters that build each topology; follow the links. The fit statements in the list are this series' own synthesis of those rows.

- **Migrating an existing VMware estate: topology 1.** VMs land on real VPC subnets with addresses you set, behave like VSIs to everything else in the VPC, and inherit VPC routing, Transit Gateway and Direct Link. A migrated VM gets a new address there: MTV does not preserve addresses on localnet ([37](37-migrating-vms-with-mtv.md)). It is the closest thing to an NSX VLAN-backed port group and the least new machinery (an approximate mapping for orientation, not an IBM statement). Its cost is no `NetworkPolicy` on that interface, and single-zone scope.
- **Traditional firewalling between segments: topology 2.** A VNF or router pod in the path gives the north-south enforcement point that topology 1 lacks in-cluster. Its cost is that the router pod is a real single point of failure, and you own it.
- **Greenfield VMs you will modernise: topology 3.** Dynamic addressing, ordinary `NetworkPolicy`, no appliance in the path. Its cost is that you cannot set addresses yourself. A migrated VM keeps its address only through MTV's Preserve static IPs, under the conditions in [37](37-migrating-vms-with-mtv.md).

These are not exclusive. One cluster can run all three in different namespaces, and a three-tier application may reasonably use more than one. [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md) works through why the tier boundary lands where it does.

IBM field material for ROVS additionally puts rough scale figures on topology 2: of the order of fifteen segments, and moderate north-south throughput compared with topology 1's direct VPC path. Those figures are not in IBM's published documentation. Directionally they match the mechanism, since topology 2 funnels north-south traffic through a pod. Treat the numbers as planning intuition rather than a supported limit, and measure your own.
<!-- ev: topology-judgements -->

## Throughput on secondary networks

### Same-node throughput: a secondary segment ran at about a third of the pod network
<!-- ev: iperf3-same-node -->

`iperf3` between two pods **on the same worker node** measures the virtual switching cost and not the physical fabric:

| Path | Throughput |
|---|---|
| Pod network, pod to pod | **58.3 Gbit/s** |
| Layer 2 secondary CUDN, same segment | **~20 Gbit/s** |

Table: iperf3 throughput between two pods on one worker node

The Layer 2 figure is two independent measurements on different segments, 19,987 and 20,223 Mbit/s, which agree closely.

That is the direction the field material claims, with a number on it. A secondary user-defined network is not free: on this cluster it cost roughly two thirds of the available same-node throughput compared with the pod network. Measure your own -- these numbers are from one cluster, one node, and one flow.

### A hand-rolled router pod forwarded between two Layer 2 secondary networks

A first run built two Layer 2 secondary segments with a router pod on both, a client on one and a server on the other. Every leg worked at about 20 Gbit/s, but traffic forwarded *through* the router never arrived, although `ip_forward` was on, the routes were correct, NAT was on and `rp_filter` was 0. A repeat of that run did not reproduce the failure.

The repeat used two Layer 2 secondary CUDNs with `ipam: {mode: Disabled}`, a privileged `centos:stream9` pod attached to both, and a client and a server pod, all on one worker. Every address was added by hand with `ip addr add`, the clients had a route to the far segment through the router, and the router had `1` in `/proc/sys/net/ipv4/ip_forward`. No NAT was used. Then `ping` through the router worked, and `iperf3` through it, three 10-second runs, received:

| Path | Received |
|---|---|
| Client to server **through the router** | **21.6, 22.1 and 22.2 Gbit/s** |
| Client to the router, one leg | 26.7 Gbit/s |

Table: iperf3 throughput through a router pod between two Layer 2 secondary networks

These figures were taken on one cluster, one worker and one flow. The sender side reported about 44 Gbit/s on the through-router runs; use the receiver figure.
<!-- ev: topology-2-router-pod -->

In [25](101-layer2-router-pod-verify-and-operate.md#the-router-pod-with-the-vpc-leg-measured), an `ips` entry in the annotation for the router's *own* interface made forwarded packets never reach the router. The first run here failed the same way.
<!-- ev: router-failure-cause -->

## Exploring the CUDN spec

Inspect the full CUDN spec with `oc explain`:

```bash
oc explain ClusterUserDefinedNetwork.spec.network
```

This shows all available fields for each topology type. This output was captured verbatim from a ROVS cluster:

```
GROUP:      k8s.ovn.org
KIND:       ClusterUserDefinedNetwork
VERSION:    v1

FIELD: network <Object>

DESCRIPTION:
    Network is the user-defined-network spec

FIELDS:
  layer2	<Object>
    Layer2 is the Layer2 topology configuration.

  layer3	<Object>
    Layer3 is the Layer3 topology configuration.

  localnet	<Object>
    Localnet is the Localnet topology configuration.

  topology	<string> -required-
    Topology describes network configuration.

    Allowed values are "Layer3", "Layer2" and "Localnet".
    Layer3 topology creates a layer 2 segment per node, each with a different
    subnet. Layer 3 routing is used to interconnect node subnets.
    Layer2 topology creates one logical switch shared by all nodes.
    Localnet topology is based on layer 2 topology, but also allows connecting
    to an existent (configured) physical network to provide north-south traffic
    to the workloads.
```

You can drill deeper into each topology:

```bash
oc explain ClusterUserDefinedNetwork.spec.network.localnet
oc explain ClusterUserDefinedNetwork.spec.network.layer2
```

## Example CUDN YAML

### Localnet

```yaml
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: cudn-localnet-vlan250
spec:
  namespaceSelector:
    matchExpressions:
    - key: kubernetes.io/metadata.name
      operator: In
      values: ["project-1", "project-2"]
  network:
    topology: Localnet
    localnet:
      role: Secondary
      physicalNetworkName: vpc-vlans   # read this off your cluster -- see below
      ipam:
        mode: Disabled
      vlan:
        mode: Access
        access:
          id: 250
```

This creates a localnet network that maps to the `vpc-vlans` OVS bridge mapping and tags traffic with VLAN 250. It is available in `project-1` and `project-2`. VMs get IPs from the VPC subnet, not from OVN.

!!! important "Do not hardcode `physicalNetworkName` -- read it off the cluster"
    `physicalNetworkName` must exactly match the **bridge-mapping name** configured on your nodes. On ROVS the add-on creates that mapping. `vpc-vlans` (over the bridge `br-eth1`) is IBM's value in its localnet troubleshooting topic and was confirmed on a ROVS cluster, which is why it appears in the example. IBM has not committed to it, so confirm it on yours.

    The NNCP carries it declaratively, so you do not need `oc debug node`. This is the output from a ROVS cluster:

    ```
    $ oc get nncp
    NAME        STATUS      REASON
    br-eth1     Available   SuccessfullyConfigured
    vpc-vlans   Available   SuccessfullyConfigured

    $ oc get nncp vpc-vlans -o jsonpath='{.spec.desiredState.ovn.bridge-mappings}{"\n"}'
    [{"bridge":"br-eth1","localnet":"vpc-vlans","state":"present"}]
    ```

    The value you want is `localnet` -- here `vpc-vlans`. Use it verbatim. If you would rather read it straight from OVS on a node, `oc debug node/<node-name> -- chroot /host ovs-vsctl get Open_vSwitch . external_ids:ovn-bridge-mappings` prints the same pair as `<mapping-name>:<bridge-name>`.

**VLAN ID rules.** The `vlan.access.id` here must match the `--vlan` on the VNI attachment exactly. The valid range is **1-500**. IBM's tutorial says *"Do not use `VLAN 1`"* and *"Use VLANs in the range 2 - 500. VLANs 501 - 4094 are currently restricted"* ([Localnet UDN examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples)), so treat it as **2-500**. A VLAN ID must be unique per VPC subnet. See [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md).

### Layer 2 with IPAM disabled

```yaml
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: cudn-layer2-internal
spec:
  namespaceSelector:
    matchExpressions:
    - key: kubernetes.io/metadata.name
      operator: In
      values: ["project-1", "project-2"]
  network:
    topology: Layer2
    layer2:
      role: Secondary
      ipam:
        mode: Disabled
```

This creates an overlay L2 segment with no automatic IP assignment. VMs configure their own IPs (through cloud-init or manual configuration).

### Layer 2 with IPAM enabled

```yaml
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: cudn-layer2-managed
spec:
  namespaceSelector:
    matchExpressions:
    - key: kubernetes.io/metadata.name
      operator: In
      values: ["project-1", "project-2"]
  network:
    topology: Layer2
    layer2:
      role: Secondary
      ipam:
        mode: Enabled
        lifecycle: Persistent
      subnets:
        - "10.20.30.0/24"
```

This creates an overlay L2 segment where OVN assigns IPs from `10.20.30.0/24`. The `lifecycle: Persistent` setting ensures VMs keep the same IP across restarts.

## Where these come from

- [Creating a ClusterUserDefinedNetwork CR by using the CLI](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/multiple_networks/primary-networks)
- [`nw-cudn-cr.adoc`](https://github.com/openshift/openshift-docs/blob/enterprise-4.21/modules/nw-cudn-cr.adoc)
- [Prerequisites for configuring OVN User-Defined Networks](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-udn-prerequisites)
- [`nw-cudn-best-practices.adoc`](https://github.com/openshift/openshift-docs/blob/enterprise-4.21/modules/nw-cudn-best-practices.adoc)
- [Creating a localnet CUDN](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/multiple_networks/secondary-networks)
- [Designing your network](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-network-design)
- [openshift/ovn-kubernetes, release-4.21](https://github.com/openshift/ovn-kubernetes/blob/release-4.21/go-controller/pkg/crd/userdefinednetwork/v1/shared.go)
- [Layer 2 secondary UDN examples for Red Hat OpenShift Virtualization](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-layer-2-secondary-udn-examples-for-red-hat-openshift-virtualization)
- [Migrate VMware VMs by using MTV](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-vsphere-openshift-migration)
- [Localnet UDN examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples)

## Next steps

- **[22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md)** -- The OVS bridge and bridge mappings that localnet CUDNs require. **Pre-configured on ROVS** -- read this to verify them, not to build them.
- **[23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md)** -- Creating a complete localnet network for VPC-connected VMs.
- **[24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md)** -- Creating overlay L2 segments for isolated VM networks.
