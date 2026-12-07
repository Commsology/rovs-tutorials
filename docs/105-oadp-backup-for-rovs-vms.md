# Back up ROVS VMs with OADP and IBM Cloud Object Storage
<!-- evidence: executed cluster=rovs-prod date=2026-09-17 -->
<!-- ev: page-review-2026-11-03 -->
<!-- style: v1 danger=3 reason="a snapshot taken while the VM runs cannot be restored; a file-system backup of a ROVS VM completes with an empty disk; a Kasten export to object storage fails after the local backup succeeds, leaving no off-cluster copy" -->

Install OADP on a ROVS cluster, connect it to IBM Cloud Object Storage, and back up and restore a VM with CSI snapshots, avoiding the empty-disk trap.

By the end of this page you have OADP installed on a ROVS cluster, connected to IBM Cloud Object Storage, and a VM backed up and restored with CSI snapshots.

![Diagram: Velero backs up a VM disk through CSI snapshots into an Object Storage bucket; the file-system backup skips the block disk and leaves it blank.](images/105/oadp-two-paths.drawio.svg)

[Download the diagram](images/105/oadp-two-paths.drawio.svg) to edit it in draw.io.

The diagram shows a VM disk, a block PVC on ODF RBD in the namespace `my-project`, and Velero in the namespace `openshift-adp` with the plugins `aws`, `openshift`, `csi` and `kubevirt`. On the working path, `defaultVolumesToFsBackup: false` lets the `csi` plugin take a CSI snapshot. It uses the VolumeSnapshotClass `ocs-storagecluster-rbdplugin-snapclass`, which carries the label `velero.io/csi-volumesnapshot-class=true`. The disk data goes to the bucket at `s3.eu-de.cloud-object-storage.appdomain.cloud`, with the prefix `velero`. On the dashed path, `defaultVolumesToFsBackup: true` skips the block volume. Only the launcher pod's ephemeral volumes are backed up, so the restored disk is blank, and the backup reports `Completed` with warnings.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **ODF** (OpenShift Data Foundation): the storage that runs on local NVMe in your workers. On ROVS with ODF, VM disks are on `ocs-storagecluster-ceph-rbd-virtualization`.
- **CSI** (Container Storage Interface): the mechanism behind VolumeSnapshots. VM snapshots use the CSI VolumeSnapshot mechanism.
- **OADP** (OpenShift API for Data Protection): Red Hat's backup component for OpenShift, based on the Velero open-source project. It provides namespace-level backup and restore of Kubernetes resources and persistent volumes.
- **Velero**: the open-source backup project that OADP is based on. IBM's backup agent also runs a Velero.
- **CRD** (CustomResourceDefinition): the object that defines a kind of resource, such as a Velero `Backup`. Deleting a CRD deletes every object of that kind.
- **COS**: IBM Cloud Object Storage, the bucket that OADP and Kasten write backups to.
- **ODF Regional DR**: a disaster-recovery design in which ODF replicates the volumes and RHACM orchestrates failover. IBM's design material uses OADP to capture the resource definitions.
- **Kasten K10**: Veeam Kasten, formerly Kasten K10, an enterprise Kubernetes backup platform.

## Where these come from

IBM statements on this page come from
[ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads)
and
[Backing up and restoring applications](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-backup).

## OADP (OpenShift API for Data Protection)

OADP is Red Hat's backup component for OpenShift, based on the **Velero** open-source project. It provides namespace-level backup and restore of Kubernetes resources and persistent volumes.

Roughly equivalent to vSphere Replication used for disaster recovery, rather than a full-featured backup product (an approximate mapping for orientation, not an IBM statement). OADP handles the fundamentals but lacks advanced features like incremental-forever backups or instant VM recovery.

### How OADP works

1. OADP backs up all Kubernetes resources in a namespace (VMs, Services, ConfigMaps, etc.) to an object storage bucket (IBM Cloud Object Storage on ROVS).
2. Persistent volumes are backed up using CSI snapshots or Restic/Kopia file-level backup.
3. To restore, OADP recreates the Kubernetes resources and restores the volume data.

### A file-system backup of a ROVS VM leaves an empty disk

`defaultVolumesToFsBackup: true` is the setting most OADP guides reach for, because it needs no snapshot support.

!!! danger "Back up a ROVS VM the obvious way and you get an empty disk, with no error"
    On ROVS, `defaultVolumesToFsBackup: true` **silently skips the VM's disk**. A ROVS VM's root volume is `volumeMode: Block` on ODF RBD, and file-system backup cannot read a block volume:

    ```
    level=warning msg="volume root declared in pod .../virt-launcher-vm-backup-test-...
    is a block volume. Block volumes are not supported for fs backup, skipping"
    ```

    That is a **warning**. The backup reports:

    ```
    PHASE       ITEMS    ERRORS   WARNINGS
    Completed   60/60    0        2
    ```

In one run, the backup completed, the namespace was deleted, the restore completed, and the `VirtualMachine` came back and reported **`Running`** -- and its disk was blank. `guestfish` against the restored volume returned *"no operating system was found on this disk"*, and the guest never reached a login prompt because there was nothing to boot.

The backup summary and the restore summary were both green, the VM was running, and no data was there. The only signal was two warnings that have to be read in the logs. The volumes that *were* backed up were the launcher pod's ephemeral ones -- `container-disks`, `sockets`, `hotplug-disks`, `ephemeral-disks`. None of them is the VM.
<!-- ev: run-summary-oadp -->

### The method that works: CSI snapshots

Use `defaultVolumesToFsBackup: false` and let the `csi` plugin do it. One thing must be set up first, and without it the CSI path silently does nothing either -- Velero only uses a `VolumeSnapshotClass` that carries its label:

```bash
oc label volumesnapshotclass ocs-storagecluster-rbdplugin-snapclass \
  velero.io/csi-volumesnapshot-class=true
```

```yaml
apiVersion: velero.io/v1
kind: Backup
metadata:
  name: vm-backup
  namespace: openshift-adp
spec:
  includedNamespaces: [my-project]
  defaultVolumesToFsBackup: false      # the whole point
  storageLocation: <your-dpa>-1
  ttl: 24h0m0s
```

On a running Fedora VM with a 30 GiB disk, the backup and restore gave these results:

| Step | Time | Result |
|---|---|---|
| Backup | **22 s** | `Completed`, 1 CSI snapshot attempted, 1 completed, **0 warnings, 0 errors** |
| Namespace deleted | -- | VM, PVC and all objects gone |
| Restore | **23 s** | `Completed`, VM `Running` |

Table: OADP backup and restore of a running Fedora VM with a 30 GiB disk

A token written into the guest before the backup was read back out of the restored disk and matched exactly.
<!-- ev: run-summary-oadp -->

### Two traps on ROVS

`oc get backup` does not mean Velero's backup. Three CRDs are called `backups` on a ROVS cluster -- `config.openshift.io` (OpenShift's own), `postgresql.cnpg.noobaa.io` (installed by ODF), and `velero.io`. `oc` picks one of the others and tells you your backup does not exist. Always spell it out:

```bash
oc get backups.velero.io -n openshift-adp
oc get restores.velero.io -n openshift-adp
```

Do not use `/dev/disk` as a `devicePath` when attaching a VM's block PVC to a debug pod. That path already exists on the host and the kubelet refuses the pod with *"privileged container was configured with a device container path that already exists on the host"*. Use something like `/dev/vmdisk`.

### Where OADP fits on ROVS

IBM's design material positions OADP as the **Kubernetes-metadata half of a disaster-recovery pairing** -- ODF Regional DR replicating the volumes, RHACM orchestrating failover, OADP capturing the resource definitions. It does not present OADP as a standalone VM backup product, and in IBM's Regional DR runbook it is listed as an **optional** operator that you, not IBM, are responsible for updating, monitoring and reinstalling. See [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md).

For scheduled, retained, application-consistent VM backups, IBM's published path is Veeam Kasten, described in [Kasten K10](106-kasten-k10-backup-for-rovs-vms.md#kasten-k10).

## Install OADP and connect it to IBM Cloud Object Storage

OADP is installed via the Operator Hub in the OpenShift console. It installs from OperatorHub in the normal way and is not one of the blocked add-on operators. The Red Hat-supported package is **`redhat-oadp-operator`** from the `redhat-operators` catalogue -- verified present on a live ROVS cluster at 4.21.27. A `oadp-operator` package also appears in the Community Operators catalogue; that is the upstream build, not the supported one.

OADP was installed and used on a ROVS cluster as `oadp-operator.v1.5.8`, channel `stable`. Subscription to CSV `Succeeded` took under two minutes.
<!-- ev: run-summary-oadp -->

OADP works against IBM Cloud Object Storage, which is the pairing that matters here and is not something Red Hat's documentation covers. Two details do the work:

- **Credentials are HMAC keys, not an API key.** Create the service credential with `--parameters '{"HMAC":true}'`, then write `aws_access_key_id` and `aws_secret_access_key` into a file and load it as the `cloud-credentials` secret. An ordinary COS service key has no HMAC pair and will not do.
- **Use the regional S3 endpoint with path-style addressing**, for example `https://s3.eu-de.cloud-object-storage.appdomain.cloud` with `s3ForcePathStyle: "true"` and `region: eu-de`.

```yaml
# the part of the DataProtectionApplication that points at COS
backupLocations:
  - velero:
      provider: aws
      default: true
      credential:
        name: cloud-credentials
        key: cloud
      objectStorage:
        bucket: <your-bucket>
        prefix: velero
      config:
        region: eu-de
        s3ForcePathStyle: "true"
        s3Url: https://s3.eu-de.cloud-object-storage.appdomain.cloud
```

Include the **`kubevirt`** plugin alongside `openshift`, `csi` and `aws`. The `BackupStorageLocation` reached `Available` within a minute of the DPA reconciling.

After installation, you create a `DataProtectionApplication` CR that configures the backup storage location:

```yaml
apiVersion: oadp.openshift.io/v1alpha1
kind: DataProtectionApplication
metadata:
  name: oadp-dpa
  namespace: openshift-adp
spec:
  configuration:
    velero:
      defaultPlugins:
        - aws          # required: `provider: aws` below names this object-store plugin
        - openshift
        - csi
        - kubevirt
  backupLocations:
    - velero:
        provider: aws
        default: true
        objectStorage:
          bucket: my-backup-bucket
          prefix: oadp
        config:
          region: us-south
          s3ForcePathStyle: "true"
          s3Url: https://s3.us-south.cloud-object-storage.appdomain.cloud
        credential:
          name: cloud-credentials
          key: cloud
```

### Create a backup and restore it

Back up a namespace and watch the backup:

```bash
# Back up an entire namespace
oc create -f - <<EOF
apiVersion: velero.io/v1
kind: Backup
metadata:
  name: my-namespace-backup
  namespace: openshift-adp
spec:
  includedNamespaces:
    - my-namespace
  storageLocation: oadp-dpa-1
EOF

# Monitor backup progress
# backups.velero.io: a bare `backup` can resolve to config.openshift.io's Backup
oc get backups.velero.io -n openshift-adp my-namespace-backup -w
```
<!-- ev: backup-resource-name -->

Restore the namespace:

```bash
# Restore the namespace
oc create -f - <<EOF
apiVersion: velero.io/v1
kind: Restore
metadata:
  name: my-namespace-restore
  namespace: openshift-adp
spec:
  backupName: my-namespace-backup
  includedNamespaces:
    - my-namespace
EOF
```

## Next steps

- [106 -- Back up ROVS VMs with Veeam Kasten K10 and IBM COS](106-kasten-k10-backup-for-rovs-vms.md) -- the other option IBM documents for scheduled VM backup.
