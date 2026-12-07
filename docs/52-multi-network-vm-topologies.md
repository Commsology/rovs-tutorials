# Build multi-NIC VM networks and VNF routers on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-14 note="Multi-NIC mechanic run on rovs-test-cluster, 14 September 2026. The VyOS router (Use Case 2) was run on rovs-prod, 8 October 2026, with a VyOS rolling build." -->
<!-- style: v1 -->

Attach a ROVS VM to several networks, put a VyOS router VM between a localnet and two Layer 2 networks, and see which VNI flags a router needs.

This page covers VM networking with multiple NICs, virtual network function (VNF) appliance patterns, and multi-tier design topologies. Multi-NIC VMs are roughly equivalent to VMs with several vNICs on different port groups in vSphere, and VNF appliances to NSX Edge appliances for routing and firewalling (an approximate mapping for orientation, not an IBM statement). The mechanisms differ; the architectural goals are the same.

The multi-NIC mechanic was run on a ROVS test cluster, and the VyOS router in Use Case 2 was built on the lab production cluster (see [What was run: VyOS on the lab production cluster](#what-was-run-vyos-on-the-lab-production-cluster)).
<!-- ev: multi-nic-mechanic -->

This page makes no isolation claim of its own. The statements below that a secondary CUDN has no security boundary are cited from [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md).

![Diagram: a VyOS router VM joins the VPC subnet 10.250.2.0/24 on VLAN 181 to two Layer 2 segments with a Fedora VM on each, with NAT and a firewall on the router.](images/52/vyos-router.drawio.svg)

[Download the diagram](images/52/vyos-router.drawio.svg) to edit it in draw.io.

The diagram shows the VyOS run. In the VPC, the subnet `10.250.2.0/24` has the gateway `10.250.2.1`. A VNI with the reserved address `10.250.2.10`, `--allow-ip-spoofing true` and `--enable-infrastructure-nat true` is attached floating on VLAN 181. On the ROVS cluster, the VyOS router VM has no pod-network interface. Its `eth0`, `10.250.2.10/24`, is the external interface and carries the VNI's MAC address. Its `eth1`, `10.18.1.1/24`, is on the Layer 2 web segment, with a Fedora VM at `10.18.1.10`. Its `eth2`, `10.18.2.1/24`, is on the Layer 2 db segment, with a Fedora VM at `10.18.2.10`. Both VMs are also on the pod network, for `virtctl ssh`. The router translates source `10.18.0.0/16` out of `eth0` with masquerade. Firewall rule 10 accepts TCP 5432 from `10.18.1.0/24` to `10.18.2.0/24`, and rule 20 drops the other traffic between them.

## Terms used in this tutorial

- **NIC** (network interface card): a VM's network interface. A multi-NIC VM has more than one.
- **VNF** (virtual network function): a VM that acts as a router or firewall between network segments.
- **NAD** (NetworkAttachmentDefinition): the object that backs each network interface on a VM. A CUDN creates it.
- **Multus**: the component behind the `k8s.v1.cni.cncf.io/networks` annotation, which lists the networks to attach to a VM.
- **CUDN** (ClusterUserDefinedNetwork): a cluster-wide network definition that creates a NAD in every namespace matching its selector. A **localnet** CUDN is mapped to a VPC subnet and gives external connectivity. A **Layer 2** CUDN carries internal-only traffic and has no external connectivity by default.
- **`role: Secondary`**: the role of a network that is not the VM's primary network. The alternative is `role: Primary`.
- **VNI** (virtual network interface): the VPC object that this page sets `--allow-ip-spoofing` and `--enable-infrastructure-nat` on. A localnet CUDN needs a VNI attached to the cluster on the matching VLAN.
- **Floating attachment**: a VNI attached with `ibmcloud ks vni attach baremetal --cluster-id`. It is immutable while attached.
- **NAT** (network address translation): a router that translates replaces a packet's source address with its own.
- **OVS** (Open vSwitch): the virtual switch on each worker node.
- **MTV** (Migration Toolkit for Virtualization): the tool IBM's documentation uses to migrate VMware VMs.
- **VyOS**: the router software used for the router VM in Use Case 2.

## Prerequisites

You need to be comfortable with:

- CUDN localnet networking, covered in [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md).
- CUDN Layer 2 networking, covered in [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md).
- VNI and VLAN attachments, covered in [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md).

## Limits that apply to every topology

Every topology on this page is a `role: Secondary` network. Two consequences follow, and both bear on which topology to choose.

**If you are migrating VMs with MTV and need to preserve their static IP addresses, none of these topologies will do it.** IBM states that *"Preserve static IP does not work with secondary networks"* ([Migrate VMware VMs by using MTV](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-vsphere-openshift-migration)). Static-IP preservation requires the VM to land on a Layer 2 **primary** UDN or CUDN, with the source VM powered on and running a VMware Guest Agent. If IP preservation is a requirement, design around a Layer 2 primary network instead. See [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md) and [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md).

**VPC security groups do not filter traffic between VMs on the same worker node.** IBM: *"some network switching occurs within OVS on the worker node and never reaches the VPC infrastructure ... Traffic between virtual servers on the same worker node can bypass VPC security controls."* Any segmentation on this page that depends on a security group as the boundary between two tiers is only enforced when the scheduler happens to place those tiers on different workers.

No in-cluster control available on a cluster as delivered fixes this on a secondary interface. `MultiNetworkPolicy` is off by default on ROVS (it worked once turned on, but IBM does not officially support turning it on: [26](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)), and `NetworkPolicy` and `EgressFirewall` are both inert against a secondary CUDN. Where the boundary must hold, make the network **primary** (a `role: Primary` UDN, governed by ordinary `NetworkPolicy`) or force the traffic through a router pod you filter. See [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#what-actually-polices-a-secondary-cudn-nothing) and [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md).

## How multi-NIC VMs work

In OpenShift Virtualization, a CUDN creates a NAD, and each network interface on a VM is backed by a NAD. To give a VM several interfaces, list several networks in the Multus annotation. Each entry names the NAD to attach and an interface name. The annotation `k8s.v1.cni.cncf.io/networks` takes a JSON array of network attachments:

```yaml
annotations:
  k8s.v1.cni.cncf.io/networks: |
    [
      {"name": "cudn-localnet", "interface": "ext"},
      {"name": "cudn-layer2", "interface": "int"}
    ]
```

Each entry maps to:

- **name**: the NAD name in the VM's namespace, created by the CUDN.
- **interface**: a name Multus and CNI use for this attachment outside the guest. It is not the guest-visible NIC name. The next subsection shows what sets that name, and what was not confirmed about the `interface` field itself.

The VM also keeps its default pod network interface (`eth0`), which provides access to Kubernetes services and the API server.

Roughly equivalent to adding vNICs to a VM in vCenter, each connected to a different distributed port group (an approximate mapping for orientation, not an IBM statement).

### The `interface` value is not the guest interface name

The `k8s.v1.cni.cncf.io/networks` example implies that `"interface": "ext"` makes the guest see a NIC named `ext`. It does not. Two VMs were built with `"interface": "net1"` in the Multus annotation. Inside the guest, `ip -o link show` showed `eth0` and `eth1`, never `net1`.

`oc get vmi -o jsonpath='{.status.interfaces}'` showed why. The `net1`-annotated interface reported `"interfaceName": "eth1"` (the guest-visible name), `"name": "net1"` (the KubeVirt network name, taken from `spec.networks[].name`, not from the annotation) and `"podInterfaceName": "pod6c270ef2f25"`, a third, auto-generated value. None of the three fields echoed the annotation's `interface` string back.

What the run confirmed is the practical rule: guest interface naming follows the order of `spec.domain.devices.interfaces` in the VM spec. The first entry is `eth0`, the second `eth1`, and so on, whatever the Multus annotation's `interface` field says. The run did not pin down what that field itself controls. Checking would have meant using `oc debug` in the virt-launcher pod's own network namespace, which was not worth doing for a scratch-namespace check. Plan static network config (cloud-init `networkData`, `nmcli`) around `eth0`, `eth1` and so on by position, not around the annotation's interface name.
<!-- ev: guest-interface-naming -->

## Use Case 1: VM with external and internal interfaces

The most common multi-NIC pattern is a VM with one interface on a **localnet CUDN** (for external or VPC connectivity) and one on a **Layer 2 CUDN** (for internal-only traffic).

Use this pattern for:

- application servers that need both external client access and private backend communication;
- database servers that accept connections from an internal network but need an external interface for management.

Roughly equivalent to a VM with two vNICs, one on an external port group (connected to a physical VLAN) and one on an internal port group (isolated virtual switch) (an approximate mapping for orientation, not an IBM statement).

### Network setup

You need two CUDNs:

1. A **localnet CUDN** mapped to a VPC subnet, with a VNI attached to the cluster on the matching VLAN (provides external connectivity). See [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md).
2. A **Layer 2 CUDN** for internal traffic (no external connectivity by default).

### VM definition

<!-- ev: localnet-leg-run -->

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: app-server
  namespace: my-project
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: app-server
    spec:
      sourceRef:
        kind: DataSource
        name: centos-stream9
        namespace: openshift-virtualization-os-images
      storage:
        resources:
          requests:
            storage: 30Gi
  template:
    metadata:
      annotations:
        k8s.v1.cni.cncf.io/networks: |
          [
            {"name": "cudn-localnet", "interface": "ext"},
            {"name": "cudn-layer2", "interface": "int"}
          ]
    spec:
      domain:
        cpu:
          cores: 2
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
          - name: default
            masquerade: {}
          - name: ext-net
            bridge: {}
            macAddress: "02:00:01:d7:f0:f3"   # the VNI's MAC, from ibmcloud ks vni ls
          - name: int-net
            bridge: {}
          rng: {}
        memory:
          guest: 4Gi
      networks:
      - name: default
        pod: {}
      - name: ext-net
        multus:
          networkName: cudn-localnet
      - name: int-net
        multus:
          networkName: cudn-layer2
      volumes:
      - dataVolume:
          name: app-server
        name: rootdisk
      - cloudInitNoCloud:
          networkData: |
            version: 2
            ethernets:
              eth1:
                dhcp4: true
              eth2:
                addresses:
                - 10.100.0.10/24
          userData: |
            #cloud-config
            user: centos
            password: <vm-password>
            chpasswd: { expire: False }
        name: cloudinitdisk
```

Key points:

- The `interfaces` section defines three interfaces, in order: `default` (pod network, masquerade), `ext-net` (localnet, bridge) and `int-net` (Layer 2, bridge). That order fixes the guest-visible names (`eth0`, `eth1`, `eth2`), not the Multus annotation's `interface` strings (`ext`, `int`). See [The `interface` value is not the guest interface name](#the-interface-value-is-not-the-guest-interface-name).
- The `networks` section connects each interface to its network source.
- Cloud-init `networkData` configures the guest OS interfaces by their `eth*` position. The external interface (`eth1`) uses DHCP (assigned by VPC), while the internal interface (`eth2`) gets a static IP.
- VPC answers DHCP only for the VNI's own MAC, so `ext-net` carries it as `macAddress`. Without it, `eth1` got no IPv4 address. With it, `eth1` got the VNI's reserved address by DHCP and reached the subnet gateway, and `eth2` reached a second VM on the Layer 2 network at `10.100.0.11`.

### Verification

After the VM starts, connect to it and verify both interfaces:

```bash
virtctl console app-server -n my-project

# Inside the VM -- by device position, not by the annotation's "interface" string
ip a show eth1    # Should have a VPC subnet IP via DHCP (the localnet leg)
ip a show eth2    # Should have 10.100.0.10/24 (the Layer 2 leg)
ip route          # Should show routes for both networks
```

The `ip a show eth1` and `eth2` check matches the naming rule confirmed in one run in [What was run: two VMs with two interfaces each](#what-was-run-two-vms-with-two-interfaces-each). That run used two Layer 2 interfaces, not this localnet plus Layer 2 combination.

### What was run: two VMs with two interfaces each

Two VMs, `scratch-t3-net-a` and `scratch-t3-net-b`, were built, each with the `default` pod network plus one interface (`net1`) on a scratch-scoped Layer 2 CUDN (`scratch-t3-l2`). The CUDN's selector was checked against only this namespace; see [CUDN namespace visibility](#cudn-namespace-visibility). Static addresses were set on the second interface from inside the guest, by `eth1` position, not by the annotation's `interface` string.

`oc get vmi scratch-t3-net-a -o jsonpath='{.status.interfaces}'` returned the `net1` interface with three different name fields: `"name": "net1"` (the KubeVirt network name, from `spec.networks[].name`), `"interfaceName": "eth1"` (the guest-visible name) and `"podInterfaceName": "pod6c270ef2f25"` (a third, auto-generated value). None of them matched the Multus annotation's `interface` string.

Network 1, the default pod network: every `virtctl ssh` command in one run reached both VMs over this network. There were dozens of successful connections, and none failed once the guest agent was up.

Network 2, the Layer 2 CUDN, both directions: `ping -c 5` over the CUDN interface sent 5 packets and received 5, with 0% packet loss in both directions. The average round-trip time was 0.710 ms from `scratch-t3-net-a` to `scratch-t3-net-b`, and 0.705 ms in the reverse direction. Only the average round-trip time was kept; min, max and jitter figures were not recorded.

Both directions succeeded. A VM that cannot reach anything on a network looks identical to one correctly isolated on it, so the positive case had to be shown first, before anything about isolation on this topology could be claimed.
<!-- ev: two-vm-two-interfaces -->

## Use Case 2: VNF appliance

A VNF appliance is a VM that acts as a router or firewall between network segments. Use this pattern when:

- you need a firewall or packet inspection point between network segments;
- you want to route traffic between a localnet CUDN and one or more Layer 2 CUDNs;
- you are replicating a virtual firewall appliance pattern from your VMware environment.

All traffic between tiers then passes through a controlled chokepoint.

Roughly equivalent to deploying an NSX Edge VM, a Palo Alto VM-Series, a Fortinet FortiGate-VM, or any virtual firewall or router appliance with multiple vNICs on different port groups (an approximate mapping for orientation, not an IBM statement).

A VyOS router with three interfaces was built and run once. It had one localnet network (VLAN 181) and two Layer 2 networks, and one Fedora VM sat on each Layer 2 network. NAT, a forward firewall rule and a drop rule were measured; see [What was run: VyOS on the lab production cluster](#what-was-run-vyos-on-the-lab-production-cluster). The image was a **VyOS rolling build** (`2026.10.07-0712-rolling`), not a stable release.
<!-- ev: vyos-run -->

[72 -- Build a BSDRP router VM between a VPC subnet and Layer 2](72-bsdrp-router-vm.md) is the same pattern with BSDRP and one Layer 2 network. [73 -- Build a Linux router VM with nftables on ROVS](73-linux-router-vm.md) is the plainest version: a CentOS Stream 9 VM with `nftables`.

## VNI requirements for VNFs

A router VM forwards traffic on behalf of other VMs. Two VNI properties apply to its localnet VNI. As [When each VNI flag is needed](#when-each-vni-flag-is-needed-measured) shows, only one of them is needed, and only for one kind of router. Both are set on the **VNI**, with `ibmcloud is virtual-network-interface-create` or `-update`, never on the cluster attachment command, which takes only `--vni`, `--vlan`, a target and `--auto-delete`.

| VNI property | Router that translates (NAT) | Router that only forwards (no NAT) |
|---|---|---|
| `--allow-ip-spoofing` | `false`, the default. Not needed. | `true`. With `false`, the VPC drops forwarded packets. |
| `--enable-infrastructure-nat` | Leave at the default, `true`. Made no difference in any run. | `true`, because the API refuses `--allow-ip-spoofing true` with `false`. |

Table: VNI properties by router type

IBM's description of `--enable-infrastructure-nat` is about floating IPs: it *"translates the destination address from the public IP address assigned through the floating IP to the virtual server instance's private IP address"* ([About virtual network interfaces](https://cloud.ibm.com/docs/vpc?topic=vpc-vni-about)). No floating IP was used in any router run here, so the page shows nothing about what the flag does for a floating IP.
<!-- ev: floating-ip-flag -->

Set the properties at creation time. This command creates a VNI for a router that only forwards. A router that translates passes neither flag:

```bash
ibmcloud is virtual-network-interface-create \
  --name vnf-ext-vni \
  --vpc $vpc_name --subnet $vm_subnet_name \
  --sgs $security_group_name \
  --allow-ip-spoofing true \
  --enable-infrastructure-nat true \
  --auto-delete false
```

To change an existing VNI that is unattached, or pinned to a worker with `--worker`, update it:

```bash
ibmcloud is virtual-network-interface-update <vni-id> --allow-ip-spoofing true
```

Neither property can be changed on a floating attachment. A VNI attached with `ibmcloud ks vni attach baremetal --cluster-id` is immutable while attached: the name, security groups, floating IP and infrastructure NAT setting are all frozen. Set these properties **before** you attach, or detach first (`ibmcloud ks vni detach`), change, and reattach. A VNI pinned with `--worker` does not have this restriction.

Creating a VNI with `--allow-ip-spoofing true` and `--enable-infrastructure-nat false` was rejected. In one run the create call failed with `Error code: bad_field` and `allow_ip_spoofing must be false if enable_infrastructure_nat is false`. IBM's VNI page does describe *"a virtual network interface that allows IP spoofing and has infrastructure NAT disabled"*, for bare metal servers; the standalone create call in this VPC refused it.
<!-- ev: vni-spoof-rejected -->

Only users with the IAM **IP Spoofing Operator** role can enable or disable IP spoofing checks, and the role is off by default, according to IBM ([About IP spoofing checks](https://cloud.ibm.com/docs/vpc?topic=vpc-ip-spoofing-about)). The runs here used an account owner. A router that translates does not need the role.

!!! warning "The old flag names no longer apply"
    `--vni-ais` and `--vni-ein` belonged to `ibmcloud is bare-metal-server-network-attachment-create`, which addresses a bare metal server in your own account. ROVS worker nodes are not in your account, so that command has no valid target here. See [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md) for the full mapping from the old flags to the current ones.

Roughly equivalent to enabling **Forged Transmits** on a vSphere port group security policy for `--allow-ip-spoofing true`: the interface may send packets with a source address that is not its own (an approximate mapping for orientation, not an IBM statement). It is not the same as **MAC Address Changes**: [IBM says](https://cloud.ibm.com/docs/vpc?topic=vpc-ip-spoofing-about) MAC address spoofing is not supported and a packet with a spoofed MAC address is always dropped. A VNF's interface must use the VNI's MAC address. There is no vSphere equivalent for `--enable-infrastructure-nat`; it concerns floating IPs.

## When each VNI flag is needed {#when-each-vni-flag-is-needed-measured}

The test used one router pod with `ext` on a localnet CUDN (VLAN 183) and `int1` on a Layer 2 CUDN, a client pod on the Layer 2 network at `192.168.160.10`, and a target pod on the localnet network at `10.250.3.20` with its own VNI, on a different worker. A VPC route sent `192.168.160.0/24` to the router's address. Each row is a new VNI on the router, with the router pod re-created to use that VNI's MAC address. The client pinged the target four times.

| `--allow-ip-spoofing` | `--enable-infrastructure-nat` | Router forwards, no NAT | Router masquerades on `ext` |
|---|---|---|---|
| `true` | `true` | 4 of 4; the target saw source `192.168.160.10` | 4 of 4; the target saw source `10.250.3.10` |
| `false` | `true` | 0 of 4; the target saw nothing | 4 of 4 |
| `false` | `false` | 0 of 4, in two runs; the target saw nothing | 4 of 4 |
| `true` | `false` | refused when creating the VNI | not possible |

Table: Ping results from the client to the target for each VNI flag pair

What the table shows:

- A router that **translates** worked with `--allow-ip-spoofing false`. Its packets leave with the VNI's own address, so the check passes.
- A router that **only forwards** needed `--allow-ip-spoofing true`. With it off, packets with the client's address never reached the target.
- In the two `false` rows the router's first ping to the target, within about a minute of the pod starting, lost both packets; in the `true` row it did not. Later pings from the router were clean. This is not explained, and it did not change the table: the forwarded test failed again in the second `false`/`false` run, after the router had been talking to the target.
- `--enable-infrastructure-nat` changed nothing in either column. This is also consistent with IBM's description of `--enable-infrastructure-nat`, since no floating IP was involved.
<!-- ev: vni-flag-matrix -->

A VM that sends only from its own address needed neither flag. The test used a Fedora VM on a localnet network (VLAN 185) with its own VNI, the VNI's MAC pinned and the VNI's address set by hand, and a second endpoint with its own VNI. Both VNIs were created with the defaults (`allow_ip_spoofing: False`, `enable_infrastructure_nat: True`). From the VM: the VPC gateway 3 of 3, the other endpoint 3 of 3 and a TCP connection to it, `8.8.8.8` 3 of 3, and HTTPS to a public site. From the other endpoint to the VM: ping 3 of 3 and a TCP connection to port 22. This is the shape of the machines in [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md), [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md) and [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md), which were run with `--allow-ip-spoofing true` and now leave it out.
<!-- ev: vm-own-address -->

## Configure the router VM

### Router VM definition

This example uses a VyOS router VM with three interfaces: one on a localnet CUDN (external), and two on separate Layer 2 CUDNs (internal segments). The manifest below was **not** applied as written. The run used a blank disk with an installed ISO, no pod-network interface and a pinned MAC address; see [What was run: VyOS on the lab production cluster](#what-was-run-vyos-on-the-lab-production-cluster).

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: vyos-router
  namespace: network-infra
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: vyos-router
    spec:
      source:
        http:
          url: "https://example.com/vyos-image.qcow2"
      storage:
        resources:
          requests:
            storage: 10Gi
  template:
    metadata:
      annotations:
        k8s.v1.cni.cncf.io/networks: |
          [
            {"name": "cudn-localnet", "interface": "eth1"},
            {"name": "cudn-layer2-web", "interface": "eth2"},
            {"name": "cudn-layer2-db", "interface": "eth3"}
          ]
    spec:
      domain:
        cpu:
          cores: 2
          sockets: 1
          threads: 1
        devices:
          disks:
          - disk:
              bus: virtio
            name: rootdisk
          interfaces:
          - name: default
            masquerade: {}
          - name: external
            bridge: {}
          - name: web-segment
            bridge: {}
          - name: db-segment
            bridge: {}
          rng: {}
        memory:
          guest: 2Gi
      networks:
      - name: default
        pod: {}
      - name: external
        multus:
          networkName: cudn-localnet
      - name: web-segment
        multus:
          networkName: cudn-layer2-web
      - name: db-segment
        multus:
          networkName: cudn-layer2-db
      volumes:
      - dataVolume:
          name: vyos-router
        name: rootdisk
```

### Configure the router with VyOS

This is the configuration that was run. The router had no pod-network interface, so the localnet interface was `eth0` and the two segments were `eth1` and `eth2`. `eth0` kept the VNI's MAC address: the VM's first interface had `macAddress` set to the VNI's MAC.

```bash
configure
set interfaces ethernet eth0 address 10.250.2.10/24   # external: the VNI's address
set interfaces ethernet eth1 address 10.18.1.1/24     # web segment
set interfaces ethernet eth2 address 10.18.2.1/24     # db segment
set protocols static route 0.0.0.0/0 next-hop 10.250.2.1

set nat source rule 10 outbound-interface name eth0
set nat source rule 10 source address 10.18.0.0/16
set nat source rule 10 translation address masquerade

# web to db only on TCP 5432; any other web-to-db traffic is dropped
set firewall ipv4 forward filter default-action accept
set firewall ipv4 forward filter rule 10 action accept
set firewall ipv4 forward filter rule 10 protocol tcp
set firewall ipv4 forward filter rule 10 source address 10.18.1.0/24
set firewall ipv4 forward filter rule 10 destination address 10.18.2.0/24
set firewall ipv4 forward filter rule 10 destination port 5432
set firewall ipv4 forward filter rule 20 action drop
set firewall ipv4 forward filter rule 20 source address 10.18.1.0/24
set firewall ipv4 forward filter rule 20 destination address 10.18.2.0/24
commit
save
```

The rolling build accepted the `firewall ipv4 forward filter` form used in this configuration.
<!-- ev: vyos-firewall-syntax -->

## What was run: VyOS on the lab production cluster

- **Image.** Only a rolling build was available without a subscription: an ISO, not a disk image. The ISO was uploaded as a DataVolume and attached as a CD-ROM to a VM with a blank 8 GiB disk. `install image` on the serial console (`virtctl console`) installed it. Then the CD-ROM was removed from the VM and the VM restarted from its disk.
- **VPC side.** Subnet `10.250.2.0/24`, a reserved address `10.250.2.10`, a VNI with `--allow-ip-spoofing true --enable-infrastructure-nat true`, attached floating on VLAN 181. That router translated, so [`false` would have done](#when-each-vni-flag-is-needed-measured).
- **Segments.** A Fedora VM on each Layer 2 network (`10.18.1.10` web, `10.18.2.10` db). Each had the pod network as well, for `virtctl ssh`.

Results, with the web VM's default route pointing at the router:

| Test | Result |
|---|---|
| Router pings the VPC gateway `10.250.2.1` | 3 of 3 |
| Router pings `8.8.8.8` | 3 of 3 |
| Web VM pings `1.1.1.1` through the router | 3 of 3; the router showed `10.18.1.10` translated to `10.250.2.10` |
| Web VM to db, TCP 5432 | HTTP 200 |
| Web VM to db, TCP 8080 | timed out |
| Web VM to db, ping | 2 of 2 lost |

Table: VyOS router results from the web VM and the router

The two web-to-db tests that failed used the same route as the one that passed. The firewall counters agreed: rule 10 accepted 6 packets and rule 20 dropped 7.
<!-- ev: vyos-results -->

Two things went wrong on the way:

- A default route through the router, left in place on a Fedora VM that also had the pod network, made `virtctl ssh` to that VM time out. The cause and two fixes are in [A default route on the second interface breaks `virtctl ssh` ](#a-default-route-on-the-second-interface-breaks-virtctl-ssh-measured).
- The VyOS live ISO has the user `vyos` with a default password until it is installed. The installed system asked for a new one. Set a password of your own.

The VyOS VM run did not cover: the router with no NAT, a VPC route for the inner subnets, restart or live migration of the router, the stable VyOS release, and a router with a pod-network interface as in the VyOS router manifest.
<!-- ev: vyos-run-not-covered -->

## A default route on the second interface breaks `virtctl ssh` {#a-default-route-on-the-second-interface-breaks-virtctl-ssh-measured}

The test used one Fedora VM on the lab production cluster, to explain the `virtctl ssh` timeouts in the VyOS run. It had the pod network on `enp1s0` (`10.0.2.2/24`, gateway `10.0.2.1`, masquerade binding) and a Layer 2 network on `enp2s0` (`192.168.160.10/24`). **No router was built**; the route pointed at `192.168.160.1`, where nothing answers. The route was added and removed by `systemd-run` timers on the VM, so the VM healed itself and the test did not need SSH while the route was in place.

During a `virtctl ssh` session, `ss -tn` in the VM showed the peer as `172.23.1.204`, a cluster pod-network address, not in `10.0.2.0/24`. The reply to it follows the VM's default route. Before the change that was `default via 10.0.2.1 dev enp1s0`.

With `default via 192.168.160.1 dev enp2s0 metric 50` added (metric 50 beats the DHCP route's 100):

- `virtctl ssh` failed with `Connection timed out during banner exchange`.
- A plain TCP connect to port 22 from another pod in the namespace, straight to the VM's pod IP, also failed. So it was not `virtctl`.
- `ip route get 172.23.0.94 from 10.0.2.2` answered `via 192.168.160.1 dev enp2s0`: the reply to the client leaves by the second interface.
- A capture on `enp2s0` showed the VM sending `ARP Request who-has 192.168.160.1 tell 10.0.2.2`, again and again. That is the kernel looking for the next hop for the reply. With no router there was nobody to answer; with a router the reply arrives there, and a router that does not know the pod network cannot return it.
- The incoming SYN reached `enp1s0` and `nstat` counted `TcpExtListenDrops` up by 6 in the window. `TcpExtIPReversePathFilter` did not move, and the VM's `rp_filter` was `2` (loose). Reverse-path filtering was not the cause.

Two fixes, each tested in its own window, both brought `virtctl ssh` and the pod-to-VM connect back:

```bash
# Fix A: send replies to the pod-network range back out enp1s0
ip route add 172.23.0.0/16 via 10.0.2.1 dev enp1s0

# Fix B: replies from the pod-network address always use the pod-network gateway
ip rule add from 10.0.2.2 lookup 100 pref 100
ip route add default via 10.0.2.1 dev enp1s0 table 100
```

`172.23.0.0/16` is the pod network range of this cluster. Use your own. Fix B does not depend on the range. The fixes were applied by hand, for a minute each. The page shows no run with them in cloud-init `networkData`.
<!-- ev: default-route-ssh -->

The run did not show why `ListenDrops` counted the dropped SYNs (the kernel path was not read), or what a real router did with the reply in the two earlier runs (nothing was captured on it). It also did not cover a VM with only the Layer 2 interface and no pod network, which has no `virtctl ssh` path to lose.

## CUDN namespace visibility

By default, a CUDN creates a NAD in every namespace matching its selector. In a multi-tier architecture, you want to control which namespaces can see which networks:

- The `web-tier` namespace sees `cudn-external` and `cudn-web-internal`.
- The `db-tier` namespace sees only `cudn-db-internal`.
- The `network-infra` namespace (where the router lives) sees all CUDNs.

Control this with the `namespaceSelector` field on the CUDN:

```yaml
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: cudn-db-internal
spec:
  namespaceSelector:
    matchExpressions:
    - key: kubernetes.io/metadata.name
      operator: In
      values:
      - db-tier
      - network-infra
  network:
    topology: Layer2
    layer2:
      role: Secondary
      ipam:
        mode: Enabled
      subnets:
      - 10.201.0.0/24
```

This ensures only the `db-tier` and `network-infra` namespaces receive the NAD for the DB-internal network. VMs in other namespaces cannot attach to it.

This selector mechanic is the one exercised in the two-VM run. The scratch CUDN (`scratch-t3-l2`) used the single-namespace form of exactly this field, `matchLabels: {kubernetes.io/metadata.name: scratch-t3-vmops}`. The selector was checked against the real namespace list before it was applied, and `oc get net-attach-def -A` afterward confirmed that it had produced a NAD in that one namespace and nowhere else. On a shared cluster, check the selector before applying a CUDN; this is not optional. A loose selector reaches every namespace it matches, not just the one you meant.
<!-- ev: namespace-selector -->

```bash
# Verify which namespaces have the NAD
oc get net-attach-def -A | grep cudn-db-internal
```

Roughly equivalent to controlling which port groups are available to which resource pools or VM folders (an approximate mapping for orientation, not an IBM statement). In vSphere, you restrict a port group to specific hosts or clusters. In OpenShift, you restrict CUDN visibility to specific namespaces.

## Verification and troubleshooting

### Check VM network interfaces

```bash
# List all interfaces on a running VMI
oc get vmi app-server -n my-project -o jsonpath='{.status.interfaces}' | jq .

# Check the Multus annotation on the virt-launcher pod
oc get pod -n my-project -l vm.kubevirt.io/name=app-server \
  -o jsonpath='{.items[0].metadata.annotations.k8s\.v1\.cni\.cncf\.io/networks}'
```

### Verify NADs exist in the namespace

```bash
# NADs must exist in the VM's namespace for the attachment to work
oc get net-attach-def -n my-project
```

If a NAD is missing, check the CUDN's `namespaceSelector` to ensure it includes the VM's namespace.

### Test connectivity between tiers

```bash
# From web VM, ping the router's internal interface
virtctl console web-vm-1 -n web-tier
ping 10.200.0.1

# From router, ping the DB VM
virtctl console vyos-router -n network-infra
ping 10.201.0.10
```

## VMware to OpenShift mapping

| VMware Concept | OpenShift Equivalent |
|---|---|
| VM with multiple vNICs on different port groups | VM with multiple entries in `k8s.v1.cni.cncf.io/networks` annotation |
| External port group (physical VLAN uplink) | Localnet CUDN mapped to VPC subnet |
| Internal-only port group (no uplink) | Layer 2 CUDN (no external connectivity by default) |
| NSX Edge / virtual firewall appliance | VNF router VM with interfaces on multiple CUDNs |
| Forged transmits on port group | `--allow-ip-spoofing true` on the VNI, only for a router that forwards without NAT |
| Port group access restrictions per cluster/host | CUDN `namespaceSelector` controlling NAD visibility |

Table: An approximate mapping for orientation, not an IBM statement

## Summary

| Concept | Summary |
|---|---|
| **Multi-NIC VMs** | The Multus annotation attaches a VM to multiple CUDNs simultaneously. Each interface/network pair in the VM spec maps to a NAD. |
| **Localnet + Layer 2** | Localnet gives external VPC connectivity and Layer 2 gives internal traffic, for segmented architectures. |
| **VNF appliances** | Router and firewall VMs bridge network segments. If the router forwards without NAT, set `--allow-ip-spoofing true` (which needs `--enable-infrastructure-nat true`) on the localnet VNI **at creation**, because a floating attachment freezes it. A router that translates needs neither. |
| **Namespace visibility** | `namespaceSelector` on a CUDN controls which projects can attach to which networks. |

Table: Summary of the concepts on this page

## Where these come from

- [Migrate VMware VMs by using MTV](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-vsphere-openshift-migration): static IP preservation does not work with secondary networks.
- [About virtual network interfaces](https://cloud.ibm.com/docs/vpc?topic=vpc-vni-about): the description of `--enable-infrastructure-nat` and of a VNI that allows IP spoofing with infrastructure NAT disabled.
- [About IP spoofing checks](https://cloud.ibm.com/docs/vpc?topic=vpc-ip-spoofing-about): the IP Spoofing Operator role, and MAC address spoofing not being supported.

## Next steps

- [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md): detailed walkthrough of the router pattern for Layer 2 networks.
- [15 -- Control VM traffic with VPC security groups on ROVS](15-security-groups.md): VPC-level security groups that complement in-cluster network segmentation.
