# OpenShift Virtualization Service on IBM Cloud
<!-- evidence: cited note="Marked cited, not none, for one linked claim: IBM names the bridge br-eth1 and the localnet vpc-vlans in its own troubleshooting documentation (link resolved live, HTTP 200, 2026-09-11). The rest of the page is navigation." -->
<!-- style: v1 -->

A structured set of tutorials for VMware administrators running virtual machines on **Red Hat OpenShift Virtualization Service (ROVS)** on IBM Cloud.

ROVS is a managed, pre-configured offering. IBM owns the cluster, installs and
manages the virtualization operators, and pre-configures the node networking.
You order it, then you run VMs on it.

!!! warning "This is not a do-it-yourself install"
    On ROVS the worker nodes are **not in your account**, several settings are fixed
    at cluster creation and cannot be changed, and three operators arrive
    pre-installed and cannot be removed or configured. If you want to install and
    manage OpenShift Virtualization yourself, ROVS is the wrong product — see
    [ROVS Limits and When Not to Use It](06-rovs-limits-and-when-not-to-use-it.md).

![Diagram: the reading path. Introduction leads to ordering a cluster and installing the CLI tools, then to the networking and virtual machine sections. Day-2 operations, advanced topics, walkthroughs and reference sit below.](images/index/reading-path.drawio.svg)

[Download the diagram](images/index/reading-path.drawio.svg) to edit it in draw.io.

The diagram shows the path the page recommends. You start with the introduction in the Getting Started group, then order a cluster and install the CLI tools, which are in the group for your ROVS cluster. When a cluster is running, you go on to the networking sections and the virtual machine sections. The Day-2 Operations, Advanced Topics, End-to-End Walkthroughs and Reference groups are the other tutorial groups.

## New to ROVS and no cluster yet?

Start with the [course](https://www.commsology.com/courses/): short interactive units that teach ROVS from the tested chapters, with no cluster needed.

## Start here: choose your path

| If you want to... | Read, in this order |
|---|---|
| Understand ROVS if you know VMware but not OpenShift | [Introduction](00-introduction.md), [OpenShift basics for VMware admins](01-openshift-basics-for-vmware-admins.md), [Concept map](03-vmware-to-openshift-concept-map.md) |
| Order and set up a cluster | [Ordering a cluster](04-ordering-a-rovs-cluster.md), [The virtualization add-on](05-the-virtualization-addon.md), [Limits and when not to use ROVS](06-rovs-limits-and-when-not-to-use-it.md), [Install the CLI tools](07-installing-cli-tools.md) |
| Run a first VM | [Your first VM](30-your-first-vm.md), then [VM templates and instance types](34-vm-templates-and-instancetypes.md) |
| Put a VM on your VPC network | [VPC networking overview](10-vpc-networking-overview.md), [VNI and VLAN attachments](14-vni-and-vlan-attachments.md), [CUDN localnet](23-cudn-localnet-networking.md), [VM on localnet](31-vm-on-localnet.md) |
| Isolate VMs from each other | [Understanding CUDN and UDN](21-understanding-cudn-and-udn.md), [CUDN Layer 2](24-cudn-layer2-networking.md), [Network policies](26-network-policies-and-security.md) |
| Move VMs from vSphere | [Migrating with MTV](37-migrating-vms-with-mtv.md), [Windows VMs](38-windows-vms.md), [Storage migration](48-storage-migration.md) |
| Back up VMs and plan for a site failure | [Backup and snapshots](43-backup-and-snapshots.md), [VM high availability](50-vm-high-availability.md), [Disaster recovery](53-disaster-recovery.md) |
| Run VMs day to day | [VM lifecycle](40-vm-lifecycle.md), [Live migration](41-live-migration.md), [Troubleshooting](45-troubleshooting.md), [Updates and maintenance](46-updates-and-maintenance.md) |

Every chapter reports what was run and what was not. [How these chapters were tested](08-how-these-chapters-were-tested.md)
explains how to read those reports.

## How to use these tutorials

Start with the [introduction](00-introduction.md), then
[order a cluster](04-ordering-a-rovs-cluster.md) and
[install the CLI tools](07-installing-cli-tools.md). If you already have a cluster
running, jump to the networking or virtual machine sections.

New to the terminology? The [glossary](99-glossary.md) explains every acronym in
these tutorials, with its VMware equivalent where there is one.

Each tutorial is self-contained but references related ones where relevant. The
**End-to-End Walkthroughs** tie several together into complete working examples.

## Tutorial groups

| Series | Topics |
|---|---|
| **00-03: Getting Started** | What ROVS is, OpenShift basics for VMware admins, exploring your cluster, the VMware concept map |
| **04-07: Your ROVS Cluster** | Ordering a cluster, the virtualization add-on, limits and when not to use ROVS, installing the CLI tools |
| **10-19: VPC Networking** | Subnets and address prefixes, public gateways, reserved and floating IPs, VNI and VLAN attachments, security groups, load balancers, routing, Transit Gateway and Direct Link, DNS |
| **20-27: OVN & CUDN Networking** | OVN-Kubernetes, UDN and CUDN, verifying the pre-configured bridge, localnet, Layer 2, Layer 2 with external connectivity, network policies, egress IP and egress firewall |
| **30-39: Virtual Machines** | Your first VM, VMs on localnet and Layer 2, DHCP and MAC, templates and instance types, storage, cloud-init and sysprep, migrating from VMware, Windows VMs, golden images |
| **40-49: Day-2 Operations** | Lifecycle, live migration, monitoring, backup and snapshots, resource management, troubleshooting, updates, observability and logging, storage migration, cost management |
| **50-56: Advanced Topics** | High availability, RBAC and multitenancy, multi-network topologies, disaster recovery, GitOps, Ansible, VM security |
| **60-62, 64-69: End-to-End Walkthroughs** | A localnet VM, an isolated Layer 2 VM pair, a three-tier application, RackWare DR between two clusters, RackWare with an application pause and a primary UDN target, RackWare DR from ROVS to a VPC virtual server, building and operating the RackWare RMM, RackWare recovery on one cluster, Windows sources and testing a DR copy |
| **90-92: Reference** | CLI cheatsheet, OVN debug cheatsheet, KubeVirt API cheatsheet |

!!! note "Read values off your own cluster"
    IBM names the OVS bridge and the localnet — `br-eth1` and `vpc-vlans` — in its
    [localnet troubleshooting topic](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-localnet-udn-not-working), as resources that already exist. They matched the
    cluster used for these tutorials. A troubleshooting page tells you what to check, not what is guaranteed, and
    IBM commits to no naming. Where a tutorial here needs one, it shows you how to read the
    real value from your cluster rather than giving you a constant to copy. Use what your cluster
    reports.

!!! note "Demo environment values"
    The tutorials use values from a demo environment: hostnames, IP addresses, VPC
    names. Adjust them to match your own. Most tutorials open with a variables block
    for exactly this.
