# Learn OpenShift concepts for VMware admins on ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-11-03 note="Every command block run against a CentOS Stream 9 VM; see evidence commands-run." -->
<!-- style: v1 -->

OpenShift and Kubernetes concepts you need before creating VMs on ROVS, each set beside the VMware idea it most resembles, with the `oc` and `virtctl` commands.

Each VMware comparison on this page is an approximate mapping for orientation, not an IBM statement. The comparisons agree with [03 -- Map VMware concepts to OpenShift Virtualization on ROVS](03-vmware-to-openshift-concept-map.md).
<!-- ev: consistency-check -->

The command blocks show the form of each command. Replace names such as `my-vm` and `my-vms` with your own.

## Terms used in this tutorial

- **ROVS**: the abbreviation this page uses for OpenShift Virtualization Service. A ROVS cluster is an OpenShift Virtualization Service cluster.
- **Namespace**: a logical boundary inside a Kubernetes cluster. OpenShift calls a namespace a **Project**: a namespace with some extra metadata and default policies.
- **Pod**: the smallest schedulable unit in Kubernetes. It wraps one or more containers that share networking and storage.
- **virt-launcher pod**: the pod that every running VM lives inside.
- **Service**: a stable network endpoint that routes traffic to one or more pods.
- **Route**: an OpenShift-specific resource that exposes an HTTP/HTTPS endpoint externally through the cluster's ingress router.
- **Operator**: a piece of software that extends Kubernetes to manage a specific application or capability.
- **CRD** (Custom Resource Definition): the schema that defines a new resource type.
- **Label** and **selector**: a label is a key-value pair attached to a resource. A selector is a query that matches resources by their labels.
- **Reconciliation loop** (also called the control loop): controllers continuously compare the desired state you declare with the actual state and act to make them match.

## Projects and Namespaces

A **Namespace** is a logical boundary inside a Kubernetes cluster. In OpenShift, namespaces are called **Projects** (a Project is a namespace with some extra metadata and default policies).

Roughly equivalent to a combination of a **Resource Pool** and a **VM Folder** in vCenter (an approximate mapping for orientation, not an IBM statement). A namespace groups related resources together, and you can apply resource limits and access controls at the namespace level.

Key points:

- Every resource you create (VM, network, storage claim) lives in a namespace.
- Users can be granted access to specific namespaces using RBAC, just as vCenter permissions are scoped to folders or resource pools.
- Resource Quotas on a namespace cap total CPU, memory, and storage usage, similar to resource pool limits.
- Namespaces scope names, RBAC and quotas. They do not isolate network traffic by default: a pod accepts connections from any source, including pods in other namespaces, until a NetworkPolicy selects it ([Kubernetes: Network Policies](https://kubernetes.io/docs/concepts/services-networking/network-policies/)).
<!-- ev: namespace-isolation -->

```bash
# List all projects you have access to
oc get projects

# Create a new project
oc new-project my-vms

# Switch to a project (sets your working context)
oc project my-vms
```

A common pattern is one namespace per application team or environment (dev, staging, prod), each with its own quotas and RBAC bindings.

## Pods

A **Pod** is the smallest schedulable unit in Kubernetes. It is a wrapper around one or more containers that share networking and storage.

There is no direct VMware equivalent to a pod. The closest analogy is a lightweight VM that runs one process (an approximate mapping for orientation, not an IBM statement).

For OpenShift Virtualization, **every running VM lives inside a pod**, specifically a `virt-launcher` pod. When Kubernetes schedules a pod, it decides which physical node your VM runs on. Roughly equivalent to DRS deciding which ESXi host runs a VM (an approximate mapping for orientation, not an IBM statement).

Key points:

- Pods are ephemeral by default. If a pod dies, Kubernetes can create a new one.
- A VirtualMachine resource manages the lifecycle of its virt-launcher pod automatically. You interact with the VM, not the pod directly.
- You can view the virt-launcher pod for debugging, but day-to-day you work with VirtualMachine resources.

```bash
# List pods in the current namespace
oc get pods

# List virt-launcher pods (running VMs) across all namespaces
oc get pods -A -l kubevirt.io=virt-launcher

# View details of a specific pod
oc describe pod <pod-name>

# View pod logs (useful for troubleshooting VM boot issues)
oc logs <virt-launcher-pod-name>
```

## Services and Routes

**Services** and **Routes** control how traffic reaches your workloads.

### Services

A **Service** is a stable network endpoint that routes traffic to one or more pods. Pods come and go, but a Service provides a consistent IP address and DNS name.

Roughly equivalent to an **NSX load balancer VIP** or a **virtual server** that fronts a pool of VMs (an approximate mapping for orientation, not an IBM statement). The key difference is that Services are built into the platform and require no additional configuration.

There are several Service types, shown in the table.

Table: Service types and the VMware term each resembles (an approximate mapping for orientation, not an IBM statement).

| Service Type | Description | VMware Equivalent |
|---|---|---|
| `ClusterIP` | Internal-only IP, reachable within the cluster | Internal NSX load balancer |
| `NodePort` | Exposes a port on every node's IP | NAT rule on every host |
| `LoadBalancer` | Provisions an external IBM Cloud load balancer | External NSX or F5 load balancer |

For VMs, you typically use Services when you want other workloads inside the cluster to reach your VM on a specific port.

### Routes

A **Route** is an OpenShift-specific resource that exposes an HTTP/HTTPS endpoint externally through the cluster's ingress router. It maps an external hostname to an internal Service.

Roughly equivalent to an **NSX load balancer L7 rule** or a reverse proxy rule (an approximate mapping for orientation, not an IBM statement).

```bash
# List services in the current namespace
oc get svc

# List routes
oc get routes
```

For VM workloads, you will more commonly use direct network connectivity through CUDNs and localnet (covered in the networking tutorials) than Services and Routes. Services and Routes are still fundamental to how OpenShift networking works.

## Operators and Custom Resource Definitions (CRDs)

!!! note "Three operators on ROVS are not yours to install"
    On an OpenShift Virtualization Service cluster, the `openshift-virtualization` add-on installs and manages **OpenShift Virtualization**, **NMState** and **Node Maintenance**. Installing any of those three from OperatorHub is **blocked**, the add-on cannot be disabled, and it has no configuration options. Patch updates arrive automatically on the `stable` channel.

    Every other operator — MTV, OADP, Kasten and the rest — installs from OperatorHub the normal way, and you own its lifecycle. So the OLM concepts in this section still matter; they just do not apply to the virtualisation stack itself.

An **Operator** is a piece of software that extends Kubernetes to manage a specific application or capability. It watches for custom resources and takes action to reconcile the desired state you declare.

A **Custom Resource Definition (CRD)** is the schema that defines a new resource type. Once a CRD is installed, you can create instances of that resource just like built-in resources (pods, services, and so on).

Operators are roughly equivalent to **vCenter plugins** combined with **automation**, but declarative rather than imperative (an approximate mapping for orientation, not an IBM statement). Two examples:

- The OpenShift Virtualization operator installs the CRDs for `VirtualMachine`, `VirtualMachineInstance`, and related resources. It also deploys and manages virt-controller, virt-handler, and virt-api.
- The ODF operator installs the CRDs for `StorageCluster`, `CephBlockPool`, and others, and manages the entire Ceph storage stack.

The difference from VMware plugins is that operators follow the Kubernetes pattern: you declare what you want (a `VirtualMachine` resource), and the operator continuously works to make it happen and keep it in that state.

```bash
# List installed operators
oc get csv -A

# List all CRDs (there will be many -- filter to find relevant ones)
oc get crd | grep kubevirt
oc get crd | grep ceph
oc get crd | grep nmstate

# Get details of a specific CRD
oc explain virtualmachine.spec
```

## The `oc` CLI

The `oc` command-line tool is your primary interface for managing OpenShift resources. If you are comfortable with PowerCLI, you will find `oc` similarly powerful but with a different philosophy: instead of running imperative commands ("do this"), you typically declare resources in YAML and apply them ("make it look like this").

### Essential Commands

Table: Essential `oc` commands and the PowerCLI command each resembles (an approximate mapping for orientation, not an IBM statement).

| Command | What It Does | PowerCLI Equivalent |
|---|---|---|
| `oc login <url>` | Authenticate to the cluster | `Connect-VIServer` |
| `oc get <resource>` | List resources | `Get-VM`, `Get-VMHost`, etc. |
| `oc describe <resource> <name>` | Show detailed info about a resource | `Get-VM <name> \| Format-List *` |
| `oc apply -f <file.yaml>` | Create or update a resource from YAML | No direct equivalent (closest: deploy from template) |
| `oc delete <resource> <name>` | Delete a resource | `Remove-VM` |
| `oc explain <resource.field>` | Show documentation for a resource schema | `Get-Help` |
| `oc get events` | View recent events in the namespace | vCenter Tasks & Events |
| `oc logs <pod>` | View pod logs | ESXi host logs via `Get-Log` |
| `oc project <name>` | Switch working namespace | N/A (context concept) |

### Useful Flags

```bash
# Wide output -- shows extra columns (node, IP, etc.)
oc get pods -o wide

# Output as YAML -- see the full resource definition
oc get virtualmachine my-vm -o yaml

# Output as JSON (useful for scripting)
oc get nodes -o json

# Watch for changes in real time
oc get pods -w

# All namespaces
oc get pods -A

# Filter by label
oc get pods -l app=my-app
```

### The `virtctl` CLI

In addition to `oc`, you will use **`virtctl`** for VM-specific operations. It extends `oc` with VM lifecycle commands.

```bash
# Start a VM
virtctl start my-vm

# Stop a VM (graceful shutdown)
virtctl stop my-vm

# Restart a VM
virtctl restart my-vm

# Open a console to a VM
virtctl console my-vm

# Open a VNC connection
virtctl vnc my-vm

# SSH into a VM (if SSH is configured). The vm/ prefix is required on 4.21.
virtctl -n my-project ssh user@vm/my-vm

# Trigger live migration
virtctl migrate my-vm
```
<!-- ev: commands-run -->

If your SSH agent holds several keys, the guest can close the connection with `Too many authentication failures` before it tries the right one. Name the key and stop the agent offering the others:

```bash
virtctl -n my-project ssh user@vm/my-vm -i ~/.ssh/my-key -t "-o IdentitiesOnly=yes"
```

## YAML as the Lingua Franca

In Kubernetes, everything is declared as YAML. Every VM, every network, every storage claim is defined as a YAML resource that you apply to the cluster.

In VMware, you typically create resources through a GUI wizard or imperative PowerCLI commands. In OpenShift, the YAML file **is** the source of truth.

### Anatomy of a Kubernetes Resource

Every resource follows the same basic structure:

```yaml
apiVersion: kubevirt.io/v1          # API group and version
kind: VirtualMachine                 # Resource type
metadata:
  name: my-first-vm                  # Resource name
  namespace: my-vms                  # Which namespace it belongs to
  labels:                            # Key-value pairs for organisation
    app: web-server
    env: dev
spec:                                # Desired state -- what you want
  runStrategy: Always
  template:
    metadata:
      labels:
        app: web-server
    spec:
      domain:
        resources:
          requests:
            memory: 4Gi
            cpu: "2"
        devices:
          disks:
            - name: boot-disk
              disk:
                bus: virtio
      volumes:
        - name: boot-disk
          persistentVolumeClaim:
            claimName: my-vm-boot
status:                              # Current state -- set by the system
  ready: true
  printableStatus: Running
```

Key sections:

- **apiVersion** and **kind**: identify the resource type (like specifying you want a VM vs. a template vs. a network).
- **metadata**: name, namespace, labels, and annotations.
- **spec**: your desired state. This is where you define what you want.
- **status**: the current state, updated by the controller. You read this but never write it.

### The Workflow

```bash
# Create a resource from a YAML file
oc apply -f my-vm.yaml

# Edit a resource's YAML in place
oc edit virtualmachine my-vm

# Export a resource's current YAML (useful for creating templates)
oc get virtualmachine my-vm -o yaml > my-vm-backup.yaml
```

## Labels and Selectors

**Labels** are key-value pairs attached to resources. **Selectors** are queries that match resources by their labels.

Roughly equivalent to **vCenter tags and categories** (an approximate mapping for orientation, not an IBM statement). In VMware, tags are primarily for organisation and reporting. In Kubernetes, labels are the primary mechanism for linking resources together.

Examples of how labels are used:

- A Service uses a selector to find which pods (VMs) receive traffic.
- NetworkPolicies use selectors to define which pods a firewall rule applies to.
- Node selectors and affinity rules use labels to control which nodes a VM can be scheduled on.
- The descheduler uses labels to identify VMs eligible for rebalancing.

```yaml
# Labels on a VM
metadata:
  labels:
    app: database
    env: production
    tier: backend
    os: rhel9
```

```bash
# List VMs with a specific label
oc get virtualmachine -l env=production

# List VMs matching multiple labels
oc get virtualmachine -l "app=database,tier=backend"

# Add a label to an existing resource
oc label virtualmachine my-vm backup=daily

# Remove a label
oc label virtualmachine my-vm backup-
```

## The Reconciliation Loop

In VMware, you issue commands imperatively: "Power on this VM", "Add a NIC", "Migrate to that host." Each command is an action that happens once.

In Kubernetes, you **declare desired state** and controllers **continuously reconcile** actual state to match it. This is called the **reconciliation loop** (or control loop).

### How It Works

1. You create a `VirtualMachine` resource with `runStrategy: Always`.
2. The virt-controller sees that the desired state is "running" but no VM is currently running.
3. It creates a virt-launcher pod to start the VM.
4. If the pod crashes or the node fails, the controller detects the mismatch between desired state ("running") and actual state ("not running") and creates a new pod.
5. This loop runs continuously. Every few seconds the controller checks and reconciles.
<!-- ev: reconciliation-steps -->

![Diagram: you define the desired state, a controller compares it with the actual state and acts to reconcile the difference, and the loop runs continuously.](images/01/reconciliation-loop.drawio.svg)

[Download the diagram](images/01/reconciliation-loop.drawio.svg) to edit it in draw.io.

The diagram shows three boxes from left to right. You define the desired state in YAML (step 1). The controller compares the desired state with the actual state, and runs continuously. It takes action to reconcile the difference: it creates, updates or deletes resources as needed (step 2). The actual state is the live state of the platform. A dashed line from the actual state back to the controller (step 3) shows that the loop repeats.

The closest VMware equivalent to this reconciliation pattern is a **vSphere HA restart policy**: if a VM fails, HA restarts it (an approximate mapping for orientation, not an IBM statement). In Kubernetes, this reconciliation pattern applies to everything, not just availability. Network configuration, storage, and security policies are all continuously reconciled.

### Why This Matters for VM Admins

- If you delete a virt-launcher pod (the equivalent of killing a VM process), the controller creates a new one because the desired state says the VM is running.
- To actually stop a VM, you change the desired state: set `runStrategy: Halted` or delete the VirtualMachine resource.
- Drift in the *desired state* is corrected: delete a virt-launcher pod and the controller brings it back.

!!! warning "But edits to a running VM are not applied live"
    This is where the declarative model differs from what a VMware admin expects. Change a running
    VM's spec and KubeVirt does **not** reconcile it into the live VMI. It sets a
    `RestartRequired` condition on the VirtualMachine and waits -- the change takes effect at the
    next restart. Check with `oc get vm my-vm -o jsonpath='{.status.conditions}'`.

## Key Takeaways

Table: One-sentence summary of each concept. Where a summary names a VMware term, the comparison is an approximate mapping for orientation, not an IBM statement.

| Concept | One-Sentence Summary |
|---|---|
| **Namespace/Project** | A logical boundary for grouping and isolating resources, with its own RBAC and quotas. |
| **Pod** | The wrapper that runs your VM's QEMU process; scheduled onto a node like a VM onto an ESXi host. |
| **Service** | A stable network endpoint that routes traffic to pods, like an internal load balancer. |
| **Route** | An external HTTP/HTTPS entry point, like an L7 load balancer rule. |
| **Operator** | Software that manages a capability (virtualisation, storage, networking) using the reconciliation loop. |
| **CRD** | A schema that defines a new resource type (like VirtualMachine), extending what Kubernetes can manage. |
| **`oc` CLI** | Your command-line tool for everything, the equivalent of PowerCLI for OpenShift. |
| **YAML** | The universal format for declaring resources, the source of truth for your infrastructure. |
| **Labels** | Key-value metadata used to organise, select, and link resources together. |
| **Reconciliation Loop** | Controllers continuously drive actual state towards declared desired state. |

## Where these come from

- [Kubernetes: Network Policies](https://kubernetes.io/docs/concepts/services-networking/network-policies/)

## Next steps

Go to [02 -- Check the nodes and operators of a ROVS cluster](02-exploring-your-cluster.md) to log in and see these concepts on a live cluster.
