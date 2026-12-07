# Build a three-tier app on a ROVS primary Layer 2 UDN
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-09 -->
<!-- style: v1 -->

Set up the namespaces, one Layer 2 primary UDN and three VMs for a web, app and database stack on ROVS, after choosing the isolation mechanism.

By the end of this page you have three namespaces, one primary Layer 2 CUDN and three VMs, one per tier, ready for the tier policies in the next page.

![Diagram: web-vm, app-vm and db-vm in three namespaces on one primary Layer 2 network; web to app on 8080 and app to db on 5432 are allowed, web to db and db to app are denied.](images/62/three-tier-flows.drawio.svg)

[Download the diagram](images/62/three-tier-flows.drawio.svg) to edit it in draw.io.

The diagram shows one Layer 2 primary UDN, `10.200.0.0/16`, made by one ClusterUserDefinedNetwork across three namespaces. `web-vm` at `.0.3` is in `scratch-3tier-web`, `app-vm` at `.0.4` is in `scratch-3tier-app` and `db-vm` at `.0.5` is in `scratch-3tier-db`. TCP 8080 from web to app and TCP 5432 from app to db are allowed. TCP 5432 from web to db and TCP 8080 from db to app are denied. OVN ACLs in OVS on the worker node enforce this, generated from ordinary NetworkPolicy objects. It is not a security group, a guest firewall or a router pod. The client that cannot reach the web tier is in Step 10 and is not drawn here.

## The series

This chapter is a series of three pages. Read them in order.

- [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md) -- choose the isolation mechanism, then build the namespaces, the network and the three VMs (Steps 1 to 5).
- [117 -- Apply and test tier policies on a ROVS primary UDN](117-test-tier-policies-on-a-rovs-primary-udn.md) -- check which interface a policy governs, prove the flows work first, apply the policies, and tell refused from dropped (Steps 6 to 9).
- [118 -- Test the limits of tier isolation for VMs on ROVS](118-find-the-limits-of-tier-isolation-on-rovs.md) -- check the web tier's front door, see the boundary you do not get, recognise three configurations the API accepts and does not honour, and clean up (Steps 10 to 13).


This tutorial builds a web/app/database stack on ROVS and answers one question about it: **where, exactly, is the tier boundary enforced?**

On ROVS the mechanism a Kubernetes-literate reader reaches for first does not police VM tier traffic at all. The mechanism IBM documents for the job is switched off. The mechanism that does work forces a namespace layout most people do not expect.

If you are arriving from VMware, the model you are carrying is NSX Distributed Firewall: a rule set that is enforced in the hypervisor on every vNIC, so that whichever port group a VM sits on and whichever host it lands on, the rule is applied. **Nothing on ROVS behaves like that across all of a VM's interfaces.** Replacing that assumption is this tutorial's real job. The application is a prop.

The results were measured on one ROVS cluster.
<!-- ev: scope-version -->

## Terms used in this tutorial

- **UDN** (user-defined network): A **primary** UDN replaces the pod network for the namespaces it covers, so an ordinary `NetworkPolicy` governs it.
- **CUDN** (ClusterUserDefinedNetwork): the cluster-scoped form of a UDN. One CUDN can span several namespaces, as in Step 4.
- **Primary network** and **secondary network**: the primary network is the one a primary UDN replaces the pod network with. A secondary network is an interface on a VM that is not its primary one.
- **NAD** (NetworkAttachmentDefinition): the object a CUDN creates in each namespace it covers, naming the underlying network.
- **OVN** and **OVS**: OVN enforces `NetworkPolicy` as ACLs in OVS on the node.
- **MultiNetworkPolicy**: the policy resource for secondary networks.
- **NSX DFW** (NSX Distributed Firewall): a rule set enforced in the hypervisor on every vNIC.
- **ODF** (OpenShift Data Foundation): provides the `ocs-storagecluster-ceph-rbd-virtualization` StorageClass the VMs in this tutorial use.
- **SNAT** (source network address translation): how egress from a primary UDN leaves through the node.
- **SCC** (security context constraint): the OpenShift object a privileged router pod needs a custom one of.
- **cloud-init**: first-boot configuration of the guest, covered in [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md).

## Where these come from

IBM statements on this page come from [Designing your network](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-network-design) , [Localnet UDN examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples) and [the ROVS limitations page](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations). The sentence the whole isolation argument turns on is verbatim: *"Traffic between virtual servers on the same worker node can bypass VPC security controls."* Its mechanism, also IBM's: *"Some network switching occurs within OVS on the worker node and never reaches the VPC infrastructure."*
<!-- ev: vendor-sources -->

## The mistake this tutorial prevents

A widely circulated version of this walkthrough applies three `NetworkPolicy` objects selecting VMs by `vm.kubevirt.io/name`, attaches every tier network as a **secondary** interface, and then offers this as proof that the database is firewalled:

```bash
virtctl ssh web-vm -n ${NAMESPACE} -- nc -zv 192.168.20.30 5432
# Expected: Connection refused / timed out
```

That command prints a refusal or a timeout. The database is not firewalled. `NetworkPolicy` never saw that interface, and in that walkthrough nothing was listening on 5432 in the first place, so the "expected" result is what a **dead service** looks like, not what an **enforced boundary** looks like.

Every check in this tutorial is built the other way round: prove the service is reachable from the tiers that use it, and only then prove it is refused from the tiers that must not reach it. A refusal on its own proves nothing.

## Before you begin

- A ROVS cluster (4.21 or later) with bare metal workers, all operators healthy -- see [02a -- Check storage, templates and health of a ROVS cluster](02a-check-storage-templates-and-health-of-a-rovs-cluster.md).
- The `oc` and `virtctl` CLIs.
- ODF healthy with the **`ocs-storagecluster-ceph-rbd-virtualization`** StorageClass present.
- A working understanding of [21 -- Choose and configure CUDN and UDN networks on ROVS](21-understanding-cudn-and-udn.md), [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md) and [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md). This tutorial assumes them rather than repeating them.
- Cluster-admin, or enough rights to create a `ClusterUserDefinedNetwork` (cluster-scoped) and to create namespaces.

## What you will build

The build is three namespaces, one network, three VMs and four `NetworkPolicy` objects. The boundary between tiers is a namespace boundary. It is the only shape in which ordinary `NetworkPolicy` can police VM tier traffic on this platform. Step 4 explains why.

### The VMware comparison

Roughly equivalent to the NSX model (an approximate mapping for orientation, not an IBM statement):

| VMware / NSX | ROVS equivalent in this tutorial |
|---|---|
| Three port groups: `web-pg`, `app-pg`, `db-pg` | Three **namespaces** on one Layer 2 primary UDN |
| VDS / NSX segment carrying all three | One `ClusterUserDefinedNetwork`, `topology: Layer2`, `role: Primary` |
| DFW rule: `web-pg → app-pg` allow TCP 8080 | `NetworkPolicy` in the app namespace, `namespaceSelector: tier=web`, port 8080 |
| DFW rule: `app-pg → db-pg` allow TCP 5432 | `NetworkPolicy` in the db namespace, `namespaceSelector: tier=app`, port 5432 |
| DFW default-drop at the bottom of the section | `podSelector: {}` with no `ingress` rules -- the default-deny policy |
| DFW enforced in the ESXi kernel on every vNIC | OVN ACLs in OVS on the node -- **but only on the primary interface** |
| Security tag applied to a VM | Namespace label. Pod labels work too, but tiers are namespaces here |
| Edge gateway / NSX T1 for north-south | See Step 10. This is where the comparison fails. |

Table: Approximate mapping of the NSX model to this tutorial's ROVS build

NSX DFW covers every vNIC on the VM. The ROVS enforcement point covers **one** interface, and [Step 11](118-find-the-limits-of-tier-isolation-on-rovs.md#step-11-see-the-boundary-you-do-not-get) shows what happens on the others.

## Choose the isolation mechanism

Five mechanisms could plausibly isolate tiers on ROVS. The choice determines the namespace layout, and one part of that layout **cannot be changed after the namespace is created**.

### A. Layer 2 primary UDN with ordinary NetworkPolicy (what this tutorial builds)

Make the tier network the pods' *primary* network rather than an extra NIC. A primary UDN replaces the pod network for the namespaces it covers, so an ordinary `NetworkPolicy` governs it -- the same resource, the same selectors, the same OVN ACL enforcement in OVS on the node.

- **Delivers:** node-local, in-cluster enforcement between tiers, using an API that ROVS serves today with no cluster-level patch and no support question.
- **Costs:** one namespace per tier (see Step 3). OVN owns addressing, so guests get their address by DHCP from OVN and a fixed address means reserving a range with `reservedSubnets` (Step 4). There is no *inbound* path from the VPC or the internet out of the box ([Step 10](118-find-the-limits-of-tier-isolation-on-rovs.md#step-10-check-the-web-tiers-front-door-and-where-policy-stops)).

### B. Localnet CUDN with MultiNetworkPolicy

IBM documents this and demonstrates it end to end. It suits localnet tiers where VMs sit on real VPC subnets with predictable addresses. It is off by default here: `useMultiNetworkPolicy` is `false` on ROVS and the CRD is not served. It worked once turned on, but IBM says turning it on is not officially supported on ROVS ([26](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)). Step 1 has you check rather than assume. Pod and namespace selectors are not supported on localnet in any case -- `ipBlock` only.

### C. VPC security groups (cannot deliver tier isolation)

There are two independent reasons:

1. IBM states that *"traffic between virtual servers on the same worker node can bypass VPC security controls"* ([15](15-security-groups.md#same-worker-traffic-bypasses-security-groups), [26](26-network-policies-and-security.md#gap-1-vms-on-the-same-worker-can-bypass-vpc-security-groups)). Whether the boundary holds becomes a scheduling outcome you do not control. All three VMs in this lab landed on the same worker without being asked to.
2. Security groups only see traffic that reaches the VPC fabric. Tier-to-tier traffic on a Layer 2 CUDN is east-west inside the overlay and never gets there. (Traffic *leaving* the network does reach the fabric -- see [Step 10](118-find-the-limits-of-tier-isolation-on-rovs.md#step-10-check-the-web-tiers-front-door-and-where-policy-stops) -- but that is the north-south edge, not the tier boundary.) For this topology security groups are not unreliable; they are absent.

Security groups remain correct and necessary at the VPC edge. They are not a tier boundary.

### D. Router pod ([25](25-layer2-with-router-pattern.md) Option B)

A pod with a foot in both networks, filtering with `nftables`. It is the only mechanism that certainly works on a Layer 2 **secondary** segment. It costs a genuinely privileged pod, a custom SCC, a single point of failure and a bandwidth bottleneck. Contrast [56 -- Check what a ROVS virtual machine runs as on the host](56-vm-security.md): the VMs do not need privilege, but this router does.

### E. Guest firewalls (firewalld, Windows Firewall)

The only control certainly in force on a Layer 2 secondary segment today. It sits inside the thing it contains, so it is a defence-in-depth layer, not a platform boundary. Use it; do not report it as segmentation.

### Summary of the choice

**If tier traffic must be policed by the platform, the tier network has to be the primary network.** Every other mechanism on this list is not enforced, is not available, or is not a boundary.

## Results table

This table is the deliverable. Every row except the same-worker localnet row was produced by the steps in this tutorial on one ROVS cluster, and every row names the command that proves it on yours. The same-worker localnet row comes from [26](26-network-policies-and-security.md#gap-1-vms-on-the-same-worker-can-bypass-vpc-security-groups).
<!-- ev: results-table -->

| Path | Rides | Policed by | Result | How to prove it on your cluster |
|---|---|---|---|---|
| `app-vm` → `db-vm` TCP 5432 | primary UDN | `NetworkPolicy` (allow) | **Allowed, and it worked** | [Step 8](117-test-tier-policies-on-a-rovs-primary-udn.md#step-8-apply-the-tier-policies-and-re-test-positive-first): `nc -zv 10.200.0.5 5432` from `app-vm` → `Connected`, and `curl` returns `HTTP=200` |
| `web-vm` → `db-vm` TCP 5432 | primary UDN | `NetworkPolicy` (deny) | **Genuinely denied** | [Step 7](117-test-tier-policies-on-a-rovs-primary-udn.md#step-7-prove-the-positive-case-first-with-no-policies) proves the same command succeeded *before* the policy; [Step 8](117-test-tier-policies-on-a-rovs-primary-udn.md#step-8-apply-the-tier-policies-and-re-test-positive-first) shows `Ncat: TIMEOUT.` after |
| `web-vm` → `app-vm` TCP 8080 | primary UDN | `NetworkPolicy` (allow) | **Allowed** | [Step 8](117-test-tier-policies-on-a-rovs-primary-udn.md#step-8-apply-the-tier-policies-and-re-test-positive-first): `nc -zv 10.200.0.4 8080` from `web-vm` → `Connected` |
| `db-vm` → `app-vm` TCP 8080 | primary UDN | `NetworkPolicy` (deny) | **Genuinely denied** | [Step 8](117-test-tier-policies-on-a-rovs-primary-udn.md#step-8-apply-the-tier-policies-and-re-test-positive-first): `Ncat: TIMEOUT.` from `db-vm`, against a port proven open in [Step 7](117-test-tier-policies-on-a-rovs-primary-udn.md#step-7-prove-the-positive-case-first-with-no-policies) |
| `app-vm` → `db-vm` TCP 9999 | primary UDN | `NetworkPolicy` (port not allowed) | Denied | [Step 9](117-test-tier-policies-on-a-rovs-primary-udn.md#step-9-tell-refused-from-dropped): `Ncat: TIMEOUT.` -- note, not "refused" |
| Any VM → any VM on a Layer 2 **secondary** CUDN | overlay | **nothing in-cluster** | **Was unpoliced** | [Step 11](118-find-the-limits-of-tier-isolation-on-rovs.md#step-11-see-the-boundary-you-do-not-get): the *identical* denied flow succeeds over the secondary address, with the policies still in force |
| VM → VM, same worker, same localnet | OVS on the node | **not** the security group | Unpoliced without `MultiNetworkPolicy` | [26](26-network-policies-and-security.md#gap-1-vms-on-the-same-worker-can-bypass-vpc-security-groups); `MultiNetworkPolicy` is off -- Step 1 |
| `web-vm` → the internet | primary UDN, SNAT via the node | nothing in-cluster | **Worked** -- a primary UDN has north-south egress | [Step 10](118-find-the-limits-of-tier-isolation-on-rovs.md#step-10-check-the-web-tiers-front-door-and-where-policy-stops): `curl https://mirror.stream.centos.org/` from `web-vm` → `200` |
| `web-vm` → the internal image registry | primary UDN | n/a | **Was cut** -- a UDN pod is isolated from default-network services | [Step 10](118-find-the-limits-of-tier-isolation-on-rovs.md#step-10-check-the-web-tiers-front-door-and-where-policy-stops): `curl` to the `image-registry` ClusterIP → `curl` exit 28 |
| Internet → `web-vm` | see [Step 10](118-find-the-limits-of-tier-isolation-on-rovs.md#step-10-check-the-web-tiers-front-door-and-where-policy-stops) | VPC security group, at the VPC edge only | Was not delivered by a primary UDN alone | [Step 10](118-find-the-limits-of-tier-isolation-on-rovs.md#step-10-check-the-web-tiers-front-door-and-where-policy-stops): an edge `Route` returned `503` against a service proven `200` in-cluster; `Routes` are ✗ in Red Hat's UDN support matrix |
| Cross-tier traffic if each tier gets its **own** CUDN | nothing -- there is no path | n/a | **Was isolated for pod IP, ClusterIP and DNS** | Step 4: all three time out, against a positive control on the same network |
| A `NodePort` on a tier, from another UDN or the default network | the node | `NetworkPolicy` only -- **not** UDN isolation | **Reached the tier**, until a policy denied it | Step 4: `HTTP 403` across the boundary with no policies; [Step 8](117-test-tier-policies-on-a-rovs-primary-udn.md#step-8-apply-the-tier-policies-and-re-test-positive-first): times out once `default-deny-ingress` is in force |

Table: Paths between tiers, what polices each, and the step that proves it

## Step 1: Check what your cluster serves

Check this first. Do not design against an API and discover at apply time that it is not there.

```bash
oc api-resources | grep -iE 'networkpolic|userdefinednetwork'
```

<!-- ev: step1-api-resources -->
The output was:

```
clusteruserdefinednetworks    k8s.ovn.org/v1                      false   ClusterUserDefinedNetwork
userdefinednetworks           k8s.ovn.org/v1                      true    UserDefinedNetwork
networkpolicies      netpol   networking.k8s.io/v1                true    NetworkPolicy
adminnetworkpolicies anp      policy.networking.k8s.io/v1alpha1   false   AdminNetworkPolicy
baselineadminnetworkpolicies  policy.networking.k8s.io/v1alpha1   false   BaselineAdminNetworkPolicy
```

<!-- ev: multinetworkpolicy-not-served -->
`MultiNetworkPolicy` is **not in that list**. Confirm it directly:

```bash
oc get network.operator.openshift.io cluster -o jsonpath='{.spec.useMultiNetworkPolicy}{"\n"}'
# false

oc api-resources | grep -i multinetworkpolic
# (no output)
```

An attempt to create one fails with an error rather than silently doing nothing:

```bash
cat <<'EOF' | oc create --dry-run=server -f -
apiVersion: k8s.cni.cncf.io/v1beta1
kind: MultiNetworkPolicy
metadata:
  name: probe
  namespace: default
spec:
  podSelector: {}
  policyTypes: [Ingress]
EOF
```

```
error: resource mapping not found for name: "probe" ... no matches for kind
"MultiNetworkPolicy" in version "k8s.cni.cncf.io/v1beta1"
ensure CRDs are installed first
```

**Do not assume `MultiNetworkPolicy` is available.** IBM's own localnet tutorial shows a working `MultiNetworkPolicy` with no enablement step. That is a gap in the IBM tutorial, not evidence the feature is on. Enabling it means patching `network.operator.openshift.io/cluster`, and IBM's Layer 2 secondary UDN page says that setting "is not officially supported for ROVS clusters" -- [26](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs) has the test results. This tutorial is built so that you do not need it.

## Step 2: Set variables

```bash
ns_web="scratch-3tier-web"
ns_app="scratch-3tier-app"
ns_db="scratch-3tier-db"

cudn_name="scratch-3tier-net"
tier_subnet="10.200.0.0/16"

storage_class="ocs-storagecluster-ceph-rbd-virtualization"
data_source="centos-stream9"

# Set after Step 5 -- read them off the cluster, do not guess
ip_web=""
ip_app=""
ip_db=""
```

**Use the virtualisation StorageClass by name.** Use `ocs-storagecluster-ceph-rbd-virtualization`, never the generic `ocs-storagecluster-ceph-rbd`, even though the generic class is the cluster default. The generic class lacks `mapOptions: krbd:rxbounce` and is not the class IBM validates for VM workloads. See [35](35-vm-storage-with-odf.md#why-not-the-generic-class). Name the class explicitly on every VM.

## Step 3: Create the three namespaces with the label already on them

A namespace joins a primary user-defined network by carrying the label `k8s.ovn.org/primary-user-defined-network`. **That label cannot be added after the namespace exists.** ROVS enforces this with a `ValidatingAdmissionPolicy`, so getting the order wrong is not a warning you can ignore -- it is a wall.

Create all three from a manifest that already carries the label:

```bash
cat <<EOF | oc apply -f -
apiVersion: v1
kind: Namespace
metadata:
  name: ${ns_web}
  labels:
    k8s.ovn.org/primary-user-defined-network: ""
    tier: web
---
apiVersion: v1
kind: Namespace
metadata:
  name: ${ns_app}
  labels:
    k8s.ovn.org/primary-user-defined-network: ""
    tier: app
---
apiVersion: v1
kind: Namespace
metadata:
  name: ${ns_db}
  labels:
    k8s.ovn.org/primary-user-defined-network: ""
    tier: db
EOF
```

The `tier:` labels are the ones the policies in [Step 8](117-test-tier-policies-on-a-rovs-primary-udn.md#step-8-apply-the-tier-policies-and-re-test-positive-first) select on. They are ordinary labels and can be changed later; the UDN label cannot.

### Prove the label is immutable

<!-- ev: label-immutable -->
This check takes ten seconds. Adding the label to an existing namespace was denied:

```bash
oc create ns scratch-3tier-nolabel
oc label ns scratch-3tier-nolabel k8s.ovn.org/primary-user-defined-network=""
```

```
The namespaces "scratch-3tier-nolabel" is invalid: : ValidatingAdmissionPolicy
'user-defined-networks-namespace-label' with binding
'user-defined-networks-namespace-label-binding' denied request: The
'k8s.ovn.org/primary-user-defined-network' label cannot be added/removed after
the namespace was created
```

```bash
oc delete ns scratch-3tier-nolabel
```

`oc new-project` creates the namespace first, so the label cannot be added afterwards. Any workflow that creates the namespace first and configures it second -- including most GitOps templates written for the default pod network -- has to be reordered for a primary UDN. See [54 -- Install OpenShift GitOps and deploy a ROVS VM from Git](54-gitops-for-vms.md).

## Step 4: Create one CUDN spanning all three namespaces

The obvious design is one CUDN per tier: a web network, an app network, a db network, and cross-namespace `NetworkPolicy` between them. **That design does not work, and it fails in a way that looks like success at first glance.** Primary UDNs are isolated from one another by construction. Two namespaces on two different primary UDNs have no pod-IP path, no ClusterIP path and no DNS path between them. There is nothing for a `NetworkPolicy` to allow, so the policy sits there looking correct and doing nothing. Red Hat states it outright: *"Network policies that enable traffic between namespaces connected to different user-defined primary networks are not effective. These traffic policies do not take effect because there is no connectivity between these isolated networks."*

With two namespaces on two separate primary CUDNs, an HTTP listener in each, and **no policies anywhere**, the positive control came first:
<!-- ev: separate-cudns -->

```
-- control: client -> the listener on its OWN network --
pod IP     10.202.0.4:8080                        HTTP 403
ClusterIP  172.21.233.72:8080                     HTTP 403
DNS        srv-svc.scratch-3tier-iso-a.svc:8080   HTTP 403

-- the same three addressings, across the two primary CUDNs --
pod IP     10.203.0.4:8080                        curl exit 28  (timed out)
ClusterIP  172.21.99.164:8080                     curl exit 28  (timed out)
DNS        srv-svc.scratch-3tier-iso-b.svc:8080   curl exit 28  (timed out)
eth0 IP    172.17.2.160:8080                      curl exit 7   "No route to host"
```

`403` is the server's own reply to a directory request. It is an HTTP answer, and that is the point: the request that gets a status code inside the network gets nothing at all across it.

Two things in that last line. First, the pod's `eth0` is still there, but on a primary-UDN namespace OVN marks it `role: infrastructure-locked` and it carries no workload traffic -- the identical request to the *same pod's* UDN address answered `403`. Second, read what `curl` actually said. Exit code 7 is "Failed to connect to host", which covers no-route and network-unreachable as well as a refusal, and here it printed `No route to host`. The listener is bound to `0.0.0.0`, so a packet that genuinely reached `eth0` would have **connected**, not been refused. Do not gloss exit 7 as "connection refused" -- that is the exact conflation [Step 9](117-test-tier-policies-on-a-rovs-primary-udn.md#step-9-tell-refused-from-dropped) exists to eliminate.

!!! warning "One thing does cross this boundary: NodePort"
    Pod IP, ClusterIP and DNS are cut. `NodePort`, `LoadBalancer` and `ExternalIP` Services are not. Red Hat: *"NodePort services on user-defined networks are not guaranteed isolation. For example, NodePort traffic from a pod to a service on the same node is not accessible, whereas traffic from a pod on a different node succeeds."* ovn-kubernetes says the same: *"nodeports, loadbalancerIPs and externalIPs can be reached across UDNs."*

    On the two isolated networks, still with no policies, a `NodePort` on the second network's listener answered **`HTTP 403`** -- the server's own reply -- from a pod on the *other* primary UDN and from a pod on the cluster default network, via the node IPs, while pod IP, ClusterIP and DNS to that same listener all timed out. Only the node hosting both pods failed to answer, which is the same-node case Red Hat describes.
    <!-- ev: nodeport-no-policies -->

    So "each tier gets its own network" is not by itself a boundary. One `NodePort` and it is gone, with nothing in the API to tell you. [Step 8](117-test-tier-policies-on-a-rovs-primary-udn.md#step-8-apply-the-tier-policies-and-re-test-positive-first) shows what closes it.

Separate primary UDNs per tier is a legitimate design -- it is the strongest in-cluster isolation available here -- but it is a design for tiers that **must never communicate**. A three-tier application is not that. Use one network and police it.

Create the single CUDN:

```bash
cat <<EOF | oc apply -f -
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: ${cudn_name}
spec:
  namespaceSelector:
    matchExpressions:
    - key: kubernetes.io/metadata.name
      operator: In
      values: ["${ns_web}", "${ns_app}", "${ns_db}"]
  network:
    topology: Layer2
    layer2:
      role: Primary
      ipam:
        mode: Enabled
        lifecycle: Persistent
      subnets: ["${tier_subnet}"]
EOF
```

Check the conditions, not just that the object exists:

```bash
oc get clusteruserdefinednetwork ${cudn_name} \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.message}{"\n"}{end}'
```

```
NetworkAllocationSucceeded=True Network allocation succeeded for all synced nodes.
NetworkCreated=True NetworkAttachmentDefinition has been created in following
  namespaces: [scratch-3tier-app, scratch-3tier-db, scratch-3tier-web]
```

```bash
oc get net-attach-def -A | grep ${cudn_name}
```

Three NADs, one per namespace, all naming the same underlying network.

### Why role: Primary forces subnets, and the static-address option

On `Layer2`, `ipam.mode` is `Enabled` or `Disabled`; there is no `DHCP` mode. The CRD rejects `Disabled` on anything but a secondary network (*"Disabled ipam.mode is only supported for Secondary network"*), so a primary Layer 2 UDN is always `Enabled`, and `Enabled` requires `subnets` (*"Subnets is required with ipam.mode is Enabled or unset"*). Red Hat's *Creating a ClusterUserDefinedNetwork* procedure describes `subnets` as optional; that holds for `Secondary` only.

OVN then allocates from that subnet and serves the guest its address over DHCP inside the segment. That is not the same as "no static IPs": `reservedSubnets` carves a range out of `subnets` and excludes it from automatic allocation -- *"reserved for static IP assignment ... IPs from these ranges can still be requested through static IP assignment"* -- and the CRD accepts it on `Primary` only. Check it on your own cluster with `oc get crd clusteruserdefinednetworks.k8s.ovn.org -o yaml`.

`lifecycle: Persistent` is the separate mechanism, and the one this tutorial uses: it keeps a VM's allocated address across restart and live migration, which is what a tier that other tiers address by IP needs. To preserve a *migrated* VM's original address, see [25](25-layer2-with-router-pattern.md) and [37](37-migrating-vms-with-mtv.md).

## Step 5: Build the three VMs

Three VMs, one per namespace. Three things about the manifest:

- **The VM does not name the tier network.** It declares the ordinary `pod: {}` network with `masquerade` binding, exactly as any VM on the default pod network would. In a primary-UDN namespace OVN substitutes the UDN, and the interface arrives as `ovn-udn1`. Naming the primary network explicitly via `multus` is a real and popular mistake -- [Step 12](118-find-the-limits-of-tier-isolation-on-rovs.md#step-12-recognise-three-configurations-the-api-accepts-and-does-not-honour) shows how it fails.
- **`cloudinitdisk` appears in `devices.disks` *and* in `volumes`.** [Step 12](118-find-the-limits-of-tier-isolation-on-rovs.md#step-12-recognise-three-configurations-the-api-accepts-and-does-not-honour) covers why relying on KubeVirt to fill in the missing entry is not safe, even though KubeVirt filled it in here.
- **All three tiers get the same listener, including the web tier.** The loop has no "this tier has no service" branch, deliberately. Every VM in this lab is a destination as well as a source, so every negative result later has a matching positive one. A build in which one VM silently has nothing listening makes a connectivity test unfalsifiable.

```bash
for spec in web:8080 app:8080 db:5432; do
  tier="${spec%%:*}"; port="${spec##*:}"
cat <<EOF | oc apply -f -
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: ${tier}-vm
  namespace: scratch-3tier-${tier}
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: ${tier}-vm-root
    spec:
      sourceRef:
        kind: DataSource
        name: ${data_source}
        namespace: openshift-virtualization-os-images
      storage:
        storageClassName: ${storage_class}
        accessModes: [ReadWriteMany]
        volumeMode: Block
        resources:
          requests:
            storage: 30Gi
  template:
    metadata:
      labels:
        kubevirt.io/domain: ${tier}-vm
        tier: ${tier}
    spec:
      domain:
        cpu: {cores: 1, sockets: 1, threads: 1}
        memory: {guest: 2Gi}
        devices:
          disks:
          - name: rootdisk
            disk: {bus: virtio}
          - name: cloudinitdisk
            disk: {bus: virtio}
          interfaces:
          - name: default
            masquerade: {}
          rng: {}
      networks:
      - name: default
        pod: {}
      volumes:
      - name: rootdisk
        dataVolume: {name: ${tier}-vm-root}
      - name: cloudinitdisk
        cloudInitNoCloud:
          userData: |
            #cloud-config
            user: centos
            password: <vm-password>
            chpasswd: {expire: False}
            packages:
            - qemu-guest-agent
            - nmap-ncat
            write_files:
            - path: /etc/systemd/system/tier-app.service
              content: |
                [Unit]
                Description=tier listener
                After=network-online.target
                [Service]
                ExecStart=/usr/bin/python3 -m http.server ${port} --bind 0.0.0.0
                Restart=always
                [Install]
                WantedBy=multi-user.target
            runcmd:
            - systemctl enable --now qemu-guest-agent
            - systemctl daemon-reload
            - systemctl enable --now tier-app.service
EOF
done
```

**Use `runcmd`, not `bootcmd`, for anything that needs a package.** `bootcmd` runs in cloud-init's **init** stage, before `cc_package_update_upgrade_install` installs anything. With `systemctl enable --now qemu-guest-agent` in `bootcmd`, first boot fails with `Unit qemu-guest-agent.service not found` -- in the console log, at exactly the moment this step tells you to wait for the VMs. `runcmd` runs in the **final** stage, after `packages:`. The same ordering is why `write_files` (init stage) can safely write a unit that `runcmd` (final stage) then enables.

**A background command in `runcmd` is not a service.** `python3 -m http.server 8080 &` in `runcmd` dies with cloud-init and does not come back after a reboot. The manifest above writes a systemd unit with `Restart=always` and enables it. Do the same for anything you expect to still be listening later. See [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md).

Wait for all three, then read their addresses off the cluster:

```bash
oc get vmi -A -o wide | grep scratch-3tier
```

```
scratch-3tier-app  app-vm  Running  10.200.0.4  kube-...-00000167  True  True
scratch-3tier-db   db-vm   Running  10.200.0.5  kube-...-00000167  True  True
scratch-3tier-web  web-vm  Running  10.200.0.3  kube-...-00000167  True  True
```

```bash
ip_web=$(oc get vmi web-vm -n ${ns_web} -o jsonpath='{.status.interfaces[0].ipAddress}')
ip_app=$(oc get vmi app-vm -n ${ns_app} -o jsonpath='{.status.interfaces[0].ipAddress}')
ip_db=$(oc get vmi db-vm  -n ${ns_db}  -o jsonpath='{.status.interfaces[0].ipAddress}')
echo "web=$ip_web app=$ip_app db=$ip_db"
```

In one run, the scheduler put all three VMs on `...-00000167`, and nobody asked for that.
<!-- ev: same-worker -->

That is the exact case where VPC security groups do not see the traffic at all ([15](15-security-groups.md#same-worker-traffic-bypasses-security-groups)). If an isolation story depends on VMs being on different workers, it has no isolation: it has a scheduling coincidence.

## Next steps

[117 -- Apply and test tier policies on a ROVS primary UDN](117-test-tier-policies-on-a-rovs-primary-udn.md) checks which interface a policy governs, proves the flows work with no policies, applies the four policies and tells "refused" from "dropped".
