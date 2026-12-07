# Choose a disaster recovery design for ROVS VMs
<!-- evidence: executed cluster=rovs-prod date=2026-10-27 -->
<!-- style: v1 -->

Compare the disaster recovery designs for virtual machines on Red Hat OpenShift Virtualization Service on IBM Cloud (ROVS), and choose one for your RPO and RTO.

![Diagram: a production ROVS cluster in region A mirrors the protected VM disk over Submariner to a DR ROVS cluster in region B, a Transit Gateway joins the two VPCs, and a hub cluster manages both.](images/53/regional-dr-topology.drawio.svg)
<!-- ev: diagram -->

[Download the diagram](images/53/regional-dr-topology.drawio.svg) to edit it in draw.io.

Regional DR uses two ROVS clusters in separate VPCs: a production cluster in Region A and a DR cluster in Region B. Each runs on bare metal workers with ODF on local NVMe. A Transit Gateway joins the VPCs and a Submariner link joins the clusters. RBD mirroring copies the protected VM's disk from production to DR. A separate hub cluster on virtual servers runs RHACM and the DR hub operators, and manages both clusters. The tested build used one region, `eu-de`, with each cluster in its own zone.

## Terms used in this page

- **HA** (high availability): keeping VMs running inside one cluster when a worker fails.
- **DR** (disaster recovery): recovering workloads after a cluster, zone or region becomes unavailable.
- **RPO** (Recovery Point Objective): how much data you can afford to lose.
- **RTO** (Recovery Time Objective): how long you can afford to be down.
- **ODF** (OpenShift Data Foundation): the Ceph-based storage that ROVS runs on the local NVMe drives in the bare metal workers.
- **RHACM** (Red Hat Advanced Cluster Management): the multicluster manager that orchestrates failover. The hub cluster runs it.
- **Regional DR**: ODF's asynchronous, cross-region replication of VM volumes between two managed clusters, orchestrated from a hub.
- **Submariner**: the network add-on that joins the two managed clusters so the replication traffic can cross.
- **DRPolicy**: the object that sets the replication interval and pairs the two clusters.
- **DRPlacementControl**: the object that holds where an application runs and starts a failover or a relocate.
- **Ceph**: the storage system underneath ODF.
- **RBD**: the Ceph block volumes that hold VM disks. Regional DR mirrors them asynchronously.
- **COS** (Cloud Object Storage): IBM Cloud object storage, where backups are kept.
- **VNI** (virtual network interface): a VPC network interface that holds an address on a subnet and its security groups.
- **CUDN** (ClusterUserDefinedNetwork): a network the cluster defines for VMs and pods. A **localnet** CUDN maps to a VLAN on the physical network.
- **Transit Gateway**: the IBM Cloud service that carries traffic between the two clusters' VPCs. IBM runs it. IBM describes it as "a fully redundant, fault-tolerant service with no single point of failure" within its multi-zone regions, and offers optional redundancy groups for high availability between regions ([IBM: About Transit Gateway](https://cloud.ibm.com/docs/transit-gateway?topic=transit-gateway-about)). <!-- ev: transit-gateway-ha -->
- **Globalnet**: the Submariner feature that gives each cluster's exported services addresses in a separate range.
- **OADP** (OpenShift API for Data Protection): Red Hat's Velero-based backup and restore operator.
- **SRM** (Site Recovery Manager) and **vSphere Replication**: the VMware products that this page compares against.

## What Regional DR gives you, and what it does not

[50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md) keeps VMs running when a worker fails. This page is about what happens when the **cluster** fails, or the **region** does.

If you come from vSphere, the comparison is Site Recovery Manager and vSphere Replication. A real equivalent exists. IBM and Red Hat document a cross-region asynchronous replication and failover design built on ODF and RHACM. It is a **second cluster in a second region**, not a feature you enable on the one you have. Nothing you can switch on inside a single ROVS cluster is disaster recovery.

A VM protected by Regional DR failed over to the second cluster in 81 seconds and lost the writes made after the last mirror sync. Relocated back, it lost nothing. All the clusters in that run were in one region, `eu-de`, so the loss of a region is not shown. <!-- ev: test-status-on-the-page -->

The disk of that VM was a Block-mode volume (`volumeMode: Block`, `ReadWriteMany`, the `ocs-storagecluster-ceph-rbd-virtualization` class). A second VM with a 10 GiB Block root disk imported from a container disk was failed over five times and relocated once. Each time the VM was ready on the other cluster 46 to 80 seconds after the failover was requested. In three of the five failovers a 512 MiB file written and checksummed before the last confirmed sync was intact, and a marker written after that sync was lost or, when it fell just before the next sync, kept. A relocate with data written seconds before it lost nothing. In the other failover, the first on a new disk, the VM came up on the second cluster without a 512 MiB file written nine minutes before, although the Regional DR object reported a sync after the write. The cause was not found. A second first-failover lost the file the same way while a stale copy of the VM, which a mistake had left on the second cluster, was present; a first-failover with nothing stale there kept it. <!-- ev: block-volume-failover-relocate -->

The series that builds this design has four parts, and a fifth page for running it. [The Regional DR series](#the-regional-dr-series) lists them.

## High availability is not disaster recovery

On ROVS the platform's HA is strong and its in-cluster DR is limited.

| | High availability | Disaster recovery |
|---|---|---|
| Protects against | A worker node failing or being taken out for maintenance | A cluster, a zone or a region becoming unavailable |
| Scope | Inside one cluster | Across clusters, usually across regions |
| Mechanism on ROVS | `runStrategy: Always`, `evictionStrategy: LiveMigrate`, Node Maintenance Operator, ODF rep3 | ODF Regional DR + RHACM, or restore from off-cluster backup |
| Recovery | Seconds to minutes, automatic | Minutes to hours, an explicit human decision |
| Data loss | None | Up to the replication interval or the last backup |
| Cost | Headroom on the cluster you already have | A second cluster, in a second region, running all the time |
| vSphere equivalent | VMware HA + DRS | SRM + vSphere Replication |
| Covered in | [50](50-vm-high-availability.md) | This series |

Table: High availability compared with disaster recovery

### Zone spread is not disaster recovery

A vSphere stretched cluster spreads VMs across availability zones. On ROVS that fails on three counts:

- IBM recommends **single-zone deployments for virtualisation workloads**, because cross-zone storage replication adds latency to every VM write. [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md) quotes this in full, with its scope.
- **Live migration is same-zone only.** A VM set spread across zones cannot be evacuated across that spread when IBM reloads a worker. See [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md).
- **VNIs and their VLAN attachments are zone-scoped and cannot float between zones.** A localnet VM cannot follow its network into another zone. See [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md).

A zone spread does not survive a region loss, which is the event most DR plans cover.

## The constraints that shape the design

Four facts determine the design space.

### 1. VMs hang; they do not fail over

ODF runs on the **local NVMe inside your bare metal workers**. Storage and compute fail together. With three-way replication and Ceph's default `min_size=2`, losing **two of three copies blocks all I/O** to the affected placement groups. VMs whose disks live on those placement groups **hang**. They do not restart elsewhere and they report no actionable error. `runStrategy: Always` cannot rescue them, because the problem is that the VM's disk will not answer, not that the VM has nowhere to run.

[50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md#what-actually-happens-when-nodes-fail-odf-sizing) works through this, including why IBM's production floor for rep3 is **six worker nodes rather than three**.

A hung VM is not a failed VM, and nothing fails it over. From outside, a cluster with blocked placement groups looks like a cluster whose VMs have gone quiet: the control plane stays healthy, the nodes stay `Ready`, and every VM object still says `Running`. Ceph placement group health shows the problem; VM state does not. [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md) covers the `ceph health detail` checks and the `CephOSDNearFull` and below-`min_size` alerts, which need a named owner.

### 2. Backup and restore is scoped to ODF and OpenShift Virtualization features

IBM states it in the [ROVS limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations): "Backup and restore limited to ODF and OpenShift Virtualization features." ROVS has no backup service to switch on, no managed snapshot retention and no IBM-operated recovery point.

IBM Cloud Backup and Recovery backed up ROVS VMs in `eu-de` and restored them onto a second ROVS cluster. <!-- ev: test-status-on-the-page --> IBM offers VM backup only as a preview in `au-syd` and does not name ROVS. It restores only within one region. See [43 -- Back up ROVS VMs with IBM Cloud Backup and Recovery](107-ibm-cloud-backup-and-recovery-for-rovs-vms.md#ibm-cloud-backup-and-recovery).

Third-party tools are not blocked. Only three operators (OpenShift Virtualization, NMState and Node Maintenance) are blocked from OperatorHub. OADP, Veeam Kasten and the ODF DR operators install normally. You license, install, run, monitor and test them. See [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md).

### 3. The ODF failure domain is fixed at deployment

The failure domain (`host` or `zone`) and flexible scaling are set automatically when the storage cluster is first built, from the topology you chose. They cannot be changed afterwards. A wrong zone layout is a rebuild, not a reconfiguration.

<!-- ev: storage-failure-domain -->
On a ROVS cluster with three workers in one zone:

```
$ oc get storagecluster -n openshift-storage \
    -o jsonpath='{.items[*].status.failureDomain}'
host

$ oc get cephblockpool -n openshift-storage \
    -o custom-columns=NAME:.metadata.name,FD:.spec.failureDomain,SIZE:.spec.replicated.size,MIRROR:.spec.mirroring.enabled
NAME                               FD     SIZE   MIRROR
builtin-mgr                        host   3      <none>
ocs-storagecluster-cephblockpool   host   3      <none>
```

The failure domain is `host`, the replica size is 3 and mirroring is not enabled. That is a single-zone cluster that protects against node loss and nothing larger. It matches IBM's recommendation for a virtualisation workload, and it is why DR happens on another cluster.

### 4. The network does not follow the VM

A VM's connectivity on ROVS is assembled from things that exist in one cluster, one VPC and one zone: a CUDN, a VLAN ID, a VNI attached to a specific worker or cluster, a VPC subnet and a security group. None of that replicates. A VM that fails over to a second cluster in a second region lands on a different VPC with different subnets, different VNIs and a CUDN created separately there.

| What the VM had | What survives a cross-region failover |
|---|---|
| A VPC-routable IP from a localnet subnet | No. Different VPC, different subnet, new address. |
| Its VNI / VLAN attachment | No. Zone-scoped, cluster-scoped, region-scoped. |
| Its CUDN | Only if an equivalent CUDN exists on the target cluster. The object does not replicate. |
| Its security groups | No. Recreate them in the target VPC. |
| Its MAC address | Yes if pinned in the VM spec, but the target's VNI has a different MAC. A VM that took its address from DHCP came up with no address. A VM with its own MAC and a static address, on a DR VNI holding the same address, worked. See [33 -- Assign a ROVS VM an IP from VPC DHCP with a matching MAC](33-vm-with-dhcp-and-mac.md#what-changes-at-a-dr-site). |

Table: What survives a cross-region failover <!-- ev: test-status-on-the-page -->

A failover therefore means readdressing. The target cluster needs an equivalent CUDN and VNI plumbing built in advance, and the runbook needs a step that updates whatever points at the old addresses.

A VM can find out which cluster it is on, without a network call, and apply the right addresses at boot. [71 -- Read the site name inside a ROVS VM with SMBIOS family](71-how-a-vm-knows-which-site-it-runs-on.md) shows how.

## Setting Targets Before Choosing a Design

Two numbers drive the choice. Agree them with the application owner before you look at technology.

- **RPO** is how much data you can afford to lose.
- **RTO** is how long you can afford to be down.

The RTO floor is not zero, whatever the storage does. Recovery means booting a guest operating system and starting an application. A Linux VM takes 30-90 seconds to boot, a Windows VM often takes several minutes, and a database recovering a transaction log takes as long as it takes. Storage replication sets the RPO. It does not set the RTO. This is the same arithmetic as an SRM recovery plan.

## The three postures compared

There are three designs on ROVS. Only Posture B survives a region loss without a restore.

| | A. Backup and rebuild | B. ODF Regional DR + RHACM | C. Do nothing |
|---|---|---|---|
| What you run | One cluster + object storage | Hub cluster + two managed clusters in two regions | One cluster |
| Replication | Scheduled backup to COS | Continuous asynchronous Ceph RBD mirroring |  |
| RPO | Backup interval, hours | The DR policy's replication interval. IBM's documented example is 5 minutes. | Everything since the last snapshot |
| RTO | Hours. Restore PVC data from object storage, then boot. | Minutes to tens of minutes. The data is already there; you fail over and boot. | Rebuild from scratch |
| Survives losing the cluster | Yes, if there is somewhere to restore into | Yes | No |
| Survives losing the region | Only if the backups and a target cluster are elsewhere | Yes | No |
| Failover is | A manual rebuild from a runbook | An explicit administrator action in the ACM console | -- |
| Ongoing cost | Object storage + backup product licence | A second full cluster running continuously, a hub cluster and an RHACM licence | Nothing until you need it |
| vSphere equivalent | Veeam restore to a rebuilt cluster | SRM + vSphere Replication | -- |
| Covered in | [43](43-backup-and-snapshots.md), and Posture A | This series | -- |

Table: The three DR postures

### A fourth design is bought, not built

RackWare RMM replicates the running guest to a standby machine instead of mirroring Ceph volumes, so it needs no second cluster, no Submariner and no RHACM licence. In its fully managed form it is also the only option in this series where somebody else monitors it, patches it and runs an annual drill. It is the closest option here to what a vSphere administrator means by Zerto, where Posture B is SRM.

What RackWare documents is replication into IBM Cloud VPC virtual servers. Its ROVS support rests on a statement RackWare made to this project and is not yet proven. [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) says which parts are documented and which are the vendor's word.

### Backups are not recovery until a target exists

Backups in Cloud Object Storage protect the data. They do not get an application running again. If losing the region means provisioning a new ROVS cluster, that takes 30 to 45 minutes, plus storage, networking and the restore itself. That time is part of the RTO. A pre-built target cluster removes it.

## Posture B: ODF Regional DR with RHACM

IBM publishes a runbook for this on Red Hat OpenShift on IBM Cloud: [ODF Regional Disaster Recovery on Red Hat OpenShift on IBM Cloud clusters](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_roks), with companion [verification](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_verify) and [upgrade](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_upgrade) pages. IBM's runbook names ROVS clusters as supported managed clusters for its Transit Gateway connectivity option, with bare metal workers, and lists VM-based applications among the workloads Regional DR supports. <!-- ev: rovs-covered-by-regional-dr-support --> Red Hat documents the underlying ODF Regional DR solution. These facts about the design on ROVS shape the series:

- Regional DR is three clusters: a hub that runs RHACM, and two managed clusters that run ROVS and ODF.
- The hub runs RHACM only, never ODF, and needs no bare metal. Ticking the ROVS order page's ACM-hub option puts a management workload on the most expensive infrastructure in the estate.
- A `DataVolume` built with `sourceRef: DataSource`, the usual golden-image pattern, stays an unmirrorable clone until it is flattened.
- A worker reload strips the Submariner gateway labels, which silently breaks replication. [Running Regional DR](83-regional-dr-operations.md) covers it.
- Recovery is crash-consistent, and failover is an explicit administrator action.

## Posture A: off-cluster backup

Posture A is also a prerequisite for Posture B. Regional DR replicates volumes, and an independent, immutable copy is a separate protection that a mistake cannot replicate into the secondary.

[43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) covers the mechanics: VM snapshots for rollback, OADP for namespace-level Kubernetes resources and volume data, and Veeam Kasten as IBM's published path for scheduled, retained, application-consistent VM backup.

A `VirtualMachineSnapshot` lives on the same Ceph cluster as the VM it protects, on the same local NVMe in the same workers. It survives a mistake. It does not survive a cluster loss.

A copy outside the cluster needs object storage in a different region. For OADP that is `snapshotMoveData: true` and a Cloud Object Storage backup location. For Kasten it is an export profile.

IBM positions OADP as the Kubernetes-metadata half of a DR pairing: ODF Regional DR replicates the volumes, RHACM orchestrates the failover, and OADP captures the resource definitions. IBM lists it as an optional operator on the managed clusters. It is not presented as a standalone VM backup product.

The number for the DR plan is the time to restore a real VM with a real disk into a real namespace, including the boot and the application check. This restore goes into a parallel namespace while production keeps running.

A restored VM keeps the MAC address in its spec, and the cluster refuses a second VM with the same MAC while the original runs. Without a change, the restore ends `PartiallyFailed`: the disks come back, the VM does not, and the error is `admission webhook "mutatevirtualmachines.kubemacpool.io" denied the request: ... failed to allocate requested mac address`. A Velero resource modifier removes the MAC on the way in, and the restored VM gets a new one. The patch removes the MAC of the first interface; add one patch per interface for a VM with more.

```bash
cat > drop-mac.yaml <<'EOF'
version: v1
resourceModifierRules:
- conditions:
    groupResource: virtualmachines.kubevirt.io
  patches:
  - operation: remove
    path: "/spec/template/spec/domain/devices/interfaces/0/macAddress"
EOF
oc create configmap dr-rehearsal-drop-mac -n openshift-adp --from-file=drop-mac.yaml
```

The backup must carry its data off the cluster (`snapshotMoveData: true`), and Velero needs the label on the RBD `VolumeSnapshotClass` from [105 -- Back up ROVS VMs with OADP](105-oadp-backup-for-rovs-vms.md). Without the label the backup ended `PartiallyFailed` with `failed to get VolumeSnapshotClass for StorageClass ocs-storagecluster-ceph-rbd-virtualization`.

```bash
oc apply -f - <<'EOF'
apiVersion: velero.io/v1
kind: Restore
metadata:
  name: dr-rehearsal
  namespace: openshift-adp
spec:
  backupName: BACKUP_NAME
  namespaceMapping:
    production: dr-rehearsal
  restorePVs: true
  excludedResources:
    - virtualmachineinstances
  resourceModifier:
    kind: ConfigMap
    name: dr-rehearsal-drop-mac
EOF

oc get restore dr-rehearsal -n openshift-adp -w

# The restore's own start and finish times: the restore part of your RTO
oc get restore dr-rehearsal -n openshift-adp \
  -o jsonpath='{.status.phase} {.status.startTimestamp} {.status.completionTimestamp}{"\n"}'

# All PVCs must be Bound before any VM will start
oc get pvc -n dr-rehearsal | grep -v Bound

# Then check the guest actually came up
oc get vm -n dr-rehearsal -o custom-columns=NAME:.metadata.name,STATUS:.status.printableStatus
```

`oc apply` returns as soon as the Restore object exists, so timing it measures nothing. Use the restore's timestamps, then add the time to the guest check. For one CentOS Stream 9 VM with a 30 GiB disk, the restore took 142 seconds from `oc apply` to `Completed`, and the guest agent connected 13 seconds after that. A marker file written before the backup was in the restored guest. The original VM kept running throughout. The restore reported 15 warnings, all for objects that already existed on the cluster, such as CRDs and the namespace's default ConfigMaps.
<!-- ev: rehearsal-run -->

The restore excludes VirtualMachineInstances on purpose. It restores the `VirtualMachine` objects and their PVCs, and the VM controller creates fresh `VirtualMachineInstance` objects. A restored stale VMI would describe a running VM that does not exist.

Secrets injected at runtime from IBM Secrets Manager, HashiCorp Vault or a CI system are not in the backup, because they were never durable objects in the namespace. Each one is a manual step in the recovery runbook.

## What is achievable

| DR requirement | Achievable on ROVS? | What it needs |
|---|---|---|
| Survive a worker node failure | Yes, automatically | Six-node ODF, RWX virtualization storage class, `runStrategy: Always`. [50](50-vm-high-availability.md). |
| Survive a worker failure during maintenance | Yes, with headroom | Six nodes, not three. [50](50-vm-high-availability.md). |
| Survive losing two of three ODF copies | No. VMs hang. | There is no graceful degradation past `min_size`. |
| Survive losing a zone | Only if you accepted the multi-zone trade at cluster build, and even then live migration and VNIs do not cross zones | IBM recommends single-zone deployments for virtualisation workloads, and also says multi-zone deployments provide better high availability ([IBM: Planning your OpenShift Virtualization deployment](https://cloud.ibm.com/docs/openshift?topic=openshift-virt-plan)). |
| Survive losing the cluster | Yes | Off-cluster backup and somewhere to restore into (A), or Regional DR (B) |
| Survive losing the region | Yes | Regional DR: a hub plus a second managed cluster in another ROVS region, RHACM licensed, Submariner, ODF mirroring |
| RPO of minutes | Yes | Regional DR, asynchronous. Red Hat's documented minimum interval is 1 minute; IBM's worked example is 5. |
| RPO of zero | No | Synchronous replication needs Metro DR or a stretch cluster, and neither is available here. |
| Application-consistent recovery | Not by default | Recovery is crash-consistent. Consistency groups plus quiescing are additional design work. |
| Automatic cross-region failover | No | Failover is an explicit administrator action: a `DRPlacementControl` change, or a console button. |
| Failing over one VM rather than its whole namespace | Version-dependent | Namespace is the default protection boundary. Per-VM failover arrived as Technology Preview in ODF 4.19 and is recorded as a feature in 4.20. |
| VMs keep their IP addresses across a failover | No | Different VPC, different subnets, no VNI or CUDN replication. |
| An SRM-style orchestrated recovery plan with boot ordering | Partially | ACM failover moves the application. Boot ordering and dependency sequencing are yours to script. |

Table: What is achievable on ROVS
<!-- ev: rh-dr-latency-rpo -->

## Why stretch clusters and Metro DR are not available

A vSAN stretched cluster means two zones in one region, synchronous replication, an arbiter to break ties and zero RPO. Red Hat documents two such designs. Neither is available on ROVS.

| | Metro DR | ODF stretch cluster | Why not on ROVS |
|---|---|---|---|
| Shape | Two OpenShift clusters across two sites, backed by one external Red Hat Ceph Storage cluster stretched between them, plus a monitor/arbiter node at a third location | One OpenShift cluster across two data zones, plus an arbiter zone | -- |
| Latency limit | Less than 10 ms RTT between the two OpenShift clusters; the arbiter location about 100 ms RTT from the storage cluster | No more than 10 ms RTT between the zones that hold data volumes; for the arbiter, Red Hat points to etcd's latency requirements | -- |
| Storage | Customer-managed external RHCS on your own hosts | ODF with an arbiter | ROVS gives you the ODF add-on on local NVMe in IBM's workers. There is no external Ceph cluster to stretch, and you do not own the hosts. |
| Arbiter | Third location required | Third zone required | The ROVS cluster creation flow does not offer one. |
| Flexible scaling | -- | Mutually exclusive with an arbiter: the ODF operator refuses the combination with the error "arbiter and flexibleScaling both can't be enabled" ([ocs-operator source](https://github.com/red-hat-storage/ocs-operator/blob/main/internal/controller/storagecluster/reconcile.go)) | The command after this table prints `true` where flexible scaling is on, which excludes an arbiter. The setting is fixed at deployment. |

Table: Metro DR and stretch cluster compared with ROVS
<!-- ev: rh-dr-latency-rpo -->

<!-- ev: flexible-scaling -->
```bash
oc get storagecluster -n openshift-storage \
  -o jsonpath='{.items[*].spec.flexibleScaling}'
# true
```

Synchronous, zero-RPO, same-region replication does not exist here. Asynchronous, cross-region Regional DR, with minutes of RPO, is the design ROVS supports.

IBM describes metro and stretch designs but publishes no ROVS procedure for them. IBM's [resiliency design page](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-resiliency-design) describes the ODF Multicluster Orchestrator orchestrating "metro and regional DR relationships". The [ODF plan comparison](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads) names stretch clusters as an Advanced-plan capability that Essentials excludes. The conclusion above is assembled from Red Hat's requirements and what ROVS provides, not from an IBM statement ruling them out. The cluster creation flow offers no arbiter zone, and the `flexibleScaling` and arbiter conflict argues against an ODF stretch cluster across IBM Cloud zones.

## Comparison with VMware

| VMware DR concept | ROVS equivalent | Difference |
|---|---|---|
| Site Recovery Manager | RHACM + ODF Multicluster Orchestrator + `DRPlacementControl` | Comparable in shape. Failover is a console action per application, not a site-wide recovery plan with automated boot ordering. |
| vSphere Replication | Ceph RBD asynchronous mirroring, driven by a `DRPolicy` | Interval-based rather than continuous. IBM's documented example interval is 5 minutes. |
| SRM protection group | An application with a DR policy applied, or a Velero `Schedule` | -- |
| SRM recovery plan | The ACM Failover application action plus your own runbook | The ordering, dependencies and post-recovery checks are yours to write. |
| SRM test failover with an isolated bubble network | No built-in equivalent. Clone the replicated disk on the DR cluster and boot a copy with no network, as [82 -- Fail over and relocate a ROVS VM with Regional DR](82-regional-dr-fail-over-and-relocate.md) shows. An OADP restore into a parallel namespace tests the backup, not the replica. | The clone tests the data while production keeps replicating. It does not test the DR runbook. |
| SRM IP customisation / stretched L2 | No equivalent | The network does not follow the VM. |
| vSAN stretched cluster | ODF stretch cluster / Metro DR, not available on ROVS | Metro DR needs a customer-managed external Ceph cluster and a third-site arbiter within 10 ms RTT. The ODF stretch cluster needs an arbiter, which conflicts with flexible scaling. On a ROVS cluster the `flexibleScaling` command in this section prints `true`. |
| vSAN witness / arbiter host | No equivalent | Not offered by the ROVS cluster creation flow, and mutually exclusive with flexible scaling. |
| vSAN object inaccessible | Ceph placement groups under `min_size` | Same behaviour: the VM stalls rather than restarting elsewhere. |
| Veeam restore to a rebuilt site | OADP or Kasten restore from Cloud Object Storage | Posture A |
| Array-based replication | No equivalent | ODF runs on local NVMe in the workers. There is no array to replicate. |

Table: VMware DR concepts and their ROVS equivalents. This is an approximate mapping for orientation, not an IBM statement.

## Key takeaways

| Point | Summary |
|---|---|
| HA is not DR | [50](50-vm-high-availability.md) keeps VMs up when a node fails. Nothing in a single cluster survives losing that cluster. |
| Real DR means a second cluster | Regional DR is a hub plus two managed clusters. That is a continuous running cost. |
| The hub runs on VSI | It runs ACM only, never ODF, and needs no bare metal. |
| Cloned VM disks need flattening before they mirror | A `DataVolume` built with `sourceRef: DataSource` stays an unmirrorable clone until flattened. |
| VMs hang, they do not fail over | Past `min_size`, Ceph blocks I/O and VMs stall while everything reports healthy. Placement group health shows it; VM state does not. |
| The network does not follow the VM | No VNI, CUDN, subnet or IP survives a cross-region failover. |
| Failover is a human decision | There is no automatic cross-region failover. |
| Worker reloads break replication silently | Worker upgrades strip the Submariner gateway labels. [Running Regional DR](83-regional-dr-operations.md) covers it. |
| Backup is the foundation | An off-cluster, cross-region copy survives what a snapshot on the same Ceph cluster does not. |
| Posture A covers an RTO of hours | Scheduled backup plus a documented rebuild. Regional DR covers the VMs whose RTO a restore cannot meet. |

Table: Key takeaways

## The Regional DR series

- [Part 1: build the DR cluster and the hub](79-regional-dr-build-clusters-and-hub.md): build the DR cluster and the hub, and import both clusters into the hub. The production cluster must already exist.
- [Part 2: connect the clusters](80-regional-dr-connect-clusters.md): join the VPCs and install Submariner.
- [Part 3: protect a VM](81-regional-dr-protect-a-vm.md): install the DR operators and ODF, create the DR policy, protect a VM and verify replication.
- [Part 4: fail over and relocate](82-regional-dr-fail-over-and-relocate.md): fail over, relocate back and test a DR copy.
- [Running Regional DR](83-regional-dr-operations.md): known problems and their fixes, who owns the DR stack, and licensing.

## Where these come from

IBM statements on this page come from its ODF Regional DR set for Red Hat OpenShift on IBM Cloud: [setup](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_roks), [verify](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_verify) and [upgrade](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_upgrade), plus [the ROVS limitations page](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations). Red Hat statements come from [Configuring ODF disaster recovery for OpenShift workloads](https://docs.redhat.com/en/documentation/red_hat_openshift_data_foundation/4.21/html/configuring_openshift_data_foundation_disaster_recovery_for_openshift_workloads/index), version 4.21, and [Installing and upgrading Red Hat Advanced Cluster Management](https://docs.redhat.com/en/documentation/red_hat_advanced_cluster_management_for_kubernetes/2.16/html-single/install/index), version 2.16.

## Next steps

- [Part 1: build the DR cluster and the hub](79-regional-dr-build-clusters-and-hub.md): start the build.
- [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md) -- the in-cluster half of resilience, and the ODF sizing that DR planning depends on.
- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) -- snapshots, OADP and Veeam Kasten in detail.
- [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md) -- RHACM again, and the alerting that tells you replication has stopped.
- [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md) -- worker reloads, and why they matter to a DR configuration.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- guest-level replication to a standby, and the managed-service option.
- [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md) -- the constraints this chapter is built on.
