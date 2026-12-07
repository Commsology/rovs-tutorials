# Create a localnet CUDN on ROVS for VMs on a VPC subnet
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-09 -->
<!-- style: v1 -->

Create a localnet CUDN on ROVS so VMs get VPC-routable IP addresses, then check the CUDN, its NADs and the VLAN settings against the cluster.

A localnet CUDN connects VMs directly to your VPC network. VMs on it get VPC-routable IP addresses and can communicate with other VPC resources, the internet (via public gateways or floating IPs), and on-premises networks (via VPN or Direct Link). This is like a VLAN-backed port group in VMware; it is an approximate mapping for orientation, not an IBM statement.

This tutorial creates a complete localnet network. On OpenShift Virtualization Service (ROVS) the node-level plumbing already exists, so the CUDN is the first thing you create. The steps were run on a ROVS cluster: a VM attached to a CUDN built from them reached the VPC gateway and the public internet, and the network was then torn down. The outputs in the steps are captured from that run.
<!-- ev: tested-run -->

Other teams' names in the captured output are replaced with this series' example names (`cudn-vdi`). Only the names changed; every other value is as captured.

![Diagram: a localnet CUDN, which you create, references a pre-configured bridge mapping and OVS bridge on eth1, which connect to the VPC network you create.](images/23/localnet-layers.drawio.svg)

[Download the diagram](images/23/localnet-layers.drawio.svg) to edit it in draw.io.

The diagram shows four layers from left to right. The CUDN with the localnet topology references the `physicalNetworkName` read off your cluster, and the VLAN 250. You create it. It references the NNCP bridge mapping, which maps the localnet name to a bridge name. The mapping references the NNCP OVS bridge, which is the bridge to the carrier interface `eth1`. Both are pre-configured on ROVS. The bridge connects physically to the VPC network, a subnet and a VNI that you create and attach with `ks vni attach baremetal`.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **CUDN** (ClusterUserDefinedNetwork): a cluster-wide network definition. A **localnet** CUDN connects VMs directly to a physical or VPC network through an OVS bridge.
- **OVS** (Open vSwitch): the virtual switch whose bridge carries localnet traffic to the uplink NIC.
- **OVN** (Open Virtual Network): the layer that builds a logical switch for each CUDN.
- **NNCP** (NodeNetworkConfigurationPolicy): the policy that holds the bridge mapping, which names the localnet. IBM pre-configures it on ROVS.
- **NAD** (NetworkAttachmentDefinition): the object the CUDN creates in each matching namespace. Its name matches the CUDN name.
- **VPC** (Virtual Private Cloud): the IBM Cloud network that the localnet CUDN connects VMs to.
- **VNI** (virtual network interface): the VPC interface you attach to the cluster with `ibmcloud ks vni attach baremetal`.
- **VLAN**: the tag number that links the VNI attachment, the CUDN and the VPC subnet.
- **IPAM**: IP address management. It is disabled on a localnet CUDN, because the VPC manages the addresses.
- **Geneve**: the tunnel that Layer 2 overlay networks use.

## What localnet does

A localnet CUDN creates an OVN logical switch that is directly mapped to a physical or VPC network through an OVS bridge. Unlike Layer 2 overlay networks that use Geneve tunnels, localnet traffic goes directly onto the physical network through the OVS bridge's uplink NIC.

VMs on a localnet CUDN behave as if they are plugged directly into a VPC subnet. The VPC's DHCP server can assign their IP addresses, VPC security groups apply to their traffic, and VPC routing tables determine where their packets go.

Table: Constraints on localnet

| Constraint | Consequence |
|---|---|
| Localnet **cannot** be a primary network | `role` is always `Secondary`. Most VMs on localnet also keep a pod-network interface, but KubeVirt does not insist: a VM whose only interface was the localnet one ran normally. It has no pod-network connectivity. |
| **Regular pods gain nothing** from a localnet UDN | A pod can attach, but IPAM is disabled, so OVN never gives that interface an address. Localnet is for VM workloads. |
| One VPC subnet per VLAN ID | A VLAN ID must be unique per subnet. Do not reuse one VLAN across two subnets. |
| The VLAN is node-local plumbing | It does not create a Layer 2 domain between workers. The VPC subnet provides that. |
| VNIs are zonal and cannot float between zones | A VM on localnet cannot be live migrated to another zone. |

## How the layers connect

Three layers connect together. On ROVS, IBM owns the bottom two rows of the cluster side:

The diagram at the top of this page shows the layers.

## Before you begin

1. Verify the pre-configured OVS bridge and bridge mapping, and note the localnet name IBM used, as [22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md) shows. You do not create these on ROVS.
2. Have a VPC subnet in the same zone as your workers. See [11 -- Create VPC address prefixes and subnets for ROVS](11-subnets-and-address-prefixes.md).
3. Create a VNI in VPC and attach it with `ibmcloud ks vni attach baremetal` on the VLAN ID you are about to use. See [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md).

## Step 1: Read the localnet name from your cluster

Read the localnet name off your own cluster. Do not copy it from this page:

```bash
localnet_name=$(oc get nncp -o jsonpath='{.items[*].spec.desiredState.ovn.bridge-mappings[0].localnet}')
echo "$localnet_name"
```

On ROVS the `openshift-virtualization` add-on creates the bridge mapping. IBM names the value `vpc-vlans` in its [localnet troubleshooting topic](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-localnet-udn-not-working) and its [localnet examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples), but as a value to check rather than one you are guaranteed. On a live ROVS cluster the command returned `vpc-vlans`, over bridge `br-eth1`. This matches the value IBM uses in its manual instructions for standard clusters, which set `localnet: "vpc-vlans"` ([CUDN prerequisites](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-udn-prerequisites)).
<!-- ev: physical-network-name -->

The name will almost certainly be `vpc-vlans`, but read it anyway. IBM has not committed to the name, the command costs nothing, and a mismatch is the single most common reason a localnet CUDN comes up with no connectivity. Use what Step 2 of [22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md) returns.

## Step 2: Create the CUDN

Create the CUDN, with the localnet name from Step 1 as `physicalNetworkName`:

```bash
cat <<EOF | oc apply -f -
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: vlan250
spec:
  namespaceSelector:
    matchExpressions:
    - key: kubernetes.io/metadata.name
      operator: In
      values: ["project-1", "project-2"]
  network:
    topology: Localnet
    localnet:
      role: Secondary
      physicalNetworkName: $localnet_name
      ipam:
        mode: Disabled
      vlan:
        mode: Access
        access:
          id: 250
EOF
```

The fields are explained in [How the CUDN fields work](#how-the-cudn-fields-work).

## Step 3: Check the CUDN

List the CUDNs:

```bash
oc get clusteruserdefinednetwork
```

The output has no `STATUS` column, because the CRD has no such printer columns. Do not wait for one. Output:

```
NAME                         AGE
cudn-rovs-vm-subnet-3        23d
cudn-vdi                     27d
vlan250                      9s
```
<!-- ev: no-status-column -->

The readiness signal is a condition. This command prints it:

```bash
oc get clusteruserdefinednetwork vlan250 \
  -o jsonpath='{range .status.conditions[*]}{.type}{" | "}{.status}{" | "}{.reason}{" | "}{.message}{"\n"}{end}'
```

```
NetworkCreated | True | NetworkAttachmentDefinitionCreated | NetworkAttachmentDefinition has been created in following namespaces: [project-1]
```

`NetworkCreated = True`, with your namespaces listed in the message, is what "ready" means. The message names every namespace the selector matched, so read it as a check on your selector, not just on the network.

## Step 4: Check the auto-created NADs

List the NADs in all namespaces:

```bash
oc get net-attach-def -A
```

The output shows NADs in the target namespaces, and only there:

```
NAMESPACE    NAME       AGE
project-1    vlan250    11s
project-2    vlan250    11s
```

The NAD name matches the CUDN name. This is the name you reference in your VM's network interface configuration.

## Step 5: Check the NAD details

Read the NAD's configuration:

```bash
oc get net-attach-def vlan250 -n project-1 -o jsonpath='{.spec.config}'
```

The NAD shows the OVN-Kubernetes configuration the CUDN generated. Real output, reformatted:

```json
{"cniVersion":"1.1.0","mtu":9000,"name":"cluster_udn_vlan250",
 "netAttachDefName":"project-1/vlan250","physicalNetworkName":"vpc-vlans",
 "role":"secondary","topology":"localnet","type":"ovn-k8s-cni-overlay","vlanID":250}
```

This is the fastest single check that the VLAN ID and the physical network name both came out as you intended. The MTU is 9000: localnet inherits the VPC's jumbo frames. Do not modify the NAD; the CUDN manages it.

## Step 6: Give the VM the right IP address

The CUDN does not hand out addresses. IPAM is disabled, so you must choose one of two approaches, and both need a step outside the CUDN. Without one of these, the VM gets no usable address: a VM with a random KubeVirt MAC and no static configuration does not receive the VNI's reserved IP, because VPC DHCP has no way to recognise it.

### Option A: DHCP with a matching MAC

IBM's localnet example does this, and IBM also shows assigning the address statically in the guest as an alternative. VPC DHCP hands out the VNI's IP to whichever interface presents the VNI's MAC address. Read the MAC off the attachment and pin it on the VM's interface:

```bash
ibmcloud ks vni ls --cluster-id $cluster_id
```

Then set `macAddress` on the VM's interface to the value in the MAC Address column. The full walkthrough is in [33 -- Assign a ROVS VM an IP from VPC DHCP with a matching MAC](33-vm-with-dhcp-and-mac.md).

### Option B: static addressing inside the guest

Configure the VNI's IP, the subnet gateway and DNS in cloud-init. The full walkthrough is in [31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md).

Option B does not need the VNI's MAC. A VM was booted with a random KubeVirt MAC (`02:93:9d:63:e3:69`, unrelated to the VNI's `02:00:04:CA:A5:31`) and the VNI's address set statically by cloud-init. It reached the VPC subnet gateway and the public internet:

```
$ ping -c3 172.16.250.1
3 packets transmitted, 3 received, 0% packet loss
rtt min/avg/max/mdev = 0.330/0.754/1.487/0.520 ms

$ ping -c3 1.1.1.1
3 packets transmitted, 3 received, 0% packet loss
rtt min/avg/max/mdev = 12.477/13.012/13.685/0.502 ms
```

The VPC fabric associates traffic with the VNI by VLAN tag and source address, not by MAC. Matching the MAC (Option A) is what makes DHCP work; it is not a condition of connectivity.
<!-- ev: option-b-random-mac -->

## How the CUDN fields work

### physicalNetworkName

```yaml
physicalNetworkName: <the localnet value from your bridge mapping>
```

This must match the `localnet:` value in the NNCP bridge mapping on your cluster, character for character. A mismatch means OVN cannot find the bridge, and VM traffic never reaches the physical network. Confirm it with:

```bash
oc get nncp -o jsonpath='{range .items[*]}{range .spec.desiredState.ovn.bridge-mappings[*]}{.localnet}{" -> "}{.bridge}{"\n"}{end}{end}'
```

### VLAN configuration

```yaml
vlan:
  mode: Access
  access:
    id: 250
```

The VLAN ID must match the `--vlan` value you passed to `ibmcloud ks vni attach baremetal` ([14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md)). The CUDN must use the same ID so that OVS tags the traffic correctly for the VPC network to accept it.

`mode: Access` means all traffic on this network is tagged with the specified VLAN ID. This is the standard configuration for localnet.

IBM's page [Managing VNIs for OpenShift Virtualization](https://cloud.ibm.com/docs/openshift?topic=openshift-vni-virtualization) gives the CLI range as 1-500. IBM's localnet tutorial ([Localnet UDN examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples)) narrows it to 2 - 500 and says VLANs 501 - 4094 are currently restricted. The two IBM pages disagree about whether VLAN 1 is usable; take the narrower one. A VLAN ID must be unique per VPC subnet, though several VNIs on the same subnet may share one.

A mismatched VLAN can still look like it works. VPC DHCP may respond even when the VLAN IDs do not line up, so a VM that has an IP address is not proof the path is correct. Test with traffic, not with `ip addr`.

### IPAM mode

```yaml
ipam:
  mode: Disabled
```

IPAM is disabled because the VPC manages IP addresses for this network. OVN does not manage IPs for VPC-connected interfaces.

This is also why a localnet UDN is not useful to an ordinary pod. Localnet is designed for VM workloads that either take an address by DHCP or have one configured statically inside the guest.

A pod can attach to a localnet CUDN, but its interface has no address. A pod annotated `k8s.v1.cni.cncf.io/networks: <cudn-name>` was scheduled and reached `Running`:

```
Normal  AddedInterface  multus  Add eth0 [172.17.2.120/24] from ovn-kubernetes
Normal  AddedInterface  multus  Add net1 [] from scratch-w1-e2e/scratch-w1-e2e-localnet-cudn
```

The brackets on `net1` are empty. The pod's `network-status` annotation shows the same: the localnet interface has a MAC and no `ips` array at all.

```json
{
    "name": "scratch-w1-e2e/scratch-w1-e2e-localnet-cudn",
    "interface": "net1",
    "mac": "9a:83:af:35:17:00",
    "dns": {}
}
```

Nothing stops you wiring a pod to a localnet CUDN, but you get an addressless interface and no admission error to tell you why. The failure is silent rather than loud, which matters when you are debugging. A VM works because its guest OS configures the address itself.
<!-- ev: pod-attach -->

### Namespace selector

```yaml
namespaceSelector:
  matchExpressions:
  - key: kubernetes.io/metadata.name
    operator: In
    values: ["project-1", "project-2"]
```

The CUDN auto-creates a NAD in each matching namespace. Only VMs in these namespaces can attach to this network. The label `kubernetes.io/metadata.name` is automatically set on every namespace to its name, so this selector matches namespaces by name.

To make the network available to all namespaces with a specific label:

```yaml
namespaceSelector:
  matchLabels:
    network-tier: production
```

## What VMs get on localnet

When a VM attaches to a localnet CUDN, it receives:

- A VPC-routable IP address, but only if you arrange for it (see Step 6).
- Direct Layer 2 connectivity to the VPC subnet. The VM can ARP for and communicate with other devices on the same subnet.
- VPC routing. Traffic to other VPC subnets, the internet (via public gateway), or on-premises networks follows VPC routing tables.
- VPC security group enforcement. The security group attached to the VNI applies to all traffic that leaves the worker. Traffic between two VMs on the same worker is switched inside OVS and never reaches the VPC fabric, so security groups do not see it.

The VM is effectively "on the wire" from the VPC's perspective.

## Troubleshooting

### CUDN stuck in Progressing state

The `physicalNetworkName` almost certainly does not match the `localnet:` value in the bridge mapping. Re-read the real value (`oc get nncp -o yaml`) and compare the strings exactly. Also confirm both pre-configured NNCPs are `Available`.

### NAD not created in a namespace

Verify the namespace has the correct label. Check with `oc get namespace <name> --show-labels`. The `kubernetes.io/metadata.name` label is automatic, but custom labels must be applied manually.

### VM gets no IP address

Confirm the VNI is attached (`ibmcloud ks vni ls --cluster-id CLUSTER_ID`) and that its VLAN ID matches the CUDN. If the attachment is pinned to a worker with `--worker`, the VM must be scheduled on that worker; use a floating attachment (`--cluster-id`) if it moves. Then check that the VM either presents the VNI's MAC address or has a static address configured, as Step 6 describes.

### VM has an IP but cannot reach other VPC resources

Check the security group on the VNI before anything else. A security group created with `ibmcloud is security-group-create` has no rules, and a VNI carrying it silently drops everything, including ICMP to the subnet gateway. This produced a total connectivity failure while testing this chain, and it looked exactly like a VLAN or bridge-mapping fault:

```bash
ibmcloud is security-group-rules $sg_name          # "No rules were found."
ibmcloud is security-group-rule-add $sg_name inbound icmp
ibmcloud is security-group-rule-add $sg_name outbound any
```

Adding those two rules restored the gateway ping with no other change. Only once the security group has rules is it worth checking VPC routing tables, and verifying the VLAN ID in the CUDN matches the VLAN attachment.
<!-- ev: empty-security-group -->

## VMware comparison

This is an approximate mapping for orientation, not an IBM statement.

Table: VMware concepts and their ROVS localnet equivalents

| VMware | ROVS localnet |
|---|---|
| Create a VLAN-backed port group on a vDS | Create a localnet CUDN |
| Port group VLAN ID | CUDN `vlan.access.id`, matching the VNI attachment's `--vlan` |
| vDS uplink (physical NIC) | OVS bridge port on `eth1`, pre-configured by IBM on ROVS |
| VM gets IP from physical DHCP/network | VM gets IP from VPC DHCP, but only if its MAC matches the VNI's |
| Traffic goes directly onto physical VLAN | Traffic goes directly onto the VPC subnet via the OVS bridge |
| NSX logical switch (VLAN-backed) | Localnet CUDN + the pre-configured bridge mapping |

## Where these come from

The IBM statements on this page come from these IBM Cloud pages:

- [Managing VNIs for OpenShift Virtualization](https://cloud.ibm.com/docs/openshift?topic=openshift-vni-virtualization)
- [Localnet UDN examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples)
- [CUDN prerequisites](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-udn-prerequisites)
- [Localnet troubleshooting topic](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-localnet-udn-not-working)

## Next steps

- [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md): create overlay L2 segments for isolated VM networks.
- [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md): give overlay VMs external connectivity via a router pod.
- [31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md): create a VM that uses this localnet network.
