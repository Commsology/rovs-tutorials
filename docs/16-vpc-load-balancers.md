# Distribute traffic to ROVS VMs with a VPC load balancer
<!-- evidence: executed cluster=ch16-lb-lab-vpc date=2026-09-14 -->
<!-- style: v1 -->

Create an IBM Cloud VPC application or network load balancer with the CLI to spread traffic across VMs on a ROVS cluster, and check that traffic arrives.

VPC load balancers sit at the VPC networking layer. They route traffic to VMs through the VMs' VNI reserved IPs.

The application load balancer steps and the teardown use two plain VPC instances as stand-ins for VMs.
<!-- ev: test-scope-lab-alb -->

A fenced block of raw text with no command in it, like the round-robin capture under Step 6, is real output from that run, with the account ID and the cluster's load balancer name trimmed.

![Diagram: two ways a VPC load balancer reaches a VM. On the pod network a load balancer, node port and launcher pod lead to the VM. In the VNI-per-VM pattern a listener and pool send traffic to the VMs' reserved IPs.](images/16/lb-paths.drawio.svg)

[Download the diagram](images/16/lb-paths.drawio.svg) to edit it in draw.io.

The diagram shows two paths from the internet to a VM. On the pod network, with no VNI and no CUDN, a Service of type `LoadBalancer` makes the cloud provider create a public VPC application load balancer. Traffic goes from the load balancer to a node port, to the `virt-launcher` pod, to the VM. In the VNI-per-VM pattern, the application load balancer `web-vm-alb` has an HTTP listener on port 80. The listener sends traffic to the pool `web-pool`, which uses round robin and an HTTP health check on `/` at port 80. The pool has two members on port 80, the reserved IPs `172.16.250.10` and `172.16.250.11`.

## Terms used in this tutorial

- **ALB** (application load balancer): a VPC load balancer that works at layer 7 (HTTP and HTTPS).
- **NLB** (network load balancer): a VPC load balancer that works at layer 4 (TCP and UDP).
- **Pool**: the group of backend targets a load balancer sends traffic to. Each target in it is a **pool member**.
- **Listener**: the frontend port and protocol that a load balancer accepts traffic on.
- **Health check**: the probe a load balancer sends to each pool member to decide whether to send it traffic.
- **VNI** (virtual network interface): a VPC network interface that holds an address on a subnet and its security groups. [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md) covers it.
- **Reserved IP**: an address held on a VPC subnet. [13 -- Reserve private IPs and floating IPs for ROVS VMs](13-reserved-and-floating-ips.md) covers it.
- **UDN / CUDN** (user-defined network, cluster user-defined network): a network the cluster defines for VMs and pods. A **localnet** CUDN connects VMs to a VPC subnet.
- **NAD** (network attachment definition): the object that attaches a secondary network to a pod or VM.
- **DSR** (Direct Server Return): a mode in which the backend replies to the client directly.
- **CNAME**: a DNS record that points one name at another name.
- **FQDN** (fully qualified domain name) and **VIP** (virtual IP address): the full DNS name of a load balancer, and its single front-end address.
- **TLS termination**: decrypting HTTPS traffic at the load balancer.
- **CRN** (cloud resource name): the identifier IBM Cloud gives to a resource, such as a certificate.

## Prerequisites

- IBM Cloud CLI with the `is` (VPC infrastructure) plugin installed.
- An existing VPC with subnets.
- VMs running on ROVS with VNI/VLAN attachments and reserved IPs (see Tutorials [13](13-reserved-and-floating-ips.md) and [14](14-vni-and-vlan-attachments.md)).

## Decide whether you need a VNI at all

Exposing a VM through a VPC load balancer does not require a user-defined network or a localnet VNI attachment. The load balancer reaches the VM through the cluster's own service networking.

A VM was created with the pod network only (`networks: [{"name":"default","pod":{}}]`, with no CUDN, no NAD and no VNI). A plain `Service` of type `LoadBalancer` selected it. The cloud provider created a public VPC application load balancer, and a request from the public internet returned:

```
$ curl http://<service-hostname>.lb.appdomain.cloud/index.html
probe-web-vm-alive
```

The guest wrote that string with cloud-init and served it from a process in the guest. The path was therefore load balancer, node port, launcher pod, VM.
<!-- ev: no-udn-needed -->

The load balancer answered traffic while it still reported `provisioning_status: create_pending`. Do not use that field as a readiness signal.

If your requirement is simply "make this VM reachable from outside", this path needs no localnet CUDN, no reserved IPs and no VNI per VM.

The VNI-per-VM pattern in the rest of this tutorial is for a VM that needs a **specific VPC IP address** on a **specific subnet**. An example is a migrated workload that must keep its place in an existing address plan.

## Compare with VMware

VPC load balancers serve the same purpose as NSX load balancers or external load balancers in a VMware environment. They distribute incoming traffic across a pool of backend VMs based on health checks and a load balancing algorithm. The table is an approximate mapping for orientation, not an IBM statement.

| VMware concept | VPC equivalent |
|---|---|
| NSX Load Balancer | VPC Application or Network Load Balancer |
| Virtual Server (VIP) | Load balancer listener |
| Pool / Pool Members | Backend pool / pool members |
| Health Monitor | Health check |

Table: Approximate mapping from VMware load balancing to VPC load balancers

## Choose a load balancer type

IBM Cloud VPC provides two types of load balancers.

An **application load balancer**:

- Operates at L7 (HTTP/HTTPS).
- Supports host-based and path-based routing.
- Terminates SSL/TLS at the load balancer.
- Is deployed with appliances in each subnet you give it. IBM: *"To make sure that High Availability (HA) works with your ALB, attach three subnets from different zones to the ALB and deploy appliances across these zones."* The same page says you can select two subnets in different zones, and this page's example uses two ([IBM: About application load balancers](https://cloud.ibm.com/docs/vpc?topic=vpc-load-balancers-about)).
- Is identified by a hostname (DNS CNAME), not a static IP.
- Suits web applications, APIs and microservices.

A **network load balancer**:

- Operates at L4 (TCP/UDP).
- Has lower latency than an application load balancer.
- Is assigned a single, highly available static VIP that you can use directly, instead of going through the fully qualified domain name it is also given. The FQDN still exists.
- Supports Direct Server Return (DSR) when it is **public**. Application load balancers do not. Both points are from [Comparison of VPC load balancers](https://cloud.ibm.com/docs/vpc?topic=vpc-nlb-vs-elb).
- Suits databases, non-HTTP protocols and low-latency requirements.

## Create an application load balancer

### Step 1: Create the load balancer

```bash
vpc_name="my-vpc"
lb_name="web-vm-alb"
subnet_1="vm-subnet-z1"
subnet_2="vm-subnet-z2"

ibmcloud is load-balancer-create $lb_name public \
  --subnet $subnet_1 \
  --subnet $subnet_2 \
  --family application
```

The `public` flag makes this an internet-facing load balancer. Use `private` for internal-only load balancing.

The load balancer takes a few minutes to provision. Check its status:

```bash
ibmcloud is load-balancer $lb_name
```

Wait until the `Provisioning Status` is `active` before proceeding.

From issuing `load-balancer-create` to `Provisioning Status: active`, polling every 10-15 seconds, the load balancer took 3 minutes 48 seconds (228 seconds). Budget several minutes, not several seconds. Do not assume it has failed.
<!-- ev: provisioning-time-status -->

### Step 2: Create a backend pool

```bash
ibmcloud is load-balancer-pool-create web-pool $lb_name round_robin http 5 2 2 http \
  --health-monitor-url "/" \
  --health-monitor-port 80
```

The pool has these settings:

- **Algorithm:** round_robin. Also available: weighted_round_robin and least_connections.
- **Health check:** HTTP GET on `/` port 80, every 5 seconds, 2 retries, 2-second timeout.
- The delay must be greater than the timeout, or the API rejects it. A delay of 2 with a timeout of 2 was rejected with `health_monitor_timeout_delay_conflict`.
<!-- ev: health-delay-timeout -->

`HEALTH_DELAY`, `HEALTH_RETRIES`, `HEALTH_TIMEOUT` and `HEALTH_TYPE` are **positional arguments**, in that order, after the protocol. There is no `--health-delay`, `--health-retries`, `--health-timeout` or `--health-path` on this subcommand. It takes only `--health-monitor-url` and `--health-monitor-port`. In contrast, `load-balancer-pool-update` does take `--health-delay`, `--health-timeout` and `--health-max-retries` as flags: create is positional and update is flags. Full signatures are in the [VPC CLI reference](https://cloud.ibm.com/docs/cli?topic=cli-vpc-reference).

### Step 3: Add pool members

Pool members are the VMs that receive traffic. Reference them by their reserved IP addresses. The VMs' security group must admit the health check and the traffic from the load balancer's subnet; see [Allow the load balancer through security groups](#allow-the-load-balancer-through-security-groups).

```bash
lb_name="web-vm-alb"
pool_name="web-pool"

# Add VM 1 -- arguments are LOAD_BALANCER POOL PORT TARGET, all positional
ibmcloud is load-balancer-pool-member-create $lb_name $pool_name 80 172.16.250.10

# Add VM 2
ibmcloud is load-balancer-pool-member-create $lb_name $pool_name 80 172.16.250.11
```

There is no `--address` or `--port` flag here either. The port and the target are positional.

Running these two commands back to back fails on the second one. Each change puts the load balancer into `update_pending`, and the API rejects a second update with `load_balancer_update_conflict` until the load balancer returns to `active`. The second `load-balancer-pool-member-create` in Step 3 failed with exactly that error when it ran immediately after the first. Poll between commands:

```bash
while [ "$(ibmcloud is load-balancer $lb_name --output json | jq -r .provisioning_status)" != "active" ]; do
  sleep 10
done
```

The same wait applies to every later change: pool create, member create, listener create, and every delete in the teardown section.
<!-- ev: update-conflict -->

### Step 4: Create a listener

The listener defines the frontend port and protocol:

```bash
pool_id=$(ibmcloud is load-balancer-pools $lb_name --output json | jq -r --arg name "$pool_name" '.[] | select(.name==$name) | .id')

ibmcloud is load-balancer-listener-create $lb_name \
  --protocol http \
  --port 80 \
  --default-pool $pool_id
```

The protocol is a **flag**, not a positional argument, unlike the pool commands in Steps 2 and 3.

`--default-pool` needs the pool's ID, not its name. The command's own `--help` shows `--default-pool my-pool` (a name) as a valid example. It was not: passing the pool name failed with `pool_not_found`, `Error target name: pool.id`. Resolving the pool's ID first, as the block in this step does, worked.
<!-- ev: default-pool-id -->

For HTTPS with TLS termination:

```bash
cert_crn="crn:v1:bluemix:public:cloudcerts:us-south:..."

ibmcloud is load-balancer-listener-create $lb_name \
  --protocol https \
  --port 443 \
  --default-pool $pool_id \
  --certificate-instance-crn $cert_crn
```

The certificate flag is `--certificate-instance-crn`, not `--certificate-instance`.

### Step 5: Get the load balancer hostname

```bash
ibmcloud is load-balancer $lb_name --output json | jq -r '.hostname'
```

The ALB returns a hostname like `a1b2c3d4-us-south.lb.appdomain.cloud`. Create a DNS CNAME record pointing your domain to this hostname.

### Step 6: Confirm traffic reaches the members

`Provisioning Status: active` and member `Health: ok` mean the load balancer is ready and the health check is passing. Neither proves traffic is reaching the pool members. Confirm that separately:

```bash
for i in $(seq 1 10); do curl -s "http://$(ibmcloud is load-balancer $lb_name --output json | jq -r '.hostname')/"; echo; sleep 1; done
```

Each backend served a page identifying itself, and both were reached across 10 requests, round-robin. The pattern was not a strict alternation, but both members received traffic:

```
backend-1
backend-1
backend-2
backend-1
backend-2
backend-1
backend-2
backend-1
backend-2
backend-1
```

The same steps were run with two ROVS VMs as members: CentOS Stream 9 VMs on a localnet CUDN, each with a VNI on a reserved IP in the load balancer's subnet and a web server answering with its host name. Both members reached `Health: ok`, and 10 requests through the load balancer's hostname gave 5 answers from each VM. When one VM's web server was stopped, its member went to `faulted` within 5 seconds and the next 8 requests all went to the other VM. Starting the server again brought the member back to `ok`, and both VMs answered again.
<!-- ev: rovs-vm-members-run -->

A load balancer that reaches `active` with healthy members, but that no one has sent a request through, has not been proven to work. Confirm this before relying on the section [Check that a failed health check stops traffic](#check-that-a-failed-health-check-stops-traffic).

## Check that a failed health check stops traffic

Health checks determine which VMs receive traffic. If a health check fails, the load balancer stops sending traffic to that member.

This was checked only after traffic had reached a healthy member (Step 6). A member that never received traffic looks identical to one correctly removed, so the positive case was proven first. One of the two members was cut off from the health check: its security group was swapped for one with no inbound rules, and the server itself kept running. Its member `Health` changed from `ok` to `faulted` by the next poll, and 8 further requests against the load balancer's hostname all landed on the other member. None reached the faulted one. Restoring its security group brought `Health` back to `ok` by the first poll taken afterwards. No extended wait was needed, but the exact recovery time was not timed precisely.
<!-- ev: health-check-removal -->

The available health check protocols are:

| Protocol | Use case |
|---|---|
| `http` | Web servers: checks a specific URL path |
| `https` | Secure web servers |
| `tcp` | Any TCP service: checks that the port is open |

Table: Health check protocols

Adjust the health check parameters to suit your application:

```bash
ibmcloud is load-balancer-pool-update $lb_name $pool_name \
  --health-delay 10 \
  --health-retries 3 \
  --health-timeout 5
```

## Create a network load balancer

An NLB gives L4 load balancing with a static IP.

A private NLB needs its own dedicated subnet, with no custom routes. IBM states it twice: *"For private load balancers, you must have a dedicated subnet with no custom routes configured for the subnet."* Do **not** put a private NLB on the subnet your VMs' VNIs sit on, and do not put it on a subnet carrying the custom routes from [17 -- Add custom VPC routes for Layer 2 networks on ROVS](17-vpc-routing.md). Give it a subnet of its own. This is why the example below uses `nlb-subnet-z1` rather than the `vm-subnet-1` used elsewhere in this series. Source: [Network load balancers](https://cloud.ibm.com/docs/vpc?topic=vpc-network-load-balancers).

```bash
lb_name="db-vm-nlb"
subnet_name="nlb-subnet-z1"          # dedicated to the NLB, no custom routes

ibmcloud is load-balancer-create $lb_name private \
  --subnet $subnet_name \
  --family network
```

The member type decides whether an NLB suits a ROVS VM. The next section shows what was tried.

### Check the member type before you design around an NLB

IBM's load balancer comparison chart lists the member type for a public or private NLB as **virtual server instances**. It names VNI reserved IPs only for the *Private Path* NLB. A ROVS VM reached by its VNI reserved IP is not a VPC virtual server instance. See [Comparison of VPC load balancers](https://cloud.ibm.com/docs/vpc?topic=vpc-nlb-vs-elb).

The CLI does expose `--target-type reserved_ip --reserved-ip-subnet SUBNET`, and the by-IP pattern is clearly documented for the application load balancer in Step 3.

A private (non-Private-Path) network load balancer reached `active`/`online`, and a VNI was created on a reserved IP in the same subnet. The load balancer rejected a reserved-IP member in all three forms tried:

| Attempt | Result |
|---|---|
| Member `target: {"address": "192.168.199.10"}` | `member_invalid_nlb_target` — *"Network load balancer members must be specified with either id or href or crn."* |
| Member `target: {"id": "<reserved-ip-id>"}` | `member_not_found` — the id is resolved as an **instance** id, not a reserved IP |
| `--target-type reserved_ip --reserved-ip-subnet SUBNET`, the CLI's own documented form | `member_invalid_nlb_target`, identical to the first |

Table: Reserved-IP member attempts against a private NLB

IBM's comparison chart matches: `--target-type reserved_ip` exists in the CLI, but the API rejected it for the network family. It is there for the application family. `member_invalid_nlb_target` is the error that was hit.
<!-- ev: nlb-member-types -->

A VM reached by its VNI reserved IP needs an ALB, as [Step 3](#step-3-add-pool-members) does, or a Private Path NLB, where IBM names reserved IPs. The ALB path in Step 3 is the documented one.

## List load balancer resources

```bash
# List all load balancers
ibmcloud is load-balancers

# List pools
ibmcloud is load-balancer-pools $lb_name

# List pool members
ibmcloud is load-balancer-pool-members $lb_name $pool_name

# List listeners
ibmcloud is load-balancer-listeners $lb_name
```

## Load balance web VMs on localnet CUDNs

A typical pattern for ROVS:

1. Create a VPC subnet for your web tier ([Tutorial 11](11-subnets-and-address-prefixes.md)).
2. Create VNI/VLAN attachments for each web VM on that subnet ([Tutorial 14](14-vni-and-vlan-attachments.md)).
3. Deploy VMs on localnet CUDNs connected to that subnet (Tutorials [23](23-cudn-localnet-networking.md) and [30](30-your-first-vm.md)).
4. Create a VPC ALB with pool members pointing to each VM's reserved IP.
5. Create a DNS record pointing to the ALB hostname.

This gives you a VPC-integrated load balancing solution where the load balancer is aware of VMs at the VPC layer, with health checking and automatic failover.

## Allow the load balancer through security groups

The load balancer needs to reach the pool members on the health check and application ports. The VMs' security groups must allow traffic from the load balancer's subnets:

```bash
# Allow traffic from the LB subnets to the web port
ibmcloud is security-group-rule-add vm-web-sg inbound tcp \
  --port-min 80 --port-max 80 \
  --remote 172.16.250.0/24
```

For public ALBs, the ALB's security group must also allow inbound traffic from the internet on the listener ports.

## Delete load balancer resources

Delete in reverse order: listeners, pool members, pools, then the load balancer.

```bash
# Get IDs for cleanup
ibmcloud is load-balancer-listeners $lb_name --output json | jq -r '.[].id'
ibmcloud is load-balancer-pool-members $lb_name $pool_name --output json | jq -r '.[].id'

# Delete listener
ibmcloud is load-balancer-listener-delete $lb_name $listener_id -f

# Delete pool members
ibmcloud is load-balancer-pool-member-delete $lb_name $pool_name $member_id -f

# Delete pool
ibmcloud is load-balancer-pool-delete $lb_name $pool_name -f

# Delete load balancer
ibmcloud is load-balancer-delete $lb_name -f
```

`-f` is meant to skip the CLI's interactive confirmation prompt, for a scripted teardown. This page did not independently verify the flag, and the exact delete command lines of the run were not recorded.

Remember the `update_pending` wait from Step 3: each delete here must wait for the load balancer to return to `active` (or gone) before the next one, exactly like the creates in Steps 1 to 4. The teardown followed that discipline, with each delete polled back to `active` or gone before the next, and never hit `load_balancer_update_conflict` on a delete.

## Where these come from

- [Comparison of VPC load balancers](https://cloud.ibm.com/docs/vpc?topic=vpc-nlb-vs-elb): DSR, the NLB static VIP, and the member types for each load balancer family.
- [Network load balancers](https://cloud.ibm.com/docs/vpc?topic=vpc-network-load-balancers): the dedicated subnet for a private NLB.
- [VPC CLI reference](https://cloud.ibm.com/docs/cli?topic=cli-vpc-reference): command signatures.

## Limits IBM documents

IBM's VPC quotas page lists, for load balancers: 50 load balancers per region, 10 listeners per load balancer, 10 pools per load balancer, 50 members per pool, and 15 subnets per application load balancer (1 per network load balancer) ([IBM: Quotas and service limits](https://cloud.ibm.com/docs/vpc?topic=vpc-quotas)). IBM's pages do not give the health check values this page uses (delay 5 s, 2 retries, 2 s timeout). Those values were run, not taken from IBM.
<!-- ev: lb-quotas-ibm -->

## Next steps

For routing traffic to VMs on internal Layer 2 CUDNs that are not directly on a VPC subnet, see [VPC Routing](17-vpc-routing.md).
