# Troubleshoot ROVS VMs, networks and storage with IBM topics
<!-- evidence: executed cluster=rovs-prod date=2026-10-19 -->
<!-- style: v1 -->

Find the IBM troubleshooting topic for a VM, network, storage or VPC problem on ROVS, and use the diagnostic commands that tell you which topic applies.

IBM publishes **13 dedicated troubleshooting topics** for OpenShift Virtualization on IBM Cloud. Those are the authority on the mechanics: they are versioned with the product, they are what IBM support will refer to, and they cover most symptoms on this page. **This page does not duplicate them.** It adds how to work out *which* topic you need, translated into terms a VMware administrator already thinks in.

Use the map first. Go to the IBM topic. Come back here for the reasoning if the topic does not fit.

The diagnostic commands on this page are read-only. The VM start, PVC and DataVolume failures were made on purpose in a scratch namespace.
<!-- ev: ts-commands-run -->

Where a command only says something useful when something is broken, this page shows the healthy output so you can recognise the difference. A block that shows a `$` prompt and the command's output is a verbatim capture. A table or a sentence with no command is a summary of several runs.
<!-- ev: ts-not-reproduced -->

**Live migration on ROVS is same-zone only.** This is IBM-documented behaviour; [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md#same-zone-only) has the detail.
<!-- ev: ts-evidence-labels -->

![Diagram: the localnet chain from VPC subnet to VM vNIC, with two pairs of values that must agree: the VLAN ID, and the bridge-mapping name with the CUDN physicalNetworkName.](images/45/localnet-chain-agreement.drawio.svg)

[Download the diagram](images/45/localnet-chain-agreement.drawio.svg) to edit it in draw.io.

The diagram shows the chain in Cause 2 in two rows. In the VPC, the VPC subnet leads to the VNI, then to the VLAN attachment. The VLAN attachment connects to the bare metal worker, where the carrier VNI on `eth1` leads to the pre-configured OVS bridge, the bridge mapping, the CUDN and the VM vNIC. A dashed line marked A joins the VLAN attachment to the CUDN: the VLAN ID on the attachment and on the CUDN must be the same. The arrow marked B joins the bridge mapping to the CUDN: the bridge-mapping name and the CUDN `physicalNetworkName` must be the same.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **The add-on**: the `openshift-virtualization` add-on. It installs and manages the virtualisation, NMState and Node Maintenance operators.
- **IBM topic**: one of the IBM troubleshooting topics the symptom map links to. Most of their names start with `ts-virt-`.
- **VMI** (VirtualMachineInstance): the resource for a VM's running instance. A VM set to run that has no VMI is being prevented from starting.
- **virt-launcher pod**: the pod that runs a VM. It has a compute container, and the events for a failed start are on it.
- **PVC** (PersistentVolumeClaim) and **DataVolume**: the disk claim of a VM and the object that imports or clones data into it.
- **CUDN** (ClusterUserDefinedNetwork) and **NAD** (NetworkAttachmentDefinition): a CUDN creates a NAD in the namespaces it selects. A **localnet** CUDN connects VMs to a VPC subnet through a VNI and a VLAN attachment.
- **VNI** (virtual network interface): the VPC resource a VM's VPC address is bound to.
- **NNCP** (NodeNetworkConfigurationPolicy) and **NNCE** (NodeNetworkConfigurationEnactment): a policy, and its result on each node.
- **OVS** (Open vSwitch) and **OVN** (Open Virtual Network): the node-level network layers inspected in "OVN debugging".
- **ODF** (OpenShift Data Foundation), **Ceph** and **RBD**: the storage layer behind the ODF storage classes. **OSD** and **placement group** (PG) are Ceph terms used in the ODF failure modes.
- **KMS** (key management service): the service the CSI driver waits on for encrypted volumes.
- **HyperConverged**: the top-level resource that configures virtualisation.
- **MTV** (Migration Toolkit for Virtualization): the migration tooling the Migration row of the map refers to.

## Symptom to topic map

Start here. Find your symptom, follow the link, and fall back to the sections that follow the map only if IBM's topic does not resolve it. The VMware column is an approximate mapping for orientation, not an IBM statement.

### Platform and operators

| Symptom | Its VMware analogue | IBM topic |
|---|---|---|
| The virtualisation operator will not install | The hypervisor bundle fails to deploy | [`ts-virt-operator-install-fails`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-operator-install-fails) |
| The `HyperConverged` resource never becomes ready | vCenter comes up but no host is manageable | [`ts-virt-hyperconverged-deployment-fails`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-hyperconverged-deployment-fails) |
| ODF installation fails | vSAN will not claim disks or form a cluster | [`ts-virt-odf-installation-fails`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-odf-installation-fails) |

Table: Platform and operator symptoms and their IBM topics

### On ROVS, the first two are IBM's to fix

The `openshift-virtualization` add-on installs and manages the virtualisation, NMState and Node Maintenance operators. You do not install them, and OperatorHub installs of them are blocked. If one of these fails, it is IBM's to fix. The [Collect the add-on diagnostics](#collect-the-add-on-diagnostics) section lists what to gather. These two topics are most useful on a standard cluster with a manual install.

### Networking

| Symptom | Its VMware analogue | IBM topic |
|---|---|---|
| Localnet UDN does not work at all | The distributed port group exists but carries no traffic | [`ts-virt-localnet-udn-not-working`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-localnet-udn-not-working) |
| A VNI attachment fails | Adding an uplink to a vSwitch is rejected | [`ts-virt-vni-attachment-fails`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vni-attachment-fails) |
| VNI attached, VMs still cannot talk | VLAN mismatch between port group and physical trunk | [`ts-virt-vni-vms-cannot-communicate`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vni-vms-cannot-communicate) |
| VM starts but has no network | vNIC connected to the wrong port group, or not connected at boot | [`ts-virt-vm-cannot-access-network`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vm-cannot-access-network) |

Table: Networking symptoms and their IBM topics

### Virtual machines

| Symptom | Its VMware analogue | IBM topic |
|---|---|---|
| VM will not reach a running state | Power-on fails with an insufficient-resources or incompatible-hardware error | [`ts-virt-vm-fails-to-start`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vm-fails-to-start) |
| VM runs, but slowly | CPU ready time, storage latency, host contention | [`ts-virt-vm-performance-is-poor`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vm-performance-is-poor) |
| Live migration fails | vMotion fails validation | [`ts-virt-live-migration-fails`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-live-migration-fails) |
| Live migration is slow | vMotion stunning for far longer than expected | [`ts-virt-live-migration-is-slow`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-live-migration-is-slow) |

Table: Virtual machine symptoms and their IBM topics

### Storage

| Symptom | Its VMware analogue | IBM topic |
|---|---|---|
| VM disks never provision | VMDK creation fails on the datastore | [`ts-virt-vm-disks-fail-to-provision`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vm-disks-fail-to-provision) |
| PVCs stuck in `Pending` | Datastore not presented to the host | [`ts-virt-pvcs-pending`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-pvcs-pending) |

Table: Storage symptoms and their IBM topics

### Migration

| Symptom | IBM topic |
|---|---|
| Any MTV migration failure: CBT snapshot limits, VDDK pull denied, ESXi DNS resolution, `virt-v2v` read-only filesystem, static IP not preserved | [Troubleshooting MTV migrations](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-troubleshooting-mtv-migration), summarised in [37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md#troubleshooting) |

Table: Migration symptoms and their IBM topic

## Three causes worth knowing before you start

IBM's topics converge on a small number of root causes. Each one produces several different-looking symptoms.

### Cause 1: the wrong storage class

A VM on an **RWO PVC** cannot live migrate. The PVC cannot mount on the destination while still attached to the source. That is a property of the PVC; either RBD class can produce one, and either can produce RWX Block.

Separately, and more commonly, the VM is on `ocs-storagecluster-ceph-rbd` with a perfectly good RWX Block PVC. That class has no `krbd:rxbounce` and IBM has not validated it for VM workloads, so it is the wrong class regardless of what its access mode says. **Do not diagnose this by access mode.** Check the class name, or query `kubevirt_ssp_vm_rbd_block_volume_without_rxbounce == 1`. Use **`ocs-storagecluster-ceph-rbd-virtualization`** on every VM disk. See [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#how-to-audit-for-it) and [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md).

### Cause 2: a VLAN or name mismatch in the localnet chain

The chain is: VPC subnet → VNI → VLAN attachment → carrier VNI on `eth1` → pre-configured OVS bridge → bridge mapping → CUDN `physicalNetworkName` → VM vNIC. Three values must agree across it: the VLAN ID on the attachment and on the CUDN, and the bridge-mapping name and the CUDN's `physicalNetworkName`. A mismatch anywhere produces "VM has an IP but no connectivity", which looks like a dozen different problems. Read the real values off the cluster rather than trusting any document, including this one.

### Cause 3: a zone mismatch

VNIs, subnets and workers are all zonal. A VNI whose subnet is in a different zone from the worker cannot attach. A VM using a localnet VNI cannot live migrate to another zone at all: **live migration on ROVS is same-zone only**. That last part is IBM-documented ([ROVS limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations); [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md#same-zone-only)). The symptoms are an attachment that is refused, or a migration that validates and then fails.

## VM not starting

When a VM fails to start, work through the layers from top to bottom: VM resource, VMI resource, virt-launcher pod, events.

### Step 1: Check VM and VMI status

```bash
# Check the VM status
oc get vm my-vm

# Check if a VMI exists (it should if the VM is supposed to be running)
oc get vmi my-vm
```

If the VM shows `runStrategy: Always` but no VMI exists, something is preventing it from starting.

### Step 2: Check events

```bash
# The VM's own status line often names the cause
oc get vm my-vm

# The pod events carry the detail
oc describe pod -l vm.kubevirt.io/name=my-vm
```

On the cluster used, the events sat on the **pod**, not on the VM: `oc describe vm` showed only `SuccessfulCreate`. Two failures were made on purpose on the lab production cluster:

```
$ oc get vm
NAME       STATUS               READY
badimage   ImagePullBackOff     False
toobig     ErrorUnschedulable   False
```

`oc describe pod` on the `toobig` launcher pod gave `FailedScheduling` with `0/3 nodes are available: 3 Insufficient memory`. On `badimage` it gave `ErrImagePull`, then `ImagePullBackOff`. The VM `Status` column and the `PodScheduled` condition in `oc describe vm` named the same two causes in shorter form.
<!-- ev: failure-cases-19-oct -->

Common event messages and their meanings:

| Event message | Likely cause | Fix |
|---|---|---|
| `FailedScheduling` | No node has enough CPU/memory | Free up resources or add nodes |
| `ProvisioningFailed` (on the PVC) | The named storage class does not exist: `storageclass.storage.k8s.io "..." not found` | Check the class name with `oc get sc` |
| `ErrImagePull` / `ImagePullBackOff` | Container image not found or registry auth failed | Check image URL and pull secrets |
| `ErrImportFailed` (on the PVC) | The import source cannot be reached | Check the DataVolume source URL; the importer log has the error |

Table: Common VM start event messages, likely causes and fixes

`FailedCreate` and `DataVolumeNotReady` were not seen in these runs.

### Step 3: Check the virt-launcher pod

```bash
# Find the virt-launcher pod
oc get pods -l vm.kubevirt.io/name=my-vm

# Get detailed pod status
oc describe pod virt-launcher-my-vm-xxxxx

# Check pod logs
oc logs virt-launcher-my-vm-xxxxx -c compute
```

If the pod is in `Pending` state, check the pod events for scheduling failures. If it is in `CrashLoopBackOff`, the QEMU process is crashing: check the compute container logs.

Do not use `-l kubevirt.io/vm=` to find the pod. `kubevirt.io/vm` is not a label KubeVirt applies, so `oc get pods -l kubevirt.io/vm=my-vm` returns `No resources found` against a perfectly healthy running VM, and you are then troubleshooting a missing pod that is not missing. Against a running VM on a live 4.21 cluster, the output was captured verbatim:
<!-- ev: selector-label -->

```
$ oc get pods -l kubevirt.io/vm=scratch-w2c-vm-virt
No resources found in scratch-w2c-mig namespace.

$ oc get pods -l vm.kubevirt.io/name=scratch-w2c-vm-virt
NAME                                      READY   STATUS    RESTARTS   AGE
virt-launcher-scratch-w2c-vm-virt-mgmhn   2/2     Running   0          105s
```

Use `vm.kubevirt.io/name`. The same applies to PVCs, except worse: a disk from a `dataVolumeTemplate` carries **no** VM-name label at all, so read the claim names out of the VM object rather than selecting on one.

### Step 4: Check the DataVolume and PVC

```bash
# Check DataVolume status (should be Succeeded)
oc get dv

# Check PVC status (should be Bound)
oc get pvc

# If DV is stuck in ImportInProgress, check the importer pod
oc get pods | grep importer
oc logs importer-prime-<uid>
```

## Network connectivity

### Check interfaces inside the VM

If the VM is running but has no network connectivity, start by checking the network configuration inside the guest.

```bash
# Access the VM console
virtctl console my-vm

# Inside the VM:
ip a              # Check interfaces and IP addresses
ip route          # Check routing table
cat /etc/resolv.conf  # Check DNS configuration
```

### Check cloud-init logs

If the VM's network was configured via cloud-init and it did not work, check the cloud-init log:

```bash
# Inside the VM
cat /var/log/cloud-init-output.log
cat /var/log/cloud-init.log
```

Common cloud-init issues:

- YAML indentation errors in the cloud-init spec
- Wrong network interface name (cloud-init expected `eth0` but the VM has `enp1s0`)
- Missing `networkData` section when using a CUDN network

### Check the CUDN and NAD

```bash
# Verify the ClusterUserDefinedNetwork exists and is ready
oc get clusteruserdefinednetwork

# Check the auto-created NetworkAttachmentDefinition in your namespace
oc get net-attach-def -n my-namespace

# Describe the NAD to see its configuration
oc describe net-attach-def my-cudn-nad -n my-namespace
```

If the NAD does not exist in your namespace, check whether the CUDN's `namespaceSelector` matches your namespace labels.

### Check NNCP and NNCE status

If you are using localnet networking, the NodeNetworkConfigurationPolicy (NNCP) must be applied and the NodeNetworkConfigurationEnactment (NNCE) must be successful on each node.

The OVS bridge and bridge-mapping NNCPs are **pre-configured by the `openshift-virtualization` add-on**. On ROVS they are IBM's, not yours, and you are inspecting IBM's configuration. IBM's own troubleshooting topic names them `br-eth1` and `vpc-vlans`; confirm on your cluster rather than assuming. If one is failing to enact, it is not a policy to patch: the add-on reconciles the NNCP and will revert your edit.

```bash
# Check NNCP status -- read the real names off the cluster
oc get nncp

# Check per-node enactment status
oc get nnce

# If a node shows FailedToConfigure, describe the NNCE for details
oc describe nnce worker-node-1.br-eth1
```

Healthy output from a three-worker cluster. There is one NNCE per policy per node, so three workers and two policies give six rows. A **missing** row is as much a fault as a failing one:

```
$ oc get nncp
NAME        STATUS      REASON
br-eth1     Available   SuccessfullyConfigured
vpc-vlans   Available   SuccessfullyConfigured

$ oc get nnce
NAME                                STATUS      REASON
kube-...-rovspoo-00000167.br-eth1   Available   SuccessfullyConfigured
kube-...-rovspoo-00000167.vpc-vlans Available   SuccessfullyConfigured
kube-...-rovspoo-000002a1.br-eth1   Available   SuccessfullyConfigured
kube-...-rovspoo-000002a1.vpc-vlans Available   SuccessfullyConfigured
kube-...-rovspoo-0000039f.br-eth1   Available   SuccessfullyConfigured
kube-...-rovspoo-0000039f.vpc-vlans Available   SuccessfullyConfigured
```

`Available` / `SuccessfullyConfigured` on every row is the all-clear. This page shows the healthy case because making a `FailedToConfigure` would have meant breaking an IBM-managed policy on a shared cluster.

Then confirm the bridge-mapping name matches your CUDN's `physicalNetworkName`, the most common localnet fault:

```bash
oc debug node/<node-name> -- chroot /host \
  ovs-vsctl get Open_vSwitch . external_ids:ovn-bridge-mappings

oc get clusteruserdefinednetwork <cudn-name> \
  -o jsonpath='{.spec.network.localnet.physicalNetworkName}'
```

IBM's step-by-step version of this is [`ts-virt-localnet-udn-not-working`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-localnet-udn-not-working).

## OVN debugging

When network issues are not explained by the VM's configuration, you may need to inspect the OVN and OVS layer on the node.

### Access the node

```bash
# Start a debug shell on the relevant node
oc debug node/worker-node-1

# Inside the debug pod, chroot to the host filesystem
chroot /host
```

### Check the OVS configuration

```bash
# Show OVS bridges and ports
ovs-vsctl show

# Check bridge mappings (important for localnet CUDNs)
ovs-vsctl show | grep -A5 "Bridge br-"

# List all interfaces with their external IDs
ovs-vsctl --columns=name,external_ids list interface
```

### Check CUDN-related interfaces

```bash
# Look for CUDN interfaces on the bridge
ovs-vsctl --columns=name,external_ids list interface | grep udn
```

Grep for `udn`, not `cudn`. On the lab production cluster the interface and bridge-port names carried `cluster_udn_<name>` and `k8s.ovn.org/network=cluster_udn_<name>`, so `grep cudn` matched nothing on all three workers while `grep udn` matched 6 to 32 lines on each.

### Inspect the OVN northbound database

For deeper debugging, inspect the OVN logical network from inside the `ovnkube-node` pod:

```bash
# Find the ovnkube-node pod on the relevant node
oc get pods -n openshift-ovn-kubernetes -o wide | grep worker-node-1

# Run OVN northbound commands
oc exec -n openshift-ovn-kubernetes ovnkube-node-xxxxx -c ovnkube-controller -- \
  ovn-nbctl show

# List logical switches (one per namespace/network)
oc exec -n openshift-ovn-kubernetes ovnkube-node-xxxxx -c ovnkube-controller -- \
  ovn-nbctl ls-list

# List logical switch ports (one per VM interface)
oc exec -n openshift-ovn-kubernetes ovnkube-node-xxxxx -c ovnkube-controller -- \
  ovn-nbctl lsp-list <logical-switch-name>
```

### Check OVN flows

```bash
# Inside the debug node shell, dump OpenFlow rules
ovs-ofctl dump-flows br-int | head -50

# Check for drops
ovs-ofctl dump-flows br-int | grep "actions=drop"
```

## Storage problems

### PVC issues

```bash
# Check PVC status (should be Bound)
oc get pvc

# If PVC is Pending, describe it for the reason
oc describe pvc my-vm-disk

# Common reasons:
# - No matching StorageClass
# - Storage quota exceeded
# - ODF cluster unhealthy
```

### DataVolume import failures

```bash
# Check DataVolume status
oc get dv

# If stuck in ImportInProgress or errored, check the CDI importer pod
oc get pods | grep importer
oc describe pod importer-prime-<uid>
oc logs importer-prime-<uid>
```

The importer pod is named `importer-prime-<uid>`, so a name guess from the VM name finds nothing; use `grep importer`. With an unreachable source URL the DataVolume stayed in `ImportInProgress` and the importer pod went to `CrashLoopBackOff`. The DataVolume `Running` condition carried the error: `Unable to connect to http data source ... no such host`.

Common DataVolume import issues:

| Symptom | Cause | Fix |
|---|---|---|
| Importer pod in `ErrImagePull` | Source image URL wrong or unreachable | Verify the source URL and network access |
| Importer pod stuck in `ContainerCreating` | PVC not binding | Check StorageClass and ODF health |
| DataVolume in `Failed` | Insufficient storage space | Check ODF capacity with `ceph status` |

Table: Common DataVolume import issues, causes and fixes

### Four ODF failure modes IBM documents

These are documented in IBM's storage material and [`troubleshooting-odf-workloads`](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-troubleshooting-odf-workloads).

#### 1. A missing `exclusive-lock` image feature costs up to 7x write IOPS

If you create a custom StorageClass for VM disks, it must carry the full image feature set. IBM: *"The StorageClass must include RBD image features that are critical for workload performance"* ([ODF for VM workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads)):

```text
imageFeatures: layering,deep-flatten,exclusive-lock,object-map,fast-diff
mapOptions: krbd:rxbounce
```

`exclusive-lock` enables writeback caching and single-writer optimisations. IBM, verbatim: *"Without this on the StorageClass, write IOPS can be up to 7x worse"* ([troubleshooting ODF workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-troubleshooting-odf-workloads), last updated 21 July 2026). `mapOptions: krbd:rxbounce` fixes data corruption with the kernel RBD driver and **Windows** guests, and IBM says it must be set on all workload StorageClasses. Check an underperforming VM's class:

```bash
oc get sc <storage-class> -o jsonpath='{.parameters.imageFeatures}{"\n"}{.parameters.mapOptions}{"\n"}'
```

#### 2. A custom CephBlockPool without `targetSizeRatio` gets one placement group

IBM: "Without it, the pool receives 1 PG and all I/O is funneled through a single OSD." That is a whole-pool performance cliff that looks like generic slowness. Set `targetSizeRatio` (for example `0.1`) on any custom pool.

#### 3. Missing KMS secrets leave PVCs stuck in `ExternalProvisioning`

If you use encrypted volumes, the CSI driver waits on the key management service. Confirm both secrets exist:

```bash
oc get secret ibm-kp-secret ceph-csi-kms-token -n openshift-storage
```

`NotFound` here is only a fault if you are using encrypted volumes. On a cluster with no encrypted StorageClass, both secrets are legitimately absent:

```
Error from server (NotFound): secrets "ibm-kp-secret" not found
Error from server (NotFound): secrets "ceph-csi-kms-token" not found
```

That is the output from a healthy ROVS cluster that does not use KMS. Check this only when you have a PVC stuck in `ExternalProvisioning` **and** an encrypted class in play.

#### 4. A DataVolume clone into an encrypted StorageClass fails silently

IBM: *"If you are using an encrypted StorageClass for the root disk, the clone from the unencrypted golden image fails without visible events"* ([troubleshooting ODF workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-troubleshooting-odf-workloads)). The CSI logs carry `cannot create encrypted volume from unencrypted volume`; nothing surfaces as a Kubernetes event. IBM's guidance is to use a non-encrypted StorageClass for root disks cloned from golden images.

```bash
oc logs -n openshift-storage -l app=csi-rbdplugin-provisioner -c csi-rbdplugin \
  --tail=200 | grep -i encrypt
```

### ODF health

Start here, because this one command needs nothing installed and answers the question most of the time:

```bash
# Check Ceph cluster status
oc get cephcluster -n openshift-storage
```

The following output is verbatim from a healthy cluster. This is what "nothing is wrong with storage" looks like:
<!-- ev: storage-healthy -->

```
NAME                             DATADIRHOSTPATH   MONCOUNT   AGE   PHASE   MESSAGE                        HEALTH
ocs-storagecluster-cephcluster   /var/lib/rook     3          37d   Ready   Cluster created successfully   HEALTH_OK
```

`PHASE: Ready` and `HEALTH: HEALTH_OK` together are the all-clear. `HEALTH_WARN` with `Ready` is usually capacity or a single OSD; `HEALTH_ERR`, or a phase that is not `Ready`, is not something this chapter's checks can fix.

### The `ceph` CLI is not available by default

Almost every ODF troubleshooting guide reaches for `oc exec ... -l app=rook-ceph-tools -- ceph status`. **On a shared ROVS test cluster that pod was not deployed**, so the command substitution yielded an empty string and `oc exec` failed with a confusing argument error rather than "the toolbox is missing".
<!-- ev: ceph-toolbox -->

```
$ oc get pod -n openshift-storage -l app=rook-ceph-tools -o name
                                      # no output -- no such pod
$ oc get deploy -n openshift-storage | grep -i tool
                                      # no toolbox deployment either
$ oc get ocsinitialization -n openshift-storage -o jsonpath='{.items[0].spec.enableCephTools}'
                                      # unset
```

The switch is `spec.enableCephTools: true` on the **`StorageCluster`**, not on `OCSInitialization`: on ODF 4.21.11 the `OCSInitialization` field is rejected as unknown. On the lab production cluster the `StorageCluster` setting was changed and the toolbox ran afterwards, with the add-on still reporting `Addon Ready`; `ceph status` returned `HEALTH_OK` through it. That shows the setting is accepted. It does not show that every add-on update keeps it. **On ROVS, think before you do that**: the ODF configuration is part of what the `openshift-virtualization` add-on and the cluster build own, per the [note on which side of the line your problem is on](#know-which-side-of-the-line-your-problem-is-on). `ceph status`, `ceph osd tree` and `ceph df` need the toolbox.

The command itself, for a cluster where the toolbox *is* enabled:

```bash
TOOLS=$(oc get pod -n openshift-storage -l app=rook-ceph-tools -o name)
oc exec -n openshift-storage $TOOLS -- ceph status     # overall health
```

## IBM Cloud VPC issues

When VMs need to communicate with VPC resources (via localnet CUDNs with VNI/VLAN attachments), issues can arise at the VPC networking layer.

### Check Virtual Network Interface (VNI) status

```bash
# List all VNIs
ibmcloud is virtual-network-interfaces

# Get details of a specific VNI
ibmcloud is virtual-network-interface <vni-id>

# Check if the VNI is in "available" lifecycle state
```

### Check VNI attachments on the cluster

`ibmcloud is bare-metal-server-network-attachments` does not work here. That command addresses a bare metal server in **your** account. ROVS worker nodes are provisioned in IBM's account, so it has no valid target. Use `ibmcloud ks vni ls` instead.

```bash
# List all VNI attachments on the cluster
ibmcloud ks vni ls --cluster-id <cluster-id>

# Or scope it to one worker
ibmcloud ks vni ls --worker <worker-id>
```

The output shows the worker, the VNI ID and the VLAN ID actually in force. Compare that VLAN against the CUDN:

```bash
oc get clusteruserdefinednetwork <cudn-name> -o yaml | grep -A2 vlan
```

IBM's procedure for this is [`ts-virt-vni-vms-cannot-communicate`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vni-vms-cannot-communicate).

### Common VPC networking issues

| Symptom | Likely cause | Fix |
|---|---|---|
| VM cannot reach VPC subnet | VNI not attached or VLAN mismatch | `ibmcloud ks vni ls --cluster-id <id>`, compare against the CUDN's `vlan.access.id` |
| VNI attachment refused | The VNI's subnet is in a different zone from the worker, or the VNI already has a target | Check the VNI's zone and its `Target` field; see [`ts-virt-vni-attachment-fails`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vni-attachment-fails) |
| VM cannot reach the internet | No Public Gateway on the VPC subnet | Attach a Public Gateway to the subnet |
| VM cannot reach other VPC resources | Security group blocking traffic | Check security group rules on the VNI |
| Two VMs on the same worker reach each other despite security group rules | **Expected behaviour, not a fault.** Same-worker traffic can bypass VPC security controls | Put the workload on the **primary** network (default pod network or a `role: Primary` UDN) and use `NetworkPolicy`. `MultiNetworkPolicy` is off by default on ROVS, and nothing available as delivered filters a secondary CUDN interface. It worked once turned on, but IBM does not officially support turning it on. See [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs) |
| Floating IP not reachable | FIP not associated with the VNI | Associate the FIP with the correct VNI |
| Cannot change a VNI's security groups or floating IP | The VNI is a **floating** (cluster-scoped) attachment; these are immutable in place | `ibmcloud ks vni detach`, change it, then attach again |
| Reserved IP conflict | IP already in use | Release and re-reserve the IP |
| VM cannot live migrate to another zone | **Live migration on ROVS is same-zone only**, IBM-documented and *not measured here* (the test cluster is single-zone; see [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md#same-zone-only)), and VNIs cannot float between zones | No supported fix. Plan one VM subnet per zone and keep VM pairs in a zone. Confirm the limit on your own multi-zone cluster before you design maintenance around it. |

Table: Common VPC networking symptoms, likely causes and fixes

```bash
# Check security group rules
ibmcloud is security-group-rules <sg-id>

# Check subnet details (Public Gateway, routing table)
ibmcloud is subnet <subnet-id>
```

## Quick reference: diagnostic commands

```bash
# VM layer
oc get vm                              # All VMs
oc get vmi                             # Running VM instances
oc describe vm my-vm                   # VM details and events

# Pod layer
oc get pods -l vm.kubevirt.io/name=my-vm  # virt-launcher pod
oc describe pod virt-launcher-...      # Pod details and events
oc logs virt-launcher-... -c compute   # QEMU/hypervisor logs

# Network layer
oc get clusteruserdefinednetwork        # Cluster-scoped network definitions
oc get net-attach-def -n my-namespace             # Namespace network attachments
oc get nncp                            # Node network policies
oc get nnce                            # Per-node network enactments

# Storage layer
oc get pvc                             # Persistent volume claims
oc get dv                              # DataVolumes
oc get cephcluster -n openshift-storage  # ODF health

# Operator layer
oc get pods -n openshift-cnv           # OpenShift Virtualization pods
oc logs -n openshift-cnv virt-handler-...   # Node-level VM manager
oc logs -n openshift-cnv virt-controller-... # Cluster-level VM scheduler

# VPC layer (ROVS: ks, not is)
ibmcloud ks vni ls --cluster-id <cluster-id>   # VNI attachments and their VLANs
ibmcloud ks workers --cluster <cluster>        # Worker IDs, zones and state
```

## Collect the add-on diagnostics

When the problem looks like the virtualisation platform itself rather than your workload, these are the ROVS-specific resources to collect.

```bash
# The HyperConverged CR -- top-level virtualisation configuration
oc get hyperconverged -n openshift-cnv -o yaml

# IBM's parent operator CR, which drives the whole add-on
oc get ibmopenshiftvirtualizations.openshiftvirt.ibm.io \
  -n ibm-openshift-virt-operator -o yaml

# The mirrored catalogue the add-on installs from
oc get catalogsource custom-redhat-operators-openshiftvirt \
  -n openshift-marketplace -o yaml

# Add-on state from the cluster side
ibmcloud ks cluster addon get --addon openshift-virtualization --cluster <cluster>

# The three add-on-managed operators
oc get csv -n openshift-cnv
oc get pods -n openshift-nmstate
oc get csv -n openshift-operators | grep -i node-maintenance
```

What each command returns on a healthy cluster:
<!-- ev: healthy-cluster-run -->

```
$ oc get csv -n openshift-cnv
kubevirt-hyperconverged-operator.v4.21.16   OpenShift Virtualization      4.21.16   Succeeded
node-maintenance-operator.v5.6.1            Node Maintenance Operator     5.6.1     Succeeded
openshift-pipelines-operator-rh.v1.23.2     Red Hat OpenShift Pipelines   1.23.2    Succeeded

$ oc get ibmopenshiftvirtualizations.openshiftvirt.ibm.io -n ibm-openshift-virt-operator
NAME                              AGE
ibmopenshiftvirtualization-auto   37d

$ oc get catalogsource custom-redhat-operators-openshiftvirt -n openshift-marketplace
NAME                                    DISPLAY   TYPE   PUBLISHER   AGE
custom-redhat-operators-openshiftvirt   ...       grpc               37d

$ oc get pods -n openshift-nmstate
nmstate-console-plugin-...   1/1   Running
nmstate-handler-gxkt9        1/1   Running      # one handler per worker
nmstate-handler-k9xrr        1/1   Running
nmstate-handler-mk7w2        1/1   Running
```

Two things to know before you read your own output. The **Node Maintenance CSV appears in both `openshift-cnv` and `openshift-operators`**. It is the same operator seen through two namespaces, not two installs. And **anything in `openshift-cnv` that is not one of the three add-on-managed operators was installed by someone**: OperatorHub does not enforce OVE entitlement, so an unexpected `Succeeded` row there is worth asking about rather than ignoring.

### There is no Machine API on a ROVS cluster

Know this before you follow a generic OpenShift troubleshooting guide down a dead end. `machineset`, `machine` and `machinehealthcheck` are **not served resource types** here. Worker lifecycle belongs to IBM and is driven through `ibmcloud ks`, not through the Machine API:

```
$ oc get machineset -A
error: the server doesn't have a resource type "machineset"
$ oc get machinehealthcheck -A
error: the server doesn't have a resource type "machinehealthcheck"
```

`oc get nodes` returns workers only, for the same reason: there are no control plane nodes for you to see. Use `ibmcloud ks workers --cluster <cluster>` for worker state and `ibmcloud ks worker replace` / `reload` for their lifecycle.

### Know which side of the line your problem is on

The **add-on owns** OpenShift Virtualization, NMState and Node Maintenance, the pre-configured NNCPs and OVS bridge, and the ODF configuration chosen at cluster creation. If any of those is broken, collect the output from the add-on diagnostics. Do not patch them, because the add-on reconciles them back.

**You own** everything else: CUDNs, VNI attachments, VM definitions, storage classes you created, MTV, OADP, Kasten, and every workload. Those are yours to fix.

## What to gather when a fault is not covered here

These conditions are outside what this chapter's checks can fix:

- A **pre-configured NNCP** is not enacting on one or more nodes.
- The **`openshift-virtualization` add-on** reports a failed or degraded state.
- The **HyperConverged** CR will not reconcile and you have changed nothing.
- **ODF** is unhealthy in a way that is not capacity or a known disk failure, particularly if Ceph is blocking I/O on placement groups, which presents as VMs **hanging** rather than failing over.
- A **VNI attachment** is refused with correct zone, VLAN and target, per [`ts-virt-vni-attachment-fails`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vni-attachment-fails).

Gather the output from the add-on diagnostics section, the relevant `oc describe` output, and the IBM topic you already worked through.

## Next steps

- [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md): plan cluster and add-on updates.

## Where these come from

- IBM: the 13 troubleshooting topics linked in the [symptom to topic map](#symptom-to-topic-map).
- IBM: [Troubleshooting MTV migrations](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-troubleshooting-mtv-migration).
- IBM: [Troubleshooting ODF workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-troubleshooting-odf-workloads), last updated 21 July 2026, for the four ODF failure modes.
- IBM: [ODF for VM workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads), for the required RBD image features.
