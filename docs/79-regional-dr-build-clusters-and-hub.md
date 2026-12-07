# Build the clusters and hub for Regional DR on ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-10-27 -->
<!-- style: v1 -->

Part 1 of 4: build the DR cluster and a separate hub, enable RHACM on the hub, and import both ROVS clusters so Regional DR can protect VMs.

<!-- ev: run-summary -->

![Diagram: two managed ROVS clusters in two regions, with ODF and Ceph RBD mirroring over Submariner, and a hub cluster that runs RHACM and orchestrates failover.](images/79/regional-dr-layout.drawio.svg)

[Download the diagram](images/79/regional-dr-layout.drawio.svg) to edit it in draw.io.

The diagram shows two managed clusters, each in its own region. Managed cluster 1 is the primary: ROVS with ODF, VMs running, and `openshift-dr-system`. Managed cluster 2 is the secondary: ROVS with ODF, idle and waiting, and `openshift-dr-system`. Ceph RBD asynchronous mirroring over Submariner (globalnet) joins them. The hub cluster is a VSI cluster with no ODF. It runs RHACM (`MultiClusterHub`), the ODF Multicluster Orchestrator, the OpenShift DR Hub Operator and OpenShift GitOps, and holds the `DRPolicy` and `DRPlacementControl`. The hub orchestrates both managed clusters.

## Terms used in this tutorial

- **Regional DR**: ODF Regional Disaster Recovery, a design that replicates VM disks between two clusters in two regions with asynchronous Ceph RBD mirroring, and fails VMs over from one cluster to the other.
- **RHACM** (Red Hat Advanced Cluster Management): the software on the hub that manages other clusters and orchestrates failover. Its main object is the `MultiClusterHub`.
- **Hub cluster**: the cluster that runs RHACM and the DR operators. It does not run your VMs.
- **Managed cluster**: a cluster the hub manages. In this design there are two, `prod` and `dr`, and both run ODF.
- **ODF** (OpenShift Data Foundation): the storage layer on the two managed clusters. It is built on Ceph.
- **OSD** (object storage daemon): the Ceph process that uses one data disk. The `numOfOsd` setting is the number of data disks ODF uses.
- **NooBaa**: the ODF component that the ROVS ODF add-on leaves off unless you ask for it. Regional DR needs it.
- **Submariner**: the add-on that connects the two managed clusters' networks. Part 2 installs it.
- **ODF Multicluster Orchestrator**: the hub operator that you match to the ODF version on the managed clusters. It brings in the OpenShift DR Hub Operator (`ramen-hub-operator`) as a dependency.
- **DRPolicy** and **DRPlacementControl**: objects on the hub that describe the DR policy and control failover of a protected VM. Part 3 creates them.
- **VolSync**: the tool that replicates CephFS volumes. RBD volumes use Ceph mirroring.
- **OADP** (OpenShift API for Data Protection): the Velero-based operator that copies Kubernetes resources, such as the `VirtualMachine` object, to S3.
- **Trusted profile**: an IAM identity that a cluster's service accounts use in place of an API key.

## Before you begin

- Read the landing page, [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md), to choose a DR design. This part builds the Regional DR design.
- Have an existing ROVS production cluster with ODF, as [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md) describes. This tutorial calls it `prod`.
- Install the IBM Cloud CLI with the Kubernetes Service plug-in (`ibmcloud`), `oc` and Terraform. The commands on this page use these three.
- Know that ROVS is available in five regions only: Dallas (`us-south`), Washington DC (`us-east`), Toronto (`ca-tor`), Montreal (`ca-mon`) and Frankfurt (`eu-de`). If both clusters run VMs, both regions must come from this list. See [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md).

The tutorial calls the three clusters `prod`, `dr` and `hub`. In commands, `<your-cluster>`, `<your-dr-cluster>` and `<your-hub-cluster>` stand for your own cluster names. Replace them throughout.

## How Regional DR is laid out

Regional DR is a three-cluster design. Two managed clusters each run ODF, one in each region. A third cluster, the hub, runs RHACM and orchestrates failover.

The diagram at the top of this page shows the layout.

| Cluster | What it is | IBM's stated minimum |
|---|---|---|
| **Hub** | Runs RHACM and orchestrates failover. Does not run your VMs. | 3 RHCOS workers, at least **16 vCPU and 64 GB** available compute, **outbound traffic protection disabled** |
| **Managed 1** | Your production cluster, with ODF | 3 RHCOS workers, 16 vCPU / 64 GB, outbound traffic protection disabled |
| **Managed 2** | The recovery target in a second region, with ODF | 3 RHCOS workers, 16 vCPU / 64 GB, outbound traffic protection disabled, and its **network must not overlap** the primary's |

Table: IBM's stated minimum for each cluster

Red Hat states that this is a three-cluster design: *"In addition to two managed clusters, a third OpenShift Container Platform cluster will be required to deploy the Red Hat Advanced Cluster Management."* A hub that must itself survive a region loss needs hub recovery, which adds a fourth cluster as a passive hub.

### What gets installed where

| Component | Where | Who installs it |
|---|---|---|
| RHACM (`MultiClusterHub`) | Hub | You -- IBM's `acm` add-on |
| **OpenShift GitOps** | Hub | You. **Required for ODF 4.21 and later.** |
| **ODF Multicluster Orchestrator** | Hub, `openshift-operators` | You -- match the version to the ODF on the managed clusters |
| OpenShift DR Hub Operator (`ramen-hub-operator`) | Hub | **Automatically**, as a dependency of the Multicluster Orchestrator |
| Submariner add-on | Both managed clusters | You, from the ACM console, against a cluster set |
| ODF | Both managed clusters | The IBM ODF add-on (on ROVS, chosen at cluster creation) |
| OpenShift DR Cluster Operator + VolSync | Both managed clusters | **Automatically**, when the first DR policy is created. VolSync handles CephFS replication; RBD uses Ceph mirroring |
| **OADP 1.4 or later** (`openshift-adp`) | Both managed clusters | You. **Required if you protect discovered applications** -- see the next section |

Table: Where each Regional DR component is installed

### OADP is required for VMs you create with `oc apply`

IBM's Regional DR runbook lists OADP under optional operators, and adds: *"You are responsible for managing these operators, including but not limited to updating, monitoring, recovery, and re-installation."*

Red Hat's position is narrower. A VM you created with `oc apply` or from the console is a discovered application. OADP and Velero capture its Kubernetes resources to S3: the `VirtualMachine` object, its `DataVolume`s, secrets and network attachments. Only the disk data comes from RBD mirroring. Without OADP, the volumes replicate and the VM definitions do not.

Red Hat requires OADP 1.4 or later, installed in `openshift-adp` on both managed clusters, with the DR secrets present in that namespace on each. Earlier OADP versions do not work.

If RHACM deploys your VMs as subscription or ApplicationSet applications, RHACM already holds the definitions and OADP is optional. If it does not, OADP is required.

### What is already on a ROVS cluster

<!-- ev: csi-addons-present -->
The `odf-csi-addons-operator` and the `volumereplications` and `volumereplicationclasses` CRDs that Regional DR depends on are already present on a ROVS cluster with the ODF add-on:

```bash
oc get csv -n openshift-storage | grep csi-addons
# odf-csi-addons-operator.v4.21.11-rhodf   Succeeded

oc get crd | grep -E 'volumereplication|cephrbdmirror'
# volumereplicationclasses.replication.storage.openshift.io
# volumereplications.replication.storage.openshift.io
# cephrbdmirrors.ceph.rook.io
```

The hub, the second cluster and the policy that ties them together are absent. This page builds the DR cluster and the hub and imports both clusters into RHACM. [Part 3](81-regional-dr-protect-a-vm.md) creates the DR policy.

## Why the hub is a separate cluster

In this design the hub is a separate standard cluster on virtual servers that runs RHACM and no ODF. It is never one of the ROVS clusters.

The ROVS cluster creation flow has an optional Advanced Cluster Management (ACM) integration, **Plan: ACM for Virtualization**, which configures the new cluster as the ACM hub. See [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md). Leave it unselected on a cluster that will run VMs.

<!-- ev: test-status-on-the-page -->
- **The hub does not touch VM storage.** It runs RHACM, the ODF Multicluster Orchestrator and the OpenShift DR Hub Operator. These orchestrate replication and failover on the two managed clusters. The hub never runs ODF and never needs bare metal. Red Hat's RHACM install documentation treats ODF as something the hub can front as a storage provisioner, not something it requires: *"If you used Red Hat OpenShift Data Foundation as a storage provisioner, make sure Container Storage Interface pods can run on infrastructure nodes"* ([Install -- Red Hat Advanced Cluster Management](https://docs.redhat.com/en/documentation/red_hat_advanced_cluster_management_for_kubernetes/2.16/html-single/install/index)).
- **A ROVS cluster bills bare metal per instance-hour.** IBM's sizing minimum for the hub, in the table "IBM's stated minimum for each cluster", is met by general-purpose VPC virtual server worker profiles.

Red Hat requires a third cluster for RHACM and never shows the hub as one of the two DR peers. Its nearest statement is that the hub may be co-situated with the primary managed cluster: same site, not the same cluster. Red Hat does not state which infrastructure type the hub uses. This tutorial series chooses a VSI-backed ROKS cluster running ACM only.

The `acm` add-on is at version 2.16.0 in the IBM add-on catalogue, with `billingPlan: VIRTUALISATION` and `isLicenseAccepted: true`. This tutorial cites the RHACM 2.16 documentation because the add-on installs 2.16. To see the version the add-on installs today, run `ibmcloud ks cluster addon versions`, and read the matching version of Red Hat's documentation.

### The ACM add-on installs RHACM, and the hub has prerequisites

[Setting up the Advanced Cluster Management add-on](https://cloud.ibm.com/docs/openshift?topic=openshift-acm) says the add-on installs ACM itself: *"Use the UI to install the ACM add-on and ACM operator to the hub cluster"*. It is the only supported route: *"Installing ACM from OperatorHub is not supported for IBM Cloud clusters."*

Three prerequisites apply, and two are permanent:

- **A trusted profile must be on the hub cluster first.** IBM: *"If you proceed before the secret is created, the ACM add-on installation will fail."* And: *"Once you add a trusted profile to a cluster, it cannot be removed and you cannot resume using an API key for your resources."*
- **The hub needs at least 3 workers on RHCOS**, each with a minimum of **6 vCPU and 64GB RAM**, in a VPC cluster. That is IBM's general ACM figure. For ODF Regional DR, IBM states a higher minimum for the hub and for each managed cluster, **16 vCPU x 64 GB**, and the table above uses it ([IBM: Installing ACM](https://cloud.ibm.com/docs/openshift?topic=openshift-acm)). IBM does not say whether the 16 vCPU is per worker or for the cluster.
- **`billingPlan` and `isLicenseAccepted` are required parameters** on the CLI install. The add-on carries the licence as well as the software.

<!-- ev: acm-addon-trusted-profile -->
With a trusted profile, the add-on installs ACM. Without one, the add-on can report `Addon Ready` while no ACM operator, namespace, `MultiClusterHub` or `ManagedCluster` CRD exists. The add-on's health status is not proof. Check for the `MultiClusterHub`:

```bash
oc get multiclusterhub -A      # expect STATUS Running
```

## Regions and support

IBM's Regional DR runbook uses `us-east` and `jp-tok` as its example pair, because it is written for standard OpenShift clusters. ROVS is available only in Dallas (`us-south`), Washington DC (`us-east`), Toronto (`ca-tor`), Montreal (`ca-mon`) and Frankfurt (`eu-de`), so a ROVS-to-ROVS pair must come from those five.

!!! warning "Red Hat's supported-platform list for Regional DR does not name IBM Cloud"
    Red Hat's ODF 4.19 documentation states that **"Regional-DR is currently supported only on VMware and bare metal environments."** ODF 4.21 widens that to *"VMware, bare metal, and hybrid cloud (one cluster in the cloud) environments"*. The only named cloud is Azure / ARO. IBM Cloud appears in neither list.

    IBM publishes its own Regional DR procedure for Red Hat OpenShift on IBM Cloud VPC clusters, tagged 4.17 and later. This tutorial follows that runbook. ROVS workers are bare metal. Red Hat does not say whether its phrase "bare metal environments" covers IBM's managed VPC bare metal.

<!-- ev: vendor-pages-search -->
Red Hat's *Configuring OpenShift Data Foundation Disaster Recovery for OpenShift Workloads* guide for ODF 4.19 does not contain the strings `IBM Cloud` or `ROKS`. The only `IBM` strings in the guide are example hostnames (`...vmw.ibmfusion.eu`) inside sample YAML. The same sentence appears unchanged in the 4.17 guide. Red Hat's DR guide does not name IBM Cloud as a platform. IBM's own [ODF Regional-DR topic](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_roks) is tagged VPC and written for IBM Cloud VPC clusters on OpenShift 4.17 and later.

## What you are building

| Cluster | Role | Workers | Storage | How it is built |
|---|---|---|---|---|
| `prod` | Production, runs the VMs | ROVS bare metal | ODF on local NVMe | Already exists ([04](04-ordering-a-rovs-cluster.md)) |
| `dr` | Recovery target, second region | ROVS bare metal | ODF on local NVMe | Terraform, Step 2 |
| `hub` | Runs RHACM and the DR operators, no VMs | Standard OpenShift on VSI | None | Terraform, Step 3 |

Table: The three clusters

This procedure follows IBM's runbook, [ODF Regional Disaster Recovery on Red Hat OpenShift on IBM Cloud clusters](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_roks), and adds the steps that runbook leaves out. The runbook was written for standard clusters on virtual servers. Where this tutorial and the runbook differ, this tutorial states what happens on ROVS.

<!-- ev: build-run -->
The steps assume the production cluster and the DR cluster are in different ROVS regions, which is the only layout that survives a region loss. The whole build takes most of two working days. Almost all of that goes on building the DR cluster and finding bare metal capacity and on connecting the clusters ([Part 2](80-regional-dr-connect-clusters.md)). Without those two, allow about half a day.

## Set up one kubeconfig per cluster

Give each cluster its own kubeconfig file, and check which cluster you are on before every write. You switch between three clusters dozens of times. Several steps apply the same object to "each managed cluster", and applying it to the wrong one is easy and silent. The cluster name is the first field of the context:

```bash
export KC_PROD=$HOME/.kube/rdr-prod KC_DR=$HOME/.kube/rdr-dr KC_HUB=$HOME/.kube/rdr-hub

KUBECONFIG=$KC_PROD ibmcloud ks cluster config --cluster <your-cluster> --admin
KUBECONFIG=$KC_DR   ibmcloud ks cluster config --cluster <your-dr-cluster>   --admin
KUBECONFIG=$KC_HUB  ibmcloud ks cluster config --cluster <your-hub-cluster>  --admin

# Before any write:
KUBECONFIG=$KC_DR oc config current-context | cut -d/ -f1     # must print <your-dr-cluster>
```

Every command that follows sets `KUBECONFIG`, so the target is always visible.

## Step 1: Plan non-overlapping addresses

Every range must be unique across all three clusters: the worker subnets, and each cluster's pod and service networks. Pod and service networks cannot be changed once a cluster exists, so decide them now.

| Cluster | Worker subnet | Pods | Services |
|---|---|---|---|
| `prod` | `10.250.0.0/24` | `172.23.0.0/17` | `172.26.0.0/16` |
| `dr` | `10.251.0.0/24` | `172.24.0.0/17` | `172.27.0.0/16` |
| `hub` | `10.252.0.0/24` | `172.25.0.0/17` | `172.28.0.0/16` |

Table: Address ranges for the three clusters

Check the ranges against two rules:

- IBM reserves four ranges outright: `172.16.0.0/16`, `172.18.0.0/16`, `172.19.0.0/16` and `172.20.0.0/16` ([04](04-ordering-a-rovs-cluster.md#step-2-prepare-the-vpc-and-subnets)).
- Anything already routed on the Transit Gateway you will use. Generate a route report and compare. On a shared gateway, other teams' networks are already there.

```bash
ibmcloud tg route-report-create GATEWAY_ID
ibmcloud tg route-report GATEWAY_ID REPORT_ID --output json
```

<!-- ev: test-status-on-the-page -->
The edge connections' `0.0.0.0/0` and `10.0.0.0/8` overlap every prefix. A longer prefix always wins, so they are not conflicts.

## Step 2: Build the DR cluster

Build it as [04](04-ordering-a-rovs-cluster.md) describes, in the DR region, with the addresses from Step 1. Use the Terraform from [04 Step 5b](04-ordering-a-rovs-cluster.md#step-5b-ordering-from-terraform), in two stages:

1. **Apply everything except the cluster:** resource group, VPC, subnet, public gateway, cluster security group, Object Storage, Key Protect root key, and a trusted profile with its policies.
2. **Set the trusted profile as the resource group's default.** Terraform cannot attach a trusted profile to a cluster. A default on the resource group reaches every cluster later created in it:

    ```bash
    ibmcloud oc experimental trusted-profile default set --region DR_REGION \
      --resource-group DR_RESOURCE_GROUP_ID --trusted-profile DR_TRUSTED_PROFILE_ID
    ibmcloud oc experimental trusted-profile default get --region DR_REGION \
      --resource-group DR_RESOURCE_GROUP_ID
    ```

3. **Apply again with the cluster.** `terraform apply` creates a working ROVS cluster in about 53 minutes.

<!-- ev: build-run -->
The DR cluster needs its own Key Protect root key, in its own region. A DR cluster that encrypts with a key in the production region depends on the region it exists to survive.

### Trusted CA bundles cannot be configured on ROKS

The generic Regional DR runbook has an optional "configure network (SSL) access" step. It distributes each cluster's ingress certificate to the others as a `trustedCA` on the cluster `proxy` resource. This tutorial omits that step because ROKS clusters already carry a signed, valid certificate set. ROKS also refuses the patch:

<!-- ev: test-status-on-the-page -->
```
The proxies "cluster" is invalid: : ValidatingAdmissionPolicy 'config' with binding
'config-binding' denied request: This resource cannot be created, updated, or deleted.
Please ask your administrator to modify the resource in the HostedCluster object.
```

A ROKS `proxy` object is guarded by a `ValidatingAdmissionPolicy` that a cluster admin cannot bypass, because IBM manages the hosted control plane behind it. A runbook instruction to patch cluster-scoped `proxy` trust on a ROKS cluster ends in this rejection, not in a missing permission.

### Find bare metal capacity

A ROVS order can be accepted and then fail every worker with `Insufficient capacity within the selected zone`. Nothing shows capacity before you order. The way to find capacity is to keep one cluster and try worker pools: a pool per zone and flavour, several at once. A pool fails in about two minutes where a new cluster takes twenty:

<!-- ev: test-status-on-the-page -->
```bash
ibmcloud ks worker-pool create vpc-gen2 --cluster DR_CLUSTER --name try1 \
  --flavor bx2d.metal.96x384 --size-per-zone 3 --operating-system RHCOS
ibmcloud ks zone add vpc-gen2 --cluster DR_CLUSTER --worker-pool try1 \
  --zone ZONE --subnet-id SUBNET_ID
ibmcloud ks worker ls --cluster DR_CLUSTER --worker-pool try1    # provision_failed within ~2 min?
ibmcloud ks worker-pool rm --cluster DR_CLUSTER --worker-pool try1 -f
```

Keep the first pool that brings up three workers, and remove every other pool at once so it does not start billing. The commands that follow use the flavour `bx2d.metal.96x384`, with 8 data disks per worker. In the ODF command, `numOfOsd=24` is right only for 3 workers of that flavour (3 x 8 disks). Set `numOfOsd` to the total number of data disks in your own cluster.

### Add storage to the DR cluster

Give the DR cluster its storage:

```bash
# The two trust links File Storage for VPC needs (see 35). The cluster CRN is in `cluster get`.
for sa in ibm-vpc-file-controller-sa ibm-vpc-file-node-sa; do
  ibmcloud iam trusted-profile-link-create DR_TRUSTED_PROFILE_ID --name "link-$sa" \
    --cr-type ROKS_SA --link-crn DR_CLUSTER_CRN --link-namespace kube-system --link-name "$sa"
done

# ODF on the local NVMe, with NooBaa ON -- Regional DR needs it.
# numOfOsd = total data disks in the cluster: 3 workers x 8 disks on bx2d.metal.96x384.
ibmcloud ks cluster addon enable openshift-data-foundation --cluster DR_CLUSTER --version 4.21.0 \
  --param "billingType=advanced" --param "resourceProfile=performance" \
  --param "autoDiscoverDevices=true" --param "osdStorageClassName=localblock" \
  --param "numOfOsd=24" --param "ignoreNoobaa=false" \
  --param "setDefaultStorageClassForVirtualization=true" \
  --param "useCephRBDAsDefaultStorageClass=true" -f

ibmcloud ks cluster addon enable vpc-file-csi-driver --cluster DR_CLUSTER -y
```

!!! danger "Leave out `numOfOsd` and ODF uses one disk"
    It defaults to `1`. ODF then builds one OSD with no copies, leaves every other disk unused, and
    reports `Error`. If that happens, patch only that field on IBM's `OcsCluster`. A patch that
    also changed `osdSize` was refused as a whole, while `oc patch` still reported success:

    ```bash
    KUBECONFIG=$KC_DR oc patch ocscluster ocscluster-auto --type merge -p '{"spec":{"numOfOsd":24}}'
    ```

    All 24 OSDs and `HEALTH_OK` follow about seven minutes later.

<!-- ev: test-status-on-the-page -->
The add-on can report `Addon Ready` while the StorageCluster is in `Error`. Check ODF's own status:

```bash
KUBECONFIG=$KC_DR oc get storagecluster -n openshift-storage \
  -o jsonpath='{.items[0].status.phase}{"\n"}'                       # Ready
KUBECONFIG=$KC_DR oc get cephcluster -n openshift-storage \
  -o jsonpath='{.items[0].status.ceph.health}{"\n"}'                 # HEALTH_OK
KUBECONFIG=$KC_DR oc get noobaa -n openshift-storage \
  -o jsonpath='{.items[0].status.phase}{"\n"}'                       # Ready
```

Then prove each storage type with a volume that binds. A class existing is not proof that a volume can be created (see [35](35-vm-storage-with-odf.md)). Both volumes reach `Bound`:

```bash
KUBECONFIG=$KC_DR oc create namespace storage-test
KUBECONFIG=$KC_DR oc apply -n storage-test -f - <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: odf-test}
spec: {accessModes: [ReadWriteOnce], storageClassName: ocs-storagecluster-ceph-rbd-virtualization,
       resources: {requests: {storage: 1Gi}}}
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: file-test}
spec: {accessModes: [ReadWriteMany], storageClassName: ibmc-vpc-file-500-iops,
       resources: {requests: {storage: 10Gi}}}
EOF
KUBECONFIG=$KC_DR oc get pvc -n storage-test       # both Bound
KUBECONFIG=$KC_DR oc delete namespace storage-test
```

## Step 3: Build the hub

The hub is a standard OpenShift cluster on virtual servers, with no ODF, running RHACM and the DR operators only. IBM's general minimum for an ACM hub is three RHCOS workers of 6 vCPU and 64 GB each. For ODF Regional DR the minimum is 16 vCPU x 64 GB ([IBM: Installing ACM](https://cloud.ibm.com/docs/openshift?topic=openshift-acm)), and IBM does not say whether that is per worker or for the cluster. The flavour `mx2.8x64` (8 vCPU, 64 GB) meets the general figure on each of three workers; three of them give 24 vCPU in total. Put the hub in the DR region or a third region.

Terraform expresses everything the hub needs except attaching the trusted profile. This is the cluster and the RHACM trusted profile (networking as in [04](04-ordering-a-rovs-cluster.md)):

```hcl
resource "ibm_container_vpc_cluster" "hub" {
  name              = "<your-hub-cluster>"
  vpc_id            = ibm_is_vpc.main.id
  resource_group_id = ibm_resource_group.rg.id
  cos_instance_crn  = ibm_resource_instance.cos.crn

  offering         = "openshift"          # standard OpenShift, not openshift-vs
  kube_version     = "4.21_openshift"
  flavor           = "mx2.8x64"
  worker_count     = 3
  operating_system = "RHCOS"

  disable_outbound_traffic_protection = true   # IBM's runbook requires it on the hub
  pod_subnet                          = "172.25.0.0/17"
  service_subnet                      = "172.28.0.0/16"
  security_groups                     = [ibm_is_security_group.cluster.id]

  zones {
    name      = "eu-de-1"
    subnet_id = ibm_is_subnet.workers.id
  }
}

# RHACM's trusted profile: trust the cluster's kube-system service accounts,
# and let them act on this cluster only.
resource "ibm_iam_trusted_profile" "acm" {
  name = "<your-hub-trusted-profile>"
}

resource "ibm_iam_trusted_profile_claim_rule" "kube_system" {
  profile_id = ibm_iam_trusted_profile.acm.id
  name       = "kube-system-rule"
  type       = "Profile-CR"
  cr_type    = "ROKS_SA"
  conditions {
    claim    = "namespace"
    operator = "EQUALS"
    value    = "\"kube-system\""
  }
}

resource "ibm_iam_trusted_profile_policy" "hub_cluster" {
  profile_id = ibm_iam_trusted_profile.acm.id
  roles      = ["Reader", "Viewer", "Operator", "Editor"]
  resources {
    service              = "containers-kubernetes"
    resource_instance_id = ibm_container_vpc_cluster.hub.id
  }
}
```

<!-- ev: build-run -->
The hub cluster takes about 44 minutes to build. Then attach the profile, and wait for its secret before you enable RHACM. IBM says the add-on install fails if the secret does not exist:

```bash
ibmcloud oc experimental trusted-profile set --cluster HUB_CLUSTER_ID \
  --trusted-profile HUB_TRUSTED_PROFILE_ID

KUBECONFIG=$KC_HUB oc get secret -n kube-system ibm-cloud-credentials   # appeared after ~4 min
```

## Step 4: Enable RHACM on the hub

IBM's `acm` add-on installs RHACM, and is the only supported route on IBM Cloud. The add-on also carries the licence, so `billingPlan` and `isLicenseAccepted` are required:

```bash
ibmcloud oc cluster addon versions --addon acm
ibmcloud oc cluster addon options  --addon acm --version DEFAULT_VERSION

ibmcloud oc cluster addon enable acm --cluster HUB_CLUSTER_ID \
  --param 'billingPlan=VIRTUALISATION' --param 'isLicenseAccepted=true'
```

<!-- ev: test-status-on-the-page -->
This step uses the `VIRTUALISATION` plan. [IBM's add-on page](https://cloud.ibm.com/docs/openshift?topic=openshift-acm) lists disaster recovery only under the `KUBERNETES` plan.

The add-on says `Enabling` for minutes after RHACM is running. Check RHACM itself, not the add-on:

```bash
KUBECONFIG=$KC_HUB oc get multiclusterhub -A      # STATUS Running; 2.16.5 on the run, ~11 min
```

### Check that the hub's console loads the RHACM pages
<!-- ev: hub-console-mce -->

RHACM adds a **Fleet Management** perspective to the hub's OpenShift console. Open the console and look at the perspective switcher at the top left, and at the **Dynamic Plugins** tile on the **Overview** page. If the switcher has no second entry, the tile says **Degraded**, or a Fleet Management page stays on a blank page or a spinner, check the plugins:

```bash
KUBECONFIG=$KC_HUB oc get consoleplugin
KUBECONFIG=$KC_HUB oc get consoles.operator.openshift.io cluster -o jsonpath='{.spec.plugins}{"\n"}'
```

You need both an `acm` and an `mce` plugin. The `acm` plugin declares that it depends on `mce`, so if `mce` is missing the console reports `acm` as failed. On the lab hub `mce` was missing because the `console-mce` component of the `MultiClusterEngine` was switched off:

```bash
KUBECONFIG=$KC_HUB oc get multiclusterengine multiclusterengine \
  -o jsonpath='{range .spec.overrides.components[*]}{.name}={.enabled}{"\n"}{end}' | grep console-mce
# console-mce=false
```

Switch it on. The patch addresses the component by its position in the list, so look the position up first:

```bash
IDX=$(KUBECONFIG=$KC_HUB oc get multiclusterengine multiclusterengine -o json \
  | python3 -c "import sys,json;print([c['name'] for c in json.load(sys.stdin)['spec']['overrides']['components']].index('console-mce'))")
KUBECONFIG=$KC_HUB oc patch multiclusterengine multiclusterengine --type=json \
  -p "[{\"op\":\"replace\",\"path\":\"/spec/overrides/components/$IDX/enabled\",\"value\":true}]"
KUBECONFIG=$KC_HUB oc get consoleplugin mce      # appears within a minute
```

Then check the console operator's plugin list again. The operator added `mce` itself within seconds on the lab hub; add only what is missing. The page in Part 3 that creates the DR policy also needs the `odf-multicluster-console` plugin in that list:

```bash
KUBECONFIG=$KC_HUB oc patch consoles.operator.openshift.io cluster --type=json \
  -p '[{"op":"add","path":"/spec/plugins/-","value":"odf-multicluster-console"}]'
KUBECONFIG=$KC_HUB oc -n openshift-console rollout status deploy/console
```

Reload the console. The **Dynamic Plugins** tile turns healthy, the perspective switcher offers **Fleet Management**, and **Data Services > Disaster recovery** appears in it.

## Step 5: Import the two ROVS clusters into RHACM

A ROVS cluster imports like any other managed cluster. From the CLI, create a `ManagedCluster` and a `KlusterletAddonConfig` for each one on the hub:

```bash
for c in <your-cluster> <your-dr-cluster>; do
KUBECONFIG=$KC_HUB oc apply -f - <<EOF
apiVersion: cluster.open-cluster-management.io/v1
kind: ManagedCluster
metadata:
  name: $c
  labels: {cloud: auto-detect, vendor: auto-detect}
spec:
  hubAcceptsClient: true
---
apiVersion: agent.open-cluster-management.io/v1
kind: KlusterletAddonConfig
metadata: {name: $c, namespace: $c}
spec:
  clusterName: $c
  clusterNamespace: $c
  applicationManager: {enabled: true}
  certPolicyController: {enabled: true}
  policyController: {enabled: true}
  searchCollector: {enabled: true}
EOF
done
```

If the `KlusterletAddonConfig` fails with a missing namespace, apply it again a few seconds later. The hub creates the namespace from the `ManagedCluster`. The hub then writes an import secret per cluster. Apply its two files on that cluster. The console does the same thing from **Fleet Management > Import cluster**, import mode **Run import commands manually**.

```bash
for pair in "<your-cluster>:$KC_PROD" "<your-dr-cluster>:$KC_DR"; do
  c=${pair%%:*}; kc=${pair##*:}
  KUBECONFIG=$KC_HUB oc get secret -n $c $c-import -o jsonpath='{.data.crds\.yaml}'   | base64 -d > $c-crds.yaml
  KUBECONFIG=$KC_HUB oc get secret -n $c $c-import -o jsonpath='{.data.import\.yaml}' | base64 -d > $c-import.yaml
  KUBECONFIG=$kc oc apply -f $c-crds.yaml
  KUBECONFIG=$kc oc apply -f $c-import.yaml
done

KUBECONFIG=$KC_HUB oc get managedcluster       # JOINED True, AVAILABLE True -- ~20 s on the run
```

<!-- ev: build-run -->
Both clusters show `JOINED True` and `AVAILABLE True` about 20 seconds after the import files are applied.

## Where these come from

IBM statements on this page come from its ODF Regional DR set for Red Hat OpenShift on IBM Cloud: [setup](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_roks), [verify](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_verify) and [upgrade](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_upgrade), plus [the ROVS limitations page](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations) and [Setting up the Advanced Cluster Management add-on](https://cloud.ibm.com/docs/openshift?topic=openshift-acm).

Red Hat statements come from [Configuring ODF disaster recovery for OpenShift workloads](https://docs.redhat.com/en/documentation/red_hat_openshift_data_foundation/4.21/html/configuring_openshift_data_foundation_disaster_recovery_for_openshift_workloads/index), version 4.21, and [Installing and upgrading Red Hat Advanced Cluster Management](https://docs.redhat.com/en/documentation/red_hat_advanced_cluster_management_for_kubernetes/2.16/html-single/install/index), version 2.16.

## Next steps

- [Part 2](80-regional-dr-connect-clusters.md) continues from the clusters built here.
- Continue with [Part 2: connect the VPCs and install Submariner](80-regional-dr-connect-clusters.md).
