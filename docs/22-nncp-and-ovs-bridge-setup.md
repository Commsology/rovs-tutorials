# Verify the pre-configured NNCP and OVS bridge on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-09 -->
<!-- style: v1 -->

Read the OVS bridge and bridge mapping names that IBM builds on a ROVS cluster, and check they are applied, before you write a localnet CUDN.

<!-- ev: readonly-run -->

On ROVS, **IBM builds both the bridge and the mapping for you**. Localnet networking needs an OVS bridge on the worker's second network interface, and a bridge mapping that gives that bridge a name OVN can reference. You do not create either. You find out what they are called on your cluster and confirm that they are healthy, because the localnet CUDN you write in [Tutorial 23](23-cudn-localnet-networking.md) has to reference the name IBM chose.

On ROVS the `openshift-virtualization` add-on installs the NMState operator and pre-configures the required `NodeNetworkConfigurationPolicy` (NNCP) resources. IBM states: *"You only need to create these resources manually for standard OpenShift clusters with manual OpenShift Virtualization installation."* ([Managing virtual network interfaces for OpenShift Virtualization](https://cloud.ibm.com/docs/openshift?topic=openshift-vni-virtualization)) Installing NMState from OperatorHub is **blocked** on ROVS clusters.

![Diagram: the chain from the carrier VNI on eth1 through the OVS bridge br-eth1 and the bridge mapping vpc-vlans to the CUDN and the VM.](images/22/localnet-chain.drawio.svg)

[Download the diagram](images/22/localnet-chain.drawio.svg) to edit it in draw.io.

The diagram shows six boxes in two rows. The carrier VNI on `eth1` is the IBM-managed static VNI. IBM pre-configures the OVS bridge `br-eth1` on `eth1`, and the bridge mapping from that bridge to the localnet name `vpc-vlans`. You write the CUDN, with `physicalNetworkName: vpc-vlans`, shown with a thick border. The CUDN creates a NAD, and the VM attaches to the CUDN. The bridge on `eth0` belongs to the cluster and is not used for VMs.

## Before you begin

- A logged-in `oc` session on the cluster, as set up in [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).
- A login that can read cluster-scoped resources.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **OVS bridge**: Open vSwitch bridge. For localnet it sits on the worker's second network interface, `eth1`.
- **OVN**: Open Virtual Network. Localnet CUDNs bridge OVN's logical network to the physical VPC network.
- **Bridge mapping**: the setting that gives an OVS bridge a name, the localnet name, that OVN can reference.
- **NMState**: the operator that applies host network configuration to the cluster's nodes.
- **NNCP**: NodeNetworkConfigurationPolicy. It declares the desired host network configuration for cluster nodes. NMState applies it to every matching node.
- **NNCE**: NodeNetworkConfigurationEnactment. NMState records the result of an NNCP per node in an NNCE.
- **CUDN**: ClusterUserDefinedNetwork. A localnet CUDN reaches the physical VPC network through the bridge and its mapping.
- **NAD**: network attachment definition. A VM attaches to a CUDN through the NAD that the CUDN creates automatically.
- **Carrier VNI**: the IBM-managed static virtual network interface (VNI) behind `eth1`.

## What NNCP does and why localnet needs it

A NodeNetworkConfigurationPolicy declares the desired host network configuration for cluster nodes. The NMState operator applies it to every matching node and records the result per node in a NodeNetworkConfigurationEnactment.

An NNCP that creates an OVS bridge with a physical uplink is the equivalent of adding a physical NIC as an uplink to a vDS on every ESXi host. On ROVS, that step is done at cluster build time, which is closer to a managed vDS you inherit than one you configure. This comparison is an approximate mapping for orientation, not an IBM statement.

Localnet CUDNs bridge OVN's logical network to the physical VPC network. OVN has to know which OVS bridge reaches which physical network. The chain is:

The diagram at the top of this page shows the chain.

Two NNCP resources exist on the cluster: one that creates the OVS bridge, and one that publishes the bridge mapping.

## Step 1: Confirm NMState is present and healthy

```bash
oc get csv -n openshift-nmstate
oc get nmstate
oc get crd | grep nmstate
```

The output shows the NMState operator succeeded, an `NMState` instance, and the four NMState CRDs (`nmstates`, `nodenetworkconfigurationenactments`, `nodenetworkconfigurationpolicies`, `nodenetworkstates`). Real output:

```
$ oc get csv -n openshift-nmstate
NAME                                              DISPLAY                       VERSION               PHASE
kubernetes-nmstate-operator.4.21.0-202608172306   Kubernetes NMState Operator   4.21.0-202608172306   Succeeded

$ oc get crd | grep nmstate
nmstates.nmstate.io
nodenetworkconfigurationenactments.nmstate.io
nodenetworkconfigurationpolicies.nmstate.io
nodenetworkstates.nmstate.io
```

A `Degraded` NMState instance does not by itself mean localnet is broken. On the cluster used for this chapter, `oc get nmstate` reported `Degraded / InternalError`:

```
$ oc get nmstate
NAME      STATUS     REASON
nmstate   Degraded   InternalError

$ oc get nmstate nmstate -o jsonpath='{.status.conditions[?(@.type=="Degraded")].message}'
failed applying RBAC: failed applying server-side apply on nmstate owned resource:
Timeout: request did not complete within requested timeout - context deadline exceeded
```

Every NNCP and every per-node NNCE was `Available` and had been for over a week, and localnet VMs on that cluster had full VPC connectivity. A timed-out reconcile on the operator's own RBAC leaves the already-applied host configuration untouched.

Judge the network by Steps 2 to 4, not by this line. The NNCP status, the per-node NNCE status and the live `ovn-bridge-mappings` on the node decide whether a localnet CUDN works. If those are healthy and only the `NMState` instance is degraded, that is an operator-health issue, not a reason to stop.

<!-- ev: nmstate-degraded -->

## Step 2: Read the bridge and localnet names off your cluster

IBM does not publish what ROVS pre-creates. The names were read off a live ROVS cluster (offering `openshift-vs`). On it the bridge is `br-eth1` and the localnet name is `vpc-vlans`:

```
$ oc get nncp
NAME        STATUS      REASON
br-eth1     Available   SuccessfullyConfigured
vpc-vlans   Available   SuccessfullyConfigured
```

```yaml
# br-eth1
desiredState:
  interfaces:
    - name: br-eth1
      type: ovs-bridge
      state: up
      description: A dedicated OVS bridge with a NIC as a port
      bridge:
        allow-extra-patch-ports: true
        options: {stp: false}
        port: [{name: eth1}]
nodeSelector:
  ibm-cloud.kubernetes.io/server-type: physical
---
# vpc-vlans
desiredState:
  ovn:
    bridge-mappings:
      - bridge: br-eth1
        localnet: vpc-vlans
        state: present
```

These are the same names IBM uses in its manual build instructions for standard clusters and in its localnet troubleshooting topic. The names `br-vm-1` and `vm-localnet`, which earlier drafts of this series used, are wrong for ROVS.

<!-- ev: names-confirmed -->

Read the names off your own cluster rather than copying them from this page. One confirmed cluster is evidence, not a contract. IBM has not committed to these names and can change what the add-on creates in a future release. Reading `oc get nncp` costs one command and it is how you tell a healthy cluster from a broken one. If you do **not** see this pair, that is the finding, and the rest of this chapter tells you what to do about it.

List the policies:

```bash
oc get nncp
```

Then dump them in full and look at what they configure:

```bash
oc get nncp -o yaml
```

Two things in that output matter.

**The OVS bridge.** Look for an entry under `spec.desiredState.interfaces` with `type: ovs-bridge`. Its `name` is your bridge name, and the port listed under `bridge.port` is the uplink interface (expect `eth1`, the carrier VNI interface).

**The bridge mapping.** Look for `spec.desiredState.ovn.bridge-mappings`. The `localnet:` value is the name you must put in your CUDN's `physicalNetworkName`. The `bridge:` value is expected to be the bridge name you just found.

Extract both without reading the whole document. Both one-liners were run against a live ROVS cluster and returned the values shown. The first prints the bridge name and its uplink port:

```bash
# Bridge name and its uplink port
oc get nncp -o jsonpath='{range .items[*]}{range .spec.desiredState.interfaces[?(@.type=="ovs-bridge")]}{.name}{"\t"}{.bridge.port[*].name}{"\n"}{end}{end}'
```

```
br-eth1	eth1
```

The second prints the localnet name and its bridge:

```bash
# localnet name -> bridge name (this is the value your CUDN needs)
oc get nncp -o jsonpath='{range .items[*]}{range .spec.desiredState.ovn.bridge-mappings[*]}{.localnet}{" -> "}{.bridge}{"\n"}{end}{end}'
```

```
vpc-vlans -> br-eth1
```

Capture the localnet name into a variable and use it everywhere afterwards:

```bash
localnet_name=$(oc get nncp -o jsonpath='{.items[*].spec.desiredState.ovn.bridge-mappings[0].localnet}')
echo "physicalNetworkName for your CUDN: $localnet_name"
```

```
physicalNetworkName for your CUDN: vpc-vlans
```

That last one-liner assumes exactly one policy carries a bridge mapping. It is correct on a stock ROVS cluster, where only `vpc-vlans` has an `ovn.bridge-mappings` block. But `{.items[*]...}` iterates every policy and **concatenates the results with no separator**. If a second mapping-bearing NNCP appeared, you would get something like `vpc-vlansother-name` and no error. If the `->` listing from the second one-liner shows more than one line, set `localnet_name` by hand from that output rather than trusting the variable.

If more than one bridge mapping exists, pick the one whose bridge sits on `eth1`. That is the VM traffic path. The bridge on `eth0` belongs to the cluster and must not be used. Step 4 shows what that second, off-limits mapping looks like in practice.

## Step 3: Confirm the policies are applied everywhere

```bash
oc get nncp
```

Expected output, with names that differ on your cluster:

```
NAME       STATUS      REASON
<bridge>   Available   SuccessfullyConfigured
<mapping>  Available   SuccessfullyConfigured
```

`Available` means every matching node has reconciled the configuration. Check the per-node enactments to confirm that no single worker is lagging:

```bash
oc get nnce
```

Each node produces one enactment per policy, named `<node>.<policy>`. On the healthy three-worker ROVS cluster that is six rows, all `Available`. Real output:

```
NAME                                                               STATUS      STATUS AGE   REASON
kube-<cluster-id>-rovstest-rovspoo-00000167.br-eth1     Available   8d           SuccessfullyConfigured
kube-<cluster-id>-rovstest-rovspoo-00000167.vpc-vlans   Available   8d           SuccessfullyConfigured
kube-<cluster-id>-rovstest-rovspoo-000002a1.br-eth1     Available   8d           SuccessfullyConfigured
kube-<cluster-id>-rovstest-rovspoo-000002a1.vpc-vlans   Available   8d           SuccessfullyConfigured
kube-<cluster-id>-rovstest-rovspoo-0000039f.br-eth1     Available   8d           SuccessfullyConfigured
kube-<cluster-id>-rovstest-rovspoo-0000039f.vpc-vlans   Available   8d           SuccessfullyConfigured
```

Examine any enactment that is not `Available`:

```bash
oc get nnce <enactment-name> -o yaml
```

## Step 4: Confirm the mapping reached OVS on a node

The NNCP is the declaration. This command reads the reality on a node:

```bash
node=$(oc get nodes -o jsonpath='{.items[0].metadata.name}')

oc debug node/$node -- chroot /host \
  ovs-vsctl get Open_vSwitch . external_ids:ovn-bridge-mappings
```

The output is a comma-separated list of `localnet:bridge` pairs. Real output from a ROVS worker:

```
Starting pod/kube-<cluster-id>-rovstest-rovspoo-00000167-debug-xcsbk ...
To use host binaries, run `chroot /host`
"vpc-vlans:br-eth1,physnet:br-ex"

Removing debug pod ...
```

The pair you found in Step 2, `vpc-vlans:br-eth1`, must appear here. If it does not, the CUDN never becomes ready, however correct its YAML is.

The second pair, `physnet:br-ex`, is the cluster's own mapping on `eth0`. It is the concrete case behind the advice in Step 2 about more than one bridge mapping: `physnet` is not published by any NNCP you can read, it belongs to OVN-Kubernetes itself, and putting it in a CUDN's `physicalNetworkName` would point VM traffic at the node's primary interface. Use `vpc-vlans`.

To see the bridge itself, its ports, and that `eth1` is attached:

```bash
oc debug node/$node -- chroot /host ovs-vsctl show
```

## Interface naming on ROVS

Each ROVS bare metal worker has exactly **two** static VNIs. They appear on the host with predictable names:

| Interface | Backed by | Purpose |
|---|---|---|
| `eth0` | Primary static VNI | Worker traffic: pod network, overlay UDNs, master communication. **Do not touch.** |
| `eth1` | Secondary static VNI (carrier) | Carries the dynamic VNI attachments you create. This is the bridge uplink. |

Table: The two static VNI interfaces on a ROVS worker

The `enp*s0np0`-style PCI names that earlier drafts of this series used came from a self-managed bare metal install and do not apply. Confirm what your nodes have:

```bash
oc get nns $node -o jsonpath='{range .status.currentState.interfaces[?(@.type=="ethernet")]}{.name}{"\t"}{.state}{"\t"}{.mac-address}{"\n"}{end}'
```

```
eth0	up	02:00:2C:BA:E0:A2
eth1	up	02:00:2F:BA:E0:A2
```

Do not use `grep -A3 '  - name: eth'` on the raw YAML for this. On a real node it matched the **port lists of the OVS bridges**, not the node's interface list. What came back was a mix of `eth0`, `eth1` and OVN patch ports such as `patch-cluster_udn_...-to-br-int`. The jsonpath in this section asks for the interfaces themselves.

<!-- ev: nns-grep -->

Do not create a second OVS bridge on `eth1`, and never attempt to reconfigure `eth0`. Multiple localnet networks share one bridge and are separated by VLAN ID, not by bridge.

## Multiple localnet networks on one bridge

You do not need a new bridge or a new mapping for each network. VLAN tagging happens in the CUDN, not the NNCP:

- One CUDN with VLAN 250 for production VMs.
- Another CUDN with VLAN 251 for development VMs.
- Both reference the **same** `physicalNetworkName`, because both ride the same bridge mapping.

Adding a network on ROVS is therefore a two-step job. Create a VNI attachment on a new VLAN ([Tutorial 14](14-vni-and-vlan-attachments.md)). Then create a CUDN with the matching VLAN ID ([Tutorial 23](23-cudn-localnet-networking.md)). Nothing at the NNCP layer changes.

## Order of operations on ROVS

1. **Verify** the pre-configured bridge and mapping, and note the localnet name (this tutorial).
2. **Create the CUDN** that references that name, with your chosen VLAN ID: [Tutorial 23](23-cudn-localnet-networking.md).
3. **Create the VNI and attach it** on the same VLAN ID: [Tutorial 14](14-vni-and-vlan-attachments.md).
4. **Attach VMs** to the CUDN through the auto-created NAD: [Tutorial 31](31-vm-on-localnet.md).

## Troubleshooting

**`oc get nncp` returns nothing on a ROVS cluster.** The add-on is expected to have created these. Confirm the cluster is a Virtualization Service cluster (`ibmcloud ks cluster get --cluster CLUSTER` and check the offering) and that the `openshift-virtualization` add-on is enabled. Do not create the NNCPs by hand: they are add-on-managed resources.

**A policy is `Degraded` or an enactment is `Failing`.** Read the enactment (`oc get nnce <name> -o yaml`) for the NMState error. Do not "fix" an add-on-managed policy by editing it. The add-on reverts it.

**A CUDN stays in a non-ready state.** The usual cause is a name mismatch between the CUDN's `physicalNetworkName` and the `localnet:` value in the bridge mapping. Run Step 2 again and compare the strings exactly.

## Where these come from

- [Managing virtual network interfaces for OpenShift Virtualization](https://cloud.ibm.com/docs/openshift?topic=openshift-vni-virtualization)

## Next steps

- **[23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md)**: create the localnet CUDN that references the localnet name you read off the cluster.
- **[24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md)**: overlay L2 segments, which need no bridge at all.
- **[14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md)**: the VPC side of the same VLAN.
