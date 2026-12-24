# Check the limits of ROVS and when not to use it
<!-- evidence: executed cluster=rovs-prod date=2026-10-22 -->
<!-- style: v1 -->

This page lists what ROVS does not do: bare metal only, five regions, no supported nested virtualization or BYOL. Check it before you commit a workload.

It exists so that you find out here, at the design stage, rather than three weeks into a migration. Most of the entries on this page are not tunable, not waivable, and not fixable after the cluster is built.

![Diagram: two zones in one region, each with bare metal workers and a zone-scoped VNI. A VM live-migrates between workers in the same zone. Moving it to another zone needs the VM shut down.](images/06/zones-and-limits.drawio.svg)

[Download the diagram](images/06/zones-and-limits.drawio.svg) to edit it in draw.io.

The diagram shows three limits from this page. Workers are bare metal, with no VSI workers. Live migration works only between workers in the same zone, shown by the solid arrow. A move to another zone requires shutting the VM down, shown by the dashed arrow. A VNI is zone-scoped, so each zone has its own.

## Terms used in this tutorial

- **ROVS** (OpenShift Virtualization Service on IBM Cloud): the cluster type this page describes.
- **OVE** (OpenShift Virtualization Engine): the licence ROVS uses, charged per instance-hour per bare metal worker node.
- **VSI** (virtual server instance): a VPC virtual server. ROVS has no VSI workers.
- **BYOL** (bring your own licence): not supported on ROVS.
- **VNI** (virtual network interface): zone-scoped.
- **CUDN** (ClusterUserDefinedNetwork): a network that provides secondary interfaces. Standard `NetworkPolicy` resources do not apply to them.
- **NNCP** (NodeNetworkConfigurationPolicy): part of the NMState and OVS bridge configuration that ROVS would have given you pre-configured.
- **ODF** (OpenShift Data Foundation): the storage that on ROVS runs on local NVMe. Its default is `min_size=2`.
- **RHCOS** (Red Hat CoreOS): RHCOS only, no RHEL worker nodes.
- **MTU** (maximum transmission unit): fixed on ROVS.
- **OCP** (OpenShift Container Platform): the full product that ROVS is compared with. Its subscription includes RHEL guest and hosted virtual OpenShift subscriptions.
- **virt-launcher**: the pod that each VM runs inside.
- **ACM** (Advanced Cluster Management): separately licensed.
- **SVVP** (Server Virtualization Validation Program): Microsoft's validation program, under which OpenShift is validated.
- **MTV** (Migration Toolkit for Virtualization): the documented route onto ROVS. It talks to vCenter and has no P2V path at all.
- **P2V** (physical-to-virtual): migration of a physical server into a VM.
- **WSFC** (Windows Server Failover Clustering): the clustering that the SQL Server Failover Cluster Instance warning says fails on ROVS when it uses a shared disk.

## Where these come from

Unless a statement names a different source, every quoted IBM statement on this page is from [OpenShift Virtualization Service limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations). The OVE inclusion table is from [the ROVS overview](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-overview). The ODF sizing figures have their own sources in [Three Nodes or Six? Both Numbers Are IBM's](#three-nodes-or-six-both-numbers-are-ibms). Quotes are verbatim: if one reads oddly, that is IBM's wording, not a paraphrase.
<!-- ev: sources-scope -->

## Settings confirmed on a ROVS cluster

A ROVS cluster showed the same as IBM's limitations page. It had three `mx3d.metal.64x512` workers (`Server Type: physical`), all RHCOS. `OVNKubernetes` ran with cluster MTU 8900 and 9000 on the worker interfaces. None of its storage classes was an `ibmc-vpc-block-*` class. The cluster reported `Outbound Traffic Protection: disabled`, the `persistentReservation` feature gate was `false`, and every Ceph pool was `replicated size 3 min_size 2`. Every bare metal flavor offered in `eu-de-3`, including two without local NVMe (`cx3.metal.64x128`, `mx3.metal.16x128`), carried the `openshift-vs` tag in `ibmcloud ks flavor get`. The nested virtualization result is under [No Nested Virtualization](#no-nested-virtualization).
<!-- ev: lab-check-19-oct -->

## Infrastructure

| Limit | Detail |
|---|---|
| **Bare metal only** | VPC bare metal worker nodes. **No VSI workers**, at any point in the cluster's life -- not in the default pool, not in an added pool. |
| **No Classic infrastructure** | VPC only. Classic is not supported. |
| **Five regions only** | Dallas (`us-south`), Washington DC (`us-east`), Toronto (`ca-tor`), Montreal (`ca-mon`), Frankfurt (`eu-de`). A bare metal flavor in São Paulo (`mx3d.metal.192x2048`, zone `br-sao-1`) also carries the `openshift-vs` tag, but a ROVS create there was refused at once with "not supported in this region" and the same five regions. The console's location list shows the same five. <!-- ev: sao-paulo-refused --> |
| **Flavors must carry the `openshift-vs` tag** | Every worker pool in the cluster must use one. Flavors ending in `d` include the local NVMe that ODF needs. Verify with `ibmcloud ks flavor get --flavor FLAVOR --zone ZONE --provider vpc-gen2`. |
| **OpenShift 4.21 or later** | A manual OpenShift Virtualization install on a standard cluster floors at 4.17; ROVS floors at 4.21. |
| **RHCOS only** | No RHEL worker nodes. |
| **OVN-Kubernetes only** | Calico is not available. |
| **MTU is fixed** | OVN 8900, worker nodes 9000. IBM: "must not be changed". |
| **Bare metal capacity is not guaranteed** | Capacity may not exist in every zone. Check before planning a build. |

Table: Infrastructure limits of ROVS
<!-- ev: limits-table -->

VMware comparison (an approximate mapping for orientation, not an IBM statement): this is closer to buying a converged appliance than building a cluster. The hardware envelope is chosen for you and the network settings come sealed.

## Pods per Worker Set a Ceiling on VMs per Worker

Every VM runs inside its own `virt-launcher` pod, so the number of pods a worker can hold is also a ceiling on its VMs. A live migration puts a second `virt-launcher` pod on the target worker for a short time, so leave some room.

IBM's general service limits page states the rule: "You can run 110 pods per worker node. If you have worker nodes with 11 CPU cores or more, you can support 10 pods per core, up to a limit of 250 pods per worker node." It adds that the count includes the `kube-system` and `ibm-system` pods on the worker ([Service limitations and quotas](https://cloud.ibm.com/docs/openshift?topic=openshift-limitations)). The ROVS limitations page does not mention pods at all.
<!-- ev: pods-ibm-rule -->

On the ROVS cluster used for these checks, all three workers were `mx3d.metal.64x512`, and each reported `250` for both capacity and allocatable pods (`oc get nodes -o custom-columns=N:.metadata.name,PODS:.status.allocatable.pods`). That equals the cap the rule gives for a worker with 11 cores or more.

The platform took a large share of the 250. Running pods on the three workers were 66, 140 and 171. Of those, 53, 114 and 138 were in platform namespaces (`openshift-*`, `kube-system`, `ibm-*`, the cluster network) and the rest were workloads. This cluster also carries operators added for the tests in this series, so a cluster with only the add-ons ROVS installs will hold fewer. Count your own: `oc get pods -A --field-selector spec.nodeName=NODE,status.phase=Running --no-headers | wc -l`.

Each worker took a `/24` of the pod network. `oc get network.config cluster -o jsonpath='{.spec.clusterNetwork}'` returned `hostPrefix: 24`, and each worker's `k8s.ovn.org/node-subnets` annotation held one `/24` (254 usable addresses). So the pod subnet you pass with `--pod-subnet` also limits how many workers the cluster can ever have: a `/17` holds 128 workers' ranges. IBM's page gives 500 workers as the cluster maximum. [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md) shows where the subnet is set.

The kubelet setting was 250. Read from a worker, `oc get --raw "/api/v1/nodes/NODE/proxy/configz"` showed `maxPods: 250`.
<!-- ev: pods-per-worker-run -->

Red Hat's way to raise the limit was not available on that cluster. On a cluster you manage, Red Hat's documentation raises the limit with a `KubeletConfig` object that sets `maxPods` for a `MachineConfigPool` ([Managing the maximum number of pods per node](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/nodes/working-with-nodes), OpenShift 4.21). Red Hat's tested maximum is 2,500 pods per node, and it asks for a `hostPrefix` of 20 as well as a `maxPods` of 2500 ([planning your environment according to object maximums](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/scalability_and_performance/planning-your-environment-according-to-object-maximums)). On that cluster the `hostPrefix` was 24, as above. The `MachineConfigPool` type existed but `oc get mcp` listed no pools, and the cluster had no `KubeletConfig` or `MachineConfig` resource type (`oc get kubeletconfig` returned "the server doesn't have a resource type"). IBM's limits page lists `MachineConfigs` as unsupported.

IBM documents a different way to change kubelet settings. IBM's page on tuning RHCOS worker nodes says to use a `DaemonSet` instead of `MachineConfig` files. Its example is a privileged `DaemonSet` that merges extra settings into `/etc/kubernetes/kubelet.conf` on each worker and then needs a worker reboot ([Tuning performance for Red Hat CoreOS worker nodes](https://cloud.ibm.com/docs/openshift?topic=openshift-rhcos-performance). The examples there set CPU pinning, NUMA and huge pages, and each section carries a "Satellite" tag. The page does not mention `maxPods`.

IBM's page names IBM Support as the contact for the quotas it lists, and the pod limit is not among them. Red Hat supports 2,500 on a cluster you control; that does not make it available here. IBM's rule gives 250 to any worker with 25 or more cores; the 250 was read from `mx3d.metal.64x512` workers.
<!-- ev: pods-not-known -->

## Virtual Machines

### No Nested Virtualization

Nested virtualization is **not supported**. If any of your VMs run a hypervisor of their own -- a nested ESXi lab, a Hyper-V host, a developer VM running Docker Desktop's Linux VM, a KVM-based CI runner -- that workload cannot move to ROVS **with IBM's support**.

Not supported is not the same as blocked. On the ROVS cluster used for these checks, a default Fedora VM (`cpu.model: host-model`) saw `VT-x` and a `/dev/kvm` device, and the worker had `kvm_intel` `nested=Y`. Inside it, `qemu-system-x86_64 -accel kvm` booted a CirrOS guest, whose kernel logged `Hypervisor detected: KVM`. So in that run a nested hypervisor **ran**; IBM does not support it. Do not read a working nested lab as permission to put one in production.
<!-- ev: nested-virt-run -->

### GPU Support Is Uncertain

IBM lists GPU passthrough and vGPU as having **limited support** and gives no detail. If your workload needs a GPU, confirm the specific flavor and configuration with IBM in writing before you plan anything.

### Migration Between Bare Metal Flavors

IBM notes that migration between different bare metal flavors has limitations. If you build a cluster with mixed worker pools -- say a `bx2d` pool and an `mx3d` pool -- do not assume a VM can live migrate freely between them.

### Guest OS Licences Are Yours

You must provide and manage the licences for every operating system and every piece of software inside your VMs, **including Windows**. Nothing in the ROVS licence covers guest operating systems.

This is a real difference from full OCP. A standard OpenShift Container Platform subscription includes RHEL guest and hosted virtual OpenShift subscriptions. **The OVE licence used by ROVS does not.** Every RHEL guest on a ROVS cluster needs its own subscription.

## Licensing

ROVS is licensed exclusively under **OpenShift Virtualization Engine (OVE)**, charged per instance-hour per bare metal worker node.

| Limit | Detail |
|---|---|
| **OVE only** | No other licence model is available. |
| **No BYOL** | Bring-your-own-licence is not supported. |
| **No Cloud Pak entitlement** | Cloud Pak entitlements are not supported. |
| **No `--entitlement` parameter** | IBM states the `entitlement` parameter cannot be specified when creating Virtualization Service clusters or worker pools. |

Table: Licensing limits of ROVS

### What OVE Covers

| Included in OVE | Not included in OVE (needs full OCP) |
|---|---|
| Enterprise secured Kubernetes | Container-based **user application** hosting |
| Hosted control planes | RHEL guest and hosted virtual OpenShift subscriptions |
| Operator Lifecycle Manager | Runtimes, build tools and IDE |
| Compliance and File Integrity operators | CI/CD Pipelines |
| Virtual machine-based workload hosting | Serverless |
| Container-based **infrastructure** workload hosting | Service Mesh |
| User Workload Monitoring -- **VMs only** | Tracing |
| Platform Logging -- **VMs only** | |
| OpenShift GitOps -- **VMs only** | |
| Metering and Cost Management SaaS | |

Table: What the OVE licence includes and excludes

The "VMs only" entries matter. User Workload Monitoring, Platform Logging and OpenShift GitOps are entitled under OVE **for virtual machines only**. If you plan to use them for container workloads on the same cluster, you are outside the entitlement.

Note also what is in neither column: Advanced Cluster Management, Advanced Cluster Security, Quay, and ODF Essentials are separately licensed regardless of which cluster type you pick. If you enable ACM as part of cluster creation, that is a separate licence and subscription agreement.

## Networking

### Live Migration Is Same-Zone Only

**VM live migration is supported within the same zone only.** Moving a VM across zones requires shutting it down.

This has a design consequence that is easy to miss: a set of VMs deliberately spread across three zones for availability **cannot be evacuated across that spread**. When a worker in zone 1 needs maintenance, its VMs can only move to another worker in zone 1.

Zone-spreading VMs works against you on ROVS. IBM: *"Single-zone deployments are recommended for virtualization workloads because they minimize storage latency for VM workloads, simplify VNI configuration (VNIs are zone-specific), and reduce cross-zone storage replication overhead."* And: *"cross-zone storage replication can impact VM performance, and you should avoid cross-zone VM migration when using VNIs."* ([Planning for OpenShift Virtualization](https://cloud.ibm.com/docs/openshift?topic=openshift-virt-plan).)
<!-- ev: ibm-single-zone-quote -->

Combined with same-zone-only live migration, spreading VMs across zones is a blast-radius pattern, not a high-availability pattern. Spread across *nodes* within a zone for maintenance tolerance.

Read that source page with care. Its applies-to block is not specific to ROVS, and it recommends a two-pool architecture with *"a bare metal pool for VM workloads and a VSI pool for infrastructure components"*. **You cannot do that on ROVS**: bare metal only, no VSI workers, at any point in the cluster's life. The single-zone advice holds and is consistent with everything else about ROVS; the cost-optimisation advice on the same page is not for you.

[00 -- Understand ROKS and OpenShift Virtualization Service](00-introduction.md#single-zone-or-multi-zone) sets single-zone and multi-zone side by side in one table.

### VNIs Cannot Float Between Zones

Virtual Network Interfaces are zone-scoped. A VNI attached to a cluster with the floating option follows a VM as it migrates -- but only within one zone, because the VNI cannot exist in another. Plan one VM subnet per zone.

### Network Policies Are Supported With Some Limitations

IBM states that Kubernetes network policies are "supported with some limitations" on Virtualization Service clusters. The page has only this line and lists no limitation.

One concrete limitation was measured. On a 4.21 ROVS cluster, `MultiNetworkPolicy` -- the only in-cluster policy mechanism for secondary networks, and therefore for every localnet VM in this series -- was **off by default** and its CRD was not served. It worked once turned on with one cluster-wide setting, but IBM says that is "not officially supported for ROVS clusters" ([26](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)). Standard `NetworkPolicy`, `AdminNetworkPolicy`, `BaselineAdminNetworkPolicy`, `EgressFirewall` and `EgressIP` *were* served. See [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md).
<!-- ev: network-policy-crds -->

A second limitation was measured: outbound TCP 2040 cannot be blocked. IBM ships a reconciled `AdminNetworkPolicy` that allows TCP 2040 outbound from **every** namespace to **any** address, and an admin `Allow` cannot be tightened by a `NetworkPolicy`. On a live cluster, under a deny-all egress policy, port 8080 was blocked and port 2040 was not. If your design needs a namespace with no unauthorised egress, that is a hole you cannot close with `NetworkPolicy` alone.
<!-- ev: outbound-2040 -->

Ten other standard policy behaviours behaved normally on the 4.21 cluster. See [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#one-limitation-found-and-measured-you-cannot-block-outbound-tcp-2040).
<!-- ev: network-policy-ten-others -->

!!! warning "IBM does not say which limitations"
    That phrase is the entire published statement. IBM does not enumerate which network policy features are restricted, and this page will not guess. If you are designing microsegmentation as a replacement for NSX Distributed Firewall, get the specifics from IBM in writing before you commit to a policy model.

    Two things you *can* rely on: standard `NetworkPolicy` resources apply only to the primary pod network, not to secondary interfaces attached via CUDNs; and traffic between two VMs on the same worker node can be switched inside OVS without ever reaching the VPC fabric, so **VPC security groups are not a complete boundary between VMs on the same host**.

### Outbound Traffic Protection Is Off

Outbound traffic protection is **disabled and cannot be enabled** on a ROVS cluster. This is the reverse of the standard ROKS default for 4.15 and later. Egress control has to come from somewhere else -- VPC security groups, routing, or a firewall appliance.

## Storage

| Limit | Detail |
|---|---|
| **ODF or File Storage for VPC** | Chosen at cluster creation, and at least one is mandatory. Both are add-ons, so either can be enabled later; an existing VM disk moves only by copying it to a new disk on the other storage. |
| **VPC Block Storage is not deployed** | The `ibmc-vpc-block-*` storage classes you would use on a standard ROKS cluster are not present. |
| **ODF runs on local NVMe** | IBM's own warning: node failures can cause data unavailability. |
| **VM snapshots are limited by storage capacity** | Supported, but they consume the same local NVMe as your VM disks. |

Table: Storage limits of ROVS

### Backup Is Scoped to ODF and OpenShift Virtualization Features

IBM's statement is that on ROVS, "backup and restore [is] limited to ODF and OpenShift Virtualization features". In practice that means VM snapshots, ODF's own capabilities, and whatever you layer on top yourself.

Third-party backup operators are **not blocked** -- only OpenShift Virtualization, NMState and Node Maintenance are blocked from OperatorHub. OADP and Veeam Kasten both install normally, and IBM publishes a full tutorial for Kasten on this platform. But they are your responsibility to license, install and run; they are not part of the offering.

Combined with the local-NVMe data-unavailability warning in the Storage table, backups kept on the cluster's own storage share that failure.

## Operations

| Limit | Detail |
|---|---|
| **Worker maintenance may require VM migration or downtime** | And live migration is same-zone only, so a single-zone-per-workload design is not optional if you want maintenance without downtime. |
| **The virtualization add-on cannot be disabled or configured** | See [05 -- Understand what the virtualization add-on does on ROVS](05-the-virtualization-addon.md). |
| **Three operators cannot be installed from OperatorHub** | OpenShift Virtualization, NMState, Node Maintenance. Everything else installs normally. |
| **Optional add-ons come from a limited selection** | IBM restricts the add-on catalogue to what is "suitable for virtualization". |
| **Three worker nodes is the minimum; six is the production floor** | Two different IBM numbers, both correct, for two different questions. See [Three Nodes or Six? Both Numbers Are IBM's](#three-nodes-or-six-both-numbers-are-ibms). |

Table: Operations limits of ROVS

## Three Nodes or Six? Both Numbers Are IBM's

This is the one sizing decision on a ROVS cluster that is expensive to get wrong, and IBM publishes two figures for it. They are not in conflict -- they answer different questions.

| Figure | What it is | Source |
|---|---|---|
| **3 worker nodes** | The **minimum**. IBM's stated floor for a production *cluster*, and the minimum ODF's storage node pool will accept. | [ROVS limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations) |
| **6 worker nodes** | The **production floor for ODF replica-3**, which is what a ROVS cluster runs. | [ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads) |

Table: The two IBM node-count figures

IBM's wording on the six:

> "For production clusters that run rep3, start with 6 nodes. This setup provides N+2 headroom
> with enough capacity for one node in planned maintenance and one unexpected failure without
> risking data availability or data loss. Use a 3-node cluster only for development, testing,
> or proofs of concept where downtime and data loss are acceptable."

**Build to three and you can survive a failure or a maintenance window, but not both at once.** Take one node out for planned maintenance and you are one unexpected failure away from having a single copy of your data, and ODF's default `min_size=2` then stops serving it rather than risk it:

> "With the ODF default `min_size=2`, Ceph blocks all I/O to affected Placement Groups when only
> 1 copy remains ... Virtual servers with data on those PGs experience I/O hang."

This is not the failure mode a VMware admin expects. **Your VMs do not fail over. They hang**, and they stay hung until a copy comes back.

Growing out of it later is not always cheap. Whether you can add nodes one at a time depends on a choice made once, at ODF deployment, from the zone layout -- see [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md#step-6-what-you-just-decided-permanently).

- **Single-zone, or fewer than three zones:** flexible scaling is enabled automatically and the failure domain is `host`. You can start at three and add one node at a time.
- **Multi-zone:** you scale in multiples of three, to keep the zones balanced. Going from three to six is one step, not three.

Combined with [same-zone-only live migration](#live-migration-is-same-zone-only), single zone is the design IBM recommends for virtualization workloads ([Live Migration Is Same-Zone Only](#live-migration-is-same-zone-only)), and it lets you grow one node at a time.

## When to Use a Standard OpenShift Cluster Instead

IBM's own guidance is direct. Use a standard OpenShift cluster if you need any of the following:

| You need | Because on ROVS |
|---|---|
| **VSI worker nodes** | Bare metal only. |
| **Custom storage** | ODF or File Storage for VPC, chosen once, and VPC Block is not deployed. |
| **Full OCP licensing** | OVE only -- no container-based user application hosting, no CI/CD Pipelines, no Serverless, no Service Mesh, no Tracing. |
| **RHEL support** | RHCOS-only workers, and no RHEL guest subscriptions in the OVE entitlement. |
| **Calico CNI** | OVN-Kubernetes only. |
| **Greater add-on flexibility** | A limited add-on selection, and one add-on you cannot disable. |

Table: When to use a standard OpenShift cluster instead of ROVS

To that list, add three practical ones from [No Nested Virtualization](#no-nested-virtualization), [GPU Support Is Uncertain](#gpu-support-is-uncertain) and the Infrastructure table:

- **A region outside the five.**
- **Nested virtualization anywhere in the workload.**
- **A GPU requirement**, because IBM lists GPU passthrough and vGPU as having limited support.

You are not locked out of OpenShift Virtualization by choosing a standard cluster. A standard ROKS cluster can still run OpenShift Virtualization -- you install it yourself from OperatorHub, and you build the NMState, NNCP and OVS bridge configuration that ROVS would have given you. You trade the pre-configuration for the flexibility.

## Will Your Software Vendor Support It? {#workload-certification}

Everything else on this page is about what the *platform* can do. This section is about whether the **software vendor** will support your workload once it is running there, which is a different question with different answers, and it is the one that stops migrations late.

Red Hat supports OpenShift Virtualization as a platform regardless of what runs inside the guest. That says nothing about whether Oracle, SAP or Microsoft support *their* product on it.

| Vendor | Position |
|---|---|
| **Microsoft** | **Windows guests: certified.** Red Hat lists OpenShift Container Platform among the products that inherit Microsoft's Server Virtualization Validation Program (SVVP) certification from their hypervisor and operating system components ([How Red Hat products are SVVP certified](https://access.redhat.com/articles/1261443)). Microsoft's support for SQL Server on that platform was not checked. |
| **SAP** | **Not supported by SAP**, at any tier. See the SAP warning that follows this table -- dev and test are still workable, and the reason why is worth understanding. |
| **IBM software** | Generally fine. IBM states *"most IBM software products are designed to be neutral to hypervisor technologies"* ([Server Virtualization Policy for IBM Software](https://www.ibm.com/support/pages/server-virtualization-policy-ibm-software)). |
| **Oracle** | **No OpenShift Virtualization certification is published.** Oracle certifies at the operating-system level rather than the hypervisor, and its partitioning policy decides how many cores you must license -- potentially every node the VM could ever run on, not the ones it uses. Prefer **Data Guard** over RAC for HA: it avoids both the RAC licence and the question of RAC/ASM on Ceph. Pin the VMs with node selectors so the licensable footprint is a set you chose. Treat this as a commercial question for your Oracle account team **before** you migrate, not a technical one. |

Table: Software vendor positions on OpenShift Virtualization

Each vendor position is from the linked primary source. Licensing positions change; check the source before you quote this table to a vendor. IBM's page does not state that sub-capacity licensing counts only guest cores.
<!-- ev: vendor-positions-read -->

!!! warning "SAP does not support SAP HANA or SAP business applications on OpenShift Virtualization"
    Red Hat states it plainly, in a note at the top of
    [Deploying SAP Workloads with OpenShift Virtualization](https://access.redhat.com/articles/7048369):

    > "SAP does not support SAP HANA and SAP business applications deployed on OpenShift
    > Virtualization."

    **There is no production versus non-production carve-out in that statement.** The distinction
    people reach for is real, but it is about *whose* support you need, not about what SAP allows:

    - **Dev, test, sandbox and training** are workable, because the thing you need supported is the
      platform, and Red Hat supports that. SAP will not help you, and you have accepted that.
    - **Production is not**, because production is exactly when you need SAP to take a call.

    So if SAP is in the estate you are migrating, the production instances do not come to ROVS.
    IBM's alternatives are PowerVS, RISE with SAP on PowerVS, or VPC with SAP-certified profiles.
    Non-production SAP can run on ROVS, with Red Hat supporting the platform and SAP not supporting the workload.

## Guest operating systems are tiered, and "runs fine" is not a tier

Red Hat publishes four distinct levels in [Certified Guest Operating Systems in OpenShift Virtualization](https://access.redhat.com/articles/4234591), and the difference decides who answers the phone:

| Tier | What it means |
|---|---|
| **Certified** | *"Red Hat has tested, certified and will support this combination of hypervisor and guest operating system."* |
| **Commercial Vendor Supported** | Red Hat supports the hypervisor; the OS vendor supports the guest. |
| **Community Supported** | Red Hat supports the hypervisor; the guest OS has community support only. |
| **Known to run** | Red Hat supports the hypervisor and offers **no guarantee** about the guest OS. |

Table: Red Hat guest operating system support tiers

Certified covers RHEL 7 through 10 and Windows 10, 11 and Server 2016/2019/2022/2025. **A legacy guest that boots is not necessarily a supported guest** -- and "we are moving off VMware because it runs our old operating systems" is exactly the case that lands in the bottom tier. Check the article for the specific version before you plan the wave.

!!! warning "SQL Server runs, but Failover Cluster Instances do not -- use Always On instead"
    SQL Server itself is supported (SVVP, in the vendor table). **Windows Server Failover Clustering with a shared
    disk is a different matter**, and it fails on ROVS for two independent reasons.

    **1. The feature gate is off.** WSFC shared disks need SCSI-3 persistent reservations, which
    KubeVirt puts behind a feature gate. On a 4.21 ROVS cluster it was disabled:

    ```
    $ oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.featureGates}'
    { ... "persistentReservation": false ... }
    ```
    <!-- ev: fci-persistent-reservation -->

    It is also absent from the enabled list on the `KubeVirt` CR. Both objects are **IBM-managed** on
    ROVS, so this is not a switch you own.

    **2. There is no storage to put the shared disk on.** Red Hat's own guide,
    [Windows failover clustering in OpenShift Virtualization using SCSI-3 persistent reservations](https://developers.redhat.com/learn/openshift/windows-failover-clustering-red-hat-openshift-virtualization-using-scsi-3),
    lists its prerequisite as *"iSCSI LUNs presented to the cluster's worker nodes using SCSI-3
    Persistent Reservations"* -- **external SAN storage, not ODF**. ROVS gives you ODF on local NVMe
    or File Storage for VPC, [no VPC Block](#storage), and no Fibre Channel. There is nowhere to
    attach the shared disk.

    Always On Availability Groups give each replica its own ODF block PVC, so they need
    neither the reservation nor shared storage. You license every replica rather than getting
    the passive node free, which is the real cost of the switch.

## The Other Question: Should It Be OpenShift At All?

Everything before this section compares ROVS with a **standard OpenShift cluster**. That is the right comparison once you have decided the answer is OpenShift. It is not the first question a VMware administrator leaving Broadcom actually has, which is *which IBM Cloud platform these VMs land on*.

IBM publishes a three-way answer, and this series otherwise does not mention two of the three: **VSI for VPC**, **ROVS**, and **Microsoft Hyper-V on VPC bare metal**.

| | VSI for VPC | **ROVS** | Hyper-V on VPC |
|---|---|---|---|
| **Operational model** | IBM-managed IaaS, per-VM | Bare metal, Kubernetes-based VM management | Bare metal, Windows-native management |
| **Cost model** | Per-VM billing | **Per-host bare metal, consistent monthly cost** | Per-host bare metal, plus Windows DC BYOL |
| **Skills** | Traditional VM and IaaS | **Kubernetes and OpenShift** | Windows Server, Hyper-V, PowerShell, failover clustering |
| **Complexity** | Minimum | **High** | Medium to high |
| **Storage** | VPC block and file | **ODF on local NVMe, or VPC file. No VPC block** | S2D on local NVMe. No VPC block |

Table: IBM's comparison of VSI for VPC, ROVS and Hyper-V on VPC

IBM's stated reasons to choose **ROVS** specifically: complex VMware environments needing NSX-like networking or vSAN-like hyperconverged storage; a need for bare metal performance with dedicated hardware; wanting a Kubernetes control plane for VMs; intending to modernise VM workloads over time; running legacy or unsupported guest operating systems; and having Kubernetes skills *or wanting to develop them*.

Note the last one. **"High" complexity and "Kubernetes and OpenShift skills" are IBM's own words.** For a straightforward lift-and-shift of VMs with ordinary networking and storage, IBM points to VSI for VPC.

### Check what can actually reach ROVS before you choose it

That page compares the three platforms on their merits and assumes you can get your workloads onto whichever one you pick. **For a non-VMware estate, that assumption does not hold, and the migration tool can end up choosing the platform for you.**

MTV, the documented route onto ROVS, talks to vCenter and **has no P2V path at all** ([37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md)). RackWare RMM reaches physical servers, Hyper-V, Nutanix and other clouds, but everything published about it targets **VPC virtual servers** ([57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md)).

So if your estate is physical or non-VMware, work out how it gets across *before* you settle the platform question. Discovering afterwards that the only tool which can see your servers lands them on VSI for VPC is a decision you made by default rather than on purpose.

### Two cautions on that page

It calls ROVS "customer-managed infrastructure". The hardware is not: IBM states elsewhere, and this series verifies, that ROVS **worker nodes are not provisioned in your account** -- you do not own or rebuild them, and you schedule worker updates rather than performing them ([46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md)).

Its compliance table is about the platform, not your design. IBM lists the same programs -- PCI DSS, HIPAA, HITRUST, SOC, ISO and others -- for all three platforms. That means the platform is in scope for those programs. It does **not** mean any architecture you build on it satisfies them: a design with no enforced east-west segmentation fails a PCI-DSS segmentation requirement no matter what the platform is certified for. [61 -- Run two VMs on an isolated Layer 2 network on ROVS](61-end-to-end-layer2-isolated-vms.md) works through exactly that case.

Source: [Migrating VMware workloads to IBM Cloud virtualization platforms](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-vmware-migration-guide). It sits in the Virtualization Solutions collection, which this series treats as guidance to corroborate rather than as a support statement -- see [00 -- Understand ROKS and OpenShift Virtualization Service](00-introduction.md).
<!-- ev: vmware-migration-guide-source -->

## Where These Constraints Show Up Elsewhere in This Series

| Constraint | Tutorial that depends on it |
|---|---|
| Same-zone live migration | [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md), [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md) |
| Fixed MTU 8900/9000 | [20 -- Understand OVN-Kubernetes networking on a ROVS cluster](20-ovn-kubernetes-overview.md), [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md) |
| Pre-configured NNCP and OVS bridge | [22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md), [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md) |
| Storage class and RWX requirement | [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md), [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md) |
| Add-on-managed operator updates | [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md) |
| Network policy limitations | [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md) |
| Backup scoping | [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) |

Table: Constraints and the tutorials that depend on them

## Next steps

- [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md) -- if these constraints are acceptable, this is how you order.
- [05 -- Understand what the virtualization add-on does on ROVS](05-the-virtualization-addon.md) -- the managed component behind several of the entries above.
- [02 -- Check the nodes and operators of a ROVS cluster](02-exploring-your-cluster.md) -- confirming what you actually got.
