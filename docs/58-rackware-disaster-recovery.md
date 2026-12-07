# Protect ROVS VMs with RackWare RMM disaster recovery
<!-- evidence: executed cluster=rovs-dr date=2026-09-26 source-cluster=rovs-test-cluster rmm=7.7.4.19 note="ROVS-to-ROVS failover, failback and Direct Assign run by this series' RackWare proof of concept, procedure in chapter 64. Pricing, DRaaS scope and the IBM catalog wording are cited, not executed." -->
<!-- style: v1 -->

RackWare RMM copies a running ROVS VM to a standby machine and writes the latest copy onto it at failover. This page gives the results and limits.

![Diagram: an RMM on the source cluster fails over and fails back to targets built in advance on the DR cluster and to VPC virtual servers, but a Pilot Light target on the DR cluster failed.](images/58/rmm-placement.drawio.svg)

[Download the diagram](images/58/rmm-placement.drawio.svg) to edit it in draw.io.

The diagram shows the RackWare RMM, version `7.7.4.19`, on the source cluster. It reaches each protected source, a Linux RHEL 9 or Windows Server 2022 ROVS VM, over SSH and snapshots it with LVM on Linux or VSS on Windows. On the DR cluster, failover and fail back worked onto a target built in advance, Hot or Warm, for Linux and for Windows with Secure Boot on. A Pilot Light target, which RackWare creates, failed with the RMM outside the DR cluster, because RackWare put the machine on the pod network whatever network it was given. In IBM Cloud VPC, failover and fail back worked onto a VPC virtual server, both with Pilot Light and with a server built in advance, from an RMM anywhere that reaches the subnet.

## Terms used in this tutorial

- **RMM**: the RackWare appliance that replicates the protected machines and recovers them.
- **Protected source**: a machine that RackWare replicates. Targets are the machines it writes the copy onto.
- **DR** (disaster recovery) and **DRaaS** (DR as a service): RackWare DRaaS is the tier in which someone else patches and operates the DR software. RackWare DR is the tier you run yourself.
- **RPO** (recovery point objective): in this page, set by how often replication runs and what each run has to copy.
- **RTO** (recovery time objective): in this page, set by booting a guest and recovering an application.
- **Posture A, B and D**: the DR designs compared in [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md). A is backup and rebuild. B is ODF Regional DR with RHACM. D is RackWare guest replication, the subject of this page.
- **ODF** (OpenShift Data Foundation) and **RHACM** (Red Hat Advanced Cluster Management): the storage and the hub that Posture B uses.
- **RWSync** and **TNG**: RackWare's two transfer engines. RWSync is the default and is agentless. TNG needs a delta file tracker agent on every protected source.
- **Hot, Warm and Pilot Light**: target patterns. A Hot target is built in advance and kept in sync continuously. A Warm target is built in advance and synced less often. For Pilot Light, RackWare creates the target during the failover.
- **LVM** (Logical Volume Manager) and **VSS** (Volume Shadow Copy Service): the snapshot mechanisms RackWare uses on Linux and on Windows.
- **UDN** (user-defined network): a network the cluster defines for VMs. A primary UDN is the VM's main network.
- **Submariner**: the cross-cluster network path that Regional DR replication uses on a cluster.
- **VPC virtual server**: an IBM Cloud VPC server, as against a VM on a ROVS cluster.

## How this differs from chapter 53

[53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md) describes three postures, and two of them are yours to build and operate. Its own warning says the DR stack is yours, including its updates. Posture B means a hub cluster, a second production-sized cluster in a second region, Submariner, ODF mirroring and an RHACM licence, running continuously.

This page covers a fourth shape. **RackWare RMM replicates the guest, not the volume.** There is no Ceph mirroring, no RHACM and no hub. A running machine is copied incrementally to a standby machine somewhere else. When the primary is gone, RackWare writes the latest copy onto the standby and boots it. Roughly equivalent to Zerto in vSphere (an approximate mapping for orientation, not an IBM statement).

[57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md) explains the engine. This page is about keeping it running rather than running it once. [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) is the procedure, with every command and what it printed.

## What has been run

With RackWare RMM `7.7.4.19`, a Linux machine and a Windows machine on one ROVS cluster were failed over to a second ROVS cluster and failed back, with their identity and data intact. Direct Assign between the two clusters worked too. The RMM was on the source cluster. ROVS machines were also recovered onto VPC virtual servers and failed back: Linux onto a server RackWare created and onto one built in advance, and Windows onto one RackWare created ([66 -- Fail over a Linux ROVS VM to a VPC server with RackWare](66-end-to-end-rackware-rovs-to-vpc-server.md)).
<!-- ev: dr-runs -->

Both clusters are in Frankfurt. They are treated as two regions, because between regions the only difference is the transit gateway connection, and that changes none of the pass-or-fail results. It does change the timings, so every time on this page is for a same-region link.

Behaviour differs between RMM builds. Do not carry these results to another one.

## What is published, as against what was run

IBM's catalog describes RackWare DR as "non-disruptively replicating workloads from any source environment **into IBM Cloud VPC**, maintaining a synchronized DR environment in the cloud." Every statement IBM publishes about RackWare DR has a VPC virtual server at the far end.

RackWare's RMM 7.7 Planning, Deployment and Prerequisites guide, section 6.1.1, lists OpenShift among the supported target environments for servers RackWare creates itself. The guide is distributed to licensees and is not publicly linkable. Nothing public describes a ROVS cluster at either end. The ROVS results on this page come from running it, not from a document.

## Where these come from

IBM statements come from the global catalog entries `rackware-rmm-draas-per-unit` and `rackware-rmm-migration-per-unit`, read through the public [global catalog API](https://globalcatalog.cloud.ibm.com/api/v1?q=rackware), and from [the RMM technical guide](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-vpc-migration-design-rmm-guide).
<!-- ev: series-level-sources -->

RackWare statements come from [its disaster recovery product page](https://www.rackwareinc.com/rackware-platform/disaster-recovery) and the PDFs attached to [the public KB article](https://rackware.freshdesk.com/support/solutions/articles/5000897555-rackware-rmm-getting-started-for-ibm-cloud-users-guide-for-ibm-cloud).
<!-- ev: sources-checked -->

RackWare publishes no RPO or RTO number anywhere. "Near-zero RPO" is marketing copy on the product page, with no measurement method and no version attached. It is quoted here as a claim and never used as a figure. The figures on this page are measurements from the runs described on this page.

## The Fourth Posture

The table sets RackWare guest replication (Posture D) against the three postures of chapter 53.

| | **A. Backup and rebuild** | **B. ODF Regional DR + RHACM** | **D. RackWare guest replication** |
|---|---|---|---|
| What replicates | Scheduled backup to object storage | **Ceph RBD volumes**, continuously | **The running guest's filesystem**, incrementally |
| What you run | One cluster + COS | Hub cluster + two clusters in two regions | **An RMM appliance** and **running** standby machines |
| Second cluster needed | No | **Yes, production-sized** | **Only if the DR site is ROVS** -- and then no hub, no Submariner, no ODF mirroring |
| RHACM licence | No | **Yes** | No |
| RPO | Backup interval -- hours | The DR policy interval -- IBM's example is 5 minutes | **Unpublished by RackWare.** For Linux, a sync took about 21 s plus 24 s per GB changed |
| Failover is | A manual rebuild | An administrator action in the ACM console | **RackWare writes the latest copy onto a running standby** -- 6m 05s for 35 GB of Linux, 487 s for Windows, same-region link |
| Failback | Restore again | Documented and supported | **Run, Linux and Windows**, across two ROVS clusters -- with one manual step on Linux |
| Who operates it | You | You | **You, or RackWare** (DRaaS) |
| Cost shape | Object storage + licence | **A second cluster, always on** | **$192 or $495 per protected VM per year**, plus standby compute that must stay running |
| vSphere equivalent (an approximate mapping for orientation, not an IBM statement) | Veeam restore | SRM + vSphere Replication | **Zerto** |

Table: Three DR postures from chapter 53 and RackWare guest replication

The difference between the postures is who gets paged. Postures A and B are yours to patch, upgrade and drill. RackWare DRaaS at $495 per protected VM per year is the only design in this series where somebody else does that, and chapter 53's warning is what it sells against.

## What DRaaS Actually Includes

The gap between the two DR tiers is operational, not technical. Both run the same software.

Creating either `rackware-dr-plan-per-unit` or `rackware-draas-plan-per-unit` in an IBM internal account failed with *"The plan does not allow internal users."* Nothing was created and nothing was charged. The same applies to the migration plan -- [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md) has the detail and the alternatives. For a reader in that situation, the catalog prices in this section are information rather than a route.
<!-- ev: dr-plans-refuse-internal -->

**RackWare DR costs $192 per protected VM per year.** It is software plus standard support. You run it.

**RackWare DRaaS costs $495 per protected VM per year.** IBM's catalog listing enumerates what the extra $303 buys:

- daily monitoring and maintenance, and daily operational reports;
- automated alerts to RackWare, problem diagnosis and resolution, triage of warnings and errors;
- issue resolution within the defined support scope, and coordination with external teams outside it;
- application of patches, bug fixes and support release upgrades;
- one non-disruptive disaster recovery drill per protected VM per year.

Chapter 53 argues for Posture A that a tested restore beats an untested replication.

Not established: whether the $110 / $192 / $495 prices are list, regional or negotiable, and whether the annual DRaaS drill is a contract term or only a service description. The only source is the IBM catalog text. Ask RackWare or IBM for a quote.

Sizing in IBM's guide is the same linear model as migration: 1 vCPU supports 5 VMs, so 100 protected VMs means 20 vCPUs of RMM, typically split across several appliances for isolation. In one run on one cluster, one 4-vCPU machine carried five concurrent syncs, each about 10% slower than alone. Compute and storage are extra -- the per-VM price is software only.

**How the licence counts** (RackWare's Installation Guide v1.04, section 2.4, and observed): the limit is a number of source servers. The first operation on a new source uses a slot; every later operation on it -- sync, failover, failback -- is free. Targets never count, so a DR site of pre-built targets costs no licence. Deleting a source did not return its slot.

## RPO Is an Engine Choice

[57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#how-rmm-actually-works) describes the two transfer engines. For DR the choice matters more than it does for a one-off migration, because it is a choice you live with:

- **RWSync**, the default, is agentless. It tolerates network outages and resumes. It is slower.
- **TNG** requires a delta file tracker agent on every protected source, must be antivirus-whitelisted, does not support remote NFS or CIFS mounts, and is more sensitive to network outages. [IBM's RMM technical guide](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-vpc-migration-design-rmm-guide) recommends it for "large servers, high update rates, aggressive RPO".

The agentless property belongs to the slower engine. If an RPO target drives the choice to TNG, an agent is deployed and maintained across the protected estate.

!!! warning "TNG on `7.7.4.19`, as run on ROVS"
    **Windows:** a TNG image of Windows can hold registry hives that their own logs cannot bring up to date, and the recovered machine then fails to boot or fails in RackWare's preparation. This was reproduced on demand; some TNG recoveries boot anyway, by chance. Recover Windows from an image version made without TNG. Chapter 64 runs every Windows sync without it.

    **Linux:** on Oracle Linux 7.9, no TNG delta carried a change. Every full sync worked. The tracker ships only for el6 and el7 kernels.

    TNG was the faster engine where it worked -- 2.3 to 3.6 times faster on Windows. On this build the choice was between TNG's speed and a recovery that boots reliably.

### What an RWSync cycle costs

On a RHEL 9 machine with its data on LVM, on one ROVS cluster, five measurements fit

```
stage 1 sync seconds  =  21  +  24 x GB changed
```

to within 4 seconds, and a 5-minute schedule ran 12 cycles with no drift.

Each recovery point can be application-consistent, including on scheduled syncs. A script can pause the application just before RackWare's snapshot and resume it just after. The pause was 0.64 s for LVM on Linux, 1.13 s of held writes for MariaDB under load, and 9.1 s for VSS on Windows. The recovered MariaDB held exactly the rows present at the lock. On Linux a failed pause cancels the sync. On Windows it does not: RackWare still snapshots and copies the data, and leaves the image incomplete. See [65 -- Pause an application for RackWare DR snapshots](65-rackware-dr-quiesce-and-primary-udn.md#part-1-pause-the-application-for-rackwares-snapshot).

For Linux the RPO floor was set by how much changes, not by the engine's overhead. Windows was different: a zero-change sync of a 12.7 GB machine with 127,000 files took 3 minutes 1 second with RackWare's documented antivirus whitelisting in place, and 13 minutes 36 seconds without it. On Windows the floor was set by file count.

Decide your RPO with the application owner before you choose an engine, as [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md#setting-targets-before-choosing-a-design) argues. Its point about the RTO floor applies here unchanged: replication sets your RPO, booting a guest and recovering an application sets your RTO, and no replication technology shortens the second one. A recovered Windows Server 2022 machine spent about 6 minutes on its first boot, on either cluster.

## Failover and Failback, As Run

IBM's catalog text hedges failback. It says the service supports "fallback to source environment during transition periods". That reads as a migration safety net rather than a permanent posture you can run in either direction.

The series ran it in both directions, across two ROVS clusters. [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) has the procedure. The table gives the results, on RMM `7.7.4.19` over a same-region link.

| | Linux (RHEL 9, about 35 GB) | Windows Server 2022 |
|---|---|---|
| Image refresh before failover | 29 s for 64 MB of change | 161 s, without TNG |
| **Failover** to the second cluster | **6m 05s**, onto an empty target | **487 s** |
| The recovered machine | Source's hostname, machine ID and every checksum; kept its **DR** address from VPC DHCP | Source's name, registry and files; kept its **DR** address |
| **Failback**, bringing DR-side changes home | **2m 53s** | **644 s**; source out of service about 5m 14s |
| Manual step needed | **Yes** -- the Linux failback item in the list after this table | No |
| One cluster, for comparison | Failover 6m 06s | Failover 431 s, failback 562 s |

Table: Failover and failback results across two ROVS clusters

The second cluster cost nothing measurable for Linux, and about a minute for Windows. Over a longer link it may cost more.

A target on a primary UDN worked across the two clusters too, with no VPC interface per machine: failover 365 s, failback 462 s. It needs route advertisement turned on in the DR cluster, and on a cluster running Submariner that is a change to plan with whoever owns the DR link. Across two days, one of five route-advertisement rollouts on the DR cluster broke the Submariner path, stopping Regional DR replication for about 35 minutes until the gateway pod was restarted; four did not, and the cause is unknown. See [65 -- Recover RackWare DR onto a primary UDN and back](122-rackware-recover-onto-a-primary-udn-and-back.md#across-two-clusters). Direct Assign onto the same kind of target worked in both modes: [64, Part 3](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md#onto-a-target-on-a-primary-user-defined-network).
<!-- ev: udn-across-clusters -->

Four things to know before you rely on it:

- **Failover is driven by a failover group, not by the DR policy.** `rw drpolicy failover` answers `Failover not supported for Flex policies.`
- **After changing a source's target or its failover sync profile, sync the image again before relying on a failover.** A failover reads those settings from the copy saved with the image at its last sync, not from the source's current settings. A profile created after that sync was reported as `not found`, and the failover stopped partway. This was seen on one cluster.
- **Linux failback fails silently unless you give the recovered volume group free space first.** RackWare builds the target's volume group with zero free extents, then refuses to fail back from it. The group sits at `Prt Fallen Back`, which looks like progress, and the only record is `SYNC_ERROR_INSUFFICIENT_ORIGIN_FREE_EXTENTS` in the job log. One `vgextend` fixed it and the retry needed no reset. Chapter 64 Part 2 step 6 has the commands.
- **Failback overwrites the source.** Anything written on it after the last image sync is lost. On Windows, port 22 on the source answers during the failback while RackWare's WinPE is writing the disk, so a port check cannot tell you the server is back.

## Hot, Warm and Pilot Light on ROVS

RackWare's material describes three target patterns. On ROVS, with `7.7.4.19`, they did not behave as described.

| Pattern | Meaning | ROVS DR site | VPC virtual server DR site, ROVS source |
|---|---|---|---|
| **Hot** | Target built in advance, kept in sync continuously | **Worked**, across two clusters | **Worked** (Linux) -- [66, Part 2](104-rackware-recover-onto-a-prebuilt-vpc-server.md#part-2-a-server-built-in-advance-warm-or-hot) |
| **Warm** | Target built in advance, synced less often | **Worked, but only while it was running** | **Worked, but only while it was running** |
| **Pilot Light** | RackWare creates the target during the failover | **Failed with the RMM outside the DR cluster** | **Worked, both ways, Linux and Windows** -- [66 -- Fail over a Linux ROVS VM to a VPC server with RackWare](66-end-to-end-rackware-rovs-to-vpc-server.md) |

Table: Target patterns on a ROVS DR site and on a VPC virtual server DR site

### A Warm target cannot be powered off

RackWare did not start a stopped target. A failover onto one returned `No syncs were started`, never contacted the machine, and left the group stuck. Starting the machine and repeating the identical command succeeded.

RackWare has no way to power an OpenShift machine on. Its power drivers, from `rw host discover --help`, are IPMI, ESXi, iLO, Xen, KVM, OpenStack, and `--power` for SoftLayer, Azure, AWS and OCI. None is for OpenShift or KubeVirt. Linking the target to RackWare's OpenShift cloud account is accepted and changes nothing. `rw host poweroff` logs in over SSH and runs `/sbin/poweroff` inside the guest. `rw host poweron` on a stopped machine fails:

```
Host 'rackware-warm' is powered off and there is no power controller to power cycle it.
```

On ROVS, Warm and Hot are the same build, and a cost model that prices Warm as a stopped machine is wrong. If you stop Warm targets to save cost, something other than RackWare must start them before a failover: a runbook step, or automation outside RackWare. The tested Linux machine took about a minute to start. This was measured on one cluster; nothing about a second cluster changes it.

The same is true of a VPC virtual server. The cloud account RackWare uses to create VPC servers is not used to start or stop them: `rw host poweron` on a stopped server gave the same `no power controller` error. A Warm VPC target must run too.

## Pilot Light needs an RMM inside the DR cluster

With the RMM on the source cluster, Pilot Light onto the second cluster failed. RackWare created the machine on the DR cluster, with its disks and its rescue image, and booted it. Then it put the machine on the DR cluster's pod network, whatever network it had been told to use. Asked for `cudn-rackware-dr2`, it built:
<!-- ev: pilot-light-pod-network -->

```
interfaces: [{"name":"cudn-rackware-dr2","masquerade":{}, ...}]
networks:   [{"name":"cudn-rackware-dr2","pod":{}}]
```

The name is the one it was given; the network is the pod network, which nothing outside that cluster can reach. The RMM polled the machine's pod address for 25 minutes, reported `Failed to find reachable IP addresses for new VM.`, deleted the machine, and left the group partly failed over. No message named the network.

On RMM `7.7.4.19`, the machine RackWare created was put on the pod network whatever network it was given. This was seen twice: once on one cluster, and once on the second cluster. Until that changes, Pilot Light needs an RMM inside each DR cluster, with a card on that cluster's pod network. An RMM on a VPC server beside the DR cluster is in the same position as one on another cluster. That is a cost statement as well as a placement one: the licence belongs to one RMM, so DR clusters in several regions need an RMM, and a licence, in each.

RackWare has not confirmed this as a defect, and it was seen on `7.7.4.19` only.

Pilot Light with the RMM inside the DR cluster was not run as one piece. It combines two things that were run. The first is Pilot Light on one cluster, with source, target and RMM together, where autoprovisioning worked. The second is the RMM reaching the sources on the other cluster over SSH, the same link the cross-cluster failovers in chapter 64 used, in the other direction.
<!-- ev: pilot-light-composition -->

The one-cluster run worked only with its workarounds: a change to RackWare's own code, to get past a certificate check on the rescue image upload, and a four-phase manual procedure. They apply here too. A target you build yourself needs neither. RackWare writes it by installing its own boot environment, `neoramfs`, into the machine's own `/boot` (or WinPE on Windows), and never uploads anything to the cluster.

So onto ROVS the cheap pattern is the one that failed. Plan on Hot or Warm, with running targets, and price them that way. Onto a VPC virtual server, Pilot Light worked from an RMM anywhere that reaches the subnet, because the server RackWare creates gets an ordinary address on the VPC subnet you name. See [ROVS to a VPC virtual server](#rovs-to-a-vpc-virtual-server).

## ROVS as the DR target and as the DR source

"RackWare and ROVS" covers two questions, and both have been run.

### ROVS as the DR target

This is replication into a ROVS cluster, the shape RackWare's blog calls "Disaster Recovery into OpenShift".

The open question was the boot mechanism: RMM boots the target into an environment of its own, rewrites its disk and its bootloader, and nobody had documented whether that works on a KubeVirt VM. [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#the-microkernel-boot-on-a-kubevirt-vm) states the problem in its section on the microkernel boot on a KubeVirt VM.

For a target built in advance, it worked, for Linux and for Windows with Secure Boot on. RackWare installs `neoramfs` into the Linux machine's own `/boot`, or deploys WinPE onto the Windows machine, reboots into it, writes the disk and boots the result. The recovered machine kept the network you gave it. A target RackWare creates worked only with the RMM inside the same cluster, and with workarounds -- see [Pilot Light needs an RMM inside the DR cluster](#pilot-light-needs-an-rmm-inside-the-dr-cluster).

Two conditions the target side imposes:

- **Windows Server 2022 needs one filter line**, excluding `C:\ProgramData\Microsoft\Windows\AppRepository\`. Without it the copy fails on a file every installation has, and the failed attempt leaves the target unbootable. Chapter 64 Part 5 has it.
- **A failed Direct Assign strands a Linux target** in RackWare's boot environment, out of service until a sync succeeds, while `rw host show` still says `DISCOVERED`.

Only a ROVS source was used. A VMware, Hyper-V or physical estate replicated into ROVS has not been run.

### ROVS as the DR source

This covers protecting VMs that already run on ROVS. It worked. Every source in chapter 64 is a ROVS VM. RMM reaches a source over SSH and snapshots its filesystems with LVM on Linux or VSS on Windows; it never talks to the hypervisor, and nothing about KubeVirt got in the way.

RackWare's published supported-environments list names VMware, OLVM, Nutanix, Hyper-V, KVM, Xen, RHV and OpenStack and stops. It does not list a ROVS or KubeVirt VM as a supported source, although one worked on `7.7.4.19`. Ask RackWare for a written support statement.

For ROVS VMs, this DR design needs one appliance and running standby machines, instead of a hub, ODF mirroring and an RHACM licence. If the DR site is ROVS, a second cluster is still needed to run the standbys on.

## ROVS to a VPC virtual server

A RHEL machine on ROVS was recovered onto a VPC virtual server that RackWare created at failover, and failed back to OpenShift. Failover took 10 min 11 s, including creating the server; failback took 158 s. This is the direction the IBM catalog describes, "into IBM Cloud VPC", with a ROVS machine as the source. It gives ROVS workloads a DR site with no second cluster, and with Pilot Light, no standby compute running. [66 -- Fail over a Linux ROVS VM to a VPC server with RackWare](66-end-to-end-rackware-rovs-to-vpc-server.md) has the procedure.

Three things differ from RackWare's documentation:

- **RackWare's default target name does not work on IBM Cloud.** It is the source name plus `-TGT`, and IBM Cloud names must be lower case. The failover failed in 3 seconds and created nothing. Set a lower-case `--target-friendlyname`.
- **A RHEL source needs a Rocky Linux 9 minimal image named as the build image.** RackWare builds the server from it and overwrites it with the source.
- **RackWare needs far less access than its manual asks for.** The GUI Operations Guide, section 19.4.1, asks for every role on VPC Infrastructure Services, including Administrator, on all resources. A service ID with the platform roles Viewer, Operator and Editor on VPC Infrastructure Services, in one resource group, was enough.

No free-extents step was needed before failback. RackWare kept free space in the volume group on the VPC servers, both on one it created and on one built in advance.

Two more runs:

- **Warm or Hot onto a VPC server built in advance: failover 16 min 15 s for 35 GB, failback 173 s.** That is about three times slower than the same write onto an OpenShift target, and the larger `bx2-8x32` profile recovered twice as fast (8 min 23 s), while a faster disk alone gained about 10%. Whether CPU or the larger profile's bandwidth made the difference is not established. Size a VPC DR server for the recovery, not only for the application. IBM's RHEL image gives the instance key to `vpcuser` and refuses root login. Do not switch root login on. Register the target as `vpcuser`, which has full passwordless sudo, as RackWare's Planning guide section 7.2.1.1 allows. After failover the server runs the source's system, so switch RackWare's record to `root` before failing back.
- **Windows Server 2022 onto a VPC server RackWare created: failover 23 min 44 s including creating it, failback 627 s.** The recovered server ran the source's Windows, not the licensed Windows of IBM's image, which RackWare overwrites. Here that was an Evaluation edition, on a server IBM bills as Windows. Which licence the recovered Windows runs under is a decision for the DR design. RackWare also leaves its VPC SSH key behind.

## Prerequisites

These are unchanged from [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#prerequisites-including-the-ones-people-discover-late), and they apply every day rather than once:

- **Inbound SSH to every protected source**, with the `rackware` user and key. Windows needs RackWare's own SSH service -- chapter 64 installs it on port 2222 and leaves Microsoft's OpenSSH on 22.
- **A bridge server** if the networks do not meet at layer 3, plus Transit Gateway and a Classic portable static subnet.
- **RMM logs into the target as `root` and copies its private key onto it.** For a migration this posture exists for a few weeks. For DR it exists permanently, which is a materially different conversation with a security reviewer. Say so when you propose it.
- **Standby capacity**, sized and paid for, and running. Replication protects the data; it does not conjure somewhere to run.

From running it on ROVS:

- **Protected Linux machines must keep their data on LVM, with 15% of used space free as extents in every volume group. Windows machines need the same 15% as VSS shadow storage.** RackWare's RMM 7.7 Planning guide, sections 7.2.1 and 7.2.2, says so. Without LVM, RackWare reads the live filesystem, silently, and RackWare's GUI Operations Guide (7.7, section 20) says never to use Allow-direct-fscopy when using the RMM for Disaster Recovery (the same advice is in RackWare's knowledge base article 5000886955). This is a requirement on the protected workload, not a setting on the RMM.
- **When a protected machine grows, its target must grow too.** Stage 1 syncs kept succeeding against a target that was too small; the failure appeared only at the next stage 2.
- **Plain-mode Direct Assign needs the target to reach the source over SSH.** `--passthrough` does not. Chapter 64 Part 3 has the detail.

## Choosing Between This and Chapter 53

| If | Then |
|---|---|
| The estate is departmental, RTO in hours | **Posture A.** Backup and rebuild. [Chapter 53](53-disaster-recovery.md) recommends it for most estates. |
| A named handful of VMs cannot wait for a restore, and you want it on ROVS with vendor-documented, owner-tested mechanics | **Posture B.** ODF Regional DR + RHACM. |
| The sources are physical, Hyper-V or another cloud, and you want them protected into IBM Cloud | **RackWare**, into a VPC virtual server. This is the documented path. |
| You want DR for ROVS VMs without a hub or ODF mirroring | **RackWare, ROVS to ROVS, with pre-built running targets** -- run end to end in [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md). Budget for the standbys running. |
| You want RackWare to create the DR machines at failover time, to save standby cost | **Onto VPC virtual servers, yes** -- run end to end in [66 -- Fail over a Linux ROVS VM to a VPC server with RackWare](66-end-to-end-rackware-rovs-to-vpc-server.md). Onto a ROVS cluster, only with an RMM and a licence inside each DR cluster, and with the workarounds. |
| You want DR for ROVS VMs with no second cluster at all | **RackWare, ROVS to VPC virtual servers** -- Pilot Light or a server built in advance, Linux and Windows. Run end to end in [66 -- Fail over a Linux ROVS VM to a VPC server with RackWare](66-end-to-end-rackware-rovs-to-vpc-server.md). Decide the Windows licence first. |
| Nobody will operate the DR stack | **DRaaS.** The only option here where someone else patches it and drills it. |
| You want ROVS as the DR landing zone for a VMware estate | **The target half has been run, with ROVS sources.** Run one VMware VM through it before committing. |

Table: Which DR design fits which situation

## Key Takeaways

| Takeaway | Detail |
|---|---|
| **This is guest replication, not volume replication** | No hub, no RHACM, no Ceph mirroring. A running standby machine kept current. |
| **ROVS to ROVS worked, both ways** | Linux and Windows, failover and failback, across two clusters, on `7.7.4.19`. Same-region timings only. |
| **Linux failback needs one manual step** | Give the recovered volume group free space first, or failback stops silently. |
| **Standbys must be running** | RackWare has no power driver for OpenShift and did not start a stopped target, so Warm costs what Hot costs. |
| **Pilot Light failed onto ROVS and worked onto VPC** | Onto a cluster, on `7.7.4.19`, the machine RackWare created was put on the pod network, so it needs an RMM inside each DR cluster. Onto a VPC virtual server it worked, both ways. |
| **Recover Windows without TNG** | On this build a TNG image of Windows can fail to boot when recovered. |
| **DRaaS includes a yearly drill** | One non-disruptive drill per protected VM per year, run by someone else. |
| **RackWare publishes no RPO or RTO** | The numbers here come from runs on ROVS. "Near-zero RPO" is marketing copy. |

Table: Key takeaways

## Next steps

- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- the procedure behind every result here.
- [65 -- Pause an application for RackWare DR snapshots](65-rackware-dr-quiesce-and-primary-udn.md) -- application-consistent syncs, and a target with no VPC interface of its own.
- [66 -- Fail over a Linux ROVS VM to a VPC server with RackWare](66-end-to-end-rackware-rovs-to-vpc-server.md) -- a DR site with no second cluster.
- [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md) -- the RMM itself, as a series: network, virtual machine, install and licence, backup, restore, a second sync node, and recovery from a node image.
- [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md) -- Warm and Hot targets, Pilot Light with the RMM inside the cluster, and recovery points.
- [69 -- Prepare a Windows source for RackWare RMM on ROVS](69-rackware-dr-windows-sources-and-testing-a-dr-copy.md) -- preparing Windows, checking an image, and bubble tests.
- [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md) -- the engine, and the one-off case.
- [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md) -- the postures you build yourself, one of them measured on a real build.
- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) -- Posture A's foundation, and a prerequisite for all of this rather than an alternative to it.
