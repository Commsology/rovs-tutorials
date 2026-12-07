# Show ROVS VM network traffic with Network Observability
<!-- evidence: executed cluster=rovs-prod date=2026-11-16 -->
<!-- style: v1 -->

Install the Network Observability operator on a ROVS cluster, record the traffic of two VMs on the pod network and a secondary network, and read the flows.

By the end of this page an eBPF agent runs on every worker, flow records sit in a Loki store, and you have queried the flows between two VMs on the pod network and on a secondary network. The table in [What the flows show](#what-the-flows-show) says what each network type looked like in the records.

![Diagram: vm-a and vm-b send traffic on the pod network and on a secondary network. An eBPF agent on each worker records it, flowlogs-pipeline enriches it and writes it to the LokiStack loki, which stores it in the bucket netobserv-loki. The console plugin queries the flows.](images/130/netobserv-flows.drawio.svg)

[Download the diagram](images/130/netobserv-flows.drawio.svg) to edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The Network Observability operator is installed.
2. The LokiStack `loki` and the bucket `netobserv-loki` store the flows.
3. The FlowCollector `cluster` starts the eBPF agents and flowlogs-pipeline and enables the console plugin.
4. The VMs `vm-a` and `vm-b` each have a pod network interface and an interface `sec` on the secondary CUDN `netobs-secondary`.

## Terms used in this page

- **Network Observability**: the Red Hat operator that records network flows in the cluster and shows them in the OpenShift console.
- **Flow**: a record of one conversation, with source and destination address, protocol, byte and packet counts and the interfaces it crossed.
- **eBPF agent**: a privileged pod on each worker that attaches small kernel programs to the network interfaces and reads the traffic from them.
- **FlowCollector**: the object that configures Network Observability. There is one, named `cluster`.
- **Flowlogs-pipeline**: the pod on each worker that enriches flows with Kubernetes names and writes them to Loki.
- **CUDN** (ClusterUserDefinedNetwork): a network the cluster defines for VMs and pods. Here a Layer 2 CUDN with `role: Secondary` carries the second interface of the example VMs.
- **Secondary network**: a VM interface in addition to the pod network interface.
- **Tenant**: a separate set of logs in Loki, with its own permission check. Network Observability uses a tenant named `network`.

## Before you begin

1. `oc` is logged in to the cluster as a user with `cluster-admin`.
2. The Loki Operator is installed, as in [129 -- Collect ROVS VM logs with OpenShift Logging and LokiStack](129-collect-vm-logs-with-loki-in-the-cluster.md) Step 1.
3. ODF provides the `openshift-storage.noobaa.io` and `ocs-storagecluster-ceph-rbd` storage classes.

## Step 1: Install the operator

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: openshift-netobserv-operator
  labels:
    openshift.io/cluster-monitoring: "true"
---
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata:
  name: netobserv
  namespace: openshift-netobserv-operator
spec: {}
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: netobserv-operator
  namespace: openshift-netobserv-operator
spec:
  channel: stable
  installPlanApproval: Automatic
  name: netobserv-operator
  source: redhat-operators
  sourceNamespace: openshift-marketplace
```

```bash
oc apply -f netobserv-operator.yaml
oc -n openshift-netobserv-operator get csv
```

The `network-observability-operator.v2.0.0` ClusterServiceVersion reads `Succeeded`.
<!-- ev: operator-installed -->

The operator creates a NetworkPolicy in its own namespace that lets only host-network pods reach its webhook on port 9443. On this cluster the call from the Kubernetes API server did not match that rule, and a rule that allows the `kube-system` namespace fixed it. Without the second policy, creating the FlowCollector fails with `failed calling webhook "flowcollectorconversionwebhook.netobserv.io" ... http: server gave HTTP response to HTTPS client`. Allow `kube-system` to reach port 9443:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-webhook-from-konnectivity
  namespace: openshift-netobserv-operator
spec:
  podSelector:
    matchLabels:
      app: netobserv-operator
  policyTypes:
  - Ingress
  ingress:
  - from:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: kube-system
    ports:
    - port: 9443
      protocol: TCP
```

After `oc apply -f webhook-policy.yaml`, the same FlowCollector create in Step 3 succeeds.
<!-- ev: webhook-policy -->

## Step 2: Create a Loki store for the flows

The console's flow table reads from Loki. Network Observability needs its own tenant mode, `openshift-network`, so it cannot share the LokiStack from chapter 129, which uses `openshift-logging`. This step creates a second, small LokiStack in a new namespace, with a bucket in the ODF object store.

```bash
oc create namespace netobserv

cat <<'EOF' | oc apply -f -
apiVersion: objectbucket.io/v1alpha1
kind: ObjectBucketClaim
metadata:
  name: netobserv-loki
  namespace: netobserv
spec:
  generateBucketName: netobserv-loki
  storageClassName: openshift-storage.noobaa.io
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: loki-s3-ca
  namespace: netobserv
  annotations:
    service.beta.openshift.io/inject-cabundle: "true"
EOF

B=$(oc -n netobserv get cm netobserv-loki -o jsonpath='{.data.BUCKET_NAME}')
AK=$(oc -n netobserv get secret netobserv-loki -o jsonpath='{.data.AWS_ACCESS_KEY_ID}' | base64 -d)
SK=$(oc -n netobserv get secret netobserv-loki -o jsonpath='{.data.AWS_SECRET_ACCESS_KEY}' | base64 -d)
oc -n netobserv create secret generic netobserv-loki-s3 \
  --from-literal=bucketnames="$B" \
  --from-literal=endpoint=https://s3.openshift-storage.svc:443 \
  --from-literal=access_key_id="$AK" \
  --from-literal=access_key_secret="$SK"
```

```yaml
apiVersion: loki.grafana.com/v1
kind: LokiStack
metadata:
  name: loki
  namespace: netobserv
spec:
  size: 1x.demo
  storage:
    schemas:
    - effectiveDate: "2024-10-11"
      version: v13
    secret:
      name: netobserv-loki-s3
      type: s3
    tls:
      caName: loki-s3-ca
      caKey: service-ca.crt
  storageClassName: ocs-storagecluster-ceph-rbd
  tenants:
    mode: openshift-network
```

`oc apply -f lokistack.yaml` starts eight `loki-*` pods in about three minutes: a compactor, a distributor, two gateways, an index gateway, an ingester, a querier and a query frontend. The `1x.demo` size sets no resource requests and runs one ingester, so the operator reports the warning that log ingestion stops when that pod restarts. The ingester used 858 MiB and the other pods under 140 MiB each.
<!-- ev: loki-for-flows -->

## Step 3: Create the FlowCollector

The FlowCollector starts the eBPF agents and flowlogs-pipeline and connects them to the LokiStack. `privileged: true` lets the agent attach to the interfaces of the VM pods, and `sampling: 1` records every packet.

```yaml
apiVersion: flows.netobserv.io/v1beta2
kind: FlowCollector
metadata:
  name: cluster
spec:
  namespace: netobserv
  deploymentModel: Direct
  agent:
    type: eBPF
    ebpf:
      sampling: 1
      privileged: true
      metrics:
        server:
          port: 9410
  loki:
    enable: true
    mode: LokiStack
    lokiStack:
      name: loki
      namespace: netobserv
  consolePlugin:
    enable: true
```

The `metrics.server.port: 9410` line moves the agent's metrics port off the default 9400. On this cluster another eBPF flow agent already listened on port 9400 of every worker. The Network Observability agents then ended with `listen tcp :9400: bind: address already in use` and restarted in a loop. Check a worker with `oc debug node/<name> -- chroot /host ss -ltnp` if your agents restart.
<!-- ev: agent-port -->

The operator also needs read access to the LokiStack secrets. Grant it the two roles that its status message names:

```bash
oc create rolebinding secret-watcher -n netobserv \
  --clusterrole=netobserv-secret-watcher \
  --serviceaccount=openshift-netobserv-operator:netobserv-controller-manager
oc create rolebinding secret-creator -n netobserv \
  --clusterrole=netobserv-secret-creator \
  --serviceaccount=openshift-netobserv-operator:netobserv-controller-manager
```

```bash
oc apply -f flowcollector.yaml
oc -n netobserv-privileged get pods
```

One `netobserv-ebpf-agent-*` pod runs on each worker and reads `1/1 Running`, and `flowlogs-pipeline-*` pods run in `netobserv`. The agents used 125 to 152 MiB and the pipeline pods 136 to 185 MiB.
<!-- ev: flowcollector-ready -->

## Step 4: Run two VMs on the pod network and a secondary network

The example VMs, `vm-a` and `vm-b`, each have two interfaces: the pod network, and `sec` on a Layer 2 secondary CUDN with no address management. Fixed MAC addresses let cloud-init match the second interface and give it `192.168.50.11` and `192.168.50.12`. Each VM pings the other over both networks all the time, so the flows exist when you look.

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: netobs-lab
  labels:
    netobs-lab: "true"
---
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: netobs-secondary
spec:
  namespaceSelector:
    matchLabels:
      netobs-lab: "true"
  network:
    topology: Layer2
    layer2:
      role: Secondary
      ipam:
        mode: Disabled
---
apiVersion: v1
kind: Service
metadata:
  name: vms
  namespace: netobs-lab
spec:
  clusterIP: None
  selector:
    app: netobs-vm
  ports:
  - port: 22
---
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: vm-a
  namespace: netobs-lab
spec:
  runStrategy: Always
  template:
    metadata:
      labels:
        app: netobs-vm
    spec:
      hostname: vm-a
      subdomain: vms
      domain:
        cpu: {cores: 1}
        resources:
          requests: {memory: 1Gi}
        devices:
          disks:
          - {name: root, disk: {bus: virtio}}
          - {name: cloudinit, disk: {bus: virtio}}
          interfaces:
          - {name: default, masquerade: {}}
          - {name: sec, bridge: {}, macAddress: "02:00:00:00:50:11"}
      networks:
      - {name: default, pod: {}}
      - {name: sec, multus: {networkName: netobs-secondary}}
      volumes:
      - name: root
        containerDisk: {image: quay.io/containerdisks/fedora:latest}
      - name: cloudinit
        cloudInitNoCloud:
          networkData: |
            version: 2
            ethernets:
              sec:
                match: {macaddress: "02:00:00:00:50:11"}
                addresses: [192.168.50.11/24]
          userData: |
            #cloud-config
            runcmd:
            - [sh, -c, "while true; do ping -c 3 -W 1 192.168.50.12 >/dev/null 2>&1; ping -c 3 -W 1 vm-b.vms.netobs-lab.svc.cluster.local >/dev/null 2>&1; sleep 1; done &"]
```

Add `vm-b` as a copy of `vm-a` with the name `vm-b`, the `hostname` `vm-b`, the MAC `02:00:00:00:50:12`, the address `192.168.50.12/24` and the pings aimed at `192.168.50.11` and `vm-a.vms.netobs-lab.svc.cluster.local`.

```bash
oc apply -f netobs-lab.yaml
oc -n netobs-lab get vmi
```

Both VMs reach `Running`. In one run they were on different workers. The VMI reports `default` with a pod address and `sec` with `192.168.50.11` and `192.168.50.12`.
<!-- ev: example-vms -->

## Step 5: Read the flows

The console plugin that the FlowCollector starts reads these records from Loki. To read them from the command line, create a service account, allow it to read the `network` tenant and to view pods, and query the Loki gateway.

```bash
oc -n netobserv create sa netobs-reader
oc create clusterrolebinding netobs-reader --clusterrole=netobserv-loki-reader --serviceaccount=netobserv:netobs-reader
oc create clusterrolebinding netobs-reader-view --clusterrole=view --serviceaccount=netobserv:netobs-reader

TOKEN=$(oc -n netobserv create token netobs-reader --duration=1h)
oc -n netobserv port-forward svc/loki-gateway-http 8444:8080 &

# Flows on the pod network between the two VMs' pods
curl -sk -G -H "Authorization: Bearer $TOKEN" \
  "https://localhost:8444/api/logs/v1/network/loki/api/v1/query_range" \
  --data-urlencode 'query={SrcK8S_Namespace="netobs-lab"}' --data-urlencode 'limit=500'

# Flows on the secondary network: filter on the address, not on a label
curl -sk -G -H "Authorization: Bearer $TOKEN" \
  "https://localhost:8444/api/logs/v1/network/loki/api/v1/query_range" \
  --data-urlencode 'query={app="netobserv-flowcollector"} |~ "192.168.50"' --data-urlencode 'limit=300'
```

The first query returned 477 records. They include ICMP flows (`Proto` 1) from `virt-launcher-vm-a-…` at `172.23.2.31` to `virt-launcher-vm-b-…` at `172.23.1.254` and back, and UDP flows from each VM to the cluster DNS service `dns-default` at `172.26.0.10`. Each record carries the pod names, MAC addresses and the interfaces it crossed, such as `eth0`, `genev_sys_6081` and the pod's `veth`.

The second query returned 29 records. They show ICMP between `192.168.50.11` and `192.168.50.12` with the MAC addresses `02:00:00:00:50:11` and `02:00:00:00:50:12`, the pod names `virt-launcher-vm-a-…` and `virt-launcher-vm-b-…`, and interfaces such as `tap…`, `k6t-eth0`, `br-int` and `eth1`.
<!-- ev: flows-pod-and-secondary -->

The web console shows the same flows. On the **Network Traffic** page, the **Traffic flows** tab with the filter `Source Namespace equals netobs-lab` listed flows between `virt-launcher-vm-a-…` and `virt-launcher-vm-b-…`, and the summary line read `46+ Flows` for the last hour.

![The Network Traffic page with the filter Source Namespace equals netobs-lab and the Traffic flows tab open. Rows list flows between the pods virt-launcher-vm-a and virt-launcher-vm-b in the namespace netobs-lab on the network named primary. The summary line reads 46+ flows, 14 kilobytes and 140+ packets.](images/130/network-traffic-flows.png)
<!-- ev: console-flows -->

The same page showed a warning icon beside its title. The banner under it was `NetObservLokiError`, and it said that the flow processor drops flows because of Loki errors. The `flowlogs-pipeline` pods logged `429 Too Many Requests` from the Loki gateway: `ingestion rate limit exceeded for user network (limit: 4194304 bytes/sec)`. Batches of 5 to 10 MB were rejected about every 15 seconds. The `1x.demo` LokiStack from Step 2 sets that limit. Flows still appeared in the table.
<!-- ev: loki-rate-limit -->

## What the flows show

| Network | What the records showed |
|---|---|
| Pod network (masquerade) | Flows with pod names and the namespace label `SrcK8S_Namespace`, for Linux guests and for a Windows Server 2022 guest. |
| Layer 2 secondary CUDN (bridge, no address management) | Flows with addresses, MAC addresses and pod names. The `SrcK8S_Namespace` label was empty, so a query on that label did not return them. |
| Layer 2 primary CUDN | The guests' flows to the cluster DNS service, with the VM's address `10.79.0.50`. No flow between the two VMs, although their pings succeeded. |
| Localnet (VLAN 260 on the bridge mapping `vpc-vlans`) | No flow between the two VMs, although their pings succeeded. Only the flows of their pod network interfaces appeared. |

Table: What Network Observability recorded for each network type

The primary network run used two VMs on different workers with `binding: l2bridge` and fixed addresses `10.79.0.50` and `10.79.0.51`. The localnet run used two VMs on one worker with fixed addresses `192.168.60.11` and `192.168.60.12`. In both runs the cloud-init script of each VM wrote every ping to `/etc/ping.log`, and the log, read through the QEMU guest agent, showed `3 packets transmitted, 3 received, 0% packet loss`. The pod network and secondary network flows in this table were found with the queries in Step 5. This page did not run a Layer 3 network or a VM on a VPC virtual network interface.
<!-- ev: network-types -->

## Clean up

```bash
oc delete namespace netobs-lab netobs-udn
oc delete clusteruserdefinednetwork netobs-secondary netobs-primary
oc delete flowcollector cluster
oc delete namespace netobserv netobserv-privileged
```

Delete the `allow-webhook-from-konnectivity` policy and the Subscription to remove the operator.

## Next steps

- [129 -- Collect ROVS VM logs with OpenShift Logging and LokiStack](129-collect-vm-logs-with-loki-in-the-cluster.md): the log store that this page's operators share.
- [52 -- Build multi-NIC VM networks and VNF routers on ROVS](52-multi-network-vm-topologies.md): the networks whose traffic this page recorded.
- [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md): IBM's observability services.

## Where these come from

IBM lists Network Observability, with flow records viewed in the OpenShift console, as part of the observability platform in [Observability design on IBM Cloud](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-openshift-observability-design-overview). That page does not name ROVS.
