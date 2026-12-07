# Attach a VNI to a ROVS cluster with a VLAN attachment
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-09 -->
<!-- style: v1 -->

Create a VPC virtual network interface (VNI), attach it to a ROVS bare metal worker on a VLAN, pinned or floating, then list it, detach it and clean up.

This is the canonical pattern for the whole series. Every other tutorial that needs a VM to have a VPC-routable address refers back to this page rather than repeating the commands.

The commands and outputs on this page were run on a ROVS cluster.
<!-- ev: commands-run-status -->

![Diagram: a VPC subnet 10.240.1.0/24, a VNI at 10.240.1.10 and a VLAN attachment on VLAN 250, pinned or floating, reach the carrier VNI on eth1, a pre-configured OVS bridge, a localnet CUDN and the VM.](images/14/vni-vlan-chain.drawio.svg)

[Download the diagram](images/14/vni-vlan-chain.drawio.svg) to edit it in draw.io.

The diagram shows the chain from a VPC subnet to a VM. The VNI is created in VPC with `ibmcloud is virtual-network-interface-create`. The VLAN attachment is created with `ibmcloud ks vni attach baremetal`. Both sides must agree on the VLAN ID: the CUDN's `vlan.access.id` and the attachment's `--vlan` are the same number, or no traffic flows. The VNI, `10.240.1.10` with a MAC address and a security group, sits on the subnet `10.240.1.0/24`. The VLAN attachment, VLAN 250, is pinned to one worker with `--worker`, or floating with `--cluster-id`, which follows the workload between workers in the same zone. Traffic then reaches the worker over the carrier VNI on `eth1`, a pre-configured OVS bridge and the OVN localnet CUDN on VLAN 250, and then the VM's vNIC. The worker also has a primary static VNI on `eth0`.

Creating a VNI and attaching it is analogous to adding a vNIC to a VM on a specific port group in VMware. The VPC subnet is the network segment, the VNI is the virtual NIC, and the VLAN attachment is the trunk port that carries that segment to the host. This comparison is an approximate mapping for orientation, not an IBM statement.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **VPC**: the IBM Cloud virtual private cloud that holds the subnets, VNIs and security groups on this page.
- **VNI** (virtual network interface): the VPC-side identity of a VM's network interface. It lives on a VPC subnet and carries a private IP address and a MAC address.
- **VLAN attachment**: the binding of a VNI to a bare metal worker, or to the whole cluster, on a VLAN ID.
- **Static VNI**: one of the two VNIs IBM creates and attaches to each bare metal worker. Not yours to change.
- **Dynamic VNI**: a VNI you create in VPC and then attach to the cluster.
- **Carrier VNI**: the secondary static VNI, on `eth1`, which carries the dynamic VNI attachments.
- **Pinned attachment**: an attachment to one worker node, made with `--worker`.
- **Floating attachment**: a cluster-scoped attachment, made with `--cluster-id`, that follows the workload between workers in the same zone.
- **Reserved IP**: an address held on a VPC subnet so that you know it before the VM exists.
- **Floating IP**: an address that can be bound to a VNI. See [13 -- Reserve private IPs and floating IPs for ROVS VMs](13-reserved-and-floating-ips.md).
- **Security group**: the set of VPC rules that decide which traffic a VNI accepts and sends.
- **Zone**: the availability zone that VNIs, subnets and worker nodes each belong to.
- **CUDN** (ClusterUserDefinedNetwork): a network the cluster defines for VMs and pods. A localnet CUDN maps to a VLAN.
- **UDN** (user-defined network): a network the cluster defines for workloads.
- **OVS** (Open vSwitch): the virtual switch on each worker.
- **DHCP** (Dynamic Host Configuration Protocol): the service that hands a VM its IP address.
- **NAT** (network address translation): rewriting an address in traffic as it passes.

## About the examples

An output block introduced as captured, or shown with a `$` prompt, is real output from that cluster with account and user names trimmed. Blocks that are *illustrative* say so on the line that introduces them. The placeholder names in the commands (`my-vpc`, `web-vm-1`, `10.240.1.0/24`) are this page's examples rather than the values any run used. Where a block shows real values, they are the run's own (`omnissa-sno-vm-01`, `172.16.250.0/24`, `scratch-` names).

Other teams' names in the captured output are replaced with this series' example names (`team-alpha-*`). Only the names changed. Every other value is as captured.

## Before you begin

On ROVS, worker nodes are **not provisioned in your account**. They belong to IBM. That means `ibmcloud is bare-metal-server-network-attachment-create`, the command for a bare metal server you own, has no valid target and cannot be used. VNI attachment on ROVS goes through the **cluster** API: `ibmcloud ks vni attach baremetal`.

You need:

- IBM Cloud CLI with the `is` (VPC infrastructure) and `ks` (Kubernetes Service) plugins installed.
- A running ROVS cluster with bare metal workers.
- An existing VPC, a subnet in the same zone as the worker you will attach to, and a security group.
- IAM: the **Operator** platform role for Kubernetes Service, and **Editor** or **Administrator** for VPC Infrastructure Services.

## The two kinds of VNI

### Static VNIs (IBM's, not yours)

When a bare metal worker is provisioned, IBM automatically creates and attaches **two** VNIs to it:

| VNI | Host interface | Carries |
|---|---|---|
| Primary | `eth0` | Worker traffic: pod network, overlay UDNs, communication with the cluster master |
| Secondary (carrier) | `eth1` | A carrier for the dynamic VNI attachments that you create |

Table: The two static VNIs on each bare metal worker

These VNIs are visible in your VPC account, but they are **not yours to change**.

!!! danger "Do not modify the static VNIs"
    IBM states that any change to a static VNI is unsupported -- no floating IPs, no security group changes, no property edits. Modifying them can break cluster connectivity. If you see two VNIs per worker that you did not create, leave them alone. Source: [Understanding Virtual Network Interfaces in VPC clusters](https://cloud.ibm.com/docs/openshift?topic=openshift-vpc-vni).

### Dynamic VNIs (yours)

A dynamic VNI is one you create in VPC and then attach to the cluster. It is the VPC-side identity of a VM's network interface: it lives on a VPC subnet, carries a private IP address and a MAC address, and can have security groups and a floating IP bound to it.

Dynamic VNI traffic reaches the worker over the carrier VNI on `eth1`, tagged with a VLAN ID. On the cluster side, a pre-configured OVS bridge on `eth1` hands that VLAN to a localnet CUDN, which hands it to the VM's vNIC.

## Step 1: Collect the identifiers

```bash
# Cluster ID
ibmcloud ks clusters
cluster_id="<cluster-id>"      # from `ibmcloud ks clusters`

# Worker IDs and their zones
ibmcloud ks workers --cluster $cluster_id
# Illustrative shape of the output, not a capture:
# ID                                                    Zone         Status
# kube-<cluster-id>-mycluster-default-00000123  us-south-1   Ready
worker_id="kube-<cluster-id>-mycluster-default-00000123"
```

Set the rest of the variables:

```bash
vpc_name="my-vpc"
vm_subnet_name="vm-subnet-zone1"       # must be in the SAME zone as the worker
security_group_name="vm-sg"
vm_name="web-vm-1"
vlan_id=250                            # see the VLAN ID rules below
```

## Step 2: Reserve an IP address (optional)

```bash
ibmcloud is subnet-reserved-ip-create $vm_subnet_name \
  --name ${vm_name}-rip \
  --address 10.240.1.10
```

Reserving the address first means you know the VM's IP before the VM exists. See [13 -- Reserve private IPs and floating IPs for ROVS VMs](13-reserved-and-floating-ips.md).

You need the reserved IP's **ID**, not its name, in Step 3:

```bash
rip_id=$(ibmcloud is subnet-reserved-ips $vm_subnet_name --output JSON \
  | jq -r --arg n "${vm_name}-rip" '.[] | select(.name==$n) | .id')
echo $rip_id
```

## Step 3: Create the VNI in VPC

```bash
ibmcloud is virtual-network-interface-create \
  --name ${vm_name}-vni \
  --vpc $vpc_name \
  --rip $rip_id \
  --sgs $security_group_name \
  --auto-delete false
```

### Pass the reserved IP by ID, without `--subnet`

The `--rip` and `--subnet` flags are mutually exclusive, and the name form of a reserved IP is unusable. Both rejections come from the CLI's own argument checks, so they fire before any API call: no cluster, subnet or permission changes the outcome. The error text in the blocks that follow is verbatim. The command lines use this page's example names.

```
$ ibmcloud is virtual-network-interface-create --name web-vm-1-vni \
    --vpc my-vpc --subnet vm-subnet-zone1 --rip web-vm-1-rip ...
FAILED
Incorrect Usage: Options --rip can not be set along with options
--rip-address, --rip-auto-delete, --rip-name, --subnet.
```

Drop `--subnet` and pass the reserved IP by name instead, and the CLI rejects that too:

```
$ ibmcloud is virtual-network-interface-create --name web-vm-1-vni \
    --vpc my-vpc --rip web-vm-1-rip ...
FAILED
Incorrect Usage: Option --subnet must be supplied if the supplied
reserved IP is in name format.
```

So when you bind a pre-existing reserved IP, pass the reserved IP **by ID, with no `--subnet`**. The subnet is inferred from it. The CLI's own built-in `--help` examples show `--rip <name> --subnet <name> --vpc <name>`, which the same CLI then rejects -- do not copy them.

`--vpc` is not required in this form. `virtual-network-interface-create --name <n> --rip <RESERVED_IP_ID> --auto-delete false`, with neither `--vpc` nor `--subnet`, succeeded and came back with both resolved from the reserved IP: `Subnet omnissa-sno-vm-01`, `VPC rovs-prod`. Passing `--vpc` costs nothing and documents intent, so the Step 3 command keeps it. With CLI plugin `vpc-infrastructure` 17.2.0, the same form with `--sgs` added was refused: `Incorrect Usage: option for '--vpc' is required.` With `--vpc` it succeeded.

### Other valid forms

Two other forms are valid, and both were run successfully:

```bash
# Let VPC pick the next free address on the subnet (no reserved IP of your own)
ibmcloud is virtual-network-interface-create \
  --name ${vm_name}-vni \
  --vpc $vpc_name \
  --subnet $vm_subnet_name \
  --sgs $security_group_name \
  --auto-delete false
```

```bash
# Create the reserved IP inline, in the same command -- recommended
ibmcloud is virtual-network-interface-create \
  --name ${vm_name}-vni \
  --vpc $vpc_name \
  --subnet $vm_subnet_name \
  --rip-address 10.240.1.10 \
  --rip-name ${vm_name}-rip \
  --rip-auto-delete true \
  --sgs $security_group_name \
  --auto-delete false
```

The inline form (the second) sets `auto_delete: true` on the reserved IP, and the address is then released when the VNI is deleted. A reserved IP created separately with `subnet-reserved-ip-create` has `auto_delete: false` and **survives** the VNI. With the inline form, deleting the VNI left no reserved IP behind. With a separately created reserved IP, the address remained allocated. See [Step 6](#step-6-detach-the-vni-and-clean-up).

### `--auto-delete` must be false at creation

The VPC API rejects `--auto-delete true` on a VNI that has no target. The VNI has no target until you attach it in Step 4, so create it with `--auto-delete false`. Pass `--auto-delete` to the *attach* command instead if you want the VNI removed when it leaves the cluster. The real error:

```
FAILED
Error code: bad_field
Error message: auto_delete must be false if the virtual network interface is unbound
Error target name: auto_delete, type: field
Error target value: true
```

### Record the VNI ID and the MAC address

```bash
vni_id=$(ibmcloud is virtual-network-interface ${vm_name}-vni --output JSON | jq -r '.id')
echo $vni_id
```

The create response reports `"mac_address": null`, and `primary_ip.address` as `0.0.0.0`, because the VNI is still `lifecycle_state: pending` at that instant. That is a snapshot of a half-built object, not a statement about when the MAC is assigned. Read back a few seconds later, the same VNI was `stable` with a real MAC, while `target` was still `null`, which is before any attach. Both reads follow:

```
$ ibmcloud is virtual-network-interface-create --name scratch-w1fix-vni-b \
    --vpc rovs-prod --subnet omnissa-sno-vm-01 --auto-delete false --output JSON \
  | jq '{name, mac_address, lifecycle_state, target}'
{
  "name": "scratch-w1fix-vni-b",
  "mac_address": null,
  "lifecycle_state": "pending",
  "target": null
}

$ ibmcloud is virtual-network-interface scratch-w1fix-vni-b --output JSON \
  | jq '{name, mac_address, lifecycle_state, target}'
{
  "name": "scratch-w1fix-vni-b",
  "mac_address": "02:00:0E:CA:A5:31",
  "lifecycle_state": "stable",
  "target": null
}
```

The first read-back after the create, a few seconds later, already reported `stable`. The rule is to wait for `stable`, not for the attach:

```bash
until [ "$(ibmcloud is virtual-network-interface $vni_id --output JSON | jq -r '.lifecycle_state')" = stable ]; do
  sleep 2
done
vni_mac=$(ibmcloud is virtual-network-interface $vni_id --output JSON | jq -r '.mac_address')
echo $vni_mac
```

This matters for the DHCP-by-MAC pattern in [33 -- Assign a ROVS VM an IP from VPC DHCP with a matching MAC](33-vm-with-dhcp-and-mac.md): you can read the MAC here, in Step 3, and write the VM manifest before Step 4 runs.

## Step 4: Attach the VNI to the cluster

This is the step that has no equivalent outside a managed cluster. Choose **pinned** or **floating**:

```bash
# Pinned: the VNI serves workloads on one specific worker node
ibmcloud ks vni attach baremetal \
  --worker $worker_id \
  --vni $vni_id \
  --vlan $vlan_id \
  --auto-delete
```

```bash
# Floating: the VNI serves the whole cluster and follows the VM between
# workers in the same zone during live migration
ibmcloud ks vni attach baremetal \
  --cluster-id $cluster_id \
  --vni $vni_id \
  --vlan $vlan_id \
  --auto-delete
```

Real output from a pinned attach is two lines. There is **no** summary table:

```
OK
Successfully attached VNI 02d7-00000007-0000-4000-8000-000000000007 to worker node kube-<cluster-id>-rovstest-rovspoo-00000167.
```

A **floating** attach prints exactly the same two lines, naming whichever worker the cluster placed it on. That worker is not a commitment: a floating attachment moves. A VNI attached while sitting on worker `...-000002a1` had moved to `...-00000167` by the time the VM using it was running there.

## Step 5: List the attachments

```bash
# Everything attached to the cluster
ibmcloud ks vni ls --cluster-id $cluster_id

# Just one worker
ibmcloud ks vni ls --worker $worker_id
```

Real output. The last two rows are a pinned and a floating attachment. The rest are pre-existing:

```
OK
VNI ID                                      Worker Node                                              IP Address      MAC Address         VLAN   Floating   Auto-delete
02d7-00000008-0000-4000-8000-000000000008   kube-<cluster-id>-rovstest-rovspoo-00000167   192.168.199.4   02:00:01:CC:70:4B   199    yes        no
02d7-00000009-0000-4000-8000-000000000009   kube-<cluster-id>-rovstest-rovspoo-00000167   172.16.48.6     02:00:03:CC:C1:B1   221    yes        no
02d7-0000000a-0000-4000-8000-00000000000a   kube-<cluster-id>-rovstest-rovspoo-000002a1   10.243.130.4    02:00:01:CC:C1:AF   220    yes        no
02d7-00000007-0000-4000-8000-000000000007   kube-<cluster-id>-rovstest-rovspoo-00000167   172.16.250.30   02:00:02:CA:A5:31   301    no         yes
02d7-0000000b-0000-4000-8000-00000000000b   kube-<cluster-id>-rovstest-rovspoo-00000167   172.16.250.31   02:00:03:CA:A5:31   302    yes        yes
```

The **Floating** and **Auto-delete** columns print `yes` / `no`, not `true` / `false` and not `-`. `Floating` is `no` for a `--worker` attachment and `yes` for a `--cluster-id` one. It is how you tell the two apart after the fact.

This is also the quickest way to get a VNI's **MAC address**, which you need if you want the VM to pick up its VPC IP by DHCP. See [33 -- Assign a ROVS VM an IP from VPC DHCP with a matching MAC](33-vm-with-dhcp-and-mac.md).

`--output json` returns a GraphQL envelope rather than a flat list. The shape, and a `jq` filter that works against it, are in [60 -- Build a ROVS VM on a localnet network with internet access](60-end-to-end-localnet-vm.md#step-8-clean-up).

## Step 6: Detach the VNI and clean up

```bash
ibmcloud ks vni detach --worker $worker_id --vni $vni_id -f
```

For a floating attachment, run `ibmcloud ks vni ls --cluster-id $cluster_id` first to find which worker currently holds it, then detach using that worker ID. `--cluster-id` is also accepted in place of `--worker` and works on a floating attachment, so you can skip the lookup:

```bash
ibmcloud ks vni detach --cluster-id $cluster_id --vni $vni_id -f
```

`-f` skips the confirmation prompt. Real output:

```
OK
Successfully detached VNI 02d7-00000007-0000-4000-8000-000000000007 from worker node kube-<cluster-id>-rovstest-rovspoo-00000167.
```

If the attachment was created with `--auto-delete`, detaching also deletes the VNI. Looking the ID up afterwards gives this, captured against a VNI deleted moments earlier:

```
$ ibmcloud is virtual-network-interface 02d7-0000000c-0000-4000-8000-00000000000c
Getting virtual network interface 02d7-0000000c-0000-4000-8000-00000000000c under account ROKS Virtualization as user ...
FAILED
Failed to show virtual network interface.

FAILED
Error code: not_found
Error message: virtual_network_interface not found
Trace ID: 0000000d-0000-4000-8000-00000000000d
```

`not_found` here is the success signal, not an error to debug.

A VNI is also detached, and deleted if it has `--auto-delete`, when you do not detach it yourself. IBM says a VNI that is attached to a worker or to the cluster but is not used by any VM stays on its bare metal worker. When that worker is replaced, explicitly or by an update, the VNI is detached, and with `--auto-delete` it is deleted too. You are not notified and cannot prevent it. To keep the VNI, use it with a VM before the replacement, or list the VNIs on the worker first and attach them again afterwards ([IBM: VNIs for virtualization](https://cloud.ibm.com/docs/openshift?topic=openshift-vni-virtualization)).
<!-- ev: vni-unused-detached -->

Otherwise, delete the VNI yourself:

```bash
ibmcloud is virtual-network-interface-delete $vni_id --force
```

### `--auto-delete` does not release a separately reserved IP

A reserved IP created by `subnet-reserved-ip-create` outlives the VNI that used it, simply unbound. The following output was captured immediately after deleting a VNI that held a separately created reserved IP (other rows on the subnet omitted):

```
$ ibmcloud is subnet-reserved-ips omnissa-sno-vm-01
Listing reserved IPs of subnet omnissa-sno-vm-01 under account ROKS Virtualization as user ...
ID                                          Name                Address         Auto delete   Owner   Target   Target type
02d7-0000000e-0000-4000-8000-00000000000e   scratch-w1fix-rip   172.16.250.77   false         user    -        -
```

The listing has seven columns. An unbound reserved IP prints `-` under both **Target** and **Target type**. There is no `(no target)` string. The column that matters is **Auto delete**: it is `false`, and that is the whole problem. The reserved IP's *own* `auto_delete` property governs the address, and `subnet-reserved-ip-create` sets it to `false`. `--auto-delete` on the attachment only ever covers the VNI.

The same address survived the other route as well: `ks vni detach` on an auto-delete attachment, which deletes the VNI. Whatever removes the VNI, the reserved IP is a separate resource with its own flag.

Two ways out, both verified:

- Create the reserved IP inline on the VNI with `--rip-auto-delete true` (Step 3). The address is then released with the VNI and nothing is left behind.
- Or delete it explicitly as the last cleanup step:

  ```bash
  ibmcloud is subnet-reserved-ip-delete $vm_subnet_name ${vm_name}-rip --force
  ```

Finish a teardown by listing the subnet's reserved IPs and confirming yours is gone.

## Flag reference: `ibmcloud ks vni attach baremetal`

```
ibmcloud ks vni attach baremetal --vlan VLAN --vni VNI [--auto-delete]
  [--output OUTPUT] [-q] (--cluster-id ID | --worker WORKER)
```

| Flag | Meaning |
|---|---|
| `--worker WORKER_ID` | Pins the attachment to one worker node. Get IDs from `ibmcloud ks workers --cluster CLUSTER`. |
| `--cluster-id CLUSTER_ID` | Creates a **floating** (cluster-scoped) attachment. The VNI follows the workload between workers in the same zone. Mutually exclusive with `--worker`. |
| `--vni VNI_ID` | The VNI to attach. It must have **no current target**: check the `Target` field in `ibmcloud is vni VNI_ID`. |
| `--vlan VLAN_ID` | The VLAN ID for the attachment. Must match the CUDN. Valid range 1-500 (see VLAN ID rules). |
| `--auto-delete` | Optional. Deletes the VNI automatically when it is removed from the cluster. |
| `--output json` | Machine-readable output. |

Table: Flags of `ibmcloud ks vni attach baremetal`

## Pinned and floating attachments

| | Pinned (`--worker`) | Floating (`--cluster-id`) |
|---|---|---|
| Scope | One worker node | The whole cluster, within one zone |
| Live migration | The VM loses the VNI if it moves | The VNI follows the VM |
| VNI properties can be edited in place | Yes | IBM documents "no". The CLI *accepted* name and infrastructure-NAT edits in testing, and both took effect (see the read-back that follows the table) |
| Suited to | Pods and VMs that never move; debugging | VMs you expect to live migrate |

Table: Pinned and floating attachments compared

### IBM's floating-attachment restriction and what the cluster did

IBM documents a known issue stating that you **cannot** change the name, floating IP, infrastructure NAT setting or security groups of a VNI while it is attached as a floating attachment, and calls the restriction temporary. It is still published in [Known issues for networking](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-known-issues-for-networking), and repeated at [Understanding Virtual Network Interfaces in VPC clusters](https://cloud.ibm.com/docs/openshift?topic=openshift-vpc-vni).

With a VNI floating-attached via `--cluster-id`, the CLI **accepted** both of these without error:

```bash
ibmcloud is virtual-network-interface-update $vni_id --name new-name
ibmcloud is virtual-network-interface-update $vni_id --enable-infrastructure-nat false
```

A VNI was created on a fresh reserved IP in `rovs-vm-subnet-3`, floating-attached with `--cluster-id`, and confirmed `Floating = yes` before anything was changed. Then, while still floating-attached, it was read back after the two updates:

| | `name` | `enable_infrastructure_nat` |
|---|---|---|
| Before | `probe-ch14-vni` | `True` |
| After the two updates | `probe-ch14-renamed` | `False` |

Table: A floating-attached VNI before and after the two updates

In this run the writes were real, not silently ignored, and the documented restriction was not in force for these two properties. The floating IP and the security groups, the other two IBM names, were not changed.
<!-- ev: floating-update-readback -->

Do not design on it. IBM has not committed to a behaviour that works against a published "you cannot do this", and the known issue is still published. Check it on your own cluster, the same way. The point is the read-back, not the update:

```bash
ibmcloud ks vni ls --cluster-id $cluster_id                  # confirm Floating = yes for this VNI
ibmcloud is virtual-network-interface-update $vni_id --name new-name
ibmcloud is virtual-network-interface $vni_id --output JSON | jq '{name, enable_infrastructure_nat}'
```

The read-back step is known to be a valid check: run against an **unattached** VNI, `--name` and `--enable-infrastructure-nat` updates both stuck and both showed the new value on the next read. So if a floating-attached VNI reads back unchanged on your cluster, that is the restriction rather than a quirk of the command.


## VLAN ID rules

| Rule | Detail |
|---|---|
| CLI-accepted range | **1-500**. `ibmcloud ks vni attach baremetal` rejects anything outside it. |
| Practical range | **2-500**. IBM: *"Use VLANs in the range 2 - 500. VLANs 501 - 4094 are currently restricted."* ([Localnet UDN examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples)) |
| Restricted | **501-4094** are currently not available. |
| Uniqueness | A VLAN ID must be unique per VPC subnet. Multiple VNIs from the *same* subnet may reuse the same VLAN ID. |
| Must match | The `--vlan` value and the CUDN's `vlan.access.id` must be identical. |
| Scope | The VLAN is node-local plumbing. It does not create a Layer 2 domain between workers -- the VPC subnet does that. |

Table: VLAN ID rules for VNI attachments

## How many VNIs one worker can hold

IBM's localnet example says: *"256 VNIs per host is the cap. As an IBM Cloud operational guideline, keep usage below 85% to allow headroom for failover and live migrations from other hosts."* ([IBM: Configuring Localnet UDN](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples), read 29 October 2026). It adds that an attach fails if a worker is over its VNI quota. This page did not test the limit.
<!-- ev: vni-per-host-cap -->

## The zone-matching rule

VNIs, subnets and worker nodes are all **zonal** resources.

- The VNI's zone (inherited from its subnet) must match the zone of the worker you attach it to.
- For a floating attachment, the zone is taken from the VNI and the attachment inherits the same constraint.
- The VNI must be in the **same VPC** as the cluster, but it may be on any subnet in that VPC. Break this one and `ks vni attach baremetal` fails with `Error response from server: VNI Attachment and target cluster have different VPC IDs, could not attach. (E8010)`. It was reproduced in [13 -- Reserve private IPs and floating IPs for ROVS VMs](13-reserved-and-floating-ips.md#common-pattern-reserved-ip-vni-and-floating-ip) against a VPC with no cluster of its own.
- **VNIs cannot float between zones.** A VM using a localnet VNI therefore cannot be live migrated to another zone. Plan one VM subnet per zone.

## VLAN ID coordination with the CUDN

The VPC side takes the VLAN ID in the attach command:

```bash
--vlan 250
```

The cluster side is the localnet CUDN, described in [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md). Its VLAN ID is the same number:

```yaml
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: vlan250
spec:
  namespaceSelector:
    matchExpressions:
    - key: kubernetes.io/metadata.name
      operator: In
      values: ["project-1"]
  network:
    topology: Localnet
    localnet:
      role: Secondary
      physicalNetworkName: READ_THIS_OFF_YOUR_CLUSTER
      ipam:
        mode: Disabled
      vlan:
        mode: Access
        access:
          id: 250
```

### Do not guess `physicalNetworkName`

On ROVS the OVS bridge and its bridge mapping are created for you by the `openshift-virtualization` add-on, and IBM names them only in passing. Its [localnet troubleshooting topic](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-localnet-udn-not-working) has you run `oc describe nodenetworkconfigurationpolicy br-eth1` and `... vpc-vlans` as **resources that already exist**, and its [localnet examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples) use `physicalNetworkName: "vpc-vlans"` throughout. Both match what this cluster has. But neither is a statement that ROVS will always create those names: a troubleshooting page tells you what to check, not what you are guaranteed. Read the real value off your own cluster before you write the CUDN. See [22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md).

## The console path

Everything on this page is also available in the UI:
<!-- ev: console-vni-attachments -->

1. Open [OpenShift virtualization clusters](https://cloud.ibm.com/infrastructure/openshift-virtualization) in the IBM Cloud console and select your cluster.
2. In the cluster's left-hand menu, click **VNI attachments**.

    ![The VNI attachments tab of the lab production cluster. Two attachments are listed, each with the columns VNI name, Worker node, Can float, Subnet, VLAN ID and Primary IP. Both are in the subnet vsrx-north-subnet with VLAN ID 190 and Can float set to No. An Attach VNIs button sits at the top right of the table.](images/14/vni-attachments-tab.jpg)

3. Click **Attach VNIs**. The form asks you to select a subnet first, then lists the VNIs available in it. Enter a **VLAN ID** from 1 to 500 and select one or more VNIs.

    ![The Attach virtual network interfaces panel before a subnet is chosen. The text says to select a subnet to see the available VNIs, then select one or more VNIs and give a VLAN ID from 1 to 500, and that VLAN IDs cannot be repeated on different subnets. The Subnet and VLAN ID fields are empty and the Attach button is disabled.](images/14/attach-vni-form.jpg)

The same page lists existing attachments with VNI name, worker node, subnet, VLAN ID and primary IP, and offers **Detach VNIs** in a toolbar that appears when you tick one or more rows.

## Migrating from the standalone bare metal commands

If you have scripts written against `ibmcloud is bare-metal-server-network-attachment-create`, this table shows where each property now lives. Most move onto VNI creation. The attachment command itself takes only four flags.

| Old flag | Now |
|---|---|
| `<bare-metal-server>` positional | `ibmcloud ks vni attach baremetal --worker WORKER_ID` |
| `--interface-type vlan` | Implicit. `ks vni attach baremetal` only creates VLAN attachments. |
| `--vni-subnet` | `virtual-network-interface-create --subnet` |
| `--vpc` | `virtual-network-interface-create --vpc` |
| `--vni-name` | `virtual-network-interface-create --name` |
| `--vni-rip` | `virtual-network-interface-create --rip` |
| `--vni-sgs` | `virtual-network-interface-create --sgs` |
| `--vni-ais` | `virtual-network-interface-create --allow-ip-spoofing` |
| `--vni-ein` | `virtual-network-interface-create --enable-infrastructure-nat` |
| `--vni-auto-delete` | `ks vni attach baremetal --auto-delete` |
| `--allow-to-float true` | `ks vni attach baremetal --cluster-id CLUSTER_ID` |
| `--vlan` | `ks vni attach baremetal --vlan` |
| `--name` (attachment name) | No equivalent. Attachments are identified by VNI ID and worker ID. |
| `bare-metal-server-network-attachments` (list) | `ibmcloud ks vni ls --cluster-id CLUSTER_ID` |
| `bare-metal-server-network-attachment-delete` | `ibmcloud ks vni detach --worker WORKER_ID --vni VNI_ID` |

Table: Standalone bare metal flags and where they live now

### `--allow-ip-spoofing` and `--enable-infrastructure-nat`: pass neither

IBM's localnet example ([IBM: Configuring Localnet UDN](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples)) passes `--allow-ip-spoofing false`, `--enable-infrastructure-nat true` and `--protocol-state-filtering-mode disabled` on every `virtual-network-interface-create`. The first two equal the VPC defaults. This page never sets `--protocol-state-filtering-mode`, and IBM's page does not say what its default (`auto`) does for a cluster VLAN attachment. The values below were read off a live, working localnet VM VNI (a VM on a localnet CUDN, VLAN 221, with VPC connectivity):

```
$ ibmcloud is virtual-network-interfaces --output JSON \
  | jq -r '[.[] | select(.subnet.name=="team-alpha-localnet-workload-subnet")][0]
           | {name, allow_ip_spoofing, enable_infrastructure_nat}'
{
  "name": "team-alpha-localnet-workload-vm-bulk-1",
  "allow_ip_spoofing": false,
  "enable_infrastructure_nat": true
}
```

Both are the VPC defaults, so **omit both flags** on `virtual-network-interface-create` for an ordinary VM.

Set `--allow-ip-spoofing true` only for a VM that forwards traffic with another source address and does not translate it, such as a router that forwards without NAT. A router that translates does not need it ([measured](52-multi-network-vm-topologies.md#when-each-vni-flag-is-needed-measured)). Leaving it on for an ordinary VM disables the anti-spoofing check. `--enable-infrastructure-nat`, in IBM's words, translates the destination address of traffic that arrives on a floating IP to the private address. It had no effect in the router runs, none of which used a floating IP.

## Troubleshooting

### "You must specify VNIs without any current target resource."

The VNI is already attached to something. Check `ibmcloud is vni $vni_id` for a populated `Target` field, and detach it first.

### The attachment succeeds, the VM has the right IP, and nothing is reachable

Check the security group on the VNI *first*. A security group created with `ibmcloud is security-group-create` starts with **no rules at all**, and a VNI carrying it drops everything in both directions, including ICMP to the subnet gateway. This caused a total connectivity failure in [31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md) and [60 -- Build a ROVS VM on a localnet network with internet access](60-end-to-end-localnet-vm.md). **Three** rules were added there and the gateway ping came back with no other change. **Two of the three are what fixed the ping**: inbound ICMP and outbound `any`. The SSH rule is for your own access and has no bearing on ICMP:

```bash
ibmcloud is security-group-rules $security_group_name    # "No rules were found." is your answer

# These two are what restore the gateway ping
ibmcloud is security-group-rule-add $security_group_name inbound icmp
ibmcloud is security-group-rule-add $security_group_name outbound any

# This one is for getting into the VM, not for ping
ibmcloud is security-group-rule-add $security_group_name inbound tcp --port-min 22 --port-max 22
```

### The attachment succeeds but the VM gets no traffic

Work through these in order:

1. Confirm the VLAN ID in the CUDN matches the attachment (`ibmcloud ks vni ls` against `oc get clusteruserdefinednetwork <name> -o jsonpath='{.spec.network.localnet.vlan}'`).
2. If the attachment is pinned, confirm the VM is scheduled on that worker.
3. Confirm the pre-configured OVS bridge and bridge mapping are present. See [22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md).

VPC DHCP may still respond even when the VLAN is mismatched, so an IP address alone is not proof the path works.

### A property change on a VNI is rejected

If the VNI has a floating attachment, detach it, make the change, then attach it again.

## Where these come from

- [Understanding Virtual Network Interfaces in VPC clusters](https://cloud.ibm.com/docs/openshift?topic=openshift-vpc-vni): the static VNIs, and the floating-attachment restriction.
- [Known issues for networking](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-known-issues-for-networking): the floating-attachment restriction.
- [Localnet UDN examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples): the VLAN range 2 - 500 and `physicalNetworkName: "vpc-vlans"`.
- [VNIs for virtualization](https://cloud.ibm.com/docs/openshift?topic=openshift-vni-virtualization): VNIs that no VM uses are detached when a worker is replaced.
- [Localnet troubleshooting topic](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-localnet-udn-not-working): the NNCP resources `br-eth1` and `vpc-vlans`.

## Next steps

- **[15 -- Control VM traffic with VPC security groups on ROVS](15-security-groups.md)**: controlling what traffic the VPC allows to and from your VNIs.
- **[22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md)**: reading the pre-configured bridge and localnet names off your cluster.
- **[23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md)**: the cluster-side network that consumes this VLAN.
- **[60 -- Build a ROVS VM on a localnet network with internet access](60-end-to-end-localnet-vm.md)**: the whole chain in one walkthrough.
