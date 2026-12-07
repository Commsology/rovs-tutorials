# Connect two ROVS clusters for Regional DR with Submariner
<!-- evidence: executed cluster=rovs-prod date=2026-10-27 -->
<!-- style: v1 -->

Part 2 of 4: join the production and DR VPCs with a Transit Gateway, install Submariner with Globalnet, and repair its OVN routing on ROVS.

![Diagram: one replication read from the DR cluster's mirror daemon to a Ceph OSD on production, through the DR gateway worker, the Transit Gateway and the production gateway worker.](images/80/submariner-path.drawio.svg)

[Download the diagram](images/80/submariner-path.drawio.svg) to edit it in draw.io.

The diagram follows one replication read, in five numbered stages, from the mirror daemon on the DR cluster to a Ceph OSD on production. The DR worker, with the pod address `172.24.x.x`, sends to the OSD's Globalnet address, `242.0.255.x` (stage 1). Submariner's priority-20000 OVN `reroute` policy sends it to the active DR gateway worker, whose next hop is its own management port, `172.24.3.2` (stage 2). The gateway's Globalnet replaces the source with a `242.1.x.x` address, and the `libreswan` cable driver wraps the packet in UDP 4500 (stage 3). The packet leaves the DR VPC, worker subnet `10.251.0.0/24`, crosses the Transit Gateway into the production VPC, worker subnet `10.250.0.0/24`, and passes the security group rule that admits UDP 4500 and 4490 (stage 4). The active production gateway worker unwraps it, Globalnet turns `242.0.255.x` back into the OSD service, and OVN delivers it to the OSD pod (stage 5). Each cluster has an active and a passive gateway worker. The Transit Gateway is global when the clusters are in two regions. On the hub, the cluster set `dr-clusterset`, with the broker namespace `dr-clusterset-broker`, installs Submariner as an RHACM add-on on both clusters.

## Terms used in this tutorial

- **Submariner**: an RHACM add-on that joins two clusters gateway to gateway, so pods and services on one cluster can reach the other.
- **Globalnet**: a Submariner feature that gives each exported service a `GlobalIngressIP` address, so the clusters talk through those addresses and not through their own pod and service ranges.
- **Cluster set**: an RHACM `ManagedClusterSet` that holds both managed clusters. Submariner is installed on the set.
- **Gateway worker**: the worker that runs the active Submariner gateway pod. With two gateways, the other gateway is passive.
- **Cable driver**: the Submariner tunnel type between gateways. `libreswan` is IPsec; `vxlan` is not encrypted.
- **Transit Gateway**: an IBM Cloud service that connects VPCs. Between two regions it must be a global Transit Gateway.
- **OVN** (OVN-Kubernetes): the cluster network. Submariner writes its route to the other cluster into an OVN `Logical_Router_Policy`.
- **DRPC** (DRPlacementControl): the object that reports a protected group's status, including `lastGroupSyncTime`.
- **Ceph OSD** and **mirror daemon**: the Ceph storage daemon, and the DR-side daemon that fetches replicated data from it.

## Before you begin

- Complete [Part 1: build the DR cluster and the hub](79-regional-dr-build-clusters-and-hub.md). You need a production cluster, a DR cluster, and a hub that manages both.
- Have a Transit Gateway that production's VPC is already attached to. Between two regions it must be a global Transit Gateway.
- The commands use `KC_HUB`, `KC_PROD` and `KC_DR` for the kubeconfig files of the hub, production and DR clusters.
- The addresses are those of this series: production workers on `10.250.0.0/24` and DR workers on `10.251.0.0/24`.

## How the two clusters reach each other

This part builds one network path from four layers. Each layer can fail on its own, so it helps to know what each one does before you build it.

Follow one replication read: the mirror daemon on DR fetching data from a Ceph OSD on prod.

1. **The DR pod sends to the OSD's Globalnet address.** Every exported Ceph service on prod has a
   `GlobalIngressIP` in `242.0.0.0/16`. DR's range is `242.1.0.0/16`. IBM's settings turn Globalnet on
   (Step 2), so the clusters talk through these addresses, not through their own pod and service
   ranges.
2. **OVN sends it to the active gateway worker.** Submariner's priority-20000 `reroute` policy in
   each worker's OVN database matches the other cluster's Globalnet range. On the gateway worker
   the next hop is its own management port (`172.24.3.2` on DR). On every other worker it is the
   gateway's address in `100.88.0.0/16`, which is OVN-Kubernetes' default range for its transit
   switch ([Red Hat 4.21 source: changing the transit subnet](https://github.com/openshift/openshift-docs/blob/enterprise-4.21/modules/nw-ovn-kubernetes-change-transit-subnet.adoc)). When this policy is broken, the packet takes the worker's default route and is lost.
3. **The gateway rewrites and wraps it.** Globalnet replaces the pod source address with one of
   DR's `242.1.x.x` addresses. The cable driver wraps the packet in UDP 4500, addressed to prod's
   active gateway on its private VPC address. The `libreswan` driver encrypts it first; the
   `vxlan` driver does not.
4. **The VPC and the Transit Gateway carry it.** The packet leaves the worker's network card on
   DR's subnet (`10.251.0.0/24`), crosses the Transit Gateway into prod's VPC (`10.250.0.0/24`),
   and passes the security group rule for UDP 4500 from Step 1.
5. **Prod's gateway unwraps it and delivers it.** Globalnet turns `242.0.255.x` back into the OSD
   service, and OVN delivers it to the OSD pod. The reply returns the same way.

After the ODF disaster recovery setup in [Part 3](81-regional-dr-protect-a-vm.md), each cluster's own Ceph traffic also uses its Globalnet addresses, without crossing the tunnel. That is why removing Submariner takes Ceph down on both clusters.
<!-- ev: layer-failure-table -->

The table shows what survives a failure of each layer.

| Layer | If it fails | What recovers it |
|---|---|---|
| Transit Gateway and VPC routing | Cross-cluster traffic uses the Transit Gateway from Step 1 | IBM runs the Transit Gateway. There is nothing for you to fail over. |
| Active gateway worker | The standby gateway took over in under 10 seconds. It also took over by itself, once in about 18 hours, when the active gateway briefly could not reach its own cluster's API | Automatic. But nothing adds a new standby: with its label gone, the cluster runs on one gateway until you relabel |
| OVN reroute policy | Rewritten wrong on both clusters by every gateway failover | Only the CronJob in Step 3. Submariner does not correct it |
| Globalnet addresses | Ceph fails on both clusters | Kept in `GlobalIngressIP` objects. Reinstalling Submariner restored them in about three minutes |
| DR mirror daemon | Hung once after a failover, with no error | Restarting the daemon. Only the sync-time alert shows it |
| The DR policy's own status | Kept reporting `Protected=True` through every outage in the section "Detect and recover from a stopped replication" | Nothing. Alert on the last sync time instead |

Table: What survives a failure of each layer

Each cluster sits in one zone, so a zone failure takes out a whole cluster. That is the event this design recovers from, by failing the VMs over.

## Step 1: Connect the two VPCs

IBM's [Regional DR runbook](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_roks) has no step for this, and Submariner does not work without it. Submariner joins the clusters gateway to gateway, and ROVS workers have private addresses only. Two things connect them:

1. **A Transit Gateway carrying both VPCs.** Between two regions it must be a global Transit Gateway.
2. **Security group rules for Submariner.** UDP **4500** carries the tunnel and UDP **4490** the NAT discovery. Allow both inbound from the other cluster's worker subnet, on each cluster's own security group. Leave IBM's `kube-<cluster-id>` groups alone.

As Terraform, in the DR cluster's configuration:

```hcl
resource "ibm_tg_connection" "dr_vpc" {
  gateway      = var.transit_gateway_id      # global, if prod and DR are in different regions
  network_type = "vpc"
  name         = "<your-dr-vpc>"
  network_id   = ibm_is_vpc.main.crn
}

locals { submariner_udp_ports = toset(["4500", "4490"]) }

resource "ibm_is_security_group_rule" "dr_from_prod" {
  for_each  = local.submariner_udp_ports
  group     = ibm_is_security_group.cluster.id       # the DR cluster's own group
  direction = "inbound"
  remote    = "10.250.0.0/24"                         # prod worker subnet
  udp {
    port_min = tonumber(each.key)
    port_max = tonumber(each.key)
  }
}

resource "ibm_is_security_group_rule" "prod_from_dr" {
  for_each  = local.submariner_udp_ports
  group     = var.prod_cluster_sg_id                  # prod's own group, by ID
  direction = "inbound"
  remote    = "10.251.0.0/24"                         # DR worker subnet
  udp {
    port_min = tonumber(each.key)
    port_max = tonumber(each.key)
  }
}
```

Apply the configuration. The DR VPC is now attached to the Transit Gateway, and each cluster accepts UDP 4500 and 4490 from the other.

## Step 2: Install Submariner

Submariner is an RHACM add-on, installed on a cluster set that holds both managed clusters. IBM's Regional DR page, Step 6, "Option 1: Transit Gateway (Preferred)", gives the settings, and lists that option as supported for ROVS clusters on bare metal ([IBM](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_roks)). They are Globalnet on, two gateways, the `libreswan` cable driver (IPsec) with `forceUDPEncaps: true`, and NAT traversal off. Red Hat's RHACM documentation ([prerequisites](https://docs.redhat.com/ja/documentation/red_hat_advanced_cluster_management_for_kubernetes/2.14/html/networking/configuring-submariner), Japanese edition) lists UDP 4500 and 4490 and says `forceUDPEncaps: true` is the way to avoid allowing the ESP protocol. The same IBM page shows `cableDriver: vxlan` only under "Option 2: Network Load Balancer", which it supports for VSI workers only. See [Alternative: the `vxlan` cable driver](#alternative-the-vxlan-cable-driver).

### Install Submariner

```bash
KUBECONFIG=$KC_HUB oc apply -f - <<'EOF'
apiVersion: cluster.open-cluster-management.io/v1beta2
kind: ManagedClusterSet
metadata: {name: dr-clusterset}
EOF
for c in <your-cluster> <your-dr-cluster>; do
  KUBECONFIG=$KC_HUB oc label managedcluster $c cluster.open-cluster-management.io/clusterset=dr-clusterset --overwrite
done

# The set gets a broker namespace, <set>-broker.
KUBECONFIG=$KC_HUB oc apply -f - <<'EOF'
apiVersion: submariner.io/v1alpha1
kind: Broker
metadata: {name: submariner-broker, namespace: dr-clusterset-broker}
spec: {globalnetEnabled: true}
EOF

for c in <your-cluster> <your-dr-cluster>; do
KUBECONFIG=$KC_HUB oc apply -f - <<EOF
apiVersion: submarineraddon.open-cluster-management.io/v1alpha1
kind: SubmarinerConfig
metadata: {name: submariner, namespace: $c}
spec:
  cableDriver: libreswan
  forceUDPEncaps: true
  gatewayConfig: {gateways: 2}
  NATTEnable: false
  loadBalancerEnable: false
---
apiVersion: addon.open-cluster-management.io/v1alpha1
kind: ManagedClusterAddOn
metadata: {name: submariner, namespace: $c}
spec: {installNamespace: submariner-operator}
EOF
done
```

`loadBalancerEnable` must be `false`. With `true`, the gateway's load balancer never gets an address on private-only workers, and it is left behind as a billable orphan.

### Check that the gateways connected

Check that the gateways connected, and on which addresses:

```bash
KUBECONFIG=$KC_PROD oc get gateways.submariner.io -n submariner-operator -o jsonpath=\
'{range .items[?(@.status.haStatus=="active")]}{range .status.connections[*]}{.status} usingIP={.usingIP} rtt={.latencyRTT.average}{"\n"}{end}{end}'
# connected usingIP=10.251.0.32 rtt=1.05ms   <- a private address, no NAT
```

On the lab clusters, the tunnel was `connected` in about 60 seconds and the round-trip time was about 1.05 ms. The two VPCs were in the same region.
<!-- ev: libreswan-connect -->

### Check that the tunnel is encrypted

Run this in the active gateway pod:

```bash
KUBECONFIG=$KC_PROD oc -n submariner-operator exec <active-gateway-pod> -c submariner-gateway -- ipsec trafficstatus
# "submariner-cable-<dr-cluster>-10-251-0-32-v4-0-0" ... type=ESP, inBytes=..., outBytes=...
KUBECONFIG=$KC_PROD oc -n submariner-operator exec <active-gateway-pod> -c submariner-gateway -- ipsec status | grep -E 'nat-traversal|algorithm newest'
# nat-traversal: encapsulation:yes; keepalive:20s
# IKEv2 algorithm newest: AES_GCM_16_256-HMAC_SHA2_512-DH19
# ESP algorithm newest: AES_GCM_16_256-NONE
```

The byte counts in `ipsec trafficstatus` grew between two reads 30 seconds apart.
<!-- ev: libreswan-connect -->

The passive gateway has no tunnel, so `ipsec trafficstatus` is empty there, and its Pluto daemon may report that it is not running. Take the pod name from the gateway marked `active`.

### If a gateway does not connect

In one cross-region build with the IPsec driver, the gateway pods came up healthy but the tunnel occasionally stayed down, with an empty `connections: []` on the passive gateway.
<!-- ev: rtt-30ms-2025 -->
A Submariner add-on that reports healthy but shows no active connection is down, not slow to start. In that build, deleting the gateway pod so that it restarted, then bringing the tunnel up by hand from inside it, worked:

```bash
oc delete pod -n submariner-operator -l app=submariner-gateway
oc exec -n submariner-operator <gateway-pod> -it -- \
  ipsec auto --up submariner-cable-<peer-cluster>-<peer-ip>-v4-0-0
oc exec -n submariner-operator <gateway-pod> -- ipsec trafficstatus
```

Once connected, the round-trip time between the gateways of the two regions was around 30 ms.
<!-- ev: rtt-30ms-2025 -->

## Step 3: Fix the Submariner routing

### Fix the OVN next hop

With Submariner v0.23.1 on OpenShift 4.21, the gateways connect, but no pod can reach the other cluster, not even from a gateway worker. ODF's peering later failed with `failed to dial: context deadline exceeded`.
<!-- ev: ovn-nexthop -->

!!! danger "Connected is not working: fix the OVN next hop, then prove the path"
    Submariner writes its route to the other cluster into the **deprecated `nexthop` column** of an
    OVN `Logical_Router_Policy`. OpenShift 4.21's OVN (26.03) ignores that column, and its `northd`
    log says so:

    ```
    policy uses deprecated column "nexthop", this column is ignored. Please use "nexthops" column instead.
    ```

    So the route never takes effect, and cross-cluster traffic leaves by the worker's **default
    route**, out of its own network card, instead of entering Submariner's tunnel. Fix it on
    **every worker of both clusters**, in each `ovnkube-node` pod's `nbdb` container:

    ```bash
    for kc in $KC_PROD $KC_DR; do
      for p in $(KUBECONFIG=$kc oc get pods -n openshift-ovn-kubernetes -o name | grep ovnkube-node); do
        KUBECONFIG=$kc oc exec -n openshift-ovn-kubernetes $p -c nbdb -- sh -c '
          for u in $(ovn-nbctl --bare --columns=_uuid find logical_router_policy priority=20000 action=reroute); do
            nh=$(ovn-nbctl --bare --columns=nexthop list logical_router_policy $u)
            [ -n "$nh" ] && ovn-nbctl set logical_router_policy $u nexthops="\"$nh\"" \
                         && ovn-nbctl clear logical_router_policy $u nexthop
          done'
      done
    done
    ```

    Setting `nexthops` alone is not enough while `nexthop` is still set. **The fix does not
    survive a gateway failover.** The CronJob in "Repeat the fix every minute, on both clusters" repeats it.

In the lab, moving production's active gateway had these effects:
<!-- ev: gateway-move -->

- Restarting the gateway pod did not undo the fix. The pod came back on the same worker within seconds and kept the active role.
- A real failover undid the fix on both clusters. The standby took over in under 10 seconds, and Submariner then rewrote the old column on every worker of both clusters, although only one cluster's gateway had moved.
- Replication stopped, and the DR policy did not say so. The DRPC kept reporting `Protected=True`.
- Adding a standby gateway back did not undo the fix. Relabelling the worker brought its gateway back as `passive`, and every policy kept `nexthops`.
- Nothing replaced a lost gateway. With the label removed, the cluster ran on one gateway. Neither Submariner nor RHACM labelled another worker, although `gatewayConfig` asks for two.


### Repeat the fix every minute, on both clusters

Without a workaround, any gateway failover silently ends your DR protection until someone re-applies the fix by hand. A worker reload is enough to cause a failover (see [Why are Submariner gateway labels missing after a worker reload?](83-regional-dr-operations.md#why-are-submariner-gateway-labels-missing-after-a-worker-reload)). A failover can also start by itself: the active gateway times out renewing its leadership lease against its own cluster's API (`Failed to renew lease ... context deadline exceeded`, then `Leadership lost`), and the standby takes over.
<!-- ev: gateway-failovers-25sep -->

The workaround is a CronJob that runs every minute and does two things:

- **It repairs the routes.** It changes a policy only when Submariner has written the old
  column, and logs each change.
- **It restarts a gateway whose tunnel never came up.** If the active gateway's connection has
  not been `connected` for over two minutes, it restarts that gateway's pod. The gateway
  stays on the same worker and rebuilds its tunnel.

It may exec into the `ovnkube-node` pods, read `Gateway` objects, and annotate or delete pods
in `submariner-operator`, and nothing else. It replaces a run that is still going, so a run
stuck on an unhealthy worker cannot block it. Apply it to **both** managed clusters, because a
failover on one cluster breaks the routes on both. The manifest, saved as `submariner-ovn-nexthop-fix.yaml`:

```yaml
# Workaround for Submariner 0.23.1 on OpenShift 4.21: Submariner writes its reroute policy into
# OVN's deprecated `nexthop` column, which OVN 26.03 ignores, so cross-cluster traffic stops after
# every gateway failover. Every minute, this CronJob copies `nexthop` into `nexthops` and clears
# `nexthop` in every node's OVN northbound database. See docs/53-disaster-recovery.md, Step 7.
#
# It also watches the active Submariner gateway. After some failovers the tunnel never comes up,
# and the gateway reports its connection as `error` indefinitely. If that lasts more than two
# minutes, the job restarts the active gateway pod, which rebuilds the tunnel on the same worker.
#
# Apply it to BOTH managed clusters. Remove it once Submariner writes `nexthops` itself.
apiVersion: v1
kind: Namespace
metadata:
  name: submariner-ovn-fix
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: ovn-nexthop-fix
  namespace: submariner-ovn-fix
---
# It needs to exec into the ovnkube-node pods, and nothing else.
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: submariner-ovn-nexthop-fix
  namespace: openshift-ovn-kubernetes
rules:
- apiGroups: [""]
  resources: [pods]
  verbs: [get, list]
- apiGroups: [""]
  resources: [pods/exec]
  verbs: [create]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: submariner-ovn-nexthop-fix
  namespace: openshift-ovn-kubernetes
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: submariner-ovn-nexthop-fix
subjects:
- kind: ServiceAccount
  name: ovn-nexthop-fix
  namespace: submariner-ovn-fix
---
# To restart a stuck gateway: read the Gateway status, mark and delete the gateway pod.
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: submariner-ovn-nexthop-fix
  namespace: submariner-operator
rules:
- apiGroups: [submariner.io]
  resources: [gateways]
  verbs: [get, list]
- apiGroups: [""]
  resources: [pods]
  verbs: [get, list, patch, delete]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: submariner-ovn-nexthop-fix
  namespace: submariner-operator
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: submariner-ovn-nexthop-fix
subjects:
- kind: ServiceAccount
  name: ovn-nexthop-fix
  namespace: submariner-ovn-fix
---
apiVersion: batch/v1
kind: CronJob
metadata:
  name: ovn-nexthop-fix
  namespace: submariner-ovn-fix
spec:
  schedule: "* * * * *"
  concurrencyPolicy: Replace   # a run stuck on a sick node must not block the next one
  successfulJobsHistoryLimit: 5
  failedJobsHistoryLimit: 3
  jobTemplate:
    spec:
      backoffLimit: 0
      activeDeadlineSeconds: 50
      template:
        spec:
          serviceAccountName: ovn-nexthop-fix
          restartPolicy: Never
          containers:
          - name: fix
            image: image-registry.openshift-image-registry.svc:5000/openshift/cli:latest
            resources:
              requests: {cpu: 10m, memory: 64Mi}
              limits: {memory: 128Mi}
            command:
            - /bin/bash
            - -c
            - |
              rc=0
              for p in $(oc get pods -n openshift-ovn-kubernetes -l app=ovnkube-node -o name); do
                oc exec -n openshift-ovn-kubernetes "$p" -c nbdb -- sh -c '
                  for u in $(ovn-nbctl --bare --columns=_uuid find logical_router_policy priority=20000 action=reroute); do
                    nh=$(ovn-nbctl --bare --columns=nexthop list logical_router_policy $u)
                    if [ -n "$nh" ]; then
                      ovn-nbctl set logical_router_policy $u nexthops="\"$nh\"" \
                        && ovn-nbctl clear logical_router_policy $u nexthop \
                        && echo "fixed $u nexthops=$nh"
                    fi
                  done' | sed "s|^|$p |" || rc=1
              done

              # The active gateway's connection must be "connected". A failover shows "error" for a
              # few seconds, so act only when the same pod has shown it for over two minutes.
              G=submariner-operator; now=$(date +%s)
              node=$(oc get gateways.submariner.io -n $G -o jsonpath='{.items[?(@.status.haStatus=="active")].metadata.name}')
              st=$(oc get gateways.submariner.io -n $G -o jsonpath='{.items[?(@.status.haStatus=="active")].status.connections[*].status}')
              if [ -n "$node" ]; then
                pod=$(oc get pods -n $G -l app=submariner-gateway --field-selector spec.nodeName=$node -o name | head -1)
                if [ "$st" = connected ]; then
                  oc annotate -n $G $pod submariner-ovn-fix/error-since- >/dev/null 2>&1
                else
                  since=$(oc get -n $G $pod -o jsonpath='{.metadata.annotations.submariner-ovn-fix/error-since}')
                  # Anyone who can patch pods here can write this value, and bash arithmetic runs
                  # command substitutions inside it. Anything but a plain number starts the clock.
                  if ! [[ "$since" =~ ^[0-9]{1,12}$ ]]; then
                    oc annotate --overwrite -n $G $pod submariner-ovn-fix/error-since=$now >/dev/null
                    echo "gateway $node connection '$st': watching"
                  elif [ $((now - since)) -gt 120 ]; then
                    oc delete -n $G $pod --wait=false && echo "restarted $pod: connection '$st' for $((now - since))s"
                  fi
                fi
              fi
              exit $rc
```

Apply it to both clusters:

```bash
for kc in $KC_PROD $KC_DR; do
  KUBECONFIG=$kc oc apply -f submariner-ovn-nexthop-fix.yaml
done

# A run that repaired something logs one "fixed" line per policy
KUBECONFIG=$KC_PROD oc -n submariner-ovn-fix logs -l job-name --prefix | grep fixed
```

With the CronJob in place, the routes were repaired within a minute on the two gateway moves that were watched, out of three. In the logged run, a failover that broke all six policies was repaired by the next run, and the path check passed.
<!-- ev: cronjob-moves -->
Repairing the routes did not restart replication after the first of the three moves. The DR mirror daemon stopped working with no error, and restarting it cleared the stall. Replication carried on after the third move.
<!-- ev: cronjob-moves -->

Remove the CronJob once Submariner writes the `nexthops` column itself.

The route agent has a second, smaller fault. On the worker whose pod subnet is `172.23.0.0/24`, it sets routing table `150`'s default route to `172.23.0.0` instead of `172.23.0.1`, so host-network traffic from that worker to the other cluster fails. See [Why can't one worker reach the other cluster from its host network?](83-regional-dr-operations.md#why-cant-one-worker-reach-the-other-cluster-from-its-host-network).

### Prove the path with a real connection

Run this test after Part 3, from a worker that is not a gateway. Use the other cluster's `ocs-provider-server` Globalnet address, which exists after the ODF disaster recovery setup in [Part 3](81-regional-dr-protect-a-vm.md):

```bash
KUBECONFIG=$KC_DR oc get globalingressips -n openshift-storage ocs-provider-server   # e.g. 242.1.255.253

KUBECONFIG=$KC_PROD oc run path-test -n openshift-storage --rm -i --restart=Never \
  --image=registry.access.redhat.com/ubi9/ubi \
  --overrides='{"spec":{"nodeName":"A_NON_GATEWAY_WORKER"}}' -- \
  bash -c "timeout 8 bash -c '</dev/tcp/242.1.255.253/50051' && echo OK || echo FAIL"
```

If it fails, capture on the gateway worker while you retry. With the `vxlan` driver, a healthy connection appears on `vxlan-tunnel`. A broken one leaves by `eth0`, with its source rewritten to the worker's own address, which is the default route and not your private tunnel:

```bash
KUBECONFIG=$KC_PROD oc debug node/GATEWAY_WORKER -- chroot /host \
  timeout 40 tcpdump -ni any -c 20 "tcp and host 242.1.255.253"
```

## Switch an existing cluster set from vxlan to libreswan

Patch the `SubmarinerConfig` of each managed cluster on the hub. The hub applies it to the Submariner resource on the managed cluster and replaces the two gateway pods:

```bash
for c in <your-cluster> <your-dr-cluster>; do
  KUBECONFIG=$KC_HUB oc -n $c patch submarinerconfigs.submarineraddon.open-cluster-management.io submariner \
    --type merge -p '{"spec":{"cableDriver":"libreswan","forceUDPEncaps":true}}'
done
```

On the lab clusters, both gateway pods were new within 60 seconds, and the active gateway showed `connected` with `cable: libreswan`. The DR policy stayed `Validated=True`, the mirror peer stayed `ExchangedSecret`, both storage cluster peers stayed `Peered`, and the volume replication on prod kept its 5-minute sync. The DR group's `Protected` condition read `False` and then `True` again within 9 minutes of the switch.
<!-- ev: libreswan-switch -->

## Alternative: the vxlan cable driver

`vxlan` is the other cable driver. Use it only on a private network. Red Hat's RHACM documentation ([cable driver](https://docs.redhat.com/ko/documentation/red_hat_advanced_cluster_management_for_kubernetes/2.13/html/networking/cable-driver), Korean edition) says not to use the VXLAN cable driver over public networks, because it is not encrypted, and to use it on private networks to avoid double encryption. [Submariner's own documentation](https://submariner.io/getting-started/architecture/gateway-engine/) says "VXLAN connections are unencrypted by design". Over a private Transit Gateway that can be a choice. It does not encrypt the replication data between the two clusters.

In the `SubmarinerConfig` of Step 2, set `cableDriver: vxlan` and remove `forceUDPEncaps`:

```yaml
spec:
  cableDriver: vxlan
  gatewayConfig: {gateways: 2}
  NATTEnable: false
  loadBalancerEnable: false
```

On the lab clusters, with `vxlan`, the tunnel was `connected` with `cable: vxlan` and a round-trip time of about 1.1 ms.
<!-- ev: vxlan-run -->

## Detect and recover from a stopped replication

This section applies after [Part 3](81-regional-dr-protect-a-vm.md): it uses the DRPC, the `ocs-provider-server` Globalnet address and the `rook-ceph-rbd-mirror` pod that Part 3 creates.

In the lab, the DRPC kept reporting `Protected=True` while replication had stopped.
<!-- ev: gateway-move -->
Read the last sync time instead, and compare it with your sync interval:

```bash
KUBECONFIG=$KC_HUB oc get drpc -A -o custom-columns=NAME:.metadata.name,LAST_SYNC:.status.lastGroupSyncTime
```

Gateway failovers that nobody started left the tunnel installed but carrying no traffic after one, and left the new active gateway without a tunnel device after another. The DRPC reported `Protected=True` throughout. Restarting the active gateway pod on each cluster brought the tunnel up within a minute, and the next sync completed.
<!-- ev: gateway-failovers-25sep -->

If the alert fires, check each active gateway's connection:

```bash
oc get gateways.submariner.io -n submariner-operator \
  -o jsonpath='{.items[?(@.status.haStatus=="active")].status.connections[*].status}'
```

If either says `error`, restart that cluster's active gateway pod. If both say `connected` and the routes are repaired, restart the DR cluster's mirror daemon:

```bash
KUBECONFIG=$KC_DR oc -n openshift-storage delete pod -l app=rook-ceph-rbd-mirror
```

Before you restart the mirror daemon, test the path from its own pod. A change on the DR cluster that restarted the `ovnkube-node` pods on every worker once left the mirror daemon unable to reach production's Ceph monitors. Both gateways still said `connected`, the OVN next hops were correct, and the gateway worker itself could reach production. Only traffic from the other two workers was lost, and the mirror daemon ran on one of them. Restarting DR's active gateway pod brought the path back. The test is:
<!-- ev: mirror-path-19-09 -->

```bash
KUBECONFIG=$KC_DR oc -n openshift-storage exec deploy/rook-ceph-rbd-mirror-a -c rbd-mirror -- \
  bash -c 'timeout 3 bash -c "</dev/tcp/<prod mon globalnet IP>/3300" && echo ok || echo FAIL'
```

Restarting the route agents and Globalnet did not help in the case that broke. Repeats of the same change did not break the path, and neither did ten plain restarts of all three `ovnkube-node` pods, nor six cycles of route advertisement on and off, with and without a routed network and a VPC route. Counting all of these, the path broke once in 27 restarts.
<!-- ev: mirror-path-19-09 -->
<!-- ev: ovnkube-restarts-ten -->
<!-- ev: route-adv-three -->
<!-- ev: route-adv-routed -->

One replication stop lasted at least eight days. The hub still showed `Protected=True`, the volume group reported `Replicating=Unknown` with "starting replay", both gateways said `connected`, and the next-hop CronJob completed every minute. The path test failed from the DR mirror pod to all three production Ceph monitors, and a test to production's `ocs-provider-server` failed from all three DR workers. From the gateway worker, `ping` to production's tunnel address and to its underlay address worked. These restarts cleared it, in order:
<!-- ev: second-stop-16oct -->

| Step | Result |
|---|---|
| Restart DR's active gateway pod | No change. Path test still failed. |
| Restart production's active gateway pod | Path test from the DR mirror pod to the monitors passed. |
| Restart DR's mirror daemon (`oc -n openshift-storage delete pod -l app=rook-ceph-rbd-mirror`) | Mirror status updated again within minutes, and 5-minute snapshots landed again. |
| Restart production's mirror daemon | No visible change. |

Table: Restarts that cleared one replication stop

A Relocate that started during that stop did not finish when replication came back, although replication had been healthy for 25 minutes. Production's storage driver called `DemoteVolume` about once a minute and got `volume/volume group has not been demoted, yet!`. The Ceph group was still primary, and the group status said "local group is primary". Running `rbd mirror group demote <pool>/<group>` once, from the Ceph tools pod on production, answered "Group demoted to non-primary". About five minutes later the DRPC showed `Completed`, and the VM ran on the DR cluster. To get the tools pod, set `spec.enableCephTools: true` on the `StorageCluster`.
<!-- ev: relocate-stuck-demote -->

## Clean up

Do not remove Submariner after the ODF disaster recovery setup in [Part 3](81-regional-dr-protect-a-vm.md). Removing it takes Ceph down on both clusters.

## Where these come from

IBM statements on this page come from its ODF Regional DR set for Red Hat OpenShift on IBM Cloud: [setup](https://cloud.ibm.com/docs/openshift?topic=openshift-openshift_odf_rdr_roks). Red Hat statements come from Red Hat Advanced Cluster Management for Kubernetes: [configuring Submariner](https://docs.redhat.com/ja/documentation/red_hat_advanced_cluster_management_for_kubernetes/2.14/html/networking/configuring-submariner) (version 2.14) and the [cable driver](https://docs.redhat.com/ko/documentation/red_hat_advanced_cluster_management_for_kubernetes/2.13/html/networking/cable-driver) page (version 2.13). The gateway engine statement comes from [Submariner's documentation](https://submariner.io/getting-started/architecture/gateway-engine/).

## Next steps

- [Part 3: protect a VM](81-regional-dr-protect-a-vm.md) installs the DR operators, sets up ODF, creates the DR policy and protects a VM.
- [Running Regional DR](83-regional-dr-operations.md) covers known problems and their fixes.
