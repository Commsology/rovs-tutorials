# Protect a ROVS virtual machine with ODF Regional DR
<!-- evidence: executed cluster=rovs-prod date=2026-10-27 -->
<!-- style: v1 -->

Part 3 of 4: install the DR operators on the hub, prepare ODF on both clusters, create the DR policy, protect a VM, and check that replication works.

<!-- ev: run-summary -->

![Diagram: the hub holds the DR operators, the MirrorPeer, the DRPolicy and the DRPC; the production cluster's VM disk is replicated by RBD mirroring to the DR cluster every 5 minutes.](images/81/regional-dr-objects.drawio.svg)

[Download the diagram](images/81/regional-dr-objects.drawio.svg) to edit it in draw.io.

The diagram shows three clusters. The hub runs RHACM, the OpenShift GitOps operator, the ODF Multicluster Orchestrator and the OpenShift DR Hub Operator. It holds the `MirrorPeer` `mirrorpeer-dr`, of type `async` with a 5-minute interval, and the `DRPolicy` `odf-dr-policy-5m`. In the namespace `openshift-dr-ops` it holds the `ManagedClusterSetBinding` `dr-clusterset`, the `Placement` `dr-test-placement` and the `DRPlacementControl` `dr-test`, which protects the namespace `dr-test` and prefers the production cluster. The hub manages the production cluster and the DR cluster. On the production cluster, the namespace `dr-test` holds the VM `dr-vm-1` with its disk `dr-vm-1-root`, and a `VolumeGroupReplication` in state `primary`. Each managed cluster runs ODF, with mirroring on the block pool, the `StorageClusterPeer` in state `Peered` and NooBaa, plus the OpenShift DR Cluster Operator, `ramen-dr-cluster-operator` in `openshift-dr-system`, and OADP with Velero in `openshift-adp`. Ramen saves the VM definition through Velero. The disk replicates from the production cluster to the DR cluster by RBD mirroring every 5 minutes, over Submariner.

## Terms used in this tutorial

- **Hub**: the cluster that runs RHACM and the DR operators, and holds the DR policy.
- **Managed cluster**: one of the two ROVS clusters that the hub manages. One runs the VMs; the other receives the replicas.
- **RHACM** (Red Hat Advanced Cluster Management): the product that runs on the hub and manages the clusters.
- **ODF** (OpenShift Data Foundation): the storage on each ROVS cluster, built on Ceph.
- **Submariner and Globalnet**: Submariner connects the two clusters. Globalnet gives each cluster's services addresses, in the `242.x` range, that the other cluster can reach.
- **NooBaa**: the object store in ODF where Regional DR keeps its metadata.
- **MirrorPeer**: the hub object that pairs the two clusters' storage.
- **DRPolicy**: the hub object that sets the replication interval for the cluster pair.
- **Ramen**: the DR engine. It saves each VM's definition through Velero, and restores it on the other side.
- **OADP** (OpenShift API for Data Protection): the operator that provides Velero.
- **DRPC** (`DRPlacementControl`): the object you drive failover through. It also shows whether a workload is protected.
- **VolumeGroupReplication**: the object that replicates a protected disk as grouped RBD mirroring.
- **Discovered application**: a VM created with `oc apply` or the OpenShift console. RHACM finds it, and you attach the DR policy to its namespace.

## What you will build

By the end you have:

- the OpenShift GitOps operator and the ODF Multicluster Orchestrator on the hub;
- NooBaa and the ODF service exports on both managed clusters;
- a `MirrorPeer` and a `DRPolicy` with a 5-minute replication interval;
- a one-disk VM, protected by a `DRPlacementControl`, whose disk replicates to the second cluster.

## Before you begin

- Complete Part 2, [80 -- Connect two ROVS clusters for Regional DR with Submariner](80-regional-dr-connect-clusters.md). You need the hub and both managed clusters, with Submariner connecting them.
- Have one kubeconfig for each cluster. The commands use `$KC_HUB`, `$KC_PROD` and `$KC_DR` for the hub, the cluster that runs the VM, and the DR cluster.
- Have ODF **Advanced** on both managed clusters. Red Hat: *"A valid Red Hat OpenShift Data Foundation Advanced entitlement... Any Red Hat OpenShift Data Foundation Cluster containing PVs participating in active replication either as a source or destination requires OpenShift Data Foundation Advanced entitlement. This subscription should be active on both source and destination clusters."* ([Configuring ODF disaster recovery](https://docs.redhat.com/en/documentation/red_hat_openshift_data_foundation/4.21/html/configuring_openshift_data_foundation_disaster_recovery_for_openshift_workloads/index))

!!! warning "A ROVS cluster ordered on Essentials cannot be a DR peer"
    IBM's plan comparison says Essentials *"Does not support disaster recovery, stretch clusters, or external-mode deployments"* ([ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads)). The plan is chosen when the cluster is created and cannot be changed.

## Step 1: Install the DR operators on the hub

The hub needs OpenShift GitOps (required from ODF 4.21) and the ODF Multicluster Orchestrator, at the **same version** as the managed clusters' ODF. The orchestrator pulls in the OpenShift DR Hub Operator:

```bash
KUBECONFIG=$KC_HUB oc apply -f - <<'EOF'
apiVersion: v1
kind: Namespace
metadata: {name: openshift-gitops-operator, labels: {openshift.io/cluster-monitoring: "true"}}
---
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata: {name: openshift-gitops-operator, namespace: openshift-gitops-operator}
spec: {upgradeStrategy: Default}
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata: {name: openshift-gitops-operator, namespace: openshift-gitops-operator}
spec: {channel: latest, name: openshift-gitops-operator, source: redhat-operators,
       sourceNamespace: openshift-marketplace, installPlanApproval: Automatic}
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata: {name: odf-multicluster-orchestrator, namespace: openshift-operators}
spec: {channel: stable-4.21, name: odf-multicluster-orchestrator, source: redhat-operators,
       sourceNamespace: openshift-marketplace, installPlanApproval: Automatic}
EOF

KUBECONFIG=$KC_HUB oc get csv -A | grep -E "gitops|multicluster-orchestrator|odr-hub"   # all Succeeded
```

Both operators reached `Succeeded` in about five minutes.
<!-- ev: run-summary -->

The runbook says the **OpenShift DR Cluster Operator** (`odr-cluster-operator`) installs itself on each managed cluster once the first `DRPolicy` exists. A hand-applied `Subscription` pointed at `redhat-operators` did not reconcile; installing the operator from the OperatorHub UI on each managed cluster worked. If `oc get csv,pod -n openshift-dr-system` on a managed cluster shows nothing after the DR policy has validated, the operator has not landed.
<!-- ev: dr-cluster-operator-operatorhub -->

## Step 2: Prepare ODF on both managed clusters

Make three changes on **each** managed cluster. Run each block twice, once per kubeconfig, and check the context each time.

### Turn on NooBaa

Regional DR keeps its metadata in NooBaa buckets on each cluster. If a cluster runs ODF with `ignoreNoobaa: true`, as the production cluster in this series did, turn NooBaa on through IBM's `OcsCluster`, and change only that field:

```bash
KUBECONFIG=$KC_PROD oc patch ocscluster ocscluster-auto --type merge -p '{"spec":{"ignoreNoobaa":false}}'
KUBECONFIG=$KC_PROD oc get noobaa -n openshift-storage       # wait for Ready
```

### Export ODF across the cluster set

This is IBM's step 7. It lets each cluster's ODF find the other's through Submariner's service discovery:

```bash
C=<your-cluster> KC=$KC_PROD      # then repeat with C=<your-dr-cluster> KC=$KC_DR

KUBECONFIG=$KC oc patch storagecluster -n openshift-storage ocs-storagecluster --type merge \
  -p "{\"spec\":{\"network\":{\"multiClusterService\":{\"clusterID\":\"$C\",\"enabled\":true}}}}"

KUBECONFIG=$KC oc apply -f - <<'EOF'
apiVersion: multicluster.x-k8s.io/v1alpha1
kind: ServiceExport
metadata: {name: ocs-provider-server, namespace: openshift-storage}
EOF

KUBECONFIG=$KC oc annotate storagecluster ocs-storagecluster -n openshift-storage --overwrite \
  ocs.openshift.io/api-server-exported-address=$C.ocs-provider-server.openshift-storage.svc.clusterset.local:50051

KUBECONFIG=$KC oc get serviceexport -n openshift-storage     # the OSDs, mons and ocs-provider-server
```

IBM's Regional DR runbook is written for standard OpenShift clusters, where the administrator installs ODF by hand. On a ROVS cluster, IBM's ODF add-on installs and manages ODF.

!!! danger "After this step, never uninstall Submariner -- it takes Ceph down on both clusters"
    The `multiClusterService` patch does more than export services. **Rook moves every Ceph monitor to its Globalnet address**: `rook-ceph-mon-endpoints` changed from service IPs to `242.0.x` on one cluster and `242.1.x` on the other. From then on, Globalnet carries each cluster's **own** storage traffic, not only DR's.

    After this step, Submariner is part of your storage, not a DR add-on you can remove. IBM's runbook does not warn about this.

Uninstalling Submariner removed those addresses. Ceph went `HEALTH_ERR` on both clusters, volumes hung, the pods on them stalled, and one worker went `NotReady`. Reinstalling Submariner with Globalnet on brought Ceph back to `HEALTH_OK` in about three minutes, because its `GlobalIngressIP` objects kept the same addresses.
<!-- ev: globalnet-uninstall -->

```bash
KUBECONFIG=$KC_PROD oc get cm -n openshift-storage rook-ceph-mon-endpoints -o jsonpath='{.data.data}'
# e=242.0.255.239:3300,f=242.0.255.238:3300,d=242.0.255.240:3300
```

## Step 3: Pair the clusters and create the DR policy

IBM's runbook does this in the console (**Data Services > Disaster recovery > Policies > Create DRPolicy**), which creates two objects. You can create them yourself on the hub: a `MirrorPeer`, which pairs the two clusters' storage, and a `DRPolicy`, which sets the replication interval.

<!-- ev: console-dr-pages -->
In the console of the hub, the page is under **Fleet Management > Data Services > Disaster recovery**. The **Policies** tab lists each policy with its status, its two clusters and its replication interval, and has the **Create DRPolicy** button.

![The Policies tab of the Disaster recovery page, in the Fleet Management perspective. One policy is listed: odf-dr-policy-5m, status Validated, clusters rovs-prod and rovs-dr, replication policy "async, interval: 5m", 1 connected application. A Create DRPolicy button sits at the top right.](images/81/dr-policies-tab.jpg)

```bash
KUBECONFIG=$KC_HUB oc apply -f - <<'EOF'
apiVersion: multicluster.odf.openshift.io/v1alpha1
kind: MirrorPeer
metadata: {name: mirrorpeer-dr}
spec:
  type: async
  manageS3: true
  schedulingIntervals: ["5m"]
  items:
  - clusterName: <your-cluster>
    storageClusterRef: {name: ocs-storagecluster, namespace: openshift-storage}
  - clusterName: <your-dr-cluster>
    storageClusterRef: {name: ocs-storagecluster, namespace: openshift-storage}
---
apiVersion: ramendr.openshift.io/v1alpha1
kind: DRPolicy
metadata: {name: odf-dr-policy-5m}
spec:
  drClusters: [<your-cluster>, <your-dr-cluster>]
  schedulingInterval: 5m
EOF
```

The `MirrorPeer` phase stayed at `ExchangingSecret` while everything under it worked, so success showed in the objects under it, not in the `MirrorPeer`.
<!-- ev: run-summary -->

```bash
# On each managed cluster: the storage peering, and mirroring on the block pool
KUBECONFIG=$KC_PROD oc get storageclusterpeer -n openshift-storage \
  -o jsonpath='{.items[0].status.state}{"\n"}'                                          # Peered
KUBECONFIG=$KC_PROD oc get cephblockpool -n openshift-storage ocs-storagecluster-cephblockpool \
  -o jsonpath='{.spec.mirroring.enabled}{"\n"}'                                          # true

# On the hub: the DR clusters and the policy
KUBECONFIG=$KC_HUB oc get drcluster -o jsonpath=\
'{range .items[*]}{.metadata.name} {.status.conditions[?(@.type=="Validated")].status}{"\n"}{end}'
KUBECONFIG=$KC_HUB oc get drpolicy odf-dr-policy-5m -o jsonpath=\
'{.status.conditions[?(@.type=="Validated")].reason}{"\n"}'                              # Succeeded
```

The storage peering reads `Peered`, mirroring on the block pool reads `true`, both DR clusters read validated, and the `DRPolicy` reason is `Succeeded`.

If one cluster's `StorageClusterPeer` stays in `Pending` after the other side is `Peered`, check its last attempt in the `ocs-operator` log. It had tried before the other side was ready, got `Cannot find a storage cluster peer that meets all criteria`, and did not retry. Touching it made it retry, and it peered at once:
<!-- ev: run-summary -->

```bash
KUBECONFIG=$KC_DR oc annotate storageclusterpeer -n openshift-storage PEER_NAME retry="$(date +%s)" --overwrite
```

## Step 4: Protect a VM

A VM you created with `oc apply` or the console is a discovered application: RHACM finds it, and you attach the DR policy to its namespace. These things have to be in place first.

### A disk made by a snapshot clone of a golden image could not be protected

A VM whose disk came from a `DataVolume` with `sourceRef` to the `fedora` `DataSource` got a snapshot clone (`cdi.kubevirt.io/cloneType: snapshot`). The DRPC stayed at `Protected=False`: "VolumeReplicationGroup ... is progressing on readying workload data". The `VolumeGroupReplication` had no state. The log of the Ceph CSI `csi-addons` container on the control-plane pod said `failed to create volume group ... failed to enable mirroring on image ... parent image ... is not enabled for mirroring`, every few minutes. CDI had also replaced the `app` label on the volume claim, so the claim had to be labelled by hand to be selected at all. A second VM, with its disk imported from a registry (`source.registry`, 10 GiB, `Block`), kept the label and was protected within two minutes of the DRPC.
<!-- ev: golden-clone-unprotectable -->

Deleting the stuck test needed the finalizers on the DRPC, the `VolumeReplicationGroup`, the `VolumeGroupReplication` and the volume claim removed by hand, then the volume's reclaim policy set to `Delete` so that the Ceph image went too. That skips Ramen's own clean-up.
<!-- ev: golden-clone-unprotectable -->

### Install OADP on both managed clusters

Ramen saves each VM's definition -- not only its disk -- through Velero, and restores it on the other side. It looks for Velero in `openshift-adp`. On a cluster with no OADP yet, install it with no backup location of its own; Ramen creates its own:

```bash
KUBECONFIG=$KC_DR oc apply -f - <<'YAML'
apiVersion: v1
kind: Namespace
metadata: {name: openshift-adp}
---
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata: {name: oadp, namespace: openshift-adp}
spec: {targetNamespaces: [openshift-adp]}
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata: {name: redhat-oadp-operator, namespace: openshift-adp}
spec: {channel: stable, name: redhat-oadp-operator, source: redhat-operators,
       sourceNamespace: openshift-marketplace, installPlanApproval: Automatic}
YAML

KUBECONFIG=$KC_DR oc apply -f - <<'YAML'
apiVersion: oadp.openshift.io/v1alpha1
kind: DataProtectionApplication
metadata: {name: velero, namespace: openshift-adp}
spec:
  backupImages: false                 # required with noDefaultBackupLocation
  configuration:
    velero:
      defaultPlugins: [openshift, csi, aws, kubevirt]
      noDefaultBackupLocation: true   # Ramen creates its own locations
YAML
```

A cluster that already ran OADP for [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md), with its own default backup location, kept it, and protection still worked.
<!-- ev: run-summary -->

### Restart Ramen's cluster operator on both clusters

Ramen sees Velero after a restart of its cluster operator. Delete the pod; OLM reverts a `rollout restart`:

```bash
for kc in $KC_PROD $KC_DR; do
  KUBECONFIG=$kc oc delete pod -n openshift-dr-system -l app=ramen-dr-cluster
done
```

### Create a one-disk VM with an imported disk

Red Hat says that Regional-DR applications must be resilient to small variances between VM disks, and that single-disk VMs prevent them (see [Multi-disk VMs](#multi-disk-vms)). The test VM has one disk. A disk cloned from a `DataSource` does not mirror until it is flattened, so the test VM's disk was imported from a container image. Label the VM and its disk template with a common label; Ramen selects by it:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: dr-vm-1
  namespace: dr-test
  labels: {app: dr-test}
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: dr-vm-1-root
      labels: {app: dr-test}
    spec:
      source:
        registry: {url: "docker://quay.io/containerdisks/centos-stream:9"}
      storage:
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
        resources: {requests: {storage: 20Gi}}
  template:
    metadata:
      labels: {app: dr-test}
    spec:
      domain:
        cpu: {cores: 1}
        memory: {guest: 2Gi}
        devices:
          disks:
          - {name: root, disk: {bus: virtio}}
          - {name: cloudinit, disk: {bus: virtio}}
      volumes:
      - {name: root, dataVolume: {name: dr-vm-1-root}}
      - name: cloudinit
        cloudInitNoCloud:
          userData: |
            #cloud-config
            user: cloud-user
            ssh_authorized_keys: ["ssh-ed25519 AAAA... your key"]
```

An imported disk kept the label: the PVC carried `app=dr-test`. A disk cloned from a boot source lost the label, because CDI relabels clones. A disk without the label is not protected, so add it back if it is missing. The `APP` column must read `dr-test`:

```bash
KUBECONFIG=$KC_PROD oc get pvc -n dr-test -L app            # APP column must read dr-test
```

The VM must be `Running` before you protect it (Red Hat's 4.21 requirement).

### Create the Placement and the DRPC

Create three objects on the hub, in `openshift-dr-ops`. The `Placement` must carry the `experimental-scheduling-disable` annotation **from the moment it is created**. Without it, RHACM schedules its own placement decision, and Ramen rejects it with `multiple placements found`.

```bash
KUBECONFIG=$KC_HUB oc apply -f - <<'YAML'
apiVersion: cluster.open-cluster-management.io/v1beta2
kind: ManagedClusterSetBinding
metadata: {name: dr-clusterset, namespace: openshift-dr-ops}
spec: {clusterSet: dr-clusterset}
---
apiVersion: cluster.open-cluster-management.io/v1beta1
kind: Placement
metadata:
  name: dr-test-placement
  namespace: openshift-dr-ops
  annotations:
    cluster.open-cluster-management.io/experimental-scheduling-disable: "true"
spec:
  clusterSets: [dr-clusterset]
  predicates:
  - requiredClusterSelector:
      claimSelector:
        matchExpressions: [{key: name, operator: In, values: [<your-cluster>]}]
---
apiVersion: ramendr.openshift.io/v1alpha1
kind: DRPlacementControl
metadata: {name: dr-test, namespace: openshift-dr-ops}
spec:
  preferredCluster: <your-cluster>
  drPolicyRef: {name: odf-dr-policy-5m}
  placementRef: {kind: Placement, name: dr-test-placement, namespace: openshift-dr-ops}
  protectedNamespaces: [dr-test]
  pvcSelector:
    matchExpressions: [{key: app, operator: In, values: [dr-test]}]
  kubeObjectProtection:
    captureInterval: 5m
    kubeObjectSelector:
      matchExpressions: [{key: app, operator: In, values: [dr-test]}]
YAML
```

The `DRPlacementControl` (DRPC) is the object you drive failover through. About 75 seconds after it was created, it reached `Protected`:
<!-- ev: run-summary -->

```bash
KUBECONFIG=$KC_HUB oc get drpc dr-test -n openshift-dr-ops -o jsonpath=\
'{.status.phase} {.status.conditions[?(@.type=="Protected")].status} sync={.status.lastGroupSyncTime}{"\n"}'
# Deployed True sync=2026-09-24T12:05:05Z

KUBECONFIG=$KC_PROD oc get volumegroupreplication -n dr-test     # state: primary
```

The disk replicates through a `VolumeGroupReplication` -- grouped RBD mirroring -- not VolSync.

## Step 5: Check that replication works

The console shows the protected VM too. On the **Protected applications** tab, the `DRPlacementControl` appears with its DR status, its policy and the cluster it runs on.

![The Protected applications tab of the Disaster recovery page. One entry is listed: the DRPC named dr-test, DR status "healthy", policy odf-dr-policy-5m, cluster rovs-prod. An Enroll application button sits above the table.](images/81/dr-protected-applications.jpg)

Three checks. On the hub, the policy reconciled:

```bash
# On the HUB: the policy reconciled
oc get drpolicy DRPOLICY_NAME -o jsonpath='{.status.conditions[].reason}{"\n"}'
# Succeeded

oc get drclusters
# managed-cluster1   4m42s
# managed-cluster2   4m42s
```

On each managed cluster, the DR cluster operator landed:

```bash
# On EACH MANAGED CLUSTER: the DR cluster operator landed
oc get csv,pod -n openshift-dr-system
# odr-cluster-operator.v...    Openshift DR Cluster Operator   Succeeded
# volsync-product.v...         VolSync                         Succeeded
# pod/ramen-dr-cluster-operator-...   2/2   Running
```

On each managed cluster, mirroring is healthy:

```bash
# On EACH MANAGED CLUSTER: mirroring is healthy -- this is the one to alert on
oc get cephblockpool ocs-storagecluster-cephblockpool -n openshift-storage \
  -o jsonpath='{.status.mirroringStatus.summary}{"\n"}'
# {"daemon_health":"OK","health":"OK","image_health":"OK","states":{}}
```

On a ROVS cluster with no DR configured, `spec.mirroring.enabled` was unset and this field was empty.
<!-- ev: storage-failure-domain -->

The mirroring summary is the health of the replication that your RPO depends on.

## Which ODF version brings what

Regional DR for OpenShift Virtualization workloads arrived in ODF 4.16. From Red Hat's release notes:

| ODF version | What arrived |
|---|---|
| **4.16** | Regional DR **for OpenShift Virtualization workloads**; DR for **discovered applications**, including console support and multi-namespace applications |
| **Pre-4.16** | Metro-DR and Regional-DR were already GA. |
| **4.19** | Per-VM failover as **Technology Preview** |
| **4.20** | *"You can now perform failover and failback operations on individual VMs within a namespace"*; recipes with exec hooks in DR workloads |

Table: ODF versions and the Regional DR features they added

A ROVS cluster ships ODF 4.21, so all of these are in range.
<!-- ev: odf-version-on-rovs -->

## Workload shapes

Regional DR supports four workload shapes, and VMs appear in all of them:

| Workload type | What it means |
|---|---|
| **Subscription-based** | Deployed by ACM from GitHub, a Helm repo, or object storage |
| **ApplicationSet-based** | Deployed from Git by OpenShift GitOps, in either the Argo CD push or pull model |
| **Discovered applications** | Pre-deployed on a managed cluster **without** ACM -- ACM discovers it and you can still apply a DR policy |
| **Applications that include VM deployments** | A VM-based application deployed onto a managed cluster **from the ACM console**. May be subscription-based, ApplicationSet-based or discovered. Start, stop, pause and delete VM operations are available from the ACM console for these |

Table: Workload shapes that Regional DR supports

A VM you created with `oc apply` or from the OpenShift console is a discovered application, so you do not have to rebuild your estate under GitOps to protect it.

### A discovered VM needs every object labelled by hand

Red Hat: *"Because automatic labeling is not currently available, the application owner must manually label the components of the VM application... After creating the VM, apply a common label to the following resources associated with the VM: `VirtualMachine`, `DataVolume`, `PersistentVolumeClaim`, `Service`, `Route`, `Secret` and `ConfigMap`. If the VM uses an instance type or preference, you must also label the `ControllerRevision` copy of these objects... Do not label virtual machine instances (VMIs) or pods."* And: *"You must apply the common label to everything in the namespace that you want to protect."* ([Virtualization backup and restore](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/backup-and-restore))

A missed `Secret` or `ConfigMap` fails silently: you find out at failover.

### Two of the four shapes are driven from Git

OpenShift GitOps is required on the hub for ODF 4.21. OpenShift GitOps is entitled under OVE for VMs, one of the three asterisked rows discussed in [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md#the-ove-licence-boundary-read-this-before-you-build). When `VirtualMachine` manifests are managed from Git, the VM definitions are already reproducible in the second region, and only the disk data has to replicate.

The DR policy has an advanced option, **Enable disaster recovery support for restored and cloned PersistentVolumeClaims**. Red Hat cautions that it should only be used with discovered applications and environments where cloned or restored RBD volumes are actively supported ([Configuring ODF disaster recovery](https://docs.redhat.com/en/documentation/red_hat_openshift_data_foundation/4.21/html/configuring_openshift_data_foundation_disaster_recovery_for_openshift_workloads/index)).

## Things to know about VM protection

### Multi-disk VMs

Regional-DR is the only shape available here. Red Hat: *"Regional-DR uses RBD snapshots to replicate data asynchronously. Currently, your applications must be resilient to small variances between VM disks. You can prevent these variances by using single disk VMs."* Metro-DR, by contrast, states *"Multiple disk VMs are supported."* Separate OS and data disks are the normal habit in VMware, so this affects a VMware audience directly. Red Hat also recommends the **import** population method over cloning, and says a VM built from a cloned PVC needs a `VolumeReplicationClass` with **image flattening** ([Virtualization backup and restore](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/backup-and-restore)).

### Protection is per namespace by default

Red Hat documents this as a known issue in 4.20 and 4.21: *"The namespaces that host multiple disaster recovery (DR) protected workloads protect all the persistent volume claims (PVCs) within the namespace."* If you put twenty VMs in one namespace and protect one of them, you have protected all twenty, and you will fail over all twenty.

Per-VM granularity is a separate, newer capability. Red Hat's ODF 4.20 release notes record: *"You can now perform failover and failback operations on individual VMs within a namespace."* It arrived as Technology Preview in 4.19.

### A VM must be Running before you protect it

Red Hat's 4.21 requirements state that VMs must have successfully transitioned to the **Running** state before you trigger DR protection, failover or relocate. Enrolling a VM while it is still Provisioning, Scheduling, CreatingDataVolume or Starting risks protecting temporary volumes rather than the real disk.

### VMs migrated with MTV need cleaning up first

Before protecting a migrated VM, all MTV migration plans must be archived and residual migration resources removed. See [37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md).

### The console has gaps on the Virtual machines page

Red Hat's 4.21 known issues record that, for discovered applications listed on the **Virtual machines** page, the **Remove DR** option is not available and **DR Status** is not displayed. Protection can still be managed from the application view.

### A disk cloned from a DataSource does not mirror until it is flattened

This is how [39 -- Build a golden image on ROVS and publish it as a DataSource](39-golden-images-and-datasources.md) and [37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md) create VMs: a `DataVolume` with `sourceRef: {kind: DataSource, name: ..., namespace: openshift-virtualization-os-images}`. That creates an RBD clone with a parent-snapshot dependency, and **RBD mirroring cannot be enabled on a clone until it is flattened**. The StorageClass carried `flattenMode: force`, which is documented to flatten clones automatically during the `EnableVolumeReplication` operation. It did not take effect, and `VolumeReplication` objects stayed unhealthy until each image was flattened by hand from the `rook-ceph-tools` toolbox pod:
<!-- ev: flattenmode-force-no-effect -->

```bash
oc get pvc -n <namespace> -l app=<label> -o json \
  | jq -r '.items[].spec.volumeName' \
  | while read pv; do
      oc get pv "$pv" -o jsonpath='{.spec.csi.volumeAttributes.imageName}{"\n"}'
    done \
  | while read image; do
      oc exec -n openshift-storage deploy/rook-ceph-tools -- \
        rbd flatten --rbd-concurrent-management-ops 2 \
        ocs-storagecluster-cephblockpool/"$image"
    done
```

ROVS did not run the tools pod by default, and at default settings it ran out of memory during a flatten. The section "Test failover: there is no built-in mode, but you can build one from the replica" in Part 4, [82 -- Fail over and relocate a ROVS VM with Regional DR](82-regional-dr-fail-over-and-relocate.md#test-failover-there-is-no-built-in-mode-but-you-can-build-one-from-the-replica), shows how to turn it on. That is also why the loop sets two parallel operations.
<!-- ev: test-failover-copy -->

If `oc get volumereplication -n <namespace>` shows a PVC that is not `Primary` and healthy after you create a DR policy, its image may still be a clone.

## The storage class

The ROVS **virt default** VM storage class -- the one annotated `storageclass.kubevirt.io/is-default-virt-class`, which is not the cluster default -- is `ocs-storagecluster-ceph-rbd-virtualization`. VM disks on it are **RWX with `volumeMode: Block`**, which is what makes them live migratable ([41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md)).

RWX RBD virtualization storage mirrors on the default class. Red Hat's ODF 4.20 bug fixes record a fix for workloads *"relying on `ocs-storagecluster-ceph-rbd` and `ocs-storagecluster-ceph-rbd-virtualization` storage classes"* whose DR resources were misconfigured on upgrade, which only makes sense if the virtualization class is a DR-protected class. <!-- ev: default-virt-class-no-mirroring -->

On the lab production and DR clusters, a VM on the default class was protected, and no second storage class was needed. The default class has no `mirroring` parameter and no `replication.storage.openshift.io/replication-secret-name` parameter, and no class with `mirror` in its name exists on either cluster. It carries three labels, `ramendr.openshift.io/storageid` (a different value on each cluster), `ramendr.openshift.io/replicationid` and `ramendr.openshift.io/groupreplicationid`. The protected VM's disks are `ReadWriteMany` with `volumeMode: Block` on this class, the `VolumeReplication` reads `Primary`, and the DRPC reads `Protected`. <!-- ev: default-virt-class-protected -->

Mirroring requires the RBD image features `exclusive-lock`, `object-map` and `fast-diff`, which both the shipped and the hand-built classes set.

### Live migration under active mirroring

In the rendered text of Red Hat's ODF 4.21 *Configuring disaster recovery for OpenShift workloads* guide, the Regional-DR chapter does not mention live migration. Its two VM-specific sections cover garbage collection and granular per-VM protection. The only VM-migration content on the page is about the Migration Toolkit for Virtualization, bringing VMs *in* before DR protection is applied, which is a different operation. The 4.21 release notes add nothing on it either. That is an absence, not a prohibition.
<!-- ev: live-migration-not-documented -->

### The storagecluster patches and the ODF add-on

The `multiClusterService` patch, the `ocs-provider-server` ServiceExport and the `api-server-exported-address` annotation in Step 2 are made by hand on the `storagecluster` object. On a ROVS cluster, IBM's ODF add-on installs and manages ODF.

## Where these come from

- IBM's ODF Regional DR set for Red Hat OpenShift on IBM Cloud: [setup](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_roks) and [verify](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_verify).
- IBM: [ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads).
- Red Hat: [Configuring ODF disaster recovery for OpenShift workloads](https://docs.redhat.com/en/documentation/red_hat_openshift_data_foundation/4.21/html/configuring_openshift_data_foundation_disaster_recovery_for_openshift_workloads/index), version 4.21.
- Red Hat: [Virtualization backup and restore](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/backup-and-restore), OpenShift 4.21.
- Red Hat: [Installing and upgrading Red Hat Advanced Cluster Management](https://docs.redhat.com/en/documentation/red_hat_advanced_cluster_management_for_kubernetes/2.16/html-single/install/index), version 2.16.

## Next steps

- Part 4, [82 -- Fail over and relocate a ROVS VM with Regional DR](82-regional-dr-fail-over-and-relocate.md): fail over the protected VM to the DR cluster, relocate it back, and test a DR copy.
- [83 -- Running Regional DR on ROVS: known problems and their fixes](83-regional-dr-operations.md): known problems and their fixes.
