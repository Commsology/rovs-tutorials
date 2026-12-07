# Check the nodes and operators of a ROVS cluster
<!-- evidence: executed cluster=rovs-prod date=2026-09-18 -->
<!-- style: v1 -->

Log in to a ROVS cluster with the console and oc, then check its nodes, cluster operators and the three operators that the add-on installs.

By the end of this tutorial you can check node status, confirm the cluster operators and the pre-installed operators are running, and open the OpenShift console. The commands only read.
<!-- ev: oc-output-captured -->
<!-- ev: split-into-two-pages -->

If you do not have a cluster yet, start with [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md) and come back here.

![Diagram: oc and the console on your workstation reach the OpenShift control plane in IBM's account. The cluster has bare metal worker nodes and three operators installed by the add-on.](images/02/cluster-readiness.drawio.svg)

[Download the diagram](images/02/cluster-readiness.drawio.svg) to edit it in draw.io.

Bold labels are the parts of the ROVS cluster this tutorial checks. The numbers match the steps named in each item.

1. The OpenShift control plane runs in IBM's account. You reach it with `oc login` and cannot list it as a node (Steps 2 to 4).
2. The worker nodes are bare metal servers running RHCOS (Step 3).
3. `kubevirt-hyperconverged-operator` manages OpenShift Virtualization (Step 5).
4. `kubernetes-nmstate-operator` manages host network configuration (Step 5).
5. `node-maintenance-operator` drains and evacuates a node before maintenance (Step 5).

## Terms used in this tutorial

- **ROVS**: the abbreviation for OpenShift Virtualization Service. A ROVS cluster is the kind of cluster this tutorial explores.
- **ROKS**: the cluster type on which IBM runs the masters and you get workers.
- **Control plane**: the OpenShift API server, etcd and controllers. On ROKS and ROVS it runs in IBM's account.
- **Cluster Operator**: one of the components that make up the OpenShift platform. Each manages a specific subsystem.
- **Add-on**: the `openshift-virtualization` add-on, which installs and manages three operators on a ROVS cluster.
- **MTV**: Migration Toolkit for Virtualization, which you need if you are moving VMs off vSphere.

## Before you begin

Have the following:

- A ROVS cluster provisioned in IBM Cloud, in state **Normal** with master status **Ready**.
- The `oc` CLI installed on your workstation. You can download it from the OpenShift console or install via `brew install openshift-cli` on macOS.
- Access credentials for your cluster (provided during provisioning or via IBM Cloud IAM).

## Step 1: Open the OpenShift console

1. Navigate to your IBM Cloud dashboard at `cloud.ibm.com`.
2. Go to **Infrastructure** > **OpenShift virtualization** and select your cluster.

    ![The IBM Cloud console's "OpenShift Virtualization clusters" page, reached from Infrastructure > OpenShift virtualization in the left navigation. Three clusters are listed, all Normal, all in Frankfurt with 3 workers: the lab production and DR clusters at version 4.21.35_1537 and a shared ROVS test cluster at 4.22.16_1526. A Create cluster button sits above the table.](images/02/ibm-cloud-rovs-cluster-list.jpg)

3. Click **OpenShift web console** to open the console in a new tab.

A ROVS cluster does not appear under **OpenShift** > **Clusters**. The Containers **Clusters** page showed no clusters at all while `ibmcloud ks clusters` listed them, and the resource list did not find them by name either. **Infrastructure** > **OpenShift virtualization** is the only place they appear.
<!-- ev: cluster-list-location -->

The OpenShift console is your GUI management interface. Roughly equivalent to the vSphere Client (an approximate mapping for orientation, not an IBM statement).

The landing page is **Overview**, and on ROVS it carries several facts you cannot get anywhere else in one place:

![The OpenShift console Overview page. The Details card gives the Cluster API address, the Cluster ID, Infrastructure provider "IBMCloud", OpenShift version 4.21.35 and Update channel "Not available". The Status card shows Cluster, Dynamic Plugins, Operators, Storage and OpenShift Virtualization green, with Insights "Issues pending", above a list of alerts. The left menu, under Core platform, runs from Home to Administration and includes Virtualization and Migration for Virtualization.](images/02/cluster-overview.jpg)

On a self-managed cluster, **Update channel** names the update stream you chose. On ROVS it reads **Not available**, because IBM owns the upgrade path. You do not pick a channel. See [05 -- Understand what the virtualization add-on does on ROVS](05-the-virtualization-addon.md) for what that means for the add-on.

### Perspectives: Core platform and Virtualization

Older material tells you to switch to the **Administrator** perspective. On OpenShift 4.21 that perspective does not exist. The switcher in the top-left offered two entries:

![The console's perspective switcher open in the top-left corner, showing exactly two options: "Core platform" and "Virtualization".](images/02/perspective-switcher.jpg)

- **Core platform** -- nodes, storage, networking, operators, users. Everything this tutorial covers outside the Virtualization pages.
- **Virtualization** -- the VM-centric views. [05 -- Understand what the virtualization add-on does on ROVS](05-the-virtualization-addon.md) onwards lives here.

A cluster administrator sees both. The **Core platform** menu also has a **Virtualization** section, so the VM pages are reachable from either perspective.
<!-- ev: perspectives -->

### Console areas compared with the vSphere Client

The console layout maps to vCenter concepts roughly as follows. This is an approximate mapping for orientation, not an IBM statement.

| vSphere Client Area | OpenShift Console Equivalent |
|---|---|
| Hosts & Clusters view | **Compute > Nodes** |
| VMs & Templates view | **Virtualization > VirtualMachines** |
| Datastores view | **Storage > PersistentVolumeClaims** |
| Networking view | **Networking > Services / Routes** |
| Tasks & Events | **Home > Events** |
| Monitoring / Alarms | **Observe > Dashboards / Alerting** |
| Administration / Permissions | **User Management > RoleBindings** |

Table: Console areas and the vSphere Client areas they roughly match
<!-- ev: console-click-through -->

## Step 2: Log in with the oc CLI

To use the CLI, you need a login token from the console:

1. In the OpenShift console, click your username in the top-right corner.
2. Select **Copy login command**.
3. Click **Display Token**.
4. Copy the `oc login` command and paste it into your terminal.

```bash
# The command will look like this:
oc login --token=sha256~xxxxxxxxxxxx --server=https://c100-e.us-south.containers.cloud.ibm.com:port

# Verify you are logged in
oc whoami

# Check which project/namespace you are in
oc project
```

Roughly equivalent to `Connect-VIServer -Server vcenter.example.com` in PowerCLI (an approximate mapping for orientation, not an IBM statement). The token-based login is similar to SSO authentication (an approximate mapping for orientation, not an IBM statement).

## Step 3: Check node status

Check first that all nodes are healthy.

```bash
# List all nodes with extra detail
oc get nodes -o wide
```

Every node you see here is a bare metal server running Red Hat Enterprise Linux CoreOS. That is fixed on ROVS -- there are no VSI workers and no RHEL workers.

The console shows the same thing under **Compute** > **Nodes**, and makes the flavour explicit:

![The console's Nodes list on the lab production cluster. Three nodes, all Ready, all with the role "worker" and the instance type mx3d.metal.64x512. No control-plane node appears. Memory reads 503.6 GiB per node and CPU 64 cores per node.](images/02/nodes-list.jpg)

### Every node in the list is a worker

`oc get nodes` on a ROVS cluster returns workers only. The OpenShift control plane runs in IBM's account and is not a node object you can list. Output from a ROVS cluster (offering `openshift-vs`):

```
$ oc get nodes
NAME                                                     STATUS   ROLES    AGE   VERSION
kube-<cluster-id>-rovstest-rovspoo-00000167   Ready    worker   39d   v1.34.9
kube-<cluster-id>-rovstest-rovspoo-000002a1   Ready    worker   39d   v1.34.9
kube-<cluster-id>-rovstest-rovspoo-0000039f   Ready    worker   39d   v1.34.9
```

So this is not a compact or single-node topology, where masters and workers share hardware. It is the ordinary ROKS split: IBM runs the masters, you get workers. Their health is reported separately as **Master status** in the IBM Cloud console and by `ibmcloud ks cluster get`, never through `oc get nodes`.

The nodes do carry a second role label that has nothing to do with the OpenShift control plane:

```
node-role.kubernetes.io/worker
node-role.kubevirt.io/control-plane
```

`node-role.kubevirt.io/control-plane` marks a node as eligible to run KubeVirt's own controllers. Do not read it as an OpenShift master.

Read the roles off your own cluster anyway -- it costs one command and it survives IBM changing the layout:

```bash
oc get nodes -o wide
```

### Node roles

Where a VMware equivalent is given, it is an approximate mapping for orientation, not an IBM statement.

| Role | Description | VMware Equivalent |
|---|---|---|
| **worker** | Runs your workloads (VMs, containers). On ROVS these are your bare metal servers, and they are the only nodes `oc get nodes` returns. | ESXi hosts |
| **control-plane,master** | Runs the OpenShift/Kubernetes control plane (API server, etcd, controllers). On ROKS and ROVS this is IBM-managed and **does not appear as a node**. Check it with `ibmcloud ks cluster get` or the console's Master status. | vCenter Server services |
| **kubevirt.io/control-plane** | Marks a worker as eligible to run KubeVirt's controllers. Present on every worker on a ROVS cluster. Not an OpenShift master. | No equivalent |

Table: Node roles on a ROVS cluster

Key things to verify:

- **STATUS** is `Ready` for every healthy node. A `NotReady` node is like a disconnected ESXi host (an approximate mapping for orientation, not an IBM statement).
- **ROLES** -- whichever nodes carry the `worker` role are where your VMs will run.
- **VERSION** and **OS-IMAGE** -- every node runs Red Hat Enterprise Linux CoreOS.
- **AGE** -- tells you how long the node has been in the cluster.

### Check master health from the IBM Cloud side

Master health is not reported by `oc get nodes`. Check it from the IBM Cloud side:

```bash
ibmcloud ks cluster get --cluster CLUSTER_NAME
```

The master health is in a separate block at the end of the output, not next to the cluster's own `State:`. Output:

```
State:      normal
Status:     All Workers Normal
...
Master
Status:     Ready (1 month ago)
State:      deployed
Health:     normal
Version:    4.21.27_1527_openshift
Location:   Frankfurt
```

There are two fields called `Status` and two called `State`. The ones that report the control plane are the four lines under `Master`. The master's `Version` (`4.21.27_1527_openshift`) carries an IBM build suffix that `oc get clusterversion` does not show.

To look at one worker in detail:

```bash
# Get detailed information about a specific worker node
oc describe node <node-name>

# Check node capacity and allocatable resources (like ESXi host resource summary)
oc describe node <node-name> | grep -A 10 "Capacity:\|Allocatable:"
```

## Step 4: Check cluster health

### Cluster version

```bash
# Check the overall cluster version and update status
oc get clusterversion
```

Output:

```
NAME      VERSION   AVAILABLE   PROGRESSING   SINCE   STATUS
version   4.21.27   True        False         36d     Cluster version is 4.21.27
```

This shows your OpenShift version and whether any updates are in progress. It is the equivalent of checking your vCenter and ESXi versions (an approximate mapping for orientation, not an IBM statement).

!!! warning "ROVS requires 4.21 or later"
    OpenShift Virtualization Service has a version floor of **4.21**. If `oc get clusterversion` reports a version lower than that, you are not looking at a ROVS cluster.

### Cluster Operators

Cluster Operators are the components that make up the OpenShift platform. Each manages a specific subsystem.

```bash
# List all cluster operators and their status
oc get co
```

This is the full list of cluster operators on a ROVS cluster, not an extract:

```
NAME                                       VERSION   AVAILABLE   PROGRESSING   DEGRADED   SINCE   MESSAGE
console                                    4.21.27   True        False         False      39d
csi-snapshot-controller                    4.21.27   True        False         False      36d
dns                                        4.21.27   True        False         False      39d
image-registry                             4.21.27   True        False         False      39d
ingress                                    4.21.27   True        False         False      39d
insights                                   4.21.27   True        False         False      39d
kube-apiserver                             4.21.27   True        False         False      39d
kube-controller-manager                    4.21.27   True        False         False      39d
kube-scheduler                             4.21.27   True        False         False      39d
kube-storage-version-migrator              4.21.27   True        False         False      39d
monitoring                                 4.21.27   True        False         False      39d
network                                    4.21.27   True        False         False      39d
node-tuning                                4.21.27   True        False         False      39d
openshift-apiserver                        4.21.27   True        False         False      39d
openshift-controller-manager               4.21.27   True        False         False      39d
openshift-samples                          4.21.27   True        False         False      39d
operator-lifecycle-manager                 4.21.27   True        False         False      39d
operator-lifecycle-manager-catalog         4.21.27   True        False         False      39d
operator-lifecycle-manager-packageserver   4.21.27   True        False         False      39d
service-ca                                 4.21.27   True        False         False      39d
storage                                    4.21.27   True        False         False      39d
```

### There is no `authentication` cluster operator on ROVS

`oc get co authentication` returned `NotFound`. On a self-managed cluster the authentication operator manages the OAuth server. On ROKS and ROVS that runs in IBM's account, so it is not a `ClusterOperator` you can see. Do not treat its absence as a fault, and do not write a health check that requires it. `machine-api`, `machine-config` and `etcd` are absent for the same reason -- the `oc get co` output in this step is the full set, not a subset.
<!-- ev: no-authentication-operator -->

What to look for:

- **AVAILABLE** is `True` for every healthy operator.
- **PROGRESSING** is `True` during updates -- this is normal during a rolling upgrade.
- **DEGRADED** is `False` for every healthy operator. A `True` value here is like a red alarm in vCenter (an approximate mapping for orientation, not an IBM statement) and requires investigation.

To get details on a degraded operator:

```bash
# Get details on a degraded operator
oc describe co <operator-name>
```

## Step 5: Review the installed operators

A ROVS cluster arrives with the virtualisation stack already installed. The `openshift-virtualization` add-on installs and manages exactly three operators. Verify they are all present and healthy.

```bash
# List all installed operators (ClusterServiceVersions)
oc get csv -A
```

The three add-on-managed operators are:

| Operator | Namespace | What It Manages |
|---|---|---|
| **kubevirt-hyperconverged-operator** | `openshift-cnv` | OpenShift Virtualization (KubeVirt, CDI, networking) |
| **kubernetes-nmstate-operator** | `openshift-nmstate` | NMState -- host network configuration. On ROVS the OVS bridge and bridge mapping it manages are **already created for you**. |
| **node-maintenance-operator** | `openshift-operators` | Node maintenance for VM workloads -- draining and evacuating a node before you work on it. The equivalent of ESXi maintenance mode (an approximate mapping for orientation, not an IBM statement). |

Table: The three operators the add-on manages

Verify each shows `Succeeded` in the PHASE column.

### `oc get csv -A` is longer than you expect

An operator installed in `AllNamespaces` mode has its CSV copied into every namespace, so `oc get csv -n <anything>` lists it. In the output, Node Maintenance showed up in `default`, `ibm-cert-store`, `openshift-cnv`, `openshift-nmstate` and `openshift-mtv` alike. Read the `NAMESPACE` column as "where OLM projected a copy", not "where the operator was installed". For that, use `oc get sub -A`, which lists one row per real subscription.
<!-- ev: csv-copies -->

```bash
# The three add-on-managed operators
oc get csv -n openshift-cnv
oc get csv -n openshift-nmstate
oc get csv -n openshift-operators

# Check the HyperConverged custom resource (the "master switch" for OpenShift Virt)
oc get hyperconverged -n openshift-cnv

# Verify virt-controller, virt-handler, and virt-api are running
oc get pods -n openshift-cnv -l kubevirt.io
```

Alongside those three, IBM runs a parent "meta" operator that reconciles them:

```bash
# The IBM parent operator and its custom resource
oc get all -n ibm-openshift-virt-operator
oc get ibmopenshiftvirtualizations.openshiftvirt.ibm.io -n ibm-openshift-virt-operator

# The mirrored operator catalogue the add-on installs from
oc get catalogsource custom-redhat-operators-openshiftvirt -n openshift-marketplace
```

Depending on the storage option you chose when the cluster was ordered, you will also see an ODF operator in `openshift-storage`. ODF is not one of the three add-on-managed operators -- it is a separate, create-time integration.

### MTV is not part of the add-on

If you are moving VMs off vSphere, you will need MTV, and it is not installed by ROVS. On a freshly ordered cluster `oc get csv -n openshift-mtv` returns nothing and the `openshift-mtv` namespace does not exist. That is correct behaviour, not a broken cluster.

Installing MTV yourself is not blocked -- only OpenShift Virtualization, NMState and Node Maintenance are blocked from OperatorHub. So the namespace being present is not a fault either: someone may have installed it by hand. On one cluster, `oc get csv -n openshift-mtv` returned an `mtv-operator` row in `Succeeded` from the stock `redhat-operators` catalogue. Check `oc get sub -n openshift-mtv` to see whose subscription it is before assuming the add-on put it there.
<!-- ev: mtv-namespace -->

To see the same picture from the console, go to **Ecosystem** > **Installed Operators**. You may need to select **Show default projects** before the `openshift-cnv` project appears.

For the full add-on model -- version binding, update behaviour, and why you cannot disable it -- see [05 -- Understand what the virtualization add-on does on ROVS](05-the-virtualization-addon.md).

## Where these come from

The commands in this page are the standard `oc` read commands. The OpenShift and ROVS concepts they show are sourced in [01 -- Learn OpenShift concepts for VMware admins on ROVS](01-openshift-basics-for-vmware-admins.md#where-these-come-from) and [30 -- Create your first VM on ROVS with the console and oc](30-your-first-vm.md#where-these-come-from).

## Next steps

Now that you have checked the nodes and operators:

- [02a -- Check storage, templates and health of a ROVS cluster](02a-check-storage-templates-and-health-of-a-rovs-cluster.md) -- the second half of the tour: the Virtualization console, storage, templates and the quick health check.
