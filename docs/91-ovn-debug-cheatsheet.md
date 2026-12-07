# Debug OVN-Kubernetes and OVS networking on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-14 -->
<!-- style: v1 -->

Commands for debugging OVN-Kubernetes and OVS networking on OpenShift Virtualization Service (ROVS), from the VM level down to the OVS flow level.

The commands were run read-only against `openshift-ovn-kubernetes`, which is IBM-managed, on a shared ROVS test cluster. Nothing on this page creates or changes anything on the cluster. The objects the captured blocks were read from belong to other teams, so their namespace, network and VM names are replaced throughout with this series' example names (`vdi-project`, `cudn-vdi`, `my-vms`, `team-alpha-*`, `win11-vm-*`), including the OVN-mangled forms. Only the names changed: MAC addresses, IP addresses, UUIDs, port names and counts are exactly as captured.
<!-- ev: captured-outputs -->

![Diagram: On a worker node, a VM connects to the br-int bridge, which connects to br-eth1 (bridge mapping vpc-vlans, to the VPC through the eth1 carrier VNI) and to br-ex. The ovnkube-node pod holds nbdb and sbdb. An NNCP configures br-eth1.](images/91/ovn-debug-map.drawio.svg)

[Download the diagram](images/91/ovn-debug-map.drawio.svg) to edit it in draw.io.

The diagram shows where each debug command runs on a ROVS worker. You reach the node with `oc debug node` and the two OVN databases with `oc rsh -c` into the `ovnkube-node` pod.

1. `ovs-vsctl` and `ovs-ofctl` run on the node and read `br-int`, the integration bridge that carries all VM and pod traffic.
2. `br-eth1` carries localnet CUDN traffic over the `eth1` carrier VNI. IBM pre-configures it and its bridge mapping `vpc-vlans`: read them, do not change them.
3. `ovn-nbctl` runs in the `nbdb` container and reads logical switches and ports.
4. `ovn-sbctl` runs in the `sbdb` container and reads chassis and port bindings for the whole cluster.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **OVN-Kubernetes**: sets the `k8s.ovn.org/nad` key on every secondary-network interface. The `openshift-ovn-kubernetes` namespace is IBM-managed.
- **OVS** (Open vSwitch): the dataplane. It handles actual packet forwarding on each node.
- **OVN**: the logical network layer. The northbound database (`nbdb`) contains the logical network topology: logical switches, routers and ports. The southbound database (`sbdb`) contains physical bindings: which logical ports are on which nodes.
- **CUDN** (ClusterUserDefinedNetwork): ClusterUserDefinedNetwork. Ports of type `localnet` connect OVN logical switches to physical networks.
- **NAD** (network attachment definition): the object `oc get net-attach-def` lists.
- **Bridge mapping**: a mapping that connects an OVN logical network to a physical OVS bridge.
- **NNCP** (NodeNetworkConfigurationPolicy): configures the OVS bridges on each node. A per-node enactment of an NNCP is an **NNCE**.
- **VNI** (virtual network interface): the VPC network interface that `ibmcloud ks vni ls` lists for the cluster.
- **Chassis**: a node, as seen in the OVN southbound database.

## Read the bridge and mapping names off the cluster

On ROVS the OVS bridge and the bridge mapping are pre-configured by the `openshift-virtualization` add-on. You did not create them. `br-eth1` (bridge) and `vpc-vlans` (bridge-mapping policy) are IBM's names in its localnet troubleshooting topic and were present on the ROVS cluster used for this page. They are the names used throughout this page. IBM has not committed to them, so confirm them on your own cluster before you use them.

```bash
oc get nncp
oc get nncp -o yaml | grep -E 'name:|bridge|localnet|ovn-bridge-mappings'
```

IBM's matching topic is [`ts-virt-localnet-udn-not-working`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-localnet-udn-not-working), which prescribes the same checks.

On a shared ROVS test cluster the output was identical on all three workers:

```
$ oc get nncp
NAME        STATUS      REASON
br-eth1     Available   SuccessfullyConfigured
vpc-vlans   Available   SuccessfullyConfigured
```
<!-- ev: bridge-mappings -->

## OVN runs in interconnect mode with no control-plane pod

On the ROVS cluster used, `openshift-ovn-kubernetes` held one DaemonSet and nothing else: `ovnkube-node`, with three pods of eight containers each:

```
ovn-controller  ovn-acl-logging  kube-rbac-proxy-node  kube-rbac-proxy-ovn-metrics
northd          nbdb             sbdb                  ovnkube-controller
```

`northd`, `nbdb` and `sbdb` are containers inside that pod, not separate workloads. There was no `ovnkube-master` and no `ovnkube-control-plane`: `oc get pods -l app=ovnkube-master` and `-l app=ovnkube-control-plane` each returned `No resources found`. A procedure that tells you to exec into one of those matches nothing here. `app=ovnkube-node` is the only selector that worked, and every OVN command on this page needs an explicit `-c <container>`.
<!-- ev: interconnect-no-control-plane -->

## Accessing OVN/OVS Tools

Most OVS and OVN debugging requires a shell on the bare metal worker node. Use `oc debug` to get there.

```bash
# Pick a node
oc get nodes -o wide

# Open a debug shell on a specific node
oc debug node/<node-name>

# Switch to the host filesystem (required for OVS/OVN tools)
chroot /host
```

You are now running commands directly on the bare metal host with full access to OVS and system tools.

To run one command and exit, the form used throughout this page, put it after `--`:

```bash
oc debug node/<node-name> -q -- chroot /host ovs-vsctl list-br
```

On a shared ROVS test cluster the output was:

```
br-eth1
br-ex
br-int
```

`oc debug node/` warns about the node name on ROVS, and the warning is harmless. ROVS worker names are long (`kube-<cluster-id>-rovstest-rovspoo-00000167`), so every `oc debug node/` call prints:

```
Warning: metadata.name: this is used in the Pod's hostname, which can result in
surprising behavior; a DNS label is recommended: [must be no more than 63 characters]
```

The debug pod starts and the command runs. Filter the line out in scripts (`grep -v '^Warning: metadata.name'`); do not treat it as a failure.

`oc debug` creates a privileged pod in your current namespace. On a shared cluster, `oc project` into a namespace of your own first.

## OVS Commands

OVS is the dataplane. It handles actual packet forwarding on each node.

### Bridges and Ports

Table: OVS commands that list bridges, ports and interfaces

| Command | Description |
|---|---|
| `ovs-vsctl show` | Show all bridges, ports, and their configuration |
| `ovs-vsctl list-br` | List bridge names |
| `ovs-vsctl list-ports br-int` | List ports on the integration bridge |
| `ovs-vsctl list-ports br-eth1` | List ports on the pre-configured localnet bridge |
| `ovs-vsctl --columns=name,external_ids list interface` | List interfaces with metadata (VM name, namespace) |

On a ROVS node you will typically see:

- **br-int**: the integration bridge. All VM and pod traffic passes through here.
- **br-ex**: the external bridge, over `eth0` (worker, pod and overlay traffic).
- **br-eth1**: the bridge for localnet CUDN connectivity, over the `eth1` carrier VNI. The `openshift-virtualization` add-on pre-configures it on ROVS. You did not create it, and do not modify it. On a standard (DIY) OpenShift cluster this is the bridge you build yourself with an NNCP.

### Flow Rules

Table: OVS commands that read OpenFlow rules on br-int

| Command | Description |
|---|---|
| `ovs-ofctl dump-flows br-int` | Show all OpenFlow rules on br-int |
| `ovs-ofctl dump-flows br-int \| head -20` | Show the first 20 flow rules |
| `ovs-ofctl dump-flows br-int \| wc -l` | Count total flows |
| `ovs-ofctl dump-flows br-int \| grep "aa:bb:cc:dd:ee:ff"` | Search flows by MAC address. Use the VM's MAC from `oc get vmi <vm> -o jsonpath='{.status.interfaces}'`, lowercase |
| `ovs-ofctl dump-flows br-int \| grep "dl_vlan=<vlan>"` | Search flows by VLAN ID -- see the next paragraphs before you read a blank result as a fault |

A blank `dl_vlan` result usually means the VLAN is not on this node. On one worker of a shared ROVS test cluster, exactly three flows of everything `dump-flows br-int` returned matched `dl_vlan`:

```
$ ovs-ofctl dump-flows br-int | grep -o "dl_vlan=[0-9]*" | sort | uniq -c
      2 dl_vlan=0
      1 dl_vlan=199
```

VLAN 199 is the localnet VLAN of the only CUDN with a VM on that node. VLAN 220 is live on the cluster (confirmed on it later on this page) and returned nothing there, because no VM using it was scheduled on that worker. So run this on the node the VM is actually on (`oc get vmi -o wide`), and count a blank result as "not here", not as "not configured". The total flow count moves constantly on a shared cluster. Treat it as a sanity check, not a number to match exactly.
<!-- ev: dl-vlan-blank -->

Piping `dump-flows` into `head` also prints `ovs-ofctl: write to stdout failed` when `head` closes the pipe. That is `SIGPIPE`, not a fault.

### Port Statistics

Table: OVS commands that read port counters

| Command | Description |
|---|---|
| `ovs-ofctl dump-ports br-int` | Show traffic counters for all ports |
| `ovs-ofctl dump-ports br-int <port-name>` | Show stats for a specific port |

### Finding CUDN-Related Interfaces

`--columns=name,external_ids` prints `name` first and `external_ids` second, one per line. A `grep` that matches the CUDN name inside `external_ids` therefore needs `-B1` to bring the interface name back with it. `-A2` returns the next record's name and drops the one you asked for:

```bash
# Interfaces attached to a CUDN, with their OVS port name
ovs-vsctl --columns=name,external_ids list interface | grep -B1 'k8s.ovn.org/nad'
```

Match on `k8s.ovn.org/nad` rather than on the string `cudn`. OVN-Kubernetes sets that key on every secondary-network interface, whereas `cudn` only matches CUDNs that happen to have "cudn" in their name. One captured record:

```
name                : "5cecc80001fc8_3"
external_ids        : {attached_mac="0a:58:ac:10:fb:05",
                       iface-id=vdi.project.cudn.vdi_vdi-project_virt-launcher-win11-vm-4-snf9z,
                       ip_addresses="172.16.251.5/24",
                       "k8s.ovn.org/nad"="vdi-project/cudn-vdi",
                       "k8s.ovn.org/network"=cluster_udn_cudn-vdi,
                       pod-if-name=ovn-udn1, ...}
```

`k8s.ovn.org/nad` gives you `<namespace>/<nad-name>` and `pod-if-name` gives you the interface name inside the pod. These are the two fields that tie an OVS port back to a VM.

## OVN Northbound Commands

The OVN Northbound database contains the logical network topology: logical switches, routers, and ports. You access it through the `ovnkube-node` pod.

!!! warning "Each node has its own database -- pick the right node, not the first one"
    Since OpenShift 4.14 the northbound and southbound databases run **per node** and hold only
    that node's view. Red Hat: *"The OVN northd, northbound database, and southbound database run on
    each node in the cluster and mostly contain and process information that is local to that
    node."* Their procedure says to open a shell *"on the relevant node"*.

    So `| head -1` in the commands that follow picks an arbitrary node, and if your VM is not on it you will be reading
    the wrong topology and concluding the object is missing. Find the node first:

    ```bash
    oc get vmi my-vm -o wide            # NODE column
    oc get pods -n openshift-ovn-kubernetes -l app=ovnkube-node \
      --field-selector spec.nodeName=<node> -o name
    ```

    Source: [OVN-Kubernetes architecture](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/ovn-kubernetes_network_plugin/about-ovn-kubernetes).

### Connecting to the Northbound DB

```bash
# Open a shell in the nbdb container of an ovnkube-node pod
oc rsh -c nbdb -n openshift-ovn-kubernetes \
  $(oc get pods -n openshift-ovn-kubernetes -l app=ovnkube-node -o name | head -1)
```

Alternatively, run commands directly without entering the shell:

```bash
# Run a single command against the northbound DB
oc exec -n openshift-ovn-kubernetes -it \
  $(oc get pods -n openshift-ovn-kubernetes -l app=ovnkube-node -o name | head -1) \
  -c nbdb -- ovn-nbctl show
```

### Logical Topology

Table: ovn-nbctl commands that read the logical topology

| Command | Description |
|---|---|
| `ovn-nbctl show` | Overview of all logical switches and routers |
| `ovn-nbctl ls-list` | List all logical switches |
| `ovn-nbctl lr-list` | List all logical routers |
| `ovn-nbctl lsp-list <switch>` | List ports on a logical switch |
| `ovn-nbctl lsp-get-addresses <port>` | Show MAC/IP addresses of a port |
| `ovn-nbctl lsp-get-port-security <port>` | Show port security settings |

### Logical Router Inspection

Table: ovn-nbctl commands that read logical routers

| Command | Description |
|---|---|
| `ovn-nbctl lrp-list <router>` | List router ports |
| `ovn-nbctl lr-route-list <router>` | List static routes on a router |
| `ovn-nbctl lr-nat-list <router>` | List NAT rules on a router |

### ACLs (Firewall Rules)

Table: ovn-nbctl command that reads ACLs

| Command | Description |
|---|---|
| `ovn-nbctl acl-list <switch>` | List all ACLs on a logical switch |

### Finding Localnet Ports

Localnet ports connect OVN logical switches to physical networks. This is key for debugging localnet CUDN connectivity.

```bash
# Find all localnet ports in the northbound DB
ovn-nbctl find Logical_Switch_Port type=localnet
```

The quickest read of a localnet CUDN's state is `ovn-nbctl show`, because the VLAN tag is printed on the localnet port. Captured on a shared ROVS test cluster:

```
switch 79514ec0-... (cluster_udn_team.alpha.localnet.rtr.uplink_ovn_localnet_switch)
    port team.alpha.pod.routers...._pod-router-team-alpha-layer2-routed-vdi-988754b8f-whh9g
        addresses: ["02:00:01:cc:c1:af"]
    port cluster_udn_team.alpha.localnet.rtr.uplink_ovn_localnet_port
        type: localnet
        tag: 220
        addresses: ["unknown"]
```

Check three things in that output, in order. The port exists and its `type` is `localnet`. Its `tag` equals the VLAN on the VNI attachment (`ibmcloud ks vni ls --cluster-id <id>`). The switch has a second port for the workload. `addresses: ["unknown"]` on a localnet port is correct: it is a flood port, not an endpoint.

The CUDN's name is mangled in OVN: dots replace the hyphens, and `cluster_udn_` is prefixed. `team-alpha-localnet-rtr-uplink` becomes `cluster_udn_team.alpha.localnet.rtr.uplink_ovn_localnet_switch`. Grep for the stem, not the exact CUDN name.

## OVN Southbound Commands

The OVN Southbound database contains physical bindings: which logical ports are on which nodes.

### Connecting to the Southbound DB

```bash
oc rsh -c sbdb -n openshift-ovn-kubernetes \
  $(oc get pods -n openshift-ovn-kubernetes -l app=ovnkube-node -o name | head -1)
```

### Chassis and Port Bindings

Table: ovn-sbctl commands that read chassis, bindings and logical flows

| Command | Description |
|---|---|
| `ovn-sbctl show` | List all chassis (each node is a chassis) -- unlike `nbdb`, this **does** see the whole cluster |
| `ovn-sbctl list port_binding` | List all port bindings |
| `ovn-sbctl find port_binding logical_port=<port>` | Find where a specific port is bound |
| `ovn-sbctl lflow-list` | List all logical flows (very verbose) |
| `ovn-sbctl lflow-list \| grep <switch-name>` | Filter logical flows for a specific switch |

### How far each database sees

Run on all three workers of a shared ROVS test cluster:

- `nbdb` is node-local. Every node's `ovn-nbctl ls-list` returned 10 logical switches, but the node-specific ones differed. Each worker held its own `kube-...` and `ext_kube-...` switches, plus a third, `ext_cluster_udn_<cudn-name>_<node>`, for every Layer 2 CUDN that has a VM scheduled on that node. On this cluster every worker carried exactly one, because one Layer 2 CUDN happens to have VMs spread across all three. A node with VMs on two different Layer 2 CUDNs would carry two such switches, and a node with no Layer 2 CUDN VM scheduled on it would carry none. The cluster-wide CUDN switches (`cluster_udn_*`), five of them on this cluster, appeared identically in all three, plus `join` and `transit_switch`: 5 + 2 + 3 node-specific = 10.
- `sbdb` is cluster-wide. `ovn-sbctl show` returned all three chassis from any node, each with its Geneve tunnel IP and its own `Port_Binding` list, sized differently per chassis. This count moves with every pod and VM, so it is not worth memorising.

<!-- ev: database-scope -->

To answer "does this logical switch exist", any node's `nbdb` will do for a CUDN, but only the VM's own node will do for a node switch or gateway router. To answer "where is this port bound", use `sbdb` from anywhere.

A worker with a VM on a Layer 2 CUDN carried three node-specific switches, not two. `ovn-nbctl ls-list` was re-run on all three workers, and the pattern held on every one.
<!-- ev: switch-count-recheck -->

## Checking Bridge Mappings

Bridge mappings connect OVN logical networks to physical OVS bridges. They are critical for localnet CUDNs.

### View the Current Bridge Mapping

From a node debug shell (`oc debug node/<name>`, then `chroot /host`):

```bash
ovs-vsctl get Open_vSwitch . external_ids:ovn-bridge-mappings
```

Captured on all three workers of a shared ROVS test cluster, identical on each:

```
"vpc-vlans:br-eth1,physnet:br-ex"
```

The value is a comma-separated list of `<mapping-name>:<bridge-name>` pairs. It holds two mappings here, not one:

- `vpc-vlans:br-eth1` is the one you want for a localnet CUDN on the `eth1` carrier VNI. This is the name that goes in `physicalNetworkName`.
- `physnet:br-ex` is OVN-Kubernetes' own mapping for the primary network on `eth0`. It is not yours to use, and naming `physnet` in a CUDN would put VM traffic on the worker's own uplink.

So do not grep for "the bridge mapping" and take the first field. Split on the comma and pick the pair whose bridge is `br-eth1`.

The mapping name must match what the CUDN's `physicalNetworkName` field specifies. This is the single most common localnet misconfiguration. Read the mapping name off the node with the `ovs-vsctl get` command in this section and put that exact string in `physicalNetworkName`, rather than inventing a name. On this cluster, the live localnet CUDN agrees:

```bash
$ oc get clusteruserdefinednetwork cudn-rovs-vm-subnet-3 \
    -o jsonpath='{.spec.network.localnet.physicalNetworkName}'
vpc-vlans
```
<!-- ev: bridge-mappings -->

### Verify the Bridge Exists

```bash
ovs-vsctl list-br
# Should include br-eth1 -- confirm the actual name against `oc get nncp -o yaml`
```

### Check from Outside the Node

```bash
oc debug node/<node-name> -- chroot /host \
  ovs-vsctl get Open_vSwitch . external_ids:ovn-bridge-mappings
```

## Checking CUDN and NAD Status

### From the Cluster

```bash
# List all CUDNs and their status
oc get clusteruserdefinednetwork

# Describe a specific CUDN (look for the NetworkCreated condition with status True)
oc describe clusteruserdefinednetwork my-cudn

# List NADs across all namespaces
oc get net-attach-def -A

# Show NAD details (includes OVN config)
oc describe net-attach-def my-cudn -n my-project
```

### Checking NNCP and NNCE

NodeNetworkConfigurationPolicies (NNCPs) configure the OVS bridges on each node. On ROVS the `openshift-virtualization` add-on pre-configures them, so you are inspecting IBM's configuration, not your own. If a bridge mapping is not working, start here, but the remedy is usually a mismatch in your CUDN's `physicalNetworkName`, not a change to the NNCP.

```bash
# List NNCPs (all should show Available)
oc get nncp

# List per-node enactments
oc get nnce

# Find failing enactments
oc get nnce | grep -v Available

# Get details on a failing enactment
oc describe nnce <node-name>.<nncp-name>
```

Common NNCE failure reasons:

- The bridge name in the NNCP conflicts with an existing interface.
- The VLAN ID is not allowed on the worker's VNI attachment. Check with `ibmcloud ks vni ls --cluster-id CLUSTER_ID`.
- NMState cannot apply the configuration due to a dependency issue.

!!! warning "Do not edit the pre-configured NNCPs on ROVS"
    If a pre-configured NNCP is failing to enact, that is an IBM-side problem. The policies are IBM-side. Do not patch them: the add-on reconciles the policy and your change will be reverted. The enactment output shows why a policy failed.

## Common Debugging Scenarios

### Bridge Mapping Not Working

Symptoms: a localnet CUDN is created and its NAD exists, but VMs on the localnet get no connectivity.

1. Check that the pre-configured NNCPs are applied and Available:
   ```bash
   oc get nncp
   oc get nnce
   oc describe nncp br-eth1
   oc describe nncp vpc-vlans
   ```

2. Verify the bridge exists on the node:
   ```bash
   oc debug node/<node-name> -- chroot /host ovs-vsctl list-br
   ```

3. Check the bridge mapping name matches what OVN expects:
   ```bash
   oc debug node/<node-name> -- chroot /host \
     ovs-vsctl get Open_vSwitch . external_ids:ovn-bridge-mappings
   ```

4. Verify the bridge-mapping name from step 3 matches the CUDN's `physicalNetworkName` field exactly:
   ```bash
   oc get clusteruserdefinednetwork my-localnet-cudn -o jsonpath='{.spec.network.localnet.physicalNetworkName}'
   ```

IBM's published procedure for this exact symptom is [`ts-virt-localnet-udn-not-working`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-localnet-udn-not-working).

### VM Not Getting a Secondary Interface

Symptoms: the VM starts but the expected secondary interface is missing inside the guest.

1. Verify the NAD exists in the VM's namespace:
   ```bash
   oc get net-attach-def -n <vm-namespace>
   ```

2. Check the VM's Multus annotation is correct:
   ```bash
   oc get vm my-vm -o jsonpath='{.spec.template.metadata.annotations}'
   ```

3. Check the virt-launcher pod's events for network attachment errors:
   ```bash
   oc describe pod -l vm.kubevirt.io/name=my-vm -n <vm-namespace>
   ```

4. Look for Multus errors in the pod events. Common issues include misspelled NAD names or NADs not existing in the namespace.

### No Connectivity Between VMs on the Same CUDN

Symptoms: two VMs are on the same Layer 2 CUDN but cannot ping each other.

1. Verify both VMs have the correct interface and IP:
   ```bash
   virtctl console vm-1 -n my-project
   # Run: ip a show <interface-name>
   ```

2. Check that both VMs are using the same NAD:
   ```bash
   oc get vmi vm-1 -o jsonpath='{.status.interfaces}' | jq .
   oc get vmi vm-2 -o jsonpath='{.status.interfaces}' | jq .
   ```

3. Check OVS flows on the nodes where the VMs are running:
   ```bash
   # Find which node each VM is on
   oc get vmi -o wide

   # Debug that node and check flows
   oc debug node/<node-name> -- chroot /host \
     ovs-ofctl dump-flows br-int | grep <mac-address>
   ```

### No External Connectivity via Localnet

Symptoms: a VM on a localnet CUDN has an IP but cannot reach external hosts.

1. Check that the CUDN VLAN matches the VLAN on the VNI attachment:
   ```bash
   oc get clusteruserdefinednetwork my-localnet-cudn -o yaml | grep -A2 vlan
   ibmcloud ks vni ls --cluster-id <cluster-id>
   ibmcloud is virtual-network-interface <vni-id>
   ```

   `ibmcloud ks vni ls` is the command that shows the VLAN ID actually in force on the cluster. The `ibmcloud is bare-metal-server-network-attachments` command does not work here, because ROVS workers are not in your account.

2. Check security group rules on the VNI:
   ```bash
   ibmcloud is security-group-rules <sg-id>
   ```

3. If the VM is behind a router (VNF pattern), verify IP spoofing is enabled:
   ```bash
   ibmcloud is virtual-network-interface <vni-id> | grep -i spoof
   ```

4. Check the VPC routing table for correct routes:
   ```bash
   ibmcloud is vpc-routing-table-routes <vpc-id> <routing-table-id>
   ```

### CUDN Condition `NetworkCreated` Is Not True

Symptoms: `oc get clusteruserdefinednetwork -o yaml` shows `type: NetworkCreated` with `status: "False"`. A CUDN has no `Ready` condition.

On a shared ROVS test cluster, all five CUDNs reported `NetworkCreated`, and the two Layer 2 CUDNs also reported `NetworkAllocationSucceeded`. No CUDN on that cluster reported `TransportAccepted`.
<!-- ev: cudn-conditions -->

If you see `TransportAccepted` on your cluster, treat it as a real condition this page has not encountered.

1. Describe the CUDN to see the conditions:
   ```bash
   oc describe clusteruserdefinednetwork my-cudn
   ```

2. Check OVN-Kubernetes operator logs for errors:
   ```bash
   # -c is required: the pod's first container is ovn-controller, not the one that logs this
   oc logs -n openshift-ovn-kubernetes \
     -l app=ovnkube-node -c ovnkube-controller --tail=50 \
     | grep -i -e cudn -e userdefinednetwork
   ```

3. Verify the CUDN spec is valid (correct topology, subnets, role).

## Quick Diagnostic Script

Run this from your workstation to collect a snapshot of the networking state:

```bash
echo "=== CUDNs ==="
oc get clusteruserdefinednetwork

echo -e "\n=== NADs (all namespaces) ==="
oc get net-attach-def -A

echo -e "\n=== NNCPs ==="
oc get nncp

echo -e "\n=== NNCEs ==="
oc get nnce

echo -e "\n=== Running VMIs ==="
oc get vmi -A -o wide

echo -e "\n=== Recent Events (last 20) ==="
oc get events -A --sort-by=.lastTimestamp | tail -20

echo -e "\n=== VNI attachments (VPC side) ==="
ibmcloud ks vni ls --cluster-id <cluster-id>
```

## IBM's Published Networking Topics

Before going deeper into OVN internals, check whether IBM already documents your symptom. These four cover most of what this page is used for.

Table: IBM topics for networking symptoms

| Symptom | IBM topic |
|---|---|
| Localnet UDN not working at all | [`ts-virt-localnet-udn-not-working`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-localnet-udn-not-working) |
| A VNI attachment will not succeed | [`ts-virt-vni-attachment-fails`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vni-attachment-fails) |
| VNI attached, VMs still cannot communicate | [`ts-virt-vni-vms-cannot-communicate`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vni-vms-cannot-communicate) |
| VM starts but has no network at all | [`ts-virt-vm-cannot-access-network`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vm-cannot-access-network) |

The OVN and OVS commands on this page are for when those topics run out: reading the actual logical topology and datapath rather than checking configuration.

## Next steps

- [92 -- Look up KubeVirt YAML and commands for ROVS VMs](92-kubevirt-api-cheatsheet.md): look up the KubeVirt resources for a VM.

## Where these come from

- [`ts-virt-localnet-udn-not-working`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-localnet-udn-not-working)
- [OVN-Kubernetes architecture](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/ovn-kubernetes_network_plugin/about-ovn-kubernetes)
- [`ts-virt-vni-attachment-fails`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vni-attachment-fails)
- [`ts-virt-vni-vms-cannot-communicate`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vni-vms-cannot-communicate)
- [`ts-virt-vm-cannot-access-network`](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-vm-cannot-access-network)
