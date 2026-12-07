# Control VM access and tenant isolation on ROVS with RBAC
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-14 -->
<!-- style: v1 -->

Control who can manage VMs on ROVS and keep teams apart with OpenShift roles, projects, SCCs, NetworkPolicies and quotas, and see the checks that were run.
<!-- ev: run-scope -->
<!-- ev: how-checked -->

If you have managed permissions in vCenter, the concepts map directly: the mechanisms are different but the goals are the same. Each VMware comparison on this page is an approximate mapping for orientation, not an IBM statement.

![Diagram: In a ROVS cluster, a Role gives a user rights over the VMs in my-project. NetworkPolicies, a ResourceQuota and a LimitRange isolate the VMs in team-alpha.](images/51/rbac-and-isolation.drawio.svg)

[Download the diagram](images/51/rbac-and-isolation.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The Role `vm-operator` in `my-project`.
2. The NetworkPolicies `deny-all-ingress`, `allow-same-namespace` and `allow-from-monitoring` in `team-alpha`.
3. The ResourceQuota `team-alpha-quota` and the LimitRange `vm-limits`.

## Terms used in this tutorial

- **RBAC** (role-based access control): OpenShift's built-in way to control access to VMs and isolate teams.
- **Project**: the primary unit of isolation in OpenShift. Every VM, disk, network attachment and service lives inside a project.
- **ServiceAccount**: an identity for scripts and CI/CD pipelines. It is scoped to a project and has its own credentials.
- **SCC** (SecurityContextConstraints): an OpenShift-specific feature that controls what a pod, including a `virt-launcher` pod, is allowed to do at the OS level.
- **NetworkPolicy**: a rule that controls which traffic can reach the pods and VMs in a project on the primary network.
- **ResourceQuota**: a limit on how much CPU, memory and storage a project can consume.
- **LimitRange**: a cap and a default for resource requests.
- **IBM Cloud IAM**: the system that governs cluster-level and VPC-level operations. It sits over OpenShift roles.

## Where these come from

The statements on this page are results from commands run on a ROVS cluster, with the output shown, or documented behaviour. The documented source used here is Red Hat's [About OpenShift Virtualization](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/about) for the roles that OpenShift Virtualization ships. The IBM Cloud IAM table is IBM's documented model; this chapter links no page for it.

## Cluster access needs IBM Cloud IAM and OpenShift roles

OpenShift RBAC is not the only gate on ROVS. Everything in this tutorial governs what a user can do inside the cluster. Cluster-level and VPC-level operations sit over it and are governed by IBM Cloud IAM, not by OpenShift roles:

| Action | Needs |
|---|---|
| View or modify the cluster, attach a VNI to a worker | **Operator** platform role on Kubernetes Service |
| Create VNIs, subnets, security groups, floating IPs | **Editor** or **Administrator** on VPC Infrastructure Services |

Table: IBM Cloud IAM roles for cluster and VPC operations

A user with `cluster-admin` in OpenShift and no IAM roles cannot attach a VNI. A user with full IAM and no OpenShift role cannot create a VM. Multi-tenancy on ROVS means designing both.

This table is IBM's documented IAM model. `oc auth can-i` reaches OpenShift's own authorisation stack and has nothing to say about IBM Cloud IAM platform roles.
<!-- ev: iam-table -->

[59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md) is the other half. It uses a real second identity to show which IBM Cloud roles exist, what each one becomes inside the cluster, and why none of them can express tenancy.

## Projects isolate tenants

In OpenShift, a project is the primary unit of isolation. Every VM, disk, network attachment and service lives inside a project. Users can only see and manage resources in projects they have been granted access to.

```bash
# Create a new project
oc new-project team-alpha

# Switch to an existing project
oc project team-alpha

# List all projects you have access to
oc get projects
```

Each project provides:

- **Resource isolation** -- VMs in one project cannot see or interact with VMs in another.
- **Network isolation** -- With NetworkPolicies, you can block all traffic between projects by default.
- **Resource quotas** -- You can limit how much CPU, memory, and storage each project can consume.
- **RBAC scoping** -- Roles can be granted at the project level, so a team admin has full control within their project but no access to other projects.

Roughly equivalent to a vCenter folder (for organisation and permissions) combined with a resource pool (for resource limits) (an approximate mapping for orientation, not an IBM statement). In vSphere you create a folder per team and assign permissions at the folder level. In OpenShift, you create a project per team and assign roles at the project level.

## Built-in RBAC roles

OpenShift provides four built-in roles that cover most use cases. These roles can be granted at the cluster level (all projects) or at the project level (a single project).

| Role | Scope | Permissions | VMware equivalent |
|---|---|---|---|
| `cluster-admin` | Cluster-wide | Full access to everything -- all resources in all projects | vCenter Administrator |
| `admin` | Project | Full access within a project -- manage resources and roles. **Not quotas**: see "A project admin cannot create a ResourceQuota or a LimitRange" | Folder admin, but without the right to raise its own limits |
| `edit` | Project | Create, modify, and delete resources (including VMs) but cannot manage project settings or roles | VM Power User (create/modify VMs, no permission changes) |
| `view` | Project | Read-only access to all resources in the project | Read-only role |

Table: The four built-in roles. The VMware column is an approximate mapping for orientation, not an IBM statement.

### What `edit` carries for VMs

OpenShift Virtualization extends the default roles by cluster role aggregation, so `edit` in a namespace carries VM permissions that your tenancy design may not have intended:

- **`edit` grants serial console and VNC access to every VM in the namespace.** The aggregated role carries `get` on `virtualmachineinstances/console` and `virtualmachineinstances/vnc`. That is guest-OS access, regardless of the credentials inside the guest. If your tenancy model assumes a namespace admin cannot log into a VM, it is wrong.
- **`edit` cannot live migrate a VM.** Creating a `VirtualMachineInstanceMigration` is not in the aggregated roles. A tenant who needs to migrate their own VMs needs a separate binding to `kubevirt.io:migrate`, which is not aggregated.

The roles OpenShift Virtualization ships are `kubevirt.io:view`, `kubevirt.io:edit`, `kubevirt.io:admin`, `kubevirt.io:migrate` and `kubevirt.io:default`. Red Hat: *"Roles unique to OpenShift Virtualization are not aggregated."* ([About OpenShift Virtualization](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/about))

### A project `admin` cannot create a ResourceQuota or a LimitRange

The built-in roles table is easy to misread on this point. With a user holding only the project `admin` role, the checks returned:
<!-- ev: project-admin-quota -->

```
$ oc auth can-i get    resourcequotas --as=alice -n team-alpha    yes
$ oc auth can-i create resourcequotas --as=alice -n team-alpha    no
$ oc auth can-i update resourcequotas --as=alice -n team-alpha    no
$ oc auth can-i delete resourcequotas --as=alice -n team-alpha    no
$ oc auth can-i create limitranges    --as=alice -n team-alpha    no
```

The `admin` ClusterRole grants `get`, `list`, `watch` on `resourcequotas` and `limitranges` and nothing more:

```bash
oc get clusterrole admin -o json | jq '.rules[] | select(.resources[]? | test("resourcequotas"))'
```

That is deliberate. A tenant who could raise their own quota would not be quotaed. Quotas and limit ranges are a cluster-admin job, applied to a project, not by it. The [Resource quotas](#resource-quotas) section is therefore something you do, not something you delegate. A project `admin` also could not create an `EgressFirewall` (the check returned `no`), for the same reason.

### Grant roles in a project

These commands grant a role to a user in a project, then list who has access.

```bash
# Grant a user the admin role in a project
oc adm policy add-role-to-user admin alice -n team-alpha

# Grant a user the edit role (can manage VMs but not project settings)
oc adm policy add-role-to-user edit bob -n team-alpha

# Grant a user the view role (read-only)
oc adm policy add-role-to-user view charlie -n team-alpha

# Check who has access to a project
oc get rolebindings -n team-alpha
```

The role bindings in the project were listed as:

```
NAME                        ROLE                                    AGE
admin                       ClusterRole/admin                       3s
edit                        ClusterRole/edit                        2s
view                        ClusterRole/view                        1s
system:deployers            ClusterRole/system:deployer             102s
system:image-builders       ClusterRole/system:image-builder        102s
system:image-pullers        ClusterRole/system:image-puller         102s
```

The three `system:` bindings are created with every project and are not yours. An installed operator may add its own; on the cluster used for this series, OpenShift Pipelines adds two more to every namespace. The bindings you created are the ones named after the role.

### The warning "User 'alice' not found" is not a failure

The first grant command in the previous section printed:

```
$ oc adm policy add-role-to-user admin alice -n team-alpha
Warning: User 'alice' not found
clusterrole.rbac.authorization.k8s.io/admin added: "alice"
```

RBAC subjects are strings. The binding is created whether or not an identity with that name has ever logged in, and it takes effect the moment one does. On ROVS your identities come from IBM Cloud IAM and appear as `IAM#name@example.com`, so a bare username produces this warning and a binding nobody can use. Read the exact subject name off an existing binding, or off `oc whoami`, before you type it.

The warning is the only signal you get when a subject name is wrong. [Without `--role-namespace`](#grant-a-namespaced-role-to-a-serviceaccount) a nearly identical warning means the grant does nothing at all.

### Grant cluster-wide roles

```bash
# Grant cluster-admin (use sparingly)
oc adm policy add-cluster-role-to-user cluster-admin platform-admin

# Check cluster-level role bindings
oc get clusterrolebindings | grep platform-admin
```

## Custom roles for VM operations

The built-in roles grant broad permissions. If you need finer control, for example allowing a user to manage VMs but not ConfigMaps or Secrets, you can create a custom Role.

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: vm-operator
  namespace: my-project
rules:
- apiGroups: ["kubevirt.io"]
  resources: ["virtualmachines", "virtualmachineinstances"]
  verbs: ["get", "list", "watch", "create", "update", "delete"]
- apiGroups: ["subresources.kubevirt.io"]
  resources: ["virtualmachines/start", "virtualmachines/stop", "virtualmachines/restart"]
  verbs: ["update"]
- apiGroups: ["cdi.kubevirt.io"]
  resources: ["datavolumes"]
  verbs: ["get", "list", "watch", "create", "delete"]
- apiGroups: [""]
  resources: ["persistentvolumeclaims"]
  verbs: ["get", "list", "watch", "create", "delete"]
```

A user holding only this role was checked with one `oc auth can-i --as` check per row. The next table is a summary of those checks, condensed rather than reproduced verbatim:
<!-- ev: vm-operator-checks -->

| Check | Result |
|---|---|
| `get`/`create`/`delete virtualmachines` | **yes** |
| `get virtualmachineinstances` | **yes** |
| `get datavolumes.cdi.kubevirt.io` | **yes** |
| `get persistentvolumeclaims` | **yes** |
| `update virtualmachines/start` in `subresources.kubevirt.io` | **yes** |
| `get`/`create secrets` | no |
| `get configmaps`, `get services`, `get pods` | no |
| `get virtualmachineinstances/console` in `subresources.kubevirt.io` | **no** |
| `create virtualmachineinstancemigrations` | no |
| anything at all in another namespace | no |

Table: Results of the checks on the `vm-operator` role

The role does what it claims, except for the console and migration rows.

### This role cannot open a console

`virtctl console` and `virtctl vnc` go to `virtualmachineinstances/console` and `.../vnc` in the `subresources.kubevirt.io` group. The `vm-operator` role does not grant them, so a `vm-operator` can create and start a VM and then not look at it. This is usually a bug. Add:

```yaml
- apiGroups: ["subresources.kubevirt.io"]
  resources:
  - virtualmachineinstances/console
  - virtualmachineinstances/vnc
  - virtualmachineinstances/portforward
  - virtualmachineinstances/guestosinfo
  verbs: ["get"]
```

The built-in `edit` and `admin` roles already carry these, via the aggregated `kubevirt.io:edit` and `kubevirt.io:admin` ClusterRoles. A user with `edit` got console; a user with `view` did not.

## Check KubeVirt subresource permissions

### The subresource form of `oc auth can-i` returned the wrong answer

Do not verify this role with `oc auth can-i update virtualmachines --subresource=start`. It returned `no` for a user who can start VMs, including one holding the built-in `edit` role:
<!-- ev: can-i-subresource -->

```
$ oc auth can-i update virtualmachines --subresource=start --as=bob -n my-project
no                       # ...but bob holds `edit`, and bob can start VMs
```

The reason is that `oc` resolves the bare resource name `virtualmachines` through API discovery to the `kubevirt.io` group, while the subresource endpoint KubeVirt actually serves lives in `subresources.kubevirt.io`. The two are different API groups, so the check is asking about a permission nobody has.

Use a `SubjectAccessReview` with the group written out. This is the reliable form:

```bash
cat <<EOF | oc create -f - -o jsonpath='{.status.allowed}{"\n"}'
apiVersion: authorization.k8s.io/v1
kind: SubjectAccessReview
spec:
  user: bob
  resourceAttributes:
    namespace: my-project
    group: subresources.kubevirt.io
    resource: virtualmachines
    subresource: start
    verb: update
EOF
```

That review returned these results in a namespace where `dave` holds only `vm-operator`. The table is a summary, with one `SubjectAccessReview` per cell, condensed rather than reproduced verbatim:

| User / role | `virtualmachines/start` (update) | `virtualmachineinstances/console` (get) |
|---|---|---|
| no bindings at all | `false` | `false` |
| `dave` -- `vm-operator` | **`true`** | `false` |
| `bob` -- `edit` | **`true`** | **`true`** |
| `carol` -- `view` | `false` | `false` |

Table: SubjectAccessReview results for four users

The first row is the control. Without it, "false" tells you nothing about whether the check itself works.

### The `resource/name` form of `can-i` returned a false yes

It is tempting to write `oc auth can-i get virtualmachineinstances/console --as=<user>` and read the slash as "the console subresource." It is not. For a `view`-only subject that a `SubjectAccessReview` (the previous table) confirms cannot reach the console, the command returned:
<!-- ev: can-i-resource-name -->

```
$ oc auth can-i get virtualmachineinstances/console --as=test-carol-p4 -n scratch-p4-rbac
yes                      # wrong -- the SubjectAccessReview says false
```

Replacing `console` with an arbitrary made-up string produced the identical `yes`:

```
$ oc auth can-i get virtualmachineinstances/totally-fake-subresource-xyz --as=test-carol-p4 -n scratch-p4-rbac
yes
```

`oc --v=8` showed why: the text after the slash is sent as the SubjectAccessReview's `name` field, an object-name restriction, not its `subresource` field. Since `view` already holds an unrestricted `get` on `virtualmachineinstances`, a name restriction of any value, real or invented, is trivially satisfied. This form answers "can this user `get` a `virtualmachineinstances` object named `console`," which is a different question with no relationship to console access.

There are two documented ways to ask `can-i` about a KubeVirt subresource and get the wrong answer: `--subresource=` gave a false `no`, and `resource/name` gave a false `yes`. Neither is safe to use for this. The `SubjectAccessReview` with `group: subresources.kubevirt.io` and an explicit `subresource:` field, as in [The subresource form of `oc auth can-i` returned the wrong answer](#the-subresource-form-of-oc-auth-can-i-returned-the-wrong-answer), is the only form that agreed with the real authorisation decision in both directions.

### Apply the role and bind it to a user

```bash
# Create the role
oc apply -f vm-operator-role.yaml

# Bind the role to a user
oc adm policy add-role-to-user vm-operator dave -n my-project --role-namespace=my-project

# Verify
oc get rolebinding -n my-project | grep vm-operator
```

You can also create a ClusterRole if you want the same permissions to be reusable across multiple projects:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: vm-operator
rules:
- apiGroups: ["kubevirt.io"]
  resources: ["virtualmachines", "virtualmachineinstances"]
  verbs: ["get", "list", "watch", "create", "update", "delete"]
- apiGroups: ["subresources.kubevirt.io"]
  resources: ["virtualmachines/start", "virtualmachines/stop", "virtualmachines/restart"]
  verbs: ["update"]
```

Then bind it per project:

```bash
oc adm policy add-role-to-user vm-operator eve -n team-alpha
oc adm policy add-role-to-user vm-operator eve -n team-beta
```

Roughly equivalent to custom vCenter roles with specific privileges, for example a role that can power on and off VMs and edit settings but cannot delete VMs or manage permissions (an approximate mapping for orientation, not an IBM statement).

## ServiceAccounts for automation

Scripts and CI/CD pipelines that manage VMs run as a ServiceAccount, not a personal user account. A ServiceAccount is scoped to a project and has its own credentials.

```bash
# Create a ServiceAccount
oc create serviceaccount vm-automation -n my-project

# Bind the vm-operator role to the ServiceAccount
#   --role-namespace is REQUIRED for a namespaced Role. See the warning below.
oc adm policy add-role-to-user vm-operator \
  system:serviceaccount:my-project:vm-automation \
  -n my-project --role-namespace=my-project

# Get a token for the ServiceAccount
oc create token vm-automation -n my-project
```

### Grant a namespaced Role to a ServiceAccount

`oc adm policy add-role-to-user` looks for a ClusterRole by default. If your `vm-operator` is a namespaced `Role`, omitting `--role-namespace` creates a RoleBinding that points at a ClusterRole which does not exist. The API accepts it. Nothing works. This was seen on a cluster where the `Role` existed and no ClusterRole of that name did, and the command printed:
<!-- ev: role-namespace -->

```
$ oc adm policy add-role-to-user vm-operator \
    system:serviceaccount:my-project:vm-automation -n my-project
Warning: role 'vm-operator' not found
clusterrole.rbac.authorization.k8s.io/vm-operator added: "vm-automation"
```

Read those two lines together: it warns that the role was not found, then reports success against a ClusterRole. The resulting binding was:

```
vm-operator-0 -> {kind: ClusterRole, name: vm-operator}  [ServiceAccount vm-automation]
```

and the effect was:

```
$ oc auth can-i get virtualmachines \
    --as=system:serviceaccount:my-project:vm-automation -n my-project
no - RBAC: clusterrole.rbac.authorization.k8s.io "vm-operator" not found
```

The same command with `--role-namespace=my-project` produced `Role/vm-operator` and `yes`. Always check the grant, never the command's exit status. `oc auth can-i --as=` is the check for ordinary resources; the `SubjectAccessReview` in [Check KubeVirt subresource permissions](#check-kubevirt-subresource-permissions) is the check for KubeVirt subresources.

Use the token in automation scripts:

```bash
# Log in as the ServiceAccount. On ROVS the API server is an IBM-managed
# endpoint, NOT api.<cluster>.<domain>:6443 -- read it with `oc whoami --show-server`.
# For example: https://c100-e.eu-de.containers.cloud.ibm.com:<port>
oc login --token=<token> --server=$(oc whoami --show-server)

# Now commands run with the ServiceAccount's permissions
oc get vm -n my-project
```

Roughly equivalent to the vCenter service accounts used by backup tools, orchestration platforms or monitoring systems (an approximate mapping for orientation, not an IBM statement).

## SecurityContextConstraints

SecurityContextConstraints are an OpenShift-specific feature that controls what a pod (or virt-launcher pod) is allowed to do at the OS level. They are more granular than VMware's VM security profiles.

The most common SCCs are:

| SCC | Purpose | Who uses it |
|---|---|---|
| `restricted-v2` | **The default.** Red Hat: "All authenticated users are granted access to the `restricted-v2` SCC." Drops all capabilities except `NET_BIND_SERVICE`, forces a non-root UID from the namespace's range, requires `allowPrivilegeEscalation: false` and a seccomp profile. | Standard application pods |
| `restricted` | The legacy v1 SCC, still present. Superseded by `restricted-v2`. | Older workloads pinned to it |
| `privileged` | Full access to the host. Host networking, host PID, all capabilities. | Infrastructure components (router, CNI plugins, storage drivers) |
| `anyuid` | Like `restricted` but allows running as any UID, including root. | Legacy applications that require root |
| `kubevirt-controller` | Grants `SYS_NICE` and `NET_BIND_SERVICE` and a wide volume list. **This is the SCC `virt-launcher` pods run under.** | Every running VM |
| `restricted-v3` | Stricter still -- adds `UserNamespaceLevel: RequirePodLevel`. Red Hat calls it *"the most restrictive SCC provided by a new installation"*. | Where you want the tightest shipped profile |

Table: The most common SCCs

### What `restricted` does and does not enforce

`restricted` does not enforce a read-only root filesystem. The check returned `false` for both `restricted` and `restricted-v2`:
<!-- ev: restricted-scc -->

```
$ oc get scc restricted    -o jsonpath='{.readOnlyRootFilesystem}'
false
$ oc get scc restricted-v2 -o jsonpath='{.readOnlyRootFilesystem}'
false
```

`readOnlyRootFilesystem` is a field an SCC can set, and neither of these does. Only a handful of SCCs on this cluster did (`bridge-marker`, `linux-bridge`, `noobaa`). If you want a read-only root filesystem, set it in the pod spec or use an SCC that requires it.

`restricted-v2` is the default. `restricted` still exists so that workloads which explicitly reference it keep working.

### The SCC a VM runs under

A VM gets `kubevirt-controller`, not one of the general-purpose SCCs. The annotation on a running VM's launcher pod returned:
<!-- ev: vm-scc -->

```bash
oc get pod virt-launcher-my-vm-xxxxx -n my-project \
  -o jsonpath='{.metadata.annotations.openshift\.io/scc}'
```
```
kubevirt-controller
```

You do not configure this; the OpenShift Virtualization operator owns it. [56 -- Check what a ROVS virtual machine runs as on the host](56-vm-security.md) maps the SCC of every pod the add-on runs, read off the cluster rather than from documentation.

```bash
# List all SCCs
oc get scc

# See which SCC a pod is running under
oc get pod <virt-launcher-pod> -n my-project -o jsonpath='{.metadata.annotations.openshift\.io/scc}'

# Describe an SCC to see its constraints
oc describe scc restricted
```

Roughly equivalent to VM security profiles and vSphere Trust Authority policies (an approximate mapping for orientation, not an IBM statement). SCCs control what a workload is allowed to do at the infrastructure level. The key difference is that SCCs operate at the container/pod level, not the VM level.

## Network isolation with NetworkPolicies

By default, all pods (and VMs) in an OpenShift cluster can communicate with each other across projects. To isolate tenants, you apply NetworkPolicies.

### NetworkPolicies isolate the primary network only

A `NetworkPolicy` polices the pod's primary network: the default pod network, or a `role: Primary` UDN where that replaces it. It has no effect on a VM's secondary CUDN interface, and `MultiNetworkPolicy`, which would, is off by default on ROVS. It worked once turned on, but IBM does not officially support turning it on ([26](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)).

With a `deny-all-ingress` proven in force in a namespace (an ordinary pod there went from answering `HTTP 403` to `curl` exit 28), a VM in the same namespace was still serving `HTTP 200` on its Layer 2 secondary address to a VM in a different namespace. [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#what-actually-polices-a-secondary-cudn-nothing) has the full run.
<!-- ev: networkpolicy-primary-only -->

For multi-tenancy this is the load-bearing point: if your tenants' VMs share a secondary CUDN, RBAC and NetworkPolicies do not separate them. Either give each tenant its own CUDN, where the `namespaceSelector` is then the boundary and it is worth checking on every change, or make the tenant network a primary UDN, which is what [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md) builds.

A `NetworkPolicy` is enforced on a pod's primary network. If the tenant's VMs also carry a secondary CUDN interface, a localnet or Layer 2 attachment, which is how most VM topologies in this series are built, that interface is not policed by the policies on this page. Namespace isolation via RBAC still holds; network isolation does not follow automatically from it. See [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md).

### Deny all ingress

To lock down a project so that no external traffic is allowed in by default:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-all-ingress
  namespace: team-alpha
spec:
  podSelector: {}
  policyTypes:
  - Ingress
```

This blocks all inbound traffic to pods in `team-alpha` unless explicitly allowed by another NetworkPolicy.

### Allow traffic within the same project

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-same-namespace
  namespace: team-alpha
spec:
  podSelector: {}
  ingress:
  - from:
    - podSelector: {}
  policyTypes:
  - Ingress
```

This allows all pods within `team-alpha` to talk to each other while still blocking traffic from other projects.

### Allow traffic from a specific project

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-from-monitoring
  namespace: team-alpha
spec:
  podSelector: {}
  ingress:
  - from:
    - namespaceSelector:
        matchLabels:
          name: monitoring
  policyTypes:
  - Ingress
```

```bash
# List NetworkPolicies in a project
oc get networkpolicy -n team-alpha

# Describe a policy
oc describe networkpolicy deny-all-ingress -n team-alpha
```

Roughly equivalent to NSX-T distributed firewall rules or vCenter network isolation on port groups (an approximate mapping for orientation, not an IBM statement). NetworkPolicies are declarative YAML that travels with the project rather than configuration in a separate console.

## Resource quotas

Resource quotas prevent a single project from consuming all the cluster's resources. This is essential in multi-tenant environments.

```yaml
apiVersion: v1
kind: ResourceQuota
metadata:
  name: team-alpha-quota
  namespace: team-alpha
spec:
  hard:
    requests.cpu: "32"
    requests.memory: 64Gi
    limits.cpu: "64"
    limits.memory: 128Gi
    persistentvolumeclaims: "20"
    requests.storage: 500Gi
```

This limits team-alpha to a maximum of 32 CPU cores (requests), 64 Gi memory (requests), 20 PVCs, and 500 Gi of storage.

```bash
# Apply the quota -- as cluster-admin. A project `admin` cannot: see above.
oc apply -f team-alpha-quota.yaml

# Check current usage against the quota
oc describe resourcequota team-alpha-quota -n team-alpha
```

```
Name:                   team-alpha-quota
Namespace:              team-alpha
Resource                Used  Hard
--------                ----  ----
limits.cpu              0     64
limits.memory           0     128Gi
persistentvolumeclaims  0     20
requests.cpu            0     32
requests.memory         0     64Gi
requests.storage        0     500Gi
```

Both manifests were applied unchanged on the live cluster and admitted as written. The tenant can read this output, because `get resourcequotas` is granted to `admin`, `edit` and `view`; they cannot change it.
<!-- ev: quota-applied -->

You can also use LimitRanges to cap and to default resource requests. The two jobs need different `type` values:

```yaml
apiVersion: v1
kind: LimitRange
metadata:
  name: vm-limits
  namespace: team-alpha
spec:
  limits:
  # A Pod limit supports max, min and maxLimitRequestRatio only.
  - type: Pod
    max:
      cpu: "16"
      memory: 32Gi
  # Defaults must go on a Container limit -- `default`/`defaultRequest` are
  # rejected on a Pod limit.
  - type: Container
    default:
      cpu: "2"
      memory: 4Gi
    defaultRequest:
      cpu: 500m
      memory: 1Gi
```

Roughly equivalent to resource pool reservations and limits in vSphere (an approximate mapping for orientation, not an IBM statement). A resource pool with a CPU limit of 32 GHz and a memory limit of 64 GB serves the same purpose as a ResourceQuota.

## Clean up

<!-- ev: cleanup-step -->

This chapter grants access to people and a ServiceAccount, and a granted role stays in force until you remove it. Remove the grants first, then the objects they point to.

Remove the cluster-wide `cluster-admin` grant. This is the grant that matters most, because it gives `platform-admin` full control of the cluster:

```bash
oc adm policy remove-cluster-role-from-user cluster-admin platform-admin
```

Remove the `vm-operator` bindings in `my-project`. The `--role-namespace` option names the namespaced Role that each binding points at:

```bash
oc adm policy remove-role-from-user vm-operator dave -n my-project --role-namespace=my-project
oc adm policy remove-role-from-user vm-operator \
  system:serviceaccount:my-project:vm-automation \
  -n my-project --role-namespace=my-project
```

Delete the ServiceAccount and the namespaced Role in `my-project`:

```bash
oc delete serviceaccount vm-automation -n my-project
oc delete role vm-operator -n my-project
```

Remove the bindings for the cluster role `vm-operator` in `team-alpha` and `team-beta`, then delete the ClusterRole. A ClusterRole is cluster-scoped, so deleting a project does not remove it:

```bash
oc adm policy remove-role-from-user vm-operator eve -n team-alpha
oc adm policy remove-role-from-user vm-operator eve -n team-beta
oc delete clusterrole vm-operator
```

Delete the `team-alpha` project. This removes everything the chapter created inside it: the `admin`, `edit` and `view` bindings for `alice`, `bob` and `charlie`, the NetworkPolicies, the ResourceQuota and the LimitRange:

```bash
oc delete project team-alpha
```

## Summary: VMware to OpenShift mapping

| VMware concept | OpenShift equivalent |
|---|---|
| vCenter folder + resource pool | Project (Namespace) |
| vCenter roles and permissions | RBAC Roles and RoleBindings |
| Custom vCenter role | Custom Role or ClusterRole |
| Service account for backup/automation tools | ServiceAccount |
| VM security profiles | SecurityContextConstraints (SCCs) |
| NSX-T distributed firewall / port group isolation | NetworkPolicies -- **primary network only**, see "NetworkPolicies isolate the primary network only" |
| Resource pool limits | ResourceQuota |
| Resource pool reservations | LimitRange defaults |

Table: An approximate mapping for orientation, not an IBM statement

## Key takeaways

| Concept | Summary |
|---|---|
| **Projects** | The primary unit of isolation. Every VM and its resources live in a project. |
| **Built-in roles** | `cluster-admin`, `admin`, `edit`, `view` cover most access patterns. |
| **Custom roles** | Define fine-grained permissions for VM-specific operations using the `kubevirt.io` API group. |
| **ServiceAccounts** | Use for automation and CI/CD pipelines instead of personal credentials. |
| **SCCs** | Control OS-level capabilities for pods. VMs run under `kubevirt-controller`, managed by the operator. `restricted-v2` is the default for everything else, and it does not enforce a read-only root filesystem. |
| **NetworkPolicies** | Isolate project traffic on the primary network only. No effect was seen on a secondary CUDN interface. |
| **ResourceQuotas** | Prevent any single project from monopolising cluster resources. Cluster-admin applies them; a project `admin` cannot. |
| **Verify every grant** | `oc auth can-i --as=` for ordinary resources; a `SubjectAccessReview` naming `subresources.kubevirt.io` for VM console, start and stop. `oc auth can-i` gets the latter wrong. |

Table: Key takeaways

## Next steps

- [52 -- Build multi-NIC VM networks and VNF routers on ROVS](52-multi-network-vm-topologies.md) -- Build complex network architectures with VMs on multiple CUDNs.
- [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md) -- Deeper dive into network security.
