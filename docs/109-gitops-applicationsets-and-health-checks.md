# Set up ArgoCD ApplicationSets and health checks for ROVS VMs
<!-- evidence: executed cluster=rovs-prod date=2026-10-20 -->
<!-- ev: page-review-2026-11-03 -->
<!-- style: v1 danger=2 reason="removing a VM from Git with prune on deletes its disk; deleting an ApplicationSet deletes the VMs it generated" -->

Generate ArgoCD Applications for several VM environments with an ApplicationSet, add VM health checks, and choose a sync policy for each environment.

By the end of this page you have Applications generated from one `ApplicationSet`, health checks that make ArgoCD report what a VM is doing, and a sync policy chosen for each environment.

## Before you begin

This page continues from [54 -- Install OpenShift GitOps and deploy a ROVS VM from Git](54-gitops-for-vms.md), which installs OpenShift GitOps, lays out the repository and creates the first `Application`.

![Diagram: One ApplicationSet named vm-fleet in openshift-gitops reads the Git repository vm-fleet and generates the Applications vms-dev, vms-staging and vms-prod. They deploy VMs into dev-vms, staging-vms and prod-vms. Health checks make Argo CD report VM status.](images/109/applicationset-fleet.drawio.svg)

[Download the diagram](images/109/applicationset-fleet.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The `ApplicationSet` `vm-fleet` in `openshift-gitops`.
2. One `Application` for each environment: `vms-dev`, `vms-staging` and `vms-prod`.
3. Health checks and a sync policy for each environment.

## Terms used in this tutorial

- **OpenShift GitOps (ArgoCD)**: the operator and the open-source controller it installs. ArgoCD runs inside the cluster and covers the whole loop, from source of truth through deployment to drift correction.
- **Application**: tells ArgoCD which Git path to watch and where to deploy it.
- **ApplicationSet**: templates many `Application` objects from one generator.
- **`prune`**: the sync policy that deletes resources removed from Git.
- **`selfHeal`**: the sync policy that reverts manual cluster changes.
- **VMI** (`VirtualMachineInstance`): the running instance of a `VirtualMachine`.

## Step 6: Generate Applications with an ApplicationSet

An `ApplicationSet` templates many `Application` objects from one generator. The most common bug in VM GitOps examples is in this step.

### The bug: string values in boolean fields

The pattern people reach for is a list generator carrying a per-environment sync flag:

```yaml
# BROKEN -- do not copy
generators:
  - list:
      elements:
        - env: dev
          autosync: "true"
        - env: prod
          autosync: "false"
template:
  spec:
    syncPolicy:
      automated:
        prune: "{{autosync}}"        # <- schema violation
        selfHeal: "{{autosync}}"     # <- schema violation
```

`prune` and `selfHeal` are **booleans** in the `Application` schema. `"{{autosync}}"` is a string, and the old `{{param}}` substitution style has no way to produce anything else. The `ApplicationSet` CRD rejected it on validation:
<!-- ev: applicationset-string-boolean -->

```
The ApplicationSet "vm-fleet-broken" is invalid:
* spec.template.spec.syncPolicy.automated.selfHeal: Invalid value: "string": ... must be of type boolean: "string"
* spec.template.spec.syncPolicy.automated.prune: Invalid value: "string": ... must be of type boolean: "string"
```

There are two correct fixes. Take the first unless you have a reason not to.

### Fix 1: two ApplicationSets

Non-production environments share a sync policy. Production has its own. Splitting them makes the policy difference visible in the file structure:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: vm-fleet-nonprod
  namespace: openshift-gitops
spec:
  goTemplate: true
  goTemplateOptions: ["missingkey=error"]
  generators:
    - list:
        elements:
          - env: dev
            namespace: dev-vms
          - env: staging
            namespace: staging-vms
  template:
    metadata:
      name: "vms-{{.env}}"
    spec:
      project: vm-fleet
      source:
        repoURL: https://github.com/your-org/vm-fleet.git
        targetRevision: main
        path: "environments/{{.env}}"
      destination:
        server: https://kubernetes.default.svc
        namespace: "{{.namespace}}"
      syncPolicy:
        automated:
          prune: true
          selfHeal: true
        syncOptions:
          - CreateNamespace=true
          - ServerSideApply=true
---
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: vm-fleet-prod
  namespace: openshift-gitops
spec:
  goTemplate: true
  generators:
    - list:
        elements:
          - env: prod
            namespace: prod-vms
  template:
    metadata:
      name: "vms-{{.env}}"
    spec:
      project: vm-fleet
      source:
        repoURL: https://github.com/your-org/vm-fleet.git
        targetRevision: refs/heads/release    # prod tracks the release branch
        path: "environments/{{.env}}"
      destination:
        server: https://kubernetes.default.svc
        namespace: "{{.namespace}}"
      syncPolicy:
        # No `automated` block -- production syncs only when triggered
        syncOptions:
          - CreateNamespace=true
          - ServerSideApply=true
```

With `goTemplate: true` the placeholders become `{{.env}}`, with a leading dot, not `{{env}}`. `goTemplateOptions: ["missingkey=error"]` turns a typo in a placeholder name into a failure instead of an empty string.

### Fix 2: one ApplicationSet with `templatePatch`

For a single ApplicationSet, `templatePatch` is the mechanism. It is a **string** containing a Go template that is rendered and then merged into the generated `Application`. Because it is a string, a conditional can emit or omit whole blocks, including boolean ones:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: vm-fleet
  namespace: openshift-gitops
spec:
  goTemplate: true
  goTemplateOptions: ["missingkey=error"]
  generators:
    - list:
        elements:
          - env: dev
            namespace: dev-vms
            targetRevision: main
            autosync: true
          - env: staging
            namespace: staging-vms
            targetRevision: main
            autosync: true
          - env: prod
            namespace: prod-vms
            targetRevision: refs/heads/release
            autosync: false
  template:
    metadata:
      name: "vms-{{.env}}"
    spec:
      project: vm-fleet
      source:
        repoURL: https://github.com/your-org/vm-fleet.git
        targetRevision: "{{.targetRevision}}"
        path: "environments/{{.env}}"
      destination:
        server: https://kubernetes.default.svc
        namespace: "{{.namespace}}"
      syncPolicy:
        syncOptions:
          - CreateNamespace=true
          - ServerSideApply=true
  templatePatch: |
    {{- if .autosync }}
    spec:
      syncPolicy:
        automated:
          prune: true
          selfHeal: true
    {{- end }}
```

Because `templatePatch` is rendered as text before being parsed as YAML, `prune: true` is a real YAML boolean by the time the schema sees it. The `autosync` element values are also real booleans here, not the quoted strings of the broken version.

Both fixes were applied on the lab production cluster. Each generated `vms-dev` and `vms-staging` with `prune: true` and `selfHeal: true` as real booleans, and `vms-prod` on `refs/heads/release` with no `automated` block.
<!-- ev: applicationset-both-fixes -->

```bash
oc apply -f clusters/rovs-prod/applicationset.yaml

# Confirm the generated Applications, and that prune/selfHeal are real booleans
oc get applications.argoproj.io -n openshift-gitops -o custom-columns=\
NAME:.metadata.name,REV:.spec.source.targetRevision,PRUNE:.spec.syncPolicy.automated.prune
```

Use the full name `applications.argoproj.io`. On a cluster that also ran Kasten, plain `oc get applications` returned Kasten's `Application` kind (`apps.kio.kasten.io`) instead.
<!-- ev: applications-kasten -->

!!! danger "Deleting an `ApplicationSet` deletes the VMs it generated"
    The `Application` objects an `ApplicationSet` generates carry the finalizer
    `resources-finalizer.argocd.argoproj.io`, although the Fix 2 template does not ask for it.
    Deleting the `ApplicationSet` deleted `vms-dev` and `vms-staging`, and with them the
    namespaces and the running staging VM. To replace an `ApplicationSet`, set
    `spec.syncPolicy.preserveResourcesOnDeletion: true` on it first.
    <!-- ev: applicationset-delete -->

    With that field set, deleting the `ApplicationSet` removed the generated `Application` objects and left both namespaces and all three VMs running. The `Application` objects carried no finalizer. Applying the same `ApplicationSet` again recreated `vms-dev` and `vms-staging`; both read `Synced` and `Healthy` within 60 seconds, and the VMs kept their UIDs and did not restart.
    <!-- ev: applicationset-preserve -->

## Step 7: Set the VM health checks

ArgoCD's own assessment of a virtual machine is misleading in a specific way, and this step replaces it.

ArgoCD **does** ship built-in health checks for `VirtualMachine` and `VirtualMachineInstance`. They have lived in `resource_customizations/kubevirt.io/` since Argo CD **2.2** and are compiled into the binary, so OpenShift GitOps 1.21 (Argo CD 3.4.3) has them. A description of the VM kinds as unknown to ArgoCD, and therefore reporting green, applies to an older release.

The problem is what the built-in check says. Reading its Lua:

> ~~~lua
> if condition.type == "Ready" then
>   if condition.status == "True" then
>     hs.status="Healthy"; hs.message="Running"
>   else
>     if obj.status.created then hs.message = "Starting"
>     else hs.status = "Suspended"; hs.message = "Stopped" end
>   end
> end
> ~~~
>
> -- [`resource_customizations/kubevirt.io/VirtualMachine/health.lua`](https://github.com/argoproj/argo-cd/blob/master/resource_customizations/kubevirt.io/VirtualMachine/health.lua), Argo CD

**No branch in it ever returns `Degraded`.** A `VirtualMachine` has exactly three possible outcomes: `Healthy` when `Ready=True`, `Suspended` when it is not ready and no VMI exists, and `Progressing` otherwise.

| What actually happened | Built-in verdict | Why it is wrong |
|---|---|---|
| VM is `ErrorUnschedulable`, VMI exists but cannot be placed | **`Progressing`**, spinning blue forever | A permanent failure presented as work in progress. No alert, no red. |
| `DataVolume` never provisioned, so no VMI was ever created | **`Suspended`**, grey | Identical to a VM you deliberately powered off. |
| VM deliberately stopped | `Suspended`, grey | Correct -- and indistinguishable from the previous row. |

Table: What the built-in health check reports for three VM states

On Argo CD v3.5.5, a VM asking for 2048 GiB of memory sat at `ErrorUnschedulable`, and ArgoCD showed it as **`Progressing`** with the message **`Starting`**. The message does not help either. Two Lua health checks fix the *status*.
<!-- ev: builtin-health -->

### Edit the `ArgoCD` resource, not `argocd-cm`

Most ArgoCD documentation says to add health checks to the `argocd-cm` ConfigMap. On OpenShift GitOps that edit does not last, because the **GitOps Operator owns and reconciles `argocd-cm`**. The edit survives until the operator's next reconcile, then disappears, and every VM silently reverts to the built-in check that never reports `Degraded`.

A hand edit of `argocd-cm` lasted about one second. The `VirtualMachineInstance` check was patched in `argocd-cm` at 12:15:30; at 12:15:31 the operator had put back the version from the `ArgoCD` resource.
<!-- ev: argocd-cm-edit -->

A `resource.customizations.health.<group>_<kind>` entry **overrides** the built-in of the same group and kind, so the two checks in this step replace the defaults rather than filling a gap.

Configure the `ArgoCD` custom resource instead. The operator renders `argocd-cm` from it, so the change persists across reconciles and across operator upgrades. The field is `spec.resourceHealthChecks`.

```yaml
# Patch the default ArgoCD instance
apiVersion: argoproj.io/v1beta1
kind: ArgoCD
metadata:
  name: openshift-gitops
  namespace: openshift-gitops
spec:
  resourceHealthChecks:
    - group: kubevirt.io
      kind: VirtualMachineInstance
      check: |
        hs = {}
        if obj.status ~= nil and obj.status.phase ~= nil then
          if obj.status.phase == "Running" then
            hs.status = "Healthy"
            hs.message = "VMI is running"
            return hs
          end
          if obj.status.phase == "Scheduling" or
             obj.status.phase == "Scheduled" or
             obj.status.phase == "Pending" then
            hs.status = "Progressing"
            hs.message = "VMI is " .. obj.status.phase
            return hs
          end
          if obj.status.phase == "Succeeded" then
            hs.status = "Suspended"
            hs.message = "VMI has shut down"
            return hs
          end
          if obj.status.phase == "Failed" or
             obj.status.phase == "Unknown" then
            hs.status = "Degraded"
            hs.message = "VMI phase is " .. obj.status.phase
            return hs
          end
        end
        hs.status = "Progressing"
        hs.message = "Waiting for VMI status"
        return hs

    - group: kubevirt.io
      kind: VirtualMachine
      check: |
        hs = {}
        if obj.status ~= nil then
          if obj.status.ready == true then
            hs.status = "Healthy"
            hs.message = "VM is ready"
            return hs
          end
          if obj.status.printableStatus ~= nil then
            local status = obj.status.printableStatus
            if status == "Stopped" or status == "Paused" then
              hs.status = "Suspended"
              hs.message = "VM is " .. status
              return hs
            end
            if status == "Starting" or status == "Provisioning" or
               status == "Stopping" or status == "Migrating" or
               status == "WaitingForVolumeBinding" then
              hs.status = "Progressing"
              hs.message = "VM is " .. status
              return hs
            end
            if status == "CrashLoopBackOff" or
               status == "ErrorUnschedulable" or
               status == "ErrImagePull" or
               status == "ImagePullBackOff" or
               status == "Unschedulable" or
               status == "ErrorPvcNotFound" or
               status == "DataVolumeError" then
              hs.status = "Degraded"
              hs.message = "VM status: " .. status
              return hs
            end
            hs.status = "Progressing"
            hs.message = "VM is " .. status
            return hs
          end
        end
        hs.status = "Progressing"
        hs.message = "Waiting for VM status"
        return hs
```

```bash
# Apply as a merge patch so nothing else on the ArgoCD CR is disturbed
oc patch argocd openshift-gitops -n openshift-gitops --type merge \
  --patch-file argocd-vm-health-checks.yaml

# Confirm the operator has propagated it into the rendered ConfigMap
oc get configmap argocd-cm -n openshift-gitops \
  -o jsonpath='{.data.resource\.customizations\.health\.kubevirt\.io_VirtualMachine}'
```

On the lab production cluster, 30 seconds after the patch `argocd-cm` carried the new check, and the unschedulable VM read **`Degraded`** with the message `VM status: ErrorUnschedulable`. The running VM read `Healthy`, `VM is ready`.
<!-- ev: health-check-patched -->

### How the health checks map to what you see

| ArgoCD status | Meaning here | UI |
|---|---|---|
| `Healthy` | VMI running, or VM reporting `ready` | Green |
| `Progressing` | Starting, provisioning, migrating, waiting for a volume | Blue, spinning |
| `Suspended` | Deliberately stopped or paused | Grey -- not an error |
| `Degraded` | Crash loop, unschedulable, image or PVC failure | Red |

Table: How ArgoCD health status maps to VM state

`Stopped` maps to `Suspended` rather than `Degraded` because a stopped VM is very often the desired state.

The health check runs inside ArgoCD's Lua sandbox on **every reconcile loop, for every resource**. It has no network access and must not attempt any; only `obj` is available. Guard every field access with a `nil` check, as in the checks in this step: a Lua error is reported as `Unknown` health, which is the state the checks are meant to eliminate.

Verify against a VM you have deliberately stopped:

```bash
argocd app get vms-dev --refresh
oc get vm -n dev-vms -o custom-columns=NAME:.metadata.name,STATUS:.status.printableStatus,READY:.status.ready
```

## Reference: the `printableStatus` values

The CRD carries no enum. It types the field as a bare string, so the list is only discoverable from the [`VirtualMachinePrintableStatus` constants](https://github.com/kubevirt/kubevirt/blob/main/staging/src/kubevirt.io/api/core/v1/types.go) in KubeVirt source. There are **seventeen**:
<!-- ev: printablestatus-source -->

| | | |
|---|---|---|
| `Stopped` | `Provisioning` | `Starting` |
| `Running` | `Paused` | `Stopping` |
| `Terminating` | `CrashLoopBackOff` | `Migrating` |
| `Unknown` | `ErrorUnschedulable` | `ErrImagePull` |
| `ImagePullBackOff` | `ErrorPvcNotFound` | `DataVolumeError` |
| `WaitingForVolumeBinding` | `WaitingForReceiver` | |

Table: The seventeen `printableStatus` values

Three of them do **not** read as you would guess from their Go constant names: `VirtualMachineStatusUnschedulable` is the string **`ErrorUnschedulable`**, and `VirtualMachineStatusPvcNotFound` is **`ErrorPvcNotFound`**. Match on the strings in the table, not on the constant names.

Only `Running` and `Stopped` were seen on the live ROVS cluster, which is why the list comes from source and not from the cluster. Both health checks in Step 7 fall through to `Progressing` for anything unrecognised, so an unhandled value degrades to "spinning" rather than to a wrong answer.

## Step 8: Choose sync policies

### Automated sync for non-production

```yaml
syncPolicy:
  automated:
    prune: true       # delete resources removed from Git
    selfHeal: true    # revert manual cluster changes
  syncOptions:
    - ServerSideApply=true
    - CreateNamespace=true
  retry:
    limit: 3
    backoff:
      duration: 10s
      factor: 2
      maxDuration: 3m
```

!!! danger "`prune: true` deletes VM disks"
    Removing a VM manifest from Git deletes the `VirtualMachine`, and the deletion cascades. On a live ROVS cluster the ownership chain was `VirtualMachine` → `DataVolume` → `PersistentVolumeClaim`:
    <!-- ev: prune-ownership -->

    ```bash
    $ oc get pvc restore-00000001-0000-4000-8000-000000000001-rootdisk -o jsonpath='{.metadata.ownerReferences[*].kind}'
    DataVolume
    $ oc get dv restore-00000001-0000-4000-8000-000000000001-rootdisk -o jsonpath='{.metadata.ownerReferences[*].kind}'
    VirtualMachine
    ```

    So a `dataVolumeTemplates` disk dies with its VM. **That is data loss, not a rollback**, and `git revert` will not bring the disk back. Removing a VM's file from Git through ArgoCD, with `prune: true`, deleted the VM, its `DataVolume`, its PVC and the PersistentVolume within 45 seconds.
    <!-- ev: prune-cascade -->

    For any VM whose disk matters:

    - Annotate individual production VMs with `argocd.argoproj.io/sync-options: Prune=false`, so they are never pruned automatically whatever the Application policy says. A VM with this annotation, removed from Git, stayed with its disk, and the `Application` stayed `OutOfSync` with the VM marked as needing pruning.
    <!-- ev: prune-false -->
    - **`Prune=false` does not survive deleting the `Application`** when the `Application` also manages the VM's namespace. Deleting the `Application` (with its `resources-finalizer`) deleted the namespace, and the protected VM and its disk went with it.
    <!-- ev: prune-false-application-delete -->
    - If a disk must genuinely outlive its VM, do not declare it in `dataVolumeTemplates` at all. Create the `DataVolume` or PVC as its own resource and attach it with a `persistentVolumeClaim` volume: no owner reference, no cascade.
    - Back the VMs up regardless. See [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md).

### `selfHeal` reverts manual changes

`selfHeal: true` reverts *any* out-of-band change, which includes a VM someone stopped by hand for a legitimate reason. `runStrategy: Manual` in Git is how you carve out an exception.

With `selfHeal: true`, a memory change made by hand was reverted 6 seconds later, and a `virtctl stop` on a VM with `runStrategy: Always` was reverted 5 seconds later, so the VM started again. With `runStrategy: Manual` in Git, the same `virtctl stop` left the VM `Stopped` and the `Application` `Synced`.
<!-- ev: selfheal -->

### Manual sync for production

```yaml
syncPolicy:
  syncOptions:
    - ServerSideApply=true
    - CreateNamespace=true
  # No `automated` block -- syncs only when triggered
```

```bash
argocd app sync vms-prod --revision refs/heads/release
```

This command synced `vms-prod` from the `release` branch, and its VM was `Running` 47 seconds later.
<!-- ev: manual-sync -->

## Where these come from

- [Argo CD `health.lua` for `VirtualMachine`](https://github.com/argoproj/argo-cd/blob/master/resource_customizations/kubevirt.io/VirtualMachine/health.lua): the built-in VM health check.
- [KubeVirt `VirtualMachinePrintableStatus` constants](https://github.com/kubevirt/kubevirt/blob/main/staging/src/kubevirt.io/api/core/v1/types.go): the `printableStatus` values.

## Next steps

- [110 -- Add ROVS VMs by pull request and keep secrets out of Git](110-gitops-pull-requests-and-secrets.md): add a VM by pull request and keep cloud-init credentials out of Git.
