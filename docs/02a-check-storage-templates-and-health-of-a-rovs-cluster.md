# Check storage, templates and health of a ROVS cluster
<!-- evidence: executed cluster=rovs-prod date=2026-09-18 -->
<!-- style: v1 -->

Open the Virtualization console, check ODF storage and StorageClasses, list templates and DataSources, then run one health check for VM workloads.

By the end of this tutorial you can navigate the Virtualization console, inspect storage, list the templates and boot images, and confirm the cluster is ready for VM workloads. The commands only read, except that Step 1 creates a ServiceMonitor.
<!-- ev: oc-output-captured -->
<!-- ev: oc-commands-rerun -->

![Diagram: The Virtualization console, the ODF storage on the local NVMe of the bare metal workers, and the templates and DataSources that the Virtualization console lists.](images/02/cluster-storage-and-templates.drawio.svg)

[Download the diagram](images/02/cluster-storage-and-templates.drawio.svg) to edit it in draw.io.

Bold labels are the parts of the ROVS cluster this tutorial checks. The numbers match the steps named in each item.

1. The Virtualization console is the section of the OpenShift console that lists VMs, templates and DataSources (Step 1).
2. ODF is the storage on the local NVMe in the workers; its StorageClasses are listed in Steps 2 and 3.
3. The templates, instance types and DataSources are what you create VMs from (Step 4).

## Terms used in this tutorial

- **ROVS**: the abbreviation for OpenShift Virtualization Service. A ROVS cluster is the kind of cluster this tutorial explores.
- **Add-on**: the `openshift-virtualization` add-on, which installs and manages three operators on a ROVS cluster.
- **ODF**: OpenShift Data Foundation, storage on the local NVMe in your bare metal workers.
- **StorageClass**: a type of storage available in the cluster.
- **PVC**: a PersistentVolumeClaim, listed in the console under **Storage** > **PersistentVolumeClaims**.
- **Instance type**: a resource profile for a VM, in the style of a t-shirt size.
- **DataSource**: a reference to a bootable disk image.

## Before you begin

Have the following:

- A ROVS cluster in state **Normal** with master status **Ready**, checked in [02 -- Check the nodes and operators of a ROVS cluster](02-exploring-your-cluster.md).
- The `oc` CLI logged in to the cluster, as in Step 2 of that tutorial.

## Step 1: Explore the Virtualization console tab {#exploring-the-virtualization-console-tab}

Once OpenShift Virtualization is installed, a **Virtualization** section appears in the left-hand navigation of the OpenShift console. Roughly equivalent to the vSphere VMs & Templates view (an approximate mapping for orientation, not an IBM statement).

Navigate to **Virtualization** in the console. You will find:

- **Overview**: a dashboard showing the overall health of the virtualisation stack: number of VMs, running/stopped status, alerts, and resource utilisation. Roughly equivalent to the vCenter Summary tab (an approximate mapping for orientation, not an IBM statement).
- **Catalog**: pre-built VM templates and boot sources. This is where you go to create new VMs from templates. Roughly equivalent to deploying from a vCenter template library (an approximate mapping for orientation, not an IBM statement). Step 9 lists the templates from the CLI.
- **VirtualMachines**: lists all VMs in the current namespace (or all namespaces if you have permission). From here you can start, stop, migrate, and console into VMs.
- **Templates**: VM templates that define default configurations. You can customise existing templates or create your own.

The section also lists **InstanceTypes**, **Bootable volumes**, **MigrationPolicies** and **Checkups**.
<!-- ev: console-click-through -->

### The Overview counters read zero with a VM running

!!! warning "The Overview counters read zero with a VM running"
    With one VM running, the Virtualization **Overview** tab reported **0 VirtualMachines**, and vCPU usage, Memory and Storage each showed **No data available**.

    ![The Virtualization Overview tab with Project set to All Projects. Four cards read 0 VirtualMachines, 0 vCPU usage, 0 Memory and 0 Storage, and each card says "No data available" underneath.](images/02/virtualization-overview-no-metrics.jpg)

    The cluster did not agree. `oc get vm -A` returned one VM, `Running`, and the console's own **VirtualMachines** list page found it:

    ![The console's VirtualMachines list. The Summary reads "Virtual Machines (1)" with 1 Running, and the table lists ch37-src-1 in namespace ch37-migration, Running, condition LiveMigratable=True. The Usage card beside it still reads CPU 0 m, Memory 0 B and Storage 0 B.](images/02/virtualmachines-list.jpg)

    The split is between the two data sources. The list page reads the Kubernetes API and is correct. The Overview cards and the Usage panel read Prometheus, and they returned nothing.
    <!-- ev: overview-counters-zero -->

    Use the VirtualMachines list, not the Overview, to answer "what is running".

### The KubeVirt ServiceMonitor was missing

Nothing scraped the service that publishes VM metrics. The service was there and healthy -- `kubevirt-prometheus-metrics` in `openshift-cnv`, labelled `prometheus.kubevirt.io: "true"`, with eleven endpoints behind it. What was absent was any `ServiceMonitor` that selects it.

`openshift-cnv` held six ServiceMonitors, for CDI, the network addons operator, SSP, the template validator and the two HyperConverged operator services. Not one of them selected `prometheus.kubevirt.io: "true"`, and no ServiceMonitor anywhere else on the cluster did either. So virt-handler and virt-controller published VM metrics that no one collected.

User workload monitoring, the obvious suspect, was not the cause. The `openshift-cnv` namespace was already labelled `openshift.io/cluster-monitoring=true` and nine of its targets were being scraped and healthy. Only the KubeVirt one was missing.

Supplying this ServiceMonitor took the cluster from no VM-level metrics to 72 `kubevirt_vm*` metric names and 332 series, within one scrape interval, with eleven targets reporting `up`.

```yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: kubevirt-prometheus-metrics
  namespace: openshift-cnv
spec:
  selector:
    matchLabels:
      prometheus.kubevirt.io: "true"
  namespaceSelector:
    matchNames:
    - openshift-cnv
  endpoints:
  - port: metrics
    scheme: https
    honorLabels: true
    tlsConfig:
      insecureSkipVerify: true
```

With one VM running, `kubevirt_vm_info` then named it correctly:

```
kubevirt_vm_info{namespace="metrics-check", name="metrics-vm", status="running"}
```
<!-- ev: servicemonitor-supplied -->

In 4.21, `kubevirt_number_of_vms` does not exist. That name appears in older material and returned nothing. Use `kubevirt_vm_info` to count VMs, and `kubevirt_vmi_cpu_usage_seconds_total` and friends for utilisation.

The ServiceMonitor created by hand stayed in place over the checks made: it was unchanged (`generation: 1`, no owner). The HyperConverged operator restarted and re-created its own ServiceMonitors in `openshift-cnv`, and it left this one alone. It later created two more of its own ServiceMonitors and again left this one alone. No add-on update happened in that time either.
<!-- ev: servicemonitor-persists -->

After any add-on update, check that this ServiceMonitor is still present.
<!-- ev: servicemonitor-after-update -->

With this ServiceMonitor in place, the **Overview** tab's VirtualMachines, vCPU usage and Storage cards showed figures, and the VirtualMachines count matched `oc get vm -A`. The **Memory** card still read 0 with **No data available**. The console asks Prometheus for `kubevirt_vmi_memory_used_bytes`, and no series of that name existed on the cluster. The series `kubevirt_vmi_memory_available_bytes` and `kubevirt_vmi_memory_usable_bytes` did exist.
<!-- ev: memory-card-empty -->

![The Virtualization Overview tab with Project set to All Projects. Four cards: 21 VirtualMachines with a four-day trend, 34 vCPU usage with a trend, Memory 0 with "No data available", and Storage 64.77 GiB with a trend.](images/02/virtualization-overview-memory-empty.jpg)

## Step 2: Check storage health

Storage on ROVS is a create-time choice: either **OpenShift Data Foundation (ODF)** on the local NVMe in your bare metal workers, or **File Storage for VPC**. At least one was chosen when the cluster was ordered, and the choice cannot be changed afterwards. Confirm which one you have before running the storage checks:

```bash
# Does this cluster have ODF?
oc get storagecluster -n openshift-storage 2>/dev/null || echo "No ODF on this cluster"

# What storage classes exist?
oc get sc
```

VPC Block Storage is not deployed on ROVS. If you are used to `ibmc-vpc-block-*` storage classes on a standard ROKS cluster, they are not present here.

### If your cluster uses ODF

Verify the Ceph backend is healthy.

```bash
# Check the StorageCluster status
oc get storagecluster -n openshift-storage
```

Output:

```
NAME                 AGE   PHASE   EXTERNAL   CREATED AT             VERSION
ocs-storagecluster   39d   Ready              2026-08-03T10:07:11Z   4.21.11
```

A healthy cluster shows PHASE `Ready`. Roughly equivalent to checking that your vSAN cluster or VMFS datastores are healthy (an approximate mapping for orientation, not an IBM statement).

```bash
# Get more detail on the storage cluster
oc describe storagecluster -n openshift-storage

# Check Ceph cluster health
oc get cephcluster -n openshift-storage
```

```
NAME                             DATADIRHOSTPATH   MONCOUNT   AGE   PHASE   MESSAGE                        HEALTH      EXTERNAL   FSID
ocs-storagecluster-cephcluster   /var/lib/rook     3          39d   Ready   Cluster created successfully   HEALTH_OK              8f9ea186-...
```

There is no `rook-ceph-tools` pod on ROVS, so there is no `ceph` CLI. ODF here is add-on managed and the toolbox is not deployed, so the `ceph status` / `ceph osd tree` commands you may know from a self-managed ODF cluster have nowhere to run. The `HEALTH` column of the `CephCluster` CR, and the Data Foundation pages in the console, are the health signal you have.

A healthy Ceph cluster shows `HEALTH_OK`. Common statuses, with approximate VMware mappings for orientation, not IBM statements:

| Ceph Status | Meaning | VMware Equivalent |
|---|---|---|
| `HEALTH_OK` | Everything is healthy | vSAN health: green |
| `HEALTH_WARN` | Non-critical issue (rebuilding, nearing capacity) | vSAN health: yellow |
| `HEALTH_ERR` | Critical issue requiring attention | vSAN health: red |

Table: Ceph health statuses

You can see the same view in the console under **Storage** > **Data Foundation**, where a healthy storage system reports a **Resiliency** of **Healthy**.

### If your cluster uses File Storage for VPC

File Storage for VPC is the alternative to ODF on ROVS. There is no `storagecluster` or `cephcluster` resource to check; verify instead that the file storage classes exist and that a test PVC binds.

```bash
oc get sc
oc get pvc -A
```

## Step 3: List the available StorageClasses

StorageClasses define types of storage available in the cluster. Roughly equivalent to VMware Storage Policies (SPBM) (an approximate mapping for orientation, not an IBM statement).

```bash
# List all StorageClasses
oc get sc
```

Output from an ODF-only cluster, four classes:

```
NAME                                         PROVISIONER                             RECLAIMPOLICY   VOLUMEBINDINGMODE      ALLOWVOLUMEEXPANSION   AGE
localblock                                   kubernetes.io/no-provisioner            Delete          WaitForFirstConsumer   false                  39d
ocs-storagecluster-ceph-rbd (default)        openshift-storage.rbd.csi.ceph.com      Delete          Immediate              true                   39d
ocs-storagecluster-ceph-rbd-virtualization   openshift-storage.rbd.csi.ceph.com      Delete          Immediate              true                   39d
ocs-storagecluster-cephfs                    openshift-storage.cephfs.csi.ceph.com   Delete          Immediate              true                   39d
```

### Your cluster may have more classes

That was four classes because the cluster had only ODF. With the `vpc-file-csi-driver` add-on also enabled, the same command returned 21 classes -- the four listed earlier plus seventeen `ibmc-vpc-file-*` ones. Nothing about ROVS fixes the number; it follows the add-ons you enabled.
<!-- ev: storageclass-counts -->

Do not treat any storage class list in this series, including this one, as the definitive set. Run `oc get sc` on your own cluster. And see [35 -- Use File Storage for VPC for VM disks on ROVS](103-use-file-storage-for-vpc-for-vm-disks.md#file-storage-for-vpc-the-alternative-to-odf) before you rely on the `ibmc-vpc-file-*` ones -- on one cluster they were present and could not provision a single volume until the cluster's trusted profile was fixed.

The VMware mappings in the last column are approximate mappings for orientation, not IBM statements.

| StorageClass | Type | Use Case | VMware Equivalent |
|---|---|---|---|
| `ocs-storagecluster-ceph-rbd-virtualization` | Block (RBD), RWX, tuned for VMs (`mapOptions: krbd:rxbounce`, `mounter: rbd`) | **The virt default -- use it for every VM disk.** | VMFS datastore with VM-tuned settings |
| `ocs-storagecluster-ceph-rbd` | Block (RBD), same access modes as above | Container workloads. **Not VM disks** -- its parameters carried neither `mapOptions` nor `mounter`, and IBM has not validated it for VM operations. It is *not* ReadWriteOnce and a VM on it *does* live migrate; that is not the reason to avoid it. See [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class). | Thick-provisioned VMDK on VMFS |
| `ocs-storagecluster-cephfs` | File (CephFS) | Shared storage, RWX file volumes | NFS datastore |
| `localblock` | Block, `no-provisioner`, `WaitForFirstConsumer` | **ODF's own plumbing.** It backs the OSD device set from the workers' local NVMe. Not for your workloads -- never name it in a PVC. | The vSAN disk group, not a datastore |

Table: StorageClasses on an ODF-only ROVS cluster

In the console, **Storage** > **StorageClasses** marks `ocs-storagecluster-ceph-rbd-virtualization` as the default for VirtualMachines. That is the `storageclass.kubevirt.io/is-default-virt-class` annotation, which is not the same as the cluster default (`storageclass.kubernetes.io/is-default-class`, on `ocs-storagecluster-ceph-rbd`). Two annotations, two classes.

```bash
# View details of a StorageClass
oc describe sc ocs-storagecluster-ceph-rbd-virtualization
```

Key parameters to note:

- **reclaimPolicy** -- What happens when a PVC is deleted. `Delete` removes the underlying data; `Retain` keeps it. Similar to choosing whether to delete a VMDK when removing a VM (an approximate mapping for orientation, not an IBM statement).
- **volumeBindingMode** -- `Immediate` creates storage right away; `WaitForFirstConsumer` waits until a pod is scheduled (useful for topology-aware placement).

## Step 4: List VM templates, instance types and DataSources

VM templates provide pre-configured VM definitions. Roughly equivalent to vCenter VM templates (an approximate mapping for orientation, not an IBM statement).

```bash
# List templates in the openshift namespace (common/global templates)
oc get templates -n openshift | grep -i vm

# List available DataSources (bootable disk images)
oc get datasources -n openshift-virtualization-os-images
```

The `grep -i vm` matches the description column ("Template for ... VM"), not the name -- which is why it also picks up the Windows templates. Drop the grep to see the S2I application templates that share the namespace.

The `openshift` namespace held 77 VM templates on one cluster and 127 on another, so the count varies. The templates fall in these families:
<!-- ev: template-counts -->

- Red Hat Enterprise Linux 7, 8 and 9 (desktop / server / highperformance, in four sizes)
- CentOS Stream 9
- Fedora
- Microsoft Windows 10, 11, 2016, 2019, 2022 and 2025 (requires your own licence and media)

### There is no Ubuntu template and no CentOS Stream 10 template

`oc get templates -n openshift | grep -i ubuntu` returned nothing. Red Hat ships templates only for the guests in the families listed earlier. A `centos-stream10` DataSource exists, but no template references it -- build such a VM from the DataSource directly rather than looking for a catalog tile.

### Instance types

Instance Types define resource profiles for VMs -- think of them as t-shirt sizes. Roughly equivalent to AWS instance types or VMware VM classes in vSphere+ (an approximate mapping for orientation, not an IBM statement).

```bash
# List cluster-wide instance types
oc get virtualmachineclusterinstancetypes
```

You will see entries like `u1.medium`, `u1.large`, `d1.medium`, `cx1.xlarge`, `m1.large`, etc. Each defines a combination of CPU and memory. The naming convention indicates the workload type: `u1` (general purpose, shared CPU), `d1` (dedicated CPU), `cx1` (compute exclusive with NUMA), `m1` (memory intensive), `n1` (network intensive), `o1` (overcommitted), `rt1` (real-time).

```bash
# View what a specific instance type provides
oc describe virtualmachineclusterinstancetype u1.medium
```

### DataSources

DataSources reference bootable disk images. When you create a VM from a template, the DataSource provides the base OS image that gets cloned for your VM's boot disk.

```bash
# List available boot images
oc get datasources -n openshift-virtualization-os-images
```

Expect thirteen stock rows, shown in the DataSource list, on a cluster nobody has added to.

Every row beyond those thirteen was installed by something, and naming what is the quickest audit you can do here. On another cluster, `oc get scc` returned 34. The extras came from add-ons and operators, not from OpenShift: ODF (`ceph-csi-op-scc`), CDI (`containerized-data-importer`), MTV (`forklift-controller-scc`), and the observability and Workload Protection integrations (`hostmount-logger-logs-agent`, `sysdig-agent`, `sysdig-agent-clustershield`, `insights-runtime-extractor-scc`). On the first cluster three `sku-sc-*` rows belonged to another team.
<!-- ev: scc-extras -->

If a row is not in the thirteen stock rows and you cannot name the operator that created it, that is worth asking about:

```
NAME              AGE
centos-stream10   39d
centos-stream9    39d
fedora            39d
rhel10            39d
rhel7             39d
rhel8             39d
rhel9             39d
win10             39d
win11             39d
win2k16           39d
win2k19           39d
win2k22           39d
win2k25           39d
```

### A listed DataSource does not mean its image is present

Ask for the `Ready` condition, not for the name:

```
$ oc get datasource -n openshift-virtualization-os-images \
    -o custom-columns='NAME:.metadata.name,READY:.status.conditions[?(.type=="Ready")].status,REASON:.status.conditions[?(.type=="Ready")].reason'
NAME              READY   REASON
centos-stream10   True    Ready
centos-stream9    True    Ready
fedora            True    Ready
rhel10            True    Ready
rhel7             False   NotFound
rhel8             True    Ready
rhel9             True    Ready
sku-sc-win11      True    Ready
sku-sc-win2k22    True    Ready
sku-sc-win2k25    True    Ready
win10             False   NotFound
win11             False   NotFound
win2k16           False   NotFound
win2k19           False   NotFound
win2k22           False   NotFound
win2k25           False   NotFound
```

Seven of the stock thirteen were `Ready=False`, all with `message: PVC not found`, and the reason is not the same for all seven. The six Windows ones are placeholders because Red Hat cannot redistribute Windows media; you populate them yourself ([38 -- Install Windows Server VMs on ROVS with VirtIO and RDP](38-windows-vms.md)). `rhel7` is not a licensing matter -- there is no `rhel7` `DataImportCron` on the cluster, so nothing ever populates the PVC its DataSource points at. The six crons that do exist cover `centos-stream9`, `centos-stream10`, `fedora`, `rhel8`, `rhel9` and `rhel10`.
<!-- ev: datasource-readiness -->

Read the `Ready` condition rather than concluding that Windows is the unready one.

## Step 5: Run the quick health check

Here is a consolidated set of commands to run for a quick cluster health check:

```bash
# Cluster version
oc get clusterversion

# All cluster operators healthy
oc get co

# All nodes ready
oc get nodes -o wide

# OpenShift Virtualization running
oc get csv -n openshift-cnv
oc get hyperconverged -n openshift-cnv

# NMState operator running
oc get csv -n openshift-nmstate

# Node Maintenance operator running
oc get csv -n openshift-operators

# The IBM parent operator that manages all three
oc get ibmopenshiftvirtualizations.openshiftvirt.ibm.io -n ibm-openshift-virt-operator

# ODF storage healthy (only if you chose ODF at cluster creation)
oc get storagecluster -n openshift-storage
oc get cephcluster -n openshift-storage

# Storage classes available
oc get sc

# VM templates and boot images available
oc get datasources -n openshift-virtualization-os-images
```

And from the IBM Cloud side:

```bash
# Cluster and master status
ibmcloud ks cluster get --cluster CLUSTER_NAME

# Add-on health
ibmcloud ks cluster addon ls --cluster CLUSTER_NAME
```

`addon ls` lists the add-ons. Only `openshift-virtualization` shows `Required: yes` -- the others are choices made at or after ordering:

```
Name                        Version   Required   Health State   Health Status
acm                         2.16.0    no         normal         Addon Ready...
ibm-storage-operator        1.0       no         normal         Addon Ready...
openshift-data-foundation   4.21.0    no         normal         Addon Ready...
openshift-virtualization    4.21      yes        normal         Addon Ready...
```

If all of these return healthy results, your ROVS cluster is ready for VM workloads.

## Where these come from

The commands in this page are the standard `oc` read commands. The OpenShift and ROVS concepts they show are sourced in [01 -- Learn OpenShift concepts for VMware admins on ROVS](01-openshift-basics-for-vmware-admins.md#where-these-come-from) and [30 -- Create your first VM on ROVS with the console and oc](30-your-first-vm.md#where-these-come-from).

## Next steps

Now that you have explored your cluster and confirmed everything is healthy:

- [03 -- Map VMware concepts to OpenShift Virtualization on ROVS](03-vmware-to-openshift-concept-map.md) -- a comprehensive reference mapping VMware concepts to their OpenShift equivalents.
- [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md) -- how this cluster was ordered, and which of its settings can never be changed.
- [05 -- Understand what the virtualization add-on does on ROVS](05-the-virtualization-addon.md) -- what IBM manages on your behalf and how it updates.
- [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md) -- the constraints worth knowing before you design anything on top.

From there, the networking tutorials ([10 -- Understand VPC networking for ROVS on IBM Cloud](10-vpc-networking-overview.md) onwards) and VM creation tutorials ([30 -- Create your first VM on ROVS with the console and oc](30-your-first-vm.md)) will build on this foundation.
