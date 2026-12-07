# Look up the acronyms used in the ROVS tutorials
<!-- evidence: cited -->
<!-- style: v1 -->

These tutorials use around fifty acronyms. This page explains each one in plain terms, and gives the VMware equivalent where there is a fair one.

<!-- ev: definitions-checked -->

The acronyms are mostly unavoidable. They are the names of real resources you will type into `oc` and `ibmcloud` commands. The VMware equivalents are an approximate mapping for orientation, not an IBM statement.

!!! note "Where a term has a whole chapter, this page does not repeat it"
    Each entry links to the tutorial that covers it properly. This page is for
    recognising a term when it appears, not for learning it.

![Diagram: Inside an IBM Cloud account, a VPC holds a VNI that attaches to the bare metal workers of the ROVS cluster. The cluster holds the VM, ODF storage, OpenShift RBAC, CUDN and NAD networks and OVN. IAM, COS and KMS sit in the account.](images/99/glossary-map.drawio.svg)

[Download the diagram](images/99/glossary-map.drawio.svg) to edit it in draw.io.

The diagram shows where the terms in this glossary sit. IAM, COS and KMS belong to the IBM Cloud account. A VNI in the VPC attaches to a bare metal worker. Inside the ROVS cluster, a VM stores its disk as a PVC on ODF and attaches to a NAD, which a CUDN creates. IBM Cloud service access roles sync into OpenShift RBAC.

## The two product names people mix up

Table: ROKS and ROVS.

| Term | What it is |
|---|---|
| **ROKS** | Red Hat OpenShift Kubernetes Service. IBM Cloud's managed OpenShift. IBM runs the control plane; you run the worker nodes and the workloads. |
| **ROVS** | Red Hat OpenShift Virtualization Service. A **pre-configured ROKS cluster** built for running virtual machines. IBM installs and manages the virtualisation stack, fixes the networking, and licenses it differently. Everything in this series assumes ROVS. |

The difference matters constantly, because guidance written for a standard ROKS
cluster often does not apply to ROVS. See
[00 -- Understand ROKS and OpenShift Virtualization Service](00-introduction.md) and
[06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md).

## Licensing and commercial terms

Table: licensing and commercial terms.

| Term | Meaning | Why you care |
|---|---|---|
| **OVE** | OpenShift Virtualization Engine. The only licence model ROVS offers, charged per instance-hour per bare metal worker. | It covers running VMs. It does **not** cover container-based user applications, and it does not include guest OS licences. [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md) |
| **OCP** | OpenShift Container Platform. The full-fat OpenShift subscription. | The thing OVE is a subset of. If you need what OVE excludes, you need a standard cluster. |
| **BYOL** | Bring Your Own Licence. | Not supported on ROVS. |
| **Cloud Pak** | IBM's bundled software entitlements. | Also not supported on ROVS. |

## IBM Cloud infrastructure

Table: IBM Cloud infrastructure terms.

| Term | Meaning | VMware equivalent |
|---|---|---|
| **VPC** | Virtual Private Cloud. The isolated IBM Cloud network your cluster lives in: subnets, routing, security groups. | The physical and logical network your ESXi cluster sits on |
| **VNI** | Virtual Network Interface. A VPC network interface that can be created independently and attached to something -- on ROVS, attached to a bare metal worker on a VLAN so VMs can reach a VPC subnet. [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md) | A vmnic / uplink, but software-defined and movable |
| **FIP** | Floating IP. A public IP address you attach to an interface. [13 -- Reserve private IPs and floating IPs for ROVS VMs](13-reserved-and-floating-ips.md) | A NAT'd public address on a perimeter firewall |
| **PGW** | Public Gateway. The VPC's outbound path to the internet for a subnet. [12 -- Create and attach a public gateway in IBM Cloud VPC](12-public-gateways.md) | An outbound NAT gateway |
| **TGW** | Transit Gateway. Connects VPCs to each other and to on-premises links. [18 -- Reach ROVS VMs over Transit Gateway and Direct Link](18-transit-gateway-and-direct-link.md) | A backbone router between sites |
| **IAM** | Identity and Access Management. IBM Cloud's own permission system, which governs access before the cluster's own permissions do. | vCenter SSO, roughly |
| **CIDR** | Classless Inter-Domain Routing -- the `10.0.0.0/24` notation for an address range. | The same thing |
| **KMS** | Key Management Service. Where encryption root keys live. | A KMS provider for vSphere encryption |
| **COS** | Cloud Object Storage. On ROVS it backs the cluster's internal image registry. | A datastore for the content library, roughly |

## OpenShift and Kubernetes

Table: OpenShift and Kubernetes terms.

| Term | Meaning | VMware equivalent |
|---|---|---|
| **CRD** | Custom Resource Definition. How Kubernetes is extended with new object types. A `VirtualMachine` is one. | -- |
| **CR** | Custom Resource. An actual object of a custom type. | -- |
| **OLM** | Operator Lifecycle Manager. Installs and updates operators. | -- |
| **CSV** | ClusterServiceVersion. The object that represents an installed operator version. `oc get csv` is how you check what is installed. | -- |
| **RBAC** | Role-Based Access Control. Who can do what inside the cluster. [51 -- Control VM access and tenant isolation on ROVS with RBAC](51-rbac-and-multitenancy.md) | vCenter roles and permissions |
| **ClusterRole** | A named list of permissions in OpenShift, applying across the whole cluster. A **Role** is the same thing scoped to one namespace. Neither names a person. [59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md) | A vCenter role |
| **RoleBinding** | The object that attaches a Role or ClusterRole to someone. A **ClusterRoleBinding** does it cluster-wide. [51 -- Control VM access and tenant isolation on ROVS with RBAC](51-rbac-and-multitenancy.md) | A permission assignment on a vCenter object |
| **ServiceAccount** | An identity **inside** the cluster, used by software rather than people. Not the same as an IBM Cloud service ID. [51 -- Control VM access and tenant isolation on ROVS with RBAC](51-rbac-and-multitenancy.md) | A service account in vCenter |
| **SCC** | SecurityContextConstraints. OpenShift's rules for what a pod is allowed to do -- privileges, capabilities, users. [56 -- Check what a ROVS virtual machine runs as on the host](56-vm-security.md) | Host hardening policy |
| **PVC** | PersistentVolumeClaim. A request for storage. A VM disk is one. [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) | A VMDK, plus the request for it |
| **PV** | PersistentVolume. The actual storage the claim is bound to. | The VMDK on the datastore |
| **RWO / RWX** | ReadWriteOnce / ReadWriteMany -- whether a volume can be mounted by one node or several. **Live migration needs RWX.** [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md) | Non-shared versus shared datastore |
| **CNI** | Container Network Interface. The pluggable networking layer. On ROVS it is always OVN-Kubernetes. | -- |
| **API** | The cluster's control point. Everything -- console, `oc`, `virtctl` -- talks to it. | vCenter's API |

## Virtual machines and KubeVirt

Table: virtual machine and KubeVirt terms.

| Term | Meaning | VMware equivalent |
|---|---|---|
| **KubeVirt** | The upstream project that lets Kubernetes run VMs. OpenShift Virtualization is Red Hat's productised build of it. | The hypervisor plus its management services |
| **VM** | `VirtualMachine`. The persistent definition -- it exists whether the VM is running or not. [40 -- Manage the lifecycle of a VM on ROVS with virtctl](40-vm-lifecycle.md) | The VM object in vCenter |
| **VMI** | `VirtualMachineInstance`. The *running* instance. Stop the VM and the VMI disappears; the VM stays. | A powered-on VM's runtime state |
| **virt-launcher** | The pod that wraps the running QEMU process. One per running VM. | The VMX process on an ESXi host |
| **QEMU** | The emulator that actually runs the guest. | The VMM |
| **CDI** | Containerized Data Importer. Imports and converts disk images into PVCs. | The thing that turns an OVA into a VMDK |
| **DV** | DataVolume. A PVC plus instructions for how to fill it -- from a URL, a registry, or another disk. [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) | Deploying from a template |
| **DataSource** | A named pointer to a bootable golden image. [39 -- Build a golden image on ROVS and publish it as a DataSource](39-golden-images-and-datasources.md) | A content library template |
| **Instance type / Preference** | The modern replacement for Templates: instance types set CPU and memory, preferences set guest-OS defaults. [34 -- Create VM templates and instance types on ROVS](34-vm-templates-and-instancetypes.md) | T-shirt sizes plus guest OS customisation |
| **QGA** | QEMU Guest Agent. Reports guest IPs and hostname, enables graceful shutdown and filesystem quiescing. | VMware Tools' guest agent |
| **MTV** | Migration Toolkit for Virtualization. Red Hat's vSphere-to-OpenShift migration operator. **Not pre-installed on ROVS** -- you install it. [37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md) | -- |
| **MTC** | Migration Toolkit for Containers. A *different* tool, for containers. It cannot be used on ROVS. | -- |
| **OADP** | OpenShift API for Data Protection. Backup, based on Velero. [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) | A backup product |
| **NMO** | Node Maintenance Operator. Cordons, drains and evacuates a node. One of the three operators IBM pre-installs. | Host maintenance mode |

## IBM Cloud access and identity

Two systems grant access on ROVS and blurring them is the commonest mistake.
[59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md) covers this properly.

Table: IBM Cloud access and identity terms.

| Term | Meaning | VMware equivalent |
|---|---|---|
| **IAM** | Identity and Access Management. IBM Cloud's own permission system, which governs access before OpenShift RBAC does. | vCenter SSO |
| **platform role** | An IBM Cloud role governing a cluster **as a resource** -- Viewer, Operator, Editor, Administrator. Decides whether you can **find** the cluster, not what you may do inside it. [59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md) | Permission on the vCenter inventory object |
| **service access role** | An IBM Cloud role that syncs into OpenShift RBAC -- Reader, Writer, Manager. **All three apply to the whole cluster**, never to one namespace. Manager becomes `cluster-admin`. [59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md) | Permission inside the vCenter object |
| **access group** | A named bundle of identities that policies attach to, instead of attaching them to each person. How you grant anything at scale. [59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md) | A vCenter group |
| **service ID** | A non-human IBM Cloud identity with its own API key, for automation. **Not** the same thing as a Kubernetes ServiceAccount. [59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md) | A service account in vCenter SSO |
| **trusted profile** | An IBM Cloud identity that a federated user or a workload can assume, instead of being granted access individually. | -- |
| **resource group** | An IBM Cloud container used to scope policies. It narrows VPC access correctly; it **cannot** narrow access within a cluster. [59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md) | A vCenter folder, roughly |
| **CBR** | Context-Based Restriction. Limits which networks may reach a service. Needs the VPC's **public gateway IPs** as well as the VPC, or the OpenShift console stops signing in. | A firewall rule in front of vCenter |

!!! danger "The one rule to carry away"
    **OpenShift RBAC is additive. There is no deny.** A `RoleBinding` can only add permissions --
    it can never take back what a service access role already granted. So grants start from zero
    and add; nothing is ever trimmed.

## Networking

This is where the acronyms are thickest, and where getting them confused costs the
most time.

Table: networking terms.

| Term | Meaning | VMware equivalent |
|---|---|---|
| **OVN** | Open Virtual Network. The SDN that OpenShift uses. On ROVS it is the only option. [20 -- Understand OVN-Kubernetes networking on a ROVS cluster](20-ovn-kubernetes-overview.md) | NSX-T |
| **OVS** | Open vSwitch. The switch on each node that OVN programs. | The vSwitch on an ESXi host |
| **Geneve** | The tunnel protocol OVN uses between nodes. | Geneve, as used by NSX-T |
| **UDN** | `UserDefinedNetwork`. An extra network, scoped to **one namespace**. [21 -- Choose and configure CUDN and UDN networks on ROVS](21-understanding-cudn-and-udn.md) | A port group usable by one tenant |
| **CUDN** | `ClusterUserDefinedNetwork`. An extra network, **cluster-scoped**, offered to namespaces by label selector. The usual choice on ROVS. [21 -- Choose and configure CUDN and UDN networks on ROVS](21-understanding-cudn-and-udn.md) | A distributed port group on a vDS |
| **Localnet** | A CUDN topology that bridges VMs directly onto a VLAN, and so onto a VPC subnet. [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md) | A VLAN-backed port group |
| **Layer 2** | A CUDN topology that gives an isolated switched segment with no external path of its own. [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md) | An isolated port group with no uplink |
| **Primary vs secondary** | A *primary* UDN replaces a VM's default network; a *secondary* one is an additional interface alongside it. The distinction decides what reaches the outside world. | -- |
| **NAD** | `NetworkAttachmentDefinition`. The per-namespace object a VM actually attaches to. CUDNs create these for you -- you rarely write one. | The port group as it appears to a VM |
| **NNCP** | `NodeNetworkConfigurationPolicy`. Declarative host network config. **On ROVS these are pre-built by IBM -- you read them, you do not create them.** [22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md) | Host network configuration you would normally set per host |
| **NMState** | The operator that applies NNCPs. One of the three IBM pre-installs. | -- |
| **MTU** | Maximum Transmission Unit -- the largest frame size. Fixed on ROVS at 8900 (OVN) and 9000 (workers), and must not be changed. | Jumbo frame configuration |
| **VLAN** | The 802.1Q tag that separates traffic on a shared link. Used by localnet. | The same thing |
| **IPAM** | IP Address Management -- whatever decides which address a VM gets. | DHCP plus your address plan |
| **EgressIP** | Pins a namespace's outbound traffic to a chosen source address. [27 -- Control VM egress with EgressFirewall and EgressIP on ROVS](27-egress-ip-and-firewall.md) | A SNAT rule |
| **EgressFirewall** | Restricts where a namespace may send traffic. [27 -- Control VM egress with EgressFirewall and EgressIP on ROVS](27-egress-ip-and-firewall.md) | An outbound firewall rule set |
| **NetworkPolicy** | The standard Kubernetes traffic rule. Applies to the **primary pod network only** -- not to secondary interfaces. [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md) | NSX Distributed Firewall, narrower |
| **MultiNetworkPolicy** | The policy type for *secondary* networks. Off by default on ROVS, so its CRD is not served until turned on. It worked once turned on, but IBM does not officially support turning it on. [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md) | -- |
| **LB** | Load Balancer. On ROVS these are VPC load balancers. [16 -- Distribute traffic to ROVS VMs with a VPC load balancer](16-vpc-load-balancers.md) | NSX or a hardware load balancer |

## Storage

Table: storage terms.

| Term | Meaning | VMware equivalent |
|---|---|---|
| **ODF** | OpenShift Data Foundation. Ceph-based storage running on the workers' local NVMe. One of the two storage choices, made once at cluster creation. [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) | vSAN |
| **Ceph** | The distributed storage system underneath ODF. | The vSAN datastore engine |
| **RBD** | RADOS Block Device. Ceph's block storage -- what VM disks sit on. | VMFS block storage |
| **CephFS** | Ceph's shared filesystem. | An NFS datastore |
| **OSD** | Object Storage Daemon. One per disk; the thing that actually stores data. | A vSAN disk group member |
| **MON / MGR / MDS** | Ceph's monitor, manager and metadata services. | vSAN cluster services |
| **StorageClass** | Names a kind of storage and how to provision it. **Which one you pick matters for VMs** -- see [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class). | A storage policy |
| **Failure domain** | The unit ODF spreads replicas across -- `host` on a single-zone cluster, `zone` on a multizone one. Fixed at ODF deployment. | A vSAN fault domain |

## VMware terms used for comparison

These appear throughout as the thing being compared *to*. They are listed here for
readers coming the other way -- from Kubernetes towards VMware.

Table: VMware terms used for comparison.

| Term | Meaning |
|---|---|
| **vDS** | vSphere Distributed Switch |
| **NSX-T** | VMware's software-defined networking |
| **DRS** | Distributed Resource Scheduler -- automatic VM placement and rebalancing |
| **VMFS** | VMware's clustered filesystem for block datastores |
| **vMotion** | Live migration of a running VM between hosts |
| **VIB** | vSphere Installation Bundle -- a package installed onto an ESXi host |

## Where these come from

Each term is defined in the page that introduces it. The sources for those pages are listed at the end of each page.

## Next steps

- [00 -- Understand ROKS and OpenShift Virtualization Service](00-introduction.md) -- how these pieces fit together.
- [03 -- Map VMware concepts to OpenShift Virtualization on ROVS](03-vmware-to-openshift-concept-map.md) -- the same mapping, with more detail on each pair.
- [90 -- CLI Cheatsheet](90-cli-cheatsheet.md) -- the commands that use these objects.
