# Recover RackWare DR onto a primary UDN and back
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 dr-cluster=rovs-dr note="Part 2 run on one cluster, rovs-test-cluster; Part 2 also run across clusters with the target on rovs-dr, this project's own DR cluster, in a second attempt planned with the Regional DR session. Run by this series' RackWare proof of concept (25-27 September 2026). Part 1 is on page 65. The next-hop drain and reboot test ran on rovs-prod on 2026-10-08." -->
<!-- style: v1 danger=4 reason="a failed Windows pause still leaves an incomplete image, route advertisement restarts networking on every worker, failback overwrites the source, and the first cross-cluster rollout stopped DR replication" -->

Recover a Linux machine with RackWare onto a primary UDN that needs no VPC network interface per machine, fail back, and repeat it across two clusters.

By the end of this page you have a Linux source recovered onto a machine on a primary user-defined network, reached through VPC routes, and failed back.

![Diagram: the RMM in its subnet reaches a target on a primary Layer 2 network through three VPC routes whose next hop is a worker.](images/122/primary-udn.drawio.svg)

[Download the diagram](images/122/primary-udn.drawio.svg) to edit it in draw.io.

The diagram shows the RMM, `192.168.200.10`, in the RMM subnet `192.168.200.0/24` in the VPC. The VPC routing table has one route per zone, in `eu-de-1`, `eu-de-2` and `eu-de-3`, named `udn-dr-eu-de-1`, `udn-dr-eu-de-2` and `udn-dr-eu-de-3`. Each route has the destination `172.16.252.0/24`, the action `deliver` and a worker's address as its next hop. On the cluster, the worker is the next hop. The workers' security group, which is shared across the cluster, has a rule that allows TCP 22 from `192.168.200.0/24`. The `RouteAdvertisements` object `ra-udn-dr` selects the network by the label `udn-dr`. The namespace `rackware-udn-dr` holds the primary Layer 2 network `cudn-rackware-dr`, `172.16.252.0/24`, and the target `rackware-udn-tgt`. The target uses the `l2bridge` binding on the primary network, takes its address from the OVN DHCP server, and has a 30 GiB root disk and a 40 GiB blank disk.

## The series

- [65 -- Pause an application for RackWare DR snapshots](65-rackware-dr-quiesce-and-primary-udn.md) -- Part 1: pause the application for RackWare's snapshot, with MariaDB and Windows examples.
- [122 -- Recover RackWare DR onto a primary UDN and back](122-rackware-recover-onto-a-primary-udn-and-back.md) -- Part 2: recover onto a primary UDN, fail back, and repeat it across two clusters.

## Terms used in this tutorial

- **RMM**: the RackWare server that holds the images and runs the syncs and failovers. The `rw` commands and the job logs in this tutorial are on the RMM.
- **Image**: the copy of the source machine that RackWare keeps on the RMM. Each sync adds a version to it.
- **Failover group**: the RackWare object that performs the failover and the failback.
- **LVM** (Logical Volume Manager): the volume layer that gives RackWare a snapshot of the source. A volume group is LVM's pool of disk space.
- **neoramfs**: RackWare's own boot environment, which RackWare reboots the target into.
- **UDN** (user-defined network): a network defined in the cluster. A **primary** UDN replaces the pod network of the machines on it.
- **OVN**: the cluster's network layer. Its own DHCP server gave the machine on the UDN its address, gateway, resolver and MTU.
- **Route advertisement**: a setting in the cluster's network operator, with the `RouteAdvertisements` object, that makes a network reachable from outside. Turning it on restarts networking on every worker.
- **FRR**: the provider chosen when route advertisement is turned on. The DR cluster needs an `FRRConfiguration`.
- **Submariner**: a cross-cluster DR link. Regional DR replication runs over it.

## Part 2: Recover onto a Primary UDN, and Back

You end with a Linux source recovered onto a machine that needs **no VPC virtual network interface of its own**, reached through VPC routes, and failed back.

The whole machine, about 35 GB, failed over in **381 s** and failed back in **157 s**. The source had a 33 GB data volume on a second disk. Before that disk was added, the same recovery took 2m 08s.

Every other target in chapter 64 needs one VPC virtual network interface per machine, reserved in advance. Here you build four objects once per DR network, and **nothing per machine**:

Table: What is built once per DR network and what per machine

| Once per DR network | Once per machine |
|---|---|
| A primary Layer2 `ClusterUserDefinedNetwork` | **Nothing** |
| A `RouteAdvertisements` object for it | |
| VPC custom routes, one per zone | |
| One security group rule, if your RMM is outside `10.0.0.0/8` and `172.16.0.0/12` | |

!!! danger "It depends on route advertisement, and IBM may not support it"
    **Route advertisement must already be on in the cluster's network operator.** Check:

    ```sh
    oc get network.operator cluster -o jsonpath='{.spec.defaultNetwork.ovnKubernetesConfig.routeAdvertisements}'
    ```

    It must print `Enabled`. **If it does not, stop.** Turning it on restarts networking on every worker. On a cluster that runs other work, that decision belongs to the cluster's owner. [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md) covers the setting.

    **IBM's pages disagree.** The two pages say:

    - [Selecting a container network interface](https://cloud.ibm.com/docs/openshift?topic=openshift-cni) says: "Layer2 and layer3 user defined networks (UDN) are not supported with workloads that use DHCP, such as OpenShift Virtualization VMs."
    - [Configuring Layer 2 primary UDN for Red Hat OpenShift Virtualization](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-layer-2-primary-udn-examples-for-red-hat-openshift-virtualization) documents exactly this: a Layer 2 primary network for OpenShift Virtualization VMs, with BGP route advertisement or static routes to VPC subnets. It says: "By default, virtual servers on Layer 2 primary networks receive IP addresses through DHCP."

    So IBM [documents the pattern](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-layer-2-primary-udn-examples-for-red-hat-openshift-virtualization) on the Virtualization Solutions page, and the [older networking page](https://cloud.ibm.com/docs/openshift?topic=openshift-cni) says the opposite. The machine in this run took its address, gateway, resolver and MTU from OVN's own DHCP server, and RackWare recovered onto it, so it worked in this run. Which IBM page governs support was not found.

### What you build, and what you must remove afterwards

Table: Objects to build, their scope, and whether to remove them

| Build | Scope | Remove |
|---|---|---|
| Namespace labelled for a primary network | Yours | Yes |
| `ClusterUserDefinedNetwork`, Layer2, primary | Selects your namespace only | Yes |
| `RouteAdvertisements` for it | Selects your network by label | Yes |
| **A rule on the workers' security group**: TCP 22 from the RMM's subnet | **Shared, cluster-wide** | **Yes -- do not forget** |
| **Three routes in the VPC's routing table**, one per zone | **Shared** | **Yes** |

### Values

```sh
RMM=192.168.200.10   RMM_CIDR=192.168.200.0/24
SRC=rackware-src     SRC_IP=192.168.200.20
TGT=rackware-udn-tgt
NS=rackware-udn-dr
UDN_CIDR=172.16.252.0/24
IMG=rackware-src-IMG
GROUP=spike-fg
WORKER_SG=<the cluster workers' security group id>
VPC=<the cluster's VPC id>
RT=<the VPC routing table id>
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }
```

### Step 1: Create the namespace and the network

The label must be on the namespace **when it is created**. An admission policy refuses `oc label` afterwards.

```sh
oc apply -f - <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: $NS
  labels:
    k8s.ovn.org/primary-user-defined-network: ""
EOF

oc apply -f - <<EOF
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: cudn-rackware-dr
  labels:
    udn-dr: "true"
spec:
  namespaceSelector:
    matchExpressions:
    - key: kubernetes.io/metadata.name
      operator: In
      values:
      - $NS
  network:
    topology: Layer2
    layer2:
      role: Primary
      ipam:
        lifecycle: Persistent
      subnets:
      - $UDN_CIDR
EOF

oc get clusteruserdefinednetwork cudn-rackware-dr -o jsonpath='{.status.conditions}' | python3 -m json.tool
```

Wait for both conditions to be true.

**Use a label of your own**, like `udn-dr` in the manifest. A shared label such as `advertise: "true"` may already be selected by someone else's `RouteAdvertisements` object.

### Step 2: Make the network reachable

```sh
oc apply -f - <<'EOF'
apiVersion: k8s.ovn.org/v1
kind: RouteAdvertisements
metadata:
  name: ra-udn-dr
spec:
  networkSelectors:
  - networkSelectionType: ClusterUserDefinedNetworks
    clusterUserDefinedNetworkSelector:
      networkSelector:
        matchLabels:
          udn-dr: "true"
  advertisements:
  - PodNetwork
  nodeSelector: {}
  frrConfigurationSelector: {}
EOF

oc get routeadvertisements ra-udn-dr -o jsonpath='{.status.status}'
```

The object must say `Accepted`. Without it nothing outside the network can reach the machine, not even its own worker.

Then let the RMM's subnet reach the workers on SSH. **Record the rule's ID. Step 9 deletes it.**

```sh
ibmcloud is security-group-rule-add "$WORKER_SG" inbound tcp --remote $RMM_CIDR \
    --port-min 22 --port-max 22 --output JSON
```

**Port 22 only, and only from the RMM's subnet.** This security group is cluster-wide and IBM creates it. IBM's page [Creating and managing VPC security groups](https://cloud.ibm.com/docs/openshift?topic=openshift-vpc-security-group-manage) says you can change the rules of the security groups applied to the cluster, and shows how to add inbound rules to the cluster's default worker security group with the CLI. It does not discuss a rule for this purpose. Without the rule the RMM can ping the machine but cannot open a connection to it.

## Build the target and the routes

Steps 3 to 5 continue Part 2.

### Step 3: Build the target machine

The target has the same shape as the source: RHEL 9, 2 cores, 4 GiB, **BIOS** firmware, and a 30 GiB root disk. A smaller root disk leaves the DataVolume at `Pending`. Add a blank second disk **at least as large as the source's data disk**, because RackWare builds the LVM volume group on it.

**Use the `l2bridge` binding on the single default interface, and no network beyond the default pod one.** The primary UDN replaces the pod network, and OVN gives the address by DHCP. This is the manifest that was run:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: rackware-udn-tgt
  namespace: rackware-udn-dr
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: rackware-udn-tgt-root
    spec:
      sourceRef:
        kind: DataSource
        name: rhel9
        namespace: openshift-virtualization-os-images
      storage:
        resources:
          requests:
            storage: 30Gi
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  - metadata:
      name: rackware-udn-tgt-lvm
    spec:
      source:
        blank: {}
      storage:
        resources:
          requests:
            storage: 40Gi
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  template:
    metadata:
      labels:
        kubevirt.io/domain: rackware-udn-tgt
    spec:
      domain:
        cpu:
          cores: 2
        memory:
          guest: 4Gi
        firmware:
          bootloader:
            bios: {}
        devices:
          disks:
          - name: rootdisk
            bootOrder: 1
            disk:
              bus: virtio
          - name: cloudinit
            disk:
              bus: virtio
          - name: rackware-udn-tgt-lvm
            serial: rackware-udn-tgt-lvm
            disk:
              bus: scsi
          interfaces:
          - name: default
            binding:
              name: l2bridge
            model: virtio
      networks:
      - name: default
        pod: {}
      volumes:
      - name: rootdisk
        dataVolume:
          name: rackware-udn-tgt-root
      - name: rackware-udn-tgt-lvm
        dataVolume:
          name: rackware-udn-tgt-lvm
      - name: cloudinit
        cloudInitNoCloud:
          userData: |
            #cloud-config
            hostname: rackware-udn-tgt
            ssh_pwauth: false
            disable_root: false
            users:
            - name: root
              ssh_authorized_keys:
              - <your public key>
              - <the RMM's public key>
            packages:
            - lvm2
            runcmd:
            - touch /srv/UDN-TARGET-MARKER
            - sync
```

The marker file means a target that only boots cannot be mistaken for a successful recovery. Save the manifest as `udn-tgt.yaml`, fill in the keys, and apply it. Read the RMM's key with `ssh -i $KEY root@$RMM cat /root/.ssh/id_rsa.pub`. Then record the address and the worker:

```sh
oc apply -f udn-tgt.yaml
oc get vmi $TGT -n $NS -o wide
```

### Step 4: Add the VPC routes

Add one route per zone, with the next hop set to a worker's address. The route does not have to follow the machine, but it must point at a worker that exists.

```sh
ROUTE_IDS=""
for z in eu-de-1 eu-de-2 eu-de-3; do
  ID=$(ibmcloud is vpc-routing-table-route-create "$VPC" "$RT" \
    --zone "$z" --destination $UDN_CIDR \
    --action deliver --next-hop <worker ip> --name udn-dr-$z --output json | jq -r .id)
  ROUTE_IDS="$ROUTE_IDS $ID"
done
echo $ROUTE_IDS
```

**Record the three route IDs.** Step 9 deletes them by ID.

What happens to the route when its worker is drained or fails was measured with route advertisement on and the target on a worker that was not the next hop. The full table is in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md#ecmp-measured). In short:

- **Draining** the next-hop worker cost nothing: all 286 probes, taken before, during and after the drain, succeeded. A drained worker keeps forwarding.
- **Rebooting** the next-hop worker cut the machine off for about five and a half minutes. It came back without any change.
- With **two routes** to two workers, the same reboot cost no connections.

One next hop is one point of failure while that worker is down, and the pattern needs a second route if that matters. Two routes in the same zone were accepted.
<!-- ev: next-hop-drain -->

### Step 5: Prove the RMM can reach it, before involving RackWare

```sh
r "ping -c 3 <target address>; ssh -o StrictHostKeyChecking=no root@<target address> 'hostname; ls /srv'"
```

**Both must work.** If ping works and SSH does not, the security group rule from step 2 did not take effect, and nothing after this can work. If needed, clear a stale host key first with `ssh-keygen -R <address>` on the RMM.

## Fail over

Steps 6 and 7 continue Part 2.

### Step 6: Point RackWare at it, then fail over

```sh
r "rw host discover <target address> -n $TGT --os linux --type target --source $SRC
   rw host modify $SRC --target $TGT --sync-type stage12
   rw host show $SRC | head -6
   rw failover-group show $GROUP"
```

Check that the group is `Idle` and that its profiles exist. Then refresh the image and fail over:

```sh
r "rw image sync $SRC --image $IMG"
date -u +%FT%TZ
r "rw failover-group failover $GROUP"
```

The image refresh took 27 s and the failover 381 s. **Watch the RMM's job log, not the cluster**, because nothing new is created in the cluster:

```sh
r 'grep -a "SyncState change" /var/log/rackware/by-jobid/*.log | tail'
```

The step to watch is RackWare rebooting the machine into its own boot environment, `neoramfs`, which then needs an address from OVN's DHCP server:

```
11:52:39  SYNC_STATE_DEPLOYING_MICROKERNEL => SYNC_STATE_REBOOTING_TO_MICROKERNEL
11:52:46  SYNC_STATE_REBOOTING_TO_MICROKERNEL => SYNC_STATE_EXAMINING_MICROKERNEL
```

That took seven seconds. If nothing moves for five minutes after the reboot line, the boot environment has no network. Stop there rather than waiting for a timeout.

### Step 7: Check the recovery

```sh
r "ssh -o StrictHostKeyChecking=no root@<target address> \
   'hostname; cat /etc/machine-id; ls /srv; md5sum /srv/testdata/*.bin; uptime'"
```

Table: Checks that show the recovery worked

| Check | What proves it worked |
|---|---|
| Hostname | The source's |
| `/etc/machine-id` | The source's |
| `/srv/UDN-TARGET-MARKER` | **Gone** |
| Checksums of the test files | Match the source |
| Address | Unchanged, still from OVN by DHCP |
| Cluster objects | The same machine and the same claim. Nothing new |

The recovered machine had the source's hostname and machine ID, all seven checksums matched, 102,117 files matched, and the marker was gone.

**Optionally, check it still moves.** Migrate the recovered machine to a worker the route does not name, and ping it:

```sh
virtctl migrate $TGT -n $NS
oc get vmi $TGT -n $NS -o wide
r "ping -c 3 <target address>"
```

In a run of the same pattern, 1 reply was lost out of 52, and SSH worked straight afterwards.

## Fail back and clean up

Steps 8 and 9 continue Part 2.

### Step 8: Fail back

**First, give the recovered volume group free space.** RackWare builds it with zero free extents on this network too. Without free space, failback stops at `Prt Fallen Back` and shows no error. Use the commands from [64, Part 2 step 6](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md#step-6-make-the-recovered-machine-able-to-fail-back), with the target's address. `vg_bulk` was extended into the unused 7.5 GB.

Then fail back:

```sh
r "rw failover-group fallback $GROUP"
r "rw failover-group show $GROUP"     # until 'Idle'
```

Failback took 157 s. The source rebooted, kept its hostname, machine ID and both addresses, and held the change made on the DR side. Check the source as in 64 Part 2 step 9.

!!! danger "Failback overwrites the source"
    Anything written on the source after the last image sync is lost.

### Step 9: Put everything back, then check the shared items are gone

```sh
# RackWare
r "rw failover-group complete-failover $GROUP
   rw host modify $SRC --target <usual target> --sync-type stage12
   rw host delete $TGT
   rw failover-group show $GROUP"

# the cluster
oc delete vm $TGT -n $NS
oc delete routeadvertisements ra-udn-dr
oc delete clusteruserdefinednetwork cudn-rackware-dr
oc delete ns $NS

# the VPC routes, by the IDs recorded in step 4
for id in $ROUTE_IDS; do
  ibmcloud is vpc-routing-table-route-delete "$VPC" "$RT" $id -f
done

# the shared security group rule -- do not forget this one
ibmcloud is security-group-rule-delete "$WORKER_SG" <rule id> -f
```

The output shows `Route <id> is deleted.` once per route, and `Rule <id> is deleted.`

Then check. Both commands must print nothing:

```sh
ibmcloud is vpc-routing-table-routes "$VPC" "$RT" --output json |
  jq -r --arg c $UDN_CIDR '.[]|select(.destination==$c)|.name'
ibmcloud is security-group-rules "$WORKER_SG" --output json |
  jq -r --arg c $RMM_CIDR '.[]|select(.remote.cidr_block==$c)|.id'
```

### If something goes wrong

Table: Symptoms and their causes in Part 2

| You see | Cause |
|---|---|
| Ping works, SSH does not | The workers' security group rule is missing |
| Nothing answers, even from the worker | The `RouteAdvertisements` object is missing or not `Accepted` |
| Failback stops at `Prt Fallen Back` | Step 8's free-space step was skipped |

## Across two clusters

Part 2 was run across two clusters, with the target on the DR cluster and the RMM and source on the other. Both clusters are in Frankfurt, so **these timings are over a same-region link**.

Table: Cross-cluster timings and results

| Step | Time | Result |
|---|---|---|
| RMM to target, across the transit gateway | -- | Ping and SSH to the target first time |
| Image refresh | 22 s | |
| **Failover**, the whole machine, about 35 GB | **365 s** | The source's hostname, machine ID, all eight checksums and 102,117 files; the target's marker gone; the target's UDN address kept |
| Extend the volume group | -- | Needed again: zero free space as built |
| **Failback** | **462 s** | The source kept its identity and both its addresses, and held the change made on the DR side |

Failback took longer than on one cluster (157 s), mostly in its last phase, `FlBk Relsng`.

The recovered machine still needs **no VPC interface of its own**. Across clusters the DR side needs three things more than steps 1 to 9.

!!! danger "If the DR cluster runs Submariner, or any other cross-cluster DR link, plan this with whoever owns that link"
    Turning route advertisement on restarts `ovnkube-node` on every worker. **On the DR cluster that [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md) builds, the first rollout silently stopped Regional DR replication for about 35 minutes**, while Submariner still reported `connected`. Restarting the active `submariner-gateway` pod fixed it.

    **The second rollout needed no restart.** It was planned with the owner of the DR link, who checked the real replication path after every change and confirmed every few minutes that DR syncs were still landing. **One of five** route-advertisement rollouts on that cluster broke the Submariner path -- the first -- and four did not.
    <!-- ev: submariner-rollouts -->

    **Check the thing that uses the link, not the link's status.** For Regional DR, that means the replication path and the `Replicating` condition. The Submariner connection status is not enough.

**1. Turn route advertisement on in the DR cluster's network operator**, with the FRR provider, as [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md) describes. `ovnkube-node` settled in 80 s.

**2. Give the DR cluster an `FRRConfiguration`.** Without one, the `RouteAdvertisements` object stays `Not Accepted: no FRRConfigurations selected`. A router with no neighbour is refused too, with `has no VRF matching the RouteAdvertisements target VRF`. This one worked. Its neighbour is in the TEST-NET documentation range, so it never comes up, and the object advertises nothing of its own:

```yaml
apiVersion: frrk8s.metallb.io/v1beta1
kind: FRRConfiguration
metadata: {name: <yours>, namespace: openshift-frr-k8s}
spec:
  bgp:
    routers:
    - asn: 65000
      neighbors:
      - {address: 192.0.2.1, asn: 65001, ebgpMultiHop: true}   # TEST-NET: never comes up
  nodeSelector: {}
```

Then check that OVN advertises **only your network**:

```sh
oc get frrconfiguration -n openshift-frr-k8s -o json |
  jq -r '.items[]|"\(.metadata.name) \([.spec.bgp.routers[]?.prefixes[]?]|join(","))"'
```

OVN generated one `FRRConfiguration` per worker, each advertising only the UDN's range.

**3. Put two routes in the DR VPC, not one.** One goes in the default routing table. The other goes in a table for traffic arriving from the transit gateway:

```sh
ibmcloud is vpc-routing-table-route-create <dr vpc> <default table> --zone <zone> \
    --destination <udn cidr> --action deliver --next-hop <worker ip> --name <name>
IRT=$(ibmcloud is vpc-routing-table-create <dr vpc> --name <name> \
    --transit-gateway-ingress true --advertise-routes-to transit_gateway --output json | jq -r .id)
ibmcloud is vpc-routing-table-route-create <dr vpc> $IRT --zone <zone> \
    --destination <udn cidr> --action deliver --next-hop <worker ip> --advertise true --name <name>
```

With both routes in place, the RMM in the other VPC reached the machine first time. **Do not add a second route for the same destination in another zone to the table that advertises to the transit gateway.** IBM says two ECMP routes in different zones, advertised to a transit gateway, do not work as ECMP: [Why are my ECMP routes not working?](https://cloud.ibm.com/docs/vpc?topic=vpc-rt-ts-ecmp). The two-route test in step 4 used one zone and no advertisement, so it does not show that two routes work in this DR setup. The DR workers' security group also needs step 2's rule: TCP 22 from the RMM's subnet.

**Removing it:** delete both routes, then the ingress table (`vpc-routing-table-route-delete`, then `vpc-routing-table-delete`), the security group rule, the `FRRConfiguration`, and the other objects from step 9. Then turn route advertisement off again. After it was turned off, the replication path stayed healthy, DR syncs kept landing, and no gateway restart was needed. **One harmless leftover** stays on every worker: an `ip rule` at priority 1000, `lookup [l3mdev-table]`. The kernel adds it once any VRF has existed, and it sits after Submariner's own rules.

## Where these come from

- [Selecting a container network interface](https://cloud.ibm.com/docs/openshift?topic=openshift-cni), IBM.
<!-- ev: series-level-sources -->
- [Configuring Layer 2 primary UDN for Red Hat OpenShift Virtualization](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-layer-2-primary-udn-examples-for-red-hat-openshift-virtualization), IBM.
- [Creating and managing VPC security groups](https://cloud.ibm.com/docs/openshift?topic=openshift-vpc-security-group-manage), IBM.
- [Why are my ECMP routes not working?](https://cloud.ibm.com/docs/vpc?topic=vpc-rt-ts-ecmp), IBM.

## Next steps

- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- the cross-cluster procedures.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what these results mean for a DR design.
- [21 -- Choose and configure CUDN and UDN networks on ROVS](21-understanding-cudn-and-udn.md) -- primary and secondary networks.
