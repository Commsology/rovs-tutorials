# Deploy Workload Protection on a ROVS cluster with Helm
<!-- evidence: executed cluster=rovs-prod date=2026-11-16 -->
<!-- style: v1 -->

Install the Workload Protection Cluster Shield on a ROVS cluster with IBM's Helm chart and read its posture and vulnerability results for the cluster.

By the end of this page a Helm release runs two Cluster Shield pods that report to your Workload Protection instance, a Kubernetes posture scan has completed, and you have read the vulnerability results for the images that the cluster runs. The page also says how this deployment relates to the cluster-level Monitoring agent and to an agent inside a VM.

![Diagram: A service key gives an access key to Cluster Shield, which runs as two pods in the cluster, scans the cluster's pods and images, and reports over the private endpoint to a Workload Protection instance in eu-de. The host agent on each worker already reports to Monitoring.](images/131/workload-protection-shield.drawio.svg)

[Download the diagram](images/131/workload-protection-shield.drawio.svg) to edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The service key `wp-shield-key` holds the access key and endpoints.
2. The Helm release `wp-shield` runs the two Cluster Shield pods.
3. The Workload Protection instance shows the posture and vulnerability results.

## Terms used in this page

- **Workload Protection**: IBM Cloud Security and Compliance Center Workload Protection, the service that finds vulnerabilities, checks posture and detects runtime threats.
- **Cluster Shield**: the Workload Protection component that runs as a Deployment in the cluster. It scans the images that the cluster runs and checks the cluster's Kubernetes objects against posture controls.
- **Posture**: the result of comparing the cluster's configuration with a set of controls, for example that containers do not run as root.
- **Access key**: the secret that a Workload Protection component uses to send data to its instance.
- **Unified agent**: the one agent that serves both IBM Cloud Monitoring and Workload Protection. It runs on each host.
- **Host agent**: the part of the unified agent that runs on each worker as a DaemonSet.

Other terms are in [128 -- Monitor ROVS VMs with the IBM Cloud Monitoring cluster agent](128-monitor-vms-with-the-ibm-cloud-monitoring-cluster-agent.md).

## How this relates to the other agents

IBM states that Workload Protection can be deployed at the cluster level, to monitor container and pod security, and at the VM level, with an agent inside the guest operating system ([Observability design on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-openshift-observability-design-overview)). That page does not name ROVS. IBM also states that one host can run only one instance of the unified agent, and that a Monitoring instance connects to only one Workload Protection instance in the same region.

| Where it runs | What it is | What it reports | Covered in |
|---|---|---|---|
| In the cluster, as a Deployment | Cluster Shield | Pod and image vulnerabilities, Kubernetes posture | This page |
| On each worker, as a DaemonSet | Host agent of the unified agent | Host and container metrics, and with the Connect route the host-level security parts | [128 -- Monitor ROVS VMs with the IBM Cloud Monitoring cluster agent](128-monitor-vms-with-the-ibm-cloud-monitoring-cluster-agent.md) |
| Inside a VM | Agent in the guest operating system | Guest metrics and, when the Monitoring instance connects to a Workload Protection instance, guest security data | [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md) |

Table: The three places a Workload Protection or Monitoring agent can run

This page installs Cluster Shield without a host agent. On the test cluster, the host agent that the Connect route installs already ran on every worker and sent its data to the Monitoring instance. The Workload Protection instance showed no connected agent and no results until this page's release started. Installing Cluster Shield alone leaves that host agent as it is and does not add a second agent to any worker.
<!-- ev: wp-empty-before -->

Cluster Shield sees the cluster's pods, images and Kubernetes objects. It does not see inside a VM's guest operating system. A VM appears to it as the `virt-launcher` pod and that pod's image.

## Before you begin

1. `oc` is logged in to the cluster as a user with `cluster-admin`, and `helm` 3.6 or later is installed.
2. A Workload Protection instance exists in the same region as the cluster. The examples use `rovs-prod-wp` in `eu-de`.
3. The cluster's workers can reach the instance's private endpoint on ports 443 and 6443, as IBM's page requires ([Managing Workload Protection on Red Hat OpenShift with Helm](https://cloud.ibm.com/docs/workload-protection?topic=workload-protection-agent-deploy-openshift-helm)).
4. `ibmcloud` is logged in and targets the instance's region.

## Step 1: Get the access key and endpoints

A service key on the Workload Protection instance holds the access key and the endpoints.

```bash
ibmcloud resource service-key-create wp-shield-key Manager --instance-name rovs-prod-wp --output json
```

The credentials in the output list `Sysdig Access Key`, `Sysdig Collector Endpoint` (`ingest.eu-de.security-compliance-secure.cloud.ibm.com`) and `Sysdig Endpoint` (`https://eu-de.security-compliance-secure.cloud.ibm.com`). The values file in Step 2 uses the private forms of the endpoints, with `private.` in front of the region.

## Step 2: Write the values file

IBM's page gives a values template that installs the host agent and Cluster Shield. This values file turns the host agent off and keeps Cluster Shield with its vulnerability and posture features. Replace `ACCESS_KEY` with the key from Step 1. Do not commit the file.

```yaml
agent:
  enabled: false
nodeAnalyzer:
  enabled: false
global:
  imageRegistry: icr.io/ext
  clusterConfig:
    name: rovs-prod
  sysdig:
    accessKey: ACCESS_KEY
    apiHost: private.eu-de.security-compliance-secure.cloud.ibm.com
clusterShield:
  enabled: true
  cluster_shield:
    sysdig_endpoint:
      region: custom
      api_url: https://private.eu-de.security-compliance-secure.cloud.ibm.com
    log_level: info
    features:
      admission_control:
        enabled: false
      container_vulnerability_management:
        enabled: true
      audit:
        enabled: false
      posture:
        enabled: true
```

IBM's template sets `collector: INGESTION_ENDPOINT:6443` under `cluster_shield`. With chart `sysdig-deploy` 1.123.0 that key stops the pods: they end with `Error loading the configuration: (root): additionalProperties 'collector' not allowed`. The values file in this step leaves it out and sets `sysdig_endpoint.api_url` instead.
<!-- ev: values-collector-key -->

Admission control and the audit webhook are off here because they register webhooks with the cluster's API server. Turning them on is not part of this page.

## Step 3: Install the chart

```bash
helm repo add sysdig https://charts.sysdig.com
helm repo update
helm install wp-shield sysdig/sysdig-deploy -n wp-shield --create-namespace -f values.yaml
oc -n wp-shield get pods
```

After about a minute two `wp-shield-clustershield-*` pods read `1/1 Running` with no restarts, and `helm list -n wp-shield` shows the release `deployed` with the chart `sysdig-deploy-1.123.0`. Ten minutes in, while they scanned images, the pods used 340 and 261 MiB of memory and 505 and 143 millicores of CPU.
<!-- ev: helm-install -->

## Step 4: Read the posture and vulnerability results

The Workload Protection API takes an IAM token and the instance ID. The first call lists the posture scan that Cluster Shield started.

```bash
TOK=$(ibmcloud iam oauth-tokens --output json | python3 -c "import sys,json;print(json.load(sys.stdin)['iam_token'].split(' ',1)[1])")
H=https://eu-de.security-compliance-secure.cloud.ibm.com
ID=00000006-0000-4000-8000-000000000006   # the instance GUID

curl -s -H "Authorization: Bearer $TOK" -H "IBMInstanceID: $ID" "$H/api/cspm/v1/tasks"
```

The reply lists one task of the type `Kubernetes Scan` for `Cluster: rovs-prod`. It read `Running` a minute after the install and `Completed` after 8 minutes 35 seconds.

```bash
curl -s -H "Authorization: Bearer $TOK" -H "IBMInstanceID: $ID" "$H/api/cspm/v1/compliance/requirements?limit=50"
curl -s -H "Authorization: Bearer $TOK" -H "IBMInstanceID: $ID" "$H/api/scanning/runtime/v2/workflows/results?limit=100"
```

Before the scan completed, the first call returned `No evaluation found for tenant`. After it:

- The posture call returned 10 requirements with 662 controls, of which 98 failed. The controls that matched the most objects were `Approved Registries` (337 objects), `Workload container default RunAsGroup root` (335) and `Container with root group access` (330). The first requirement, `Kubernetes Controls`, reported `Container with RunAsUser root or not set` as `High` for 304 objects.
- The vulnerability call matched 106 image results. Each result names the image, for example `registry.redhat.io/container-native-virtualization/virt-cdi-operator-rhel9@sha256:5c35f1d5...`, and holds counts of vulnerabilities by severity and an exploit count.
<!-- ev: results -->

The Workload Protection console shows results for the same release. In one run after a second install, the **Compliance** results page read 159 requirements evaluated, 30 failing and 129 passing.

![The Compliance Results page. The summary reads 159 requirements evaluated, 30 failing requirements and 129 passing requirements. The list starts with Kubernetes Controls, with 76 of 638 controls failed, followed by requirements such as 3.15 Minimize out of scope access.](images/131/wp-posture-results.png)

The **Vulnerabilities** > **Runtime** page read 133 scanned assets. The list includes the `virt-launcher` image of the VMs, with the pod names `virt-launcher-vm-a-…` and `virt-launcher-vm-b-…` in the namespace `netobs-lab`.

![The Vulnerabilities Runtime page, showing 100 of 133 scanned assets. Each row names the cluster rovs-prod, the namespace and workload, and the image, with counts of vulnerabilities by severity and a policy evaluation of Failed. Rows for the namespace netobs-lab name the virt-launcher-rhel9 image.](images/131/wp-vulnerabilities.png)
<!-- ev: console-results -->

These results are for every pod and image in the cluster, not only for VMs. The pods that run VMs show up as `virt-launcher` workloads.

## Clean up

```bash
helm uninstall wp-shield -n wp-shield
oc delete namespace wp-shield
ibmcloud resource service-key-delete wp-shield-key -f
```

## Next steps

- [128 -- Monitor ROVS VMs with the IBM Cloud Monitoring cluster agent](128-monitor-vms-with-the-ibm-cloud-monitoring-cluster-agent.md): the host agent that Connect installs, and its dashboards and alerts.
- [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md): the agent inside the guest, for guest-level security data.

## Where these come from

the Helm steps and values template follow [Managing Workload Protection on Red Hat OpenShift with Helm](https://cloud.ibm.com/docs/workload-protection?topic=workload-protection-agent-deploy-openshift-helm). The deployment levels and the single unified agent are from [Observability design on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-openshift-observability-design-overview), which does not name ROVS.
