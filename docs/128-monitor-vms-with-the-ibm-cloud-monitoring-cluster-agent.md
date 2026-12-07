# Monitor ROVS VMs with the IBM Cloud Monitoring agent
<!-- evidence: executed cluster=rovs-prod date=2026-11-16 -->
<!-- style: v1 -->

Send VM metrics from a ROVS cluster to IBM Cloud Monitoring with the cluster agent, with nothing installed in the guest, and check its VM dashboards.

The IBM Cloud Monitoring agent runs as a DaemonSet on every worker. When it runs on a cluster with OpenShift Virtualization, the KubeVirt integration collects the metrics that `virt-handler` and `virt-controller` expose, so each VM is monitored from the hypervisor side. [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md) covers the agent inside the guest.

**Where these come from**: [Monitoring a Red Hat OpenShift cluster](https://cloud.ibm.com/docs/monitoring?topic=monitoring-openshift_cluster) is IBM's page for installing the agent. The KubeVirt integration, its two dashboards and its five recommended alerts were first described in the IBM Community post [Monitor your OpenShift Virtualization VMs with IBM Cloud Monitoring](https://community.ibm.com/community/user/blogs/jess-ngel-samitier/2026/07/02/monitor-rovs-with-ibm-cloud-monitoring).

![Diagram: A Schematics workspace made by the Connect route installs the sysdig-agent DaemonSet in ibm-observe on the workers. The agent sends the metrics of the VM monitoring-test-vm to an IBM Cloud Monitoring instance.](images/128/monitoring-agent.drawio.svg)

[Download the diagram](images/128/monitoring-agent.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The Schematics workspace made by **Connect** installs the agent.
2. The DaemonSet `sysdig-agent` in `ibm-observe` runs one pod on each worker.
3. The test VM `monitoring-test-vm` in `monitoring-test`.
4. The two VM dashboards in IBM Cloud Monitoring.

## Before you begin

- The `ibmcloud` CLI, logged in to the account that owns the cluster, as set up in [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).
- A logged-in `oc` session on the cluster, as set up in [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).
- An IBM Cloud Monitoring instance in the cluster's region, or permission to create one.

## Terms used in this tutorial

- **IBM Cloud Monitoring**: IBM's managed metrics service. It is based on Sysdig, so the agent, its pods and its namespace use the name `sysdig`.
- **Agent**: the DaemonSet `sysdig-agent` in the namespace `ibm-observe`. One pod runs on each worker and sends metrics to the Monitoring instance.
- **Unified agent**: the one agent that serves both IBM Cloud Monitoring and Workload Protection. The Connect route deploys it with the Workload Protection parts switched on.
- **Workload Protection**: IBM's security service. On this cluster the Connect route created its components next to the agent, in the Deployment `sysdig-agent-clustershield`, but they sent nothing to the Workload Protection instance (see Step 2).
- **Connect**: the **Connect** option for monitoring in the cluster's console page. It creates an IBM Cloud Schematics workspace that runs a Terraform module and installs the agent.
- **Schematics**: IBM Cloud Schematics, which runs that Terraform from inside IBM Cloud.
- **CBR** (context-based restriction): an IBM Cloud rule that limits which networks can reach the cluster's API server.
- **KubeVirt integration**: the ready-made integration in IBM Cloud Monitoring. It discovers the virtualization metrics endpoints and collects them.
- **Time series**: one metric with one set of label values, for example one counter for one VM. IBM Cloud Monitoring is billed by the number of time series.
- **VMI** (VirtualMachineInstance): the running instance of a VM.

## Variables used on this page

```bash
cluster_name="<your-cluster>"
region="eu-de"
resource_group="my-resource-group"
monitoring_instance="my-monitoring"
vm_namespace="monitoring-test"
```

## Step 1: Find the Monitoring instance

The agent sends metrics to one IBM Cloud Monitoring instance in a region. List the instances in your account:

```bash
ibmcloud resource service-instances --service-name sysdig-monitor
```

Use an instance in the same region as the cluster, so the agent can reach it over the private endpoint. If the account has none, create one before you continue. The chapter does not create instances, because each one is billed.

## Step 2: Install the agent

IBM documents two routes for Red Hat OpenShift on IBM Cloud:

- **Helm chart.** [IBM's page](https://cloud.ibm.com/docs/monitoring?topic=monitoring-openshift_cluster) sends you to the Helm chart procedure to install the DaemonSet. It deploys the agent only.
- **Connect.** The **Connect** option for monitoring in the cluster's console page creates a Schematics workspace named `monitoring-workload-protection-<clusterID>`. The workspace runs IBM's `terraform-ibm-monitoring-agent` module. The same steps can be run from a script with the IBM Cloud CLI and Terraform.

The Connect route deploys the unified agent with Workload Protection switched on. It creates the Deployment `sysdig-agent-clustershield` next to the DaemonSet, and the module's host scanner and posture-analyzer settings default to true. Switched on is not the same as working: on this cluster the agent sent to the Monitoring instance only, and the Workload Protection instance in the same account showed no connected agents and no results.
<!-- ev: wp-not-fed --> Set `cluster_shield_deploy`, `enable_host_scanner` and `enable_kspm_analyzer` to `false` in the workspace to deploy metrics only.

**On a ROVS worker that hosts many VMs, the Connect defaults drop all of that worker's metrics.** Two defaults are too small on a bare metal worker with 64 cores. The first is the agent's memory: on this cluster even 2Gi was not enough. The second is the agent's limit on the size of one metrics message, 96 MB. The next two sections give a fix for each.

Check that the agent runs on every worker:

```bash
oc get daemonset sysdig-agent -n ibm-observe
oc get pods -n ibm-observe
```

`DESIRED` and `READY` are both 3 on a cluster with three workers.

### Fix 1: raise the agent's memory

On a bare metal ROVS worker, the agent exceeded 2Gi and the pods stopped with `OOMKilled` and exit code 137, in a restart loop. The pod's own log shows nothing wrong. Only `lastState.terminated.reason` shows the cause:

```bash
oc get pods -n ibm-observe -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.containerStatuses[0].lastState.terminated.reason}{"\n"}{end}'
```

Set the memory request and limit to 4Gi:

```bash
oc -n ibm-observe patch ds sysdig-agent --type=json -p '[{"op":"replace","path":"/spec/template/spec/containers/0/resources/requests/memory","value":"4Gi"},{"op":"replace","path":"/spec/template/spec/containers/0/resources/limits/memory","value":"4Gi"}]'
```

The DaemonSet restarts its pods one worker at a time. Each pod became ready within about two minutes. With 4Gi, the busiest agent used 3.9Gi, which is 94% of its limit, on the worker that hosts 16 VMs. 4Gi leaves little room on a worker with this many VMs. Watch `oc adm top pods -n ibm-observe` after the change.
<!-- ev: agent-memory -->

### Fix 2: raise the agent's message size limit

With 4Gi of memory, the agents on the two workers that host VMs wrote this line to their log and sent no metrics from that point:

```bash
oc logs -n ibm-observe <agent-pod> | grep "too big"
```

```text
Message type METRICS too big: 122532511. Limit is 96000000. Consider increasing the protobuf_size_limit configuration
```

The agent builds a metrics message larger than its 96 MB limit and drops it. Nothing reaches IBM Cloud Monitoring from that worker. Pods and nodes show healthy, and the DaemonSet shows 3 of 3 ready. Set `protobuf_size_limit` in the agent's configuration to 200000000 and restart the agents:

```bash
oc -n ibm-observe get cm sysdig-agent -o jsonpath='{.data.dragent\.yaml}' > dragent.yaml
python3 -c 'import json;print(json.dumps({"data":{"dragent.yaml":open("dragent.yaml").read().rstrip("\n")+"\nprotobuf_size_limit: 200000000\n"}}))' > patch.json
oc -n ibm-observe patch cm sysdig-agent --type merge --patch-file patch.json
oc -n ibm-observe rollout restart ds/sysdig-agent
```

After the restart, the log has no `too big` line, and metrics arrive from all three workers.
<!-- ev: protobuf-limit -->

**A direct change does not survive a re-apply.** Both fixes change objects that the Schematics workspace manages through Helm: the DaemonSet and the ConfigMap `sysdig-agent`. A re-apply of the workspace was not run, so whether it keeps these changes is not known. Set `agent_requests_memory` and `agent_limits_memory` to `4Gi` in the workspace. The module version used here, v1.8.4, has no input for `protobuf_size_limit` or for extra agent configuration, so the workspace cannot hold the second fix.

**The Connect route cannot be applied again once CBR blocks Schematics.** On a cluster whose API server is behind a CBR rule that does not allow Schematics, a plan or apply of the workspace fails with `Error downloading the cluster config` and `i/o timeout`. The workspace then shows `FAILED`. Setting `cluster_config_endpoint_type` to `private` does not help. Allow Schematics in the CBR rule first, or change the agent with `oc`, as in the commands in this step.
<!-- ev: schematics-cbr -->

## Step 3: Create a test VM

Create a namespace and a VM that boots from a container disk:

```bash
oc create namespace "$vm_namespace"
cat <<EOF | oc apply -f -
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: monitoring-test-vm
  namespace: ${vm_namespace}
spec:
  runStrategy: Always
  template:
    spec:
      domain:
        cpu:
          cores: 1
        devices:
          disks:
          - disk:
              bus: virtio
            name: root
        resources:
          requests:
            memory: 1Gi
      volumes:
      - name: root
        containerDisk:
          image: quay.io/containerdisks/fedora:latest
EOF
oc get vmi -n "$vm_namespace"
```

The `PHASE` column shows `Running`. Nothing is installed in the guest.

## Step 4: Check the VM in IBM Cloud Monitoring

The agent scrapes the `kubevirt-metrics` job on its own. Query the VM in the Monitoring instance's Explore page, or with the Prometheus query API at `https://<region>.monitoring.cloud.ibm.com/prometheus/api/v1/query`:

```promql
kubevirt_vmi_info{kube_cluster_name="<your-cluster>",namespace="<vm-namespace>"}
```

The query returns one series for the VM three minutes after the VM was created. The series has the label `job="kubevirt-metrics"`, the guest operating system labels (`guest_os_name`, `guest_os_version_id`) and the cluster, host and namespace labels.
<!-- ev: vm-discovered -->

## Step 5: Open the two dashboards

In the Monitoring web interface, open **Dashboards**, then **Dashboard Library**, and search for `KubeVirt`. The list shows both **KubeVirt Virtualization Overview** and **OpenShift Virtualization VM Details**. Both are in the group Applications, and the author is the Sysdig Dashboard Team. Open either one. Both show live data, and nothing is installed in the guests.

- **KubeVirt Virtualization Overview** shows Total Running VMs, Total CPU Usage, Total Memory Allocated (120 GiB on this cluster), VM Memory Usage for the top 10 VMs, Network Traffic, and Storage IOPS and Throughput.
- **OpenShift Virtualization VM Details** has a **VM Count** panel. At 15:11Z it showed 27, and `oc get vmi -A` showed 27 running VMIs at the same time.

A library dashboard is read-only. To change one, select **Copy to My Dashboards**.

The panel queries were also run through the Monitoring query API, with the dashboard's scope variables filled in. With all three agents sending:

- All 13 panel queries in **KubeVirt Virtualization Overview** returned data.
- All 33 panel queries in **OpenShift Virtualization VM Details** returned data when the rate window was `5m`. With a `1m` window, 24 of the 33 returned nothing for a VM that had run for about five minutes: every `rate()` panel (CPU, page faults, network, storage, vCPU wait and delay). The memory, filesystem and VM count panels returned data.
- While the agents on two workers were dropping their metrics (Step 2, Fix 2), `kubevirt_vmi_info` was missing, and both dashboards showed no running VMs.

Only the top panels of each dashboard were looked at in the web interface. The rest of the panels were checked through the API only.
<!-- ev: dashboards -->

## Step 6: Enable the recommended alerts

In the web interface, open **Alerts**, then **Library**, then the **Recommended** tab (the five alerts come from the [IBM Community post](https://community.ibm.com/community/user/blogs/jess-ngel-samitier/2026/07/02/monitor-rovs-with-ibm-cloud-monitoring)). The KubeVirt group says "5 templates available for 1 KubeVirt Service":

- High Network Error Rate (more than 1%)
- High vCPU Wait Time
- Memory Pressure Low Available Memory (less than 15%)
- Storage I/O Latency High (more than 50 ms)
- Virtual Machine Instances Not Running

Select **Enable Alert** on a template. A dialog asks for a scope (cluster, namespace and VM, each defaulting to any) and for notification channels, which are optional. An enabled alert is a Prometheus-type alert. It looks at the last 5 minutes and is checked every 1 minute. The library's alerts do not appear in the instance's alert API until you enable them.
<!-- ev: alert-library -->

**Virtual Machine Instances Not Running does not fire when someone stops a VM.** Its condition selects VMs whose `kubevirt_vm_info` status is `running` and that have no `kubevirt_vmi_info` in the last 5 minutes. It fires when a VM is meant to run but has no instance. A stopped VM has the status `stopped`, so the alert does not select it.
<!-- ev: vms-not-running -->

!!! warning "The Memory Pressure template never fires on ROVS"
    The template's condition is:

    ```promql
    1 - (sum by (namespace,name)(avg_over_time(kubevirt_vmi_memory_available_bytes[5m]))
       / sum by (namespace,name)(avg_over_time(kubevirt_vmi_memory_domain_bytes[5m]))) > 0.85
    ```

    The metric `kubevirt_vmi_memory_available_bytes` is the total memory the guest operating system sees. It is not the guest's free memory. The ratio therefore stays at about 5% on every VM in the cluster, whatever the guest does.

    Change the metric to `kubevirt_vmi_memory_usable_bytes`. After you enable the alert, open it, go to **Define Condition**, replace the name in the condition, and save. Usable memory needs the guest to report memory statistics through the virtio balloon driver. The Fedora image does.

To see the problem and the fix, create a Fedora 41 VM with 2 GiB of memory. Ten minutes after boot, cloud-init starts a process that holds 1.85 GiB:

```bash
cat <<EOF | oc apply -f -
apiVersion: v1
kind: Namespace
metadata:
  name: obs906-test
---
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: memhog
  namespace: obs906-test
spec:
  runStrategy: Always
  template:
    spec:
      domain:
        cpu: {cores: 1}
        memory: {guest: 2Gi}
        devices:
          disks:
          - name: root
            disk: {bus: virtio}
          - name: cloudinit
            disk: {bus: virtio}
      volumes:
      - name: root
        containerDisk: {image: quay.io/containerdisks/fedora:41}
      - name: cloudinit
        cloudInitNoCloud:
          userData: |
            #cloud-config
            runcmd:
            - [sh, -c, "sleep 600; nohup python3 -c 'import time; a=b\"x\"*int(1.85*2**30); time.sleep(86400)' >/dev/null 2>&1 &"]
EOF
```

In this test the process started at about 15:25Z. From 15:26Z to 15:45Z, the guest's used memory, measured as `1 - usable/domain`, was between 0.96 and 0.97. The template's own expression stayed at 0.0756, and the alert stayed at 0 triggering.

After the condition was changed at 15:47:11Z, the alert editor's preview showed `memhog` at 0.97:

![The alert editor for "[KubeVirt] Memory Pressure Low Available Memory". The preview chart shows one line for name memhog, namespace obs906-test, at 0.97. Under Define Condition, the Prometheus condition uses kubevirt_vmi_memory_usable_bytes. The alert rule is checked every 1 minute, and the duration is 5 minutes.](images/128/memory-alert-corrected.jpg)

The alert list showed the alert as Triggering (1) by 15:58Z, about 11 minutes after the change. That is the 5-minute averaging window plus the 5-minute duration.

![The Alerts page filtered to Triggering. One alert shows in the kubevirt group: "[KubeVirt] Memory Pressure Low Available Memory", severity Medium, enabled, modified 12 minutes ago. The Notifications column is empty.](images/128/memory-alert-triggering.jpg)

The test VM and its namespace were deleted at 15:59:49Z.
<!-- ev: memory-alert -->

Two alerts stay enabled on the instance with no notification channel: Virtual Machine Instances Not Running (id 1239499) and the corrected Memory Pressure alert (id 1239500). An alert with no channel shows in the web interface but sends nothing. Add a notification channel to each alert you keep.

### Catch a stopped VM

To catch a VM that someone stopped, use an alert on `kubevirt_vm_info` with the status `stopped`. An alert with the same meaning for the test VM was created through the alert API:

```promql
kubevirt_vm_info{namespace="<vm-namespace>",name="monitoring-test-vm",status="stopped"}
```

`kubevirt_vm_info` is exported for every VM object, whether or not it runs, with the label `status`. This query has a result only when the VM is stopped. It has no result when the VM runs, and it has no result when metrics stop arriving, so a gap in metrics does not trigger the alert. The alert's duration was 2 minutes. Stop the VM to trigger it:

```bash
oc -n "$vm_namespace" patch vm monitoring-test-vm --type merge -p '{"spec":{"runStrategy":"Halted"}}'
```

The alert's `notificationCount` stayed 0 while the VM ran, and became 1 about 3 minutes after the alert's condition was valid, polled every 20 seconds. No notification channel was attached. The label `status_group` has the value `non_running` for a stopped VM, not `stopped`; an alert on `status_group="stopped"` never fires.
<!-- ev: alert-fires -->

## Step 7: Count the time series for each VM

IBM Cloud Monitoring is billed by time series. This query counts the metric names and series that carry the test VM's name and namespace:

```promql
count by (__name__) ({namespace="<vm-namespace>",name="monitoring-test-vm"})
```

One VM with one disk and one network interface produced 59 series under 54 metric names. Across the cluster, the 25 running VMs produced 3,903 series in the `kubevirt` metric family, about 156 for each VM. The second figure includes metrics for the virtualization components and per-node series that do not grow with each VM.
<!-- ev: series-count -->

## Step 8: Clean up

Delete the test VM and its namespace. Leave the agent if other work needs it.

```bash
oc delete namespace "$vm_namespace"
```

Delete the test alert in the Monitoring instance if you created one. Delete any library alert you enabled and do not need.

## If it fails

- **The DaemonSet has fewer ready pods than workers and `lastState.terminated.reason` is `OOMKilled`.** Raise the memory as shown in Step 2.
- **A Schematics plan fails with `Error downloading the cluster config`.** CBR blocks Schematics from the API server. See Step 2.
- **The VM does not appear in the query, or its metrics stop after a few minutes.** Check that the agent pod on the VM's worker is `Ready`, then search its log for `too big` as in Step 2.

## Where these come from

- [Monitoring a Red Hat OpenShift cluster](https://cloud.ibm.com/docs/monitoring?topic=monitoring-openshift_cluster)
- [Monitor your OpenShift Virtualization VMs with IBM Cloud Monitoring](https://community.ibm.com/community/user/blogs/jess-ngel-samitier/2026/07/02/monitor-rovs-with-ibm-cloud-monitoring)

## Next steps

- Add the agent inside the guest for per-process metrics and application checks: [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md).
- Compare with the metrics the cluster already has without IBM Cloud Monitoring: [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md).
