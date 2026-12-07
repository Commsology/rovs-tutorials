# Collect ROVS VM logs with OpenShift Logging and LokiStack
<!-- evidence: executed cluster=rovs-prod date=2026-11-16 -->
<!-- style: v1 -->

Install OpenShift Logging and a LokiStack backed by object storage on a ROVS cluster, collect the logs of your VMs' pods and read them in the cluster.

By the end of this page a LokiStack runs in the cluster, a log collector sends the `virt-launcher` logs of one VM namespace to it, and you can query them. You also know when to choose this over IBM Cloud Logs and what it costs in cluster resources and storage.

![Diagram: The virt-launcher log of a VM in namespace logs-lab is read by the Collector, sent to the LokiStack logging-loki, and stored in an ObjectBucketClaim bucket in the ODF object store. The console Logs page queries the LokiStack.](images/129/loki-logging-chain.drawio.svg)

[Download the diagram](images/129/loki-logging-chain.drawio.svg) to edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The Loki Operator, OpenShift Logging and COO are installed.
2. The ObjectBucketClaim `logging-loki` gives Loki a bucket in the ODF object store, and a secret holds its keys.
3. The LokiStack `logging-loki` stores and serves the logs.
4. The collector, defined by the ClusterLogForwarder `collector`, reads the application logs of the VM namespace and sends them to the LokiStack.
5. The UIPlugin `logging` adds the Logs page to the console.

## Terms used in this page

- **OpenShift Logging**: the Red Hat operator that deploys a log collector on every node and forwards logs to a store.
- **Loki**: a log store that indexes only the labels of a log stream, not the text of each line.
- **LokiStack**: the object the Loki Operator turns into a set of Loki pods, a gateway that checks who may read which logs, and their storage.
- **ClusterLogForwarder**: the OpenShift Logging object that says which logs the collector reads and where it sends them.
- **Collector**: the Vector process that OpenShift Logging runs as a DaemonSet, one pod per node.
- **Log type**: the class of a log. `application` logs come from pods in user namespaces, which includes the `virt-launcher` pod of a VM. `infrastructure` logs come from `openshift-*`, `kube-*` and `default` namespaces and from the nodes.
- **ObjectBucketClaim**: a request for an S3 bucket. On a ROVS cluster with ODF, the NooBaa object store in ODF answers it.
- **COO** (Cluster Observability Operator): the operator whose `UIPlugin` object adds the **Logs** page to the OpenShift console.

## Choose between LokiStack and IBM Cloud Logs

IBM's observability design for OpenShift Virtualization offers two logging options: IBM Cloud Logs, which it marks as preferred, and LokiStack inside the cluster ([Red Hat OpenShift Virtualization observability on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-observability-design)). The page does not name ROVS. It describes IBM Cloud Logs as the managed option and LokiStack as the option with in-cluster collection, retention and console integration.

| | LokiStack in the cluster | IBM Cloud Logs |
|---|---|---|
| Where the logs are stored | In a bucket in the cluster's ODF object store | In IBM Cloud, with an optional Cloud Object Storage bucket for long retention |
| What runs on your workers | 14 Loki pods, the collector and an operator set | The IBM logging agent and the Schematics-installed integration |
| Who can read the logs | Users with OpenShift RBAC on the namespace | Users with IBM Cloud IAM access to the instance |
| If the cluster is lost | The logs are lost with it unless the bucket is outside the cluster | The logs stay |

Table: Where each logging option keeps logs and who reads them

Choose LokiStack when the logs must stay inside the cluster, when reading them must follow OpenShift RBAC, or when you want them on the console's **Observe** menu. Choose IBM Cloud Logs when logs must survive the cluster or you want one place for logs from several clusters. The two can run together. [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md) covers IBM Cloud Logs and the agent inside the guest.

Neither route collects what happens inside the guest. The collector reads container logs from `/var/log/pods`. For a VM that is the log of the `virt-launcher` pod, which holds QEMU and libvirt messages. The guest's own logs need an agent inside the guest, as 47 explains.

## What this costs

The example uses the LokiStack size `1x.extra-small`. On this cluster its 14 pods requested 13.0 vCPU and 30.7 GiB of memory. Their use was far lower: under 10 millicores each and about 350 MiB for each of the three ingesters. The stack also claimed 590 GiB of persistent volumes on `ocs-storagecluster-ceph-rbd`: three 150 GiB write-ahead-log volumes, two 50 GiB index-gateway volumes and six 10 GiB volumes. The collector requests 64 MiB per node and used about 150 MiB. Log data goes to the bucket in the ODF object store, so it takes ODF capacity.
<!-- ev: resource-cost -->

The smaller size `1x.demo` runs one pod of each kind and sets no resource requests. [130 -- Show VM network traffic with the Network Observability operator](130-show-vm-network-traffic-with-network-observability.md) uses it.

## Before you begin

1. `oc` is logged in to the cluster as a user with `cluster-admin`.
2. ODF is installed and has the `openshift-storage.noobaa.io` storage class and the `ocs-storagecluster-ceph-rbd` storage class. Check with `oc get sc`.
3. A namespace that runs a VM. The examples use `logs-lab`; replace it with your own.
4. The OperatorHub catalog `redhat-operators` is available. Logging, Loki and COO install from it like any other operator.

## Step 1: Install the operators

Subscribe to the Loki Operator and the OpenShift Logging operator, each in its own namespace, and to COO for the console page. The `openshift.io/cluster-monitoring` label lets the cluster's Prometheus scrape the operators.

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: openshift-operators-redhat
  labels:
    openshift.io/cluster-monitoring: "true"
---
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata:
  name: openshift-operators-redhat
  namespace: openshift-operators-redhat
spec: {}
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: loki-operator
  namespace: openshift-operators-redhat
spec:
  channel: stable-6.6
  installPlanApproval: Automatic
  name: loki-operator
  source: redhat-operators
  sourceNamespace: openshift-marketplace
---
apiVersion: v1
kind: Namespace
metadata:
  name: openshift-logging
  labels:
    openshift.io/cluster-monitoring: "true"
---
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata:
  name: cluster-logging
  namespace: openshift-logging
spec:
  upgradeStrategy: Default
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: cluster-logging
  namespace: openshift-logging
spec:
  channel: stable-6.6
  installPlanApproval: Automatic
  name: cluster-logging
  source: redhat-operators
  sourceNamespace: openshift-marketplace
---
apiVersion: v1
kind: Namespace
metadata:
  name: openshift-cluster-observability-operator
  labels:
    openshift.io/cluster-monitoring: "true"
---
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata:
  name: cluster-observability-operator
  namespace: openshift-cluster-observability-operator
spec: {}
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: cluster-observability-operator
  namespace: openshift-cluster-observability-operator
spec:
  channel: stable
  installPlanApproval: Automatic
  name: cluster-observability-operator
  source: redhat-operators
  sourceNamespace: openshift-marketplace
```

```bash
oc apply -f operators.yaml
oc get csv -A | grep -E "cluster-logging|loki-operator|cluster-observability"
```

Within two minutes all three ClusterServiceVersions read `Succeeded`: `cluster-logging.v6.6.2`, `loki-operator.v6.6.2` and `cluster-observability-operator.v1.5.5`.
<!-- ev: operators-installed -->

## Step 2: Create the object storage bucket and its secret

Loki keeps log data in an S3 bucket. An ObjectBucketClaim asks the ODF object store for one. ODF answers by creating a ConfigMap and a Secret with the same name as the claim.

```bash
cat <<'EOF' | oc apply -f -
apiVersion: objectbucket.io/v1alpha1
kind: ObjectBucketClaim
metadata:
  name: logging-loki
  namespace: openshift-logging
spec:
  generateBucketName: logging-loki
  storageClassName: openshift-storage.noobaa.io
EOF
oc -n openshift-logging get obc logging-loki
```

The `PHASE` column shows `Bound`. Now build the secret that the LokiStack reads from the bucket's name and keys. The endpoint is the object store's in-cluster service, so log data does not leave the cluster.

```bash
B=$(oc -n openshift-logging get cm logging-loki -o jsonpath='{.data.BUCKET_NAME}')
AK=$(oc -n openshift-logging get secret logging-loki -o jsonpath='{.data.AWS_ACCESS_KEY_ID}' | base64 -d)
SK=$(oc -n openshift-logging get secret logging-loki -o jsonpath='{.data.AWS_SECRET_ACCESS_KEY}' | base64 -d)
oc -n openshift-logging create secret generic logging-loki-s3 \
  --from-literal=bucketnames="$B" \
  --from-literal=endpoint=https://s3.openshift-storage.svc:443 \
  --from-literal=access_key_id="$AK" \
  --from-literal=access_key_secret="$SK"
```

The object store uses a certificate signed by the cluster's service CA. The ConfigMap in Step 3 holds that CA so that Loki trusts the endpoint.
<!-- ev: bucket-and-secret -->

## Step 3: Create the LokiStack

The `tenants.mode: openshift-logging` setting makes the gateway split logs into the three tenants `application`, `infrastructure` and `audit`, and check each reader against OpenShift RBAC.

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: loki-s3-ca
  namespace: openshift-logging
  annotations:
    service.beta.openshift.io/inject-cabundle: "true"
---
apiVersion: loki.grafana.com/v1
kind: LokiStack
metadata:
  name: logging-loki
  namespace: openshift-logging
spec:
  size: 1x.extra-small
  storage:
    schemas:
    - effectiveDate: "2024-10-11"
      version: v13
    secret:
      name: logging-loki-s3
      type: s3
    tls:
      caName: loki-s3-ca
      caKey: service-ca.crt
  storageClassName: ocs-storagecluster-ceph-rbd
  tenants:
    mode: openshift-logging
```

Use `ocs-storagecluster-ceph-rbd`, not the `-virtualization` class, for these volumes. The `-virtualization` class is tuned for VM disks.

```bash
oc apply -f lokistack.yaml
oc -n openshift-logging get lokistack logging-loki \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}{"\n"}{end}'
```

After about three minutes the output shows `Ready=True ReadyComponents` and `Pending=False PendingComponents`, and `oc -n openshift-logging get pods` lists 14 `logging-loki-*` pods: a compactor, two distributors, two gateways, two index gateways, three ingesters, two queriers and two query frontends.
<!-- ev: lokistack-ready -->

## Step 4: Start the collector for your VM namespace

The collector needs a service account that may write to Loki and read the logs it collects. The ClusterLogForwarder names the logs to read and the LokiStack to send them to.

This step reads only the application logs of one namespace. [If it fails](#if-it-fails) lists what happened when the collector read more.

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: collector
  namespace: openshift-logging
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: collector-logs-writer
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: logging-collector-logs-writer
subjects:
- kind: ServiceAccount
  name: collector
  namespace: openshift-logging
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: collector-application-logs
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: collect-application-logs
subjects:
- kind: ServiceAccount
  name: collector
  namespace: openshift-logging
---
apiVersion: observability.openshift.io/v1
kind: ClusterLogForwarder
metadata:
  name: collector
  namespace: openshift-logging
spec:
  serviceAccount:
    name: collector
  inputs:
  - name: vm-namespaces
    type: application
    application:
      includes:
      - namespace: logs-lab
  outputs:
  - name: default-lokistack
    type: lokiStack
    lokiStack:
      authentication:
        token:
          from: serviceAccount
      target:
        name: logging-loki
        namespace: openshift-logging
    tls:
      ca:
        key: service-ca.crt
        configMapName: openshift-service-ca.crt
  pipelines:
  - name: vm-logs
    inputRefs:
    - vm-namespaces
    outputRefs:
    - default-lokistack
```

```bash
oc apply -f collector.yaml
oc -n openshift-logging get pods | grep collector
```

One `collector-*` pod runs on each worker. All three read `1/1 Running` and none restarts.
<!-- ev: collector-scoped -->

## Step 5: Register the logging plugin with the console

A `UIPlugin` of type `Logging` registers the logging view plugin with the OpenShift console and points it at the LokiStack.

```yaml
apiVersion: observability.openshift.io/v1alpha1
kind: UIPlugin
metadata:
  name: logging
spec:
  type: Logging
  logging:
    lokiStack:
      name: logging-loki
    logsLimit: 50
    timeout: 30s
```

```bash
oc apply -f uiplugin.yaml
oc get uiplugin logging -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}{"\n"}{end}'
```

The three conditions read `Reconciled=True`, `Degraded=False` and `Available=True`, and `oc get console.operator cluster -o jsonpath='{.spec.plugins}'` now lists `logging-view-plugin`.
<!-- ev: uiplugin -->

## Step 6: Read the VM's logs

The gateway checks every reader. A reader sees the logs of a namespace only with the permission to read pod logs there. To query from the command line, create a service account that may read application logs, give it the `view` role, and open the gateway.

```bash
oc -n openshift-logging create sa log-reader
oc adm policy add-cluster-role-to-user cluster-logging-application-view -z log-reader -n openshift-logging
oc adm policy add-cluster-role-to-user view -z log-reader -n openshift-logging

TOKEN=$(oc -n openshift-logging create token log-reader --duration=1h)
oc -n openshift-logging port-forward svc/logging-loki-gateway-http 8443:8080 &

curl -sk -G -H "Authorization: Bearer $TOKEN" \
  "https://localhost:8443/api/logs/v1/application/loki/api/v1/query_range" \
  --data-urlencode 'query={kubernetes_namespace_name="logs-lab", kubernetes_container_name="compute"} |= "Domain started"' \
  --data-urlencode 'limit=2'
```

The reply has `"status":"success"` and one stream whose labels include `kubernetes_pod_name` set to the `virt-launcher` pod of the VM and `log_type` set to `application`. The first line of that stream has the `@timestamp` `2026-11-16T12:37:58.902059345Z` and a `message` field that holds the libvirt line `{"component":"virt-launcher","level":"info","msg":"Domain started.","name":"logs-test-vm","namespace":"logs-lab",...}`.
<!-- ev: vm-logs-query -->

The web console shows the same entries. On the **Observe** > **Logs** page, the `application` tenant lists the `virt-launcher` entries of the `logs-lab` namespace, newest first, with the `Last 1 hour` range.

![The Logs page of the web console with the application tenant selected. Each row is one virt-launcher entry, for example the message Polling command guest-fsfreeze-status, with its date and a JSON message that holds component virt-launcher and level info.](images/129/logs-vm-launcher.png)
<!-- ev: console-logs -->

## If it fails

- **The collector pods end with `OOMKilled` and restart over and over.** The collector holds memory in proportion to the number of unread lines in the log files that it finds when it starts. On this cluster a pod's log file of 2,000 lines raised one collector from 365 MiB to 764 MiB, 10,000 lines raised it to 2.6 GiB, and a file of 65,000 lines (14 MB) raised it to a peak of 17 GiB. About 9.8 GiB was still held 70 seconds after the peak, and a collector that has no unread lines used about 370 MiB. At the 16 GiB limit the collector with the 65,000-line file was killed, and with the limit at 64 GiB it finished:

  ```bash
  oc -n openshift-logging patch clusterlogforwarder collector --type merge \
    -p '{"spec":{"collector":{"resources":{"limits":{"memory":"64Gi"},"requests":{"memory":"1Gi"}}}}}'
  ```

  The same peak appeared when the collector sent to Loki and when it sent to a plain HTTP receiver that answered at once, so the output is not the cause. Setting `maxMessageSize` to `32Ki`, or `rateLimitPerContainer` to 2,000 records per second, did not lower the peak. A namespace whose VMs started recently has few unread lines, so the collector in Step 4 stays small. The infrastructure input, which reads the logs of all `openshift-*` and `kube-*` pods, also ran out of memory at 16 GiB, and it did not finish on any test.
<!-- ev: collector-oom-all-namespaces -->
- **A query returns `You don't have permission to access this tenant`.** The reader lacks permission to read pod logs in the namespace. Give the service account the `view` role, as Step 6 does.
<!-- ev: tenant-permission -->
- **The collector log shows `400` or `429` errors, and the Loki distributor log says `has timestamp too old`.** Loki refuses entries older than seven days and answers `429` when a collector sends faster than the ingestion limit. The collector drops the old entries.
<!-- ev: loki-rejects -->

## Clean up

```bash
oc -n openshift-logging delete uiplugin logging clusterlogforwarder collector lokistack logging-loki
oc -n openshift-logging delete obc logging-loki
```

Delete the three subscriptions and their ClusterServiceVersions to remove the operators. The 590 GiB of volumes are released when the LokiStack is deleted.

## Next steps

- [130 -- Show VM network traffic with the Network Observability operator](130-show-vm-network-traffic-with-network-observability.md) reuses the same operators and Loki to store flow records.
- [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md): IBM Cloud Logs and the logging agent inside the guest.
- [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md): the metrics and alerts the cluster provides without extra work.

## Where these come from

the two logging options and the LokiStack, ClusterLogForwarder and Cluster Observability Operator steps follow [Red Hat OpenShift Virtualization observability on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-observability-design) and [Red Hat's Logging 6.2 documentation](https://docs.redhat.com/en/documentation/openshift_container_platform/4.20/html/logging/logging-6-2). The IBM page does not name ROVS.
