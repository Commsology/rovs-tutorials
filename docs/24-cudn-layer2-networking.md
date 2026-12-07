# Create a Layer 2 CUDN overlay network on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-09 -->
<!-- style: v1 -->

A Layer 2 CUDN is a Geneve overlay segment across every node of a ROVS cluster, with no physical network setup. Create one, then check how it behaves.

![Diagram: two VMs on a Layer 2 CUDN, one on each of two nodes, joined through the br-int switches on each node by a Geneve tunnel.](images/24/geneve-between-nodes.drawio.svg)

[Download the diagram](images/24/geneve-between-nodes.drawio.svg) to edit it in draw.io.

The diagram shows two nodes. On Node A, VM-1 at `10.10.10.5` uses its `int1` interface to reach a logical switch port for VM-1 on the OVS bridge `br-int`. On Node B, VM-2 at `10.10.10.6` does the same with a logical switch port for VM-2. A Geneve tunnel on UDP port 6081 joins the two `br-int` bridges.

## Terms used in this tutorial

- **CUDN** (ClusterUserDefinedNetwork): a cluster-wide network resource. A Layer 2 CUDN creates a Geneve-based overlay L2 segment across all nodes.
- **OVN** (Open Virtual Network): the networking layer that creates the single logical switch behind a Layer 2 CUDN.
- **Geneve**: the encapsulation technology OVN uses between nodes. The default pod network uses it too.
- **NAD** (NetworkAttachmentDefinition): the object the CUDN creates automatically in each namespace its selector matches.
- **NNCP** (NodeNetworkConfigurationPolicy): the physical network configuration that a Layer 2 CUDN does not need.
- **IPAM** (IP address management): the setting that decides whether OVN assigns IP addresses on the network (`ipam.mode`).
- **Secondary and primary role**: a `role: Secondary` network is an extra NIC on a VM that still has a pod-network primary. A `role: Primary` network replaces the pod network as the namespace default.
- **ESP** (Encapsulating Security Payload) and **SPI** (security parameter index): the IPsec packet type and the per-tunnel identifier carried in it.
- **SCC** (security context constraint): the OpenShift policy a privileged pod needs.

## What a Layer 2 CUDN does

When you create a Layer 2 CUDN, OVN creates a single logical switch that spans every node in the cluster. VMs attached to this network share a broadcast domain. They can ARP for each other, send broadcast traffic, and communicate as if they were on the same physical switch.

OVN encapsulates the L2 traffic in Geneve tunnels between nodes. This is the same encapsulation technology used by the default pod network and by NSX-T's overlay transport zones. A Layer 2 CUDN is used for internal VM-to-VM communication.

Key characteristics:

- **Purely software-defined.** No physical NIC configuration, no NNCP and no VPC resources are required. The CUDN in Step 2 was created with no VLAN, no VNI and no change to any NNCP.
- **Cluster-wide.** VMs on any node can reach each other at Layer 2. This was seen across two workers in [Step 6](#step-6-prove-the-positive-case-first).
- **No external path of its own.** The segment has no route to a VPC subnet or the internet unless you add one (see [No direct external connectivity](#no-direct-external-connectivity)).
- **No in-cluster policy as delivered.** A `role: Secondary` Layer 2 CUDN is not "isolated". It is unfiltered. Any workload in any namespace the CUDN's selector matches can reach any other, and **a `NetworkPolicy` will not stop it**. [Step 8](#step-8-apply-a-networkpolicy-and-test-again) shows this, and [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#what-actually-polices-a-secondary-cudn-nothing) repeats it.
- **Stretched across zones.** In a multi-zone cluster, the L2 segment spans all zones.
<!-- ev: evidence-labels -->

!!! warning "Stretched across zones does not mean migratable across zones"
    The overlay reaches every zone, but live migration on ROVS is **same-zone only**. A VM can talk to a VM in another zone over this network; it cannot be moved there without a shutdown. IBM also recommends single-zone deployments for virtualisation workloads, because cross-zone storage replication hurts VM performance ([Planning for OpenShift Virtualization](https://cloud.ibm.com/docs/openshift?topic=openshift-virt-plan)).

## Nothing here is ROVS-specific

Layer 2 CUDNs need no node-level network configuration: no OVS bridge, no bridge mapping, no VNI, no VPC resource. You create the CUDN and OVN does the rest.

This is the one networking topology in the series that behaves identically on ROVS and on a self-managed cluster. Nothing about it is pre-configured, restricted or managed by the `openshift-virtualization` add-on. One exception comes from the VPC under the workers, not from OpenShift: [IPsec ESP between VMs on different workers](#ipsec-esp-between-workers-measured) is mostly dropped.

## Create a Layer 2 CUDN

A Layer 2 CUDN takes two forms: IPAM disabled, where you address the VMs yourself, and IPAM enabled, where OVN assigns addresses.

### Step 1: Write the manifest with IPAM disabled

```yaml
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: cudn-layer2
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

### Step 2: Apply it

```bash
oc apply -f cudn-layer2.yaml
```

With IPAM disabled:

- OVN assigns **MAC addresses** to each VM interface but does **not assign IP addresses**.
- You configure IP addresses on the VM yourself, typically via cloud-init static network configuration.
- You have full control over the IP scheme on the network.
- **Do not add `subnets` alongside `mode: Disabled`.** The CRD rejects it. A server dry run on the cluster returned:

    ```
    The ClusterUserDefinedNetwork "..." is invalid: spec.network.layer2:
      Invalid value: "object": Subnets must be unset when ipam.mode is Disabled
    ```

### IPAM enabled (instead of Step 1)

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
        - "10.10.10.0/24"
```

With IPAM enabled:

- OVN assigns both **MAC addresses and IP addresses** from the configured subnet.
- `lifecycle: Persistent` ensures a VM keeps the same IP across restarts and live migrations.
- The IP is assigned at the OVN level and reported to the VM's interface. If your VM guest OS uses DHCP on the interface, it receives the OVN-assigned IP.

The generated NetworkAttachmentDefinition records both. This is it, read from the cluster after applying the Step 1 manifest with `subnets: ["10.211.10.0/24"]`:

```
$ oc get net-attach-def <cudn-name> -n <ns> -o jsonpath='{.spec.config}'
{"allowPersistentIPs":true,"cniVersion":"1.1.0",
 "name":"cluster_udn_<cudn-name>",
 "netAttachDefName":"<ns>/<cudn-name>",
 "role":"secondary","subnets":"10.211.10.0/24",
 "topology":"layer2","type":"ovn-k8s-cni-overlay"}
```

`lifecycle: Persistent` surfaces as `allowPersistentIPs: true`.

### Choose the address on a primary network

On a `role: Primary` network the VM has one interface, and OVN serves its address. You can still choose the address. Put the `network.kubevirt.io/addresses` annotation on the VM's **template** (`spec.template.metadata.annotations`), not on the VM. The key is the network name from `spec.template.spec.networks`.

The test network was a `role: Primary` Layer 2 CUDN with `subnets: ["10.77.0.0/24"]` and `ipam.lifecycle: Persistent`, in one new namespace. The namespace carried the label `k8s.ovn.org/primary-user-defined-network` from creation. The VM used `binding: {name: l2bridge}` and `pod: {}`:

```yaml
template:
  metadata:
    annotations:
      network.kubevirt.io/addresses: '{"ibmlead-l2p-net": ["10.77.0.50"]}'
```

Table: Address annotation tests on a primary Layer 2 CUDN

| Test | Result |
|---|---|
| VM started with the annotation | The VMI reported `10.77.0.50`. An `IPAMClaim` named `<vm>.<network>` held `10.77.0.50/24`. |
| `reservedSubnets` | Not set. The request for `.50` still worked. |
| Stop and start the VM | Same address. The claim stayed while the VM was stopped. |
| Live migration to another worker | Same address. |
| A second VM asked for the same address | Its pod never started. The event said `provided IP is already allocated`. The VMI stayed in `Scheduling`. |
| VM with no annotation | OVN gave it `10.77.0.3`. The address stayed the same after a stop and start. |
| Delete the VM | The `IPAMClaim` was deleted with it. |

**The last row matters.** In the tests the claim lived and died with the VM object: a stop kept the address and a delete did not. If you re-create a deleted VM and you need the old address, put the annotation on it again.
<!-- ev: primary-address-annotation -->

A Windows guest behaved the same way. The guest was a Windows Server 2022 evaluation guest (built from the Red Hat `windows-efi-installer` pipeline, with `qemu-guest-agent`) on a new `role: Primary` Layer 2 CUDN, `subnets: ["10.78.0.0/24"]`, `ipam.lifecycle: Persistent`, `l2bridge` binding, annotation `{"default": ["10.78.0.50"]}`.

Table: Address annotation tests with a Windows guest

| Test | Result |
|---|---|
| First boot | The guest agent reported `10.78.0.50` from inside Windows. Windows took it by DHCP; nothing was set in the guest. |
| Stop and start | Same address. The `IPAMClaim` stayed while the VM was stopped. |
| Live migration to another worker | Same address. The guest agent stayed connected. |
| A second VM asked for `10.78.0.50` | Its pod never started. The event was `ErrorAllocatingPod`. |
| Delete both VMs | The `IPAMClaim` was deleted. |

**A wrong annotation key was ignored without an error.** The first run used the CUDN name as the key, not the network name from the VM (`default`). OVN gave the guest `10.78.0.3`, and nothing reported a problem. If the VM has the wrong address, check the key first.
<!-- ev: windows-address-annotation -->

## How Layer 2 works

The diagram at the top of this page shows two VMs on different nodes communicating over a Layer 2 CUDN.

1. VM-1 sends an Ethernet frame to VM-2's MAC address.
2. OVS on Node A receives the frame on the logical switch port.
3. `ovn-controller` on Node A knows (from the southbound database) that VM-2's MAC is on Node B.
4. OVS encapsulates the frame in a Geneve packet and sends it to Node B's tunnel endpoint.
5. OVS on Node B decapsulates the frame and delivers it to VM-2's logical switch port.
6. VM-2 receives the original Ethernet frame.

From the VMs' perspective, they are on the same L2 switch. The Geneve encapsulation is invisible, with one exception on ROVS, described next.

### IPsec ESP between workers (measured) {#ipsec-esp-between-workers-measured}

**Plain IPsec ESP between two VMs on different workers was mostly dropped.** The test used bare metal workers in eu-de, with two Fedora VMs on a Layer 2 CUDN and manual transport-mode SAs.

Table: IPsec ESP between VMs, manual security associations

| | SPI pairs that worked |
|---|---|
| Plain ESP, VMs on different workers | 3 of 20 |
| Plain ESP, VMs on the same worker | 20 of 20 |
| ESP in UDP 4500 (NAT traversal), different workers | 20 of 20 SPIs arrived |

The Geneve packet carrying the ESP left one worker and never reached the other. Replayed by hand, the same packet arrived when its inner protocol was UDP or GRE, or when it was sent to a UDP port other than 6081. Whether a packet was lost depended on its ESP SPI and its inner destination address; about one SPI in five passed. No drop counter moved on either worker's network card.

IBM documents the outer case: *"On instances with other profiles, and on all bare metal servers, inbound and outbound ESP packets are always dropped"* ([IBM: security group limitations](https://cloud.ibm.com/docs/vpc?topic=vpc-using-security-groups#limitations-security-groups)). On these workers it also applied to ESP inside Geneve. **ESP sent inside UDP 4500 (NAT traversal) arrived for every SPI tested.**

A real IKE daemon gave the same result. The test used Libreswan 5.3.2 on two Fedora VMs on different workers, a pre-shared key and `esp=aes_gcm256`. Each round brought the tunnel down, brought it up (a new pair of SPIs) and sent three pings through it. A round passed if at least one reply returned.

Table: Libreswan rounds that passed, out of 20

| Network | `encapsulation=no` (plain ESP) | `encapsulation=yes` (ESP in UDP 4500) |
|---|---|---|
| Layer 2 CUDN, transport mode | 3 of 20 rounds | **20 of 20 rounds** |
| Pod network, tunnel mode | 1 of 20 rounds | **20 of 20 rounds** |

On the pod network each VM sits behind NAT and sees its own address as `10.0.2.2`, so the tunnel ran between two extra addresses on `lo` (`192.168.50.1` and `192.168.50.2`) and the peers were named by `leftid` and `rightid`. The daemon showed `ESPinUDP` and `NATD=...:4500` in the forced runs and plain `ESP` in the others.

`encapsulation=yes` was the only change between the failing and the passing column. The strongSwan option of the same kind (`forceencaps=yes`) was not run. Chapter [75 -- Compare four HA designs for a vSRX router on ROVS](75-vsrx-high-availability.md#encrypting-the-icl) shows the effect on an encrypted vSRX sync link.
<!-- ev: ipsec-esp -->

## MTU considerations

Geneve encapsulation adds overhead to each packet. On ROVS that overhead is absorbed by a jumbo-frame underlay rather than eating into a 1500-byte budget:

Table: MTU by layer on ROVS

| Layer | MTU |
|---|---|
| Worker node interfaces | **9000** |
| OVN, including Geneve-encapsulated overlay traffic | **8900** |

!!! warning "Do not set a guest MTU of 1400"
    A 1400-byte guest MTU belongs to a standard-MTU cluster. IBM fixes the ROVS MTU at 8900/9000 and states it **must not be changed**, at the cluster level or in the guest.

Leave the guest interface at its default. The CNI already sets it correctly.

### What a guest actually gets, measured {#what-a-guest-actually-gets-measured}

The test used two CentOS Stream 9 VMs, each with a single interface on a `role: Secondary` Layer 2 CUDN with `ipam.mode: Disabled` and static addresses from cloud-init, on **two different workers**. Inside the guest:

```
$ ip link show eth0 | head -1
2: eth0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 8900 qdisc fq_codel state UP mode DEFAULT group default qlen 1000
```

**The guest interface came up at 8900 on its own**, the same figure as the cluster's OVN MTU. You do not configure it.

Probing the largest unfragmented payload, cross-node:

```
$ ping -M do -s 8872 -c 2 192.168.100.11
PING 192.168.100.11 (192.168.100.11) 8872(8900) bytes of data.
8880 bytes from 192.168.100.11: icmp_seq=1 ttl=64 time=0.396 ms
8880 bytes from 192.168.100.11: icmp_seq=2 ttl=64 time=0.477 ms

$ ping -M do -s 8873 -c 1 192.168.100.11
PING 192.168.100.11 (192.168.100.11) 8873(8901) bytes of data.
ping: local error: message too long, mtu=8900
```

The working ICMP payload was **8872 bytes**: 8900 minus the 28-byte IP and ICMP headers. 8873 failed locally, before the packet left the guest. That is the arithmetic an 8900 MTU gives.

#### The NAD declares no MTU

A **localnet** CUDN's generated NetworkAttachmentDefinition carries `"mtu": 9000` explicitly. A **Layer 2 secondary** CUDN's NAD carried no `mtu` key at all, in either IPAM mode. This is the NAD as read from the cluster:

```
$ oc get net-attach-def <layer2-cudn> -n <ns> -o jsonpath='{.spec.config}'
{"cniVersion":"1.1.0","name":"cluster_udn_<layer2-cudn>",
 "netAttachDefName":"<ns>/<layer2-cudn>","role":"secondary",
 "topology":"layer2","type":"ovn-k8s-cni-overlay"}
```

The absence of the key is not the absence of a value. The interface still arrived at 8900, inherited from the cluster's OVN MTU (`oc get network.operator.openshift.io cluster -o jsonpath='{.spec.defaultNetwork.ovnKubernetesConfig.mtu}'` returned `8900`). The API documents this fallback: *"MTU is optional, if not provided, the globally configured value in OVN-Kubernetes (defaults to 1400) is used for the network"* ([ClusterUserDefinedNetwork API](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/network_apis/clusteruserdefinednetwork-k8s-ovn-org-v1)). The documented behaviour and the measured behaviour agree.
<!-- ev: guest-mtu -->

### IBM's CNI page says Layer 2 UDN does not support DHCP workloads

IBM's page on choosing a CNI says: *"Layer2 and layer3 user defined networks (UDN) are not supported with workloads that use DHCP, such as OpenShift Virtualization VMs."* ([IBM: Selecting a container network interface](https://cloud.ibm.com/docs/openshift?topic=openshift-cni)). The page is written for VPC clusters in general and does not mention ROVS. On a ROVS cluster used for this series, a Windows Server 2022 guest on a Layer 2 primary CUDN with IPAM enabled took its address by DHCP with nothing set in the guest (see [Choose the address on a primary network](#choose-the-address-on-a-primary-network)). IBM's sentence and that result disagree. This page does not know what IBM means by "not supported" here, so check the address your own guest receives.
<!-- ev: ibm-cni-udn-dhcp -->

## No direct external connectivity

A `role: Secondary` Layer 2 CUDN has no route off itself. VMs on this network can talk to each other, but the segment gives them no path to:

- VPC subnets
- The internet
- On-premises networks
- Other Layer 2 CUDNs

The test used a VM whose *only* interface was on such a CUDN, with nothing else on the segment:

```
$ ping -c 2 192.168.100.1        # the address a router pod would hold
From 192.168.100.10 icmp_seq=1 Destination Host Unreachable

$ ping -c 2 8.8.8.8
From 192.168.100.10 icmp_seq=1 Destination Host Unreachable

$ ip neigh
192.168.100.1 dev eth0 FAILED
192.168.100.11 dev eth0 lladdr 02:93:9d:63:e3:6c REACHABLE
```

The failure mode was diagnostic. `Destination Host Unreachable` with a `FAILED` neighbour entry means **ARP got no answer on the segment**: there is nothing at that address. That differs from a timeout (something dropped the packet further along) and from a refusal (something answered and said no). [32 -- Create a VM on a Layer 2 CUDN overlay network on ROVS](32-vm-on-layer2.md#step-3-verify-connectivity-positive-case-first) and [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md) both turn on telling these apart.
<!-- ev: no-external-path -->

!!! warning ""Isolated" is doing too much work in most descriptions of this topology"
    The segment has no external path **of its own**, and that is all. It is not a security boundary:

    - Every namespace the CUDN's `namespaceSelector` matches shares one flat, unfiltered L2 domain. [Step 6](#step-6-prove-the-positive-case-first) was run across two namespaces.
    - Nothing in the cluster filters it. See [Step 8](#step-8-apply-a-networkpolicy-and-test-again).
    - If the VM has any *other* interface (a pod network, a localnet attachment, the router pod in option 3 of the list that follows), that interface carries its own reachability, in both directions.

    A **primary** UDN is a different case: it has north-south egress of its own, and `NodePort`, `LoadBalancer` and `ExternalIP` Services reach into it from outside. [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md) measures both.

If your VMs need external connectivity, there are three options. They are described from [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md) and IBM's documentation, and the router pod in particular needs VPC resources:

1. **Also attach VMs to a localnet CUDN.** Give each VM a second interface on a localnet network for external traffic, using the Layer 2 interface for internal communication only. Every VM then needs its own VNI.
2. **Make the network a Layer 2 *primary* UDN and advertise it over BGP.** OVN-Kubernetes advertises the network's subnet with FRR, and VPC static routes point that subnet at the worker node IPs. It needs no privileged pod and no custom SCC, and it is the only option that lets MTV preserve a migrated VM's static IP. [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md) covers it.
3. **Deploy a router pod.** A pod with interfaces on both the Layer 2 CUDN and a localnet CUDN forwards between them. This is the original "router pattern", also covered in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md). It needs a privileged pod and a custom SCC.

### Secondary or primary changes what the network can do

Everything before this subsection describes a `role: Secondary` Layer 2 network. A `role: Primary` Layer 2 network replaces the pod network as the namespace default. Primary networks require a namespace label that can only be set when the namespace is created. They are OVN-addressed: `ipam.mode` must be `Enabled`, so OVN allocates and serves the address by DHCP, and the lease persists for the life of the VM. BGP route advertisement operates on them.

**Static addressing is still possible on a primary network**, via `reservedSubnets`. The CUDN API describes it as *"a list of CIDRs reserved for static IP assignment, excluded from automatic allocation"* and notes *"IPs from these ranges can still be requested through static IP assignment"*. The field is accepted on `role: Primary` only. See [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md) and the [ClusterUserDefinedNetwork API](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/network_apis/clusteruserdefinednetwork-k8s-ovn-org-v1).

## Verify the setup

These steps were run on a live ROVS cluster against a `role: Secondary` Layer 2 CUDN with `ipam.mode: Disabled`, spanning two scratch namespaces, with one VM in each on two different workers.
<!-- ev: verify-two-workers -->

### Step 3: Check the CUDN {#check-the-cudn}

List the CUDNs:

```bash
oc get clusteruserdefinednetwork
```

The output has a name and an age:

```
NAME                         AGE
scratch-w2b-cudn-layer2      6s
```

There is no `TOPOLOGY` or `STATUS` column. The CRD has no additional printer columns on 4.21, so the output says nothing about whether the network was actually created.

### Step 4: Read the conditions

Read the conditions instead:

```bash
oc get clusteruserdefinednetwork <name> \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.message}{"\n"}{end}'
```

```
NetworkAllocationSucceeded=True Network allocation succeeded for all synced nodes.
NetworkCreated=True NetworkAttachmentDefinition has been created in following namespaces: [scratch-w2b-l2a, scratch-w2b-l2b]
```

The `NetworkCreated` message names every namespace the selector matched. Read it as a selector check: if a namespace you did not intend appears there, your CUDN has reached someone else's project.

### Step 5: Check the auto-created NADs

```bash
oc get net-attach-def -A
```

```
NAMESPACE                  NAME                         AGE
scratch-w2b-l2a            scratch-w2b-cudn-layer2      7s
scratch-w2b-l2b            scratch-w2b-cudn-layer2      7s
```

There is one NAD per matched namespace, all with the same name and the same underlying network.

### Step 6: Prove the positive case first

**Confirm the destination is listening before you test anything else.** A VM that cannot reach a service looks identical whether the network is broken, the service never started, or a policy is doing its job. From the destination VM (`192.168.100.11`, on worker `...-000002a1`):

```
$ ip -br addr show eth0
eth0             UP             192.168.100.11/24 fe80::eca0:dc1c:9cba:4390/64

$ systemctl is-active l2-listener.service
active

$ ss -ltn | grep 5432
LISTEN 0      5            0.0.0.0:5432      0.0.0.0:*
```

### Step 7: Reach the destination from the source VM

Run this from the source VM (`192.168.100.10`, on worker `...-00000167`, **in a different namespace**):

```
$ ping -c 3 192.168.100.11
PING 192.168.100.11 (192.168.100.11) 56(84) bytes of data.
64 bytes from 192.168.100.11: icmp_seq=1 ttl=64 time=3.89 ms
64 bytes from 192.168.100.11: icmp_seq=2 ttl=64 time=0.840 ms
64 bytes from 192.168.100.11: icmp_seq=3 ttl=64 time=0.714 ms

--- 192.168.100.11 ping statistics ---
3 packets transmitted, 3 received, 0% packet loss, time 2058ms

$ curl -s -m 6 -o /dev/null -w "HTTP=%{http_code}\n" http://192.168.100.11:5432/
HTTP=200
```

This shows the page's central statement in one place: **two VMs, two namespaces, two workers, one Layer 2 segment, no VLAN, no VNI, no NNCP change.** The traffic crossed a Geneve tunnel between the workers and the guests saw an ordinary local subnet.

### Step 8: Apply a NetworkPolicy and test again {#step-8-apply-a-networkpolicy-and-test-again}

The same two VMs, unchanged, with this applied to the destination's namespace:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-all-ingress
  namespace: scratch-w2b-l2b
spec:
  podSelector: {}
  policyTypes:
  - Ingress
```

`podSelector: {}` selects every pod in the namespace, including the VM's `virt-launcher` pod. The policy was in force: an ordinary pod in that namespace went from answering `HTTP 403` to `curl` exit 28 the moment it was applied. And yet:

```
$ ping -c 2 192.168.100.11
2 packets transmitted, 2 received, 0% packet loss

$ curl -s -m 6 -o /dev/null -w "HTTP=%{http_code}\n" http://192.168.100.11:5432/
HTTP=200
```

**A `NetworkPolicy` does not police a Layer 2 secondary CUDN.** It polices the pod's *primary* network, which this is not. `MultiNetworkPolicy` is the resource for the job. It is off by default on ROVS, and it blocked and allowed traffic correctly on a Layer 2 secondary interface once turned on, but IBM says turning it on is not officially supported on ROVS ([26](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)). [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#what-actually-polices-a-secondary-cudn-nothing) has the full measurement and what to do instead.

Plan for this before you put two tenants on one Layer 2 CUDN. The CUDN's `namespaceSelector` is the only boundary you have, and it is all-or-nothing: every namespace it matches can reach every other.

### Step 9: Clean up {#clean-up}

The test VMs, the NetworkPolicy and the CUDN stay on the cluster until you remove them. Remove them in this order. A CUDN that a VM still uses is not removed: the delete is accepted, the CUDN stays pending with `NetworkCreated=False` and the message "network in use by the following pods", and it is removed only after the VMs are gone.
<!-- ev: cleanup-step -->


Delete the NetworkPolicy from Step 8. It denies all ingress to the destination namespace, so removing it restores normal traffic there:

```bash
oc delete networkpolicy deny-all-ingress -n scratch-w2b-l2b
```

Delete the source and destination VMs that you created for Steps 6 and 7, one in each namespace the CUDN selects:

```bash
oc delete vm <source-vm-name> -n <source-namespace>
oc delete vm <destination-vm-name> -n <destination-namespace>
```

A CUDN is cluster-scoped. Deleting a namespace does not remove it, so delete it by name. Deleting it also removes the auto-created NADs from every matched namespace:

```bash
oc delete clusteruserdefinednetwork cudn-layer2
```

If you also applied the IPAM-enabled manifest, delete that CUDN the same way:

```bash
oc delete clusteruserdefinednetwork cudn-layer2-managed
```

## VMware comparison

This is an approximate mapping for orientation, not an IBM statement.

Table: VMware terms and their Layer 2 CUDN counterparts

| VMware | ROVS Layer 2 CUDN |
|---|---|
| NSX overlay logical switch (VXLAN-backed) | Layer 2 CUDN (Geneve-backed) |
| NSX transport zone | The OVN cluster (all nodes participate) |
| VXLAN encapsulation | Geneve encapsulation |
| Port group on overlay segment | NAD auto-created by CUDN |
| VM on overlay segment -- needs NSX edge for external access | VM on Layer 2 CUDN -- needs router pattern for external access |
| MTU overhead from VXLAN (~50 bytes) | Geneve overhead absorbed by the 9000-byte underlay |

The key similarity is the operational model: you create a logical network segment that spans all hosts, with overlay encapsulation handling the transport. No changes to the physical network are needed. A Layer 2 CUDN is a single YAML resource.

## Where these come from

- IBM, [security group limitations](https://cloud.ibm.com/docs/vpc?topic=vpc-using-security-groups#limitations-security-groups): ESP packets on bare metal servers.
- Red Hat, [ClusterUserDefinedNetwork API](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/network_apis/clusteruserdefinednetwork-k8s-ovn-org-v1): the MTU fallback and `reservedSubnets`.

## Next steps

- **[25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md)**: two ways to give a Layer 2 network external reachability: BGP route advertisement on a primary network, or a router pod on a secondary one.
- **[26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md)**: controlling traffic between workloads.
- **[32 -- Create a VM on a Layer 2 CUDN overlay network on ROVS](32-vm-on-layer2.md)**: creating a VM that uses a Layer 2 CUDN.
