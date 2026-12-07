# Resolve ROVS VM names with IBM Cloud DNS Services
<!-- evidence: executed cluster=vpc-lab date=2026-09-11 note="Step 8 forwarding was also measured on rovs-prod on 2026-10-08, to a DNS server in the same VPC." -->
<!-- style: v1 -->

Give ROVS VMs names that other machines can resolve: create a DNS Services private zone and A records, deploy a custom resolver and point the VMs at it.

<!-- ev: vpc-lab-run -->

A block shown with a `$` prompt, or introduced as captured, is real output from the test VPC and the DNS Services instance created for this tutorial, with the account ID replaced by `<account-id>`. Blocks marked *illustrative* are not captures.

![Diagram: a VM sends a query to the custom resolver endpoint, which answers from the private zone, forwards by zone rule to on-premises DNS, or forwards everything else to the default resolvers.](images/19/resolver-flow.drawio.svg)

[Download the diagram](images/19/resolver-flow.drawio.svg) to edit it in draw.io.

The diagram shows a VM on a VPC subnet that sends the query `web-vm-1.vms.example.internal` to the custom resolver endpoint at `10.243.0.4`. The resolver has three outcomes. The private zone `vms.example.internal` answers `192.168.199.4`. A zone rule sends queries for `corp.example.com` to your on-premises DNS. Everything else goes to `161.26.0.7` and `161.26.0.8`.

## Before you begin

- The `ibmcloud` CLI, logged in to the account that owns the cluster, as set up in [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).
- A VPC with at least one subnet ([11 -- Create address prefixes and subnets for ROVS](11-subnets-and-address-prefixes.md)).
- For the VM parts: a localnet CUDN, built in [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md).

## Terms used in this tutorial

- **DNS Services**: IBM Cloud DNS Services, the IBM product that hosts private DNS zones and custom resolvers.
- **Private zone**: a DNS zone that only permitted VPCs can resolve.
- **Permitted network**: a VPC that is allowed to resolve a private zone.
- **Custom resolver**: a pair of managed resolver endpoints on your own VPC subnets. It applies forwarding rules.
- **Forwarding rule**: a rule on the custom resolver that sends queries for a matching name to the DNS servers you name.
- **A record**: a DNS record that maps a name to an IPv4 address.
- **PTR record**: a DNS record that maps an address back to a name.
- **NXDOMAIN**: the DNS answer meaning that the name does not exist.
- **CRN** (Cloud Resource Name): the identifier IBM Cloud gives a resource, such as a VPC or a subnet.
- **VNI** (virtual network interface): a VPC network interface that holds an address on a subnet.
- **Reserved IP**: an address on a VPC subnet that is reserved for a resource, such as a VNI.
- **CoreDNS**: the DNS service inside the cluster, which pods use.
- **ClusterIP**: the cluster-internal address of a Kubernetes service.
- **CUDN** (ClusterUserDefinedNetwork): a network the cluster defines for VMs and pods. A **localnet** CUDN takes its addresses from a VPC subnet. A **Layer 2** CUDN is an overlay network inside the cluster.
- **Multus**: the mechanism that attaches a VM to a secondary network.
- **NAD** (NetworkAttachmentDefinition): the object that describes a secondary network. A CUDN creates one in each namespace it selects.
- **DHCP**: the protocol that hands a machine its address and, here, its DNS servers.
- **cloud-init**: the tool that configures a VM from data supplied at first boot.
- **VSI** (virtual server instance): an ordinary IBM Cloud VPC virtual machine, not a KubeVirt VM.

## What this tutorial builds

Every VM built earlier in this series is reachable by IP address and by nothing else. This tutorial gives VMs names. By the end you have:

- a DNS Services instance with a private zone that your VPC is permitted to resolve;
- A records for your VMs;
- a custom resolver on your VPC subnets;
- VMs configured to use the resolver;
- a forwarding rule that sends your on-premises names to your own DNS servers.

In a VMware estate, the VM joins the domain and Active Directory DNS registers it. This comparison is an approximate mapping for orientation, not an IBM statement. A DNS Services private zone corresponds to an Active Directory DNS zone: it is authoritative for an internal domain and answers only trusted clients, where "trusted" means a permitted VPC rather than a domain member. The custom resolver corresponds to the domain controller's DNS service: the address every machine points at, which knows the internal zone and forwards everything else upstream.

The topology of the VM decides the design, so the next section comes first.

## VMs on secondary networks do not get cluster DNS

A pod on OpenShift gets DNS without configuration. The kubelet writes `/etc/resolv.conf` pointing at the cluster's CoreDNS service, and the pod resolves `my-service.my-namespace.svc.cluster.local`.

A VM on a localnet or Layer 2 CUDN gets none of that. The reason is structural, not a missing setting. Cluster DNS lives on the pod network. It is a `ClusterIP` service, `172.21.0.10` on the cluster used to check this tutorial, and it is reachable only from something with an interface on that network. For a running VM, the platform sets up this resolver configuration on the virt-launcher pod:

```bash
# The virt-launcher POD is a normal pod, and resolves cluster names normally
oc exec -n my-vms virt-launcher-my-vm-abcde -c compute -- cat /etc/resolv.conf
```

```
search my-vms.svc.cluster.local svc.cluster.local cluster.local
nameserver 172.21.0.10
options ndots:5
```

That is the pod's resolver configuration. The guest inside it does not inherit it. The guest is a separate operating system with its own network stack, and it sees only the interfaces the VM spec gives it:

```bash
oc get vm my-vm -n my-vms -o jsonpath='{.spec.template.spec.networks}'
```

```json
[{"multus":{"networkName":"my-vms/my-localnet-cudn"},"name":"net-0"}]
```

The VM has one interface, on a Multus secondary network, and no `pod: {}` entry. The guest therefore has no path to `172.21.0.10`, and `/etc/resolv.conf` inside the guest holds whatever DHCP or cloud-init put there.

This is not a misconfiguration. It is the topology this series teaches. Every localnet and Layer 2 walkthrough in this series attaches the VM to a Multus network and nothing else, because those topologies make the VM behave like a machine on your VPC subnet rather than like a pod. [31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md) and [32 -- Create a VM on a Layer 2 CUDN overlay network on ROVS](32-vm-on-layer2.md) both do this.

On the live cluster checked for this tutorial, VMs that did declare a `pod: {}` interface next to the Multus one carried it with `state: down`: the operator attached it and then disabled the link. Cluster DNS is not part of how VMs are addressed there.

The next table shows where the guest's resolver comes from in each topology.

| Topology | Where the guest's resolver comes from | Cluster DNS? |
|---|---|---|
| **Pod network only** (`pod: {}` with `masquerade`), [30 -- Create your first VM on ROVS with the console and oc](30-your-first-vm.md) | KubeVirt's in-launcher DHCP, which passes through the pod's own resolver | Yes |
| **Localnet CUDN**, [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md) | **VPC DHCP** on the subnet behind the VLAN, or static configuration in cloud-init | No |
| **Layer 2 CUDN**, [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md) | Nothing. There is no DHCP on the overlay: you configure it or you run your own | No |

Table: Where a VM's resolver comes from, by network topology

The rest of this tutorial builds what the "No" rows need: a private zone your VMs can resolve, and a resolver they can reach.

## Private zones, and why there is no public option

IBM states that DNS Services is private only, and says to use IBM Cloud Internet Services (CIS) for public DNS records ([About DNS Services](https://cloud.ibm.com/docs/dns-svcs?topic=dns-svcs-about-dns-services)). There is one zone type here. `ibmcloud dns zone-create` cannot make a public zone. A name published on the internet needs a different product.

| Zone type | Who can resolve it | Use for |
|---|---|---|
| **Private** (the only kind) | Only permitted VPCs | VM hostnames, internal services |

Table: The one zone type in DNS Services

A private zone suits VMs. When a query reaches IBM's resolvers for a name in a private zone, the resolver checks whether the query came from a permitted VPC before answering. IBM: a request for that name from a VPC that is not a permitted network *"is forwarded to a public DNS server, and the response from public DNS server is returned to the VPC client"* ([IBM: About DNS Services](https://cloud.ibm.com/docs/dns-svcs?topic=dns-svcs-about-dns-services)). So the answer is whatever public DNS says.
<!-- ev: dns-split-horizon -->

!!! warning "Pick a name you control, or a reserved suffix"
    Use a domain you own, or an RFC 6761 reserved suffix such as `.internal`. Do not invent a private zone under a real public TLD you do not own. The day that public name starts resolving, you get split-horizon behaviour that is extremely hard to diagnose from inside a VM.

    IBM's own convention is `ibmcloud.private`, which the live cluster checked for this tutorial uses. `vms.example.internal` is the neutral example used in this tutorial.

## Step 1: Set variables

```bash
region="eu-de"
vpc_name="rovs-vpc"
dns_instance="rovs-dns"
zone_name="vms.example.internal"
resolver_name="rovs-resolver"

# Subnets to place the resolver in -- one per zone, for availability
resolver_subnet_1="worker-subnet-01"
resolver_subnet_3="worker-subnet-03"

ibmcloud target -r $region
ibmcloud plugin install cloud-dns-services      # gives you 'ibmcloud dns'
```

## Step 2: Create a DNS Services instance

One DNS Services instance covers **10 DNS zones**. Each zone permits **10 VPCs** and holds **3,500 records**, and each availability zone is rated for **1,000 queries per second** ([About DNS Services](https://cloud.ibm.com/docs/dns-svcs?topic=dns-svcs-about-dns-services)). DNS Services is a global service.

```bash
ibmcloud dns plans                                    # confirm the plan name
ibmcloud dns instance-create $dns_instance standard-dns
```

```
$ ibmcloud dns plans
Name       dns-svcs
ID         00000016-0000-4000-8000-000000000016
Endpoint   api.dns-svcs.cloud.ibm.com
Plans
           Name           ID
           standard-dns   00000017-0000-4000-8000-000000000017
```

IBM documents a `free-plan` alongside `standard-dns` ([FAQ](https://cloud.ibm.com/docs/dns-svcs?topic=dns-svcs-frequently-asked-questions)). The `ibmcloud dns plans` listing on the account used here returned only `standard-dns`; `free-plan` was not in the catalog.
<!-- ev: plans-listing -->

This tutorial uses `standard-dns`, the plan with private zones, custom resolvers and forwarding rules. Custom resolver locations bill per location, and keep billing while `disabled`, because each location is a managed appliance provisioned for you.

To avoid repeating `-i $dns_instance` on every command, set the target:

```bash
ibmcloud dns instance-target $dns_instance
```

Every command in the later steps still shows `-i $dns_instance` explicitly, so the examples work either way.

## Step 3: Create the private zone and permit the VPC

```bash
vpc_crn=$(ibmcloud is vpc $vpc_name --output json | jq -r '.crn')

ibmcloud dns zone-create $zone_name \
  -i $dns_instance \
  -d "Private zone for ROVS VMs"

zone_id=$(ibmcloud dns zones -i $dns_instance --output json | \
  jq -r --arg z "$zone_name" '.[] | select(.name == $z) | .id')

ibmcloud dns permitted-network-add $zone_id \
  -i $dns_instance \
  --type vpc \
  --vpc-crn $vpc_crn
```

Verify the permitted network:

```bash
ibmcloud dns permitted-networks $zone_id -i $dns_instance
```

```
$ ibmcloud dns permitted-networks $zone_id -i $dns_instance
Name      ID                                          Type   VPC CRN                                                                                                            State
vpc-lab   r010-00000005-0000-4000-8000-000000000005   vpc    crn:v1:bluemix:public:is:eu-de:a/<account-id>::vpc:r010-00000005-0000-4000-8000-000000000005   ACTIVE
```

The table also prints a **VPC CRN** column.

A zone with no permitted network resolves for nobody. This is the single most common reason a correctly created record does not answer.

## Step 4: Add records for your VMs

Each VM needs an A record pointing at its VPC-side address. That is the reserved IP bound to its VNI ([13 -- Reserve private IPs and floating IPs for ROVS VMs](13-reserved-and-floating-ips.md)), which for a localnet VM is also the address it uses on the wire.

### Find the address

```bash
ibmcloud is subnet-reserved-ips <vm-subnet> --vpc $vpc_name --output json | \
  jq -r '.[] | "\(.address)  \(.target.name // "-")"'
```

```
$ ibmcloud is subnet-reserved-ips vm-subnet-1 --vpc vpc-lab --output json | \
    jq -r '.[] | "\(.address)  \(.target.name // "-")"'
172.16.250.0     -                    <- ibm-network-address
172.16.250.1     -                    <- ibm-default-gateway
172.16.250.2     -                    <- ibm-dns-address
172.16.250.3     -                    <- ibm-reserved-address
172.16.250.255   -                    <- ibm-broadcast-address
```

The first four addresses of every VPC subnet are IBM's, and so is the last one. They are the network address, the default gateway, a reserved DNS address and one spare at the start of the range, and the broadcast address at the end. That is five reserved addresses per subnet, not four, and the `subnet-reserved-ips` listing shows the fifth. Usable addresses start at `.4` and stop at the address before the broadcast address. When you allocate VM addresses by hand and write them into DNS records, do not plan a VM onto `.1` or onto the subnet's last address.
<!-- ev: reserved-addresses -->

Deploying the custom resolver (Step 5) also consumes addresses from this pool, in whichever subnets you give it as locations. In the test VPC, the resolver claimed `.5` in `vm-subnet-1` as a `dns`-targeted reserved IP when it was created. If you hand-pick static VM addresses before the resolver exists, plan the resolver's subnets first or leave a gap near the low end of the range. Otherwise a later resolver deployment can claim an address you already assigned to a VM.

### Create A records

```bash
ibmcloud dns resource-record-create $zone_id \
  -i $dns_instance \
  --type A \
  --name "web-vm-1" \
  --ipv4 "192.168.199.4" \
  --ttl 300

ibmcloud dns resource-record-create $zone_id \
  -i $dns_instance \
  --type A \
  --name "db-vm-1" \
  --ipv4 "192.168.199.5" \
  --ttl 300
```

This gives `web-vm-1.vms.example.internal` -> `192.168.199.4`, and likewise for `db-vm-1`. The captured run used the zone `vms.vpc-lab.internal`:

```
$ ibmcloud dns resource-record-create $zone_id -i $dns_instance --type A \
    --name "web-vm-1" --ipv4 "172.16.250.4" --ttl 300
{
    "type": "A",
    "ttl": 300,
    "name": "web-vm-1.vms.vpc-lab.internal",
    "rdata": { "ip": "172.16.250.4" },
    "id": "A:00000018-0000-4000-8000-000000000018"
}
```

In the test VPC, `db-vm-1` was created at `.8` rather than `.5`, because the custom resolver, deployed later in the same run, claimed `.5` in that subnet for itself.

!!! warning "It is `--ipv4`, not `--rdata`"
    Some published examples use `--rdata "192.168.199.4"`. There is no `--rdata` flag on the current DNS plug-in, and the command fails. The record content flag is per record type:

    | Type | Flag |
    |---|---|
    | `A` | `--ipv4` |
    | `AAAA` | `--ipv6` |
    | `CNAME` | `--cname` |
    | `PTR` | `--ptrdname` |
    | `TXT` | `--text` |
    | `MX` | `--exchange` and `--preference` |

    Table: Record content flag for each record type

    There is also `-r, --record-content` if you would rather pass a JSON object than individual flags.

    `--ttl` is not free-form. The permitted values are `60`, `120`, `300`, `600`, `900`, `1800`, `3600`, `7200`, `18000` and `43200` seconds. The default is `900`.

### List what is in the zone

```bash
ibmcloud dns resource-records $zone_id -i $dns_instance
```

### Add a reverse record

DNS Services has no separate `in-addr.arpa` zone for a PTR record. Put the PTR record in the same zone as its A record, and give the whole IP address as `--name`:

```bash
# 1. The A record must exist first -- this is a documented precondition
ibmcloud dns resource-record-create $zone_id -i $dns_instance \
  --type A --name web --ipv4 192.168.77.10 --ttl 300

# 2. The PTR, in the SAME zone, with the IP address as --name
ibmcloud dns resource-record-create $zone_id -i $dns_instance \
  --type PTR --name 192.168.77.10 --ptrdname web.ptrtest.rovslab.internal --ttl 300
```

```
ID                                         Name                           Type   TTL   Content
A:00000019-0000-4000-8000-000000000019     web.ptrtest.rovslab.internal   A      300   192.168.77.10
PTR:00000019-0000-4000-8000-000000000019   192.168.77.10                  PTR    300   web.ptrtest.rovslab.internal
```

The two IDs show that the PTR carries the same UUID as the A record it points back to. They are a linked pair. This matches IBM's console documentation, which requires an existing A or AAAA record that is not already associated with another PTR record.

A reverse-zone label as `--name` is rejected:

| `--name` passed | Result |
|---|---|
| `192.168.77.10` | PTR created |
| `10` (the final octet) | `"name" must validate one and only one schema (oneOf). Found none valid` |
| `10.77.168.192.in-addr.arpa` | identical `oneOf` error |

Table: Result of a PTR `--name` value in the same zone

If you see the `oneOf` error, the name is not an IP address. The message does not say that an IP address is expected. Creating an `in-addr.arpa` zone and adding a permitted network to it succeeds, but the zone cannot hold the PTR record.

From an instance in a VPC that is a permitted network of the zone, `dig -x` returns the A record's name:

```
$ dig +short -x 192.168.77.10
web.ptr2.rovslab.internal.
```

The instance answers only after its DNS servers are `161.26.0.7` and `161.26.0.8`. While it still used `161.26.0.10` and `161.26.0.11`, the same query returned `NXDOMAIN`, and so did the query for the A record.
<!-- ev: ptr-dig -->
<!-- ev: ptr-record -->

## Step 5: Deploy a custom resolver

A VPC with no DNS Services private zone hands out the public resolvers `161.26.0.10` and `161.26.0.11`, which know nothing of your zones. When you add a permitted network, the VPC changes to `private_resolver` and hands out `161.26.0.7` and `161.26.0.8`, which do answer your private zone ([FAQ](https://cloud.ibm.com/docs/dns-svcs?topic=dns-svcs-frequently-asked-questions)).

A custom resolver is what you add on top of that: a pair of managed resolver endpoints on your own VPC subnets. It does not add private-zone resolution, which you already have. It adds forwarding rules, so a VM can resolve `corp.example.com` against on-premises DNS, and on-premises resolvers can query in the other direction.

### Create it

```bash
subnet_crn_1=$(ibmcloud is subnet $resolver_subnet_1 --vpc $vpc_name --output json | jq -r '.crn')
subnet_crn_3=$(ibmcloud is subnet $resolver_subnet_3 --vpc $vpc_name --output json | jq -r '.crn')

ibmcloud dns custom-resolver-create \
  -i $dns_instance \
  --name $resolver_name \
  --description "Custom resolver for ROVS VMs" \
  --location $subnet_crn_1 \
  --location $subnet_crn_3
```

```
$ ibmcloud dns custom-resolver-create -i vpc-lab-dns --name vpc-lab-resolver \
    --description "Custom resolver for vpc-lab VMs" \
    --location $subnet_crn_1 --location $subnet_crn_3
{
    "id": "0000001a-0000-4000-8000-00000000001a",
    "name": "vpc-lab-resolver",
    "enabled": false,
    "health": "CRITICAL",
    "profile": "essential",
    "locations": [
        { "subnet_crn": ".../subnet:...vm-subnet-1",  "enabled": true, "healthy": false },
        { "subnet_crn": ".../subnet:...vm-subnet-z3", "enabled": true, "healthy": false }
    ],
    "created_on": "2026-09-11T14:16:43.000Z"
}
```

The flag is `--location`, singular and repeatable, not `--locations` with a compound value. Its value is a subnet CRN, optionally followed by `,disable`:

```
--location <subnet-crn>            # created and enabled
--location <subnet-crn>,disable    # created but not enabled
```

A form like `--locations subnet:$subnet_id,enabled:true` is not accepted by the current plug-in. Two locations are the minimum unless you pass `-f` to force fewer. Do not do this for anything real.

`--profile` takes `essential`, `advanced` or `premier`. IBM: profiles *"increase the limits on how many forwarding rules, secondary zones, or DNS views can be configured"*. The limits are 10, 50 and 100 forwarding rules and secondary zones, and 1, 3 and 5 views per forwarding rule ([IBM: Working with custom resolvers](https://cloud.ibm.com/docs/dns-svcs?topic=dns-svcs-custom-resolver)). While a profile changes, forwarding rules and secondary zones cannot be created, updated or deleted. The resolver on the ROVS cluster tested ran `essential`.

### Enable it

Check whether the resolver is enabled, and enable it if not:

```bash
ibmcloud dns custom-resolvers -i $dns_instance --output json | \
  jq -r '.[] | "\(.name)  enabled=\(.enabled)  health=\(.health)"'
```

In the test run, `custom-resolver-create` returned `"enabled": false` and `"health": "CRITICAL"` the moment it was created (see the `custom-resolver-create` capture), even though each location came back `"enabled": true`. The per-location flag and the resolver's own top-level `enabled` field are different things: enabling the locations at creation time did not enable the resolver.
<!-- ev: resolver-created-disabled -->

Enabling fails outright while the resolver is `CRITICAL`:

```
$ ibmcloud dns custom-resolver-update $resolver_id -i $dns_instance --enabled true
FAILED
Cannot enable a custom resolver that is CRITICAL.
```

Poll health first, and call `custom-resolver-update --enabled true` only once `health` reports `HEALTHY`:

```bash
resolver_id=$(ibmcloud dns custom-resolvers -i $dns_instance --output json | \
  jq -r --arg n "$resolver_name" '.[] | select(.name == $n) | .id')

ibmcloud dns custom-resolver-update $resolver_id \
  -i $dns_instance \
  --enabled true
```

A custom resolver is a pair of managed appliances, not an API object, and it takes longer to come up than every other object in this tutorial. In the test VPC, health was polled every 30 seconds from the moment `custom-resolver-create` returned:

```
14:16:58Z  health=CRITICAL  locations_healthy=false,false
14:17:29Z  health=CRITICAL  locations_healthy=false,false
14:18:00Z  health=CRITICAL  locations_healthy=false,false
14:18:31Z  health=HEALTHY   locations_healthy=true,true
```

The resolver was created at `14:16:43Z` and was healthy between `14:18:00Z` and `14:18:31Z`: roughly a minute and a half to under two minutes, given the 30-second poll interval. In this run the check showed `CRITICAL` from a minute and a half to under two minutes after creation. Check again before treating it as a failure. `--enabled true` was accepted immediately once `HEALTHY` was reached.
<!-- ev: resolver-health-timing -->

### Find the endpoint addresses

```bash
ibmcloud dns custom-resolver $resolver_id -i $dns_instance --output json | \
  jq -r '.locations[] | "\(.dns_server_ip)  enabled=\(.enabled)  healthy=\(.healthy)"'
```

```
$ ibmcloud dns custom-resolver $resolver_id -i vpc-lab-dns --output json | \
    jq -r '.locations[] | "\(.dns_server_ip)  enabled=\(.enabled)  healthy=\(.healthy)"'
172.16.250.5   enabled=true  healthy=true
172.16.252.4   enabled=true  healthy=true
```

`ibmcloud dns custom-resolver` takes an ID, not a name. Unlike `ibmcloud is`, which accepts a name almost everywhere, the DNS plug-in's `custom-resolver`, `custom-resolver-update` and forwarding-rule commands all want the resolver ID. Resolve the name to an ID first, as the `resolver_id` lookup in the enable step does.

## Step 6: Point your VMs at the resolver

The topology from the opening section decides what you have to do here.

### Localnet VMs: usually nothing to configure

Creating a custom resolver on a VPC rewires that VPC's DHCP automatically. Check the VPC after the resolver comes up:

```bash
ibmcloud is vpc $vpc_name --output json | jq '.dns'
```

On a VPC with a two-location resolver, the command returned:

```
$ ibmcloud is vpc $vpc_name --output json | jq '.dns'
{
  "resolver": {
    "type": "system",
    "configuration": "custom_resolver",
    "servers": [
      { "address": "10.250.0.59", "zone_affinity": { "name": "eu-de-1" } },
      { "address": "10.250.1.4",  "zone_affinity": { "name": "eu-de-2" } },
      { "address": "10.250.1.4",  "zone_affinity": { "name": "eu-de-3" } }
    ]
  }
}
```

`configuration` has changed from the default to `custom_resolver`, and `servers` lists the resolver's own endpoints, with a per-zone preference. Every instance in the VPC that takes its address by DHCP then gets those resolvers, with no per-VM configuration.

The test VPC has no cluster, so the localnet-CUDN path could not be exercised directly. The DHCP mechanism was run on an ordinary VPC virtual server instance (`bx2-2x8`, Ubuntu 24.04) created on `vm-subnet-1` with no static network configuration. It took its address entirely from VPC DHCP, the same mechanism a localnet VM uses. It is not a KubeVirt VM and has no Multus network. It shows the DHCP and resolver mechanism, not the full cluster-side topology.
<!-- ev: step6-paths-not-reached -->

```
$ resolvectl status
Link 2 (ens3)
Current DNS Server: 172.16.250.5
       DNS Servers: 172.16.250.5 172.16.252.4
```

The resolver's addresses arrived with no configuration on the instance. From there:

```
$ dig +short web-vm-1.vms.vpc-lab.internal @172.16.250.5
172.16.250.4
$ dig +short cloud.ibm.com A @172.16.250.5
23.45.96.147
```

The private zone record resolved, and a public name resolved too: upstream forwarding to `161.26.0.7` and `161.26.0.8` worked.
<!-- ev: dhcp-vsi -->

A localnet VM that took its address by DHCP received both resolver endpoints (`domain_name_servers = 10.250.1.4 10.250.0.59`, 300-second lease) with no change in the guest, and no search domain.
<!-- ev: localnet-dhcp-resolver -->

DHCP did not deliver the search domain. `resolvectl status` showed `DNS Domain:` blank, and `/etc/resolv.conf` read `search .`. An unqualified lookup (`nslookup web-vm-1`, no domain suffix) failed with `SERVFAIL` until the search domain was set by hand (`resolvectl domain ens3 vms.vpc-lab.internal`), after which it resolved. VPC DHCP hands out the nameserver addresses automatically. It does not hand out a search domain. If your localnet VM's DHCP client behaves the same way, unqualified names will not resolve until you set the search domain yourself. The cloud-init blocks in the cloud-init section do this. "Nothing to configure" is true for fully qualified names only, unless you have confirmed that your own image's DHCP client picks up a search domain.

A localnet VM sits on a VPC subnet and can take DHCP from it. [33 -- Assign a ROVS VM an IP from VPC DHCP with a matching MAC](33-vm-with-dhcp-and-mac.md) sets this up by matching the VM's MAC address to its VNI's. With that pattern, private DNS works across the estate for fully qualified names as soon as the resolver is enabled.

If you configure a static address inside the guest instead, the pattern in [31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md), you must set the resolvers yourself, because you have opted out of the mechanism that would deliver them:

```yaml
bootcmd:
- nmcli connection modify eth0-static ipv4.dns "10.243.0.4,10.243.128.62"
- nmcli connection modify eth0-static ipv4.dns-search "vms.example.internal"
```

### Where 161.26.0.7 and 161.26.0.8 fit

Those addresses are the DNS Services private resolvers, and they are what [31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md) configures. Once your VPC is a permitted network on a private zone, they resolve your private zone as well as public names. IBM meters queries to them as private-zone queries ([FAQ](https://cloud.ibm.com/docs/dns-svcs?topic=dns-svcs-frequently-asked-questions)). The public resolvers `161.26.0.10` and `161.26.0.11`, which a VPC uses when it has no DNS Services, do not know your private zone. A localnet VM can use `.7` and `.8`.

They cannot apply your forwarding rules, so a VM that must resolve `corp.example.com` still needs the custom resolver: a Layer 2 VM behind a router pod that was pointed at `161.26.0.7` resolved the private zone and `cloud.ibm.com`, and got an empty answer with status `NOERROR` for `dc01.corp.example.com`, which the custom resolver answered.
<!-- ev: l2-default-resolvers --> On the ROVS cluster tested, the custom resolver's default forwarding rule sent everything unmatched to `161.26.0.7` and `161.26.0.8`, so pointing a VM at the resolver lost nothing.

### Layer 2 VMs: static, and check the route

A Layer 2 CUDN has no DHCP and no relationship with any VPC subnet. Two things have to be true:

1. The guest is configured with the resolver addresses, statically or through cloud-init.
2. The guest can route to them. The resolver endpoints are on VPC subnets. A VM on `192.168.100.0/24` inside the OVN overlay reaches them only through the router pod, the pattern in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md), and only if that router has a default route out and the VPC has a route back.

If the second point fails, the DNS configuration looks correct and `dig` times out. The fault is routing, not DNS. Test the path before you test resolution:

```bash
# From inside the VM
dig @10.243.0.4 web-vm-1.vms.example.internal A
```

Do not use `ping` for this test: a Layer 2 VM behind a router pod got 100% loss from `ping` to a resolver endpoint, while `dig` to it answered.
<!-- ev: l2-resolver-path -->

If the `dig` times out, go back to [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md) and [17 -- Add custom VPC routes for Layer 2 networks on ROVS](17-vpc-routing.md). No amount of DNS configuration fixes it.

## cloud-init by distribution

For a guest that runs `systemd-resolved`. A CentOS Stream 9 guest from the OS image catalogue does not: its `systemd-resolved` unit and `resolvectl` were absent, and NetworkManager wrote `/etc/resolv.conf`. Use the `nmcli` commands from Step 7 there.
<!-- ev: centos-no-resolved -->

```yaml
#cloud-config
write_files:
  - path: /etc/systemd/resolved.conf.d/ibm-custom-resolver.conf
    content: |
      [Resolve]
      DNS=10.243.0.4 10.243.128.62
      Domains=vms.example.internal
      FallbackDNS=161.26.0.7 161.26.0.8
    permissions: "0644"

runcmd:
  - systemctl restart systemd-resolved
```

Check the search domain character by character. A duplicated word, such as `Domains=vms.example.example.internal`, reads as a typo you skim past. The effect is that unqualified names never resolve while fully qualified ones do, which is a confusing failure to debug.

The other distributions' own mechanisms differ. Confirm with `resolvectl status` after boot rather than assuming.

## Step 7: Create a complete VM with DNS

This manifest is IBM's documented pattern for combining a localnet VM with the DNS configuration from Steps 5 and 6.

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: web-vm-1
  namespace: my-vms
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: web-vm-1-rootdisk
    spec:
      sourceRef:
        kind: DataSource
        name: centos-stream9
        namespace: openshift-virtualization-os-images
      storage:
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
        resources:
          requests:
            storage: 30Gi
  template:
    spec:
      domain:
        cpu:
          cores: 2
          sockets: 1
          threads: 1
        memory:
          guest: 4Gi
        devices:
          disks:
          - name: rootdisk
            disk:
              bus: virtio
          - name: cloudinitdisk
            disk:
              bus: virtio
          interfaces:
          - name: localnet-net
            bridge: {}
            model: virtio
          rng: {}
      networks:
      - name: localnet-net
        multus:
          networkName: my-vms/my-localnet-cudn
      volumes:
      - name: rootdisk
        dataVolume:
          name: web-vm-1-rootdisk
      - name: cloudinitdisk
        cloudInitNoCloud:
          userData: |
            #cloud-config
            hostname: web-vm-1
            fqdn: web-vm-1.vms.example.internal
            bootcmd:
            - nmcli -g NAME connection show | grep -qx eth0-static || nmcli connection add type ethernet con-name eth0-static ifname eth0
            - nmcli connection modify eth0-static ipv4.addresses 192.168.199.4/24
            - nmcli connection modify eth0-static ipv4.gateway 192.168.199.1
            - nmcli connection modify eth0-static ipv4.method manual
            - nmcli connection modify eth0-static ipv4.dns "10.243.0.4,10.243.128.62"
            - nmcli connection modify eth0-static ipv4.dns-search "vms.example.internal"
            - nmcli connection up eth0-static
```

Four things in the manifest are worth calling out, because a widely circulated version of it gets each of them wrong.

| Setting | Why it matters |
|---|---|
| **`runStrategy: Always`** | `running: true` still works but the API returns `Warning: spec.running is deprecated, please use spec.runStrategy instead`. |
| **`dataVolumeTemplates` present** | A `volumes` entry referencing `dataVolume: name: web-vm-1-dv` with no template and no such DataVolume is **accepted by the API** and then never starts, because the disk does not exist. The failure appears at runtime, not at `oc apply`, which is what makes it confusing. |
| **`storageClassName` named explicitly** | A plain PVC that omits it lands on the **cluster** default, `ocs-storagecluster-ceph-rbd`. (A DataVolume resolves to the **virt** default instead, via `storageclass.kubevirt.io/is-default-virt-class`.) Name it and be certain: it sets no `mapOptions: krbd:rxbounce` and IBM has not validated it for virtual machine workloads. It is **not** `ReadWriteOnce`: volumes on it are provisioned `ReadWriteMany`/`Block` like any other, so access mode will not identify an affected VM. Audit by storage class name, or on the metric `kubevirt_ssp_vm_rbd_block_volume_without_rxbounce`. See [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md). |
| **`networkName: my-vms/my-localnet-cudn`** | The `<namespace>/<name>` form names the NetworkAttachmentDefinition explicitly. A bare name resolves only within the VM's own namespace. That works for a CUDN, because the CUDN controller creates a NAD of that name in every namespace it selects, so you will see both forms in the wild. Use the qualified form anyway: it is unambiguous, it survives a VM being moved to another namespace, and it fails loudly rather than silently attaching to a different network that happens to share a name. |

Table: Settings in the manifest and why each matters

Setting `hostname` and `fqdn` in cloud-init makes the guest agree with DNS about its own name. This matters for anything that calls `hostname -f`, registers itself with a service registry, or presents a TLS certificate.

The manifest was applied verbatim to a ROVS cluster, with only `metadata.namespace` changed to a scratch namespace. It was accepted, and its storage half provisioned: the DataVolume smart-cloned from the `centos-stream9` DataSource, and the PVC bound at 30Gi, RWX, on `ocs-storagecluster-ceph-rbd-virtualization`, in about twenty seconds.

The VM did not start without the NAD, and it said so. With no `my-vms/my-localnet-cudn` present, no `virt-launcher` pod was created and the VMI stayed `Pending` with:

```
Synchronized=False  FailedCreate  failed to render launch manifest:
                                  failed to locate network attachment definition my-vms/my-localnet-cudn
```

The qualified `<namespace>/<name>` form was resolved literally: the VM ran in a different namespace and still looked in `my-vms`. It failed loudly, naming the NAD, rather than silently attaching elsewhere. Build the CUDN from [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md) first.
<!-- ev: step7-applied -->

The manifest was also applied on a cluster with a localnet network, with the namespace, the network name, the address `10.250.1.30` and a `macAddress` set to the MAC of the VM's VNI. The VM was `Running` 21 seconds after the apply. Inside the guest, `hostname -f` returned `step7-vm.vms.example.internal`, `/etc/resolv.conf` listed the `search` domain and both resolver endpoints, and the resolver answered the A record created for the VM.
<!-- ev: step7-run -->

!!! warning "A clean server dry-run does not mean a VM will start"
    On the same cluster, the same manifest was submitted three more times with exactly one reference broken each time: a non-existent NetworkAttachmentDefinition, a non-existent storage class, and a non-existent DataSource. All three returned `created (server dry run)`, identically to the correct manifest.
    <!-- ev: dry-run-blind -->

    Controllers check that a NAD, a StorageClass or a DataSource exists after admission, so a dry-run never sees it. `oc create --dry-run=server` is strong evidence about schema, pruning and admission webhooks, which is what this series uses it for elsewhere. It is no evidence that the referenced objects are there.

## Step 8: Forward to on-premises DNS

VMs frequently need to resolve your names, such as `dc01.corp.example.com`, and not just their own. Add a zone forwarding rule to the custom resolver:

```bash
ibmcloud dns custom-resolver-forwarding-rule-create $resolver_id \
  -i $dns_instance \
  --type zone \
  --match "corp.example.com" \
  --dns-svcs "10.0.0.53,10.0.1.53" \
  --description "Forward corp queries to on-premises AD DNS"
```

Anything ending in `corp.example.com` then goes to your domain controllers. Everything else is handled locally or forwarded upstream.

Inspect what the resolver is doing:

```bash
ibmcloud dns custom-resolver-forwarding-rules $resolver_id -i $dns_instance
```

A working hybrid resolver has the default catch-all plus one rule per on-premises domain:

```
Description               Type      Match                      Forward To
default forwarding rule   default   *                          161.26.0.7, 161.26.0.8
Corp AD                   zone      corp.example.com           10.0.0.53, 10.0.1.53
```

`custom-resolver-forwarding-rule-create` was run with the flags in the forwarding-rule command against the test resolver, `vpc-lab-resolver`. Afterwards `custom-resolver-forwarding-rules` listed exactly two rows: the default catch-all created automatically with the resolver, and the `corp.example.com` rule just added:

```
$ ibmcloud dns custom-resolver-forwarding-rules $resolver_id -i vpc-lab-dns
Description                                  Type      Match              Forward To
Forward corp queries to on-premises AD DNS   zone      corp.example.com   10.0.0.53, 10.0.1.53
default forwarding rule                      default   *                  161.26.0.7, 161.26.0.8
```

That confirms the command syntax. It also confirms that the resolver's own default rule forwards everything unmatched to `161.26.0.7` and `161.26.0.8`, as stated in Step 6. It does not confirm that forwarding works: `10.0.0.53` and `10.0.1.53` are example addresses, not real servers reachable from the test VPC. That VPC has no on-premises DNS server and no Transit Gateway or Direct Link path to one. Forwarding was therefore measured on another VPC.
<!-- ev: forwarding-syntax -->

In that measurement, on a ROVS cluster, a pod held a VPC address (`10.250.1.20`, through a virtual network interface on a VLAN) and ran `dnsmasq` answering `ad.corp.test` with `192.0.2.77`. A custom resolver in the same VPC, on one subnet and the `essential` profile, got the endpoint `10.250.1.4`. The rule was `--type zone --match corp.test --dns-svcs 10.250.1.20`. Then `dig @10.250.1.4 ad.corp.test` from the pod returned `192.0.2.77`. A capture on the server showed the query arrive from `10.250.1.4`, the resolver, and not from the client. A name that matched no rule (`ibm.com`) was answered by the resolver's default path. The resolver and everything else were deleted afterwards.
<!-- ev: forwarding-same-vpc -->

The same forwarding was run across a Transit Gateway. The resolver sat in one VPC (endpoint `10.250.1.5`). A `local` Transit Gateway connected it to a second VPC, where an instance (`10.243.0.4`) ran `dnsmasq` answering `ad.corp.test` with `192.0.2.77`. The rule was `--type zone --match corp.test --dns-svcs 10.243.0.4`. From an instance in the resolver's VPC, `dig @10.250.1.5 ad.corp.test` returned `192.0.2.77` with the `aa` flag set, and a name that matched no rule (`ibm.com`) was answered by the default path. The first query, sent within about a minute of creating the rule, returned nothing; the same query a minute later succeeded.
<!-- ev: forwarding-over-tgw -->

The rule also needs a path in the security group of the forwarding target. With a target VM whose security group allowed no port 53, the resolver returned `SERVFAIL` for the forwarded name for more than two minutes and the target logged no query from the resolver. After the security group allowed inbound UDP and TCP port 53 from the resolver's subnet, the first query returned the address with the `aa` flag, and the target's log showed the query arriving from the resolver endpoint.
<!-- ev: forwarding-sg-port53 -->

This page shows no forwarding across a Direct Link, which is what the `10.0.0.53` example describes. That needs a network with a real DNS server on the other side. Forwarding works only if the resolver can reach those servers, which means a Transit Gateway or Direct Link path is already up. See [18 -- Reach ROVS VMs over Transit Gateway and Direct Link](18-transit-gateway-and-direct-link.md).

### The other direction

For on-premises clients to resolve VM names, you configure the forwarding on their side, pointing at the resolver endpoint addresses. There are two options:

- **Conditional forwarder.** Your DNS server forwards `vms.example.internal` straight to the resolver IPs. No delegation record is needed. [18 -- Reach ROVS VMs over Transit Gateway and Direct Link](18-transit-gateway-and-direct-link.md) has the Windows and BIND configuration.
- **Sub-zone delegation.** Your DNS server stays authoritative for `example.internal` and carries an `NS` record delegating `vms.example.internal` to the resolver. This is cleaner if you already run a delegated-zone structure, and has more moving parts if you do not.

## Verification

### From inside the VM

```bash
# Forward
nslookup web-vm-1.vms.example.internal
```

```
Server:         10.243.0.4
Address:        10.243.0.4#53

Name:    web-vm-1.vms.example.internal
Address: 192.168.199.4
```

```bash
# Unqualified -- proves the search domain is right
nslookup web-vm-1

# Reverse
dig @10.243.0.4 -x 192.168.199.4

# Public names -- proves forwarding upstream works
dig @10.243.0.4 cloud.ibm.com A

# On-premises names -- proves the zone forwarding rule works
dig @10.243.0.4 dc01.corp.example.com A
```

Run all four. They fail independently and for different reasons, and knowing which one broke tells you where to look.

In the Step 7 VM, `getent hosts` returned the right answer for the fully qualified name, the unqualified name, the reverse lookup of `10.250.1.10`, `cloud.ibm.com` and a name served through a forwarding rule. In a localnet VM that took its address from DHCP, the unqualified `nslookup` returned `NXDOMAIN` until the search domain was set by hand, and then returned the address.
<!-- ev: verification-in-vm -->

```bash
resolvectl status
```

On a guest without `systemd-resolved`, read the same facts from `/etc/resolv.conf`: its `search` and `nameserver` lines.

```
Current DNS Server: 10.243.0.4
       DNS Servers: 10.243.0.4 10.243.128.62
        DNS Domain: vms.example.internal
```

### From outside the VM

```bash
# Is the resolver healthy?
ibmcloud dns custom-resolver $resolver_id -i $dns_instance --output json | \
  jq '{name, enabled, health}'

# Is the VPC actually using it?
ibmcloud is vpc $vpc_name --output json | jq '.dns.resolver.configuration'
```

```
$ ibmcloud dns custom-resolver $resolver_id -i vpc-lab-dns --output json | jq '{name, enabled, health}'
{ "name": "vpc-lab-resolver", "enabled": true, "health": "HEALTHY" }
$ ibmcloud is vpc vpc-lab --output json | jq '.dns.resolver.configuration'
"custom_resolver"
```

Expect `"enabled": true`, `"health": "HEALTHY"`, and `"custom_resolver"`. Both checks were run live, and both matched.

## What IBM says about zone names and limits

IBM's DNS Services FAQ says: *"In general, yes, you can use any name for the zone."* and that a private zone can have the same name as a public zone. The advice on this page to use a name you control is this page's own, not IBM's. IBM's limits for DNS Services are 10 zones per instance, 3,500 records per zone, 10 permitted networks per zone and 1,000 queries per second per availability zone ([IBM: About DNS Services](https://cloud.ibm.com/docs/dns-svcs?topic=dns-svcs-about-dns-services)). IBM also says to keep Auto-release enabled on the resolver's reserved IPs: *"Disabling Auto-release can disrupt DNS Services recovery operations."* ([IBM: Working with custom resolvers](https://cloud.ibm.com/docs/dns-svcs?topic=dns-svcs-custom-resolver)).
<!-- ev: dns-limits-ibm -->

## Common pitfalls

### The zone has no permitted network

This produces no error: the name is answered by public DNS, as described in Private zones, and why there is no public option, so it can look like a missing record.

```bash
ibmcloud dns permitted-networks $zone_id -i $dns_instance
```

### The resolver was never enabled

A resolver reporting `enabled: false` answers nothing, and nothing else in the chain reports an error.

```bash
ibmcloud dns custom-resolver $resolver_id -i $dns_instance --output json | jq '.enabled'
```

### The VM is still pointing at 161.26.0.7

It resolves public names, which is why this hides. It never resolves your private zone. Check `resolvectl status` inside the guest, not the manifest.

### A Layer 2 VM cannot reach the resolver at all

This is not a DNS problem. `ping` the resolver address first. If that fails, the router pod or the VPC route is the fault. See Step 6.

### Records exist but unqualified names do not resolve

The search domain is wrong or missing. This is the `vms.example.example.internal` class of typo: fully qualified names resolve and short names do not. It also happens on a clean setup. VPC DHCP delivers the resolver's nameserver addresses automatically but not a search domain, as Step 6 shows. Set the search domain explicitly (cloud-init, `nmcli`, or `resolvectl domain`) rather than assuming DHCP handles it.

### The PTR record cannot be created

First check that the A record exists and that `--name` is the whole IP address, as Step 4 shows. A `--name` that is a final octet or an `in-addr.arpa` label fails with `"name" must validate one and only one schema (oneOf)`.

## Where these come from

The limits, the private-only statement, the plans and the resolver addresses come from two IBM pages:

- [About DNS Services](https://cloud.ibm.com/docs/dns-svcs?topic=dns-svcs-about-dns-services)
- [DNS Services FAQ](https://cloud.ibm.com/docs/dns-svcs?topic=dns-svcs-frequently-asked-questions)

## Next steps

- [18 -- Reach ROVS VMs over Transit Gateway and Direct Link](18-transit-gateway-and-direct-link.md): the network path that makes hybrid DNS forwarding possible in both directions.
- [33 -- Assign a ROVS VM an IP from VPC DHCP with a matching MAC](33-vm-with-dhcp-and-mac.md): the DHCP pattern that delivers the resolver addresses to localnet VMs with no per-VM configuration.
- [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md): the full cloud-init reference, including Windows.
- [31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md): creating the VM whose address you register here.
