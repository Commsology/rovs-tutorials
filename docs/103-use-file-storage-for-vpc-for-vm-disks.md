# Use File Storage for VPC for VM disks on ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-10-19 -->
<!-- style: v1 -->

Use File Storage for VPC, the alternative to ODF on ROVS: its storage classes and CDI profiles, the IAM access its driver needs, and snapshots and clones.

By the end of this page you know how File Storage for VPC compares with ODF, which storage classes and IAM access its driver needs, and which snapshot and clone uses were tested.

The VMware comparisons on this page are an approximate mapping for orientation, not an IBM statement.

![Diagram: a PVC on an ibmc-vpc-file storage class is served by the CSI pods in kube-system, which need an IAM token from the cluster's trusted profile and VPC API roles to create a file share.](images/103/file-csi-iam.drawio.svg)

[Download the diagram](images/103/file-csi-iam.drawio.svg) to edit it in draw.io.

The diagram shows a PVC that uses a StorageClass named `ibmc-vpc-file-*`. The CSI controller pod (`ibm-vpc-file-controller-sa`) and node pod (`ibm-vpc-file-node-sa`) run in the namespace `kube-system`. They get an IBM Cloud IAM token from the cluster's trusted profile, which needs one link for each service account. They then call the VPC API, which looks up the subnet and creates the share. That needs Viewer on the resource group, and Editor and Share Snapshot Operator on `is`. The share is the result. Two dashed boxes show the failures. Without a link, IAM returns 400 with `Selected trusted profile not eligible` and the PVC stays `Pending`. Without the roles, the driver gets `not_authorized` when it lists subnets, then `shares_access_forbidden`.

## Terms used in this tutorial

- **ROVS**: OpenShift Virtualization Service on IBM Cloud.
- **ODF** (OpenShift Data Foundation): a Ceph-based software-defined storage platform that runs on your ROVS bare metal workers.
- **NVMe**: the local solid-state drives in the bare metal workers. ODF pools them.
- **StorageClass**: a storage profile. It determines the Ceph pool, the replication policy and the volume characteristics.
- **PVC** (PersistentVolumeClaim): a request for storage. The PVC binds to a PersistentVolume (PV) that Ceph provisions dynamically.
- **CDI** (Containerized Data Importer): the component that creates a PVC for a DataVolume and fills it.
- **DataVolume**: an abstraction from CDI that simplifies getting data into a PVC.
- **RBD** (RADOS Block Device): the Ceph block storage that VM disks use.
- **CSI** (Container Storage Interface): the driver interface that handles the PVC-to-storage mapping.
- **IAM** (Identity and Access Management): IBM Cloud access control. A trusted profile says what its holder may do. A link says who is allowed to become the holder.

## Where these come from

This page cites [Setting up snapshots for File Storage for VPC](https://cloud.ibm.com/docs/openshift?topic=openshift-vpc-volume-snapshot-file), the [storage class reference](https://cloud.ibm.com/docs/openshift?topic=openshift-storage-file-vpc-sc-ref), the [add-on change log](https://cloud.ibm.com/docs/openshift?topic=openshift-cl-add-ons-vpc-file-csi-driver) and the [VPC File apps page](https://cloud.ibm.com/docs/openshift?topic=openshift-storage-file-vpc-apps).

## File Storage for VPC: The Alternative to ODF {#file-storage-for-vpc-the-alternative-to-odf}

**File Storage for VPC** is the other storage option you can select when ordering a ROVS cluster. It is network-attached file storage rather than local NVMe, so the trade-offs are close to the ones a VMware administrator already knows from choosing NFS over vSAN.

Table: ODF compared with File Storage for VPC

| | ODF | File Storage for VPC |
|---|---|---|
| Backing | Local NVMe on the workers | VPC network-attached file storage |
| Performance | High (local disks) | Moderate (network storage) |
| Snapshots | Supported | Beta, per IBM. A VM snapshot and a restore that booted worked ([below](#settled-snapshots)) |
| Cloning | Supported | A CDI clone from one VPC File disk to another booted ([below](#settled-snapshots)) |
| Live migration | Supported | Supported, with the storage profile configured correctly |
| Best for | Production workloads | Non-production, development, test, lower-I/O workloads |

IBM's comparison table says snapshots and cloning are not supported. On the cluster tested both worked, once the storage driver had the IAM role `Share Snapshot Operator`. [Snapshots and clones on File Storage for VPC](#settled-snapshots) below has the test.

### IBM's own pages disagree about File Storage for VPC

The ODF-versus-File-Storage table takes the stricter reading. Know this before you make a permanent, create-time choice on IBM's word:

- The storage comparison table on `openshift-virt-storage-setup` says snapshots and cloning are flatly **"Not supported"** on VPC File Storage. `openshift-virt-vpc-file-vm-create` says only that *"snapshot and cloning support differs from OpenShift Data Foundation"*.
- `openshift-rovs-limitations` says **"All storage is provided through ODF with local disks"**, while `openshift-rovs-cluster-create` offers File Storage for VPC as a Beta alternative at cluster creation.

This series assumes the stricter reading, because the choice cannot be undone. See [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md). If you are considering File Storage for VPC for anything that needs snapshots, check the cluster yourself once it is built:

```bash
oc get volumesnapshotclass
oc get storageprofile.cdi.kubevirt.io -o yaml
```

For reference, an **ODF-only** ROVS cluster served exactly two snapshot classes:
<!-- ev: snapshot-classes-odf-only-and-with-file -->

```
NAME                                        DRIVER
ocs-storagecluster-cephfsplugin-snapclass   openshift-storage.cephfs.csi.ceph.com
ocs-storagecluster-rbdplugin-snapclass      openshift-storage.rbd.csi.ceph.com
```

A cluster with the `vpc-file-csi-driver` add-on as well served four: the two ODF classes, plus `ibmc-vpcfile-snapshot-delete` and `ibmc-vpcfile-snapshot-retain`. Snapshot classes for File Storage for VPC therefore do get created. That does not settle the question of whether snapshots are supported. A snapshot class existing is not the same as snapshots being supported for VM workloads on that storage, and IBM's pages still disagree with each other on the second point. Check your own cluster, then get the support position in writing.

### You can have both

ODF and File Storage for VPC are usually presented as alternatives, and the ordering flow reads that way. They are not exclusive: a cluster can carry both. One cluster had both: four ODF classes and seventeen File Storage classes side by side, with `ocs-storagecluster-ceph-rbd-virtualization` still the default virtualization class.
<!-- ev: both-odf-and-file -->

On a CLI-built cluster neither is selected at creation; both arrive as add-ons afterwards. See [04](04-ordering-a-rovs-cluster.md) for what that means for ordering.

## Storage classes and CDI profiles for File Storage for VPC

### Storage classes

IBM's [storage class reference](https://cloud.ibm.com/docs/openshift?topic=openshift-storage-file-vpc-sc-ref) lists the classes and what each sets. On a ROVS cluster, the add-on created 19:
<!-- ev: file-storage-classes -->

Table: Storage classes the VPC File CSI add-on created

| Classes | Profile, IOPS | Reclaim, binding |
|---|---|---|
| `ibmc-vpc-file-500-iops`, `-1000-iops`, `-3000-iops`, `-min-iops`, `-eit` | `dp2`; 500, 1000, 3000, size-based, 1000 | `Delete`, `Immediate` |
| `ibmc-vpc-file-retain-500-iops`, `-1000-iops`, `-3000-iops` | `dp2`; 500, 1000, 3000 | `Retain`, `Immediate` |
| `ibmc-vpc-file-metro-500-iops`, `-1000-iops`, `-3000-iops` | `dp2`; 500, 1000, 3000 | `Delete`, `WaitForFirstConsumer` |
| `ibmc-vpc-file-metro-retain-500-iops`, `-1000-iops`, `-3000-iops` | `dp2`; 500, 1000, 3000 | `Retain`, `WaitForFirstConsumer` |
| `ibmc-vpc-file-regional`, `-regional-max-bandwidth`, `-regional-max-bandwidth-sds` | `rfs` (Beta, allowlisted accounts) | `Delete`; the last is `WaitForFirstConsumer` |
| `ibmc-vpc-file-ocpvirt-1000-iops`, `-ocpvirt-3000-iops` | `dp2`; 1000, 3000; **`allowCapacityRoundoffForIops: "true"`** | `Delete`, `Immediate` |

The IOPS a share can have depends on its size. A small share cannot have 3000 IOPS: IBM's own test of the driver rounds a 60 Gi request on `ibmc-vpc-file-ocpvirt-3000-iops` up to 80 Gi ([IBM/ibmcloud-volume-file-vpc, `capacity_roundoff_test.go`](https://github.com/IBM/ibmcloud-volume-file-vpc/blob/master/e2e/ginkgo_tests/capacity_roundoff_test.go)).

The default is set through the `SET_DEFAULT_STORAGE_CLASS` field in the `addon-vpc-file-csi-driver-configmap` ConfigMap.

### The two `ocpvirt` classes need one more IAM role

The `ocpvirt` classes are not in IBM's storage class reference. IBM's page for creating a VM on VPC File Storage names only the plain classes, `ibmc-vpc-file-1000-iops` and `ibmc-vpc-file-6000-iops`, and says the storage is "generally best suited for development, test, and lower-I/O workloads" ([IBM: Creating virtual machines with VPC File Storage](https://cloud.ibm.com/docs/openshift?topic=openshift-virt-vpc-file-vm-create)). The `ocpvirt` classes differ from the plain classes only by `allowCapacityRoundoffForIops: "true"`, which makes the driver round a share up to the smallest size its IOPS allow. IBM's [add-on change log](https://cloud.ibm.com/docs/openshift?topic=openshift-cl-add-ons-vpc-file-csi-driver) adds that parameter in version 2.0.54, but does not name the two classes. They arrived on the cluster with that update; the other classes date from the add-on install. No IBM page names them: the storage class reference, the add-on change log, the VPC File apps page, and the two OpenShift Virtualization storage pages. IBM's pages do not say whether the classes are meant for VM disks, as the name suggests. Nor do IBM's driver pull requests that add the round-off parameter and test the classes ([ibm-vpc-file-csi-driver #170](https://github.com/IBM/ibm-vpc-file-csi-driver/pull/170), [ibmcloud-volume-file-vpc #117](https://github.com/IBM/ibmcloud-volume-file-vpc/pull/117)): the text read describes a fix for invalid capacity and IOPS pairs and does not mention virtual machines.

The driver loads the size table once, at start-up ([`ibm_csi_driver.go`](https://github.com/IBM/ibm-vpc-file-csi-driver/blob/master/pkg/ibmcsidriver/ibm_csi_driver.go)). It reads it from the IBM Cloud Kubernetes Service API, as the cluster's trusted profile.

On the cluster tested the load failed with `Code:A0007, Description:You do not have the correct permissions to perform this action, or the context based rules prevent the action from being completed in your current location`. A 20 GiB disk on `ibmc-vpc-file-ocpvirt-3000-iops` then failed with `dp2 profile bands were not loaded at driver startup`.
<!-- ev: ocpvirt-iam-viewer -->
<!-- ev: ocpvirt-ibm-vm-page -->

The cause was IAM. The trusted profile needs `Viewer` on the Kubernetes Service (`containers-kubernetes`) **for the whole account**. `Viewer` on only this cluster, or on only its resource group, still got `A0007`. With the account-wide role and the driver restarted, the same 20 GiB request became an 80 GB, 3000 IOPS share.

IBM's page on the parameter says it [requires a Virtual Private Endpoint Gateway to IBM Global Catalog](https://cloud.ibm.com/docs/openshift?topic=openshift-storage-file-vpc-apps). The [driver change](https://github.com/IBM/ibm-vpc-file-csi-driver/commit/5647af3c4052b29e59eca7f4968ac48d593570e1) that added the parameter moved the table from the Global Catalog to the Kubernetes Service API. The cluster had no Global Catalog gateway, and the classes worked without one. Its context-based restriction was not the cause: the same call with an administrator's token, from inside the cluster, worked.

### Patching the storage profiles for CDI

This step is easy to miss and produces confusing failures when it is missed. **CDI does not automatically recognise VPC File Storage properties**, so VM disk imports fail or bind with the wrong access mode until you tell CDI what the provisioner supports.

Patch every storage profile backed by the VPC File CSI provisioner:

```bash
for sp in $(oc get storageprofile.cdi.kubevirt.io -o json \
  | jq -r '.items[] | select(.status.provisioner == "vpc.file.csi.ibm.io") | .metadata.name'); do
  oc patch storageprofile.cdi.kubevirt.io "$sp" --type=merge \
    -p '{"spec":{"claimPropertySets":[{"accessModes":["ReadWriteMany"],"volumeMode":"Filesystem"}]}}'
done
```

Then verify that each profile reports `accessModes` including `ReadWriteMany` and `volumeMode: Filesystem`:

```bash
oc get storageprofile.cdi.kubevirt.io -o yaml | grep -A4 claimPropertySets
```

Note the volume mode: VM disks on VPC File Storage are **Filesystem**, not Block. That is the opposite of the ODF recommendation in [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#block-vs-filesystem-volume-mode), and it is a property of the storage rather than a choice: network file storage cannot present a raw RBD block device.

**VMware comparison, an approximate mapping for orientation:** ODF is closest to vSAN, and File Storage for VPC is closest to an NFS datastore.

## Give the File Storage driver the IAM access it needs

### The add-on can be `Ready` and still provision nothing

On a ROVS cluster with the `vpc-file-csi-driver` add-on enabled, all six `ibmc-vpc-file-*` storage classes were present and the add-on reported `normal` / `Addon Ready`. No volume on any of them could be created until two separate pieces of IAM were fixed. The add-on checks neither. A plain `PersistentVolumeClaim`, with no VM involved, stayed `Pending` indefinitely:
<!-- ev: file-csi-iam-token -->

```
Error fetching iam token using trusted profile
BackendError: IAM 'get token' error, status code 400 received from
'https://private.iam.cloud.ibm.com/identity/token':
Selected trusted profile not eligible.
```

The driver authenticates to IBM Cloud with the **cluster's trusted profile**. The cluster *did* have one, passed at create time with `--trusted-profile-id`, and the cluster reported it as set. So "the cluster has a trusted profile" is not the check. The check is whether a volume binds.

A trusted profile needs a trust rule, and creating one does not give it one. A profile says what its holder may do; a *link* says who is allowed to become the holder. The profile here had a policy and no link, so nothing could assume it. `ibmcloud iam trusted-profile-links <profile>` returning "No Trusted Profile Links found" is the symptom. One link per service account:

```bash
for sa in ibm-vpc-file-controller-sa ibm-vpc-file-node-sa; do
  ibmcloud iam trusted-profile-link-create "$profile_id" \
    --name "link-$sa" --cr-type ROKS_SA \
    --link-crn "$cluster_crn" --link-namespace kube-system --link-name "$sa"
done
```

That cleared the IAM error immediately, with no pod restart needed.

### The profile also needs the right policies, and the obvious ones are wrong

Once the links were in, the token worked and the error moved on to the VPC API itself:
<!-- ev: file-csi-iam-policies -->

```
Code: shares_access_forbidden
Description: The user request is forbidden, RC: 403 Forbidden
```

Read this one carefully, because the error names the wrong thing. It says "shares", so the natural reaction is to grant more access to shares. That is not what is missing. With the driver's log turned up, the driver failed earlier than the error suggests: it looks up the subnet for the mount target's network interface *before* it creates anything:

```
Code: not_authorized
Description: the provided token is not authorized to list subnets in this account
```

This is the set that worked, verified by a `PersistentVolumeClaim` reaching `Bound` in about 40 seconds and a real file share reaching `stable`:

Table: IAM roles and scope that let the VPC File driver provision

| Roles | Scope |
|---|---|
| `Viewer` | the resource group **object itself** (`resource-type resource-group`) |
| `Editor`, `Share Snapshot Operator` | `is`, in that resource group |

`Editor` alone creates volumes but not snapshots. Without `Share Snapshot Operator`, every `VolumeSnapshot` of a VPC File volume failed with `shares_access_forbidden`, and a backup that uses snapshots froze the VM until it timed out. See [43 -- Back up ROVS VMs with IBM Cloud Backup and Recovery](107-ibm-cloud-backup-and-recovery-for-rovs-vms.md#vms-on-vpc-file). Put both roles in one policy; IAM refuses a second policy with the same scope.
<!-- ev: share-snapshot-operator -->

Two traps are worth stating plainly:

- **The resource group needs its own policy.** Access to services *in* a resource group is not access *to* the resource group. Without that row nothing works, and no error message mentions it.
- **Creating a share is a *platform* action.** IAM rejects `Manager`, `Writer` and `Reader` for `resource-type share` outright, with *"Invalid role(s)"*. Reaching for a service role is the natural move here and it does not apply.

### Narrowing the `Editor` row does not work

`Editor` on `is` across a resource group is a lot of access for a storage driver. The cluster's VPC, its subnets, its security groups and its **bare metal workers** all live in that same resource group, and this identity is a CSI driver pod.

Fine-grained scoping was tried and it did not work. Replacing that row with `Viewer` on `is` plus `Editor` on `resource-type share`, then also `resource-type virtual-network-interface`, then also `resource-type share-mount-target`, failed every time. Each combination was tested with the CSI controller restarted first, so nothing was running on a stale token. Only `Editor` on the service worked.
<!-- ev: file-csi-scoping -->

So the resource group, not the policy, sets how far the access reaches. With the cluster's file storage in a resource group of its own, granting `Editor` on `is` there reaches nothing else. Decide this when you build the cluster.

## Test and debug the File Storage driver

### Test every permission change against a restarted driver

The CSI controller caches its IAM token, so a change made now is tested against permissions from up to an hour ago.
<!-- ev: file-csi-token-cache -->

A narrowed policy appeared to work on a token minted while the grant was still wide. The same narrowed policy failed as soon as a later pod picked up a fresh token.

```bash
oc delete pod -n kube-system -l app=ibm-vpc-file-csi-driver
# wait for Running, and only then create the test PVC
```

The same applies to any IBM Cloud CSI driver or operator that assumes a trusted profile. If a permission test passes without a restart, it has told you nothing.

### Read the driver's log, not the event

The `PersistentVolumeClaim` event gives you the last error. The driver's log gives you the first one, and the first one is the one you can act on. It also prints the exact request:

```bash
pod=$(oc get pods -n kube-system -o name | grep vpc-file-csi-controller | head -1)
oc logs -n kube-system "$pod" -c iks-vpc-file-driver --since=5m | grep -iE "curl|error"
```

Faster still, once you suspect IAM: become the profile and make the call by hand. Connect your own user to the profile, assume it, run `ibmcloud is share-create` with the payload the driver logged, and you have a one-minute test loop instead of a three-minute one. Disconnect your user afterwards with `ibmcloud iam trusted-profile-identity-delete`, because while it is connected, anyone who can act as you can act as that profile.

### Prove it with a throwaway PVC

Prove the driver with a throwaway PVC before you depend on it, and do it early. On a cluster ordered with File Storage for VPC instead of ODF this is the difference between a working cluster and one that cannot make a VM, and the storage choice at order time cannot be undone.

```bash
oc create ns scratch-storage-check
cat <<'YAML' | oc apply -f -
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: prove-it
  namespace: scratch-storage-check
spec:
  accessModes: ["ReadWriteMany"]
  resources:
    requests:
      storage: 10Gi
  storageClassName: ibmc-vpc-file-retain-500-iops
YAML
oc get pvc prove-it -n scratch-storage-check -w   # must reach Bound
```

## Snapshots and clones on File Storage for VPC

<a id="settled-snapshots"></a>
### The snapshot and clone machinery exists, and these uses of it were tested

IBM's own pages disagree. The storage comparison table on `openshift-virt-storage-setup` says snapshots and cloning are *"Not supported"* on VPC File Storage; `openshift-virt-vpc-file-vm-create` says only that *"Snapshot and cloning support differs from OpenShift Data Foundation"*.

On a ROVS cluster built with **both** ODF and File Storage for VPC, the second page was the correct one:
<!-- ev: file-snapshot-clone-classes -->

```
$ oc get volumesnapshotclass
ibmc-vpcfile-snapshot-delete    vpc.file.csi.ibm.io
ibmc-vpcfile-snapshot-retain    vpc.file.csi.ibm.io
```

Cloning too. CDI publishes a `cloneStrategy` for every File Storage class:

```
$ oc get storageprofile.cdi.kubevirt.io
ibmc-vpc-file-1000-iops               clone=snapshot
ibmc-vpc-file-metro-3000-iops         clone=snapshot
...
```

That shows the classes and the clone setting exist on all seventeen `ibmc-vpc-file-*` classes of that cluster. IBM's backup service took snapshots of a VM on VPC File once the storage driver had the IAM role `Share Snapshot Operator` ([43](107-ibm-cloud-backup-and-recovery-for-rovs-vms.md#vms-on-vpc-file)).

IBM labels snapshots on VPC File as **Beta** ([Setting up snapshots for File Storage for VPC](https://cloud.ibm.com/docs/openshift?topic=openshift-vpc-volume-snapshot-file)). The same page lists `Share Snapshot Operator` as a prerequisite.

### One disk: snapshot, restore and clone

A Fedora VM had its disk on `ibmc-vpc-file-1000-iops`:
<!-- ev: file-single-disk-snapshot-restore-clone -->

- A `VirtualMachineSnapshot` of the running VM was ready in 53 s. Its `VolumeSnapshot` used the class `cohesity-vsc-ibmc-vpc-file-1000-iops`, which CDI's storage profile names.
- A `VirtualMachineRestore` of the stopped VM completed in 85 s. The VM booted, and a file changed after the snapshot had its value from the snapshot time.
- A CDI clone of that disk to a new VM's disk took 202 s. The new VM booted with the same file.

The first snapshot attempt timed out because the storage driver's trusted profile did not have `Share Snapshot Operator`. With the role added, the next snapshot worked. Check the role before you trust snapshots:

```bash
ibmcloud iam trusted-profile-policies <cluster trusted profile>
```

VPC allows one snapshot per minute for each share. A driver that retries failed snapshots gets `share_snapshot_rate_too_high` for that share.

### Two disks: snapshot, restore to a new name and cross-namespace clone

A Fedora VM named `multi` had two disks on `ibmc-vpc-file-1000-iops`: a 30 Gi root disk and a 20 Gi data disk, each a separate share. A marker file on each disk said `v1`.
<!-- ev: file-two-disk-snapshot-restore-clone -->

- A `VirtualMachineSnapshot` of the running VM was ready in 9 s and made one `VolumeSnapshot` for each disk. The first attempt failed. The guest agent could not freeze the data disk, because its mount point had the wrong SELinux label (`Permission denied` on `/data`). After `restorecon -R /data` in the guest, the snapshot worked. The failure was in the guest, not in the storage.
- Both disks were changed to `v2`. A `VirtualMachineRestore` of the snapshot with a new name in `spec.target.name` completed in 145 s. It made a second VM, `multi-copy`, with two new PVCs, and left `multi` unchanged. `multi-copy` booted with `v1` on both disks, and the data disk mounted at `/data`.
- A CDI clone of both disks into a VM in a second namespace first failed: `not authorized to create DataVolume: User system:serviceaccount:ch35-other:default has insufficient permissions in clone source namespace ch35-multi`. A `Role` in the source namespace that allows `create` on `datavolumes/source`, bound to the target namespace's `default` service account, fixed that.
- Then the clone stayed in `SnapshotForSmartCloneInProgress` for 13 minutes. The CDI log said `CloneSourceInUse`: the source VM was running. After `multi` was stopped, both clones finished in 215 s, and the new VM booted with `v2` on both disks. Stop the source VM before you clone its disks.

The run used a VM with two disks.

## Next steps

- [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md): Guest bootstrapping for Linux and Windows VMs.
- [48 -- Migrate running VM disks between storage classes on ROVS](48-storage-migration.md): Moving a running VM's disks between storage classes. The Storage vMotion equivalent, and the fix for a VM on the wrong class.
- [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md): How live migration works and its storage requirements.
- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md): Protecting your VM data.
- [78 -- Measure and tune ODF storage performance for ROVS VM disks](78-odf-storage-performance.md): How to benchmark a VM disk with fio, the resource profile, IOThreads and disk bus, and what you cannot tune.
