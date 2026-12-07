# Reach ROVS VMs over Transit Gateway and Direct Link
<!-- evidence: executed cluster=vpc-lab-tgw date=2026-09-11 -->
<!-- style: v1 -->

Advertise ROVS VM addresses to Transit Gateway and Direct Link, and see why a Layer 2 CUDN route needs its own routing table for on-premises access.

ROVS VMs live inside a VPC, but an estate rarely lives in one place. On-premises servers need to reach the VMs, other VPCs need to talk to them, and the VMs need to call back into the datacentre. This tutorial covers the two IBM Cloud services that carry that traffic: **Transit Gateway** and **Direct Link**.

Most of this is generic VPC work. One part is specific to ROVS: **a VM on a Layer 2 CUDN is invisible to Transit Gateway unless its route is in the right routing table**. Setting `--advertise true` on a route in the default table achieves nothing, and the failure is silent.

![Diagram: Transit Gateway joins the ROVS cluster VPC, other networks and a Direct Link gateway to the on-premises datacentre; the ingress routing table advertises 192.168.100.0/24 with the router pod as next hop.](images/18/tgw-routing.drawio.svg)

[Download the diagram](images/18/tgw-routing.drawio.svg) to edit it in draw.io.

The diagram shows an on-premises datacentre joined by Direct Link, over a dedicated circuit or a partner virtual circuit, to an IBM Cloud Direct Link gateway, which attaches to Transit Gateway. Transit Gateway also holds connections to classic infrastructure, other VPCs, GRE tunnels to NSX and vSAN edges, the small VPC `vpc-lab-tgw` (connection `vpc-lab-tgw-conn`, address prefix `172.27.0.0/24`) and the ROVS cluster VPC. In the ROVS cluster VPC, the default routing table has an empty `advertise_routes_to` and carries an egress route for `192.168.100.0/24` in every zone that has VMs, with `advertise` false. The table `tgw-routes-ingress` has `advertise_routes_to` set to `transit_gateway` and carries one route for `192.168.100.0/24`, in the zone where the next hop lives, with `advertise` true. That route is what Transit Gateway learns. Both tables use the router pod as the next hop for `192.168.100.0/24`, the range of the Layer 2 CUDN.

## Terms used in this tutorial

- **Transit Gateway**: an IBM Cloud routing hub on IBM's private backbone. You add each network to it as a connection, and it exchanges routes between the connections.
- **Direct Link**: a private physical circuit between your datacentre and IBM Cloud. **Dedicated** is a single-tenant port at an IBM point of presence. **Connect** is a shared partner port.
- **Connection**: one network attached to a Transit Gateway, such as a VPC, classic infrastructure or a Direct Link.
- **VPC** (virtual private cloud): the IBM Cloud network that holds the ROVS cluster and its VMs.
- **Address prefix**: a range the VPC has claimed. Subnets are carved out of address prefixes.
- **CIDR**: an address range written as address and prefix length, such as `192.168.100.0/24`.
- **CRN** (cloud resource name): the identifier that IBM Cloud gives each resource. The connection command wants the VPC's CRN.
- **CUDN** (ClusterUserDefinedNetwork): a network the cluster defines for VMs. A **localnet** CUDN takes its addresses from a real VPC subnet. A **Layer 2 CUDN** exists only inside the OVN overlay.
- **Router pod**: a pod with one interface on the Layer 2 overlay and one on a VPC subnet. It is the next hop for the overlay CIDR ([25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md)).
- **VNI** (virtual network interface): a VPC network interface that holds an address on a subnet.
- **Routing table**, **custom route**: the list of routes a VPC uses. A custom route is one you create. A route has an action, a next hop, a zone and a priority.
- **Ingress and egress routes**: in IBM's custom-routes documentation, an ingress route applies to traffic entering the VPC from outside. An egress route applies to traffic leaving a subnet.
- **Route report**: a generated record of the routes that Transit Gateway has learned from each connection.
- **Prefix filter**: a policy on a connection that permits or denies the prefixes it may advertise.
- **BGP** (Border Gateway Protocol): the protocol a Direct Link circuit uses to exchange routes.
- **GRE** (generic routing encapsulation): a tunnel type that Transit Gateway uses to reach network appliances, including NSX edge nodes.
- **NSX-T**, **T0**: VMware network virtualisation and its top-tier router, named only in the VMware comparison.
- **Custom resolver**: a DNS Services resolver in the VPC, covered in [19 -- Resolve ROVS VM names with IBM Cloud DNS Services](19-ibm-cloud-dns-for-vms.md).
- **Conditional forwarder**: a rule on an on-premises DNS server that sends queries for one zone to named servers.

The outputs on this page were captured on a shared Transit Gateway that already carried other teams' connections, including a Direct Link, classic infrastructure, GRE tunnels and VPCs. One connection was added. Nothing that already existed was modified or deleted.
<!-- ev: executed-box -->

A block shown with a `$` prompt, or introduced as captured, is real output. The account ID is replaced with `<account-id>`, and every other team's connection, prefix and workload name is replaced with a generic description, because this gateway carries other teams' production traffic. Blocks marked *illustrative* are not captures. Where a result was read from infrastructure that already existed, and not from a connection or route created for this tutorial, the text says so.

Transit Gateway plays the part of NSX-T cross-vCenter routing, or a stretched Layer 3 domain between sites. If one VPC is one site's overlay and another VPC is another's, Transit Gateway is the T0 that redistributes routes between them and carries the data plane. Each connection is a T0 uplink onto a shared fabric. This comparison is an approximate mapping for orientation, not an IBM statement.

The comparison holds for the failure too. An NSX segment is not reachable from another site until its network is redistributed into the T0. A Layer 2 CUDN is not reachable across Transit Gateway until its CIDR is advertised. In both cases the segment works locally and is unreachable from outside, which is why the problem is usually found late.

## What Transit Gateway does

Without Transit Gateway, each VPC is an island: an instance in one VPC cannot reach an instance in another except over the public internet.

You add each network as a connection. Transit Gateway then exchanges routes between the connections, and traffic moves over IBM's backbone and not the internet.

| Connection type | What it brings into the hub |
|---|---|
| VPC | Every subnet CIDR in that VPC, plus any route you explicitly advertise |
| Classic Infrastructure | The classic private address space |
| Direct Link | On-premises prefixes learned over BGP |
| Power Systems Virtual Server | IBM Power workloads |
| GRE / Redundant GRE | Tunnels to network appliances, including NSX edge nodes |

Table: What each Transit Gateway connection type brings into the hub

## Before you begin

Install the Transit Gateway plug-in. The package is `tg-cli` and the command is `tg` ([07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md)).

```bash
ibmcloud plugin install tg-cli      # gives you 'ibmcloud tg'
```

You also need:

- An existing Transit Gateway, or permission to create one.
- Your ROVS cluster's VPC, and its CRN.
- If you are advertising Layer 2 CUDN CIDRs, the router pod pattern from [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md) and the VPC routes from [17 -- Add custom VPC routes for Layer 2 networks on ROVS](17-vpc-routing.md).

Two ROVS constraints shape a hybrid design.

- **ROVS exists in five regions only**: `us-south`, `us-east`, `ca-tor`, `ca-mon` and `eu-de`. Your Direct Link landing point and your cluster have to be reconcilable across that list. Check [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md) before you commit to a circuit.
- **A VNI cannot float between zones.** A VM's VPC address, and any router pod's next-hop address, is pinned to one zone. That constrains where routes can point, and it is the reason the multi-zone examples in Step 4 are not a simple loop over three zones.

## Step 1: Set variables

Set the values the later steps use.

```bash
region="eu-de"
vpc_name="rovs-vpc"
tgw_name="my-transit-gateway"
on_prem_cidr="10.0.0.0/8"          # your on-premises address space
l2_cidr="192.168.100.0/24"         # a Layer 2 CUDN CIDR
router_next_hop="172.16.250.254"   # the router pod's VNI address on the localnet subnet

ibmcloud target -r $region
```

## Step 2: Add the cluster VPC as a connection

### Check for collisions first

Do this before you attach anything, not after. If you skip it, the worst case is not an error message. Two connections on the same gateway silently advertise the same specific prefix, with no warning from the API. The team whose traffic loses the tie-break gets a reachability problem that nobody can explain from the VPC side, because their VPC's own routes are correct. The check in this section found exactly this before it happened.

List every prefix the gateway already carries.

```bash
tgw_id=$(ibmcloud tg gateways --output json | \
  jq -r --arg name "$tgw_name" '.[] | select(.name == $name) | .id')

report_id=$(ibmcloud tg route-report-create $tgw_id --output json | jq -r '.id')
# poll ibmcloud tg route-report $tgw_id $report_id until .status == "complete" -- see Step 5

ibmcloud tg route-report $tgw_id $report_id --output json | \
  jq -r '[.connections[].routes[]?.prefix] | unique | .[]'
```

Compare every one of your VPC's subnet CIDRs against that list.

- **No match**: attach. This is the ordinary case.
- **Match against `0.0.0.0/0` or `10.0.0.0/8` only**: not a blocker on the gateway used here. Eight GRE tunnels to NSX and vSAN edges advertise those two supernets, so every `10.x` VPC on that gateway already overlaps them. That is pre-existing and expected.
- **Match against a specific prefix**: stop. Do not attach. Find out what already carries that prefix (`ibmcloud is vpc-address-prefixes` and `vpc-routing-table-routes` on the connection you suspect, read-only) before deciding anything else.

### A specific-prefix collision, found and not attached

`vpc-lab`, the VPC that chapters 11, 12, 13 and 17 built and captured output against, has subnet CIDRs `172.16.250.0/24`, `172.16.251.0/24` and `172.16.252.0/24`. The prefix check, run against the live shared gateway before any write, already found the first two. `172.16.250.0/24` was a real address prefix, and `172.16.251.0/24` was a real advertised Layer 2 overlay route. Both belonged to the ROVS reference cluster's production VPC, on behalf of other teams' workloads. Only `172.16.252.0/24` was clear.
<!-- ev: collision-found -->

`vpc-lab` was not attached and was not re-addressed. Its CIDRs are already in five chapters' worth of captured output, and changing them to avoid one collision would have cost more than it saved. A second, minimal VPC, `vpc-lab-tgw`, was built instead. It has one address prefix (`172.27.0.0/24`, checked against the same list and clear), one subnet and no public gateway. It was built only to run this step and Step 4. Every later result that names `vpc-lab-tgw` came from it, and not against `vpc-lab`.

### Add the connection in the console
<!-- ev: console-add-connection -->

1. In the IBM Cloud console, go to **Interconnectivity** > **Transit Gateway**.
2. Select your gateway, or click **Create**.
3. Click **Add connection**.
4. Under **Network connection**, choose **VPC** from the list.

    ![The Add connection panel with the Network connection list open and scrolled to its end. The visible entries are Power Systems Virtual Server, Redundant GRE, Unbound GRE Tunnel, VPC and VPN gateway. Above them in the list, out of view, are Classic infrastructure, Direct Link and Dynamic Route Server.](images/18/add-connection-types.jpg)
5. Leave **Connection reach** at **Add new connection in this account**, and choose the **Region** of your VPC.
6. Under **Available connections**, choose your VPC. **Connection name** fills in with the VPC's name; change it if you want. **Prefix filtering** is optional.

    ![The Add connection panel filled in: Network connection VPC, Connection reach "Add new connection in this account", Region Frankfurt (eu-de), Available connections rovs-prod-vpc (Gen 2), Connection name rovs-prod-vpc, a closed Prefix filtering (optional) section, and the note "Connection charges may apply based on your pricing plan." The buttons are Cancel and Add.](images/18/add-connection-vpc-form.jpg)
7. Click **Add**.

The console showed "The connection was created successfully." and listed the connection as `Pending`. It was `attached` about 40 seconds later.

![The gateway's Connections tab after Add. A Success notice reads "The connection was created successfully." The table lists one VPC connection, rovs-prod-vpc, region Frankfurt (eu-de), status Pending.](images/18/connection-pending.jpg)
<!-- ev: console-add-run -->

### Add the connection with the CLI

```bash
# The VPC CRN is what the connection wants -- not the VPC ID
vpc_crn=$(ibmcloud is vpc $vpc_name --output json | jq -r '.crn')

ibmcloud tg connection-create $tgw_id \
  --name ${vpc_name}-conn \
  --network-type vpc \
  --network-id $vpc_crn

ibmcloud tg connections $tgw_id
```

The same command ran for `vpc-lab-tgw`, and it returned the connection in `pending`.

```
$ ibmcloud tg connection-create $tgw_id --name vpc-lab-tgw-conn \
    --network-type vpc --network-id crn:...:vpc:r010-7e0ddfdd-...
"id": "00000015-0000-4000-8000-000000000015",
"status": "pending"
```

The connection reached `attached` about 51 seconds after `created_at`. `ibmcloud tg connections $tgw_id` afterward listed `vpc-lab-tgw-conn` in `attached` alongside the connections that existed before. Nothing else changed.
<!-- ev: attach-run -->

A healthy gateway looks like this. The block is illustrative, not a capture. A gateway that carries real infrastructure has other teams' connection names in it, and this page does not print them.

```
classic         | classic                    | attached
vpc             | <your-vpc>-conn            | attached
vpc             | <another-team's-vpc>       | attached
directlink      | <your-direct-link>         | attached
redundant_gre   | <a-gre-tunnel-connection>  | attached
```

### If a connection stays pending

Connections move from `pending` to `attached` quickly. If one stays `pending` for more than five minutes, check that the VPC is in the same region as the gateway, or that the gateway is configured for **global** routing and not **local**. A local gateway will not attach a VPC from another region.

## Step 3: See what is advertised automatically

This is the distinction the rest of the tutorial turns on.

| VM network type | Is its address advertised to Transit Gateway? |
|---|---|
| **Localnet CUDN** ([23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md)) | **Yes, automatically.** The VM's address comes from a real VPC subnet, and connecting a VPC advertises all the VPC's **address prefixes**. Nothing to configure. |
| **Layer 2 CUDN** ([24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md)) | **No.** The CIDR exists only inside the OVN overlay. The VPC fabric has never heard of it, so neither has Transit Gateway. |

Table: Which VM network types Transit Gateway learns without configuration

From the VPC's point of view, a VM on a localnet CUDN is another address on a subnet. On-premises reachability to it is free once the connection is attached. IBM's Transit Gateway planning page lists one VPC consideration that bears on this: *"Bare Metal in VPC is not supported."* ([IBM: Planning for IBM Cloud Transit Gateway](https://cloud.ibm.com/docs/transit-gateway?topic=transit-gateway-helpful-tips)). ROVS workers are bare metal servers. The page does not say what it means by the sentence.
<!-- ev: tgw-bare-metal-statement -->

A VM on a Layer 2 CUDN is not. Its packets reach the outside world only through a router pod that has one interface on the overlay and one on a VPC subnet, and the VPC needs a custom route to know that. That route is the subject of [17 -- Add custom VPC routes for Layer 2 networks on ROVS](17-vpc-routing.md). Getting it advertised is the subject of Step 4.

### Address prefixes, not subnets

A VPC connection advertises the VPC's address prefixes. Subnets are carved out of those prefixes. The two are not the same list, and confusing them costs you in both directions.

- **The prefix is wider than the subnet.** On the VPC checked for this tutorial the worker subnets were `10.243.0.0/24`, `10.243.64.0/24` and `10.243.128.0/24`, and what reached Transit Gateway was `10.243.0.0/18`, `10.243.64.0/18` and `10.243.128.0/18`, the prefixes they sit in.
- **A prefix with no subnet in it is still advertised.** Four of the twelve prefixes on that VPC (`172.22.192.0/18`, `192.168.10.0/24`, `198.18.98.0/24`, `198.18.175.0/24`) contained no subnet at all, and every one still landed in the on-premises routing table. Unused prefixes leak. Audit them before you attach a connection, and delete the ones you are not using. `198.18.0.0/15` in particular is the IANA benchmarking range and is the sort of range that collides with something on-premises.
<!-- ev: address-prefixes-live -->

When a prefix is missing, or one you did not expect turns up, `ibmcloud is subnets` is the wrong place to look. List the address prefixes.

```bash
ibmcloud is vpc-address-prefixes $vpc_name --output json | \
  jq -r '.[] | "\(.cidr)\t\(.zone.name)\t\(.name)"'
```

## Step 4: Advertise Layer 2 CIDRs with two routing tables

`--advertise true` on a route does not mean "advertise this route to Transit Gateway". It means "advertise this route to whatever ingress sources this **routing table** is configured to advertise to". The IBM Cloud CLI says so:

> `--advertise value`: Indicates whether this route advertises to the ingress sources that are specified by the **`advertise_routes_to` routing table property**.

A VPC's default routing table has `advertise_routes_to: []`, an empty list. A route created with `--advertise true` in the default table is advertised to nothing at all, reports `advertise: true` when you inspect it, and produces no error anywhere.

Check your own VPC.

```bash
ibmcloud is vpc-routing-tables $vpc_name --output json | \
  jq -r '.[] | "\(.name)  default=\(.is_default)  advertise_routes_to=\(.advertise_routes_to)"'
```

A VPC where the pattern works has two tables. This output is illustrative, not a capture.

```
tgw-routes-ingress  default=false  advertise_routes_to=["transit_gateway"]
default-egress      default=true   advertise_routes_to=[]
```

`tgw-routes-ingress` is the name this page uses throughout, including in the outputs on this page. It is not the name of any specific VPC's table.

### Why two tables

The two tables do different jobs, and a single table cannot do both well.

| Table | Job | Zones it needs a route in | `--advertise` |
|---|---|---|---|
| **The default table** | Lets VMs *inside* the VPC, in any zone, reach the Layer 2 overlay | **Every zone that has VMs** | `false` |
| **A transit-gateway ingress table** | Tells Transit Gateway the overlay CIDR exists, so on-premises traffic is steered to the router | **The zone where the next hop lives** | `true` |

Table: The two routing tables and the job of each

The live VPC checked for this tutorial was set up this way. Its default table carried the same two overlay destinations in all three zones with `advertise: false`. Its ingress table carried them only in `eu-de-3`, the zone of the router, with `advertise: true`.
<!-- ev: live-vpc-two-tables -->

### Create the ingress table

```bash
ibmcloud is vpc-routing-table-create $vpc_name \
  --name tgw-routes-ingress \
  --transit-gateway-ingress true \
  --advertise-routes-to transit_gateway
```

`--transit-gateway-ingress true` makes the table apply to traffic that arrives from Transit Gateway. `--advertise-routes-to transit_gateway` is what makes `--advertise true` on its routes mean anything.

Add `direct_link` to `--advertise-routes-to`, or use `direct_link,transit_gateway`, if you also have a Direct Link attached directly to the VPC and not through the gateway.

You do not associate this table with any subnet. It describes routing for traffic entering the VPC from outside, not for traffic that starts on a subnet. On the live VPC checked for this tutorial, `subnets` on the ingress table was an empty list.
<!-- ev: ingress-no-subnets -->

### Add the advertised route

```bash
ingress_rt=$(ibmcloud is vpc-routing-tables $vpc_name --output json | \
  jq -r '.[] | select(.name == "tgw-routes-ingress") | .id')

ibmcloud is vpc-routing-table-route-create \
  $vpc_name $ingress_rt \
  --zone ${region}-3 \
  --destination $l2_cidr \
  --next-hop $router_next_hop \
  --name route-to-l2-overlay-ingress \
  --action deliver \
  --priority 2 \
  --advertise true
```

### Keep the egress route in the default table

A VNI is pinned to a single zone, so the router's address exists in one zone only. [17 -- Add custom VPC routes for Layer 2 networks on ROVS](17-vpc-routing.md) says a multi-zone design needs "the route and a next-hop VNI in each zone". This page's own design is one router per zone, each on that zone's subnet with that zone's route pointing at it. It keeps every route's next hop inside its own zone, and it removes a single-zone failure domain from a path that on-premises traffic depends on. With one router, losing its zone takes the overlay off the network for all three zones.

```bash
default_rt=$(ibmcloud is vpc-routing-tables $vpc_name --output json | \
  jq -r '.[] | select(.is_default == true) | .id')

# One next hop per zone -- the address of the router VNI in that zone
declare -A router_next_hop_by_zone=(
  ["${region}-1"]="10.243.0.10"
  ["${region}-2"]="10.243.64.10"
  ["${region}-3"]="10.243.128.10"
)

for zone in ${region}-1 ${region}-2 ${region}-3; do
  ibmcloud is vpc-routing-table-route-create \
    $vpc_name $default_rt \
    --zone $zone \
    --destination $l2_cidr \
    --next-hop ${router_next_hop_by_zone[$zone]} \
    --name "route-to-l2-overlay-egress-${zone}" \
    --action deliver \
    --priority 2
done
```

### The single-next-hop version

A widely copied version of this loop reuses **one fixed next-hop address across all three zones**. It is shown so you recognise it. The tutorial uses one router per zone.

```bash
# Not recommended -- shown so you recognise it
for zone in ${region}-1 ${region}-2 ${region}-3; do
  ibmcloud is vpc-routing-table-route-create $vpc_name $default_rt \
    --zone $zone --destination $l2_cidr --next-hop $router_next_hop \
    --name "route-to-l2-overlay-egress-${zone}" --action deliver --priority 2
done
```

On the live ROVS VPC checked for this tutorial, egress routes shaped like this did span all three zones with a single cross-zone next hop, and the API reported them `stable`. The advertised ingress routes existed only in the router's own zone.
<!-- ev: single-next-hop-live -->

IBM states the direction: *"For egress custom routes, when you add a destination route, you must select a zone. However, the next hop doesn't have to be in the same zone."* And: *"For ingress custom routes, the next hop must be in the same zone."* ([About custom routes](https://cloud.ibm.com/docs/vpc?topic=vpc-about-custom-routes)).

IBM's page [Determining route preference](https://cloud.ibm.com/docs/vpc?topic=vpc-cr-determining-route-preference) says the opposite: *"The next-hop-ip for a route must be in the same zone as the zone the traffic is sourcing from."* A route in `eu-de-1` with a next hop on a virtual server in `eu-de-2` was accepted, and the `eu-de-2` server received the ICMP echo requests that a server in `eu-de-1` sent to the route's destination.
<!-- ev: egress-cross-zone-delivers -->

So a single cross-zone egress next hop delivers packets, and the reason to prefer one router per zone is availability. With one router, losing its zone takes the overlay off the network for all three zones.

Route priority is `0`-`4`, default `2`, and **lower wins**. [17 -- Add custom VPC routes for Layer 2 networks on ROVS](17-vpc-routing.md) covers the two places where IBM's own documentation states this backwards, both on [About custom routes](https://cloud.ibm.com/docs/vpc?topic=vpc-about-custom-routes).

## What the Step 4 commands returned

### The three-zone version on vpc-lab

The full three-zone pattern was run against `vpc-lab`'s own routing tables, with `vpc_name=vpc-lab`, `region=eu-de` and `l2_cidr=192.168.100.0/24`. That CIDR collides with nothing on the gateway. The `router_next_hop` addresses stood in for a router pod, the same way [17 -- Add custom VPC routes for Layer 2 networks on ROVS](17-vpc-routing.md) does. `vpc-lab` had no cluster and no router pod.
<!-- ev: three-zone-run -->

```
$ ibmcloud is vpc-routing-table-create vpc-lab --name tgw-routes-ingress \
    --transit-gateway-ingress true --advertise-routes-to transit_gateway
...
"advertise_routes_to": ["transit_gateway"],
"is_default": false,
"route_transit_gateway_ingress": true,
"subnets": []
```

The ingress table had no subnets. The advertised route was created in `eu-de-1`, `vpc-lab`'s first zone, with one egress route per zone. The VPC side confirmed them.

```
$ ibmcloud is vpc-routing-table-routes vpc-lab $ingress_rt --output json | jq -r '...'
route-to-l2-overlay-ingress  192.168.100.0/24  via 172.16.250.254  eu-de-1  advertise=True

$ ibmcloud is vpc-routing-table-routes vpc-lab $default_rt --output json | jq -r '...'
route-to-l2-overlay-egress-eu-de-1  192.168.100.0/24  via 172.16.250.254  eu-de-1  advertise=False
route-to-l2-overlay-egress-eu-de-2  192.168.100.0/24  via 172.16.251.254  eu-de-2  advertise=False
route-to-l2-overlay-egress-eu-de-3  192.168.100.0/24  via 172.16.252.254  eu-de-3  advertise=False
```

All four routes came back `lifecycle_state: stable` immediately, though no next hop was a real reserved IP or VNI. This agrees with [17 -- Add custom VPC routes for Layer 2 networks on ROVS](17-vpc-routing.md): the VPC route API does not validate reachability at create time. The run shows that the two-table mechanism works from the VPC side: table creation, `advertise_routes_to`, per-route `advertise` and the per-zone next-hop pattern. It does not show that Transit Gateway picked the route up, because `vpc-lab` is not attached to anything.

### The single-zone version on vpc-lab-tgw

The same pattern was run against `vpc-lab-tgw`, the small VPC from Step 2, which was attached. It had one zone, so there was one ingress route and one egress route, with the same `l2_cidr`.
<!-- ev: single-zone-run -->

```
$ ibmcloud is vpc-routing-table-create vpc-lab-tgw --name tgw-routes-ingress \
    --transit-gateway-ingress true --advertise-routes-to transit_gateway
"advertise_routes_to": ["transit_gateway"], "subnets": []

$ ibmcloud is vpc-routing-table-route-create vpc-lab-tgw $ingress_rt \
    --zone eu-de-1 --destination 192.168.100.0/24 --next-hop 172.27.0.254 \
    --name route-to-l2-overlay-ingress --action deliver --priority 2 --advertise true
"lifecycle_state": "stable", "advertise": true

$ ibmcloud is vpc-routing-table-route-create vpc-lab-tgw $default_rt \
    --zone eu-de-1 --destination 192.168.100.0/24 --next-hop 172.27.0.254 \
    --name route-to-l2-overlay-egress-eu-de-1 --action deliver --priority 2
"lifecycle_state": "stable", "advertise": false
```

Because this route sits on an attached connection, a gateway route report can be checked against it. Step 5 shows what that check did and did not show.

## Step 5: Verify what Transit Gateway has learned

### Generate and read a route report

A route report is a generated artefact, not a live query. `ibmcloud tg route-reports` lists reports that already exist and does not produce one. You create a report, wait for it to complete, then read it.

```bash
# 1. Ask for a report
report_id=$(ibmcloud tg route-report-create $tgw_id --output json | jq -r '.id')

# 2. Poll until it is complete (usually a minute or two)
ibmcloud tg route-report $tgw_id $report_id --output json | jq -r '.status'

# 3. Read the prefixes learned from your VPC connection
ibmcloud tg route-report $tgw_id $report_id --output json | jq -r '
  .connections[] | select(.name == "'${vpc_name}'-conn") | .routes[].prefix'
```

### What the gateway learned from the new connection

With `vpc_name=vpc-lab-tgw`, step 3 of that sequence filters correctly on a connection created for this tutorial.

```
$ ibmcloud tg route-report $tgw_id $report_id --output json | jq -r '
    .connections[] | select(.name == "vpc-lab-tgw-conn") | .routes[].prefix'
172.27.0.0/24
```

The address prefix showed up in the route report checked after the connection reached `attached`. This matches the "yes, automatically" answer in Step 3. A check for anything else on the gateway that carries a `172.27` prefix, the same collision check as Step 2, came back empty.
<!-- ev: route-report-own-connection -->

The advertised Layer 2 route did not show up. Step 4 built a route on `vpc-lab-tgw`'s own `tgw-routes-ingress` table: `192.168.100.0/24` via `172.27.0.254`, `advertise: true`, `lifecycle_state: stable`, on a table with `advertise_routes_to: ["transit_gateway"]`. That is the mechanism Step 4 describes, confirmed against the VPC API. The route report for the same connection carried the address prefix and not this route.

### The positive control

The `tgw-routes-ingress` table of the ROVS reference cluster's VPC carried two advertised routes, both with next hops that are real addresses on real subnets: `172.16.251.0/24` via a worker node, and `10.206.0.0/24` via a router pod's VNI. Both were `advertise: true` and `stable`. A fresh route report generated on `tgw-de` carried both of them.

So a `stable`, `advertise: true` route whose next hop is a real reserved IP or VNI appeared in a route report, including one whose next hop is a router pod. The route that failed to appear had the next hop `172.27.0.254`, on a VPC with no router pod, which is not a real reserved IP. That is the only explanation with evidence behind it.
<!-- ev: narrowed-14-sept -->

The page does not show the cause as proven. It does not show a route with a deliberately fake next hop on an attached VPC that you own, which would settle it. It does not rule out report-generation timing for a newly created route either, because the two routes of the positive control were weeks old.

### Read the connection from the existing production VPC

The prefixes in the next block were read from the route report of the ROVS reference cluster's own production VPC connection, the one whose prefixes caused the collision in Step 2. Nothing in this subsection was created or changed for this tutorial.
<!-- ev: observed-prod-vpc -->

```
10.243.0.0/18          <- worker address prefix (the subnets in it are /24s)
10.243.64.0/18         <- worker address prefix
10.243.128.0/18        <- worker address prefix
192.168.197.0/24       <- localnet VM prefix, advertised automatically
192.168.198.0/24       <- localnet VM prefix, advertised automatically
192.168.199.0/24       <- localnet VM prefix, advertised automatically
172.16.250.0/24        <- address prefix, advertised automatically -- collided with vpc-lab's own
172.16.0.0/18          <- prefix; one /24 subnet in it, the whole /18 is advertised
172.22.192.0/18        <- prefix with NO subnet in it -- advertised anyway
192.168.10.0/24        <- prefix with NO subnet in it -- advertised anyway
198.18.98.0/24         <- prefix with NO subnet in it -- advertised anyway
198.18.175.0/24        <- prefix with NO subnet in it -- advertised anyway
10.206.0.0/24          <- Layer 2 overlay, present ONLY because of an advertised route
172.16.251.0/24        <- Layer 2 overlay, present ONLY because of an advertised route -- collided with vpc-lab's own
```

Three things in this output matter.

- **The address prefixes arrive automatically**, including the four that contain no subnet. Nobody asks for those and nobody is warned about them. They go straight into the on-premises routing table and can collide with a range in use there. This is the list to audit before you attach a connection. This audit found `172.16.250.0/24` and stopped `vpc-lab` from being attached.
- **The two overlay CIDRs at the bottom were configured by someone.** They are there because a route in a table with `advertise_routes_to: ["transit_gateway"]` put them there, the way Step 4 configures one, and the way `vpc-lab-tgw`'s own ingress route was configured.
- **`172.16.250.0/24` and `172.16.251.0/24` are `vpc-lab`'s first two subnet CIDRs, exactly.** This is the specific-prefix collision described in Step 2, read directly from this output.

### Prefix filters

Prefix filters are a policy on what a connection is allowed to advertise. They are not a report of what it is advertising. For that you need a route report.

The command is `ibmcloud tg prefix-filters GATEWAY_ID CONNECTION_ID`. There is no `ibmcloud tg connection-prefix-filters`.

```bash
conn_id=$(ibmcloud tg connections $tgw_id --output json | \
  jq -r --arg name "${vpc_name}-conn" '.[] | select(.name == $name) | .id')

ibmcloud tg prefix-filters $tgw_id $conn_id
```

An empty filter list means everything is permitted, which is the usual state. Run against `vpc-lab-tgw-conn`, the new connection, the command returned `[]`: permissive, as expected for a connection with no filters ever configured on it.
<!-- ev: prefix-filters-own -->

### Verify the route from the VPC side

```bash
ibmcloud is vpc-routing-table-routes $vpc_name $ingress_rt --output json | \
  jq -r '.[] | "\(.name)  \(.destination)  via \(.next_hop.address)  \(.zone.name)  advertise=\(.advertise)"'
```

On `vpc-lab-tgw`'s own ingress table, the command returned one line.
<!-- ev: vpc-side-route -->

```
route-to-l2-overlay-ingress  192.168.100.0/24  via 172.27.0.254  eu-de-1  advertise=True
```

This confirms the VPC's own side of the mechanism. The gateway side for this route is described under "What the gateway learned from the new connection": `vpc-lab-tgw` is attached, so the absence of the route from the route report is not the "never attached" gap that limits the equivalent check on `vpc-lab` (`192.168.100.0/24` via `172.16.250.254`, `eu-de-1`, in Step 4).

## Direct Link

Direct Link is a private physical circuit between your datacentre and IBM Cloud. Traffic never touches the public internet, latency is predictable, and throughput is whatever you bought.

| | Direct Link Dedicated | Direct Link Connect |
|---|---|---|
| **Circuit** | A single-tenant port at an IBM point of presence | A shared partner port via a network service provider |
| **Typical deployment time** | Averages 10-15 business days after the new circuit reaches the PoP | 5-10 days after the circuit reaches the exchange |
| **Port speeds** | 1, 2, 5 or 10 Gbps | 50 Mbps up to 5 Gbps |
| **Latency** | Approximately 1.5 ms within the local area | Approximately 1.5 ms within the local area |
| **Cost** | Not stated by IBM; Connect is described as a lower cost of entry | Lower cost of entry |
| **IBM's use cases** | Single-tenant connections; deterministic latency; MACsec can be enabled | Quicker connectivity; speeds of 5 Gbps or less; multi-cloud through one port |

Table: Direct Link Dedicated compared with Direct Link Connect, from IBM's page

IBM says deployment can take 30 to 60 days overall for either offering, depending on your location and the circuit you order from a carrier ([IBM: About IBM Cloud Direct Link](https://cloud.ibm.com/docs/dl?topic=dl-dl-about)). The page does not mention a service level agreement, and it gives the same local-area latency for both offerings.
<!-- ev: dl-offerings-ibm -->

A Direct Link gateway can attach straight to a VPC as a virtual connection, with `ibmcloud dl virtual-connection-create GATEWAY --type vpc`. That reaches one VPC. You bind it to a Transit Gateway instead when on-premises needs to reach several VPCs, or classic, or Power, through one circuit. This is the usual ROVS case and the topology shown in the diagram at the start of this page ([Ordering Direct Link Connect](https://cloud.ibm.com/docs/dl?topic=dl-how-to-order-ibm-cloud-dl-connect)).

Direct Link plus Transit Gateway is the complete path. Neither is sufficient alone. Direct Link is the wire and Transit Gateway is the router. A common early mistake is ordering the circuit and then finding that nothing is reachable because no gateway attaches it to anything.

### A Direct Link circuit read from the shared gateway

The gateway carries one real Direct Link Connect gateway, which belongs to another team. Everything in this subsection was read with `ibmcloud dl gateway <id>`, `ibmcloud tg prefix-filters` and the same route report used in Step 2 and Step 5. Nothing on the circuit was created, changed or approved. There is no connection here that was created for this tutorial, so these are observations of infrastructure this page's commands did not build and cannot rebuild.
<!-- ev: dl-observed -->

```
$ ibmcloud dl gateway <id> --output json
"type": "connect",
"operational_status": "provisioned",
"bgp_status": "active",
"connection_mode": "transit"
```

BGP was up. But the same route report used for the collision check showed this connection contributing **zero prefixes** to the gateway. Its `routes` list was empty, where every VPC and GRE connection on the same gateway had entries. `ibmcloud tg prefix-filters` for it also returned an empty list, which is permissive and not restrictive, so a filter was not the cause. An active BGP session that advertises nothing is a different state from a session that is down.

A later, independently generated route report showed the same. It was not a transient.
<!-- ev: dl-still-true -->

Why a `provisioned`, `bgp_status: active` Direct Link Connect circuit advertises zero routes is unresolved. Whoever owns the circuit settles it by checking its BGP session and export policy directly. If your own circuit looks like this, that is the check to make. Do not conclude from an `active` session that routes are flowing, and read the route report and not the connection status.

Separately, `ibmcloud dl gateway <id>` showed a pending `change_request` of type `delete_gateway` on this circuit. It was observed and not acted on: no `gateway-change-approve` or `gateway-change-reject` was called, because the work did not touch anything it had not created. It is mentioned so that a reader who finds a pending request on a circuit knows its owning team may be about to remove it.
<!-- ev: dl-delete-request -->

## On-premises DNS resolution

Reaching a VM by IP needs no DNS at all. Making `web-vm-1.vms.example.internal` resolve from your corporate DNS servers needs conditional forwarding.

The steps are:

1. Create a DNS Services private zone and a custom resolver in the cluster VPC. [19 -- Resolve ROVS VM names with IBM Cloud DNS Services](19-ibm-cloud-dns-for-vms.md) does this in full.
2. Find the resolver's endpoint IPs.
3. Point an on-premises conditional forwarder for that zone at those IPs.

Find the resolver's endpoint IPs.

```bash
dns_instance="my-dns-instance"

ibmcloud dns custom-resolvers -i $dns_instance --output json | \
  jq -r '.[] | .name as $n | .locations[] | "\($n)  \(.dns_server_ip)"'
```

There is one IP per zone, for availability. Those are your forwarder targets.

The resolver endpoints sit on VPC subnets, so this works only once the Transit Gateway path from Step 2 to Step 5 is up. DNS forwarding is not a substitute for routing. It depends on it.

`vpc-lab` has a real custom resolver from [19 -- Resolve ROVS VM names with IBM Cloud DNS Services](19-ibm-cloud-dns-for-vms.md). The query above returned real endpoint IPs, one per zone: `172.16.250.5` in `eu-de-1` and `172.16.252.4` in `eu-de-3`.
<!-- ev: resolver-query -->

## Verification

### Reach a VM from on-premises

```bash
ping -c 4 172.16.250.10       # a VM on a localnet CUDN -- a VPC subnet address
ping -c 4 192.168.100.5       # a VM on a Layer 2 overlay -- needs the advertised route
```

If the first works and the second does not, the problem is in Step 4, not Step 2.

From a virtual server in a second VPC on the same transit gateway, standing in for on premises, the first ping got 4 of 4 replies before Step 4, and the second got none. After Step 4's ingress table and advertised route, the second also got 4 of 4.
<!-- ev: verification-run -->

### Trace the path

```bash
traceroute 172.16.250.10
```

A working path stops at the VM. A path that dies at the IBM backbone hop means Transit Gateway has no route to the destination. Go back to the route report.

The trace to a localnet VM passed the remote subnet's gateway, a `169.254.x.x` hop, and ended at the VM, with the hops between them not answering. The trace to a Layer 2 VM ended at the router pod's VNI address.
<!-- ev: verification-run -->

### Check from inside the VPC

```bash
# Does the VPC itself have the route?
ibmcloud is vpc-routing-table-routes $vpc_name $default_rt

# Is the router pod's VNI actually attached, so the next hop exists in VPC?
ibmcloud ks vni ls --cluster-id <cluster-id>
```

### A route to an address the VPC does not know about

The next hop of a `deliver` route has to be a real reserved IP on a VPC subnet, and on ROVS it exists there only because a VNI attachment put it there. If the router pod's VNI is detached, the route stays in the table, reports `stable`, and drops every packet. Confirm the VNI before you debug anything else.

## Two connections before traffic flows

IBM: *"A transit gateway requires at least two connections before network traffic can flow over the transit gateway. Transit gateways that have less than two connections for 45 days or more are subject to be reclaimed (suspended, then deleted after 30 days)."* ([IBM: Planning for IBM Cloud Transit Gateway](https://cloud.ibm.com/docs/transit-gateway?topic=transit-gateway-helpful-tips)). For Direct Link, IBM says: *"IBM Cloud doesn't provide redundancy as part of the product."* ([IBM: About IBM Cloud Direct Link](https://cloud.ibm.com/docs/dl?topic=dl-dl-about)). Redundancy needs two connections on diverse routers.
<!-- ev: tgw-two-connections-ibm -->

## Common pitfalls

### The route is in the wrong routing table

This is by far the most common problem. `--advertise true` in the default table advertises to nothing (Step 4). Diagnose it in one command.

```bash
ibmcloud is vpc-routing-tables $vpc_name --output json | \
  jq -r '.[] | "\(.name)  advertise_routes_to=\(.advertise_routes_to)"'
```

If the only table listed has `advertise_routes_to=[]`, that is your answer.

### Security groups blocking on-premises sources

A VPC security group defaults to allowing traffic from within the VPC. On-premises traffic that arrives over Transit Gateway comes from a source the group has never heard of.

```bash
sg_id="<the security group on your VM's VNI>"

ibmcloud is security-group-rule-add $sg_id inbound any \
  --remote $on_prem_cidr
```

!!! danger "Fix this on your VM's VNI -- never on a worker's static VNI"
    Each bare metal worker carries two **IBM-managed static VNIs**. Changing their security groups is unsupported and can break cluster connectivity ([14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md)).

    The security group you may edit is the one on the VNI **you** created for the VM or router pod. Advice to open "your bare metal worker's primary interface" is left over from standalone VPC bare metal and does not apply to a managed cluster.

    On protocol names: the current VPC CLI accepts `any`, `icmp_tcp_udp`, `icmp`, `tcp`, `udp` and a handful of others. `all` is not one of them.

Scope the rule to the on-premises CIDR. `0.0.0.0/0` on an inbound rule opens the group to every source that can reach it, which now includes everything else on the Transit Gateway. See [15 -- Control VM traffic with VPC security groups on ROVS](15-security-groups.md).

### Prefix filters silently dropping a route

If prefix filters exist on the connection, a route that matches a `deny` rule never leaves it, and the route report does not show it.

```bash
ibmcloud tg prefix-filters $tgw_id $conn_id
```

An empty list is permissive. If there are entries, check that your overlay CIDR matches a `permit`.

### Zone-scoped routes with a single-zone next hop

A route applies to one zone. Because a VNI cannot float between zones, a genuinely multi-zone design needs a router and a next hop in each zone, and not one route replicated three times against one address. See Step 4.

### The gateway is local when it needs to be global

A `local` Transit Gateway attaches **VPC** connections in its own region only. Classic infrastructure is the exception. IBM: *"Regardless of the routing type specified, IBM Cloud Transit Gateway can connect to classic infrastructure networks located in any MZR."* ([Helpful tips](https://cloud.ibm.com/docs/transit-gateway?topic=transit-gateway-helpful-tips)) A connection across regions, such as a ROVS cluster in `eu-de` and a VPC in `us-south`, needs a `global` gateway. Check the `Routing` field in `ibmcloud tg gateways`.

The `Routing` field appears only in the table output. For `tgw-de`, a `local` gateway per the table output, `ibmcloud tg gateway <id> --output json` and `ibmcloud tg gateways --output json` both returned the gateway object with no `routing` or `global` key at all, checked against the actual field list. A script that parses JSON and needs the routing type has the default table output as the only place this CLI version showed it.
<!-- ev: routing-field-table-only -->

## Where these come from

- [About custom routes](https://cloud.ibm.com/docs/vpc?topic=vpc-about-custom-routes): the IBM statements on egress and ingress next hops, and on route priority.
- [Determining route preference](https://cloud.ibm.com/docs/vpc?topic=vpc-cr-determining-route-preference): the IBM statement that a route's next hop must be in the source zone, which the test contradicted.
- [Helpful tips](https://cloud.ibm.com/docs/transit-gateway?topic=transit-gateway-helpful-tips): the IBM statement on classic connections and routing type.
- [Ordering Direct Link Connect](https://cloud.ibm.com/docs/dl?topic=dl-how-to-order-ibm-cloud-dl-connect): attaching a Direct Link gateway to a Transit Gateway.

## Next steps

- [19 -- Resolve ROVS VM names with IBM Cloud DNS Services](19-ibm-cloud-dns-for-vms.md) -- private zones and custom resolvers, so VM names resolve on both sides of this link.
- [17 -- Add custom VPC routes for Layer 2 networks on ROVS](17-vpc-routing.md) -- the custom routes this tutorial advertises, in full.
- [15 -- Control VM traffic with VPC security groups on ROVS](15-security-groups.md) -- rule syntax, including on-premises source CIDRs.
- [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md) -- the router pod that is the next hop in every example above.
