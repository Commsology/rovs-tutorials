# Migrate VMware vSphere VMs to ROVS with the MTV operator
<!-- evidence: executed cluster=rovs-prod date=2026-09-21 -->
<!-- style: v1 danger=2 reason="the storage map names a class not validated for VM disks, and a VM that moves under MTV mid-copy can corrupt data" -->

Move VMware vSphere VMs onto ROVS with the Migration Toolkit for Virtualization (MTV): install it, add vCenter, build a plan, run it and check the VM.

![Diagram: OpenShift nodes on the ROVS cluster reach vCenter on TCP 443 and every ESXi host on TCP 443 and 902 across a Transit Gateway, and CoreDNS forwards the VMware zone to the environment's own DNS server.](images/37/mtv-migration.drawio.svg)

[Download the diagram](images/37/mtv-migration.drawio.svg) to edit it in draw.io.

The diagram shows a VMware environment, IBM Cloud for VMware Solutions, with vCenter, three ESXi hosts and its own DNS server on its management subnet. A Transit Gateway joins it to the cluster's VPC. On the ROVS cluster, the MTV operator runs in the namespace `openshift-mtv`, with the `ForkliftController` `forklift-controller` and a provider that sets `vddkInitImage`. The OpenShift nodes run the importer pods and the `virt-v2v` conversion. They reach vCenter, whose SDK URL has the form `https://vcenter.example.com/sdk`, on TCP 443, and every ESXi host on TCP 443 and TCP 902, and they create the migrated VMs in the namespace `migrated-vms`. The VPC resolvers, `161.26.0.10` and `161.26.0.11`, answered `NXDOMAIN` for the environment's private zone, so CoreDNS, `dns-default`, uses a `forwardPlugin` for that zone that points at the environment's own DNS server. You can read that server's address from `config.network.dnsConfig` on any ESXi host.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **MTV** (Migration Toolkit for Virtualization): a Red Hat operator that connects to vCenter, inventories your VMs, copies their disks, converts them to KubeVirt `VirtualMachine` objects, and starts them on the cluster.
- **VDDK** (VMware Virtual Disk Development Kit): the kit that makes MTV's disk transfer fast. MTV reads it from a container image that you build.
- **Cold migration**: the VM is shut down for the whole copy. **Warm migration**: a precopy runs while the VM stays up, then a cutover; downtime is the cutover only.
- **CBT** (Changed Block Tracking): the VMware feature whose snapshots warm migration uses for its precopy.
- **Preserve static IPs**: an MTV plan setting that keeps a source VM's IP address on the target.
- **UDN** and **CUDN**: the network objects that a network map targets. [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md) and [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md) build them.
- **VNI** (virtual network interface): a VPC network interface that holds an address on a subnet and its security groups.
- **P2V**: physical-to-virtual migration.
- **LUKS**: the Linux disk encryption that MTV can open during conversion.
- **BitLocker**: the Windows disk encryption that MTV can open during conversion.
- **TPM** (Trusted Platform Module): the device in which Windows seals its BitLocker key. **vTPM** is a virtual TPM.

## Where these come from

IBM statements on this page come from its
[MTV tutorial](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-vsphere-openshift-migration),
[MTV troubleshooting](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-troubleshooting-mtv-migration),
[the migration infrastructure design page](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-migration-design-infrastructure)
and [ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads). Red Hat statements, including the whole version matrix
and every source-VM prerequisite, come from
[Planning your migration, MTV 2.12](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/2.12/html/planning_your_migration_to_red_hat_openshift_virtualization/assembly_software-requirements-for-migration_mtv).
<!-- ev: sources-checked -->

Take the procedure from IBM and the versions from Red Hat. IBM's tutorial is written against an older MTV release, so its version-specific statements are the part most likely to be out of date.

## What this tutorial covers

This is the vSphere route. MTV talks to vCenter, so it reaches vSphere and nothing else. **It has no P2V path at all.** If your estate includes physical servers, Hyper-V, Nutanix, or machines in another cloud, the tool for those is RackWare RMM, which replicates the running guest over SSH and never touches the hypervisor. See [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md).

Where both tools could work, MTV is documented on ROVS, was run end to end against this series' own cluster, and is free.

MTV is the closest thing to a cross-hypervisor vMotion that exists here. It is not vMotion. It copies disks rather than moving them, it converts the guest rather than lifting it unchanged, and on the topologies this series teaches **it cannot keep your VM's IP address**. Read the next two sections before you plan anything.

The steps are:

1. Decide the target topology.
2. Install the MTV operator.
3. Build and publish the VDDK image.
4. Add the vSphere source provider.
5. Create the migration plan and map its networks and storage.
6. Set the migration type and other plan settings.
7. Run the migration.
8. Check the migrated VM.

After the steps, this page covers encrypted VMs, performance tuning and troubleshooting.

## MTV is not pre-installed on ROVS

The ROVS `openshift-virtualization` add-on installs exactly three operators: OpenShift Virtualization, NMState, and Node Maintenance. **MTV is not one of them.** It appears in no ROVS add-on manifest, and IBM's own migration tutorial opens by telling you to install the MTV Operator yourself. Unlike those three add-on-managed operators, MTV installs normally from OperatorHub: IBM's limitations page names only Virtualization, NMState and Node Maintenance as blocked, and MTV `2.12.8` reached `Succeeded` on a 4.21.27 ROVS cluster. You install it yourself, and you own its lifecycle afterwards.

Source: [Migrate VMware VMs to Red Hat OpenShift Virtualization by using MTV](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-vsphere-openshift-migration).

## Preserve static IP does not work with secondary networks

IBM states this flatly: "**Preserve static IP** does not work with secondary networks." The feature requires **all** of the following:

- the destination network is a **Layer 2 _primary_** UDN or CUDN, not a secondary attachment and not a localnet;
- the source VM is **powered on** during the migration;
- the source VM is running a **VMware Guest Agent** (VMware Tools or `open-vm-tools`).

**Every VM topology taught in this series is a _secondary_ network.** These are the localnet CUDNs in [23](23-cudn-localnet-networking.md) and [31](31-vm-on-localnet.md), the Layer 2 secondary CUDNs in [24](24-cudn-layer2-networking.md) and [32](32-vm-on-layer2.md), and every topology in [52 -- Build multi-NIC VM networks and VNF routers on ROVS](52-multi-network-vm-topologies.md). If you follow this repo's default patterns, **your migrated VMs get new IP addresses**. That is a planning decision, not a runtime surprise. [Step 1](#step-1-decide-your-target-topology-before-anything-else) covers it.

Sources: [Migrate VMware VMs by using MTV](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-vsphere-openshift-migration); [Troubleshooting MTV migrations](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-troubleshooting-mtv-migration).

### What the setting did in a test

The same warm migration was run twice for an Ubuntu 22.04 VM with the static address `10.200.43.10`. The source VM was powered on and ran `open-vm-tools`, and VMware Tools reported its address. The target was a Layer 2 **primary** `UserDefinedNetwork` for `10.200.43.0/24` with `ipam.lifecycle: Persistent`, and the network map pointed the source network at the pod network. Only `preserveStaticIPs` differed between the two plans.

| | `preserveStaticIPs: true` | `preserveStaticIPs: false` |
|---|---|---|
| Address of the migrated VM | `10.200.43.10` | `10.200.43.11` |
| `network.kubevirt.io/addresses` on the VM template | `{"net-0":["10.200.43.10"]}` | not set |
| `IPAMClaim` | `10.200.43.10/24` | `10.200.43.11/24` |
| MAC address | the source VM's | the source VM's |

Table: The address of a migrated VM on a Layer 2 primary network, with and without Preserve static IPs

With the setting on, a pod on the same network connected to the VM's SSH port at `10.200.43.10` five times out of five. The first migration took 6 minutes 34 seconds from creation to `Completed`.
<!-- ev: static-ip-run -->

### Create the network around the addresses you keep

The migrated VM asks the target network for its old address, so create the `UserDefinedNetwork` with a subnet that contains every address you need to keep. Two cases that do not fit were run, each as a warm migration with `preserveStaticIPs: true` onto the same `10.200.43.0/24` network:

- **An address outside the subnet** (`10.200.50.10`). The plan showed the warning `VMIpNotMatchingUdnSubnet`, "VM IP does not match with the primary UDN subnet", and was still marked ready. MTV reported the migration as succeeded, but the VM never started. Its launcher pod stayed in `Init` and the events showed `FailedCreatePodSandBox` with `timed out waiting for annotations`.
- **The network's own gateway address** (`10.200.43.1`). MTV reported success again and the VM did not start. OVN-Kubernetes reported `provided IP is already allocated`.

The warning on the plan is the signal to act on, not the migration result. In both cases the VM started after the annotation `network.kubevirt.io/addresses` was removed from the VM's template and the stuck `VirtualMachineInstance` was deleted. It then took an address from the pool, `10.200.43.9` and `10.200.43.8`.
<!-- ev: static-ip-edge -->

## Result of the end-to-end run

The source VM was built for the purpose, not borrowed. Before it existed, a 256 MiB file was generated on a workstation from a random token, and its SHA-256 was recorded. Cloud-init re-created that exact file inside the guest at first boot. After the migration, the same file inside the VM running on OpenShift gave the same SHA-256:

```
workstation, before the VM was built:
04254636155de30472811adb6037b2bdde7384bdad95240b3fbe9ae44e72d057

inside the migrated VM on OpenShift:
$ sha256sum /var/tmp/ch37-payload.bin
04254636155de30472811adb6037b2bdde7384bdad95240b3fbe9ae44e72d057  /var/tmp/ch37-payload.bin
```

The run took 37 minutes 16 seconds for one powered-off VM with a 10 GiB disk holding about 1.3 GiB of data, migrated cold, **without a VDDK image**. Read [What happens with no VDDK image](#what-happens-with-no-vddk-image) before you use that number for planning. It is the slow path, not the normal one.
<!-- ev: cold-migration-run -->

## How MTV maps to VMware

The table is an approximate mapping for orientation, not an IBM statement.

| VMware concept | MTV equivalent |
|---|---|
| vCenter Server | **Source `Provider`** (VMware endpoint type vCenter or ESXi) |
| The destination vCenter / cluster | **Target `Provider`** (the ROVS cluster; usually the "host" provider) |
| Port group / distributed port group | **Network map** entry → a CUDN or NetworkAttachmentDefinition |
| Datastore | **Storage map** entry → a StorageClass (`ocs-storagecluster-ceph-rbd-virtualization`) |
| Cross-vCenter vMotion | **Warm migration** (precopy + cutover). Downtime is the cutover only. |
| Cold migration / offline clone | **Cold migration** (default). VM is shut down for the whole copy. |
| OVF/OVA export and import | **OVA source provider** (NFS-hosted OVA files) |
| A migration wave in a runbook | A **`Plan`**, executed by a **`Migration`** |
| Changed Block Tracking for backup | **CBT snapshots**, used by warm migration precopy |
| VMware Tools | `qemu-guest-agent` on the target; VMware Tools still needed on the *source* for static IP preservation and pre-migration hooks |

Table: VMware concepts and their MTV equivalents

MTV's custom resources map onto the workflow like this:

| Resource | What it holds |
|---|---|
| `Provider` | Connection details and credentials for a source or target |
| `NetworkMap` | Source network → target network |
| `StorageMap` | Source datastore → target StorageClass |
| `Plan` | A list of VMs sharing migration parameters, plus its network and storage maps |
| `Migration` | Executes a plan |

Table: MTV custom resources

Source: [Migration workflow](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-migration-design-migration-workflow).

IBM's workflow page names two of these kinds wrongly. It calls them `NetworkMapping` and `StorageMapping`. **Those kinds do not exist.** The real kinds are `NetworkMap` and `StorageMap`. They were checked against the API on a 4.21.27 ROVS cluster running `mtv-operator.v2.12.8`:
<!-- ev: workflow-kinds -->

```
$ oc api-resources --api-group=forklift.konveyor.io
networkmaps   forklift.konveyor.io/v1beta1   true   NetworkMap
storagemaps   forklift.konveyor.io/v1beta1   true   StorageMap
plans         forklift.konveyor.io/v1beta1   true   Plan
providers     forklift.konveyor.io/v1beta1   true   Provider
migrations    forklift.konveyor.io/v1beta1   true   Migration
```

`oc get networkmapping` returned `the server doesn't have a resource type "networkmapping"`. `Provider`, `Plan` and `Migration` are correct as IBM writes them.

## Before you begin

You need `cluster-admin` on the OpenShift cluster to install the operator. The vCenter account needs at minimum the documented set of [VMware privileges](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/2.12/html/planning_your_migration_to_red_hat_openshift_virtualization/assembly_planning-migration-vmware_mtv).

### Versions

MTV pins itself to specific OpenShift releases.

| | Version |
|---|---|
| ROVS cluster floor | **OpenShift 4.21 or later** |
| MTV 2.9 (the version IBM's tutorial documents) | OpenShift **4.19, 4.18, 4.17** |
| MTV 2.10 | OpenShift **4.20, 4.19, 4.18** |
| MTV 2.11 | OpenShift **4.21, 4.20, 4.19** |
| MTV 2.12 | OpenShift **4.21, 4.20, 4.19** |
| VMware vSphere source | **6.5 or later** |

Table: OpenShift versions that each MTV release supports

IBM's MTV tutorial is written against **MTV 2.9**, whose supported OpenShift range tops out at 4.19. ROVS clusters start at **4.21**. On a ROVS cluster you therefore need **MTV 2.11 or later**, and IBM's version-specific statements (the 2.9 links, the 2.9 parameter names) describe MTV 2.9. Take the *procedure* from IBM and the *version matrix* from Red Hat.

Check the current matrix at [Software compatibility guidelines, MTV 2.12](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/2.12/html/planning_your_migration_to_red_hat_openshift_virtualization/assembly_software-requirements-for-migration_mtv) before you install.

## Network requirements

| Requirement | Detail |
|---|---|
| Stability | The link between vCenter/ESXi and the cluster must be reliable for the duration of the copy. A dropped link fails the plan. |
| Ports (vSphere source) | TCP **443** (inventory and disk-transfer authentication) and TCP **902** (disk-transfer data copy), from OpenShift nodes to vCenter and to **every ESXi host**. |
| Ports (OVA source) | TCP **2049** (NFS) and TCP/UDP **111** (RPC portmapper, NFSv4.0 only), from OpenShift nodes to the OVA server. |
| DNS | The importer pods must resolve **ESXi hostnames**, not just vCenter. This is the single most common initialisation failure. See [Troubleshooting](#troubleshooting). |
| Private path from an IBM Cloud source | Migrating from **IBM Cloud for VMware Solutions**, or from **IBM Cloud Classic**? Connect the source to the cluster VPC with **Transit Gateway** rather than routing the copy over the internet. See [18 -- Reach ROVS VMs over Transit Gateway and Direct Link](18-transit-gateway-and-direct-link.md). |
| Address uniqueness | On the Classic path specifically, when you create the VPC **deselect "Create a default prefix for each zone"**. The default prefix is identical across VPCs and causes routing conflicts. |
| Name resolution in the VPC | The importer pods resolve names through the cluster, but the VPC side needs somewhere to send them. **IBM Cloud DNS Services with a custom resolver** is the supported mechanism. [19 -- Resolve ROVS VM names with IBM Cloud DNS Services](19-ibm-cloud-dns-for-vms.md) builds one. The in-cluster half is the `forwardPlugin` in [Troubleshooting](#dns-forwarding-for-esxi-hosts); you generally need both. |
| Stability during migration | Do not change IP addresses, VLANs or other network configuration while a migration runs. MAC addresses are preserved, so a mid-flight change desynchronises source and target. |

Table: Network requirements for a vSphere or OVA source

The Transit Gateway and DNS rows follow IBM's [Designing the migration infrastructure for Red Hat
OpenShift Virtualization on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-migration-design-infrastructure)
which states that customers migrating from IBM Cloud for VMware
Solutions *"can use IBM Cloud Transit Gateway to establish private connectivity"*, and that *"IBM
Cloud DNS Services and DNS Custom Resolvers can be used for this purpose"* in the VPC hosting the
cluster. That page is part of the Virtualization Solutions guidance collection, so treat it as
design guidance rather than a support statement. The ports and the ESXi-resolution requirement
in the table come from Red Hat's MTV documentation, not from it.

ROVS disables outbound traffic protection and does not let you enable it, so cluster egress to vCenter is not blocked by that mechanism. Your VPC security groups, public gateway or Transit Gateway path still have to permit 443 and 902.

With the cluster VPC attached to the same Transit Gateway as the vSphere environment (IBM Cloud for VMware Solutions), **the ports needed no work at all**. From a pod on the cluster, TCP 443 to vCenter answered in under 4 milliseconds, and TCP 443 and 902 were open to all three ESXi hosts.

DNS was the only thing that had to be fixed. The environment's private zone did not resolve from the cluster at all:

- the VPC resolvers (`161.26.0.10`, `161.26.0.11`) answered, but with `NXDOMAIN`;
- the IBM Cloud Classic resolvers did not answer at all, because the Transit Gateway does not carry that path;
- **the VMware environment runs its own DNS server, on its own management subnet, and that server resolved the zone correctly and was reachable from the cluster.** You can read its address off any ESXi host, in `config.network.dnsConfig`.

No IBM Cloud resolver knew these names.
<!-- ev: connectivity -->

That address is what goes in the `forwardPlugin` described in [DNS forwarding for ESXi hosts](#dns-forwarding-for-esxi-hosts).

## Source VM and ESXi host requirements

### Source VM prerequisites

| Requirement | Detail |
|---|---|
| Media | Unmount ISO images and CD-ROMs before migrating. |
| IP addressing | Each NIC must carry an IPv4 address or an IPv6 address (both is fine). |
| Guest OS | Must be a certified and supported guest OS for conversion. |
| Secure Boot | VMs with Secure Boot enabled can fail to migrate automatically. **Disable Secure Boot on the destination.** |
| VMware Guest Agent | VMware Tools or `open-vm-tools`: **required** when Preserve static IPs is enabled, and required for pre-migration hooks. |
| Hibernation | **Disable hibernation on every VM.** MTV cannot migrate hibernated VMs and the migration fails. |
| CBT (warm only) | Enable Changed Block Tracking on the VM **and on each individual disk**. A VM supports at most **28** CBT snapshots ([IBM's MTV design page](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-migration-design-mtv)). That figure is IBM's and is not corroborated outside its Virtualization Solutions collection. It does not appear in MTV's upstream source, whose warm-migration validation checks only that CBT is enabled. Treat it as a planning figure, not a hard platform limit. The same page says: *"The default snapshot time is every 60 minutes."* |
| VDDK (warm only) | **Mandatory for warm migration**, whatever "optional" elsewhere implies. The provider's `vddkInitImage` must be set or the migration fails. See [Step 3](#step-3-build-and-publish-the-vddk-image). |
| VSS (Windows warm only) | The Volume Shadow Copy Service must be running inside the guest. |
| Snapshots | Do not take a snapshot of a VM after its migration starts. It fails the migration. |

Table: Requirements for a source VM

For large migrations, IBM's ODF performance page says: *"For large data operations, such as VM migrations, bulk imports, or data archival, enabling the bulk flag on a Ceph block pool can improve initial data distribution across OSDs and reduce rebalancing overhead."* ([IBM: ODF performance](https://cloud.ibm.com/docs/openshift?topic=openshift-odf-virt-performance)).

### VM naming rules

MTV rewrites names that do not comply:

- A VM name **must not contain a period (`.`)**. MTV converts each one to a dash.
- The name must be **unique** within the target OpenShift Virtualization environment.
- MTV removes excluded characters, lowercases uppercase letters, and converts underscores (`_`) to dashes.
- Names are limited to lowercase letters, digits and hyphens, up to 253 characters, with alphanumeric first and last characters.

### ESXi host configuration

If a single plan migrates **more than 10 VMs concurrently from one ESXi host**, raise that host's Network File Copy (NFC) service memory. The default supports only 10 parallel connections.

- Set `maxMemory` to `1000000000` (1 GB) and restart the `hostd` service.

## Set variables

Set these once and reuse them through the tutorial.

```bash
# Cluster and namespaces
cluster_name="my-rovs-cluster"
mtv_namespace="openshift-mtv"          # where the MTV Operator lives
target_namespace="migrated-vms"        # where migrated VMs will land

# vSphere source
vcenter_url="https://vcenter.example.com/sdk"
vcenter_user="administrator@vsphere.local"
vsphere_provider_name="prod-vcenter"

# VDDK
# Set this to a registry your workstation can push to AND the cluster can pull
# from. See Step 3 -- the in-cluster service name will NOT work from a laptop.
vddk_image="<registry-route-or-external-registry>/${mtv_namespace}/vddk:8.0.1"

# Target storage
vm_storage_class="ocs-storagecluster-ceph-rbd-virtualization"

# Target network (see Step 1 — this choice decides IP preservation)
target_cudn="migrated-l2-primary"
```

## Step 1: Decide your target topology before anything else

This step has no commands. It is the decision that everything else follows from, and getting it wrong is expensive to undo.

The question is whether your migrated VMs need to keep their existing IP addresses.

| If you need… | Target network | IP preservation | What it costs you |
|---|---|---|---|
| The same IP addresses the VMs have today | **Layer 2 _primary_ UDN or CUDN** | **Yes**, with the source VM powered on and a VMware Guest Agent installed | You leave the localnet/secondary patterns this series teaches. The primary network requires the immutable namespace label `k8s.ovn.org/primary-user-defined-network: ''`, set when the namespace is created. External reachability needs a router pattern or BGP route advertisement rather than a VPC VNI per VM. |
| VPC-native addresses on an existing VPC subnet | **Localnet CUDN** ([23](23-cudn-localnet-networking.md), [31](31-vm-on-localnet.md)); the VNI attachment is in [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md) | **No**: localnet does not support Preserve static IP | Re-IP every VM. Update DNS, firewall rules, licence bindings and anything with a hardcoded address. |
| An isolated in-cluster segment | **Layer 2 _secondary_ CUDN** ([24](24-cudn-layer2-networking.md), [32](32-vm-on-layer2.md)) | **No**: secondary networks do not support Preserve static IP | Same re-IP work, and the segment needs a router pod or Layer 2 Primary + BGP to reach anything outside the cluster. |

Table: Target topologies and what each does to VM IP addresses

IBM's troubleshooting topic names two failure modes: a network map pointing at a **Layer 2 secondary** network, and one pointing at a **localnet or VMNetwork** network, both silently fail to preserve the IP. The documented resolution in each case is "use manual IP configuration", that is, accept the re-IP.

Even on a Layer 2 primary network, IP preservation fails if:

- **the destination subnet does not match the source subnet.** The fix IBM documents is to *delete and re-create* the Layer 2 primary network with the correct subnet, then rerun the migration. You cannot patch the subnet in place.
- **the source VM was powered off, or had no VMware guest agent.** The VM then receives a free IP from the pool rather than its own. The fix is to delete the migrated VM, install the guest agent, power the source on, and migrate again.

## Step 2: Install the MTV operator

MTV installs from OperatorHub like any ordinary operator. IBM's ROVS limitations page names only the three add-on-managed operators as blocked from OperatorHub.

### Web console

1. Go to **Ecosystem** > **Software Catalog** (older releases: **Operators** > **OperatorHub**).
2. Search for **Migration Toolkit for Virtualization** and select it.
3. Click **Install**, keep the default namespace `openshift-mtv`, and choose an update channel.
4. Wait for the operator to report **Succeeded**.
5. When prompted, create the **`ForkliftController`** custom resource. The operator does not function until this exists.

The install also adds the **Migration for Virtualization** plug-in to the console navigation, which is where the rest of this tutorial happens.

### CLI

The web console path is the one IBM documents. To drive the install from the CLI, you must create the namespace, an `OperatorGroup` and a `Subscription` yourself; nothing installs until you do. The channel and catalogue in the manifest are the ones read off a ROVS cluster.

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: openshift-mtv
---
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata:
  name: migration
  namespace: openshift-mtv
spec:
  targetNamespaces:
    - openshift-mtv
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: mtv-operator
  namespace: openshift-mtv
spec:
  channel: release-v2.12
  name: mtv-operator
  source: redhat-operators
  sourceNamespace: openshift-marketplace
  installPlanApproval: Automatic
```

Confirm the channel your catalogue actually offers before you apply it, rather than trusting the value in the manifest:

```bash
oc get packagemanifest mtv-operator -n openshift-marketplace \
  -o jsonpath='{.status.defaultChannel}{"\n"}{range .status.channels[*]}{.name}{"\n"}{end}'
```

The `redhat-operators` catalogue on a 4.21 ROVS cluster offered channels `release-v2.10`, `release-v2.11` and `release-v2.12`, with **`release-v2.12` as the default**. Pick `release-v2.12`.

Wait for the operator, then create the `ForkliftController`. The operator does nothing until this CR exists:

```bash
oc get csv -n $mtv_namespace
# Wait for the MTV CSV to show PHASE=Succeeded
```

```yaml
apiVersion: forklift.konveyor.io/v1beta1
kind: ForkliftController
metadata:
  name: forklift-controller
  namespace: openshift-mtv
spec:
  feature_ui_plugin: "true"
  feature_validation: "true"
  feature_volume_populator: "true"
```

### Verify the install

```bash
oc get csv -n $mtv_namespace
oc get forkliftcontroller -n $mtv_namespace
oc get pods -n $mtv_namespace
```

MTV installed from OperatorHub on a ROVS cluster and ran a complete migration afterwards. The output shows the versions:

```
$ oc get csv -n openshift-mtv
NAME                   DISPLAY                                         VERSION   PHASE
mtv-operator.v2.12.8   Migration Toolkit for Virtualization Operator   2.12.8    Succeeded

$ oc get subscription mtv-operator -n openshift-mtv -o yaml
spec:
  channel: release-v2.12
  name: mtv-operator
  source: redhat-operators
  sourceNamespace: openshift-marketplace
```

From applying the `Subscription` to the CSV reporting `Succeeded` took under two minutes. The `ForkliftController` then brought up eight pods.
<!-- ev: mtv-install -->

Full install procedure: [Installing the MTV Operator](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/2.12/html/planning_your_migration_to_red_hat_openshift_virtualization/assembly_installing-mtv-operator_mtv).

The three add-on-managed operators update on IBM's schedule, automatically, on the `stable` channel. **MTV is not one of them.** Its subscription, install plans and upgrades are yours. The OLM mechanics that [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md) says are not your job for the virtualisation stack *are* your job for MTV.

## Check whether you need a VDDK image

### What happens with no VDDK image

IBM calls the VDDK image optional. It is, but "optional" hides two costs that a run on this series' cluster paid.

**First, the fallback route is not the vSphere API. It is a plain HTTPS file download.** With no `vddkInitImage` on the provider, `virt-v2v` fetches the flat disk straight from the vCenter datastore browser. The download failed like this:

```
virt-v2v: error: downloading
https://VCENTER/folder/FOLDER/VM-flat.vmdk?dcPath=DATACENTER&dsName=DATASTORE:
external command 'curl' ...: exited with error 60
```

`curl` error 60 means the certificate was not trusted. **That download does its own certificate check, and it does not use the `cacert` you put in the provider secret.** A vCenter with a privately issued certificate, which is every IBM Cloud VMware Solutions environment, fails here even though the provider itself shows `Ready` and `Connected`. The only lever that cleared it was `insecureSkipVerify: "true"` in the provider secret, which turns certificate checking off for the whole provider.

**Second, it is slow.** A 10 GiB disk holding about 1.3 GiB of data took **37 minutes 16 seconds**. Most of that was not the copy. It was `virt-v2v` inspecting the guest and rebuilding its boot image through random reads over HTTP range requests, which is the access pattern this route is worst at.
<!-- ev: no-vddk-cost -->

Building the image costs one download and one `podman push`. With it, the transfer goes over port 902 to the ESXi hosts using the credentials the provider already holds, and certificate verification stays on.

The same cold migration of one powered-off VM with a 10 GiB disk, run three ways against the same vCenter with `insecureSkipVerify` set in the provider secret as shown:

| Provider | `insecureSkipVerify` | Result |
|---|---|---|
| VDDK image set | `true` | Succeeded in 3 minutes 50 seconds |
| VDDK image set | `false` | Succeeded in 3 minutes 30 seconds |
| No VDDK image | `false` | Failed in 1 minute 24 seconds with `curl` error 60 |

Table: Cold migration with and without the VDDK image

In the first VDDK run, `sha256sum` of a 256 MiB file inside the migrated VM matched the checksum taken before the migration. The run without the VDDK image on 16 September took 37 minutes 16 seconds with certificate checking off, for a VM with a 10 GiB disk and about 1.3 GiB of data.
<!-- ev: vddk-migration-run -->

A warm plan for a source VM with no VMware Tools running showed the condition `GuestToolsIssue` with the category `Critical`, and the plan reported `PlanNotReady`.
<!-- ev: vddk-warm-guest-tools -->

With VMware Tools running in the guest (an Ubuntu 22.04 VM with `open-vm-tools`, a 10 GiB disk, change tracking enabled), the same plan with `warm: true` and the VDDK image set was ready. The first precopy took 3 minutes 30 seconds, of which the disk transfer was 1 minute 52 seconds. The migration then waited in `CopyingPaused` with the next precopy scheduled one hour later, until `spec.cutover` was set on the `Migration`. After the cutover time passed, the source VM was powered off, the cutover and conversion took 1 minute 49 seconds, and the migrated VM was `Running` in the target namespace. A 256 MiB file written before the migration had the same checksum in the migrated VM.
<!-- ev: vddk-warm-run -->

### What IBM and Red Hat say about VDDK

IBM's position on the VDDK:

> "A VDDK image is optional. However, omitting it can significantly decrease migration speeds, and it is required when the VM is backed by VMware vSAN."

Red Hat is blunter: "Virtual machine (VM) migrations do not work without VDDK when a VM is backed by VMware vSAN." If any source VM sits on vSAN, this step is mandatory.

"Optional" is true for cold migration only. Warm migration fails without VDDK.

IBM's page does not say this. The source of Red Hat's MTV documentation does: *"VDDK is required for warm migrations and VMs backed by VMware vSAN. For cold migrations, VDDK is optional but accelerates the migration process."* ([`proc_adding-source-provider-vmware.adoc`](https://github.com/kubev2v/forklift-documentation/blob/main/documentation/modules/proc_adding-source-provider-vmware.adoc), `kubev2v/forklift-documentation`). **MTV's own console says it too.** When the source provider is vSphere, `vddkInitImage` is empty and you select warm, the create-plan wizard raises this alert, verbatim:

> **Must enable VMware Virtual Disk Development Kit**
>
> To do a warm migration, you must set up VDDK for the selected VMware provider. If VDDK is not set up before starting the migration plan, the migration will fail.

The alert is a **warning, not a block**. The wizard still lets you create the plan, and MTV's own warm validation checks only that CBT is enabled. So a warm plan with no VDDK is accepted and then fails during the run.
<!-- ev: vddk-warm-alert -->

Source: [`PlanVddkForWarmWarningAlert.tsx`](https://github.com/kubev2v/forklift-console-plugin/blob/main/src/plans/components/PlanVddkForWarmWarningAlert.tsx) in `kubev2v/forklift-console-plugin`, the upstream of MTV's console plugin. Red Hat's [MTV cold-and-warm chapter](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/2.7/html/installing_and_using_the_migration_toolkit_for_virtualization/mtv-cold-warm-migration_mtv) does not mention VDDK at all.

## Step 3: Build and publish the VDDK image

### Build and push the image

1. Download the VDDK from Broadcom's developer portal (version **8.0.1** for current MTV releases) and unpack it so that `vmware-vix-disklib-distrib/` sits beside your build file.

2. Create a `Dockerfile`:

   ```dockerfile
   FROM registry.access.redhat.com/ubi8/ubi-minimal
   USER 1001
   COPY vmware-vix-disklib-distrib /vmware-vix-disklib-distrib
   RUN mkdir -p /opt
   ENTRYPOINT ["cp", "-r", "/vmware-vix-disklib-distrib", "/opt"]
   ```

3. Build and push it to a registry the cluster can pull from.

   ```bash
   podman build . -t $vddk_image
   podman login <registry-host>
   podman push $vddk_image
   ```

   Do not use `image-registry.openshift-image-registry.svc:5000` as the push target. `image-registry.openshift-image-registry.svc` is a **Kubernetes Service DNS name**. It resolves inside the cluster only. `podman` runs on your workstation, so a push to that address cannot connect, and there is no login step that will rescue it.

   You need one of two things:

   - **The exposed route of the internal registry**, if your cluster exposes one. Check, and do not assume. ROKS and ROVS clusters do not expose the internal registry externally by default:

     ```bash
     oc get route default-route -n openshift-image-registry \
       -o jsonpath='{.spec.host}{"\n"}'
     ```

     On the lab cluster this command returned `NotFound`. Setting `defaultRoute` on the registry operator's configuration created the route within 20 seconds:

     ```bash
     oc patch configs.imageregistry.operator.openshift.io/cluster \
       --type merge -p '{"spec":{"defaultRoute":true}}'
     ```

     Log in to the route with a token of a service account that can push to the namespace, for example `oc create token builder -n openshift-mtv` for `openshift-mtv`.

   - **An external registry** the cluster can pull from: IBM Cloud Container Registry, Quay, or your own. This is the more reliable choice on ROVS. If it is private, add a pull secret to the target namespace as well as granting `registry-viewer` in the next item.

   Red Hat's own procedure uses `<registry_route_or_server_path>/vddk:<tag>` for exactly this reason.

   The `image-registry.openshift-image-registry.svc:5000/<namespace>/vddk:<tag>` form is exactly right as the **image reference inside the `Provider` spec**. The MTV controller pods run inside the cluster and resolve that Service DNS name fine; only your workstation's `podman` cannot reach it.

4. Grant the target namespace permission to pull it. This is the single most common cause of a plan failing the instant it is created:

   ```bash
   oc adm policy add-cluster-role-to-user registry-viewer \
     system:serviceaccount:${target_namespace}:default
   ```

Without the grant, a pod in another namespace that used the image stayed in `ImagePullBackOff`, with the event `authentication required`. After the grant the same pod ran and listed `vmware-vix-disklib-distrib`. A `Provider` with `settings.vddkInitImage` set to `image-registry.openshift-image-registry.svc:5000/openshift-mtv/vddk:9.0.0` reached `Ready`, `Connected` and `Inventory` within 41 seconds.
<!-- ev: vddk-image-run -->

You supply the resulting image path in Step 4.

### MTV may build the VDDK image for you

A ROVS cluster's MTV install carried a `BuildConfig` **owned by its own `ForkliftController`**. Its `Dockerfile` step downloaded the VDDK tarball from the operator's own `forklift-inventory` service (a route and `ClusterIP` service both existed for it) rather than copying a local file, and produced the image that the provider referenced. That pointed at a built-in "upload the VDDK tarball to the operator" path. This page does not give it as a procedure.
<!-- ev: vddk-buildconfig -->

### Licensing

The VDDK is distributed by Broadcom under its own licence terms and cannot be redistributed. You download and build it yourself; neither IBM nor Red Hat ships it for you.

## Step 4: Add the vSphere source provider

1. Go to **Migration for Virtualization** > **Providers** and click **Create provider**.
2. Select **VMware**, then give the provider a resource name and choose the endpoint type: **vCenter** or **ESXi**.
3. Enter the SDK URL, for example `https://vcenter.example.com/sdk`.
4. Enter the **VDDK image path** from Step 3.
5. Enter the vCenter or ESXi credentials.
6. Choose a CA certificate option: **Use a custom CA certificate**, **Use the system CA certificate**, or **Skip certificate validation**.
7. Click **Create provider**.

The provider moves to **Ready** once MTV has completed its initial inventory pass. On a large vCenter this takes a few minutes.

**Skip certificate validation is for lab work only.** On a production migration, supply the vCenter CA certificate. The connection carries your vCenter credentials and every byte of every VM disk.

### The target provider

The ROVS cluster you are migrating *into* is registered automatically as the **host** provider. You only need to create an additional target provider if you are migrating into a different cluster, in which case supply that cluster's API URL and a service account token.

## Step 5: Create the migration plan and map networks and storage

The console route starts at **Migration for Virtualization** > **Plans** > **Create plan**. The wizard has three stages, and the first one holds four steps:

![The Create migration plan wizard, step "Basic setup -- General". The left rail lists Basic setup with four sub-steps -- General, Virtual machines, Network map, Storage map -- then 2 Additional setup and 3 Review and create. The form asks for a Plan name, a Plan project (openshift-mtv), a Description, and then a Source provider and Target provider.](images/37/create-plan-wizard.jpg)

A finished plan looks like this in the Plans list:

![The Migration plans list showing one plan, ch37-cold-plan, in project openshift-mtv. Its source provider name is blacked out, its target project is ch37-migration, it covers 1 VM, its migration status is Complete with a green tick, its type is Cold, and it started on 16 Sept 2026 at 14:48.](images/37/migration-plan-complete.jpg)

The source provider is blacked out because the vCenter this project migrated from belongs to another team and is shared. Its name and hostname are kept out of these chapters on purpose. Yours shows your own provider there.

### General

Set the **Plan name**, **Plan project**, **Source provider**, **Target provider** and **Target project**.

### Virtual machines

Select the VMs to migrate.

A single plan cannot contain more than 500 VMs or 500 disks. For a large estate, break the work into several moderately sized plans, and start them concurrently. IBM suggests around **100 VMs per plan**. This is faster than one large plan, and it limits how many VMs one failure affects.

### Network map

Map each source port group to a target network. You can reuse an existing ownerless network map (MTV copies it and attaches the copy to the plan) or define a new one owned by the plan.

- This is where the Step 1 decision becomes concrete. If you selected **Preserve static IPs**, every mapping in this plan must point at a **Layer 2 primary** UDN or CUDN.
- If multiple source and destination networks are mapped, **create a NetworkAttachmentDefinition for each additional destination network** first.

### Storage map

Map each source datastore to a target StorageClass. Use **`ocs-storagecluster-ceph-rbd-virtualization`** for VM disks.

!!! danger "Do not map datastores to `ocs-storagecluster-ceph-rbd`"
    <!-- ev: storage-map-observed -->
    The storage map is where this goes wrong in practice. On the ROVS cluster used for this series, **two MTV storage maps named `ocs-storagecluster-ceph-rbd` explicitly**, and the VMs they created sat on it. Nothing failed at migration time and nothing warned.

    The generic class has no `mapOptions: krbd:rxbounce` and IBM states it is *"not explicitly validated for virtual machine workload operations"*. See [35](35-vm-storage-with-odf.md#why-not-the-generic-class). It is **not** distinguishable by access mode: MTV asks for RWX and the generic class grants it. Choose the `-virtualization` class in the storage map, not afterwards, and re-read any map you inherited for the class it names.

## Step 6: Set the migration type and other settings

### Migration type

| | Cold migration (default) | Warm migration |
|---|---|---|
| Source VM during data copy | Shut down | Running, during precopy |
| Downtime | **High**, proportional to data volume | **Low**, cutover only |
| Data copy | Each block copied once | Blocks may be copied repeatedly; uses incremental CBT snapshots |
| Conversion timing | **Fail fast**: conversion runs *before* disk transfer, so a conversion failure stops the migration immediately | Conversion runs *after* the final snapshot transfer, during cutover |
| Best for | Large single-disk VMs; anything where a maintenance window exists | Minimising downtime; VMs with data spread across multiple disks |

Table: Cold and warm migration compared

Warm migration requires a VDDK image. Cold migration works without one, slowly, as the run on this page measured. Warm does not work without one at all. Set the provider's `vddkInitImage` before you choose warm. [Check whether you need a VDDK image](#check-whether-you-need-a-vddk-image) has the detail and the source.

Cold migration's fail-fast behaviour means an incompatible guest fails in minutes rather than after a six-hour disk copy.

### Other settings

| Setting | Notes |
|---|---|
| **Disk decryption passphrases** | Passphrases for **LUKS**-encrypted devices. See [Encrypted VMs](#encrypted-vms-luks-and-bitlocker). |
| **Transfer network** | Optionally override the provider's default transfer network. **If the OpenShift transfer network MTU changes, the VMware migration network MTU must be adjusted to match.** On ROVS the MTU is fixed at OVN 8900 / worker nodes 9000 and must not be changed, so the adjustment is on the VMware side. |
| **Preserve static IPs** | See Step 1. Requires a Layer 2 primary target, the source VM powered on, and a VMware Guest Agent. |
| **Root device** | For multi-boot VMs, name the root device explicitly, for example `/dev/sdb2`. |
| **Shared disks** | Enabled by default for cold migrations. They use the multi-writer option and **slow the migration down**. |
| **Hooks** | One pre-migration and one post-migration hook per plan, each an Ansible playbook run by a hook runner image (default `quay.io/kubev2v/hook-runner`). Pre-migration hooks need VMware Tools or `open-vm-tools` on the source VM to reach inside it. |

Table: Other plan settings

### Review and create

Review the plan, then click **Create plan**. MTV validates it; if validation passes, the **Plan details** page opens.

The Plan details page carries settings the wizard does not. Read the **Plan settings** section and work through the **Conditions** section. **Every listed condition must be resolved before the plan can run successfully.** Editing is done from the **Options** menu, not by re-running the wizard.

## Step 7: Run the migration

### Before you start

- For warm migrations, check the source VMs for existing snapshots and commit or delete them. A VM that already carries CBT snapshots hits the 28-snapshot ceiling sooner.
- Confirm the target namespace `default` service account can pull the VDDK image (the `registry-viewer` grant in Step 3).
- Resolve every plan warning and error.
- Take a full backup of the source VMs if you need one. MTV does not.

!!! danger "Disable vMotion, svMotion and relocation for the VMs being imported"
    IBM flags this as important, and it is: a VM that moves underneath MTV mid-copy can produce **data corruption**. Put DRS into manual mode for the migrating VMs, or pin them, for the duration of the plan.

### Start

1. Go to **Migration** > **Plans for virtualization**.
2. Click **Start** beside the plan and confirm.

### Monitoring

- The **Status** link shows overall progress and success/failure counts.
- The **Virtual Machines** tab shows per-VM status, start and end times, data copied, and a progress pipeline.
- For logs, select a VM on the **Virtual Machines** tab and click **Logs** in the **Pods** section.

## Step 8: Check the migrated VM

MTV hands you a running VM. It does not hand you a working service. Work through this list per VM:

1. **Configure network settings and IP addresses** if the VM was re-IP'd (which, on any secondary topology, it was).
2. **Update DNS records**, and validate resolution from inside the guest.
3. **Verify `qemu-guest-agent` is installed.** For cold migrations MTV installs it automatically *if* the guest's package manager can fetch it on first boot after migration. If your VMs have no repository access on the target network, install it by your own means. Without it you lose guest IP reporting, filesystem-quiesced snapshots and graceful shutdown.
4. **Set the storage class explicitly** on any disks added later; do not rely on any default, and check what the map you inherited actually names.
5. **Apply RBAC and service accounts** for whoever will manage the VM ([51 -- Control VM access and tenant isolation on ROVS with RBAC](51-rbac-and-multitenancy.md)).
6. **Apply network policies**: `NetworkPolicy` on the primary network. A **secondary** CUDN interface has no in-cluster enforcement point on a ROVS cluster as delivered: `MultiNetworkPolicy` is off by default (it worked once turned on, but IBM does not officially support turning it on: [26](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)), and `NetworkPolicy` and `EgressFirewall` were both measured inert against one ([26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#what-actually-polices-a-secondary-cudn-nothing)).
7. **Confirm the VM can live migrate**: `virtctl migrate <vm>`. If it cannot, the storage class is wrong and you want to know now, not during a fix pack ([41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md)).
8. **Restart applications and databases** that were stopped before cutover, and verify application function.
9. **Set up backup** ([43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md)).
10. **Remove Secure Boot workarounds** and re-enable anything you disabled for the migration, where the target supports it.

## Encrypted VMs: LUKS and BitLocker

MTV supports migrating encrypted VMs of both kinds:

| Guest | Encryption | How MTV handles it |
|---|---|---|
| Linux | **LUKS** | Supply the passphrase for each encrypted device in the plan's **Disk decryption passphrases** setting (Other settings in Step 6). MTV needs to open the volume to run `virt-v2v` conversion inside it. |
| Windows | **BitLocker** | The same setting. It opens the disk for conversion. It does **not** unlock the guest at boot, as the next section explains. |

Table: How MTV handles LUKS and BitLocker guests

**Both guests use the same plan field**, `spec.vms[].luks`. MTV does not branch on the guest operating system, so everything in this section about the conversion key applies to a LUKS Linux VM exactly as it does to a BitLocker Windows one, including the `spec.type: cold` requirement for hand-written plans, described under [Set spec.type in a hand-written plan](#set-spectype-in-a-hand-written-plan).

### The key in the plan and the key at boot are two different keys

An encrypted disk has to be unlocked **twice**, at two different times, by two different things.

| | Who needs the key | When | Where the key comes from |
|---|---|---|---|
| **1. Conversion** | `virt-v2v`, on the OpenShift node | while the plan runs | the plan's **Disk decryption passphrases** setting |
| **2. First boot** | Windows, inside the guest | after the migration finishes | the guest's own TPM, or a person typing the recovery key |

Table: The two moments an encrypted disk is unlocked

`virt-v2v` has to open the disk. It installs the VirtIO drivers inside Windows, so an encrypted disk is **not** copied across as an opaque blob. That is what the passphrase in the plan is for, and it is all it is for.

Once the copy is done, MTV is finished. Windows then boots and asks its own TPM to release the key it sealed in vSphere. **That TPM does not exist any more.** The new virtual TPM on ROVS has never held that key, and the Secure Boot keys are different, so the measurement Windows sealed against does not match. Windows asks a human for the recovery key.

**MTV cannot prevent this and no MTV setting changes it.** MTV has no way to seal a key into a TPM it did not create. This is BitLocker working as designed: the machine changed, so the TPM protector no longer applies.

A LUKS Linux guest does not have this second problem in the same form, because most LUKS volumes are unlocked by a passphrase rather than by hardware:

| How the LUKS volume is unlocked | What the migration does to it |
|---|---|
| Passphrase typed at boot | The passphrase still works. It is not tied to the machine. |
| Keyfile on an unencrypted `/boot` | Travels with the disk. |
| TPM2 binding (`systemd-cryptenroll --tpm2-device`) | Breaks, for the same reason as BitLocker. |
| Clevis / NBDE bound to a Tang server | Breaks if the VM cannot reach that Tang server from ROVS. |

Table: LUKS unlock methods and what migration does to them

A passphrase-protected LUKS guest was migrated and booted on ROVS. The next section describes it. Read the warning under "Check that your passphrase arrives intact" in "Migrate a LUKS guest" before you conclude that an encrypted guest has failed.

## Migrate a LUKS guest

A Fedora Server 42 VM was built in vSphere with EFI, Secure Boot and a vTPM, installed with `autopart --type=lvm --encrypted --luks-version=luks2`, so the root LVM volume sits inside a LUKS2 container with a passphrase protector. It was cold migrated to ROVS with the passphrase supplied in the plan.

**Both halves worked.** `virt-v2v` opened the container and mounted the LVM root inside it:

```
blkid ... /dev/mapper/luks-933c92fd-... -> crypto_LUKS
list_filesystems: adding "/dev/fedora_rovs-ch37-luks/root", "xfs"
```

The migrated guest then asked for its passphrase and booted to a login prompt with the guest agent connected. **Nothing in the guest had to be changed.** MTV also gave the target persistent vTPM and Secure Boot without being asked, the same as it did for the Windows guest.

Unlike BitLocker, there was no second problem here: a LUKS passphrase is not tied to the machine, so it keeps working on the new platform.
<!-- ev: luks-fedora -->

### Check that your passphrase arrives intact

The web console itself is fine. A person typing a mixed-case string at a guest login prompt saw it echoed back with its capitals intact. Nothing in this section is a reason to avoid the console.

A passphrase that arrives altered looks like a failed migration. The guest reached the passphrase prompt, accepted input, and dropped to emergency mode:

```
Warning: /dev/fedora_rovs-ch37-luks/root does not exist
Entering emergency mode.
```

That looks exactly like a corrupt disk or a failed conversion. It was neither. The passphrase was being sent by **browser automation**, which delivers synthetic key events rather than real ones, and **every capital letter was being lost on the way**. A passphrase prompt does not echo, so there was nothing to see. `cryptsetup` rejected it, re-prompted **without an error message**, and dracut eventually timed out.
<!-- ev: console-capitals -->

This applies past this one tool. A passphrase prompt gives you no feedback, so if the keystrokes reach it through anything you have not verified (automation, a remote desktop, a jump host, an unusual keyboard layout), **verify the channel before you doubt the disk**.

The check takes ten seconds. Let the guest reach a login prompt and type the passphrase as a *username*. The username field echoes, so you can read exactly what arrived:

```
login: MixedCase2026      <- what you typed
mixedcase2026             <- what the guest received
```

That second line is the failure, and it is the only place you will ever see it, because a passphrase prompt shows nothing.

A silent re-prompt is a rejection. A timeout after a prompt is usually a rejection you could not see.

If you automate a console, the fix is to send a real `Shift` keydown around each capital rather than relying on a synthetic event's `shiftKey` flag, which the VNC widget ignores. The console's own **Paste to console** button also works, and carries capitals correctly. It types one character at a time, so give it time before deciding it truncated.

## Prepare a BitLocker guest

Practical notes:

- **Collect the passphrases and recovery keys before you start.** A LUKS VM whose passphrase you cannot supply fails conversion, and a BitLocker VM that cannot find its expected TPM state at boot lands you at a recovery prompt on a console you have only just learned to use.
- **BitLocker needs persistent vTPM state on the target.** A KubeVirt `tpm: {}` block gives the VM a TPM device but not one whose state survives a restart. Set `persistent: true` so the sealed BitLocker key stays sealed across VM restarts. A persistent vTPM does not make BitLocker survive a move between clusters on its own: in one test with Regional DR the TPM unlocked the disk after a Failover but not after the Relocate back, so keep the recovery key somewhere the cluster does not hold ([53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md)):

  ```yaml
      devices:
        tpm:
          persistent: true
  ```

  See [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md) for the surrounding Windows configuration.

### Persistent vTPM on ROVS

Persistent vTPM works on ROVS, and you do not have to touch an IBM-managed object. A Fedora VM with EFI, Secure Boot and `tpm: {persistent: true}` was created. It started normally, and KubeVirt created a state volume for it automatically:

```
$ oc get pvc -n vtpm
NAME                                 CAPACITY   ACCESS MODES   STORAGECLASS
persistent-state-for-vtpm-vm-fw7pf   11Mi       RWO            ocs-storagecluster-ceph-rbd-virtualization
vtpm-vm                              30Gi       RWX            ocs-storagecluster-ceph-rbd-virtualization
```

The launcher pod mounts it as `vm-state`, and **it was persistent**. The running instance was deleted outright and the VM restarted; the same PVC and the same underlying `PersistentVolume` came back.

`HyperConverged.spec.vmStateStorageClass` is the field whose own description is *"the storage class to use for the PVCs created to preserve VM state, like TPM"*. It was **empty** on ROVS. It did not need setting. KubeVirt used the default virtualization storage class on its own.
<!-- ev: vtpm-persistent -->

That matters because [48 -- Migrate running VM disks between storage classes on ROVS](48-storage-migration.md) tells you not to edit the HyperConverged CR on ROVS, since it belongs to the add-on and your edits get reverted. An empty `vmStateStorageClass` does not mean persistent vTPM needs that edit. **Persistent vTPM needs no edit.**

## A BitLocker VM migrated end to end

Red Hat's MTV 2.12 documentation says *"You can migrate Linux VMs encrypted with Linux Unified Key Setup (LUKS) and Windows VMs encrypted with BitLocker."* **On ROVS it worked.** Both halves of the [two-keys](#the-key-in-the-plan-and-the-key-at-boot-are-two-different-keys) problem showed up as described above.

A Windows Server 2025 VM was built in vSphere with EFI, Secure Boot and a virtual TPM. BitLocker was enabled on `C:` with a TPM protector plus a recovery password. It was then cold migrated to ROVS with the recovery password supplied in the plan.

**What worked.** `virt-v2v` opened the BitLocker volume, mounted Windows, installed the VirtIO drivers and copied the disk:

```
list_filesystems: adding "/dev/mapper/cryptsda3", "ntfs"
BitLocker
check_filesystem: /dev/mapper/cryptsda3 matched Windows root
```

**What MTV set up.** The target `VirtualMachine` came out with persistent vTPM and Secure Boot already configured. You do not have to add them:

```yaml
devices:
  tpm: { persistent: true }
firmware:
  bootloader:
    efi: { secureBoot: true }
```

**What still needed a human.** Windows booted straight to the recovery prompt, and said why:

![The BitLocker recovery screen on the migrated VM's console. It reads "Enter the recovery key for this drive", then "BitLocker needs your recovery key to unlock your drive because Secure Boot policy has unexpectedly changed." A Recovery key ID and a Details line beginning 7_1_80000001 are shown.](images/37/bitlocker-recovery-prompt.jpg)

`Secure Boot policy has unexpectedly changed` is **PCR 7**. The `Details` line starts `7_1_`, naming the register. vSphere and ROVS present different Secure Boot keys, so the measurement Windows sealed against no longer matches and the TPM will not release the key.

Typing the 48-digit recovery password at the console unlocked the drive, and Windows Server 2025 came up normally:

![The migrated VM's console showing the Windows lock screen with an unlocked padlock icon, the time 17:03 and "Monday 21 September". Windows has booted normally after the recovery key was accepted.](images/37/bitlocker-unlocked-lockscreen.jpg)

The recovery key was typed twice. MTV reboots the guest once after conversion to finish the driver setup, and that reboot brought the prompt back, so the first entry looked as if it had not worked. It had. After the second entry Windows re-sealed the key against the ROVS platform: a later `virtctl restart` booted straight to the lock screen with no prompt at all. **The recovery key was a one-off cost per VM, not a permanent one.**

This was shipped MTV, not a test build. All eight images came from `registry.redhat.io/migration-toolkit-virtualization/`, CSV `mtv-operator.v2.12.8`, installed through OLM.
<!-- ev: bitlocker-e2e -->

## Set spec.type in a hand-written plan

A hand-written plan ignores the LUKS passphrase unless it sets `spec.type`.

Three attempts failed at conversion with `virt-v2v: could not read key from user`, even though the plan named a valid LUKS secret. The conversion pod had no key mounted at all.

**The cause was one missing line.** The plan set only the deprecated `warm` boolean:

```yaml
spec:
  warm: false          # not enough -- the LUKS secret is never copied
  vms:
  - id: vm-4010
    name: rovs-ch37-win
    luks:
      name: my-luks-secret
```

The `Plan` CRD says of `spec.type`: *"Migration type. e.g. `cold`, `warm`, `live`, `conversion`. Supersedes the `warm` boolean if set."* With `type` empty, the controller never reaches the branch that copies the LUKS secret into the target namespace. **Adding the line fixed it:**

```yaml
spec:
  type: cold           # <-- required
  vms:
  - id: vm-4010
    name: rovs-ch37-win
    luks:
      name: my-luks-secret
```

Nothing else about the secret mattered. The same secret, the same key name inside it, the same labels and no owner reference all worked once `type: cold` was present.

There is no error message for this. The plan reports `Ready`, the migration starts, and the only way to tell is that the controller never logs `Conversion secret created` for your plan:

```bash
oc logs -n openshift-mtv deploy/forklift-controller -c main | grep "Conversion secret created"
```

The MTV console always sets `type`, so a plan built in the web console does not hit this. It only affects hand-written YAML.

The plan reported success while this was failing. Throughout, the VM's phase read `Completed` while the pipeline sat at `ImageConversion` and the conversion pod was in `Error`. This is the same pattern as in [48 -- Migrate running VM disks between storage classes on ROVS](48-storage-migration.md): **do not read the phase as evidence.** Check for the target `VirtualMachine` and PVC, and read the conversion pod's log.
<!-- ev: luks-spec-type -->

## Tune performance and concurrency

### Where the throughput comes from

- Both ends need fast storage and fast networking. Aim for at least **10 GbE** between VMware and the cluster so that reception rate matches ESXi datastore read rate.
- IBM's observed transfer rates were **200-325 MiB/s per ESXi host `vmnic`**. Use that as your planning figure, not a theoretical line rate.
- Set ESXi **BIOS profiles and host power management to High Performance**. IBM measured a 15 MiB increase in average datastore read rate when transferring more than 10 VMs.

### Concurrency

The controlling variable is **`MAX_VM_INFLIGHT`**, the maximum simultaneous VM transfers per ESXi host. **The default is 20.**

| Migration type | What `MAX_VM_INFLIGHT` limits |
|---|---|
| Cold | Number of **VMs** per ESXi host migrating concurrently |
| Warm | Number of **disks** per ESXi host migrating simultaneously |

Table: What MAX_VM_INFLIGHT limits for each migration type

The parallelism is worth having:

- Migrating **10 VMs concurrently from one host is three times faster** than sequentially.
- Migrating **80 VMs across 8 ESXi hosts is four times faster** than through a single host. Spread the source VMs evenly across hosts before you start.

More than 10 concurrent VMs from one host needs `maxMemory` raised to 1 GB on that host, as the ESXi host configuration part of "Source VM and ESXi host requirements" says.

### Warm migration tuning

| Lever | Guidance |
|---|---|
| Parallel disk transfers | Keep at or under **200 disks**. That is IBM's threshold, and it counts *disks*, not VMs. Beyond 200 parallel disks, transfer speeds drop by about **25%**. IBM tested as far as 400 parallel disks (200 VMs × 2 disks each), which is how far the measurement goes, not where the limit sits. |
| Cutover timing | To minimise total warm-migration time and ensure only **one precopy per VM**, set the cutover to occur **immediately** after the plan starts. |
| `controller_precopy_interval` | Default **60 minutes**. If there is a long gap between plan start and cutover, raise it to **120-240 minutes** to cut the number of snapshots and delta transfers. |
| High-churn VMs | For VMs changing **100 GB+ between snapshots**, *reduce* the precopy interval at least **24 hours before** the scheduled cutover. |

Table: Warm migration tuning levers

### Large disks (1 TB and above)

- Give the migration the cluster to itself. No other heavy network or storage activity concurrently.
- For a large single-disk VM where some downtime is acceptable, **choose cold over warm**. Warm migration's snapshot overhead works against you when snapshots are large.
- For large database disks with continuous writes where snapshots are impractical, use the **database vendor's own replication** rather than MTV.

### AIO buffering

Asynchronous I/O buffering changes the NBD transport's NFC parameters and can raise cold-migration performance. It is **cold migration only**. Disable it before starting any warm migration.

### Where to set these

Adjust MTV parameters either in the **`ForkliftController`** custom resource or in the **Settings** section of the MTV **Overview** page. The console exposes:

- Maximum concurrent VM migrations (default 20)
- Controller main container CPU limit
- Controller main container memory limit
- Controller inventory container memory limit
- Precopy interval (minutes)
- Snapshot polling interval

See [Configuring the MTV Operator](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/2.12/html/planning_your_migration_to_red_hat_openshift_virtualization/assembly_installing-mtv-operator_mtv).

## Troubleshooting

IBM publishes a dedicated MTV troubleshooting topic. The authoritative detail lives at [Troubleshooting MTV migrations from VMware vSphere](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-troubleshooting-mtv-migration).

| Symptom | Cause | Fix |
|---|---|---|
| **Warm import retry limit reached** | MTV created more than **28 CBT snapshots** for the VM | Delete older CBT snapshots to get under 28; increase `controller_precopy_interval` to reduce churn; restart the plan |
| **Unable to resize the disk image to the required size** | `ext4` on block storage exceeds CDI's default **10% filesystem overhead**, leaving no room for the root partition | Edit the `ForkliftController` CR and raise `controller_filesystem_overhead` to more than `0.10` (for example `0.15`), then rerun |
| **Plan fails immediately after creation** | VDDK image pull denied; the validator pod cannot authenticate to the internal registry | `oc adm policy add-cluster-role-to-user registry-viewer system:serviceaccount:<target-namespace>:default` |
| **Plan fails during initialize phase** | The importer pod cannot resolve **ESXi hostnames** (port 902 connections) | Add a DNS forwarding zone for the vCenter/ESXi domain pointing at your domain controllers |
| **`virt-v2v`: filesystem mounted read only** | A Windows source VM was not shut down cleanly before OVA export; Fast Startup or hibernation left the filesystem dirty | Disable Fast Startup, run `powercfg /h off`, `shutdown /s /t 0`, re-export the OVA, retry |
| **Static IP not preserved: destination subnet mismatch** | The Layer 2 primary network's subnet differs from the source subnet | **Delete and re-create** the Layer 2 primary network with the correct subnet, then rerun. It cannot be patched in place. |
| **Static IP not preserved: VM got a free IP** | Source VM was powered off, or had no VMware guest agent | Delete the migrated VM, install VMware Tools / `open-vm-tools`, power the source on, retry |
| **Static IP not preserved: map points at a Layer 2 secondary network** | Layer 2 secondary networks do not support Preserve static IP | Create the Layer 2 secondary network **without IP address management (IPAM)**, `ipam: {mode: Disabled}`, and configure the address manually inside the guest. Both halves are required; leaving IPAM on will fight your manual address. |
| **Static IP not preserved: map points at localnet or VMNetwork** | Localnet networks do not support Preserve static IP | Use manual IP configuration |

Table: MTV migration failures, causes and fixes

### DNS forwarding for ESXi hosts

Patch the DNS operator with a forwarding zone for your vCenter domain:

```yaml
servers:
- forwardPlugin:
    policy: Random
    upstreams:
    - <domain-controller-ip-1>
    - <domain-controller-ip-2>
  name: vcs-resolver
  zones:
  - vcs.example.com
```

Apply it, then restart CoreDNS, then check the log. Do not trust the rollout alone. Patching `dns.operator/default` makes the operator roll the `dns-default` daemonset, and `oc rollout status` reported success **before** the new `Corefile` was actually loaded. The patch was in the ConfigMap, the rollout said it was complete, and resolution still failed.
<!-- ev: dns-corefile -->

Check the CoreDNS log for the zone, and restart the daemonset if it is not there:

```bash
# The zone must appear alongside .:5353 in the startup lines
oc logs -n openshift-dns ds/dns-default -c dns | grep 5353

# If it is missing:
oc rollout restart ds/dns-default -n openshift-dns
oc rollout status  ds/dns-default -n openshift-dns
```

Then prove it from a pod, not from your workstation. Your workstation can resolve these names by a route the cluster does not have:

```bash
oc run dnscheck --image=registry.access.redhat.com/ubi9/ubi-minimal:latest --restart=Never \
  --command -- sleep 600
oc exec dnscheck -- getent hosts esx000.vcs.example.com
```

### Once the VM is on the cluster

The moment a migrated VM exists as a `VirtualMachine` object, its problems stop being MTV problems and become ROVS problems. IBM's platform troubleshooting topics cover them:

| Symptom after migration | IBM topic |
|---|---|
| VM will not start | [`ts-virt-vm-fails-to-start`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vm-fails-to-start) |
| VM starts but has no network | [`ts-virt-vm-cannot-access-network`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vm-cannot-access-network) |
| VM disks never provision | [`ts-virt-vm-disks-fail-to-provision`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vm-disks-fail-to-provision) |
| PVCs stuck in `Pending` | [`ts-virt-pvcs-pending`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-pvcs-pending) |
| VM performance is worse than on vSphere | [`ts-virt-vm-performance-is-poor`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vm-performance-is-poor) |
| Migrated VM cannot live migrate | [`ts-virt-live-migration-fails`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-live-migration-fails) |

Table: IBM troubleshooting topics for a migrated VM

See also [45 -- Troubleshoot ROVS VMs, networks and storage with IBM topics](45-troubleshooting.md), which maps the full set.

### Collecting logs

For MTV's own logs and custom-resource dumps, see Red Hat's [Collected logs and custom resource information](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/2.12/html/migrating_your_virtual_machines_to_red_hat_openshift_virtualization/assembly_troubleshooting-migration_mtv).

## Next steps

- **[26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md)**: securing migrated VMs, and why a secondary CUDN interface has no in-cluster filter on a ROVS cluster as delivered.
- **[41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md)**: confirming migrated VMs can actually be evacuated from a worker.
- **[43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md)**: protecting workloads once they are on the cluster.
- **[45 -- Troubleshoot ROVS VMs, networks and storage with IBM topics](45-troubleshooting.md)**: the full symptom-to-topic map.
- **[52 -- Build multi-NIC VM networks and VNF routers on ROVS](52-multi-network-vm-topologies.md)**: choosing a topology, with the static-IP constraint in mind.
