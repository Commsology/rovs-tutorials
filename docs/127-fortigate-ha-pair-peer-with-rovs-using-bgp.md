# Peer a ROVS cluster with a FortiGate HA pair using BGP
<!-- evidence: executed cluster=rovs-prod date=2026-11-02 note="Steps 1 to 7 and the clean-up were run on 2 November 2026 on the existing cluster rovs-prod (OpenShift 4.21.35) against a FortiGate pair on FortiOS 8.0.2, in three builds. A FortiGate failover, VMs on different workers, destinations outside 10.203.0.0/16 and a console session to a VM were not run." -->
<!-- style: v1 -->

Peer a ROVS cluster's workers with a FortiGate HA pair over BGP, run example VMs on two Layer 2 networks and test the path through the pair. Part 2 of 2.

By the end of this page the FortiGate learns both overlay networks from every worker with one route per worker, a VM on one network reaches a VM on the other through the FortiGate, and a jump host in the VPC reaches a VM through a DNAT rule. Part 1 is [126 -- Build a FortiGate HA pair in an IBM Cloud VPC for ROVS](126-fortigate-ha-pair-build-in-a-vpc-for-rovs.md). Do it first, and keep its shell variables: `FGT1_PORT2_IP` and `FGT2_PORT2_IP`.

![Diagram: one VPC zone in eu-de. The FortiGate HA pair connects to the port1, port3 and port4 subnets and, through port2, to the worker subnet. Three workers open BGP sessions to port2 and advertise the green-net and white-net overlay networks. A dashed path runs from a jump host in the client subnet to the FortiGate for the DNAT test.](images/126/flash-build-topology.drawio.svg)

[Download the diagram](images/126/flash-build-topology.drawio.svg) to edit it in draw.io.

The diagram is the one in part 1. The workers (AS 64512) open BGP sessions on TCP 179 to port2 of both FortiGates (AS 64513) at `10.250.0.250` and `10.250.0.251`, and advertise `green-net` (`10.203.0.0/24`) and `white-net` (`10.203.1.0/24`). The jump host in the client subnet `10.254.0.0/24` connects to `10.250.0.250:8081`.

## Terms used in this page

- **FRRConfiguration**: the OpenShift object that tells the FRR daemon on each worker which BGP neighbors to open sessions to.
- **RouteAdvertisements**: the OVN-Kubernetes object that selects the networks whose subnets the workers advertise.
- **next-hop-self**: a BGP setting that makes the FortiGate name itself as the next hop when it passes routes on to the workers.
- **VIP and DNAT**: a FortiGate virtual IP that changes the destination address and port of a connection (destination NAT).
- **Cluster security group**: the VPC security group `kube-<cluster ID>` that IBM creates for the cluster's workers.

Other terms are in [part 1](126-fortigate-ha-pair-build-in-a-vpc-for-rovs.md#terms-used-in-this-page).

## How the routes are learned

1. Each worker runs FRR. Step 2 creates an `FRRConfiguration` that makes every worker open a BGP session to the port2 address of both FortiGates.
2. The `RouteAdvertisements` object from Step 1 makes the cluster advertise the networks that carry the label `advertise: "true"`.
3. On the FortiGate, `fortigate-bgp.txt` from part 1 accepts a session from any address in the worker subnet. The FortiGate then holds a route for each network with one next hop per worker.
4. HA copies the BGP configuration to the passive node. Only the active node answers the workers.

The VPC does not learn BGP routes from a workload. IBM's own Layer 2 primary page pairs route advertisement with static VPC routes that point the CUDN subnets at worker addresses ([Configuring Layer 2 primary UDN](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-layer-2-primary-udn-examples-for-red-hat-openshift-virtualization)). <!-- ev: ibm-vpc-routes -->

In one run the FortiGate reached the VMs without a VPC route, because its port2 is in the worker subnet and it sends to a worker address directly. Step 5 shows whether that holds on your cluster. A host elsewhere in the VPC, such as the jump host, has no route to `10.203.0.0/16`, so Step 6 uses a DNAT rule to reach a VM from it.

## Before you begin

1. Part 1 is complete: the pair is `in-sync`, `fortigate-bgp.txt` is loaded, and you can sign in to the active node.
2. `oc` is logged in to the cluster, and `ibmcloud` targets the cluster's region and resource group.
3. The example files from part 1: [`00-namespaces-udn.yaml`](examples/126/00-namespaces-udn.yaml), [`deploy-vms.sh`](examples/126/vms/deploy-vms.sh) and [`vm-template.yaml`](examples/126/vms/vm-template.yaml), in the folder layout of part 1.
4. `virtctl` is not needed. The tests in this page use SSH through a DNAT rule.

## Step 1: Check the cluster and turn on route advertisement

On a cluster that already runs other workloads, run these checks first. The patch and the clean-up assume the answers listed after the commands:

```bash
oc get network.operator cluster -o yaml > network-operator-before.yaml   # keep it for the clean-up
oc get network.operator cluster -o jsonpath='{.spec.additionalRoutingCapabilities}{" "}{.spec.defaultNetwork.ovnKubernetesConfig.routeAdvertisements}{"\n"}'
oc get clusteruserdefinednetworks -l advertise=true
oc get configmap ovn-kubernetes-config-overrides -n openshift-network-operator
oc get routeadvertisements
oc get clusteruserdefinednetworks -o yaml | grep -n "10\.203\."
```

- The second command prints an empty line when route advertisement is off. If it prints `FRR` or `Enabled`, someone already uses it: do not remove these fields at clean-up.
- No network may carry the label `advertise: "true"`, or the `RouteAdvertisements` object starts advertising it to the FortiGate.
- The `ConfigMap` and the `RouteAdvertisements` object must not exist. `oc apply` overwrites them, and the clean-up deletes them.
- No network may use `10.203.0.0/16`. The last command prints nothing and exits with 1 when none does. If one does, choose another range and change it in `00-namespaces-udn.yaml` and in `UDN_SUPERNET` of the script in part 1.
<!-- ev: precheck -->

Then apply the three objects of [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP](25-layer2-with-router-pattern.md): the network operator patch in [A1](25-layer2-with-router-pattern.md#a1-enable-frr-and-route-advertisements), the `ConfigMap` in [A2](25-layer2-with-router-pattern.md#a2-relax-udn-isolation-between-namespaces) and the `RouteAdvertisements` object in [A4](25-layer2-with-router-pattern.md#a4-tell-ovn-which-networks-to-advertise). Skip the placeholder `FRRConfiguration` in A3. Step 2 creates the real one.

The commands printed `patched`, `created` and `created`. The `ovnkube-node` pods restarted and were ready again about 2 minutes after the patch. The `frr-k8s` pods appeared within about 1 minute. Until a network carries the label `advertise: "true"`, the `RouteAdvertisements` object reports `Not Accepted: configuration pending: no networks selected`. TCP connections to running VMs, opened every 0.2 seconds, did not fail during the restart.
<!-- ev: route-advertisement-on -->

## Step 2: Create the FRRConfiguration

The heredoc is not quoted, so your shell fills in the two addresses from part 1:

```bash
cat <<EOF | oc apply -f -
kind: FRRConfiguration
apiVersion: frrk8s.metallb.io/v1beta1
metadata:
  name: fortigate-peers
  namespace: openshift-frr-k8s
spec:
  bgp:
    routers:
    - asn: 64512
      neighbors:
      - address: ${FGT1_PORT2_IP}
        asn: 64513
        disableMP: true
        toReceive:
          allowed:
            mode: all
      - address: ${FGT2_PORT2_IP}
        asn: 64513
        disableMP: true
        toReceive:
          allowed:
            mode: all
EOF
```

The object was created. The command can print the warning `disableMP is deprecated and will be removed in a future release`.
<!-- ev: frrconfiguration -->

## Step 3: Allow BGP and routed traffic into the workers

Find the cluster security group and add rules for both FortiGate addresses and for the overlay range:

```bash
CLUSTER_NAME=<your ROVS cluster name>
CLUSTER_ID=$(ibmcloud ks cluster get --cluster ${CLUSTER_NAME} --output json | jq -r '.id')
CLUSTER_SG_ID=$(ibmcloud is security-groups --output json \
  | jq -r --arg n "kube-${CLUSTER_ID}" '.[] | select(.name==$n) | .id')
echo "Cluster security group: ${CLUSTER_SG_ID}"

for IP in ${FGT1_PORT2_IP} ${FGT2_PORT2_IP}; do
  ibmcloud is security-group-rule-add ${CLUSTER_SG_ID} inbound tcp  --port-min 179 --port-max 179 --remote ${IP}
  ibmcloud is security-group-rule-add ${CLUSTER_SG_ID} inbound tcp  --remote ${IP}
  ibmcloud is security-group-rule-add ${CLUSTER_SG_ID} inbound icmp --remote ${IP}
done

# Traffic that the FortiGate forwards between the networks keeps its 10.203.x.x source address
ibmcloud is security-group-rule-add ${CLUSTER_SG_ID} inbound tcp  --remote 10.203.0.0/16
ibmcloud is security-group-rule-add ${CLUSTER_SG_ID} inbound icmp --remote 10.203.0.0/16
```

`CLUSTER_SG_ID` came back non-empty, and all eight rules were added. If it is empty on your account, list the groups with `ibmcloud is security-groups` and pick the `kube-` group of your cluster.

To list these rules later, for the clean-up:

```bash
ibmcloud is security-group ${CLUSTER_SG_ID} --output json | jq -r --arg a ${FGT1_PORT2_IP} --arg b ${FGT2_PORT2_IP} \
  '.rules[] | select(.remote.address==$a or .remote.address==$b or .remote.cidr_block=="10.203.0.0/16") | .id'
```

<!-- ev: cluster-sg-rules -->
The last two rules matter later: Step 7 shows what happens without them.

## Step 4: Check the BGP sessions

On the active FortiGate (sign in as in part 1, Step 5), run:

```text
get router info bgp summary
```

The active FortiGate showed one `Established` session per worker, with 2 prefixes received from each, within about 1 minute of Step 2. On each worker, `vtysh -c "show bgp summary"` in the `frr-k8s` pod showed the session to the active FortiGate `Established` and the session to the passive FortiGate `Active`, never established, because the passive node does not run BGP.
<!-- ev: bgp-sessions -->

In the web console the same check is **Network > BGP**, then **View in Routing Monitor** under **Neighbors**. The addresses in the screenshots are for the worker subnet `10.250.0.0/24` and the client subnet `10.254.0.0/24`:

![Screenshot: the FortiGate routing monitor, BGP Neighbors view. Three neighbors, 10.250.0.9, 10.250.0.10 and 10.250.0.11, each with local IP 10.250.0.250, remote AS 64512 and state Established.](images/127/fortigate-bgp-neighbors.png)
<!-- ev: gui-screenshots -->

## Step 5: Deploy the example VMs and test from the FortiGate

IBM's pages disagree about this pattern. [Selecting a container network interface](https://cloud.ibm.com/docs/openshift?topic=openshift-cni) says Layer 2 and Layer 3 UDNs are not supported with workloads that use DHCP, such as OpenShift Virtualization VMs. [Configuring Layer 2 primary UDN](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-layer-2-primary-udn-examples-for-red-hat-openshift-virtualization) runs VMs on exactly this kind of network. <!-- ev: ibm-pages-disagree -->

1. Create the namespaces and the two networks. The file creates no pods:

   ```bash
   oc apply -f 00-namespaces-udn.yaml
   oc wait clusteruserdefinednetwork/green-net clusteruserdefinednetwork/white-net \
     --for=condition=NetworkCreated --timeout=120s
   ```

2. Deploy the example VMs:

   ```bash
   cd vms
   export VM_PASSWORD='<choose one>'
   export SSH_PUBKEY="$(cat ~/.ssh/id_rsa.pub)"
   ./deploy-vms.sh --dry-run
   ./deploy-vms.sh
   ```

   This creates `factory-web00` and `factory-web01` in `green`, and `factory-app00` in `white`: CentOS Stream 9, 1 vCPU, 2 Gi, a 30 Gi disk cloned from the cluster's image, and a web page on TCP 8080. The VMs were `Running` within 18 to 45 seconds.

3. Get the VM addresses. The `IP` column shows each address. The address a VM gets depends on boot order:

   ```bash
   oc get vmi -A
   ```

4. Test from the FortiGate:

   ```text
   get router info routing-table bgp
   execute ping <factory-web00 address>
   ```

   The routing table listed `10.203.0.0/24` and `10.203.1.0/24`, each with three equal-cost next hops, one per worker. `execute ping` to a VM in each network got 5 replies of 5, before and after a VPC routing table with routes to the workers was attached to the worker subnet. In the web console the same table is **Dashboard > Network Monitor**, **Routing** tab:

   ![Screenshot: the FortiGate routing monitor. 10.203.0.0/24 and 10.203.1.0/24 each appear three times as BGP routes on port2, with gateways 10.250.0.9, 10.250.0.10 and 10.250.0.11 at distance 20. The default route leaves through port1, and a static route sends 10.254.0.0/24 to 10.250.0.1 on port2.](images/127/fortigate-routing-table.png)

<!-- ev: fortigate-reaches-vms -->
The FortiGate reached the VMs without a VPC route. If the routes are in the table and the ping fails on your cluster, add a VPC route to each worker as [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP](25-layer2-with-router-pattern.md) shows. A zone refused a third route with the same destination and priority (`route_conflict ... at most two routes per zone can have the same destination and priority`), so the third and later workers took priority 2.
<!-- ev: vpc-route-limit -->

## Step 6: Test from a jump host with DNAT

The jump host connects to a port on the FortiGate port2 address `10.250.0.250`. The FortiGate translates the destination to the VM (DNAT) and the source to its own port2 address:

```text
jump host (10.254.0.x) --> 10.250.0.250:8081 --[FortiGate VIP + policy]--> 10.203.0.x:8080 (VM)
```

![Diagram: flow 1. A jump host in the client subnet connects to FortiGate port2 on 10.250.0.250 port 8081. The FortiGate sends the request to the VM factory-web00 through worker B, and the VM replies from worker A to 10.250.0.250, which returns the reply to the jump host.](images/127/flow-1-dnat.drawio.svg)

[Download the diagram](images/127/flow-1-dnat.drawio.svg) to edit it in draw.io.

The diagram shows the DNAT flow. The jump host connects to `10.250.0.250:8081`, and the FortiGate private security group allows it because it comes from the client subnet. The VIP `dnat-web-8081` and policy 20 change the destination to the VM and the source to `10.250.0.250`. The FortiGate sends the request through one of the workers, which its private security group allows outbound to `10.203.0.0/16` and the cluster security group allows inbound from `10.250.0.250`. The VM replies to `10.250.0.250` from its own worker. The FortiGate returns the reply to the jump host through the static route to the client subnet on port2.

1. Create a small virtual server in the client subnet with a floating IP, so you can SSH to it. Any image with `curl` and `ssh` works, and its security group allows SSH from your `admin_cidr`. Part 1 does not create this server. The jump host in one run was Ubuntu 24.04 minimal on profile `cx2-2x4`. Its instance has a network attachment, so `ibmcloud is floating-ip-reserve <name> --nic <id>` was refused with `The specified target is a network attachment which can not be attached to a floating ip directly`. This worked:

   ```bash
   ibmcloud is floating-ip-reserve <name> --vni <the VNI ID of the jump host> --resource-group-name <resource group>
   ```

2. On the **active** FortiGate CLI, create the virtual IPs and the policy. Replace `10.203.0.3` with the address of `factory-web00` from Step 5. The first VIP forwards `8081` to TCP 8080 (the web page). The second forwards `2222` to TCP 22 (SSH into the VM):

   ```text
   config firewall vip
       edit "dnat-web-8081"
           set extintf "port2"
           set extip 10.250.0.250
           set mappedip "10.203.0.3"
           set portforward enable
           set protocol tcp
           set extport 8081
           set mappedport 8080
       next
       edit "dnat-ssh-2222"
           set extintf "port2"
           set extip 10.250.0.250
           set mappedip "10.203.0.3"
           set portforward enable
           set protocol tcp
           set extport 2222
           set mappedport 22
       next
   end

   config firewall policy
       edit 20
           set name "jump-to-udn-dnat"
           set srcintf "port2"
           set dstintf "port2"
           set srcaddr "client-subnet"
           set dstaddr "dnat-web-8081" "dnat-ssh-2222"
           set action accept
           set schedule "always"
           set service "ALL"
           set nat enable
       next
   end
   ```

   Keep this order. FortiOS 8.0.2 rejected `extport` and `mappedport` while `portforward` and `protocol` were not yet set, with `command parse error before 'protocol'`. In the web console, **Policy & Objects > Firewall Policy** then lists three policies from port2 to port2, and **Policy & Objects > Virtual IPs** lists the two VIPs:

   ![Screenshot: the FortiGate Firewall Policy page. Under port2 to port2: client-to-udn (10) from client-subnet to udn-supernet with NAT, udn-to-udn (30) from udn-supernet to udn-supernet with NAT disabled, and jump-to-udn-dnat (20) from client-subnet to dnat-ssh-2222 and dnat-web-8081 with NAT.](images/127/fortigate-policies.png)

   ![Screenshot: the FortiGate Virtual IPs page. dnat-web-8081 maps 10.250.0.250 TCP 8081 to 10.203.0.4 TCP 8080, and dnat-ssh-2222 maps 10.250.0.250 TCP 2222 to 10.203.0.4 TCP 22, both on port2.](images/127/fortigate-virtual-ips.png)

3. From the jump host, test:

   ```bash
   curl http://10.250.0.250:8081            # web page of the VM
   ssh -p 2222 admin@10.250.0.250           # SSH into the VM
   ```

   The `curl` printed `hello from factory-web00`, and the SSH login landed on `factory-web00`. A connection to the passive address `10.250.0.251:8081` timed out, because the VIP names `10.250.0.250` only.
<!-- ev: dnat-test -->

Before the static route to the client subnet existed, the same `curl` timed out. `diagnose debug flow` on the FortiGate printed `reverse path check fail, drop`, because the default route leaves through port1. The route comes from `fortigate-bgp.txt`; paste it again if it is missing. The command needs a terminal (`ssh -tt`) to print anything. To look at the session, run `diagnose sys session filter dport 8081` and `diagnose sys session list`.
<!-- ev: reverse-path -->

To retarget another VM, change `mappedip` in `dnat-web-8081`. To remove the rules, run `config firewall policy`, `delete 20`, `end`, then `config firewall vip`, `delete "dnat-web-8081"`, `delete "dnat-ssh-2222"`, `end`. SNAT hides the real client address from the VM.

## Step 7: Test between the VMs through the FortiGate

![Diagram: flow 2. The VM factory-web00 on green-net sends to factory-app00 on white-net. Worker A forwards the packet to FortiGate port2, and the FortiGate forwards it through worker C to factory-app00.](images/127/flow-2-udn-to-udn.drawio.svg)

[Download the diagram](images/127/flow-2-udn-to-udn.drawio.svg) to edit it in draw.io.

The diagram shows traffic between the two networks. The worker's route to `white-net` points at `10.250.0.250`, because the FortiGate advertises the routes back with `next-hop-self`. The private security group allows the packet in from `10.203.0.0/16`, and policy 30 `udn-to-udn` forwards it without NAT. The FortiGate sends it through one of the workers, which the private security group allows outbound to `10.203.0.0/16` and the cluster security group allows inbound for TCP and ICMP from `10.203.0.0/16`.

1. From your workstation, connect to the jump host with agent forwarding, so that the key in `SSH_PUBKEY` logs in to the VM and no private key is copied to the jump host: `ssh -A ubuntu@<jump host floating IP>`. Then SSH to `factory-web00` through the DNAT rule: `ssh -p 2222 admin@10.250.0.250`.
2. Test inside the network and across it. Replace the addresses with those of `factory-web01` (also in `green`) and `factory-app00` (in `white`) from Step 5:

   ```bash
   curl http://<factory-web01 address>:8080
   curl http://<factory-app00 address>:8080
   ping -c 3 <factory-app00 address>
   ```

   The first `curl` stays inside `green-net` and printed `hello from factory-web01`. The second goes from `green-net` to the FortiGate and back into `white-net`.

With the eight rules of Step 3, the policy 30 and `next-hop-self`, ping from `factory-web00` to `factory-app00` got 20 replies of 20 and `curl` got 20 of 20 over plain ECMP. Three conditions each stopped this path when they were missing:

- Without `next-hop-self`, a worker's route to the other network named another worker as the next hop, so the packets never reached the FortiGate.
- Without policy 30, the FortiGate saw the echo requests on port2 and forwarded none.
- Without the cluster security group rules from `10.203.0.0/16`, a reply that came back through a worker other than the one the request left by was dropped.

![Diagram: flow 3. Both VMs run on worker A. The request leaves the cluster through worker A. The FortiGate sends the reply back through worker B. Worker B's security group lets it in only because of the rule that allows ICMP and TCP from 10.203.0.0/16; without that rule the reply is dropped.](images/127/flow-3-return-path.drawio.svg)

[Download the diagram](images/127/flow-3-return-path.drawio.svg) to edit it in draw.io.

The diagram shows the third case. The FortiGate holds one next hop per worker, so a reply can come back through a different worker from the one the request left by. IBM says security group rules are stateful, "so that reverse traffic in response to allowed traffic is automatically allowed" ([List security groups, VPC API](https://cloud.ibm.com/docs/apis/vpc-beta/latest?code=curl#list-security-groups)).
<!-- ev: ibm-sg-stateful -->

A reply through a worker that never saw the request is a new inbound packet for that worker. With the FortiGate routes forced through a worker that did not run the VMs, ping from `factory-web00` to `factory-app00` got 0 of 10 replies without the ICMP rule and 10 of 10 with it. `curl` got 0 of 10 without the TCP rule and 10 of 10 with it. The cluster's own ICMP rule, which existed before, allows echo requests (type 8) only, so it does not let echo replies in.
<!-- ev: cross-network -->

## If it fails

| Symptom | Cause | Fix |
|---|---|---|
| No BGP sessions | Cluster security group rules missing, or `fortigate-bgp.txt` not loaded | Repeat Step 3, and Step 5 of part 1 |
| BGP routes present, `execute ping` to a VM fails | No path from the FortiGate to the worker, or the worker drops the reply | Add VPC routes as [25](25-layer2-with-router-pattern.md) shows, and check the Step 3 rules |
| `curl` from the jump host times out | The FortiGate has no route back to the client subnet | Check that `config router static` lists the client subnet through port2 |
| A VM cannot reach the FortiGate or the other network | Security group rules for `10.203.0.0/16` missing | Repeat Step 3 and run `configure-after-deploy.sh` from part 1 again |
| Example VMs do not start in `green` | The network is not created yet | `oc get clusteruserdefinednetwork`, wait for `NetworkCreated` |
| `vpc-routing-table-route-create` fails with `route_conflict` | More than two routes with the same destination and priority in a zone | Give the third and later workers priority 2 |

Table 1. Problems and fixes.
<!-- ev: failures -->

## Clean up

This clean-up keeps the cluster. Delete things in this order, because the VPC cannot be changed while a jump host or a custom routing table uses its subnets.

1. Delete the jump host, its floating IP and its security group. Delete any custom routing table you added: attach the worker subnet's original table again with `ibmcloud is subnet-update <subnet> --rt <table ID>` first, then delete yours.
2. Delete the example VMs, the `green` and `white` namespaces, and the `green-net` and `white-net` networks.
3. Delete the objects from Steps 1 and 2, then remove the two fields that the patch added. Remove them only if `network-operator-before.yaml` did not have them; do not set them to `Disabled`:

   ```bash
   oc delete frrconfiguration fortigate-peers -n openshift-frr-k8s
   oc delete routeadvertisements default
   oc delete configmap ovn-kubernetes-config-overrides -n openshift-network-operator
   oc patch network.operator cluster --type=json -p='[
     {"op":"remove","path":"/spec/additionalRoutingCapabilities"},
     {"op":"remove","path":"/spec/defaultNetwork/ovnKubernetesConfig/routeAdvertisements"}]'
   ```

   The `ovnkube-node` pods restarted again, which took about 2 minutes, and the network operator spec matched the saved one afterwards. New TCP connections to running VMs, opened every 0.2 seconds, did not fail during the revert.

4. Delete the cluster security group rules from Step 3 by ID, using the listing command from Step 3.
5. Destroy the resources of the Schematics workspace, then delete the workspace. The destroy took about 2 minutes and ended with `Destroy complete! Resources: 29 destroyed`. It left the FortiGate reserved IPs behind in the worker subnet and in the port1, port3 and port4 subnets, and a new install fails while they exist. List them with `ibmcloud is subnet-reserved-ips <subnet>` and delete them with `ibmcloud is subnet-reserved-ip-delete <subnet> <reserved IP id> -f`. Also check that nothing named `<FGT_NAME>-` is left in `ibmcloud is instances`, `ibmcloud is floating-ips` and `ibmcloud is volumes`, each with `--all-resource-groups`.
6. Delete the SSH key: `ibmcloud is key-delete flash-fgt-key -f`, and the API key that you made for the tile.
7. Destroy the subnets and the prefix: `terraform destroy` in `1-vpc-existing`. The plan lists 5 resources to destroy, and the destroy ended with `Destroy complete! Resources: 5 destroyed`.
<!-- ev: cleanup -->

The API key is stored in the Schematics workspace and in the FortiGate SDN connector configuration. IBM says the SDN connector needs it for HA synchronization ([Deploying a FortiGate-VM HA Single Zone firewall](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-deploy-ha-single-zone)).

## Where these come from

- [Configuring Layer 2 primary UDN](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-layer-2-primary-udn-examples-for-red-hat-openshift-virtualization)
- [Selecting a container network interface](https://cloud.ibm.com/docs/openshift?topic=openshift-cni)
- [List security groups, VPC API](https://cloud.ibm.com/docs/apis/vpc-beta/latest?code=curl#list-security-groups)
- [Deploying a FortiGate-VM HA Single Zone firewall](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-deploy-ha-single-zone)

## Next steps

- **[25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP](25-layer2-with-router-pattern.md)**: the cluster side of the BGP option, and VPC routes to the workers.
- **[117 -- Test tier policies on a ROVS primary UDN](117-test-tier-policies-on-a-rovs-primary-udn.md)**: isolation between workloads on a primary UDN.
- **[126 -- Build a FortiGate HA pair in an IBM Cloud VPC for ROVS](126-fortigate-ha-pair-build-in-a-vpc-for-rovs.md)**: part 1.
