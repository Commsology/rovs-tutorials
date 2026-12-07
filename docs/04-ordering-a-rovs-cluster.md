# Order a ROVS cluster from the console, CLI or Terraform
<!-- evidence: executed cluster=rovs-prod date=2026-09-23 -->
<!-- style: v1 -->

Order a Red Hat OpenShift Virtualization Service (ROVS) cluster on IBM Cloud, and learn which order choices are fixed for the life of the cluster.

<!-- ev: run-summary -->

The tutorial covers the console, the CLI and Terraform, and what to prepare beforehand. Ordering is roughly equivalent to sizing and racking a new vSphere cluster, where several decisions are like picking a storage array and an uplink topology: cheap to get right now, expensive to get wrong (an approximate mapping for orientation, not an IBM statement).

Step 4 follows the console order form section by section, as it appeared on 3 November 2026.
<!-- ev: console-form-walk -->

![Diagram: you order a ROVS cluster with the openshift-vs offering. It creates bare metal workers in your VPC worker subnets, with the add-on and storage, plus an Object Storage instance for the registry and an optional KMS root key.](images/04/order-a-cluster.drawio.svg)

[Download the diagram](images/04/order-a-cluster.drawio.svg) to edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The ROVS cluster is a ROKS cluster ordered with the `openshift-vs` offering.
2. The bare metal workers run RHCOS and OVN-Kubernetes.
3. The `openshift-virtualization` add-on installs the OpenShift Virtualization, NMState and Node Maintenance operators.
4. Storage is ODF or File Storage for VPC, chosen once at order time.
5. An IBM Cloud Object Storage instance that you supply backs the cluster's internal registry.
6. A KMS root key can encrypt cluster secrets and the workers' disks. The order form may start with both switched on.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud, a ROKS cluster ordered with the `openshift-vs` offering.
- **ROKS**: Red Hat OpenShift on IBM Cloud.
- **OVE**: OpenShift Virtualization Engine, the licensing a ROVS cluster uses.
- **ODF**: OpenShift Data Foundation. One of the two storage options for a ROVS cluster; File Storage for VPC is the alternative.
- **KMS**: Key Management Service. The order form and command can use a KMS root key to encrypt cluster secrets and worker pool data.
- **ACM**: Advanced Cluster Management. Optional, if you want the cluster to be an ACM hub; separately licensed.
- **COS**: IBM Cloud Object Storage. An instance of it backs the cluster's internal registry.
- **RHCOS**: Red Hat CoreOS, the operating system of the ROVS workers.
- **OVN-Kubernetes**: Open Virtual Network, the fixed networking plug-in of a ROVS cluster.
- **Flavor**: the name of a worker machine type in the ROKS commands, written with dots, for example `bx2d.metal.96x384`.
- **Profile**: the name of the same hardware for a standalone VPC bare metal server, written with hyphens, for example `bx2d-metal-96x384`.
- **Trusted profile**: an IAM identity that the cluster's own components use to call other IBM Cloud services.

## Where these come from

IBM's page [Creating an OpenShift Virtualization Service cluster](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-cluster-create) is the source for these statements: the IAM roles, the 30-45 minute build time, the four reserved CIDR ranges, the three-zone and 256-address recommendations, the ODF preset values, the four-security-group maximum and the console-only ordering statement.

The permanence table in Step 6 also draws on [ROVS limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations).

## What You Are Ordering

A ROVS cluster is a Red Hat OpenShift on IBM Cloud (ROKS) cluster ordered with the `openshift-vs` offering. Ordering it that way makes IBM configure a fixed set of things for you and lock them:

- Bare metal workers only, running RHCOS
- OVN-Kubernetes with a fixed MTU (OVN 8900, worker nodes 9000)
- Outbound traffic protection disabled
- The `openshift-virtualization` add-on enabled, installing the OpenShift Virtualization, NMState and Node Maintenance operators
- OpenShift Virtualization Engine (OVE) licensing

The whole build takes **30 to 45 minutes** according to IBM. Budget considerably more.

### One build ran well beyond IBM's figure

A three-worker, single-zone `mx3d.metal.64x512` ROVS cluster was still provisioning workers **two hours** after the create returned. It reached `normal` some time between then and the seven-hour mark.
<!-- ev: build-time -->

The master was `Ready` within the first hour. Bare metal worker provisioning was the long part, and it is the part IBM's figure does not reflect. One worker reached `Ready` while the other two took substantially longer, so the workers did not finish together.

Nothing failed and no error appeared at any point. Do not plan a maintenance window from the published number.

## Before You Begin

### IAM Permissions

You need both of these, whichever interface you use:

| Service | Required role |
|---|---|
| Kubernetes Service | **Operator** |
| VPC Infrastructure Services | **Editor** or **Administrator** |

Table: IAM roles needed to order a ROVS cluster

Roughly equivalent to the split between the vCenter permission that lets you create a cluster and the underlying rights on the physical network and storage that let the cluster's plumbing be built (an approximate mapping for orientation, not an IBM statement).

### Tools

For the console path you need only a browser, plus optionally the `oc` CLI to verify the cluster afterwards. For the CLI path:

- The IBM Cloud CLI (`ibmcloud`)
- The Kubernetes Service plug-in (`ibmcloud ks` / `ibmcloud oc`)
- The VPC plug-in (`ibmcloud is`)
- The OpenShift CLI (`oc`)

### Region

ROVS runs in five regions only. If your target region is not on this list, stop. You need a standard cluster with a manual OpenShift Virtualization install instead.

| Region | Code |
|---|---|
| Dallas | `us-south` |
| Washington DC | `us-east` |
| Toronto | `ca-tor` |
| Montreal | `ca-mon` |
| Frankfurt | `eu-de` |

Table: The five regions that take ROVS orders

#### A ROVS-tagged flavor does not mean the region takes ROVS orders

In London (`eu-gb-1`), `ibmcloud ks flavor get` reported the `openshift-vs` tag on `bx2d.metal.96x384`, `cx2d.metal.96x192` and `mx2d.metal.96x768`. A ROVS cluster ordered there with Terraform was refused about a minute into the create:
<!-- ev: london-no-rovs-orders -->

```
Creation of Red Hat OpenShift Virtualization Service (openshift-vs) clusters is not supported
in this region. Select one of the following regions and try again: 'ca-mon, ca-tor, eu-de,
us-east, us-south'.
```

The list in the Region section is the one IBM enforces. Check it, not the flavor tag. No cluster was created and nothing was billed for one. But everything built around it, the VPC, keys and storage, was built first and had to be removed by hand. A Terraform `plan` does not catch this.

## Step 1: Set Variables

Set these once and use them throughout. Adjust the values to match your environment.

```bash
# Location
region="eu-de"                          # One of the five supported regions
zone="eu-de-1"                          # Zone within that region
resource_group="my-rg"

# VPC
vpc_name="rovs-vpc"
subnet_name="rovs-subnet-eu-de-1"

# Cluster
cluster_name="my-rovs-cluster"
ocp_version="4.21_openshift"            # 4.21 is the ROVS floor
flavor="bx2d.metal.96x384"              # ROKS flavor naming -- note the dots
workers_per_zone=3

# Object storage for the internal registry
cos_instance_name="rovs-registry-cos"
```

## Step 2: Prepare the VPC and Subnets

ROVS clusters need a VPC and at least one subnet in each zone where you want workers. IBM recommends **three zones** for high availability and **256 IP addresses** per subnet ([Creating an OpenShift Virtualization Service cluster](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-cluster-create)).

```bash
ibmcloud target -r $region -g $resource_group

# Existing VPCs
ibmcloud is vpcs

# Existing subnets in the target zone
ibmcloud is subnets --output json | \
  python3 -c "import json,sys; [print(s['name'], s['zone']['name'], s['ipv4_cidr_block'], s['available_ipv4_address_count']) for s in json.load(sys.stdin)]"
```

### Reserved CIDR Ranges

Your **worker node** subnets must not use any of these ranges. The cluster's internal networking reserves them, and overlapping them on a worker subnet will break the cluster.

| Reserved range |
|---|
| `172.16.0.0/16` |
| `172.18.0.0/16` |
| `172.19.0.0/16` |
| `172.20.0.0/16` |

Table: Ranges worker node subnets must not use

IBM publishes this list under a *"Subnets ... for worker nodes"* heading. That scoping matters, because the rest of this series uses `172.16.250.0/24` as its running example for a **localnet VM subnet**. That is a secondary VPC subnet that VMs sit on, not a subnet any worker node is created into.

On a 4.21.27 ROVS cluster the combination was checked rather than assumed. The internal ranges in use were `clusterNetwork 172.17.0.0/17` and `serviceNetwork 172.21.0.0/16`, neither of them inside `172.16.0.0/16`. The same account ran a working localnet VM subnet at `172.16.48.0/24` carrying live VNI attachments on VLAN 221, with the workers themselves on `10.243.x`. The cluster was healthy.
<!-- ev: reserved-range-vm-subnet -->

Two rules follow, and they are different rules:

- **Worker subnets:** avoid all four ranges. This is IBM's own instruction.
- **Secondary VM subnets:** `172.16.x` worked in this series' tests. A subnet outside the four reserved ranges cannot overlap them, and [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md) uses `10.240.x` for that reason.

### Pod and service subnets

The pod subnet and the service subnet both start inside `172.x`. On a ROVS cluster they were `clusterNetwork 172.17.0.0/17` and `serviceNetwork 172.21.0.0/16`, the same values as in the note on reserved ranges and in [20 -- Understand OVN-Kubernetes networking on a ROVS cluster](20-ovn-kubernetes-overview.md). Read yours off the cluster rather than assuming a default prefix length. Each worker takes a `/24` of the pod subnet, so a `/17` holds the ranges for 128 workers at most ([06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md#pods-per-worker-set-a-ceiling-on-vms-per-worker)).

If you are connecting the cluster to on-premises networks over Direct Link or a VPN, check for collisions with your own address plan before you order. Use `--pod-subnet` and `--service-subnet` to move them if needed. Neither can be changed after creation.

If the VPC will attach to a Transit Gateway, the check is a route report, not a guess. Generate one and read every connection's prefixes before you choose, as [18 -- Reach ROVS VMs over Transit Gateway and Direct Link](18-transit-gateway-and-direct-link.md#generate-and-read-a-route-report) shows.

The CLI requires the pod subnet to be *"at least `/23`"* and the service subnet *"at least `/24`"*. The service default is `172.21.0.0/16`.

### Four ranges are prohibited outright

A route report will not show them. A cluster create with `--pod-subnet 172.18.0.0/17`, a range checked clear against a live Transit Gateway route report and clear of every attached connection, was rejected outright:
<!-- ev: prohibited-pod-subnet -->

```
Invalid range for pod subnet CIDR. This range is reserved internally. (E0174)
```

IBM reserves these ranges internally, so they never appear in anyone's route report. Verbatim, from [Subnets for clusters](https://cloud.ibm.com/docs/containers?topic=containers-subnets):

> "The `172.16.0.0/16`, `172.18.0.0/16`, `172.19.0.0/16`, and `172.20.0.0/16` ranges are
> prohibited."

The pod and service subnets must sit inside one of these ranges, and nowhere else:

| Permitted range |
|---|
| `172.17.0.0` - `172.17.255.255` |
| `172.21.0.0` - `172.31.255.255` |
| `192.168.0.0` - `192.168.255.255` |
| `198.18.0.0` - `198.19.255.255` |

Table: Ranges the pod and service subnets can use

So the check is **two** checks, and the route report is only the second one. Start from the permitted list, then rule out what the fabric already carries. Doing it the other way round costs a failed create. That is cheap, because nothing is created, but only if you know to expect it.

!!! danger "Do not delete a subnet the cluster is using"
    If you delete a VPC subnet that a cluster attached to, load balancers using addresses from that subnet may break and you may be unable to create new ones. Treat cluster subnets as owned by the cluster.

### Public Gateways

If your worker nodes need to reach public endpoints (OperatorHub, the web console, external image registries), attach a **public gateway** to each subnet. Outbound traffic protection was disabled on this series' clusters, so the public gateway is the egress path for anything that needs to leave the VPC. IBM's ROVS limitations page says it "is disabled and cannot be enabled" ([IBM: OpenShift Virtualization Service limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations), while IBM's general VPC cluster page documents a command to enable it on 4.15 and later VPC clusters ([Managing outbound traffic protection in VPC clusters](https://cloud.ibm.com/docs/openshift?topic=openshift-sbd-allow-outbound)); enabling it blocks all outbound traffic. <!-- ev: outbound-protection -->

## Step 3: Choose the Worker Flavor -- Flavor Names Versus Profile Names

Using the wrong name form is the single most common ordering mistake. The ordering form states the flavor in its dotted form, and then reports the hardware behind it:

![The Worker pools section of the ROVS ordering form. The flavor line reads "bx2d.metal.96x384 | Bare metal | x86-64 | RHCOS". Below it: 48 Cores, 384GB Memory, 100Gbps Network, 960GB Primary storage, 8x3.2TB Additional storage, US$8.48/hr Cost, and a Change flavor button. Worker nodes per zone is 3, x 1 zone, giving 3 worker nodes total. The Summary on the right shows a total estimated cost of US$21,272.73/mo and the Create button.](images/04/worker-pool-flavor.jpg)

Prices in the screenshots on this page are IBM list prices at the time of writing; check the current price in the IBM Cloud catalog.

The flavor is named `bx2d.metal.96x384` and the same card reports **48 Cores**. Both are right. The number in the name counts **hardware threads**; the card counts **physical cores**. Plan licences against the number the licence counts, not against the flavor name.

IBM Cloud uses **two different naming schemes** for the same bare metal hardware, and they are not interchangeable:

| Where you are | Naming form | Example | Command that uses it |
|---|---|---|---|
| **ROKS / ROVS cluster creation** | **Flavor** name, separated by **dots** | `bx2d.metal.96x384` | `ibmcloud ks flavors`, `ibmcloud ks flavor get --flavor`, `ibmcloud ks cluster create --flavor`, `ibmcloud ks worker-pool create --flavor` |
| **Standalone VPC bare metal servers** | **Profile** name, separated by **hyphens** | `bx2d-metal-96x384` | `ibmcloud is bare-metal-server-profiles`, `ibmcloud is bare-metal-server-create --profile` |

Table: The two naming schemes for bare metal hardware

### Use the dotted form when creating a cluster

Passing the hyphenated VPC profile name to a ROKS command fails:

```
$ ibmcloud ks flavor get --flavor bx2d-metal-96x384 --zone eu-de-1 --provider vpc-gen2
FAILED
Could not find flavor in the requested zone. (E4e5b)
```

The dotted form is what the cluster create API wants. If you are copying a flavor from VPC documentation or from an existing bare metal server, translate the hyphens to dots first.

### Verifying a Flavor Supports ROVS

Only flavors carrying the **`openshift-vs`** tag can be used for a Virtualization Service cluster or worker pool.

```bash
# List the bare metal flavors available in a zone
ibmcloud ks flavors --zone $zone --provider vpc-gen2 | grep metal

# Confirm a specific flavor supports Virtualization Service
ibmcloud ks flavor get --flavor $flavor --zone $zone --provider vpc-gen2
```

In the output, look for two things:

```
Tags
Name
balanced
openshift-vs

Supported Openshift Operating Systems
Name
RHCOS
```

The `openshift-vs` tag is what marks the flavor as usable for ROVS.

### Flavors Ending in `d`

Flavors whose family ends in `d` (`bx2d`, `bx3d`, `cx2d`, `mx2d`) include **local NVMe** disks. ODF needs those disks. A flavor without the `d` may still carry the `openshift-vs` tag, but it reports no additional storage and cannot back ODF:

```
# bx2d.metal.96x384
Additional Storage:  3.2TB, 3.2TB, 3.2TB, 3.2TB, 3.2TB, 3.2TB, 3.2TB, 3.2TB

# bx2.metal.96x384
Additional Storage:  -
```

For ODF, choose a `d` flavor.

### The number in the flavor name is threads, not cores

`bx2d.metal.96x384` has **48 physical cores and 96 vCPUs**. The `96` is the thread count. Confirm with the CLI rather than reading it off the name:

```
$ ibmcloud ks flavor get --flavor bx2d.metal.96x384 --zone eu-de-1 --provider vpc-gen2
Cores:                         48
VCPUs:                         96
Additional Storage:            3.2TB, 3.2TB, 3.2TB, 3.2TB, 3.2TB, 3.2TB, 3.2TB, 3.2TB
```

This matters the moment you size VMs against `vmiCPUAllocationRatio` ([44 -- Set CPU, memory, quotas and placement for ROVS VMs](44-resource-management.md)). A guest vCPU is not a physical core, and the ratio is applied on top of that distinction, not instead of it.

### Check capacity before you commit

Bare metal capacity is not available in every zone at every moment. Confirm with `ibmcloud ks flavors --zone ZONE --provider vpc-gen2 | grep metal` before you plan a build, and be prepared to move zones.

## Step 4: Order the Cluster from the Console

1. In the IBM Cloud console, go to **Infrastructure** > **OpenShift virtualization**.
2. Click **Create cluster**.

    ![The ROVS ordering page. A "Before you begin..." panel gives the fixed settings: Orchestrator Red Hat OpenShift on IBM Cloud, Infrastructure VPC, Machine type Bare metal, Operating system Red Hat CoreOS (RHCOS), OpenShift version 4.21 or later, Networking plugin Open Virtual Network, and Virtualization add-on OpenShift Virtualization operator. Below it, Cluster details asks for the cluster name, resource group and tags. A Summary panel on the right prices three worker nodes at US$25.45/hr, an OVE license fee at US$0.89/hr and OpenShift Data Foundation at US$2,045.45/mo, for a total estimated cost of US$21,272.73 a month.](images/04/order-form-and-pricing.jpg)

    The total in the screenshot's Summary panel is the form's own estimate for its default selections, captured with the region set to United States. It **excludes** networking and bandwidth, and it excludes every usage-based charge. The real monthly cost is higher.
    <!-- ev: order-form-estimate -->
3. Review **Before you begin**. These settings are shown for information only and cannot be changed:
    - **Orchestrator**: Red Hat OpenShift on IBM Cloud
    - **Infrastructure**: VPC
    - **Machine type**: Bare metal
    - **Operating system**: Red Hat CoreOS (RHCOS)
    - **OpenShift version**: 4.21 or later
    - **Networking plugin**: Open Virtual Network
    - **Virtualization add-on**: OpenShift Virtualization operator. It is installed on every ROVS cluster.
4. Fill in **Cluster details**: the cluster name, the resource group and any tags. This section comes straight after **Before you begin**.
5. Select the **OpenShift version**. 4.21 or later is required. The newest supported version is selected and marked **Default**.
6. Configure **Virtualization integrations**. Each one has its own switch:
    - **Advanced Cluster Management** -- off. Turn it on if you want this cluster to be an ACM hub. Separately licensed.
    - **OpenShift Data Foundation** -- on, marked **Recommended** in the console ([ordering steps](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-cluster-create)), "Configured with default settings": Version 4.21.0, Plan **Advanced**, Storage type **Local Storage**. **Edit** opens the full ODF options, where Resource profile is **Performance**.
    - **File Storage for VPC** -- off, marked **Beta**. The alternative to ODF.
7. Select your **Virtual private cloud**. Only VPCs in regions that support ROVS clusters can be selected.
8. Configure the **Location**. Each zone has a switch and needs a subnet. The form starts with one zone switched on. A zone switched on with no subnet shows **Subnet required** and disables **Create**. At least three zones for high availability.
9. Configure the **Worker pool**. **Change flavor** lists only bare metal RHCOS flavors, by their dotted names (for example `bx2d.metal.96x384`), with **Filter flavors by recommended ODF settings** switched on (labels as in [IBM's ordering steps](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-cluster-create)). **Worker nodes per zone** starts at 3 and is multiplied by the number of zones: two zones gave 6 workers and doubled the estimate. **Worker pool encryption** encrypts the workers' disks with a KMS root key. On 7 December 2026 the form opened with it switched on and a key management instance already selected. If you don't use a key management service, switch it off before you click **Create**.
<!-- ev: console-form-encryption-defaults -->
10. Configure **Networking**:
    - **Network plugin** is fixed at Open Virtual Network.
    - **Network settings** -- **Both private & public endpoints** (selected) or **Private endpoint only**. With the public endpoint, a subnet without a public gateway raises a **No public gateway** warning.
    - **Internal registry** -- select or create an IBM Cloud Object Storage instance to back the cluster's internal registry. **You give it the instance; the cluster creates the bucket.** It appears as `roks-<clusterID>-<hash>` and you neither name it nor make it. In one account, a registry COS instance held one such bucket per cluster built there, each matching its cluster's ID. Do not create a bucket by hand and do not delete one whose cluster still exists. <!-- ev: registry-buckets -->
11. Configure **Security**:
    - **Outbound traffic protection** -- switched off.
    - **Cluster encryption** -- encrypts cluster secrets with a KMS root key. It was switched on when the form opened on 3 November and on 7 December 2026. The first time a cluster is given a key service, the form shows **Unable to load key management service root keys** while a new IAM authorization takes effect; wait a few minutes and refresh. If you don't use a key management service, switch it off. <!-- ev: console-form-encryption-defaults -->
    - **Ingress secrets management** -- optionally register a Secrets Manager instance.
    - **VPC security groups** -- optionally supply up to four custom security groups to replace the default VPC security group on all workers.
12. Review **Integrations**: Activity tracking, Logging, Monitoring and Workload Protection. These connect the cluster to IBM Cloud observability services; the virtualization operator and storage were chosen in steps 3 and 6.
13. Review the **Summary** and estimated cost. It lists the worker nodes, the OVE licence fee per worker, ODF, and every usage-based service the form has selected.
<!-- ev: console-form-walk -->
14. Click **Create**.

The cluster takes **30 to 45 minutes** to provision according to IBM, One build took hours; see [One build ran well beyond IBM's figure](#one-build-ran-well-beyond-ibms-figure). Monitor progress in the console.

## Step 5: Order the Cluster from the CLI

### In one run the CLI built a ROVS cluster with no storage and did not stop it

IBM states plainly: *"You must select at least one storage option (ODF or File Storage for VPC) to provision a Virtualization Service cluster."* That requirement is not enforced by `cluster create`. In one run, a create with no storage option named was accepted, built successfully, and reached `normal`. The resulting cluster had nothing to put a VM disk on:
<!-- ev: cli-no-storage -->

```
$ oc get storageclass
No resources found
```

There was no storage class of the wrong kind. There was none. A cluster in that state runs OpenShift Virtualization and could not create a single VM.

It was recoverable. Storage arrives as add-ons, so you enable them afterwards and the cluster becomes usable. But between `cluster create` returning and the add-ons finishing, the cluster looked healthy and was not.

So the choice is not console-versus-CLI. It is: make the storage choice at order time, or remember to make it immediately afterwards. The console makes forgetting impossible. The CLI does not.

IBM documents the ROVS ordering path as **console-only**: *"You can create a Virtualization Service cluster by using the console."*

There is no flag for it. `ibmcloud ks cluster create vpc-gen2 --help` lists no option that selects ODF or File Storage for VPC. (`--secondary-storage` is the flavor's local disk option, not this choice.) IBM's full CLI synopsis has no such flag either.
<!-- ev: cli-no-storage-flag -->

So the create command in this step orders the cluster but **cannot make a decision that Step 6 tells you is permanent**. You will have spent 30-45 minutes and a bare metal bill before you find out. The console order form asks for the storage choice.

If you do use the CLI, treat storage as a second, separate step and check it landed before you build anything on the cluster:

```bash
ibmcloud ks cluster addon ls --cluster $cluster_name
```

On a ROVS cluster with ODF, this listed `openshift-data-foundation` alongside the required `openshift-virtualization` add-on:

```
Name                        Version   Required   Health State
ibm-storage-operator        1.0       no         normal
openshift-data-foundation   4.21.0    no         normal
openshift-virtualization    4.21      yes        normal
```

Storage is delivered as an add-on, so `ibmcloud ks cluster addon enable` can add one afterwards. IBM documents no supported path to *switch* between ODF and File Storage for VPC once a cluster is in service, which is why Step 6 lists it as permanent.

### The create command

The CLI path is otherwise the same ROKS create command you would use for a standard cluster, with `--offering openshift-vs`.

```bash
ibmcloud login -r $region -g $resource_group

# Look up the IDs you need
vpc_id=$(ibmcloud is vpc $vpc_name --output json | python3 -c "import json,sys; print(json.load(sys.stdin)['id'])")
subnet_id=$(ibmcloud is subnet $subnet_name --output json | python3 -c "import json,sys; print(json.load(sys.stdin)['id'])")
cos_crn=$(ibmcloud resource service-instance $cos_instance_name --output json | python3 -c "import json,sys; print(json.load(sys.stdin)[0]['crn'])")
sg_id=$(ibmcloud is security-group $cluster_sg_name --output json | python3 -c "import json,sys; print(json.load(sys.stdin)['id'])")

# Create the cluster
ibmcloud ks cluster create vpc-gen2 \
  --name $cluster_name \
  --offering openshift-vs \
  --version $ocp_version \
  --flavor $flavor \
  --workers $workers_per_zone \
  --zone $zone \
  --vpc-id $vpc_id \
  --subnet-id $subnet_id \
  --cos-instance $cos_crn \
  --cluster-security-group $sg_id \
  --trusted-profile-id $trusted_profile_id \
  --pod-subnet $pod_subnet \
  --service-subnet $service_subnet \
  --operating-system RHCOS \
  --disable-outbound-traffic-protection \
  --kms-instance $kms_instance_guid \
  --crk $root_key_id
```

`--offering` accepts `kubernetes`, `openshift` and `openshift-vs`. Omit it and you get a standard OpenShift cluster; there is no way to convert one into the other afterwards.

Every flag after `--cos-instance` sets something that [Step 6](#step-6-what-you-just-decided-permanently) lists as permanent, or that is permanent once set. Leave one out and you get IBM's default for the life of the cluster. `--kms-instance` and `--crk` are optional. They encrypt cluster secrets with your own Key Protect root key.

Confirm the request was accepted, and watch it build:

```bash
# Confirm the request was accepted
ibmcloud ks cluster ls

# Watch it build
ibmcloud ks cluster get --cluster $cluster_name
```

### The CLI creates a single-zone cluster

`ibmcloud ks cluster create vpc-gen2` attaches one subnet in one zone. To build a multizone cluster, either use the console, or create the cluster and then add zones:

```bash
ibmcloud ks zone add vpc-gen2 \
  --cluster $cluster_name \
  --zone eu-de-2 \
  --subnet-id SUBNET_ID_IN_ZONE_2 \
  --worker-pool default
```

### There is no `--entitlement` on a ROVS cluster

ROVS is OVE-licensed only. BYOL and Cloud Pak entitlements are not supported, and IBM states the `entitlement` parameter cannot be specified when creating Virtualization Service clusters or worker pools. If you have an existing OpenShift entitlement you were hoping to apply, you need a standard cluster.

## Give the cluster a trusted profile, or File Storage for VPC will not work

A **trusted profile** is an IAM identity that the cluster's own components use to call other IBM Cloud services. The File Storage for VPC driver uses it to create file shares. Without one, or with one that has no trust link, volumes do not bind. [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) records the exact error and the fix.

`--trusted-profile-id` sets it when you order. IBM also documents two ways to set it afterwards: on the cluster, or as a default for every cluster later created in a resource group. See [Configuring a trusted profile for cluster components](https://cloud.ibm.com/docs/openshift?topic=openshift-configure-trusted-profile). Both use `ibmcloud oc experimental` commands.

Whichever way you set it, it is one-way. IBM: *"Once you add a trusted profile to a cluster, it cannot be removed and you cannot resume using an API key for your resources."*

On a ROVS cluster that took its profile from the resource group default, with the two trust links from [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) added, a File Storage for VPC volume bound within a minute.
<!-- ev: trusted-profile -->

On a standard (non-ROVS) cluster whose profile came from `experimental trusted-profile set`, the VPC Block driver could not create volumes. Its log said `volume_resource_group_not_found` for the cluster's own resource group, which exists. The profile held one policy, for the cluster service (`containers-kubernetes`). Two more policies fixed it: **Viewer** on the resource group, and **Editor** on VPC Infrastructure Services (`is`) in that group. After the controller pod restarted, a 10 GiB `ibmc-vpc-block-10iops-tier` claim bound within 60 seconds. The same request made with an API key had worked before the fix.
<!-- ev: trusted-profile-block -->

`experimental trusted-profile set` on a standard (non-ROVS) hub cluster created the credentials secret. The `ibmcloud ks experimental trusted-profile` commands carry an expiry date in their help text.
<!-- ev: trusted-profile-not-run -->

Check it with `ibmcloud ks cluster get --cluster $cluster_name --output json` and read `trustedProfileID`. The `experimental trusted-profile get` command reported "not configured" for a cluster that was ordered with `--trusted-profile-id`, and whose File Storage for VPC volumes bound through that profile in [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md). So do not trust that command's answer on its own.
<!-- ev: trusted-profile-get -->

## Step 5b: Ordering from Terraform

Terraform can create a ROVS cluster. The whole difference from a standard ROKS cluster is one argument on `ibm_container_vpc_cluster`:

```hcl
offering = "openshift-vs"
```

### Check your provider version first: the 1.x line does not have this argument

On IBM provider **v1.89.0** the same configuration failed at `terraform validate`, before it ever reached IBM:
<!-- ev: terraform-v1-provider -->

```
on main.tf line 83, in resource "ibm_container_vpc_cluster" "rovs":
  83:   offering = "openshift-vs"

An argument named "offering" is not expected here.
```

No resource in v1.89.0 exposes an `offering` attribute at all. Support was added by [PR 6842](https://github.com/IBM-Cloud/terraform-provider-ibm/pull/6842), *"Support cluster offering selection at VPC cluster creation"*, in provider **2.3.0-beta0**. The minimal configuration in this step is validated against **v2.6.1**.

Pin `version = "~> 2.6"` or later. A stale pin does not silently build the wrong thing here: it fails loudly, which is the good case. The bad case is next.

### Omitting `offering` silently builds a standard ROKS cluster

The attribute is **optional and computed**, and its default is a standard cluster. So a configuration that simply does not mention it produces an ordinary ROKS cluster that looks plausible, takes the same 30-45 minutes, and bills the same bare metal. It has none of the virtualization add-on, and it has VSI worker pools and VPC block storage available to it, both of which ROVS forbids.

This is not hypothetical. Widely-copied IBM Terraform examples, including the `terraform-ibm-modules/base-ocp-vpc/ibm` module, build standard ROKS and set no `offering`. If you started from one of those, **you have a standard cluster**, whatever the directory is called. Check with `ibmcloud ks cluster get -c <name> | grep -i offering`, which reports `openshift-vs` on a real ROVS cluster.

A minimal, validated configuration:

```hcl
terraform {
  required_version = ">= 1.5"
  required_providers {
    ibm = {
      source  = "IBM-Cloud/ibm"
      version = "~> 2.6"          # 1.x does NOT support offering
    }
  }
}

resource "ibm_container_vpc_cluster" "rovs" {
  name              = "${var.prefix}-cluster"
  vpc_id            = ibm_is_vpc.vpc.id
  resource_group_id = data.ibm_resource_group.rg.id
  cos_instance_crn  = ibm_resource_instance.cos.crn

  # The one line that makes this OpenShift Virtualization Service.
  offering = "openshift-vs"

  kube_version     = "4.21_openshift"
  flavor           = "mx3d.metal.64x512"   # must be a ROVS-capable flavour -- see Step 3
  worker_count     = 3
  operating_system = "RHCOS"

  # Permanent once the cluster exists -- see Step 6. The provider defaults the
  # first to false, while every ROVS cluster runs with it disabled.
  disable_outbound_traffic_protection = true
  pod_subnet                          = var.pod_subnet
  service_subnet                      = var.service_subnet
  security_groups                     = [ibm_is_security_group.cluster.id]

  zones {
    name      = var.zone
    subnet_id = ibm_is_subnet.cluster.id
  }

  # Bare metal provisioning is slow. The default 20-minute timeout is not enough.
  timeouts {
    create = "3h"
    delete = "2h"
  }
}
```

### Results of the Terraform configuration

`terraform validate` passed on provider v2.6.1, and `terraform plan` against a live IBM Cloud account resolved the whole configuration and reported `Plan: 5 to add`. The cluster resource showed `offering = "openshift-vs"`, `flavor = "mx3d.metal.64x512"` and `operating_system = "RHCOS"`. The same configuration failed `validate` on v1.89.0.
<!-- ev: terraform-verified -->

The minimal configuration also passed `terraform validate` on provider v2.6.2. The cluster resource was checked against a real ROVS cluster: the cluster built by [Step 5](#step-5-order-the-cluster-from-the-cli) was imported with `terraform import`, and `terraform plan` was run against it. The import recorded `offering = "openshift-vs"`, and the plan raised no difference on it, the VPC or the resource group.
<!-- ev: terraform-import -->

The import recorded less than it looks. It did not record the flavor, worker count, zone, operating system, Object Storage instance or outbound traffic protection; the plan listed all of them as new values to set. So the import cannot tell you whether this page's values for those match a real cluster. It did show one real gap: without an explicit setting, the provider sends `disable_outbound_traffic_protection = false`, while the real cluster reports it disabled. The minimal configuration sets it explicitly.

A DR cluster was created from this resource with other values, on provider v2.6.2. `terraform apply` finished in **52 minutes 40 seconds** with no errors, and a plan straight afterwards showed no difference on the cluster. The cluster reported `openshift-vs`, three `mx3d.metal.64x512` workers `normal`, and the `openshift-virtualization` and `ibm-storage-operator` add-ons, and no storage, exactly as the CLI order in Step 5 produced. The 3-hour timeout was enough here. It needed three attempts; the two failures are described under [Interrupting the apply leaves a cluster Terraform does not know about](#interrupting-the-apply-leaves-a-cluster-terraform-does-not-know-about) and [Region](#region).
<!-- ev: terraform-apply -->

## After the Terraform apply

### Terraform cannot set a trusted profile; add it straight after the apply

`ibm_container_vpc_cluster` has no argument for a trusted profile (checked against the v2.6.2 schema). Without one, File Storage for VPC does not work; see [Give the cluster a trusted profile, or File Storage for VPC will not work](#give-the-cluster-a-trusted-profile-or-file-storage-for-vpc-will-not-work). IBM documents two ways to add it outside Terraform:

```bash
# Before the apply: every cluster later created in the resource group gets this profile
ibmcloud oc experimental trusted-profile default set --region $region \
  --resource-group $resource_group_id --trusted-profile $trusted_profile_id

# Or after the apply, on the one cluster
ibmcloud oc experimental trusted-profile set --cluster $cluster_id \
  --trusted-profile $trusted_profile_id
```

Both are one-way. Setting it after the apply worked on an ACM hub, a standard (not ROVS) cluster built by Terraform. `trusted-profile set` returned `OK`. The `ibm-cloud-credentials` secret, which IBM's RHACM page says to wait for, appeared in `kube-system` about 2.5 minutes later, and `ibmcloud ks cluster get` then reported the profile. The resource group default worked on a ROVS cluster. It was set between two applies: first everything except the cluster, then the cluster. The cluster reported the profile as its `trustedProfileID` as soon as its workers were ready.
<!-- ev: terraform-trusted-profile -->

### Interrupting the apply leaves a cluster Terraform does not know about

With provider v2.6.2, an apply was stopped 80 minutes into the cluster create, because its workers had failed for lack of capacity. Terraform exited cleanly with `Error: execution halted`, but its state held **no** cluster. The cluster still existed at IBM, under the name and subnet the next apply needed.
<!-- ev: terraform-interrupted-apply -->

If you stop an apply during the create, list your clusters before you apply again. Delete the leftover with `ibmcloud ks cluster rm`, or bring it into the state with `terraform import`.

### Terraform does not solve the storage problem either

[Step 5](#step-5-order-the-cluster-from-the-cli) explains that the CLI has no flag for choosing ODF versus File Storage for VPC. Terraform is in the same position: `ibm_container_vpc_cluster` has no argument for it, and the choice is one of the permanent ones in [Step 6](#step-6-what-you-just-decided-permanently). Storage arrives as an add-on, so it is a second step you take afterwards and verify:

```bash
ibmcloud ks cluster addon ls --cluster $cluster_name
```

If your requirement is ODF from birth on a production cluster, the console remains the path that lets you say so at order time.

## Step 6: What You Just Decided Permanently

Everything in this table is fixed for the life of the cluster. There is no in-place change and no support path to alter it. The fix is a new cluster.

| Decision | Why it is permanent |
|---|---|
| **`--offering openshift-vs`** | A standard cluster cannot be converted to a Virtualization Service cluster, or the reverse. |
| **Storage: ODF or File Storage for VPC** | Chosen at create time. At least one is mandatory. IBM does not document a path to switch. |
| **Bare metal, RHCOS, OVN-Kubernetes, MTU** | Configured automatically and, in IBM's words, "cannot be changed after deployment". |
| **Outbound traffic protection off** | This series' cluster reported `outboundTrafficProtection: disabled`. IBM documents `ibmcloud oc vpc outbound-traffic-protection enable` for 4.15 and later VPC clusters; not run on ROVS. |
| **Trusted profile, once added** | Can be added at order time or later, but IBM states it *"cannot be removed"*, and the cluster cannot go back to using an API key. |
| **Cluster security groups** | Security groups applied at the cluster level cannot be added or removed later. You can edit the *rules* in them, but not swap the groups. Get this wrong and the fix is to delete the cluster and start again. |
| **Pod and service subnets** | Set at create time. Overlapping an on-premises range you later need to reach is a rebuild. |
| **Subnet size** | The number of IP addresses in a VPC subnet cannot be changed after creation. |
| **ODF failure domain and flexible scaling** | Determined automatically at initial ODF deployment from the zone layout, and cannot be changed afterwards. A single-zone cluster gets a `host` failure domain; a multizone cluster gets `zone` and must then grow in multiples of three. |

Table: Order choices that are fixed for the life of the cluster

Choices you *can* change later include the number of workers, the number of worker pools, adding zones, the cluster version, and the rules inside your security groups.

## Step 7: Verify the Cluster

The console's own overview is the quickest check that you got a ROVS cluster and not an ordinary one:

![The cluster overview page for the lab production cluster. Four status cards read Worker node status 3 of 3 Healthy, Add-on status 4 of 4 Healthy, Master status Normal and Ingress status Healthy. Cluster details give Version 4.21.35_1537, Infrastructure VPC Gen2, Master location Frankfurt, Worker zones eu-de-3, Network plugin OVN, and Offering "Red Hat OpenShift Virtualization Service".](images/04/cluster-overview-offering.jpg)

The line that settles it is Offering: `Red Hat OpenShift Virtualization Service`. A standard OpenShift cluster does not carry it. The left-hand menu has no **Add-ons** entry; on ROVS the add-ons are reached from the status card, not from their own page.

Once the cluster reaches **Normal** with master status **Ready**:

```bash
ibmcloud ks cluster config --cluster $cluster_name --admin

oc get nodes -o wide
oc get clusterversion

# The three add-on-managed operators
oc get csv -n openshift-cnv
oc get csv -n openshift-nmstate
oc get csv -n openshift-operators

# The HyperConverged CR -- PHASE should be Deployed
oc get hyperconverged -n openshift-cnv

# Add-on health
ibmcloud ks cluster addon ls --cluster $cluster_name
```

From the console, check **Ecosystem** > **Installed Operators** (you may need **Show default projects**), then click **Virtualization** in the left-hand navigation. The Virtualization pages load without prompting you to install anything.

If you chose ODF, also check **Storage** > **Data Foundation** for a **Resiliency** of **Healthy**, and confirm under **Storage** > **StorageClasses** that `ocs-storagecluster-ceph-rbd-virtualization` is marked as the default for VirtualMachines.

[02 -- Check the nodes and operators of a ROVS cluster](02-exploring-your-cluster.md) covers this verification in full.

### What a new cluster has on day one

This table shows a cluster right after the CLI order in Step 5, before any other change:

| | What it had |
|---|---|
| Workers | 3 x `mx3d.metal.64x512`, RHCOS, all in one zone, one worker pool named `default` |
| Add-ons | `openshift-virtualization` (required) and `ibm-storage-operator`. Nothing else |
| Storage | **None.** No storage classes, no snapshot classes, no ODF. See the Step 5 warning |
| Pod and service networks | Exactly the `--pod-subnet` and `--service-subnet` values from the order |
| ACM | Not installed |
| API server audit webhook | Not configured |
| Multi-network policy (`useMultiNetworkPolicy`) | `false` |
| VNIs attached to workers | None |

Table: The state of a cluster ordered with the CLI, before any other change

Storage arrived only when the ODF and File Storage for VPC add-ons were enabled after the order. [05 -- Understand what the virtualization add-on does on ROVS](05-the-virtualization-addon.md) lists the operators the required add-on installs.
<!-- ev: day-one-storage -->

!!! warning "Count the NVMe disks before you build anything on the cluster"
    IBM documents a known issue: after provisioning, some NVMe drives on Red Hat OpenShift Kubernetes Service bare metal nodes do not mount. IBM's own example shows 3 missing disks on a node that has 8 NVMe disks in total.

    Nothing fails loudly when this happens. ODF simply comes up with less capacity than you paid for, and you find out later.

    In one run this was worse than IBM's example. On a new three-worker `mx3d.metal.64x512` cluster in `us-south-1`, **two of the three workers had none of their four 7.68 TB data disks**, only the boot disk. The disk controllers were missing from `lspci` entirely, with no NVMe error in `dmesg`. IBM's recovery, a PCI rescan, found nothing, and a worker reboot did not bring them back.
    <!-- ev: nvme-disks -->

    ODF on that cluster then came up with **one** OSD and reported `Error`, while the ODF add-on reported `Addon Ready`. The missing disks were not the reason for the single OSD. The next cluster had all 24 of its disks and still got one OSD. The cause is the add-on's `numOfOsd` parameter, which defaults to `1`. Set it to the total number of data disks in the cluster when you enable ODF (see [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md), which says so), or patch it afterwards with `oc patch ocscluster ocscluster-auto --type merge -p '{"spec":{"numOfOsd":N}}'`.

    Patch only `numOfOsd`. A patch that also lowered `osdSize` from its `512Gi` default to `1Gi` was refused as a whole: IBM's operator logged `Decreasing OSD size not allowed`, and **nothing changed**, while the `oc patch` itself reported success. `osdSize` has no effect with local disks, so leave it alone. With `numOfOsd` set to 24 on its own, all 24 OSDs came up and Ceph reached `HEALTH_OK` about seven minutes later. The `Additional Storage` line from `ibmcloud ks flavor get` tells you how many disks each worker should have; check each node has them.

    Sources: [Known issues for ODF workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-known-issues-for-odf-workloads) and [Troubleshooting ODF workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-troubleshooting-odf-workloads). Both are in IBM's Virtualization Solutions collection, which is guidance rather than product documentation. The recovery procedure is specific and there is no equivalent elsewhere.

## Troubleshooting

| Symptom | What to do |
|---|---|
| **Cluster creation fails with a capacity error** | Bare metal capacity was not available in your zone. Re-run `ibmcloud ks flavors --zone ZONE --provider vpc-gen2 \| grep metal` and try a different zone. |
| **Workers show `provision_failed`: `Insufficient capacity within the selected zone`** | With `bx2d.metal.96x384` in `us-east-1`, the order was accepted, the flavor was listed for the zone, and all three workers had failed when checked about 20 minutes in. **A listed flavor is not free capacity, and nothing shows capacity in advance.** The create itself does not fail, so `terraform apply` keeps waiting until its timeout. Check `ibmcloud ks worker ls` early rather than waiting for the apply. Delete the cluster and order in another zone. <!-- ev: troubleshooting-capacity --> |
| **`Could not find flavor in the requested zone. (E4e5b)`** | You almost certainly used the hyphenated VPC profile name. Convert `bx2d-metal-96x384` to `bx2d.metal.96x384`. |
| **Worker nodes fail to provision** | Check that your subnets have enough free IP addresses, that they avoid the reserved CIDRs, and that your IAM roles are correct. |
| **Pre-configured components do not install** | Check the cluster and add-on state with `ibmcloud ks cluster get --cluster $cluster_name --show-resources` and `ibmcloud ks cluster addon ls --cluster $cluster_name`. |

Table: Ordering symptoms and what to do

```bash
ibmcloud ks cluster get --cluster $cluster_name --show-resources
ibmcloud ks cluster addon ls --cluster $cluster_name
```

## Next steps

- [05 -- Understand what the virtualization add-on does on ROVS](05-the-virtualization-addon.md) -- what the add-on installed and how it will update itself.
- [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md) -- the full constraint list.
- [02 -- Check the nodes and operators of a ROVS cluster](02-exploring-your-cluster.md) -- your first hands-on tour.
- [30 -- Create your first VM on ROVS with the console and oc](30-your-first-vm.md) -- once the cluster is healthy.
