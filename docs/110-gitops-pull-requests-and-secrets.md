# Add ROVS VMs by pull request and keep secrets out of Git
<!-- evidence: executed cluster=rovs-prod date=2026-10-20 -->
<!-- ev: page-review-2026-11-03 -->
<!-- style: v1 -->

Add a VM to the fleet by pull request with OpenShift GitOps, then keep cloud-init credentials out of Git with Sealed Secrets or External Secrets.

By the end of this page you have added a VM by pull request and chosen how its cloud-init credentials stay out of Git: Sealed Secrets or the External Secrets Operator.

## Before you begin

This page continues from [109 -- Set up ArgoCD ApplicationSets and health checks for ROVS VMs](109-gitops-applicationsets-and-health-checks.md). It uses the repository layout and the VM manifest from [54 -- Install OpenShift GitOps and deploy a ROVS VM from Git](54-gitops-for-vms.md).

![Diagram: A pull request adds the VM app-server-03 to Git. Argo CD syncs it into the namespace dev-vms. The VM reads the Secret vm-cloudinit-creds, which Sealed Secrets or the External Secrets Operator supplies.](images/110/pull-request-and-secrets.drawio.svg)

[Download the diagram](images/110/pull-request-and-secrets.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The pull request branch `feature/add-app-server-03` adds the VM manifest to the fleet repository.
2. Argo CD syncs the VM `app-server-03` into `dev-vms`.
3. The Secret `vm-cloudinit-creds` holds the cloud-init credentials. The VM names it in `cloudInitNoCloud.secretRef`.
4. Sealed Secrets or External Secrets supplies the Secret, so no plaintext credentials are in Git.

## Terms used in this tutorial

- **OpenShift GitOps (ArgoCD)**: the operator and the open-source controller it installs. ArgoCD runs inside the cluster and covers the whole loop, from source of truth through deployment to drift correction.
- **Application**: tells ArgoCD which Git path to watch and where to deploy it.
- **`prune`**: the sync policy that deletes resources removed from Git.
- **`selfHeal`**: the sync policy that reverts manual cluster changes.
- **Sync wave**: an ArgoCD annotation, `argocd.argoproj.io/sync-wave`, that sets the order in which resources are applied.
- **VMI** (`VirtualMachineInstance`): the running instance of a `VirtualMachine`.

## Step 9: Add a VM by pull request

This is the day-to-day flow, and the direct replacement for raising a change ticket.

### Create a branch and add the manifest

```bash
git checkout -b feature/add-app-server-03
cp environments/dev/vms/web-server-01.yaml environments/dev/vms/app-server-03.yaml
# Edit the name, the dataVolumeTemplates name, CPU, memory and disk size
```

### Add the manifest to the kustomization

```yaml
resources:
  - ../../base/namespaces/dev-vms.yaml
  - vms/web-server-01.yaml
  - vms/db-server-01.yaml
  - vms/app-server-03.yaml    # new
```

### Validate before pushing

This step catches the pruned-field class of error described in [Step 3](54-gitops-for-vms.md#step-3-write-the-vm-manifest):

```bash
# Does the overlay build at all?
kustomize build environments/dev

# Does the API server accept it? Schema, webhooks and admission policies all run.
kustomize build environments/dev | oc apply --dry-run=server -f -
```

`oc apply --dry-run=server` runs the full admission chain without persisting anything, including the cost-label `ValidatingAdmissionPolicy` from [49 -- Allocate ROVS worker costs to teams with chargeback queries](49-cost-management.md). For a VM that already exists, the command prints `configured (server dry run)` and, for a VM that Argo CD created with server-side apply, the warning `missing the kubectl.kubernetes.io/last-applied-configuration annotation`. A new VM prints `created (server dry run)`.
<!-- ev: pr-dry-run -->

A pull request check that runs it against the live cluster moves the failure from sync time to review time. It needs only a service account with `create` permission on the target namespaces, because the dry run never writes.

### Open the pull request

Reviewers see which fields changed: CPU, memory, disk size, network, storage class.

### Watch the sync

```bash
argocd app wait vms-dev --sync --health --timeout 600
argocd app get vms-dev
```

With `--health` alone, the command returned within 3 seconds of the merge, before Argo CD had fetched the new commit, because `vms-dev` was still `Healthy`. With `--sync --health` it waited. After the merge, Argo CD created `app-server-03` and the VM was `Running` about one minute later; `argocd app get vms-dev` then read `Synced to main` and `Healthy`.
<!-- ev: pr-sync -->

Give it a generous timeout. A VM that has to import a disk image takes minutes, not seconds, and the [Step 7](109-gitops-applicationsets-and-health-checks.md#step-7-set-the-vm-health-checks) health check reports `Progressing` throughout.

## Step 10: Keep cloud-init credentials out of Git

Plaintext passwords in Git are not acceptable. Two patterns keep them out. Option A is Sealed Secrets; Option B, in the next section, is the External Secrets Operator.

### Option A: Sealed Secrets

Sealed Secrets encrypts a `Secret` with a cluster-specific public key, so the ciphertext is safe to commit and only this cluster's controller can decrypt it.

```bash
# Install the kubeseal CLI
brew install kubeseal          # macOS

# Fetch the cluster's public certificate
kubeseal --fetch-cert \
  --controller-name=sealed-secrets-controller \
  --controller-namespace=kube-system > pub-cert.pem
```

The `controller.yaml` and the macOS arm64 `kubeseal` 0.40.0 came from the project's GitHub release (the `kubeseal` archive matched the release checksum file). Sealed Secrets v0.40.0 gave these results on the lab production cluster:
<!-- ev: sealed-secrets-measured -->

- **The release manifest did not start on OpenShift as published.** It fixes `runAsUser: 1001` and `fsGroup: 65534`. The replica set was refused: `restricted-v2` allows only the namespace's own range. Removing those two fields let the pod start under `restricted-v2`. No wider security context constraint was granted.
- The manifest installs into `kube-system`. It was installed into its own namespace instead, so `kubeseal` needs `--controller-namespace` and `--controller-name`.
- **Argo CD could not create `SealedSecret` objects until it was allowed.** The first sync failed: `sealedsecrets.bitnami.com is forbidden` for the Argo CD application controller. A `Role` and `RoleBinding` for that resource in the target namespace fixed it.
- **Order and result.** A `SealedSecret` (sync wave -1) and a `VirtualMachine` using it as `cloudInitNoCloud.secretRef` came from one Argo CD `Application`. The `Secret` was created at 09:28:13 UTC, the VM at 09:28:15, the VMI at 09:28:17. The controller reported `SealedSecret unsealed successfully`. The app was `Synced` and `Healthy`. A file written by the unsealed cloud-init was present in the guest.
- **A restart did not apply a changed secret.** After the sealed secret was changed to add an SSH key and the VM was restarted, SSH with that key was refused. After the VM was deleted and recreated from Git, SSH worked. The cause was not investigated.
- **Deleting the VM was not healed.** With `syncPolicy.automated` and no `selfHeal`, the deleted VM stayed missing (`OutOfSync`) for over 150 s. A manual sync recreated it.
<!-- ev: sealed-secrets -->

The VM was created 2 s after the `Secret` in this run, so the run does not show whether a slow controller lets the VM start before unsealing. Key rotation and restoring the sealing key on a second cluster were not run.
<!-- ev: sealed-secrets-not-tested -->

### Generate the password outside the heredoc

The example that circulates for this looks like this, and it does not do what it appears to do:

```bash
# BROKEN -- the password is not a password
oc create secret generic vm-cloudinit-creds \
  --from-literal=userData="$(base64 -w0 <<'EOF'
#cloud-config
password: $(openssl rand -base64 16)
EOF
)"
```

Quoting the delimiter (`<<'EOF'` rather than `<<EOF`) **suppresses all substitution inside the heredoc**. That is normally what you want for cloud-init, which is full of `$` characters. But it also means `$(openssl rand -base64 16)` is never executed. The 26-character string `$(openssl rand -base64 16)` becomes the account password, identically, on every VM built from this template, and it sits in your shell history and your repository in plain text.

Generate the password **outside** the heredoc, then substitute it deliberately:

```bash
PASSWORD=$(openssl rand -base64 16)
PWHASH=$(openssl passwd -6 "${PASSWORD}")   # never ship the plaintext

USERDATA=$(cat <<EOF
#cloud-config
user: cloud-user
password: ${PWHASH}
chpasswd: { expire: false }
ssh_pwauth: false
ssh_authorized_keys:
  - $(cat ~/.ssh/id_ed25519.pub)
EOF
)

oc create secret generic vm-cloudinit-creds \
  --namespace dev-vms \
  --from-literal=userData="${USERDATA}" \
  --dry-run=client -o yaml \
  | kubeseal --cert pub-cert.pem --format yaml \
  > environments/dev/secrets/vm-cloudinit-creds-sealed.yaml
```

Two things changed besides the quoting. The heredoc is now unquoted, so `${PWHASH}` and the `$(cat ...)` expand, which means any other `$` in your cloud-init needs escaping as `\$`. And the secret stores a **hash** from `openssl passwd -6`, not a plaintext password, so the sealed file is not a credential even if the sealing key is later compromised. See [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md).

There is no `base64 -w0` in the corrected version either: `--from-literal` handles the encoding, and double-encoding produces a cloud-init file the guest cannot parse.

Reference the secret from the VM, using the correct field name:

```yaml
volumes:
  - name: cloudinitdisk
    cloudInitNoCloud:
      secretRef:
        name: vm-cloudinit-creds
```

## Option B: Use the External Secrets Operator

External Secrets pulls the value at sync time, so nothing sensitive is committed at all. It suits a cluster that already runs HashiCorp Vault or a cloud secret manager. Both `external-secrets-operator` (Community) and `openshift-external-secrets-operator` (Red Hat) are available from OperatorHub on ROVS, **but they serve different API versions**, and the manifest in this section has to match the one you installed. Read the owned CRDs off the packagemanifests before you choose:

| Operator | Channels | `ExternalSecret` versions served |
|---|---|---|
| `openshift-external-secrets-operator` (Red Hat) | `stable-v1`, `stable-v1.0`, `stable-v1.1`, `stable-v1.2` | `v1` and `v1beta1` -- read off the installed CRD of `v1.2.1`; the packagemanifest lists `v1` only |
| `external-secrets-operator` (Community) | `stable`, `alpha` (v0.11.0) | `v1beta1`, `v1alpha1` -- **no `v1`** |

Table: `ExternalSecret` versions served by the two operators

```bash
oc get crd externalsecrets.external-secrets.io -o jsonpath='{.spec.versions[*].name}'
```

The `ExternalSecret` manifest uses `v1`, which is the current upstream version and one the Red Hat operator serves. On the Community operator, change it to `v1beta1`. The fields used here (`refreshInterval`, `secretStoreRef`, `target.creationPolicy`, `data[].secretKey`, `data[].remoteRef`) are unchanged between the two.

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: vm-cloudinit-creds
  namespace: dev-vms
spec:
  refreshInterval: 1h
  secretStoreRef:
    name: vault-backend
    kind: ClusterSecretStore
  target:
    name: vm-cloudinit-creds
    creationPolicy: Owner
  data:
    - secretKey: userData
      remoteRef:
        key: secret/vm-fleet/dev/cloudinit
        property: userData
```

The run used the Red Hat operator, with a stand-in backend.
<!-- ev: not-tested-eso -->

`openshift-external-secrets-operator.v1.2.1` was installed from `redhat-operators`, channel `stable-v1`, into its own namespace with an `OperatorGroup` (it supports `AllNamespaces` only). **The operator pod alone did not start External Secrets.** The operand (three pods in `external-secrets`) appeared only after an `ExternalSecretsConfig` named `cluster` was created, and then reported `Ready=True`.

A Git repository held a `SecretStore`, the `ExternalSecret` manifest and a `VirtualMachine` whose `cloudInitNoCloud.secretRef` named the target secret. The sync waves were `-2` for the store and `-1` for the `ExternalSecret`. One Argo CD `Application` with automated sync applied them:
<!-- ev: external-secrets -->

| Object | Created (UTC) |
|---|---|
| `SecretStore` | 07:17:25 |
| `ExternalSecret` and its `Secret` | 07:17:29 |
| `VirtualMachine` | 07:17:33 |

Table: Creation times of the objects in the External Secrets run

The `ExternalSecret` reported `SecretSynced`, the application was `Synced` and `Healthy`, and the VM was `Running`. Inside the guest, a file written by the user data that came from the `Secret` was present. The namespace needed the label `argocd.argoproj.io/managed-by=openshift-gitops` so that Argo CD could create VMs there (see [Step 4](54-gitops-for-vms.md#step-4-create-the-argocd-application)).

**The backend was the operator's `fake` provider, with the value held in the `SecretStore` itself.** That shows the path from `ExternalSecret` to `Secret` to VM under Argo CD. It does not test Vault or any cloud secret manager. One run.

### Order the secret before the VM

ArgoCD applies resources in a defined order and a `Secret` sorts before a `VirtualMachine`, so the common case works. A sync wave makes the order explicit rather than incidental, which matters more for External Secrets because the operator needs a moment to fetch the value:

```yaml
metadata:
  annotations:
    argocd.argoproj.io/sync-wave: "-1"   # on the ExternalSecret or Secret
```

A VM whose cloud-init secret is missing does **not** boot. KubeVirt mounts the referenced secret into `virt-launcher` as an ordinary pod volume with `Optional` unset, so it defaults to `false`, kubelet cannot complete the mount, and the pod sits in `ContainerCreating`:

```
MountVolume.SetUp failed for volume "cloudinitdisk-udata":
  secret "vm-cloudinit-creds" not found
```

([`pkg/virt-controller/services/rendervolumes.go`](https://github.com/kubevirt/kubevirt/blob/main/pkg/virt-controller/services/rendervolumes.go), `handleCloudInitNoCloud`. The same is true of `cloudInitConfigDrive`.)

The failure is visible, but the VMI never reaches `Running`, so with the [Step 7](109-gitops-applicationsets-and-health-checks.md#step-7-set-the-vm-health-checks) health checks it reports `Progressing`, not `Degraded`. It can spin for a long time before anyone looks.

## Summary

The VMware column is an approximate mapping for orientation, not an IBM statement.

| Concept | ArgoCD / GitOps | VMware equivalent |
|---|---|---|
| Source of truth | Git repository | vRA blueprint library |
| Change approval | Pull request review | Change request ticket |
| Deployment engine | ArgoCD `Application` | vRA deployment |
| Fleet templating | `ApplicationSet` | vRA blueprint with inputs |
| Drift correction | `selfHeal: true` | Desired-state enforcement |
| Multi-environment promotion | Branch or Kustomize overlay | vRA environment tiers |
| Resource scoping | `AppProject` whitelists | vRA entitlements |
| Secrets | Sealed Secrets or External Secrets | vRA property encryption |
| VM health visibility | Custom Lua health checks | vCenter VM status column |

Table: ArgoCD and GitOps concepts with approximate VMware counterparts

## Where these come from

- [KubeVirt `rendervolumes.go`](https://github.com/kubevirt/kubevirt/blob/main/pkg/virt-controller/services/rendervolumes.go): how a missing cloud-init secret blocks the pod.

## Next steps

- [30 -- Create your first VM on ROVS with the console and oc](30-your-first-vm.md): the manifest structure everything here templates.
- [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md): why the storage class in every manifest above is the virtualization one.
- [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md): what goes in the secret the VM references.
- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md): `prune: true` is not a safety net.
- [49 -- Allocate ROVS worker costs to teams with chargeback queries](49-cost-management.md): the label schema this tutorial applies by construction, and the admission policy that enforces it.
- [51 -- Control VM access and tenant isolation on ROVS with RBAC](51-rbac-and-multitenancy.md): who is allowed to merge the pull request, and what ArgoCD can do on their behalf.
