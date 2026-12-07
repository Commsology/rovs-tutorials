# Check and troubleshoot the Layer 2 router pod on ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-10-08 note="Option B: the in-cluster half was first run on rovs-test-cluster (10 September 2026) with no VPC leg. On 8 October 2026 a minimal router pod (a plain Pod, no ConfigMap, RBAC, SCC, PDB or probes) was run on rovs-prod with the VPC leg: VNI, VLAN attachment and VPC route. A Fedora VM behind it reached a second localnet pod and 8.8.8.8, and the VPC-route negative control failed as it should. The full Deployment of Step 3 was not re-run." -->
<!-- style: v1 -->

Check the router pod on ROVS against the measured runs, then update it, fix common faults and remove it. Includes the VPC leg and a VMware comparison.

By the end of this page you have checked the router pod against the measured runs, and you know how to update it, fix common faults and remove it.

![Diagram: a VM on a Layer 2 CUDN pings a pod on the VPC subnet through a router pod whose ext interface is a VNI on VLAN 182, with a VPC route for the return traffic.](images/101/router-vpc-leg.drawio.svg)

[Download the diagram](images/101/router-vpc-leg.drawio.svg) to edit it in draw.io.

The diagram shows the measured run. A VM at `192.168.160.10/24` on a secondary Layer 2 CUDN with `ipam` disabled sends a ping through the router pod, a plain Pod. The router's `int1` is `192.168.160.1/24`. Its `ext` interface is the VNI `10.250.3.10` on VLAN 182, and its `eth0` on the pod network is not used. The ping reaches the target pod at `10.250.3.20` on the VPC subnet `10.250.3.0/24` in `eu-de-3`, on another worker with its own VNI. The VPC route `192.168.160.0/24` with the next hop `10.250.3.10` brings the return traffic to the router. In a separate run with no VNI attached on the VLAN, a pod on the same worker answered, and a pod on another worker did not, nor did the gateway `192.168.199.1`.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **CUDN** (ClusterUserDefinedNetwork): a network that the cluster defines. This page uses Layer 2, localnet, primary and secondary CUDNs.
- **Layer 2 CUDN**: an isolated overlay. It exists entirely within OVN, with no physical network mapping and no VPC subnet association.
- **Localnet CUDN**: a CUDN that is mapped directly to a VPC subnet.
- **UDN** (User Defined Network): the namespace-level counterpart of a CUDN, named in IBM's page titles that this page cites.
- **VNI** (virtual network interface): the VPC resource that Step 2 creates and attaches to the cluster on a VLAN, so the VPC knows about the router's traffic.
- **SCC** (SecurityContextConstraints): an OpenShift security policy. The router's SCC grants `NET_ADMIN`, `NET_RAW` and `SYS_MODULE`.
- **PDB** (PodDisruptionBudget): a policy that keeps at least one router pod available during cluster maintenance.
- **Multus**: the component that attaches secondary networks to a pod, as named in the `k8s.v1.cni.cncf.io/networks` annotation.
- **NAD** (NetworkAttachmentDefinition): the object behind a CUDN in a namespace, listed with `oc get net-attach-def`.
- **IPAM** (IP address management): the assignment of an address to an interface. With `ipam.mode: Disabled`, nothing assigns one.

Steps 1 to 5 and the Deployment they build are on [100 -- Build a router pod to connect Layer 2 VMs on ROVS](100-layer2-router-pod-build.md). The Step numbers on this page are the steps there.

Names in the captured output on this page are replaced with example names (`team-alpha-*`). Only the names changed. Every other value is as captured.

## What actually happens when you run this (measured) {#what-actually-happens-when-you-run-this-measured}

Everything in [Step 3](100-layer2-router-pod-build.md#step-3-deploy-the-router-pod) was applied verbatim to a ROVS cluster, with only the names and addresses changed:
<!-- ev: router-build-no-vni -->

| Chapter variable | Value used |
|---|---|
| `rtr_name` / `rtr_namespace` | `scratch-w3c-rtr` / `scratch-w3c-net` |
| `cudn_int1` (Layer 2 secondary) | `scratch-w3c-l2`, `ipam.mode: Disabled` |
| `cudn_ext` (localnet) | `scratch-w3c-ln`, VLAN 360, `physicalNetworkName: vpc-vlans` |
| `int1_if_cidr` / `int1_cidr` | `192.168.160.1/24` / `192.168.160.0/24` |
| `ext_if_cidr` / `gw_ip` | `192.168.199.250/24` / `192.168.199.1` |

Table: Values used without a VNI

[Step 2](100-layer2-router-pod-build.md#step-2-create-ibm-cloud-resources) was deliberately skipped: no VNI was created and no VPC route was added. The VPC leg of the pattern is therefore not covered by this measurement. Everything inside the cluster is.

!!! danger "Do not copy these addresses -- the test run borrowed another workload's subnet"
    `192.168.199.0/24` is the live VPC subnet `rovs-vm-subnet-3` in `eu-de-3`, and it already carries
    VNI attachments on VLAN **199**. The scratch CUDN in the table is on VLAN **360**. Nothing collided only
    because Step 2 was skipped: with no VNI and no VPC route, those addresses never left the OVN
    fabric, which is exactly why every ARP to a different worker node and to the gateway `FAILED` in
    the captures in this section.

    Run this pattern with Step 2 in place using the same addresses and you would put a second VLAN
    into a subnet another workload is already using. **Use the chapter's own values** --
    `ext_if_cidr="172.16.250.254/24"` and `gw_ip="172.16.250.1"` from Step 3 -- or a subnet you
    created for your own VLAN. The numbers in this section are evidence of what the router pod did,
    not a configuration to copy.

### The deployment applied clean, and the pod attached to the localnet CUDN

```
$ bash step3.sh
configmap/scratch-w3c-rtr-config created
serviceaccount/scratch-w3c-rtr-sa created
clusterrole.rbac.authorization.k8s.io/scratch-w3c-rtr-role created
clusterrolebinding.rbac.authorization.k8s.io/scratch-w3c-rtr-binding created
securitycontextconstraints.security.openshift.io/scratch-w3c-rtr-scc created
deployment.apps/scratch-w3c-rtr created
poddisruptionbudget.policy/scratch-w3c-rtr-pdb created

$ oc get events -n scratch-w3c-net --sort-by=.lastTimestamp
Normal  AddedInterface  Add eth0 [172.17.2.158/24] from ovn-kubernetes
Normal  AddedInterface  Add ext []  from scratch-w3c-net/scratch-w3c-ln     <- localnet, no address
Normal  AddedInterface  Add int1 [] from scratch-w3c-net/scratch-w3c-l2
Normal  Started         Started container scratch-w3c-rtr

$ oc get pod -l app=scratch-w3c-rtr -n scratch-w3c-net
NAME                               READY   STATUS    RESTARTS   AGE
scratch-w3c-rtr-7465657755-8brzw   1/1     Running   0          38s
```

The pod was ready in 38 seconds on the first try, with nothing edited. The second `AddedInterface` line is an ordinary Deployment pod, not a VM, attaching to a localnet CUDN. It was admitted and it ran. The empty `[]` is the address IPAM did not give it, which the setup script then supplies.

The custom SCC was the one in force, not `privileged`:

```
$ oc get pod -l app=scratch-w3c-rtr -n scratch-w3c-net \
    -o jsonpath='{.items[0].metadata.annotations.openshift\.io/scc}{"\n"}'
scratch-w3c-rtr-scc
```

The SCC manifest already lists the service account under `users:`, which is sufficient on its own. The `oc adm policy add-scc-to-user` line additionally creates a `system:openshift:scc:` ClusterRole and binding. Both routes work, and running both is harmless. The `oc adm policy` route is the one to keep if you ever move the SCC into a chart where the `users:` list is not templated. Remove the binding at cleanup as well as the SCC.

### The three interfaces came up at three different MTUs

```
$ oc exec deploy/scratch-w3c-rtr -n scratch-w3c-net -- ip -br addr
lo               UNKNOWN  127.0.0.1/8 ::1/128
eth0@if49770     UP       172.17.2.158/24 fe80::858:acff:fe11:29e/64
ext@if49771      UP       192.168.199.250/24 fe80::28:6dff:fee7:8023/64
int1@if49772     UP       192.168.160.1/24 fe80::d06b:ff:fe37:7952/64

$ oc exec deploy/scratch-w3c-rtr -n scratch-w3c-net -- ip -o link | awk '{print $2, $5}'
eth0@if49770: 8900     # pod network, Geneve
ext@if49771:  9000     # localnet, bridged onto the underlay
int1@if49772: 8900     # Layer 2 secondary, inherits the cluster OVN MTU
```

The router forwards between a 9000-byte interface and an 8900-byte one. Traffic from the Layer 2 side is therefore never too big for the localnet side, but the reverse is not true. See [20 -- Understand OVN-Kubernetes networking on a ROVS cluster](20-ovn-kubernetes-overview.md#mtu-on-rovs).

### Forwarding worked, proven positive first and then negative

The test used two extra pods: `l2-client` on the Layer 2 CUDN at `192.168.160.2/24`, and `ln-target` on the localnet CUDN at `192.168.199.251/24` with a listener on TCP 5000. Both got their addresses from an `ips` list in the Multus annotation, so neither needed a startup script. Routes were added to stand in for the two things the real pattern supplies: the VM's default gateway, and the VPC route back.

```bash
oc exec l2-client -- ip route add 192.168.199.0/24 via 192.168.160.1 dev int1   # the VM's gateway
oc exec ln-target -- ip route add 192.168.160.0/24 via 192.168.199.250 dev ext  # the VPC route
```

Positive control first. The router can reach both sides directly:

```
$ oc exec deploy/scratch-w3c-rtr -- ping -c 2 192.168.199.251     # localnet side
2 packets transmitted, 2 received, 0% packet loss
rtt min/avg/max/mdev = 0.112/1.156/2.200/1.044 ms

$ oc exec deploy/scratch-w3c-rtr -- ping -c 2 192.168.160.2       # Layer 2 side
2 packets transmitted, 2 received, 0% packet loss
rtt min/avg/max/mdev = 0.094/0.959/1.824/0.865 ms
```

Then the flow that matters: `l2-client` reaching `ln-target` **through** the router, which is the only path between those two networks:

```
$ oc exec l2-client -- nc -zv 192.168.199.251 5999      # a port with nothing on it
Ncat: Connection refused.

$ oc exec l2-client -- nc -zv 192.168.199.251 5000      # the listener
Ncat: Connected to 192.168.199.251:5000.
```

Read those two results together. `Connection refused` on the closed port is the important one: it shows the packet crossed the router, reached the target, and the target's RST came back the same way. A `TIMEOUT` there would have meant the path was broken, and the `Connected` on 5000 would have been the only evidence, which is much weaker. IP forwarding through a pod with an interface in each CUDN worked end to end on this cluster.

## What the VNI attachment actually buys you {#what-the-vni-attachment-actually-buys-you}

Because Step 2 was skipped, the same build also showed what a localnet CUDN does with **no** VNI attached on its VLAN. A third pod, `ln-target-far`, was placed on the same localnet CUDN at `192.168.199.252/24` but pinned to a **different** worker node:

```
$ oc exec deploy/scratch-w3c-rtr -- ping -c 2 192.168.199.251    # same worker node
2 packets transmitted, 2 received, 0% packet loss

$ oc exec deploy/scratch-w3c-rtr -- ping -c 2 192.168.199.252    # different worker node
2 packets transmitted, 0 received, +2 errors, 100% packet loss

$ oc exec deploy/scratch-w3c-rtr -- ip neigh show dev ext
192.168.199.251 lladdr 0a:58:c0:a8:c7:fb REACHABLE
192.168.199.252 FAILED
192.168.199.1   FAILED
```

Same CUDN, same subnet, same VLAN, one hop apart, and ARP did not resolve. This matches IBM's own sentence: *"some network switching occurs within OVS on the worker node and never reaches the VPC infrastructure"* ([Designing your network](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-network-design)). Same-node localnet traffic is switched inside OVS and works with no VPC involvement at all. Anything that has to leave the node is handed to the VPC on your VLAN tag, and without a VNI attachment the VPC has never heard of that tag.

A localnet CUDN that appears to work in a single-node test can fail the moment the scheduler puts the second workload elsewhere. Always test across nodes.

## The router pod with the VPC leg (measured) {#the-router-pod-with-the-vpc-leg-measured}

The first run skipped Step 2. The pattern was then run again on a ROVS cluster with Step 2 in place, and with a smaller pod: a plain `Pod`, not the Deployment. It had no ConfigMap, no RBAC, no custom SCC, no PodDisruptionBudget and no probes. It used `quay.io/centos/centos:stream9`, `privileged: true`, and `dnf install -y iproute iputils tcpdump` at start-up.
<!-- ev: router-vpc-leg -->

| Item | Value used |
|---|---|
| VPC subnet | `10.250.3.0/24`, `eu-de-3`, public gateway attached |
| Router VNI | `10.250.3.10`, `--allow-ip-spoofing true --enable-infrastructure-nat true`, floating on VLAN 182. Spoofing `true` is needed here because the router does not translate: [measured in 52](52-multi-network-vm-topologies.md#when-each-vni-flag-is-needed-measured). |
| Localnet CUDN | `physicalNetworkName: vpc-vlans`, VLAN 182, `ipam.mode: Disabled` |
| Layer 2 CUDN | secondary, `ipam.mode: Disabled`; router `int1` is `192.168.160.1/24` |
| VPC route | `192.168.160.0/24` next hop `10.250.3.10`, action `deliver`, zone `eu-de-3` |
| VM behind the router | Fedora, `192.168.160.10/24`, with a route to the target via `192.168.160.1` |
| Target | a second pod on the localnet CUDN at `10.250.3.20`, with its own VNI, on a different worker |

Table: Values used with the VPC leg

The router's `ext` interface took the VNI's MAC address (`"mac"` in the annotation). The addresses on `ext` and `int1` were set with `ip addr add`.

From the VM behind the router, `ping -c4 10.250.3.20` returned 4 of 4. A capture on the router's `ext` showed the request leaving with source `192.168.160.10`, and the reply arriving from the VPC gateway's MAC address. The target replied to its default gateway. The VPC route then delivered the reply to the router. The router did no NAT. `ping 8.8.8.8` from the VM, with a route to `8.8.8.8/32` via the router, also returned 4 of 4.

With the VPC route deleted, the same ping returned 0 of 4. With the route created again, it returned 4 of 4. Each change took effect within 20 seconds.

The first attempt put `"ips":["192.168.160.1/24"]` on `int1` in the annotation, and `ips` on `int1` dropped forwarded traffic. The VM resolved the router's address by ARP, and its echo requests left the VM. A capture on the router's `int1` showed the ARP exchange and no ICMP. Removing `ips` from `int1` and adding the address with `ip addr add` was the only change needed for the requests to arrive and be forwarded.

Other things this run showed:

- `net.ipv4.ip_forward` was already `1` in both the router pod and the target pod, read before anything wrote to it. The `sysctl -w` line in the pod's start-up script failed with `sysctl: command not found` and forwarding worked anyway. No `iptables` rules were added.
- The first ping after a pod starts can fail. The router's first ping to the target, a few seconds after both pods started, lost 2 of 2; the next one, shortly after, passed. A VM ping about 15 seconds after a pod restart also lost all four, and the next run was clean. Wait a minute after starting a pod before treating a loss as a result.
- The `privileged` SCC grant was not needed on this cluster. The pod ran under the cluster's `hostmount-logger-logs-agent` SCC, which is not `privileged`. A test pod with `privileged: true` in a new namespace with **no** grant was admitted under the same SCC and `ip link add dummy0 type dummy` worked. That SCC belongs to this cluster's logging agent. On a cluster without a matching SCC, the grant (or a custom SCC, as Step 3 creates) is needed.

A default route on the VM's second interface breaks `virtctl ssh`; see [52 -- Build multi-NIC VM networks and VNF routers on ROVS](52-multi-network-vm-topologies.md#a-default-route-on-the-second-interface-breaks-virtctl-ssh-measured).

## The setup script removes the pod network's default route

`ip route del default` removes the pod network's default route, so from that moment the container's only path off the node is `ext`. That is the whole point, but it also means:

- The `dnf install` at the top of the script is the **last** thing that can use the pod network. It runs on every container start, including every restart and every rollout, and `set -e` means a repository the pod cannot reach kills the container. If `ext` has no working VPC path, a restarted router pod goes into `CrashLoopBackOff` on `dnf`, not on anything network-related. With no VNI attached, a second `dnf` run inside the running container hung until it was killed.
- Baking the packages into an image removes the start-up dependency on a reachable repository. The ConfigMap keeps the routing logic editable either way.
- The readiness probe (`iptables -L FORWARD | grep -q ACCEPT`, 30 s initial delay) does not become true until after that install finishes. It took about 35 seconds in this run, so the first probe fails and the second succeeds. On a slow registry mirror, raise `initialDelaySeconds`.

## Updating the router configuration

The routing logic lives in the ConfigMap. To change it:

1. Edit the ConfigMap (`oc edit configmap ${rtr_name}-config -n $rtr_namespace`).
2. Restart the pods to pick up the change. ConfigMap updates are not automatically applied to running pods.

```bash
oc rollout restart deployment/${rtr_name} -n $rtr_namespace
```

After a ConfigMap edit, `oc rollout restart` replaced the router pod, and the new pod ran the edited script: its log showed the changed `dnf` command. `oc rollout status` then reported `successfully rolled out` once the readiness probe passed.
<!-- ev: rollout-restart-run -->

## Troubleshooting

### Router pod stuck in ContainerCreating

Check that both CUDNs exist and include the router's namespace in their `namespaceSelector`. Verify the NADs are created in the namespace with `oc get net-attach-def -n $rtr_namespace`.

### Router pod running but VMs cannot reach external IPs

Check the VPC route exists and points to the correct next-hop IP. Verify with `ibmcloud is vpc-routing-table-routes $vpc_name $default_route_table_id`. Also check the VPC security group allows traffic from the router's VNI.

### Router pod can ping externally but VMs cannot

Verify IP forwarding is enabled inside the router pod (`sysctl net.ipv4.ip_forward` returns 1 when forwarding is enabled). Check that iptables FORWARD rules are in place (`iptables -L FORWARD`). Confirm the VM's default gateway is set to the router's internal IP.

### Return traffic not reaching VMs

Check whether the VPC route for the Layer 2 CIDR is missing or points to the wrong IP. Return traffic from the internet hits the VPC, which must know to send 192.168.100.0/24 traffic to the router's VNI IP (172.16.250.254).

### Everything works until a workload lands on another node

This is the localnet VLAN, not the router. Run `oc exec deploy/${rtr_name} -- ip neigh show dev ext`. Entries showing `FAILED` for peers on other workers, and for the VPC gateway, mean the VLAN is not attached to the cluster. Same-node localnet traffic is switched inside OVS and works without any VPC involvement, which is exactly what makes this failure look intermittent. Check that `ibmcloud ks vni ls --cluster-id $cluster_id` lists a VNI on `$vlan_id`, and that `vlan.access.id` on the CUDN matches it. The captured runs are in [What the VNI attachment actually buys you](#what-the-vni-attachment-actually-buys-you).

### Router pod CrashLoopBackOff after a restart, but it was fine yesterday

Look at the logs, not the network. The setup script runs `dnf install` on every container start, and it does so over the pod network *before* it deletes the pod network's default route. Under `set -e`, a repository the pod cannot reach kills the container. Baking the packages into an image removes this dependency.

## VMware comparison

This is an approximate mapping for orientation, not an IBM statement.

| VMware | ROVS router pattern |
|---|---|
| NSX Distributed Logical Router (DLR) | Router pod with IP forwarding |
| NSX Edge Services Gateway (ESG) | Router pod on localnet CUDN (VPC-connected) |
| DLR connects overlay segments to VLAN-backed segments | Router pod connects Layer 2 CUDN to localnet CUDN |
| DLR uplink to transit network | Router pod `ext` interface on localnet |
| DLR internal interface on overlay segment | Router pod `int1` interface on Layer 2 CUDN |
| Static route on physical router to NSX overlay CIDRs | VPC route to Layer 2 CIDR via router's VNI IP |
| NSX edge HA (active/standby pair) | Deployment with PDB + pod anti-affinity |
| NSX edge firewall rules | iptables rules in the router pod |

Table: Approximate mapping from NSX to the router pod pattern

In VMware, the NSX DLR or ESG is a dedicated virtual appliance that bridges overlay and physical networks. Here a regular pod with two network interfaces and IP forwarding performs the same function. The Deployment restarts the pod if it crashes, and the PodDisruptionBudget covers maintenance windows.

## Cleanup

To remove the router pod and its resources:

```bash
oc delete all -l app=${rtr_name} -n $rtr_namespace
oc delete configmap ${rtr_name}-config -n $rtr_namespace
oc delete serviceaccount ${rtr_name}-sa -n $rtr_namespace
oc delete poddisruptionbudget ${rtr_name}-pdb -n $rtr_namespace
oc delete clusterrole ${rtr_name}-role
oc delete clusterrolebinding ${rtr_name}-binding
oc delete scc ${rtr_name}-scc

# `oc adm policy add-scc-to-user` in Step 3 left a second, separately named pair behind.
# `oc delete scc` does NOT remove them and they are cluster-scoped, so reverse it explicitly.
oc adm policy remove-scc-from-user ${rtr_name}-scc \
  system:serviceaccount:$rtr_namespace:${rtr_name}-sa
oc delete clusterrole        system:openshift:scc:${rtr_name}-scc --ignore-not-found
oc delete clusterrolebinding system:openshift:scc:${rtr_name}-scc --ignore-not-found
```

Running only the commands before the comment in that block left exactly two cluster-scoped objects behind:
<!-- ev: scc-residue -->

```
$ oc get scc,clusterrole,clusterrolebinding | grep scratch-w3c
clusterrole/system:openshift:scc:scratch-w3c-rtr-scc
clusterrolebinding/system:openshift:scc:scratch-w3c-rtr-scc
```

`oc delete all` covers only the Deployment, ReplicaSet, Pods and Services. It does not cover the ConfigMap, ServiceAccount, PodDisruptionBudget, ClusterRole, ClusterRoleBinding or SCC, which is why the block lists them separately. Everything cluster-scoped survives deleting the namespace. Finish with `oc get scc,clusterrole,clusterrolebinding | grep ${rtr_name}` and expect no output.

Then remove the VPC resources:

```bash
# Find which worker currently holds the VNI, then detach it
ibmcloud ks vni ls --cluster-id $cluster_id
ibmcloud ks vni detach --worker <WORKER_ID> --vni $vni_id -f

# --auto-delete on the attachment removes the VNI and its reserved IP.
# Without it, clean them up yourself:
#   ibmcloud is virtual-network-interface-delete $vni_id
#   ibmcloud is subnet-reserved-ip-delete $vm_subnet_name ${rtr_name}-rip --force

# Remove the VPC route
ibmcloud is vpc-routing-table-route-delete $vpc_name $default_route_table_id \
  route-to-ocp-internal-network-1 --force
```

## Where these come from

IBM statements on this page come from the following page.

- [Designing your network for Red Hat OpenShift virtualization on IBM Cloud VPC](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-network-design).

Quotes are verbatim; if one reads oddly, that is IBM's wording.

## Next steps

- **[14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md)**: the canonical VNI creation and attachment flow used in Option B.
- **[26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md)**: controlling east-west traffic between workloads.
- **[32 -- Create a VM on a Layer 2 CUDN overlay network on ROVS](32-vm-on-layer2.md)**: creating a VM on a Layer 2 CUDN that uses this router for external access.
