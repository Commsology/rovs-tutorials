# Allocate ROVS worker costs to teams with chargeback queries
<!-- evidence: executed cluster=local date=2026-09-11 -->
<!-- style: v1 -->

Read a ROVS invoice, then divide its fixed worker cost across teams with labels, KubeVirt PromQL queries and the Cost Management Metrics Operator.

<!-- ev: billing-run -->
<!-- ev: billing-run-opening -->

Other teams' names in the captured output on this page are replaced with this series' example names (`my-vms`, `vdi-project`, `centos7-vm-01`). Only the names changed. Every other value is as captured, except that real account spend is redacted.

Finance wants a number per business unit, and the hypervisor gives a number per host. vRealize Operations bridged that gap by metering VMs and dividing the cluster's cost across them. This chapter builds the same bridge on ROVS, with an approximate mapping to vRealize Operations for orientation, not an IBM statement.

The chapter works in the opposite order to most cost tutorials, because on this platform **the bill is decided before you create a single VM**. Start with what IBM charges, then work down to how you divide it.

Two things follow from that ordering:

- The number of VMs you run has **no effect on your invoice**. Chargeback here is the division of a fixed cost, not the metering of a variable one.
- The obvious Kubernetes cost metric, `kube_pod_container_resource_requests`, **understates a VM's CPU by a factor of ten** on a default ROVS cluster. A chargeback report built on it is wrong in a way that looks plausible.

![Diagram: In a ROVS cluster, a policy requires cost labels on VMs, a quota caps a team, and the Cost Management Metrics Operator packages the VM usage and uploads it to Cost Management.](images/49/cost-labels-chargeback.drawio.svg)

[Download the diagram](images/49/cost-labels-chargeback.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The `ValidatingAdmissionPolicy` `require-vm-cost-labels` rejects VMs without the labels.
2. The `ResourceQuota` `team-alpha-quota` in `team-alpha-production`.
3. The VM `inventory-db-01` carries the cost labels.
4. The Cost Management Metrics Operator uploads every six hours.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **OVE** (OpenShift Virtualization Engine): the licence ROVS is charged under, per instance-hour per bare metal worker.
- **BYOL**: bring your own licence.
- **OCP** (OpenShift Container Platform): the subscription that container-based user applications need, which the OVE entitlement does not cover.
- **RHACM** (Red Hat Advanced Cluster Management): a product that sits in neither the OVE nor the OCP column of IBM's comparison.
- **ODF** (OpenShift Data Foundation): the storage on ROVS. It runs on the local NVMe of the bare metal workers. **ODF Advanced** is billed as a separate line.
- **OSD** (object storage daemon): the Ceph storage process that ODF backs with a local disk.
- **CRN** (Cloud Resource Name): the identifier on an IBM Cloud usage line. The ODF line's CRN carries the cluster ID.
- **VMI** (VirtualMachineInstance): a running VM. A stopped VM has a `VirtualMachine` object but no VMI.
- **PromQL**: the Prometheus query language used for the chargeback queries.
- **Koku**: the open-source project that Red Hat Cost Management runs.
- **CEL** (Common Expression Language): the language of the expression in a `ValidatingAdmissionPolicy`.
- **OLM** (Operator Lifecycle Manager) and **CSV** (ClusterServiceVersion): OLM creates the CSV as the result of resolving an operator's Subscription.
- **vROps**: vRealize Operations.

## What you are billed for

ROVS is licensed exclusively under OVE, charged **per instance-hour per bare metal worker**. There is no other licensing option:

> BYOL and Cloud Pak entitlements are not supported. The `entitlement` parameter cannot be specified when creating Virtualization Service clusters or worker pools.

([IBM: ROVS limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations)).
<!-- ev: byol-quote-source -->

That sentence removes three levers a VMware administrator normally reaches for when a virtualisation bill is too high. You cannot bring an existing Red Hat subscription. You cannot apply Cloud Pak entitlement. And IBM states that the `entitlement` parameter cannot be specified for these clusters.

### The unit of cost is the worker-hour

An idle ROVS cluster with zero virtual machines costs the same as the same cluster running two hundred of them. The bill covers three bare metal workers being switched on, not what they are doing.

Roughly equivalent to a per-CPU or per-core vSphere entitlement, where consolidating VMs saves licence spend (an approximate mapping for orientation, not an IBM statement). Here, consolidation saves money only if it lets you **remove a worker**. ROVS has a hard floor of three workers, six for production ODF (see [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md) and [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md)).

The cost-reduction question on ROVS is therefore "can we fit this estate onto fewer workers?", not "can we shrink this VM?".

### What the OVE entitlement covers

[47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md#the-ove-licence-boundary-read-this-before-you-build) sets out IBM's full OVE-versus-OCP comparison table and is the reference for it. Three points bear directly on a cost conversation:

| Point | Consequence for your budget |
|---|---|
| User Workload Monitoring, Platform Logging and **OpenShift GitOps** are entitled **for VMs only** | You can run all three against your VM estate at no extra licence cost. Point any of them at a container-based user application and you are outside the entitlement. |
| Container-based **user application** hosting is not entitled at all | "We will also run our microservices on this cluster" is not a saving. It is a second cluster on a full OCP subscription. |
| RHACM sits in neither the OVE nor the OCP column | Multi-cluster observability, right-sizing dashboards and the RHACM-based DR design in [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md) all need a licence you have not bought yet. |

Table: Three points of the OVE entitlement that affect a budget

### An installed operator is not an entitled one

On the live ROVS cluster used for this chapter, OpenShift Pipelines (`openshift-pipelines-operator-rh` v1.23.2) was installed and running. CI/CD Pipelines is not in the OVE column.
<!-- ev: pipelines-installed -->

Nothing in OperatorHub enforces your entitlement. Before a licence review, run `oc get csv -A` and reconcile the result against the table in [47](47-observability-and-logging.md#the-ove-licence-boundary-read-this-before-you-build). The remedy for an out-of-entitlement operator is either uninstalling it or buying a subscription, and both are budget events.

## The shape of a real invoice

`ibmcloud billing resource-instances-usage` was run read-only against a shared ROVS test cluster, a three-worker `mx3d.metal.64x512` cluster in `eu-de`. The dollar amounts and quantities in the table are redacted, because this account's actual spend is not for publication. The shape of the output, which is what matters for building your own report, is as shown.
<!-- ev: billing-shape -->

| Billing instance name | Plan | Metric | Quantity | Cost |
|---|---|---|---|---|
| `<clusterID>_kube-...-<node-1>` | Red Hat OpenShift on IBM Cloud VPC Worker - `mx3d.metal.64x512.roks` | `INSTANCE_HOURS` | *[redacted]* | *[redacted]* |
| `<clusterID>_kube-...-<node-2>` | (same) | `INSTANCE_HOURS` | *[redacted]* | *[redacted]* |
| `<clusterID>_kube-...-<node-3>` | (same) | `INSTANCE_HOURS` | *[redacted]* | *[redacted]* |
| `openshift-data-foundation-advanced-<clusterID>` | OpenShift Data Foundation Advanced | `INSTANCES` (`BAREMETAL_SERVER_MONTHLY`), field `rateable_quantity` present | *[redacted]* | *[redacted]* |
| `<clusterID>` | Red Hat OpenShift on IBM Cloud Cluster | `INSTANCE_HOURS` | *[redacted]* | **$0** |

Table: Billing lines for a three-worker ROVS cluster, amounts redacted

Four things follow from that shape, and none is a dollar figure.
<!-- ev: billing-shape -->

- **One billing instance per worker, named after the node.** The instance name is `<clusterID>_<node name>`, and the node name is what `oc get nodes` prints. That correspondence is the only reliable bridge between an invoice line and a machine you can log in to. Use it.
- **The OVE licence is not a separate line on the invoice.** There was no row labelled "OpenShift Virtualization Engine" in `resource-instances-usage` output. The hardware and the entitlement arrived together, folded into a single `INSTANCE_HOURS` rate against a per-flavour worker plan. IBM's public price list, covered in [IBM's public list price](#ibms-public-list-price), shows the two broken out as distinct catalog metrics, and the invoice does not surface that split. To separate hardware from licence for an internal cost model, use the catalog; the invoice does not show it.
- **The cluster itself is free.** The `Red Hat OpenShift on IBM Cloud Cluster` plan billed its `INSTANCE_HOURS` at **$0**. The managed control plane costs nothing; the workers cost everything.
- **ODF Advanced is billed separately.** [47](47-observability-and-logging.md#the-ove-licence-boundary-read-this-before-you-build) records the ODF line from an invoice; the SKU question (Essentials versus Advanced) remains open: Red Hat's SKU table excludes ODF from both the OVE and the OCP column, and IBM's pricing text covers only the NVMe hardware. On the invoice examined, it was a distinct instance named `openshift-data-foundation-advanced-<clusterID>` on the plan `container.kubernetes.roks.odf.advanced`, metered in `BAREMETAL_SERVER_MONTHLY`.

## How ODF Advanced is billed

### Read the ODF rate off rateable_quantity

The `quantity` field on the ODF line was the worker count. The field multiplied by the rate is `rateable_quantity`. On the invoice checked it worked out to 3 servers times the number of calendar days the cluster existed in that month: not 30 or 31 flat, and not the workers' `INSTANCE_HOURS`. A cluster created partway through the month billed a `rateable_quantity` matching the days from creation to month end, not a full month.
<!-- ev: odf-rateable -->

Dividing a part-month invoice total by the worker count and calling the answer "per month" **understates** the true monthly ODF rate, because it divides a full month's worker count into a partial month's dollars. Do the arithmetic the other way: rate = cost ÷ `rateable_quantity` (server-days), then multiply by 30 or 31 to get a monthly figure. The public list price in [IBM's public list price](#ibms-public-list-price) gives a number for a budget.

### ODF is not prorated to how long the cluster ran

The same account, in the same month, carried a second ODF line, for a cluster whose workers had been running only a few days. That cluster's `rateable_quantity` for ODF was for a **full month of server-days (3 workers x every day in the month)**, not scaled down to its few days of compute. In relative terms, on that cluster **ODF cost more than every hour of worker compute it ever billed, combined.** These are two observed lines, and the difference between them (prorated to the days from creation in one, a full month in the other) is not explained.
<!-- ev: odf-not-prorated -->

If you spin ROVS clusters up and down (a PoC, a burst environment, a rebuild after a failed configuration), budget ODF on **calendar days in the month**, not on cluster uptime. A cluster that ran only a few days still carried a full month of server-days.

### The unit name corroborates it, and the line is attributable to a cluster

Account usage read mid-month showed the ODF line:
<!-- ev: odf-unit-20-sept -->

```
resource_instance_id : crn:...:containers-kubernetes:eu-de:a/<account>:<CLUSTER-ID>:storage-odf:odf-advanced
resource_instance_name: openshift-data-foundation-advanced-<CLUSTER-ID>
plan_name            : OpenShift Data Foundation Advanced
metric INSTANCES  unit BAREMETAL_SERVER_MONTHLY  rateable 90  cost 1329.55
```

The unit was `BAREMETAL_SERVER_MONTHLY` and the quantity was 90 for a three-worker cluster that existed for all of a thirty-day month. 3 x 30 = 90. The quantity is worker-days on the calendar, and the unit says as much.

The line carries the cluster ID in its CRN, so ODF charges can be attributed to a specific cluster without guessing. A deleted cluster's details can no longer be read back, which is why an earlier attempt to settle the proration rule failed.

### The ODF line does not appear straight away

A second cluster in the same account, read **five days after it was created**, showed its three workers billing `INSTANCE_HOURS` (about 100 hours each) and **no ODF line at all** in account usage.
<!-- ev: odf-line-delay -->

Do not read "no ODF charge yet" as "ODF is not being billed". On this evidence the ODF line is written later in the month.

<!-- ev: odf-deleted-cluster-search -->
<!-- ev: odf-deleted-cluster-search-wording -->

## IBM's public list price

The IBM Cloud Global Catalog pricing API is public and unauthenticated. Both tables are IBM's published rate-card prices, not this account's rate.
<!-- ev: list-price-heading -->

A query for the `eu-de` deployment of plan `containers.kubernetes.vpc.mx3d.metal.64x512.roks`, the plan ID this invoice uses, returned two `INSTANCE_HOURS`-metered components, both effective from 2026-09-01:
<!-- ev: list-price -->

| Catalog metric | Charge unit | USD list price (eu-de) |
|---|---|---|
| `part-roks.vpc.mx3d.metal.64x512` | `INSTANCE_HOURS` | **$8.70 / instance-hour** |
| `part-roks.rove.instance` | `ROVE_INSTANCE_HOURS` | **$0.30 / instance-hour** |

Table: Catalog components of the mx3d.metal.64x512 worker plan

The same query against plan `container.kubernetes.roks.odf.advanced` in `eu-de` returned two components (`effective_from: 2026-09-01`):
<!-- ev: odf-list-price -->

| Catalog metric | Charge unit | Displayed as | USD list price (eu-de) |
|---|---|---|---|
| `part-roks.odf-advanced-bm` | **Instance** | `BAREMETAL_SERVER_MONTHLY` | **$681.82 per bare metal server per month** |
| `part-roks.odf.advanced-vsi` | **Virtual Server-Hour** | `VIRTUAL_SERVER_VCPU_HOURS` | **$0.00725 per hour** |

Table: Catalog components of the ODF Advanced plan

### Why ODF does not follow uptime on ROVS

The two metrics are priced in different units, and only one of them has a clock in it. On **virtual servers**, ODF is metered per Virtual Server-Hour, so it prorates the way compute does. On **bare metal**, which is every ROVS cluster, the charge unit is an Instance, displayed as a monthly server unit. There is no hourly metric to prorate against.

So the behaviour on the invoice is not an anomaly or a billing error. It matches this rate card: on bare metal ODF is a per-server monthly charge, and how long the cluster ran is not an input to it.

Query the catalog yourself before budgeting, since list prices change and an account may carry a different negotiated rate. `$681.82` a month works out to roughly **$22-23 a day** depending on the month's length, for comparison with the server-day mechanism in [How ODF Advanced is billed](#how-odf-advanced-is-billed).

One invoice in one account is evidence about that account's usage pattern, not a price list. The existence and shape of the ODF Advanced line are settled: it is separate, it is per bare metal server, it is metered in server-days, and it does not follow cluster uptime. Confirm any rate you use in a business case with IBM at the time, and do not copy it from here indefinitely. Do not plan a ROVS budget that assumes ODF is bundled into the worker rate.

ODF is not optional on a ROVS cluster built with it, so this line cannot be removed. See [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md).

## What is not on the bill

Several expected line items do not appear on a ROVS bill.

| Expected line item | Reality on ROVS |
|---|---|
| **VPC Block Storage volumes for ODF OSDs** | **Not deployed.** ODF on ROVS uses **local NVMe** on the bare metal workers. On the cluster checked, every OSD is backed by a `localblock` local PV of 7153Gi. There are no `is.volume` line items for storage, and `ibmcloud is volumes` will not show your VM disks. |
| Per-VM hypervisor licence | None. The entitlement is per worker. |
| Guest operating system licences | **Yours to supply.** RHEL guest subscriptions are explicitly outside OVE, and Windows licensing is your responsibility. This is a real cost that does not appear on an IBM invoice at all. |
| Storage capacity charges for VM disks | None per-GB. The NVMe is part of the bare metal flavour you chose. Your ceiling is physical, not financial. |

Table: Line items that do not appear on a ROVS bill
<!-- ev: no-volume-lines -->

### Do not use ibmcloud sl to look for your workers

`ibmcloud sl hardware list` addresses **Classic** infrastructure. ROVS workers are **VPC bare metal servers held in IBM's account**, not yours, so they are never in its output. It also teaches a mental model in which you own the hardware, which misleads every later billing and networking question.

It may well return rows, which is the trap. On the account used for this chapter it listed three Classic ESX hosts in `fra02` that have nothing to do with the ROVS cluster, and `ibmcloud is bare-metal-servers` listed one VPC bare metal server that is likewise not a cluster worker. Output is not confirmation; check the names against `oc get nodes` before you believe any of it.
<!-- ev: sl-trap -->

The only inventory that includes the actual workers is the billing API and `ibmcloud ks worker ls`.

## Read the bill with the billing CLI

The `ibmcloud billing` plug-in offers four commands. There is no `resource-usage-report` command, no `--month` flag and no `--type` flag; the month is `-d YYYY-MM` throughout.
<!-- ev: billing-cli -->

```bash
# What commands exist -- check this rather than trusting a tutorial
ibmcloud billing --help
```

```
COMMANDS:
  account-usage              Show monthly usage of the current account
  enterprise-usage           Get enterprise usage reports
  resource-group-usage       Show monthly usage for a resource group
  resource-instances-usage   Show monthly resource instances usage of the current account
```

Account-level summary, which is where you find the OVE worker total:

```bash
# Every billed service for the month, as JSON
ibmcloud billing account-usage -d 2026-08 -o JSON

# Just the Kubernetes Service plans -- the ROVS worker and ODF lines
ibmcloud billing account-usage -d 2026-08 -o JSON \
  | jq -r '.Usage.resources[]
           | select(.resource_id == "containers-kubernetes")
           | .plans[]
           | "\(.plan_name): $\(.cost | round)",
             (.usage[] | "    \(.metric) = \(.quantity | floor) \(.unit)")'
```

Per-instance detail, which lets you attribute cost to a named cluster and a named worker node:

```bash
# One row per billing instance. Note the instance name contains the cluster ID
# and, for workers, the node name that `oc get nodes` prints.
ibmcloud billing resource-instances-usage -d 2026-08 -o JSON \
  | jq -r '.[]
           | select(.resource_id == "containers-kubernetes")
           | "\(.resource_instance_name)  [\(.plan_name)]  rg=\(.resource_group_name)  $\((.usage | map(.cost) | add) | round)"'
```

Resource-group scoping, if the cluster is in its own resource group. The group name is a positional argument, not a flag:

```bash
# Correct
ibmcloud billing resource-group-usage rovs-prod-rg -d 2026-08

# Wrong -- there is no --resource-group-name flag on this command
# ibmcloud billing resource-group-usage --resource-group-name rovs-prod-rg --month 2026-08
```

`account-usage` requires account administrator. `resource-group-usage` requires account or resource-group administrator. If you are the OpenShift administrator but not an IBM Cloud account administrator, these commands fail and you need the numbers from someone in finance. That is an argument for putting the in-cluster attribution in place, starting with the tags in the next section, so you can divide a total you are handed.

### Attribute infrastructure cost with IBM Cloud tags

IBM Cloud resource tags are the mechanism that works for attributing an IBM Cloud invoice line to a team. The billing API returns them alongside every instance. On the cluster examined, each worker's billing instance carried an `owner:your-name`-shaped tag, plus `project:rovs` and `shared:multi-owner`.

```bash
# Get the cluster's CRN -- tags attach to the CRN, not to a bare name
CRN=$(ibmcloud ks cluster get --cluster my-rovs-cluster --output json | jq -r '.crn')
echo "${CRN}"
# crn:v1:bluemix:public:containers-kubernetes:eu-de:a/<accountID>:<clusterID>::

# Tag the cluster so its billing instances inherit attribution
ibmcloud resource tag-attach \
  --tag-names cost-centre:cc-12345,team:platform-engineering,project:inventory-system \
  --resource-id "${CRN}"

# Read cost back per tag
ibmcloud billing resource-instances-usage -d 2026-08 -o JSON \
  | jq -r '.[]
           | select(.tags[]? | startswith("cost-centre:"))
           | "\(.tags | map(select(startswith("cost-centre:"))) | .[0])  \(.resource_instance_name)  $\((.usage | map(.cost) | add) | round)"'
```

Tag the **cluster**, not the workers: worker billing instances are created and destroyed by IBM as the worker pool changes, and on the cluster observed they inherited the cluster's tags.
<!-- ev: tags -->

## Why chargeback here is division, not metering

vROps meters. It reads per-VM CPU, memory and storage consumption from vCenter, applies a rate card, and produces a per-VM cost. The rate card is usually derived from a total, but the output varies with what each VM did.

On ROVS, the total is fixed by the worker count and does not move. Your chargeback report is therefore an **allocation model**: a rule for dividing a known monthly figure across the teams that use the cluster. The month's arithmetic always has the same shape:

```
worker cost + ODF cost                     (from the invoice, fixed)
        ÷ allocable capacity               (what you decide to divide by)
        = unit rate
        × each team's share of that unit   (from Prometheus)
        = each team's charge
```

The one design decision is what you divide by. Three allocation bases are defensible.

| Allocation basis | Divides by | Behaviour | Matches |
|---|---|---|---|
| **Allocated capacity** | Total vCPU and guest memory *declared* by all VMs, running or stopped | A team pays for what it reserved. A stopped VM still costs. | How the platform behaves: a stopped VM still occupies its share of a planned estate. |
| **Running capacity** | vCPU and memory of *running* VMIs only | A team pays for uptime. Powering VMs off saves money. | Estates with dev/test duty cycles you want to encourage. |
| **Physical capacity** | Total allocatable CPU and memory across all workers | Unallocated headroom is charged to no one and shows up as an unrecovered residual. | Platform teams who want the cost of over-provisioning visible rather than spread across tenants. |

Table: Three allocation bases for dividing the monthly bill

The first two recover 100% of the bill and hide idle capacity. The third leaves a residual that measures how much cluster you pay for and do not use.

### Reserve for overhead before you divide

Do not divide by the worker's full CPU and memory. [44 -- Set CPU, memory, quotas and placement for ROVS VMs](44-resource-management.md#sizing-for-platform-overhead) sets out the platform overhead to reserve first. It measured roughly 26 vCPU and 58 GiB per worker on a live ROVS cluster, for OpenShift, the virtualisation stack, OVN and the Ceph daemons, most of it ODF. Live-migration headroom comes on top of that. An older planning figure of 10 vCPU and 32 GB circulates widely; it is far too low for ROVS, and dividing by it will over-commit the cluster by roughly 16 vCPU and 26 GiB per worker. Dividing by allocatable rather than capacity keeps the unit rate honest.
<!-- ev: platform-overhead-wording -->

## Define a label schema for cost attribution

Attribution works only if every resource is consistently labelled, and consistency survives only if something enforces it. Establish the schema before you deploy VMs.

| Label key | Example value | Purpose |
|---|---|---|
| `cost-centre` | `cc-12345` | Maps to the cost centre in your finance system |
| `team` | `platform-engineering` | Owning team |
| `project` | `inventory-system` | Specific project or application |
| `environment` | `production` | prod / staging / dev |
| `managed-by` | `team-alpha` | Who operates the VM day to day |

Table: Label schema for cost attribution

Use the same keys on namespaces, on `VirtualMachine` objects and on the VM's pod template. British spelling in `cost-centre` is a choice. What matters is that it is the same everywhere, because a report grouped by `cost-centre` silently omits every VM labelled `cost-center`.

### Label namespaces

Cost Management and most PromQL aggregation work at the namespace level, so namespace labels are the highest-leverage labels to get right:

```bash
oc label namespace team-alpha-production \
  cost-centre=cc-12345 \
  team=team-alpha \
  project=inventory-system \
  environment=production

oc get namespace team-alpha-production --show-labels
```

### Label VMs

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: inventory-db-01
  namespace: team-alpha-production
  labels:
    cost-centre: cc-12345
    team: team-alpha
    project: inventory-system
    environment: production
    app: postgres
    tier: database
spec:
  runStrategy: Always
  template:
    metadata:
      labels:
        cost-centre: cc-12345
        team: team-alpha
        project: inventory-system
        environment: production
        app: postgres
    spec:
      domain:
        cpu:
          cores: 4
          sockets: 2
        memory:
          guest: 32Gi
      # ...
```

`spec.template.metadata.labels` lands on the `virt-launcher` pod. Those pod labels are what `kube_pod_*` metrics and the Cost Management Operator see. Labels on the `VirtualMachine` object alone are invisible to pod-level cost attribution, so label the pod template as well as the VM.

The KubeVirt metrics used later in this chapter carry `name` and `namespace` but **not** your custom labels, so you join them to **`kubevirt_vm_labels`** or aggregate by namespace. Namespace-per-team is the simplest arrangement, and the one this chapter assumes.

### The metric is kubevirt_vm_labels

`kube_virtualmachine_labels` does not exist. Enumerating all 3,298 metric names on the live cluster returned nothing containing `virtualmachine`. The series that carries a VM's labels as `label_*` is **`kubevirt_vm_labels`**:
<!-- ev: vm-labels-metric -->

```bash
curl -sk -H "Authorization: Bearer $(oc whoami -t)" \
  "https://$(oc get route thanos-querier -n openshift-monitoring -o jsonpath='{.spec.host}')/api/v1/label/__name__/values" \
  | jq -r '.data[] | select(test("labels")) | select(test("kubevirt"))'
# kubevirt_vm_labels
# kubevirt_vmsnapshot_persistentvolumeclaim_labels
```

A join against a metric that does not exist returns an **empty result, not an error**. A label-based chargeback report then silently drops every VM and reads as "nobody has labelled anything" rather than "the query is wrong". Check that the join produces rows before you send the report to finance:

```bash
promq 'count(kubevirt_vm_labels)'
```

## Enforce the schema with a ValidatingAdmissionPolicy

Labels applied by convention decay. Labels applied by an admission policy do not. `ValidatingAdmissionPolicy` is GA in `admissionregistration.k8s.io/v1` on ROVS 4.21 and needs no webhook pod, so it costs nothing to run:

```yaml
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicy
metadata:
  name: require-vm-cost-labels
spec:
  failurePolicy: Fail
  matchConstraints:
    resourceRules:
      - apiGroups: ["kubevirt.io"]
        apiVersions: ["v1"]
        resources: ["virtualmachines"]
        operations: ["CREATE", "UPDATE"]
  validations:
    - expression: >-
        has(object.metadata.labels) &&
        "cost-centre" in object.metadata.labels &&
        "team" in object.metadata.labels &&
        "project" in object.metadata.labels
      message: "VMs must carry cost-centre, team and project labels."
```

!!! warning "Keep the `has()` guard"
    A VM created with no labels at all has **no** `metadata.labels` field, not an empty map. Without `has(object.metadata.labels) &&` in front, the CEL expression evaluates against a null and errors. With `failurePolicy: Fail`, an expression error rejects the request with an evaluation message rather than the message you wrote. The policy still works, but the person hitting it gets an unhelpful error.

A policy on its own does nothing. It needs a binding, and scoping the binding by namespace label lets you roll enforcement out gradually rather than breaking every existing VM at once:

```yaml
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicyBinding
metadata:
  name: require-vm-cost-labels-binding
spec:
  policyName: require-vm-cost-labels
  validationActions: [Deny]
  matchResources:
    namespaceSelector:
      matchLabels:
        enforce-cost-labels: "true"
```

```bash
# Validate both without applying anything
oc create --dry-run=server -f require-vm-cost-labels.yaml
oc create --dry-run=server -f require-vm-cost-labels-binding.yaml

oc apply -f require-vm-cost-labels.yaml
oc apply -f require-vm-cost-labels-binding.yaml

# Opt namespaces in one at a time
oc label namespace team-alpha-production enforce-cost-labels=true
```

With the policy and binding applied, a VM with no labels or with only `team` was rejected with `VMs must carry cost-centre, team and project labels.`, and a VM with all three labels was accepted. Without the `has()` guard, the unlabelled VM was rejected with `resulted in error: no such key: labels`.
<!-- ev: cost-label-policy -->

Set `validationActions: [Warn]` first, not `Deny`. Warnings surface on every `oc apply` and in the audit log without breaking anyone's automation, and they show how much unlabelled estate you have before you make it a hard failure. Switch to `Deny` once the warning volume reaches zero.

## Use quotas and limits as a cost control

`ResourceQuota` and `LimitRange` are covered in full in [44 -- Set CPU, memory, quotas and placement for ROVS VMs](44-resource-management.md#resource-quotas), and this chapter does not repeat them. Two points are specific to cost.

**Quotas cap exposure, not spend.** A `ResourceQuota` stops a team using more than its share of a cluster you have already paid for. It does not reduce the invoice. Its cost value is that it makes the allocation model enforceable: if you charge a team for 32 vCPU of allocated capacity, a quota of 32 vCPU stops them quietly using 64.

**Requests must be meaningful or chargeback is fiction.** A VM created with no resource requests contributes nothing to namespace usage. If your allocation model is based on requests, that VM is free and everyone else subsidises it. A `LimitRange` supplying `defaultRequest` closes that hole. This chapter's PromQL avoids the issue by charging on the VM's declared guest CPU and memory rather than on pod requests, for the reasons in [Do not charge back on pod resource requests](#do-not-charge-back-on-pod-resource-requests).

[44](44-resource-management.md#resource-quotas) does not show one quota key worth adding for a VM estate: a cap on VM object count. VM sprawl costs administrative time and backup capacity even when the VMs are switched off.

```yaml
apiVersion: v1
kind: ResourceQuota
metadata:
  name: team-alpha-quota
  namespace: team-alpha-production
spec:
  hard:
    requests.cpu: "32"
    requests.memory: 128Gi
    requests.storage: 2Ti
    persistentvolumeclaims: "50"
    count/virtualmachines.kubevirt.io: "20"
    count/datavolumes.cdi.kubevirt.io: "40"
```

```bash
oc create --dry-run=server -f team-alpha-quota.yaml   # verified valid on ROVS 4.21
oc describe resourcequota team-alpha-quota -n team-alpha-production
```

## Install the Cost Management Metrics Operator

The Cost Management Metrics Operator collects usage from OpenShift for Red Hat Cost Management, which runs the open-source Koku project. Everything in the PromQL sections works without it.

Metering and Cost Management SaaS is inside the OVE entitlement. It appears in IBM's OVE column with full scope, not asterisked and not VMs-only. Unlike Pipelines or Service Mesh, you can install it without a licence conversation.

### Install the operator

The operator supports the `OwnNamespace` and `SingleNamespace` install modes only, so the namespace needs an `OperatorGroup` that targets itself. Without one, the `Subscription` is accepted and OLM creates no install plan and reports no error: after two minutes on the lab cluster, `oc get installplan` returned nothing.

```bash
oc create namespace costmanagement-metrics-operator

oc apply -f - <<'EOF'
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata:
  name: costmanagement-metrics-operator
  namespace: costmanagement-metrics-operator
spec:
  targetNamespaces:
    - costmanagement-metrics-operator
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: costmanagement-metrics-operator
  namespace: costmanagement-metrics-operator
spec:
  channel: stable
  name: costmanagement-metrics-operator
  source: redhat-operators
  sourceNamespace: openshift-marketplace
  installPlanApproval: Automatic
EOF
```

!!! warning "Wait for the CSV, not for the Deployment"
    Running `oc rollout status deployment/costmanagement-metrics-operator` on the next line **races the operator install**. OLM has not created the Deployment yet, so `oc rollout status` fails with `deployments.apps "..." not found` and your script exits before anything is wrong.

    Wait for the ClusterServiceVersion instead. OLM creates the CSV as the result of resolving the Subscription, so waiting on it waits on the whole install. `oc wait` on a label selector also fails if nothing matches yet, so poll for the CSV name first:

    ```bash
    NS=costmanagement-metrics-operator

    # 1. Poll until OLM resolves the Subscription to a CSV name
    for _ in $(seq 1 60); do
      CSV=$(oc get subscriptions.operators.coreos.com costmanagement-metrics-operator -n "${NS}" \
              -o jsonpath='{.status.installedCSV}' 2>/dev/null)
      [ -n "${CSV}" ] && break
      sleep 5
    done
    : "${CSV:?Subscription never resolved -- check: oc describe subscriptions.operators.coreos.com costmanagement-metrics-operator -n ${NS}}"
    echo "Resolved to ${CSV}"

    # 2. Wait for that CSV to install
    oc wait --for=jsonpath='{.status.phase}'=Succeeded \
      "csv/${CSV}" -n "${NS}" --timeout=300s

    # 3. Only now does a Deployment exist to wait on
    oc rollout status deployment/costmanagement-metrics-operator \
      -n "${NS}" --timeout=300s
    ```

    The same pattern applies to every OperatorHub install in this site. On the cluster checked, this operator resolved to `costmanagement-metrics-operator.4.5.1` on the `stable` channel.
    <!-- ev: operator-version -->

### Configure the upload

```yaml
apiVersion: costmanagement-metrics-cfg.openshift.io/v1beta1
kind: CostManagementMetricsConfig
metadata:
  name: costmanagementmetricsconfig
  namespace: costmanagement-metrics-operator
spec:
  authentication:
    type: token
  packaging:
    max_reports_to_store: 30
    max_size_MB: 100
  prometheus_config:
    collect_previous_data: true
    context_timeout: 120
    disable_metrics_collection_cost_management: false
  source:
    # How this cluster appears in cost-management. Use the real cluster name.
    name: "my-rovs-cluster"
    create_source: true
  upload:
    upload_cycle: 360      # minutes -- every six hours
    upload_toggle: true
```

```bash
oc apply -f cost-management-config.yaml

oc get costmanagementmetricsconfig -n costmanagement-metrics-operator -o yaml \
  | grep -A15 "^  status:"

oc logs -n costmanagement-metrics-operator \
  deployment/costmanagement-metrics-operator --tail=50
```

With `authentication.type: token`, the operator reads a `cloud.openshift.com` token from the cluster's pull secret. The lab cluster's pull secret held entries for `quay.io`, `registry.connect.redhat.com` and `registry.redhat.io` only, and the configuration's `status.authentication` reported:

```
credentials_found: false
error: cluster authorization token was not found in secret data
```

The operator still queried Prometheus and packaged the usage reports into a `.tar.gz` on its volume (`status.packaging.number_reports_stored: 1`); it uploaded nothing.

### Check the fields against the operator source

Every field in the `CostManagementMetricsConfig` was compared with the operator's own source, `project-koku/koku-metrics-operator`, the Red Hat-owned upstream that the downstream `costmanagement-metrics-operator` is built from. No field was invented, no default was wrong and no value was out of range: `apiVersion: costmanagement-metrics-cfg.openshift.io/v1beta1`, the `costmanagement-metrics-operator` namespace, and each field's type, default and permitted range all matched.
<!-- ev: operator-source-check -->
<!-- ev: operator-source-check-wording -->

Two details follow from the source. `max_size_MB: 100` is at the schema's permitted **maximum** (`Minimum=1`, `Maximum=100`). `create_source: true` is **not** the default; the default is `false`, so setting it explicitly in the configuration is what creates the integration on `console.redhat.com`.

The cluster resolved `costmanagement-metrics-operator.4.4.2`, and the upstream repository's `main` was at `4.4.1`, so the fields were checked one patch release behind. No Red Hat source says when the first report appears after the first successful upload, so this page gives no time.

## Do not charge back on pod resource requests

The in-cluster queries run against Prometheus and work immediately, with no SaaS dependency. They are shown against the **Thanos Querier route**, which needs only a bearer token and no `oc exec` into a monitoring pod:

```bash
TOKEN=$(oc whoami -t)
HOST=$(oc get route thanos-querier -n openshift-monitoring -o jsonpath='{.spec.host}')

promq() {
  curl -sk -H "Authorization: Bearer ${TOKEN}" \
    --data-urlencode "query=$1" "https://${HOST}/api/v1/query" \
    | jq -r '.data.result[] | "\(.metric.namespace // "-")\t\(.value[1])"'
}
```

The obvious query is `kube_pod_container_resource_requests{container="compute"}`. **It is wrong on a default ROVS cluster, and wrong in the direction that makes the report look reasonable.**

KubeVirt does not request one physical core per vCPU. It applies `vmiCPUAllocationRatio`, which is **10** on a default ROVS cluster. For a VM with two guest vCPUs, the live cluster showed:
<!-- ev: cpu-allocation-ratio -->

```bash
$ oc get vmi -n my-vms centos7-vm-01 \
    -o jsonpath='{.spec.domain.cpu}{"\n"}{.spec.domain.memory}{"\n"}'
{"cores":1,"maxSockets":8,"model":"host-model","sockets":2}    # 1 core x 2 sockets = 2 vCPU
{"guest":"4Gi","maxGuest":"16Gi"}

$ oc get pod -n my-vms -l vm.kubevirt.io/name=centos7-vm-01 \
    -o jsonpath='{.items[0].spec.containers[?(@.name=="compute")].resources.requests}'
{"cpu":"200m", ... ,"memory":"4372Mi"}

$ oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv \
    -o jsonpath='{.spec.resourceRequirements.vmiCPUAllocationRatio}'
10
```

A **2 vCPU** VM requests **200m** of CPU. Charge back on pod requests and that VM is billed for a fifth of a core. Memory is closer but still not the guest figure: 4372Mi requested for a 4Gi guest, the difference being virtualisation overhead.

Two consequences follow:

- **CPU chargeback on pod requests understates every VM by the allocation ratio.** The report apportions the bill in roughly the right *proportions* while the absolute per-vCPU rate comes out ten times too high, which is the kind of error that survives review.
- **The ratio is cluster-wide and changeable** ([44 -- Set CPU, memory, quotas and placement for ROVS VMs](44-resource-management.md#overcommit-ratios)). A platform team tuning it from 10 to 5 would silently double every historical chargeback figure.

Charge on what the guest was promised instead. KubeVirt publishes it directly.

## Query allocated and running capacity

`kubevirt_vm_resource_requests` reports what each `VirtualMachine` declares, **including VMs that are stopped**. `kubevirt_vmi_info` has one series for each VMI, with a `phase` label, so joining it to the allocation query gives the vCPUs of **running** VMs only. The pair gives the allocated-versus-running distinction from the allocation table in [Why chargeback here is division, not metering](#why-chargeback-here-is-division-not-metering).

```bash
# Allocated vCPU per namespace -- cores x sockets x threads, running and stopped VMs
promq 'sum by (namespace) (
  max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="cores"})
  * on(name, namespace)
  (
    max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="sockets"})
    or
    max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="cores"}) * 0 + 1
  )
  * on(name, namespace)
  (
    max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="threads"})
    or
    max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="cores"}) * 0 + 1
  )
)'
```

### Multiply by threads as well

A guest's vCPU count is `cores x sockets x threads`. `kubevirt_vm_resource_requests` does emit `unit="threads"`. On the cluster checked it was present on 7 of 20 VMs, all with a value of 1, so the printed answers that follow are the same with or without the third term. A VM created with `threads: 2` would be charged for **half** its vCPUs by a `cores x sockets` query.
<!-- ev: threads-present -->

The raw-API alternative later in this chapter **does** multiply `threads`. Two methods in the same chapter that disagree is how a chargeback report stops reconciling.

Two mechanical points in that query. The `or ... * 0 + 1` terms supply a default of 1 for VMs whose `sockets` or `threads` series is absent. Without them, the join silently drops every VM that does not publish one: on the cluster checked, a version of the query that required a `sockets` series returned 3 of the 8 namespaces. And each side is wrapped in `max by (name, namespace)` to strip `unit` and the scrape labels, and to keep one value for a VM that publishes the same unit from more than one `source`; multiplying the raw series together makes Prometheus reject the query with *"many-to-many matching not allowed"*.
```
ch06-nested   2
dev-vms       4
dr-test       1
ln-tut        7
my-vms        1
nrt-e2e-ms    2
ovl-test      6
vsrx-test     5
```

```bash
# Allocated guest memory per namespace, in GiB
promq 'sum by (namespace) (
  kubevirt_vm_resource_requests{resource="memory",source="guest",unit="bytes"}
) / (1024^3)'
```
```
ch06-nested   2
dev-vms       8
dr-test       2
ln-tut        9
my-vms        2
nrt-e2e-ms    4
ovl-test      12
vsrx-test     10
```

```bash
# Running vCPU per namespace -- only VMs actually switched on
promq 'sum by (namespace) (
    max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="cores"})
    * on(name, namespace)
    (
      max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="sockets"})
      or
      max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="cores"}) * 0 + 1
    )
    * on(name, namespace)
    (
      max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="threads"})
      or
      max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="cores"}) * 0 + 1
    )
  * on(name, namespace) group_left()
  (max by (name, namespace) (kubevirt_vmi_info{phase="running"}) * 0 + 1)
)'

# Allocated VM count vs running VM count -- the gap is your stopped estate
promq 'count by (namespace) (kubevirt_vm_resource_requests{resource="memory",source="guest"})'
promq 'count by (namespace) (kubevirt_vmi_info{phase="running"})'
```

All 20 VMs on the cluster checked were running, so the allocated and running figures were equal in every namespace (for example `ln-tut`: 7 vCPUs and 6 VMs in both). A stopped VM appears in the allocated figures and not in the running ones. Under an allocated-capacity model a stopped VM is charged; under a running-capacity model it is not.

The metric `kubevirt_vmi_vcpu_count` has no series on the cluster checked: its metric list held no metric with that name, so a query on it returns nothing.
<!-- ev: promql-outputs -->

### Average over the month

The queries in this section are instantaneous. For a monthly bill, wrap them in `avg_over_time(...[30d])` so a VM that existed for three days is charged for three days:

```
sum by (namespace) (
  avg_over_time(max by (name, namespace) (kubevirt_vmi_info{phase="running"})[30d:1h])
)
```

This query returns the average number of running VMs for each namespace. The `[30d:1h]` form is a subquery that evaluates the inner expression every hour.

Platform Prometheus on the observed cluster retained only `retentionSize: 10GB` with no time-based override, so a 30-day window may not be there. Sample daily into your own store, or use the Cost Management Operator, which handles this properly.
<!-- ev: prometheus-retention -->

## Price storage, derive a rate card and find top consumers

### Storage

Storage is charged as part of the worker's NVMe and has no separate per-GB line, but you still need consumption per team to divide the ODF Advanced line:

```bash
# PVC capacity requested per namespace, in GiB
promq 'sum by (namespace) (kube_persistentvolumeclaim_resource_requests_storage_bytes) / (1024^3)'
```
```
my-vms                               2235.9
openshift-pipelines                  1.0
openshift-storage                    12.0
openshift-virtualization-os-images   279.1
```

Charge on requested capacity, not on Ceph's replicated usage. ODF replicates three ways, so 2 TiB of PVCs consumes about 6 TiB of raw NVMe. Charge tenants for the **requested** figure and account for the replication factor in the unit rate you derive. Otherwise the same replica costs are charged twice, once in the rate and once in the quantity.

### Rate card

Derive the rate from your invoice rather than guessing at it. This script takes the month's worker and ODF totals, divides by the chosen allocation basis, and applies the resulting unit rate.

```bash
#!/usr/bin/env bash
# chargeback-estimate.sh -- divide a known monthly bill across namespaces.
set -euo pipefail

MONTH="${1:-$(date +%Y-%m)}"
CLUSTER_ID="${CLUSTER_ID:?export CLUSTER_ID, from: ibmcloud ks cluster get --cluster my-rovs-cluster}"

# --- 1. The bill, straight from IBM Cloud -------------------------------------
BILL_JSON=$(ibmcloud billing resource-instances-usage -d "${MONTH}" -o JSON)

TOTAL=$(printf '%s' "${BILL_JSON}" | jq -r --arg cid "${CLUSTER_ID}" '
  [ .[]
    | select(.resource_id == "containers-kubernetes")
    | select(.resource_instance_name | contains($cid))
    | .usage[].cost
  ] | add')

printf 'Cluster %s, %s: total billed $%.2f\n\n' "${CLUSTER_ID}" "${MONTH}" "${TOTAL}"

# --- 2. The divisor, from Prometheus ------------------------------------------
TOKEN=$(oc whoami -t)
HOST=$(oc get route thanos-querier -n openshift-monitoring -o jsonpath='{.spec.host}')
promq() {
  curl -sk -H "Authorization: Bearer ${TOKEN}" \
    --data-urlencode "query=$1" "https://${HOST}/api/v1/query"
}

VCPU_QUERY='sum by (namespace) (
  max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="cores"})
  * on(name, namespace)
  (
    max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="sockets"})
    or
    max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="cores"}) * 0 + 1
  )
  * on(name, namespace)
  (
    max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="threads"})
    or
    max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="cores"}) * 0 + 1
  )
)'
MEM_QUERY='sum by (namespace) (
  kubevirt_vm_resource_requests{resource="memory",source="guest",unit="bytes"}
) / (1024^3)'

VCPU_JSON=$(promq "${VCPU_QUERY}")
MEM_JSON=$(promq "${MEM_QUERY}")

TOTAL_VCPU=$(printf '%s' "${VCPU_JSON}" | jq -r '[.data.result[].value[1] | tonumber] | add')
TOTAL_MEM=$(printf  '%s' "${MEM_JSON}"  | jq -r '[.data.result[].value[1] | tonumber] | add')

# Split the bill 70/30 between CPU and memory. This weighting is a policy
# decision -- write it down, and keep it stable across reporting periods.
CPU_SHARE=0.70
MEM_SHARE=0.30

CPU_RATE=$(echo "${TOTAL} * ${CPU_SHARE} / ${TOTAL_VCPU}" | bc -l)
MEM_RATE=$(echo "${TOTAL} * ${MEM_SHARE} / ${TOTAL_MEM}"  | bc -l)

printf 'Derived rates: $%.2f per allocated vCPU-month, $%.2f per allocated GiB-month\n\n' \
  "${CPU_RATE}" "${MEM_RATE}"

# --- 3. Apply it ---------------------------------------------------------------
printf '%-40s %8s %10s %14s\n' "Namespace" "vCPU" "Mem GiB" "Charge (USD)"
printf '%-40s %8s %10s %14s\n' "----------------------------------------" "--------" "----------" "--------------"

for NS in $(printf '%s' "${VCPU_JSON}" | jq -r '.data.result[].metric.namespace' | sort); do
  V=$(printf '%s' "${VCPU_JSON}" | jq -r --arg n "${NS}" \
        '[.data.result[] | select(.metric.namespace==$n) | .value[1] | tonumber][0] // 0')
  M=$(printf '%s' "${MEM_JSON}"  | jq -r --arg n "${NS}" \
        '[.data.result[] | select(.metric.namespace==$n) | .value[1] | tonumber][0] // 0')
  C=$(echo "${V} * ${CPU_RATE} + ${M} * ${MEM_RATE}" | bc -l)
  printf '%-40s %8.1f %10.1f %14.2f\n' "${NS}" "${V}" "${M}" "${C}"
done
```

Because the rates are derived from the total rather than typed in, the report **always sums back to the invoice**. That property is what makes a chargeback model survive its first argument with a finance team.

!!! warning "Exclude platform namespaces from the divisor, or tenants subsidise the platform"
    `openshift-virtualization-os-images` holds golden images shared by everyone. Including it in the divisor spreads its cost across tenants, which is usually what you want; charging it *to* a tenant is not. Decide explicitly which namespaces are chargeable and filter the rest out of both the divisor and the report.

### Top consumers

```bash
# Largest VMs by allocated vCPU
promq_raw() { curl -sk -H "Authorization: Bearer $(oc whoami -t)" \
  --data-urlencode "query=$1" \
  "https://$(oc get route thanos-querier -n openshift-monitoring -o jsonpath='{.spec.host}')/api/v1/query"; }

promq_raw 'topk(10,
  max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="cores"})
  * on(name, namespace)
  (
    max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="sockets"})
    or
    max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="cores"}) * 0 + 1
  )
  * on(name, namespace)
  (
    max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="threads"})
    or
    max by (name, namespace) (kubevirt_vm_resource_requests{resource="cpu",unit="cores"}) * 0 + 1
  )
)' | jq -r '.data.result[] | "\(.metric.namespace)/\(.metric.name)\t\(.value[1]) vCPU"'
```

To work from the API rather than Prometheus, the VM's own spec is authoritative. The pod label is `vm.kubevirt.io/name`; there is no `kubevirt.io/vm` label on a modern virt-launcher pod:

```bash
oc get vm -A -o json | jq -r '
  .items
  | map({
      ns:   .metadata.namespace,
      name: .metadata.name,
      team: (.metadata.labels["team"] // "unlabelled"),
      vcpu: ((.spec.template.spec.domain.cpu.cores // 1)
             * (.spec.template.spec.domain.cpu.sockets // 1)
             * (.spec.template.spec.domain.cpu.threads // 1)),
      mem:  .spec.template.spec.domain.memory.guest
    })
  | sort_by(-.vcpu) | .[0:10] | .[]
  | "\(.ns)/\(.name)\t\(.team)\t\(.vcpu) vCPU\t\(.mem)"'
```

## Alert before a quota stops a VM

Warn teams before a quota stops a VM starting, rather than after. These are ordinary `PrometheusRule` resources in the tenant's namespace, in the same form as the VM alerts in [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md):

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: namespace-quota-alerts
  namespace: team-alpha-production
spec:
  groups:
    - name: quota.warnings
      rules:
        - alert: NamespaceCPUQuotaAbove80Percent
          expr: |
            (
              kube_resourcequota{resource="requests.cpu", type="used"}
              /
              kube_resourcequota{resource="requests.cpu", type="hard"}
            ) > 0.80
          for: 10m
          labels:
            severity: warning
          annotations:
            summary: "CPU quota in {{ $labels.namespace }} is above 80%"
            description: >-
              Namespace {{ $labels.namespace }} is using
              {{ $value | humanizePercentage }} of its CPU quota. Request an
              increase before VM creation starts failing.

        - alert: NamespaceMemoryQuotaAbove80Percent
          expr: |
            (
              kube_resourcequota{resource="requests.memory", type="used"}
              /
              kube_resourcequota{resource="requests.memory", type="hard"}
            ) > 0.80
          for: 10m
          labels:
            severity: warning
          annotations:
            summary: "Memory quota in {{ $labels.namespace }} is above 80%"
            description: >-
              Namespace {{ $labels.namespace }} is using
              {{ $value | humanizePercentage }} of its memory quota.

        - alert: NamespaceStorageQuotaAbove90Percent
          expr: |
            (
              kube_resourcequota{resource="requests.storage", type="used"}
              /
              kube_resourcequota{resource="requests.storage", type="hard"}
            ) > 0.90
          for: 5m
          labels:
            severity: critical
          annotations:
            summary: "Storage quota in {{ $labels.namespace }} is above 90% -- VM disks will soon fail to provision"
            description: >-
              Namespace {{ $labels.namespace }} is using
              {{ $value | humanizePercentage }} of its storage quota.
```

### Do not add the leaf-prometheus label

Do not add `openshift.io/prometheus-rule-evaluation-scope: leaf-prometheus` to these rules. The label is real and it is a user-project label, and it is not inert, which is why it would break them. Red Hat:

> "you can add the `openshift.io/prometheus-rule-evaluation-scope: leaf-prometheus` label to a rule. This label forces only the Prometheus instance deployed in the `openshift-user-workload-monitoring` project to evaluate the alerting rule and prevents the Thanos Ruler instance from doing so."
>
> "If an alerting rule has this label, your alerting rule can use only those metrics exposed by your user-defined project."
>
> Red Hat adds that rules built on default platform metrics can fail to trigger alerts.
>
> — [OpenShift 4.21, Managing alerts](https://docs.redhat.com/en/documentation/monitoring_stack_for_red_hat_openshift/4.21/html/managing_alerts/index)

Every rule in this section is built on **`kube_resourcequota`**, a platform metric from `kube-state-metrics`, not a user-project one. With the label added, these alerts stop firing, silently, because a rule that evaluates against no data is not an error.

### Do not hard-code the namespace

Do not hard-code the namespace into the `expr`. `kube_resourcequota` already carries a `namespace` label, and a rule evaluated in a namespace is scoped to it. Hard-coding means every new tenant needs the rule rewritten rather than copied.

A cluster-wide version of the same alert, for the platform team rather than the tenant, drops the per-namespace rule:

```yaml
# In a namespace the platform team owns. Fires for any namespace over threshold.
- alert: AnyNamespaceCPUQuotaAbove90Percent
  expr: |
    (
      kube_resourcequota{resource="requests.cpu", type="used"}
      /
      kube_resourcequota{resource="requests.cpu", type="hard"}
    ) > 0.90
  for: 15m
  labels:
    severity: warning
  annotations:
    summary: "{{ $labels.namespace }} is at {{ $value | humanizePercentage }} of its CPU quota"
```

### Alert on cluster headroom

Because the bill is per worker, the metric that predicts your next cost increase is how close the cluster is to needing another worker, not any tenant's quota. Alert on allocatable headroom, and leave room to evacuate the largest worker for live migration ([44](44-resource-management.md#sizing-for-platform-overhead)).

## Clean up

This chapter adds labels, an admission policy, alert rules, an operator and IBM Cloud tags. Remove them in the order given, so that nothing still depends on what you delete next.

Delete the alert rule that you created in `team-alpha-production`:
<!-- ev: cleanup-step -->

```bash
oc delete prometheusrule namespace-quota-alerts -n team-alpha-production
```

The VM manifest in "Label VMs" is a fragment that shows labels only, and the cluster rejects it as written. If you completed it into a VM named `inventory-db-01`, delete that VM too:

```bash
oc delete vm inventory-db-01 -n team-alpha-production
```

If you applied the `team-alpha-quota` ResourceQuota, delete it too. The chapter only validated it with a dry run:

```bash
oc delete resourcequota team-alpha-quota -n team-alpha-production
```

The admission policy and its binding are cluster-scoped. Deleting a namespace does not remove them, so delete each by name. Delete the binding first, because it refers to the policy:

```bash
oc delete validatingadmissionpolicybinding require-vm-cost-labels-binding
oc delete validatingadmissionpolicy require-vm-cost-labels
```

Remove the labels you added to the `team-alpha-production` namespace. A trailing hyphen removes a label:

```bash
oc label namespace team-alpha-production \
  cost-centre- team- project- environment- enforce-cost-labels-
```

Remove the Cost Management Metrics Operator. Read the installed CSV name first, because deleting the Subscription does not delete the CSV. Delete the configuration, the Subscription, the CSV and the OperatorGroup, then the namespace:

```bash
NS=costmanagement-metrics-operator
CSV=$(oc get subscriptions.operators.coreos.com costmanagement-metrics-operator -n "${NS}" \
        -o jsonpath='{.status.installedCSV}')
oc delete costmanagementmetricsconfig costmanagementmetricsconfig -n "${NS}"
oc delete subscriptions.operators.coreos.com costmanagement-metrics-operator -n "${NS}"
oc delete csv "${CSV}" -n "${NS}"
oc delete operatorgroup costmanagement-metrics-operator -n "${NS}"
oc delete namespace "${NS}"
```

The operator reports the cluster to `console.redhat.com` only when it finds a `cloud.openshift.com` token in the cluster's pull secret. If a source named `my-rovs-cluster` exists in Red Hat Cost Management, delete it there. Kubernetes commands do not remove it.

Detach the IBM Cloud tags from the cluster. They are on the cluster's CRN, so Kubernetes commands do not touch them:

```bash
CRN=$(ibmcloud ks cluster get --cluster my-rovs-cluster --output json | jq -r '.crn')
ibmcloud resource tag-detach \
  --tag-names cost-centre:cc-12345,team:platform-engineering,project:inventory-system \
  --resource-id "${CRN}"
```

## VMware comparison summary

An approximate mapping for orientation, not an IBM statement.

| VMware concept | ROVS equivalent |
|---|---|
| Per-CPU / per-core hypervisor licence | **OVE, per instance-hour per bare metal worker.** No BYOL, no Cloud Pak, no `--entitlement`. |
| Consolidating VMs to save licence cost | Saves money only if it removes a **worker**. Under the platform's node floor, it saves nothing. |
| vROps chargeback report | Cost Management Operator to `console.redhat.com/cost-management`, or the PromQL allocation model in this chapter |
| vROps cost allocation by tag | Kubernetes labels on namespaces and VMs, enforced by `ValidatingAdmissionPolicy` |
| vROps per-VM metered cost | `kubevirt_vm_resource_requests` (allocated) and `kubevirt_vmi_info{phase="running"}` (running) |
| vCenter custom attributes (team, project) | Kubernetes labels in-cluster; IBM Cloud resource tags on the invoice |
| vCenter resource pool CPU/memory limit | `ResourceQuota`; see [44](44-resource-management.md#resource-quotas) |
| VM default reservation in a resource pool | `LimitRange` `defaultRequest`; see [44](44-resource-management.md#limit-ranges) |
| vRealize Business for Cloud | Red Hat Cost Management (Koku) |
| Datastore capacity report | `kube_persistentvolumeclaim_resource_requests_storage_bytes`; there is no per-GB charge |
| SAN / array capacity line on the invoice | **None.** ODF is local NVMe, included in the bare metal flavour. ODF *Advanced* is a separate line, metered per bare metal server in server-days. |
| vCenter infrastructure invoice | `ibmcloud billing account-usage` and `resource-instances-usage` |

Table: VMware concepts and their ROVS equivalents
<!-- ev: key-takeaways-table -->

## Where these come from

- IBM Cloud documentation, searched for ODF billing on a deleted cluster: [IBM's documentation](https://cloud.ibm.com/docs).
- IBM's OVE-versus-OCP comparison, reproduced in [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md#the-ove-licence-boundary-read-this-before-you-build).
- IBM Cloud Global Catalog pricing API, public and unauthenticated, for the list prices.
- Red Hat, [OpenShift 4.21, Managing alerts](https://docs.redhat.com/en/documentation/monitoring_stack_for_red_hat_openshift/4.21/html/managing_alerts/index), for the `leaf-prometheus` label.
- The `project-koku/koku-metrics-operator` source, for the `CostManagementMetricsConfig` fields.

## Next steps

- [44 -- Set CPU, memory, quotas and placement for ROVS VMs](44-resource-management.md): quotas, limit ranges, overcommit ratios and the platform overhead to reserve before you divide anything.
- [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md): the full OVE entitlement table, and the licence cost of everything beyond the built-in stack.
- [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md): the metrics and `PrometheusRule` mechanics the queries in this chapter build on.
- [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md): the node floor that sets the minimum bill.
- [54 -- Install OpenShift GitOps and deploy a ROVS VM from Git](54-gitops-for-vms.md): putting the label schema in Git so it is applied by construction rather than by admission rejection.
