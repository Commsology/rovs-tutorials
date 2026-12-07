# Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM
<!-- evidence: executed cluster=rovs-prod date=2026-10-19 -->
<!-- style: v1 danger=3 reason="a bucket retention policy breaks IBM Cloud Logs; a dead Activity Tracker default target silently drops every auditing event; a trusted profile on a cluster cannot be removed" -->

Platform logging stops at the container boundary. This page covers guest logs, guest metrics, RHACM observability and what the OVE licence covers on ROVS.

[42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md) covers what the cluster provides without extra work: Prometheus, Alertmanager, the console dashboards and the QEMU guest agent. That stack shows how the *hypervisor* sees a VM. It does not show what is happening *inside* the VM.

This page covers the three things a VMware administrator usually reaches for next: **log forwarding from inside the guest** to IBM Cloud Logs, **agent-based metrics** from inside the guest to IBM Cloud Monitoring (VM metrics from the hypervisor side need no agent in the guest; see [128 -- Monitor ROVS VMs with the IBM Cloud Monitoring agent](128-monitor-vms-with-the-ibm-cloud-monitoring-cluster-agent.md)), and **RHACM multi-cluster observability** when one cluster is no longer the whole estate. It also states what the OVE licence that ROVS runs under covers, because two of the three items sit on the edge of it.

Observability has three views, and each one answers a different question:

- **The cluster itself** (control plane, workers, operators, storage, network): [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md), [129 -- Collect ROVS VM logs with OpenShift Logging and LokiStack](129-collect-vm-logs-with-loki-in-the-cluster.md), [130 -- Show ROVS VM network traffic with Network Observability](130-show-vm-network-traffic-with-network-observability.md) and, for security, [131 -- Deploy Workload Protection on a ROVS cluster with Helm](131-deploy-workload-protection-on-a-rovs-cluster-with-helm.md).
- **The cluster's view of the VMs** (what the hypervisor sees: CPU, memory, disk and network per VM, VM state, migrations): [42](42-monitoring-vms.md) and [128 -- Monitor ROVS VMs with the IBM Cloud Monitoring agent](128-monitor-vms-with-the-ibm-cloud-monitoring-cluster-agent.md).
- **The VM's own view** (from inside the guest OS: processes, file systems, guest logs, application metrics): this page, with agents installed in the guest.

![Diagram: IBM Cloud Logs receives the cluster integration and the in-guest agent; IBM Cloud Monitoring and Workload Protection share one in-guest agent; RHACM adds a hub with Thanos, Grafana and a hub Alertmanager.](images/47/observability.drawio.svg)

[Download the diagram](images/47/observability.drawio.svg) to edit it in draw.io.

The diagram has two parts. In the first, the IBM Cloud Logs instance receives logs from two sources. The cluster integration is on the platform side. It reads `/var/log/containers`, which holds `virt-launcher`, operators and pods, and the Connect button installs it through the Schematics workspace `logging-<clusterID>`. The in-guest agent, which is Fluent Bit based, runs inside each VM and reads `/var/log/messages`, journald, application logs and the Windows Event Log. A separate in-guest monitoring agent sends metrics to IBM Cloud Monitoring. One agent serves both IBM Cloud Monitoring and Workload Protection, because the Monitoring instance connects to a Workload Protection instance in the same region. In the second part, each managed cluster keeps its own Prometheus and Alertmanager, and a `PrometheusRule` fires that cluster's own Alertmanager. The Multicluster Observability Operator pushes a metrics collector to each managed cluster. On the hub, the collector's metrics go to Thanos, whose Querier, Ruler and Compactor give a global query, central alert evaluation and long-term storage in a COS bucket, reached through the Secret `thanos-object-storage` with HMAC credentials. The Ruler reads the ConfigMap `thanos-ruler-custom-rules` and fires the hub's Alertmanager, whose receivers are in the `alertmanager-config` Secret. Grafana on the hub has preconfigured OpenShift Virtualization dashboards.

The diagram does not show the IBM Cloud Monitoring agent that runs on the cluster's workers. That agent collects VM metrics from the hypervisor side with nothing in the guest, and [128 -- Monitor ROVS VMs with the IBM Cloud Monitoring agent](128-monitor-vms-with-the-ibm-cloud-monitoring-cluster-agent.md) covers it.

## Terms used in this tutorial

- **OVE** (OpenShift Virtualization Engine): the licence ROVS runs under, charged per instance-hour per bare metal worker. It is a narrower entitlement than a full OCP subscription.
- **OCP** (OpenShift Container Platform): the full OpenShift subscription that OVE is compared with.
- **RHACM** (Red Hat Advanced Cluster Management): the product for working with more than one cluster. A **hub** cluster aggregates the observability data of the managed clusters.
- **IBM Cloud Logs**: IBM's managed log service.
- **IBM Cloud Monitoring**: IBM's metrics service, fed by an agent on the cluster's workers, an agent inside the guest, or both.
- **Workload Protection** (Security and Compliance Center Workload Protection): vulnerability scanning, runtime threat detection and posture management, served by the same agent as IBM Cloud Monitoring.
- **Fluent Bit**: the software the IBM Cloud Logs agent is based on.
- **Windows Prometheus Bundle**: the MSI that sends a Windows guest's metrics to IBM Cloud Monitoring. It installs the Prometheus `windows_exporter` and a Prometheus agent.
- **Monitor API token**: the secret that the bundle uses to remote-write metrics to an IBM Cloud Monitoring instance.
- **COS** (Cloud Object Storage): the object storage that Cloud Logs buckets and the RHACM metrics store use.
- **Thanos**: the component RHACM uses for global query across clusters, alert evaluation and long-term metric storage in object storage.
- **Schematics**: IBM Cloud Schematics, which runs the Terraform that the console's **Connect** button starts.
- **CUDN** (ClusterUserDefinedNetwork): a network the cluster defines for VMs and pods. This page names the localnet and Layer 2 types in the egress table.
- **VPE** (Virtual Private Endpoint): a private endpoint for a service, named in the egress table.
- **Event Routing**: the account-level Activity Tracker service that carries IBM Cloud auditing events to targets.

## IBM's design pages for OpenShift Virtualization

IBM publishes three observability pages for OpenShift Virtualization on IBM Cloud: [Red Hat OpenShift Virtualization observability on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-observability-design), [Observability design on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-openshift-observability-design-overview) and [Configuring IBM Cloud Logs for Red Hat OpenShift Virtualization](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-logging-rove-design). They sit under the `virtualization-solutions` docs, not the `openshift` docs. None of them names ROVS, so they are general OpenShift Virtualization guidance, not guidance for a ROVS cluster. Where this page and they differ on ROVS, this page says so:

- **Logging choice.** The first page names two options, IBM Cloud Logs (marked preferred) and LokiStack inside the cluster. This page covers IBM Cloud Logs.
- **Cluster integration.** The first page says the one-click IBM Cloud Logs integration is available only for managed Red Hat OpenShift Kubernetes Service clusters and that the bare-metal configuration "requires a custom approach". On a ROVS cluster with bare metal workers, the console's **Connect** button installed the logging agent (see [Connect the cluster to IBM Cloud Logs](#connect-the-cluster-to-ibm-cloud-logs)).
- **Monitoring agent.** The third page says the monitoring integration requires an agent on your virtual servers, and tells you to install the Sysdig agent on the cluster by hand. On ROVS the console's **Connect** option installs the cluster agent, which collects VM metrics with nothing in the guest ([128 -- Monitor ROVS VMs with the IBM Cloud Monitoring agent](128-monitor-vms-with-the-ibm-cloud-monitoring-cluster-agent.md)). The sections on the agent inside the guest cover what only the guest knows.
<!-- ev: ibm-design-pages -->

## The gap between platform logging and guest logs

In vSphere, vCenter reports on the VM as an object (CPU ready, ballooning, datastore latency, power state). A log tool such as vRealize Log Insight or Splunk, which receives syslog, reports what the guest operating system and the application said. This is an approximate mapping for orientation, not an IBM statement.

OpenShift provides the first path without extra work and **does not provide the second at all**.

IBM's cluster-level logging integration deploys an agent that "collects logs with the extension `*.log` and extensionless files that are stored in the `/var/log/containers` directory of your pod from all namespaces". For a virtual machine, the only thing in `/var/log/containers` is the `virt-launcher` pod's log, which holds QEMU and libvirt output. The guest's `/var/log/messages`, the Windows Event Log and an application's log file are not container logs. They are not written to the node filesystem, and none of them reaches IBM Cloud Logs through the cluster integration.

### Platform logging does not see inside your VMs

Connecting the cluster to IBM Cloud Logs gives you **container** logs, including the `virt-launcher` logs that tell you why a VM failed to start. It does **not** give you guest OS logs, application logs or Windows events.

To get those, install a logging agent **inside each guest**, as on a physical server or a VPC virtual server instance. There is no agentless path.

Table: Where the answer to each question lives

| Question you need answered | Where the answer lives |
|---|---|
| Why will this VM not start? | `virt-launcher` / `virt-handler` container logs -- cluster logging, or `oc logs`. See [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md). |
| Why is this VM slow? | `kubevirt_vmi_*` metrics in cluster Prometheus. See [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md). |
| Why did the application inside the VM throw errors at 03:14? | **In-guest log agent.** Nothing on the platform side can answer this. |
| What did the guest OS do before it panicked? | **In-guest log agent** with the buffer flushed off-box before the crash. |
| Is the same problem happening on the other three clusters? | **RHACM observability.** |

## Variables used on this page

```bash
cluster_name="<your-cluster>"
region="eu-de"
resource_group="my-resource-group"
logs_instance="my-cloud-logs"
cos_instance="my-cos"
vm_namespace="production"
```

## What is already on the cluster

Check what the cluster has before adding anything. On a ROVS cluster running OpenShift 4.21.27 (three `mx3d.metal.64x512` workers, `openshift-virtualization` add-on 4.21, ODF add-on 4.21.0), these commands showed what was present:

```bash
# Platform monitoring -- always present, IBM-managed
oc get pods -n openshift-monitoring

# The virtualization alerting rules that ship with the add-on
oc get prometheusrule -n openshift-cnv

# Is user workload monitoring switched on?
oc get pods -n openshift-user-workload-monitoring
```

<!-- ev: tested-on -->

Table: Observability components on the ROVS cluster checked

| Component | State on the cluster checked | Notes |
|---|---|---|
| Platform Prometheus, Alertmanager, Thanos Querier | **Present and running** in `openshift-monitoring` | Deployed by the Cluster Monitoring Operator. Not optional. |
| KubeVirt / CNV alerting rules | **Present** -- `kubevirt-cnv-prometheus-rules`, `prometheus-cdi-rules` and others in `openshift-cnv` | Arrive with the add-on. You do not create them. The set depends on the add-on version: a shared ROVS test cluster also had `prometheus-kubevirt-rules`; the lab production cluster (OpenShift 4.21.31) did not, and had `kubevirt-hyperconverged-prometheus-rule`, `prometheus-k8s-rules-cnv` and `prometheus-rules-cluster-network-addons-operator` instead. |
| Ceph / ODF alerting rules | **Present** -- `prometheus-ceph-rules` in `openshift-storage` | Only if the cluster was built with ODF. |
| **User workload monitoring** | **Not enabled.** The `openshift-user-workload-monitoring` namespace exists but is empty | You enable it. See Enable user workload monitoring. |
| **Cluster logging (Loki / ClusterLogForwarder)** | **Not installed.** No `cluster-logging` CSV, no Loki CRDs | `cluster-logging` and `loki-operator` are both available from the `redhat-operators` catalogue. |
| **RHACM** | **Not installed** on this cluster's data plane | `advanced-cluster-management` and `multicluster-engine` are available from `redhat-operators`, and ACM is also orderable as an IBM add-on. See RHACM licensing and the acm add-on. |
| **OADP / Velero** | **Not installed.** `redhat-oadp-operator` is available from `redhat-operators` | Covered in [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md). |
| Prometheus retention | `retentionSize: 10GB` on the observed cluster, no time-based override | Platform Prometheus is not a log archive and is not a long-term metrics store. |

Only three operators are blocked from OperatorHub: OpenShift Virtualization, NMState and Node Maintenance. They are add-on managed and cannot be installed by hand. **Everything on this page installs normally** -- logging, Loki, RHACM, the observability operators and the IBM agents. See [05 -- Understand what the virtualization add-on does on ROVS](05-the-virtualization-addon.md).

## The OVE Licence Boundary -- Read This Before You Build

ROVS is licensed exclusively under **OVE**, charged per instance-hour per bare metal worker. OVE is a narrower entitlement than a full OpenShift Container Platform subscription, and the narrowing lands on the tooling on this page.

IBM publishes the comparison as a table with a footnote, in [the ROVS overview](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-overview) and [the ROVS limitations page](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations), checked 9 September 2026. Three rows carry an asterisk, and the asterisk reads **"VMs only."**

This is IBM's OVE-versus-OCP licence comparison, from `rovs-overview.md`:

Table: What the OVE entitlement covers, from IBM's comparison

| Entitled under OVE | Scope |
|---|---|
| Enterprise Secured Kubernetes | Full |
| Hosted control planes | Full |
| Operator Lifecycle Manager | Full |
| Compliance and File Integrity Operators | Full |
| Virtual machine-based workload hosting | Full |
| **Container-based *infra* workload hosting** | Full |
| **User Workload Monitoring** | **VMs only** |
| **Platform Logging** | **VMs only** |
| **OpenShift GitOps** | **VMs only** |
| Metering and Cost Management SaaS Service | Full |

**Not entitled under OVE at all** (these need a full OCP subscription): container-based **user application** hosting; RHEL guest and hosted virtual OpenShift subscriptions; Runtimes, Build Tools and IDE; **CI/CD Pipelines**; Serverless; Service Mesh; Tracing.

**Entitled under neither OVE nor OCP** -- separately licensed whichever cluster type you buy: **Red Hat Advanced Cluster Management**, Red Hat Advanced Cluster Security, and Red Hat Quay.

### What this means in practice

**"Container-based infra workload hosting" is fully entitled. "Container-based user application hosting" is not entitled at all.** The containers that make your virtualisation platform work are infrastructure: operators, CSI drivers, the MTV pods that move a VM off vSphere, a backup product's controller, and an in-cluster log collector serving your VMs. The containerised line-of-business application your development team wants to deploy next to the VMs is not. If your plan for this cluster includes running microservices, that plan needs a standard OpenShift cluster, not a ROVS one.

**User Workload Monitoring, Platform Logging and GitOps are entitled for VMs only.** You may enable user workload monitoring to scrape metrics from your virtual machines. You may deploy the logging stack to collect and forward logs on behalf of your virtual machines. You may use OpenShift GitOps to manage `VirtualMachine` manifests. Pointing any of those three at a container-based user application on the same cluster is outside the entitlement.

**RHACM is a separate purchase.** It sits in neither column. To use the multi-cluster observability described later on this page, budget for the licence before you budget for the effort.

### OperatorHub does not enforce your entitlement

Nothing in the cluster stops you installing something you are not licensed for. On the cluster checked, the **OpenShift Pipelines** operator (`openshift-pipelines-operator-rh` v1.23.2) was installed and running, and CI/CD Pipelines is explicitly *not* in the OVE column.
<!-- ev: pipelines-operator -->

The technical outcome and the contractual outcome are different things. `oc get csv -A` is an audit tool, not a permission system. If you inherited a ROVS cluster, run it and compare the result against the OVE entitlement table before your next licence review.

## ODF is billed as its own line

OpenShift Data Foundation **Essentials** also sits outside both columns in Red Hat's SKU table. What a real invoice settles is the adjacent point -- that **an ODF line is billed separately at all**, rather than folded into the worker rate.

The SKU is not the same one. Red Hat's row is ODF *Essentials*, and the invoice line in the list that follows is `container.kubernetes.roks.odf.advanced`, ODF **Advanced**. The invoice does not settle where Essentials sits.

Settled against a real IBM Cloud invoice, not inferred: a ROVS cluster produced three distinct billing lines.

- `containers.kubernetes.vpc.<flavor>.roks` charged in `INSTANCE_HOURS` (the workers, carrying the OVE licence).
- `container.kubernetes.roks.odf.advanced` charged as `BAREMETAL_SERVER_MONTHLY` (**ODF, its own line**).
- `containers.kubernetes.cluster.roks` at zero (the cluster plan itself).
<!-- ev: invoice-lines -->

Budget ODF as a separate monthly cost per worker, not as something bundled into the bare metal price. IBM's pricing text -- *"NVME storage cost is included in the bare metal infrastructure cost"* -- refers to the hardware only, and says nothing about the ODF software subscription. See [49 -- Allocate ROVS worker costs to teams with chargeback queries](49-cost-management.md) for how to read your own invoice.

## Enable user workload monitoring

The platform Prometheus deliberately does not scrape workloads in user namespaces. To collect metrics that your own `ServiceMonitor` or `PodMonitor` resources define -- for example an exporter you run alongside a VM, or a VM that exposes a Prometheus endpoint -- turn on the second Prometheus instance.

This is one of the three asterisked rows. Enabling user workload monitoring to observe **virtual machines** is inside the OVE entitlement. Using it to observe container-based user applications on the same cluster is not.

Check the current state and the existing configmap:

```bash
# Check the current state -- on a fresh ROVS cluster this returns nothing
oc get pods -n openshift-user-workload-monitoring

# Inspect the existing platform monitoring configuration before changing it
oc get configmap cluster-monitoring-config -n openshift-monitoring -o jsonpath='{.data.config\.yaml}'
```

On the cluster checked, that configmap contained only a retention setting:
<!-- ev: tested-on -->

```yaml
prometheusK8s:
  retentionSize: 10GB
```

To enable user workload monitoring, add `enableUserWorkload: true` (the same setting is in [Red Hat's source for enabling monitoring of user-defined projects](https://github.com/openshift/openshift-docs/blob/main/modules/monitoring-enabling-monitoring-for-user-defined-projects.adoc), read 29 October 2026):

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: cluster-monitoring-config
  namespace: openshift-monitoring
data:
  config.yaml: |
    enableUserWorkload: true
    prometheusK8s:
      retentionSize: 10GB
```

Apply it and wait for the second stack to come up:

```bash
# Apply, then wait for the second stack to come up
oc apply -f cluster-monitoring-config.yaml
oc -n openshift-user-workload-monitoring rollout status statefulset/prometheus-user-workload

# Confirm
oc get pods -n openshift-user-workload-monitoring
```

On the lab production cluster, the rollout finished in 28 seconds with five pods (`prometheus-operator`, two `prometheus-user-workload`, two `thanos-ruler-user-workload`), and the setting was still in the configmap a minute later.
<!-- ev: uwm-rollout -->

You can then size and retain the user workload Prometheus separately, in its own configmap:

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: user-workload-monitoring-config
  namespace: openshift-user-workload-monitoring
data:
  config.yaml: |
    prometheus:
      retention: 15d
      volumeClaimTemplate:
        spec:
          storageClassName: ocs-storagecluster-ceph-rbd
          resources:
            requests:
              storage: 40Gi
```

### Use the general RBD class for monitoring PVCs, not the virtualization one

`ocs-storagecluster-ceph-rbd-virtualization` exists to give **VM disks** RBD block volumes with `krbd:rxbounce`, on a class IBM has validated for VM lifecycle operations. A Prometheus StatefulSet is not a VM and gains nothing from it. Put monitoring volumes on `ocs-storagecluster-ceph-rbd` -- the **cluster default** (`storageclass.kubernetes.io/is-default-class`) on the ROVS cluster checked here -- and leave the virtualization class for VMs. See [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class).

Roughly equivalent to installing a vROps management pack for something vCenter does not natively understand (an approximate mapping for orientation, not an IBM statement). The platform metrics were always there; user workload monitoring adds a second collector for the things the platform does not consider its own business.

## IBM Cloud Logs prerequisites

**IBM Cloud Logs** is IBM's managed log service. For a ROVS estate there are two entirely separate integrations.

Before either integration:

1. **An IBM Cloud Logs instance.** Provision one in the account. Standard instances retain priority logs for a **minimum of 7 days and a maximum of 90 days**.
2. **Two Cloud Object Storage buckets, not one, and an IAM authorization between them.** IBM:
   *"You need two dedicated IBM Cloud Object Storage buckets that will be used by your IBM Cloud
   Logs service instance to store log artifacts. A data bucket. A metrics bucket."* Configure them
   before you start ingesting, not after. IBM also says: *"You must configure the direct endpoint as the bucket endpoint."* and *"Do not configure archiving for a period of less than 7 days."* ([IBM: About buckets](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-about-bucket), read 29 October 2026).

!!! danger "Three things about the Logs buckets that are easy to get wrong"
    From [About buckets](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-about-bucket) and
    [Configuring the metrics bucket](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-configure-metrics-bucket),
    These are IBM's statements.

    - **A service-to-service authorization is mandatory**, and nothing works without it. IBM: *"You
      must define a service to service (S2S) authorization between IBM Cloud Logs and IBM Cloud
      Object Storage"*. In Terraform that is an `ibm_iam_authorization_policy`; in the console it is
      under **Manage > Access (IAM) > Authorizations**.
    - **No retention policy, no archive policy, no object lock, no public access** on either bucket.
      IBM: *"IBM Cloud Logs requires deletion permissions on the logs and metrics buckets."* A
      compliance-minded account that applies retention by default will break Logs in a way that
      reads like a permissions bug.
    - **Use two buckets, not one.** IBM permits *"the same bucket as your data bucket and your
      metrics bucket"* but recommends against it ([About buckets](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-about-bucket)): *"Use different buckets for data and for metrics
      for production environments."* IBM also recommends **Cross Region resiliency** for them ([About buckets](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-about-bucket)).

    The buckets may be in a different region from the Logs instance, and even in a different
    account.

List the instances you can use:

```bash
# List Cloud Logs instances in the account
ibmcloud resource service-instances --service-name logs

# List COS instances you could use for the long-term bucket
ibmcloud resource service-instances --service-name cloud-object-storage
```

## Connect the cluster to IBM Cloud Logs

This is the platform half, [Connect the cluster to IBM Cloud Logs](#connect-the-cluster-to-ibm-cloud-logs). It gives you `virt-launcher`, `virt-handler`, `virt-controller`, CDI, ODF and operator logs in one searchable place. That covers the "why will this VM not start" class of problem, and is what [45 -- Troubleshoot ROVS VMs, networks and storage with IBM topics](45-troubleshooting.md) sends you digging for with `oc logs`.

IBM documents the connection through the console:

1. Provision the IBM Cloud Logs instance if you do not have one. It must be in the **same IBM Cloud account** as the cluster, but may sit in a different region and resource group.
2. In the IBM Cloud console, open the cluster's resource page.
3. Under **Integrations**, find the logging option and click **Connect**.
4. Select the IBM Cloud Logs instance and click **Connect**.

A cluster can be connected to **one** logging instance at a time. To move it, disconnect and reconnect to the other instance.

### Connect it after the cluster exists

[04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md) lists no observability option in its ten-step console walkthrough, and the page has no order-time route to verify.

`ibmcloud ks cluster create vpc-gen2` has **27 flags and none of them connects an observability instance**, exactly as none of them selects storage. A cluster built from the CLI came up with no logging and no monitoring configuration. On a freshly built one, `ibmcloud ob logging config ls` and `ob monitoring config ls` both returned `404`.
<!-- ev: cli-flags -->

Connect it afterwards, from the console, as the numbered console steps describe. There is no working CLI route for IBM Cloud Logs, and two that look like one are not:

- **`ibmcloud ks logging`** forwards to a **syslog** server via the Fluentd add-on. IBM's own help: *"The only supported value is `syslog`."* Its older `ibm` type is marked `[Deprecated]`. It cannot target an IBM Cloud Logs instance.
- **`ibmcloud ob logging config create`** targets **LogDNA**, the service IBM Cloud Logs replaced. On this account it returned `404` for every command, against two different clusters, by instance name and by GUID. So it is the wrong tool here, and it did not work either. The same was true of `ob monitoring`, which *is* the right tool for a Sysdig Monitoring instance.
<!-- ev: cli-flags -->


## What Connect does

Clicking **Connect** issued:

```
POST /containers/cluster-management/api/clusters/<clusterID>/integrations
```

That created an **IBM Cloud Schematics workspace** that ran a published module. The modules are open source, so you can read what the button does:
<!-- ev: connect-workspace -->

Table: The Terraform modules behind the Connect button

| Integration | Module | Version used | Workspace name |
|---|---|---|---|
| Logging | [`terraform-ibm-modules/terraform-ibm-logs-agent`](https://github.com/terraform-ibm-modules/terraform-ibm-logs-agent) | `v1.15.1` | `logging-<clusterID>` |
| Monitoring **and** Workload Protection | [`terraform-ibm-modules/terraform-ibm-monitoring-agent`](https://github.com/terraform-ibm-modules/terraform-ibm-monitoring-agent) | `v1.8.4` | `monitoring-workload-protection-<clusterID>` |

Both use the `solutions/fully-configurable` folder.

**Monitoring and Workload Protection are one integration, not two.** They share a single workspace and a single agent. Workload Protection is three variables on that agent: `cluster_shield_deploy` (runtime detection and policy enforcement), `enable_host_scanner` (host vulnerability scanning) and `enable_kspm_analyzer` (Kubernetes Security Posture Management). The module defaults all three to `true`.

**This is why there is no CLI command.** The integration is not a containers-service feature with an API of its own -- it is a Schematics workspace. So you can reproduce it in code with `ibmcloud schematics workspace new`.

### IBM's default agent memory is not enough on a bare metal ROVS worker

`terraform-ibm-monitoring-agent` defaults `agent_requests_memory` and `agent_limits_memory` to **`1024Mi`**. The Sysdig agent scales its work with core count. On the 64-core `mx3d.metal.64x512` workers it reached about **835 MiB** for the main process plus subprocesses, and the pods were `OOMKilled`:

```
restarts=4  lastReason=OOMKilled  exit=137  ready=false
```

The agent's own log showed nothing wrong -- it logged normal startup right up to the kill. The only place the cause appeared was the pod's `lastState.terminated.reason`:

```bash
oc get pod -n ibm-observe <sysdig-agent-pod> \
  -o jsonpath='{.status.containerStatuses[*].lastState.terminated.reason}'
```

Raise `agent_requests_memory` and `agent_limits_memory` on the workspace. The Cluster Shield pods were unaffected -- they have their own `cluster_shield_*` resource variables and ran fine at the defaults.
<!-- ev: agent-memory -->

## Forward logs from inside the VMs

This is [Forward logs from inside the VMs](#forward-logs-from-inside-the-vms), the half that matters to a VMware administrator and the half the platform integration does not give you.

The IBM Cloud Logs agent is based on **Fluent Bit**. Inside a guest it is an ordinary operating system package: you install it, point it at an ingestion endpoint, give it credentials, and tell it which files to tail. IBM documents the procedure for Linux and for Windows.

The practical difference on ROVS is that your "server" is a KubeVirt VM rather than a VPC virtual server instance. Three consequences follow, the third in Install the in-guest agent at build time, and all three are design decisions to make once, not per VM.

### 1. The VM needs egress to the ingestion endpoint

A VM with no route off the cluster cannot ship logs anywhere. This is a networking question and it depends on the topology you chose:

Table: Egress to IBM Cloud Logs by VM network topology

| VM network topology | Egress to IBM Cloud Logs? | What to do |
|---|---|---|
| **Pod network** (masquerade), the default | Yes (see The RHEL 9 agent run) | Nothing extra. A RHEL 9 VM on the pod network of the lab production cluster downloaded the agent and sent logs to the public ingress endpoint. |
| **Localnet CUDN** on a VPC subnet with a public gateway | Yes | Nothing extra. See [12 -- Create and attach a public gateway in IBM Cloud VPC](12-public-gateways.md). |
| **Localnet CUDN**, private-only subnet | Only via a VPE gateway or a routed path | Provision a Virtual Private Endpoint for the Logs service, or route through a network path that reaches it. |
| **Layer 2 CUDN**, isolated overlay | **No** | The VM is deliberately cut off. Either add a second interface on a routable network ([52 -- Build multi-NIC VM networks and VNF routers on ROVS](52-multi-network-vm-topologies.md)) or accept that these VMs are not centrally logged. |
| **Layer 2 with a router VM** | Via the router | Egress follows whatever the router pattern allows. See [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md). |
<!-- ev: egress-pod-network -->

Outbound traffic protection is off on ROVS and cannot be enabled. This removes one obstacle you would hit on a standard ROKS cluster. It does not create a route where none exists -- an isolated Layer 2 CUDN is still isolated.

### 2. Authentication: a ROVS VM is not a VPC virtual server instance

IBM states that for IBM Cloud OpenShift clusters, IBM Cloud Linux virtual server instances and IBM Cloud Windows virtual server instances, the IBM Cloud Logs agent supports both **Service ID API key** and **Trusted Profile** authentication.

A VM running on OpenShift Virtualization is not a VPC virtual server instance. It has no VPC instance identity, so the compute-resource trusted profile mechanism that a VSI would use is not available to it in the same form.

The path that is unambiguously available is a **Service ID with an API key**, scoped to the `Sender` role on the Logs instance.
<!-- ev: service-id -->

```bash
# Create a service ID for VM log ingestion
ibmcloud iam service-id-create rovs-vm-log-sender \
  --description "IBM Cloud Logs agent inside ROVS VMs"

# Grant it permission to send logs to the Logs instance
ibmcloud iam service-policy-create rovs-vm-log-sender \
  --roles Sender \
  --service-name logs \
  --service-instance LOGS_INSTANCE_GUID

# Create the API key the agent will use
ibmcloud iam service-api-key-create rovs-vm-log-key rovs-vm-log-sender \
  --description "Cloud Logs agent key"
```

!!! warning "A VM on ROVS cannot use a Trusted Profile for this. Use the service ID API key."
    This is not a preference and not a fallback -- it is the only path. IBM states the restriction
    in one sentence, on the Windows agent topic
    ([`cloud-logs-agent-windows`](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-agent-windows),
    last updated 21 January 2025), verbatim:

    > "You can use a service ID or a Trusted Profile to authenticate with the IBM Cloud Logs
    > service. Trusted Profile are only supported on Virtual Servers for VPC."

    (The grammar is IBM's.) The Linux topic says the same through the name of the mode: the auth
    mode is literally **`VSITrustedProfile`**, and its prerequisite is *"You must create the
    instance with the metadata service enabled and link the trusted profile to your instance by
    specifying the ID when creating it."*

    **Why it cannot be worked around.** The identity token comes from the VPC instance metadata
    service, over the link-local endpoint with a `Metadata-Flavor: ibm` header, and IAM binds the
    profile to the instance **at provisioning time** -- *"The trusted profile information cannot be
    changed after the instance creation."* A KubeVirt VM on ROVS is not a VPC instance: it is not
    created by `ibmcloud is instance-create`, has no trusted profile to link, and reaches no VPC
    metadata service of its own.

### Do not bake the API key into a golden image

An API key in a template disk is an API key in every VM you ever clone from it, recoverable by anyone who can read the disk. Inject it at first boot from a Kubernetes Secret via cloud-init, and rotate it on a schedule. See [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md).

## Install the in-guest agent at build time

Put the agent in the image or in the first-boot configuration, not on each VM by hand.

For Linux VMs, add the agent installation to the cloud-init `userData` on the VM (or, better, bake it into the golden image and let cloud-init supply only the credentials and endpoint):

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: vm-logging-cloudinit
  namespace: production
stringData:
  userData: |
    #cloud-config
    runcmd:
      # The agent is Fluent Bit. There is no IBM repository to add; take the file name
      # from the agent release notes.
      - [ curl, -sSfo, /var/tmp/logs-agent.rpm, "https://logs-router-agent-install-packages.s3.us.cloud-object-storage.appdomain.cloud/logs-router-agent-1.9.1.rpm" ]
      - [ curl, -sSfo, /var/tmp/logs-agent.rpm.sha256, "https://logs-router-agent-install-packages.s3.us.cloud-object-storage.appdomain.cloud/logs-router-agent-1.9.1.rpm.sha256" ]
      - [ sh, -c, "cd /var/tmp && echo \"$(cut -d' ' -f1 logs-agent.rpm.sha256)  logs-agent.rpm\" | sha256sum -c" ]
      - [ rpm, -ivh, /var/tmp/logs-agent.rpm ]
      # Credentials and endpoint are arguments to IBM's post-install script, not a config file.
      - [ /opt/fluent-bit/bin/post-config.sh, -h, <ingress-host>, -p, "443",
          -a, IAMAPIKey, -k, <key-injected-at-boot>,
          --application-name, production, --subsystem-name, vm-logs ]
      - [ chmod, "600", /etc/fluent-bit/env.conf ]
      - [ sh, -c, "systemctl daemon-reload && systemctl restart fluent-bit" ]
```

Reference the Secret from the VM's cloud-init volume:

```yaml
      volumes:
        - name: cloudinitdisk
          cloudInitNoCloud:
            secretRef:
              name: vm-logging-cloudinit
```

On a RHEL 9 VM from the `rhel9` DataSource, this Secret installed and started the agent at first boot, and a line written to `/var/log/ch47-test.log` was in Cloud Logs 2 seconds later. The agent stayed running after the `chmod 600`. The first three commands are needed: without them, `rpm` stopped with `open of /var/tmp/logs-agent.rpm failed: No such file or directory` and cloud-init reported `status: error`.
<!-- ev: cloud-init-run -->

Roughly equivalent to the syslog-forwarder or Log Insight agent rollout you have already done on vSphere (an approximate mapping for orientation, not an IBM statement). It has the same problems: image bake versus post-deploy, credential distribution, and the VMs on the isolated segment that nobody can reach. On vSphere, ESXi host syslog was a partial safety net; here the equivalent (`virt-launcher` logs) tells you about the hypervisor's view and nothing about the guest.

## The RHEL 9 agent run

A RHEL 9.8 VM on the pod network, created from the `rhel9` DataSource, ran the agent. The agent version was 1.9.1, the newest on IBM's [agent release notes](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-release-notes-agent) at the time, for RHEL 9: `logs-router-agent-1.9.1.rpm`.

- **Install.** `curl` downloaded the RPM and its `.sha256` file from
  `logs-router-agent-install-packages.s3.us.cloud-object-storage.appdomain.cloud`, and
  `sha256sum -c` printed `OK`. `rpm -ivh` installed it with no other packages and no Red Hat
  subscription. It enabled the `fluent-bit` service and printed `Run
  /opt/fluent-bit/bin/post-config.sh to configure the agent`.
- **Configure.** `post-config.sh -h <guid>.ingress.eu-de.logs.cloud.ibm.com -p 443 -a IAMAPIKey -k
  <key> --application-name ... --subsystem-name ...` wrote `outputs.conf` and `env.conf`,
  restarted the service and printed `IBM Cloud Logs agent is active and running!`
- **Delivery.** A line appended to `/var/log/ch47-test.log` was in Cloud Logs about
  5 seconds later. It carried the application and subsystem names, the file name and the host
  name. It was read back with the Cloud Logs query API.
<!-- ev: rhel9-agent -->

### Three things IBM's page does not tell you

- **The API key was readable by every user in the VM.** `post-config.sh` wrote it into
  `/etc/fluent-bit/env.conf` with mode `644`. Run `chmod 600 /etc/fluent-bit/env.conf` after
  configuring; the agent kept running after it.
- **RHEL's main logs were not collected by default.** The installed `inputs.conf` tailed
  `Path /var/log/*.log`, not the `/var/log/**/*.log` shown on IBM's page. On RHEL that misses
  `/var/log/messages` and `/var/log/secure`, which do not end in `.log`, and every subfolder. Add
  them to `Path` in `/etc/fluent-bit/inputs.conf`. In one run, only the test file reached Cloud
  Logs.
- **The agent opened a port on all interfaces.** Fluent Bit's HTTP server listened on
  `0.0.0.0:8081` inside the VM.
<!-- ev: rhel9-agent -->

**There is no repository.** IBM's step is headed *"Download the required RPM or DEB packages"*. Any `yum`/`dnf` repository configuration you find for this agent did not come from IBM.

**One caution on IBM's own page.** The Linux page's uninstall section names Sysdig's agent, not Fluent Bit (*"`sudo yum erase draios-agent`"*), which looks like a copy-paste from the Monitoring agent page. The package installed here was `logs-router-agent`.

## Activity Tracker Event Routing

The cluster's **Integrations** panel lists Activity tracking beside Logging and Monitoring, which makes it look like a fourth cluster integration. It is not one.

### It is an account-level service, and the finest filter is a region

Event Routing carries **IBM Cloud auditing events** -- who called which IBM Cloud API against which service. That is a different stream from the Kubernetes API server audit log in [56 -- Check what a ROVS virtual machine runs as on the host](56-vm-security.md), which is per-cluster and uses the audit webhook. You want both, for different questions.

Two objects make it work:

- a **target**, which is a destination (an IBM Cloud Logs instance, Object Storage, Event Streams or App Configuration), and
- a **route**, which says which regions' events go to which targets.

**Routes filter by region and nothing finer.** There is no per-cluster, per-resource-group or per-service rule. So a route covering your cluster's region carries *every* audit event for that region in the whole account. On a shared account that means you receive other teams' activity, and they may receive yours. Decide that deliberately -- it is a data question, not a plumbing one.

### Check write_status, not whether the target exists

!!! danger "Check `write_status`, not whether the target exists"
    Events that match no route go to the account's **default targets**. That is a sensible design
    and a quiet failure mode.

    A target whose destination has been deleted stays configured, stays the default, and fails
    every write. The console and `target ls` both keep showing it. Nothing warns you. **The only
    place the truth appears is the target's own `write_status`:**

    ```bash
    ibmcloud atracker target get --target TARGET --output JSON \
      | jq '.write_status'
    ```

    ```json
    { "status": "failed", "last_failure": "...", "reason_for_last_failure": "Forbidden" }
    ```

    A healthy target reads `{"status": "success"}`. If you inherit an account, check this before
    you trust anything else about its auditing.

On a live account, a default target had been failing every write for over a month, and the account had delivered no auditing events in that time while appearing fully configured.
<!-- ev: atracker-write-status -->

### Setting it up

A target pointing at your Cloud Logs instance, then a route for your region:

```bash
ibmcloud atracker target create --name my-at-target --type cloud-logs \
  --target-crn "$(ibmcloud resource service-instance my-logs --output json | jq -r '.[0].crn')"

ibmcloud atracker route create --name my-route --target-ids TARGET_ID --locations eu-de

ibmcloud atracker target get --target my-at-target --output JSON | jq '.write_status'
```

Unlike logging and monitoring, Event Routing is not installed by a Schematics workspace, because there is nothing to install into the cluster. It is two account-level API objects, so the CLI is the whole story.

## The Windows Server 2022 run

A Windows Server 2022 Datacenter Evaluation VM on the pod network ran both agents. It was cloned from a golden image built with the `windows-efi-installer` pipeline ([38 -- Build Windows VMs on ROVS](38-windows-vms.md)), with 4 vCPUs and 8 GiB of memory. The commands below run in the guest in an elevated PowerShell session. The IBM Cloud Logs agent and the IBM Cloud Monitoring Windows bundle are different programs with different credentials: the logging agent uses the service ID API key from the section on authentication above, and the monitoring bundle uses a Monitor API token.

### The IBM Cloud Logs agent for Windows

IBM's page for the [Windows agent](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-agent-windows) reads the Windows Event Log with Fluent Bit. The agent used was version 1.9.1, the newest on the release notes.

```powershell
$b = "https://logs-router-agent-install-packages.s3.us.cloud-object-storage.appdomain.cloud"
cd $env:TEMP
Invoke-WebRequest "$b/logs-agent-windows-1.9.1.zip" -OutFile a.zip -UseBasicParsing
Invoke-WebRequest "$b/logs-agent-windows-1.9.1.zip.sha256" -OutFile a.zip.sha256 -UseBasicParsing
(Get-FileHash a.zip -Algorithm SHA256).Hash; Get-Content a.zip.sha256
Expand-Archive a.zip "C:\Program Files\" -Force
cd "C:\Program Files\logs-agent"
Invoke-WebRequest https://logs-router-agent-config.s3.us.cloud-object-storage.appdomain.cloud/configure-logs-agent.ps1 -OutFile configure-logs-agent.ps1 -UseBasicParsing
./configure-logs-agent.ps1 -TargetHost LOGS_GUID.ingress.eu-de.logs.cloud.ibm.com -TargetPort 443 `
  -AuthMode IAMAPIKey -IAMApiKey API_KEY -Channels 'Application,System,Security'
```

The hash printed by `Get-FileHash` and the one in the `.sha256` file were the same. The script wrote `fluent-bit.conf`, `input-windows-event-log.conf`, `output-logs-router-agent.conf`, `parsers.conf` and `plugins.conf` in `C:\Program Files\logs-agent\etc`. The output file named the host, port 443 and `Authentication_Mode IAMAPIKey`, and did not contain the key.

Three things in IBM's page needed a change or are not in the generated files:

- **The metadata filter in IBM's page stops the agent.** The page's `modify` filter has `Add meta.source ${SOURCE}`, `Add meta.channel ${Channel}` and `Add meta.providerName ${ProviderName}`. Fluent Bit reads `${...}` in a configuration file as an environment variable, and none of the three is set. The agent ended with `Invalid operation add : meta.source in configuration` and `Failed initialize filter modify.0`. This filter worked, and put `applicationName`, `subsystemName` and a nested `meta` object on each event:

  ```
  [FILTER]
      Name modify
      Match winevtlog.*
      Copy ProviderName subsystemName
      Add applicationName ${COMPUTERNAME}
      Copy Channel meta.channel
      Copy ProviderName meta.providerName
      Add meta.source windows_event_log
      Add meta.environment prod
      Add meta.platform windows

  [FILTER]
      Name nest
      Match winevtlog.*
      Operation nest
      Wildcard meta.*
      Nest_under meta
      Remove_prefix meta.
  ```

  Put both filters in `fluent-bit.conf` between the two `@INCLUDE` lines.
- **The generated configuration has no metadata filter.** IBM's page says to add `applicationName` and `subsystemName`, and `configure-logs-agent.ps1` does not.
- **The service path.** IBM's `sc.exe create fluent-bit binpath= ...` line stored the path as `fluent-bit.exe -c " C:\Program Files\logs-agent\etc\fluent-bit.conf\` when it was run from a PowerShell script, and the service stopped with error 1067. Set the path in the registry instead, with both paths quoted:

  ```powershell
  # after IBM's sc.exe create line
  Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\fluent-bit' -Name ImagePath `
    -Value '"C:\Program Files\logs-agent\bin\fluent-bit.exe" -c "C:\Program Files\logs-agent\etc\fluent-bit.conf"'
  New-ItemProperty 'HKLM:\System\CurrentControlSet\Services\fluent-bit' -Name Environment `
    -Value 'IAM_API_KEY=API_KEY' -PropertyType MultiString
  sc.exe start fluent-bit
  ```

After the start, `sc.exe query fluent-bit` read `RUNNING`, and the agent's health endpoint on `http://localhost:8081/api/v1/health` returned `200`. A test event written with `eventcreate /ID 777 /L APPLICATION /T INFORMATION /SO ROVSObsTest /D "ROVS Windows log test 912"` was in Cloud Logs within 20 seconds, found with the query `source logs last 30m | filter $l.subsystemname == 'ROVSObsTest'`. It carried `applicationName` set to the computer name, `Channel` `Application` and `EventID` `777`. The first events were the machine's own Application log entries, for example certificate updates from `Microsoft-Windows-CAPI2`. The health endpoint listens on all interfaces, as on Linux.
<!-- ev: windows-logs-agent -->

### The IBM Cloud Monitoring bundle for Windows

IBM states that the standard monitoring agent cannot be installed on Windows. A Windows system sends metrics through the **Windows Prometheus Bundle**: an MSI that installs the Prometheus `windows_exporter` and a Prometheus agent that remote-writes to the Monitoring instance ([Monitoring a Windows environment](https://cloud.ibm.com/docs/monitoring?topic=monitoring-windows)). The page does not mention the unified agent or Workload Protection.

The bundle needs the instance's **Monitor API token**. The instance's service-key access key was refused. The token came from the instance API: `GET https://eu-de.monitoring.cloud.ibm.com/api/token` with an IAM bearer token and the header `IBMInstanceID: <instance GUID>`.

```powershell
cd $env:TEMP
Invoke-WebRequest https://github.com/sysdiglabs/Sysdig-Windows-Prometheus-Bundle/releases/download/v1.9.0/windows_exporter-1.9.0-x64.msi -OutFile we.msi -UseBasicParsing
Start-Process msiexec.exe -Wait -ArgumentList '/i','we.msi', `
  'ENABLED_COLLECTORS=cpu,logical_disk,os,system,net,memory', `
  'SYSDIG_URL=https://ingest.prws.eu-de.monitoring.cloud.ibm.com/prometheus/remote/write', `
  'SYSDIG_TOKEN=MONITOR_API_TOKEN','/qn'
Get-Service windows_exporter, prometheus_agent
```

The command installed two services, `windows_exporter` and `prometheus_agent`, and both read `Running`. Three details differ from IBM's page:

- **The default collector `cs` stops the exporter.** IBM lists `cs` among the default collectors. With `windows_exporter` 1.9.0 and `cs` in `ENABLED_COLLECTORS`, the service stopped with `couldn't enable collectors` `err="unknown collector cs"` and the Service Control Manager error `Incorrect function`. After `msiexec /x` and a new install without `cs`, both services ran.
- **The ingestion host.** IBM's table lists both `ingest.eu-de.monitoring.cloud.ibm.com` and `ingest.prws.eu-de.monitoring.cloud.ibm.com` for Frankfurt. A `POST` with a valid token and an invalid body returned `404` from the first and `400` `Failed to read write request body` from the second, which means the second accepted the token.
- **The token.** The page links to a topic on Monitor API tokens and does not say that the API returns one.

The exporter answered on `http://localhost:9182/metrics` with `windows_os_info`. About a minute later the Monitoring PromQL API returned `windows_os_info` with `instance="WIN-FVSAROVA19E"`, `job="windows_exporter"` and `product="Windows Server 2022 Datacenter Evaluation"`, and `windows_cpu_time_total` for each core pair.
<!-- ev: windows-monitoring-bundle -->

## IBM Cloud Monitoring from inside the guest

The same argument applies to metrics, with one difference: for metrics you do not need an agent inside the guest to start.

The IBM Cloud Monitoring agent that runs on the cluster's workers, with its ready-made KubeVirt integration, collects VM metrics from the hypervisor side. Nothing is installed in the guest. It adds two dashboards and a set of recommended alerts for VMs. [128 -- Monitor ROVS VMs with the IBM Cloud Monitoring cluster agent](128-monitor-vms-with-the-ibm-cloud-monitoring-cluster-agent.md) installs it and shows both dashboards with live data.

Cluster Prometheus also reports per-VM CPU, memory, network and storage from the hypervisor's side. With the QEMU guest agent installed it also reports guest hostname, interfaces, filesystem usage and guest-side memory ([42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md)). For many estates the cluster agent is enough.

Add an **IBM Cloud Monitoring** agent inside the guest when you need what only the guest knows: per-process metrics, service-level checks, application instrumentation, and metrics correlated with the rest of your IBM Cloud estate rather than with this one cluster.

IBM's guidance is to deploy Monitoring agents within VM operating systems "to collect guest-level metrics ... complementing the cluster-level metrics collected by OpenShift Observability". On Linux the installation is the standard agent procedure documented for VPC virtual servers. On Windows IBM states that the standard agent cannot be installed, and the Windows Prometheus Bundle in [The Windows Server 2022 run](#the-windows-server-2022-run) replaces it.

### One agent, two services

IBM Cloud uses a single unified agent that can serve both **IBM Cloud Monitoring** (metrics) and **Security and Compliance Center Workload Protection** (vulnerability scanning, runtime threat detection, posture management). You cannot run two instances of the agent on the same host, but by connecting the Monitoring instance to the Workload Protection instance one agent feeds both.

The two instances must be in the **same region**, and one Monitoring instance connects to exactly one Workload Protection instance. The Windows bundle is not the unified agent, so it does not apply to a Windows guest.

If in-guest security scanning is on your roadmap, decide this before you roll out the metrics agent, so you deploy the agent once.

Roughly equivalent to installing VMware Tools, then the security agent, then the monitoring agent on a guest build (an approximate mapping for orientation, not an IBM statement). IBM has at least collapsed two of those three into one binary.

## RHACM Multi-Cluster Observability

Everything above assumes one cluster. **Red Hat Advanced Cluster Management (RHACM)** is what you reach for when it is not. The material in this and the next RHACM sections is from [Red Hat's observability guide](https://docs.redhat.com/en/documentation/red_hat_advanced_cluster_management_for_kubernetes/2.16/html/observability/index), version 2.16, matching the ACM add-on version reported below.

### What RHACM adds

RHACM does not replace the in-cluster stack; it aggregates it. Each managed cluster keeps its own Prometheus and Alertmanager. RHACM adds a hub with:

Table: Components RHACM adds on the hub

| Component | Role |
|---|---|
| Multicluster Observability Operator | Deploys the observability stack and pushes a metrics collector to each managed cluster. |
| **Grafana** | The customisable dashboard layer the in-cluster stack does not give you, including **preconfigured OpenShift Virtualization dashboards**. |
| Observability add-on controller | Handles the managed clusters. |
| **Thanos** Querier, Ruler and Compactor | Global query across clusters, centralised alert evaluation, and long-term metric storage in object storage. |

The **ACM/OpenShift Virtualization dashboards** folder in Grafana includes an executive dashboard and a single-VM view showing CPU, memory, network transmit and receive, dropped packets, storage IOPS and traffic, and filesystem usage per virtual server. There is also a **right-sizing recommendation dashboard**, enabled through the `MultiClusterObservability` CR, which compares suggested CPU and memory allocation with current usage and reports the savings from applying them.

Roughly equivalent to the vROps rightsizing and reclamation reports (an approximate mapping for orientation, not an IBM statement). Roughly equivalent to a vROps instance with remote collectors reporting to a central analytics cluster, or Aria Operations managing several vCenters, for the hub-and-spoke design as a whole; the Grafana VM dashboards correspond to the vROps VM summary view.

### RHACM observability is not enabled by installing RHACM

The observability feature is off by default. After creating the `MultiClusterHub` you must enable observability separately and create the `MultiClusterObservability` instance, which requires an object storage backend.

### Set a default StorageClass before creating the observability instance

RHACM's installation requires a **cluster** default StorageClass -- `storageclass.kubernetes.io/is-default-class`. On the ROVS cluster checked here that is `ocs-storagecluster-ceph-rbd`, which is the right choice. IBM's tutorial suggests setting `ocs-storagecluster-ceph-rbd-virtualization` as the cluster default instead; **do not follow that on a cluster running VMs.** Every incidental PVC on the cluster would then land on the class intended for VM disks.

Nothing is gained by it either. VM disks already resolve to the virtualization class without touching the cluster default: it carries the separate `storageclass.kubevirt.io/is-default-virt-class` annotation, and CDI uses **that** one for DataVolumes. Two annotations, two classes, both already correct. Leave both alone and name the class explicitly where it matters ([35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class)).

## RHACM licensing and the acm add-on

**RHACM is separately licensed.** It appears in neither the OVE column nor the OCP column of IBM's comparison table -- it is a purchase either way. IBM's own tutorial is explicit that installing RHACM "requires a license and subscription agreement".

On IBM Cloud there are two routes:

Table: Routes to install RHACM on IBM Cloud

| Route | How | Notes |
|---|---|---|
| Install the operator yourself | `advanced-cluster-management` from the `redhat-operators` catalogue, then create a `MultiClusterHub` | Available on the ROVS cluster checked for this page. You own the licence relationship. |
| **The IBM `acm` cluster add-on** | `ibmcloud ks cluster addon enable acm --cluster HUB --param 'billingPlan=PLAN' --param 'isLicenseAccepted=true'` | IBM handles the licence through the add-on's billing plan. |

The add-on takes a **billing plan**. IBM documents `KUBERNETES` for the **ACM for Kubernetes** plan. The ROVS cluster creation flow additionally offers **ACM for Virtualization** as a plan when you elect to make the new cluster an ACM hub.

### The plan on the live cluster

On a shared ROVS test cluster, `ibmcloud ks cluster addon ls` reported the `acm` add-on at version **2.16.0**, health `normal`, with options `billingPlan: VIRTUALISATION` and `isLicenseAccepted: true`. So the **ACM for Virtualization** plan was selectable.

However, IBM's ACM overview page tags that plan **"Coming soon"**, describing it as "a version of Red Hat Advanced Cluster Management for Kubernetes ... designed for organizations that want to manage VMs exclusively". Treat the plan's exact entitlement -- specifically whether it permits managing container workloads on managed clusters -- as something to confirm with IBM rather than infer.

### The add-on is documented to install the operator; on the shared test cluster it had not

[Setting up the Advanced Cluster Management add-on](https://cloud.ibm.com/docs/openshift?topic=openshift-acm) describes the add-on as installing ACM, not as registering a licence: *"Use the UI to install the ACM add-on and ACM operator to the hub cluster."* It also closes off the obvious alternative: *"Installing ACM from OperatorHub is not supported for IBM Cloud clusters. To install ACM, follow the instructions on this page."*

On the shared ROVS test cluster the add-on still reported `2.16.0`, health `normal`, *"Addon Ready"*, while `oc get csv -A`, `oc get ns` and `oc get crd` returned **no ACM operator, no namespace, and no `MultiClusterHub` or `ManagedCluster` CRD**. The documented behaviour and the cluster disagreed. Something was wrong there, not merely undocumented.

The most likely cause is a missing prerequisite, and it is one you can check. IBM requires a trusted profile on the hub cluster *before* the add-on is enabled, and is explicit about the consequence: *"Wait for the secret to appear before proceeding to install the ACM add-on. If you proceed before the secret is created, the ACM add-on installation will fail."* The secret is `ibm-cloud-credentials` in `kube-system`:

```bash
oc get secrets -n kube-system | grep ibm-cloud-credentials
```

That cluster carried `Trusted Profile ID: -`, so that prerequisite was never met.

The same `acm` add-on (2.16.0), enabled on this series' RHACM hub after a trusted profile was set, installed a `MultiClusterHub` that reported `Running` at 2.16.5. The hub is a standard cluster, not ROVS, so the two clusters differ in more than the profile. Whatever the cause, check for the `MultiClusterHub` itself (`oc get multiclusterhub -A`), not the add-on's health status.
<!-- ev: acm-addon -->

!!! danger "A trusted profile on a cluster is permanent"
    IBM, on the same page: *"Once you add a trusted profile to a cluster, it cannot be removed and
    you cannot resume using an API key for your resources."* This applies to any cluster you set one
    on, not only an ACM hub. Decide before you set it.

## Configure the RHACM metrics store

RHACM observability needs S3-compatible object storage for Thanos. On IBM Cloud that is Cloud Object Storage, addressed with **HMAC** service credentials:

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: thanos-object-storage
  namespace: open-cluster-management-observability
type: Opaque
stringData:
  thanos.yaml: |
    type: s3
    config:
      bucket: <bucket-name>
      endpoint: s3.us-east.cloud-object-storage.appdomain.cloud
      insecure: true
      access_key: <hmac-access-key-id>
      secret_key: <hmac-secret-access-key>
```

Create the credentials with HMAC enabled and use the resulting keys:

```bash
ibmcloud resource service-key-create acm-thanos-key Writer \
  --instance-name "$cos_instance" \
  --parameters '{"HMAC":true}'

ibmcloud resource service-key acm-thanos-key
```

## Write custom alerts for the RHACM hub

In-cluster custom alerts are `PrometheusRule` custom resources, exactly as shown in [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md). **RHACM multi-cluster alerts are not.** The rule format changes.

RHACM's Thanos Ruler reads its custom rules from a **ConfigMap**, and the ConfigMap's name, namespace and data key all matter:

- The ConfigMap must be named `thanos-ruler-custom-rules` and live in `open-cluster-management-observability` on the **hub**. The YAML in this chapter sets no label; the name and namespace are what the page's YAML shows.
- The data key must be exactly `custom_rules.yaml`.

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: thanos-ruler-custom-rules
  namespace: open-cluster-management-observability
data:
  # The key must be exactly custom_rules.yaml
  custom_rules.yaml: |
    groups:
      - name: VirtualMachineAlerts
        interval: 30s
        rules:
          - alert: VirtualMachineNotRunning
            expr: kubevirt_vm_info{status!="running"} > 0
            for: 2m
            labels:
              severity: critical
              alert_type: vm_not_running
            annotations:
              summary: "VM {{ $labels.name }} is not running on {{ $labels.cluster }}"
              description: "VM {{ $labels.name }} in namespace {{ $labels.namespace }} is not running."
```

Before writing a rule, confirm the metric actually reaches the hub. Query Thanos directly from inside the query pod:

```bash
# On the hub cluster
oc -n open-cluster-management-observability exec -it \
  $(oc get pod -n open-cluster-management-observability -l app.kubernetes.io/name=thanos-query -o name | head -1) \
  -- curl -s 'http://localhost:9090/api/v1/query' \
     --data-urlencode 'query=kubevirt_vm_info'
```

Then apply the rules and confirm they are mounted:

```bash
oc -n open-cluster-management-observability apply -f thanos-ruler-custom-rules.yaml

# The mount should appear as /etc/thanos/rules/thanos-ruler-custom-rules
oc -n open-cluster-management-observability describe pod observability-thanos-rule-0 | grep -A3 Mounts
```

### Rules written one way do not fire the other way

A `PrometheusRule` applied to a managed cluster fires that cluster's own Alertmanager. A rule in `thanos-ruler-custom-rules` fires the hub's Alertmanager. They are independent paths with independent receivers.

A VM-down alert configured in one place is silently absent from the other. Decide which path owns which class of alert and write it down -- fleet-wide conditions on the hub, per-cluster infrastructure conditions in cluster, and no overlap.

### Route alerts to a receiver

Both Alertmanagers support the usual receivers -- PagerDuty, email, Slack, webhooks. In-cluster, configure receivers under **Administration > Cluster settings > Alertmanager** in the console, or with an `AlertmanagerConfig` custom resource (the CRD was present on a ROVS cluster running OpenShift 4.21.27).
<!-- ev: alertmanagerconfig-crd -->

On the RHACM hub, the receivers live in an `alertmanager-config` Secret in `open-cluster-management-observability`. Route on the labels your rules set -- the `alert_type: vm_not_running` label in the `thanos-ruler-custom-rules` rule exists so a route can match it:

```yaml
route:
  receiver: 'default-receiver'
  group_by: ['alertname', 'cluster', 'namespace', 'name']
  routes:
    - match:
        alert_type: vm_not_running
      receiver: 'slack-vm-not-running'
      group_wait: 5s
      repeat_interval: 10m
```

Verify the whole path end to end before you rely on it: stop a VM with `virtctl stop`, confirm the alert fires and reaches the receiver, start it again with `virtctl start`, and confirm the resolution notification arrives too.

Roughly equivalent to a vROps symptom and alert definition (an approximate mapping for orientation, not an IBM statement), with the difference that here there are two rule engines and you must pick which one owns an alert.

## What is there versus what you add

Table: What a fresh ROVS cluster provides and what to add

| Capability | On a fresh ROVS cluster | To get it | Licence |
|---|---|---|---|
| VM CPU / memory / network / disk metrics | **Yes** | Nothing | OVE |
| VM alerting rules for the virtualisation stack | **Yes** (`openshift-cnv`) | Nothing | OVE |
| Ceph / ODF alerting | **Yes**, with ODF | Nothing | ODF add-on |
| Console VM dashboards | **Yes** | Nothing | OVE |
| Custom in-cluster alerts | **Yes** | Write a `PrometheusRule` | OVE (VM alerts) |
| Metrics from a user-defined exporter | No | Enable user workload monitoring | OVE **for VMs only** |
| Container / `virt-launcher` logs off-cluster | No | Connect the cluster to IBM Cloud Logs | OVE Platform Logging, **VMs only** |
| **Guest OS and application logs** | **No** | **IBM Cloud Logs agent inside each VM** | Cloud Logs service charges |
| VM metrics, dashboards and alerts in IBM Cloud Monitoring | No | IBM Cloud Monitoring agent on the cluster ([128](128-monitor-vms-with-the-ibm-cloud-monitoring-cluster-agent.md)) | Monitoring service charges |
| Guest-level process metrics | No | IBM Cloud Monitoring agent inside each Linux VM; the Windows Prometheus Bundle inside each Windows VM | Monitoring service charges |
| In-guest vulnerability and threat detection | No | Workload Protection, via the same unified agent | Workload Protection charges |
| Long-term metric retention | No (10GB / weeks) | RHACM + Thanos + COS, or IBM Cloud Monitoring | RHACM licence + COS |
| Cross-cluster dashboards and alerting | No | RHACM observability | **Separate licence** |
| VM right-sizing recommendations | No | RHACM right-sizing dashboard | **Separate licence** |

## VMware comparison summary

Table: Approximate VMware mapping for orientation, not an IBM statement

| VMware concept | ROVS equivalent | Where |
|---|---|---|
| vCenter Monitor tab | Console **Virtualization** dashboards | [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md) |
| vROps, single vCenter | Cluster Prometheus + Alertmanager | [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md) |
| vROps with remote collectors / multiple vCenters | RHACM observability -- Thanos + Grafana | This page |
| vROps rightsizing and reclamation | RHACM right-sizing recommendation dashboard | This page |
| vROps symptom / alert definition | `PrometheusRule` in cluster, `thanos-ruler-custom-rules` ConfigMap on the hub | This page |
| ESXi host syslog forwarding | Cluster integration with IBM Cloud Logs (container logs only) | This page |
| **Log Insight agent in the guest** | **IBM Cloud Logs agent in the guest** | This page |
| Guest agent for in-VM telemetry | QEMU guest agent (platform) + IBM Cloud Monitoring agent (service) | [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md), this page |
| Guest antivirus / vulnerability agent | SCC Workload Protection, via the unified agent | This page |
| vRealize Log Insight retention tiers | Cloud Logs 7-90 day priority retention + a COS-backed data bucket | This page |

## Key takeaways

Table: Summary of the points on this page

| Point | Summary |
|---|---|
| **Platform logging stops at the container boundary** | The cluster integration collects `/var/log/containers`. For a VM that is QEMU output, not the guest. Guest logs need an agent inside the guest. |
| **OVE covers monitoring, logging and GitOps for VMs only** | Container-based *infra* workloads are entitled; container-based *user application* hosting is not entitled at all. Get this right before a licence review. |
| **RHACM is a separate licence** | It sits in neither the OVE nor the OCP column. Available as an IBM `acm` add-on with a billing plan, including an **ACM for Virtualization** plan on ROVS. |
| **Two rule formats, two Alertmanagers** | `PrometheusRule` in cluster; a `thanos-ruler-custom-rules` ConfigMap on an RHACM hub. Rules do not cross over. |
| **Egress decides who gets logged** | A VM on an isolated Layer 2 CUDN cannot reach IBM Cloud Logs. Decide this when you design the network, not when you roll out the agent. |
| **Roll the agent out at build time** | Golden image plus cloud-init. Never bake credentials into the image. |
| **Retention is short by default** | Platform Prometheus on the observed cluster was capped at 10GB. Cloud Logs standard retention tops out at 90 days without a COS-backed bucket. |

## Where these come from

The OVE inclusion and exclusion lists are IBM's, from [the ROVS overview](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-overview) and [the ROVS limitations page](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations), checked 9 September 2026. The IBM Cloud Logs and audit-webhook material is from [Forwarding cluster audit logs](https://cloud.ibm.com/docs/openshift?topic=openshift-health-audit). The RHACM observability material is from [Red Hat's observability guide](https://docs.redhat.com/en/documentation/red_hat_advanced_cluster_management_for_kubernetes/2.16/html/observability/index), version 2.16, matching the ACM add-on version this page reports. The Cloud Logs bucket statements are from [About buckets](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-about-bucket) and [Configuring the metrics bucket](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-configure-metrics-bucket), read 15 September 2026. The agent statements are from [Deploying the Logging agent v1.6.x for OpenShift clusters](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-agent-helm-os-deploy), the [Windows agent topic](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-agent-windows) and the [agent release notes](https://cloud.ibm.com/docs/cloud-logs?topic=cloud-logs-release-notes-agent). The ACM add-on statements are from [Setting up the Advanced Cluster Management add-on](https://cloud.ibm.com/docs/openshift?topic=openshift-acm), read 15 September 2026.

**Where these come from**: the three IBM design pages named in [IBM's design pages for OpenShift Virtualization](#ibms-design-pages-for-openshift-virtualization) are the source for the statements about Workload Protection deployment levels, the single unified agent and the two logging options.

## Next steps

- [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md) -- the built-in stack, VM metrics, the QEMU guest agent and in-cluster custom alerts.
- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) -- protecting what you are now observing.
- [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md) -- RHACM again, this time as a DR control plane rather than an observability one.
- [45 -- Troubleshoot ROVS VMs, networks and storage with IBM topics](45-troubleshooting.md) -- what to search for once the logs are somewhere searchable.
