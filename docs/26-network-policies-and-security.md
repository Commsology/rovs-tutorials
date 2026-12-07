# Enforce network policies on ROVS pods and VMs
<!-- evidence: executed cluster=rovs-prod date=2026-10-19 -->
<!-- style: v1 -->

Find which Kubernetes policy resources control traffic for pods and VMs on ROVS, which network each one covers, and how they relate to VPC security groups.

![Diagram: NetworkPolicy is enforced on a VM's primary pod network and primary UDN; its localnet and Layer 2 secondary networks are covered only by MultiNetworkPolicy, which is off by default.](images/26/policy-coverage.drawio.svg)

[Download the diagram](images/26/policy-coverage.drawio.svg) to edit it in draw.io.

The diagram shows a VM, which runs in a virt-launcher pod, and four networks it can use, with the policy resource that covers each. On the primary pod network (`eth0`), `NetworkPolicy` is enforced, and `AdminNetworkPolicy` and `BaselineAdminNetworkPolicy` also blocked the primary network. On a Layer 2 or Layer 3 primary UDN or CUDN, which replaces the pod network, `NetworkPolicy` is enforced, because it is the pod's primary network. On a localnet CUDN, a secondary network, the policy resource is `MultiNetworkPolicy` with `ipBlock` peers. It is off by default, and once on it blocked and allowed traffic as expected. A VPC security group on the VNI does not apply to same-worker traffic. On a Layer 2 CUDN, also a secondary network, `MultiNetworkPolicy` blocked once turned on, while `NetworkPolicy`, `AdminNetworkPolicy` and `BaselineAdminNetworkPolicy` did nothing. VPC security groups are not involved, because the network is overlay only.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud. **ROKS** is Red Hat OpenShift on IBM Cloud.
- **East-west traffic**: traffic between pods and VMs within the cluster. **North-south traffic** here is traffic at the VPC/VNI boundary.
- **NetworkPolicy**: a namespaced resource that selects pods (or VMs, since each VM runs inside a **virt-launcher pod**) using label selectors and defines rules for allowed ingress and egress traffic.
- **OVN-Kubernetes**: the component that enforces these policies as ACLs on OVN logical switches.
- **ACL** (Access Control List): the form OVN-Kubernetes translates each NetworkPolicy into.
- **OVS** (Open vSwitch): the switch on each node where the pod runs, at which enforcement happens.
- **UDN** (UserDefinedNetwork) and **CUDN** (ClusterUserDefinedNetwork): network resources in the `k8s.ovn.org` API group. A **Layer 2 CUDN** is purely overlay. A **localnet CUDN** puts VMs on real VPC subnets with predictable addresses.
- **Primary network**: the default pod network, or a `role: Primary` UDN where that replaces it. A **secondary network** is a second interface on a VM, from a `role: Secondary` CUDN.
- **MultiNetworkPolicy**: the resource that covers secondary networks. It looks almost exactly like a NetworkPolicy; the API group and an annotation naming the network differ.
- **AdminNetworkPolicy** and **BaselineAdminNetworkPolicy**: policy resources served on ROVS, used for cluster-wide baseline rules on the primary network.
- **EgressFirewall**: a policy resource that is evaluated separately from NetworkPolicy.
- **VPC security group**: a rule set applied to a **VNI** (virtual network interface) at the VPC boundary.
- **NSX DFW**: the VMware NSX Distributed Firewall.
- **CoreDNS**: the DNS server whose pods answer cluster DNS queries. The `dns-default` Service fronts them.

## What network policies cover on ROVS

NetworkPolicies control east-west traffic between pods and VMs within the cluster. They operate at Layer 3 and Layer 4, filtering traffic by IP address, port, and protocol based on pod and namespace label selectors. On ROKS and ROVS, OVN-Kubernetes enforces these policies as ACLs on OVN logical switches. No additional software or agents are required.

These results decide the design of anything you build on ROVS:

- A `NetworkPolicy` policed a pod's *primary* network. That is the default pod network, and a Layer 2 or Layer 3 **primary** UDN, because there the UDN *is* the primary network. The pod network case is shown on this page, and the primary UDN case in [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md).
- A `NetworkPolicy` did not police a *secondary* CUDN interface at all, neither localnet nor Layer 2. A policy demonstrably in force in a namespace had zero effect on the same VM's secondary interface.
- `AdminNetworkPolicy` and `BaselineAdminNetworkPolicy` did not police a secondary CUDN interface either. Both blocked the VM's primary network and left its Layer 2 secondary address open.
- `MultiNetworkPolicy`, the resource that covers secondary networks, is off by default on ROVS. `useMultiNetworkPolicy` is `false` and the CRD does not exist until you turn it on. It worked when it was on (see [Enabling it is a cluster-wide change, and IBM says it is not officially supported on ROVS](#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)), but IBM's Layer 2 secondary page says turning it on "is not officially supported for ROVS clusters".

Therefore, on a ROVS cluster as delivered there was no in-cluster policy mechanism for a secondary CUDN. If tier or tenant traffic must be policed by the platform, that traffic has to be on a primary network. Everything else on this page follows from that.
<!-- ev: headline -->
<!-- ev: tested-on -->

VPC security groups are not a tenant boundary on ROVS. IBM states that traffic between virtual servers **on the same worker node can bypass VPC security controls**, because some switching happens inside OVS on the node and never reaches the VPC fabric where security group rules are evaluated. If you are carrying over an NSX mental model where the distributed firewall catches VM-to-VM traffic on the same host, the equivalent here is a `NetworkPolicy` on a primary network, not a security group. See [Gap 1: VMs on the same worker can bypass VPC security groups](#gap-1-vms-on-the-same-worker-can-bypass-vpc-security-groups).

## How NetworkPolicies work

A NetworkPolicy selects pods (or VMs, since each VM runs inside a virt-launcher pod) using label selectors and defines rules for allowed ingress and egress traffic. VMware comparisons on this page are an approximate mapping for orientation, not an IBM statement. The key behaviours:

- **Default allow**: Without any NetworkPolicies, all pods can communicate freely with all other pods in the cluster. This is the opposite of the NSX DFW default-deny stance that many VMware admins are accustomed to.
- **Default deny on selection**: Once you apply a NetworkPolicy that selects a pod, all traffic not explicitly allowed by a policy is denied for that pod in the direction(s) covered by the policy.
- **Additive**: Multiple policies selecting the same pod are unioned. If any policy allows a connection, it is allowed. There is no way to write a "deny" rule; you deny by omission. There is no rule ordering or priority.
- **Stateful**: If a connection is allowed in one direction, return traffic is automatically permitted.
- **Namespace-scoped**: A NetworkPolicy applies only within its namespace. You cannot create a single policy that spans all namespaces (unlike NSX DFW rules that can be global).

OVN-Kubernetes translates each NetworkPolicy into ACLs on OVN logical switches. When you create or update a NetworkPolicy:

1. The OVN-Kubernetes controller watches for NetworkPolicy changes via the Kubernetes API.
2. It translates the policy into OVN ACL rules and writes them to the OVN northbound database.
3. `ovn-northd` processes the northbound database and generates logical flows in the southbound database.
4. `ovn-controller` on each node reads the logical flows and programs them into the OVS datapath on `br-int`.

The enforcement happens at the OVS level on the node where the pod runs. There is no separate firewall appliance. Traffic is evaluated against the ACLs before it leaves the source pod's OVS port or as it enters the destination pod's OVS port, depending on the direction.

The enforcement is **distributed**. Every node enforces policies for the pods it hosts, just as NSX installs DFW rules on every hypervisor's kernel module.

## Deny all traffic by default

The first step in securing a namespace is to deny all traffic by default, then selectively allow what is needed.

### Deny all ingress

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-all-ingress
  namespace: project-1
spec:
  podSelector: {}
  policyTypes:
  - Ingress
```

`podSelector: {}` matches all pods in the namespace. No `ingress` rules are defined, so no inbound traffic is allowed. Pods in `project-1` can no longer receive connections from any source, including pods in the same namespace.

With a positive control first, a pod in one namespace reached an HTTP listener in another:

```
$ oc exec client -n ns-a -- curl -s -m 8 -o /dev/null -w "HTTP=%{http_code}\n" http://172.17.2.123:8080/
HTTP=403
```

`403` is the server's own reply to a directory request. It is an HTTP answer, so the path works end to end. After the policy was applied to `ns-b`, the identical command returned:

```
$ oc exec client -n ns-a -- curl -s -m 8 -o /dev/null -w "HTTP=%{http_code}\n" http://172.17.2.123:8080/
HTTP=000
command terminated with exit code 28
```

Exit 28 is a timeout: the packet was dropped, silently. It is not a connection refused, which is what you get when the path works and nothing is listening. Confusing the two is how a segmentation claim ends up being false; [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md) and [32 -- Create a VM on a Layer 2 CUDN overlay network on ROVS](32-vm-on-layer2.md#step-3-verify-connectivity-positive-case-first) both labour the distinction.
<!-- ev: deny-ingress-drop -->

### Deny all egress

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-all-egress
  namespace: project-1
spec:
  podSelector: {}
  policyTypes:
  - Egress
```

This blocks all outbound traffic from pods in the namespace, including DNS resolution. You will almost always need to pair this with a DNS exception (see [Allow DNS under a deny-all egress policy](#allow-dns-under-a-deny-all-egress-policy)).

### Deny all in both directions

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-all
  namespace: project-1
spec:
  podSelector: {}
  policyTypes:
  - Ingress
  - Egress
```

This is the strictest starting point. Every connection must then be explicitly allowed by additional policies. After applying this:

- No pod in `project-1` can receive traffic from anywhere.
- No pod in `project-1` can send traffic to anywhere.
- DNS resolution will break (egress to the DNS service is blocked).

## Allow specific traffic

With a default deny in place, you add policies to allow the traffic your workloads actually need.

### Allow same-namespace traffic

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-same-namespace
  namespace: project-1
spec:
  podSelector: {}
  policyTypes:
  - Ingress
  ingress:
  - from:
    - podSelector: {}
```

`podSelector: {}` in the `from` clause matches all pods in the same namespace. This allows any pod in `project-1` to talk to any other pod in `project-1`, similar to allowing intra-port-group traffic in VMware while blocking everything else.

### Allow traffic from a specific namespace

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-from-monitoring
  namespace: project-1
spec:
  podSelector: {}
  policyTypes:
  - Ingress
  ingress:
  - from:
    - namespaceSelector:
        matchLabels:
          purpose: monitoring
    ports:
    - protocol: TCP
      port: 9090
```

This allows ingress on TCP 9090 from any pod in namespaces labelled `purpose: monitoring`. You must label the source namespace first:

```bash
oc label namespace monitoring purpose=monitoring
```

You can also use the automatic label `kubernetes.io/metadata.name` to match namespaces by name without needing to apply custom labels:

```yaml
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: monitoring
```

### Allow traffic to specific pods on specific ports

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-web-to-app
  namespace: project-1
spec:
  podSelector:
    matchLabels:
      tier: app
  policyTypes:
  - Ingress
  ingress:
  - from:
    - podSelector:
        matchLabels:
          tier: web
    ports:
    - protocol: TCP
      port: 8080
```

Only pods labelled `tier: web` (in the same namespace) can reach pods labelled `tier: app` on TCP port 8080. All other ingress to `tier: app` pods is denied.

### Allow egress to external CIDRs

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-egress-to-database
  namespace: project-1
spec:
  podSelector:
    matchLabels:
      app: backend
  policyTypes:
  - Egress
  egress:
  - to:
    - ipBlock:
        cidr: 10.240.0.0/24
    ports:
    - protocol: TCP
      port: 5432
```

This allows `backend` pods to reach a database on VPC subnet 10.240.0.0/24 over TCP 5432 (PostgreSQL). All other egress from `backend` pods is blocked (assuming a deny-all-egress policy is in place).

## Allow DNS under a deny-all egress policy

Without a DNS exception, pods under a deny-all-egress policy cannot resolve DNS names, which breaks almost everything.

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-dns-egress
  namespace: project-1
spec:
  podSelector: {}
  policyTypes:
  - Egress
  egress:
  - to:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: openshift-dns
    ports:
    - protocol: UDP
      port: 5353
    - protocol: TCP
      port: 5353
```

The port in this rule is 5353, not 53. The `dns-default` **Service** listens on port 53. The CoreDNS **pods** listen on 5353, and a `NetworkPolicy` egress rule matches the **pod** port, after the Service's DNAT. Read both off the cluster:

```bash
oc get svc dns-default -n openshift-dns \
  -o jsonpath='{range .spec.ports[*]}{.name}:{.port}->{.targetPort}{"\n"}{end}'
```

```
dns:53->dns
dns-tcp:53->dns-tcp
metrics:9154->metrics
```

```bash
oc get pod -n openshift-dns -l dns.operator.openshift.io/daemonset-dns=default \
  -o jsonpath='{.items[0].spec.containers[0].ports[*].containerPort}'
```

```
5353 5353
```

In a namespace carrying `deny-all-egress`, with only the port numbers in the DNS exception rule changed, DNS resolution gave these results:

| Rule's `ports` | `getent hosts cloud.ibm.com` |
|---|---|
| UDP/TCP **5353** (as in the DNS exception rule) | resolves: `23.45.96.147  cloud.ibm.com` |
| UDP/TCP **53** | fails, `exit 2` |
| Both 53 and 5353 | resolves |

Table: DNS resolution under deny-all egress, by port in the exception rule
<!-- ev: dns-port-5353 -->

A rule naming port 53 looks obviously correct and does nothing. If DNS is broken under a deny-all-egress policy and you are sure you added the exception, this is why.

### Deny all egress except DNS

A combined pattern blocks everything outbound except DNS:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-egress-except-dns
  namespace: project-1
spec:
  podSelector: {}
  policyTypes:
  - Egress
  egress:
  - to:
    - namespaceSelector: {}
    ports:
    - protocol: UDP
      port: 5353
    - protocol: TCP
      port: 5353
```

This denies all egress except DNS queries to any namespace. You can then add further egress policies to allow specific outbound flows as needed.

The port is again 5353, the CoreDNS pod port, for the reason shown in the table of DNS results. A `NetworkPolicy` port matches the destination *pod* port, and only the `dns-default` Service exposes 53. Red Hat's own `allow-to-dns` example uses 5353, and the OVN ACL it generates reads `udp.dst==5353` ([AdminNetworkPolicy](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/network_security/admin-network-policy)).

## NetworkPolicies and VPC security groups

ROVS workloads are subject to two layers of network security that operate at different scopes.

| | NetworkPolicies | VPC Security Groups |
|---|---|---|
| **Scope** | East-west traffic between pods/VMs within the cluster | North-south traffic at the VPC/VNI boundary |
| **Enforcement point** | OVS on each node (OVN ACLs) | VPC infrastructure (applied to VNIs) |
| **Selectors** | Pod labels, namespace labels, IP CIDRs | IP CIDRs, protocols, ports |
| **Applied to** | Pods and VMs on the default pod network | VNIs attached to bare metal workers; localnet-connected VMs |
| **Who manages** | Cluster admins and developers via `oc`/`kubectl` | Cloud admins via `ibmcloud` CLI or IBM Cloud console |
| **Direction** | Ingress and egress relative to selected pods | Inbound and outbound relative to the VNI |

Table: NetworkPolicies compared with VPC security groups

Traffic from a VM on a localnet CUDN to an external destination must pass both layers. The NetworkPolicy (if any) must allow the egress, and the VPC security group on the VNI must allow the outbound traffic. For traffic between pods on the default pod network, only NetworkPolicies apply. VPC security groups do not see intra-cluster overlay traffic.

For VMs on Layer 2 CUDNs (which are purely overlay), VPC security groups are not involved at all. Standard Kubernetes NetworkPolicies apply to the pod's **primary** network, which is the default pod network or a `role: Primary` UDN where that replaces it, and **not** to a secondary CUDN interface. Traffic between VMs on a Layer 2 secondary CUDN therefore flows freely within the OVN logical switch, and there is nothing on ROVS you can write to stop it. That is shown by measurement, not inferred: see [What Actually Polices a Secondary CUDN: Nothing](#what-actually-polices-a-secondary-cudn-nothing).

## Gap 1: VMs on the same worker can bypass VPC security groups

Two facts about ROVS limit what the two-layer model in [NetworkPolicies and VPC security groups](#networkpolicies-and-vpc-security-groups) delivers. The first is IBM's own statement:

> "When you design security group rules for localnet networks, consider that some network switching occurs within OVS on the worker node and never reaches the VPC infrastructure. Security group rules are applied only to traffic that traverses the VPC network fabric. **Traffic between virtual servers on the same worker node can bypass VPC security controls.**"
>
> — [Networking design for OpenShift Virtualization on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-network-design)

A security group is **not** a tenant boundary on ROVS. Two VMs that land on the same bare metal worker and share a localnet CUDN can talk to each other through the node's OVS datapath without their packets ever reaching the VPC fabric where the security group rule lives. The rule is not evaluated, because the traffic never gets to the thing that evaluates it.

| Assumption | Reality on ROVS |
|---|---|
| "These two VMs are in different security groups, so they cannot talk." | True only if they are on **different workers**, or if their traffic otherwise leaves the node. Same-worker, same-localnet traffic can bypass the check. |
| "Security groups give me tenant isolation between projects." | No. Scheduling decides whether the boundary is enforced, and you do not control scheduling closely enough to rely on it. |
| "I can treat VPC security groups as my distributed firewall, like NSX DFW." | No. NSX DFW enforces in the hypervisor kernel module on every vNIC, including VM-to-VM on the same host. VPC security groups enforce at the VPC fabric. |

Table: Assumptions about security groups, and what holds on ROVS

Do not rely on VPC security groups alone for isolation between workloads that must not reach each other. The in-cluster enforcement point, `NetworkPolicy`, runs in OVS on the node itself, which is where the bypassed traffic is. But it only reaches the pod's **primary** network, so this remedy exists for you only if the traffic in question is on a primary network. If your VMs talk over a secondary CUDN, neither the security group nor a `NetworkPolicy` is in that path. The choices are to put the traffic on a primary network, or to make a router pod or a guest firewall the boundary. Traffic you must police belongs on a primary network. That is a design decision made before the namespaces exist, not something a policy can retrofit afterwards.

Do not use scheduling as a security control. Anti-affinity is a scheduling preference or constraint, not an enforcement mechanism, and a live migration or a worker reload can move a VM at any time.

## Gap 2: ROVS supports network policies "with some limitations", and does not say which

IBM's [ROVS limitations page](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations) states that Kubernetes network policies are "supported with some limitations". It does not enumerate those limitations anywhere. The page lists no limitation.

Treat any complex policy you write as needing empirical verification on your own cluster before you depend on it. Apply the policy, then actively test that the traffic you expect to be blocked is blocked, from a pod or VM on the affected network. Do not assume a policy is in force because the API accepted it.

These are the policy APIs a ROVS cluster served, read off `oc api-resources`:

| API | Group | Served on ROVS? |
|---|---|---|
| `NetworkPolicy` | `networking.k8s.io/v1` | Yes |
| `AdminNetworkPolicy` | `policy.networking.k8s.io/v1alpha1` | Yes |
| `BaselineAdminNetworkPolicy` | `policy.networking.k8s.io/v1alpha1` | Yes |
| `EgressFirewall` | `k8s.ovn.org/v1` | Yes |
| `EgressIP` | `k8s.ovn.org/v1` | Yes |
| `MultiNetworkPolicy` | `k8s.cni.cncf.io/v1beta1` | **No, by default** (see [Why MultiNetworkPolicy is not the answer here](#why-multinetworkpolicy-is-not-the-answer-here)) |

Table: Policy APIs served on a ROVS cluster
<!-- ev: api-inventory -->

Run the same check on your own cluster before you design against any of them:

```bash
oc api-resources | grep -iE 'networkpolic|egressfirewall|egressip'
```

Captured on the cluster (columns trimmed for width):

```
egressfirewalls                k8s.ovn.org/v1                      true    EgressFirewall
egressips                eip   k8s.ovn.org/v1                      false   EgressIP
networkpolicies          netpol networking.k8s.io/v1               true    NetworkPolicy
adminnetworkpolicies     anp   policy.networking.k8s.io/v1alpha1   false   AdminNetworkPolicy
baselineadminnetworkpolicies banp policy.networking.k8s.io/v1alpha1 false BaselineAdminNetworkPolicy
```

`multinetworkpolicies` is absent from that output. Its absence is the finding.

Outbound traffic protection is off on ROVS and cannot be enabled. ROVS disables outbound traffic protection at the cluster level and does not allow you to turn it on. If you were relying on it as an egress backstop on a standard ROKS cluster, that backstop is not there. Egress control on ROVS is your NetworkPolicy egress rules, your VPC security groups and your public gateway or routing design, and nothing else.

## One limitation found and measured: you cannot block outbound TCP 2040

IBM ships its own `AdminNetworkPolicy` on the ROVS cluster examined, and it beat the policy written for the test:

```
$ oc get anp allow-egress-to-roks-kas -o yaml
metadata:
  name: allow-egress-to-roks-kas
  labels:
    addonmanager.kubernetes.io/mode: Reconcile
spec:
  priority: 10
  subject:
    namespaces: {}                 # every namespace on the cluster
  egress:
  - action: Allow
    name: allow-egress-to-roks-kas
    ports:
    - portNumber: {protocol: TCP, port: 2040}
    to:
    - networks: ["0.0.0.0/0"]
```

An `AdminNetworkPolicy` **`Allow`** is not a default that your `NetworkPolicy` can tighten. It is decided first, and a matching connection is permitted whatever you write afterwards.

Two servers in one namespace, one listening on 2040 and one on 8080, were reached from a client in another namespace carrying a plain deny-all egress `NetworkPolicy`:
<!-- ev: anp-port-2040-setup -->

| From a namespace with deny-all egress | Result |
|---|---|
| TCP **8080** (control) | **blocked** |
| TCP **2040** | **HTTP 200, still allowed** |

Table: Egress from a deny-all namespace, by port
<!-- ev: anp-port-2040 -->

Same client, same policy, same moment. Only the port differs.

So in that run no `NetworkPolicy` stopped a pod or VM talking outbound on TCP 2040, to anywhere. The rule's `to` is `0.0.0.0/0`, not the master's address, so this is not narrowly scoped to the Kubernetes API server the name suggests. And `addonmanager.kubernetes.io/mode: Reconcile` means deleting or editing the object gets it put back.

If your design depends on a namespace having *no* unauthorised egress, this is a hole you cannot close with `NetworkPolicy`. Use an `EgressFirewall`, which is evaluated separately and blocked external traffic on this cluster, or control it outside the cluster with VPC security groups.

IBM's object sits at **priority 10**. An `AdminNetworkPolicy` of your own at the same priority leaves the order between them undefined. Pick a different number.

## Ten behaviours matched upstream Kubernetes

Ten standard behaviours were exercised end to end, using two namespaces, a client in each and a server on port 8080. Every one behaved exactly as upstream Kubernetes documents. This does not enumerate IBM's limitations, but it narrows them:

| # | Behaviour | Result |
|---|---|---|
| 1 | Deny-all ingress | both namespaces blocked |
| 2 | Allow same-namespace ingress only | own namespace 200, other blocked |
| 3 | Allow from one namespace by `namespaceSelector` | that namespace 200, other blocked |
| 4 | Ingress allowed on a different port only | 8080 blocked from both |
| 5 | Deny-all egress | blocked, other namespace unaffected |
| 6 | Egress allowed by `ipBlock` and port | 200 |
| 7 | DNS egress under deny-all | **port 5353 works, port 53 does not** (see [Allow DNS under a deny-all egress policy](#allow-dns-under-a-deny-all-egress-policy)) |
| 8 | `AdminNetworkPolicy` deny | enforced, and reverted cleanly on delete |
| 9 | `BaselineAdminNetworkPolicy` deny | enforced |
| 10 | `EgressFirewall` deny to `0.0.0.0/0` | external blocked, in-cluster still reachable |

Table: Ten policy behaviours and their results
<!-- ev: ten-behaviours -->

Test 7 reproduced the port 5353 result independently.

<a id="closing-the-secondary-network-gap-multinetworkpolicy"></a>

## What Actually Polices a Secondary CUDN: Nothing

A standard `NetworkPolicy` selects pods and applies to the **primary** network interface. A VM with a localnet or Layer 2 secondary CUDN attachment has a second interface that a `NetworkPolicy` does not see. `MultiNetworkPolicy` is the resource that would see it. It is not served on ROVS as delivered.

The test used two CentOS Stream 9 VMs on a `role: Secondary` Layer 2 CUDN with `ipam.mode: Disabled`, in two different namespaces on two different workers. The destination VM ran an HTTP listener on TCP 5432 on `0.0.0.0`.

### Step 1: Prove both paths work with no policies

There are two paths into the destination namespace: an ordinary pod on the default (primary) network, and the VM's Layer 2 secondary address.

```
# primary network: client pod -> listener pod
HTTP=403                              (the server's own reply -- the path works)

# Layer 2 secondary: VM -> VM
$ ping -c 3 192.168.100.11
3 packets transmitted, 3 received, 0% packet loss
$ curl -s -m 6 -o /dev/null -w "HTTP=%{http_code}\n" http://192.168.100.11:5432/
HTTP=200
```

### Step 2: Apply a deny-all ingress policy to the destination namespace

The policy is the one from [Deny all ingress](#deny-all-ingress), unaltered:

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

`podSelector: {}` selects **every** pod in the namespace, which includes the VM's `virt-launcher` pod. Confirm it is in force:

```bash
oc describe networkpolicy deny-all-ingress -n scratch-w2b-l2b
```

```
Spec:
  PodSelector:     <none> (Allowing the specific traffic to all pods in this namespace)
  Allowing ingress traffic:
    <none> (Selected pods are isolated for ingress connectivity)
  Not affecting egress traffic
  Policy Types: Ingress
```

### Step 3: Test both paths again

```
# primary network: the same command that returned HTTP=403
HTTP=000
command terminated with exit code 28          <-- dropped. The policy is in force.

# Layer 2 secondary: the same commands, same VMs, nothing else changed
$ ping -c 2 192.168.100.11
2 packets transmitted, 2 received, 0% packet loss
$ curl -s -m 6 -o /dev/null -w "HTTP=%{http_code}\n" http://192.168.100.11:5432/
HTTP=200                                       <-- untouched.
```

Same namespace, same policy, same destination pod: one interface was enforced and one was not. The test was run across two workers, and it reproduced the result that [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md) found on a three-tier build.
<!-- ev: l2-secondary-unpoliced -->

`NetworkPolicy` covers the pod's **primary** network. On a ROVS cluster as delivered there is no in-cluster enforcement point for a secondary CUDN interface, for Layer 2 or for localnet. `MultiNetworkPolicy`, the resource designed for exactly this, is off until you turn it on, and IBM does not officially support turning it on. `NetworkPolicy` and `EgressFirewall` were both inert against the interface. Once turned on, `MultiNetworkPolicy` blocked traffic on both kinds of secondary network ([MultiNetworkPolicy worked once enabled, and was reversible](#multinetworkpolicy-worked-once-enabled-and-was-reversible)).

`AdminNetworkPolicy` and `BaselineAdminNetworkPolicy` do not cover it either. Both are served on ROVS (see [Gap 2](#gap-2-rovs-supports-network-policies-with-some-limitations-and-does-not-say-which)). Each one blocked the VM's primary network and left its secondary address open (see the next section). What is left:

- **Make the network primary.** A Layer 2 or Layer 3 `role: Primary` UDN *is* the pod's primary network, so ordinary `NetworkPolicy` governs it. This is the only mechanism here that is both enforced by the platform and available today. [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md) builds it end to end.
- **A router pod** ([25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md), Option B): a chokepoint every packet leaving the segment must cross, filtered with `nftables`. It costs a privileged pod, a custom SCC, a single point of failure and a bandwidth ceiling.
- **A guest firewall** (`firewalld`, `nftables`, Windows Firewall): topology-independent and the only thing that sees every interface. It also sits inside the thing you are containing and the application owner can switch it off. Defence in depth, not a boundary.

Do not report a Layer 2 secondary segment as segmented. It is not.

## Policy results with two VMs on Layer 2 and localnet

The first measurement used a pod as the client on the primary network. It was repeated with two Fedora 42 VMs, `server` and `client`, in two namespaces on two different workers. Each VM had a masquerade interface on the pod network and a bridge interface on a `role: Secondary` Layer 2 CUDN with `ipam.mode: Disabled` (`192.168.226.11` and `.12`, set in the guest). The server ran HTTP listeners on 5432, 8080 and 2040. Each policy was applied alone, tested, and deleted; both paths returned 200 again after each delete.

Ingress, with the policy in the server's namespace and the client VM reaching the server VM on TCP 5432:

| Policy | Primary network (pod IP) | Layer 2 secondary |
|---|---|---|
| None | 200 | 200 |
| `NetworkPolicy` deny-all ingress | **blocked** | 200 |
| `AdminNetworkPolicy`, priority 30, `Deny` from all namespaces | **blocked** | 200 |
| `BaselineAdminNetworkPolicy`, `Deny` from all namespaces | **blocked** | 200 |
| `MultiNetworkPolicy` deny-all, `policy-for: <namespace>/<cudn>` | 200 | **blocked** |

Table: Ingress results for two VMs, by policy and network

Egress, with the policy in the client's namespace:

| Policy | DNS lookup | Server, primary, 8080 | Server, primary, 2040 | Server, secondary, 8080 |
|---|---|---|---|---|
| None | resolves | 200 | 200 | 200 |
| `NetworkPolicy` deny-all egress | fails | **blocked** | **200** | 200 |
| plus DNS allowed on **5353** | **resolves** | blocked | 200 | 200 |
| plus DNS allowed on **53** instead | **fails** | blocked | 200 | 200 |
| `EgressFirewall` deny `0.0.0.0/0` | resolves | 200 | 200 | 200 |

Table: Egress results for two VMs, by policy and destination

The same runs requested `https://1.1.1.1` from the client:

| Policy | `https://1.1.1.1` |
|---|---|
| None | 301 |
| `NetworkPolicy` deny-all egress | **blocked** |
| plus DNS allowed on **5353** | blocked |
| plus DNS allowed on **53** instead | blocked |
| `EgressFirewall` deny `0.0.0.0/0` | **blocked** |

Table: External request results for two VMs, by policy

A VM behaved as the pods did: policies on the primary network worked as documented, TCP 2040 got through a deny-all egress, the DNS rule needed port 5353, and only `MultiNetworkPolicy` touched the secondary interface. This was one run. `MultiNetworkPolicy` was on during this test; the setting was already on and was not changed.
<!-- ev: two-vm-repeat -->

### A localnet CUDN

The localnet run used a `role: Secondary` localnet CUDN on VLAN 325 (`ipam.mode: Disabled`), three Fedora VMs with the VNI's MAC and an address from VPC DHCP, in the subnet `10.250.3.64/26`. The server and `client1` ran on one worker, `client2` on another. Each probe is `curl` to the server on TCP 8080 and two pings, both sent out of the VPC interface. The security group allowed everything throughout, so only the `MultiNetworkPolicy` changed.

| State | `client1` (same worker as the server) | `client2` (other worker) |
|---|---|---|
| No policy | 200, ping works | 200, ping works |
| `MultiNetworkPolicy` deny-all ingress on the server | **blocked**, ping lost | **blocked**, ping lost |
| Plus `ipBlock` `10.250.3.85/32` (`client1`) on TCP 8080 | **200**, ping still lost | blocked |
| Policies deleted | 200, ping works | 200, ping works |

Table: Localnet results for two clients, by policy state
<!-- ev: localnet-mnp-heading -->

So `MultiNetworkPolicy` policed a localnet interface as it did a Layer 2 one, an `ipBlock` rule was enough for an exception, and a port rule left ping blocked. It also blocked the client that shares a worker with the server, the case a VPC security group does not police ([15 -- Control VM traffic with VPC security groups on ROVS](15-security-groups.md)). `useMultiNetworkPolicy` was already `true` on this cluster.
<!-- ev: localnet-mnp -->

This was one run. A first probe of `client2`, in the first minute after the VMs started, failed with no policy applied; the same probe passed a minute later, and the table is from a rerun. The table does not show a policy that selects by pod label on the peer side, egress rules on a localnet interface, or a VM with its own MAC.
<!-- ev: localnet-mnp-limits -->

## Why MultiNetworkPolicy is not the answer here

It would be, on a cluster that served it. On a ROVS cluster as delivered it does not exist. On a ROVS cluster offering `openshift-vs`, the setting and the API list showed:

```bash
oc get network.operator.openshift.io cluster -o jsonpath='{.spec.useMultiNetworkPolicy}'
```

```
false
```

```bash
oc api-resources | grep -i multinetworkpolic
```

```
(no output)
```

Applying the manifest IBM's localnet tutorial publishes, corrected to the API group Red Hat documents, failed outright:

```bash
oc apply -f multinetworkpolicy.yaml
```

```
error: resource mapping not found for name: "allow-8080-tcp" namespace: "..." from "STDIN":
  no matches for kind "MultiNetworkPolicy" in version "k8s.cni.cncf.io/v1beta1"
ensure CRDs are installed first
```
<!-- ev: mnp-not-served -->

IBM's localnet tutorial publishes this manifest with **`apiVersion: k8s.ovn.org/v1alpha1`**. That API group does not exist. Red Hat documents `MultiNetworkPolicy` only in **`k8s.cni.cncf.io/v1beta1`**, and `k8s.ovn.org` holds `UserDefinedNetwork` and `ClusterUserDefinedNetwork`, not policies. Use `k8s.cni.cncf.io/v1beta1`. The example is still published with the wrong group, as re-checked on the live page on 10 September 2026.

On ROVS the two group names produced identical errors, because neither CRD is registered:

```
no matches for kind "MultiNetworkPolicy" in version "k8s.cni.cncf.io/v1beta1"
no matches for kind "MultiNetworkPolicy" in version "k8s.ovn.org/v1alpha1"
```

So "it was rejected" is not evidence that you used the wrong group. Check `oc api-resources` before concluding anything about a manifest.
<!-- ev: apiversion-identical-errors -->

Source: [Configuring multi-network policy, OpenShift 4.21](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/multiple_networks/secondary-networks#configuring-multi-network-policy).

## Enabling it is a cluster-wide change, and IBM says it is not officially supported on ROVS

OpenShift gates the feature behind a cluster network operator setting:

```yaml
apiVersion: operator.openshift.io/v1
kind: Network
metadata:
  name: cluster
spec:
  useMultiNetworkPolicy: true
```

**Do not apply this to a ROVS cluster without a maintenance window.** IBM's [Layer 2 secondary UDN page](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-layer-2-secondary-udn-examples-for-red-hat-openshift-virtualization), step 8.1, gives this exact patch and then says: *"This setting modifies a configuration that IBM manages and is not officially supported for ROVS clusters. The setting restarts OVN-Kubernetes pods across all worker nodes, which can cause temporary network disruption for active VMs."* It advises a scheduled maintenance window or a development environment. IBM's [ROVS limitations page](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations) does not name this setting. ROVS fixes several other cluster networking settings (MTU, CNI, outbound traffic protection) and states they must not be changed.
<!-- ev: mnp-enable-warning -->

Admission accepts the patch. That is not support, and IBM's warning stands. A **server-side dry-run**, which runs the full admission chain and writes nothing, returned:
<!-- ev: mnp-dry-run-setup -->

```
$ oc patch network.operator.openshift.io/cluster --type=merge \
    -p '{"spec":{"useMultiNetworkPolicy":true}}' --dry-run=server
network.operator.openshift.io/cluster patched
$ oc get network.operator.openshift.io/cluster -o jsonpath='{.spec.useMultiNetworkPolicy}'
false
```

So no admission webhook blocked it. A dry run does not show whether the value persists or takes effect; the next section shows that it did. It says nothing about whether IBM supports the cluster afterwards, and IBM's Layer 2 secondary page says it is not officially supported.
<!-- ev: mnp-dry-run -->

A freshly built ROVS cluster reported `useMultiNetworkPolicy: false` before anything touched it, so the shared cluster's value was the default rather than someone's earlier change.

## MultiNetworkPolicy worked once enabled, and was reversible

The write was done for real on a ROVS cluster this project owns. Three of the four open questions were answered, and the answer to all three was yes.

- **It persisted.** `useMultiNetworkPolicy: true` was still set more than 30 minutes later. Nothing reconciled it back.
- **The CRD appeared, in seconds.** `multi-networkpolicies.k8s.cni.cncf.io` was registered **7 seconds** after the patch, and a `multus-networkpolicy` pod started on every worker.
- **It enforced on a Layer 2 secondary CUDN.** Two workloads on the same secondary network, with a control in both directions:

| Step | Result |
|---|---|
| No policy | connection succeeds |
| `MultiNetworkPolicy` selecting the target, `policyTypes: [Ingress]`, `ingress: []` | connection times out |
| Same policy deleted | connection succeeds again |

Table: Layer 2 secondary enforcement with pods, by step

The policy needs the annotation that names the network, or it does nothing: `k8s.v1.cni.cncf.io/policy-for: <namespace>/<network-attachment-definition>`.

Turning it off was clean. Setting the field back to `false` removed the CRD and all three daemonset pods within **18 seconds**. This is not a one-way door.

The two workloads were **pods** attached to the CUDN's network attachment definition, not VMs. A VM's traffic uses the same attachment through its `virt-launcher` pod, so the enforcement point is the same one, but a VM was not the thing tested in this run. The fourth question was untouched: nothing here says what IBM's support position is on a cluster with this flag set.
<!-- ev: mnp-enable-l2-pods -->

### Enforcement on a VM

The earlier run proved enforcement with **pods** on the network's attachment. This repository is about virtual machines, so the run was repeated against one.
<!-- ev: mnp-vm-l2-heading -->

The test used a Layer 2 CUDN with addressing enabled on `192.168.200.0/24`, a Fedora VM with a bridge interface on it serving HTTP on 8080, and a prober pod attached to the same network:

| State | Prober to the VM on 8080 |
|---|---|
| No policy | **200** |
| `MultiNetworkPolicy` deny-all on the attachment | **blocked** |
| Same policy, plus `ipBlock` allow for the prober on TCP 8080 | **200** |
| Policy deleted | **200** |

Table: Prober results against a VM, by policy state

Same VM, same prober, same moment, only the policy changing. A `MultiNetworkPolicy` policed a VM's secondary interface exactly as it policed a pod's, and an `ipBlock` rule was enough to carve an exception.
<!-- ev: mnp-vm-l2 -->

### The resource is `multi-networkpolicies`, with a hyphen

Checking for `multinetworkpolicies` finds nothing even when the feature is on, which looks exactly like the feature having failed to install:

```
$ oc get crd multi-networkpolicies.k8s.cni.cncf.io
multi-networkpolicies.k8s.cni.cncf.io   2026-09-20T07:17:57Z

$ oc api-resources | grep multinetwork
multi-networkpolicies   multi-policy   k8s.cni.cncf.io/v1beta1   true   MultiNetworkPolicy
```

The kind is `MultiNetworkPolicy`; the resource and short name are `multi-networkpolicies` and `multi-policy`.
<!-- ev: mnp-crd-name -->

!!! danger "Toggling it restarts the CNI on every node"
    Turning the flag **off** put the network operator into `Progressing` with
    *"DaemonSet /openshift-ovn-kubernetes/ovnkube-node update is rolling out (2 out of 3 updated)"*.
    The `multus-networkpolicy` daemonset and the CRD were gone 18 seconds after the patch, but the
    `ovnkube-node` rollout that follows walks the cluster node by node.

    On this three-node cluster it settled quickly: the operator was back to `Progressing=False`,
    `Degraded=False` within about a minute, and nothing else was disturbed. But a CNI rollout is a
    CNI rollout. **Treat this as a maintenance action on the cluster network, in both directions**,
    and expect the window to grow with the node count.
<!-- ev: mnp-toggle-cni -->

### IBM's support position

Everything that can be tested was: the value persists, the CRD and the `multus-networkpolicy` daemonset appear, enforcement is demonstrated against a VM's secondary interface with a control in both directions, and turning it off removes both in 18 seconds and then rolls `ovnkube-node` across the nodes. IBM's Layer 2 secondary page says the setting "modifies a configuration that IBM manages and is not officially supported for ROVS clusters".
<!-- ev: support-position -->

Everything in this section says the mechanism works. IBM's page says the setting is not officially supported, and it advises a scheduled maintenance window or a development environment. It does not say what the setting does to support for the rest of the cluster. Do not turn it on in production without a maintenance window.

## Write a MultiNetworkPolicy

On a cluster that serves it, a `MultiNetworkPolicy` looks almost exactly like a `NetworkPolicy`. The surrounding chapters and IBM's own tutorial assume this shape. Two things differ: the API group, and an annotation naming the network it applies to.

```yaml
apiVersion: k8s.cni.cncf.io/v1beta1
kind: MultiNetworkPolicy
metadata:
  name: allow-8080-tcp
  namespace: green
  annotations:
    k8s.v1.cni.cncf.io/policy-for: green/vlan20-prod
spec:
  podSelector: {}
  ingress:
    - ports:
        - protocol: TCP
          port: 8080
  egress:
    - ports:
        - protocol: TCP
          port: 8080
  policyTypes:
    - Ingress
    - Egress
```

| Field | Meaning |
|---|---|
| `k8s.v1.cni.cncf.io/policy-for` | Names the **NetworkAttachmentDefinition** the policy applies to, as `<namespace>/<network-name>`, or a bare name for a NAD in the policy's own namespace. Without it the policy has no target. A CUDN renders a NAD **of the same name** into every namespace its `namespaceSelector` matches, so a CUDN named `vlan20-prod` reaching namespace `green` is addressed as `green/vlan20-prod`. |
| `podSelector` | Which pods (and therefore VMs) in the namespace the policy applies to. See [On a localnet CUDN, pod and namespace selectors are not supported](#on-a-localnet-cudn-pod-and-namespace-selectors-are-not-supported). |
| `ingress` / `egress` / `policyTypes` | Identical semantics to `NetworkPolicy`: additive allow rules, deny by omission, stateful. |

Table: Fields of a MultiNetworkPolicy

IBM's documented result for that policy on a localnet CUDN: TCP 8080 keeps working on the attachment while other traffic on it, such as `ping` or an `iperf3` server on 9090, stops, and removing the policy restores it. Source: [Localnet network option](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples).

The policy did that here. Between two VMs on a localnet CUDN, with `policy-for` naming that CUDN, TCP 8080 returned `200` while TCP 9090 and `ping` were blocked, and deleting the policy brought both back.
<!-- ev: mnp-examples-run -->

### On a localnet CUDN, pod and namespace selectors are not supported

Red Hat's [4.21 virtualization networking guide](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/networking), on connecting a VM to a secondary localnet user-defined network, says: "You must use the `ipBlock` attribute to define network policy ingress and egress rules for specific CIDR blocks. Using pod or namespace selector policy peers is not supported."

IBM's example uses `podSelector: {}`, which selects all pods in the namespace. A **selector-based peer**, `from: [podSelector: {matchLabels: ...}]`, is what Red Hat says is unsupported. Write rules with `ipBlock` CIDRs on localnet, which is workable precisely because localnet VMs sit on real VPC subnets with predictable addresses:

```yaml
  ingress:
    - from:
        - ipBlock:
            cidr: 198.18.0.0/24
      ports:
        - protocol: TCP
          port: 8080
```

In a policy with `policyTypes: [Ingress]` and `podSelector: {}`, this rule blocked TCP 8080 from a client at `10.250.1.6`, which is outside `198.18.0.0/24`. With the CIDR changed to `10.250.1.0/24`, TCP 8080 from that client returned `200`, and TCP 9090 and `ping` stayed blocked.
<!-- ev: mnp-examples-run -->

More generally, on an OVN-Kubernetes secondary network, if the network specifies `subnets` you may use `podSelector`, `namespaceSelector` **and** `ipBlock`; if it does not, **only `ipBlock`**. Localnet CUDNs commonly run without cluster-managed subnets.

## Which policy resource covers which network

| Network | Policy resource | Result |
|---|---|---|
| Primary pod network (`eth0`) | `NetworkPolicy` | Enforced, as shown on this page |
| Layer 2 or Layer 3 **primary** UDN/CUDN | `NetworkPolicy`, because it *is* the pod's primary network | Enforced, as shown in [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md) |
| **Localnet** CUDN (secondary) | `MultiNetworkPolicy` with `ipBlock` peers | Off by default. Blocked and allowed traffic as expected once turned on, as shown on this page |
| Layer 2 **secondary** CUDN | `MultiNetworkPolicy`, once turned on | `NetworkPolicy`, `AdminNetworkPolicy` and `BaselineAdminNetworkPolicy` did nothing; `MultiNetworkPolicy` blocked, as shown on this page |

Table: Policy resource for each network type on ROVS
<!-- ev: policy-by-topology -->
<!-- ev: status-table -->

| Problem | Remedy on ROVS today |
|---|---|
| Traffic between VMs on a Layer 2 **secondary** CUDN is unfiltered | No in-cluster remedy on a cluster as delivered. Make the network primary, put a router pod in the path, or use guest firewalls. Turning on `MultiNetworkPolicy` works, but IBM says it is not officially supported on ROVS. |
| Traffic on a **localnet** CUDN interface is unfiltered in-cluster | Same. `MultiNetworkPolicy` is the documented answer and is off by default here. |
| Same-worker VM traffic bypasses VPC security groups | Not fixable with a security group, by definition. On a **primary** network, `NetworkPolicy` covers it: enforcement is in OVS on the node, which is where that traffic flows. On a secondary network, nothing does. |
| Traffic on a Layer 2 or Layer 3 **primary** UDN/CUDN | Ordinary `NetworkPolicy`. Works. |
| A VM's guest OS reconfiguring its own interface | No policy resource fixes this. Guest-level firewall plus appropriate `allow-ip-spoofing` settings on the VNI. |
| Layer 7 filtering | Not available. L3/L4 only. |

Table: What MultiNetworkPolicy does and does not fix

## Compare NetworkPolicy with VMware NSX DFW

This table is an approximate mapping for orientation, not an IBM statement.

| VMware NSX DFW | Kubernetes NetworkPolicy |
|---|---|
| Applied to VMs by security group membership | Applied to pods by label selectors |
| Rules have allow, drop, and reject actions | Only allow rules; deny is implicit by omission |
| Evaluated in order with first-match semantics | All matching policies are unioned (any allow wins) |
| L2-L7 filtering (with DFW + DPI) | L3/L4 filtering only (IP, port, protocol) |
| Distributed across all hypervisors (kernel module) | Distributed across all nodes (OVS ACLs) |
| Managed in NSX Manager UI | Managed via YAML and `oc`/`kubectl` |
| Applied per vNIC | Applied per pod on the **primary** network only. Secondary interfaces are not covered by anything available on ROVS |
| Enforces VM-to-VM traffic on the same host | `NetworkPolicy` does, on the primary network. **VPC security groups do not**: same-worker traffic can bypass them. On a secondary CUDN, nothing does |
| Global DFW sections span all segments | Namespace-scoped; AdminNetworkPolicy gives cluster-wide baseline rules on the **primary** network. AdminNetworkPolicy did not police a secondary CUDN interface in the Layer 2 run |
| DFW + Edge Firewall for layered security | NetworkPolicies + VPC Security Groups for layered security |

Table: NSX DFW compared with Kubernetes NetworkPolicy
<!-- ev: vmware-anp-row -->

The operational model is similar: both are distributed firewalls that enforce policy at the workload level without requiring traffic to pass through a centralized appliance. The main difference is expressiveness. NSX DFW supports Layer 7 rules, ordered rule evaluation, and explicit deny actions, while Kubernetes NetworkPolicies are limited to L3/L4 with additive-only semantics.

NSX DFW is a single, centralised firewall with ordered rule tables. Kubernetes NetworkPolicies are distributed, namespace-scoped, and additive. There is no single place to see all rules; you inspect policies per namespace. `oc get networkpolicy -A` lists all policies across the cluster, but understanding their combined effect requires examining each namespace individually.

For Layer 7 filtering or more advanced policy models in OpenShift, consider AdminNetworkPolicy (ANP, available in OpenShift 4.16+ and served on ROVS) for cluster-wide baseline rules on the **primary** network, or a service mesh for application-layer traffic management. In the Layer 2 run ANP did not filter a secondary CUDN interface; see [What Actually Polices a Secondary CUDN: Nothing](#what-actually-polices-a-secondary-cudn-nothing).

## Clean up

The policies in this chapter stay in force until you delete them, and a leftover deny-all policy blocks traffic for every workload in its namespace. Remove what you applied.
<!-- ev: cleanup-step -->

Delete the NetworkPolicies from the `project-1` namespace. Delete only the ones you applied:

```bash
oc delete networkpolicy deny-all-ingress deny-all-egress deny-all -n project-1
oc delete networkpolicy allow-same-namespace allow-from-monitoring allow-web-to-app -n project-1
oc delete networkpolicy allow-egress-to-database allow-dns-egress deny-egress-except-dns -n project-1
```

Remove the `purpose` label that you added to the `monitoring` namespace. The trailing hyphen removes the label:

```bash
oc label namespace monitoring purpose-
```

Delete the deny-all ingress policy from the Layer 2 test:

```bash
oc delete networkpolicy deny-all-ingress -n scratch-w2b-l2b
```

If you applied the MultiNetworkPolicy, delete it from the `green` namespace:

```bash
oc delete multi-networkpolicies allow-8080-tcp -n green
```

If you set `useMultiNetworkPolicy` to `true`, set it back to `false`. This is a cluster-wide change. Use a maintenance window, as when you enabled it:

```bash
oc patch network.operator.openshift.io/cluster --type=merge \
    -p '{"spec":{"useMultiNetworkPolicy":false}}'
```

The `allow-egress-to-roks-kas` AdminNetworkPolicy belongs to IBM and is put back if you delete it. Leave it in place.

## Where these come from

IBM statements on this page come from three pages:

- [Designing your network for Red Hat OpenShift virtualization on IBM Cloud VPC](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-network-design), for the security-group gap, verbatim: *"Traffic between virtual servers on the same worker node can bypass VPC security controls"*, *"Some network switching occurs within OVS on the worker node and never reaches the VPC infrastructure"* and *"Security group rules are applied only to traffic that traverses the VPC network fabric"*.
- [Localnet UDN examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples), for the `MultiNetworkPolicy` manifest this page takes apart. It is still published with `apiVersion: k8s.ovn.org/v1alpha1`, a group that does not exist.
- [The ROVS limitations page](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations), for *"Kubernetes network policies supported with some limitations"*. IBM does not say which limitations, which is why this page shows measurements.

Red Hat statements come from [Configuring multi-network policy](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/multiple_networks/secondary-networks) and the [4.21 virtualization networking guide](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/networking).
<!-- ev: sources-note -->

## Next steps

- **[42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md)**: Using OpenShift monitoring for VMs and network health.
- **[25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md)**: How the router pod bridges isolated L2 networks to the VPC, and the chokepoint it gives you on a segment nothing else can filter.
- **[62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md)**: The primary-UDN design that makes `NetworkPolicy` work for tier isolation, built and measured.
