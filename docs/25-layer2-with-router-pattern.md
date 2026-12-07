# Connect Layer 2 VMs to the VPC on ROVS with BGP routes
<!-- evidence: executed cluster=rovs-prod date=2026-10-08 note="Option A (BGP) was partly run on 2026-10-08: the enable-FRR patch, a placeholder FRRConfiguration, a RouteAdvertisements object, a primary Layer 2 CUDN and VPC routes to the workers. The step that relaxes isolation between namespaces (A2) was not run. A real BGP peer, a FortiGate pair, was run on 2026-11-02 (evidence file, real-bgp-peer-fortigate). ECMP routes, a worker drain and a worker reboot were measured on rovs-prod on 2026-10-08. Option B is on pages 100 and 101." -->
<!-- style: v1 -->

Choose between BGP and a router pod to connect a Layer 2 network on ROVS to the VPC, then set up the BGP option with FRR, a primary CUDN and VPC routes.

By the end of this page you have chosen between the two options and set up Option A: route advertisement turned on, a primary Layer 2 CUDN, and VPC routes to the workers.

![Diagram: Option A: VPC routes with the next hops 10.240.0.10 and 10.240.0.12 lead to the workers, an eBGP session joins FRR and the peer 10.240.0.21, and the primary Layer 2 CUDN green-net is advertised.](images/25/option-a-bgp.drawio.svg)

[Download the diagram](images/25/option-a-bgp.drawio.svg) to edit it in draw.io.

The diagram shows Option A. In the VPC, the routing table `udn-l2-routes` is attached to the subnet the workers sit on. It holds two routes to the same destination, `10.203.0.0/16`, with priority 1, action `deliver` and the same zone: `udn-route0` via `10.240.0.10` and `udn-route1` via `10.240.0.12`, which are worker addresses. The cluster security group `kube-<CLUSTER_ID>` allows inbound TCP and ICMP from `10.203.0.0/16`. A BGP peer at `10.240.0.21`, ASN 65001, peers with the cluster over eBGP. On the cluster, the `FRRConfiguration` `bgp-config` in `openshift-frr-k8s` sets ASN 65000, that neighbour and eBGP multihop. The `RouteAdvertisements` object `advertise-cudns` selects the `FRRConfiguration` objects and the networks that carry the label `advertise: "true"`, and advertises the pod network. The namespace `green` holds the primary Layer 2 CUDN `green-net`, subnet `10.203.0.0/24`, with that label.

## The series

- [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md): this page. Choose between the two options and set up Option A, with the measured ECMP routes.
- [100 -- Build a router pod to connect Layer 2 VMs on ROVS](100-layer2-router-pod-build.md): Option B, the router pod: architecture, Steps 1 to 5 and how the Deployment works.
- [101 -- Check and troubleshoot the Layer 2 router pod on ROVS](101-layer2-router-pod-verify-and-operate.md): what the router pod did when run, the VPC leg, updating, troubleshooting, a VMware comparison and cleanup.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **CUDN** (ClusterUserDefinedNetwork): a network that the cluster defines. This page uses Layer 2, localnet, primary and secondary CUDNs.
- **Layer 2 CUDN**: an isolated overlay. It exists entirely within OVN, with no physical network mapping and no VPC subnet association.
- **Localnet CUDN**: a CUDN that is mapped directly to a VPC subnet.
- **Primary and secondary network**: the role of a CUDN. A primary network is the namespace default and needs an immutable namespace label. With a secondary network, VMs keep a pod-network primary interface.
- **UDN** (User Defined Network): the namespace-level counterpart of a CUDN, named in IBM's page titles that this page cites.
- **OVN-Kubernetes**: the cluster network configuration that the Option A patch changes. OVN is Open Virtual Networking.
- **BGP** (Border Gateway Protocol): the protocol that advertises the network's subnet into the VPC. **eBGP** is a session between two different ASNs, and **iBGP** is a session with the same ASN on both sides. An **ASN** is an autonomous system number.
- **FRR** (Free Range Routing): the routing provider that OVN-Kubernetes uses for BGP.
- **VNI** (virtual network interface): the VPC resource that Option B's Step 2 creates and attaches to the cluster on a VLAN, so the VPC knows about the router's traffic.
- **SCC** (SecurityContextConstraints): an OpenShift security policy. The router's SCC grants `NET_ADMIN`, `NET_RAW` and `SYS_MODULE`.
- **PDB** (PodDisruptionBudget): a policy that keeps at least one router pod available during cluster maintenance.
- **IPAM** (IP address management): the assignment of an address to an interface. With `ipam.mode: Disabled`, nothing assigns one.
- **MTV** (Migration Toolkit for Virtualization): the migration tool referred to in the comparison table.

## Choose between the two options

A Layer 2 CUDN is an isolated overlay. VMs on a Layer 2 network can talk to each other, but they cannot reach VPC subnets, the internet, or on-premises networks. Two documented ways connect such a network to the VPC, and they are quite different.

| | Layer 2 **primary** + BGP route advertisement (Option A) | **Router pod** on a Layer 2 secondary network (Option B) |
|---|---|---|
| What carries traffic | OVN itself, advertising the network's subnet over BGP with FRR | A pod with a NIC on each network and IP forwarding |
| Privileged pod required | No | **Yes**, plus a custom SCC |
| VPC resources needed | A routing table with static routes to the worker node IPs | A reserved IP, a VNI attached to the cluster, and a VPC route |
| Network role | `Primary` (namespace default, immutable label required) | `Secondary` (VMs keep a pod-network primary) |
| MTV can preserve a migrated VM's static IP | Yes | No |
| Single point of failure | No pod in the data path | The router pod, mitigated by a Deployment and PDB |
| What ran on ROVS | The configuration ran on a ROVS cluster. | The pod attached to both CUDNs and forwarded between them. The VPC leg (VNI and route) ran later with a smaller pod. See [What actually happens when you run this](101-layer2-router-pod-verify-and-operate.md#what-actually-happens-when-you-run-this-measured) and [The router pod with the VPC leg](101-layer2-router-pod-verify-and-operate.md#the-router-pod-with-the-vpc-leg-measured). |
| IBM's documentation position | **IBM publishes the enabling procedure** in [UDN prerequisites](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-udn-prerequisites) and a worked [Layer 2 primary UDN tutorial](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-layer-2-primary-udn-examples-for-red-hat-openshift-virtualization) | IBM's network design names *"a gateway pod ... connected to an OVN Localnet"*, but **publishes no procedure for building one**. See [Option B](100-layer2-router-pod-build.md#option-b-the-router-pod-pattern) |

Table: The two ways to connect a Layer 2 network to the VPC
<!-- ev: options-table -->

Option A is the better-documented of the two: IBM publishes both the cluster prerequisite and a worked example. Option B is the only answer if the VMs must keep the pod network as their primary interface. It is built from a shape IBM names, not a procedure IBM ships.

Option A was run in part on ROVS: the patch that enables FRR, a placeholder `FRRConfiguration`, a `RouteAdvertisements` object, a primary Layer 2 CUDN and VPC routes to the workers. Option B was run in two passes: the in-cluster half first, and the router pod with the VPC leg later.
<!-- ev: run-summary -->

This page covers the BGP pattern. The router pod pattern is on [100 -- Build a router pod to connect Layer 2 VMs on ROVS](100-layer2-router-pod-build.md) and [101 -- Check and troubleshoot the Layer 2 router pod on ROVS](101-layer2-router-pod-verify-and-operate.md). Other teams' names in the captured output on this page are replaced with this series' example names (`team-alpha-*`). Only the names changed. Every other value is as captured.

## Option A: Layer 2 Primary with BGP Route Advertisement

In Option A, the Layer 2 network is the namespace's **primary** network. OVN-Kubernetes advertises its subnet into the VPC over BGP, using the FRR (Free Range Routing) provider. VPC static routes then point that subnet at the worker node IP addresses, so return traffic finds its way back.

Nothing sits in the data path except OVN. There is no privileged pod, no custom SCC, and no VNI to attach.

### IBM publishes the FRR patch

IBM's [Prerequisites for configuring OVN User-Defined Networks on Red Hat OpenShift on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-udn-prerequisites) is a `virtualization-solutions` topic in the ROVS documentation set. It carries a step called *"Installing the FRR OVN Router Pod"*, which reads:

> "Patch the Red Hat OpenShift on IBM Cloud cluster to expose the Free Range Routing (FRR)
> option in the Open Virtual Networking (OVN) pod. Apply the following patch to enable FRR as an
> additional routing provider and route advertisements in the OVN-Kubernetes configuration."

The step is followed by the exact `oc patch` command in A1, character for character. The same page also carries A2 (*"Enabling inter-namespace networking"*) and A4 (*"Enabling route advertisements selector"*). Its introduction states: *"All tasks described in this tutorial are performed once per cluster."*

The configuration was also live on a ROVS cluster (offering `openshift-vs`):

```
$ oc get network.operator.openshift.io cluster -o jsonpath='{.spec}' | jq
"additionalRoutingCapabilities": {"providers": ["FRR"]},
"defaultNetwork": {"ovnKubernetesConfig": {
    "routeAdvertisements": "Enabled", "mtu": 8900 }}

$ oc get pods -n openshift-frr-k8s
NAME                                     READY   STATUS    RESTARTS   AGE
frr-k8s-65gqc                            7/7     Running   0          28d
frr-k8s-9kv7j                            7/7     Running   0          28d
frr-k8s-statuscleaner-7b957d85cb-nbm95   1/1     Running   0          28d
frr-k8s-z7t2n                            7/7     Running   0          28d

$ oc get cm ovn-kubernetes-config-overrides -n openshift-network-operator -o jsonpath='{.data}'
{"advertised-udn-isolation-mode":"loose"}

$ oc get routeadvertisements
NAME              STATUS
advertise-cudns   Accepted
```

The output shows a fourth pod: a `frr-k8s-statuscleaner` Deployment beside the three-node DaemonSet. The cluster was 37 days old and the FRR workloads had been up for 28 of them. The API server did not reject the patch, and IBM's reconcilers did not revert it. Those are the two failure modes people expect on a managed cluster.
<!-- ev: ibm-frr-patch -->

### Documentation is not a support commitment

IBM documenting the procedure in its own `virtualization-solutions` set is a far stronger position than "undocumented but it works", which is where `useMultiNetworkPolicy` in [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md) still sits.

The prerequisites page does not carry an applies-to banner (no *"Virtual Private Cloud / bare metal worker nodes only"* block). It presents the OVS bridge and bridge-mapping steps as universal, when a managed ROVS cluster already has both. Read it as a mixed-scope page: the FRR steps are yours to run, and the bridge steps are already done. If a production design depends on IBM holding this position through an add-on upgrade, get that in writing.
<!-- ev: support-position -->

### A1: Enable FRR and route advertisements

Run this once per cluster:

```bash
oc patch Network.operator.openshift.io cluster --type=merge \
  -p='{"spec":{"additionalRoutingCapabilities":{"providers":["FRR"]},"defaultNetwork":{"ovnKubernetesConfig":{"routeAdvertisements":"Enabled"}}}}'
```

If the patch is rejected or silently reverted on your cluster, stop here. That is your answer about supportability, and Option B is your fallback.

### A2: Relax UDN isolation between namespaces

By default a UDN is isolated from every other namespace. Advertised UDNs need that relaxed. IBM's prerequisites page carries this step.

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  namespace: openshift-network-operator
  name: ovn-kubernetes-config-overrides
data:
  advertised-udn-isolation-mode: "loose"
```

Applying the ConfigMap made the network operator roll the `ovnkube-node` pods one node after another, about a minute each, and the operator was `Progressing=False` again 61 seconds after the apply. Without it, a VPC instance could not reach a VM on the advertised Layer 2 network: the pings failed and the worker answered `Time to live exceeded`, because the packet had no route into the network and looped back out through the VPC. With it, 20 of 20 pings from the instance to the VM succeeded.
<!-- ev: a2-loose-isolation -->

### A3: Create a BGP peering (or a placeholder)

If you have a router or hosted firewall in the VPC that speaks BGP, peer with it. If you do not, IBM's own example uses a placeholder peer purely to make route advertisement active:

```yaml
kind: FRRConfiguration
apiVersion: frrk8s.metallb.io/v1beta1
metadata:
  name: receive-all
  namespace: openshift-frr-k8s
spec:
  bgp:
    routers:
      - asn: 64512
        neighbors:
          - address: 172.22.0.1   # choose an address that is not in use
            asn: 64512
            disableMP: true
            toReceive:
              allowed:
                mode: all
```

The placeholder never established a session: `show bgp summary` listed it as `Active` with `Up/Down` of `never`, and the VM was not reachable from the VPC with it alone. A real peer made the difference. A GoBGP daemon (AS 64513, passive, `ebgp-multihop` to the three workers) on a VPC virtual server reached `Established` with all three workers within a minute, and received `10.203.0.0/24` from each. The FRR on the workers does not listen on TCP 179, so workers cannot peer with each other as a substitute, and the peer's security group needs inbound TCP 179 from the workers' subnet.
<!-- ev: a3-real-peer -->

A ROVS cluster had a real peering rather than a placeholder. It carries two fields that IBM's example omits:
<!-- ev: bgp-peering-live -->

```
$ oc get frrconfiguration bgp-config -n openshift-frr-k8s -o jsonpath='{.spec}' | jq
{
  "bgp": { "routers": [ {
      "asn": 65000,
      "neighbors": [ {
          "address": "10.240.0.21",
          "asn": 65001,
          "disableMP": true,
          "dualStackAddressFamily": false,
          "ebgpMultiHop": true,
          "toReceive": { "allowed": { "mode": "all" } }
      } ] } ] },
  "nodeSelector": {}
}
```

Because the two ASNs differ, this is an eBGP session, and `ebgpMultiHop: true` lets the peer sit more than one hop away. IBM's placeholder uses the same ASN on both sides (iBGP) and needs neither field. Three further `FRRConfiguration` objects named `ovnk-generated-*` appeared alongside it, one per node, each labelled `k8s.ovn.org/route-advertisements: advertise-cudns`. OVN-Kubernetes generates them from the `RouteAdvertisements` object in A4. Do not edit them.

### A4: Tell OVN which networks to advertise

Networks opt in with the label `advertise: "true"`:

```yaml
kind: RouteAdvertisements
apiVersion: k8s.ovn.org/v1
metadata:
  name: default
spec:
  nodeSelector: {}
  frrConfigurationSelector: {}
  networkSelectors:
    - networkSelectionType: ClusterUserDefinedNetworks
      clusterUserDefinedNetworkSelector:
        networkSelector:
          matchLabels:
            advertise: "true"
  advertisements:
    - "PodNetwork"
```

The name is arbitrary. The live object on a ROVS cluster was called `advertise-cudns` and carried the same spec. Check that it reached `Accepted`, because a `RouteAdvertisements` that OVN never validated looks exactly like one that did until you read the condition:
<!-- ev: routeadvertisements-accepted -->

```
$ oc get routeadvertisements
NAME              STATUS
advertise-cudns   Accepted

$ oc get routeadvertisements advertise-cudns -o jsonpath='{.status.conditions[?(@.type=="Accepted")].message}{"\n"}'
ovn-kubernetes cluster-manager validated the resource and requested the necessary configuration changes
```

## Option A: create the primary network and the VPC routes

### A5: Create the namespace and the primary CUDN

The namespace label `k8s.ovn.org/primary-user-defined-network` is **mandatory and immutable**. You cannot add it to an existing namespace or remove it later, and a namespace carrying it cannot run pods or VMs until a primary network exists for it.

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: green
  labels:
    k8s.ovn.org/primary-user-defined-network: ""
---
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: green-net
  labels:
    advertise: "true"
spec:
  namespaceSelector:
    matchExpressions:
      - key: kubernetes.io/metadata.name
        operator: In
        values:
          - green
  network:
    topology: Layer2
    layer2:
      role: Primary
      subnets:
        - 10.203.0.0/24
      ipam:
        lifecycle: Persistent
```

On a Layer 2 primary network, `ipam.mode` can only be `Enabled` (`Disabled` is rejected on anything but a secondary network). `subnets` is therefore mandatory, and OVN allocates from it, serving the guest its address over DHCP inside the segment. `lifecycle: Persistent` means that allocation does not change for the life of the VM. That is why MTV can preserve a migrated VM's address only on a primary network.

That is not the same as "no static IPs". The `layer2` section also accepts **`reservedSubnets`**, a list of CIDRs inside `subnets` *"reserved for static IP assignment, excluded from automatic allocation"*, whose addresses *"can still be requested through static IP assignment"*. It is accepted on `role: Primary` only.

Both halves were checked against the API server on a ROVS cluster, with `oc create --dry-run=server`:
<!-- ev: primary-ipam-dryrun -->

```
# layer2, role: Primary, ipam.mode: Disabled           -> rejected
spec.network.layer2: Invalid value: "object":
  Disabled ipam.mode is only supported for Secondary network

# layer2, role: Secondary, reservedSubnets set         -> rejected
spec.network.layer2: Invalid value: "object":
  reservedSubnets is only supported for Primary network

# layer2, role: Primary, subnets + reservedSubnets     -> accepted
clusteruserdefinednetwork.k8s.ovn.org/probe created (server dry run)
```

The third line is the one that matters for this page: `role: Primary` on a Layer 2 CUDN was accepted by this cluster.

Red Hat's [ClusterUserDefinedNetwork API reference](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/network_apis/clusteruserdefinednetwork-k8s-ovn-org-v1) says of `.spec.network.layer2.role`: *"Allowed value is `Secondary`."* That is a documentation defect. The shipped CRD marks the field `+kubebuilder:validation:Enum=Primary;Secondary` ([openshift/ovn-kubernetes, release-4.21](https://github.com/openshift/ovn-kubernetes/blob/release-4.21/go-controller/pkg/crd/userdefinednetwork/v1/shared.go)). Red Hat's own Multiple networks guide, its BGP examples, and [IBM's Layer 2 primary UDN page](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-layer-2-primary-udn-examples-for-red-hat-openshift-virtualization) all use `layer2: role: Primary`.

Do not "correct" `role: Primary` to `Secondary` to match the API reference. Everything in Option A depends on `role: Primary`, and changing it breaks the whole pattern.

### A6: Create the VPC routes

BGP advertises the subnet inside the cluster. The VPC still needs static routes that tell it the CUDN subnet lives behind the worker node IP addresses.

```bash
vpc_name="my-vpc"
zone="us-south-1"
cluster_id="<cluster-id>"      # from `ibmcloud ks clusters`

# Worker node IPs
ibmcloud ks workers --cluster $cluster_id

ibmcloud is vpc-routing-table-create $vpc_name --name udn-l2-routes

# Two ECMP routes per zone -- and two is the ceiling, not a per-worker rule.
# IBM: "At most, two routes per zone in a table can have the same destination, and only if
# both routes have an action of 'deliver'." So pick two worker node IPs; on a three-worker
# cluster you cannot add a third. See
# https://cloud.ibm.com/docs/vpc?topic=vpc-about-custom-routes
ibmcloud is vpc-routing-table-route-create $vpc_name udn-l2-routes \
  --name udn-route0 --action deliver --zone $zone \
  --destination 10.203.0.0/16 --priority 1 --next-hop 10.240.0.10

ibmcloud is vpc-routing-table-route-create $vpc_name udn-l2-routes \
  --name udn-route1 --action deliver --zone $zone \
  --destination 10.203.0.0/16 --priority 1 --next-hop 10.240.0.12
```

A route applies to traffic from the subnets that use its table. In the test, the two ECMP routes were added to the VPC's default routing table, which both the workers' subnet and the instance's subnet used, and the instance reached the VM with them. Attaching the table to the workers' subnet was not tested.
<!-- ev: a6-route-table -->

A new routing table does nothing until it is attached to a subnet:

```bash
ibmcloud is subnets
ibmcloud is subnet-update <SUBNET_ID> --rt <ROUTING_TABLE_ID>
```

Then open the cluster security group for the CUDN subnet range:

```bash
ibmcloud is security-groups        # find kube-<CLUSTER_ID>
ibmcloud is security-group-rule-add <SECURITY_GROUP_ID> inbound tcp --remote 10.203.0.0/16
ibmcloud is security-group-rule-add <SECURITY_GROUP_ID> inbound icmp --remote 10.203.0.0/16
```

Both rules are needed when an external router sends traffic back into the cluster through a worker that does not host the destination VM. In a test with a FortiGate pair as the BGP peer, a ping between two VMs through the router failed 0 of 10 times without the ICMP rule and passed 10 of 10 with it. A TCP connection failed 0 of 10 without the TCP rule and passed 10 of 10 with it. The cluster's built-in ICMP rule covers echo requests (type 8) only.
<!-- ev: real-bgp-peer-fortigate -->

## Two routes, one route, and a worker that goes away (measured) {#ecmp-measured}

The route table does not follow the workers' health. It does follow a worker that is down, though, as far as this section measured: with two routes, a rebooted worker cost no connections. With one route, it cost all of them for about five and a half minutes. Attach the routing table to every zone from which the network must be reachable.

The client was a pod holding a VNI in a test subnet in `eu-de-3`, with a custom routing table. The targets were a VM and 24 pods on a Layer 2 primary network (`172.16.252.0/24`), all on the third worker. Route advertisement was on, with the placeholder `FRRConfiguration` from A3. The next hops were the other two workers, so no target ran on a next hop.
<!-- ev: ecmp-measured -->

| Test | Result |
|---|---|
| One route, next hop a worker that is then **drained** (`oc adm drain`, finished in 87 s) | All 286 probes, taken before, during and after the drain, returned HTTP 200. A drained worker keeps forwarding. |
| Two routes, same destination, same priority, same zone (IBM accepted both) | All targets reachable. A packet capture on the second worker saw 21 of about 55 new connections, so the VPC does split flows between the two next hops. |
| One route, next hop a worker that is then **rebooted** | 0 of 9 targets reachable from 17:02:49 to 17:08:05 UTC, then 9 of 9 at 17:08:13 with no change made. The reboot began at 17:02:16. |
| Two routes, one next hop rebooted at the same time | 16 of 16 targets reachable in every sample (one every 5 to 7 seconds, 2 s timeout) for the whole reboot. |
| Two routes, one next hop an address with no machine behind it | 120 of 120 connections succeeded. |

Table: Results with one and two VPC routes to the workers

A second route protected the traffic from a worker that was rebooting. For an orderly reboot, traffic hashed to the rebooted worker was not black-holed.

The measurements do not cover these cases:

- A worker that hangs but keeps its network port up. An attempt to simulate it with a firewall rule on the worker failed, because OVN forwards this traffic inside Open vSwitch and the rule's counter stayed at 0.
- A reboot shorter than the sampling gap. A loss of less than about 5 seconds would not show in these samples.
- Two routes in different zones, or routes advertised to a transit gateway. IBM's page [Why are my ECMP routes not working?](https://cloud.ibm.com/docs/vpc?topic=vpc-rt-ts-ecmp) says two ECMP routes in different zones, advertised to a direct link or transit gateway, do not work as ECMP, and that both routes should be in the same zone.
- Draining the worker the VM runs on. The VM was not on a next hop.

## Where these come from

IBM statements on this page come from the following pages.

- [Designing your network for Red Hat OpenShift virtualization on IBM Cloud VPC](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-network-design).
- [Prerequisites for configuring OVN User-Defined Networks on Red Hat OpenShift on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-udn-prerequisites), for the Option A patch.
- [Layer 2 primary UDN tutorial](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-layer-2-primary-udn-examples-for-red-hat-openshift-virtualization), the worked example for Option A.
- IBM's pages on [custom routes](https://cloud.ibm.com/docs/vpc?topic=vpc-about-custom-routes) and [Why are my ECMP routes not working?](https://cloud.ibm.com/docs/vpc?topic=vpc-rt-ts-ecmp), for the VPC routes.
- Red Hat's [ClusterUserDefinedNetwork API reference](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/network_apis/clusteruserdefinednetwork-k8s-ovn-org-v1) and the [shipped CRD in openshift/ovn-kubernetes, release-4.21](https://github.com/openshift/ovn-kubernetes/blob/release-4.21/go-controller/pkg/crd/userdefinednetwork/v1/shared.go), for the primary network.

Quotes are verbatim; if one reads oddly, that is IBM's wording.

## Next steps

- [100 -- Build a router pod to connect Layer 2 VMs on ROVS](100-layer2-router-pod-build.md): Option B, the router pod, for VMs that keep the pod network as their primary interface.
