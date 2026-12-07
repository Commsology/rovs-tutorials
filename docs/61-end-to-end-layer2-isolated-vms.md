# Run two VMs on an isolated Layer 2 network on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-11 -->
<!-- style: v1 -->

Create two VMs on a Layer 2 secondary CUDN on ROVS, place them on different nodes, and show that they ping each other but cannot reach the internet.

- Both VMs share a single Layer 2 broadcast domain stretched across nodes via Geneve tunnels.
- There is no router pod and no localnet bridge. Traffic stays inside the overlay.
- `ping 192.168.200.11` from vm-alpha succeeds.
- `ping 1.1.1.1` from either VM fails, because there is no path out.

This is the key difference between a Layer 2 secondary network and localnet: the secondary network is a pure overlay with no path to the VPC or the outside world. No NNCP, no VNI and no VPC resources are required. The tutorial needs only the CUDN and two VMs.

![Diagram: two VMs on two nodes share one isolated Layer 2 segment, joined by a Geneve tunnel, with no gateway, no VPC and no internet.](images/61/l2-two-nodes.drawio.svg)

[Download the diagram](images/61/l2-two-nodes.drawio.svg) to edit it in draw.io.

The diagram shows the two VMs on two nodes. They share one Layer 2 segment, 192.168.200.0/24, stretched across the nodes by a Geneve tunnel. The segment has no gateway, no VPC connection and no internet path.

## Terms used in this tutorial

- **CUDN** (ClusterUserDefinedNetwork): a cluster-scoped network object. It is not confined to your namespace the way an ordinary object is. A **secondary CUDN** is one with `role: Secondary`.
- **Layer 2**: a network type in which the VMs share one broadcast domain, here 192.168.200.0/24.
- **Secondary network**: an interface on a VM that is not its primary one. A **primary** network is one where the segment is the pod's primary network.
- **North-south** and **east-west**: north-south traffic goes on or off the segment. East-west traffic stays inside the segment.
- **Geneve tunnel**: the tunnel that carries traffic between the nodes for the Layer 2 CUDN. OVN manages it.
- **OVN**: the networking layer that manages the overlay and the Layer 2 CUDN.
- **NAD** (NetworkAttachmentDefinition): the object in the project namespace that corresponds to the CUDN.
- **IPAM** (IP address management): disabled for this CUDN. The tutorial assigns the IPs manually through cloud-init.
- **cloud-init**: the first-boot configuration that sets each VM's IP address.
- **NNCP** (NodeNetworkConfigurationPolicy): node network configuration. Not needed in this tutorial.
- **VNI** (virtual network interface): a VPC resource. Not needed in this tutorial.
- **ODF** (OpenShift Data Foundation): the storage that provides the VM disks.

## How to read the output blocks

A block shown with a `$` prompt or introduced as captured is real output, with account and node-ID prefixes left as printed (ROVS node names are opaque IDs, not customer-identifying). Every output block on this page is a real capture. None is illustrative.

## What `role: Secondary` limits

Red Hat's UDN support matrix marks *north-south traffic* unsupported for Layer 2 and Layer 3 **secondary** networks and supported for **primary** ones. A `role: Primary` Layer 2 UDN is therefore **not** closed in this way. It has SNAT egress to the VPC and the internet. Do not carry the conclusion of this tutorial across to a primary network. See [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md), Step 10.

The tutorial shows that the segment has no *route* off itself. It does **not** show a filtered segment. Nothing on ROVS polices traffic between VMs inside it. See [Why This Matters](#why-this-matters) before using it as a security boundary.

## Before you begin

- A working ROVS cluster with at least two worker nodes (see [02a -- Check storage, templates and health of a ROVS cluster](02a-check-storage-templates-and-health-of-a-rovs-cluster.md)).
- The `oc` and `virtctl` CLIs installed.
- ODF storage healthy, with the **`ocs-storagecluster-ceph-rbd-virtualization`** StorageClass present. Check with `oc get sc`.

Two nodes are enough for this tutorial so that the two VMs land on different nodes and the Geneve tunnel carries the traffic between them. The two nodes are not a sizing guide. A production ODF cluster running the default three-way replication should start at six worker nodes and scales in multiples of three. Three nodes have no headroom: one worker in maintenance plus one failure leaves a single copy of the data, at which point Ceph blocks I/O and the VMs on it hang. [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md) works through why.

Both VMs here also sit in the same zone. ROVS live migration is same-zone only (see [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md#same-zone-only)). This arrangement therefore follows documented behaviour rather than being a simplification.

## Step 1: Set variables

Node names on ROVS are opaque, cluster-generated IDs, so there is no way to guess your own. Look them up first:

```bash
oc get nodes
```

Pick any two `Ready` worker names from that output and use them in the variables in this step. If your cluster is on a shared account, as most ROVS clusters are, give the project a name distinctive enough that it cannot collide with another team's. The CUDN's namespace selector (Step 2) only protects you if the namespace name it selects is actually yours.

```bash
project="l2-demo"                # rename this on a shared cluster -- e.g. "scratch-<you>-l2demo"
cudn_name="l2-isolated"
node_0="<first-worker-name-from-oc-get-nodes>"
node_1="<second-worker-name-from-oc-get-nodes>"
```

Example values, with the node names as a ROVS cluster printed them:

```
project="scratch-ch61-l2demo"
node_0="kube-<cluster-id>-rovstest-rovspoo-00000167"
node_1="kube-<cluster-id>-rovstest-rovspoo-000002a1"
```

Verify that both nodes are Ready:

```bash
oc get node $node_0 $node_1
```

## Step 2: Create the project and CUDN

Create the project:

```bash
oc new-project $project
```

Create a Layer 2 CUDN with IPAM disabled. The IPs are assigned manually through cloud-init:

```bash
cat <<EOF | oc apply -f -
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: $cudn_name
spec:
  namespaceSelector:
    matchExpressions:
    - key: kubernetes.io/metadata.name
      operator: In
      values:
      - $project
  network:
    topology: Layer2
    layer2:
      role: Secondary
      ipam:
        mode: Disabled
EOF
```

!!! warning "On a shared cluster, check the selector before applying"
    <!-- ev: selector-check -->
    A `ClusterUserDefinedNetwork` is cluster-scoped. It is not confined to your namespace the way an
    ordinary object would be. The `matchExpressions` block in the CUDN manifest is an equality match (`operator: In`)
    on the namespace's own immutable `kubernetes.io/metadata.name` label, so as written it can only
    ever match the one namespace literally named `$project`. Print it and confirm that before you
    apply, especially on a shared cluster, where another team can pick the same name:
    ```bash
    oc get ns -l "kubernetes.io/metadata.name=$project"
    ```
    If that lists any namespace other than your own, stop. Do not apply the CUDN.

Verify:

```bash
oc get clusteruserdefinednetwork $cudn_name
oc get net-attach-def -n $project
```

The output lists the CUDN and a corresponding NAD in the project namespace.

That is the entire network setup. It needs no NNCP, no bridge mapping and no VPC resources. Layer 2 CUDNs are purely in-cluster overlays managed by OVN.

## Step 3: Create vm-alpha on Node 0

The disk is created on **`ocs-storagecluster-ceph-rbd-virtualization`** with `ReadWriteMany` and `volumeMode: Block`. Name the class explicitly on every VM rather than relying on any default. The generic `ocs-storagecluster-ceph-rbd` class is not a VM class ([35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class)).

```bash
cat <<EOF | oc apply -n $project -f -
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: vm-alpha
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: vm-alpha
    spec:
      sourceRef:
        kind: DataSource
        name: centos-stream9
        namespace: openshift-virtualization-os-images
      storage:
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
        accessModes:
          - ReadWriteMany
        volumeMode: Block
        resources:
          requests:
            storage: 30Gi
  template:
    metadata:
      labels:
        kubevirt.io/domain: vm-alpha
    spec:
      nodeSelector:
        kubernetes.io/hostname: $node_0
      domain:
        cpu:
          cores: 1
          sockets: 1
          threads: 1
        devices:
          disks:
          - disk:
              bus: virtio
            name: rootdisk
          - disk:
              bus: virtio
            name: cloudinitdisk
          interfaces:
          - name: l2-net
            bridge: {}
            model: virtio
          rng: {}
        memory:
          guest: 2Gi
      networks:
      - name: l2-net
        multus:
          networkName: $project/$cudn_name
      volumes:
      - dataVolume:
          name: vm-alpha
        name: rootdisk
      - cloudInitNoCloud:
          userData: |
            #cloud-config
            user: centos
            password: changeme
            chpasswd: { expire: False }
            bootcmd:
            - nmcli -g NAME connection show | grep -qx eth0-static || nmcli connection add type ethernet con-name eth0-static ifname eth0
            - nmcli connection modify eth0-static ipv4.addresses 192.168.200.10/24
            - nmcli connection modify eth0-static ipv4.method manual
            - nmcli connection up eth0-static
            runcmd:
            - systemctl enable --now qemu-guest-agent || true
        name: cloudinitdisk
EOF
```

The `nmcli` lines are in `bootcmd`, which cloud-init runs on every boot. `nmcli connection add` is not idempotent, so the first line adds the profile only when no profile named `eth0-static` exists; without that guard, each reboot adds another profile with the same name. Do not move the lines to `runcmd`. It runs on the first boot only, so after a restart nothing brings `eth0-static` up and the address waits for the image's DHCP profile to give up. On a Layer 2 secondary network with no IPAM, on OpenShift 4.21.35 and CentOS Stream 9, one run each, the address was back 82 s after `Ready` on every boot with the guarded `bootcmd`, and 283 to 284 s after each restart with `runcmd`. [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md) has the full times. The guest agent stays in `runcmd`, because it does not need to run again.
<!-- ev: bootcmd-guarded-static -->

The cloud-init has no `ipv4.gateway` and no `ipv4.dns`. This is intentional: there is no gateway on this network, and no DNS server is reachable. Setting a gateway would only create a route to nowhere.

!!! warning "You cannot install packages on this network, and that includes the guest agent"
    The same isolation means **cloud-init cannot reach a package mirror**. A `packages:` block here
    fails, and so does anything that depends on it. `qemu-guest-agent` has to be in the image already.

    **It is not in `centos-stream9`.** Red Hat scopes the pre-installed guest agent to its **RHEL**
    golden images. *"You must install the QEMU guest agent on VMs created from operating system
    images that are not provided by Red Hat"*, and *"The `qemu-guest-agent` is available by default in
    Red Hat Enterprise Linux (RHEL) virtual machines"*
    ([Installing the QEMU guest agent](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/managing-vms)).
    [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md) installs it explicitly on this same DataSource and records
    that enabling it too early fails with `Unit qemu-guest-agent.service not found`.

    So on this isolated network the VM runs **with no guest agent**. That is why the `|| true` is
    there, and it is why `oc get vmi` does not report the guest's IP address. You read
    addresses from the console, not from the VMI status.
    [39 -- Build a golden image on ROVS and publish it as a DataSource](39-golden-images-and-datasources.md) covers baking the agent
    into your own image, which is the fix if you need it.

    The same applies more widely: on a `role: Secondary` Layer 2 network with no
    gateway, **every** first-boot step that reaches the network fails. Bake it in, or give the VM a
    second attachment for build time only.

## Step 4: Create vm-beta on Node 1

```bash
cat <<EOF | oc apply -n $project -f -
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: vm-beta
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: vm-beta
    spec:
      sourceRef:
        kind: DataSource
        name: centos-stream9
        namespace: openshift-virtualization-os-images
      storage:
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
        accessModes:
          - ReadWriteMany
        volumeMode: Block
        resources:
          requests:
            storage: 30Gi
  template:
    metadata:
      labels:
        kubevirt.io/domain: vm-beta
    spec:
      nodeSelector:
        kubernetes.io/hostname: $node_1
      domain:
        cpu:
          cores: 1
          sockets: 1
          threads: 1
        devices:
          disks:
          - disk:
              bus: virtio
            name: rootdisk
          - disk:
              bus: virtio
            name: cloudinitdisk
          interfaces:
          - name: l2-net
            bridge: {}
            model: virtio
          rng: {}
        memory:
          guest: 2Gi
      networks:
      - name: l2-net
        multus:
          networkName: $project/$cudn_name
      volumes:
      - dataVolume:
          name: vm-beta
        name: rootdisk
      - cloudInitNoCloud:
          userData: |
            #cloud-config
            user: centos
            password: changeme
            chpasswd: { expire: False }
            bootcmd:
            - nmcli -g NAME connection show | grep -qx eth0-static || nmcli connection add type ethernet con-name eth0-static ifname eth0
            - nmcli connection modify eth0-static ipv4.addresses 192.168.200.11/24
            - nmcli connection modify eth0-static ipv4.method manual
            - nmcli connection up eth0-static
            runcmd:
            - systemctl enable --now qemu-guest-agent || true
        name: cloudinitdisk
EOF
```

## Step 5: Wait for both VMs

```bash
oc get vm -n $project -w
```

Wait until both show `READY: True`. Both VMs reached `Running` in under 40 seconds, with `vm-beta` a few seconds behind `vm-alpha`.
<!-- ev: end-to-end-run -->

Then confirm they landed on different nodes:

```bash
oc get vmi -n $project -o custom-columns='NAME:.metadata.name,NODE:.status.nodeName'
```

The output shows the two VMs on different nodes:

```
NAME       NODE
vm-alpha   kube-<cluster-id>-rovstest-rovspoo-00000167
vm-beta    kube-<cluster-id>-rovstest-rovspoo-000002a1
```

Different nodes mean the traffic between the VMs traverses the Geneve tunnel. `oc get vmi -n $project -o wide` also works and shows more columns, including `IP`. The custom-columns form is the direct answer to the one question this step asks.

Neither VM's `IP` column carried the overlay address (`192.168.200.10` or `.11`): `vm-alpha` printed its IPv6 link-local address and `vm-beta` printed nothing at all. That is the guest agent gap described in Step 3. Read the real addresses from the console in Step 6, not from this command.
<!-- ev: end-to-end-run -->

## Step 6: Test that the VMs can ping each other

Open a console to vm-alpha:

```bash
virtctl console vm-alpha -n $project
```

Log in with `centos` / `changeme`, then:

```bash
# Verify the IP
ip a show eth0

# Ping vm-beta on the other node
ping -c 5 192.168.200.11
```

The packets travel from vm-alpha on Node 0 through OVN's Geneve tunnel to vm-beta on Node 1. The ping succeeded. This is the output captured from the console. Only the address line of `ip a show eth0` was recorded, not the full interface listing:

```
$ ip a show eth0
    inet 192.168.200.10/24 brd 192.168.200.255 scope global noprefixroute eth0
$ ping -c 5 192.168.200.11
PING 192.168.200.11 (192.168.200.11) 56(84) bytes of data.
64 bytes from 192.168.200.11: icmp_seq=1 ttl=64 time=3.42 ms
64 bytes from 192.168.200.11: icmp_seq=2 ttl=64 time=0.950 ms
64 bytes from 192.168.200.11: icmp_seq=3 ttl=64 time=0.793 ms
64 bytes from 192.168.200.11: icmp_seq=4 ttl=64 time=0.840 ms
64 bytes from 192.168.200.11: icmp_seq=5 ttl=64 time=0.997 ms

--- 192.168.200.11 ping statistics ---
5 packets transmitted, 5 received, 0% packet loss, time 4006ms
```

Press `Ctrl+]` to exit the console.

Now do the reverse. Open a console to vm-beta and ping vm-alpha:

```bash
virtctl console vm-beta -n $project
```

```bash
ping -c 5 192.168.200.10
```

The ping succeeded. This is the output captured from the console:

```
$ ping -c 5 192.168.200.10
PING 192.168.200.10 (192.168.200.10) 56(84) bytes of data.
64 bytes from 192.168.200.10: icmp_seq=1 ttl=64 time=1.29 ms
64 bytes from 192.168.200.10: icmp_seq=2 ttl=64 time=0.691 ms
64 bytes from 192.168.200.10: icmp_seq=3 ttl=64 time=1.08 ms
64 bytes from 192.168.200.10: icmp_seq=4 ttl=64 time=1.13 ms
64 bytes from 192.168.200.10: icmp_seq=5 ttl=64 time=0.969 ms

--- 192.168.200.10 ping statistics ---
5 packets transmitted, 5 received, 0% packet loss, time 4006ms
```

Both directions passed with 0% loss.
<!-- ev: ping-both-directions -->

Do not run Step 7 until you see this. A VM that cannot reach anything looks identical, in Step 7, to a VM that is correctly isolated. This step is the only thing that tells them apart.

## Step 7: Test that the VMs cannot reach the internet

From either VM, try to reach an external address:

```bash
# From vm-alpha or vm-beta:
ping -c 3 1.1.1.1
```

The ping fails with `Network is unreachable`, because there is no default route.

The failure is captured from vm-alpha's console. It is instant, not a timeout. The kernel refuses to send even the first packet because no route matches, so `ping` reports the failure in well under a second rather than waiting out its normal per-packet interval:

```
$ ping -c 3 1.1.1.1
ping: connect: Network is unreachable
```

That single line was the whole output: no per-packet lines and no statistics block, because no packet was put on the wire. The failure took under 0.2 seconds. An instant `Network is unreachable` is the better outcome here: it confirms there is no gateway configured at all, not just one that happens to be unreachable.
<!-- ev: unreachable-instant -->

Try a second address:

```bash
ping -c 3 8.8.8.8
```

The same failure appears, at the same speed:

```
$ ping -c 3 8.8.8.8
ping: connect: Network is unreachable
```

Look at the routing table:

```bash
# There is no route to anywhere outside 192.168.200.0/24
ip route
```

The output captured from the run:

```
192.168.200.0/24 dev eth0 proto kernel scope link src 192.168.200.10 metric 100
```

There is no default route and no gateway. The Layer 2 CUDN is a closed network. The `metric 100` at the end is routine kernel bookkeeping for the interface's route priority. It is not evidence of a second route.

## Step 8: Clean up

```bash
# Delete both VMs
oc delete vm vm-alpha vm-beta -n $project

# Delete the CUDN
oc delete clusteruserdefinednetwork $cudn_name

# Delete the project
oc delete project $project
```

Confirm the project is gone and no other team's CUDN was disturbed. The CUDN list you get back is exactly the one you recorded before Step 1:

```bash
oc get ns | grep $project || echo "namespace gone"
oc get clusteruserdefinednetwork -A
```

Project deletion was immediate, with no lingering `Terminating` state to wait out. The CUDN list afterwards showed the same five names as before Step 1, with each entry's `AGE` advanced by the elapsed time. The cleanup left nothing behind.
<!-- ev: cleanup-run -->

## Why This Matters

A Layer 2 CUDN:

- **Costs zero VPC resources.** No VNIs, no VLAN attachments, no reserved IPs, no security groups.
- **Has no NNCP dependency.** No OVS bridges or bridge mappings are needed.
- **Provides a flat L2 segment** stretched across all nodes via Geneve tunnels, managed entirely by OVN.
- **Is closed north-south.** Nothing routes on or off the segment unless you explicitly add a router (see [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md)). That is **not** the same as being segmented: east-west traffic inside the segment is completely unfiltered. Read the warning "Do not use this network as a compliance segmentation boundary" before you rely on this for anything.

Table: Uses that depend only on the segment being closed north-south

| Use case | Example |
|---|---|
| Internal application tiers | Database replication traffic between replicas |
| Isolated test environments | Dev/QA networks that must not touch production VPC |
| Workloads that must not route off-cluster | A batch tier that talks only to its own peers and must never reach the VPC or the internet |
| Many VMs communicating privately | No per-VM VPC overhead |

Every one of those is a **north-south** property. None of them is a claim that traffic *inside* the segment is controlled.

!!! danger "Do not use this network as a compliance segmentation boundary"
    <!-- ev: no-east-west-filtering -->
    A `role: Secondary` Layer 2 CUDN is closed north-south and **completely unfiltered east-west**. On a live ROVS cluster, reproduced cross-node and cross-namespace, a `deny-all-ingress` `NetworkPolicy` was *proven* in force in the same namespace (an ordinary pod in it went from `HTTP 403` to a timeout), and the VM on its secondary address kept answering ping, TCP and `HTTP 200`, unchanged. An `EgressFirewall` denying `0.0.0.0/0` did nothing to it either. `MultiNetworkPolicy`, the resource designed for this, is **off by default** on ROVS and its CRD is not served.

    So anything on this segment can reach anything else on it, and on a cluster as delivered there is no in-cluster policy object that stops it. `MultiNetworkPolicy` would provide enforcement once turned on, but IBM does not officially support turning it on ([26](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)). **PCI-DSS, and any other regime that requires enforced east-west segmentation, is not satisfied by this design on a cluster as delivered.** An auditor asking "what enforces this boundary?" has no answer here.

    One more thing removes the last bit of in-segment protection: with `ipam.mode: Disabled` there is no IP port security either. Red Hat: *"As a consequence, port security only prevents MAC spoofing."* ([Multiple networks](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/multiple_networks/secondary-networks)) So a VM on this segment can also spoof another VM's address.

    **What to use instead:** a Layer 2 **`role: Primary`** UDN. There the segment *is* the pod's primary network, so ordinary `NetworkPolicy` governs it and is enforced. [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md) builds and measures exactly that. If the segment must stay secondary, the only real chokepoint is a router pod filtering with `nftables` ([25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md), Option B), plus guest firewalls as defence in depth. The full measurement is in [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#what-actually-polices-a-secondary-cudn-nothing).

## Summary

Table: Results of the run

| What | Result |
|---|---|
| vm-alpha (Node 0) pings vm-beta (Node 1) | Succeeded, over the Geneve overlay |
| vm-beta pings vm-alpha | Succeeded |
| Either VM pings 1.1.1.1 | Failed with an instant `Network is unreachable`, no route out |
| Either VM pings 8.8.8.8 | Failed the same way, instantly |
| VPC resources needed | None |
| NNCP needed | No |
| Total setup | 1 CUDN + 2 VMs |

## Next steps

Step 8 removed the lab. To give Layer 2 VMs external connectivity, add a router pod that bridges the Layer 2 CUDN to a localnet CUDN. See [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md) and [60 -- Build a ROVS VM on a localnet network with internet access](60-end-to-end-localnet-vm.md).

## Where these come from

- Red Hat, [Multiple networks](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/multiple_networks/secondary-networks): port security with `ipam.mode: Disabled`.
- Red Hat, [Installing the QEMU guest agent](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/managing-vms): which images include the guest agent.
- cloud-init, [module reference](https://docs.cloud-init.io/en/latest/reference/modules.html#bootcmd): `bootcmd` frequency.
