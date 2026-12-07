# Install OpenShift GitOps and deploy a ROVS VM from Git
<!-- evidence: executed cluster=rovs-prod date=2026-10-20 -->
<!-- style: v1 -->

Install OpenShift GitOps on ROVS, lay out a Git repository for VM manifests, and deploy a first VM with an ArgoCD Application scoped to VM resources.

By the end of this page you have OpenShift GitOps running, a repository layout for VM manifests, a first VM deployed by an ArgoCD `Application`, and an `AppProject` that limits the project to VM resources.

![Diagram: ArgoCD watches the vm-fleet repository, and the Application dev-vms creates a namespace, a CUDN and two VMs in the cluster; the AppProject refuses a Deployment.](images/54/gitops-flow.drawio.svg)

[Download the diagram](images/54/gitops-flow.drawio.svg) to edit it in draw.io.

The diagram shows the Git repository `vm-fleet`, branch `main`, path `environments/dev`. In the namespace `openshift-gitops`, the Application `dev-vms` watches that path and belongs to the AppProject `vm-fleet`. The Application syncs to the in-cluster destination, the namespace `dev-vms`, where it creates the namespace, the CUDN `cudn-l2-workload` and the VMs `web-server-01` and `db-server-01`. The AppProject allows VM kinds only. A Deployment added to the repository is refused with the message `resource apps:Deployment is not permitted in project vm-fleet`, and the whole sync stops.

## The series

- [54 -- Install OpenShift GitOps and deploy a ROVS VM from Git](54-gitops-for-vms.md): this page. Steps 1 to 5: install OpenShift GitOps, lay out the repository, write the VM manifest, create the first Application and scope the project to VM resources.
- [109 -- Set up ArgoCD ApplicationSets and health checks for ROVS VMs](109-gitops-applicationsets-and-health-checks.md): Steps 6 to 8: generate Applications with an ApplicationSet, set the VM health checks and choose sync policies.
- [110 -- Add ROVS VMs by pull request and keep secrets out of Git](110-gitops-pull-requests-and-secrets.md): Steps 9 and 10: add a VM by pull request and keep cloud-init credentials out of Git.

## Terms used in this tutorial

- **OpenShift GitOps (ArgoCD)**: the operator and the open-source controller it installs. ArgoCD runs inside the cluster and covers the whole loop, from source of truth through deployment to drift correction.
- **OVE** (OpenShift Virtualization Engine): the licence ROVS is under.
- **Application**: tells ArgoCD which Git path to watch and where to deploy it.
- **ApplicationSet**: templates many `Application` objects from one generator.
- **AppProject**: the ArgoCD resource where the OVE entitlement boundary becomes something the cluster enforces.
- **Base and overlay**: the repository layout in this tutorial has a shared base and per-environment overlays, built with Kustomize.
- **`prune`**: the sync policy that deletes resources removed from Git.
- **VMI** (`VirtualMachineInstance`): the running instance of a `VirtualMachine`.

## Why GitOps for VMs

Every VM on ROVS is a Kubernetes custom resource, so every VM is a YAML document that can be stored in Git. This tutorial sets up OpenShift GitOps to manage a fleet of VMs across several namespaces. It covers a repository layout, `Application` and `ApplicationSet` resources, custom health checks that make ArgoCD understand what a VM is, a pull-request workflow for adding a VM, and secrets for cloud-init credentials.

| Concern | Without GitOps | With GitOps |
|---|---|---|
| Change tracking | Manual notes, tickets | Git commit history |
| Approvals | Email or verbal | Pull request review |
| Rollback | Restore a snapshot | `git revert` and sync |
| Drift detection | Manual audit | ArgoCD continuous reconciliation |
| Multi-environment promotion | Copy and paste YAML | Branch or overlay promotion |
| "Who gave that VM 64GB?" | Nobody knows | `git blame` |

Table: Managing VMs without and with GitOps

Roughly equivalent to backing vRealize Automation blueprints with a Git repository (an approximate mapping for orientation, not an IBM statement). Here the whole loop, from source of truth through deployment to drift correction, is one open-source controller running inside the cluster. There is no separate automation appliance to license, patch or restore.

The ArgoCD outputs on this page come from OpenShift GitOps 1.22.2 (Argo CD v3.5.5) on the lab production cluster.
<!-- ev: how-checked -->
<!-- ev: tested-on-line -->

## Before you begin

- A ROVS cluster with OpenShift Virtualization running ([02a -- Check storage, templates and health of a ROVS cluster](02a-check-storage-templates-and-health-of-a-rovs-cluster.md)).
- A Git repository (GitHub, GitLab, Gitea or Bitbucket) reachable from the cluster.
- `oc` and, optionally, the `argocd` CLI ([07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md)).
- The VM manifest structure from [30 -- Create your first VM on ROVS with the console and oc](30-your-first-vm.md).

### OpenShift GitOps installs normally

[05 -- Understand what the virtualization add-on does on ROVS](05-the-virtualization-addon.md) explains that three operators on ROVS (OpenShift Virtualization, NMState and Node Maintenance) are add-on managed and blocked from OperatorHub. **OpenShift GitOps is not one of them.** It installs from OperatorHub as it would on any OpenShift cluster, and you own its lifecycle. Nothing in this tutorial is gated by the add-on.

### The OVE entitlement covers GitOps for VMs only

ROVS is licensed under OVE. In IBM's OVE-versus-OCP comparison, OpenShift GitOps is one of three rows carrying an asterisk reading **"VMs only"**. [IBM's ROVS overview](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-overview) lists OpenShift GitOps in the OVE column with that asterisk.
<!-- ev: entitlement-ibm-page -->

**Managing VM manifests is entitled. Managing a container estate is not.** Using ArgoCD on a ROVS cluster to reconcile `VirtualMachine`, `DataVolume`, `ClusterUserDefinedNetwork` and the namespaces and secrets that support them is inside the entitlement.

Pointing the same ArgoCD at a containerised line-of-business application is not. Container-based **user application** hosting is not entitled under OVE at all, and neither is GitOps for it.

Nothing in the cluster enforces this. ArgoCD syncs a `Deployment` and does not mention the licence. See [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md#the-ove-licence-boundary-read-this-before-you-build) for the full entitlement table and [49 -- Allocate ROVS worker costs to teams with chargeback queries](49-cost-management.md) for what to do about it at review time.

An ArgoCD `AppProject` with a `clusterResourceWhitelist` and `namespaceResourceWhitelist` restricted to virtualisation kinds turns the licensing boundary into a technical one. Step 5 sets it up.

## Step 1: Install OpenShift GitOps

The operator's suggested namespace is `openshift-gitops-operator` and it supports only the `AllNamespaces` install mode, so it needs an `OperatorGroup` with an empty `targetNamespaces` list:

```bash
oc create namespace openshift-gitops-operator

oc apply -f - <<'EOF'
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata:
  name: openshift-gitops-operator
  namespace: openshift-gitops-operator
spec:
  upgradeStrategy: Default
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: openshift-gitops-operator
  namespace: openshift-gitops-operator
spec:
  channel: latest
  installPlanApproval: Automatic
  name: openshift-gitops-operator
  source: redhat-operators
  sourceNamespace: openshift-marketplace
EOF
```

### Pin the channel

The `latest` channel tracks whatever is newest. It resolved to `openshift-gitops-operator.v1.21.4` in one run and to `v1.22.2` (Argo CD v3.5.5) in a later run.
<!-- ev: channel-latest -->

For a production cluster, subscribe to a versioned channel such as `gitops-1.21`, so that a major ArgoCD upgrade is a decision you make rather than one that happens overnight. List what is available before you choose:

```bash
oc get packagemanifest openshift-gitops-operator -n openshift-marketplace \
  -o jsonpath='{range .status.channels[*]}{.name}{" -> "}{.currentCSV}{"\n"}{end}'
```

### Wait for the default instance

Installing the operator creates a **default ArgoCD instance** in the `openshift-gitops` namespace. On the lab production cluster the server was `Available` 2 minutes 11 seconds after the `Subscription` was created.
<!-- ev: operator-ready-time -->

Wait for the server, not for the operator's own Deployment:

```bash
# The namespace is created by the operator, so wait for it to appear first
for _ in $(seq 1 60); do
  oc get namespace openshift-gitops >/dev/null 2>&1 && break
  sleep 5
done

oc wait --for=condition=Available deployment/openshift-gitops-server \
  -n openshift-gitops --timeout=300s
```

Retrieve the console URL and the initial admin password:

```bash
# UI route
echo "https://$(oc get route openshift-gitops-server -n openshift-gitops -o jsonpath='{.spec.host}')"

# Initial admin password
oc get secret openshift-gitops-cluster -n openshift-gitops \
  -o jsonpath='{.data.admin\.password}' | base64 -d && echo
```

### Map your IAM group for OpenShift sign-in

The default instance is wired to OpenShift OAuth (`spec.sso.dex.openShiftOAuth: true`). On a ROVS cluster the OAuth server was part of IBM's managed master, not a route in the cluster. The "Log in via OpenShift" link redirected to `https://<master>:31809/oauth/authorize`, and the sign-in with an IBM Cloud account succeeded.

A cluster administrator who signed in saw no applications. The default RBAC policy gives `role:admin` only to the OpenShift groups `system:cluster-admins` and `cluster-admins`. On ROVS your cluster-admin rights come from IBM Cloud IAM through a user binding (`ibm-admin`), and neither group exists. The groups ArgoCD received were IBM Cloud access groups, named `IAM#AccessGroupId-<id>`, plus `system:authenticated`. Adding a line for the access group to the `ArgoCD` resource fixed it, and the three applications appeared:
<!-- ev: oauth-no-rights -->
<!-- ev: oauth-no-rights-measured -->

```bash
oc patch argocd openshift-gitops -n openshift-gitops --type merge -p \
  '{"spec":{"rbac":{"policy":"g, system:cluster-admins, role:admin\ng, cluster-admins, role:admin\ng, IAM#AccessGroupId-<id>, role:admin\n"}}}'
```

`oc get groups` lists the access groups and their members. The `admin` account is a break-glass path. Prefer SSO, and grant access through the ArgoCD RBAC configuration rather than sharing the admin password.

## Step 2: Lay out the repository

This layout separates a shared base from per-environment overlays, which lets one `ApplicationSet` manage the whole fleet later.

```
vm-fleet/
├── base/
│   ├── namespaces/
│   │   ├── dev-vms/                     # one folder per namespace, each with
│   │   │   ├── kustomization.yaml       #   resources: [namespace.yaml]
│   │   │   └── namespace.yaml
│   │   ├── staging-vms/
│   │   └── prod-vms/
│   ├── networks/
│   │   ├── kustomization.yaml           # resources: [cudn-l2-workload.yaml]
│   │   └── cudn-l2-workload.yaml        # ClusterUserDefinedNetwork
│   └── vm-base/
│       ├── kustomization.yaml
│       └── virtualmachine.yaml          # the shape every VM shares
├── environments/
│   ├── dev/
│   │   ├── kustomization.yaml
│   │   └── vms/
│   │       ├── web-server-01.yaml
│   │       └── db-server-01.yaml
│   ├── staging/
│   │   ├── kustomization.yaml
│   │   └── vms/
│   │       └── web-server-01.yaml
│   └── prod/
│       ├── kustomization.yaml
│       └── vms/
│           ├── web-server-01.yaml
│           ├── web-server-02.yaml
│           └── db-server-01.yaml
└── clusters/
    └── rovs-prod/
        ├── appproject-vm-fleet.yaml
        └── applicationset.yaml
```

The overlay lists its pieces in a kustomization:

```yaml
# environments/dev/kustomization.yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: dev-vms
resources:
  - ../../base/namespaces/dev-vms
  - ../../base/networks
  - vms/web-server-01.yaml
  - vms/db-server-01.yaml
labels:
  - pairs:
      environment: dev
    includeSelectors: false
```

### Point at folders in `base/`, not at single files

An overlay may not name a single file outside its own folder. A layout that listed `../../base/namespaces/dev-vms.yaml` was refused by both `kustomize build` (v5.5.0 and v5.7.1) and Argo CD:
<!-- ev: kustomize-folders -->

```
Error: accumulating resources: accumulation err='accumulating resources from
'../../base/namespaces/dev-vms.yaml': security; file '.../base/namespaces/dev-vms.yaml'
is not in or below '.../environments/dev'
```

Give each shared piece its own folder with a `kustomization.yaml`, as in the repository tree in Step 2, and list the folder. Argo CD shows the error as a `ComparisonError` on the `Application`.

### Do not use `commonLabels` on a VirtualMachine

`commonLabels`, and `labels` with `includeSelectors: true`, inject the label into selector fields as well as metadata. On a `VirtualMachine` that reaches `spec.template.metadata.labels`, and KubeVirt treats parts of the VM template as immutable once the VMI is running. The result is a sync that appears to work and then fails to take effect, or an unnecessary VM restart.

`commonLabels` is deprecated in current Kustomize in any case. Use `labels` with `includeSelectors: false`, which is what the Step 2 kustomization does.

## Step 3: Write the VM manifest

`environments/dev/vms/web-server-01.yaml`:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: web-server-01
  namespace: dev-vms
  labels:
    app: web-server
    environment: dev
    managed-by: argocd
    # Cost attribution -- see 49. Enforce these with a ValidatingAdmissionPolicy
    # and GitOps applies them by construction rather than by rejection.
    cost-centre: cc-12345
    team: platform-engineering
    project: inventory-system
  annotations:
    vm.kubevirt.io/os: rhel9
spec:
  runStrategy: Always
  dataVolumeTemplates:
    - metadata:
        name: web-server-01-root
      spec:
        sourceRef:
          kind: DataSource
          name: rhel9
          namespace: openshift-virtualization-os-images
        storage:
          accessModes:
            - ReadWriteMany
          resources:
            requests:
              storage: 30Gi
          storageClassName: ocs-storagecluster-ceph-rbd-virtualization
          volumeMode: Block
  template:
    metadata:
      labels:
        app: web-server
        environment: dev
        cost-centre: cc-12345
        team: platform-engineering
    spec:
      domain:
        cpu:
          cores: 2
          sockets: 1
          threads: 1
        memory:
          guest: 4Gi
        devices:
          disks:
            - name: rootdisk
              disk:
                bus: virtio
            - name: cloudinitdisk
              disk:
                bus: virtio
          interfaces:
            - name: default
              masquerade: {}
      networks:
        - name: default
          pod: {}
      volumes:
        - name: rootdisk
          dataVolume:
            name: web-server-01-root
        - name: cloudinitdisk
          cloudInitNoCloud:
            secretRef:
              name: vm-cloudinit-creds
```

Four details in that manifest need attention. Three of them are the kind that gets copied from an internet example and then quietly misbehaves.

### `runStrategy: Always`, not `running: true`

`spec.running` is the legacy boolean. It is mutually exclusive with `runStrategy` and it only expresses two states. `runStrategy` is the field to use.

The CRD on a ROVS cluster had five values:
<!-- ev: runstrategy-values -->

| Value | Behaviour |
|---|---|
| `Always` | Keeps the VMI running at all times. Restarted if it stops. |
| `Halted` | Keeps the VMI stopped. |
| `Manual` | Started and stopped through the API. ArgoCD will not fight you. |
| `RerunOnFailure` | Runs, restarted on failure, not restarted after a successful shutdown. |
| `Once` | Runs once, never restarted regardless of outcome. |

Table: `runStrategy` values

`Manual` matters in a GitOps context. It lets an operator power a VM off for maintenance without ArgoCD's self-heal turning it straight back on, because the desired state in Git no longer asserts a power state.

### The storage class must be the virtualization one

```yaml
storageClassName: ocs-storagecluster-ceph-rbd-virtualization
```

`ocs-storagecluster-ceph-rbd` is the cluster default and it is the class most examples name. **Do not use it for VM disks.**

A widely repeated claim is that the generic class is ReadWriteOnce and therefore cannot live migrate. On a live ROVS cluster that was not the case: both RBD classes offered RWX Block and had identical CDI storage profiles.
<!-- ev: storage-class-krbd -->

The difference is that `ocs-storagecluster-ceph-rbd-virtualization` sets `mapOptions: krbd:rxbounce`, a kernel RBD option for VM-style I/O, and it is the only class IBM has validated for virtual machine workloads. The generic class sets no such option. See [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) for the detail.

Name the class explicitly in Git rather than relying on a default. A `dataVolumeTemplates` block that omits `storageClassName` resolves to the *virt* default, which is the right class. A plain `PersistentVolumeClaim` that omits it lands on the *cluster* default, which is not. The default depends on which resource kind you wrote, and naming the class removes the ambiguity.

### `dataVolumeTemplates`, not a separate `DataVolume`

A standalone `DataVolume` alongside the VM is a resource ArgoCD manages independently, so `prune` can delete the disk while leaving the VM, or delete it in the wrong order on a re-sync. A `dataVolumeTemplates` entry ties the disk's lifecycle to the VM's and gives ArgoCD one object to reason about.

### `cloudInitNoCloud.secretRef` is the user-data field

The user-data field is an API trap:

```yaml
cloudInitNoCloud:
  secretRef:              # <- this is the USER DATA secret
    name: vm-cloudinit-creds
```

The obvious guess is `userDataSecretRef`, by symmetry with `networkDataSecretRef` next to it. **There is no such field.** In KubeVirt's Go source the field is named `UserDataSecretRef`, but its JSON tag, and therefore the YAML key, is plain `secretRef`. The CRD on a ROVS cluster showed it:
<!-- ev: secretref-crd -->

```bash
$ oc explain virtualmachine.spec.template.spec.volumes.cloudInitNoCloud
FIELDS:
  networkData           <string>
  networkDataBase64     <string>
  networkDataSecretRef  <Object>
    NetworkDataSecretRef references a k8s secret that contains NoCloud networkdata.
  secretRef             <Object>
    UserDataSecretRef references a k8s secret that contains NoCloud userdata.
  userData              <string>
  userDataBase64        <string>
```

The CRD had six fields, and **`userDataSecretRef` was not one of them.** The Go struct field is called `UserDataSecretRef`, which is why the description says so and why the wrong name is an easy guess, but the serialised key is `secretRef`.

The API server prunes unknown fields in a custom resource silently, so `userDataSecretRef` does not fail where you wrote it. In one run the field vanished and the webhook rejected the whole VM with a message about the wrong thing:
<!-- ev: userdatasecretref-pruned -->

```
$ oc create --dry-run=server -f vm-with-userdatasecretref.yaml
The request is invalid: spec.template.spec.volumes[1].cloudInitNoCloud:
  spec.template.spec.volumes[1].cloudInitNoCloud must have at least one
  userdatasource or one networkdatasource set.
```

`volumes[1]` appears because `cloudinitdisk` is the second volume in the Step 3 manifest. The index is the only part of the message that points at the field you got wrong.

The same asymmetry applies to `cloudInitConfigDrive`. Network data is `networkDataSecretRef`; user data is `secretRef`. Run every VM manifest through `oc create --dry-run=server` before you open the pull request, and this class of error never reaches your cluster.

## Step 4: Create the ArgoCD Application

An `Application` tells ArgoCD which Git path to watch and where to deploy it.

```yaml
# clusters/rovs-prod/app-dev-vms.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: dev-vms
  namespace: openshift-gitops
  finalizers:
    - resources-finalizer.argocd.argoproj.io   # cascade-delete on App deletion
spec:
  project: vm-fleet
  source:
    repoURL: https://github.com/your-org/vm-fleet.git
    targetRevision: main
    path: environments/dev
  destination:
    server: https://kubernetes.default.svc     # in-cluster
    namespace: dev-vms
  syncPolicy:
    syncOptions:
      - CreateNamespace=true
      - ServerSideApply=true    # VirtualMachine CRDs are large; avoid the
                                # last-applied-configuration annotation limit
```

### Turn on server-side diff

Add this annotation to the `Application`'s `metadata` (and to `template.metadata` in an `ApplicationSet`):

```yaml
  annotations:
    argocd.argoproj.io/compare-options: ServerSideDiff=true
```

Without it, every VM read `OutOfSync` on the lab production cluster. After a successful sync the `VirtualMachine` stayed `OutOfSync`, although `argocd app diff` printed nothing and every field in Git matched the live object. With the annotation the same `Application` read `Synced` within 20 seconds; removing it brought `OutOfSync` back. An `ApplicationSet` without it behaved the same.
<!-- ev: serverside-diff -->

### Grant the default instance permission to create VMs

On the lab production cluster the default Argo CD's controller could read everything but write only a few kinds. The first sync failed with `virtualmachines.kubevirt.io "web-server-01" is forbidden` and `clusteruserdefinednetworks.k8s.ovn.org "cudn-l2-workload" is forbidden`. Two changes fixed it:
<!-- ev: argocd-permissions -->

- **Label each target namespace** `argocd.argoproj.io/managed-by: openshift-gitops`. The operator then gives the controller a `Role` in that namespace. Put the label in the namespace manifests in Git. The first sync after the label was added still failed, because the `Role` arrived a few seconds later; the next sync succeeded.
- **Grant cluster-scoped kinds yourself.** For the network, a `ClusterRole` with all verbs on `k8s.ovn.org` `clusteruserdefinednetworks`, bound to the service account `openshift-gitops-argocd-application-controller` in `openshift-gitops`.

```bash
oc apply -f clusters/rovs-prod/app-dev-vms.yaml

argocd app get dev-vms
argocd app sync dev-vms
```

With the label and the `ClusterRole`, `argocd app sync dev-vms` created the namespace, the network and the VM, and the VM was `Running` 11 seconds after the sync.
<!-- ev: first-sync -->

### Use `ServerSideApply=true`

`ServerSideApply=true` is not optional for VMs. The `VirtualMachine` CRD is large. Client-side apply stores the whole manifest in the `kubectl.kubernetes.io/last-applied-configuration` annotation, which has a 256 KB ceiling (262144 bytes, the limit on all annotations together in Kubernetes' API validation) and is easy to approach with a multi-disk, multi-NIC VM. Argo CD lists a resource too big for that limit as a reason to use server-side apply, because the annotation is not used then ([Argo CD: Server-Side Apply](https://argo-cd.readthedocs.io/en/stable/user-guide/sync-options/#server-side-apply)).

## Step 5: Scope the project to VM resources {#scoping-the-project-to-vm-resources}

An `AppProject` is where the OVE entitlement boundary becomes something the cluster enforces rather than something you remember:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata:
  name: vm-fleet
  namespace: openshift-gitops
spec:
  description: "VM manifests only -- OVE entitles GitOps for VMs, not for container workloads"
  sourceRepos:
    - https://github.com/your-org/vm-fleet.git
  destinations:
    - server: https://kubernetes.default.svc
      namespace: 'dev-vms'
    - server: https://kubernetes.default.svc
      namespace: 'staging-vms'
    - server: https://kubernetes.default.svc
      namespace: 'prod-vms'
  clusterResourceWhitelist:
    - group: ''
      kind: Namespace
    - group: 'k8s.ovn.org'
      kind: ClusterUserDefinedNetwork
    # Only if the repo carries them. Note the group: instance types and
    # preferences are NOT in kubevirt.io.
    - group: 'instancetype.kubevirt.io'
      kind: VirtualMachineClusterInstancetype
    - group: 'instancetype.kubevirt.io'
      kind: VirtualMachineClusterPreference
  namespaceResourceWhitelist:
    - group: 'kubevirt.io'
      kind: VirtualMachine
    - group: 'instancetype.kubevirt.io'
      kind: VirtualMachineInstancetype
    - group: 'instancetype.kubevirt.io'
      kind: VirtualMachinePreference
    - group: 'cdi.kubevirt.io'
      kind: DataVolume
    - group: 'snapshot.kubevirt.io'
      kind: VirtualMachineSnapshot
    - group: ''
      kind: Secret
    - group: ''
      kind: ConfigMap
    - group: ''
      kind: ResourceQuota
    - group: ''
      kind: LimitRange
```

ArgoCD refuses anything not on that list at sync time. A `Deployment` added to the repository was refused with this message:
<!-- ev: appproject-refusal -->

```
Message: one or more synchronization tasks are not valid: resource apps:Deployment is not permitted in project vm-fleet
```

**The refusal stopped the whole sync.** A new VM added in the same commit was not created either, until the `Deployment` was removed from Git.

## Where these come from

- [IBM's ROVS overview](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-overview): OpenShift GitOps in the OVE column with the "VMs only" asterisk.

## Next steps

- [109 -- Set up ArgoCD ApplicationSets and health checks for ROVS VMs](109-gitops-applicationsets-and-health-checks.md): generate Applications with an ApplicationSet, set the VM health checks and choose sync policies.
