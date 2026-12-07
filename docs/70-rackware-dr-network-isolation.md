# Isolate a RackWare DR site on IBM Cloud with the RMM
<!-- evidence: executed cluster=none gateway=tgw-de vpc=rovs-dr-vpc date=2026-10-05 note="network design run by this series' RackWare proof of concept (test 51, evidence 42) with VPC servers standing in for the RMM and a target; Parts 1 to 4 and the removal were run. Part 2 step 4, a RackWare failover through the filter, was not run with the lab RMM, which is in the production VPC; it was run once with an RMM in the DR VPC (failover 7 min 02 s)." -->
<!-- style: v1 -->

Hide the DR target subnet from production on an IBM Cloud transit gateway with a prefix filter and security groups, while the RackWare RMM reaches both sides.

![Diagram: a production VPC and a DR VPC on a transit gateway; a prefix filter hides the DR target subnet from production, while the RMM reaches the sources and the targets.](images/70/dr-isolation.drawio.svg)

[Download the diagram](images/70/dr-isolation.drawio.svg) to edit it in draw.io.

The diagram shows the production VPC and the DR VPC on one transit gateway, `tgw-de`, with the filter and the security groups between them. The production VPC holds the source subnet, `192.168.200.0/24`, with `rackware-src`. The DR VPC holds the RMM subnet, `192.168.220.0/24`, with the RMM, and the DR target subnet, `192.168.210.0/24`, with `dr2-tgt`. A prefix filter on the DR VPC's transit gateway connection denies the DR target prefix, `192.168.210.0/24`, so production cannot route to the targets, and the RMM's prefix stays permitted. The RMM reaches the sources through the transit gateway and the targets inside the DR VPC. The RMM's security group allows outbound TCP 22 and 445 to the source subnets and the DR target subnet. The targets' security group, `rackware-dr2-sg`, allows inbound traffic only from the RMM's subnet, on TCP 22, and TCP 445 for Windows, and outbound traffic only to the RMM's subnet and `161.26.0.0/16`. At failover, the filter changes to permit and the targets' security group opens to the application's users.

## Terms used in this tutorial

- **RMM** (RackWare Management Module): the RackWare server that reaches both sides.
- **DR site**: the site whose target machines this tutorial keeps out of reach of production until you fail over.
- **Stand-in**: a VPC server that stood in for the RMM or for a DR target in one run.
- **Hot target**: a target that RackWare writes after every sync, so it is a copy of its source all the time.
- **Prefix filter**: a filter on a transit gateway connection that decides which of the DR VPC's address prefixes the other connections learn.
- **Security group**: a filter on a machine's traffic that applies whatever the routes say.

## Why the DR site must be isolated

RackWare's RMM 7.7 Planning, Deployment and Prerequisites guide, section 4.1:

> The origin/source network must always be isolated from the target network. If they are not isolated, when the target servers are booted into their OS, Active Directory may confuse a source server with a target server which could cause issues in the source network.

The guide says the only path between the two networks is the RMM. The reason is what a target becomes. After RackWare writes a target, the target boots as a copy of its source: the same hostname, the same identity. A Hot target is such a copy all the time, because RackWare writes it after every sync.

Chapter 64 joined the two VPCs on a transit gateway with nothing filtered. That works for replication, and it does not isolate anything. This tutorial adds the isolation. It builds on the DR network from [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md), Part 1.

## What you will build

Table: The three controls

| Control | What it does | Before failover | At failover |
|---|---|---|---|
| A prefix filter on the DR VPC's transit gateway connection | Decides which of the DR VPC's address prefixes the other connections learn | Deny the DR target prefix. The RMM's prefix stays permitted | Change it to permit |
| The targets' security group | Filters each target's traffic, whatever the routes say | In: only from the RMM's subnet, TCP 22, and TCP 445 for Windows. Out: only to the RMM's subnet and IBM's service range | Open it to the application's users |
| The RMM's security group | Lets the RMM reach both sites | Out: to the source subnets and the DR target subnet, TCP 22 and 445 | No change |

There are two layers, on purpose. The prefix filter stops production from routing to the targets. The security group stops a target from opening a connection to production, even though the DR VPC still learns production's routes.

The RMM is in the DR VPC. That is where RackWare's guide places it: *"The RMM generally resides in the target site."* If your RMM is in the production VPC, as it was in chapter 64, the prefix filter also hides the targets from the RMM, and replication stops. Move the RMM, or do not use the prefix filter. Moving the RMM into the other VPC needs a new licence.

In one run, the deny filter removed exactly the DR target prefix from the gateway. The RMM's prefix stayed, and none of the other connections on the gateway changed.
<!-- ev: isolation-run -->

## Before you begin

Table: Prerequisites and how to check each

| Thing | Check |
|---|---|
| The DR network from chapter 64, Part 1: a DR target subnet, its security group, a localnet, a VNI per target | `ibmcloud is subnet <dr target subnet>` |
| The RMM in the DR VPC, on its own subnet with its own address prefix | `ibmcloud is vpc-address-prefixes <dr vpc>` lists two prefixes |
| Both VPCs on one transit gateway | `ibmcloud tg connections <gateway>` |
| The sources' security group admits the RMM's subnet on TCP 22, and 445 for Windows | `ibmcloud is security-group-rules <source sg>` |
| You know every other connection on the gateway, and who owns it | `ibmcloud tg connections <gateway>` |
| Each source routes the RMM's subnet through its VPC card | `ip route get <rmm address>` on the source names the localnet card |
| A way to reach the targets that does not cross the gateway: the RMM, or a jump host in the DR VPC | Hiding the DR prefix hides it from an admin VPN on the same gateway too |

!!! warning "A source with a pod network card can fail to answer the RMM"
    A ROVS VM with a pod network card often has its **default route** on that card, and a route for `10.0.0.0/8` only on its localnet card. In one run, such a source never answered a machine in `192.168.220.0/24` in the DR VPC. Its replies left by the pod card and were lost. Its own traffic to the DR site also left by the pod card, from the worker's address. Add a route for the RMM's subnet through the localnet card, and make it persistent.
    <!-- ev: pod-card-source -->

!!! danger "The transit gateway may be shared"
    A prefix filter changes what **every** other connection on the gateway learns from the DR VPC. On a shared gateway, tell the owners of the other connections first. Filter **only the DR target prefix**. Never change the connection's default from `permit` to `deny`: that hides every prefix in the DR VPC at once, including the RMM's.

## Step 1: Hide the DR Target Subnet

You end with the DR target subnet invisible to production, the RMM still reaching both sides, and the targets unable to open connections into production.

### Values

Set the values the later commands use:

```sh
TGW=<transit gateway name>                 # e.g. tgw-de
DR_VPC=<DR VPC name>                       # e.g. <your-dr-vpc>
DR_TGT_CIDR=<DR target prefix>             # e.g. 192.168.210.0/24
RMM_CIDR=<the RMM's subnet>                # in the DR VPC
SRC_CIDR=<production source subnet>        # e.g. 192.168.200.0/24
TGT_SG=<the targets' security group>       # e.g. rackware-dr2-sg
RMM_SG=<the RMM's security group>
G=$(ibmcloud tg gateways --output json | jq -r --arg n $TGW '.[]|select(.name==$n).id')
C=$(ibmcloud tg connections $G --output json | jq -r --arg n $DR_VPC '.[]|select(.name==$n).id')
echo "$G $C"
```

The output shows two IDs. If `C` is empty, the DR VPC's connection has a different name; list the connections and set it by hand.

### Step 1: Record the routes before you change anything

```sh
ibmcloud tg route-report-create $G
ibmcloud tg route-reports $G          # wait until the newest is 'complete'
ibmcloud tg route-report $G <report id> --output json > routes-before.json
jq -r '.connections[] | "\(.name): \([.routes[]?.prefix] | sort | join(" "))"' routes-before.json
```

The DR VPC's connection lists both `$DR_TGT_CIDR` and `$RMM_CIDR`. Keep this file. It is how you prove later that only one prefix went.

In one run, a route report took about a minute to complete, and the prefixes were at `.connections[].routes[].prefix`.
<!-- ev: isolation-run -->

### Step 2: Check the connection's default is still `permit`

```sh
ibmcloud tg connection $G $C --output json | jq -r '.prefix_filters_default'
ibmcloud tg prefix-filters $G $C
```

The first command prints `permit`, and the second lists no filters. If filters exist, read them before you add one: they apply in order.

### Step 3: Deny the DR target prefix

```sh
ibmcloud tg prefix-filter-create $G $C --prefix $DR_TGT_CIDR --action deny
ibmcloud tg prefix-filters $G $C
```

Write down the filter ID. You change it at failover.

Do not trust the command's return. In one run, production lost the route between 36 and 53 seconds after the filter was created. Wait until Step 2, step 2 shows `blocked`.
<!-- ev: isolation-run -->

### Step 4: Restrict the targets' security group

Inbound, from the RMM only:

```sh
ibmcloud is security-group-rule-add $TGT_SG inbound tcp --port-min 22  --port-max 22  --remote $RMM_CIDR --name ssh-from-rmm
ibmcloud is security-group-rule-add $TGT_SG inbound tcp --port-min 445 --port-max 445 --remote $RMM_CIDR --name smb-from-rmm   # Windows targets
```

Outbound, to the RMM and IBM's service range only. `161.26.0.0/16` carries the VPC's DNS resolvers and IBM's package mirrors:

```sh
ibmcloud is security-group-rule-add $TGT_SG outbound any --remote $RMM_CIDR     --name to-rmm
ibmcloud is security-group-rule-add $TGT_SG outbound any --remote 161.26.0.0/16 --name to-ibm-services
```

Then remove every other rule on `$TGT_SG`, in particular any `outbound any` to `0.0.0.0/0` and any inbound rule from your VPN:

```sh
ibmcloud is security-group-rules $TGT_SG
ibmcloud is security-group-rule-delete $TGT_SG <rule id>
```

With only these rules, the stand-in target still resolved names through the VPC's resolvers `161.26.0.7` and `161.26.0.8`, and `dnf` reached IBM's Rocky Linux mirrors. It could not reach the internet.
<!-- ev: isolation-run -->

With RMM 7.7.4.19 in the DR VPC, a failover and failback of `rackware-src` through the hidden DR subnet onto a Linux target with this security shape (inbound TCP 22 and 445 from the RMM's subnet, outbound only to the RMM's subnet and `161.26.0.0/16`) was run. The failover took 7 min 02 s.
<!-- ev: sg-restriction-failover -->

### Step 5: Let the RMM reach both sides

```sh
ibmcloud is security-group-rule-add $RMM_SG outbound tcp --port-min 22  --port-max 22  --remote $SRC_CIDR    --name ssh-to-sources
ibmcloud is security-group-rule-add $RMM_SG outbound tcp --port-min 445 --port-max 445 --remote $SRC_CIDR    --name smb-to-sources
ibmcloud is security-group-rule-add $RMM_SG outbound tcp --port-min 22  --port-max 22  --remote $DR_TGT_CIDR --name ssh-to-targets
ibmcloud is security-group-rule-add $RMM_SG outbound tcp --port-min 445 --port-max 445 --remote $DR_TGT_CIDR --name smb-to-targets
```

If the RMM's group already allows all outbound traffic, these rules change nothing, and you can skip them.

## Step 2: Prove the Isolation

Run all four checks; each one tests a different layer.

### Step 1: The prefix left the gateway, and only that prefix

```sh
ibmcloud tg route-report-create $G
ibmcloud tg route-report $G <new report id> --output json > routes-after.json
diff <(jq -r '.connections[] | "\(.name): \([.routes[]?.prefix] | sort | join(" "))"' routes-before.json) \
     <(jq -r '.connections[] | "\(.name): \([.routes[]?.prefix] | sort | join(" "))"' routes-after.json)
```

Exactly one difference appears: `$DR_TGT_CIDR` is gone from the DR VPC's connection. If anything else changed, delete the filter (see [Remove it all](#remove-it-all)) and find out why.

In one run, the diff was:

```
< <your-dr-vpc>: 10.251.0.0/22 10.251.4.0/22 10.251.8.0/22 192.168.210.0/24 192.168.220.0/24
> <your-dr-vpc>: 10.251.0.0/22 10.251.4.0/22 10.251.8.0/22 192.168.220.0/24
```
<!-- ev: isolation-run -->

### Step 2: Production cannot reach a target

From a source machine:

```sh
ping -c3 -W2 <target address>
timeout 4 bash -c '</dev/tcp/<target address>/22' && echo REACHABLE || echo blocked
```

The output shows no reply and `blocked`. RHEL guests often have no `nc`; the `bash` form needs nothing installed. In one run the result was `blocked`, and the admin VPN lost the target too.
<!-- ev: isolation-run -->

### Step 3: The RMM reaches both sides

From the RMM:

```sh
ssh root@<source address> hostname
ssh root@<target address> hostname
```

Both names print. With a stand-in RMM in the DR VPC, both were reachable.
<!-- ev: isolation-run -->

### Step 4: RackWare still works

Refresh a source's image and fail it over onto its DR target, as in chapter 64, Part 2, steps 3 to 5. The result is the same as there: `Fld Ovr`, and the recovered machine with the source's identity on its DR address.

In one run, with RMM 7.7.4.19 in the DR VPC, a failover onto the empty target with the prefix filter denying took 7 min 02 s. The hostname, machine ID, marker and 102,117 files matched.
<!-- ev: rmm-failover-hidden-subnet -->

Then, from the recovered machine:

```sh
timeout 4 bash -c '</dev/tcp/<source address>/22' && echo REACHABLE || echo blocked
```

The output shows `blocked`. The copy runs as the source, and cannot reach it. From the stand-in target, the result was `blocked` as soon as the filter applied, even before Step 1, substep 4 restricted its security group, because production has no route back to the DR prefix.
<!-- ev: isolation-run -->

## Step 3: Open the DR Site at Failover

The order matters. If production is only partly down, a source and its copy must not both be reachable.

1. Stop or isolate what is left of production. Shut the sources down, or remove them from their network.
2. Fail over with RackWare, as in chapter 64.
3. Open the route:

    ```sh
    ibmcloud tg prefix-filter-update $G $C <filter id> --action permit
    ```

4. Open the targets' security group to the application's users, for example their subnets or your VPN range, inbound and outbound. In one run, with only inbound opened, the recovered machine still could not reach production.
5. Change DNS so clients find the recovered machines at their DR addresses.

Then run Step 2, substep 1 again: `$DR_TGT_CIDR` is back on the DR VPC's connection.

In one run, production reached the target again between 49 and 55 seconds after the update.
<!-- ev: isolation-run -->
IBM's page does not give a figure.

## Step 4: Close It Again After Failback

After RackWare fails the machines back (chapter 64, Part 2, step 8), the DR targets are copies again. Hide them before production serves users:

```sh
ibmcloud tg prefix-filter-update $G $C <filter id> --action deny
```

Then put the targets' security group back to Step 1, substep 4, and run Step 2 again. In one run, the route went between 62 and 73 seconds after the update.
<!-- ev: isolation-run -->

## If something goes wrong

Table: Symptoms, causes and checks

| You see | It means | Do |
|---|---|---|
| The RMM cannot reach the targets after step 3 | The RMM is not in the DR VPC, or its prefix was caught by the filter | Check the route report: the RMM's prefix must still be on the DR connection |
| More than one prefix vanished in Step 2, substep 1 | The filter is wider than you meant, or the default changed | `ibmcloud tg prefix-filters $G $C`; delete the filter |
| A failover stalls after the target reboots | The target's security group blocks something the rescue environment needs | Add `outbound any` to `$RMM_CIDR` if missing; check the job log on the RMM |

## Remove it all

```sh
ibmcloud tg prefix-filter-delete $G $C <filter id>
ibmcloud is security-group-rule-delete $TGT_SG <each rule added in step 4>
ibmcloud is security-group-rule-delete $RMM_SG <each rule added in step 5>
```

Then run Step 2, substep 1: the diff against `routes-before.json` shows no difference.

## What this tutorial shows

- A deny filter on the DR VPC's connection hid the DR target prefix from every other connection, and only that prefix.
- An RMM in the DR VPC still reached the sources over the gateway and the targets inside the VPC.
- With the filter in place, production could not reach a target, and a target could not reach production.
- Each filter change took effect in about a minute: 36 to 53 s, 49 to 55 s and 62 to 73 s, measured once each.
- A target limited to the RMM and `161.26.0.0/16` kept DNS and IBM's package mirrors.
<!-- ev: isolation-run -->

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

[64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) runs the failovers that this tutorial protects.
