# Design account and access for a ROVS cluster on IBM Cloud

<!-- evidence: executed cluster=rovs-prod date=2026-09-22 -->
<!-- style: v1 -->

Decide who can find a ROVS cluster and what each person can do in it, with IBM Cloud IAM roles and OpenShift RoleBindings, and the result for each.

![Diagram: three independent places decide access: the IBM Cloud platform role, the IBM Cloud service access role with its bindings, and OpenShift RBAC.](images/59/access-layers.drawio.svg)

[Download the diagram](images/59/access-layers.drawio.svg) to edit it in draw.io.

The diagram shows three places that decide access, in three rows. The IBM Cloud platform role, scoped by the cluster or a resource group, decides whether you can find the cluster. The IBM Cloud service access role is scoped by the whole cluster, or one namespace if the policy names it. Its role Manager creates the binding `ibm-admin` to the ClusterRole `cluster-admin`. Writer creates `ibm-edit` to `edit`. Reader creates `ibm-view` to `view`. OpenShift RBAC is scoped by a namespace or the cluster, and a RoleBinding gives one person one role in one namespace.

## Terms used in this tutorial

- **IAM** (IBM Cloud access management): decides who exists, who can find the cluster, and three broad roles inside it.
- **Namespace** (also called a project): the unit OpenShift permissions can be limited to.
- **RoleBinding**: an OpenShift object that gives one person one role in one namespace.
- **ClusterRole**: an OpenShift object that carries permissions. A service access role binds one across the whole cluster, or in one namespace if the policy names it.
- **Platform role**: an IBM Cloud role that decides whether you can find the cluster.
- **Service access role**: an IBM Cloud role that decides what you may do inside the cluster. Its policy covers the whole cluster, or one namespace if the policy names it.
- **Access group**: a group that carries the policies, with identities added to it.
- **Service ID**: an IBM Cloud identity for a program, with an API key.
- **Federation**: connecting your company's sign-in system to IBM Cloud, so people sign in with their company account instead of an IBMid.
- **SAML identity provider**: the kind of identity provider that is registered in IBM Cloud for federation.
- **App ID**: an IBM service that was used for company sign-in. IBM stopped new App ID sign-in setups.
- **Context-based restriction (CBR)**: an IBM Cloud rule with an allowed zone of addresses. An address outside the zone is blocked from the protected API.
- **UDN, CUDN, NNCP, NetworkAttachmentDefinition, EgressFirewall**: Kubernetes objects inside the cluster, not VPC resources. UDN is `UserDefinedNetwork`, CUDN is `ClusterUserDefinedNetwork` and NNCP is `NodeNetworkConfigurationPolicy`.
- **Kasten K10**: a backup product that ran as `cluster-admin` on the cluster used here.

## In plain words

Two separate systems decide who can do what on a ROVS cluster.

- **IBM Cloud access management (IAM)** decides who exists, who can find the cluster, and three broad roles inside it: read, change, or administer. Each of those roles covers **the whole cluster** unless the policy names one namespace. Both are in IBM's documentation, and the namespace form is shown in [A service access role scoped to one namespace](#a-service-access-role-scoped-to-one-namespace).
- **OpenShift's own permissions** can say "this project only". A project is a namespace, and an OpenShift RoleBinding gives one person one role in one namespace.

The two add up. OpenShift cannot take away what IAM gave. The pattern used on this page therefore gives people nothing from IAM except the right to find the cluster, and then grants what they need inside OpenShift, namespace by namespace.

People can sign in with their company account instead of an IBMid. IBM calls this federation, and it connects your company's sign-in system to IBM Cloud. Inside OpenShift such a person is known by their **email address**. That has two consequences you have to plan for, and the table in the next section shows them.

[51 -- Control VM access and tenant isolation on ROVS with RBAC](51-rbac-and-multitenancy.md) answers what a person can do inside the cluster. This page answers the question that comes before it: who gets an identity at all, and what does it reach?

That turns on things tutorial 51 does not cover: resource groups, access groups, service IDs, and the two different kinds of IBM Cloud role. A mistake at this layer cannot be repaired with careful OpenShift RBAC, because **RBAC can only add permissions, never remove them**.

### What you can and cannot do

The table summarises the results.
<!-- ev: test-record -->

| You can | You cannot |
|---|---|
| Limit a person to one or more namespaces, with OpenShift RoleBindings | Give a service access role without naming a namespace and expect a RoleBinding to narrow it. The role covers the whole cluster |
| Give read-only access to the whole cluster. It does not include secrets, but it does include every project's names and settings | Give "change" access through IAM without also giving access to every secret in the cluster |
| Let people sign in with their company account, through a SAML identity provider registered in IBM Cloud | Use IBM's App ID service for that any more. IBM stopped new App ID sign-in setups |
| Remove a person from IAM and have their IAM-granted cluster roles disappear within minutes | Rely on that for access you granted inside OpenShift. A RoleBinding you made by hand stays after the person is removed |
| Keep two people with the same email address apart in IAM | Keep them apart in OpenShift. Two sign-in systems that send the same email address become **one** OpenShift user, who gets both people's access |
| Give a program its own identity with a service ID and an API key | Give cluster access to a program through a trusted profile. It gets an OpenShift user with no permissions and no way to log in |
| Attach your company directory to IBM Cloud | Attach it to the cluster directly. The cluster only trusts IBM Cloud |

Table: What IBM Cloud IAM and OpenShift RBAC can and cannot do on ROVS
<!-- ev: summary-table -->

The rest of this page is the measurements behind each row, for the specialist who has to design or audit it.

## Next steps

- [63 -- Decide whether tenants can share a ROVS cluster](63-multi-tenant-access.md): how a provider offers access to several tenants.

## Where these come from

Two things on this page come from IBM's own statements. The rest are results from a ROVS cluster:

- the names and meanings of the platform and service access roles, from [IAM platform access roles](https://cloud.ibm.com/docs/openshift?topic=openshift-iam-platform-access-roles);
- the supported way for a service ID to reach the cluster API, from [Accessing clusters with automation](https://cloud.ibm.com/docs/openshift?topic=openshift-cluster-access-automation).

The persona design rests on one statement of IBM's. Of the **Manager** service access role, IBM says it grants *"read and write to all Kubernetes resources"* and, when cluster-scoped, corresponds to *"the RBAC `cluster-admin` cluster role"*. That was confirmed on the cluster, along with the `Writer` and `Reader` equivalents, which are the ones that decide the design.
<!-- ev: sources-and-checks -->

## The three systems, and which problem each one solves

Access on ROVS is decided in three places. They are independent, and none can substitute for another.

| System | Decides | Scoped by |
|---|---|---|
| **IBM Cloud platform role** | whether you can *find* the cluster | the cluster, or a resource group |
| **IBM Cloud service access role** | what you may do inside it | **the whole cluster, or one namespace if the policy names it** |
| **OpenShift RBAC** | what you may do inside it | a namespace, or the cluster |

Table: The three places that decide access on ROVS

Most people need a grant in at least two of them. The rest of this page is the consequences of the middle row.

## Read this first: four results that decide your design

### 1. "No access" usually looks like success

An identity with no permissions whatsoever was asked what it could see:

| Service | Reply |
|---|---|
| Kubernetes Service -- list clusters | **`200 OK`**, body `[]` |
| Resource Controller -- list instances | **`200 OK`**, `rows_count: 0` |
| VPC -- list VPCs | `403`, `not_authorized` |

Table: Replies to an identity that has no permissions

Two of the three answered "you have nothing", not "you may not". An empty success looks the same as an empty account. An access review scripted against HTTP status codes is wrong before it starts: it reports "no access" both for a permission that does not exist and for one that was never granted, Read the body, and compare it against what you know is there.

### 2. A context-based restriction does not cover the management API

A CBR rule with `api_type: cluster` protects the cluster's **Kubernetes API** and nothing else.

A service ID holding `Manager` on the cluster was used from an IBM Cloud Shell session at `198.51.100.50`, an address deliberately not in the allowed zone.
<!-- ev: cbr-management-api -->

| From outside the allowed zone | Result |
|---|---|
| list clusters via `containers.cloud.ibm.com` | **HTTP 200**, full detail |
| `ibmcloud ks cluster config` | **succeeded** -- kubeconfig downloaded |
| `oc get nodes` | **`dial tcp ...:31228: i/o timeout`** |

Table: Calls from outside the allowed zone under a CBR rule with api_type cluster

The management API is a different API type, and the rule did not cover it. From the IP outside the zone, that identity read the cluster's name and ID, master URL, ingress hostname, pod and service subnets, node count, version, private and public service endpoints, and trusted profile ID. It also downloaded a working kubeconfig.

None of that opened the cluster on its own, because the API the kubeconfig points at was blocked. That is a complete set of reconnaissance details. It tells an attacker which IP range they need to be in.

!!! warning "The same rule can block a worker reload"
    In one run, a worker reload on a cluster with this kind of rule stayed stuck for five hours with `Worker unable to talk to IKS servers`, and finished within six minutes of the rule being disabled. Another worker's reload under the same rule had finished normally. See [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md).
<!-- ev: worker-reload-cbr -->

### 3. A platform role is a discovery convenience, not a gate

An identity holding service access `Manager` and no platform role was checked as follows.
<!-- ev: manager-no-platform-role -->

| Check | Result |
|---|---|
| `ibmcloud ks clusters` | **0 clusters -- invisible** |
| `ibmcloud ks cluster config` | produces nothing |
| `oc login` against a **hard-coded** server URL | **succeeds** |
| `oc auth can-i '*' '*'` | **yes** |
| delete nodes, read any secret | **yes** |

Table: An identity with Manager and no platform role

An identity can be `cluster-admin` while being invisible to `ibmcloud ks clusters`. A platform role is not needed to use a cluster. It is needed to find one. The only thing it withholds is the API server address, which appears in every kubeconfig, every support ticket, and every chapter of these tutorials.

Reviewing who can reach a cluster by listing who can see it therefore misses the most dangerous case. The reliable question is "who holds a service access role on this cluster".

### 4. Every service access role is cluster-wide until a policy names a namespace

Three service access roles give access inside the cluster. When the policy names no namespace, each binds a ClusterRole across the **whole cluster**:

| Service access role | Binding created | ClusterRole |
|---|---|---|
| **Manager** | `ibm-admin` | `cluster-admin` |
| **Writer** | `ibm-edit` | `edit` |
| **Reader** | `ibm-view` | `view` |

Table: The three service access roles and the bindings they create

The behaviour behind those names:
<!-- ev: role-equivalents -->

| Check | Manager | Writer | Reader |
|---|---|---|---|
| `'*'` on `'*'` | yes | no | no |
| create VMs | yes | yes | no |
| list VMs in every namespace | yes | yes | yes |
| delete nodes | yes | no | no |
| create ClusterRoleBindings | yes | no | no |
| **read secrets in any namespace** | yes | **yes** | no |
| **patch the IBM-managed `HyperConverged`** | yes | **yes** | no |

Table: What each service access role could do

`Writer` is not a developer role, although the name suggests one. It read every secret in the cluster, including other teams' database passwords, API keys, and the vSphere credentials MTV stores, and it could change the `HyperConverged` CR that IBM owns. There is no narrower role. The only narrower scope is a namespace named in the policy, as in [A service access role scoped to one namespace](#a-service-access-role-scoped-to-one-namespace). IBM's table lists three more service roles (Compliance Management, Key Manager, Service Configuration Reader); none carries a Kubernetes action there.

## A service access role scoped to one namespace

IBM: *"you can also scope service access roles to Kubernetes namespaces"*, and its example custom role for app developers is the *"Writer service access role scoped to a namespace"* ([IBM: IAM roles and actions](https://cloud.ibm.com/docs/openshift?topic=openshift-iam-platform-access-roles)). In the test, a service ID held `Viewer` (platform) on the cluster and `Writer` with `namespace=nsprobe-a`:

```bash
ibmcloud iam service-policy-create <service-id> --roles Writer \
  --service-name containers-kubernetes --service-instance <cluster-id> \
  --attributes "namespace=nsprobe-a"
```

IBM created a RoleBinding `ibm-edit` in `nsprobe-a`, pointing at the `edit` ClusterRole. As that service ID (`oc login -u apikey`), `can-i` answered:

| Check | `nsprobe-a` (named) | `nsprobe-b` |
|---|---|---|
| get secrets | yes | no |
| create VMs | yes | no |
| create RoleBindings | no | no |
| get secrets in every namespace (`-A`) | no | no |
| list nodes | no | no |

Table: What a Writer policy that names one namespace allowed

A real read of a secret in `nsprobe-a` worked, and the same read in `nsprobe-b` was refused.
<!-- ev: iam-namespace-scope -->

## The rule that follows: a role that names no namespace cannot be trimmed

Tenancy means "this person owns this project and nothing else". To say that, you need a permission scoped to a **namespace**. IBM Cloud IAM can scope a service access role to a namespace, and an OpenShift RoleBinding can too. The danger is a role that names no namespace: it covers every namespace.

You cannot fix that afterwards, because **OpenShift RBAC is additive**. Permissions from every source are added together and there is no deny. A RoleBinding in one namespace can only add. It can never take back what a service access role already granted.

| A tenant holds | A namespace `RoleBinding` then gives them |
|---|---|
| nothing from IBM Cloud | exactly that namespace -- **what you wanted** |
| IAM `Writer`, no namespace named | that namespace, **and every secret in the cluster** |

Table: What a namespace RoleBinding gives a tenant, by what the tenant holds in IAM

In the second case the namespace binding achieves nothing. A `Writer` policy that names the namespace does not have this problem; see the next section.

The rule for every persona: **start from zero and add. Never try to trim something broad.** This page's design gives a tenant no service access role at all. IBM Cloud is used for two things only: who exists, and who can find the cluster. Everything else is an OpenShift RoleBinding you create.

### Reader as a middle option

`Reader` is the exception worth considering, because `view` excludes secrets. A cluster-wide `view` holder on the test cluster could enumerate:

| Resource | Visible |
|---|---|
| namespaces | 75 |
| pods | 296 |
| **ConfigMaps** | **356** |
| services | 148 |
| PVCs / routes | 17 / 17 |
| **secrets** | **0** |
| nodes | 0 |

Table: What a cluster-wide view holder could list

Secrets being excluded is the difference between `Reader` and `Writer`. ConfigMaps are not excluded, and they routinely carry connection strings, internal hostnames and endpoints even when they hold no passwords. `Reader` plus namespace RoleBindings is therefore a genuine pattern. On a cluster with separate tenants, one tenant could enumerate another's estate with it.

## Bringing your own identity provider

The most common question, and the answer has a trap in it.

### You cannot attach an enterprise directory to the cluster

On the test cluster:
<!-- ev: no-directory-attach -->

| Check | Result |
|---|---|
| `OAuth/cluster` CR exists | **yes**, `identityProviders` empty |
| pods in `openshift-authentication` | **none** |
| `authentication` cluster operator | **does not exist** |

Table: The OAuth configuration on the cluster

The `OAuth` CR is an empty shell. On stock OpenShift that object is where you attach LDAP, OIDC or htpasswd. It is present here because it is part of the standard OpenShift API, but nothing serves it. There is no OAuth server running and no authentication operator.

If you add `identityProviders` to it, the API accepts them and does nothing. There is no error, no event and no degraded operator. You are left wondering why nobody can log in with the new provider.

The supported route is to federate your directory into IBM Cloud IAM, not into the cluster. Your users then sign in as themselves, IBM Cloud vouches for them, and the cluster continues to trust IBM Cloud. You cannot replace IAM at the cluster and you cannot run alongside it.
<!-- ev: federation-route -->

Federation solves identity, not authorisation. Who the person is changes; what they can reach does not. Everything in "Read this first: four results that decide your design" about platform and service access roles applies unchanged to a federated user.

### App ID is no longer available for new setups

In the IBM Cloud console, **Manage > Access (IAM) > Identity providers** showed a banner saying *"Creating new App ID identity providers is no longer supported"*. The banner points new integrations to the SAML option, and the **Add** menu offered only **IBM Cloud SAML**. Existing App ID identity providers keep working, the banner says. Federating a directory into IAM now means registering a SAML identity provider.
<!-- ev: app-id-console -->

### A federated user maps to OpenShift the same way a service ID does

A SAML identity provider (Keycloak) was registered in IAM, and a test user was given only an access group holding `Reader` and `Viewer` on the cluster. The user signed in through the provider, got a one-time passcode, created an API key, and followed the same three steps as a service ID: `ibmcloud login`, `ibmcloud ks cluster config`, `oc login -u apikey`.
<!-- ev: federated-user-setup -->

| | Federated (SAML) user |
|---|---|
| IAM ID | the provider's realm ID as a prefix: `<realm>-<hex>` |
| `oc whoami` | **`IAM#<the email address the provider asserted>`** |
| ClusterRoleBinding | `ibm-view` |
| List VMs in every namespace / create VMs / read secrets / delete nodes | yes / no / no / no |

Table: A federated user inside the cluster
<!-- ev: federated-user -->

The OpenShift user name, the name that appears in the cluster's RoleBindings, was the email address the identity provider sent, not an IBM ID.

### Two identity providers asserting the same email become one OpenShift user

Two SAML identity providers, standing in for two tenants, were registered in IAM, each with a user whose email was the same. IAM kept them apart: two account users, `<realm A>-...` and `<realm B>-...`. Both held only `Viewer` on the cluster, so neither had any OpenShift role from IAM.
<!-- ev: same-email-setup -->

| Step | Result |
|---|---|
| Tenant A's user signs in; a `RoleBinding` gives `IAM#<email>` `edit` in `tenant-a-ns` | A can read `tenant-a-ns`, and cannot list VMs elsewhere |
| **Tenant B's user signs in, from the other provider** | **`oc whoami` = the same `IAM#<email>`. B reads `tenant-a-ns`** |
| The OpenShift `User` object | **one user, with both identities**: `IAM:<realm A>-...` and `IAM:<realm B>-...` |
| Tenant A's user is removed from IAM | the `RoleBinding` stays, the user keeps A's identity, and B still reads `tenant-a-ns` |

Table: Two providers asserting one email address
<!-- ev: same-email-one-user -->

A namespace grant made to a federated user therefore belonged to the email address, whichever registered provider asserted it, and it outlived the person's removal from IAM. In this test the second provider only had to assert the same address; nothing else linked the two users.

The CLI command `ibmcloud account user-remove` takes an email, and failed with `Could not find user <IAM ID>` when given an IAM ID. With two users sharing the email, the user-management API (`DELETE /v2/accounts/<account>/users/<IAM ID>`) removed the right one.

`oc get groups` listed one OpenShift group per access group that has members, named `IAM#AccessGroupId-<access group id>`, with its members as `IAM#<email>` users. A binding to that group would name the access group and not an email address.
<!-- ev: access-group-binding -->
<!-- ev: access-group-group-names -->

## Service IDs and trusted profiles

A trusted profile did not get cluster access the way a service ID did. A trusted profile was linked to one service account in the cluster (`--cr-type ROKS_SA`), and a service ID was the control. Both were given `Reader` and `Viewer` on the cluster and nothing else. A pod running as that service account signed in to IBM Cloud as the profile with `ibmcloud login --cr-token ... --profile ...`.
<!-- ev: trusted-profile-setup -->

| | Service ID | Trusted profile |
|---|---|---|
| `ibmcloud ks cluster config` | succeeds, writes a context with no credential | the same |
| OpenShift user created | `IAM#serviceid-...` | `IAM#profile-...` |
| Added to the `ibm-view` ClusterRoleBinding | **yes** | **no**, after two syncs 30 minutes apart |
| `oc login -u apikey -p <key>` | **succeeds** | not possible: a trusted profile has no API key |
| Its IAM token sent to the cluster's OAuth server instead | -- | refused: `401 Unauthorized` |
| List VMs in every namespace | yes | no |

Table: A service ID and a trusted profile, each with Reader and Viewer
<!-- ev: trusted-profile -->

In this test, a workload that authenticated as a trusted profile could not use the cluster's Kubernetes API through its IAM role.

A service ID and a Kubernetes `ServiceAccount` are different objects in different systems. A backup tool that runs in the cluster wants the second. Reach for a service ID only when the tool must call IBM Cloud APIs as well, for example to write backups into Cloud Object Storage.

## After an identity changes in IAM

Access changes took a minute or two to reach the cluster. The first `ks cluster config` after adding the user to the access group was refused with `A0007`, and the third, 76 seconds later, succeeded.

Deleting an identity from IAM removed its cluster permissions. After the test user, a service ID and a trusted profile were deleted, none of them was in any `ibm-*` binding a few minutes later, and `oc auth can-i --as` returned `no`.

Their `user.openshift.io` objects stayed, straight afterwards and again 25 hours later. IBM did not remove them in that time, so the cluster's user list no longer matched IAM.

A dynamic rule on the access group did not add the federated user. The rule was `realm_name` equal to the identity provider's realm ID, with the claim `email` equal to the user's address. The same user added directly worked. The cause is unknown. Test a dynamic rule with your own provider before relying on it.
<!-- ev: dynamic-rule -->

## Personas

Each persona is expressed as an **access group** carrying the policies, with identities added to the group. An access group behaved **identically** to a direct policy, including the OpenShift RBAC sync.

### Cluster administrator

| Grant | Where |
|---|---|
| platform **Operator**, scoped to the cluster | IBM Cloud |
| service access **Manager**, scoped to the cluster | IBM Cloud |

Table: Grants for a cluster administrator

This becomes `cluster-admin`, which is total: nodes, secrets, every namespace, and the IBM-managed objects.

### Tenant developer / application SME

| Grant | Where |
|---|---|
| platform **Viewer**, scoped to the cluster | IBM Cloud |
| **no service access role** | -- |
| `edit` via a `RoleBinding` in their namespaces | OpenShift |

Table: Grants for a tenant developer

The platform role gives a foothold with no standing permissions. `oc login` succeeded, and `can-i list virtualmachines` returned `no`. Every permission they have is one you granted in a namespace.

### SRE / on-call

The design for an on-call rota is read access everywhere, plus a documented break-glass path:

| Grant | Where |
|---|---|
| platform **Viewer** and service access **Reader** | IBM Cloud, standing |
| membership of the cluster-admin access group | IBM Cloud, **added and removed deliberately** |

Table: Grants for SRE and on-call

Because access groups behaved identically to direct policies, adding and removing a member is the whole mechanism. Nothing extra is needed.

An IAM change takes minutes to take effect, and answers inconsistently while it settles. A runbook that says "add yourself to the group and run the command" will fail the first time and work the second. Say so in the runbook.

## Network administrator persona

This persona needs all three systems at once.

| Grant | Where |
|---|---|
| platform **Viewer**, scoped to the cluster | IBM Cloud |
| **VPC Editor**, scoped to a resource group | IBM Cloud |
| a **custom ClusterRole**, bound cluster-wide | OpenShift |

Table: Grants for a network administrator

VPC Editor alone is not enough. UDN, CUDN, NNCP, `NetworkAttachmentDefinition` and `EgressFirewall` are Kubernetes objects **inside** the cluster, not VPC resources. A network admin with VPC Editor and no cluster role builds the subnet and the VNI and then stops.

No IBM Cloud role closes the gap. `Writer`, the most permissive role short of admin, was tried:
<!-- ev: writer-gap -->

| Object | Scope | `Writer` can create |
|---|---|---|
| `UserDefinedNetwork` | namespaced | **yes** |
| `NetworkPolicy` | namespaced | **yes** |
| `ClusterUserDefinedNetwork` | cluster | **no** |
| `NodeNetworkConfigurationPolicy` | cluster | **no** |
| `NetworkAttachmentDefinition` | namespaced | **no** |
| `EgressFirewall` | namespaced | **no** |
| `AdminNetworkPolicy` | cluster | **no** |

Table: Network objects a Writer could and could not create

Two namespaced kinds are still out of reach: `edit` does not carry them, so this is not simply a cluster-scoped split. Nothing suitable ships: every ClusterRole on the cluster that can create these objects is either `cluster-admin` or an operator's own internal role.

The custom ClusterRole was therefore written by hand, applied and tested:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: rovs-network-admin
rules:
- apiGroups: ["k8s.ovn.org"]
  resources: ["clusteruserdefinednetworks", "userdefinednetworks", "egressfirewalls", "egressips"]
  verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
- apiGroups: ["nmstate.io"]
  resources: ["nodenetworkconfigurationpolicies", "nodenetworkstates"]
  verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
- apiGroups: ["k8s.cni.cncf.io"]
  resources: ["network-attachment-definitions"]
  verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
- apiGroups: ["policy.networking.k8s.io"]
  resources: ["adminnetworkpolicies", "baselineadminnetworkpolicies"]
  verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
- apiGroups: ["networking.k8s.io"]
  resources: ["networkpolicies"]
  verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
```

Bound to an identity holding no service access role, every row in the `Writer` table flipped to **yes**, while `read secrets`, `create VMs` and `delete nodes` all stayed **no**.
<!-- ev: network-admin-role -->
<!-- ev: network-admin-can-i -->

The checks were repeated with real calls, because a permission check is a different operation from the thing it predicts:

```
networkattachmentdefinition.k8s.cni.cncf.io/iam-probe-nad created

error: failed to create secret secrets is forbidden: User "IAM#serviceid-..."
cannot create resource "secrets" in API group "" in the namespace "iam-rbac-probe"
```

`Writer` read every secret and could not create a CUDN. This role created every network object and could not read a secret. The custom role is the only way found to express the persona at all.

Ask "does this object affect anything outside the holder's own blast radius?" to decide who may hold this role, not who the holder works for. A cluster-scoped `ClusterUserDefinedNetwork` or an `AdminNetworkPolicy` affects **every namespace on that cluster**. The role belongs to whoever is accountable for the whole cluster, and who that is depends on who the cluster belongs to:

| Topology | Who may hold it |
|---|---|
| One cluster per tenant | The tenant's own network admin -- "everyone on the cluster" is only them |
| Tenants sharing a cluster | Only the provider |

Table: Who may hold the network administrator role, by topology

## Backup administrator persona

This persona involves two identities, not one.

The tool authenticates as itself. On the test cluster, Kasten K10 ran as `cluster-admin`: a binding called `kasten-cluster-admin` attaches it to the `controllermanager-svc` and `dashboardbff-svc` ServiceAccounts. A backup product must read every resource and every secret in order to protect them. Installing a backup tool put a `cluster-admin` on the cluster.

The person does not need any of that. Kasten ships purpose-built human roles:

| ClusterRole | Grants |
|---|---|
| `k10-admin` | everything on Kasten's own API groups, plus `namespaces` create/get/list |
| `k10-basic` | backup, restore and policy actions only; `namespaces` get |
| `k10-virtualmachines-admin` | `virtualmachines` and `virtualmachineinstances` get/list/patch, `persistentvolumeclaims` get |
| `k10-config-view` | read-only configuration |

Table: ClusterRoles that Kasten ships for people

The persona is:

| Grant | Where |
|---|---|
| platform **Viewer**, scoped to the cluster | IBM Cloud |
| **no service access role** | -- |
| `k10-admin` + `k10-virtualmachines-admin`, bound cluster-wide | OpenShift |

Table: Grants for a backup administrator

The two Kasten roles were bound to an identity holding no service access role, and each row of the next table was checked with `can-i`.
<!-- ev: backup-admin-role -->
<!-- ev: backup-admin-can-i -->

| Check | Result |
|---|---|
| run a backup (`backupactions`) | **yes** |
| restore (`restoreactions`) | **yes** |
| manage Kasten policies | **yes** |
| list VMs to protect | **yes** |
| read PVCs | **yes** |
| **read secrets** | **no** |
| **create or delete VMs** | **no** |
| **delete nodes** | **no** |
| **`cluster-admin`** | **no** |

Table: What the Kasten roles allowed an identity with no service access role

This persona could protect and restore every VM, and could not read a single secret or delete a single VM.

Kasten ships the human roles. OVN does not, which is why the network administrator persona needed a custom ClusterRole written by hand.

A service ID and a Kubernetes `ServiceAccount` are different objects, as described in [Service IDs and trusted profiles](#service-ids-and-trusted-profiles).

## Two traps in an automated setup

### `service-policy-update` silently widens a policy

A policy created with `--service-name` and `--service-instance` is correctly scoped. Running this command on it:

```bash
ibmcloud iam service-policy-update <id> <policy> --roles Manager,Viewer --force
```

replaced the resource attributes with `serviceType = service`, so the policy covered the whole account. An identity went from seeing one cluster to holding `Manager` on every service in the account, and nothing warned.
<!-- ev: policy-update-widens -->

The command's own success output is not evidence. Read the policy back after changing it, and check the scope is still there:

```bash
ibmcloud iam service-policy <service-id> <policy-id> --output json
```

Prefer delete-and-recreate over update. `service-policy-create` scoped the policy correctly every time; this was re-tested specifically.

### When IAM disagrees with itself

IAM changes take minutes to propagate, and the answer is not simply stale: two calls seconds apart can return different answers. Two cases were seen:

- After deleting an over-broad policy, VPC kept returning **all six VPCs** for several minutes before settling at `403`.
- With a policy scoped to one resource group, one call returned **0 servers** and another, seconds later on the same token, returned **10** from resource groups the identity had no rights to. The settled answer is 0.
<!-- ev: iam-inconsistent -->

A single reading is not evidence. Wait at least two minutes after any policy change, take the same reading twice, and only believe it if both agree.

## Where this leaves multi-tenancy

Two facts point the same way, and neither is a matter of configuration:

- **A service access role that names no namespace covers the whole cluster.** A `Writer` like that reads every secret in the cluster. Name the namespace in the policy to limit it.
- **On a cluster as delivered there is no in-cluster enforcement point for a secondary network interface.** See [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs). `NetworkPolicy` does not police it, and `MultiNetworkPolicy` is off by default on ROVS. It worked once turned on, but IBM does not officially support turning it on.

On a **shared** cluster you can therefore isolate the Kubernetes API with RoleBindings, and you cannot isolate the network. On a **dedicated** cluster both problems disappear, because everyone on the cluster is the same tenant.

That trade-off, and what it costs, is the subject of [63 -- Decide whether tenants can share a ROVS cluster](63-multi-tenant-access.md).

## Checklist

- [ ] Nobody holds a service access role they do not need. It is cluster-wide unless the policy names a namespace.
- [ ] Tenants hold **no** service access role; their permissions come from `RoleBinding`s.
- [ ] Policies are attached to **access groups**. A policy attached to an access group behaved the same as one attached to an individual.
- [ ] Every policy has been **read back** after creation to confirm its scope.
- [ ] Access reviews ask *who holds a service access role*, not *who can see the cluster*.
- [ ] Nobody has tried to add `identityProviders` to the `OAuth` CR.
- [ ] Runbooks that change IAM allow for propagation delay.
