# Decide whether tenants can share a ROVS cluster

<!-- evidence: executed cluster=rovs-prod date=2026-09-22 -->
<!-- style: v1 -->

Tenants can share a ROVS cluster API if you control every sign-in system. A shared secondary network needs a setting IBM does not officially support.

[59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md) works out who gets an identity and what it reaches. This page answers the question a service provider asks before that: can two tenants share a cluster? The page is a design argument, not a procedure. It rests on two facts: an IBM Cloud service access role covers the whole cluster unless its policy names a namespace, and the only in-cluster policy for a secondary CUDN interface, `MultiNetworkPolicy`, is off by default and IBM says turning it on is not officially supported on ROVS. It also gives the cost of one cluster per tenant.

No full two-tenant estate was built and attacked. One part was run: two identity providers with same-email users showed one tenant reaching the other's namespace (see [59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md#bringing-your-own-identity-provider)). The rest of this page reasons from the measurements to a conclusion.
<!-- ev: no-two-tenant-estate -->
<!-- ev: design-argument-measurements -->

![Diagram: a shared ROVS cluster with two tenants. Each tenant has its own namespaces and a NetworkPolicy on the primary network. Both tenant VMs attach to a secondary CUDN interface that nothing polices, because MultiNetworkPolicy is off.](images/63/shared-cluster.drawio.svg)

[Download the diagram](images/63/shared-cluster.drawio.svg) to edit it in draw.io.

The diagram shows what a shared cluster keeps apart and what it does not. Each tenant's namespaces are kept separate with `RoleBinding`s, and a `NetworkPolicy` polices the primary network. The secondary CUDN interface, Layer 2 or localnet, is not policed as delivered, because `MultiNetworkPolicy` is off on a ROVS cluster.

## Terms used in this tutorial

- **Tenant**: a customer, or a team, whose work must stay separate from everyone else's.
- **Service access role**: an IBM Cloud role that gives access to the cluster. A service access role is cluster-wide unless its policy names a namespace.
- **`RoleBinding`**: an OpenShift binding that gives a user a role inside a namespace.
- **CUDN** (ClusterUserDefinedNetwork): a network the cluster defines for VMs and pods. A secondary CUDN includes Layer 2 and localnet networks.
- **`NetworkPolicy`**: the Kubernetes resource that polices a pod's primary network.
- **`MultiNetworkPolicy`**: the resource designed to police secondary network interfaces.
- **Blast radius**: what a mistaken change or grant reaches.

## In brief

- **Permissions can be kept separate.** Give a tenant's people nothing from IBM Cloud except the right to find the cluster, and give them their own namespaces inside OpenShift. That works, and it was measured.
  <!-- ev: design-argument-measurements -->
- **OpenShift knows a signed-in person by their email address.** If two tenants' sign-in systems send the same address, OpenShift treats them as the same person, and one tenant gets the other's access. Access given this way also stays after the person is removed from IBM Cloud. See [59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md#bringing-your-own-identity-provider).
- **The secondary network can be kept separate only with a setting IBM does not officially support.** `MultiNetworkPolicy` is off on a ROVS cluster as delivered. Once turned on, it policed secondary interfaces correctly, but IBM says turning it on is not officially supported for ROVS clusters. For tenants that need secondary networks, the choice is a shared cluster running that setting, or one cluster per tenant.

## The four surfaces a provider has to isolate

"Multi-tenancy" is not one thing. A provider has to isolate four separate surfaces, and ROVS gives a different answer for each.

| Surface | Can it be isolated on a shared cluster? |
|---|---|
| **The Kubernetes API** -- who can read and change which objects | **Yes**, with OpenShift `RoleBinding`s |
| **Compute and storage** -- noisy neighbours | **Mostly**, with quotas and limit ranges |
| **The primary pod network** | **Yes**, with `NetworkPolicy` |
| **A secondary network interface** | **Only with `MultiNetworkPolicy`, which is off by default and which IBM does not officially support turning on** |

Table: Isolation of the four surfaces on a shared ROVS cluster

The first three are ordinary Kubernetes work. The fourth decides the design, because it turns on IBM's support position rather than on configuration alone.

## Why the Kubernetes API is not the problem

[59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md) shows that a service access role that names no namespace is cluster-wide, and that `Writer` like that reads every secret in the cluster. IBM Cloud can scope a role to one namespace, but this page's design grants the tenant no service access role and binds them inside OpenShift instead:

| Give the tenant | Result |
|---|---|
| no service access role | nothing by default |
| a way to reach the API server | they can log in and see nothing |
| `edit` via a `RoleBinding` in their namespaces | exactly those namespaces |

Table: What each grant gives a tenant

This is the mechanism every OpenShift multi-tenant estate uses.

!!! warning "It only works if you start from zero"
    OpenShift RBAC is additive. A `RoleBinding` cannot take back what a service access role already granted. A tenant given `Writer` "to keep it simple", with no namespace named, still reads every secret in the cluster, and the namespace bindings add nothing. Testing the tenant's own namespace does not reveal this, because it looks correct.

!!! warning "A binding by user name is a binding by email address"
    A federated user's OpenShift name is `IAM#<email>`, and two identity providers asserting the same email become one OpenShift user. In one test, tenant B's user, from a second identity provider, read tenant A's namespace through tenant A's `RoleBinding`, and still could after tenant A's user was removed from IAM. See [59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md#bringing-your-own-identity-provider).
    <!-- ev: same-email-idps -->

## Why the network is the problem

The tests are recorded in [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md):

- A `NetworkPolicy` polices a pod's primary network: the default pod network, or a UDN with `role: Primary`.
- A `NetworkPolicy` does not police a secondary CUDN interface at all, whether Layer 2 or localnet. A policy in force in a namespace had zero effect on the same VM's secondary interface.
- `MultiNetworkPolicy`, the resource designed for this, is off on a ROVS cluster as delivered: `useMultiNetworkPolicy` is `false` and the CRD is not served.
- Turning on `useMultiNetworkPolicy` is one cluster-wide setting. Once on, a `MultiNetworkPolicy` blocked and allowed traffic correctly on Layer 2 and localnet secondary interfaces, for pods and for a VM, and turning the setting off again was clean.
- IBM's Layer 2 secondary UDN page says this setting "is not officially supported for ROVS clusters", and that it restarts OVN-Kubernetes pods on every worker, which can briefly disrupt running VMs. See [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs).

<!-- ev: secondary-cudn-no-policy -->

!!! warning "On a shared cluster as delivered, secondary-network traffic between tenants is not policed"
    On a cluster as delivered there is no enforcement point. `NetworkPolicy` is inert against the interface, `MultiNetworkPolicy` is off, and `EgressFirewall` was inert as well. The only in-cluster fix is to turn on `MultiNetworkPolicy`, which IBM says is not officially supported on ROVS.

    `AdminNetworkPolicy` and `BaselineAdminNetworkPolicy` are served. They are cluster-default-network resources. Do not report a secondary segment as filtered because the API accepted an `AdminNetworkPolicy`.

Secondary networks are not an exotic choice on ROVS. They are how a VM gets a VLAN-backed interface that looks like the one it had in vSphere (an approximate mapping for orientation, not an IBM statement), which is what a migrated workload usually wants.

## One cluster per tenant

A cluster per tenant removes the need for secondary-network policy between tenants, and so removes the need for a setting IBM does not officially support. It also limits the reach of a mistaken grant.

| | Shared cluster | Cluster per tenant |
|---|---|---|
| API isolation | Yes, via `RoleBinding`s | Yes, trivially |
| **Secondary network isolation** | **Only with `MultiNetworkPolicy` turned on, which IBM does not officially support** | Not needed -- one tenant per cluster |
| Cluster-scoped objects (CUDN, `AdminNetworkPolicy`, `NodeNetworkConfigurationPolicy`) | Only the provider may touch them | The tenant may hold them safely |
| Blast radius of a mistaken grant | Every tenant | One tenant |
| An accidental `Writer` grant | Reads every tenant's secrets | Reads their own |

Table: Shared cluster compared with a cluster per tenant

### The test to apply

The test is not about who pays. It is whether the object affects anything outside the holder's own blast radius.

On a dedicated cluster, "everyone on the cluster" is one tenant, so their own network admin can hold a cluster-scoped role such as the `rovs-network-admin` ClusterRole in [59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md). On a shared cluster the same role lets one tenant change another's networking, so only the provider may hold it.

### When a shared cluster is still right

A shared cluster carries tenants that use only the primary network, when the provider owns every cluster-scoped object. That is a normal container platform, and `NetworkPolicy` covers it.

Tenants that need secondary networks (VLAN-backed interfaces, localnet or Layer 2 segments) can share a cluster only if the provider turns on `MultiNetworkPolicy` and accepts that IBM does not officially support that setting on ROVS. For VM workloads migrated from vSphere, secondary networks are most of them. Without that setting, those tenants need a cluster each.

## What a cluster per tenant costs

Cluster-per-tenant is the more expensive answer.

- **A ROVS cluster has a floor of three bare metal workers.** A tenant too small to fill them still pays for them.
- **Every cluster is a separate add-on lifecycle**, a separate upgrade, and a separate set of things to monitor.
- **The provider's operations team needs access to all of them.** That is its own design problem, covered in the section "The provider's own operations team".

### What the floor costs

Three workers is the minimum, so the cheapest possible ROVS cluster is three of the smallest profile.

Price the ROKS worker plan, not the VPC bare metal profile. They are different products with different rates, and the VPC figure is the lower of the two. The plan used here is `containers.kubernetes.vpc.mx3d.metal.64x512.roks`. Its `eu-de` deployment prices two instance-hour components: the worker itself, and a separate `part-roks.rove.instance` line for the Virtualization Service. See [49 -- Allocate ROVS worker costs to teams with chargeback queries](49-cost-management.md) for the full breakdown and for ODF, which is metered differently again.

These are IBM public list prices for `eu-de`, in USD, read from the Global Catalog on 22 September 2026:

| Worker profile | Compute | ROVS | Per worker | 3 workers | Per year |
|---|---|---|---|---|---|
| `mx3d-metal-16x128` | $6.469 | $0.297 | $6.77/hr | $20.30/hr | **~$178,000** |
| `mx3d-metal-48x512` | $8.336 | $0.297 | $8.63/hr | $25.90/hr | ~$227,000 |
| `mx3d-metal-64x512` *(the cluster these tutorials use)* | $8.703 | $0.297 | $9.00/hr | $27.00/hr | **~$237,000** |

Table: List price of a three-worker ROVS cluster by worker profile

<!-- ev: list-price-floor -->

The figures exclude ODF or File Storage, internet egress, and floating IPs.

### No reserved rate is published for these profiles

The `mx3d` profiles are absent from `is.reservation` entirely, which is where 1-year and 3-year rates live for profiles that have them. The figures in the price table are pay-as-you-go with no visible committed discount.

### List price is not what an account pays

These are IBM's published list rates. A real account's billing can differ substantially, and the ROKS worker plan is not priced in the public catalog the way VPC bare metal is, so the two cannot be reconciled from public data. An account's own billing is available from this command:

```bash
ibmcloud billing resource-group-usage <resource-group> --output json
```

The command returns one entry per month, each with the resources of the group and their billed cost. The prices on this page are IBM's list rates. The page states no billed rate.
<!-- ev: billing-command -->

### The entry price of a dedicated cluster

Roughly $178,000 a year at list is the entry price of a dedicated ROVS cluster, before storage and egress, and before any discount your account may carry.

A second dedicated cluster adds about that much a year at list.

A tenant whose workloads fill a third of three `mx3d-metal-16x128` workers pays for all three, which is three times its share. A tenant that fills most of a cluster pays for little unused capacity.

For a customer conversation, the statement is: a shared cluster is cheaper, and on ROVS it isolates the network layer that migrated VMs usually need only with a setting IBM does not officially support. A dedicated cluster removes the problem and starts at about $178,000 a year at list, in compute alone.

[26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md) records a network policy test against one VM's secondary interface: a policy in force in a namespace had zero effect on it.
<!-- ev: network-isolation-test-ref -->

## The provider's own operations team

The aim is one estate of identities that reaches many tenant clusters, without tenants reaching each other.

| Grant | Where | Notes |
|---|---|---|
| an **access group** per role, not per person | IBM Cloud | behaved identically to a direct policy, including the OpenShift RBAC sync |
| policies scoped to **specific cluster instances** | IBM Cloud | instance scoping isolated properly -- 401 on a cluster not granted |
| standing **Reader**, not Manager | IBM Cloud | `view` excludes secrets; `Manager` is `cluster-admin` |
| cluster-admin by **group membership added and removed** | IBM Cloud | break-glass, not standing |

Table: Grants for the provider's operations team

<!-- ev: provider-operations -->

Two operational facts belong in the runbook.

- **IAM changes took minutes and answered inconsistently while they settled.** A break-glass runbook that says "add yourself to the group and run the command" will fail the first time and work the second. Say so, or the on-call engineer will assume the grant failed and escalate.
- **`ibmcloud iam service-policy-update --roles` silently widened a policy** to every service in the account when measured. Any automation that maintains provider access must read policies back after writing them, or prefer delete-and-recreate.
<!-- ev: provider-operations -->

## What has to be contractual

Some of this cannot be solved with configuration.

- **The provider holds `cluster-admin` on every tenant cluster.** There is no technical way to run a managed service without it. What protects the tenant is process and audit, not RBAC.
- **A tenant on a shared cluster can see the platform's own namespaces.** Even `view` reaches 75 namespaces and 356 ConfigMaps on the cluster used in [59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md).
- **Secondary-network isolation between tenants depends on a setting IBM does not officially support on ROVS**, so a contract that promises it rests on a configuration outside IBM's support.

## Checklist for a tenant design

- [ ] Every tenant needs only the primary network, or has their own cluster, or the provider has turned on `MultiNetworkPolicy` and accepted that IBM does not officially support it.
- [ ] No tenant holds an IBM Cloud service access role. Their access is `RoleBinding`s.
- [ ] Cluster-scoped objects are held by whoever owns the whole cluster, and nobody else.
- [ ] The provider's standing access is `Reader`; `cluster-admin` is added and removed.
- [ ] Automation that writes IAM policies reads them back.
- [ ] Nothing in the contract promises isolation the platform cannot enforce.

## Next steps

- [51 -- Control VM access and tenant isolation on ROVS with RBAC](51-rbac-and-multitenancy.md): set up RBAC and namespaces for several teams.
- [60 -- Build a ROVS VM on a localnet network with internet access](60-end-to-end-localnet-vm.md): build a complete VM on a VPC subnet.

## Where these come from

The access model on this page is sourced in [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#where-these-come-from) and [21 -- Choose and configure CUDN and UDN networks on ROVS](21-understanding-cudn-and-udn.md#where-these-come-from).
