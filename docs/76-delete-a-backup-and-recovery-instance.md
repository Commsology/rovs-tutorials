# Delete an IBM Cloud Backup and Recovery instance
<!-- evidence: executed cluster=rovs-prod date=2026-10-20 note="An IBM Backup and Recovery instance in au-syd that protected a ROVS cluster was deleted in IBM's documented order: protection groups with their snapshots, source registration, data source connection, then the instance. The cluster-side connector and registration service account were removed by hand. The service removed its own agent namespace when the source was unregistered. The instance delete command returned a 504 but the instance went to pending_reclamation, scheduled for permanent removal seven days later. Not run: reclamation-restore, reclamation-delete, deleting the instance before its groups, deleting a registration whose cluster is already gone." -->
<!-- style: v1 -->

Delete an IBM Cloud Backup and Recovery instance that protects a ROVS cluster, in the order of the steps, then remove the pieces it leaves on the cluster.
<!-- ev: chapter-status -->

![Diagram: A Backup and Recovery instance and the pieces on the ROVS cluster, numbered in the order you remove them. The instance goes last.](images/76/delete-in-order.drawio.svg)

[Download the diagram](images/76/delete-in-order.drawio.svg) to open and edit it in draw.io.

Bold labels are removed in this chapter, in the order shown; grey labels are context.

1. Delete every protection group with its snapshots.
2. Unregister the cluster. The service removes the `brs-backup-agent` namespace itself.
3. Delete the data source connection.
4. Uninstall the connector Helm release and delete its namespace `ibm-brs-data-source-connector`.
5. Delete `brs-cl-role`, `brs-sa-token` and `brs-sa` on the cluster.
6. Delete the instance.

## Terms used in this tutorial

- **Instance**: an IBM Backup and Recovery service instance. Deleting the instance removes its default policies.
- **Tenant ID**: the identifier the `backup-recovery` commands need.
- **Protection group**: a group of protected objects in the instance. A deleted group stays in the list, with a name that starts with `_DELETED_`, while snapshots still belong to it.
- **Source registration**: the registration of the cluster as a Kubernetes source in the instance.
- **Data source connection**: a connection that has connectors. Delete a connection only when no source uses it, because its connectors can no longer reach the cluster.
- **Connector**: a Helm release on the cluster. The service does not remove it.
- **Reclamation**: the state (`pending_reclamation`) an instance enters when it is deleted. IBM keeps the instance until then.

**What you lose.** Deleting a protection group with `--delete-snapshots=true` deletes its backups. IBM's own clean-up steps say the backup data of a protection group is kept "according to the retention policy unless explicitly deleted" ([IBM: Backup and Recovery CLI, step 18](https://cloud.ibm.com/docs/backup-recovery?topic=backup-recovery-backup-recovery-cli-intro)). So deleting the group without that flag leaves the data behind in an instance you are about to delete.

!!! warning "Check who owns the instance first"
    An instance can serve more than one cluster and more than one team. List the protection groups and
    the registered sources before you delete anything. In the instance used here, two groups were live and
    three were already marked deleted, and there was one source.

## Before you begin

- The IBM Cloud CLI with the `backup-recovery` plugin, logged in to the account.
- The instance's tenant ID. `ibmcloud resource service-instance <name> --output json` shows it under `extensions.tenant-id`. **The commands need it with a trailing slash**, `<tenant>/`. Without the slash, a command failed with an error about a missing token, although the token was fine.
<!-- ev: tenant-id-slash -->
- `oc` (and `helm`) on the cluster that was registered.

The plugin keeps **one** service URL for all commands. Point it at the instance you are deleting:

```bash
G=<instance GUID>; REGION=<region of the instance>
ibmcloud backup-recovery config set service-url https://$G.$REGION.backup-recovery.cloud.ibm.com/v2
ibmcloud backup-recovery config set connector-service-url https://$G.$REGION.backup-recovery.cloud.ibm.com
T="<tenant>/"
```

This changes a setting that is shared by every session on the machine, and it stays set to the deleted instance afterwards. Set it again when you work with another instance.

## Step 1: See what the instance holds

```bash
ibmcloud backup-recovery protection-group list --xibm-tenant-id $T
ibmcloud backup-recovery protection-policy list --xibm-tenant-id $T
ibmcloud backup-recovery protection-source registrations-list --xibm-tenant-id $T
ibmcloud backup-recovery data-source-connection list --xibm-tenant-id $T
```

The instance held five protection groups, two live and three whose names start with `_DELETED_`. It also held four policies (`Gold`, `Silver`, `Bronze`, `Basic`), one Kubernetes source registration, and one data source connection with two connectors.
<!-- ev: delete-order -->

## Step 2: Delete every protection group, with its snapshots

```bash
ibmcloud backup-recovery protection-group delete --id <group id> --xibm-tenant-id $T \
  --delete-snapshots=true --force
```

Do this for the `_DELETED_` groups too: their snapshots are still stored until you delete them. All five commands printed `OK`, and the group list was then empty.
<!-- ev: delete-order -->

IBM's steps also delete the protection policy, and call that step optional. The policies were not deleted here: the four policies were the instance's defaults, and deleting the instance removes them.

## Step 3: Unregister the cluster

```bash
ibmcloud backup-recovery protection-source registration-delete --id <registration id> \
  --xibm-tenant-id $T --force
```

Within 20 seconds the registration list was empty. **The service removed the `brs-backup-agent-<uuid>` namespace from the cluster by itself.** It showed `Terminating` at the next check and was gone about a minute later. Nothing had to be done by hand for that namespace (observed on one cluster). This matters because IBM says a leftover `brs-backup-agent-<uuid>` namespace makes a later registration fail ([IBM: register Kubernetes or OpenShift](https://cloud.ibm.com/docs/backup-recovery?topic=backup-recovery-data-source-connector-iks-roks)).
<!-- ev: delete-order -->

## Step 4: Delete the data source connection

```bash
ibmcloud backup-recovery data-source-connection delete --connection-id <id> --xibm-tenant-id $T --force
```

IBM's page for the command says to delete a connection only when no source uses it, because its connectors can no longer reach the cluster. After the command the connection list was empty (`{}`).
<!-- ev: delete-order -->

## Step 5: Remove what is left on the cluster

The connector is a Helm release. The service did not remove it.

```bash
helm list -A | grep -i connector
helm uninstall <release> -n ibm-brs-data-source-connector
oc delete ns ibm-brs-data-source-connector          # helm uninstall leaves the empty namespace
```

IBM's registration steps also create a service account with **cluster-admin**, to make a bearer token ([IBM: register Kubernetes or OpenShift](https://cloud.ibm.com/docs/backup-recovery?topic=backup-recovery-data-source-connector-iks-roks)). On the cluster used here, they were still there. Remove them: the token in `brs-sa-token` is a cluster-admin credential with nothing left to use it for.

```bash
oc delete clusterrolebinding brs-cl-role
oc -n default delete secret brs-sa-token
oc -n default delete sa brs-sa
```

The names come from IBM's example. Check yours with `oc get clusterrolebinding | grep -i brs` first.

### Two more objects can stay after the agent is gone

The agent adds a StorageClass named `cohesity-dummy-storage-class` (provisioner `kubernetes.io/no-provisioner`). Its first backup of each storage type adds a VolumeSnapshotClass named `cohesity-vsc-<storage class>` (see [43](43-backup-and-snapshots.md)). On the lab production cluster, with the agent running, both were present. On the lab DR cluster, where the agent's namespace was already gone, `cohesity-dummy-storage-class` was still there. No `cohesity-vsc-*` class was left on that cluster.
<!-- ev: leftover-storage-classes -->

```bash
oc get sc | grep -i cohesity
oc get volumesnapshotclass | grep -i cohesity
```

Unregistering a source removed both objects that the agent had made. On the lab production cluster, within 26 seconds of running `registration-delete`, `cohesity-dummy-storage-class`, the class `cohesity-vsc-ibmc-vpc-file-3000-iops`, the `cohesity-dm` DaemonSet and the agent namespace were gone. A snapshot class from an earlier agent, `cohesity-vsc-ocs-storagecluster-ceph-rbd-virtualization`, and the StorageClass `cohesity-nfs-sc-<id>` of an old Cohesity cluster stayed. The `brs-cl-role` binding and `default/brs-sa` stayed too, as Step 5 describes.
<!-- ev: unregister-removes-classes -->
<!-- ev: leftover-status -->

## Step 6: Delete the instance

```bash
ibmcloud resource service-instance-delete <instance name> -f
```

**The command printed `FAILED ... Status code: 504; description: upstream request timeout`, and the delete had worked.** The instance no longer appeared in `ibmcloud resource service-instances`, and `ibmcloud resource service-instance <guid>` showed `pending_reclamation`. Check the state before you run the command again.
<!-- ev: delete-order -->

```bash
ibmcloud resource reclamations | grep backup-recovery
```

A second instance, deleted the same way (an eu-de one), returned `OK` and printed "deleted successfully"; the 504 did not repeat. On that one the service again removed the `brs-backup-agent-<uuid>` namespace itself when the source was unregistered, and its reclamation was `SCHEDULED` for seven days after the delete as well.
<!-- ev: delete-order -->

The reclamation of the first instance was `SCHEDULED` for seven days after the delete. Until then IBM keeps the instance; the general reclamation commands are `ibmcloud resource reclamation-restore` and `reclamation-delete`. IBM's general page says resources can "typically be restored within 3 days of deletion" and that the period varies by service ([IBM: Using resource reclamations](https://cloud.ibm.com/docs/account?topic=account-resource-reclamation)), so the seven days seen here is longer than IBM's general figure.
<!-- ev: delete-order -->
<!-- ev: not-covered -->

## Next steps

- [77 -- Back up a SQL Server database in a ROVS VM with IBM's agent](77-back-up-a-database-with-an-agent-in-the-vm.md): back up a database inside a VM with IBM's agent.
- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md): compare the other ways to back up VMs.

## Where these come from

- [IBM: Backup and Recovery CLI](https://cloud.ibm.com/docs/backup-recovery?topic=backup-recovery-backup-recovery-cli-intro): the clean-up steps and the retention of backup data.
- [IBM: register Kubernetes or OpenShift](https://cloud.ibm.com/docs/backup-recovery?topic=backup-recovery-data-source-connector-iks-roks): the registration steps and the `brs-backup-agent-<uuid>` namespace.
- [IBM: Using resource reclamations](https://cloud.ibm.com/docs/account?topic=account-resource-reclamation): the restore period for deleted resources.
