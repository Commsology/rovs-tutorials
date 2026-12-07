# Monitor ROVS virtual machines with OpenShift monitoring
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-14 -->
<!-- style: v1 -->

Monitor ROVS VMs with the built-in OpenShift stack: console dashboards, PromQL metrics, the QEMU guest agent, hypervisor logs, Ceph health, custom alerts.

<!-- ev: tested-run -->

This chapter covers what the cluster gives you out of the box. For log forwarding from **inside** the guest, IBM Cloud Logs, IBM Cloud Monitoring agents and multi-cluster observability with RHACM, see [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md).

![Diagram: In a ROVS cluster, Prometheus collects the VM metrics. The PrometheusRule vm-alerts raises alerts. Alertmanager routes them to a webhook in the namespace alerts-lab.](images/42/monitoring-stack.drawio.svg)

[Download the diagram](images/42/monitoring-stack.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The QEMU guest agent is installed in the VM.
2. The `PrometheusRule` `vm-alerts` in `my-namespace`.
3. Alertmanager gets receivers and routes by severity.
4. The Deployment `webhook` in `alerts-lab` receives the test alert.

## Terms used in this tutorial

- **Prometheus**: the monitoring system in the OpenShift monitoring stack. It is built into the platform.
- **Alertmanager**: the component that routes alerts that Prometheus evaluates.
- **PromQL**: the query language for Prometheus metrics. You run it in the console under **Observe > Metrics**.
- **Thanos Querier**: the endpoint the PromQL queries in this chapter run against.
- **OVE** (OpenShift Virtualization Engine): the licence ROVS clusters are licensed under.
- **QEMU guest agent**: a service that runs inside the VM and reports information back to KubeVirt.
- **VMI** (VirtualMachineInstance): the running instance of a VM. `oc get vmi` lists it.
- **`virt-launcher`**: the pod each running VM has, with a `compute` container.
- **`virt-handler`**: a DaemonSet that runs on every node and manages VM lifecycle at the node level.
- **`virt-controller`**: the component that handles cluster-level VM scheduling decisions.
- **ODF**: the storage the usual ROVS cluster is built with. It runs on the local NVMe in your workers.
- **Ceph**: the storage cluster that ODF runs. Its health is shown in the Ceph cluster resource status.
- **Rook toolbox**: the pod, labelled `app=rook-ceph-tools`, that the `ceph` commands in this chapter run in.
- **PG** (placement group): the unit of Ceph data placement that the Ceph alert table in Check ODF storage health refers to.
- **User Workload Monitoring**: monitoring of user-defined projects. A `PrometheusRule` in a user namespace needs it.
- **RHACM**: Red Hat Advanced Cluster Management, used for multi-cluster observability.
- **Receiver**: an Alertmanager destination, such as a webhook, Slack, email or PagerDuty.
- **Route**: an Alertmanager rule that sends the alerts matching its labels to one receiver.

## The OpenShift monitoring stack

OpenShift ships with a fully integrated monitoring stack based on **Prometheus** and **Alertmanager**. When OpenShift Virtualization is installed, it automatically registers VM-specific metrics with Prometheus. You do not need to deploy any additional monitoring tooling to get started.

ROVS clusters are licensed under **OpenShift Virtualization Engine (OVE)**. Platform monitoring is fully entitled. **User Workload Monitoring, Platform Logging and OpenShift GitOps are entitled for VMs only**. Monitoring your VMs is inside the entitlement. Standing up the same tooling for a container estate on the same cluster is not.

The exact scope of the entitlement, including which container workloads are and are not covered, is set out in [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md#the-ove-licence-boundary-read-this-before-you-build). Read it before you build anything on top of this chapter.

Roughly equivalent to vRealize Operations (vROps) (an approximate mapping for orientation, not an IBM statement): Prometheus. Roughly equivalent to the vCenter **Monitor** tab (an approximate mapping for orientation, not an IBM statement): the OpenShift web console dashboards. Prometheus is built into the platform, so there is no separate appliance to deploy.

## Console dashboards

The OpenShift web console provides pre-built dashboards for virtualization:

- **Virtualization > Overview**: cluster-wide VM summary: total VMs, running vs stopped, migration status, alerts.
- **Virtualization > VirtualMachines > [your VM] > Metrics**: per-VM graphs for CPU, memory, network, and storage.

These dashboards update in real time and require no configuration.

## Key VM metrics

OpenShift Virtualization exposes metrics through Prometheus. You can query these in the OpenShift console under **Observe > Metrics** using PromQL.

Every query on this page returned values for a running CentOS Stream 9 VM. A query can return two series for one VM: each virt-launcher pod is its own series, so a restart or a live migration inside the rate window leaves both.
<!-- ev: queries-run -->

### CPU

```promql
# CPU usage in seconds (rate over 5 minutes)
rate(kubevirt_vmi_cpu_usage_seconds_total{name="my-vm"}[5m])

# CPU wait time (indicates contention -- vCPU is ready but waiting for a physical CPU)
rate(kubevirt_vmi_vcpu_wait_seconds_total{name="my-vm"}[5m])
```

`vcpu_wait_seconds_total` is particularly important. High wait time means the VM's vCPUs are contending for physical CPU time. Roughly equivalent to **CPU Ready %** in vROps (an approximate mapping for orientation, not an IBM statement).

### Memory

```promql
# Available memory inside the VM (requires guest agent)
kubevirt_vmi_memory_available_bytes{name="my-vm"}

# Total memory assigned to the VMI
kubevirt_vmi_memory_domain_bytes{name="my-vm"}

# Memory usage percentage
1 - (kubevirt_vmi_memory_available_bytes{name="my-vm"} / kubevirt_vmi_memory_domain_bytes{name="my-vm"})
```

### Network

```promql
# Network receive rate (bytes/sec)
rate(kubevirt_vmi_network_receive_bytes_total{name="my-vm"}[5m])

# Network transmit rate (bytes/sec)
rate(kubevirt_vmi_network_transmit_bytes_total{name="my-vm"}[5m])
```

### Disk I/O

```promql
# Disk read throughput (bytes/sec)
rate(kubevirt_vmi_storage_read_traffic_bytes_total{name="my-vm"}[5m])

# Disk write throughput (bytes/sec)
rate(kubevirt_vmi_storage_write_traffic_bytes_total{name="my-vm"}[5m])
```

## The QEMU guest agent

The **QEMU guest agent** is a service that runs inside the VM and reports information back to KubeVirt. Without it, OpenShift can only see the VM from the outside (vCPU time, network bytes at the tap device, block I/O). With the guest agent installed, you get:

- hostname and OS information
- IP addresses of all interfaces (visible in `oc get vmi my-vm -o wide`)
- filesystem usage (mount points, free space)
- memory usage from the guest's perspective

Roughly equivalent to **VMware Tools** (an approximate mapping for orientation, not an IBM statement). As vCenter shows limited information for VMs without VMware Tools, OpenShift shows limited information for VMs without the guest agent.

On the cluster used, `oc get vmi -o jsonpath='{.status.guestOSInfo}'` and `{.status.interfaces}` returned hostname, OS and interface data once the agent came up.
<!-- ev: tested-run -->

### Install the guest agent

On RHEL, CentOS or Fedora:

```bash
# Inside the VM
sudo dnf install -y qemu-guest-agent
sudo systemctl enable --now qemu-guest-agent
```

On Ubuntu or Debian:

```bash
# Inside the VM
sudo apt-get install -y qemu-guest-agent
sudo systemctl enable --now qemu-guest-agent
```

On Windows, install the VirtIO drivers and guest agent from the `virtio-win` ISO, which is available as a container disk in OpenShift Virtualization.

### Verify the guest agent

```bash
# Check if guest agent info is reported
oc get vmi my-vm -o jsonpath='{.status.guestOSInfo}' | jq .

# Check reported IP addresses
oc get vmi my-vm -o jsonpath='{.status.interfaces}' | jq .
```

If these return empty results, the guest agent is not running or not installed.
<!-- ev: guest-agent-empty -->

## View VM logs

!!! warning "None of these are your guest's logs"
    Everything in this section is the **hypervisor's** view: QEMU output, KubeVirt controller decisions, node-level lifecycle events. It is what you want when a VM will not start or will not migrate.

    Your guest's `/var/log/messages`, your Windows Event Log and your application's log file appear in none of it. They do not reach IBM Cloud Logs through the cluster integration either: that collects container logs from `/var/log/containers`, and for a VM the only thing there is the `virt-launcher` log. Getting guest logs off the VM needs an agent **inside** the VM. See [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md).

The `virt-launcher`, `virt-handler` and `virt-controller` logs were pulled with `oc logs` on the cluster used, for events the run generated (start, stop, snapshot, restore).
<!-- ev: tested-run -->

### virt-launcher logs

Each running VM has a `virt-launcher` pod with a `compute` container. The logs from this container show QEMU output, boot messages, and any errors from the hypervisor layer.

```bash
# Find the virt-launcher pod
oc get pods -l kubevirt.io/vm=my-vm

# View logs from the compute container
oc logs virt-launcher-my-vm-xxxxx -c compute

# Follow logs in real time
oc logs virt-launcher-my-vm-xxxxx -c compute -f
```

### virt-handler logs

`virt-handler` is a DaemonSet that runs on every node and manages VM lifecycle at the node level. If a VM fails to start or migrate, `virt-handler` logs often contain the root cause.

```bash
# Find virt-handler pods
oc get pods -n openshift-cnv -l kubevirt.io=virt-handler

# View logs (pick the pod on the relevant node)
oc logs -n openshift-cnv virt-handler-xxxxx
```

### virt-controller logs

`virt-controller` handles cluster-level VM scheduling decisions. Check these logs when VMs are stuck in a `Scheduling` state.

```bash
oc get pods -n openshift-cnv -l kubevirt.io=virt-controller
oc logs -n openshift-cnv virt-controller-xxxxx
```

## Check ODF storage health

If your cluster was built with **ODF**, the usual ROVS choice, monitoring Ceph health is not optional housekeeping. ODF runs on the local NVMe in your workers, so a degraded Ceph cluster directly affects VM disk I/O, and a sufficiently degraded one **blocks it entirely** and hangs the VMs on top. See [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md) for what the states mean in practice.

If the cluster was built with **File Storage for VPC** instead, skip this section: there is no Ceph cluster to inspect.

```bash
# Check Ceph cluster status
oc get cephcluster -n openshift-storage
```

On the cluster used, `oc get cephcluster -n openshift-storage` returned `HEALTH_OK` directly from the CR's `.status.ceph.health`, with no toolbox pod needed for the top-line answer.
<!-- ev: ceph-health -->

The Ceph status is `HEALTH_OK`, `HEALTH_WARN` or `HEALTH_ERR`. Investigate any status other than `HEALTH_OK` before it affects VM performance.

Give these two alerts a named owner rather than a dashboard glance:

| Alert | Why it matters |
|---|---|
| `CephOSDNearFull` (75% on any OSD) | Ceph needs free space to re-replicate after a node goes away. Utilisation over about 70% erodes the headroom your maintenance window depends on. |
| Placement groups with fewer copies than `min_size` | With rep3 and the default `min_size=2`, losing two of three copies **blocks I/O**. Affected VMs hang rather than failing over, so this looks like a VM problem until you check the storage. |

Table: Two Ceph alerts and why they matter

```bash
# Watch for degraded or blocked placement groups
oc exec -n openshift-storage $(oc get pod -n openshift-storage -l app=rook-ceph-tools -o name) -- ceph health detail
```

## Beyond the built-in stack

The in-cluster Prometheus stack knows only about this cluster and retains data for weeks, not years. Three things sit outside it, and all three are covered in [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md):

- **Guest OS and application logs.** Nothing in this chapter's stack reaches them; see the warning in View VM logs. You need an **IBM Cloud Logs agent inside each VM**.
- **Guest-level metrics** beyond what the QEMU guest agent reports, via an IBM Cloud Monitoring agent inside the VM.
- **Multi-cluster observability** with **RHACM**: Grafana dashboards including preconfigured OpenShift Virtualization views, long-term metric storage in Thanos, and fleet-wide alerting.

Two things to know before you plan on RHACM:

- **RHACM is separately licensed.** It appears in neither the OVE nor the OCP entitlement column. IBM's own material states that installing it "requires a license and subscription agreement".
- **Multi-cluster custom alerts do not use `PrometheusRule`.** The `PrometheusRule` path in Custom alerts is the *in-cluster* mechanism. RHACM observability takes custom rules from a **`thanos-ruler-custom-rules` ConfigMap** in the hub namespace named in [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md). Rules written one way do not fire the other way.

IBM's observability pages for OpenShift Virtualization on IBM Cloud cover the same stack: [Red Hat OpenShift Virtualization observability on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-observability-design) and [Observability design on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-openshift-observability-design-overview). Neither page names ROVS, so both are general OpenShift Virtualization guidance. Parts of them assume a cluster you manage yourself, such as installing the monitoring agent by hand. They name IBM Cloud Logs as the preferred logging option; [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md) covers it.
<!-- ev: ibm-design-pages -->

## Custom alerts

You can create PrometheusRule CRs to define custom alerts for VM conditions. Alerts are evaluated by Prometheus and routed through Alertmanager.

!!! warning "This needs User Workload Monitoring enabled, or the rule is silently never evaluated"
    A `PrometheusRule` applied in a user namespace on a cluster **without** User Workload Monitoring is accepted by the API server and then never evaluated. There is no error: the alert simply never fires. Red Hat's prerequisites are *"You have enabled monitoring for user-defined projects"* and the `monitoring-rules-edit` role in the namespace.

    On the cluster used, `oc get pods -n openshift-user-workload-monitoring` returned nothing and `cluster-monitoring-config` carried no `enableUserWorkload` key, so User Workload Monitoring was off. A `PrometheusRule` (`scratch-t3-vm-alerts`) applied in `scratch-t3-vmops` was created and admitted without error, as `oc get prometheusrule` showed. With no user-workload Prometheus running, nothing on the cluster could evaluate it. User Workload Monitoring was not enabled to watch the rule fire: that toggle is cluster-wide, not scoped to one namespace.
    <!-- ev: uwm-off -->

    OVE entitles User Workload Monitoring **for virtual machines only**. See [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md#the-ove-licence-boundary-read-this-before-you-build).

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: vm-alerts
  namespace: my-namespace
spec:
  groups:
    - name: vm.rules
      rules:
        - alert: VMHighCPUWait
          expr: rate(kubevirt_vmi_vcpu_wait_seconds_total[5m]) > 0.1
          for: 10m
          labels:
            severity: warning
          annotations:
            summary: "VM {{ $labels.name }} has high CPU wait time"
            description: "CPU wait time exceeds 100ms/s for more than 10 minutes, indicating CPU contention."
        - alert: VMDiskLatency
          expr: rate(kubevirt_vmi_storage_write_traffic_bytes_total[5m]) == 0 and on(name, namespace) kubevirt_vmi_info{phase="running"} == 1
          for: 5m
          labels:
            severity: critical
          annotations:
            summary: "VM {{ $labels.name }} has zero disk write throughput while running"
```

```bash
# Apply the alert rules
oc apply -f vm-alerts.yaml

# Verify the rule was loaded
oc get prometheusrule vm-alerts
```

With User Workload Monitoring on, Thanos Ruler evaluated both rules. `VMDiskLatency` went to `pending` within a minute on an idle VM and fired five minutes later as a `critical` alert in Alertmanager. It tests for zero disk writes, not for latency, and an idle guest writes nothing, so expect it on every idle VM. `VMHighCPUWait` stayed `inactive`, because the VM had no CPU contention.
<!-- ev: alerts-run -->

## Send alerts to a receiver

An alert that fires only appears in the console. Alertmanager sends it elsewhere when a **receiver** accepts it and a **route** selects the alerts that go to that receiver. A cluster as delivered has three receivers, `Default`, `Watchdog` and `Critical`, with no destination in any of them. The cluster raises the warning `AlertmanagerReceiversNotConfigured` until one has a destination, and the warning resolved after Step 2.
<!-- ev: receivers-not-configured -->

IBM's observability design lists PagerDuty, Slack and email as receiver types and a console form under **Administration** > **Cluster Settings** > **Alertmanager**, with routing labels such as `severity = critical` ([Red Hat OpenShift Virtualization observability on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-observability-design)). The form edits the Secret `alertmanager-main` in `openshift-monitoring`. The steps in this section edit that Secret with `oc`. They use a webhook receiver, because it needs no outside account and shows exactly what Alertmanager sends. A Slack, email or PagerDuty receiver goes into the same `receivers` list.

### Step 1: Start a webhook receiver

This receiver prints each alert it gets and answers `200`. Replace its URL with your Slack, email or PagerDuty settings later.

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: alerts-lab
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: webhook-script
  namespace: alerts-lab
data:
  receiver.py: |
    import json
    from http.server import BaseHTTPRequestHandler, HTTPServer

    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            for a in body["alerts"]:
                print(self.path, body["receiver"], a["status"], a["labels"].get("alertname"),
                      a["labels"].get("severity"), a["labels"].get("name", ""), flush=True)
            self.send_response(200)
            self.end_headers()

        def log_message(self, *args):
            pass

    HTTPServer(("", 8080), Handler).serve_forever()
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: webhook
  namespace: alerts-lab
spec:
  replicas: 1
  selector:
    matchLabels: {app: webhook}
  template:
    metadata:
      labels: {app: webhook}
    spec:
      containers:
      - name: webhook
        image: registry.access.redhat.com/ubi9/python-311:latest
        command: ["python3", "/script/receiver.py"]
        ports:
        - containerPort: 8080
        volumeMounts:
        - {name: script, mountPath: /script}
      volumes:
      - name: script
        configMap: {name: webhook-script}
---
apiVersion: v1
kind: Service
metadata:
  name: webhook
  namespace: alerts-lab
spec:
  selector: {app: webhook}
  ports:
  - port: 8080
```

```bash
oc apply -f receiver.yaml
oc -n alerts-lab rollout status deploy/webhook
```

The deployment reports `successfully rolled out`.

### Step 2: Add receivers and route by severity

Save the current configuration first, so you can put it back.

```bash
oc -n openshift-monitoring get secret alertmanager-main \
  -o jsonpath='{.data.alertmanager\.yaml}' | base64 -d > alertmanager.orig.yaml
```

In a copy of that file, add a `webhook_configs` entry to the `Critical` receiver, add a `Warning` receiver, and add a route for `severity = warning` before the `severity = critical` route. Routes are tried in order and the first match wins.

```yaml
receivers:
- name: Default
- name: Warning
  webhook_configs:
  - url: http://webhook.alerts-lab.svc:8080/warning
    send_resolved: true
- name: Watchdog
- name: Critical
  webhook_configs:
  - url: http://webhook.alerts-lab.svc:8080/critical
    send_resolved: true
route:
  receiver: Default
  routes:
  - matchers: ["alertname = Watchdog"]
    receiver: Watchdog
  - matchers: ["severity = warning"]
    receiver: Warning
  - matchers: ["severity = critical"]
    receiver: Critical
```

Keep the `global`, `inhibit_rules` and the `group_by`, `group_wait`, `group_interval` and `repeat_interval` lines of your original file. Then replace the Secret:

```bash
oc -n openshift-monitoring create secret generic alertmanager-main \
  --from-file=alertmanager.yaml=alertmanager.new.yaml --dry-run=client -o yaml \
  | oc -n openshift-monitoring replace -f -
oc -n openshift-monitoring exec alertmanager-main-0 -c alertmanager -- \
  amtool config routes show --alertmanager.url=http://localhost:9093
```

The routing tree lists `{alertname="Watchdog"}` to `Watchdog`, `{severity="warning"}` to `Warning` and `{severity="critical"}` to `Critical`.
<!-- ev: routes-by-severity -->

### Step 3: Send a test alert

`amtool` posts an alert straight to Alertmanager. Send one of each severity.

```bash
oc -n openshift-monitoring exec alertmanager-main-0 -c alertmanager -- \
  amtool alert add TestVMAlert severity=critical name=test-vm namespace=alerts-lab \
  --alertmanager.url=http://localhost:9093
oc -n openshift-monitoring exec alertmanager-main-0 -c alertmanager -- \
  amtool alert add TestVMAlertWarn severity=warning name=test-vm namespace=alerts-lab \
  --alertmanager.url=http://localhost:9093
sleep 50
oc -n alerts-lab logs deploy/webhook
```

The receiver log shows each alert on the path of its severity:

```
/critical Critical firing TestVMAlert critical test-vm
/warning Warning firing TestVMAlertWarn warning test-vm
```

When the test alerts expire, the log shows `resolved` lines for both. The log also lists the platform alerts that were firing, because the routes now catch every alert with those severities.
<!-- ev: test-alert -->

### Step 4: Route an alert from the custom rules

The `VMDiskLatency` rule in [Custom alerts](#custom-alerts) is `critical`. Apply it in a namespace with a running VM and the `Critical` route sends it to the receiver once it fires. In one run, the alert `VMDiskLatency` for `alert-test-vm` arrived at the receiver as `/critical Critical firing VMDiskLatency critical alert-test-vm`, about 15 minutes after the VM and the rule were created.
<!-- ev: custom-alert-routed -->

## Put the original configuration back

```bash
oc -n openshift-monitoring create secret generic alertmanager-main \
  --from-file=alertmanager.yaml=alertmanager.orig.yaml --dry-run=client -o yaml \
  | oc -n openshift-monitoring replace -f -
oc delete namespace alerts-lab
```

After about 45 seconds the routing tree shows only the `Watchdog` and `Critical` routes again.
<!-- ev: restore -->

## VMware comparison summary

An approximate mapping for orientation, not an IBM statement.

| VMware concept | ROVS equivalent |
|---|---|
| vROps | Prometheus + Grafana (built-in) |
| vCenter Monitor tab | OpenShift console Virtualization dashboards |
| CPU Ready % | `kubevirt_vmi_vcpu_wait_seconds_total` |
| VMware Tools | QEMU guest agent |
| vROps alerts | PrometheusRule CRs + Alertmanager |
| esxtop | `oc logs virt-launcher-xxx -c compute` + Prometheus metrics |
| Datastore health | `ceph status` via Rook toolbox |
| vROps multi-site / central management | RHACM observability (separately licensed; uses `thanos-ruler-custom-rules`), see [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md) |
| Log Insight | IBM Cloud Logs with an in-guest agent, see [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md) |

Table: Approximate mapping from VMware monitoring to ROVS

## Where these come from

- [Red Hat OpenShift Virtualization observability on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-observability-design)
- [Observability design on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-openshift-observability-design-overview)

## Next steps

- [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md): in-guest log and metric agents, IBM Cloud Logs, RHACM multi-cluster observability, and the exact OVE licence boundary.
- [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md): what the Ceph health states in Check ODF storage health actually mean for a running VM.
- [45 -- Troubleshoot ROVS VMs, networks and storage with IBM topics](45-troubleshooting.md): working from a symptom back to a cause.
