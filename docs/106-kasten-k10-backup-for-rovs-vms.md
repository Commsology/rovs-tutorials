# Back up ROVS VMs with Veeam Kasten K10 and IBM COS
<!-- evidence: executed cluster=rovs-prod date=2026-09-17 -->
<!-- ev: page-review-2026-11-03 -->
<!-- style: v1 danger=3 reason="a snapshot taken while the VM runs cannot be restored; a file-system backup of a ROVS VM completes with an empty disk; a Kasten export to object storage fails after the local backup succeeds, leaving no off-cluster copy" -->

Install Veeam Kasten K10 on a ROVS cluster, export backups to IBM Cloud Object Storage, restore a VM, and avoid the licence, dashboard and catalogue traps.

By the end of this page you have Kasten K10 installed on a ROVS cluster, exporting to IBM Cloud Object Storage, and a VM backed up and restored from that export.

![Diagram: a Kasten policy freezes the VM, takes a CSI snapshot, unfreezes it and exports to Object Storage; a restore after a deleted namespace needs the RestorePoint recreated.](images/106/kasten-backup-restore.drawio.svg)

[Download the diagram](images/106/kasten-backup-restore.drawio.svg) to edit it in draw.io.

The diagram has two rows. In the first row, the policy `daily-vm-backup` in the namespace `kasten-io` freezes the VM's file systems through the QEMU guest agent, takes a CSI snapshot and unfreezes the VM. A failsafe timeout unfreezes it if the unfreeze fails. The export then goes through the profile `cos-export-profile` to IBM Cloud Object Storage. A dashed box notes that a block-mode disk exports only if the StorageClass has the annotation `k10.kasten.io/sc-supports-block-mode-exports=true`. Without it the export fails after the local backup succeeds. In the second row, after the namespace is deleted, the cluster-scoped `RestorePointContent` survives. You recreate the namespaced `RestorePoint`, pointing at that content. The `RestoreAction` is then validated against it.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **CSI** (Container Storage Interface): the mechanism behind VolumeSnapshots. VM snapshots use the CSI VolumeSnapshot mechanism.
- **QEMU guest agent**: the agent running inside a VM. The backups use it to freeze the guest's file systems.
- **Kasten K10**: Veeam Kasten, formerly Kasten K10, an enterprise Kubernetes backup platform.
- **COS**: IBM Cloud Object Storage, the bucket that OADP and Kasten write backups to.
- **OADP** (OpenShift API for Data Protection): Red Hat's backup component for OpenShift, based on the Velero open-source project. It provides namespace-level backup and restore of Kubernetes resources and persistent volumes.

## Where these come from

IBM statements on this page come from IBM's Kasten tutorial.

Veeam and Kasten statements are cited inline where they appear, because they are not IBM or
Red Hat pages and this page quotes several of them against each other.

## Kasten K10

Veeam Kasten (formerly Kasten K10) is an enterprise Kubernetes backup platform, and **IBM's published guidance for backing up VMs on this platform**. IBM provides a full install-and-use tutorial in the Virtualization Solutions documentation at `cloud.ibm.com/docs/virtualization-solutions`.

Roughly equivalent to Veeam Backup & Replication for VMs on ROVS (an approximate mapping for orientation, not an IBM statement).

### What ran end to end

Kasten **9.0.5** was installed on a ROVS cluster, given IBM Cloud Object Storage as an export target, and driven through a full round trip: policy, backup, export, **namespace destroyed**, restore, and the restored disk's contents checked against a token written into the guest before the backup. The token matched.
<!-- ev: kasten-end-to-end -->

| Step | Time |
|---|---|
| Operator install to `Succeeded` | under 2 minutes |
| Kasten itself, 21 pods running | about 90 seconds |
| Backup of one 30 GiB Fedora VM | **25 seconds** |
| Restore, after the namespace was deleted | **under 2 minutes** |

Table: Kasten 9.0.5 round trip times

The sections on licensing, the dashboard, the catalogue, the pre-flight checker and export describe the problems met on the way. Three of them stop the procedure, and none is in IBM's tutorial.

## Kasten licensing

### The free licence is counted in worker nodes, not VMs

Nothing in Kasten's licensing counts VMs. [Veeam's licensing policy](https://www.veeam.com/licensing-policy.html) defines the unit as "One (1) license unit is consumed for each **worker node** as reported by the Kasten API". The number of VMs you protect is irrelevant to whether you are licensed.

The dashboard shows it on a three-worker ROVS cluster:

![Kasten's Licenses page: Node Count 3, License Summary 5 installed with 3 consumed and 2
available, 0 compliance violations. Under the summary, two licences -- starter-license, type starter, node
limit 5, expiring in 26768 days; and trialstarter-license, type trial, node limit 500, expiring
in 59 days.](images/43/kasten-licenses.jpg)

Two licences ship, not one:

| Licence | Type | Node limit | Expires |
|---|---|---|---|
| `starter-license` | `starter` | **5** | 26768 days -- about 73 years |
| `trialstarter-license` | `trial` | **500** | **59 days** |

Table: The two licences that ship with Kasten

That gives a large trial for the first two months and five worker nodes for ever after it lapses. The page showed `Nodes require license: 3`, `Licenses consumed: 3`, `Violations: 0`.

ROKS hides the control plane, so `oc get nodes` returns workers only and the number you see is the number that counts.

The free licence is fully featured, not a cut-down build. What you give up is Veeam support, not function.

### The licence secret gives a different node limit from the product

The obvious CLI shortcut reads the licence from its secret:

```bash
oc get secret k10-license -n kasten-io -o go-template='{{index .data "license"}}' | base64 --decode
```

```yaml
customerName: starter-license
dateEnd: '2100-01-01T00:00:00.000Z'
restrictions:
  nodes: '10'          # <- the product reports 5, not 10
```

The secret says 10. The dashboard says 5, and the dashboard is what enforces. The `starter` licence's limit is 5, matching Kasten's documentation.

Kasten's docs describe the trial as "50 worker nodes in the first 30 days". The licence installed on the cluster used is 500 nodes for 60 days. Read your own cluster rather than either number.

### Whether the free licence is allowed in production: the sources disagree

- **IBM's tutorial:** the free licence "allows **nonproduction use** without support for up to five worker nodes. This license is good for proof-of-concept work."
- **[Veeam's licensing policy](https://www.veeam.com/licensing-policy.html), clause 1.17.2:** Free and Community Edition licences "**can be used in your own production environment** and only by you", but not to provide services to third parties or to process third-party data.
- **Veeam's product page:** "intended for evaluation or for use in smaller or **non-production** clusters."

Veeam's licensing policy is the document that governs the licence; IBM is a third party describing it. The sources disagree, so this page does not say which applies. Get the position in writing before you plan production use on the free licence.

## Open the Kasten dashboard

The dashboard asks you to accept a licence agreement and identify yourself. The CLI does not.

"No registration needed" is true of the API and false of the UI. The install, policy, backup, export to object storage, namespace deletion, restore and disk-read steps never show a licence agreement. The first time you open the dashboard, it stops you:

![Veeam Kasten's first-run screen: "Welcome to Veeam Kasten. Please review and accept the end
user license agreement before continuing", with the EULA text and required Email Address and
Company fields.](images/43/kasten-eula-gate.jpg)

The Email Address and Company fields are required, not optional. Someone has to accept a licence agreement on behalf of your organisation, which is a decision rather than a click.

After that, the dashboard asks for a bearer token, because this install enables `tokenAuth`:

![Kasten's Sign In page asking for a Kubernetes bearer token, noting the token must map to a user
or Service Account bound to cluster-admin.](images/43/kasten-signin-token.jpg)

Kasten already creates a service account with that binding, so you do not need to grant anything new:

```bash
oc create token dashboardbff-svc -n kasten-io --duration=2h
```

Once past both gates, the dashboard leads with **Virtual Machines as a first-class item** in the navigation, which goes with the VM-based policy direction described under [Choose a policy selector](#choose-a-policy-selector):

![The Kasten cluster dashboard showing 72 applications discovered, 0 policies, 60.7 GiB of backup
data, and Virtual Machines in the left-hand navigation.](images/43/kasten-dashboard.jpg)

## Install Kasten from the right catalogue

`k10-kasten-operator-rhmp` is offered by **both** `certified-operators` and `redhat-marketplace`, at different versions. On the same cluster, the same day, the catalogues showed:

```
certified-operators  -> k10-kasten-operator-rhmp.v9.0.5
redhat-marketplace   -> k10-kasten-operator-rhmp.v8.5.8
```

Subscribe without naming the catalogue and you may silently get the older one. Name it:

```yaml
spec:
  channel: stable
  name: k10-kasten-operator-rhmp
  source: certified-operators          # <- not redhat-marketplace
  sourceNamespace: openshift-marketplace
```

IBM's tutorial is written against 8.5.1. The current certified build is 9.0.5, so IBM's screenshots and step names will not match what you see.

## Run the pre-flight checker

Veeam ships a checker and both vendors tell you to run it first. Two things are missing from IBM's tutorial.

`helm repo add` alone is not enough. Without `helm repo update` the primer cannot read the chart index and fails with *"K10 version derived from the Helm repo () does not meet the minimum requirements"*, which reads like a version problem and is actually a missing cache.

```bash
helm repo add kasten https://charts.kasten.io/
helm repo update kasten          # <- REQUIRED, and easy to miss
curl -s https://docs.kasten.io/downloads/9.0.5/tools/k10_primer.sh | bash
```

Your VolumeSnapshotClasses need an annotation, or the checker fails. This is the real prerequisite, and it is per storage provisioner:

```
At least 1 VolumeSnapshotClass needs the k10.kasten.io/is-snapshot-class annotation
set to true.  -  Error
```

```bash
oc annotate volumesnapshotclass ocs-storagecluster-rbdplugin-snapclass \
  k10.kasten.io/is-snapshot-class=true --overwrite
```

The primer leaves a file behind in your working directory. It writes `k10primer.yaml` -- the `ServiceAccount` and `ClusterRoleBinding` it uses -- next to wherever you ran it, and does not clean it up. It deletes the cluster objects but not the file. Run it somewhere disposable, or remember to delete it, especially if your working directory is a git repository.

IBM's documented primer bug did not reproduce. IBM warns that "a bug exists in the validation tool where it fails if the StorageClass name is too long" ([IBM: Backing up OpenShift Virtualization VMs by using Veeam Kasten](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-backup)) and gives a clone-under-a-shorter-name workaround. On 9.0.5 the 42-character `ocs-storagecluster-ceph-rbd-virtualization` returned **`Valid Storage Class - OK`**. Treat IBM's workaround as no longer needed unless your own run says otherwise.

## Export to object storage and restore

!!! danger "Backup succeeds; **export to object storage fails** on a VM disk until you annotate the class"
    This is the one that will catch you, because the backup goes green first. A ROVS VM's disk is `volumeMode: Block`. The local snapshot backup completes. The export to object storage then fails:

    ```
    volume's storage class does not support block mode export
    ```

    The fix is an annotation on the **StorageClass**, not on the policy:

    ```bash
    oc annotate storageclass ocs-storagecluster-ceph-rbd-virtualization \
      k10.kasten.io/sc-supports-block-mode-exports=true --overwrite
    ```

The same policy re-run after the annotation exported successfully, and 69 objects appeared in the bucket.

The export fails loudly. [OADP in the same situation](105-oadp-backup-for-rovs-vms.md#oadp-openshift-api-for-data-protection) reports `Completed` and silently restores a blank disk, while Kasten refuses and tells you why.

!!! warning "Restoring into a namespace you deleted needs one extra object"
    The `RestorePointContent` is cluster-scoped and survives the namespace. The `RestorePoint` is namespaced and does not. A `RestoreAction` is validated against the **namespaced** one, so after a real disaster you get:

    ```
    error when creating "STDIN": restorepoints.apps.kio.kasten.io "..." not found
    ```

    Recreate the namespace, then recreate a `RestorePoint` pointing at the surviving content, and then restore:

    ```yaml
    apiVersion: apps.kio.kasten.io/v1alpha1
    kind: RestorePoint
    metadata:
      name: <same-name-as-the-restorepointcontent>
      namespace: <your-namespace>
    spec:
      restorePointContentRef:
        apiVersion: apps.kio.kasten.io/v1alpha1
        kind: RestorePointContent
        name: <the-restorepointcontent>
    ```

    Find the surviving content with `oc get restorepointcontents.apps.kio.kasten.io`. **Practise this before you need it** -- the failure only appears once the namespace is genuinely gone.

## Kasten capabilities and policies

### Key capabilities

- **Application-centric discovery** -- K10 automatically discovers all resources in a namespace (VMs, PVCs, ConfigMaps, Secrets, Services) and treats them as a single application.
- **Policy-driven** -- Define backup policies with schedules, retention rules, and export targets.
- **VM-aware** -- K10 understands KubeVirt VirtualMachine resources and can freeze/unfreeze the guest filesystem for application-consistent snapshots.
- **Dashboard** -- Web-based UI for managing backups, restores, and compliance.

### VM freeze support

For application-consistent backups, K10 can freeze the VM's filesystems before taking a snapshot. This uses the QEMU guest agent (which must be installed in the VM). Enable freeze support with an annotation on the VM:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: my-vm
  annotations:
    k10.kasten.io/freezeVM: "true"
spec:
  # ...
```

The freeze process:

1. K10 sends a freeze command to the QEMU guest agent.
2. The guest agent flushes filesystem buffers and freezes all mounted filesystems.
3. K10 takes a CSI VolumeSnapshot.
4. K10 sends an unfreeze command to the guest agent.
5. If the unfreeze command fails or times out, a failsafe timeout unfreezes the filesystem automatically to prevent the VM from hanging.

Roughly equivalent to how Veeam uses VMware Tools to quiesce the guest, with VSS on Windows and a filesystem sync on Linux, before taking a snapshot (an approximate mapping for orientation, not an IBM statement).

### Create a backup policy

Backup policies are created through the K10 dashboard or via Kubernetes resources:

```yaml
apiVersion: config.kio.kasten.io/v1alpha1
kind: Policy
metadata:
  name: daily-vm-backup
  namespace: kasten-io
spec:
  frequency: "@daily"
  retention:
    daily: 7
    weekly: 4
    monthly: 12
  selector:
    matchLabels:
      k10.kasten.io/appNamespace: my-namespace
  actions:
    - action: backup
    - action: export
      exportParameters:
        frequency: "@daily"
        profile:
          name: cos-export-profile
          namespace: kasten-io
```

This policy:

- Runs daily
- Keeps 7 daily, 4 weekly, and 12 monthly restore points
- Exports backups to an IBM Cloud Object Storage bucket

The policy in this section was captured from a working run. Two things are worth copying exactly: the export profile must already validate (`oc get profile <name> -n kasten-io -o jsonpath='{.status.validation}'` returns `Success`), and the storage class must carry the block-mode annotation from [Export to object storage and restore](#export-to-object-storage-and-restore) or the `export` action fails while `backup` succeeds.

### Run a policy on demand

You do not have to wait for the schedule. Run a policy on demand with `RunAction`, and use `oc create` not `oc apply`:

```yaml
apiVersion: actions.kio.kasten.io/v1alpha1
kind: RunAction
metadata:
  generateName: run-my-policy-      # generateName, so there is no fixed name
  namespace: kasten-io
spec:
  subject:
    apiVersion: config.kio.kasten.io/v1alpha1
    kind: Policy
    name: daily-vm-backup
    namespace: kasten-io
```

`oc apply` silently does nothing useful with `generateName` -- apply needs a name to match on, so it reports success and creates no action at all. Use `oc create -f -`.

Watch the action with the right column, too: `oc get backupactions.actions.kio.kasten.io -A` puts the namespace first, so read `.status.state` explicitly rather than counting columns.

### Choose a policy selector

The `matchLabels: k10.kasten.io/appNamespace` shape in the policy example selects a whole namespace, and it is what IBM's tutorial shows. **Veeam's current guidance for virtual machines is VM-based policies** -- selecting the VMs themselves rather than everything in a namespace -- so that a VM's protection follows the VM rather than wherever it happens to live.

The namespace shape still works and is what the end-to-end run used. If you are designing new policies, read Veeam's current VM protection guidance first rather than inheriting the shape from a tutorial pinned to 8.5.1.

### Application-aware backups

K10 supports application-aware backups using **Kanister blueprints**. For databases running inside VMs, you can define pre-snapshot and post-snapshot actions (for example, running `pg_dump` before a PostgreSQL snapshot). No Kanister blueprint was run for this chapter.

Roughly equivalent to Veeam's application-aware processing, but more flexible -- Kanister blueprints can run arbitrary pre/post scripts, not just VSS (an approximate mapping for orientation, not an IBM statement).

## Next steps

- [107 -- Back up ROVS VMs with IBM Cloud Backup and Recovery](107-ibm-cloud-backup-and-recovery-for-rovs-vms.md) -- IBM's managed backup service, run on a ROVS cluster.
