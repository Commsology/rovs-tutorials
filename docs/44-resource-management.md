# Set CPU, memory, quotas and placement for ROVS VMs
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-14 -->
<!-- style: v1 -->

How CPU and memory requests, limits, overcommit ratios, quotas and placement rules control where a ROVS VM runs, and how many workers a VM estate needs.

<!-- ev: how-checked -->

![Diagram: In the namespace my-namespace, a ResourceQuota and a LimitRange bound the VM my-vm. A nodeSelector keeps the VM on workers with the label node-role.kubernetes.io/vm-workloads.](images/44/quota-limits-placement.drawio.svg)

[Download the diagram](images/44/quota-limits-placement.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The `ResourceQuota` `vm-quota` caps the total CPU, memory and storage.
2. The `LimitRange` `vm-limits` sets defaults and maxima.
3. The VM `my-vm` has a `nodeSelector` for the workers.

## Terms used in this tutorial

- **Request and limit**: the minimum resources the scheduler guarantees to a VM, and the maximum the VM can consume.
- **Launcher pod** (virt-launcher pod): the pod that carries a VM. Its resource requests are what the scheduler counts against a node.
- **HyperConverged CR**: the `kubevirt-hyperconverged` resource in the `openshift-cnv` namespace, which holds `vmiCPUAllocationRatio`.
- **QoS class** (Quality of Service class): the class Kubernetes assigns to a pod from its requests and limits: Guaranteed, Burstable or BestEffort.
- **Taint and toleration**: a taint on a node repels every pod or VM that has no matching toleration.
- **ODF** (OpenShift Data Foundation): the storage on the cluster. On an ODF cluster the Ceph daemons run on the workers.
- **OSD** (object storage daemon): a Ceph daemon. The measurements in this page have one per NVMe disk.
- **N+1 and N+2**: a design with one or two spare nodes beyond the nodes the load needs.
- **ROKS**: Red Hat OpenShift on IBM Cloud, the managed OpenShift.

## CPU and Memory Requests and Limits

Every VM spec includes resource requests and limits for CPU and memory. These work the same way as for any Kubernetes workload, but the values map to vCPU and RAM for the VM.

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: my-vm
spec:
  template:
    spec:
      domain:
        cpu:
          cores: 4
          sockets: 1
          threads: 1
        resources:
          requests:
            memory: 4Gi
          limits:
            memory: 8Gi
```

Table: The resource fields of a VM and their approximate vSphere equivalents (an approximate mapping for orientation, not an IBM statement)

| Field | Meaning | VMware equivalent |
|---|---|---|
| `resources.requests.cpu` | Minimum CPU guaranteed to the VM | CPU Reservation |
| `resources.limits.cpu` | Maximum CPU the VM can consume | CPU Limit |
| `resources.requests.memory` | Minimum memory guaranteed to the VM | Memory Reservation |
| `resources.limits.memory` | Maximum memory the VM can consume | Memory Limit |
| `domain.cpu.cores` | Number of vCPUs exposed to the guest | vCPU count |

### `domain.resources` and `domain.memory.guest` are two different controls

The VM manifest at the start of this section uses `domain.resources`, which sets what the **launcher pod** asks the scheduler for. It is still accepted on OpenShift Virtualization 4.21 (KubeVirt v1.7.4) -- confirmed with `oc apply --dry-run=server`.

`domain.memory.guest` is the other one you will meet, and it sets what the **guest** sees. If you set only `domain.memory.guest`, KubeVirt derives the pod's memory request from it and adds its own overhead. If you set both, they can disagree. Pick one deliberately: `domain.memory.guest` when you care about what the VM has, `domain.resources` when you care about what the node reserves.

If you set `requests` equal to `limits`, the VM gets a **Guaranteed** QoS class -- its resources are fully reserved and cannot be overcommitted. If `requests` is less than `limits`, the VM gets a **Burstable** QoS class -- it can burst beyond its reservation but may be throttled or OOM-killed under contention.

Roughly equivalent to the vCenter reservation model (an approximate mapping for orientation, not an IBM statement): a VM with no reservation is fully overcommitted, a VM with reservation equal to its configured memory is like a Guaranteed QoS pod, and the Burstable class is like a VM with a partial reservation.

## Overcommit Ratios

By default, KubeVirt applies overcommit ratios so that VMs do not fully reserve the physical resources their vCPUs and memory represent. This is similar to how VMware clusters routinely run with more total vCPUs than physical cores (an approximate mapping for orientation, not an IBM statement).

### CPU Overcommit

The `vmiCPUAllocationRatio` determines how many physical CPU millicores are reserved per vCPU. The default is **10:1**, meaning a VM with 4 vCPUs only reserves 400m (0.4 physical cores) on the node.

```bash
# Check the current CPU allocation ratio
oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv \
  -o jsonpath='{.spec.resourceRequirements.vmiCPUAllocationRatio}'
```

On a ROVS 4.21 cluster, `vmiCPUAllocationRatio` was the only key set under `resourceRequirements`:

```
$ oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv \
    -o jsonpath='{.spec.resourceRequirements}'
{"vmiCPUAllocationRatio":10}
```

To change the ratio:

```bash
oc patch hyperconverged kubevirt-hyperconverged -n openshift-cnv --type merge \
  -p '{"spec":{"virtualization":{"vmiCPUAllocationRatio":5}}}'
```

A ratio of 5 means each vCPU reserves 200m of physical CPU. Lower ratios mean more physical CPU is reserved per vCPU (less overcommit, more predictable performance).

### The path is `spec.virtualization`, not `spec.resourceRequirements`

The HyperConverged CRD serves two versions. `v1beta1` carried this setting under `spec.resourceRequirements`; `v1`, which is the storage version and the one `oc` resolves to, carries it under **`spec.virtualization`**. Use the old path and the `jsonpath` returns empty while the patch lands on a field `v1` does not have. Source: [HyperConverged cluster configuration](https://github.com/kubevirt/hyperconverged-cluster-operator/blob/release-1.19/docs/cluster-configuration.md).

### Memory Overcommit

By default, memory is **not overcommitted** (1:1 ratio). The field is `spec.higherWorkloadDensity.memoryOvercommitPercentage` on the HyperConverged CR of OpenShift Virtualization 4.21.17, default `100` (read with `oc explain` and `oc get`; that schema has no `spec.virtualization` object). Red Hat's current page and the upstream project's document show the path as `spec.virtualization.higherWorkloadDensity`, so check the path on your own version with `oc explain hyperconverged.spec`. Set it to 150 and a guest sees 1.5x the memory its launcher pod requests. Red Hat documents this as an opt-in that needs swap provisioned on the workers, and only VM pods of the `Burstable` QoS class can use the swap; with no swap the settings have no effect. Use `spec.domain.memory.guest` in the VM manifest, because `spec.domain.resources.requests.memory` disables the overcommit. Red Hat warns that "Memory overcommitment can lower workload performance on a highly utilized system." ([Red Hat: configuring higher VM workload density](https://github.com/openshift/openshift-docs/blob/main/virt/post_installation_configuration/virt-configuring-higher-vm-workload-density.adoc)). Under memory pressure VMs can be OOM-killed.
<!-- ev: memory-overcommit-docs -->

`autoMemoryLimitsRatio` is not a HyperConverged field. The only thing of that name in the stack is a KubeVirt **namespace label**, `alpha.kubevirt.io/auto-memory-limits-ratio`, and it sets a limit rather than enabling overcommit. Source: [HyperConverged cluster configuration](https://github.com/kubevirt/hyperconverged-cluster-operator/blob/release-1.19/docs/cluster-configuration.md).

On the ROVS cluster used for the captures, `autoMemoryLimitsRatio` was not set at all: `resourceRequirements` contained only `vmiCPUAllocationRatio`. An absent key means the operator's own default applies, so confirm the behaviour you want rather than reading the absence as a value.

Roughly equivalent to the vSphere settings (an approximate mapping for orientation, not an IBM statement): CPU overcommit is the **vCPU:pCPU ratio** in a vSphere cluster, and memory overcommit is vSphere's transparent page sharing and memory ballooning. The difference is that Kubernetes does not have ballooning. If memory is overcommitted and contention occurs, the outcome is OOM killing rather than graceful reclamation.

## Resource Quotas

A **ResourceQuota** limits the total resources that all VMs (and other workloads) in a namespace can consume. This prevents a single team from consuming an outsized share of cluster resources.

```yaml
apiVersion: v1
kind: ResourceQuota
metadata:
  name: vm-quota
  namespace: my-namespace
spec:
  hard:
    requests.cpu: "32"
    requests.memory: 64Gi
    limits.cpu: "64"
    limits.memory: 128Gi
    persistentvolumeclaims: "20"
    requests.storage: 500Gi
```

```bash
# View quota usage
oc describe resourcequota vm-quota -n my-namespace
```

The quota was applied and described against a scratch namespace with no VM running. Every `Used` column read zero because nothing had claimed against it:
<!-- ev: resourcequota-describe -->

```
$ oc describe resourcequota vm-quota -n scratch-ch40-44
Name:                   vm-quota
Namespace:              scratch-ch40-44
Resource                Used  Hard
--------                ----  ----
limits.cpu              0     8
limits.memory           0     16Gi
persistentvolumeclaims  0     5
requests.cpu            0     4
requests.memory         0     8Gi
requests.storage        0     100Gi
```

`oc describe` reorders and renames the fields alphabetically by their `hard` key rather than echoing the YAML order. Expect that if you are diffing output against the ResourceQuota manifest.

Roughly equivalent to a resource pool limit in vCenter (an approximate mapping for orientation, not an IBM statement): a resource pool caps the total CPU and memory available to all VMs within it, and a ResourceQuota does the same for a namespace.

## Limit Ranges

A **LimitRange** sets default and maximum resource values for individual VMs (or pods) in a namespace. If a VM is created without explicit resource requests/limits, the LimitRange provides defaults.

```yaml
apiVersion: v1
kind: LimitRange
metadata:
  name: vm-limits
  namespace: my-namespace
spec:
  limits:
    - type: Container
      default:
        cpu: "2"
        memory: 4Gi
      defaultRequest:
        cpu: "1"
        memory: 2Gi
      max:
        cpu: "16"
        memory: 32Gi
      min:
        cpu: "500m"
        memory: 1Gi
```

This caps what a **launcher pod** may request. That is not the same as capping the VM's vCPU count, and the difference is a factor of `vmiCPUAllocationRatio`.

The LimitRange was applied and described against the scratch namespace:
<!-- ev: limitrange-describe -->

```
$ oc describe limitrange vm-limits -n scratch-ch40-44
Name:       vm-limits
Namespace:  scratch-ch40-44
Type        Resource  Min   Max   Default Request  Default Limit  Max Limit/Request Ratio
----        --------  ---   ---   ---------------  -------------  -----------------------
Container   memory    1Gi   32Gi  2Gi              4Gi            -
Container   cpu       500m  16    1                2              -
```

### A LimitRange does not cap vCPUs

At the default ratio of 10, a `max.cpu` of `"16"` permits a VM with **160 vCPUs**: the pod requests one tenth of what the guest is given, so the LimitRange sees 16 while the guest sees 160. If you need to cap vCPU count rather than scheduled CPU, a LimitRange is the wrong tool. Use a policy that inspects `spec.template.spec.domain.cpu` on the VirtualMachine itself.

The memory row has a related subtlety: guest RAM comes from the **request** (`spec.domain.memory.guest`, defaulting to `resources.requests.memory`), not the limit. A VM cannot burst its memory beyond its request the way a container can. The limit is only a cgroup ceiling on the launcher pod.

## Node Affinity

Node affinity rules control which worker nodes a VM can be scheduled on. This is useful when you have different hardware tiers (for example, nodes with NVMe storage vs nodes with standard disks) or need to comply with data residency requirements.

### nodeSelector (Simple)

```yaml
spec:
  template:
    spec:
      nodeSelector:
        node-role.kubernetes.io/vm-workloads: ""
```

This restricts the VM to nodes with the label `node-role.kubernetes.io/vm-workloads`.

### nodeAffinity (Advanced)

```yaml
spec:
  template:
    spec:
      affinity:
        nodeAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
            nodeSelectorTerms:
              - matchExpressions:
                  - key: topology.kubernetes.io/zone
                    operator: In
                    values:
                      - us-south-1
                      - us-south-2
          preferredDuringSchedulingIgnoredDuringExecution:
            - weight: 100
              preference:
                matchExpressions:
                  - key: node.kubernetes.io/instance-type
                    operator: In
                    values:
                      - bx2d.metal.96x384
```

The zone and flavour values in this example are placeholders. On the cluster used for the captures all three workers are `mx3d.metal.64x512` in `eu-de-3`:

```
$ oc get nodes -o jsonpath='{range .items[*]}{.metadata.labels.topology\.kubernetes\.io/zone}{"\n"}{end}' | sort -u
eu-de-3
$ oc get nodes -o jsonpath='{range .items[*]}{.metadata.labels.node\.kubernetes\.io/instance-type}{"\n"}{end}' | sort -u
mx3d.metal.64x512
```

With the placeholder zones left in, the VM never starts. It stays `ErrorUnschedulable`, with this event:

```
0/3 nodes are available: 3 node(s) didn't match Pod's node affinity/selector.
```

With the cluster's own values, `eu-de-3` and `mx3d.metal.64x512`, the VM ran in `eu-de-3`.
<!-- ev: node-affinity-run -->

Read both values off your own cluster before using them. A wrong zone in the `required` rule is loud, as shown. A wrong flavour in the `preferred` rule is silent, as the next heading describes.

### The instance-type value must be the dotted ROKS flavour name, and a wrong one fails silently

`node.kubernetes.io/instance-type` on a ROVS worker carries the **dotted** ROKS flavour name, not the hyphenated VPC bare metal *profile* name. On a live 4.21.27 ROVS cluster:

```
$ oc get nodes -L node.kubernetes.io/instance-type
NAME                       STATUS  ROLES   INSTANCE-TYPE
kube-...-rovspoo-00000167  Ready   worker  mx3d.metal.64x512
```

`bx2d-metal-96x384`, the hyphenated form, matches **no node**. See [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md) for the two naming schemes and why they are easy to confuse.

This is worse than an ordinary typo because the nodeAffinity example is `preferredDuringScheduling`. Nothing errors, nothing goes `Pending`, and no event is raised. The scheduler simply never applies the preference weight, and the VM lands wherever there is room while you believe it is pinned. A `required` rule would at least leave the VM `Pending` and get noticed.

Read the value off your own cluster rather than typing it:

```bash
oc get nodes -o jsonpath='{range .items[*]}{.metadata.labels.node\.kubernetes\.io/instance-type}{"\n"}{end}' | sort -u
```

### Pinning a VM to a set of zones is not the same as spreading it across them

The required zone rule in that example is a **residency** constraint: it keeps a VM inside a region's zones. That is a legitimate use. It must not become a habit of scattering VMs across zones for availability. On ROVS, **live migration works within one zone only**, so a VM that lands in `us-south-2` can only ever be evacuated to another `us-south-2` worker. See [Topology Spread Constraints](#topology-spread-constraints) below.

Node affinity on **instance type** is only useful if your cluster has more than one bare metal flavour. Mixing flavours creates migration domains, because a VM cannot always live migrate to a host with different CPU features.

Roughly equivalent to DRS VM-to-Host affinity rules (an approximate mapping for orientation, not an IBM statement): `requiredDuringScheduling` is a mandatory rule ("must run on"), and `preferredDuringScheduling` is a soft rule ("prefer to run on").

## Taints and Tolerations

Taints and tolerations work together to **reserve nodes** for specific workloads. A taint on a node repels all pods/VMs that do not have a matching toleration.

```bash
# Taint a node to reserve it for database VMs
oc adm taint nodes worker-node-3 workload=database:NoSchedule
```

A `NoSchedule` taint was applied to one worker of the three-worker lab cluster for a few minutes, then removed. Two small VMs were pinned to that worker with a `nodeSelector` on `kubernetes.io/hostname`. One had the toleration shown in the example after the bullets. The other had none.
<!-- ev: taint-noschedule -->

- The VM with the toleration was `Running` on the tainted worker about 20 seconds after creation.
- The VM without it stayed in `Scheduling`. Its `virt-launcher` pod stayed `Pending` with this event: `0/3 nodes are available: 1 node(s) had untolerated taint(s), 2 node(s) didn't match Pod's node affinity/selector.`
- A VM already running on that worker kept running. `NoSchedule` does not evict.
- After the taint was removed, the VM without the toleration started on that worker within 20 seconds.

A taint on a shared cluster removes that worker from every other team's scheduling, so apply it on a cluster you own.

Only VMs with a matching toleration can be scheduled on that node:

```yaml
spec:
  template:
    spec:
      tolerations:
        - key: workload
          operator: Equal
          value: database
          effect: NoSchedule
```

Roughly equivalent to a DRS host group with a mandatory VM-to-Host anti-affinity rule (an approximate mapping for orientation, not an IBM statement): the taint says "keep everything off this node unless it explicitly opts in."

## Topology Spread Constraints {#topology-spread-constraints}

Topology spread constraints distribute VMs across failure domains. For VMs on ROVS, the failure domain used in the example is the node. Spreading across zones carries costs for VMs, listed in the table under Why not spread across zones.

### The default: spread across nodes

```yaml
spec:
  template:
    spec:
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: DoNotSchedule
          labelSelector:
            matchLabels:
              app: web-tier
```

This spreads VMs labelled `app: web-tier` evenly across worker nodes. `maxSkew: 1` means the difference in VM count between any two nodes is at most 1. Every node in the zone remains a valid live-migration target, so this costs you nothing at maintenance time.

### Why not spread across zones

Spreading across `topology.kubernetes.io/zone` is the usual choice for a stateless container workload. Three facts count against it for virtual machines on ROVS:

Table: Reasons not to spread VMs across zones by default

| Reason | Consequence |
|---|---|
| IBM recommends single-zone deployments for virtualisation because they minimise storage latency, and states that cross-zone storage replication can affect VM performance ([Planning your virtualization cluster](https://cloud.ibm.com/docs/openshift?topic=openshift-virt-plan) -- read its applies-to block, which is 4.17+, not the ROVS 4.21 floor; see [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md)) | Every VM write pays a zone-crossing penalty |
| Live migration is **same-zone only** | A zone-spread VM set cannot be evacuated across its own spread; each VM's escape route is limited to its own zone |
| The ODF failure domain (`host` versus `zone`) is fixed when the storage cluster is deployed | Multi-zone is a decision made at cluster creation, not something a scheduling rule can undo |

Zone spread is a **disaster-recovery and blast-radius** pattern. Use it deliberately, for workloads where surviving the loss of a zone is worth the write latency and the reduced maintenance flexibility, and size each zone so that the VMs in it can still be evacuated *within* that zone.

```yaml
# DR pattern -- deliberate, not a default. Read the table above first.
spec:
  template:
    spec:
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: topology.kubernetes.io/zone
          whenUnsatisfiable: ScheduleAnyway
          labelSelector:
            matchLabels:
              app: web-tier
```

Roughly equivalent to DRS VM-to-VM anti-affinity rules (an approximate mapping for orientation, not an IBM statement): node-level spread is the everyday anti-affinity rule most vSphere administrators already run, and zone-level spread is closer to a stretched cluster, with real site resilience bought with write latency and constraints on where a VM can be moved.

## QoS Classes

Kubernetes assigns a Quality of Service class to each pod (including virt-launcher pods) based on its resource configuration:

Table: Kubernetes QoS classes and their behaviour under pressure

| QoS Class | Condition | Behaviour Under Pressure |
|---|---|---|
| **Guaranteed** | `requests` == `limits` for all containers | Last to be evicted; resources are fully reserved |
| **Burstable** | `requests` < `limits` | Can burst beyond its request; evicted before Guaranteed pods |
| **BestEffort** | No requests or limits set | First to be evicted; no resource guarantees |

Check the class of a VM's pod:

```bash
# Check the QoS class of a VM's pod
oc get pod -l vm.kubevirt.io/name=my-vm -o jsonpath='{.items[0].status.qosClass}'
```

`vm.kubevirt.io/name` is the selector to use, not `kubevirt.io/vm`. `kubevirt.io/vm` is not a label KubeVirt sets. It matches nothing and returns an empty result rather than an error, so the jsonpath above would fail with an index-out-of-range on a healthy VM. See [40 -- Manage the lifecycle of a VM on ROVS with virtctl](40-vm-lifecycle.md#starting-a-vm) for the full label set on a virt-launcher pod.

A VM built with `domain.memory.guest: 2Gi` and one core, with no explicit `resources` block, landed in **Burstable**. This capture of the launcher pod is from VM `scratch-w2c-vm-virt`:

```
$ oc get pod -l vm.kubevirt.io/name=scratch-w2c-vm-virt -o jsonpath='{.items[0].status.qosClass}'
Burstable

$ oc get pod -l vm.kubevirt.io/name=scratch-w2c-vm-virt \
    -o jsonpath='{.items[0].spec.containers[0].resources.requests}' | jq .
{
  "cpu": "100m",
  "memory": "2316Mi",
  "ephemeral-storage": "50M",
  "devices.kubevirt.io/kvm": "1",
  "devices.kubevirt.io/tun": "1",
  "devices.kubevirt.io/vhost-net": "1"
}
```

Two things show in that capture. The single vCPU requests **100m**, which is the 10:1 `vmiCPUAllocationRatio` in action. The memory request is **2316Mi for a 2Gi guest**: KubeVirt adds its own overhead for the QEMU process on top of what the guest sees, so a node's memory budget is not simply the sum of guest sizes.

Setting `resources.requests` **equal to** `resources.limits` for both CPU and memory gives **Guaranteed**, not Burstable. This was seen on `scratch-ch40-44-vm`, with 1 vCPU and a 2Gi guest, built with `domain.resources.requests` and `.limits` both set to `cpu: "1", memory: 2Gi`:
<!-- ev: qos-guaranteed -->

```
$ oc get pod -l vm.kubevirt.io/name=scratch-ch40-44-vm -o jsonpath='{.items[0].status.qosClass}'
Guaranteed

$ oc get pod -l vm.kubevirt.io/name=scratch-ch40-44-vm \
    -o jsonpath='{.items[0].spec.containers[0].resources}' | jq .
{
  "limits": {
    "cpu": "1",
    "devices.kubevirt.io/kvm": "1",
    "devices.kubevirt.io/tun": "1",
    "devices.kubevirt.io/vhost-net": "1",
    "memory": "2420Mi"
  },
  "requests": {
    "cpu": "1",
    "devices.kubevirt.io/kvm": "1",
    "devices.kubevirt.io/tun": "1",
    "devices.kubevirt.io/vhost-net": "1",
    "ephemeral-storage": "50M",
    "memory": "2420Mi"
  }
}
```

Setting an explicit CPU request bypasses the allocation ratio entirely: this VM requested a full `1` rather than the `100m` a bare `cores: 1` would have derived. The memory overhead KubeVirt adds on top of the 2Gi guest (`2420Mi` here against `2316Mi` in the Burstable capture) is not fixed. It varies slightly between otherwise-similar VMs, so do not treat either figure as exact.

### The pod's labels changed shape too, and that is expected

The virt-launcher pod of this VM carried `kubevirt.io/created-by`, `kubevirt.io/nodeName`, `kubevirt.io=virt-launcher`, `vm.kubevirt.io/name` and `vmi.kubevirt.io/id`, but **no `kubevirt.io/domain` label**. [40 -- Manage the lifecycle of a VM on ROVS with virtctl](40-vm-lifecycle.md#starting-a-vm) shows the same thing: no `kubevirt.io/domain` label at all, because that VM's template set no such label and the controller had nothing to copy. `kubevirt.io/domain` is optional and VM-defined, not controller-guaranteed (see [40 -- Manage the lifecycle of a VM on ROVS with virtctl](40-vm-lifecycle.md#starting-a-vm), Starting a VM). `vm.kubevirt.io/name` was present on both VMs here and is the one to select on.

## VMware Comparison Summary

Table: An approximate mapping from VMware concepts to ROVS, for orientation, not an IBM statement

| VMware concept | ROVS equivalent |
|---|---|
| CPU/Memory Reservation | `resources.requests` |
| CPU/Memory Limit | `resources.limits` |
| vCPU:pCPU ratio | `vmiCPUAllocationRatio` in HyperConverged CR |
| Memory overcommit (TPS, ballooning) | Memory overcommit ratio (less graceful -- OOM kill instead of ballooning) |
| Resource Pool limits | ResourceQuota |
| Resource Pool shares | Not directly equivalent (use requests to prioritise) |
| DRS VM-to-Host affinity | `nodeAffinity` (required/preferred) |
| DRS anti-affinity | Taints and tolerations / topology spread constraints on `kubernetes.io/hostname` |
| Stretched cluster | Zone-level topology spread -- a DR choice with a latency and migration cost, not an HA default |
| VM priority | QoS class (Guaranteed > Burstable > BestEffort) |

## How Many Nodes? A Worked Example {#how-many-nodes}

The question every migration asks first: *I have N VMs on vSphere -- how many workers do I need?*

Work it as **three independent constraints, and take the largest answer.** Storage, memory and CPU each give you a node count. The cluster has to satisfy all three, so the biggest one wins.

### The node you are sizing

These figures are for the `mx3d.metal.64x512` workers on the reference cluster, read from the machines themselves rather than the flavour name:

```
$ oc get node <node> -o jsonpath='cpu={.status.capacity.cpu} mem={.status.capacity.memory}'
cpu=64 mem=528071012Ki

$ oc debug node/<node> -q -- chroot /host lscpu | grep -E 'Thread|Core|Socket'
Thread(s) per core:   2
Core(s) per socket:   16
Socket(s):            2
```

**32 physical cores, 64 threads, ~503 GiB.** The `64` in the flavour name is threads, not cores. See [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md#step-3-choose-the-worker-flavor-flavor-names-versus-profile-names). Storage is four NVMe OSDs per node of 7,153 GiB each on this cluster.

**Subtract the platform first.** The measured overhead is **26.5 vCPU and 58.1 GiB per worker**, nearly all of it ODF (see [Sizing for Platform Overhead](#sizing-for-platform-overhead)). Use the measurement, not a model, and re-measure on your own flavour, because ODF's allocation scales with the number of OSDs. This figure is unreconciled against the per-namespace breakdown in that section and has not been re-measured.

### Constraint 1: storage

```
Raw per node        = 4 OSDs × 7,153 GiB              = 27.9 TiB
After 3-way replica = 27.9 ÷ 3                        =  9.3 TiB
Usable at 70%       = 9.3 × 0.70                      =  6.5 TiB per node
```

The 70% is not arbitrary and it is not spare capacity. It is what Ceph recovery consumes when a node goes away. [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) has the escalation: `CephOSDNearFull` at 75%, `nearfull` at 85%, backfill stops at 90%, writes blocked at 95%.

Do not size against 80% or 85% "operational" figures. Sizing material circulates that treats 80% as the backfill limit and 85% as read-only. Those are not the Ceph defaults, and the reference cluster overrides nothing, so the defaults apply. Sizing to them leaves you a full tier of headroom short at the moment you need it, which is a node failure.

For 1,700 VMs averaging 100 GB, with 10% growth and 15% virtualisation overhead (snapshots, clones, live-migration scratch, CDI temporary space):

```
(1,700 × 100 GB) × 1.10 × 1.15  =  210 TiB
210 ÷ 6.5                       =  33 nodes
```

### Constraint 2: memory

**Memory is not overcommitted.** KubeVirt requests the guest's full memory plus per-VM overhead, and memory overcommitment is off unless you turn it on (see [Memory Overcommit](#memory-overcommit)). So this constraint is close to arithmetic:

```
Per node for VMs = 503 GiB − 58.1 GiB platform  = 445 GiB
Per VM           = 7 GiB guest + ~0.3 GiB overhead = 7.3 GiB
Per node         = 445 ÷ 7.3                    = 60 VMs
1,700 ÷ 60                                      = 29 nodes
```

That per-VM overhead is roughly 220 MiB fixed (`virt-launcher`, `virtqemud`, QEMU base) plus 8 MiB per vCPU plus page tables at about 1 bit per 512 bytes of guest RAM. It is small per VM and it is not small across 1,700 of them: 1,700 × 300 MiB is half a terabyte.

### Constraint 3: CPU

ROVS ships `vmiCPUAllocationRatio: 10` ([CPU Overcommit](#cpu-overcommit)), so a 2-vCPU VM *requests* 200m:

```
Per node for VMs = 64 − 26.5 platform  = 37.5 vCPU of requests
Per VM           = 2 vCPU ÷ 10         = 0.2
Per node         = 37.5 ÷ 0.2          = 187 VMs
1,700 ÷ 187                            = 10 nodes
```

Treat that as a scheduling ceiling, not a performance answer. At 10:1 the scheduler will happily pack VMs that then contend for real cores. If your workload is CPU-bound, size on physical cores and a hyperthreading multiplier of about 1.25 instead. Intel's claim is "up to 30%", and the second thread never gives a full core.

## Take the Largest Constraint, Then Add for Failure

```
Storage 33 · Memory 29 · CPU 10   →   33 nodes
```

In this example storage binds, memory is close behind, and CPU is not the constraint at all.

Now add failure headroom. The test is not "does it fit" but **"does it still fit with nodes gone"**, against both the memory limit and the 70% Ceph figure:

```
33 nodes + N+2   =  35 nodes
Two nodes lost   →  1,700 ÷ 33 ≈ 52 VMs/node   (memory 85% — fits)
                    210 TiB across 33 nodes     (Ceph 69% — fits)
```

!!! danger "N+2, not N+1, and the reason is bare metal replacement time"
    N+1 tolerates a failure. It does not tolerate a failure **during planned maintenance**, which is
    when you are already a node down. On VPC bare metal a replacement is measured in hours, not the
    minutes a VSI takes, so the window you are exposed for is long. [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md#three-nodes-or-six-both-numbers-are-ibms)
    has IBM's own N+2 reasoning for ODF.

### What is measured here and what is assumed

The node cores, threads and memory, the OSD count and size, the platform overhead of 26.5 vCPU and 58.1 GiB, `vmiCPUAllocationRatio: 10` and the Ceph thresholds in [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) come from the reference cluster.
<!-- ev: sizing-measured-vs-assumed -->

The following are assumptions, because they are yours: 1,700 VMs, 100 GB and 7 GiB averages, 2 vCPU, 10% growth, 15% virtualisation overhead. Substitute your own from a vSphere inventory export. The averages are the weakest part of any sizing: a handful of very large VMs changes the answer more than the ratios do, so check the distribution, not just the mean.

## Sizing for Platform Overhead

Do not plan VM capacity against a worker's full CPU and memory. Each bare metal worker also runs OpenShift itself, the virtualisation stack, OVN, and, on an ODF cluster, the Ceph daemons, whose allocation is set by the **Performance** resource profile ROVS selects by default.

On a ROVS 4.21 cluster, platform overhead was about 26 vCPU and 58 GiB per worker. IBM's planning page says: *"When planning VM resources, reserve approximately 10 vCPU and 32 GB RAM per node for system overhead."* ([IBM: Planning your OpenShift Virtualization deployment](https://cloud.ibm.com/docs/openshift?topic=openshift-virt-plan)). That page is written for OpenShift Virtualization on VPC clusters, not for ROVS. On the lab cluster the four OSDs on each worker request 4 CPU and 8 Gi each under the `performance` profile, so 16 vCPU and 32 GiB of the measured overhead are Ceph alone ([78 -- Measure and tune ODF storage performance for ROVS VM disks](78-odf-storage-performance.md)). The measured 26 vCPU and 58 GiB is unreconciled against the per-namespace breakdown in this section and has not been re-measured.
<!-- ev: platform-overhead -->

### `allocatable` will not tell you this, and that is the trap

The kubelet reserves almost nothing on these workers, so `allocatable` looks like the whole machine:

```
$ oc get nodes -o custom-columns=NAME:.metadata.name,CPU:.status.capacity.cpu,ALLOC_CPU:.status.allocatable.cpu
NAME                       CPU   ALLOC_CPU
kube-...-rovspoo-00000167  64    63760m
kube-...-rovspoo-000002a1  64    63760m
kube-...-rovspoo-0000039f  64    63760m
```

240 millicores were held back out of 64 cores. **The platform's real cost is in pod *requests*, not in the allocatable figure**, so sizing against `allocatable` overstates what you have by roughly 40% of CPU on this cluster.

The memory columns in that command are worth omitting: `allocatable.memory` renders as a milli-byte quantity such as `522579521208320m`, which is technically correct and unreadable. Use `oc describe node` for memory.

What was requested on a near-idle worker:

```
$ oc describe node kube-...-rovspoo-000002a1 | grep -A6 "Allocated resources"
Allocated resources:
  Resource   Requests           Limits
  --------   --------           ------
  cpu        27885m (43%)       45070m (70%)
  memory     72269923364 (13%)  78271354Ki (15%)
```

Broken down by namespace, and with the two test VMs on that node subtracted, the platform accounted for **26.5 vCPU and 58.1 GiB**. Almost all of it is ODF:

```
namespace                             pods   cpu req   mem req
openshift-storage                       24   24.09     49.2 GiB
openshift-mtv                            3    0.51      0.3 GiB
openshift-frr-k8s                        2    0.26      0.5 GiB
kube-system                              8    0.25      0.4 GiB
openshift-monitoring                    11    0.15      1.9 GiB
openshift-ovn-kubernetes                 1    0.08      1.8 GiB
... everything else                          < 0.6      < 4  GiB
```

### This breakdown does not reconcile with the 26.5 vCPU figure

Summed, this table's rows come to at most 25.94 vCPU, short of the 26.5 vCPU it is offered as explaining. An attempt to reproduce the aggregate figure ran into an unresolved discrepancy between `oc describe node`'s own "Allocated resources" total and this from-scratch per-namespace sum. Rather than publish a number that does not reconcile, this table is the prior session's measurement. Re-measure before depending on either number.

**ODF alone was up to 24 vCPU and 49 GiB per worker** under the Performance resource profile ROVS selects by default. "Up to", because placement is uneven: summing effective pod requests for `openshift-storage` across the three workers of this cluster gave **24.09 / 22.91 / 19.80 vCPU** and **49.19 / 46.29 / 39.41 GiB**. The node in the per-namespace breakdown is the busiest, which is the right one to size against, but do not assume every worker carries the same load.

## ODF Overhead on a Second Cluster and in Published Sources

The same count was repeated on the lab production cluster: three `mx3d.metal.64x512` workers, four NVMe OSDs each (12 in total), resource profile `performance`, `vmiCPUAllocationRatio` 10, **no VMs running**. These are summed pod requests per worker, counted from scratch for every running pod:
<!-- ev: second-cluster-sizing -->

Table: Summed pod requests per worker on the second cluster

| Worker | ODF (`openshift-storage`) | Everything else | Platform total |
|---|---|---|---|
| 1 | 23.8 vCPU, 48.0 GiB | 4.9 vCPU, 14.2 GiB | **28.7 vCPU, 62.2 GiB** |
| 2 | 18.3 vCPU, 36.1 GiB | 5.5 vCPU, 16.8 GiB | 23.8 vCPU, 52.9 GiB |
| 3 | 24.6 vCPU, 50.2 GiB | 4.2 vCPU, 10.4 GiB | 28.7 vCPU, 60.6 GiB |

Actual use on the same workers was 2-3 cores each (`oc adm top nodes`). **Requests are what the scheduler reserves, and they are what you size against.** The ODF figures agree closely with the first cluster's. Both show the same uneven placement, and both put the busiest worker at about 24 vCPU and about 50 GiB for ODF alone.

### What the published sources say

Per worker, for four NVMe OSDs:

Table: Published CPU and memory figures per worker for four NVMe OSDs, against the measurement

| Source | CPU | Memory | How it compares |
|---|---|---|---|
| **Ceph** -- [hardware recommendations](https://docs.ceph.com/en/latest/start/hardware-recommendations/) | 20-24 | 32 GiB, plus the monitor and manager | **Closest to the measurement.** |
| **Red Hat ODF 4.21** -- [planning guide](https://docs.redhat.com/en/documentation/red_hat_openshift_data_foundation/4.21/html-single/planning_your_deployment/index), section 7.3 | about 16 | about 39 GiB | CPU about a third low. |
| **IBM** -- [ODF on VPC clusters](https://cloud.ibm.com/docs/openshift?topic=openshift-deploy-odf-vpc) | 16 minimum | 64 GB minimum | A floor for the whole worker, not an ODF figure. |

How each row was derived:

- **Ceph** ([hardware recommendations](https://docs.ceph.com/en/latest/start/hardware-recommendations/)) does not give a fixed figure per disk any more. It says *"with NVMe OSD drives, Ceph can easily utilize five or six cores on real clusters and up to about fourteen cores on single OSDs in isolation"*, and it counts hyperthreads as cores. Four OSDs times five or six gives 20-24. For memory it recommends *"total server RAM is greater than (number of OSDs * osd_memory_target * 2)"*, with `osd_memory_target` defaulting to 4 GiB -- 32 GiB for four OSDs.
- **Red Hat** publishes cluster-wide totals for a three-node internal cluster: 30 CPU and 72 GiB for the base services with one set of three devices, plus 6 CPU and 15 GiB for each additional set of three. Four OSDs per worker is four sets: 48 CPU and 117 GiB, or about 16 CPU and 39 GiB per worker. Its separate table for the **Performance** profile gives 45 CPU and 96 GiB, but only for the base services, and it does not say what each additional device set costs under that profile. That gap is the likely reason the measurement is higher.
- **IBM** ([ODF on VPC clusters](https://cloud.ibm.com/docs/openshift?topic=openshift-deploy-odf-vpc)) requires *"a minimum of 16 CPUs and 64 GB RAM"* per worker to deploy ODF, and recommends the `performance` profile. It publishes no figure for what ODF itself consumes.

### Where the ODF figure comes from

Broken down by component on the same cluster, the same day:

Table: ODF pod requests by component on the second cluster

| Component | Pods | Requests each | Total |
|---|---|---|---|
| OSD (one per NVMe disk) | 12 | **4 vCPU, 8 GiB** | 48.6 vCPU, 96.6 GiB |
| Monitor | 3 | 1.6 vCPU, 3 GiB | 4.7 vCPU, 9.1 GiB |
| Metadata server (CephFS) | 2 | 3 vCPU, 8 GiB | 6.0 vCPU, 16.0 GiB |
| Manager | 2 | 1.6 vCPU, 2.1 GiB | 3.2 vCPU, 4.2 GiB |
| CSI plugins and the rest | -- | small | under 3 vCPU |

The OSDs dominate, and under the Performance profile each one reserves a fixed 4 vCPU and 8 GiB. On this cluster, four OSDs per worker at 4 vCPU and 8 GiB each, plus 5-8 vCPU for that worker's share of the monitor, manager and metadata servers, adds up to 21-24 vCPU per worker, which matches the measurement. Ceph's guidance lands in the same place. Red Hat's formula understates CPU for this configuration by about a third.

This sum was taken on one flavour (four NVMe disks per worker, Performance profile), on two clusters. It was not taken on a flavour with a different number of NVMe disks or a different CPU count, so do not assume it predicts the reservation there. Take the same breakdown on your own flavour.

## Measure the Overhead on Your Own Cluster

The reservation scales with the number of NVMe drives, and therefore OSDs, on each node. Measure it on your own cluster, on every worker, rather than carrying these numbers across:

```bash
# What is already requested on a node -- the number that matters
oc describe node WORKER_NAME | grep -A8 "Allocated resources"

# Where it is going
oc get pods -A --field-selector spec.nodeName=WORKER_NAME \
  -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name \
  | sort | uniq -c | sort -rn | head
```

Then leave headroom on top of that for **live migration**: when a worker is reloaded, its VMs have to fit somewhere else in the same zone. A cluster running at 95% of allocatable memory cannot be maintained without powering VMs off. With three workers and ~26 vCPU of platform overhead on each, an N+1 design has to fit every VM from one worker into the ~38 vCPU of headroom left on another.

Roughly equivalent to reserving for ESXi and vSAN overhead, plus the N+1 slack that HA admission control enforces in vSphere (an approximate mapping for orientation, not an IBM statement). Here nothing enforces it, so you size for it.

## Next steps

- [45 -- Troubleshoot ROVS VMs, networks and storage with IBM topics](45-troubleshooting.md): diagnose faults on the cluster and its VMs.

## Where these come from

- [HyperConverged cluster configuration](https://github.com/kubevirt/hyperconverged-cluster-operator/blob/release-1.19/docs/cluster-configuration.md)
- [Red Hat: configuring higher VM workload density](https://github.com/openshift/openshift-docs/blob/main/virt/post_installation_configuration/virt-configuring-higher-vm-workload-density.adoc)
- [Planning your virtualization cluster](https://cloud.ibm.com/docs/openshift?topic=openshift-virt-plan)
- [hardware recommendations](https://docs.ceph.com/en/latest/start/hardware-recommendations/)
- [planning guide](https://docs.redhat.com/en/documentation/red_hat_openshift_data_foundation/4.21/html-single/planning_your_deployment/index)
- [ODF on VPC clusters](https://cloud.ibm.com/docs/openshift?topic=openshift-deploy-odf-vpc)
