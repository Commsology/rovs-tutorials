# Back up the RackWare RMM to Object Storage with OADP on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="Run by this series' RackWare proof of concept on rovs-test-cluster. Part 1 (build the RMM) run 18-19 September 2026, licence in use by 20 September. Part 2: OADP backup run 19 September 2026 and its record read back from the cluster on 27 September; a VirtualMachineSnapshot of the RMM was taken. NOT run: any restore (same cluster or another cluster), the snapshot rollback, and rwadm backup/restore. Part 3 (second sync node) run 23-25 September 2026." -->
<!-- style: v1 danger=2 reason="answering No to installer question 5 or 9 makes a later recovery fail; an enabled node breaks passthrough direct syncs and strands the target" -->

Back up the RackWare RMM virtual machine on ROVS with OADP into IBM Cloud Object Storage. The backup was run and completed in 11 min 41 s with an empty pool.

By the end of this page you have a copy of the RMM virtual machine. A `VirtualMachineSnapshot` is meant as a quick undo on the same cluster. An OADP backup in IBM Cloud Object Storage is meant to be restorable on the same cluster or on another one.

The restore steps are on [87 -- Restore the RackWare RMM from an OADP backup on ROVS](87-restore-the-rackware-rmm.md). <!-- ev: no-restores -->

![Diagram: the RackWare RMM VM in the namespace rackware-spike is backed up by OADP, whose node agent writes the disk data to an Object Storage bucket; a VirtualMachineSnapshot is the same-cluster alternative.](images/86/oadp-backup-flow.drawio.svg)

[Download the diagram](images/86/oadp-backup-flow.drawio.svg) to edit it in draw.io.

The diagram shows the ROVS cluster and IBM Cloud Object Storage. In the namespace `rackware-spike`, the VM `rackware-rmm` has two disks: `rackware-rmm-root` (70 GiB) and `rackware-rmm-zfs` (500 GiB). In the namespace `openshift-adp`, the `DataProtectionApplication` `dpa-rackware` runs Velero with the plugins `aws`, `csi` and `kubevirt`. The node agent (kopia), one per worker, copies the disk data into the bucket `rackware-rovs-poc-backup` in `eu-de`, with the prefix `velero`, through the `s3.direct` endpoint. A dashed `VirtualMachineSnapshot` is the quick undo on the same cluster. Its rollback was not run.

## Terms used in this tutorial

- **RMM** (RackWare Management Module): the RackWare server that this series builds as a virtual machine on a ROVS cluster.
- **OADP**: Red Hat's backup operator for OpenShift, built on Velero. Its objects are in the `velero.io` API group.
- **`VirtualMachineSnapshot`**: a snapshot of the RMM virtual machine, meant as a quick undo on the same cluster.
- **`snapshotMoveData`**: the backup setting meant to make the backup portable (step 8).
- **`nodeAgent`**: the OADP component that copies the disk data into the bucket (step 4).

## Before you start

The previous page, [85 -- Install RackWare on the RMM and apply a licence](85-rackware-rmm-install-and-licence.md), leaves you with RackWare installed on the RMM and a licence applied. Take the backup on this page **before** the licence is applied: after the install steps of that page and before its [Get a licence](85-rackware-rmm-install-and-licence.md#get-a-licence) section.

This page also needs:

- An RMM built and running.
- `oc` logged in to the cluster that runs the RMM. Confirm the cluster before every write.
- `ibmcloud` logged in, with the resource group `Default`.
- `.env` holds the object storage keys listed in step 1.

## Choose the method

Use the snapshot for a quick undo. Use the OADP backup to move the machine. [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) covers both for ordinary machines.

| Method | Restore on the same cluster | Restore on another cluster | Time to take |
|---|---|---|---|
| `VirtualMachineSnapshot` | Designed for it | **No** | Not timed |
| OADP backup into object storage | Designed for it | Designed for it; restored onto the DR cluster (see [87 -- Restore the RackWare RMM from an OADP backup on ROVS](87-restore-the-rackware-rmm.md)) | 11 min 41 s with no images on the RMM |

Table: The two methods, what was run for each and how long the backup took

<!-- ev: method-states -->

### The RackWare licence

**The RackWare licence is generated from the machine it runs on.** An OADP restore of the RMM onto the DR cluster (same account and region, new address and MAC) kept the licence valid, with the same licence file and no `rwadm relicense`, on RMM 7.7.4.19. After each boot the licence showed `Temporarily disabled (Reason: NTP Error ...)` until RackWare was restarted. RackWare's 7.7 guides do not say either way. <!-- ev: licence-restore -->

The licence also expires if the RMM is powered off for more than 8 days. Do not leave the machine stopped for longer while you restore it.

## Values

```sh
RMM=192.168.200.10
NS=rackware-spike                     # the RMM's namespace
VM=rackware-rmm                       # the RMM virtual machine
BUCKET=rackware-rovs-poc-backup
BACKUP=rackware-spike-post-install    # the OADP backup
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }   # run on the RMM
```

The commands in the steps use these names written out in full.

## Set up OADP and the bucket

You do this once. The steps run in order.

### Step 1: Create the object storage

```sh
# a new instance, named for this project
echo "1" | ibmcloud resource service-instance-create cos-rackware-rovs-poc \
    cloud-object-storage standard global -g Default

# S3-style keys, which OADP needs
ibmcloud resource service-key-create cos-rackware-rovs-poc-hmac Writer \
    --instance-name cos-rackware-rovs-poc --parameters '{"HMAC":true}'

# the bucket
CRN=$(ibmcloud resource service-instance cos-rackware-rovs-poc --output json \
    | python3 -c "import sys,json;d=json.load(sys.stdin);d=d[0] if isinstance(d,list) else d;print(d['crn'])")
ibmcloud cos config crn --crn "$CRN"
ibmcloud cos config region --region eu-de
ibmcloud cos bucket-create --bucket rackware-rovs-poc-backup --class smart --region eu-de
```

The instance create command asks which deployment to use. `echo "1"` selects the first one offered.

Put the results in `.env`:

| Key | Value |
|---|---|
| `COS_BUCKET` | `rackware-rovs-poc-backup` |
| `COS_REGION` | `eu-de` |
| `COS_ENDPOINT` | `s3.direct.eu-de.cloud-object-storage.appdomain.cloud` |
| `COS_ACCESS_KEY_ID` | in `.env` |
| `COS_SECRET_ACCESS_KEY` | in `.env` |

Table: The object storage values for `.env`

The `s3.direct.` endpoint keeps the traffic inside IBM Cloud. If a cluster cannot reach it, remove `direct.` from the name.

**Expect:** the bucket create command reports the bucket.
<!-- ev: steps-built -->

### Step 2: Install the OADP operator

```sh
oc apply -f - <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: openshift-adp
---
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata:
  name: redhat-oadp-operator-group
  namespace: openshift-adp
spec:
  targetNamespaces:
  - openshift-adp
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: redhat-oadp-operator
  namespace: openshift-adp
spec:
  channel: stable
  name: redhat-oadp-operator
  source: redhat-operators
  sourceNamespace: openshift-marketplace
  installPlanApproval: Automatic
EOF
```

**Wait for the controller, not for the word "Succeeded" in a list.** Other operators on the cluster already show that word.

```sh
oc rollout status deploy/openshift-adp-controller-manager -n openshift-adp
```

**Expect:** the rollout reports that it completed. OADP 1.5.8 was installed.

### Step 3: Load the credentials

OADP reads an AWS-style credentials file. Write the file, load it, then remove it:

```sh
set -a && . ./.env && set +a
umask 077
printf '[default]\naws_access_key_id=%s\naws_secret_access_key=%s\n' \
    "$COS_ACCESS_KEY_ID" "$COS_SECRET_ACCESS_KEY" > /tmp/cos-credentials
oc create secret generic cloud-credentials -n openshift-adp \
    --from-file=cloud=/tmp/cos-credentials
rm -f /tmp/cos-credentials
```

**Expect:** `secret/cloud-credentials created`, and no copy of the keys left in `/tmp`.

### Step 4: Point OADP at the bucket

```sh
oc apply -f - <<'EOF'
apiVersion: oadp.openshift.io/v1alpha1
kind: DataProtectionApplication
metadata:
  name: dpa-rackware
  namespace: openshift-adp
spec:
  configuration:
    velero:
      defaultPlugins:
      - aws
      - csi
      - kubevirt
    nodeAgent:
      enable: true
      uploaderType: kopia
  backupLocations:
  - velero:
      provider: aws
      default: true
      credential:
        name: cloud-credentials
        key: cloud
      objectStorage:
        bucket: rackware-rovs-poc-backup
        prefix: velero
      config:
        region: eu-de
        s3Url: https://s3.direct.eu-de.cloud-object-storage.appdomain.cloud
        s3ForcePathStyle: "true"
        profile: default
EOF
```

- The `kubevirt` plugin understands virtual machines, not only pods and disks.
- The `csi` plugin takes the disk snapshots.
- **`nodeAgent` copies the disk data into the bucket.** Without it, no disk data leaves the cluster.

OADP names the backup location after the application: `dpa-rackware-1`. Step 8 uses that name.

### Step 5: Check that OADP can reach the bucket

```sh
oc get backupstoragelocation -n openshift-adp     # want PHASE Available
oc get pods -n openshift-adp                      # want velero plus one node-agent per worker
```

**Expect:** `PHASE Available`, one `velero` pod, and one `node-agent` pod on each worker.
<!-- ev: step5-output -->

## Take a copy

### Step 6: Take a snapshot for a quick undo

Take the snapshot:

```sh
oc apply -f - <<'EOF'
apiVersion: snapshot.kubevirt.io/v1beta1
kind: VirtualMachineSnapshot
metadata:
  name: rackware-rmm-before-nic-test
  namespace: rackware-spike
spec:
  source:
    apiGroup: kubevirt.io
    kind: VirtualMachine
    name: rackware-rmm
  failureDeadline: 30m
EOF
```

```sh
oc get vmsnapshot rackware-rmm-before-nic-test -n rackware-spike
```

**Expect:** `READYTOUSE true`. Do not continue until it says so.

**A snapshot stays on this cluster.** It cannot be restored on another one.
<!-- ev: snapshots -->

### Step 7: Make the machine small before the backup

The backup reads every block of every disk. Remove anything large that you can download again. The installer alone is 11.5 GB:

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 "rm -f /root/rackware-v*.sh"
```

**Expect:** no output.

### Step 8: Take the OADP backup

```sh
oc apply -f - <<'EOF'
apiVersion: velero.io/v1
kind: Backup
metadata:
  name: rackware-spike-post-install
  namespace: openshift-adp
  labels:
    velero.io/storage-location: dpa-rackware-1
spec:
  includedNamespaces:
  - rackware-spike
  snapshotMoveData: true
  defaultVolumesToFsBackup: false
  storageLocation: dpa-rackware-1
  ttl: 2160h0m0s
EOF
```

**`snapshotMoveData: true` is the setting meant to make the backup portable.** A backup made with `snapshotMoveData: true` restored on a second cluster, on OADP with RMM 7.7.4.19. Red Hat describes the setting as the way to "move Container Storage Interface (CSI) volume snapshots to remote object storage and restore stateful applications after cluster failures" ([Red Hat OADP 4.21: about the Data Mover](https://github.com/openshift/openshift-docs/blob/enterprise-4.21/modules/oadp-about-data-mover.adoc)).
<!-- ev: snapshotmovedata -->

`ttl: 2160h` keeps the backup for 90 days.

The backup takes the whole namespace `rackware-spike`. The namespace also held source machines, so they are in the backup too.

### Step 9: Watch the backup

Use the full resource name. Plain `oc get backup` resolves to a different OpenShift resource and returns "not found".

```sh
oc get backups.velero.io -n openshift-adp
oc get datauploads -n openshift-adp \
    -o custom-columns='NAME:.metadata.name,PHASE:.status.phase,DONE:.status.progress.bytesDone,TOTAL:.status.progress.totalBytes'
```

**Expect** the phases in this order: `InProgress`, `WaitingForPluginOperations`, `Completed`. The middle phase copies the disks, and it is the long one.

The backup reads **every block of every disk**, empty blocks included: 70 GB plus 500 GB, so 570 GB. Empty blocks are compressed before upload, so the bucket holds much less than that.

`rackware-spike-post-install` reached `Completed` in 11 min 41 s, with 65 of 65 items.
<!-- ev: backup-record -->

## What the backup recorded

The record of the backup:

| What | Result |
|---|---|
| Backup phase | `Completed`, 65 of 65 items, no errors |
| Start to finish | **11 min 41 s** |
| Boot disk (`rackware-rmm-root`, 70 GiB) | Moved to object storage in 10 min 48 s |
| ZFS disk (`rackware-rmm-zfs`, 500 GiB) | Moved to object storage in 11 min 06 s |
| Retention | 90 days |

Table: The backup of the RMM

<!-- ev: backup-record -->

Both disks copied at the same time. The ZFS disk held no images yet: the backup was taken after the install, before the licence.

A full pool changes the time a great deal. With 405 GB of images on a 1.65 TB images disk, on RMM 7.7.4.19, the backup took 1 h 10 min 54 s (second attempt, once most data was already in the object-storage repository) and, from the DR cluster, 5 h 59 min 6 s. OADP's default `itemOperationTimeout` of 4 h stopped the first attempt at 4 h 00 min; set `itemOperationTimeout: 12h`.
<!-- ev: full-pool-times -->

## Where these come from

- [Red Hat OADP 4.21: about the Data Mover](https://github.com/openshift/openshift-docs/blob/enterprise-4.21/modules/oadp-about-data-mover.adoc)
<!-- ev: series-level-sources -->

## Next steps

- [87 -- Restore the RackWare RMM from an OADP backup on ROVS](87-restore-the-rackware-rmm.md) -- the restore steps for this backup, on another cluster.
- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- uses this RMM to fail machines over to a second cluster and back.
- [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md) -- Warm and Hot targets, Pilot Light with the RMM inside the cluster, and recovery points.
- [69 -- Prepare a Windows source for RackWare RMM on ROVS](69-rackware-dr-windows-sources-and-testing-a-dr-copy.md) -- protecting Windows machines, and testing a DR copy.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what these results mean for a DR design, and what it costs.
- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) -- OADP and snapshots for ordinary virtual machines.
