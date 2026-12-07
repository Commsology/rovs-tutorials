# Check ROVS admission policies, deletion protection and RBAC
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-09 -->
<!-- style: v1 -->

Read the fifteen admission policies that limit what a ROVS tenant may change, then turn on VM deletion protection and set console access with RBAC.

By the end of this page you can read the admission policies and their refusals, protect a VM from deletion, and grant console access through RBAC.

The values on this page come from the reference cluster described in [56 -- Check what a ROVS virtual machine runs as on the host](56-vm-security.md#the-cluster-used-for-the-measurements).

![Diagram: In a ROVS cluster, fifteen admission policies check changes to the VM web-server-01 in the namespace production. A label protects it from deletion. The Role vm-console-operator lets a bound user open the console and VNC.](images/114/admission-policies-rbac.drawio.svg)

[Download the diagram](images/114/admission-policies-rbac.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The label `kubevirt.io/vm-delete-protection=true` on the VM `web-server-01`.
2. The Role `vm-console-operator` in `production`.
3. The Role allows `virtualmachineinstances/console` and `virtualmachineinstances/vnc` only.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud, IBM's managed offering of OpenShift Virtualization.
- **`virt-handler`**: the KubeVirt node agent that runs on each worker. It runs the device plugin, sets up the VM's networking in the launcher's namespace, and manages the libvirt socket.
- **`ValidatingAdmissionPolicy`**: an object holding CEL expressions that the API server evaluates on every matching request. A policy takes effect through a separate binding object.
- **VMI** (VirtualMachineInstance): a different kind of object from the `VirtualMachine`.
- **UDN / CUDN**: the user defined network objects that VM interfaces attach to. This tutorial refers to localnet and Layer 2 CUDN attachments and to the primary UDN.
- **`MultiNetworkPolicy`**: the resource that can filter a VM's secondary interfaces.
- **RBAC** (role-based access control): the OpenShift mechanism that decides who may act on which objects.
- **IAM**: IBM Cloud Identity and Access Management. OpenShift RBAC sits under it on ROVS.

## Variables used in this tutorial

```bash
vm_namespace="production"
vm_name="web-server-01"
```

## The ROVS control surface: fifteen admission policies

Everything on [56 -- Check what a ROVS virtual machine runs as on the host](56-vm-security.md) applies to OpenShift Virtualization anywhere. This section is specific to IBM's managed service: what a tenant may change on a cluster it does not own.

ROVS ships fifteen `ValidatingAdmissionPolicy` objects. They are CEL expressions evaluated by the API server on every matching request. They apply to everyone including `cluster-admin`, and a tenant cannot edit or delete them.

```bash
oc get validatingadmissionpolicy
```

```
NAME                                                  VALIDATIONS   PARAMKIND   AGE
config                                                1             <unset>     36d
default-network-annotation                            1             <unset>     36d
hyperconverged-namespace-policy                       1             <unset>     36d
ibm-operators-subscriptions-policy                    3             <unset>     36d
ibm-operators-subscriptions-policy-rovs               3             <unset>     36d
icsp                                                  1             <unset>     36d
infra                                                 1             <unset>     36d
kubevirt-node-restriction-policy                      7             <unset>     36d
kubevirt-vm-deletion-protection                       1             <unset>     36d
mirror                                                1             <unset>     36d
ntomirroredconfigmaps                                 1             <unset>     36d
openshift-ingress-operator-gatewayapi-crd-admission   1             <unset>     36d
openshift-storage-policy-validation                   2             <unset>     36d
servicecidrs.openshift.io                             1             <unset>     36d
user-defined-networks-namespace-label                 1             <unset>     36d
```

A policy takes effect only through a **binding**, which is a separate object with its own name. Nine of the fifteen bindings are not named after their policy. These are the names that appear in the refusal messages later in this section:

```bash
oc get validatingadmissionpolicybinding
```

```
NAME                                                  POLICYNAME                                            PARAMREF   AGE
config-binding                                        config                                                <unset>    36d
default-network-annotation-binding                    default-network-annotation                            <unset>    36d
hyperconverged-namespace-policy-binding               hyperconverged-namespace-policy                       <unset>    36d
ibm-operators-subscriptions-policy                    ibm-operators-subscriptions-policy                    <unset>    36d
ibm-operators-subscriptions-policy-rovs               ibm-operators-subscriptions-policy-rovs               <unset>    36d
icsp-binding                                          icsp                                                  <unset>    36d
infra-binding                                         infra                                                 <unset>    36d
kubevirt-node-restriction-binding                     kubevirt-node-restriction-policy                      <unset>    36d
kubevirt-vm-deletion-protection                       kubevirt-vm-deletion-protection                       <unset>    36d
mirror-binding                                        mirror                                                <unset>    36d
ntomirroredconfigmaps-binding                         ntomirroredconfigmaps                                 <unset>    36d
openshift-ingress-operator-gatewayapi-crd-admission   openshift-ingress-operator-gatewayapi-crd-admission   <unset>    36d
openshift-storage-policy-validation-binding           openshift-storage-policy-validation                   <unset>    36d
servicecidrs-binding                                  servicecidrs.openshift.io                             <unset>    36d
user-defined-networks-namespace-label-binding         user-defined-networks-namespace-label                 <unset>    36d
```

To read any one of them in full, including the CEL and the message the user sees:

```bash
oc get validatingadmissionpolicy config -o yaml
```

## What each of the fifteen policies enforces

| Policy | Matches | What it does |
|---|---|---|
| **`config`** | `UPDATE`/`DELETE` on `config.openshift.io/v1` `apiservers`, `authentications`, `featuregates`, `images`, `imagecontentpolicies`, `proxies`, `schedulers`, `networks`, `oauths`, `ingresses` | Denies any change to `spec` unless the requester is `system:hosted-cluster-config`. **This is the single biggest constraint on the cluster.** |
| **`infra`** | `UPDATE`/`DELETE` on `config.openshift.io/infrastructures` | The same, with an extra exemption for the cluster network operator. |
| **`icsp`** | all verbs on `operator.openshift.io/imagecontentsourcepolicies` | Registry mirroring policy is IBM's. |
| **`mirror`** | all verbs on `imagedigestmirrorsets`, `imagetagmirrorsets` | Same. |
| **`ntomirroredconfigmaps`** | `UPDATE`/`DELETE` on `configmaps` in `config.openshift.io/v1`, a resource that does not exist | **Nothing.** See "One of the fifteen does nothing". |
| **`ibm-operators-subscriptions-policy-rovs`** | `CREATE` of a `Subscription` named `kubevirt-hyperconverged`, `kubernetes-nmstate-operator` or `node-maintenance-operator` | Denied unless the Subscription carries `app.kubernetes.io/created-by: addon-openshift-virtualization`. The three virtualization operators are add-on managed. |
| **`ibm-operators-subscriptions-policy`** | `CREATE` of a `Subscription` named `odf-operator`, `rhods-operator` or `advanced-cluster-management` | Denied unless it carries the matching IBM add-on label. **Six operator names are gated in total, not three.** |
| **`hyperconverged-namespace-policy`** | `CREATE` of a `HyperConverged` CR | Only permitted in `openshift-cnv`. |
| **`kubevirt-vm-deletion-protection`** | `DELETE` of a `VirtualMachine` | Denied when the VM carries the label `kubevirt.io/vm-delete-protection: "true"`. See "VM Deletion Protection". |
| **`kubevirt-node-restriction-policy`** | `UPDATE` on `nodes`, **only when the requester is `system:serviceaccount:openshift-cnv:kubevirt-handler`** | Confines the node agent: it may only touch its own node, may not change `spec`, and may only add or change labels and annotations containing `kubevirt.io` (plus `cpumanager`). This limits KubeVirt, not you. |
| **`user-defined-networks-namespace-label`** | `UPDATE` on `namespaces` | `k8s.ovn.org/primary-user-defined-network` cannot be added or removed after the namespace exists. A primary UDN is a create-time decision, permanently. |
| **`default-network-annotation`** | `UPDATE` on `pods` | `v1.multus-cni.io/default-network` is immutable after pod creation. |
| **`openshift-storage-policy-validation`** | `CREATE`/`UPDATE` on `namespaces` | Validates the values of `storage.openshift.io/fsgroup-change-policy` (`Always`, `OnRootMismatch`) and `storage.openshift.io/selinux-change-policy` (`Recursive`, `MountOption`). |
| **`servicecidrs.openshift.io`** | `CREATE`/`UPDATE` on `ServiceCIDR` | Only `system:apiserver` may change service CIDRs on a running cluster. |
| **`openshift-ingress-operator-gatewayapi-crd-admission`** | `CREATE`/`UPDATE`/`DELETE` on Gateway API CRDs | Only the ingress operator may touch them. |

Table: What each of the fifteen ROVS admission policies enforces

### One of the fifteen does nothing

`ntomirroredconfigmaps` is intended to protect the node-tuning ConfigMaps that HyperShift mirrors into the hosted cluster. Its `matchConstraints` name `apiGroups: ["config.openshift.io"]` with `resources: ["configmaps"]`. ConfigMaps live in the **core** API group, and there is no `configmaps` resource in `config.openshift.io`:

```bash
oc api-resources --api-group=config.openshift.io | grep -i configmap   # returns nothing
```

A resource rule that names a non-existent resource matches no request, and `matchPolicy: Equivalent` does not help: it converts between versions of the same resource, not between API groups. The policy and its binding both exist and are bound, and neither evaluates. The ConfigMaps it names are not guarded by this admission policy.

Fourteen of the fifteen policies behave as written. A tenant who relies on this one to keep something immutable will be wrong. It is listed so that the count matches what `oc get` returns.

## See the admission refusals for yourself

Server-side dry runs run the full admission chain, so these commands are safe to run:

```bash
# 1. Try to turn on cluster audit logging
oc patch apiserver cluster --type=merge \
  -p '{"spec":{"audit":{"profile":"WriteRequestBodies"}}}' --dry-run=server
```
```
The apiservers "cluster" is invalid: : ValidatingAdmissionPolicy 'config' with binding
'config-binding' denied request: This resource cannot be created, updated, or deleted.
Please ask your administrator to modify the resource in the HostedCluster object.
```

```bash
# 2. Try to install OpenShift Virtualization from OperatorHub
oc create --dry-run=server -f - <<'YAML'
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: probe-hco
  namespace: openshift-cnv
spec:
  name: kubevirt-hyperconverged
  source: redhat-operators
  sourceNamespace: openshift-marketplace
YAML
```
```
denied request: You must install kubevirt-hyperconverged as a managed Red Hat OpenShift
on IBM Cloud add-on. See https://cloud.ibm.com/docs/openshift?topic=openshift-managed-addons
```

```bash
# 3. Try to convert an existing namespace to a primary UDN
oc label ns "$vm_namespace" k8s.ovn.org/primary-user-defined-network= --dry-run=server
```
```
denied request: The 'k8s.ovn.org/primary-user-defined-network' label cannot be
added/removed after the namespace was created
```

An operator that is not on the gated list is accepted normally. The policies name six specific `spec.name` values and ignore everything else:

```bash
oc create --dry-run=server -f - <<'YAML'
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: probe-logging
  namespace: "openshift-logging"
spec:
  name: cluster-logging
  source: redhat-operators
  sourceNamespace: openshift-marketplace
YAML
```
```
subscription.operators.coreos.com/probe-logging created (server dry run)
```

### Two boundaries that are easy to misread

The `config` policy freezes `config.openshift.io/networks`, not `operator.openshift.io/networks`. A dry-run patch of `network.operator.openshift.io/cluster` setting `useMultiNetworkPolicy: true` was accepted by admission. That shows only that admission does not block it. It does not show that the hosted-cluster reconciler leaves the setting alone, that the CRD is rolled out, or that IBM supports the change. [26 — Network Policies and Security](26-network-policies-and-security.md) carries this as an open question and it stays open.

`kubevirt-node-restriction-policy` does not restrict you. Its match condition fires only for `virt-handler`'s ServiceAccount. As a cluster administrator you can still label nodes:

```bash
oc label node <node> mylabel=x --dry-run=server   # node/<node> labeled (server dry run)
```

Ordinary RBAC, not this policy, stops a tenant from labelling nodes.

### Where RBAC ends and admission begins

RBAC and admission answer different questions. Create a project `admin` and interrogate it:

```bash
oc create sa tenant -n "$vm_namespace"
oc adm policy add-role-to-user admin \
  "system:serviceaccount:$vm_namespace:tenant" -n "$vm_namespace"

sa="system:serviceaccount:$vm_namespace:tenant"
ask() { printf '%-70s %s\n' "$*" "$(oc auth can-i "$@" --as="$sa" 2>&1 | tail -1)"; }

ask create virtualmachines.kubevirt.io -n "$vm_namespace"
ask get virtualmachineinstances/console.subresources.kubevirt.io -n "$vm_namespace"
ask use scc/privileged -n "$vm_namespace"
ask update apiservers.config.openshift.io
ask patch nodes
ask create validatingadmissionpolicies.admissionregistration.k8s.io
ask create virtualmachines.kubevirt.io -n my-vms
ask create subscriptions.operators.coreos.com -n "$vm_namespace"
```

```
create virtualmachines.kubevirt.io -n production                       yes
get virtualmachineinstances/console.subresources.kubevirt.io -n ...    yes
use scc/privileged -n production                                       no
update apiservers.config.openshift.io                                  no
patch nodes                                                            no
create validatingadmissionpolicies.admissionregistration.k8s.io        no
create virtualmachines.kubevirt.io -n my-vms                           no
create subscriptions.operators.coreos.com -n production                yes
```

The last line shows that RBAC lets a project admin create a Subscription in their own namespace. The admission policy, evaluated after RBAC has already said yes, stops them installing a second copy of OpenShift Virtualization. RBAC decides who may act on which objects; admission decides what the resulting object is allowed to say.

There is no clean vSphere analogue, because on vSphere you own vCenter. A VMware Cloud Director or VMware-on-a-hyperscaler arrangement, where the provider retains a set of settings you can see but not change, is roughly equivalent (an approximate mapping for orientation, not an IBM statement). Here the boundary is fifteen objects in the API, readable with `oc get`, that name the frozen fields and print the reason when you hit one.

## VM Deletion Protection

VM deletion protection exists on ROVS. It works as a per-VM "protect this object" flag, which RBAC cannot express.

### Turn it on

It is a **label** on the `VirtualMachine`, not an annotation:

```bash
oc label vm "$vm_name" -n "$vm_namespace" kubevirt.io/vm-delete-protection=true
```

Or in the manifest:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: web-server-01
  namespace: production
  labels:
    kubevirt.io/vm-delete-protection: "true"
spec:
  runStrategy: Always
  # ...
```

Now try to delete the VM:

```bash
oc delete vm "$vm_name" -n "$vm_namespace"
```

```
The virtualmachines "web-server-01" is invalid: : ValidatingAdmissionPolicy
'kubevirt-vm-deletion-protection' with binding 'kubevirt-vm-deletion-protection'
denied request: VirtualMachine web-server-01 cannot be deleted, disable/remove label
'kubevirt.io/vm-delete-protection' from VirtualMachine before deleting it
```

To remove the guard:

```bash
oc label vm "$vm_name" -n "$vm_namespace" kubevirt.io/vm-delete-protection-
```

### What it protects and what it does not

The scope is narrower than the name suggests.

| Action | Blocked? | Notes |
|---|---|---|
| `oc delete vm <name>` | **Yes** | The only thing the policy matches. |
| Deleting the `VirtualMachineInstance` (a hard restart) | No | The VMI is a different kind. The VM restarts. |
| Stopping the VM (`runStrategy: Halted`, `virtctl stop`) | No | Verified: the patch is accepted and the VM stops. |
| Deleting the `DataVolume` or the PVC holding the disk | **No** | **The guard protects the object, not the data.** `oc delete dv <name>` succeeds and the disk is gone. |
| Deleting the namespace | See the next section | The namespace hangs in `Terminating`. |
| A user with `edit` removing the label | No | Anyone who can patch the VM can remove the guard. It is a guard against accident, not against an authorised user. |

Table: What VM deletion protection blocks

### Namespace deletion hangs

`oc delete namespace` does not report an error. It returns immediately and looks successful:

```bash
oc delete ns scratch-demo
```
```
namespace "scratch-demo" deleted
```

The namespace does not go away, because the garbage collector's own `DELETE` on the VM is refused by the same policy:

```bash
oc get ns scratch-demo -o jsonpath='{.status.phase}'
```
```
Terminating
```

```bash
oc get ns scratch-demo -o json | jq -r '.status.conditions[] | select(.status=="True") | .type + ": " + .message'
```
```
NamespaceDeletionContentFailure: Failed to delete all resource types, 1 remaining:
virtualmachines.kubevirt.io "Unknown" is forbidden: ValidatingAdmissionPolicy
'kubevirt-vm-deletion-protection' with binding 'kubevirt-vm-deletion-protection'
denied request: VirtualMachine vm-protected cannot be deleted, ...
```

Removing the label fixes it. The namespace controller retries on its own and completes within a minute or so:

```bash
oc label vm --all -n scratch-demo kubevirt.io/vm-delete-protection-
```

!!! warning "The label value is case-sensitive, and `TRUE` does not work"
    The policy tests the label against the regular expression `^(true|True)$`.

    | Value | Protected? |
    |---|---|
    | `"true"` | **Yes** |
    | `"True"` | **Yes** |
    | `"TRUE"` | **No — deletion is allowed** |
    | `"yes"`, `"1"`, `"enabled"` | **No** |

    Table: Label values and whether they protect the VM

    A typo fails silently and open. Verify the guard is live after setting it, with a dry run that costs nothing:

    ```bash
    oc delete vm "$vm_name" -n "$vm_namespace" --dry-run=server
    # Expect: denied request: ... cannot be deleted
    ```

### Apply it to many VMs

```bash
# Protect every running VM in a production namespace
oc label vm -n "$vm_namespace" --all kubevirt.io/vm-delete-protection=true

# Audit which VMs across the cluster are protected
oc get vm -A -l kubevirt.io/vm-delete-protection=true \
  -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,STATUS:.status.printableStatus'

# Find production VMs that are NOT protected
oc get vm -n "$vm_namespace" -o json | jq -r '.items[] |
  select((.metadata.labels["kubevirt.io/vm-delete-protection"] // "") | test("^(true|True)$") | not) |
  .metadata.name'
```

The nearest vSphere equivalents are removing the **Delete** privilege from a role, or a vCenter alarm on `VmRemovedEvent` (an approximate mapping for orientation, not an IBM statement). Both are people-shaped controls. This one is object-shaped: the guard travels with the VM, survives being moved between clusters if you carry the manifest, and is visible in `git diff` if the VM is managed by GitOps ([54 — GitOps for VMs](54-gitops-for-vms.md)).

Deletion protection does not replace a backup. It stops a mistyped `oc delete vm`; it does nothing about a deleted PVC, a corrupted guest or a ransomware event. See [43 — Backup and Snapshots](43-backup-and-snapshots.md).

## RBAC and tenancy

[51 — RBAC and Multitenancy](51-rbac-and-multitenancy.md) covers projects as the isolation unit, the built-in `admin`/`edit`/`view` roles, custom Roles over the `kubevirt.io` and `subresources.kubevirt.io` API groups, ServiceAccounts for automation, and ResourceQuotas. Three points belong in a security tutorial.

**Console access is a distinct permission.** `virtctl console`, `virtctl vnc` and the web console's VM console all go through the `subresources.kubevirt.io` API group, not through `kubevirt.io`. A user with `view` on `virtualmachines` cannot open a console. A user with the console subresource can see and type into the guest regardless of any guest-level access control. Grant it as deliberately as you grant `Virtual Machine Console` in vCenter (an approximate mapping for orientation, not an IBM statement):

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: vm-console-operator
  namespace: production
rules:
  - apiGroups: ["subresources.kubevirt.io"]
    resources:
      - virtualmachineinstances/console
      - virtualmachineinstances/vnc
    verbs: ["get"]
```

**Everything RBAC decides sits under IBM Cloud IAM.** A user with `cluster-admin` and no IAM roles cannot attach a VNI or create a security group. A user with full IAM and no OpenShift role cannot create a VM. `docs/51` has the table.

**`cluster-admin` is not the top of the stack on ROVS.** The admission policies in "The ROVS control surface" apply to it. In vCenter, by contrast, the Administrator role is the end of the argument.

## Where these come from

Every other statement on this page is output from the reference cluster, shown with the command that produced it.

## Next steps

- [115 -- Secure ROVS VM secrets, network traffic and audit logging](115-vm-secrets-network-and-audit.md)
