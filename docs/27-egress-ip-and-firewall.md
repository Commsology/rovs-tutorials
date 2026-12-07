# Control VM egress with EgressFirewall and EgressIP on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-14 -->
<!-- style: v1 -->

EgressFirewall filters a ROVS VM's primary network and EgressIP needs a bound VPC address. Neither covers a secondary network. See which control fits.

<!-- ev: scope-of-runs -->

OVN-Kubernetes offers two egress controls, one namespaced and one cluster-scoped. `EgressFirewall` decides which external destinations a namespace may reach. `EgressIP` pins the source address the outside world sees. This page leads with `EgressFirewall`, because that is the one that does useful work on ROVS. Most of the topologies this series teaches attach a VM to a secondary network, and `EgressIP` does not act on a secondary network.

![Diagram: three VM network attachments, where their egress traffic leaves, and whether EgressFirewall and EgressIP cover each one.](images/27/egress-coverage.drawio.svg)

[Download the diagram](images/27/egress-coverage.drawio.svg) to edit it in draw.io.

The diagram shows three of the five rows in the table under "Which control covers which traffic". For a VM on the primary pod network only, egress leaves through the node's OVN gateway router. EgressFirewall is shown working by a run. EgressIP is disputed and blocked by the ROVS obstacle. For a VM on a secondary localnet CUDN, egress leaves from the VM's own address on a real VPC subnet through the OVS bridge, and neither control applies. For a VM on a secondary Layer 2 CUDN, egress leaves through the overlay and then whatever you route it through. EgressFirewall does not apply, shown by a run, and EgressIP does not apply. The two primary-network CUDN rows and the Layer 3 row of the table are not drawn.

## Terms used in this tutorial

- **EgressFirewall**: a namespaced OVN-Kubernetes resource that limits the external hosts the pods in that namespace can reach.
- **EgressIP**: a cluster-scoped OVN-Kubernetes resource that pins the source address the outside world sees.
- **OVN-Kubernetes**: the network plugin of the cluster. It is the only network plugin available on ROVS.
- **CR** (custom resource): an object of a resource type such as `EgressFirewall`.
- **UDN** (UserDefinedNetwork) and **CUDN** (ClusterUserDefinedNetwork): networks the cluster defines for VMs and pods. The support tables in Red Hat's documentation list each as its own kind of CR.
- **Primary network** and **secondary network**: the `role` of a user-defined network, `Primary` or `Secondary`. In the secondary-only layouts on this page, the VM's default route leaves by the secondary interface.
- **Layer 2**, **Layer 3** and **localnet**: the topologies of a user-defined network. A localnet CUDN sits directly on a real VPC subnet. A Layer 2 secondary CUDN is a pure overlay with no VPC presence at all.
- **VNI** (virtual network interface): a VPC network interface that holds an address on a subnet and its security groups. Each ROVS worker gets two IBM-managed static VNIs.
- **ACL** (access control list): a rule that OVN installs in its network database.
- **SNAT** (Source Network Address Translation): rewriting the source address of outbound traffic.

## What the sources say about EgressIP

None of the network topologies in this series gets a working `EgressIP`, and the sources disagree about why.

Upstream OVN-Kubernetes marks `EgressIP` as "Not supported" on both Layer 2 and Localnet ([Egress IP, OVN-Kubernetes](https://ovn-kubernetes.io/master/features/cluster-egress-controls/egress-ip/)). Take that as the operating assumption for any Layer 2 or localnet network on this platform.

OpenShift 4.21's support matrix is more permissive. It reads as though the line is drawn at primary versus secondary, not at the topology:

| Table | Scope | `EgressIP` |
|---|---|---|
| 1.1 — *Primary network support matrix for `UserDefinedNetwork` and `NetworkAttachmentDefinition` CRs* | Primary | Layer2 ✓ · Layer3 ✓ |
| 1.2 — *Secondary network support matrix* | Secondary | Layer2 ✗ · Layer3 ✗ · Localnet ✗ |
| 1.3 — *Support matrix for `ClusterUserDefinedNetwork` CRs* | Primary | Layer2 ✓ · Layer3 ✓ |

Table: Red Hat's `EgressIP` support, from [OpenShift 4.21, *Multiple networks*, §1.2](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/multiple_networks/understanding-multiple-networks)

Section 3.1.3 of the same document lists *"Layer2 egress IP limitations (UserDefinedNetwork CRs only):"*: no default gateway, not on Google Cloud, and all traffic forwarded to a single gateway when there are multiple gateways. It presents them as caveats on a working feature, not as a non-feature. The parenthesis scopes those caveats to `UserDefinedNetwork` CRs, so they do not bind a CUDN.

Upstream OVN-Kubernetes contradicts that. Its [EgressIP page](https://ovn-kubernetes.io/master/features/cluster-egress-controls/egress-ip/) lists the supported configurations as the cluster default network and role-primary Layer 3 user-defined networks. It marks Layer 2 and Localnet "Not supported" with no role qualifier, and repeats it under Known Limitations: *"Layer 2 networks and localnet are not supported."* The upstream statement is therefore not about secondary networks only. Upstream says Layer 2 is unsupported at any role, which contradicts Red Hat's 4.21 matrix outright.

Red Hat's 4.21 support matrix is the one that ships. Upstream and the shipped documentation disagree about whether Layer 2 primary `EgressIP` works at all, so prove it on your own cluster before you depend on it.

No run on this page settled that conflict for Layer 2 primary. Testing `EgressIP` needs a node labelled `k8s.ovn.org/egress-assignable` and a cluster-scoped `EgressIP` object, and both are cluster-wide writes. The Layer 2 primary case is claimed by Red Hat's tables and contradicted upstream. A second, ROVS-specific obstacle sits in front of it regardless: see [Why EgressIP is unlikely to help on ROVS](#why-egressip-is-unlikely-to-help-on-rovs).

What this means for the topologies in this series:

- **Secondary CUDN**: [localnet](23-cudn-localnet-networking.md), [Layer 2](24-cudn-layer2-networking.md), and the router-pod pattern in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md). The VM's default route leaves by the secondary interface. Both sources agree `EgressIP` is out. `EgressFirewall` is out too, and a run showed it: see [Does an EgressFirewall cover a secondary CUDN? No](#does-an-egressfirewall-cover-a-secondary-cudn-no).
- **Layer 2 primary CUDN**: [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md#option-a-layer-2-primary-with-bgp-route-advertisement). `EgressFirewall` is in scope. `EgressIP` is disputed, and no run here tested it.
- **Primary pod network**: `EgressFirewall` is in scope, and the run on this page showed it working. `EgressIP` runs into the ROVS obstacle in [Obstacle 2](#obstacle-2-claiming-an-address-on-an-ibm-managed-vni).
<!-- ev: topology-bullets -->

## Which control covers which traffic

Work out which of your VM's interfaces carries the traffic you are trying to control. That decides the tool.

| VM network attachment | Egress traffic leaves via | `EgressFirewall` | `EgressIP` |
|---|---|---|---|
| Primary pod network only (`masquerade`) | The node's OVN gateway router | **Yes**, shown by a run | Disputed; blocked by the ROVS obstacle ([Obstacle 2](#obstacle-2-claiming-an-address-on-an-ibm-managed-vni)) |
| **Layer 2 primary CUDN** ([Option A](25-layer2-with-router-pattern.md#option-a-layer-2-primary-with-bgp-route-advertisement)) | The UDN's gateway router | **Yes**, inferred from Table 1.3; no run | Disputed: Table 1.3 says yes, upstream says Layer 2 is not supported |
| Layer 3 primary UDN or CUDN | The UDN's gateway router | **Yes**, from Tables 1.1 and 1.3; no run | Tables 1.1 and 1.3 say yes; no run |
| **Localnet CUDN (secondary)** | The VM's own address on a real VPC subnet, via the OVS bridge | **No**, Table 1.2 | **No**, Table 1.2 and upstream |
| **Layer 2 CUDN (secondary)** | The overlay, then whatever you route it through | **No**, shown by a run | **No**, Table 1.2 and upstream |

Table: Which egress control covers which VM network attachment

The two "No" rows are the secondary-network gap that [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#what-actually-polices-a-secondary-cudn-nothing) shows for `NetworkPolicy`. `MultiNetworkPolicy` is off by default on ROVS (it worked once turned on, but IBM does not officially support turning it on: [26](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)), so no in-cluster policy resource available as delivered filters a secondary network: no egress firewall, no egress SNAT and no ingress filter. `AdminNetworkPolicy` and `BaselineAdminNetworkPolicy` are served on the cluster checked. [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#what-actually-polices-a-secondary-cudn-nothing) records that both were tested in the Layer 2 run: each blocked the primary network and left the Layer 2 secondary address open. [What to use instead on a secondary network](#what-to-use-instead-on-a-secondary-network) covers the controls that do work.
<!-- ev: secondary-gap-summary -->

The primary rows are real topologies. [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md#option-a-layer-2-primary-with-bgp-route-advertisement) builds a `ClusterUserDefinedNetwork` with `topology: Layer2` and `role: Primary`, and [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md) names the same pattern as one of three ways to give a Layer 2 segment external connectivity. On that topology, everything on this page applies.

`EgressFirewall` is the closest thing OVN-Kubernetes has to a VMware NSX Gateway Firewall (Edge firewall) policy: ordered rules, explicit `Deny` actions, first match wins, filtering by destination CIDR or DNS name. It differs from `NetworkPolicy`, which is additive, unordered and allow-only. `EgressIP` is the equivalent of a static SNAT rule on an NSX T0 or T1 gateway: it maps traffic from a source network to a fixed uplink IP so that external ACLs can name one address. This is an approximate mapping for orientation, not an IBM statement.

## Prerequisites

- OpenShift 4.21 or later. ROVS floors at 4.21, and OVN-Kubernetes is the only network plugin available, not the default among several. `oc get network.config cluster -o jsonpath='{.status.networkType}'` returns `OVNKubernetes`.
- Cluster-admin permissions. `EgressFirewall` is namespaced but privileged. `EgressIP` is cluster-scoped.
- Both APIs are served on a stock ROVS cluster. Verify on your own:

```bash
oc api-resources | grep -iE 'egressfirewall|egressip'
```

The output on the cluster checked, with columns trimmed for width:

```
egressfirewalls              k8s.ovn.org/v1   true    EgressFirewall
egressips              eip   k8s.ovn.org/v1   false   EgressIP
```

`EgressFirewall` is namespaced (`true`) and `EgressIP` is cluster-scoped (`false`). That difference decides who can create one, and it is why the `EgressFirewall` could be run on a shared cluster and the `EgressIP` could not.

## EgressFirewall

`EgressFirewall` is a namespaced resource that limits the external hosts pods in that namespace can reach. Red Hat's description:

> "As a cluster administrator, you can use an *egress firewall* to limit the external hosts that some or all pods can access from within the cluster."
>
> — [OpenShift 4.21, How an egress firewall works in a project](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/network_security/egress-firewall)

Rules are an ordered array. The first rule that matches an egress connection applies, and later rules are ignored for that connection. This is first-match semantics, like an NSX gateway firewall section and unlike `NetworkPolicy`.

### Allow-list, deny everything else

This is the most common shape: a namespace that may reach your databases and a named vendor API, and nothing else.

```yaml
apiVersion: k8s.ovn.org/v1
kind: EgressFirewall
metadata:
  # The resource must be named "default" -- one per namespace.
  name: default
  namespace: project-1
spec:
  egress:
  # Rule 1: the OpenShift API server. Put this FIRST if you end with a
  # 0.0.0.0/0 Deny, or you will lock the namespace out of the API.
  #
  # `nodeSelector: {}` allows every address in every node's
  # k8s.ovn.org/host-cidrs annotation, and the API endpoint is one of them.
  # It survives the endpoint address changing; a hard-coded CIDR does not.
  - type: Allow
    to:
      nodeSelector: {}

  # Rule 2: the on-premises database subnet, PostgreSQL only
  - type: Allow
    to:
      cidrSelector: 10.0.5.0/24
    ports:
    - protocol: TCP
      port: 5432

  # Rule 3: IBM Cloud service network -- private DNS, NTP, updates.
  # Rule 4: IBM Cloud Cloud Service Endpoints.
  # Confirm both ranges against IBM's own list before you depend on them:
  # https://cloud.ibm.com/docs/infrastructure-hub?topic=infrastructure-hub-ibm-cloud-ip-ranges
  - type: Allow
    to:
      cidrSelector: 161.26.0.0/16

  - type: Allow
    to:
      cidrSelector: 166.8.0.0/14

  # Rule 5: a specific vendor API by DNS name
  - type: Allow
    to:
      dnsName: api.vendor.example.com

  # Rule 6: catch-all deny
  - type: Deny
    to:
      cidrSelector: 0.0.0.0/0
```

Apply it:

```bash
oc apply -f project-1-egress-firewall.yaml
```

### A 0.0.0.0/0 deny rule blocks the Kubernetes API too

Red Hat states:

> "If your egress firewall includes a deny rule for `0.0.0.0/0`, access to your OpenShift Container Platform API servers is blocked. You must either add allow rules for each IP address or use the `nodeSelector` type allow rule in your egress policy rules to connect to API servers."

Find the address to allow with:

```bash
oc get ep kubernetes -n default
```

The output on the cluster checked:

```
Warning: v1 Endpoints is deprecated in v1.33+; use discovery.k8s.io/v1 EndpointSlice
NAME         ENDPOINTS         AGE
kubernetes   172.20.0.1:2040   37d
```

The deprecation warning is expected on 4.21 and harmless. `oc get endpointslices -n default kubernetes` is the modern form.

On a ROVS cluster the control plane is hosted by IBM and reached through a per-node local endpoint. On the cluster checked, `oc get ep kubernetes -n default` returned `172.20.0.1:2040`. That address was not in the worker subnet `10.243.128.0/24`, not in the pod network `172.17.0.0/17`, and not in the service network `172.21.0.0/16`. An allow rule written against the worker subnet does not cover it, and the `0.0.0.0/0` deny then blocks the API as the Red Hat quote describes.
<!-- ev: api-endpoint -->

The address did appear in every node's host CIDR annotation:

```bash
oc get node <node> -o jsonpath='{.metadata.annotations.k8s\.ovn\.org/host-cidrs}'
# ["10.243.128.53/24","172.20.0.1/32"]
```

That is why the allow-list example uses `nodeSelector: {}` and not a CIDR. OVN-Kubernetes resolves an egress-firewall `nodeSelector` to the addresses in the selected nodes' `k8s.ovn.org/host-cidrs` annotation ([`util.GetNodeHostAddrs`](https://github.com/ovn-kubernetes/ovn-kubernetes/blob/master/go-controller/pkg/util/node_annotations.go)), so the rule covers the API endpoint and keeps covering it if the address changes.

If you prefer an explicit CIDR, read it off your own cluster and write it as a `/32`, here `cidrSelector: 172.20.0.1/32`, and re-check it after any cluster rebuild. Do not copy `10.243.128.0/24` from an older draft of this page.

## More EgressFirewall rule types

### The to field: three mutually exclusive options

`oc explain egressfirewall.spec.egress.to` on the live cluster lists these:

| Field | Meaning |
|---|---|
| `cidrSelector` | An IP range in CIDR notation. `dnsName` and `nodeSelector` must be unset. |
| `dnsName` | A domain name, optionally with a single leading `*` wildcard. `cidrSelector` and `nodeSelector` must be unset. |
| `nodeSelector` | Allows or denies traffic to the **node IPs** of the selected nodes. `cidrSelector` and `dnsName` must be unset. |

Table: The fields of the `to` block

`ports` is optional and takes `protocol` and `port`. Both are required when `ports` is present.

`oc explain egressfirewall.spec.egress.ports.protocol` describes the field as *"protocol (tcp, udp, sctp) that the traffic must match"*. The CRD's own pattern is `^TCP|UDP|SCTP$`, and the API rejected the lowercase form. The server dry run on the live cluster returned:

```
spec.egress[1].ports[0].protocol: Invalid value: "tcp":
  spec.egress[1].ports[0].protocol in body should match '^TCP|UDP|SCTP$'
```

Write `TCP`, `UDP` or `SCTP`, as the YAML examples on this page do.
<!-- ev: protocol-uppercase -->

## EgressFirewall limitations to plan around

These come from Red Hat's own limitations list, with the ROVS-specific consequence noted where there is one.

| Limitation | What it means on ROVS |
|---|---|
| One `EgressFirewall` CR per project, maximum 8,000 rules | A name pattern enforces it, not a count: the CR must be named `default`. A second CR was rejected at admission with `metadata.name: Invalid value: "second": metadata.name in body should match '^default$'`. Merge everything for a namespace into that one ordered array. |
| Rules do not apply to traffic through Routes | Anyone able to create a `Route` can point it at a forbidden destination and bypass the policy. Control `Route` creation with RBAC ([51 -- Control VM access and tenant isolation on ROVS with RBAC](51-rbac-and-multitenancy.md)). |
| Does not apply to the host network namespace | Pods with `hostNetwork: true` are unaffected. This is irrelevant for VMs, which never run host-networked. |
| **Shared gateway mode: return ingress replies are affected by egress rules** | ROVS runs shared gateway mode: `oc get network.operator cluster -o jsonpath='{.spec.defaultNetwork.ovnKubernetesConfig.gatewayConfig.routingViaHost}'` returned `false`. If a rule drops the destination IP of an ingress reply, that reply is dropped. A tight allow-list can therefore break **inbound** connections you did not think you were touching. |
| A `0.0.0.0/0` deny blocks the API server | Allow the API range first, or use a `nodeSelector` allow rule. |
| External DNS resolution needs its own allow rule | If an affected pod resolves through a DNS server outside the cluster, add rules permitting that server's addresses. Local CoreDNS resolution is unaffected. |
| **Secondary CUDN traffic is not covered** | An `EgressFirewall` is programmed as ACLs on the namespace's *primary* network. A VM whose traffic leaves by a localnet or Layer 2 secondary interface was not filtered by it. See [Does an EgressFirewall cover a secondary CUDN? No](#does-an-egressfirewall-cover-a-secondary-cudn-no). |

Table: `EgressFirewall` limitations and their consequence on ROVS
<!-- ev: limitations-table -->

## Prove that an EgressFirewall works

The proof ran in the namespace `scratch-p4-egress`, from an ordinary `ubi9` pod (`cli-egress`). Run the positive case first: an egress test that fails proves nothing unless the same test succeeded a minute earlier.
<!-- ev: egressfirewall-proof -->

### Step 1: Record a baseline

With no `EgressFirewall` in the namespace, `oc get egressfirewall -n scratch-p4-egress` returned `No resources found`. `curl -s -m 6 -o /dev/null -w "HTTP=%{http_code}"` against three external addresses returned:

```
https://cloud.ibm.com/                 HTTP=302
https://1.1.1.1/                       HTTP=301
https://mirror.stream.centos.org/      HTTP=200
```

All three were reachable. This is the pre-firewall control. Without it, a later "dropped" result would show only that something was broken, not that the rule worked.

### Step 2: Apply an allow-list

The manifest has the shape of the allow-list example: node addresses so the API stays reachable, one CIDR, one DNS name and a catch-all deny.

```yaml
apiVersion: k8s.ovn.org/v1
kind: EgressFirewall
metadata:
  name: default
  namespace: scratch-p4-egress
spec:
  egress:
  - type: Allow
    to:
      nodeSelector: {}
  - type: Allow
    to:
      cidrSelector: 1.1.1.1/32
  - type: Allow
    to:
      dnsName: cloud.ibm.com
  - type: Deny
    to:
      cidrSelector: 0.0.0.0/0
```

### Step 3: Confirm the rules were programmed

An object that exists is not the same as rules in the datapath. Check the status:

```bash
oc get egressfirewall -n scratch-p4-egress
```

The output was:

```
NAME      EGRESSFIREWALL STATUS
default   EgressFirewall Rules applied
```

`oc describe` reports the status per node. The cluster had three nodes, and the node names are trimmed here to their last segment:

```
Status:
  Messages:
    kube-...-0000039f: EgressFirewall Rules applied
    kube-...-000002a1: EgressFirewall Rules applied
    kube-...-00000167: EgressFirewall Rules applied
  Status:  EgressFirewall Rules applied
```

### Step 4: Re-test the destinations and time the failure

`mirror.stream.centos.org` and a fourth address, `8.8.8.8`, are not in the allow-list, so a drop is the expected result for both. Curl's `%{time_total}` gives the wall-clock time, with `-m 15` as the cap:

| Destination | Rule | Result |
|---|---|---|
| `https://cloud.ibm.com/` | `dnsName` Allow | `HTTP=302`, **works, unchanged** |
| `https://1.1.1.1/` | `cidrSelector` Allow | `HTTP=301`, **works, unchanged** |
| `https://mirror.stream.centos.org/` | not allowed | `HTTP=000`, curl exit 28, `time_total=14.089196s`, **dropped** |
| `https://8.8.8.8/` | not allowed | `HTTP=000`, curl exit 28, `time_total=15.001530s`, **dropped** |
| DNS (`getent hosts cloud.ibm.com`) | none | still resolves: `95.101.176.160` |

Table: Results of the same destinations after the allow-list

The two allowed destinations answered as they had before the firewall existed, so the namespace was not simply broken. The two destinations that were not allowed hung for the full timeout and failed with exit 28. That is what a silent drop looks like from inside the guest, and it is not a fast, explicit refusal like a connection reset. A rule that is not taking effect would return the destination's normal response in well under a second. The `0.0.0.0/0` deny did not break cluster DNS, for the reason in [Inspect the ACLs OVN programmed](#inspect-the-acls-ovn-programmed).

## Inspect the ACLs OVN programmed

On ROVS there is no central OVN control-plane pod to talk to. Every node runs its own northbound database inside `ovnkube-node`, so use the pod label `app=ovnkube-node` and the `nbdb` container.

```bash
oc rsh -c nbdb -n openshift-ovn-kubernetes \
  $(oc get pods -n openshift-ovn-kubernetes -l app=ovnkube-node -o name | head -1) \
  ovn-nbctl --no-leader-only find ACL 'external_ids{>=}{k8s.ovn.org/name=scratch-p4-egress}'
```

The captured output, trimmed to the two rules that matter:

```
action              : allow
external_ids        : {"k8s.ovn.org/id"="default-network-controller:EgressFirewall:scratch-p4-egress:1",
                       "k8s.ovn.org/owner-type"=EgressFirewall, rule-index="1"}
match               : "(ip4.dst == 1.1.1.1/32) && inport == @a6256028491484507760"
name                : "EF:scratch-p4-egress:1"
priority            : 9999

action              : drop
external_ids        : {"k8s.ovn.org/id"="default-network-controller:EgressFirewall:scratch-p4-egress:3",
                       "k8s.ovn.org/owner-type"=EgressFirewall, rule-index="3"}
match               : "(ip4.dst == 0.0.0.0/0 && ip4.dst != 172.17.0.0/17) && inport == @a6256028491484507760"
name                : "EF:scratch-p4-egress:3"
priority            : 9997
```

Two things are worth reading closely.

**A 0.0.0.0/0 deny is exempted for the cluster network.** The drop rule's match is `ip4.dst == 0.0.0.0/0 && ip4.dst != 172.17.0.0/17`. OVN-Kubernetes carves the pod network out of the catch-all itself. That is why pod-to-pod traffic and cluster DNS survived the `0.0.0.0/0` deny in the proof. It also means an `EgressFirewall` is an egress control and not a way to isolate a namespace inside the cluster. Use `NetworkPolicy` for the in-cluster half.

**The `owner-controller` is `default-network-controller`.** Every ACL the `EgressFirewall` produced is owned by the default network controller and matched on the primary network's logical switch port. Nothing was programmed on any secondary network. [Does an EgressFirewall cover a secondary CUDN? No](#does-an-egressfirewall-cover-a-secondary-cudn-no) shows the consequence.

Read the controller's own logs for rejected or reconciled rules:

```bash
oc logs -n openshift-ovn-kubernetes -l app=ovnkube-node \
  -c ovnkube-controller --tail=200 | grep -i egressfirewall
```

### The label app=ovnkube-master returns nothing

Older material, including OpenShift 4.10-era blog posts and the internal draft this tutorial was ported from, reaches OVN through `-l app=ovnkube-master`. That label was retired. On a ROVS cluster the `openshift-ovn-kubernetes` namespace contained one workload: the `ovnkube-node` DaemonSet, three pods, labelled `app=ovnkube-node`.

```
$ oc get pods -n openshift-ovn-kubernetes -l app=ovnkube-master
No resources found in openshift-ovn-kubernetes namespace.
```
<!-- ev: ovnkube-master-label -->

ROVS runs OVN in interconnect mode. Each node is its own OVN zone (`k8s.ovn.org/zone-name` equals the node name), and the `ovnkube-node` pod carries `nbdb`, `sbdb`, `northd` and `ovnkube-controller` containers locally. The cluster manager that assigns egress IPs runs on IBM's managed control plane, which you cannot reach. [91 -- Debug OVN-Kubernetes and OVS networking on ROVS](91-ovn-debug-cheatsheet.md) has the full access pattern.

## Does an EgressFirewall cover a secondary CUDN? No

This is the measurement from [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#what-actually-polices-a-secondary-cudn-nothing). It was not part of the proof run, which used an ordinary pod and did not touch a secondary CUDN. The namespace carried the same `0.0.0.0/0`-deny `EgressFirewall` shape as the allow-list example. A VM in that namespace had its only interface on a `role: Secondary` Layer 2 CUDN, and its peer lived in a different namespace on a different worker.
<!-- ev: secondary-cudn-egressfirewall -->

```
$ ping -c 2 192.168.100.11
2 packets transmitted, 2 received, 0% packet loss

$ curl -s -m 6 -o /dev/null -w "HTTP=%{http_code}\n" http://192.168.100.11:5432/
HTTP=200
```

The destination is not in the pod network, not in the service network, and matches no `Allow` rule. If the `EgressFirewall` reached that interface, the catch-all `Deny` would have dropped the traffic. It did not.

An `EgressFirewall` is programmed on the namespace's primary network and nowhere else. In [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#what-actually-polices-a-secondary-cudn-nothing), an in-force `NetworkPolicy` had no effect on the same interface, and `MultiNetworkPolicy` is off by default. No cluster resource available as delivered on ROVS filters a secondary CUDN interface. `MultiNetworkPolicy` filtered it once turned on, though IBM does not officially support turning it on, as [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#what-actually-polices-a-secondary-cudn-nothing) shows.
<!-- ev: secondary-cudn-not-covered -->

### Test a deny rule on your own cluster

An accepted manifest is not proof of enforcement, the same caution that [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md) applies to network policies. Test from inside the guest, and test the allowed destination too.

```bash
virtctl -n project-1 ssh cloud-user@vm/app-vm-01

# Should succeed (allowed) -- run this FIRST
curl --max-time 5 https://api.vendor.example.com

# Should fail (blocked)
curl --max-time 5 http://203.0.113.1
```

If both succeed, the most likely explanation is that the VM's traffic is leaving by a secondary CUDN interface the firewall does not see, which is what happens on a secondary CUDN. Check where the guest's default route points:

```bash
ip route show default
ip -br addr
```

## Why EgressIP is unlikely to help on ROVS

There are two separate obstacles. The first rules out every secondary-network topology in this series. The second applies even where the topology is supported, including the Layer 2 primary CUDN in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md#option-a-layer-2-primary-with-bgp-route-advertisement). It is a ROVS-specific question that IBM does not answer.

### Obstacle 1: the topology, if your network is secondary

`EgressIP` is supported on the cluster default network and on `role: Primary` user-defined networks of either topology, and unsupported on every `role: Secondary` network.

A VM on a localnet or Layer 2 secondary CUDN sends its outbound traffic out that secondary interface. `EgressIP` acts on the gateway router for the namespace's primary network. The two never meet. If your VM also has a `masquerade` pod-network interface and something in the guest still routes over it, that narrow slice of traffic would be in scope, but it is not the traffic you are trying to give a stable source address to.

This obstacle does not apply to the Layer 2 primary CUDN in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md#option-a-layer-2-primary-with-bgp-route-advertisement). Obstacle 2 does.

### Obstacle 2: claiming an address on an IBM-managed VNI

Suppose your workloads are on the primary pod network or a primary CUDN, so obstacle 1 does not apply. `EgressIP` still has to put an address somewhere the VPC will honour, and on ROVS that place belongs to IBM.

**1. ROVS is not an "EgressIP cloud provider" as far as OVN-Kubernetes is concerned.** OVN-Kubernetes treats AWS, GCP, Azure and OpenStack specially. On those platforms it reads a `cloud.network.openshift.io/egress-ipconfig` annotation that the cloud network config controller publishes after reserving a secondary address on the instance's NIC through the cloud API. `IBMCloud` is not in that list:

```go
func PlatformTypeIsEgressIPCloudProvider() bool {
	return config.Kubernetes.PlatformType == string(ocpconfigapi.AWSPlatformType) ||
		config.Kubernetes.PlatformType == string(ocpconfigapi.GCPPlatformType) ||
		config.Kubernetes.PlatformType == string(ocpconfigapi.AzurePlatformType) ||
		config.Kubernetes.PlatformType == string(ocpconfigapi.OpenStackPlatformType)
}
```

— [`go-controller/pkg/util/ovn.go`](https://github.com/ovn-kubernetes/ovn-kubernetes/blob/master/go-controller/pkg/util/ovn.go), OVN-Kubernetes

On the cluster checked, `oc get infrastructure cluster -o jsonpath='{.status.platformStatus.type}'` returned `IBMCloud`, no node carried a `cloud.network.openshift.io/egress-ipconfig` annotation, and the `openshift-cloud-network-config-controller` namespace existed but was empty, with no deployment and no pods. Nothing reserves a VPC address on your behalf.
<!-- ev: how-checked -->

**2. The egress IP must fall inside the node's primary interface subnet, which is IBM's worker subnet.** With no cloud annotation, OVN-Kubernetes falls back to `k8s.ovn.org/node-primary-ifaddr`. On the cluster checked, every worker reported:

```bash
oc get node <node> -o jsonpath='{.metadata.annotations.k8s\.ovn\.org/node-primary-ifaddr}'
# {"ipv4":"10.243.128.53/24"}

oc get node <node> -o jsonpath='{.metadata.annotations.k8s\.ovn\.org/host-cidrs}'
# ["10.243.128.53/24","172.20.0.1/32"]
```

`10.243.128.0/24` was `worker-subnet-03`, the subnet IBM provisions the workers into. An egress IP outside it is not assignable to any node. An egress IP reserved in the VM subnet, such as `172.16.250.100`, is covered by no node's host CIDR, so it stays unassigned.
<!-- ev: how-checked -->

**3. The address would have to live on a static VNI you are forbidden to modify.** Each ROVS worker gets two IBM-managed VNIs. The eth0 VNI of a worker on the cluster checked read:

```
Name                        kube-...-00000167-1
Allow source IP spoofing    true
Reserved IP                 10.243.128.53   (one address, no secondaries)
Subnet                      worker-subnet-03
Target                      ...:containers_kubernetes_worker
```

`allow_ip_spoofing` was `true`, which means the VPC fabric forwards a packet whose source address is not the VNI's own, so outbound SNAT to a foreign address would not be dropped for spoofing. What this reading does not establish is the return path: the address is not a reserved IP on any VNI, so nothing in the VPC knows where to deliver replies addressed to it. Registering it would mean adding a secondary IP to a static VNI, and IBM's rule for those is in [90 -- CLI Cheatsheet](90-cli-cheatsheet.md): *"The static VNIs are not yours … Do not modify them: no floating IPs, no security group changes."*
<!-- ev: how-checked -->

### EgressIP works when the reserved address is bound to the node's VNI

On the second cluster, `EgressIP` claimed and used an additional VPC address on an IBM-managed static VNI, and return traffic was delivered, provided the reserved address was bound to that node's VNI.
<!-- ev: egressip-works -->

The read-only preconditions in Obstacle 2 all reproduced on the second cluster: `IBMCloud` platform type, an empty `cloud-network-config-controller` namespace, no cloud egress-ipconfig annotation, `node-primary-ifaddr` equal to the IBM worker subnet, and `allow_ip_spoofing=true` on the static VNI.

OVN did its half without complaint. The `EgressIP` was assigned to the labelled node within seconds, and OVN installed the matching SNAT. The rule mapped the test pod's address to the egress address and was owned by the EgressIP controller:

```
external_ip  : "10.250.0.200"
logical_ip   : "172.23.2.238"
external_ids : {"k8s.ovn.org/owner-type"=EgressIP,
                "k8s.ovn.org/name"="...-egress-test_...-egress/probe"}
```

This does not tell you whether IBM supports it. IBM documents nothing on the subject either way, and none of this is a support statement. It works; ask before you depend on it in production.

## How EgressIP works on ROVS

### How EgressIP works on the OVN primary network

**It is not a secondary IP alias on the node's interface.** For an egress IP hosted on the OVN primary network, OVN-Kubernetes installs logical router policies in `ovn_cluster_router` that reroute matching pod traffic to the egress node, then SNATs on that node's gateway router. Upstream's own words: *"If the Egress IP(s) are hosted on the OVN primary network then the implementation is redirecting the POD traffic to an egress node where it is SNATed and sent out."* The word "alias" does not appear in the upstream document. Red Hat states the opposite of the alias approach outright: *"Egress IP addresses must not be configured in any Linux network configuration files, such as `ifcfg-eth0`."*

**The overlay is Geneve, not GRE.** OVN-Kubernetes encapsulates east-west traffic in Geneve. On the live cluster:

```bash
oc get network.operator cluster \
  -o jsonpath='{.spec.defaultNetwork.ovnKubernetesConfig.genevePort}'
# 6081
```

### Try EgressIP on a primary network

For a namespace whose workloads are on a primary network, which is the pod network or a `role: Primary` UDN or CUDN, and with the reserved address bound to the node's VNI as [Bind the reserved address to the egress node's VNI](#bind-the-reserved-address-to-the-egress-nodes-vni) describes, the shape is:

```bash
# 1. Label the namespace
oc label namespace project-1 egress-group=production

# 2. Label at least one node as eligible to hold the address
oc label node <worker-node-name> k8s.ovn.org/egress-assignable=""

# 3. Confirm no node already holds the label (a fresh ROVS cluster has none)
oc get nodes -l k8s.ovn.org/egress-assignable
# No resources found
```

The comment in step 3 of the node-label commands reflects a reading of a live ROVS cluster: no worker carried `k8s.ovn.org/egress-assignable`. Step 2 of the node-label commands is a cluster-scoped write on a shared cluster. It makes a node eligible to host egress IPs for every namespace, not just yours. This page therefore describes the shape and does not demonstrate it on the shared cluster.

Create the `EgressIP`:

```yaml
apiVersion: k8s.ovn.org/v1
kind: EgressIP
metadata:
  name: production-egress
spec:
  # Must be inside the node's primary interface subnet -- read it from
  # k8s.ovn.org/node-primary-ifaddr, NOT from your VM subnet.
  egressIPs:
  - "10.243.128.200"

  namespaceSelector:
    matchLabels:
      egress-group: production

  # Optional. Omit to cover every pod in the matched namespaces.
  # podSelector:
  #   matchLabels:
  #     app: batch
```

Check whether it was assigned:

```bash
oc get egressip production-egress -o yaml
oc get egressip production-egress -o jsonpath='{.status.items[*].node}'
```

An empty `.status.items` means no node was willing to take it. The usual causes, in the order they occur on ROVS, are these: no node carries `k8s.ovn.org/egress-assignable`; the address is outside every node's `k8s.ovn.org/node-primary-ifaddr` subnet; or the address collides with a host address already in `k8s.ovn.org/host-cidrs`.

### Bind the reserved address to the egress node's VNI

The run on a ROVS cluster went both ways round:

| Reserved IP in the worker subnet | Result from a pod in the EgressIP namespace |
|---|---|
| reserved, **not** bound to a VNI | **times out**, `curl` exit 28 |
| reserved **and bound** to the egress node's VNI | **works**, HTTP 200, 5 ms |

Table: Result with and without binding the reserved IP to a VNI

A pod in a namespace with no EgressIP reached the same destination in 3 ms throughout, so the destination was never the variable.
<!-- ev: egressip-bind-vni -->

OVN claims the address and SNATs to it either way, and that half never depended on the VPC. What the VPC has to be told is where to deliver the return traffic. Without a binding it has no route for `10.250.0.200`, and the answer is dropped. The worker VNI already carries `allow_ip_spoofing=true`, which lets the node emit packets from an address that is not its primary, so both halves line up once the address is bound.

```bash
ibmcloud is virtual-network-interface-reserved-ip-bind "$vni_id" "$reserved_ip_id"
```

Bind it to the VNI of the node carrying `k8s.ovn.org/egress-assignable`, the node named in `.status.items[].node`. If the egress IP moves to another node, the binding has to move too. That is the operational cost of this design on ROVS and the reason the alternatives in [What to use instead on a secondary network](#what-to-use-instead-on-a-secondary-network) are usually the better answer.

## What to use instead on a secondary network

If your VMs are on a secondary CUDN, as most of this series' topologies are, the problem `EgressIP` solves largely does not exist on a localnet CUDN.

### Localnet: your VM already has a stable, known source address

A VM on a localnet CUDN sits directly on a real VPC subnet. Its address is its own, it does not change when the VM live-migrates, and every external system already sees it. That is the property `EgressIP` was invented to create on the pod network.

| What you want | How you get it on localnet |
|---|---|
| A predictable source IP for an on-premises firewall rule | The VM's own VPC subnet address. Reserve it and pin it: see [13 -- Reserve private IPs and floating IPs for ROVS VMs](13-reserved-and-floating-ips.md) and [33 -- Assign a ROVS VM an IP from VPC DHCP with a matching MAC](33-vm-with-dhcp-and-mac.md). |
| One source address covering many VMs | The VM subnet's CIDR. Write the external ACL against the CIDR, not per host. |
| A stable public source IP for internet-bound traffic | The **public gateway** attached to the subnet SNATs all outbound traffic to its own address, one per zone per VPC: [12 -- Create and attach a public gateway in IBM Cloud VPC](12-public-gateways.md). |
| A stable public source *and* destination IP for one VM | A **floating IP** on a customer-created dynamic VNI: [13 -- Reserve private IPs and floating IPs for ROVS VMs](13-reserved-and-floating-ips.md). Never on the static worker VNIs. |
| Destination filtering on the way out | The VPC **security group** on the VM's VNI, and a guest firewall. There is no in-cluster filter for the interface; `MultiNetworkPolicy` would be it, and it is off by default on ROVS; IBM does not officially support turning it on ([26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)). Same-worker traffic can bypass the security group too. |

Table: What gives a localnet VM a stable source address or an egress filter

### Layer 2 secondary: put a chokepoint in the path

A `role: Secondary` Layer 2 CUDN is a pure overlay with no VPC presence at all, so there is nothing for a VPC control to act on and no `EgressFirewall` in scope. The control you have is the one you build: the router pod pattern in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md). Every packet leaving the segment passes through it, which makes it the place to put `iptables` or `nftables` rules, NAT to a single source address, and logging.

That router pod's own uplink may be on the pod network. In that case an `EgressFirewall` in the router's namespace does apply to it, and one policy gives destination filtering for the whole Layer 2 segment.

### Layer 2 primary: use the resources, not a router pod

If your Layer 2 CUDN is `role: Primary`, as in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md#option-a-layer-2-primary-with-bgp-route-advertisement), OVN advertises the network's subnet over BGP and VPC static routes point it at the worker IPs. It is then not a pure overlay. It has VPC presence, and `EgressFirewall` is in scope for it. `EgressIP` on that topology is the disputed case at the start of this page: Table 1.3 says yes, upstream says Layer 2 is not supported, and no run here tested it. Do not plan on it.

Check whether Option A removes the problem before you build Option B. Option B, the router pod, needs a privileged pod and a custom SCC. Write the `EgressFirewall` first and see whether it is enough.

`EgressIP` on a primary CUDN still runs into the ROVS-specific obstacle in [Why EgressIP is unlikely to help on ROVS](#why-egressip-is-unlikely-to-help-on-rovs), which is about claiming a VPC address and not about the topology.

### Guest-level firewalls remain the backstop

`firewalld` or `nftables` inside the guest sees every interface, including ones no cluster resource covers. It is the last line and the only one that is topology-independent. An application owner can switch it off, so treat it as defence in depth, not as the boundary.

## Interaction with VPC security groups

For a VM on a localnet CUDN, the security group on the VNI carrying that subnet's traffic evaluates outbound traffic. There is one large caveat, which [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#gap-1-vms-on-the-same-worker-can-bypass-vpc-security-groups) covers in full: VMs on the same worker node can bypass VPC security controls entirely, because the switching happens in OVS on the node and never reaches the VPC fabric.

The layering, in the order a packet meets it:

| Order | Control | Scope | Covers secondary CUDN traffic? |
|---|---|---|---|
| 1 | Guest firewall (`firewalld`, `nftables`) | Every interface the guest has | Yes |
| 2 | `NetworkPolicy` | The pod's **primary** network only | **No**, per a run in [26](26-network-policies-and-security.md#what-actually-polices-a-secondary-cudn-nothing) |
| 3 | `EgressFirewall` | The namespace's **primary** network only | **No**, per a run ([see the section](#does-an-egressfirewall-cover-a-secondary-cudn-no)) |
| 4 | VPC security group on the VNI | Traffic that reaches the VPC fabric | Partly; **not** same-worker traffic |
| 5 | VPC routing, public gateway, Transit Gateway | The VPC edge | Yes |

Table: The order of controls a packet meets, and which cover a secondary CUDN

`MultiNetworkPolicy` would sit between layers 2 and 3 and cover the secondary network. It is off by default on ROVS and IBM does not officially support turning it on ([26](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)), so that row is absent from the table on purpose.

For a VM on a secondary CUDN, only layers 1, 4 and 5 are in the path at all, and layer 4 has a hole in it.

When an external VPC instance needs to accept traffic from your VMs, write its inbound rule against the VM subnet CIDR, not against a node address and not against an egress IP:

```bash
db_sg_id="<database-security-group-id>"

# Allow PostgreSQL from the whole localnet VM subnet
ibmcloud is security-group-rule-add "$db_sg_id" inbound tcp \
  --port-min 5432 \
  --port-max 5432 \
  --remote 172.16.250.0/24
```

## Troubleshooting

### EgressFirewall rules are not taking effect

- **More than one CR.** Only one `EgressFirewall` per namespace is permitted. Check with `oc get egressfirewall -n <namespace>`. The resource must be named `default`.
- **The traffic is on a secondary interface.** Run `ip route show default` inside the guest. If the default route points at the CUDN interface, the policy is not in the path.
- **Rule order.** First match wins. A broad `Allow` before a specific `Deny` makes the `Deny` unreachable.
- **Controller errors.** `oc logs -n openshift-ovn-kubernetes -l app=ovnkube-node -c ovnkube-controller --tail=200 | grep -i egressfirewall`.

### Everything in the namespace lost API access after applying a policy

You added a `0.0.0.0/0` deny without an API-server allow before it. Delete the `EgressFirewall`, add a `nodeSelector: {}` `Allow` rule at the top, or an `Allow` for the exact address from `oc get ep kubernetes -n default` as a `/32`, and reapply. On ROVS that address is not inside the worker subnet, so an allow rule written against the worker CIDR does not fix it.

### Inbound connections broke after tightening egress

ROVS runs shared gateway mode, where return ingress replies are subject to egress rules. Check whether the destination address of the reply is caught by a `Deny`.

### EgressIP shows no node assigned

Work through these in order: is any node labelled `k8s.ovn.org/egress-assignable`; is the address inside a node's `k8s.ovn.org/node-primary-ifaddr` subnet; does it collide with an address in `k8s.ovn.org/host-cidrs`. If all three are clean and it is still unassigned, this page has no further check for it.

## Where these come from

- [OpenShift 4.21, *Multiple networks*](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/multiple_networks/understanding-multiple-networks): the support matrices and the Layer 2 egress IP limitations.
- [OpenShift 4.21, How an egress firewall works in a project](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/network_security/egress-firewall): the description of `EgressFirewall` and the `0.0.0.0/0` deny warning.
- [Egress IP, OVN-Kubernetes](https://ovn-kubernetes.io/master/features/cluster-egress-controls/egress-ip/) and [EgressFirewall, ovn-kubernetes.io](https://ovn-kubernetes.io/master/features/network-security-controls/egress-firewall/): upstream's support list and its DNS caution.
- [`go-controller/pkg/util/ovn.go`](https://github.com/ovn-kubernetes/ovn-kubernetes/blob/master/go-controller/pkg/util/ovn.go) and [`node_annotations.go`](https://github.com/ovn-kubernetes/ovn-kubernetes/blob/master/go-controller/pkg/util/node_annotations.go): the cloud-provider list and the node-selector resolution.

## Next steps

- [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md): `NetworkPolicy` for east-west traffic, and the measurement showing that nothing in the cluster covers a secondary CUDN interface.
- [15 -- Control VM traffic with VPC security groups on ROVS](15-security-groups.md): VPC-level inbound and outbound rules, and what they do not catch.
- [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md): building the chokepoint that gives an isolated Layer 2 segment an egress control point.
- [18 -- Reach ROVS VMs over Transit Gateway and Direct Link](18-transit-gateway-and-direct-link.md): how egress traffic reaches on-premises systems, and which source address they will see.
- [91 -- Debug OVN-Kubernetes and OVS networking on ROVS](91-ovn-debug-cheatsheet.md): reaching the OVN databases through `ovnkube-node` to see the ACLs your policies produced.
