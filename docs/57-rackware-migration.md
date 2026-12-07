# Migrate non-vSphere VMs to ROVS with RackWare RMM
<!-- evidence: blocked reason="the ROVS target path rests on a statement RackWare made to the owner, not on any published source. Settled by: buying one unit of the Migration Service (the licence is included) and recording which kubevirt.io and cdi.kubevirt.io objects RMM creates, and how it boots the target. See research/archive/2026-09-15-rackware-incorporation-plan.md." -->
<!-- style: v1 -->

RackWare RMM replicates a running source over SSH and reaches servers MTV cannot. This chapter covers what is published about it and what is unproven for ROVS.

[37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md) is the chapter for vSphere. This is the chapter for everything else.

MTV talks to vCenter. It reads VMDKs, it copies them, and it converts the guest with `virt-v2v`. That is an excellent answer when your estate is VMware, and **no answer at all** when it is not. If you have physical servers still running the application nobody will rewrite, or Hyper-V, or Nutanix, or a handful of machines in another cloud, MTV has nothing for you. There is no P2V path in it.

**RackWare RMM is a different kind of tool.** It does not move disks. It logs into a *running* source over SSH, snapshots its filesystems, and reconstructs that filesystem on a target it boots into a kernel of its own. It never sees your hypervisor, which is why it does not care what your hypervisor is, or whether you have one.

![Diagram: RackWare RMM reaches a running source over SSH, boots the target into the microkernel, and the target pulls file data over a reverse SSH tunnel, optionally through a bridge server.](images/57/rmm-replication.drawio.svg)

[Download the diagram](images/57/rmm-replication.drawio.svg) to edit it in draw.io.

The diagram shows RackWare RMM, which holds SSH access to every source in scope. RMM reaches the running source over SSH on port 22, or through `RWSSHDService` on Windows. The source takes a snapshot, with LVM on Linux and VSS on Windows. RMM boots the target, a VM on ROVS, into the RackWare microkernel. The target pulls file data from the source over a reverse SSH tunnel. The reverse SSH tunnel is dashed: RackWare states that a ROVS target works, and the link is unproven. A dashed bridge server, doing iptables DNAT with a Transit Gateway and a Classic portable static subnet, sits between source and target. It is used only when their networks cannot reach each other at layer 3.

## Terms used in this tutorial

- **RMM** (RackWare Management Module): the RackWare appliance that holds the SSH access to the sources and drives the replication.
- **MTV** (Migration Toolkit for Virtualization): the operator that migrates vSphere VMs; [37](37-migrating-vms-with-mtv.md) covers it.
- **P2V** (physical to virtual): moving a physical server into a VM.
- **RPO** (recovery point objective): how much recent data you can afford to lose.
- **RWSync** and **TNG**: the two engines RMM uses to transfer data. [How RMM Actually Works](#how-rmm-actually-works) compares them.
- **Microkernel**: the RackWare kernel that RMM boots the target into.
- **CDI** (Containerized Data Importer): the component that imports disk images into persistent volume claims.
- **BYOL** (bring your own licence): an RMM image that you license yourself.
- **VSI**: an IBM Cloud VPC virtual server instance.

## The ROVS target is RackWare's statement, not a documented capability

!!! warning "Read this before you plan anything around the ROVS target"
    **Everything RackWare and IBM publish about RMM targets IBM Cloud VPC virtual servers and bare metal.** IBM's catalog listing for the Migration Service enumerates eight supported use cases and every one of them ends at a VPC virtual server or bare metal. RackWare's own list of supported environments names VMware, OLVM, Nutanix, Hyper-V, KVM, Xen, RHV and OpenStack. **OpenShift Virtualization and KubeVirt are not on it.** RackWare's knowledge base returns no results for `KubeVirt` or for `"OpenShift Virtualization"`.

    **RackWare has told the author of this series directly that RMM auto-provisions an OpenShift Virtualization target.** No public source supports it. This chapter is written on that basis.

Two separate true things sit next to each other and are easily fused into a third thing nobody has verified:

- **RMM auto-provisioning is real and documented** for VPC virtual server instances. IBM: "While RMM has an auto-provision feature to automatically provision an IBM Cloud VPC virtual server instance, appropriately sized, this feature was not used in this tutorial."
- **RackWare does have an OpenShift product**, but it is **SWIFT**, not RMM, and it moves *containers*. Its [support matrix](https://rackware.freshdesk.com/support/solutions/articles/5000898771-support-matrix-of-swift) covers OpenShift 4.5--4.21 and namespaces, workloads, PVC data and registries. It does not mention KubeVirt or virtual machines. RackWare's own site files OpenShift under *Containers*.

The single source that joins them is [one RackWare blog post](https://www.rackwareinc.com/post/seamless-vmware-to-red-hat-openshift-virtualization-migration-with-rackware), with no version number, no prerequisites and no mention of a `VirtualMachine`, `DataVolume`, PVC or StorageClass.

## Where these come from

IBM statements on this page come from its two RackWare topics in the Virtualization Solutions collection, [the technical guide](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-vpc-migration-design-rmm-guide) and [the tutorial](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-vpc-migration-design-rmm-tutorial). They also come from the IBM Cloud global catalog entries `rackware-rmm-migration-per-unit` and `rackware-rmm-draas-per-unit`, read through the public [global catalog API](https://globalcatalog.cloud.ibm.com/api/v1?q=rackware).
<!-- ev: series-level-sources -->

RackWare statements come from the *RackWare RMM Users Guide for IBM Cloud* and its companion PDFs, attached to the public KB article [RackWare RMM Getting Started for IBM Cloud](https://rackware.freshdesk.com/support/solutions/articles/5000897555-rackware-rmm-getting-started-for-ibm-cloud-users-guide-for-ibm-cloud) and from RackWare's product pages.
<!-- ev: source-dates -->

Two cautions on those sources:

- IBM's guide links its PDFs through **signed URLs that expired on 11 December 2025 and now return 403**. Use the RackWare KB article instead, which is public and carries the current files.
- IBM's tutorial carries the metadata tag `toc-services="OpenShift Virtualization, VMware"`, while its body migrates VMware VMs to VPC virtual servers and never mentions OpenShift Virtualization once. **That tag is a taxonomy artefact, not a capability statement**, and it is the most likely reason anyone finds RackWare while searching IBM's docs for OpenShift Virtualization.

The RackWare users guide that documents auto-provisioning is **version 2.2, February 2022**. The words `OpenShift`, `Kubernetes`, `KubeVirt`, `DataVolume`, `PersistentVolume` and `PVC` appear zero times across its 60 pages.

## When You Want This Instead of MTV

MTV is roughly equivalent to cross-vCenter vMotion. RackWare RMM is roughly equivalent to a P2V converter, or to Zerto for the DR case (an approximate mapping for orientation, not an IBM statement).

| | MTV ([37](37-migrating-vms-with-mtv.md)) | RackWare RMM (this chapter) |
|---|---|---|
| **Talks to** | vCenter or ESXi | The guest operating system, over SSH |
| **Sources** | vSphere, OVA, Red Hat Virtualization, OpenStack, another OpenShift | Physical servers, VMware, Hyper-V, KVM, Xen, RHV, Nutanix, OpenStack, AWS, Azure, GCP, OCI |
| **Physical servers** | **No path at all** | The original use case |
| **Moves** | Virtual disks, then converts with `virt-v2v` | Filesystem contents, onto a disk it re-lays-out |
| **Needs the source powered on** | No (cold migration) | **Yes.** It replicates a running system |
| **Needs hypervisor credentials** | Yes | **No.** It never touches the hypervisor |
| **Target on ROVS** | Documented, and [measured on a live cluster](37-migrating-vms-with-mtv.md) | **Documented by no public source; observed on one RMM version** (see How RMM Actually Works) |
| **Cost** | Included; MTV is free to install | **$110 per source VM**, licence included |
| **Cutover** | Warm migration precopy, then cutover | Delta sync, then a final sync and boot |

Table: MTV and RackWare RMM compared

The short version: **if the source is vSphere, use MTV.** It is documented on ROVS, it is proven on this series' own cluster, and it costs nothing. Reach for RMM when the source is something MTV cannot see at all.

## How RMM Actually Works

This mechanism matters more than usual, because it is the reason the ROVS question is open.

RMM is an **agentless, filesystem-level replication engine**, not a disk mover. For each source it:

1. **Discovers** the running source over SSH and inventories its filesystems.
2. **Snapshots** them, using LVM on Linux and VSS on Windows, so the copy is consistent while the system keeps running.
3. **Boots the target** into a **RackWare microkernel**, via GRUB on Linux or Windows Boot Manager.
4. **Reformats and re-lays-out** the target's disk to match the source's partitioning and filesystems.
5. **Transfers file data**, pulling from the source over a reverse SSH tunnel.
6. **Injects drivers**, rewrites the bootloader for the new platform, and reboots into the replicated OS.
7. **Delta-syncs** on every subsequent pass, repeating the microkernel boot each time.

Two engines do the transfer, and the difference decides your RPO:

| | **RWSync** (default) | **TNG** |
|---|---|---|
| Agent on the source | None | **A delta file tracker agent** |
| Speed | Slower | Much faster |
| Network outages | Tolerant; resumes | More sensitive |
| Remote NFS/CIFS mounts | Supported | **Not supported** |
| Antivirus | -- | Must be whitelisted |
| IBM's guidance | The default | "For large servers, high update rates, aggressive RPO" |

Table: The two RMM transfer engines

**"Agentless" is true of the default engine only.** If you want an aggressive RPO, which is mostly a DR concern that [58](58-rackware-disaster-recovery.md) returns to, you are installing an agent on every protected source.

### The microkernel boot on a KubeVirt VM

This boot was observed on RMM `7.7.4.19` only.

Steps 3 and 6 of the RMM sequence assume RMM can **control the target's firmware boot order and boot a kernel of its own choosing on it**. On a VPC virtual server that is a reasonable assumption and it is what the product has always done.

On a KubeVirt VM it is a very different proposition, and **no source addresses it**: not IBM's, not RackWare's, not the blog post that makes the OpenShift claim. It is the first thing to observe on your RMM version.

On RMM `7.7.4.19`, the boot mechanism worked on a KubeVirt VM. On a machine built in advance, RMM booted RackWare's `neoramfs` from the machine's own `/boot`. On a machine RackWare created, it booted a SystemRescue image added as a second disk.
<!-- ev: microkernel-boot -->

## What You Buy, and What It Includes

There are two routes onto IBM Cloud, and **they differ in the one place that catches people**.

### The catalog services

Two IBM Cloud catalog entries:

| Service | Catalog name | Price |
|---|---|---|
| RackWare - Migration Service | `rackware-rmm-migration-per-unit` | **$110 per source VM**, fixed, one-off |
| RackWare - DRaaS Service | `rackware-rmm-draas-per-unit` | **$192 per protected VM per year** (DR), **$495** (fully managed DRaaS) |

Table: RackWare services in the IBM Cloud catalog

**The software licence is included in that price.** IBM's DR listing states the solution "includes the RackWare DR software and standard support. Each license protects one source server or virtual machine that is replicated and managed through the RackWare Management Module (RMM)." The Migration listing is the same shape: "fixed cost based on the number of source VMs in scope."

### The BYOL image

There is also a bring-your-own-licence RMM image in the catalog, though **it is not visible in every account**. A search of the `ROKS Virtualization` account's catalog returned only the two per-unit services and no BYOL image or public VPC image.
<!-- ev: byol-search -->

**This is the route with the email step**, and it is the route IBM's own technical guide documents. `rwadm relicense` generates a preinstall file, you email it to `licensing@rackwareinc.com`, and you copy the returned licence to `/etc/rackware`. That is a human-in-the-loop wait measured in business days.

**Do not read the guide's licensing procedure as applying to a catalog purchase.** If you bought per-VM through IBM, you have already paid for the licence.

### The catalog route is closed to IBM internal users

**All three RackWare plans refused an IBM internal user.** Creating any of them returned:

```
FAILED
The plan does not allow internal users. Please contact the service's provider for more details.
```

The attempts were against `rackware-migration-plan-per-unit`, `rackware-dr-plan-per-unit` and `rackware-draas-plan-per-unit`, in account `ROKS Virtualization`, region `eu-de`, with every required parameter supplied and the target verified first. **Nothing was created and nothing was charged in any of the three attempts.**
<!-- ev: catalog-refusal -->

The check is on **who is buying**, before any provisioning happens. No parameter, plan, region or resource group changes it. If you are an IBMer working in an internal account, "buy it from the catalog" is not a route you can follow. Go to RackWare for a BYOL licence instead, which is the route [IBM's own technical guide](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-vpc-migration-design-rmm-guide) documents.

This is a restriction on IBM's marketplace, not on RackWare's product, and it is likely to apply to other third-party offerings in the same account.

### What buying it does

The catalog entries are not just billing records. **The service provisions the RMM appliance itself.** Both are marked `rc_provisionable`, and the Migration Service takes nine parameters, seven of them required:

| Parameter | Notes |
|---|---|
| `IBM-Cloud-API-Key` | **An API key for your own account**, so RackWare's automation can create the virtual server in it |
| `VPC-ID`, `Subnet-ID` | Where the appliance lands |
| `VSI-Profile-Name` | Its size. RackWare's RMM 7.7 Planning guide (DR sizing table) says an RMM with 4 cores and 32 GB RAM supports up to 20 servers at an average RPO of 1 hour or less |
| `SSH-Key-ID` | How you reach it afterwards |
| `Region`, `License-Count` | |
| `Organization-Name`, `Primary-Contact-Email` | Go to RackWare |

Table: Migration Service catalog parameters

The plans are `rackware-migration-plan-per-unit`, and `rackware-dr-plan-per-unit` and `rackware-draas-plan-per-unit` for the two DR tiers. All are `global` location. The source is the public IBM Cloud global catalog API.

!!! warning "You hand RackWare an API key for your own account"
    The first parameter is the one to take to a security review. IBM's catalog describes it as *"user's IBM cloud account key and required for provisioning the RackWare Instance through Marketplace on user account"*, so a third-party provisioning system holds a credential that can create infrastructure in your account.

    **Use a key you can revoke independently**, created for this purpose, rather than a long-lived account key that other things depend on. Make that decision before you buy, not after.

IBM does not say whether a catalog purchase activates the RMM without a RackWare-side licence step. The catalog text says the software is included and says nothing about activation. The only activation procedure IBM documents is the BYOL one.
<!-- ev: activation-untested -->

### Sizing

Sizing is linear and IBM publishes the ratio: **1 vCPU supports 5 VMs**. For migration, an 8 vCPU / 64 GB RMM covers 50 source VMs in parallel; 100 VMs means two of them. Compute and storage are charged separately. The per-VM price is the software only.

## Prerequisites, Including the Ones People Discover Late

### Network access to every source

**Inbound SSH on port 22 to each source**, with a `rackware` user configured for passwordless key authentication. A custom port is supported, but it then has to be opened on every firewall between the RMM and every source, which in a real estate is the part that takes weeks.

**Windows sources need RackWare's own SSH daemon**, `RWSSHDService_x64.msi`, served by the RMM itself at `https://<RMM_IP>/windows/RWSSHDService_x64.msi`.

### The bridge server, if your networks do not meet

When the source network and the target network cannot reach each other at layer 3, which is the normal case for an on-premises estate and a VPC, RMM needs a **bridge server doing iptables DNAT**, plus a Transit Gateway and an IBM Cloud Classic portable static subnet. This is the architecture IBM's tutorial exists to build, and it is most of that tutorial's length. Budget for it as a piece of work in its own right, not a prerequisite checkbox. [18 -- Reach ROVS VMs over Transit Gateway and Direct Link](18-transit-gateway-and-direct-link.md) covers the connectivity half as this series builds it.

### Guest operating system support

From IBM's technical guide:

- **RHEL** 5.2--9.x, **CentOS** 5.2--8.x, **Oracle Linux** 5.6--9.x, **AlmaLinux** 8/9, **Rocky** 8/9
- **SLES** 11 / 12 / 15, with **no btrfs on 12 and 15**
- **Ubuntu** 12--24, **Debian** 8--12
- **Windows** 2008 R2 / 2012 / 2016 / 2019 / 2022, where **VSS needs free space on every volume**

Databases are supported in general (MSSQL, MySQL, PostgreSQL and similar), but **Oracle RAC and ASM disk-based databases are not**, and neither are managed database services such as AWS RDS.

### Addressing

On a VPC target, **`.0 .1 .2 .3` and `.255` of every /24 are reserved by IBM**, so some VMs must be re-IP'd even when retaining addresses is the whole point of the exercise. On ROVS the equivalent constraint is different and harsher. As [37](37-migrating-vms-with-mtv.md) sets out, every VM topology this series teaches is a **secondary** network, and **preserve-static-IP does not work with secondary networks**. Plan for new addresses unless your target is a Layer 2 primary UDN.

## The Security Posture, Stated Plainly

This belongs in the plan, not in a footnote discovered during implementation.

- **RMM holds SSH access into every source machine in scope.** One appliance, credentials for the estate.
- **RMM logs into the target as `root`**, using its own key.
- **RMM copies its own private key onto the target**, so that the target can pull from the source over a reverse tunnel.

That third one is the one to take to whoever owns your security review. It is inherent to how the product moves data, it is documented by IBM rather than hidden, and it is not negotiable if you use RMM. What you can control is the blast radius: the lifetime of the RMM appliance, the network it sits on, and how quickly it is destroyed after the migration wave completes. [56 -- Check what a ROVS virtual machine runs as on the host](56-vm-security.md) covers the cluster-side half of that argument.

## The Migration Flow

Documented by IBM for a VPC target.

1. **Deploy the RMM appliance** into the VPC, sized to the wave (1 vCPU per 5 VMs).
2. **Establish reachability** to the sources, directly or through the bridge server described in Prerequisites.
3. **Add each source** to the RMM as a host, with the `rackware` user and key.
4. **Discover and inventory.** RMM reads the source's filesystems, sizes and layout.
5. **Define the wave**: which hosts move together, and with which per-sync parameters.
6. **Provision the target.** On VPC this is RMM's documented auto-provision feature: give it a Cloud User (region plus API key) and a VPC Gen 2 subnet, and it sizes and creates the virtual server itself.
7. **Sync.** The first pass is a full replication; subsequent passes are deltas.
8. **Cut over.** A final delta sync with the source quiesced, then boot the target.

On RMM `7.7.4.19`, RackWare created a `VirtualMachine`, a `DataVolume` and a PVC in the namespace named for it. It used the storage class named for it. CDI was involved.
<!-- ev: provisioned-objects -->
<!-- ev: rights-untested -->
<!-- ev: tested-on-summary -->

Which RMM version first supported an OpenShift Virtualization target is not established. No source gives one, and no RackWare release notes were found. The newest version seen in IBM's catalog image path is 7.4.3.

On ROVS, expect the target side to look like [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md): a PVC on `ocs-storagecluster-ceph-rbd-virtualization`, whether RMM creates it or you do.

## Deciding Between the Two Routes

If you are holding a mixed estate, the split is usually this:

- **vSphere VMs**: [MTV](37-migrating-vms-with-mtv.md). Documented on ROVS, proven here, free.
- **Physical servers, Hyper-V, Nutanix, other clouds**: RMM, once confirmed for your RMM version. MTV cannot reach them at all.
- **Anything where the ROVS target must be certain today**: MTV, or RMM to a VPC virtual server. This raises the platform question, and [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md) is where that belongs: if the migration tool only reaches VPC virtual servers, then the tool has chosen the platform.

## Next steps

- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md): the same engine, kept running.
- [37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md): the vSphere route, measured.
- [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md): the postures you build and operate yourself.
