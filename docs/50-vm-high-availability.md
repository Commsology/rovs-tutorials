# Keep ROVS VMs running through node failure and maintenance
<!-- evidence: executed cluster=rovs-prod date=2026-10-19 -->
<!-- style: v1 danger=2 reason="deleting the Node object of an unresponsive worker can leave two writers on one disk, and without a remediation operator a failed node leaves its VMs down" -->

How OpenShift Virtualization restarts ROVS VMs after a worker reboot and moves them off a node for maintenance. Outages were 213 and 229 seconds.

![Diagram: after a worker fails, a VM restarts only once its Node object is gone, through a remediation operator or a manual delete; the VM then cold-boots on a healthy node.](images/50/node-failure-restart.drawio.svg)

[Download the diagram](images/50/node-failure-restart.drawio.svg) to edit it in draw.io.

The diagram shows a worker that fails. VMs with `runStrategy: Always` are not relocated by themselves. Two options lead to the Node object being gone. Option 1, shown dashed, is the Node Health Check Operator with Self Node Remediation. It is automatic, and it was not shown to restart a VM after a worker that stays down. Option 2 is manual failover: `oc adm cordon`, `oc adm drain --force=true` and `oc delete node`. Once the Node object is gone, a new virt-launcher pod is scheduled on a healthy node. The VM cold-boots from its persistent storage. It hangs if ODF lost copies.

## Terms used in this tutorial

- **virt-launcher**: the pod every VM runs inside.
- **VMI** (VirtualMachineInstance): the running instance of a VM. The VirtualMachine controller creates a new one when a VM that is meant to be running has none.
- **ODF** (OpenShift Data Foundation): the storage that pools the local NVMe in your bare metal workers, so nodes and the storage array fail together.
- **rep3**: ODF's default three-way replication. Every block is stored as three copies on three different nodes.
- **`min_size`**: the minimum number of copies that must be online before Ceph serves I/O.
- **RWX** (ReadWriteMany): an access mode for a PVC that is reachable from more than one node at once. **RWO** (ReadWriteOnce) is the single-node mode; an RWO PVC cannot live migrate.
- **PVC** (PersistentVolumeClaim): the claim that gives a VM its disk.
- **`runStrategy`**: a VirtualMachine field. It decides what happens to the VM once a failed `Node` object is removed (see [runStrategy after a node failure](#runstrategy-after-a-node-failure)).
- **`evictionStrategy`**: a VirtualMachine field. It tells the platform how to handle eviction.
- **Node Maintenance Operator**: one of the three operators the `openshift-virtualization` add-on installs and manages. Its `NodeMaintenance` object cordons and drains a node.
- **Node Health Check** and **Self Node Remediation**: `NodeHealthCheck` is the operator that watches node conditions and decides a node is unhealthy. `SelfNodeRemediation` is the remediator that acts on that decision.
- **PDB** (PodDisruptionBudget): controls how many VMs in a group can be down at the same time during voluntary disruptions such as node drains, upgrades and scaling events.
- **Split-brain**: a node appears down to the cluster but is still running VMs, so two copies of the same VM could run against the same disk.

## Where these come from

IBM statements on this page come from [ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads), [the ROVS limitations page](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations) and [Managing the OpenShift Virtualization add-on](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-addon-virtualization). The storage-class judgement this page repeats is IBM's own wording about the generic `ocs-storagecluster-ceph-rbd` class: *"Not explicitly validated for virtual machine workload operations."* Red Hat statements come from the [4.21 virtualization guide](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/nodes).

[46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md#what-eviction-actually-does-to-a-non-migratable-vm) holds the eviction results the drain statements rest on.

Other teams' names in the captured output on this page are replaced with this series' example names (`vdi-project`, `win11-vm-*`). Only the names changed; every other value is as captured.

## Scope: one cluster

!!! warning "High availability is not disaster recovery, and on ROVS the gap between them is wide"
    Everything on this page operates **inside one cluster**. It protects against a worker node failing or being taken out for a fix pack. It protects against nothing larger.

    | | This page (HA) | [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md) |
    |---|---|---|
    | Protects against | A worker node failing or draining | A cluster, zone or **region** becoming unavailable |
    | Scope | One cluster | Across clusters, usually across regions |
    | Recovery | Seconds to minutes, automatic | Minutes to hours, an explicit human decision |
    | Cost | Headroom on the cluster you already have | **A second cluster, in a second region, running all the time** |
    | vSphere equivalent | VMware HA + DRS | SRM + vSphere Replication |

    Table: High availability compared with disaster recovery (the vSphere row is an approximate mapping for orientation, not an IBM statement)

    Two consequences differ from vSphere:

    - **Spreading VMs across availability zones is not DR, and on ROVS it gives less than it seems.** Live migration is same-zone only, VNIs cannot follow a VM into another zone, and IBM recommends single-zone deployments for virtualisation workloads while also saying multi-zone deployments provide better high availability ([IBM: Planning your OpenShift Virtualization deployment](https://cloud.ibm.com/docs/openshift?topic=openshift-virt-plan)). See [Anti-Affinity Rules](#anti-affinity-rules).
    - **When ODF loses enough copies, VMs hang rather than failing over.** No HA mechanism can rescue a VM whose disk will not answer. See [What Actually Happens When Nodes Fail](#what-actually-happens-when-nodes-fail-odf-sizing).

    If someone has asked you for "HA" and means "we must survive losing Frankfurt", the answer is in [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md) and it involves a second cluster.

## HA in OpenShift Virtualization vs VMware HA

If you have used VMware HA and DRS, the concepts will feel familiar. The mechanisms are different but the goals are the same.

In vSphere, VMware HA monitors ESXi hosts via heartbeats. When a host fails, the HA agent running on a surviving host restarts the affected VMs on other hosts in the cluster. The entire mechanism is purpose-built for virtual machines.

OpenShift takes a more general approach. Every VM runs inside a virt-launcher pod. Kubernetes already knows how to detect unhealthy nodes and reschedule pods, and OpenShift Virtualization builds on that foundation. When a node goes down, the platform marks it unreachable and restarts eligible pods (including virt-launcher pods) on healthy nodes.

Two things make this materially different from vSphere, and both change the design:

1. **You do not own the hosts.** On OpenShift Virtualization Service the worker nodes are IBM's. Node draining is yours; hardware remediation is not.
2. **The storage lives on the compute.** ODF pools the local NVMe in your bare metal workers, so nodes and the storage array fail together. Losing enough nodes does not relocate your VMs. It stops them.

| VMware HA | OpenShift Virtualization Service |
|---|---|
| HA agent monitors ESXi hosts via network and datastore heartbeats | The Kubernetes node controller monitors node conditions (`Ready`, `NotReady`) via the API server |
| HA restarts VMs on surviving hosts | Kubernetes reschedules virt-launcher pods on healthy nodes |
| You replace failed host hardware | **IBM owns the worker lifecycle** -- `ibmcloud ks worker reload` / `replace` |
| Host maintenance mode | Node Maintenance Operator (`NodeMaintenance` CR), or `oc adm cordon` + `drain` |
| Admission control reserves capacity for failover | PodDisruptionBudgets and resource quotas control failover capacity |
| Anti-affinity rules spread VMs via DRS | Pod anti-affinity rules spread VMs across nodes |
| vMotion moves VMs during maintenance | Live migration moves VMs during maintenance -- **within one zone only** |

Table: Approximate mapping from VMware HA to OpenShift Virtualization Service, for orientation, not an IBM statement

!!! warning "The most common HA mistake on ROVS is a storage-class mistake"
    Every VM disk must be on **`ocs-storagecluster-ceph-rbd-virtualization`**. The generic `ocs-storagecluster-ceph-rbd` class has no `krbd:rxbounce` and IBM states it is *"not explicitly validated for virtual machine workload operations"*. A VM on it may look entirely healthy -- **the generic class grants `ReadWriteMany` too**, so an access-mode check will not find it. Audit by class name ([35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#how-to-audit-for-it)). Separately, any RWO PVC, on any class, cannot live migrate. See [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md).

## Who Owns the Node Lifecycle

This is the single biggest difference between HA on a managed cluster and HA on a self-managed OpenShift cluster.

**On ROVS, you do not replace worker nodes. IBM does.** The worker nodes are not provisioned in your account, and the documented node lifecycle is IBM's CLI plus the Node Maintenance Operator:

| Task | Command | Notes |
|---|---|---|
| Take a worker out of service for maintenance | `NodeMaintenance` CR (Node Maintenance Operator) or `oc adm cordon` + `oc adm drain` | Cordons and drains; VMs with `evictionStrategy: LiveMigrate` move off first |
| Apply a fix pack to a **VPC bare metal** worker | `ibmcloud ks worker reload --worker WORKER` (no `--cluster`) | Bare metal is **reloaded**, not replaced |
| Replace a worker | `ibmcloud ks worker replace --cluster CLUSTER --worker WORKER [--update]` | Deletes the node and creates a new one in the same pool. `--update` moves it to the master's version |
| List workers and their state | `ibmcloud ks worker ls --cluster CLUSTER` | `State` is `normal` / `critical`; `Status` is `Ready` |

Table: The node lifecycle commands on ROVS

In the output of `ibmcloud ks worker ls` on a shared ROVS test cluster, IBM's own footer pointed at **`worker replace`**, not `reload`, for a version change on these VPC bare metal nodes. `reload` reinstalls at the latest patch of the version the node already has:
<!-- ev: worker-ls -->

```
$ ibmcloud ks worker ls --cluster <your-cluster>
ID                            Primary IP      Flavor              State    Status   Zone      Version
kube-...-rovspoo-00000167     10.243.128.53   mx3d.metal.64x512   normal   Ready    eu-de-3   4.21.25_1526_openshift*
kube-...-rovspoo-000002a1     10.243.128.54   mx3d.metal.64x512   normal   Ready    eu-de-3   4.21.25_1526_openshift*
kube-...-rovspoo-0000039f     10.243.128.55   mx3d.metal.64x512   normal   Ready    eu-de-3   4.21.25_1526_openshift*

* To update to 4.21.31_1530_openshift version, run 'ibmcloud ks worker replace'.
```

The Node Maintenance Operator is one of the three operators the `openshift-virtualization` add-on installs and manages for you, alongside OpenShift Virtualization itself and NMState. You do not install it and you cannot disable it. On the same cluster these were the only three subscriptions IBM owns for the add-on, and the operator was at `node-maintenance-operator.v5.6.1`:
<!-- ev: addon-subscriptions -->

```
$ oc get subscription -A | grep ibm-openshift-virt
openshift-cnv        ibm-openshift-virt-hyperconverged    kubevirt-hyperconverged       custom-redhat-operators-openshiftvirt  stable
openshift-nmstate    ibm-openshift-virt-nmstate           kubernetes-nmstate-operator   custom-redhat-operators-openshiftvirt  stable
openshift-operators  ibm-openshift-virt-node-maintenance  node-maintenance-operator     custom-redhat-operators-openshiftvirt  stable
```

The columns are `NAMESPACE NAME PACKAGE SOURCE CHANNEL`; `grep` removes the header. All three subscriptions come from IBM's own catalogue source, `custom-redhat-operators-openshiftvirt`, not from `redhat-operators`. That is the signal that these subscriptions are IBM's to manage, not yours.

A `NodeMaintenance` object names the node to put into maintenance:

```yaml
apiVersion: nodemaintenance.medik8s.io/v1beta1
kind: NodeMaintenance
metadata:
  name: drain-worker-1
spec:
  nodeName: worker-node-1
  reason: "Planned maintenance"
```

Apply it and watch progress:

```bash
# Put a node into maintenance (cordon + drain, live-migrating eligible VMs)
oc apply -f nodemaintenance.yaml

# Watch progress
oc get nodemaintenance drain-worker-1 -o yaml

# End maintenance and return the node to service
oc delete nodemaintenance drain-worker-1
```

`NodeMaintenance` is **cluster-scoped**, not namespaced, and the operator ships a validating webhook that checks the node name before the object is admitted. Both were checked. The `NodeMaintenance` shape was submitted with `--dry-run=server`, which runs the full admission chain and persists nothing:
<!-- ev: nodemaintenance-dry-run -->

```
$ oc explain nodemaintenance.spec
FIELDS:
  nodeName  <string> -required-
  reason    <string>

$ oc create --dry-run=server -f nodemaintenance.yaml     # nodeName: a node that does not exist
Error from server (Forbidden): admission webhook "vnodemaintenance.kb.io" denied the request:
invalid nodeName, no node with name no-such-node found

$ oc create --dry-run=server -f nodemaintenance.yaml     # nodeName: a real worker
nodemaintenance.nodemaintenance.medik8s.io/drain-worker-1 created (server dry run)
```

### What a real NodeMaintenance drain does

The `dry-run` checks show that the operator is installed, the CRD is served and the webhook validates. They show nothing about what the drain does. Creating a real `NodeMaintenance` object evicts every workload on that worker, including other tenants' VMs, so on a cluster you do not own outright it is a change-controlled operation.

A real `NodeMaintenance` object for a worker holding seven live-migratable VMs reached `status.phase: Succeeded` 65 seconds after it was created. While the object existed the node showed `Ready,SchedulingDisabled` and no `VirtualMachineInstance` was left on it. All seven VMs live-migrated with unchanged UIDs. `status.lastError` listed nine eviction timeouts (`global timeout reached: 30s`) for ODF OSD pods, which the operator retried until they were evicted. Deleting the object returned the node to `Ready`, and ODF was `HEALTH_OK` 70 seconds later.
<!-- ev: nodemaintenance-run -->

Roughly equivalent to putting an ESXi host into **maintenance mode** (an approximate mapping for orientation, not an IBM statement). What has no vSphere equivalent is that the *hardware* remediation step belongs to IBM, not to you. There is no "replace the failed host" task in your runbook, only `ibmcloud ks worker reload` or `replace`, which are IBM operations.

## Remediation tools a ROVS cluster does not serve

### There is no Machine API on a ROVS cluster

`MachineHealthCheck` and `MachineSet` do not exist. This is stronger than "IBM does not document it": the API is **not served at all**. On a ROVS cluster (offering `openshift-vs`) the checks returned:
<!-- ev: no-machine-api -->

```
$ oc get machinehealthcheck -A
error: the server doesn't have a resource type "machinehealthcheck"

$ oc get machineset -A
error: the server doesn't have a resource type "machineset"

$ oc get machine -A
error: the server doesn't have a resource type "machine"

$ oc api-resources --api-group=machine.openshift.io
NAME   SHORTNAMES   APIVERSION   NAMESPACED   KIND
(empty)
```

On a self-managed OpenShift cluster you would configure `MachineHealthCheck` resources to detect unhealthy nodes and let the `machine-api` controller delete and replace the underlying Machine. On ROVS **you cannot**, and there is nothing to disable, tune or accidentally rely on. An `oc apply` of a `MachineHealthCheck` is rejected by the API server.

Destroying and reprovisioning a worker is IBM's operation, reached through `ibmcloud ks worker replace|reload`. Everything on this page relies only on Kubernetes node conditions, the **Node Maintenance Operator** (`nodemaintenance.medik8s.io/v1beta1`, present on the same cluster) and `runStrategy`, all of which are supported.

If you are porting a runbook from self-managed OpenShift, this is the section to rewrite first.

### Node Health Check and Self Node Remediation are not served either

A stock ROVS cluster has no automatic remediation at all. The medik8s family has three members and the add-on brings exactly one of them. On the same cluster:
<!-- ev: no-nhc-snr -->

```
$ oc api-resources | grep medik8s
nodemaintenances   nm   nodemaintenance.medik8s.io/v1beta1   false   NodeMaintenance

$ oc get nodehealthcheck -A
error: the server doesn't have a resource type "nodehealthcheck"

$ oc get selfnoderemediation -A
error: the server doesn't have a resource type "selfnoderemediation"
```

`NodeHealthCheck` is the operator that watches node conditions and decides a node is unhealthy; `SelfNodeRemediation` is the remediator that acts on that decision. **Neither is served on a stock ROVS cluster**, so out of the box, node failure handling is only what stock Kubernetes does. The node controller marks the node `NotReady`, taints it `node.kubernetes.io/unreachable` after the grace period, and nothing removes the `Node` object.

That is the gap [Option 1](#option-1-node-health-check-plus-a-remediation-provider-the-automatic-path) fills, and it is an install you have to do yourself. Confirming their absence is cheap and read-only. Installing them and running them against a rebooting worker is described in [What two worker reboots did to a VM](#what-two-worker-reboots-did-to-a-vm).

## VM Restart After a Node Failure

!!! danger "There is no automatic VM restart on ROVS out of the box. This is the most important thing on this page."
    Red Hat states it plainly:

    > "If a node fails and machine health checks are not deployed on your cluster, virtual machines
    > (VMs) with `runStrategy: Always` configured are **not automatically relocated to healthy
    > nodes**. To trigger VM failover, you must manually delete the `Node` object."

    — [Delete a failed node to trigger virtual machine failover](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/nodes)

    Machine health checks need the Machine API. **ROVS does not serve the Machine API** -- see [There is no Machine API on a ROVS cluster](#there-is-no-machine-api-on-a-rovs-cluster). So on a default ROVS cluster, `runStrategy: Always` is **necessary but not
    sufficient**: the VM restarts only once the `Node` object is gone, and nothing removes it for
    you. A node dies at 02:00 and the VMs stay down until a human acts.

    If you came here expecting VMware HA, this is the gap. Close it deliberately, with one of the
    two options: Option 1 or Option 2.

### Option 1: Node Health Check plus a remediation provider (the automatic path)

Red Hat's supported way to get automatic remediation without the Machine API is the **Node Health Check Operator** together with **Self Node Remediation** or **Fence Agents Remediation**. Self Node Remediation is the one that fits ROVS: it *"does not require any management interface, like IPMI or an API for node provisioning"* and works regardless of how the cluster was installed, which matters here because you do not own the hardware.

None of these are among the three operators IBM blocks, so they install from the software catalog like any other.

Neither is present on a stock ROVS cluster, as the previous section shows, so this is an install you plan for, not a switch you turn on.

#### Whether the operators are available and run on ROVS

Two questions applied: whether the subscriptions resolve from the catalog sources IBM configures, and what Self Node Remediation does to an IBM-owned bare metal worker.

On a freshly built ROVS cluster, both operators were offered by catalogs the cluster ships with, so an install would resolve:
<!-- ev: operators-offered -->

```
$ oc get packagemanifest -n openshift-marketplace | grep -E 'node-healthcheck|self-node-remediation'
self-node-remediation      Community Operators
node-healthcheck-operator  Community Operators
self-node-remediation      Red Hat Operators
```

The cluster carries the full catalog set -- `redhat-operators`, `certified-operators`, `community-operators`, `redhat-marketplace`, plus IBM's own `custom-redhat-operators-*` sources for virtualization, ODF and local storage.

The test on the lab production cluster did not trigger a Self Node Remediation reboot, because the node had already returned by the time remediation started. See [What two worker reboots did to a VM](#what-two-worker-reboots-did-to-a-vm).

### Option 2: Manual failover

```bash
oc adm cordon <node_name>
oc adm drain <node_name> --force=true
oc delete node <node_name>
```

Only after `oc delete node` does the VirtualMachine controller create a new VMI on a healthy node.

!!! danger "Red Hat's data-corruption warning, and why it lands differently on ROVS"
    Red Hat warns that this step can fail if the node is offline or unresponsive, and that such a node
    can still be running a workload that writes to shared storage. To avoid data corruption, Red Hat says
    to **power down the physical hardware before you proceed**.

    On self-managed OpenShift you go and power the box off. **On ROVS you cannot** -- the worker is
    bare metal in IBM's account. You have no out-of-band power control over it.

    So if a node is unresponsive rather than cleanly down, deleting the `Node` object to force a
    restart carries a real risk that the old VM is still writing to the same RWX volume as the new
    one. Fencing a worker is an IBM operation, and you have no way to power one off. The only
    step open to you is `ibmcloud ks worker reload` / `replace`, rather than assuming an unresponsive node is a stopped node.

### What happens once the Node object is gone

1. The virt-launcher pod on the failed node is finally deleted.
2. The VirtualMachine controller sees the VM is meant to be running but has no VirtualMachineInstance.
3. A new virt-launcher pod is scheduled on a healthy node.
4. The VM boots from its persistent storage.

**This is a restart, not a failover.** The guest OS goes through a cold boot exactly as it would after a power cut, so applications must tolerate that. Roughly equivalent to VMware HA restarting a VM after a host failure, and not to vMotion (an approximate mapping for orientation, not an IBM statement).

#### A restart only happens if the storage is available

Item 4 assumes the VM's disk can still be read. On ODF with local NVMe, losing worker nodes can make the data itself unavailable rather than merely relocating it. When that happens the VM **hangs** instead of restarting. See [What Actually Happens When Nodes Fail](#what-actually-happens-when-nodes-fail-odf-sizing). This is the part of the HA story that most often surprises people coming from vSphere with an external array.

## What a worker that stayed down did to a VM

### Node Health Check with Self Node Remediation

To make a worker stay down, the kubelet on the worker that ran a VM with `runStrategy: Always` was stopped. `NodeHealthCheck` v0.11.0 and Self Node Remediation v0.12.1 were installed from `redhat-operators`. The check selected the three workers, `minHealthy: 51%`, and treated `Ready` unknown or false for 60 seconds as unhealthy. A probe pod on another worker connected to the VM's SSH port every second.

| Time (UTC) | What happened |
|---|---|
| 11:45:30 | The node went `NotReady`. The probe stopped getting an answer. |
| 11:46:31 | `NodeHealthCheck` created the `SelfNodeRemediation`, 61 seconds later, and a `NoSchedule` taint was added. |
| 11:48:42 | A new VM instance started on another worker. |
| 11:49:07 | The probe got an answer again: 3 minutes 33 seconds after the node went `NotReady`. |
| 11:49:12 | The node rebooted and its kubelet started. |
| 11:49:14 | Remediation finished and the taint was removed. |

Table: Timeline of Self Node Remediation on a worker whose kubelet was stopped

Ceph was `HEALTH_OK` with 12 of 12 OSDs and all placement groups clean afterwards. Self Node Remediation rebooted the worker itself, so a worker that is powered off, and cannot be rebooted, was not tested.
<!-- ev: snr-kubelet-stopped -->

### Option 2: cordon, drain and delete the Node object

On the lab production cluster the kubelet of a worker running a VM with `runStrategy: Always` was stopped, with no `NodeHealthCheck` installed. The three steps of Option 2 then gave this:

- **Node `NotReady` at 12:09:07.** The VM stayed `Running` in the API on that node.
- **`oc adm drain --force` did not finish.** With a 60-second timeout it reported that the VM's pod and the Ceph pods on the node never terminated.
- **`oc delete node` at 12:10:59.** The old pod was gone at 12:11:49, a new VM instance started on another worker at 12:11:59, and the VM answered at 12:12:09: 3 minutes after the node went `NotReady`.

The worker was then rebooted with `ibmcloud ks worker reboot` to bring it back. It registered again at 12:17 as a new Node object **without IBM's cloud labels** (zone, region, worker pool and instance type) and with the taint `node.cloudprovider.kubernetes.io/uninitialized`, while IBM reported the worker as `normal` and `deployed`. Thirty minutes later nothing had changed, and the four OSD pods on that worker were `Pending`, so Ceph ran on 8 of 12 OSDs. Copying the topology, `ibm-cloud.kubernetes.io/*` and instance-type labels from a healthy worker, with this worker's own ID, brought all 12 OSDs up within a minute. Rook also replaced the Ceph monitor that had run on the worker. If you delete the Node object of a worker you intend to keep, plan for this.

Not tested: whether `ibmcloud ks worker reload` would have restored the labels, and whether the old VM kept writing to its disk on the unreachable node while the new one ran.
<!-- ev: node-delete-run -->

## What two worker reboots did to a VM

One worker of the lab production cluster was rebooted twice with `ibmcloud ks worker reboot`. A Fedora VM with `runStrategy: Always` ran on that worker, on a 10 GiB `ReadWriteMany` block disk on `ocs-storagecluster-ceph-rbd-virtualization`. It wrote the time to its disk every second, so the gap in that file is the VM's outage.
<!-- ev: worker-reboots -->

### The install

`node-healthcheck-operator.v0.11.0` from `redhat-operators` was installed into `openshift-workload-availability`. It did **not** bring Self Node Remediation with it; `self-node-remediation.v0.12.1` needed its own subscription. Each agent logged `watchdog device not found: stat /dev/watchdog`, loaded the kernel's software watchdog (`softdog`), and started. Its default template used `remediationStrategy: Automatic`. The `NodeHealthCheck` selected the three workers, `minHealthy: 51%`.
<!-- ev: worker-reboots -->

### The timeline

| | Reboot 1: no remediation would fire | Reboot 2: `NodeHealthCheck` at 60 s |
|---|---|---|
| Reboot command | 11:04:43 | 11:09:58 |
| Node `Ready: Unknown` | 11:05:47 | 11:11:02 |
| Remediation | none (the check waited 300 s; the node was back in less) | 11:12:00: `SelfNodeRemediation` created, `NoSchedule` taint added |
| Node `Ready: True` | 11:07:28 | 11:12:23 |
| VM still reported `Running` on the rebooted node | until 11:07:59 | until 11:12:58 |
| New VM instance, on another worker | 11:07:59 | 11:12:58 |
| VM outage, from its own heartbeat file | **213 s** | **229 s** |
| Remediation finished | -- | 11:14:00 `out-of-service` taint added; removed by 11:15:01 with `OutOfServiceTimestampExpired` |

Table: Timeline of two reboots of one worker, without and with Node Health Check remediation

**In both runs the VM restarted only after the node came back.** Throughout the outage the VM was reported as `Running` on a node that was rebooting. Then it restarted on a different worker, about 30 seconds after the node was `Ready` again.
<!-- ev: worker-reboots -->

**Remediation did not shorten the outage of a reboot.** The node was back 23 seconds after remediation started. The VM restarted 58 seconds later, before the `out-of-service` taint was added. The node's boot log showed one boot per reboot command, so remediation did not reboot it again.
<!-- ev: worker-reboots -->

IBM gives a ROVS customer no way to power a worker off, so a powered-off worker cannot be reproduced. [A worker whose kubelet was stopped](#node-health-check-with-self-node-remediation) stands in for a worker that stays down, which is the failure Option 1 is built for.

### The heartbeat gaps after the restart

The restarted VM's heartbeat had two 13-second gaps, at 11:14:03 and 11:15:22, while the `out-of-service` taint was on the rebooted node and the VM was on another worker. **The first one has a cause that was reproduced without a reboot.** The same taint (`node.kubernetes.io/out-of-service=nodeshutdown:NoExecute`) was put on a healthy worker for 65 seconds, 06:42:55 to 06:44:00 UTC. That worker ran four Ceph OSDs and one Ceph monitor. A Fedora VM on a different worker, with its root disk on `ocs-storagecluster-ceph-rbd-virtualization`, wrote the time to its disk and ran `sync` every second.
<!-- ev: taint-reproduction -->

- The VM's heartbeat had **one gap of 11.1 seconds**, from 06:43:07 to 06:43:18. Before the taint (75 s) and after it (55 s) there was no gap.
- The Ceph cluster log showed why. The monitor on the tainted worker dropped out of quorum and the other two called an election at 06:43:10. Four OSDs were marked failed at 06:43:15 (`connection refused`). 49 placement groups were degraded by 06:43:24.
- The monitor rejoined at 06:44:12, the OSDs booted between 06:44:29 and 06:44:41, and `HEALTH_OK` came back.
<!-- ev: taint-reproduction -->

In that run, the `NoExecute` taint also removed the tainted worker's Ceph pods, and a VM on another worker stalled for about 11 seconds while the monitors re-elected and the OSDs were marked down. The two later elections at removal (06:43:58 to 06:44:12) did not produce a gap.
<!-- ev: taint-reproduction -->

The second 13-second gap, 21 seconds after the taint came off, did not reproduce. Its cause is unknown.

## runStrategy after a node failure

`runStrategy` decides what happens once the Node object is removed:

| runStrategy | Behaviour once the failed `Node` object is deleted |
|---|---|
| `Always` | A new VMI is created on a healthy node |
| `RerunOnFailure` | A new VMI is created (node failure counts as a failure) |
| `Once` | VM is **not** restarted, whether it finished cleanly or failed |
| `Manual` | VM is **not** restarted -- you must start it yourself |
| `Halted` | VM stays off |

Table: Behaviour of each runStrategy value once the failed Node object is deleted

There are **five** values you can set, not the four that most guidance lists. KubeVirt's `main` branch defines a sixth, `WaitAsReceiver`, for a pod that waits to receive a migration ([KubeVirt API types](https://github.com/kubevirt/api/blob/main/core/v1/types.go)); it was not seen on this cluster. `Once` is the one that goes missing, and it is the one that looks harmless and is not. Read the list off your own cluster with `oc explain virtualmachine.spec.runStrategy`; the field carries no OpenAPI enum, so a wrong value is caught by a webhook rather than by schema validation:

```
$ oc patch vm my-vm --type=merge -p '{"spec":{"runStrategy":"Bogus"}}' --dry-run=server
The request is invalid: spec.runStrategy: Invalid RunStrategy (Bogus)
```
<!-- ev: runstrategy-values -->

For production workloads that need HA, `runStrategy: Always` is the right setting, but pair it with Option 1 or a documented Option 2 runbook, or it does nothing on its own.

## Storage Requirements for HA

To be **live migrated**, a VM's storage must be reachable from more than one node at once. Red Hat: *"Virtual machines (VMs) must have a persistent volume claim (PVC) with a shared ReadWriteMany (RWX) access mode to be live migrated."* That requirement is specific to live migration.

A **cold restart** on another node works on an RWO volume too. It waits for the old volume attachment to be released first, which is why it is slower. RWX is what removes that wait and what makes migration possible at all.

On ROVS this comes down to naming the right storage class:

| StorageClass | Access mode | Use for VMs? |
|---|---|---|
| **`ocs-storagecluster-ceph-rbd-virtualization`** | RWX Block by default | **Yes.** Tuned for VM disks (`krbd:rxbounce`) and validated by IBM for VM lifecycle operations. |
| `ocs-storagecluster-ceph-rbd` | The same modes -- identical CDI storage profile | No. Not because of access mode: no `krbd:rxbounce`, and IBM has not validated it for VM operations. [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class). |
| `ocs-storagecluster-cephfs` | ReadWriteMany, Filesystem | Not the path this page uses for VM disks. |

Table: ROVS storage classes and whether to use them for VM disks

An RWO PVC genuinely cannot live migrate. But do not use access mode to audit which class your VMs are on: both RBD classes hand out RWX Block, so the check clears the VMs you most need to find. Check the class name, or the `kubevirt_ssp_vm_rbd_block_volume_without_rxbounce` metric.

Name the class explicitly on every VM disk rather than trusting any default:

```yaml
  dataVolumeTemplates:
  - metadata:
      name: ha-vm-rootdisk
    spec:
      storage:
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
        accessModes:
          - ReadWriteMany
        volumeMode: Block
        resources:
          requests:
            storage: 30Gi
```

Check the storage classes and the disks of the VMs in a namespace:

```bash
# Check your storage classes
oc get sc

# Verify the VM disks in a namespace -- class, access mode and volume mode
oc get pvc -n my-project \
  -o custom-columns='NAME:.metadata.name,SC:.spec.storageClassName,ACCESS:.spec.accessModes,MODE:.spec.volumeMode'
```

### No label on a VM's PVC names the VM

The selector `-l kubevirt.io/vm=<name>` is in a lot of published examples and selects nothing, which reads as *"this VM has no PVCs"* rather than as an error. On a VM created from a `dataVolumeTemplates` block, the PVC CDI produced carried `app`, `app.kubernetes.io/*`, `instancetype.kubevirt.io/*` and `kubevirt.io/created-by` (a UID, not a name), and no label naming the VM at all.
<!-- ev: pvc-label-lookup -->

```
$ oc get pvc -l kubevirt.io/vm=ha-vm-a -n scratch-w3b-ha
NAME   SC    ACCESS
                          # header only: zero rows

$ oc get pvc -n scratch-w3b-ha \
    -o custom-columns='NAME:.metadata.name,SC:.spec.storageClassName,ACCESS:.spec.accessModes,MODE:.spec.volumeMode'
NAME           SC                                           ACCESS            MODE
ha-vm-a-root   ocs-storagecluster-ceph-rbd-virtualization   [ReadWriteMany]   Block
ha-vm-b-root   ocs-storagecluster-ceph-rbd-virtualization   [ReadWriteMany]   Block
```

If you need to tie a PVC back to its VM, read `spec.template.spec.volumes` on the VM, or name the disks after the VM as the `dataVolumeTemplates` examples in this series do.

If a PVC has only **RWO** access, the VM cannot be live migrated, and its restart on another node is delayed until the old volume attachment is released. Access mode cannot be changed on an existing PVC. You must create a new disk on the correct class and copy the data.

### If your cluster was built with File Storage for VPC instead of ODF

File Storage for VPC is the alternative storage choice at ROVS cluster creation. It provides RWX Filesystem volumes. Snapshots and clones work once the storage driver has the IAM role `Share Snapshot Operator`: on a tested cluster a VM snapshot, a restore and a CDI clone each booted. IBM's own pages disagree on whether this is supported. See [Snapshots and clones on File Storage for VPC](103-use-file-storage-for-vpc-for-vm-disks.md#settled-snapshots).

RWX storage is roughly equivalent to shared storage (VMFS on shared SAN, vSAN, or NFS datastore) (an approximate mapping for orientation, not an IBM statement). Just as VMware HA requires shared storage to restart VMs on other hosts, OpenShift Virtualization requires RWX PVCs.

## What Actually Happens When Nodes Fail (ODF Sizing) {#what-actually-happens-when-nodes-fail-odf-sizing}

Coming from vSphere with an external array, the mental model is: hosts fail, the array does not, VMs restart. On ROVS, **the storage lives on the same bare metal workers as the VMs**, so losing workers can take the data offline as well as the compute, and the failure mode is not what most people expect.

### Replication and the `min_size` rule

ODF's default configuration is **three-way replication (rep3)**: every block is stored as three copies on three different nodes. Ceph also enforces a `min_size`, the minimum number of copies that must be online before it will serve I/O. **ODF sets `min_size=2` for rep3 pools by default.**

On a shared ROVS test cluster, `replicated.size` was `3`, the pool failure domain was `host`, and mirroring was off. `min_size` is the one number in this section that could **not** be read there: it is only exposed through the Ceph CLI, and the `rook-ceph-tools` pod is not deployed on ROVS (see [Reading ODF state on ROVS](#reading-odf-state-on-rovs)). Ceph's default, when no value is set, is `size - size/2`, which is 2 for three copies ([Ceph: `osd_pool_default_min_size`](https://github.com/ceph/ceph/blob/main/src/common/options/global.yaml.in)). On the lab production cluster every pool was `replicated size 3 min_size 2`, read with the Ceph CLI inside the Rook operator pod (see [Reading ODF state on ROVS](#reading-odf-state-on-rovs)).
<!-- ev: pool-replication -->
<!-- ev: min-size-lab -->

```
$ oc get cephblockpool -n openshift-storage \
    -o custom-columns='NAME:.metadata.name,SIZE:.spec.replicated.size,FD:.spec.failureDomain,MIRROR:.spec.mirroring.enabled,PHASE:.status.phase'
NAME                               SIZE   FD     MIRROR   PHASE
builtin-mgr                        3      host   <none>   Ready
ocs-storagecluster-cephblockpool   3      host   <none>   Ready
```

| Copies available | Ceph state | What the VMs see |
|---|---|---|
| 3 of 3 | `active+clean` | Normal. |
| 2 of 3 | `active+degraded` | **I/O continues normally.** Ceph starts re-replicating the missing copy in the background. |
| 1 of 3 | `peered` / blocked | **Ceph blocks all I/O to the affected placement groups.** VMs with data on those PGs **hang**. They do not fail over, do not restart, and do not report an error you can act on -- they stop. |
| 0 of 3 | Lost | Permanent data loss for the affected placement groups. |

Table: Copies available, Ceph state and what the VMs see, in a rep3 pool with `min_size=2`

The table describes expected Ceph behaviour; no pool was made to lose copies.

The third row is the important one. **A VM whose storage is blocked hangs; it does not fail over.** `runStrategy: Always` cannot help, because the problem is not that the VM has nowhere to run. It is that its disk will not answer. Recovery means bringing an OSD back, not restarting the VM.

### What this changes about your DR trigger

From the outside, a cluster with blocked placement groups looks like a cluster whose VMs have gone quiet. The control plane stays healthy, the nodes stay `Ready`, and every VM object still reports `Running`.

So "the VMs stopped" cannot be the signal that starts a recovery. You must alert on **Ceph placement group health**, not on VM state. See [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md) for the checks, and [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md) for what happens after the alert fires.

## Why three nodes is a lab configuration, not a production one

ODF requires a minimum of three nodes. That minimum has **no headroom for planned maintenance**, and on ROVS planned maintenance is not optional -- IBM reloads your workers to apply fix packs.

Work through it on a three-node cluster:

- One node is in maintenance. Its OSDs are down, so affected placement groups drop to two copies and Ceph begins re-replicating onto the two remaining nodes.
- A second node fails during that window -- a disk, a kernel panic, a power event. Placement groups are now down to one copy. With `min_size=2`, **I/O blocks**. VMs hang.
- If both nodes stay down, any placement group whose copies lived on those two nodes has **zero copies remaining**: permanent data loss.

| Nodes | One in maintenance + one failure | Result |
|---|---|---|
| **3** (ODF minimum) | 1 remaining | I/O blocked (`min_size=2`). Risk of data loss. |
| **6** (IBM's production floor for rep3) | 4 remaining | Ceph re-replicates onto healthy nodes. I/O continues. |
| **9** | 7 remaining | Ample capacity for re-replication; minimal performance impact. |

Table: Node count, nodes remaining after one maintenance and one failure, and the result

**IBM's guidance is explicit ([ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads)): for production clusters that run rep3, start with six nodes.** Use a three-node cluster only for development, testing or proofs of concept where downtime and data loss are acceptable. Six nodes gives N+2 headroom -- one node in planned maintenance and one unexpected failure, with data still available.

Scaling depends on the zone layout, which is fixed at ODF deployment. **Single-zone** clusters -- IBM's recommendation for virtualisation, and what a typical ROVS cluster is -- get flexible scaling automatically with a `host` failure domain, so any node count of three or more is valid and you add nodes **one at a time**. Only **multi-zone** clusters must grow in multiples of three, to keep the zones balanced; IBM warns that at four nodes *"one zone gets 2 nodes while the others get 1 each, resulting in uneven OSD weight distribution, suboptimal data placement, uneven usage, and partially idle OSDs"*. Source: [ODF for virtual machine workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads).

Roughly equivalent to vSAN (an approximate mapping for orientation, not an IBM statement). `min_size=2` on rep3 behaves like a vSAN object losing quorum: the object goes inaccessible and the VM stalls rather than restarting elsewhere. The "start with six nodes" rule is the same reasoning behind vSAN's advice to size beyond FTT so that a host in maintenance mode is not your last line of defence.

## Decisions you cannot revisit

Two ODF properties are set when the storage cluster is first deployed and **cannot be changed afterwards**:

- **The failure domain.** A single-zone deployment gets a `host` failure domain -- copies are placed on different workers. A multi-zone deployment gets a `zone` failure domain -- copies are placed in different zones, which means every write crosses a zone boundary, and the cluster must then grow in multiples of three zones' worth of nodes.
- **Flexible scaling**, which governs whether you can add nodes one at a time or must add them in sets.

Both are determined automatically at initial deployment based on the topology you choose. Getting them wrong means rebuilding the storage cluster, so treat the zone layout at cluster creation as a one-shot decision, and see [Zone spread is not an HA default](#zone-spread-is-not-an-ha-default) before making it.

## Reading ODF state on ROVS

Most published ODF guidance reaches for the Ceph CLI through the toolbox pod. **That pod does not exist on a ROVS cluster.** `oc get pods -n openshift-storage -l app=rook-ceph-tools` returns nothing, `OCSInitialization.spec` is empty, and enabling it means editing an IBM-managed CR. So the commands in this section read the same facts from the Kubernetes objects and from Prometheus instead.

The Ceph CLI is reachable without the toolbox, from the Rook operator pod, which carries the cluster's config and admin keyring. On the lab production cluster this read-only command returned the pool line in the comment:
<!-- ev: min-size-lab -->

```bash
oc exec -n openshift-storage deploy/rook-ceph-operator -- \
  ceph --conf=/var/lib/rook/openshift-storage/openshift-storage.config \
       --keyring=/var/lib/rook/openshift-storage/client.admin.keyring osd pool ls detail
# pool 3 'ocs-storagecluster-cephblockpool' replicated size 3 min_size 2 ...
```

That is the admin key: use it to read, not to change an IBM-managed Ceph cluster.

```bash
# Ceph health, without the toolbox
oc get cephcluster -n openshift-storage \
  -o jsonpath='{.items[0].status.ceph.health}{"\n"}'                      # HEALTH_OK

# Replication size, failure domain and mirroring, per pool
oc get cephblockpool -n openshift-storage \
  -o custom-columns='NAME:.metadata.name,SIZE:.spec.replicated.size,FD:.spec.failureDomain,MIRROR:.spec.mirroring.enabled'

# Flexible scaling and the failure domain the storage cluster actually chose
oc get storagecluster ocs-storagecluster -n openshift-storage \
  -o jsonpath='flexibleScaling={.spec.flexibleScaling} failureDomain={.status.failureDomain} key={.status.failureDomainKey}{"\n"}'

# Replication as Ceph itself reports it (PromQL, via Thanos or the console)
#   ceph_pool_metadata   ->  description="replica:3"
```

The third command returned this on a shared ROVS test cluster, and it is the reason the "multiples of three" advice does not apply to a single-zone cluster:
<!-- ev: failure-domain -->

```
flexibleScaling=true failureDomain=host key=kubernetes.io/hostname
```

### There is no rack label on a ROVS worker

Guidance written for self-managed ODF suggests checking `topology.kubernetes.io/rack` to see how nodes map to Ceph racks. On ROVS that label is not set. The command returns `<none>` for every worker, because this single-zone cluster uses a `host` failure domain keyed on `kubernetes.io/hostname` and has no rack layer at all. Read `status.failureDomainKey` from the `StorageCluster` instead of guessing at a label.

## Split-Brain Protection

Fencing prevents **split-brain** scenarios where a node appears down to the cluster but is actually still running VMs. Without protection, two copies of the same VM could run simultaneously against the same disk.

On ROVS this is handled by the platform rather than by anything you configure:

1. A node that stops reporting is tainted `node.kubernetes.io/unreachable` by the node controller.
2. KubeVirt will not start a second VirtualMachineInstance for a VM while the original virt-launcher pod's deletion is unconfirmed.
3. At the storage layer, Ceph RBD `exclusive-lock` prevents two writers from holding the same image, so a genuinely isolated node cannot corrupt a disk that has been reattached elsewhere.
4. Hardware-level remediation of the failed worker -- power-cycling or reloading it -- is **IBM's operation**, invoked through `ibmcloud ks worker reload` or `replace`. You have no way to power a worker off.

Roughly equivalent to VMware HA's **host isolation response** (an approximate mapping for orientation, not an IBM statement), with the important difference that you do not own the final STONITH step.

```bash
# See node conditions and taints
oc get nodes
oc describe node worker-node-1 | grep -A5 Taints

# Check worker state from the IBM Cloud side
ibmcloud ks worker ls --cluster CLUSTER_NAME

# Confirm exclusive-lock is in the image features your VM disks are created with
oc get sc ocs-storagecluster-ceph-rbd-virtualization -o jsonpath='{.parameters.imageFeatures}{"\n"}'
```

Item 3 is the one you can check for yourself, and it held on the cluster used. Both RBD classes created images with the lock feature on:
<!-- ev: exclusive-lock -->

```
layering,deep-flatten,exclusive-lock,object-map,fast-diff
```


## Eviction Strategy: Graceful Maintenance

When a node needs maintenance, such as an OpenShift upgrade or hardware servicing, the aim is to avoid abrupt VM termination. The `evictionStrategy` field on a VirtualMachine tells the platform how to handle eviction:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: my-vm
  namespace: my-project
spec:
  runStrategy: Always
  template:
    spec:
      evictionStrategy: LiveMigrate
      domain:
        # ...
```

With `evictionStrategy: LiveMigrate`, when a node is cordoned and drained for maintenance, the VM is live-migrated to another node rather than being shut down. The VM keeps running throughout.

If `evictionStrategy` is not set, the generic KubeVirt behaviour is that the VM is shut down during drain and restarted on another node. **On the ROVS cluster used here that did not happen.** `hyperconverged/kubevirt-hyperconverged` set `evictionStrategy: LiveMigrate` cluster-wide, and a VM created with no `evictionStrategy` at all produced a VMI carrying `LiveMigrate`. Chapter 46 shows a second cluster where the cluster-wide value was `None` ([A VM that sets no `evictionStrategy`](46-updates-and-maintenance.md#a-vm-that-sets-no-evictionstrategy)). See also [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md#eviction-strategy).
<!-- ev: eviction-inherited -->

```
$ oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.evictionStrategy}'
LiveMigrate

$ oc get vm  ha-vm-a -o jsonpath='{.spec.template.spec.evictionStrategy}'   # VM sets none
                                                                           # (empty)
$ oc get vmi ha-vm-a -o jsonpath='{.spec.evictionStrategy}'                 # VMI inherits it
LiveMigrate
```

Setting it on the VM makes the behaviour the VM's own, not a cluster-level setting someone else owns.

### What live migration on eviction needs

Two conditions must both hold for this to work on ROVS:

- The VM's disks are **`ReadWriteMany`** with `volumeMode: Block`.
- There is a healthy worker **in the same zone** to receive it. Live migration on ROVS is same-zone only; there is no cross-zone equivalent of long-distance vMotion.

On an RWO PVC the migration was rejected, and so was the eviction: with `LiveMigrate` the VM was neither migrated nor shut down, and the node cannot be emptied ([46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md#what-eviction-actually-does-to-a-non-migratable-vm)). Red Hat reaches the same consequence by a different mechanism: *"a migration to remain in a `Pending` or `Scheduling` state unless you shut down the VM manually"* ([Configuring VM eviction strategy](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/nodes), quoted from the source module [`virt-configuring-vm-eviction-strategy-cli.adoc`](https://github.com/openshift/openshift-docs/blob/enterprise-4.21/modules/virt-configuring-vm-eviction-strategy-cli.adoc), since the rendered index does not surface it).
<!-- ev: rwo-eviction -->

The eviction step of a drain is exercised in [The mechanism, exercised without touching a node](#the-mechanism-exercised-without-touching-a-node). The drain does not complete on its own, and `LiveMigrateIfPossible` is what degrades it to a clean shutdown.

This is a property of the **PVC, not the class name**: both RBD classes hand out RWX/Block by default, and a VM on the generic `ocs-storagecluster-ceph-rbd` class migrates. IBM's ODF page says the opposite of the class's default: *"The generic `ocs-storagecluster-ceph-rbd` StorageClass uses the `ReadWriteOnce` access mode by default. Virtual servers that use RWO PVCs cannot perform live migration."* On the lab cluster the CDI storage profile of both classes lists `ReadWriteMany` Block first, so a disk that CDI creates gets RWX Block; a PVC you write yourself takes the access mode you put in it. IBM does not say whether it means the second case.
<!-- ev: generic-class-access-mode --> Use **`ocs-storagecluster-ceph-rbd-virtualization`** for data correctness and IBM support, not to make the drain work ([35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class)).

### The mechanism, exercised without touching a node

You do not need a drain to prove that eviction triggers a migration. Calling the **eviction API on a single virt-launcher pod of your own** exercises exactly the same admission path a drain uses, on one pod you own, and leaves every node untouched. The call, start to finish, on a purpose-built VM:
<!-- ev: eviction-mechanism -->

```
$ oc create -f - --raw "/api/v1/namespaces/scratch-w3b-ha/pods/virt-launcher-ha-vm-a-mh7x5/eviction" <<< \
    '{"apiVersion":"policy/v1","kind":"Eviction","metadata":{"name":"virt-launcher-ha-vm-a-mh7x5"}}'
Error from server: admission webhook "virt-launcher-eviction-interceptor.kubevirt.io" denied the
request: Eviction triggered evacuation of VMI "scratch-w3b-ha/ha-vm-a"

$ oc get vmim
NAME                        PHASE       VMI
kubevirt-evacuation-h86r5   Succeeded   ha-vm-a

$ oc get vmi ha-vm-a -o custom-columns='NODE:.status.nodeName,SRC:.status.migrationState.sourceNode'
NODE                     SRC
kube-...-rovspoo-000002a1   kube-...-rovspoo-00000167
```

The refusal **is** the mechanism working. KubeVirt's webhook rejects the eviction so the pod is not simply killed, creates a `VirtualMachineInstanceMigration` named `kubevirt-evacuation-*`, and the VM moves to another worker while running. A real drain loop sees the refusal, retries, and succeeds once the migration has completed.

### What an RWO volume does to a drain

Two different things get filed under "RWO" and they are not the same code path.

A *storage migration* whose target sets `accessModes: [ReadWriteOnce]` was rejected outright. That is established in [48 -- Migrate running VM disks between storage classes on ROVS](48-storage-migration.md), and it is a validation failure on the migration object.
<!-- ev: rwo-eviction -->

The eviction of a running VM on an RWO PVC was also run. With `evictionStrategy: LiveMigrate` the eviction was **denied** by `virt-launcher-eviction-interceptor.kubevirt.io` -- *"is configured with an eviction strategy but is not live-migratable"* -- the VM kept running, and **no migration object was created at all**. With `LiveMigrateIfPossible` the eviction was **allowed** and the VM shut down cleanly. Evidence in [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md#what-eviction-actually-does-to-a-non-migratable-vm).
<!-- ev: rwo-eviction -->

So Red Hat's *consequence* holds -- the node does not empty -- but not its stated mechanism: no migration was left `Pending` or `Scheduling`, because none was created. Where the two disagree, this page follows the result on the cluster.

What follows either way: **the maintenance window does not complete on its own**, and `evictionStrategy: LiveMigrateIfPossible` is the setting that degrades a VM that cannot migrate into a clean shutdown instead of a stall.

Roughly equivalent to putting an ESXi host into maintenance mode with DRS enabled (an approximate mapping for orientation, not an IBM statement). DRS automatically vMotions VMs off the host before maintenance begins, as `evictionStrategy: LiveMigrate` does.

## PodDisruptionBudgets

A **PodDisruptionBudget (PDB)** controls how many VMs in a group can be down simultaneously during voluntary disruptions (node drains, upgrades, scaling events). This prevents a rolling upgrade from taking down all instances of a replicated service at once.

```yaml
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: my-vm-pdb
spec:
  minAvailable: 1
  selector:
    matchLabels:
      vm.kubevirt.io/name: my-vm
```

That PDB is the correct shape, and the three sections that follow are about the three ways it does less than it looks like it does. 
<!-- ev: pdb-findings -->

### Select on vm.kubevirt.io/name, not kubevirt.io/domain

A PDB that matches nothing protects nothing. A PDB selects **pods**, and the pod here is the virt-launcher. KubeVirt always sets `vm.kubevirt.io/name` on it. It sets `kubevirt.io/domain` **only if that label is on the VM's template metadata**, and the console's template wizard is what usually puts it there.

Two consequences follow, and the second is worse than the first.

**It is often absent.** A VM written by hand from the manifests in this series produced a launcher pod labelled `app`, `kubevirt.io`, `kubevirt.io/created-by`, `kubevirt.io/nodeName`, `vm.kubevirt.io/name` and `vmi.kubevirt.io/id`, and no `kubevirt.io/domain`.
<!-- ev: pdb-labels -->

**Where it is present, it is not the VM's name and not unique.** On the shared test cluster the `vdi-project` namespace held 13 VMs, and **twelve** of them -- `win11-vm-1`, `win11-vm-10`, and the rest -- all carried `kubevirt.io/domain: win11-ivory-krill-66`, the name of the template they were stamped from. (The thirteenth carried `win11-ivory-lemur-39`, a different template, so it is not even a consistent fleet-wide value.) A PDB keyed on it would silently cover twelve VMs rather than one.
<!-- ev: pdb-labels -->

A PDB whose selector matches no pods is not an error: it is created, it reports healthy, and it constrains nothing. Check before you rely on it:

```
$ oc get pdb my-vm-pdb -o jsonpath='{.status.currentHealthy}/{.status.expectedPods}{"\n"}'
0/0

$ oc get events --field-selector involvedObject.name=my-vm-pdb
Normal   NoPods   poddisruptionbudget/my-vm-pdb   No matching pods found
```

`0/0` and a `NoPods` event mean the selector matched nothing.

### A PDB that selects more than one VM cannot be evaluated

This is the shape most people write next, and it is the one that fails hardest:

```yaml
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: web-tier-pdb
spec:
  maxUnavailable: 1
  selector:
    matchLabels:
      app: web-tier         # matches every VM in the tier
```

The disruption controller has to know how many pods to expect, and it gets that by asking the pods' owning controller for its `/scale` subresource. A virt-launcher pod is owned by a **VirtualMachineInstance**, which has no `/scale`. With two running VMs both labelled `app: web-server`, the PDB status was:
<!-- ev: pdb-group-scale -->

```
$ oc get pdb web-tier-pdb -o jsonpath='{.status}'
{"expectedPods":0,"currentHealthy":0,"desiredHealthy":0,"disruptionsAllowed":0,
 "conditions":[{"type":"DisruptionAllowed","status":"False","reason":"SyncFailed",
   "message":"virtualmachineinstances.kubevirt.io does not implement the scale subresource"}]}

$ oc get events --field-selector involvedObject.name=web-tier-pdb
Warning   CalculateExpectedPodCountFailed   Failed to calculate the number of expected pods:
          virtualmachineinstances.kubevirt.io does not implement the scale subresource
```

`maxUnavailable` across a group of VMs is therefore **not available on this platform**. The alternatives are one PDB per VM, selected on `vm.kubevirt.io/name`, or anti-affinity.

### A PDB does not stop an evacuation

The claim you will read everywhere is that a drain blocks until the PDB is satisfied. On a VM it does not, because the eviction never reaches the PDB check.

A correctly selected, single-VM PDB with `minAvailable: 1` reported `disruptionsAllowed: 0`, as it must, since there is exactly one pod and one is required. An eviction call against that VM's launcher pod was nonetheless intercepted, a migration was created, and the VM moved to another worker:
<!-- ev: pdb-evacuation -->

```
$ oc get pdb ha-vm-b-pdb -o jsonpath='{.status}'
{"expectedPods":1,"currentHealthy":1,"desiredHealthy":1,"disruptionsAllowed":0}

$ oc create -f - --raw ".../pods/virt-launcher-ha-vm-b-zgvjh/eviction" <<< '{...}'
Error from server: admission webhook "virt-launcher-eviction-interceptor.kubevirt.io" denied
the request: Eviction triggered evacuation of VMI "scratch-w3b-ha/ha-vm-b"

$ oc get vmim
kubevirt-evacuation-b5wtv   Succeeded   ha-vm-b        # moved anyway
```

KubeVirt's validating webhook on `pods/eviction` fires **before** the disruption controller's budget check, so the PDB was never consulted. That is the correct outcome for a VM -- you want it live-migrated, not held in place -- but it means **the PDB is not what protects your VM during maintenance**. `evictionStrategy` is. Treat a PDB on a VM as a guard against a *shutdown* path, and design your maintenance story around live migration and anti-affinity.

To list PDBs and read the three numbers that matter:

```bash
# List PDBs
oc get pdb -n my-project

# The three numbers that matter, in one line
oc get pdb -n my-project \
  -o custom-columns='NAME:.metadata.name,EXPECTED:.status.expectedPods,HEALTHY:.status.currentHealthy,ALLOWED:.status.disruptionsAllowed,REASON:.status.conditions[0].reason'
```

A PDB is usually described as roughly equivalent to vSphere HA **admission control** (an approximate mapping for orientation, not an IBM statement), and for ordinary pods that is fair. For VMs on this platform the analogy breaks: admission control genuinely reserves failover capacity, whereas a PDB on a virt-launcher pod is bypassed by the eviction interceptor and cannot be computed across a group at all. Reserve capacity with node count and anti-affinity, not with a PDB.

## Anti-Affinity Rules

To maximise availability, spread replicated VMs across different **nodes**. Kubernetes **pod anti-affinity** rules achieve this.

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: web-server-1
  namespace: my-project
  labels:
    app: web-server
spec:
  runStrategy: Always
  template:
    metadata:
      labels:
        app: web-server
    spec:
      affinity:
        podAntiAffinity:
          preferredDuringSchedulingIgnoredDuringExecution:
          - weight: 100
            podAffinityTerm:
              labelSelector:
                matchExpressions:
                - key: app
                  operator: In
                  values:
                  - web-server
              topologyKey: kubernetes.io/hostname
      domain:
        # ...
```

This rule tells the scheduler to prefer placing VMs labelled `app: web-server` on different nodes (`topologyKey: kubernetes.io/hostname`).

Two things about that manifest are easy to get wrong, and both matter. The `affinity` block sits under **`spec.template.spec`**, alongside `domain` -- it is part of the VMI spec, not of the VirtualMachine. And the label the selector matches has to be on **`spec.template.metadata.labels`**, not only on the VM's own metadata, because it is the launcher pod that carries it.

Two VMs written exactly as in that manifest and applied together landed on different workers on the first try:
<!-- ev: anti-affinity -->

```
$ oc get pods -o custom-columns='POD:.metadata.name,NODE:.spec.nodeName'
POD                           NODE
virt-launcher-ha-vm-a-mh7x5   kube-...-rovspoo-00000167
virt-launcher-ha-vm-b-zgvjh   kube-...-rovspoo-0000039f
```

You can use `requiredDuringSchedulingIgnoredDuringExecution` instead of `preferredDuringSchedulingIgnoredDuringExecution` if you want the rule to be mandatory: the VM will not be scheduled if the constraint cannot be met. On a three-worker cluster that is a real risk. A fourth VM in the group has nowhere to go and stays `Pending`, and during a drain a `required` rule can prevent the evacuation the drain is waiting for. This is reasoning, not a run. `preferred` is the safer default here.

### Zone spread is not an HA default

Do not reach for `topology.kubernetes.io/zone` as your HA default. Spreading VMs across zones is the obvious move for a stateless container workload, and the wrong default for virtual machines on ROVS. IBM's guidance ([Planning your OpenShift Virtualization deployment](https://cloud.ibm.com/docs/openshift?topic=openshift-virt-plan)) is that **"single-zone deployments are recommended for virtualization workloads because they minimize storage latency"**, and that **cross-zone storage replication can impact VM performance**. On top of that, **live migration is same-zone only**, so a VM set deliberately spread across zones cannot be evacuated across that spread. When IBM reloads a worker, the zone-spread VMs on it have fewer eligible destinations, not more.

Zone spread is a **blast-radius** pattern, not an availability pattern, and it is not disaster recovery either, because it does not survive losing the region. Use it when you have consciously accepted the storage latency and the maintenance cost, and remember that the ODF failure domain (`host` versus `zone`) is fixed when the cluster is built, so a multi-zone VM estate is a decision made at cluster creation, not at VM creation.

If the requirement is genuinely to survive losing a site, zone spread is the wrong tool. See [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md), which also explains why the ODF stretch cluster you may be reaching for -- the vSAN stretched cluster equivalent -- is not available on ROVS.

Pod anti-affinity is roughly equivalent to DRS anti-affinity rules (an approximate mapping for orientation, not an IBM statement). In vSphere, you create a VM/Host anti-affinity rule to prevent certain VMs from running on the same host. In OpenShift, you use `podAntiAffinity` with a label selector to achieve the same outcome. The zone caveat has a vSphere analogue too: a stretched cluster buys you site resilience at the cost of write latency and vMotion constraints, and it is chosen deliberately rather than as a default.

## Putting It All Together

These settings make up the HA configuration this page describes:

| Requirement | Configuration | VMware Equivalent |
|---|---|---|
| Enough storage headroom to survive maintenance plus a failure | **Six ODF nodes** for production rep3; single-zone clusters scale one node at a time | vSAN sized beyond FTT |
| Shared storage for migration and failover | `ocs-storagecluster-ceph-rbd-virtualization` (RWX + Block) | Shared datastore (vSAN, VMFS, NFS) |
| Restart after node failure | `runStrategy: Always` **plus** Node Health Check, or a runbook | HA restart policy |
| Graceful maintenance | `evictionStrategy: LiveMigrate` | DRS + maintenance mode |
| Taking a node out of service | Node Maintenance Operator (`NodeMaintenance` CR) | Host maintenance mode |
| Hardware remediation | **IBM's** -- `ibmcloud ks worker reload` / `replace` | Replace the failed host yourself |
| Spread across nodes | Pod anti-affinity on `kubernetes.io/hostname` | DRS anti-affinity rules |
| Migration domain | One zone, and one bare metal flavour | Cluster with a common EVC baseline |

Table: HA settings and their approximate VMware equivalents, for orientation, not an IBM statement

A PodDisruptionBudget is deliberately **not** in that list. It is worth setting for the shutdown paths, but it does not gate an evacuation and it cannot be computed across a group of VMs. See [PodDisruptionBudgets](#poddisruptionbudgets).

## Key Takeaways

| Concept | Summary |
|---|---|
| **Storage class** | `ocs-storagecluster-ceph-rbd-virtualization` on every VM disk. The generic RBD class is not validated by IBM for VMs and has no `krbd:rxbounce` — and it grants RWX, so an access-mode audit will not find it. This is the most consequential HA setting on ROVS. |
| **Six nodes, not three** | IBM's production floor for rep3 is six nodes. Three nodes has no headroom for a fix-pack reload plus one failure. |
| **VMs hang, they do not fail over** | With `min_size=2`, losing two of three copies makes Ceph block I/O to the affected placement groups. `runStrategy` cannot rescue a VM whose disk will not answer. |
| **runStrategy: Always** | Necessary but not sufficient. It restarts the VM on a healthy node -- a cold boot, not a failover -- but only once the failed `Node` object is gone, and on a stock ROVS cluster nothing removes it. There are five run strategies, not four; `Once` does not restart. |
| **No automatic remediation out of the box** | Machine API, Node Health Check and Self Node Remediation are all absent. Install NHC plus a remediator, or write the manual runbook. |
| **evictionStrategy: LiveMigrate** | Enables zero-downtime maintenance by live-migrating VMs during a drain. Needs RWX storage and a healthy worker in the same zone. |
| **Node lifecycle is IBM's** | Node Maintenance Operator for draining; `ibmcloud ks worker reload` / `replace` for the hardware. Do not design around `MachineHealthCheck`. |
| **Stay in one zone** | Single-zone is IBM's recommendation for virtualisation, live migration is same-zone only, and the ODF failure domain is fixed at deployment. |
| **PodDisruptionBudget** | Weaker than it looks on VMs. Select on `vm.kubevirt.io/name`; a group selector cannot be evaluated at all (`VirtualMachineInstance` has no `/scale`); and KubeVirt's eviction webhook runs before the budget check, so a PDB does not hold a VM in place during an evacuation. |
| **Pod anti-affinity** | Spread VMs across **nodes**. Zone spread is a blast-radius pattern with a performance and evacuation cost, not an HA default -- and not disaster recovery. |
| **None of this is DR** | Everything here protects against a node failing. Surviving the loss of the cluster or the region needs a second cluster in a second region. See [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md). |

Table: Summary of the HA concepts on this page

## Next steps

- [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md) -- Deep-dive into the migration mechanism used during maintenance.
- [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md) -- What none of this protects against: losing the cluster or the region. Cross-region replication with ODF Regional DR and RHACM, and the cost of it.
- [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md) -- The Ceph health alerting this page depends on.
- [51 -- Control VM access and tenant isolation on ROVS with RBAC](51-rbac-and-multitenancy.md) -- Control who can manage VMs and how tenants are isolated.
