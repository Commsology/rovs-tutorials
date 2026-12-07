# Restore the RackWare RMM from an OADP backup on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="Run by this series' RackWare proof of concept on rovs-test-cluster. Part 1 (build the RMM) run 18-19 September 2026, licence in use by 20 September. Part 2: OADP backup run 19 September 2026 and its record read back from the cluster on 27 September; a VirtualMachineSnapshot of the RMM was taken. Restore onto the DR cluster run by the proof of concept 5-6 October 2026 (tests 52 and 53). NOT run: a same-cluster restore, the snapshot rollback, and rwadm backup/restore. Part 3 (second sync node) run 23-25 September 2026." -->
<!-- style: v1 danger=2 reason="answering No to installer question 5 or 9 makes a later recovery fail; an enabled node breaks passthrough direct syncs and strands the target" -->

Restore the RackWare RMM onto a second cluster from an OADP backup, with the network, VNI and MAC built first. `rwadm backup` failed on this build.

!!! warning "Read this before the steps"
    **Step 7 was run and failed.** `rwadm restore` was not run.

![Diagram: the RMM backup in the bucket is read by a second OADP install on the DR cluster and restored into the namespace rackware-dr, with the network, VNI and MAC built beforehand.](images/87/oadp-restore-flow.drawio.svg)

[Download the diagram](images/87/oadp-restore-flow.drawio.svg) to edit it in draw.io.

The diagram shows the source cluster, whose VM `rackware-rmm` in `rackware-spike` was backed up into the bucket `rackware-rovs-poc-backup`. The DR cluster reads the bucket through a second OADP install in its own namespace, because the cluster's own OADP has no node agent. The backup location is read-only on the DR cluster. OADP restores the VM `rackware-rmm` into the namespace `rackware-dr`, with `runStrategy: Halted` at restore, and the images disk `rwzpool`. A dashed box lists what the backup does not hold and you build first: the localnet `cudn-rackware-spike`, a VNI with a reserved address attached with `--cluster-id`, and the new MAC set on the VM.

## Terms used in this tutorial

- **RMM** (RackWare Management Module): the RackWare server that this series builds as a virtual machine on a ROVS cluster.
- **OADP**: Red Hat's backup operator for OpenShift, built on Velero. Its objects are in the `velero.io` API group.
- **Localnet**: the kind of OpenShift network that gives a virtual machine a real VPC address. See [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md).
- **VNI** (virtual network interface): the VPC interface for each machine. It holds that machine's reserved address and MAC ([14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md)).
- **`rwzpool`**: the RMM's storage pool, on its second disk.
- **DR cluster**: the lab DR cluster used for the restore, in the same account and region as the first cluster.

## Before you start

The previous page, [86 -- Back up the RackWare RMM to Object Storage with OADP on ROVS](86-back-up-the-rackware-rmm.md), leaves you with an OADP backup of the RMM in object storage, `rackware-spike-post-install`, and a `VirtualMachineSnapshot`. The backup was taken **before** the licence was applied. You do not repeat steps 1 to 5 of that page on the cluster that holds the backup.

- `oc` logged in to the cluster that runs the RMM. Confirm the cluster before every write.
- `ibmcloud` logged in, with the resource group `Default`.
- `.env` holds the object storage keys listed in step 1 of [86 -- Back up the RackWare RMM to Object Storage with OADP on ROVS](86-back-up-the-rackware-rmm.md).

## The licence is a separate problem

**The RackWare licence is generated from the machine it runs on.** An OADP restore of the RMM onto the DR cluster (same account and region, new address and MAC) kept the licence valid, with the same licence file and no `rwadm relicense`. After each boot the licence showed `Temporarily disabled (Reason: NTP Error ...)` until RackWare was restarted. RackWare's 7.7 guides do not say either way.
<!-- ev: licence-after-restore -->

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

The commands in this page use these names written out in full.

## Restore on another cluster

An OADP backup of the RMM was restored onto the DR cluster once. The licence stayed valid, `rwzpool` came back, and the copy synced, failed over and failed back a source. The restore took 7 h 58 min 31 s: the boot disk 19 min 55 s, and the images disk (1.65 TB) about 7 h 58 min at about 57 MB/s.
<!-- ev: dr-restore -->
<!-- ev: same-cluster-not-run -->

Steps 1 to 6 are the ones that run used, with its names. The restore goes into a new namespace, `rackware-dr`, and changes the machine's network and MAC as it is restored.
<!-- ev: steps-as-run -->

```sh
NS_OLD=rackware-spike                 # the RMM's namespace on the original cluster
NS=rackware-dr                        # its namespace on the new cluster
ADP_NS=rackware-adp                   # a second OADP install on the new cluster
NAD=cudn-rackware-dr-rmm              # the new cluster's localnet for the RMM
```

### Step 1: Install OADP on the new cluster, with a node agent

The restore needs an OADP install with a node agent, which copies the disk data back. The DR cluster's own OADP (`openshift-adp`) belongs to Regional DR and has no node agent, so a second OADP was installed beside it, in its own namespace, at the same version as the original (1.5.8). Its backup location is the original's bucket and prefix, read-only, so the new cluster cannot write over the backups.

```sh
oc create namespace $ADP_NS
oc apply -f - <<EOF
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata: {name: $ADP_NS, namespace: $ADP_NS}
spec:
  targetNamespaces: [$ADP_NS]
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata: {name: redhat-oadp-operator, namespace: $ADP_NS}
spec:
  channel: stable
  name: redhat-oadp-operator
  source: redhat-operators
  sourceNamespace: openshift-marketplace
  installPlanApproval: Manual
  startingCSV: oadp-operator.v1.5.8
EOF
oc patch installplan $(oc get installplan -n $ADP_NS -o jsonpath='{.items[0].metadata.name}') \
    -n $ADP_NS --type merge -p '{"spec":{"approved":true}}'
oc get csv oadp-operator.v1.5.8 -n $ADP_NS -w        # until Succeeded
```

Copy the object storage credentials from the original cluster without printing them (`OLD_CTX` is the original cluster's context), then create the DataProtectionApplication:

```sh
oc --context $OLD_CTX get secret cloud-credentials -n openshift-adp -o json |
  jq '{apiVersion,kind,type,data,metadata:{name:"cloud-credentials",namespace:"'$ADP_NS'"}}' |
  oc apply -f -

oc apply -f - <<EOF
apiVersion: oadp.openshift.io/v1alpha1
kind: DataProtectionApplication
metadata: {name: dpa-rackware, namespace: $ADP_NS}
spec:
  configuration:
    nodeAgent: {enable: true, uploaderType: kopia}
    velero:
      defaultPlugins: [openshift, aws, csi, kubevirt]
      disableFsBackup: false
  backupLocations:
  - velero:
      provider: aws
      default: true
      accessMode: ReadOnly
      credential: {key: cloud, name: cloud-credentials}
      objectStorage: {bucket: rackware-rovs-poc-backup, prefix: velero}
      config: {profile: default, region: eu-de, s3ForcePathStyle: "true",
               s3Url: "https://s3.direct.eu-de.cloud-object-storage.appdomain.cloud"}
EOF
```

### Step 2: Wait for the new cluster to find the backup

```sh
oc get backupstoragelocations.velero.io,ds -n $ADP_NS
oc get backups.velero.io -n $ADP_NS
```

The backup location showed `Available`, the node agent ran on every worker, and the backup was listed after about a minute, with no further action. If it does not appear, the bucket, prefix, region or credentials do not match.

A backup of the RMM's 1.65 TB images disk needs a longer item limit than OADP's default of 4 hours, which stopped the first attempt. The backup that was restored here was taken with `itemOperationTimeout: 12h0m0s`.

### Step 3: Build what the backup does not contain

The backup holds Kubernetes objects only. Before the restore, build these on the new cluster:

1. **The VPC virtual network interface.** Create one with a reserved address on a new subnet, as in step 9 of [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md), and attach it to the cluster, not to one worker, so that it can follow the machine between workers:

    ```sh
    ibmcloud ks vni attach baremetal --cluster-id <new cluster> --vni <id> --vlan <n>
    NEW_MAC=$(ibmcloud is virtual-network-interface <name> --output json | jq -r .mac_address)
    ```

    The new interface has a different MAC from the original, and you cannot choose it. Step 4 puts it on the restored machine.

2. **The namespace and the localnet network.** Create the namespace `$NS` and a localnet network named `$NAD` for it on the interface's VLAN. See step 7 of [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md), and [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md#step-3-namespace-and-vm-network) (Part 1, Step 3) for a localnet on a second cluster.

### Step 4: Restore the machine stopped, on its new network

A resource modifier changes three things as the machine is restored: `runStrategy` to `Halted`, so that it does not start on the old network; the localnet network name to `$NAD`; and the card's `macAddress` to the new interface's MAC. The `test` operations stop the patch if the cards are not in the expected order:

```sh
cat > modifiers.yaml <<EOF
version: v1
resourceModifierRules:
- conditions:
    groupResource: virtualmachines.kubevirt.io
    resourceNameRegex: "^rackware-rmm\$"
  patches:
  - {operation: replace, path: "/spec/runStrategy", value: "Halted"}
  - {operation: test, path: "/spec/template/spec/networks/1/name", value: "net-0"}
  - {operation: replace, path: "/spec/template/spec/networks/1/multus/networkName", value: "$NAD"}
  - {operation: test, path: "/spec/template/spec/domain/devices/interfaces/1/name", value: "net-0"}
  - {operation: replace, path: "/spec/template/spec/domain/devices/interfaces/1/macAddress", value: "$NEW_MAC"}
EOF
oc create configmap rmm-move-modifiers -n $ADP_NS --from-file=modifiers.yaml

oc apply -f - <<EOF
apiVersion: velero.io/v1
kind: Restore
metadata: {name: rackware-rmm-move-restore, namespace: $ADP_NS}
spec:
  backupName: <the backup>
  namespaceMapping: {$NS_OLD: $NS}
  restorePVs: true
  itemOperationTimeout: 12h0m0s
  resourceModifier: {kind: ConfigMap, name: rmm-move-modifiers}
EOF

oc get restores.velero.io -n $ADP_NS
oc get vm,pvc -n $NS
```

The restore reached `Completed` with four warnings, one for each CRD the cluster already had, the machine `Stopped`, and both claims bound. It took 7 h 57 min 37 s on one run and 7 h 58 min 31 s on another.

### Step 5: Start the machine and check its storage pool

```sh
oc patch vm rackware-rmm -n $NS --type merge -p '{"spec":{"runStrategy":"Always"}}'
virtctl ssh -n $NS root@vmi/rackware-rmm -i ~/.ssh/rackware_key --command 'ip -br a; rwadm status; zpool list'
```

SSH through the cluster answered 37 seconds after the start, and `rwzpool` was `ONLINE`. If it is missing, the second disk did not restore.

The routes inside the guest are still the original cluster's: the pod and service ranges on the pod card, and the old gateway on the VPC card. Reach the machine through the cluster until they are changed to the new cluster's values. The guest binds its VPC card by device name (`DEVICE=eth1`), not by MAC, if you did the step "Stop the guest pinning its MAC" in [84 -- Build the RackWare RMM virtual machine on ROVS](84-rackware-rmm-virtual-machine.md), so the new MAC needed no change inside it.
<!-- ev: hwaddr-reboot -->

### Step 6: Check the licence

```sh
virtctl ssh -n $NS root@vmi/rackware-rmm -i ~/.ssh/rackware_key --command "rw rmm show | sed -n '/License Data/,\$p'"
```

The licence survived the move to the DR cluster (`Valid`, `0/10 remain`, same licence file). At each boot it showed an NTP error until RackWare was restarted (`rwadm restart`; `rwadm force-stop` then `rwadm start` if a DR policy is active). Making RackWare start after the clock is in sync removed the error. Run these on the restored RMM:

```sh
mkdir -p /etc/systemd/system/rackware.service.d
printf '[Unit]\nWants=chrony-wait.service\nAfter=chrony-wait.service time-sync.target\n' \
  > /etc/systemd/system/rackware.service.d/wait-for-clock.conf
systemctl enable chrony-wait.service; systemctl daemon-reload
```

After a reboot with this file, `chrony-wait` took 8 seconds and the licence showed `Valid` with no restart.
<!-- ev: licence-after-move -->

If the licence does not come back, make a new request file with `rwadm relicense`, and email it to `licensing@rackwareinc.com`.

## RackWare's own database backup

### Step 7: Try rwadm backup

This is separate from the OADP restore in Steps 1 to 6. RackWare can back up its own database:

```sh
rwadm backup /root/rmm-db-backup.tgz
```

This is described as saving the list of protected machines and their settings. It does not save the machine or the images in the storage pool. The intended use is with a rebuild: install a new RMM, get a new licence, then restore the database instead of entering everything again.

On RMM `7.7.4.19` (RHEL 8.10, GNU tar 1.30), `rwadm backup /root/rmm-db-backup.tgz` failed. It stopped RackWare, printed `tar: '--same-order' cannot be used with '-c'` and `FATAL: could not create backup. aborting.`, started RackWare again, and wrote no file. It ran twice, with the same result. **Do not count on `rwadm backup` as a way to save the RMM's database on this build.** `rwadm restore` was not run, because there is no file to restore. Use the OADP backup of the whole machine instead.
<!-- ev: rwadm-backup-fails -->

## If something goes wrong

Only the first four rows come from the backup run. The others are expected causes, except as noted in Restore on another cluster.

| You see | It means | Do |
|---|---|---|
| `oc get backup` returns "not found" | The short name resolves to a different OpenShift resource | Use `oc get backups.velero.io -n openshift-adp` |
| An operator list shows "Succeeded", but OADP does not work | Another operator shows that word | Wait on `oc rollout status deploy/openshift-adp-controller-manager -n openshift-adp` |
| The backup location is not `Available` | OADP cannot reach the bucket | Check the endpoint. If the cluster cannot reach `s3.direct.`, remove `direct.` from the name |
| The backup stays in `WaitingForPluginOperations` for a long time | It is copying every block of every disk | Watch `datauploads`. Remove large files before the next backup (step 7 of [86 -- Back up the RackWare RMM to Object Storage with OADP on ROVS](86-back-up-the-rackware-rmm.md)) |
| On the new cluster, the backup does not appear | The bucket, prefix, region or credentials do not match | Compare the step 4 values of [86 -- Back up the RackWare RMM to Object Storage with OADP on ROVS](86-back-up-the-rackware-rmm.md) on both clusters |
| The restored machine has no network | No localnet network with the same name, or the MAC does not match the new VPC interface | Step 3, items 1 and 3 |
| The guest has no address after the MAC change | `HWADDR=` is in `ifcfg-eth1` | Remove the `HWADDR` line and reboot |
| `rwzpool` is missing after the restore | The second disk did not restore | Check `oc get pvc -n rackware-spike` |
| `rw rmm show` fails on the moved RMM | The licence is tied to the old machine | `rwadm relicense`, then email the file to `licensing@rackwareinc.com` |

Table: Symptoms when you restore the RMM, the cause, and what to do

## Afterwards

- The OADP backup expires after 90 days (`ttl: 2160h`).
- A snapshot from step 6 of [86 -- Back up the RackWare RMM to Object Storage with OADP on ROVS](86-back-up-the-rackware-rmm.md) stays until you delete it.
- On a new cluster, leave the backup location `ReadOnly`.
- Do not leave the RMM powered off for more than 8 days, or its licence expires.

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [88 -- Add a second RackWare sync node to the RackWare RMM on ROVS](88-add-a-second-rackware-sync-node.md) -- a second machine that does RackWare's copying.
- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- uses this RMM to fail machines over to a second cluster and back.
- [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md) -- Warm and Hot targets, Pilot Light with the RMM inside the cluster, and recovery points.
- [69 -- Prepare a Windows source for RackWare RMM on ROVS](69-rackware-dr-windows-sources-and-testing-a-dr-copy.md) -- protecting Windows machines, and testing a DR copy.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what these results mean for a DR design, and what it costs.
- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) -- OADP and snapshots for ordinary virtual machines.
