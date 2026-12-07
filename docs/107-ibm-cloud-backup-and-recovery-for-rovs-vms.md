# Back up ROVS VMs with IBM Cloud Backup and Recovery
<!-- evidence: executed cluster=rovs-prod date=2026-09-17 -->
<!-- ev: page-review-gaps-2026-11-03 -->
<!-- style: v1 danger=3 reason="a snapshot taken while the VM runs cannot be restored; a file-system backup of a ROVS VM completes with an empty disk; a Kasten export to object storage fails after the local backup succeeds, leaving no off-cluster copy" -->

Connect a ROVS cluster to IBM Cloud Backup and Recovery, back up and restore VMs, including VPC File disks, and see where restores and removal failed.

By the end of this page you have a ROVS cluster connected to IBM Cloud Backup and Recovery, and a VM backed up and restored, with the failures met on the way.

![Diagram: the data source connector, Velero and the data mover run in the ROVS cluster and connect out to the backup-recovery service instance in eu-de; a restore goes to a new namespace, the original namespace or a second cluster.](images/107/brs-backup.drawio.svg)

[Download the diagram](images/107/brs-backup.drawio.svg) to edit it in draw.io.

The diagram shows what runs in the ROVS cluster and what it connects to. The data source connector is a StatefulSet in the namespace `ibm-brs-data-source-connector`, installed with Helm. It connects out to the `backup-recovery` service instance, on the Premium plan in `eu-de`, over the IBM private network. Velero runs in the namespace `brs-backup-agent-<guid>`. It is Red Hat's OADP Velero, rebuilt by IBM, with the KubeVirt plug-in. It saves the VM definition and takes a CSI snapshot of each disk of a VM, whose disks are on `ocs-storagecluster-ceph-rbd-virtualization` and whose file systems the QEMU guest agent freezes. The data mover is a DaemonSet with one pod per worker. It reads the snapshot and sends the data to IBM. A restore goes to a new namespace, `<namespace>-restored`, in about five minutes, or to the original namespace, after you delete the VM and its PVCs, or to a second cluster, which has its own connection, connector and `cluster-admin` service account, in about five minutes.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **ODF** (OpenShift Data Foundation): the storage that runs on local NVMe in your workers. On ROVS with ODF, VM disks are on `ocs-storagecluster-ceph-rbd-virtualization`.
- **VPC File**: File Storage for VPC. A cluster can be built with it instead of ODF.
- **CSI** (Container Storage Interface): the mechanism behind VolumeSnapshots. VM snapshots use the CSI VolumeSnapshot mechanism.
- **QEMU guest agent**: the agent running inside a VM. The backups use it to freeze the guest's file systems.
- **OADP** (OpenShift API for Data Protection): Red Hat's backup component for OpenShift, based on the Velero open-source project. It provides namespace-level backup and restore of Kubernetes resources and persistent volumes.
- **Velero**: the open-source backup project that OADP is based on. IBM's backup agent also runs a Velero.
- **CRD** (CustomResourceDefinition): the object that defines a kind of resource, such as a Velero `Backup`. Deleting a CRD deletes every object of that kind.
- **OLM** (Operator Lifecycle Manager): installs operators from OperatorHub. In one run OLM labelled the CRDs of an installed operator `olm.managed=true`.
- **ODF Regional DR**: a disaster-recovery design in which ODF replicates the volumes and RHACM orchestrates failover. IBM's design material uses OADP to capture the resource definitions.
- **Data mover**: a pod of IBM's backup agent that reads the snapshot and sends the data to IBM.
- **Live copy**: a backup taken with CSI snapshots turned off, where the data mover reads the disk while the VM runs.

## Where these come from

IBM statements about IBM Cloud Backup and Recovery come from
[Protecting VMs running on OpenShift Virtualization](https://cloud.ibm.com/docs/backup-recovery?topic=backup-recovery-protecting-namespace-ocpvirt-vm)
and
[Recover VMs for OpenShift Virtualization](https://cloud.ibm.com/docs/backup-recovery?topic=backup-recovery-recover-restore-ocpvirt-vm),
both last updated 26 June 2026.

## IBM Cloud Backup and Recovery

IBM Cloud Backup and Recovery is IBM's managed backup service, built on Cohesity. It is ordered as `backup-recovery`. It protects namespaces on ROKS clusters, and that support is generally available in ten regions, including `eu-de`.

**It backed up and restored a VM on ROVS in `eu-de`. IBM does not support that yet.** IBM added OpenShift Virtualization VM backup and restore on 26 June 2026, with this warning on the VM pages:

> OpenShift Virtualization for IBM Backup and Recovery is not generally available. This feature is intended for testing and proof-of-concept scenarios in the AU-SYD region, and is not recommended for production workloads.

-- [Protecting VMs running on OpenShift Virtualization](https://cloud.ibm.com/docs/backup-recovery?topic=backup-recovery-protecting-namespace-ocpvirt-vm)

You cannot follow that advice on ROVS: `au-syd` has no VPC bare metal, so no ROVS cluster can run there. The steps in this section were run on a ROVS cluster in `eu-de`. Treat it as a proof of concept, not a supported design. No IBM page names ROVS, ODF or Ceph.
<!-- ev: ibm-backup-run-record -->

If IBM names ROVS, or supports the feature outside `au-syd`, re-check this section.
<!-- ev: ibm-ga-not-tested -->

For the other backup options this chapter has run on ROVS, see [Compare the backup options](43-backup-and-snapshots.md#compare-the-backup-options).

### What worked and what did not

| Test | Result |
|---|---|
| Linux VM, one disk on ODF | **Worked.** Backed up, restored to a new namespace, booted with its data. |
| Linux VM, two disks on ODF | **Worked, after a fix inside the guest.** Without it, the backup hung. See [Before you back up a Linux VM](#before-you-back-up-a-linux-vm). |
| Windows Server 2022 VM on ODF | **Worked.** Restored with its TPM and firmware state, booted with its data. |
| VM on VPC File | **Failed with snapshots on and froze the VM for 18 minutes, until the storage driver was given the IAM role `Share Snapshot Operator`.** With that role, an 85 GB database VM backed up with snapshots on with no large drop in throughput, and in a later run the restored database started and was consistent. See [VMs on VPC File](#vms-on-vpc-file). |
| Restore one file or folder | **Not possible.** The index sees each VM disk as one file, `disk.img`. You restore the whole disk. |
| Stopped VM | **Worked.** It stayed stopped. |
| PostgreSQL under constant writes, on ODF | **Consistent.** Guest frozen for 2–4 s, no visible drop in throughput. Restored database recovered in 4 s and passed every check. |
| PostgreSQL under constant writes, on small VPC File disks (1,000 IOPS, 22 and 32 GB) | **Two runs: consistent both times, but each backup slowed the database to 1–3 transactions a second for six minutes.** Recovery took 121–122 s. |
| PostgreSQL under constant writes, on 85 GB VPC File disks (3,000 or 1,000 IOPS), snapshots off | **Four runs, on two clusters: the restored database would not start any time**, whatever the IOPS limit or write rate. The backup read the disks while the database kept writing, and the copy did not hold a usable checkpoint. See [VMs on VPC File](#vms-on-vpc-file). |
| Restoring two 85 GB VPC File disks at 1,000 IOPS | **Failed five times in a row**: IBM's data mover ran out of memory. A sixth try, onto 3,000-IOPS disks, succeeded. |
| Second and later runs | **In these tests, every backup run read every disk in full.** Only the upload was smaller. |
| Restore over a VM that still exists | **Reported `Succeeded` and changed nothing.** |
| Restore into the same namespace after deleting the VM | **Worked.** The VM rolled back to the backup. |
| Restore to a different cluster in the same region | **Worked.** A two-disk RHEL VM and a Windows VM from one ROVS cluster booted on another, with their data. |

Table: Results of the IBM Cloud Backup and Recovery tests on ROVS

## How it works on OpenShift

There is **no agent inside the VM**. An agent inside the guest is how the service protects VPC virtual servers and physical servers; it also worked in a VM on ROVS for a SQL Server database, see [Backing Up a Database in a VM with IBM's Agent](77-back-up-a-database-with-an-agent-in-the-vm.md). For OpenShift, it puts three things in the cluster:

- **The data source connector**, a StatefulSet you install with Helm. It connects out to your service instance over IBM's private network.
- **Velero**, installed at registration in a namespace named `brs-backup-agent-<guid>`. In one run its log read `Starting Velero server v1.18.1-OADP` and its image was `icr.io/ext/brs/oadp-velero:1.6.0`. It is Red Hat's OADP Velero, rebuilt by IBM, with the KubeVirt plug-in. It saves the VM definition and takes a CSI snapshot of each disk.
- **A data mover** DaemonSet, one pod per worker. It reads the snapshot and sends the data to IBM.
<!-- ev: agent-components -->

### What you need

- A ROVS cluster, and the `oc`, `helm`, `jq` and `virtctl` CLIs.
- The `backup-recovery` CLI plug-in, **version 1.5.0 or later**. Earlier versions cannot create a ROKS connection.
- A VM whose disks are on `ocs-storagecluster-ceph-rbd-virtualization`. Block-mode disks work. For VMs on VPC File, see [VMs on VPC File](#vms-on-vpc-file).
- The QEMU guest agent running in each VM. The backup uses it to freeze the guest's file systems.

## Connect the cluster to the service

### Step 1: Create the service instance { #1-create-the-service-instance }

```bash
ibmcloud target -r eu-de -g <resource-group>
ibmcloud resource service-instance-create <instance-name> backup-recovery premium eu-de \
  -g <resource-group>
ibmcloud resource service-instance <instance-name> --output json \
  | jq '.[0].extensions | {"tenant-id", endpoints}'
```

Do not add `--service-endpoints`; the plan refuses it. The instance gets both endpoints anyway.

Point the CLI at the instance's public endpoint:

```bash
ibmcloud plugin update backup-recovery
ibmcloud backup-recovery config set service-url \
  https://<instance-guid>.eu-de.backup-recovery.cloud.ibm.com/v2
```

Add a `/` to the end of the tenant ID. The instance's `tenant-id` value prints without a trailing slash, for example `abcd1234ef`. Every command needs it with one: `--xibm-tenant-id abcd1234ef/`. Without the slash, every call fails with `Authentication failed: Neither session cookie nor token is present in the request.` The error blames the token. The token is fine.

### Step 2: Create a connection and install the connector

```bash
ibmcloud backup-recovery data-source-connection create --xibm-tenant-id <tenant-id>/ \
  --connection-name <cluster-name> --connection-env-type kRoksVpc
ibmcloud backup-recovery data-source-connection registration-token-generate \
  --xibm-tenant-id <tenant-id>/ --connection-id <connection-id>
```

The registration token is valid for 24 hours. IBM's install command for ROKS VPC puts the connector's volume on `ibmc-vpc-block-metro-5iops-tier`. **ROVS has no VPC Block storage, so that command leaves the pod `Pending`** with `storageclass.storage.k8s.io "ibmc-vpc-block-metro-5iops-tier" not found`. Set an ODF class:

```bash
helm upgrade --install dsc oci://icr.io/brs-charts/brs-ds-connector-chart \
  --version 7.3.12-release-20260713-2e7241a2 \
  --set secrets.registrationToken=<registration-token> \
  --set volumeClaimTemplate.storageClass=ocs-storagecluster-ceph-rbd \
  --namespace ibm-brs-data-source-connector --create-namespace
```

If you already ran IBM's command, run `helm uninstall` and delete the `Pending` PVC first. `helm upgrade` cannot change a StatefulSet's volume template.

For which chart version to use, see [Large restores can fail on IBM's data mover](#large-restores-can-fail-on-ibms-data-mover): 7.3.13 restored a 172 GB backup at the 4 GiB memory limit where 7.3.12 failed.

Each connector pod asks for 2 CPU and 5 GiB of memory. Version 7.3.12 runs two pods, one after the other. Wait until the service reports them connected:

```bash
ibmcloud backup-recovery data-source-connector list --xibm-tenant-id <tenant-id>/ \
  --connection-id <connection-id>      # connectivityStatus.isConnected: true
```

The connector reached IBM over the private network with a context-based restriction on the cluster API. No rule change was needed.

### Step 3: Pin the snapshot class

The first backup of each storage type creates a new VolumeSnapshotClass that belongs to the backup agent: `cohesity-vsc-ocs-storagecluster-ceph-rbd-virtualization` for ODF, and `cohesity-vsc-ibmc-vpc-file-1000-iops` for VPC File. If a StorageProfile does not name a snapshot class, OpenShift Virtualization picks the new one on its own. On the cluster used, 18 StorageProfiles switched, including the default ODF class and all 16 VPC File classes. OpenShift Virtualization then re-made the snapshots of its OS images with the backup agent's class.

Pin the class you already use, for each storage class your VMs use:

```bash
oc patch storageprofile ocs-storagecluster-ceph-rbd-virtualization --type merge \
  -p '{"spec":{"snapshotClass":"ocs-storagecluster-rbdplugin-snapclass"}}'
oc get storageprofile -o custom-columns=NAME:.metadata.name,SNAPSHOTCLASS:.status.snapshotClass
```

Pinned after the switch, the virtualization profile went back to the ODF class at once, stayed there through the next backup, and the backup still worked.

### Step 4: Register the cluster

Registration needs a service account bound to `cluster-admin`. **IBM's service then has full control of your cluster, for as long as the token secret exists.**

```bash
oc create serviceaccount brs-sa -n default
oc create clusterrolebinding brs-cl-role --clusterrole=cluster-admin --serviceaccount=default:brs-sa
cat <<EOF | oc apply -f -
apiVersion: v1
kind: Secret
metadata:
  name: brs-sa-token
  namespace: default
  annotations:
    kubernetes.io/service-account.name: brs-sa
type: kubernetes.io/service-account-token
EOF
oc get secret brs-sa-token -n default -o jsonpath='{.data.token}' | base64 --decode > sa-token
```

Register with the cluster's **private** endpoint (`ibmcloud ks cluster get --cluster <cluster> --output json | jq -r .serviceEndpoints.privateServiceEndpointURL`):

```bash
jq -n --rawfile t sa-token '{endpoint:"<private-endpoint-url>",
  clientPrivateKey:($t|rtrimstr("\n")), kubernetesDistribution:"kROKS",
  kubernetesType:"kCluster", datamoverServiceType:"kHostPort"}' > k8s-params.json
ibmcloud backup-recovery protection-source register --xibm-tenant-id <tenant-id>/ \
  --environment kKubernetes --name <cluster-name> \
  --data-source-connection-id <connection-id> --kubernetes-params @k8s-params.json
ibmcloud backup-recovery protection-source registration-get --xibm-tenant-id <tenant-id>/ \
  --id <source-id>                     # authenticationStatus: Finished
```

Registration took about three minutes. Refresh the source, then list it. VMs appear as `kVirtualMachine` objects:

```bash
ibmcloud backup-recovery protection-source refresh --xibm-tenant-id <tenant-id>/ --id <source-id>
ibmcloud backup-recovery protection-source list --xibm-tenant-id <tenant-id>/ \
  --environments kKubernetes --output json
```

## Run OADP and IBM's agent on one cluster

One test cluster already ran OADP 1.5.8 for ODF Regional DR. IBM's Velero used the same `velero.io` CRDs without changing them, and the DR group stayed `Primary`.

On a different test cluster, installing OADP after IBM's agent was registered gave a different result:

!!! warning "OADP installed after IBM's agent: IBM's backups stop until the Backup CRD is edited"
    IBM's backups did not run until the `Backup` CRD listed two more phases, `Queued` and `ReadyToStart`. If you run OADP and IBM's agent on one cluster, check the Backup CRD: `oc get crd backups.velero.io -o json | jq '.spec.versions[0].schema.openAPIV3Schema.properties.status.properties.phase.enum'` must list `Queued` and `ReadyToStart`.

That cluster had IBM's agent registered (it created the 13 `velero.io` CRDs, each labelled `cohesity.com/created-by`) and no OADP. Four things followed:
<!-- ev: oadp-after-agent-backup-crd -->

1. **OADP installed over IBM's CRDs.** OADP 1.5.5 (Red Hat catalog, channel `stable`) reached `Succeeded` in about 45 seconds, and its `DataProtectionApplication` ran. The 13 CRDs kept their versions. OLM took them over: each lost the `cohesity.com/created-by` label and gained `olm.managed=true` and an `operators.coreos.com/redhat-oadp-operator.openshift-adp` label. IBM's four agent pods stayed `Running`.
2. **An upgrade from 1.5.5 to 1.5.8 worked with the agent running.** The InstallPlan was approved at 19:12:37 UTC while an IBM backup was in flight. The operator was `Succeeded` in about 40 seconds. The agent pods stayed `Running` and the 13 CRDs stayed present.
3. **IBM's backup did not run.** The run began at 19:11 UTC. IBM's console showed it `Running` with 0 bytes read for 3 hours 40 minutes. IBM's Velero created the `Backup` object, but it never got a status. Its log repeated this error about every 17 minutes:

    ```
    error updating Backup status to Queued: Backup.velero.io "..." is invalid: status.phase: Unsupported value: "Queued": supported values: "New", "FailedValidation", "InProgress", ... "Deleting"
    ```

    The Velero in IBM's agent is v1.18.1. The `Backup` CRD that OADP 1.5.5 and 1.5.8 install does not list the phases `Queued` and `ReadyToStart`. OADP's own backup completed with the same CRD, so OADP 1.5 does not need them.
4. **Adding the two phase names made the backup run.** On the same cluster, one value at a time:

    ```bash
    oc patch crd backups.velero.io --type json -p \
      '[{"op":"add","path":"/spec/versions/0/schema/openAPIV3Schema/properties/status/properties/phase/enum/-","value":"Queued"}]'
    ```

    The `Backup` moved to `Queued` about 30 seconds later and then stopped on this error for `ReadyToStart`. After the same patch with `ReadyToStart`, it went to `InProgress` and `Completed` in about 90 seconds, and IBM's run finished `Succeeded` (32,219,951,484 bytes read) at about 23:27 UTC, about 33 minutes after the first patch.
<!-- ev: oadp-after-agent-details -->

## Back up a ROVS VM

### Before you back up a Linux VM

Before each backup, IBM's Velero asks the guest agent to freeze every mounted file system. On RHEL, and on any guest with SELinux enforcing, the agent **cannot freeze a file system other than the root**. It fails with `failed to open /data: Permission denied`, and the run hangs with 0 bytes read. The run retried the freeze about 25 times a minute for 18 minutes, until it was cancelled.

The fix is an SELinux setting **inside the guest**:

```bash
virtctl ssh -n <namespace> <user>@vm/<vm-name> -c \
  "sudo setsebool -P virt_qemu_ga_read_nonsecurity_files on"
```

IBM lists this as a known issue, but tells you to set the boolean "on the affected worker nodes". That is wrong: the denial is in the guest, and the boolean is a guest setting. After the fix, the two-disk RHEL VM backed up and restored with both disks intact. The setting is per guest; the database VMs set it from cloud-init (`setsebool -P virt_qemu_ga_read_nonsecurity_files on`) and backed up without a hang.

### Step 5: Back up a VM

Do not use the built-in `Gold`, `Silver`, `Bronze` or `Basic` policies for a test. They lock each backup for 30 days in `Compliance` mode. Nobody can delete a locked backup before the lock ends, and you pay to store it. Make a policy without a lock:

```bash
cat > policy.json <<'EOF'
{"regular":{"incremental":{"schedule":{"unit":"Days","daySchedule":{"frequency":1}}},
 "retention":{"unit":"Days","duration":1},
 "primaryBackupTarget":{"useDefaultBackupTarget":true}}}
EOF
ibmcloud backup-recovery protection-policy create --xibm-tenant-id <tenant-id>/ \
  --name test-1day-nolock --backup-policy @policy.json
```

Select VMs in a namespace by label. Use the namespace's ID from the source list:

```bash
cat > pg-params.json <<'EOF'
{"leverageCSISnapshot":true,
 "objects":[{"id":<namespace-id>,
   "includeParams":{"labelFilterEntityType":"kVirtualMachine","labelCombinationMethod":"AND",
                    "labelVector":[{"key":"app","value":"<label-value>"}]}}]}
EOF
ibmcloud backup-recovery protection-group create --xibm-tenant-id <tenant-id>/ --name <group-name> \
  --policy-id <policy-id> --environment kKubernetes --kubernetes-params @pg-params.json
ibmcloud backup-recovery protection-group-run create --xibm-tenant-id <tenant-id>/ \
  --id <group-id> --run-type kRegular
```

The CLI prints a warning that the label `key` and `value` fields are unsupported. It sends them anyway, and the service uses them. To protect every VM in a namespace, give only the namespace: `{"leverageCSISnapshot":true,"objects":[{"id":<namespace-id>}]}`.

In these tests, every backup run read every disk in full; only the upload shrank after the first run. The two-disk RHEL VM read 37.6 GB on each of four runs and took about 4 min 45 s each time. The first run sent 1.4 GB; the second, after a 200 MiB change, sent 278 MB.

Changed-block tracking was not seen on any run, and IBM's two pages on these VMs do not mention it. A larger VM was backed up too. Its two 85 GB shares gave a read figure of 171.8 GB on all six runs (171,803,348,917 to 171,804,808,745 bytes), while the amount sent varied from 245 MB to 344 MB. A 53.7 GB VM read 53.7 GB on each of three runs. The read figure did not follow the change; it followed the disk size.

<!-- ev: cbt-not-known -->

One run hung: it read 0 bytes for 17 minutes and did not fail by itself. It was cancelled:

```bash
ibmcloud backup-recovery protection-group-run perform-action --xibm-tenant-id <tenant-id>/ \
  --id <group-id> --action Cancel \
  --cancel-params '[{"runId":"<run-id>","archivalTaskId":["<archival-task-id>"]}]'
```

The `archivalTaskId` is in `protection-group-run list` output. IBM runs one backup per namespace at a time, so a hung run also blocks every later run of that namespace.

## Restore a VM

### Step 6: Restore to a new namespace and boot it

```bash
ibmcloud backup-recovery object-snapshots-list --xibm-tenant-id <tenant-id>/ --id <namespace-id>
jq -n --arg s <snapshot-id> '{recoveryAction:"RecoverNamespaces", objects:[{snapshotId:$s}],
  recoverNamespaceParams:{targetEnvironment:"kKubernetes", kubernetesTargetParams:{
    objects:[{snapshotId:$s}], preserveMacAddress:false,
    renameRecoveredNamespacesParams:{suffix:"-restored"},
    recoveryTargetConfig:{recoverToNewSource:false}}}}' > recover.json
ibmcloud backup-recovery recovery create --xibm-tenant-id <tenant-id>/ --name <restore-name> \
  --snapshot-environment kKubernetes --kubernetes-params @recover.json
ibmcloud backup-recovery recovery get --xibm-tenant-id <tenant-id>/ --id <recovery-id>
```

The restore took five minutes. The VM came back in `<namespace>-restored` on a block-mode Ceph RBD disk, started on its own, and held a file written before the backup. A Windows Server 2022 VM restored the same way. Its small `persistent-state-for-<vm>` PVC, which holds the vTPM and EFI state, came back with it.

To restore into the original namespace, delete the VM and its PVCs first. Leave out `renameRecoveredNamespacesParams`. If the VM still exists, the restore reports `Succeeded` and changes nothing: IBM skips a VM that is already there, and the status does not tell you. After `oc delete vm` and `oc delete pvc`, the same request brought the VM back from the backup and started it.

### Restore to a different cluster

Register the second cluster the same way: its own connection, its own connector, and its own `cluster-admin` service account. **Pin its StorageProfiles before you register it** (see Step 3). Then point the restore at the second cluster's source ID:

```bash
jq -n --arg s <snapshot-id> '{recoveryAction:"RecoverNamespaces", objects:[{snapshotId:$s}],
  recoverNamespaceParams:{targetEnvironment:"kKubernetes", kubernetesTargetParams:{
    objects:[{snapshotId:$s}], preserveMacAddress:false,
    recoveryTargetConfig:{recoverToNewSource:true, newSourceConfig:{source:{id:<target-source-id>}}}}}}' \
  > recover-to-other-cluster.json
ibmcloud backup-recovery recovery create --xibm-tenant-id <tenant-id>/ --name <restore-name> \
  --snapshot-environment kKubernetes --kubernetes-params @recover-to-other-cluster.json
```

A two-disk RHEL VM and a Windows Server 2022 VM were restored onto a second ROVS cluster in `eu-de`. Each took about five minutes. Both booted with their data. The Windows VM came back even though the Windows image it was cloned from does not exist on the second cluster. That cluster runs ODF Regional DR as a secondary, and registration and both restores left its DR state unchanged. IBM's Backup and Recovery FAQ lists a restore target as "A different system or cluster within the same region" ([IBM: Backup and Recovery FAQ](https://cloud.ibm.com/docs/backup-recovery?topic=backup-recovery-faq)); another region was not tried.

### You cannot restore one file

The index lists each VM disk as a single `disk.img` file. It does not look inside the guest's XFS, ext4, btrfs or NTFS file system. To get one file back, restore the VM into a new namespace and copy the file out.

## VMs on VPC File

By default the backup takes a CSI snapshot of each disk. On the clusters used, the VPC File snapshot failed with `shares_access_forbidden`, after the guest had already been frozen. IBM gives the VM snapshot an 18-minute deadline, so **the VM accepted no disk writes for 18 minutes**, and then the backup failed. The test VM was frozen from 21:53:21 to 22:11:20.

**The cause was a missing IAM role, not a missing feature.** The VPC File CSI driver supports snapshots; the snapshot classes `ibmc-vpcfile-snapshot-delete` and `ibmc-vpcfile-snapshot-retain` come with it. It acts as the cluster's trusted profile, and that profile needs the VPC role **`Share Snapshot Operator`**. IBM's troubleshooting page for VPC File snapshots names this role for this error. The profile on the clusters used had only `Editor` on VPC (see [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md)). The role was added on the lab DR cluster and the driver's controller pods were restarted, because they keep their token for up to an hour. A plain `VolumeSnapshot` of a VPC File disk was then ready in 10 seconds:

```bash
ibmcloud iam trusted-profile-policy-update <profile-id> <policy-id> \
  --roles "Editor,Share Snapshot Operator" --service-name is --resource-group-id <rg-id>
oc delete pod -n kube-system -l app=ibm-vpc-file-csi-controller
```

Add the role to the existing policy. IAM refuses a second policy with the same scope (`policy_conflict_error`).

### With the role, a VPC File VM backed up with snapshots on

The 85 GB, 1,000-IOPS database VM from the table in [Live copy: what did not explain the damaged databases](#live-copy-what-did-not-explain-the-damaged-databases) was backed up with snapshots on, under the same load. The guest froze twice, for 7 seconds each time. The database kept 550–830 transactions a second every minute of the 50-minute backup. With snapshots off, the same VM had stalled at 3 a second for four to five minutes, five times.

### A database backed up from VPC File snapshots restored and started

On the lab production cluster, the 3,000-IOPS database VM was built again (two 85 GB shares, PostgreSQL 16 with data checksums on, about 2,160 transactions a second) and backed up with snapshots on. This is the set-up whose live-copy backups never restored (see [Live copy: what did not explain the damaged databases](#live-copy-what-did-not-explain-the-damaged-databases)).

- The guest froze twice, for 7 and 11 seconds. Both disk snapshots were ready 2 minutes after the backup started.
- The database ran at 1,650–2,270 transactions a second in every minute of the backup. Before it, it ran at about 2,160.
- The backup took 24 minutes and read 172 GB.
- The restore into a new namespace took 52 minutes, onto `ibmc-vpc-file-3000-iops`, and succeeded on the first try.
- PostgreSQL ran crash recovery for 39 seconds and started. Its log says it was "last known up at 07:26:46", between the two freezes. `pg_amcheck --heapallindexed` found no errors, and the four pgbench account totals agreed.

Two more backups of one new VM, a repeat, both restored cleanly. The VM was the same design (Fedora 42, PostgreSQL 16.13 with data checksums, `pgbench` scale 50 with 4 clients, root and data disks of 80 GiB each on `ibmc-vpc-file-3000-iops`, snapshots on). It ran 1,817 to 3,144 transactions a second during the first backup.

| | Backup 1 | Backup 2 |
|---|---|---|
| Backup time, data read | 51.5 min, 171,806,382,302 bytes | 39.6 min, 171,814,087,994 bytes |
| Guest frozen | twice, 8 s and 5 s | three times, 8 s, 7 s and 9 s |
| Restore | 22 min (fourth try, after the memory limit was raised to 32 GiB; see [Large restores can fail on IBM's data mover](#large-restores-can-fail-on-ibms-data-mover)) | 22 min (first try) |
| PostgreSQL on start | crash recovery, "last known up" between the two freezes | crash recovery for 29.6 s, "last known up" between the last two freezes |
| `pg_amcheck --heapallindexed` | exit 0 | exit 0 |
| The four `pgbench` totals | equal (-249975) | equal (36721) |

Table: Two repeat backups of the 3,000-IOPS database VM with snapshots on

Counting the first run, three of three backups taken with snapshots on restored to a database that started and passed these checks. All three used this one VM design. Backup 1 took 52 minutes, twice the 24 minutes of the first backup on the same disk sizes. The reason was not found.

### Back up without the role

Without the role, back up VPC File VMs in a separate protection group with snapshots turned off:

```bash
echo '{"leverageCSISnapshot":false,"objects":[{"id":<namespace-id>}]}' > pg-vpcfile.json
```

## Back up VPC File disks with snapshots off

With snapshots off, the data mover reads the disk **while the VM runs**. The guest agent froze and thawed the guest within seconds, before the copy started; the copy itself was taken with the guest running. A Fedora VM on VPC File backed up this way, restored and booted with a clean btrfs file system. The restore took 13 minutes, against about 4 minutes on ODF.

A PostgreSQL VM had both disks on `ibmc-vpc-file-1000-iops`: profile `dp2`, 1,000 IOPS per share, NFS 4.1 (`hard,nfsvers=4.1,sec=sys`), a 30Gi root and a 20Gi data disk, `volumeMode: Filesystem`, RWX. Running about 700 transactions a second, it **dropped to 3 a second for six minutes** while the backup read its disks. The backup took 16.5 minutes, against 5 on ODF.

The restored database was consistent. A repeat gave the same result (see [Live copy: what did not explain the damaged databases](#live-copy-what-did-not-explain-the-damaged-databases)).

1,000 IOPS is small for a database, so the same test was run again on `ibmc-vpc-file-3000-iops`, with both disks at 80Gi. IBM's `dp2` profile ties IOPS to share size, and a share must be 80 GB or more to get 3,000 ([File storage profiles](https://cloud.ibm.com/docs/vpc?topic=vpc-file-storage-profiles)). Both shares came up at 85 GB and 3,000 IOPS. Everything else was the same.

| | 1,000 IOPS shares | 3,000 IOPS shares |
|---|---|---|
| Throughput before the backup | 670–780 transactions a second | 2,013–2,389 transactions a second |
| Throughput during the backup | 3 a second for six minutes in a row | Normal minutes, with five minutes under 400 a second and three under 60 |
| Backup time | 16.5 minutes | 17.8 minutes |
| Restore | 18 minutes, succeeded | First try failed after 31 minutes with `Connection refused` from a data-mover pod; that pod had been killed for running out of memory five minutes earlier. Second and third tries: 21 and 19 minutes, both succeeded |
| Restored database | Crash recovery in 122 s. `pg_amcheck` clean, totals agree | **Would not start**, after both successful restores. `could not locate a valid checkpoint record`, on every boot |

Table: Live-copy backup and restore of a PostgreSQL VM on 1,000-IOPS and 3,000-IOPS shares

The 3,000-IOPS result shows why a live copy is a risk. The backup started at 11:50:44. But the restored database's control file says it was last written at 12:02:42, twelve minutes later. So the data mover read different parts of the disk at different moments while PostgreSQL kept writing. The restored control file points at a checkpoint that the restored write-ahead log does not contain. On its first boot, PostgreSQL also hit a file-system error (`could not open file "./pg_xact/0002": Structure needs cleaning`).

On the 1,000-IOPS run the same live copy produced a database that recovered. **The 3,000-IOPS failure repeated.** The whole test was run again on the lab production cluster with the same VM, disks and load. The database ran at 1,650–2,360 transactions a second before the backup and stalled in bursts during it, as before. The backup took 17.8 minutes (19:23:14–19:41:00) and the restore 22 minutes. The restored database would not start, with the same `could not locate a valid checkpoint record`. Its control file was last written at 19:24:17, a minute into the backup.

## Live copy: what did not explain the damaged databases

**The damage is in the backup, not the restore.** The same backup was restored a third time. No data-mover pod restarted during that restore, and the result was identical: the same control-file time, the same `pg_xact` error, the same failed start.

**The write rate is not the cause.** On the lab DR cluster, two more tests were run. One was a 3,000-IOPS database held to 700 transactions a second, the rate of the 1,000-IOPS database. It still stalled in bursts during the copy, and its restored database would not start, with the same error. The control file was written 13 minutes into the copy, and the server log on the same disk was copied about seven minutes earlier. The other test repeated the 1,000-IOPS run. It fell to about 1 transaction a second for six minutes during the copy, as before. The restored database recovered in 121 seconds, `pg_amcheck` found no errors, and the totals agreed.

**The IOPS limit is not the cause either.** The same evening, the 1,000-IOPS database was given two 85 GB disks. The standard `ibmc-vpc-file-1000-iops` class created them at 85 GB and 1,000 IOPS. The backup read the same 172 GB as the 3,000-IOPS runs but took 49 minutes, not 17. The database fell to about 3 transactions a second five times, for four to five minutes each time. The restored database would not start, with the same error. Its control file was written 20 minutes into the copy.

| Disks | Runs | Restored database started |
|---|---|---|
| 1,000 IOPS, 32 + 22 GB, about 700 transactions a second | 2 | 2 |
| 3,000 IOPS, 85 + 85 GB, about 2,000 transactions a second | 2 (two clusters) | 0 |
| 3,000 IOPS, 85 + 85 GB, held to 700 transactions a second | 1 | 0 |
| 1,000 IOPS, 85 + 85 GB, about 700 transactions a second | 1 | 0 |

Table: Live-copy runs by disk size and write rate, and whether the restored database started

In the first four live-copy tests, the database on small disks restored cleanly and every database on large disks did not. The later sections ([sizes in between](#live-copy-at-the-sizes-in-between), [two runs that changed one setting](#live-copy-two-runs-that-changed-one-setting) and [two runs that restored clean](#live-copy-two-runs-that-restored-clean)) are mixed. With snapshots on, a database on large disks restored cleanly (see [VMs on VPC File](#vms-on-vpc-file)). Neither the write rate nor the IOPS limit made the difference.

## Live copy at the sizes in between

Three more live-copy runs were made at the sizes in between. They ran on the lab production cluster, to a new `eu-de` Backup and Recovery instance, with CSI snapshots off in the protection group. One Fedora VM per run: PostgreSQL 18.6 with data checksums on, `pgbench` held at about 250 transactions a second, the database on **one** `ibmc-vpc-file-1000-iops` disk (filesystem mode) and the root disk on ODF. The 1,000-IOPS disks could not hold 700 transactions a second with this database, so the rate was lowered. After each backup the restore went to a new namespace, and the restored data disk was attached to a helper VM to start PostgreSQL on it.

| Run | Data disk (PVC) | File system | Used on the disk | Backup | Restore | Restored copy |
|---|---|---|---|---|---|---|
| 1 | 48 GiB | XFS | 17 GB | 16 min (48.3 GB read) | 21 min 38 s | The file system shut down on the first write (`Corruption detected`). `xfs_repair -n` listed inconsistent free-space and reverse-mapping records. PostgreSQL did not start. |
| 2 | 24 GiB | XFS | 9.1 GB | 8 min 44 s (23.6 GB read) | 14 min 2 s | Mounting logged `Bmap BTree record corruption`; `restorecon` failed with `Structure needs cleaning`. PostgreSQL did not start. |
| 3 | 24 GiB | ext4 | 8.4 GB (as restored) | 8 min 34 s (23.6 GB read) | 12 min | The file system mounted after journal recovery. PostgreSQL started after 3.1 s of crash recovery. A query on the accounts table failed: `invalid page in block 820547 of relation "base/16384/16400"`. |

Table: Three live-copy runs with one VPC File data disk

In runs 2 and 3, the database fell from about 250 to 4 to 6 transactions a second for about seven minutes while the copy ran. Run 1's rate during the copy was not read.

All three restored copies were damaged, at 24 and 48 GiB, with copies of 8.5 to 16 minutes, on XFS and on ext4. So in this setup neither disk size nor copy length changed the outcome. This does not match the two small-disk runs in [Live copy: what did not explain the damaged databases](#live-copy-what-did-not-explain-the-damaged-databases), which restored cleanly. Those differed from these: about 700 transactions a second, and two VPC File disks including the root. Their PostgreSQL version and file system are not recorded here.
<!-- ev: live-copy-larger-disks -->

In live-copy mode only the VPC File disk was backed up. The backup read 48.3 and 23.6 GB, the size of the data disk, not the 30 GiB root as well. The restore recreated the VM and an empty root disk on ODF, so the restored VM did not boot. A restored VM with its root on ODF block storage needs CSI snapshots.

## Live copy: two runs that changed one setting

Two more live-copy runs changed one thing each from runs 1 to 3, and both restored damaged. They used the same cluster, the same Backup and Recovery setup (a new `eu-de` instance, CSI snapshots off in the protection group), the same load (`pgbench` held at about 250 transactions a second, 8 clients), a Fedora 44 VM with PostgreSQL and data checksums on, and a data disk of 24 GiB on `ibmc-vpc-file-1000-iops` (ext4, filesystem mode, 5.5 GB used, a 4.5 GB database). The backup and the restore were started the same way as before, and the restore went to a new namespace.

| Run | What changed from runs 1 to 3 | Backup | Restore | Restored copy |
|---|---|---|---|---|
| A | **The root disk was also on `ibmc-vpc-file-1000-iops`** (30 GiB), with PostgreSQL 18.6 as before | 18 min, 58 GB read (both disks) | 25 min 39 s | The VM came back and booted by itself, because both disks were restored. PostgreSQL did not start: `PANIC: could not locate a valid checkpoint record`, after `unexpected pageaddr 1/49000000 in WAL segment ...7A`. The control file said "last known up at 15:50:23", in the middle of the copy. |
| B | **PostgreSQL 16.15** instead of 18.6, root disk on `ibmc-vpc-file-1000-iops` | 17 min 41 s | 25 min 48 s | The file system mounted. PostgreSQL 16 ran crash recovery for 64 s and started. The first query that summed the accounts table failed: `invalid page in block 494211 of relation base/16384/16397`. |

Table: Two live-copy runs that each changed one setting

In both runs the database fell from about 250 to 3 to 12 transactions a second for about seven minutes while the copy ran, as in runs 1 to 3. **So neither the root disk nor the PostgreSQL version explains the clean runs with small disks.** Counting runs 1 to 3, five of five live-copy runs at this write rate and these sizes restored damaged.

## Live copy: two runs that restored clean

Two live-copy runs at other settings restored clean, so the five damaged runs are not a rule. They used the same cluster, the same Fedora 44 with PostgreSQL 18.6 and data checksums on, a data disk of 24 GiB on `ibmc-vpc-file-1000-iops` (ext4), a root disk of 30 GiB on `ibmc-vpc-file-1000-iops`, and CSI snapshots off in the protection group. Two namespaces were backed up at the same time (start 20:55 UTC) and restored to new namespaces:

| Run | Database and load | Backup | Restore | Restored copy |
|---|---|---|---|---|
| C | `pgbench` scale 50 (790 MB), held at 700 transactions a second, 8 clients | 33 min, 58 GB read | 22 min | PostgreSQL ran crash recovery for 74 s and started. The four `pgbench` totals (accounts, tellers, branches, history) all read 3,225,896. `pg_amcheck --heapallindexed` found nothing. |
| D | `pgbench` scale 300 (4.5 GB), **no load** | 33 min, 58 GB read | 22 min on the second try | PostgreSQL started with nothing to replay. 30,000,000 account rows and `pg_amcheck --heapallindexed` found nothing. |

Table: Two live-copy runs that restored clean

In run C the load fell from about 700 to 1–6 transactions a second for about seven minutes while the copy ran, then came back. The control file of run C said "last known up at 21:04:57", nine minutes after the backup started, as in the damaged runs. Run C therefore read the disk while PostgreSQL wrote to it, and the copy still recovered.

The restore of run D failed the first time with `Unable to fetch connector context.`, while the restore of run C was copying. It left two disks and no VM. A second restore into a new namespace name succeeded.

**So the write rate does not decide the result: 250 transactions a second gave damaged copies, 700 and none gave clean ones.** Seven live-copy runs on the same service at these disk sizes gave five damaged and two clean copies.
<!-- ev: live-copy-write-rate -->

<!-- ev: live-copy-clean-vs-damaged -->

<!-- ev: live-copy-small-disk -->

## Large restores can fail on IBM's data mover

The 85 GB, 1,000-IOPS backup failed to restore five times in a row before a sixth try succeeded. Each failure reported `Cohesity service on host <worker IP> cannot be reached`. The worker's kernel log showed why: the data-mover container on that worker was killed for running out of memory. Its programs used under 200 MB. The rest of its 4 GiB limit was file data it had written for the restored disks and not yet flushed to storage.

- Raising the limit to 8 GiB did not help. The same data filled 8 GiB.
- Restoring onto Ceph file storage (`ocs-storagecluster-cephfs`) did not help either.
- Restoring onto `ibmc-vpc-file-3000-iops` succeeded, although the data mover still restarted five times.
- The restore of a 172 GB backup (two 80 GiB disks on `ibmc-vpc-file-3000-iops`) failed three times in a row at the 4 GiB limit, after 18, 15 and 12 minutes. Each failure said `kTransportError ... Connection refused` for the data-mover address on one worker, and that pod had restarted 5, 11 and 12 times by then. The node's kernel log showed `Memory cgroup out of memory` kills of `linux_agent_exe`. After the memory limit of the `cohesity-dm` DaemonSet was set to 32 GiB, the fourth try and the restore of a second backup both succeeded in about 22 minutes, with no restarts. Before the connector upgrade, two restores without a stop had succeeded at 32 GiB.
- After the connector was upgraded from chart 7.3.12 to 7.3.13, three restores of the same 172 GB backup at the 4 GiB limit all succeeded in about 20 minutes, with no data-mover restart and no database damage (`pg_amcheck --heapallindexed` exit 0). The memory of the data-mover pods, sampled every 20 seconds, peaked at about 3 GiB.
<!-- ev: dm-memory-7313 -->

### A data mover that stops during a restore

With the limit at 32 GiB, on the lab production cluster, restores of the 172 GB backup (two 80 GiB disks on `ibmc-vpc-file-3000-iops`) were run with the data mover stopped part-way: if the data mover that is receiving the data stops part-way through a restore, the restore fails. Three tries, a forced kill after about 2.5 and 8 minutes and a graceful stop after about 8 minutes, each ended `Failed` about two to three minutes later with `Failed to fetch connector context: [kTransportError]: [1-10-11] Cohesity service on host <worker IP> cannot be reached`. None left a VM. A fourth try, a forced kill about 18 minutes in, came after the pod had received all 172 GB. That restore `Succeeded`, the VM ran, and `pg_amcheck --heapallindexed` exited 0 with the same table totals as an earlier restore of the same backup. After the connector was upgraded from 7.3.12 to 7.3.13, a forced kill about 8 minutes in failed the restore the same way.
<!-- ev: dm-restart-restore -->
<!-- ev: dm-restart-restore-record -->

<!-- ev: dm-restart-not-known -->

### Choose the storage class of the restored disks

To choose the storage class of the restored disks, add this to `kubernetesTargetParams`. The CLI warns that `key` and `value` are unsupported fields, but it sends them, and the service used them:

```json
"storageClass": {"useStorageClassMapping": true,
  "storageClassMapping": [{"key": "<backed-up class>", "value": "<target class>"}]}
```

## Back up a database in a VM

For a database, an agent inside the guest makes the database produce its own backup. Three backups of a busy SQL Server database taken that way in a VM on ROVS all restored whole. See [Backing Up a Database in a VM with IBM's Agent](77-back-up-a-database-with-an-agent-in-the-vm.md). The results in this section are for the VM route, which copies the disks from outside.

PostgreSQL was run under constant write load, 2,000 transactions a second from `pgbench`, on a Fedora VM whose data disk was on ODF, and backed up. The guest agent froze the guest twice, for 2 and 4 seconds. The throughput per minute did not visibly drop. After a restore, PostgreSQL replayed its write-ahead log in 4 seconds and started. It then passed `pg_amcheck --heapallindexed` with data checksums on, and the four pgbench account totals agreed.

The restored PostgreSQL ran crash recovery on start-up (`redo done … elapsed: 3.80 s`), as it does after a power loss. The freeze acts on the guest's file systems; no database-level step was found in the backup.

### A database step could not be added

A protection group can list commands to run in a pod before and after the snapshot (`quiesceGroups` with `preSnapshotHooks` and `postSnapshotHooks` in `--kubernetes-params`). On the lab DR cluster:

- **With CSI snapshots turned off, the service refuses the group.** VPC File VMs needed snapshots off until the missing IAM role was found (see [VMs on VPC File](#vms-on-vpc-file)); hooks with snapshots on a VPC File VM were not tested. The error is `Application quiescing not supported without Leverage CSI snapshot enabled`.
- **With CSI snapshots on, on ODF, the service accepts and stores the commands, but the commands did not run.** Two tries were made: a shell command that wrote a time stamp, then a plain `touch`, both in the `compute` container of the VM's pod. Neither left a file. The service added two extra Velero backups to each run, named `-0-pre` and `-0-post-0`. Velero's log shows that only KubeVirt's own freeze and thaw ran in them. Both runs reported `Succeeded`, although the commands were set to fail the backup on error.
<!-- ev: quiesce-hooks -->

More selectors and command formats did not run either. On a lab cluster with snapshots on, two more backups of a Fedora VM were run, each with two rules. The selectors were the pod labels `vm.kubevirt.io/name=brs-hook` and `kubevirt.io=virt-launcher`. The command forms were an argument list (`/usr/bin/touch`, then the path), a single string (`touch /tmp/file`) and `/bin/bash -c`. Both runs reported `Succeeded`. No file appeared in `/tmp` of the `compute` container. Velero's log showed two hook runs per backup, KubeVirt's `virt-freezer --freeze` and `--unfreeze`, both with `hookSource=annotation`. None carried the commands that were set.
<!-- ev: quiesce-hooks-more -->

A hook annotation on the VM's pod template cannot run beside KubeVirt's. `pre.hook.backup.velero.io/command` and `post.hook.backup.velero.io/command` were put on the VM's `spec.template.metadata.annotations` and the VM was restarted. The new pod carried KubeVirt's `virt-freezer` command in both annotations, not the ones that were set. No backup was run after this step.
<!-- ev: hook-annotation-pod-template -->

<!-- ev: hooks-not-tested -->

## Removing a cluster's registration deletes the Velero CRDs, even OADP's

On the lab production cluster, which also runs OADP 1.5.8 and ODF Regional DR, the cluster's six protection groups were deleted first, then its registration (`ibmcloud backup-recovery protection-source registration-delete`, 07:42:36 UTC). The agent's namespace and its Velero were gone by 07:43:52. **So were all 13 `velero.io` CRDs**, although every one of them carried OADP's labels (`olm.managed: "true"`, `operators.coreos.com/redhat-oadp-operator.openshift-adp`). Deleting a CRD deletes every object of that kind, so OADP's backup storage location and every Velero backup record on the cluster went with them. OADP's operator dropped to `Pending`, and OLM did not recreate the CRDs in the next five minutes.
<!-- ev: registration-delete-removes-crds -->
<!-- ev: registration-delete-removes-crds-record -->

If the cluster runs OADP, or Regional DR, save the CRDs before you unregister:

```bash
oc get crd -o json | jq '{apiVersion:"v1",kind:"List",items:[.items[]
  | select(.spec.group=="velero.io") | del(.status, .metadata.uid, .metadata.resourceVersion,
    .metadata.creationTimestamp, .metadata.generation, .metadata.managedFields)]}' > velero-crds.json
```

`oc apply -f velero-crds.json` restores them. Here, a copy exported the same way from the other cluster, which ran the same OADP version, was applied at 07:47:21, and the OADP operator was `Succeeded` 84 seconds later, its storage location came back `Available`, and Regional DR's next capture of the VM definitions (07:49:15) succeeded. The export command was checked with `oc apply --dry-run=server`.

### OLM did not recreate the CRDs in about 12 hours

On the lab production cluster, after the Backup and Recovery instance of chapter [76](76-delete-a-backup-and-recovery-instance.md) was deleted, the OADP operator went to `Pending` with `RequirementsNotMet` at 18:24:33 UTC, and all 13 `velero.io` CRDs were `NotPresent`. At 06:31 UTC the next day they were still missing and the operator was still `Pending`. In that time Regional DR could not capture VM definitions: every protected VRG reported `ClusterDataProtected=False` with `the server could not find the requested resource (get backups.velero.io)`. The DRPC phases stayed normal (`Relocated` and `Deployed`); only the VRG condition showed it. A copy of the CRDs exported from the lab DR cluster, applied with `oc apply -f velero-crds.json`, brought the operator back to `Succeeded` within minutes, and the storage locations were `Available` again.
<!-- ev: olm-crds-12-hours -->

### The same happened on later runs

In a third run, on the same cluster and a new instance, the cluster was unregistered in IBM's order (two protection groups, the registration, the connection, the connector, the service account). When it finished, `oc get crd | grep -c velero.io` printed `0`. The 13 CRDs applied from the lab DR cluster, as in the first run, brought OADP's `DataProtectionApplication` back to `Reconciled=True`, and the protected `dr-test` group read `Protected=True` again by 17:40 UTC, a few minutes after the apply (it read `False` just after). Which step removed the CRDs was not timed.

In a fourth run, on the same cluster, a script saved the 13 CRDs from this cluster, then deleted the registration, the connection, the connector and the service account. Afterwards 0 of the 13 were left. The script applied the saved copy: the CRDs were created again at 04:41:26 UTC, OADP's operator was `Succeeded`, the `DataProtectionApplication` was `Reconciled=True`, and `dr-test` read `ClusterDataProtected=True` at 04:43:59 UTC. So the removal deleted the CRDs in five runs of five.

In a fifth run, with OADP 1.5.8 installed by OLM, `registration-delete` removed all 13 `velero.io` CRDs within 26 seconds, and OLM did not bring them back. The OADP ClusterServiceVersion went to `Pending` and the DataProtectionApplication to `Reconciled=False`. After the saved CRDs were created again, the ClusterServiceVersion returned to `Succeeded`. The DataProtectionApplication stayed in error until the OADP controller pod was deleted, and then it recreated the BackupStorageLocation. The DR policy `dr-test` stayed `Primary`.
<!-- ev: registration-delete-olm-crds -->

### The registration delete removes the CRDs on a cluster without OADP too

On the lab hub cluster, which runs OpenShift 4.21 with no OADP and no Velero CRDs, registering the cluster created 13 `velero.io` CRDs, each labelled `cohesity.com/created-by: brs-backup-agent-<guid>`, and the agent namespace. The removal was then done one step at a time, counting the CRDs after each:
<!-- ev: registration-delete-without-oadp -->

| Step (no protection groups existed) | Velero CRDs afterwards |
|---|---|
| Before registration | 0 |
| After registration | 13 |
| `protection-source registration-delete` (08:54:39 to 08:55:30 UTC) | **0** at the first check, 08:55:56. The agent namespace went at about 08:56:36 |
| `data-source-connection delete`, `helm uninstall` of the connector | 0 |
| Service account and its cluster-admin binding deleted | 0 |

Table: Velero CRD count after each step of the removal on the hub cluster

In these runs the step that deleted the CRDs was the registration delete. On a cluster without OADP that was a clean removal of IBM's own CRDs. On a cluster with OADP it deleted OADP's CRDs as well, as the five runs in this section show.
<!-- ev: registration-delete-without-oadp-note -->

Every unregistration on a cluster with OADP or Regional DR needs the CRDs saved before `registration-delete` and restored straight after it.

## Next steps

- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) -- compare the backup options and read how they differ from VMware backup.
- [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md) -- turning these backups into a recovery posture: RTO and RPO targets, cross-region replication with ODF Regional DR and RHACM, the rehearsal procedure, and what a second cluster actually costs.
