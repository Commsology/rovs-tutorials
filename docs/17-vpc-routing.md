# Add custom VPC routes for Layer 2 networks on ROVS
<!-- evidence: executed cluster=vpc-lab date=2026-09-11 -->
<!-- style: v1 -->

Create, list, update and delete VPC custom routes with the IBM Cloud CLI, so VPC resources can reach Layer 2 CUDN networks through a router pod on ROVS.

The commands on this page that create, list, describe, update and delete routes use a reserved IP as the router pod. The router-pod parts of Step 4 and Step 5 and of the Complete example are IBM's documented pattern, and they need the cluster-side setup in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md).

Blocks that start with a `$` prompt are real output from a lab VPC in `eu-de-1`, with account and user names trimmed and any account ID in a CRN replaced with `<account-id>`. Blocks without a prompt are illustrative. They keep the placeholder values `my-vpc`, `us-south-1` and `172.16.250.254`, because the lab VPC has no router pod to generate real ones.

![Diagram: a packet for a VM on a Layer 2 CUDN goes from an external client through a VPC custom route to a router pod, then to the VM.](images/17/custom-route-path.drawio.svg)

[Download the diagram](images/17/custom-route-path.drawio.svg) to edit it in draw.io.

The diagram shows the path of one packet, from left to right. An external client, on the VPC or on-premises, sends a packet to the destination `192.168.100.10`. The VPC routing table holds the route `192.168.100.0/24` with the next hop `172.16.250.254`. That address is the router pod's VNI on the localnet CUDN, which is a VPC subnet. The router pod, inside the ROVS cluster, forwards the traffic between the localnet CUDN and the Layer 2 CUDN, to the VM at `192.168.100.10`.

## Before you begin

- The `ibmcloud` CLI, logged in to the account that owns the cluster, as set up in [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).
- A VPC with a subnet on the cluster ([11 -- Create address prefixes and subnets for ROVS](11-subnets-and-address-prefixes.md)).
- For the router-pod parts of Step 4 and Step 5: the cluster-side setup in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md).

## Terms used in this tutorial

- **VPC** (virtual private cloud): the IBM Cloud network that holds the cluster's subnets.
- **Routing table**: the list of routes a VPC uses to forward traffic. Every VPC has a default routing table and can have more.
- **Custom route**: a route you add to a routing table to point a destination range at a next hop.
- **Next hop**: the IP address the VPC delivers matching traffic to.
- **CUDN** (ClusterUserDefinedNetwork): a network the cluster defines for VMs and pods. A **Layer 2 CUDN** uses an internal address range that exists only inside the cluster's OVN overlay.
- **Localnet CUDN**: a CUDN whose addresses come from a VPC subnet.
- **Router pod**: a pod with interfaces on both a localnet CUDN and a Layer 2 CUDN, so it can forward traffic between them.
- **VNI** (virtual network interface): a VPC network interface that holds a reserved IP address on a subnet. On ROVS, a **VNI attachment** is what puts the address into the VPC.
- **Transit Gateway**: the IBM Cloud service that acts as a hub that other networks, including Direct Link, attach to.
- **ECMP** (equal-cost multi-path): sharing traffic between routes of equal cost.

## When you need custom routes

A VPC routes traffic to its own subnets without help. A Layer 2 CUDN uses an internal address range, for example `192.168.100.0/24`, that exists only inside the OVN overlay. The VPC fabric does not know that range.

If resources outside the cluster need to reach VMs on a Layer 2 CUDN, you create a custom VPC route. Those resources can be other VPC instances, on-premises systems through a Transit Gateway, or other subnets. The route points the internal range at the router pod's external IP address on the localnet CUDN. This is the VPC side of the Layer 2 and router pod pattern in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md). You need the IBM Cloud CLI with the `is` (VPC infrastructure) plug-in, an existing VPC with subnets, and the background in [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md) and tutorial 25.

The diagram at the top of this page shows the path for one packet. Without the custom route, the VPC drops traffic for `192.168.100.0/24`, because it has no route to that range.

Adding VPC custom routes is like adding static routes on an NSX Tier-0 or Tier-1 router, or on a physical router, in a VMware environment. In both cases you tell the routing layer how to reach a network it does not own, by naming a next-hop address. This comparison is an approximate mapping for orientation, not an IBM statement.

### Two constraints specific to ROVS

**The next hop must be reachable from the VPC.** A custom route's next hop is a reserved IP on a VPC subnet. On ROVS that address exists in the VPC only because a VNI attachment puts it there. Before you write a route to a router pod or VNF VM, confirm its VNI is attached with `ibmcloud ks vni ls --cluster-id <id>`. A route that points at an address the VPC does not know about silently blackholes.

The create API performs no reachability check. A route created with `--next-hop 172.16.250.50` was accepted and came back `lifecycle_state: stable`, exactly like a route to a real, bound address. The address was inside the CIDR of `vm-subnet-1` and had no reserved IP, VNI or instance behind it. The CLI and API do not catch a next hop that does not exist. Only a failed ping, or a router pod that never receives the traffic, shows it.
<!-- ev: next-hop-no-check -->

**Routes are zone-scoped, and so are VNIs.** A route applies to one zone. A VNI cannot float between zones, so a multi-zone design needs the route and a next-hop VNI in each zone. One route in `us-south-1` does not serve a workload in `us-south-2`.

## Step 1: Get the default routing table

Every VPC has a default routing table and can have more. Routes in a table apply to all subnets associated with that table. By default, all subnets use the default routing table. This command stores the default table's ID:

```bash
vpc_name="my-vpc"

default_route_table_id=$(ibmcloud is vpc-routing-tables $vpc_name --output json | \
  jq -r '.[] | select(.is_default == true) | .id')

echo $default_route_table_id
```

## Step 2: List the routing tables

```bash
ibmcloud is vpc-routing-tables $vpc_name
```

## Step 3: List the routes in a table

```bash
ibmcloud is vpc-routing-table-routes $vpc_name $default_route_table_id
```

## Step 4: Create a custom route

This command creates a route that points a Layer 2 CUDN's range at the router pod's external IP:

```bash
vpc_name="my-vpc"
zone="us-south-1"

# Get the default routing table ID
default_route_table_id=$(ibmcloud is vpc-routing-tables $vpc_name --output json | \
  jq -r '.[] | select(.is_default == true) | .id')

# Create the route
ibmcloud is vpc-routing-table-route-create \
  $vpc_name \
  $default_route_table_id \
  --zone $zone \
  --destination 192.168.100.0/24 \
  --next-hop 172.16.250.254 \
  --name route-to-internal-network \
  --action deliver \
  --priority 2 \
  --advertise true
```

The same command ran with `$vpc_name=vpc-lab`, `$zone=eu-de-1` and `--next-hop 172.16.250.4`, a reserved IP created in `vm-subnet-1` (there is no router pod in that VPC). The response was:

```
$ ibmcloud is vpc-routing-table-route-create vpc-lab r010-0000000f-0000-4000-8000-00000000000f \
    --zone eu-de-1 --destination 192.168.100.0/24 --next-hop 172.16.250.4 \
    --name route-to-internal-network --action deliver --priority 2 --advertise true --output json
{
  "id": "r010-00000010-0000-4000-8000-000000000010",
  "name": "route-to-internal-network",
  "destination": "192.168.100.0/24",
  "next_hop": { "address": "172.16.250.4" },
  "action": "deliver",
  "priority": 2,
  "advertise": true,
  "lifecycle_state": "stable",
  "zone": { "name": "eu-de-1" },
  "origin": "user"
}
```

The route was created at the first attempt with no error. Only the variable values differ from the first command in this step: `my-vpc` became `vpc-lab`, `us-south-1` became `eu-de-1`, and the router pod's placeholder IP became a real reserved IP.
<!-- ev: route-create -->

### The parameters

**`--destination`** is the CIDR you want to reach. This is the Layer 2 CUDN's range, the internal network that is not directly on a VPC subnet.

**`--next-hop`** is the IP address the VPC forwards traffic to. This is the router pod's reserved IP on the localnet CUDN, which is on a VPC subnet. The router pod has interfaces on both the localnet and Layer 2 networks, so it can forward between them.

**`--action deliver`** tells the VPC to deliver the packet to the next hop. The other actions are `drop` (silently discard) and `delegate` (use the system routing table).

**`--priority`** is the route priority. The valid range is 0-4 and the default is 2. Lower numbers are higher priority: the VPC selects the route with the smallest value. The default of 2 leaves room to add a higher-priority override (`0` or `1`) and a lower-priority backup (`3` or `4`) later.

IBM's wording: "You can designate the route priority (`0`-`4`) of VPC routes to determine which routes have a higher priority when multiple routes exist for a specific destination. Existing routes and new routes, which are created without a priority value, are automatically set to the default priority (`2`)." The API adds: "Smaller values have higher priority... If two routes have the same `destination` and `priority`, traffic is distributed between them." So routes with equal destination and equal priority share traffic in an ECMP-style way instead of causing an error.

Two of IBM's published pages state this incorrectly:

- [Determining route preference](https://cloud.ibm.com/docs/vpc?topic=vpc-cr-determining-route-preference) says routes inherit a default of `0`. The API and the Terraform provider both say 2. Use 2.
- The "Route priority" subsection of [About custom routes](https://cloud.ibm.com/docs/vpc?topic=vpc-about-custom-routes) says "the route with the **highest priority value** is used". That reads backwards against every other statement, including elsewhere on the same page. The rule is that the lowest numeric value wins.

A route created with no `--priority` flag came back `"priority": 2`. `--priority 0` was accepted. `--priority 5` was rejected with `Error code: validation_failed_maximum -- Validation Failure for field: priority`. The accepted range is exactly 0-4 inclusive.
<!-- ev: priority-range -->

**`--advertise true`** advertises the route to connected networks, such as a Transit Gateway or Direct Link. Use it when on-premises systems or other VPCs need to reach the internal network through the Transit Gateway. Set it to `false` if the route is only for use inside this VPC.

**`--zone`**: routes are zone-scoped. Create a route in each zone where the next hop is reachable.

## Step 5: Add a route for a second Layer 2 network

If you have several Layer 2 CUDNs with different ranges, create one route for each:

```bash
# Route for internal network 1
ibmcloud is vpc-routing-table-route-create \
  $vpc_name $default_route_table_id \
  --zone $zone \
  --destination 192.168.100.0/24 \
  --next-hop 172.16.250.254 \
  --name route-to-internal-net-1 \
  --action deliver \
  --priority 2 \
  --advertise true

# Route for internal network 2
ibmcloud is vpc-routing-table-route-create \
  $vpc_name $default_route_table_id \
  --zone $zone \
  --destination 192.168.200.0/24 \
  --next-hop 172.16.250.254 \
  --name route-to-internal-net-2 \
  --action deliver \
  --priority 2 \
  --advertise true
```

The same router pod can be the next hop for several internal networks, as long as it has interfaces on all of them.

Two routes were created with the same next hop, `172.16.250.4`, and different destinations. A list afterward showed both rows with the shared next hop. One next-hop address serves several destination ranges.
<!-- ev: two-routes-one-hop -->

Whether a real router pod can forward for both networks depends on the pod's own interfaces, which a VPC route object cannot confirm either way.

## Step 6: List all the routes

```bash
ibmcloud is vpc-routing-table-routes $vpc_name $default_route_table_id
```

The list output has nine columns. `Advertise` is not one of them. It appears only in the `describe` output in Step 7. The capture shows four routes: `route-to-internal-network` and `route-to-internal-net-2`, and two scratch routes, `route-priority-default-test` and `route-priority-0-test`, that were created to check the priority range and default. `route-to-internal-network` shows the next hop `172.16.250.1` because the update in Step 8 had already run.
<!-- ev: list-columns -->

```
$ ibmcloud is vpc-routing-table-routes vpc-lab r010-0000000f-0000-4000-8000-00000000000f
ID                                          Name                          Action    Status   Destination        Next hop       Zone      Priority   Origin
r010-00000010-0000-4000-8000-000000000010   route-to-internal-network     deliver   stable   192.168.100.0/24   172.16.250.1   eu-de-1   2          user
r010-00000011-0000-4000-8000-000000000011   route-to-internal-net-2       deliver   stable   192.168.200.0/24   172.16.250.4   eu-de-1   2          user
r010-00000012-0000-4000-8000-000000000012   route-priority-default-test   deliver   stable   192.168.201.0/24   172.16.250.4   eu-de-1   2          user
r010-00000013-0000-4000-8000-000000000013   route-priority-0-test         deliver   stable   192.168.203.0/24   172.16.250.4   eu-de-1   0          user
```

## Step 7: Describe a route

```bash
route_name="route-to-internal-network"

ibmcloud is vpc-routing-table-route $vpc_name $default_route_table_id $route_name
```

The `describe` output is where `Advertise` appears:

```
$ ibmcloud is vpc-routing-table-route vpc-lab r010-0000000f-0000-4000-8000-00000000000f route-to-internal-network
ID            r010-00000010-0000-4000-8000-000000000010
Name          route-to-internal-network
Action        deliver
Status        stable
Destination   192.168.100.0/24
Priority      2
Origin        user
Next hop      172.16.250.4
Advertise     true
Zone          eu-de-1
Created       2026-09-11T14:40:29+01:00
```

## Step 8: Update a route

```bash
ibmcloud is vpc-routing-table-route-update \
  $vpc_name $default_route_table_id $route_name \
  --next-hop 172.16.250.253
```

The test updated `route-to-internal-network` from the next hop `172.16.250.4` to `172.16.250.1`, an existing infrastructure address used only to show that the update changes a live route. A `describe` straight afterward showed `Next hop 172.16.250.1`. The update is synchronous, so no separate wait step is needed.
<!-- ev: route-update -->

## Step 9: Delete a route

This command, run without `-f`, prints a confirmation prompt and waits. In a non-interactive shell it hangs:

```bash
ibmcloud is vpc-routing-table-route-delete \
  $vpc_name $default_route_table_id $route_name
```

The prompt looks like this:

```
$ ibmcloud is vpc-routing-table-route-delete vpc-lab r010-0000000f-0000-4000-8000-00000000000f route-to-internal-net-2
This will delete route route-to-internal-net-2 for routing table r010-0000000f-0000-4000-8000-00000000000f from vpc vpc-lab and cannot be undone. Continue [y/N] ?>
Aborted.
```

The test fed the command an empty line instead of `y`, which aborted it. In an interactive terminal you type `y`. Add `-f` to delete without the prompt, as every other delete command in this tutorial series does:

```bash
ibmcloud is vpc-routing-table-route-delete \
  $vpc_name $default_route_table_id $route_name -f
```

The output with `-f`:

```
$ ibmcloud is vpc-routing-table-route-delete vpc-lab r010-0000000f-0000-4000-8000-00000000000f route-to-internal-network -f
OK
Route route-to-internal-network is deleted.
```
<!-- ev: delete-prompt -->

## Test connectivity

From another VPC instance on the same subnet or a connected network, test that the route works:

```bash
# From another VPC instance
ping 192.168.100.10
```

If the ping succeeds, the VPC route is forwarding traffic to the router pod, and the router pod is forwarding it to the VM on the Layer 2 CUDN. A VM on the same VPC subnet as the router got 3 of 3 replies from a VM behind it this way. If it fails, check these five things:

1. The route exists and the next-hop IP is correct.
2. The router pod is running and has interfaces on both networks.
3. The security groups on the router pod's VNI allow the traffic.
4. The router pod has IP forwarding enabled.
5. The router's external interface has the VNI's MAC address. With a different MAC, the router was running and could reach the VM, but no packet from the VPC arrived on its external interface ([100 -- Build a router pod to connect Layer 2 VMs on ROVS](100-layer2-router-pod-build.md#step-3-deploy-the-router-pod)).
<!-- ev: route-router-run -->

## Advertise routes through a Transit Gateway

If you set `--advertise true` on a route and your VPC is connected to a Transit Gateway, the route is advertised to the other networks on that gateway. On-premises systems (through Direct Link) and other VPCs can then reach your internal Layer 2 CUDN networks through the router pod. The VPC route and the router pod act as the bridge.

Propagation needs a route created in a VPC that is attached to a Transit Gateway. A read-only check of a real gateway, `tgw-de`, showed:

```
$ ibmcloud tg gateways
```

`tgw-de` has `Status: available`.

```
$ ibmcloud tg connections 00000014-0000-4000-8000-000000000014
```

This confirmed the shape described in the first paragraph of this section. `tgw-de` had several `vpc`-type connections, including the ROVS cluster's own VPC, and one `directlink` connection. Every connection's `Default Prefix Filter` read `permit`, so nothing restricted what a connected VPC's advertised routes reach. That is consistent with the statement in the first paragraph: a route with `--advertise true`, created in a VPC attached here, would reach both the other VPCs and the Direct Link. The lab VPC is not one of its connections.
<!-- ev: tgw-readonly -->

## Where these come from

- [About custom routes](https://cloud.ibm.com/docs/vpc?topic=vpc-about-custom-routes): IBM's description of route priority and of how a route is chosen.
- [Determining route preference](https://cloud.ibm.com/docs/vpc?topic=vpc-cr-determining-route-preference): the IBM page whose default priority of `0` differs from the API's `2`.

## Limits and cautions IBM documents

IBM says: *"In general, it is advisable to avoid the use of ECMP routes."* and *"You can use a maximum of 14 unique prefix lengths per custom routing table."* ([IBM: About routing tables and routes](https://cloud.ibm.com/docs/vpc?topic=vpc-about-custom-routes)). Multiple routes with the same prefix count as one prefix length.
<!-- ev: routes-limits-ibm -->

## Next steps

This page ends the VPC networking tutorial series. The series covers these topics:

- Create subnets for VMs ([11 -- Create VPC address prefixes and subnets for ROVS](11-subnets-and-address-prefixes.md)).
- Provide internet access through public gateways ([12 -- Create and attach a public gateway in IBM Cloud VPC](12-public-gateways.md)) or floating IPs ([13 -- Reserve private IPs and floating IPs for ROVS VMs](13-reserved-and-floating-ips.md)).
- Connect VMs to VPC subnets with VNI and VLAN attachments ([14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md)).
- Secure VMs with security groups ([15 -- Control VM traffic with VPC security groups on ROVS](15-security-groups.md)).
- Load balance across VMs ([16 -- Distribute traffic to ROVS VMs with a VPC load balancer](16-vpc-load-balancers.md)).
- Route traffic to internal networks ([17 -- Add custom VPC routes for Layer 2 networks on ROVS](17-vpc-routing.md), this page).

Next, start the OVN networking tutorials with [20 -- Understand OVN-Kubernetes networking on a ROVS cluster](20-ovn-kubernetes-overview.md), which shows how the cluster-side networking connects to these VPC resources.
