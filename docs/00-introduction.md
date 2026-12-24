# Understand ROKS and OpenShift Virtualization Service
<!-- evidence: cited -->
<!-- style: v1 -->

Learn what ROKS and OpenShift Virtualization Service (ROVS) are, what IBM pre-configures, what is fixed, and how each layer maps to its VMware equivalent.

## Terms used in this tutorial

- **ROKS**: Red Hat OpenShift Kubernetes Service. IBM Cloud's fully managed OpenShift offering.
- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud. A pre-configured offering built on ROKS. "ROVS" is the abbreviation in IBM's documentation IDs.
- **OVE**: OpenShift Virtualization Engine. The licence type on ROVS.
- **ODF**: OpenShift Data Foundation. One of the two storage backends you choose between at cluster creation.
- **VPC**: Virtual Private Cloud. A ROKS cluster runs inside one.
- **VSI**: Virtual Server Instance. One of the two worker node types on a standard ROKS cluster.
- **CUDN**: ClusterUserDefinedNetwork. Used to create additional networks, such as Layer 2 segments.
- **KubeVirt**: an open-source project that extends Kubernetes to run VMs. OpenShift Virtualization is built on it.
- **NMState**: an operator that provides declarative host-level network configuration on the bare metal nodes.
- **MTV**: Migration Toolkit for Virtualization.

This page has to name things before the chapters that explain them properly: ODF, CDI, CUDN, OVN and a dozen more. You do not need to understand them yet. The [glossary](99-glossary.md) gives each one a plain definition, the VMware equivalent where there is a fair one, and a link to the chapter that covers it. Keep the glossary open beside this page.

## Where these come from

The fixed-settings and pre-installed tables come from IBM's own pages: [ROVS limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations) for the fixed settings and the licence model, [ROVS overview](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-overview) for the OVE inclusion list, and [Managing the OpenShift Virtualization add-on](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-addon-virtualization) for the three operators.

Four statements carry the rest of this page. The overview says: "OpenShift Virtualization Service is a pre-configured offering that delivers a ready-to-use virtualization platform on Red Hat OpenShift on IBM Cloud, enabling you to run virtual machines with minimal setup". The limitations page says "Outbound traffic protection is disabled and cannot be enabled", "Installation of OpenShift Virtualization, NMState, and Node Maintenance operators from Red Hat OperatorHub is blocked on Virtualization Service clusters" and "Kubernetes network policies supported with some limitations".
<!-- ev: ibm-pages-checked -->

IBM does not say which limitations apply to network policies, so neither does this series. [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md) records that as an open question.

## What Is ROKS?

IBM Cloud's fully managed OpenShift offering is ROKS. IBM provisions, patches, and manages the control plane (master nodes). You are responsible for your worker nodes and the workloads running on them. IBM keeps the OpenShift platform healthy and up to date.

Key points:

- ROKS clusters run inside an IBM Cloud VPC, giving you full control over subnets, security groups, and routing.
- On a standard ROKS cluster, worker nodes can be VSIs or Bare Metal servers, and you can choose between the Calico and OVN-Kubernetes network plugins.
- The OpenShift version tracks the Red Hat release cycle, with IBM managing upgrades to the control plane.

Roughly equivalent to VMware Cloud on AWS or Azure VMware Solution, as the managed platform (an approximate mapping for orientation, not an IBM statement).

## What Is OpenShift Virtualization Service?

ROVS has the long form "Red Hat OpenShift Virtualization Service on IBM Cloud". It is a pre-configured offering built on ROKS. IBM describes it as delivering "a ready-to-use virtualization platform on Red Hat OpenShift on IBM Cloud, enabling you to run virtual machines with minimal setup".

The important word is pre-configured. On a ROVS cluster, the virtualisation stack, the host network configuration, and the storage backend are installed and wired up by IBM during cluster creation. You do not install the virtualisation operators, and on most of them you cannot.

!!! warning "This is not the same as installing OpenShift Virtualization yourself"
    You can also install OpenShift Virtualization by hand on a standard ROKS cluster. That is a different product experience, with different licensing and more manual setup. These tutorials assume ROVS. Where a step only applies to the do-it-yourself path, it is called out explicitly.

!!! warning "ROVS is not 'Virtualization Solutions'"
    IBM also publishes a documentation collection called Virtualization Solutions, which covers VMware-migration guidance across VPC virtual servers, Hyper-V on VPC, and OpenShift Virtualization. That is a guidance collection, not an offering. ROVS is the offering.

### ROVS Compared to a Standard ROKS Cluster

Table: Standard ROKS compared with ROVS.

| Feature | Standard ROKS | OpenShift Virtualization Service (ROVS) |
|---|---|---|
| Licence type | Full OpenShift Container Platform (OCP) | **OVE (OpenShift Virtualization Engine)**, charged per instance-hour per bare metal worker |
| Worker nodes | VSI or Bare Metal | **Bare metal only**, flavors carrying the `openshift-vs` tag |
| Operating system | RHEL or RHCOS | **RHCOS only** |
| Networking | Calico or OVN-Kubernetes | **OVN-Kubernetes only**, MTU fixed |
| Storage | You choose and install | **ODF (local NVMe) or File Storage for VPC**, chosen at cluster creation |
| Virtualisation stack | You install it from OperatorHub | Installed and managed by the `openshift-virtualization` add-on |
| Setup time | Hours | Minutes after the cluster comes up |
| Operator updates | You manage them through OLM | Managed by the add-on |

In short, ROVS gives you a ready-to-use platform for creating and running VMs on OpenShift without having to install and configure the virtualisation stack yourself, at the cost of a set of decisions being made for you and frozen.

## What Is Fixed on a ROVS Cluster

These settings are configured automatically at cluster creation and cannot be changed afterwards. Read this table before you plan a cluster, because several of these are one-way doors.

Table: Settings fixed on a ROVS cluster.

| Setting | Value on ROVS | Note |
|---|---|---|
| Orchestrator | Red Hat OpenShift on IBM Cloud | Not selectable |
| Infrastructure | VPC | No Classic infrastructure support |
| Machine type | **Bare metal only** | No VSI worker nodes, at any point in the cluster's life |
| Operating system | **RHCOS only** | No RHEL workers |
| Network plugin | **OVN-Kubernetes only** | Calico is not available |
| MTU | **OVN 8900, worker nodes 9000** | IBM: "must not be changed" |
| Outbound traffic protection | **Disabled**, cannot be enabled | The reverse of the standard ROKS 4.15+ default |
| Licensing | **OVE only** | No BYOL, no Cloud Pak entitlement; the `--entitlement` parameter cannot be specified |
| Minimum OpenShift version | **4.21 or later** | |
| Virtualisation add-on | Auto-enabled, cannot be disabled, no configuration options | See [05 -- Understand what the virtualization add-on does on ROVS](05-the-virtualization-addon.md) |
| Storage backend | ODF **or** File Storage for VPC, chosen at create time | At least one is mandatory. Both are add-ons, so either can be enabled later; an existing VM disk moves only by copying it to a new disk |

### Outbound traffic protection

IBM's limitations page states that outbound traffic protection is disabled and cannot be enabled on Virtualization Service clusters. The cluster creation page still renders the control, described as "disabled by default for Virtualization Service clusters". Outbound traffic protection stays disabled.

### Where ROVS Is Available

ROVS runs in five regions only:

Table: Regions where ROVS is available.

| Region | Code |
|---|---|
| Dallas | `us-south` |
| Washington DC | `us-east` |
| Toronto | `ca-tor` |
| Montreal | `ca-mon` |
| Frankfurt | `eu-de` |

If your workload has to land somewhere else, ROVS is not an option and you are back to installing OpenShift Virtualization yourself on a standard cluster.

## Single Zone or Multi-Zone

ROVS lets you order a cluster in one zone or across three. The facts behind that choice are spread across this series; the table puts them side by side. You make this choice once, when you order the cluster, because it fixes ODF's layout for the cluster's life.

Table: Single-zone and multi-zone clusters compared.

| | **Single zone** | **Multi-zone (three zones)** |
|---|---|---|
| **One worker fails** | ODF keeps copies on the other workers; VMs restart or move within the zone | The same, within that worker's zone |
| **A whole zone fails** | The cluster is down. Recovery needs a second cluster ([53](53-disaster-recovery.md)) | Storage survives: two of three copies remain ([35](35-vm-storage-with-odf.md#min_size-what-happens-when-copies-are-lost)). VMs on a VNI cannot restart in another zone ([14](14-vni-and-vlan-attachments.md)) |
| **A whole region fails** | Needs a second cluster | Needs a second cluster |
| **Live migration for maintenance** | To any worker | Only to workers in the same zone ([41](41-live-migration.md)) |
| **Storage write latency** | Lowest | Every write crosses zones ([35](35-vm-storage-with-odf.md)) |
| **VNI and localnet networking** | Simple | Each VNI is tied to one zone ([14](14-vni-and-vlan-attachments.md), [21](21-understanding-cudn-and-udn.md)) |
| **Growing ODF** | One worker at a time ([50](50-vm-high-availability.md)) | In multiples of three workers ([50](50-vm-high-availability.md)) |
| **Changing your mind later** | Not possible without a rebuild | Not possible without a rebuild ([04](04-ordering-a-rovs-cluster.md#step-6-what-you-just-decided-permanently)) |
| **IBM's advice** | Recommended for virtualization workloads ([06](06-rovs-limits-and-when-not-to-use-it.md#live-migration-is-same-zone-only)) | Recommended "for high availability" on the ordering page ([04](04-ordering-a-rovs-cluster.md)) |

Single zone fits VM estates that need live migration to any worker or use VNIs. It gets zone and region protection from a second cluster ([53](53-disaster-recovery.md)). Multi-zone keeps storage running when a zone fails, for VMs that use the pod network or overlays rather than VNIs.

## What IBM Pre-installs

The `openshift-virtualization` add-on installs and manages exactly three operators:

Table: The three operators the add-on installs. The last column is an approximate mapping for orientation, not an IBM statement.

| Operator | Namespace | What it does | VMware analogue |
|---|---|---|---|
| **OpenShift Virtualization** (HyperConverged) | `openshift-cnv` | KubeVirt -- lets you define and run VMs as Kubernetes resources. The core of the platform. | The ESXi hypervisor plus vCenter's VM services |
| **NMState** | `openshift-nmstate` | Declarative host-level network configuration on the bare metal nodes. On ROVS the OVS bridge and bridge mapping it manages are **already created for you**. | Configuring physical uplinks and vSwitches on an ESXi host |
| **Node Maintenance** | `openshift-operators` | Handles node maintenance operations for VM workloads -- cordoning, draining and evacuating a node you are about to work on. | Entering an ESXi host into maintenance mode |

A parent "meta" operator manages these three from the `ibm-openshift-virt-operator` namespace, with a custom resource of kind `ibmopenshiftvirtualizations.openshiftvirt.ibm.io`. It reconciles the three child operators against a mirrored catalogue, `custom-redhat-operators-openshiftvirt`, placed in `openshift-marketplace`.

!!! warning "Installing these three from OperatorHub is blocked"
    IBM blocks installation of OpenShift Virtualization, NMState and Node Maintenance from Red Hat OperatorHub on ROVS clusters. They are managed exclusively by the add-on. Other operators -- OADP, Veeam Kasten, the Migration Toolkit for Virtualization, and so on -- install normally.

### Storage Is a Separate, Create-time Choice

ODF is not one of the three add-on-managed operators. It is a create-time integration, and you must choose either ODF or File Storage for VPC when you order the cluster. At least one is mandatory.

If you choose ODF, IBM pre-selects Plan Advanced, Storage type Local Storage, Resource profile Performance, backed by the local NVMe disks on the bare metal workers. The virt default storage class is the one CDI applies to a DataVolume that names no class. It is `ocs-storagecluster-ceph-rbd-virtualization`. It is not the cluster default; that is `ocs-storagecluster-ceph-rbd`. Two annotations, two classes: [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class).

VPC Block Storage is not deployed on ROVS clusters. If you are used to reaching for `ibmc-vpc-block-*` storage classes on a standard ROKS cluster, they are not there. All storage comes from your create-time choice.

### The Migration Toolkit for Virtualization Is Not Pre-installed

If you came here to move VMs off vSphere, you will use the Migration Toolkit for Virtualization (MTV). It is not part of ROVS, and IBM's own MTV tutorial begins by telling you to install the MTV Operator yourself.

Where IBM's MTV material lives is worth knowing, because it is not where you would look. The `rovs-*` product topics do not cover it. The [Learning path for VM administrators](https://cloud.ibm.com/docs/openshift?topic=openshift-learning-path-virt) only points at it (*"If you are migrating from VMware, review the Migration Toolkit for Virtualization to understand the migration path"*). The substance is in the separate Virtualization Solutions collection: a [full MTV tutorial](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-vsphere-openshift-migration), a migration-design section and a troubleshooting topic, all of which [37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md) draws on. That collection is guidance rather than product documentation, and its MTV tutorial targets a version below the ROVS floor. Budget for that as a separate step; installing it is not blocked.

## Architecture Overview

The ROVS stack builds up in layers. The diagram shows them from the VPC at the bottom to your VMs at the top.

![Diagram: the ROVS stack as six layers, from the IBM Cloud VPC at the bottom to your VMs at the top.](images/00/rovs-layers.drawio.svg)

[Download the diagram](images/00/rovs-layers.drawio.svg) to edit it in draw.io.

The diagram shows six layers, numbered from the bottom, nested as they sit in the cluster. Layer 1 is the IBM Cloud VPC, with subnets, security groups, the public gateway, floating IPs, load balancers and VNIs. Layer 2 is the bare metal worker nodes, which run RHCOS and are managed by IBM inside your VPC. Layers 3 to 6 run on those workers. Layer 3 is OVN-Kubernetes networking: the Geneve overlay, CUDNs, localnet and NMState. Layer 4 is storage, either ODF (Ceph on local NVMe) or File Storage for VPC. Layer 5 is the OpenShift Virtualization layer: `virt-controller`, `virt-handler` and `virt-launcher`. Layer 6 is your VMs, the `VirtualMachine` and `VirtualMachineInstance` resources.

### Layer by Layer

1. **IBM Cloud VPC**: the network foundation. Your cluster lives inside a VPC with subnets spread across availability zones. VPC-level constructs (security groups, public gateways, floating IPs, load balancers) control traffic in and out.

2. **Bare Metal Worker Nodes**: physical servers running RHCOS. These are the compute hosts where your VMs run. They are provisioned in IBM's account, not yours, though they attach to your VPC subnets. That distinction matters the moment you try to manage them, and [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md) returns to it. Bare metal is required because KubeVirt needs hardware virtualisation support (Intel VT-x); nested virtualisation is not supported on ROVS.

3. **OVN-Kubernetes Networking**: the cluster's software-defined network. It uses a Geneve tunnel overlay between nodes, roughly as NSX uses Geneve between transport nodes (an approximate mapping for orientation, not an IBM statement). You create additional networks using CUDNs for Layer 2 segments and localnet attachments for direct VLAN connectivity. The NMState operator and the OVS bridge underneath localnet are pre-configured on ROVS.

4. **Storage**: whichever backend you chose at create time. With ODF, distributed Ceph storage runs on the local NVMe in your bare metal nodes, replacing VMFS datastores and vSAN. With File Storage for VPC, storage is served from VPC infrastructure instead.

5. **OpenShift Virtualization**: the KubeVirt layer that lets you create and manage VMs as Kubernetes custom resources. Each VM runs inside a pod, managed by Kubernetes scheduling just like any other workload.

## VMware to ROVS Concept Mapping

This table is a quick reference for VMware admins. Each concept on the left has a direct or close equivalent on the right. The comparisons to VMware are an approximate mapping for orientation, not an IBM statement. The statements about ROVS and IBM in the other columns are as cited in "Where these come from" and on the pages linked in the notes.

Table: VMware concepts and their approximate ROVS equivalents.

| VMware Concept | ROVS Equivalent | Notes |
|---|---|---|
| **vCenter Server** | **OpenShift Console + `oc` CLI** | The web console provides the GUI; `oc` and `virtctl` provide the CLI. There is no single centralised management server -- the API server is the control point. |
| **ESXi Hosts** | **Bare Metal Worker Nodes** | Physical servers in your VPC. OpenShift schedules workloads across them, similar to how DRS places VMs on ESXi hosts. |
| **Host maintenance mode** | **Node Maintenance Operator** + `ibmcloud ks worker reload` | The Node Maintenance Operator drains and evacuates a node; IBM applies bare metal fix packs by reload. |
| **vDS / NSX-T** | **OVN-Kubernetes** | OVN provides a Geneve overlay network. CUDNs replace port groups. Localnet provides direct VLAN access (like a VLAN-backed port group). |
| **VMFS / vSAN** | **ODF (Ceph-based)** or **File Storage for VPC** | With ODF, RBD provides block storage and CephFS provides shared file storage. Storage policies map to StorageClasses. |
| **VM Templates** | **Instance Types + Preferences + DataSources** | Instance Types define resource profiles (t-shirt sizes). Preferences define guest-OS-specific defaults. DataSources reference bootable disk images. Legacy Templates still work. |
| **VMware Tools** | **QEMU Guest Agent** | Installed inside the guest OS. Provides guest info (IP addresses, hostname, OS details) to the platform, enables graceful shutdown, and supports filesystem quiescing. |
| **vMotion** | **Live Migration** | Moves a running VM from one node to another with minimal downtime. On ROVS, **within a single zone only** -- crossing zones requires a shutdown. Requires RWX storage; `ocs-storagecluster-ceph-rbd-virtualization` provides this by default. |
| **DRS** | **Descheduler + Pod Eviction Policies** | The Kubernetes scheduler handles initial placement. The descheduler can rebalance workloads over time. Eviction policies control which VMs can be moved. |
| **Resource Pools** | **Resource Quotas + Limit Ranges** | Resource Quotas cap total resource usage per namespace. Limit Ranges set default and maximum resource requests per individual VM/pod. |
| **NSX Distributed Firewall** | **Kubernetes NetworkPolicies** (with limitations on ROVS) | Applied at the namespace or pod level using label selectors. IBM states network policies are "supported with some limitations" on ROVS without saying which -- see [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md). |
| **vCenter Permissions / SSO** | **RBAC (Roles, RoleBindings, SCCs)** plus **IBM Cloud IAM** | Kubernetes RBAC controls who can do what inside the cluster. IBM Cloud IAM platform roles gate cluster and VPC operations. |

A more comprehensive mapping is available in [03 -- Map VMware concepts to OpenShift Virtualization on ROVS](03-vmware-to-openshift-concept-map.md).

## The KubeVirt Architecture

OpenShift Virtualization is built on KubeVirt, an open-source project that extends Kubernetes to run VMs. Knowing its components helps you troubleshoot and reason about VM behaviour.

### Core Components

#### virt-controller (Deployment)

- Runs as a deployment in the `openshift-cnv` namespace.
- Watches for VirtualMachine and VirtualMachineInstance custom resources.
- Responsible for creating and managing virt-launcher pods when a VM is started.
- Roughly equivalent to the vpxd service in vCenter, which coordinates VM lifecycle operations (an approximate mapping for orientation, not an IBM statement).

#### virt-handler (DaemonSet)

- Runs as a DaemonSet: one pod on every worker node that can host VMs.
- Communicates with the local libvirt/QEMU process inside each virt-launcher pod.
- Manages VM state transitions (start, stop, migrate) on its node.
- Roughly equivalent to the hostd agent on an ESXi host (an approximate mapping for orientation, not an IBM statement).

#### virt-launcher (Pod, one per running VM)

- Each running VM gets its own virt-launcher pod.
- Inside this pod, a QEMU process runs the actual virtual machine.
- The pod's lifecycle is tied to the VM's lifecycle: when the VM shuts down, the pod terminates.
- Kubernetes manages scheduling, resource allocation, and networking for this pod just like any other.
- Roughly equivalent to the VMX process on an ESXi host, wrapped in a Kubernetes pod (an approximate mapping for orientation, not an IBM statement).

#### virt-api (Deployment)

- Provides the API endpoint for VM-related operations.
- Validates and mutates VirtualMachine resources.
- Handles subresource operations like console access, VNC, and migration triggers.

### How a VM Starts

1. You create a `VirtualMachine` resource (via YAML, the console, or `virtctl`).
2. `virt-controller` sees the new resource and creates a `virt-launcher` pod.
3. The Kubernetes scheduler places the pod on an appropriate bare metal node.
4. `virt-handler` on that node detects the new pod and instructs QEMU to start the VM.
5. The VM boots, and the QEMU Guest Agent (if installed) reports guest details back.

The diagram shows the same sequence.

![Diagram: six steps from creating a VirtualMachine to a running QEMU process: virt-api, virt-controller, the Kubernetes scheduler, virt-handler and the virt-launcher pod.](images/00/vm-start.drawio.svg)

[Download the diagram](images/00/vm-start.drawio.svg) to edit it in draw.io.

The diagram shows six numbered steps, joined by arrows. Steps 1 to 4 run left to right across the top, and steps 5 and 6 run on the worker node, in the lower part of the diagram. You create a `VirtualMachine`. `virt-api` validates the resource. `virt-controller` creates the `virt-launcher` pod. The Kubernetes scheduler places the pod on a bare metal node. `virt-handler` on that node tells QEMU to start the VM. The `virt-launcher` pod holds the running QEMU process, which is your VM.

## Next steps

This tutorial series walks you through ordering, understanding and operating a ROVS cluster:

- [01 -- Learn OpenShift concepts for VMware admins on ROVS](01-openshift-basics-for-vmware-admins.md): core Kubernetes/OpenShift concepts translated for VMware admins.
- [02 -- Check the nodes and operators of a ROVS cluster](02-exploring-your-cluster.md): hands-on walkthrough of a running ROVS cluster.
- [03 -- Map VMware concepts to OpenShift Virtualization on ROVS](03-vmware-to-openshift-concept-map.md): comprehensive side-by-side reference.
- [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md): console and CLI ordering, prerequisites, and the choices you cannot undo.
- [05 -- Understand what the virtualization add-on does on ROVS](05-the-virtualization-addon.md): what IBM installs and manages on your behalf, and how it updates.
- [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md): the constraint list, and IBM's own guidance on when to pick a standard cluster instead.

From there, you move into networking fundamentals, creating your first VM, and day-2 operations.
