# Update and maintain a ROVS cluster: workers, add-on, drains
<!-- evidence: executed cluster=rovs-prod date=2026-09-27 -->
<!-- style: v1 danger=4 reason="a reload takes a node's OSDs offline for 26 to 70 minutes in the measured runs; a CBR rule can leave a reloaded worker stuck for hours with storage on two copies; a reload stops VMs that were not drained first; a drain shuts down a VM that sets no evictionStrategy" -->

On ROVS, IBM updates the control plane and the virtualization operators. You reload workers one at a time, drain them first, and update ODF yourself.
<!-- ev: run-summary -->

![Diagram: the five steps of one worker reload, repeated for each worker: cordon, drain, reload, rejoin and check.](images/46/worker-reload-sequence.drawio.svg)

[Download the diagram](images/46/worker-reload-sequence.drawio.svg) to edit it in draw.io.

The diagram shows what happens after you start an update from the console or the CLI. For each worker, in turn: the node is cordoned, which marks it unschedulable. It is drained, and IBM does not wait for live migrations. It is reloaded with the new image. It rejoins and is uncordoned, and Ceph re-replicates data that fell behind. You check that `ceph status` is `HEALTH_OK` and that no pods are stuck on the node. An arrow then returns to step 1 for the next worker.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud. It runs on ROKS.
- **ROKS**: Red Hat OpenShift on IBM Cloud, the managed OpenShift underneath ROVS.
- **The add-on**: the `openshift-virtualization` cluster add-on that IBM installs and owns. It cannot be disabled and has no configuration options.
- **Fix pack**: a worker update that IBM publishes. A worker reload applies it.
- **Reload**: `ibmcloud ks worker reload`. It reimages a bare metal worker and reinstalls it with the latest patch version.
- **Cordon and drain**: a cordoned node is marked unschedulable. A drain evicts the pods from a node.
- **Eviction strategy**: the `evictionStrategy` setting on a VM. It decides whether the VM is live-migrated, shut down or left running when its node is drained.
- **VMI**: VirtualMachineInstance, the running instance of a VM.
- **ODF**: OpenShift Data Foundation, the storage add-on (`openshift-data-foundation`) that the workers' local NVMe disks sit under.
- **OSD**: a Ceph storage daemon. The OSDs of ODF run on the workers' local NVMe disks.
- **RWO and RWX**: ReadWriteOnce and ReadWriteMany, the access modes of a persistent volume claim (PVC).
- **CBR**: context-based restriction, an IBM Cloud rule that limits which addresses can reach a service such as the cluster API.
- **VNI**: a VPC network interface.
- **OLM**: Operator Lifecycle Manager, the OpenShift mechanism with install plans and subscriptions for operators.
- **MachineConfigPool (MCP)**: on a self-managed OpenShift cluster, an object that groups worker nodes and controls which configurations (kernel parameters, OS settings, kubelet config) are applied to them.

## How updates work on ROVS

ROVS runs on ROKS, so the update model differs from a self-managed OpenShift cluster. IBM manages more of it, including the virtualization operators themselves.

| Component | Who manages updates | How it works |
|---|---|---|
| Control plane (API server, etcd, controllers) | IBM | Automatically updated by IBM. You do not manage or patch control plane nodes. |
| Worker nodes (bare metal) | IBM and you | IBM publishes fix packs and versions. You schedule when workers are **reloaded**. |
| Virtualization, NMState and Node Maintenance operators | **IBM** | Owned by the `openshift-virtualization` add-on. Patch updates apply automatically; minor upgrades are a CLI command against the add-on, not OLM. |
| ODF | You | Updated as an add-on (`ibmcloud ks cluster addon update openshift-data-foundation`). |
| Guest OS inside VMs | You | Your responsibility, just like patching a VMware guest. |

Table: Who manages each part of a ROVS update

IBM handles what is roughly equivalent to vCenter upgrades and ESXi patching (an approximate mapping for orientation, not an IBM statement). You schedule the host reloads and patch the guests. Unlike a self-managed cluster, you do not manage the virtualization stack's own lifecycle.

## Control plane updates

IBM automatically updates the OpenShift control plane (API server, etcd, scheduler, controllers). These updates:

- Are rolled out by IBM on a regular schedule.
- Do not require downtime -- the control plane is highly available.
- Do not affect running VMs -- VMs run on worker nodes, not control plane nodes.

To see the current cluster version:

```bash
oc get clusterversion
```

You do not need to take any action for control plane updates.

## Reload a bare metal worker, not replace it

Worker updates affect your VMs, because the VMs run on the workers. IBM publishes updated images for the bare metal workers, and you control when they are applied.

Every ROVS worker is bare metal, so the difference between the two commands matters:

| Command | Applies to | What it does |
|---|---|---|
| **`ibmcloud ks worker reload`** | **VPC bare metal -- the ROVS case** | **Deletes the node's data** (IBM's words; three measured reloads kept the ODF disks, see [What a reload did to the ODF disks](#what-a-reload-did-to-the-odf-disks)), reimages it, and reinstalls with the latest patch version. The server itself stays. IBM: *"This action cannot be undone."* **This is how fix packs are applied to bare metal workers.** |
| `ibmcloud ks worker replace` | VPC virtual servers, or a hardware change | Deletes the worker and provisions a new one in its place. |

Table: Worker reload compared with worker replace

Both cordon the node and start evictions, but neither waits for live migrations to finish (see [Drain a worker before you reload it](#drain-a-worker-before-you-reload-it)), so the VM impact is the same. What differs is what happens to the machine and to the local NVMe disks underneath ODF.

!!! danger "A reload takes that node's OSDs offline for 26 to 70 minutes in the measured runs"
    "Reload" sounds like a reboot, but it is not one. IBM's description is *"Delete the data, reimage, and reinstall Kubernetes with the latest patch version... This action cannot be undone."* The node's OSDs go offline during a reload. In the first measured reload they were offline for 70 minutes (see [What a reload did to the ODF disks](#what-a-reload-did-to-the-odf-disks)).

Source: `ibmcloud ks worker reload --help`, and [the ks CLI reference](https://cloud.ibm.com/docs/openshift?topic=openshift-kubernetes-service-cli).

### What a reload did to the ODF disks

In the first reload, on a three-worker `bx2d.metal.96x384` ROVS cluster at worker version `4.21.33_1532_openshift` with no newer version pending, the data IBM deletes did **not** include the ODF disks. The worker's eight OSDs came back with the same IDs and the same on-disk identity, created the day before the reload. All placement groups were `active+clean` 32 seconds after the OSDs rejoined, with nothing rebuilt from the other nodes. The OSDs were **offline for 70 minutes**, 11:17 to 12:27 UTC, with Ceph on two copies throughout.
<!-- ev: reload-osds-offline -->

In the second reload, which applied a fix pack to a production worker going from `4.21.31_1530_openshift` to `4.21.33_1532_openshift`, the four OSDs kept their IDs, `osd_uuid` and `created_at` (15 September). Ceph was `HEALTH_OK` a minute after they rejoined. They were offline for about 26 minutes, 16:18 to 16:44 UTC.
<!-- ev: reload-osds-offline -->

The third reload applied a fix pack, `4.21.33_1532_openshift` to `4.21.37_1538_openshift`, on a cluster with `mx3d.metal.64x512` workers. The VMs were drained first (34 seconds, two VMs). The four OSDs (`osd.3`, `4`, `8`, `10`) came back under the same host with the same IDs, and `ceph osd tree` matched the tree taken before. Ceph was `HEALTH_OK` with 12 of 12 OSDs up, and no pod on the worker was stuck. The node was `Ready` 26 minutes after the reload began (07:10:29 to 07:36:20 UTC) and the OSD pods were running 31 seconds later. **The kernel's NVMe names changed:** `osd.3` moved from `nvme3n1` to `nvme4n1`, `osd.4` from `nvme0n1` to `nvme1n1`, `osd.8` from `nvme1n1` to `nvme2n1`, and `osd.10` from `nvme2n1` to `nvme3n1`. Rook still found each disk. IBM's status for the worker read "being provisioned and are not available in the cluster" for about 25 minutes, and the worker id stayed the same.
<!-- ev: reload-osds-offline -->

Reload one worker at a time. Two nodes reloaded at once on a three-node cluster leave one copy, and ODF's `min_size=2` then blocks I/O rather than serving it, so VMs hang. See [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md#three-nodes-or-six-both-numbers-are-ibms) and [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md).

### `ibmcloud ks worker update` refuses ROVS workers

With an update pending, `ibmcloud ks worker update` failed with `VPC worker nodes cannot be reloaded with this command. Instead, delete the worker node and then rebalance the worker pool by using the 'worker replace' command. (E4d01)`. On bare metal that advice means giving up the worker: `replace` deletes it and provisions a new one (see Table: Worker reload compared with worker replace). `ibmcloud ks worker reload` applied the pending fix pack instead.
<!-- ev: worker-update-refused -->

## A CBR rule on the cluster API can leave a reloaded worker stuck

!!! danger "A CBR rule on the cluster API can leave a reloaded worker stuck"
    A reload under a context-based restriction (CBR) rule on the cluster's Kubernetes API left one worker in `deploying` for almost five hours. While it was stuck, its OSDs and one Ceph monitor were down, so the cluster ran on two copies. Setting the rule to `disabled` released the worker.

The cluster's Kubernetes API has a CBR rule allowing only one workstation address, the cluster's VPC and the subnet's public gateway address (see [59 -- Design account and access for a ROVS cluster on IBM Cloud](59-account-and-access-design.md#2-a-context-based-restriction-does-not-cover-the-management-api)). Two workers were reloaded to the same fix pack under that rule:

| Worker | Reload started | Result |
|---|---|---|
| `...000001da` | 16:17 UTC | `Ready` at 16:43, 26 minutes |
| `...0000021e` | 16:49 UTC | **Stuck** in `deploying` for almost five hours, with IBM's message `Worker unable to talk to IKS servers. Please verify your firewall setup is allowing traffic from this worker`. IBM retried the reload once by itself, without success |

Table: Two reloads of workers under the same CBR rule
<!-- ev: cbr-stuck-reload -->

At 21:37 the rule was set to `disabled`. The stuck worker was `deployed` on the new fix pack at 21:42:52 and `Ready` at 21:43:54. The rule was enabled again at 21:43:55. Its OSDs kept their identity, and Ceph was `HEALTH_OK` at 21:45.
<!-- ev: cbr-stuck-reload -->

IBM's CBR service does not offer `report` mode for this rule. The `rule-update` call returned `The rule enforcement mode 'report' is not supported for service 'containers-kubernetes'`, so the only switch is `disabled`:

```bash
ibmcloud cbr rule-update <rule-id> ... --enforcement-mode disabled   # pass every other field unchanged
```

### Which reloads were blocked

Another project had a VPC network interface (a VNI, on VLAN 110) attached to the worker that stuck. A third reload that evening, of a worker with no VNI attached, finished in 35 minutes with the rule enabled. A fourth reload, of the worker that had stuck, with the other project's VNI attached to it again, this time as a floating VNI rather than one pinned to the worker, finished in 25 minutes with the rule enabled. So an attached floating VNI did not block the reload. A fifth reload of the same worker, with a VNI **pinned** to it as on the day it stuck, finished in 31 minutes with the rule enabled. So neither kind of VNI blocks a reload by itself.
<!-- ev: cbr-stuck-reload -->

One reload out of five was blocked by the rule. Neither a floating nor a pinned VNI reproduced it. Three things were true only of that reload: it changed the worker version (1530 to 1532), the worker was the active Submariner gateway, and a VM using the VNI was running on it when the reload began. No test told these three apart.
<!-- ev: cbr-stuck-reload -->

### What Activity Tracker shows

Activity Tracker records CBR decisions as `context-based-restrictions.policy.eval` events in the `global` location, so the event route must include `global`. With that in place, the log held 382 such events during the third reload. All of them were for two other rules in the account that were in `report` mode, and **none were for the enforced cluster API rule**, although it handled every `oc` command of the evening. What this rule blocks cannot be seen in that log.
<!-- ev: cbr-stuck-reload -->

## How a worker reload proceeds

1. IBM publishes a new worker version or fix pack.
2. You initiate the update via the IBM Cloud console or CLI.
3. Workers are updated one at a time:
   - The node is cordoned (marked unschedulable).
   - The node is drained -- but see [Drain a worker before you reload it](#drain-a-worker-before-you-reload-it): **IBM does not wait for live migrations.**
   - The worker is **reloaded** with the new image.
   - The worker rejoins the cluster and is uncordoned. Ceph re-replicates any data that fell behind.
4. Wait for `ceph status` to return to `HEALTH_OK` before starting the next worker.

The commands for this sequence:

```bash
# Check worker node versions
oc get nodes -o custom-columns=NAME:.metadata.name,VERSION:.status.nodeInfo.kubeletVersion,OS:.status.nodeInfo.osImage

# List workers and see whether an update is available
ibmcloud ks worker ls --cluster CLUSTER_NAME

# Reload one bare metal worker (cordons, drains, reloads)
ibmcloud ks worker reload --worker WORKER_ID

# Confirm storage is healthy again before moving on
oc rsh -n openshift-storage $(oc get pod -n openshift-storage -l app=rook-ceph-tools -o name) ceph status
```

### IBM's procedure for a worker that runs ODF

IBM documents a longer sequence for a bare metal worker that runs ODF ([IBM: Updating or replacing VPC worker nodes that use OpenShift Data Foundation](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift-storage-update-vpc)). For one worker at a time, after checking that `ocs-storagecluster` is `Ready` and Ceph is `HEALTH_OK`:

1. Cordon the node, then scale the `rook-ceph-mon`, `rook-ceph-osd` and crashcollector deployments on it to zero. IBM: *"Scaling down the `rook-ceph-mon`, `rook-ceph-osd`, and crashcollector deployments before draining ensures that these storage processes shut down cleanly instead of being forcibly evicted."*
2. Drain with `oc adm drain NODE_NAME --force --delete-emptydir-data --ignore-daemonsets`.
3. On bare metal only, wipe the node's NVMe disks (`wipefs`, `dd`, `sgdisk --zap-all`) and delete the node's `localvolumediscoveryresults` object.
4. Run `ibmcloud oc worker reload --worker NODE_NAME`.
5. After the node returns, check that the monitor and OSD pods are `Running`. If an OSD pod failed, remove it with the `ocs-osd-removal` job and delete any `Released` `localblock` volumes.

The sequence was run on one worker with no VMs on it, on the lab production cluster. Results:

| Step | Result |
|---|---|
| Scale down, then drain | Drain took 38 seconds. Ceph had 8 of 12 OSDs up and `HEALTH_WARN`, with 33% of objects on two copies, and kept serving I/O. |
| Wipe the NVMe disks | The worker has five NVMe devices. `nvme0n1` (447 GB) is the operating system disk with `/boot` on it. The four 7 TB disks `nvme1n1` to `nvme4n1` held the OSDs. IBM's example range `nvme{0..7}n1` includes `nvme0n1`, so the wipe list has to be built from the OSD volumes (the `nvme-eui.*` names under `/dev/disk/by-id`). |
| Reload | The node was `Ready` again 28 minutes after the command. |
| Monitor | Rook replaced the monitor that had been scaled down with a new one while the node was away: `mon-g` became `mon-i`. |
| Check the OSD pods | `osd-3` and `osd-10` restarted on their blank disks and failed in `Init:CrashLoopBackOff` (`expand-bluefs`). `osd-4` and `osd-8` stayed at 0 replicas. IBM says to stop and contact support if more than one OSD pod is not `Running`. |
| OSD removal job | `oc process -n openshift-storage ocs-osd-removal -p FAILED_OSD_IDS=3,4,8,10 -p FORCE_OSD_REMOVAL=true \| oc create -n openshift-storage -f -` removed all four. Without `-n openshift-storage` the job is created in the current project, `default` here, and never starts a pod. |
| Released volumes | No volume went to `Released`. The four local volumes became `Available`, so IBM's step to delete `Released` volumes had nothing to delete. |
| New OSDs | The Rook operator created the four new OSDs about 11 minutes after the removal job, after it stopped waiting for the deleted OSD deployment. They reused the IDs 3, 4, 8 and 10. |
| Finished | `HEALTH_OK` with 12 of 12 OSDs 1 hour 22 minutes after the scale-down. All 97 placement groups `active+clean` after 1 hour 30 minutes. |

Table: IBM's ODF worker update procedure on a worker with four OSDs

The OSDs were offline for about 80 minutes, against 70 and 26 minutes in the first two plain reloads in this chapter. The plain reloads rebuilt nothing. This sequence rebuilt about 230 GiB of data onto the four new OSDs.
<!-- ev: ibm-odf-worker-update -->

### Ceph can report slow operations on a monitor after a reload

After one reload, every OSD and pod was back, but Ceph stayed at `HEALTH_WARN` for 19 minutes with `2 slow ops ... mon.g has slow ops`. Monitor `g` ran on a different worker from the one reloaded. Deleting that monitor's pod cleared it: Rook recreated it, and Ceph was `HEALTH_OK` 43 seconds later.
<!-- ev: mon-slow-ops -->

```bash
oc -n openshift-storage delete pod -l app=rook-ceph-mon,ceph_daemon_id=<id>
```

Restart one monitor at a time, and only while the other monitors are in quorum.

## `Ready` is not the end of a reload

!!! warning "`Ready` is not the end of a reload. Check the node's pods too"
    A reloaded worker can report `Ready` while pods on it have not started, among them the storage pods, so its OSDs stay down.

In one reload the worker reported `Ready` 39 minutes after the reload began. Ten minutes later, 44 of its 58 pods still had not started, among them the storage pods, so its OSDs stayed down. Its events repeated `failed to add conmon to systemd sandbox cgroup: timed out` and `context deadline exceeded`. One `ibmcloud ks worker reboot` cleared it: every pod was running two minutes after the node came back, and all 24 OSDs were up. Ceph had also replaced a monitor that stayed out of quorum, and reached `HEALTH_OK` afterwards without help.
<!-- ev: ready-not-end -->

This did not recur on the next reload, a fix-pack reload on another cluster: the worker reported `Ready` 26 minutes after the reload began, and every pod on it was running a minute later, with no reboot. One of two reloads hit it.
<!-- ev: ready-not-end -->

Before you move to the next worker, check that nothing on the reloaded one is stuck:

```bash
oc get pods -A --field-selector spec.nodeName=NODE_NAME --no-headers | grep -vE "Running|Completed"
```

## Drain a worker before you reload it

!!! danger "A reload does not wait for VMs to live-migrate. Drain the worker yourself first"
    A fix-pack reload of a worker running nine live-migratable VMs stopped all nine VMs with the worker. No migration completed.

The reload ran on a production worker running nine VMs, all live-migratable, with OpenShift Virtualization's default migration limits (`parallelOutboundMigrationsPerNode: 2`, `parallelMigrationsPerCluster: 5`).

- 21:54:33 `ibmcloud ks worker reload`. The worker was cordoned within 16 seconds.
- 21:55:02 KubeVirt created one evacuation migration per VM. Two could start; seven waited.
- About 21:55:54 IBM reported `Attempting to stop worker`. By 21:56:59 the node was `NotReady`.
- **No migration completed.** All nine VMs stopped with the worker. The protected DR test VM was down for 32 minutes and restarted on another worker at 22:28, once IBM had brought the worker back.
<!-- ev: reload-no-vm-wait -->

So the VMs have to be off the worker before the reload starts. This worked on ROVS:

```bash
oc adm cordon <node>
oc adm drain <node> --ignore-daemonsets --delete-emptydir-data --pod-selector=kubevirt.io=virt-launcher
oc get vmi -A -o wide | grep <node>        # nothing left
ibmcloud ks worker reload --worker <worker-id>
```

In a later run on the same cluster, the `oc adm drain` command with `--pod-selector=kubevirt.io=virt-launcher` moved seven running VMs off a worker in **54 seconds**, 06:32:12 to 06:33:06 UTC. Every migration `Succeeded`, and no VM stopped. One side effect: the DR placement for a protected VM that moved reported `Protected=False` for 30 seconds, until its next capture of the VM definitions.
<!-- ev: reload-no-vm-wait -->

### A reload that kills a VM mid-migration can leave it unable to start

After the reload of the worker running nine VMs, one VM stayed in `Starting` for nine hours with `FailedCreate: active migration exists`. Its evacuation migration was stuck in `TargetReady`, marked for deletion but held by the finalizer `kubevirt.io/migrationJobFinalize`, and a `recover-kubevirt-evacuation-*` job kept failing its security check. What cleared it:

```bash
oc -n <ns> patch vmim <migration> --type merge -p '{"metadata":{"finalizers":null}}'
virtctl stop -n <ns> <vm> && virtctl start -n <ns> <vm>
```

## What happens to VMs during a worker update

VMs on the node being updated are affected as follows:

- **VMs with an effective `evictionStrategy: LiveMigrate` and RWX storage** are live-migrated to another node in the **same zone**. No downtime.
- **VMs with eviction set to `None`** are shut down. They restart on another node if their `runStrategy` is `Always` or `RerunOnFailure`.
- **VMs on RWO storage with an effective `evictionStrategy: LiveMigrate`** are **not** shut down: the eviction is refused and the VM keeps running, which stops the drain making progress. See [the eviction outcomes](#what-eviction-actually-does-to-a-non-migratable-vm).
- **VMs on RWO storage with `evictionStrategy: LiveMigrateIfPossible`** are shut down, and restart per their `runStrategy`.
- **VMs with `runStrategy: Manual`** are shut down and remain stopped until you manually restart them.

For zero-downtime worker updates, ensure all production VMs have:

- `evictionStrategy: LiveMigrate` -- or an inherited one; see [A VM that sets no `evictionStrategy`](#a-vm-that-sets-no-evictionstrategy).
- **`ReadWriteMany`/`Block` disks.** This is a property of the PVC, not of the class name: both RBD classes hand out RWX/Block by default.
- A healthy destination worker **in the same zone**, since live migration on ROVS is same-zone only.
- Enough spare capacity on remaining nodes to absorb migrated VMs.

Separately from the drain, put those disks on **`ocs-storagecluster-ceph-rbd-virtualization`**. That is not a migration precondition: a VM on the generic `ocs-storagecluster-ceph-rbd` class migrates. The generic class sets no `krbd:rxbounce` and is not validated by IBM for VM workloads, so it is a guest data-correctness exposure until you move off it. Check the class **name**, not the access mode ([35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#how-to-audit-for-it)).

Rolling worker updates are roughly equivalent to rolling ESXi upgrades in a vSphere cluster with DRS fully automated (an approximate mapping for orientation, not an IBM statement). The same principle applies on ROVS with the `LiveMigrate` eviction strategy, provided the PVC is RWX and a healthy same-zone worker can receive the VM.

### A VM that sets no `evictionStrategy`

!!! danger "A VM that sets no `evictionStrategy` is **shut down** on a cluster whose setting is `None`"
    On a second ROVS cluster, `hyperconverged/kubevirt-hyperconverged` read `evictionStrategy: None`, not `LiveMigrate`, and draining the node of a VM that set none destroyed and recreated the VM instead of migrating it.

On a second ROVS cluster, the cluster-wide setting read:

```bash
oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv \
  -o jsonpath='{.spec.evictionStrategy}{"\n"}'
# None
```

On a cluster running OpenShift Virtualization 4.21.17, the `HyperConverged` CRD says the opposite: *"Defaults to LiveMigrate with multiple worker nodes, None on single worker clusters,"* and the upstream project's documentation says the same ([HyperConverged cluster configuration](https://github.com/kubevirt/hyperconverged-cluster-operator/blob/release-1.19/docs/cluster-configuration.md)). So `None` is not the default on every cluster. Draining that VM's node with `None` in place produced **no migration object at all**. The `VirtualMachineInstance` was destroyed and recreated on another node with a new timestamp. The generic KubeVirt warning holds on a cluster whose setting reads `None`. Read yours first.
<!-- ev: no-evictionstrategy-default -->

The first cluster read side by side with it reported `LiveMigrate`, because someone had set it there. The second, untouched, reported `None`. Check your own cluster's value rather than inheriting either result, and see [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md#eviction-strategy) for which value to choose.
<!-- ev: no-evictionstrategy-default -->

## Operator updates: the add-on owns them

!!! warning "Do not manage the virtualization operators through OLM"
    On a self-managed cluster you would approve install plans and edit subscriptions. **On ROVS the `openshift-virtualization` add-on owns the virtualization stack's lifecycle.** The add-on is auto-enabled, **cannot be disabled**, and **has no configuration options**. Installing any of its operators from OperatorHub is blocked. Editing its subscriptions or approving its install plans by hand is at best pointless and at worst fights the add-on's reconciliation.

The add-on installs and manages exactly three operators:

| Operator | Namespace |
|---|---|
| OpenShift Virtualization (HyperConverged) | `openshift-cnv` |
| NMState | `openshift-nmstate` |
| Node Maintenance | `openshift-operators` |

Table: The three operators the add-on manages

A parent operator in `ibm-openshift-virt-operator` reconciles them from a mirrored catalogue (`custom-redhat-operators-openshiftvirt` in `openshift-marketplace`).

### Patch updates are automatic

IBM applies patch updates on the **`stable`** channel with **Automatic Approval**. IBM gives at least a week's notice before applying them. There is nothing for you to approve and no install plan to patch.

### Minor upgrades are a CLI command, and the cluster goes first

Minor upgrades are manual, and they are performed against the **add-on**, not through OLM:

```bash
# See the add-on and the versions available
ibmcloud ks cluster addon ls --cluster CLUSTER_NAME
ibmcloud ks cluster addon versions --addon openshift-virtualization

# Upgrade the add-on to a specific version
ibmcloud ks cluster addon update openshift-virtualization \
  --cluster CLUSTER_NAME --version VERSION
```

**The cluster must be upgraded first.** An add-on version supports the matching cluster version and the next higher one, so the sequence is: upgrade the cluster, then upgrade the add-on. Attempting it the other way round fails. IBM states the rule as quoted in [Where these come from](#where-these-come-from).

### Inspect the add-on

Read-only inspection is harmless:

```bash
# What versions are actually running
oc get csv -n openshift-cnv
oc get csv -n openshift-nmstate
oc get csv -n openshift-operators | grep node-maintenance

# The IBM parent resource
oc get ibmopenshiftvirtualizations.openshiftvirt.ibm.io -A
```

### Update ODF

ODF is a separate add-on and is **yours** to update:

```bash
ibmcloud ks cluster addon update openshift-data-foundation \
  --cluster CLUSTER_NAME --version VERSION
```

Plan an ODF upgrade like a worker reload: it restarts storage daemons, which takes copies offline while they come back.

### Impact on running VMs

Operator updates typically do not disrupt running VMs. The update process:

1. Deploys new operator controller pods.
2. Rolling-updates the `virt-handler` DaemonSet on each node.
3. Existing VMIs continue running -- they are not restarted.
4. New VMs use the updated components.

In rare cases, a major version upgrade may require VM restarts. The release notes will call this out explicitly.

The add-on arrangement is roughly equivalent to a managed vSphere service, rather than running VMware Update Manager yourself (an approximate mapping for orientation, not an IBM statement). The provider decides when the hypervisor management stack is patched and tells you in advance. You decide when the hosts are reloaded and when the guests are patched.

## Drain a node by hand

Outside IBM-managed worker updates, you may need to drain a node manually, for example to investigate a hardware issue or to isolate a node for debugging.

ROVS ships the **Node Maintenance Operator** as one of the three add-on managed operators. A `NodeMaintenance` custom resource cordons, drains and records why, and deleting it returns the node to service.
<!-- ev: nmo-installed -->

The same steps by hand with `oc adm`; this is what the operator does underneath.

```bash
# Step 1: Cordon the node (prevent new VMs from being scheduled)
oc adm cordon worker-node-1

# Verify the node is marked SchedulingDisabled
oc get node worker-node-1

# Step 2: Drain the node
oc adm drain worker-node-1 --ignore-daemonsets --delete-emptydir-data

# Step 3: Verify all VMs have migrated or stopped
oc get vmi -A -o wide | grep worker-node-1

# Step 4: Perform your maintenance

# Step 5: Uncordon the node
oc adm uncordon worker-node-1

# Verify the node is schedulable again
oc get node worker-node-1
```

The `--ignore-daemonsets` flag is required because DaemonSet pods (like `virt-handler`, `ovnkube-node`) run on every node and are not meant to be evicted. The `--delete-emptydir-data` flag allows eviction of pods that use `emptyDir` volumes (these volumes are ephemeral and will be lost).

Cordon plus drain is roughly equivalent to putting an ESXi host into maintenance mode, and `oc adm uncordon` to exiting maintenance mode (an approximate mapping for orientation, not an IBM statement).

### What happens to VMs during a drain

| VM configuration | Behaviour during drain |
|---|---|
| `evictionStrategy: LiveMigrate` on `ocs-storagecluster-ceph-rbd-virtualization` | Live-migrated to another node in the same zone (no downtime) |
| `evictionStrategy: LiveMigrate` on an RWO PVC | **The eviction is refused and the VM keeps running.** On 4.21.27 the `virt-launcher-eviction-interceptor.kubevirt.io` admission webhook denied the eviction with *"VMI ... is configured with an eviction strategy but is not live-migratable"*, and **no migration object was created at all**. The maintenance window stalls, because the pod the drain is trying to remove never goes. Red Hat describes the same outcome by a different mechanism -- *"a migration to remain in a `Pending` or `Scheduling` state"* ([Configuring VM eviction strategy](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/nodes), source module [`virt-configuring-vm-eviction-strategy-cli.adoc`](https://github.com/openshift/openshift-docs/blob/enterprise-4.21/modules/virt-configuring-vm-eviction-strategy-cli.adoc)). The consequence comes from either source and the mechanism from the measurement. `LiveMigrateIfPossible` is the value that degrades to a clean shutdown, also measured. |
| `evictionStrategy: LiveMigrate` on an RWX PVC on `ocs-storagecluster-ceph-rbd` | **Live-migrated, as in the first row.** The drain is not the problem with this class: IBM has not validated it for VMs and does not support it for them, and it sets no `krbd:rxbounce`. See [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class) |
| `evictionStrategy: LiveMigrate` but no healthy worker in the same zone | Migration cannot be scheduled; the drain blocks or the VM is shut down |
| No eviction strategy set on the VM | Follows the cluster-wide `HyperConverged` setting. With `None`, as read on the second cluster in [A VM that sets no `evictionStrategy`](#a-vm-that-sets-no-evictionstrategy), the VM is destroyed and recreated with no migration. With `LiveMigrate`, it behaves like the first row. See [A VM that sets no `evictionStrategy`](#a-vm-that-sets-no-evictionstrategy) and [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md#eviction-strategy). |
| `evictionStrategy: None` + `runStrategy: Always` | Shut down, then restarted on another node |
| `evictionStrategy: None` + `runStrategy: Manual` | Shut down, remains stopped |

Table: What a drain does to a VM, by VM configuration

The commands in the block at the start of this section were run on a worker holding 13 VMs. After `oc adm cordon`, `oc get node` showed `Ready,SchedulingDisabled`. The drain finished in 3 minutes 23 seconds and printed `node ... drained`. Step 3's `oc get vmi -A -o wide | grep` for the node returned nothing, because the VMs had moved. After `oc adm uncordon`, the node showed `Ready` and ODF returned to `HEALTH_OK` in about two minutes. Twelve VMs live-migrated with unchanged UIDs and one VM with `evictionStrategy: None` was recreated.
<!-- ev: drain-by-hand-run -->

## What eviction actually does to a non-migratable VM

The second row of Table: What a drain does to a VM, by VM configuration, comes from a measurement. A drain is a cordon followed by an eviction call per pod, so the eviction call on its own answers what a drain would do to one VM, without cordoning a worker that carries other tenants' production VMs. [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md#testing-the-drain-behaviour-without-draining-a-node) uses the same probe on a VM that *can* migrate.

The VM was a `cirros` container disk plus a **1Gi RWO Filesystem** DataVolume, which is what makes it non-migratable. The probe ran on OpenShift 4.21.27, in a scratch namespace deleted afterwards.

```
$ oc get vmi scratch-drainprobe-rwo -o jsonpath='{range .status.conditions[*]}{.type}={.status} reason={.reason}{"\n"}{end}'
Ready=True reason=
DataVolumesReady=True reason=AllDVsReady
LiveMigratable=False reason=DisksNotLiveMigratable
```

With `evictionStrategy: LiveMigrate` the eviction was denied:

```
$ oc create --raw "/api/v1/namespaces/scratch-drainprobe/pods/$POD/eviction" -f evict.json
Error from server: admission webhook "virt-launcher-eviction-interceptor.kubevirt.io" denied
the request: VMI scratch-drainprobe-rwo is configured with an eviction strategy but is not
live-migratable
```

The launcher pod stayed `Running`, the VMI stayed `Running` on the same node, and `oc get vmim` returned **no migration object at all**.

With `evictionStrategy: LiveMigrateIfPossible` the eviction succeeded:

```
$ oc create --raw "/api/v1/namespaces/scratch-drainprobe/pods/$POD/eviction" -f evict.json
{"kind":"Status","apiVersion":"v1","metadata":{},"status":"Success","code":201}
```

The launcher pod went `Terminating` and the VM was restarted by its `runStrategy: Always`. This is the clean shutdown Red Hat describes, and it avoids the stalled drain.

### What the probe measured

The probe measured the eviction outcome for both strategies, which is the decision a drain makes per pod. It did not run the node-level `oc adm drain`; [Drain a node by hand](#drain-a-node-by-hand) records one. From the denial with `LiveMigrate`, a drain that meets a `LiveMigrate` non-migratable VM cannot evict it, so the node does not empty and stays cordoned until you intervene.
<!-- ev: eviction-probe -->

One further difference: because nothing was cordoned, the `LiveMigrateIfPossible` VM restarted on the **same** node. Under a real drain the node is cordoned first, so it would restart elsewhere.
<!-- ev: eviction-probe -->

## Why MachineConfigPool is not the rollout control on ROVS

On a self-managed OpenShift cluster a MachineConfigPool groups worker nodes and controls which configurations are applied to them. When a MachineConfig changes, the MCP controller updates nodes in the pool one at a time, cordoning and draining each before applying the change, and `spec.maxUnavailable` sets how many go at once. Most OpenShift documentation assumes that model. **It is not the model on ROVS**, so do not write a maintenance runbook against it.

```bash
# On ROVS this returns "No resources found"
oc get mcp
```

There are no MachineConfigPools on a ROVS cluster, and `oc get mcp worker` fails. Do not plan a worker rollout around `maxUnavailable`: on ROVS there is no pool object to read it from. On a 4.21.27 ROVS cluster (offering `openshift-vs`):

```
$ oc get mcp
No resources found

$ oc get mcp worker -o jsonpath='{.spec.maxUnavailable}'
Error from server (NotFound): machineconfigpools.machineconfiguration.openshift.io "worker" not found

$ oc get machineconfig
error: the server doesn't have a resource type "machineconfig"
```

The `machineconfiguration.openshift.io` API *group* is served, and `machineconfigpools` and `machineconfignodes` are registered kinds. **No `MachineConfigPool` objects exist and `machineconfigs` is not a served resource at all.** The worker lifecycle on ROVS belongs to IBM, and it is driven by `ibmcloud ks worker reload|replace`, not by the Machine Config Operator. `ibmcloud ks worker update` is **classic-infrastructure only** (IBM: *"Update one or more worker nodes in a classic cluster"*), so it does not apply to a VPC bare metal ROVS cluster.

The rule is to update one worker at a time. Two nodes out at once on an ODF cluster means two sets of OSDs offline at once, which is how you reach the blocked-I/O condition described in [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md). You enforce that by pacing `ibmcloud ks worker reload` yourself, not by setting a field.

```bash
# Reload one worker, wait for it to return to Normal, then do the next.
# Note: `worker reload` takes no --cluster flag.
ibmcloud ks worker ls --cluster $cluster_name
ibmcloud ks worker reload --worker $worker_id
```

### The same result on a freshly built cluster

The absence of MachineConfigPools and of the `machineconfigs` resource was first seen on one long-lived cluster, where it could in principle have been that cluster's history rather than the offering. The same check on a freshly built ROVS cluster, before any workload touched it, returned:

```
$ oc get machineconfigpool
No resources found
```

So the absence was a property of the offering, not an accident.
<!-- ev: no-machineconfigpools -->

There is no pool to target and no resource to create, so a customer MachineConfig has nothing to apply to.
<!-- ev: no-machineconfigpools -->

## VMware mapping summary

| VMware concept | ROVS equivalent |
|---|---|
| vCenter auto-patching | IBM-managed control plane updates |
| ESXi host patching (rolling) | `ibmcloud ks worker reload`, one worker at a time |
| Replacing host hardware | `ibmcloud ks worker replace` |
| VMware Update Manager (VUM) | The `openshift-virtualization` add-on -- **IBM's**, not yours |
| ESXi maintenance mode | `NodeMaintenance` CR, or `oc adm cordon` + `oc adm drain` |
| Exit maintenance mode | Delete the `NodeMaintenance` CR, or `oc adm uncordon` |
| vMotion during maintenance | Live migration with `evictionStrategy: LiveMigrate` -- same zone, RWX storage |
| DRS automation during maintenance | Automatic migration of VMs with LiveMigrate eviction |
| Host profiles | No equivalent you control. `MachineConfig` / `MachineConfigPool` are absent on ROVS; host configuration is IBM's. |
| VUM baseline groups | Add-on versions; patch updates automatic on `stable` |

Table: An approximate mapping from VMware to ROVS for orientation, not an IBM statement

## Key takeaways

| Concept | Summary |
|---|---|
| **Virtualization operators** | Owned by the `openshift-virtualization` add-on. Patches are automatic on `stable`; minor upgrades are `ibmcloud ks cluster addon update`, after the cluster is upgraded. Do not use OLM install plans. |
| **Bare metal workers** | Updated by **reload**, not replace. One at a time; wait for `HEALTH_OK` between them. |
| **Zero-downtime maintenance** | An effective `evictionStrategy: LiveMigrate`, an **RWX/Block** PVC, and a healthy same-zone worker. Miss any one and the VM does not migrate. What happens then depends on the eviction strategy, not on the storage: `LiveMigrate` refuses the eviction and stalls the drain, `LiveMigrateIfPossible` and `None` power the VM off. The storage class **name** is not one of the three: a VM on the generic class migrates. Use `-virtualization` for data correctness and IBM support, not to survive a drain. |
| **Node draining** | `NodeMaintenance` CR from the Node Maintenance Operator, or `oc adm cordon` / `drain`. |
| **Guest patching** | Still entirely yours, including all guest OS licences. |

Table: Key takeaways for updates and maintenance

## Next steps

- [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md): send logs and metrics to IBM Cloud services.

## Where these come from

IBM statements on this page come from [Managing the OpenShift Virtualization add-on](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-addon-virtualization) (last updated 25 August 2026) and [the ROVS limitations page](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations), checked 10 September 2026. The add-on version rule is IBM's, verbatim: *"It is highly recommended to update the add-on version to match your cluster version for optimal compatibility and support"*, and a manual upgrade requires that *"you must first upgrade your Virtualization Service cluster to the target version"*. Red Hat statements come from the [4.21 virtualization guide](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/nodes).
