# Compare four HA designs for a vSRX router on ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-10-22 note="Four HA designs for the vSRX router of chapter 74 (Junos 25.2R1.9, OpenShift 4.21.31). One vSRX: a restart cut traffic for 228 s. Two vSRX with VRRP: blocked, the client never resolved the VRRP address; OVN port security on the Layer 2 network holds only each VM's own MAC. Chassis cluster: blocked; control-link multicast heartbeats were not delivered across workers until OVN multicast snooping was turned off by hand (and OVN-Kubernetes later set it back), fabric probes and the reth interface use MAC addresses the network drops. Multinode High Availability (MNHA) in hybrid mode, with the inside virtual IP on each VM's own MAC: a forced stop of the active VM cut traffic for about 7 s and the backup took over; fail-back lost nothing; an open TCP download did not survive. MNHA ran with its inter-chassis link (ICL) unencrypted. ICL encryption needs Juniper's optional junos-ike package, which ships in the image but is not installed; without it the vSRX refused ha-link-encryption outside FIPS mode, and in FIPS mode the legacy IKE process (kmd) crashed on every start. With the package installed, the encrypted ICL tunnel came up (IKE and IPsec SAs, AES-256-GCM) both outside FIPS mode with a pre-shared key and in FIPS mode with CA-issued node-local certificates. Both VMs encrypted their ICL traffic, but some of the ESP, inside Geneve between the two workers, never arrived; which flows were lost changed with each new tunnel. Once, the encrypted ICL came fully up (Encrypted YES, Conn State UP, cold sync complete); after later re-commits it was down again. A test with two Fedora VMs and no vSRX found the cause: the VPC data path on the bare metal workers drops ESP inside Geneve for most SPI and destination pairs (IBM documents that ESP is dropped on bare metal); ESP in UDP 4500 crossed every time, but the vSRX could not be made to use UDP 4500 for the ICL (packet-encapsulation is unsupported on vSRX; a NAT address for B failed; responder-only is refused with ha-link-encryption). Carried over a GRE tunnel between the two vSRX, the encrypted ICL came up, stayed up through eight forced re-keys and one re-key at the end of the SA lifetime, cold-synced 50,000 sessions to a restarted backup, failed over in about 6.8 s and failed back with no loss, and through a reboot of the active VM's worker the backup took over 5 s after the ICL went down, outside FIPS mode with a pre-shared key. In FIPS mode with node-local certificates over GRE (IKEv2 required), the encrypted ICL came up, stayed up through eight forced re-keys, failed over in about 6.4 s and failed back with no loss. Unencrypted MNHA in FIPS mode failed over in about 6.6 s. With a shared outside address moved by hand through the VPC API, an open download from inside the VPC survived failover and fail-back; one from the internet through the public gateway did not. With a floating IP on new VNIs that have infrastructure NAT turned off, both vSRX translating to the floating IP's address, and a small controller in the cluster that moves the floating IP to whichever vSRX is ACTIVE, an open upload to the internet survived failover (paused 14.8 s, pings lost for about 7 s) and fail-back (paused 1.2 s, one ping lost). With two copies of the controller on different workers, a reboot of the worker holding the active vSRX and one copy cut internet traffic for about 15 s and the upload was kept; with one copy it was cut for 3 min 51 s and the upload was lost. A worker reboot cut traffic for 13 to 14 s with the vSRX disks on ODF Ceph, because the backup's disk froze until Ceph marked the rebooted worker's OSDs down; with the disks on File Storage for VPC it cut traffic for 6 to 7.5 s in two runs, and an open upload was kept. Not run: a worker that stays down, inbound traffic, the jumbo-frame fabric, more than one client." -->
<!-- style: v1 -->

One router VM is a single point of failure. This page measures four HA designs for a vSRX router on ROVS and which one kept traffic flowing.

The runs used vSRX 3.0 and Junos 25.2R1.9, on the network from [74 -- Route a Layer 2 network out with a Juniper vSRX VM on ROVS](74-vsrx-router-vm.md). The two vSRX VMs of each pair ran on different workers. **One design worked: Multinode High Availability (MNHA), with limits.** Two were blocked by the cluster network. Everything here is one run on one cluster.
<!-- ev: design-scope -->

## Terms used in this tutorial

- **vSRX**: the Juniper router VM of [74 -- Route a Layer 2 network out with a Juniper vSRX VM on ROVS](74-vsrx-router-vm.md).
- **VRRP**: the protocol that Design 2 uses to share the inside gateway address `10.19.0.1` between two vSRX VMs. A VRRP router answers for the shared address from the VRRP virtual MAC address ([RFC 5798, section 7.3](https://www.rfc-editor.org/rfc/rfc5798#section-7.3)).
- **Chassis cluster**: Juniper's older HA design. Two vSRX VMs act as one device.
- **MNHA** (Multinode High Availability): Juniper's newer design. Two independent vSRX VMs, each with its own control plane, keep in step over an IP link between them.
- **ICL** (inter-chassis link): the IP link between the two VMs of an MNHA pair.
- **FIPS mode**: a mode in which a Junos device uses only approved algorithms and enforces stricter rules on keys and passwords. FIPS 140 is a US government standard for cryptographic modules.
- **IKE process** (`kmd`): the legacy IKE process of Junos. With `junos-ike` installed, `iked` runs in its place.
- **`junos-ike`**: Juniper's optional package for the IKE process, included in the Junos OS software download image.
- **Geneve**: the UDP encapsulation (outer port 6081) in which traffic crosses between the workers.

## The result

One design worked: Multinode High Availability (MNHA), with limits. The results of all four are in the table.

| Design | Failover | Open connections | On ROVS |
|---|---|---|---|
| **1. One vSRX** | None. A restart cut traffic for **228 s**. A worker failure needs a person first ([50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md)) | Lost | Works |
| **2. Two vSRX with VRRP** | Never started | -- | **Blocked**: the network drops the VRRP virtual MAC address |
| **3. Chassis cluster** | Never formed | -- | **Blocked**: the control-link heartbeats are multicast and did not cross workers; the fabric link and the shared interfaces use MAC addresses the network drops |
| **4. MNHA, hybrid mode** | **About 7 s** after a forced stop of the active VM. Fail-back: no loss | **Kept**, to the internet too, when a controller moves a floating IP to the active vSRX ([Keeping internet connections: a floating IP moved by a controller](#keeping-internet-connections-a-floating-ip-moved-by-a-controller)) | **Works**. The sync link is encrypted only when carried over GRE ([An encrypted ICL that works: carry it over GRE](#an-encrypted-icl-that-works-carry-it-over-gre)) |

Table: Results of the four vSRX high availability designs on ROVS

The reason behind both blocked designs is one rule of the cluster network.

## The rule that decides it: one MAC address per VM port

On a Layer 2 network with no IP management, OVN-Kubernetes lets each VM port send only from that port's own MAC address. Red Hat states it for networks with no subnets: *"port security only prevents MAC spoofing"* ([Creating a localnet CUDN](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/multiple_networks/secondary-networks), quoted in [21 -- Choose and configure CUDN and UDN networks on ROVS](21-understanding-cudn-and-udn.md)). It is visible in OVN. On the inside network of this page, every port held exactly one address:

```
$ ovn-nbctl --columns=name,addresses,port_security find logical_switch_port \
    'external_ids:"k8s.ovn.org/nad"="vsrx-test/vsrx-south"'
name                : vsrx.test.vsrx.south_vsrx-test_virt-launcher-vsrx-4fqw8
addresses           : ["02:85:a7:ee:f4:c1"]
port_security       : ["02:85:a7:ee:f4:c1"]
```

The IP address is not checked. Only the MAC address is.

A router HA design that moves a **virtual MAC address** between two VMs therefore fails on this network. A design that moves only an **IP address**, and announces it from each VM's own MAC address, can work. On the VPC side the rule is stricter still: the VPC delivers frames only for the MAC address of each VNI ([72 -- Build a BSDRP router VM between a VPC subnet and Layer 2](72-bsdrp-router-vm.md)).

Upstream OVN-Kubernetes added a setting to turn this check off per network (`macSecurityMode`, commit [`5551f93`](https://github.com/openshift/ovn-kubernetes/commit/5551f93f17302e22acb21444c53cc5f8fa04fa2e)). The commit was not in the `release-4.21`, `release-4.22` or `release-4.23` branches when checked, and the cluster's `ClusterUserDefinedNetwork` resource had no field for it.

**What that setting would and would not change.** It removes the MAC check, which is what blocked VRRP here. The setting does not touch multicast delivery, so the chassis cluster would still meet the heartbeat problem described in Design 3: chassis cluster.
<!-- ev: macsecuritymode-effect -->

## Design 1: one vSRX

This is the router from [74 -- Route a Layer 2 network out with a Juniper vSRX VM on ROVS](74-vsrx-router-vm.md), with nothing added.

![Diagram: one vSRX is the only router between the VPC subnet and the Layer 2 network, so a restart or a worker failure cuts the client's traffic.](images/75/design1-one-vsrx.drawio.svg)

[Download the diagram](images/75/design1-one-vsrx.drawio.svg) to edit it in draw.io.

The diagram shows one vSRX between the VPC subnet 10.250.2.0/24 and the Layer 2 network 10.19.0.0/24, with the client VM 10.19.0.10 behind it. The key under the drawing gives the measured results: live migration, 3 of 900 pings lost at 0.2 s; restart, 228 s outage; worker failure, needs a person first.

- **Planned maintenance.** A live migration lost 3 of 900 pings sent at 0.2 s ([74 -- Route a Layer 2 network out with a Juniper vSRX VM on ROVS](74-vsrx-router-vm.md#part-6-what-was-proven)). Draining a worker live-migrates the VM ([50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md)).
- **A restart.** With no partner VM, `virtctl restart` cut the client's traffic for **228 seconds**, from the last reply before the restart to the first reply after it (ping every 0.5 s).
- **A worker failure.** On a stock ROVS cluster nothing restarts the VM by itself. A person must remove the failed worker first, and then the VM boots elsewhere ([50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md#vm-restart-after-a-node-failure)). Add the 228 seconds to that.
<!-- ev: one-vsrx-restart -->

## Design 2: two vSRX with VRRP

Two independent vSRX VMs, each with its own VNI, share the inside gateway address `10.19.0.1` through VRRP.

![Diagram: two vSRX VMs with VRRP, where the master's ARP reply from the virtual MAC is dropped by OVN port security, so the client's ARP for 10.19.0.1 fails.](images/75/design2-vrrp.drawio.svg)

[Download the diagram](images/75/design2-vrrp.drawio.svg) to edit it in draw.io.

The diagram shows two vSRX VMs. vSRX A, the VRRP master, has `ge-0/0/0` 10.250.2.10 on VNI A, `ge-0/0/1` 10.19.0.2 and port MAC 02:85:a7:ee:f4:c1. vSRX B, whose state was not read, has `ge-0/0/0` 10.250.2.11 on VNI B, `ge-0/0/1` 10.19.0.3 and port MAC 02:85:a7:ee:f4:c5. The shared address 10.19.0.1 is on the Layer 2 network 10.19.0.0/24. The client sends an ARP request for 10.19.0.1, and A's ARP reply comes from the virtual MAC 00:00:5e:00:01:01. OVN port security allows only A's port MAC 02:85:a7:ee:f4:c1, so it drops the reply (numbers 1 and 2 in the key), and the client's ARP for 10.19.0.1 fails (number 3).

VM A held the address:

```
Interface     State       Group   VR state VR Mode   Timer    Type   Address
ge-0/0/1.0    up              1   master   Active      A  0.329 lcl    10.19.0.2
                                                                vip    10.19.0.1
```

The client could reach A's own address and could not resolve the shared one:

```
$ ping -c2 10.19.0.2        2 packets transmitted, 2 received, 0% packet loss
$ ip neigh show dev enp2s0
10.19.0.1 FAILED
10.19.0.2 lladdr 02:85:a7:ee:f4:c1 DELAY
```

A VRRP router answers for the shared address from the VRRP virtual MAC address, `00-00-5E-00-01-{VRID}` ([RFC 5798, section 7.3](https://www.rfc-editor.org/rfc/rfc5798#section-7.3)). That address is not in the port's `port_security` list, so the answer never reaches the client.

Juniper's VRRP configuration page lists the statements of a `vrrp-group`: `accept-data`, `advertise-interval`, `authentication-key`, `authentication-type`, `fast-interval`, `preempt`, `priority-number`, `track` and `virtual-address`. None of them selects the MAC address. The same page says the group number "must be the decimal equivalent of the last hexadecimal byte of the virtual MAC address" ([Juniper: Configuring Basic VRRP Support](https://www.juniper.net/documentation/us/en/software/junos/high-availability/topics/topic-map/vrrp-configuring.html)).

The vSRX's own help agrees: `help apropos vrrp` lists no option that selects the MAC address. On one vSRX and one client on the Layer 2 network, three settings were tried: a plain group, the same group with `accept-data`, and a group whose virtual address is the interface's own address (the address owner, priority 255). In all three the vSRX became master and used the virtual MAC address `00:00:5e:00:01:01`, and the client's ARP request for the virtual address got no reply. With the address owner setting, the client could no longer resolve the vSRX's own address either, which it could before VRRP was configured.
<!-- ev: vrrp-own-mac-option -->

## Design 3: chassis cluster

Two vSRX VMs act as one device. They need a control link (`em0`, which must be the second NIC), a fabric link, and shared `reth` interfaces. The VMs had five NICs in this order: pod network (`fxp0`), control, fabric, VPC side, inside. Each was put in cluster mode with `set chassis cluster cluster-id 1 node <0|1> reboot`.

![Diagram: a chassis cluster of two vSRX nodes, where the control, fabric and reth1 links each fail and the reth0 link was not tested.](images/75/design3-chassis-cluster.drawio.svg)

[Download the diagram](images/75/design3-chassis-cluster.drawio.svg) to edit it in draw.io.

The diagram shows the two chassis cluster nodes and the four networks they use. The control link `em0` of each node joins the control network, and multicast heartbeats to 224.255.255.250 are not delivered across workers (OVN multicast snooping), number 1. `ge-0/0/0` (fab0) and `ge-7/0/0` (fab1) join the fabric network, where probes from Juniper MACs 4c:96:14:... are dropped, not the port MAC, number 2. `reth1`, made of `ge-0/0/2` on node 0 and `ge-7/0/2` on node 1, has 10.19.0.254 and MAC 00:10:db:ff:10:01 on the Layer 2 network 10.19.0.0/24, and its virtual MAC is dropped, number 3. `reth0`, made of `ge-0/0/1` and `ge-7/0/1` with 10.250.2.20, goes to the VPC subnet and was not tested (grey, dashed). `fxp0` on each node is on the pod network.

`fxp0` on each node is on the pod network, as in [74 -- Route a Layer 2 network out with a Juniper vSRX VM on ROVS](74-vsrx-router-vm.md). It failed in three places.

**The control link.** Both nodes came up as primary, each reporting the other as `lost`. Node 0 sent heartbeats and node 1 received none:

```
Heartbeat packets sent: 135
Heartbeat packets received: 0
```

A capture on the worker showed the heartbeats going to a multicast address, `129.16.0.1 > 224.255.255.250: ip-proto-250`. Unicast traffic between the two nodes on the same link did pass. `ovn-trace` showed OVN sending the heartbeat only to members of the multicast group it had learned, and that group held node 0's own port only. **OVN multicast snooping is on by default** for a new Layer 2 network (`mcast_snoop="true"`, read on a network created for the check). Juniper's KVM guide says to turn IGMP snooping off on the host for this link ([Juniper: vSRX cluster staging and provisioning for KVM](https://www.juniper.net/documentation/us/en/software/vsrx/vsrx-consolidated-deployment-guide/vsrx-kvm/topics/task/security-vsrx-cluster-stage-provisioning-kvm.html)).

- Setting `k8s.ovn.org/multicast-enabled=true` on the namespace changed nothing.
- Setting `mcast_snoop=false` by hand on the OVN switch let the heartbeats through (49 received), and node 1 became `secondary-hold`. **This is a hand edit to an object OVN-Kubernetes manages.** It set the value back to `true` after a later change to the namespace. It is not a setting you can rely on.

**The fabric link.** The fabric probes left from Juniper MAC addresses, not from the VM port's MAC:

```
4c:96:14:f4:c8:ae > 4c:96:14:f4:cd:ae, ethertype IPv4: 30.17.1.200 > 30.17.0.2: ip-proto-144
```

The port's own address was `02:85:a7:ee:f4:ca`. Probes received: 0. `Fabric link status: Down`.

**The shared interface.** `reth1` took the cluster's virtual MAC address, and the client could not reach it:

```
reth1   Current address: 00:10:db:ff:10:01
$ ping -c3 -W1 10.19.0.254     3 packets transmitted, 0 received, 100% packet loss
10.19.0.254 dev enp2s0 INCOMPLETE
```

The VPC side would meet the same problem at the VNI, which accepts only its own MAC address.
<!-- ev: chassis-cluster-vpc-leg -->

!!! note "Cluster mode asks for a root password"
    The standalone vSRX accepted a configuration with only an SSH key for `root`. In cluster mode the commit failed with `Missing mandatory statement: 'encrypted-password'` until a password hash was added.

Juniper also requires 9000-byte frames on the fabric link.

## Design 4: Multinode High Availability (MNHA)

Two independent vSRX VMs, each with its own control plane, keep in step over an IP link between them, the inter-chassis link (ICL). Juniper lists it for vSRX on KVM ([Juniper: MNHA support for vSRX](https://www.juniper.net/documentation/us/en/software/junos/high-availability/topics/concept/multinode-high-availability-vsrx-instances.html)) and describes three ways to move traffic to the active node: route changes, a shared gateway address, or both ([Juniper: Multinode High Availability](https://www.juniper.net/documentation/us/en/software/junos/high-availability/topics/concept/mnha-overview.html)).

**The shared gateway address can use each VM's own MAC address.** A virtual MAC address is used only when `use-virtual-mac` is set. Juniper's example recommends it *"except where the surrounding infrastructure would not support a moving virtual MAC address"* ([Juniper: MNHA in a default gateway deployment](https://www.juniper.net/documentation/us/en/software/junos/high-availability/topics/example/mnha-configuration-example-default-gateway-deployment.html)). ROVS is that case. So the design here leaves it out.

## Design 4: the design

![Diagram: two vSRX VMs with MNHA, one ACTIVE and one BACKUP, joined by an unencrypted ICL network; the client reaches 10.19.0.1 on the active VM and fails over to the backup in about 7 seconds.](images/75/design4-mnha.drawio.svg)

[Download the diagram](images/75/design4-mnha.drawio.svg) to edit it in draw.io.

The diagram shows two vSRX VMs on different workers. vSRX A, local-id 1, ACTIVE: ge-0/0/0 10.250.2.10 on VNI A, ge-0/0/1 10.19.0.2, ge-0/0/2 10.22.0.1. vSRX B, local-id 2, BACKUP: ge-0/0/0 10.250.2.11 on VNI B, ge-0/0/1 10.19.0.3, ge-0/0/2 10.22.0.2. The ge-0/0/2 ports join the ICL network (Layer 2), marked unencrypted. In this design, the encrypted link with Juniper's IKE package came up once, and some of its packets were lost between the workers; the sections on the GRE tunnel give the encrypted link that stayed up. The shared address 10.19.0.1 sits on the active VM's own MAC, with no use-virtual-mac, on the Layer 2 network 10.19.0.0/24 with the client 10.19.0.10. Each VM translates to its own VNI address; there is no shared outside address. The key under the drawing gives the results: forced stop of A, about 7 s outage, B takes 10.19.0.1; fail-back, no loss; open connections lost when the outside address does not move (the sections on the shared outside address and the floating IP keep them).

- The ICL is a third network, a Layer 2 `ClusterUserDefinedNetwork` with `ipam: {mode: Disabled}`, on a fourth NIC (`ge-0/0/2`).
- The inside gateway `10.19.0.1` is the shared address, on the active VM's own MAC.
- The outside has no shared address. The VPC cannot move one, so each VM keeps its own VNI and translates to its own address.
- A pod anti-affinity rule kept the two VMs on different workers.

## Design 4: the configuration

On A. B is the same with the IDs and addresses swapped and `activeness-priority 1`:

```
set interfaces ge-0/0/1 unit 0 family inet address 10.19.0.2/24
set interfaces ge-0/0/2 unit 0 family inet address 10.22.0.1/24
set chassis high-availability local-id 1
set chassis high-availability local-id local-ip 10.22.0.1
set chassis high-availability peer-id 2 peer-ip 10.22.0.2
set chassis high-availability peer-id 2 interface ge-0/0/2.0
set chassis high-availability peer-id 2 liveness-detection minimum-interval 200
set chassis high-availability peer-id 2 liveness-detection multiplier 3
set chassis high-availability services-redundancy-group 1 deployment-type hybrid
set chassis high-availability services-redundancy-group 1 peer-id 2
set chassis high-availability services-redundancy-group 1 activeness-priority 200
set chassis high-availability services-redundancy-group 1 preemption
set chassis high-availability services-redundancy-group 1 virtual-ip 1 ip 10.19.0.1/24
set chassis high-availability services-redundancy-group 1 virtual-ip 1 interface ge-0/0/1.0
set chassis high-availability services-redundancy-group 1 monitor interface ge-0/0/0
set chassis high-availability services-redundancy-group 1 monitor interface ge-0/0/1
set chassis high-availability services-redundancy-group 1 active-signal-route 10.39.1.1
set chassis high-availability services-redundancy-group 1 backup-signal-route 10.39.1.2
set security zones security-zone halink host-inbound-traffic system-services high-availability
set security zones security-zone halink host-inbound-traffic system-services ike
set security zones security-zone halink host-inbound-traffic system-services ping
set security zones security-zone halink host-inbound-traffic protocols bfd
set security zones security-zone halink interfaces ge-0/0/2.0
```

Four things the commit or the status forced:

- **`deployment-type switching` was refused:** `virtual-ip index 2 is mandatory for switching deployment type`. Switching mode needs a shared address on both sides, and the VPC side cannot have one. **Hybrid mode** needs one shared address only.
- **Hybrid mode wants signal routes:** `active-signal-route is mandatory for hybrid deployment type`. MNHA installs them to tell routers which VM is active. Nothing on the VPC side reads them, so these are placeholders.
- **The encrypted ICL was refused:** `'ha-link-encryption' can be configure only in FIPS mode`. **The cause was a missing package, not FIPS mode.** Juniper's preparation page says *"You must install IKE package for enabling ICL encryption"* ([Juniper: prepare for MNHA](https://www.juniper.net/documentation/us/en/software/junos/high-availability/topics/concept/mnha-preparation.html)). See [Encrypting the ICL](#encrypting-the-icl). Juniper's overview says *"You must encrypt the ICL using IPsec VPN."* Without the GRE tunnel, the pair ran with `Encrypted: NO`. The state the two VMs exchange crosses the ICL network in clear. That network exists only inside the cluster, in this namespace. The encrypted form that works is in [An encrypted ICL that works: carry it over GRE](#an-encrypted-icl-that-works-carry-it-over-gre).
- **BFD must be allowed into the ICL zone.** Without `protocols bfd`, the ICL showed `Conn State: DOWN` although the two VMs could ping each other. With it, `UP`.

After a commit, Junos printed `High Availability Mode changed, please reboot the device`. Both VMs were restarted once.

## Design 4: what was proven

The pair formed:

```
vSRX A:  Encrypted: NO   Conn State: UP   Cold Sync Status: COMPLETE   Status: ACTIVE   Health Status: HEALTHY
vSRX B:  Encrypted: NO   Conn State: UP   Cold Sync Status: COMPLETE   Status: BACKUP   Health Status: HEALTHY
```

The shared address showed `INSTALLED` on A and `NOT INSTALLED` on B. **The client resolved `10.19.0.1` to A's own MAC address**, `02:85:a7:ee:f4:c1`, and reached `1.1.1.1` through it.

**A crash moved the traffic to B in about 7 seconds.** The client pinged `1.1.1.1` every 0.2 s. Then A was stopped with `virtctl stop vsrx --grace-period 0 --force`. Replies 134 to 167 were missing: 34 replies, about 7 seconds, counted from the forced stop. After it, B showed `Status: ACTIVE`, the client resolved `10.19.0.1` to B's MAC address (`02:85:a7:ee:f4:c5`), and B's session table showed the client translated to B's own address:

```
In: 10.19.0.10/3520 --> 1.1.1.1/417;icmp, If: ge-0/0/1.0, HA Wing State: Active,
Out: 1.1.1.1/417 --> 10.250.2.11/30151;icmp, If: ge-0/0/0.0, HA Wing State: Active,
```

**Fail-back lost nothing.** A was started again. With `preemption`, it went from `HOLD` to `ACTIVE` and took the shared address back. The client, pinging every 0.2 s, missed no reply.

**An open connection did not survive.** A download was running through A at the failover. After it, the client's socket still showed `ESTAB`, but `bytes_received` stayed at 8,679,710 for over 100 seconds. Two things can explain it, and this run cannot separate them:

1. **The outside address changed.** The connection was translated to A's address, `10.250.2.10`. That address belongs to A's VNI. B can only send from `10.250.2.11`, so it cannot carry the old connection on.
2. **The state may not have reached B.** Before the failover, `show security flow session source-prefix 10.19.0.10` on B returned `Total sessions: 0`, while the cold sync showed `COMPLETE`. A later run, on a rebuilt pair (outside network a Layer 2 network with one server on it, no VPC) in the same hybrid configuration, showed that the command does not list synchronised sessions on the backup. `show security flow session` on the backup listed only the pair's own control sessions, with the source, destination and protocol filters or without one. B's counters (`show chassis high-availability data-plane statistics`) showed `Session create 60006` received after a cold sync, so sessions did reach B. After A was stopped, B became `ACTIVE`, listed many sessions, and had no TCP session for the open download. The UDP sessions B listed after the takeover were translated to B's own address, `10.250.2.11`. It is not known whether the synchronised sessions (translated to A's address) were listed on B after the takeover, and why the TCP connection was not.
<!-- ev: open-connection-after-failover -->

For connections to survive, the outside address would also have to move to the new active VM. A shared address that the VPC API moves was tested later; see [Keeping open connections](#keeping-open-connections-a-shared-outside-address).

## MNHA in FIPS mode

FIPS 140 is a US government standard for cryptographic modules. In FIPS mode a Junos device uses only approved algorithms and enforces stricter rules on keys and passwords ([Juniper: Common Criteria guide for vSRX 3.0](https://www.juniper.net/documentation/us/en/software/ccfips22.2/cc-security-vSRX3.0/cc-security-vSRX3.0.pdf), chapter "How FIPS Mode of Operation Differs"). This section tried to get the encrypted ICL that the vSRX refused outside FIPS mode.

**Turning it on.** Juniper's steps for vSRX 3.0 are: wipe the device (zeroize), `set system fips level 2`, commit and reboot. Without the wipe, the commit was refused, and the vSRX named the root SSH key:

```
'"ssh-ed25519 AAAA... vsrx-test"'
  Critical security parameter must be deleted before entering FIPS mode
```

Juniper's guide lists deleting a vSRX VM from disk as a way to zeroize. So both VMs were deleted with their disks and created again, with a first-boot `juniper.conf` holding `fips { level 2; }`, a root password hash, and the MNHA settings, but no keys. The first boot committed it in one step, and the prompt read `root@vsrx-rovs:fips>`. After one restart, the MNHA pair formed again, unencrypted, as before.

FIPS mode refused two things:

- **An Ed25519 SSH key:** `invalid value: ssh-ed25519 ...`. An ECDSA P-256 key, set with `ssh-ecdsa`, was accepted. Juniper's guide lists ECDSA (P-256, P-384, P-521) and RSA keys for FIPS mode.
- **Any pre-shared key.** Under `security ike policy`, `set pre-shared-key ?` returned `No valid completions`. So the ICL had to use certificates.

**The ICL with certificates.** Each VM got an ECDSA P-256 key pair and a self-signed certificate (`request security pki generate-key-pair`, `request security pki local-certificate generate-self-signed`). Each VM loaded the other's certificate into a CA profile with revocation checking off. The IKE proposal used `authentication-method ecdsa-signatures-256`. The commit set two more rules for an encrypted ICL:

```
HA Link Encryption enabled VPN can only refer to proposal with AESCBC_128, AESCBC_192 or AESCBC_256
HA Link Encryption enabled VPN can only refer to proposal with HMAC_SHA1
```

Juniper's own MNHA example uses `aes-256-gcm` for this proposal. With `aes-256-cbc` and `hmac-sha1-96`, the commit passed.

## The IKE process crash in FIPS mode

**Then the IKE process crashed.** (This was the legacy IKE process; see [Encrypting the ICL](#encrypting-the-icl) for what changed with Juniper's IKE package.) Both VMs showed `Encrypted: YES` and `Conn State: DOWN`. No `kmd` process was running, and `/var/tmp` held five `kmd.core.*.gz` files from each attempt. The `kmd` log was empty, and an IKE trace file set up for the purpose was never created, so the process died before it logged anything. `restart ipsec-key-management` started it, and it crashed again within seconds.

- **Control:** the IKE proposal from Juniper's MNHA example (`aes-256-cbc`, `sha-256`, `group14`) in place of `aes-256-gcm` and `group19`. Same crash.
- **Control:** the ICL VPN removed, the certificates kept. No new core files, `Conn State: UP`, A active and B backup.

**While `kmd` was down, both VMs reported `Status: ACTIVE`.** Both then claimed `10.19.0.1`. In this run, a broken ICL was a split-brain, not a safe state.

**Failover in FIPS mode, unencrypted, was unchanged.** A forced stop of A cost 33 replies at 0.2 s, about 6.6 seconds, and B took `10.19.0.1`.
<!-- ev: fips-mode-mnha -->

## Encrypting the ICL

**Juniper's ICL encryption needs the `junos-ike` package.** *"By default … the legacy IKE architecture is executed,"* and the IKE package *"is an optional package included in the Junos OS software download image"* ([Juniper: prepare for MNHA](https://www.juniper.net/documentation/us/en/software/junos/high-availability/topics/concept/mnha-preparation.html)). On this vSRX it sat unused at `/packages/db/junos-img-…/contents/junos-ike.tgz`. It installs with:

```
request system software add optional://junos-ike.tgz
```

The vSRX verified Juniper's signature and restarted its management process. After a restart of the VM, `iked` ran in place of `kmd`. Every refusal and crash in the Design 4 configuration and in the IKE process crash came from the legacy process:

| | Legacy IKE (`kmd`) | With `junos-ike` (`iked`) |
|---|---|---|
| `ha-link-encryption` outside FIPS mode | refused | accepted |
| IPsec proposal for the ICL | AES-CBC and HMAC-SHA1 only | AES-256-GCM accepted, as in Juniper's example |
| IKE process with the encrypted ICL | crashed on every start | stayed up |

Table: The IKE process with and without the junos-ike package

Two runs then followed Juniper's documented pattern:

- **Outside FIPS mode, with a pre-shared key.** Both VMs rebuilt on new disks, `junos-ike` installed, Juniper's example proposals (IKE: `aes-256-cbc`, `sha-256`, `group14`; IPsec: `aes-256-gcm`). The commit also wanted a root password hash.
- **In FIPS mode, with CA-issued node-local certificates.** Each VM made a node-local key pair and certificate request (`request security pki node-local generate-key-pair`, `request security pki node-local generate-certificate-request`), a test CA signed both, and each VM loaded the CA into a CA profile and its own certificate with `request security pki node-local local-certificate load`. The IKE policy named `certificate local-certificate` and `trusted-ca ca-profile`. Juniper documents node-local PKI for the ICL from Junos 22.3R1.

**Both runs ended the same way.** The tunnel came up:

```
Total active tunnels: 1     Total IPsec sas: 1
<495003 ESP:aes-gcm-256/aes256-gcm 0x0007365c 3308/ unlim - root 500 10.22.0.2
```

and the ICL stayed `DOWN`, with A and B reporting `HOLD`/`ACTIVE` in place of `ACTIVE`/`BACKUP`.

**What the packets showed** (the run outside FIPS mode, traced end to end):

- **Both VMs did encrypt their ICL traffic.** Junos flow tracing showed each VM's liveness packets (`180.100.1.x` to UDP 4784) `going into tunnel` and leaving on `ge-0/0/2`, and a capture on each VM's port showed ESP leaving it, about one packet a second. `show security ipsec statistics` read `Encrypted packets: 0` throughout, so that counter does not count ICL traffic.
- **Some of the ESP never arrived.** Captured on both workers at once: A's ESP left worker A's `eth0`, inside Geneve (outer UDP to port 6081), and never reached worker B's `eth0`. B's ESP, with its own SPI, did reach A. A's other traffic to B, such as IKE on UDP 500, did reach B. Where B's ESP arrived, A decrypted it and passed it to its control plane.
- **It changed with each new tunnel.** In one run a re-commit produced new SAs; ESP then crossed both ways (about 72 packets each way in 15 s), and the pair reached `Encrypted: YES`, `Conn State: UP`, `Cold Sync Status: COMPLETE`, A `ACTIVE`, B `BACKUP`, both `HEALTHY`. After later re-commits, ESP was lost again, once in both directions.
- **The worker security groups allow all UDP between workers.** They did not explain it.
<!-- ev: icl-esp-loss -->

## What the test found: ESP dropped between bare metal workers {#the-cause-the-vpc-drops-esp-on-bare-metal-workers}

On this cluster, the VPC dropped ESP between the bare metal workers, also inside Geneve. IBM states the outer case: *"ESP protocol packets are supported only on instances with Gen2 profiles. On instances with other profiles, and on all bare metal servers, inbound and outbound ESP packets are always dropped"* ([IBM: security group limitations](https://cloud.ibm.com/docs/vpc?topic=vpc-using-security-groups#limitations-security-groups)). The ICL's ESP crosses between workers inside Geneve, which is UDP, and IBM's text does not cover that case. A test without any vSRX showed it applies anyway:

- **Two Fedora VMs, plain ESP, 20 SPI pairs:** 3 of 20 pairs worked across two workers, 20 of 20 on one worker.
- **One captured packet, replayed from a worker:** lost while it carried ESP. With the inner protocol changed to UDP or GRE, or sent to any UDP port other than Geneve's 6081, it arrived. A different outer source port made no difference.
- **What decides it is the SPI and the inner destination address.** Changing the sequence number, the payload or the inner source address did not change the result. About one SPI in five passed, the same ones on every worker pair and Geneve network ID tried.
- **No drop counter moved** on either worker's network card. The loss is in the VPC data path, underneath the host.
- **ESP in UDP 4500 (NAT traversal) crossed for 20 of 20 SPIs.**
<!-- ev: esp-drop-test -->

That explains why the ICL worked for some tunnels and not others: each new tunnel has new SPIs.

**The vSRX could not be made to send the ICL's ESP inside UDP 4500.** Junos uses UDP 4500 only when it detects NAT between the peers, and on this vSRX nothing forces it:

- `set security ike gateway … packet-encapsulation` exists in the schema, but the vSRX ignores it: `Warning: statement ignored: unsupported platform (vsrx)`.
- A static NAT address for B on the ICL did make Junos detect NAT and move IKE to UDP 4500. But B sent its own UDP 4500 packets from its real address, past its own source NAT, and A expected the NAT address. No IPsec SA formed.
- Letting only A start the tunnel would avoid that. Junos refuses it: `When ha-link-encryption is enabled, establish-tunnels responder-only configuration is not allowed`.

So the NAT would have to sit outside both vSRX, in the ICL's path, which adds a device the HA pair depends on.

## An encrypted ICL that works: carry it over GRE {#an-encrypted-icl-that-works-carry-it-over-gre}

**In the test, ESP inside GRE crossed between the two workers for every pair tried.** Between the two Fedora VMs, ESP over a GRE tunnel worked both ways for 20 of 20 SPI pairs, where plain ESP worked for 3 of 20.

![Diagram: the ICL between vSRX A and vSRX B runs over a GRE tunnel between ge-0/0/2 addresses 10.22.0.11 and 10.22.0.12, and its ESP travels inside GRE, inside Geneve, between the two workers.](images/75/icl-over-gre.drawio.svg)

[Download the diagram](images/75/icl-over-gre.drawio.svg) to edit it in draw.io.

The diagram shows vSRX A on one worker and vSRX B on another. On A, `ge-0/0/2` is `10.22.0.11` on the ICL network. The GRE interface `gr-0/0/0` has `10.24.0.1/30`, with the tunnel source `10.22.0.11` and destination `10.22.0.12`. A's HA settings use the local IP `10.24.0.1`, the peer ID 2 and the peer IP `10.24.0.2` over `gr-0/0/0.0`, and `gr-0/0/0.0` is in the security zone `halink`. B's `ge-0/0/2` is `10.22.0.12`, its `gr-0/0/0` is `10.24.0.2`, and it mirrors A's configuration. Between the workers, the ESP of the ICL travels inside GRE, inside Geneve. In the encrypted run, the ICL showed `Encrypted: YES` and `Conn State: UP`. Keys were renewed eight times on demand and once at the end of the lifetime. A cold sync of 50,000 sessions completed. A failover took about 6.8 seconds, and a fail back lost nothing.

So the ICL was moved onto a GRE tunnel between the two vSRX. The ICL's ESP then travels inside GRE, inside Geneve. On A (ICL addresses on `ge-0/0/2` were `10.22.0.11` and `10.22.0.12` in this run). B mirrors it:

```
set interfaces gr-0/0/0 unit 0 tunnel source 10.22.0.11
set interfaces gr-0/0/0 unit 0 tunnel destination 10.22.0.12
set interfaces gr-0/0/0 unit 0 family inet address 10.24.0.1/30
set security zones security-zone halink interfaces gr-0/0/0.0
set chassis high-availability local-id local-ip 10.24.0.1
set chassis high-availability peer-id 2 peer-ip 10.24.0.2
set chassis high-availability peer-id 2 interface gr-0/0/0.0
```

The encryption settings are the ones from the run outside FIPS mode in Encrypting the ICL (pre-shared key, `aes-256-gcm`, `ha-link-encryption`, `vpn-profile` on the peer). The two vSRX ran on different workers throughout.

- **Unencrypted first:** the ICL came up over GRE (`Conn State: UP`, `Cold Sync Status: COMPLETE`, A `ACTIVE`, B `BACKUP`).
- **Encrypted:** both reported `Encrypted: YES`, `Conn State: UP`, `HEALTHY`. A capture on worker A showed the ICL's ESP inside GRE both ways, 57 packets each way in 12 s.
- **New keys, eight times:** `clear security ike security-associations ha-link-encryption` on A, wait 45 s, check. All eight produced new SPIs, and all eight came back `Encrypted: YES`, `Conn State: UP` on both. (`clear security ipsec security-associations` without `ha-link-encryption` did not touch the ICL's SAs.)
- **New keys at the end of the lifetime:** no command, the vSRX renewed the keys itself. A script checked both vSRX every 34 s for 35 minutes. Between 10:35:25 and 10:35:57 UTC both changed to new SPIs. All 61 checks on each vSRX showed `Encrypted: YES`, `Conn State: UP`.
- **Session sync, 50,000 sessions:** the client sent UDP to 50,000 destination ports, which made 50,008 sessions on A. B's counters showed 50,076 session-create messages received over the encrypted ICL. B's own session summary still showed 8.
- **Cold sync, 50,000 sessions:** with that load running, B was restarted. Its ICL came up at 11:38:34 UTC and the cold sync completed at 11:38:49, with 50,001 session creates received and `Receive Error : 0`. B went from `HOLD` to `BACKUP` at 11:39:46. The GRE interface MTU was 1476; nothing in one run showed a size problem.
- **Cold sync, 60,000 sessions (rebuilt pair, ICL not encrypted):** a client sent UDP to 60,000 destination ports every 15 s, so A held about 54,000 to 60,000 sessions. B was started. Its ICL came up 120 s after the VM start (12:05:33 UTC), including its boot time, and the cold sync was `COMPLETE` 6 s later (12:05:39). B's counters showed 60,006 session creates received.
- **Failover, encrypted:** a forced stop of A while the client pinged 1.1.1.1 every 0.2 s lost 34 of 300 replies, about 6.8 s. B took over.
- **Fail-back, encrypted:** starting A again lost 0 of 1200 replies. A returned to `ACTIVE`, the ICL to `Encrypted: YES`, `Conn State: UP`.
- **Worker reboot, encrypted:** A was live-migrated to the third worker, which ran no other VMs. Then `ibmcloud ks worker reboot` restarted that worker. B's log:

    | UTC | Event |
    |---|---|
    | 11:53:49 | ICL to A down |
    | 11:53:54 | B `ACTIVE` ("Split Brain Prevention logic result") |
    | 11:56:35 | KubeVirt started A again, on another worker |
    | 11:59:01 | ICL up again, `Encrypted: YES` |
    | 12:00:12 | A `ACTIVE` again, B `BACKUP` ("HA state preemption") |

    Table: B's log during the worker reboot

    The client's ping started at 11:55:18. From then, through A's return, 0 of 1910 replies at 0.2 s were lost. The worker was `Ready` again at 11:56:32.
<!-- ev: gre-icl-pre-shared-key -->

## The encrypted ICL over GRE in FIPS mode

Both VMs were deleted with their disks and created again on two different workers. The first-boot `juniper.conf` held `fips { level 2; }`, the GRE ICL and the MNHA settings, but no keys. Then `junos-ike` was installed and the VMs restarted. The certificates were node-local ECDSA P-256 ones, as in MNHA in FIPS mode, with the GRE addresses in the certificates. The IKE proposal used `ecdsa-signatures-256`, `aes-256-cbc`, `sha-256` and `group14`, and the IPsec proposal used `aes-256-gcm`. The commit also demanded IKEv2:

```
IKE version 1 cannot be configured in IKE gateway which is associated with 'HA Link Encryption enabled' VPN
```

With `set security ike gateway MNHA_IKE_GW version v2-only`, the commit passed.

- **Encrypted:** both reported `Encrypted: YES`, `Conn State: UP`, `HEALTHY`. The IKE SA showed `IKEv2` and `ECDSA-256-signatures`, and the IPsec SA showed `aes-gcm (256 bits)`. A 12 s capture on worker A showed 62 GRE packets each way, 112 of them carrying ESP.
- **New keys, eight times:** all eight produced new SPIs, and all eight came back `Encrypted: YES`, `Conn State: UP` on both.
- **Failover:** a forced stop of A lost 32 of 300 replies at 0.2 s, about 6.4 s. B took over.
- **Fail-back:** starting A again lost 0 of 1200 replies. A returned to `ACTIVE` with the ICL encrypted and up.

<!-- ev: gre-icl-fips -->

The tunnel unit `st0.16000` cannot be put in a security zone (`Interface st0.16000 must be configured under interfaces`). A control with an ordinary route-based IPsec VPN between the two VMs, on its own `st0.1`, sent no IKE packet at all and was stopped before it was understood.

## Keeping open connections: a shared outside address {#keeping-open-connections-a-shared-outside-address}

This run used the FIPS-mode pair over GRE. Both vSRX translated the inside network to one shared address, `10.250.2.20`, instead of each to its own:

```
set security nat source pool shared-out address 10.250.2.20/32
set security nat source rule-set trust-to-untrust rule snat-all then source-nat pool shared-out
set security nat proxy-arp interface ge-0/0/0.0 address 10.250.2.20/32
```

`10.250.2.20` was a reserved IP on the outside subnet, bound to the active vSRX's VNI as a second address:

```
ibmcloud is subnet-reserved-ip-create vsrx-north-subnet --name vsrx-shared-out-ip --address 10.250.2.20 --auto-delete false
ibmcloud is virtual-network-interface-reserved-ip-bind vsrx-north-vni vsrx-shared-out-ip
```

Both VNIs were floating (cluster-scoped) attachments. IBM's known issue says the name, floating IPs, infrastructure NAT and security groups of such a VNI cannot be changed in place ([IBM: known issues for networking](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-known-issues-for-networking)). It does not name second addresses, and binding and unbinding one worked.

At failover the address was moved by hand from the CLI, right after the forced stop: `virtual-network-interface-reserved-ip-unbind` on A's VNI, then `-bind` on B's. The two calls took 12 to 17 s together. The VPC API had no failover trigger; something has to make these calls when the active vSRX changes.

**Before each failover, B held a copy of the open connection**, with the same shared address and port: `HA State: Warm`, `Pkts: 0`.

| Connection | Address moved? | Result |
|---|---|---|
| Download from the internet, through the subnet's public gateway | yes | Stalled; after 62 s the server sent a reset. **Lost** |
| Download from the internet, through the public gateway | no | Stalled; reset after 62 s. **Lost**. New pings to the internet lost only 32 of 1311 at 0.2 s |
| Download from a VM on the outside subnet (`10.250.2.30`), inside the VPC | yes | **Kept.** Stalled 110 s in the first run and 17 s in the second, then continued |
| Pings to that VM, second run | yes | 72 lost at 0.2 s, about 14 s |
| The same download, fail-back to A, address moved back | yes | **Kept** |
| Traffic inside the VPC from B, address still on A's VNI | no | Did not pass |

Table: Open connections through a failover with a shared outside address

The client capture for the internet case: after the failover, no packet from the server reached the client for 62 s. The client's next packet then drew a reset from the server, as if the server did not know the connection. The public gateway translates `10.250.2.20` to its own public address. IBM's public gateway pages describe only the outbound translation. A new connection through B worked at once.
<!-- ev: shared-address-internet-download -->

A floating IP in place of the public gateway, moved by a controller, is in the next section, [Keeping internet connections: a floating IP moved by a controller](#keeping-internet-connections-a-floating-ip-moved-by-a-controller).

## Keeping internet connections: a floating IP moved by a controller {#keeping-internet-connections-a-floating-ip-moved-by-a-controller}

This run used the FIPS-mode pair over GRE. Internet traffic left through a floating IP instead of the subnet's public gateway, and both vSRX translated the inside network to the floating IP's own public address.

![Diagram: two controller copies on different workers read each vSRX's state over SSH and move the floating IP vsrx-shared-fip to the VNI of the vSRX that is ACTIVE.](images/75/floating-ip-controller.drawio.svg)

[Download the diagram](images/75/floating-ip-controller.drawio.svg) to edit it in draw.io.

The diagram shows two vSRX, A and B, on different workers. A is `ACTIVE` and B is `BACKUP`. Each has a new outside VNI with infrastructure NAT off, `--allow-ip-spoofing false`, on the subnet `vsrx-north-subnet` with the security group `vsrx-north-sg`. A's VNI is `vsrx-fip-a-vni`, and B's was made the same way. The floating IP `vsrx-shared-fip` is on A's VNI, and both vSRX translate the inside network to its address, the public address that the internet sees. Two copies of the controller run on different workers. Each reads the state of each vSRX over SSH twice a second, and accepts an answer only if the SSH host key matches. When exactly one vSRX is `ACTIVE` and the floating IP is not on its VNI, the controller moves the floating IP there through the VPC API, as an IBM Cloud service ID that holds the VPC Infrastructure `Editor` role on one resource group. If both or neither are `ACTIVE`, it moves nothing. At a failover, the floating IP moves to B's VNI.

**Each vSRX got a new outside VNI with infrastructure NAT turned off.** IBM says infrastructure NAT translates the floating IP's public address to the private address ([IBM: about virtual network interfaces](https://cloud.ibm.com/docs/vpc?topic=vpc-vni-about)). With it off, the vSRX itself receives traffic for the public address, so its own NAT can answer for it. Infrastructure NAT cannot be changed in place on a floating VNI attachment ([IBM: known issues for networking](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-known-issues-for-networking)), so the VNIs were new:

```
ibmcloud is virtual-network-interface-create --name vsrx-fip-a-vni --vpc <vpc> --subnet vsrx-north-subnet \
    --sgs vsrx-north-sg --allow-ip-spoofing false --enable-infrastructure-nat false
ibmcloud is floating-ip-reserve vsrx-shared-fip --vni vsrx-fip-a-vni
```

B's VNI was made the same way. Each VM's outside interface was pointed at its new VNI's MAC address. On both vSRX:

```
set security nat source pool shared-out address <floating IP address>/32
```

`<floating IP address>` is the public address that `floating-ip-reserve` returned. The client's public address, seen from the internet, was that address.

**The controller.** A floating IP does not follow MNHA on its own. A small program in the cluster reads each vSRX's state over SSH twice a second. When exactly one vSRX is `ACTIVE` and the floating IP is not on its VNI, the program moves the floating IP there through the VPC API. If both or neither are `ACTIVE`, it moves nothing. The code and manifests follow this paragraph. It ran with an IBM Cloud service ID that holds the VPC Infrastructure `Editor` role on one resource group only. It accepts a vSRX's answer only if the vSRX's SSH host key matches a `known_hosts` file. That file was built from `/etc/ssh/fips_ssh_host_*.pub`, read on each VM through `virtctl ssh`. With a wrong key for A, SSH refused with `REMOTE HOST IDENTIFICATION HAS CHANGED`. Without this check, any pod in the namespace that copied a vSRX's label could answer `ACTIVE` and take the floating IP.

The image build, `build.yaml`:

```yaml
apiVersion: image.openshift.io/v1
kind: ImageStream
metadata: {name: fip-mover, namespace: vsrx-test}
---
apiVersion: build.openshift.io/v1
kind: BuildConfig
metadata: {name: fip-mover, namespace: vsrx-test}
spec:
  source:
    dockerfile: |
      FROM registry.access.redhat.com/ubi9/python-311
      USER 0
      RUN dnf -y install openssh-clients && dnf clean all
      USER 1001
  strategy: {dockerStrategy: {}}
  output: {to: {kind: ImageStreamTag, name: "fip-mover:latest"}}
```

The deployment, `deploy.yaml`:

```yaml
apiVersion: v1
kind: Service
metadata: {name: vsrx-a-ssh, namespace: vsrx-test}
spec: {selector: {vm.kubevirt.io/name: vsrx}, ports: [{port: 22, targetPort: 22}]}
---
apiVersion: v1
kind: Service
metadata: {name: vsrx-b-ssh, namespace: vsrx-test}
spec: {selector: {vm.kubevirt.io/name: vsrx-b}, ports: [{port: 22, targetPort: 22}]}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: fip-mover, namespace: vsrx-test}
spec:
  # two copies on different workers: a worker failure leaves one running
  replicas: 2
  strategy: {type: RollingUpdate, rollingUpdate: {maxUnavailable: 1, maxSurge: 0}}
  selector: {matchLabels: {app: fip-mover}}
  template:
    metadata: {labels: {app: fip-mover}}
    spec:
      affinity:
        podAntiAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
          - {labelSelector: {matchLabels: {app: fip-mover}}, topologyKey: kubernetes.io/hostname}
      containers:
      - name: mover
        image: image-registry.openshift-image-registry.svc:5000/vsrx-test/fip-mover:latest
        # a rebooted worker throttled image pulls for 70 s; use the cached image
        imagePullPolicy: IfNotPresent
        command: [python3, /app/mover.py]
        env:
        - {name: FIP_ID, value: "<floating IP id>"}
        - {name: VNI_A, value: "<VNI id of vsrx>"}
        - {name: VNI_B, value: "<VNI id of vsrx-b>"}
        - {name: HOST_A, value: vsrx-a-ssh}
        - {name: HOST_B, value: vsrx-b-ssh}
        - {name: REGION, value: eu-de}
        - {name: SSH_KEY, value: /keys/id}
        - {name: KNOWN_HOSTS, value: /keys/known_hosts}
        - name: IBM_API_KEY
          valueFrom: {secretKeyRef: {name: fip-mover-apikey, key: apikey}}
        volumeMounts:
        - {name: app, mountPath: /app}
        - {name: keys, mountPath: /keys}
        resources: {requests: {cpu: 20m, memory: 64Mi}}
      volumes:
      - name: app
        configMap: {name: fip-mover}
      - name: keys
        secret: {secretName: fip-mover-ssh, defaultMode: 0440, items: [{key: id, path: id}, {key: known_hosts, path: known_hosts}]}
```

The program, `mover.py`:

```python
"""Moves a VPC floating IP to the VNI of whichever vSRX is the MNHA active node.

Reads each vSRX's SRG 1 state over SSH twice a second. Moves the floating IP only
when exactly one node reports ACTIVE; a split brain or no active node moves nothing.
"""
import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request

STATUS_RE = re.compile(r"Status\s*:\s*([A-Z-]+)")
LOG_RE = re.compile(r"SRG-\[1\].*HA STATE CHANGE: \[[A-Z-]+ --> ([A-Z-]+)\]")
CLI = "cli -c 'show chassis high-availability services-redundancy-group 1 | match Status:'"
LOG = "grep -h 'SRG-.1. .*HA STATE CHANGE' /var/log/jsrpd | tail -1"


def parse_status(output):
    m = STATUS_RE.search(output)
    return m.group(1) if m else None


def parse_log_state(output):
    m = LOG_RE.search(output)
    return m.group(1) if m else None


def srg_state_from(cli, log):
    """The command line, or the HA log if the command line does not answer. The log can be out of date
    after a vSRX restart, so it is only the fallback."""
    state = cli()
    return state if state else log()


def decide(state_a, state_b, current, vni_a="vni-a", vni_b="vni-b"):
    if state_a == "ACTIVE" and state_b != "ACTIVE":
        want = vni_a
    elif state_b == "ACTIVE" and state_a != "ACTIVE":
        want = vni_b
    else:
        return None
    return None if want == current else want


def log(msg):
    print(time.strftime("%H:%M:%S", time.gmtime()) + f".{int(time.time() * 1000) % 1000:03d} {msg}", flush=True)


def ssh_command(host, key, known_hosts, remote=CLI):
    return ["ssh", "-i", key, "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
            "-o", f"UserKnownHostsFile={known_hosts}", "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=2",
            "-o", "ServerAliveInterval=1", "-o", "ServerAliveCountMax=2",
            "-o", "ControlMaster=auto", "-o", f"ControlPath=/tmp/cm-{host}", "-o", "ControlPersist=120",
            f"root@{host}", remote]


def check_note(host, elapsed, rc, stderr):
    if rc is None:
        return f"check {host} failed after {elapsed:.2f} s: timeout"
    if rc != 0:
        last = stderr.strip().splitlines()[-1] if stderr.strip() else ""
        return f"check {host} failed after {elapsed:.2f} s: rc {rc} {last}".rstrip()
    if elapsed > 1:
        return f"check {host} slow: {elapsed:.2f} s"
    return None


def run_remote(host, key, known_hosts, remote, timeout):
    start = time.time()
    try:
        r = subprocess.run(ssh_command(host, key, known_hosts, remote), capture_output=True, text=True,
                           timeout=timeout)
        rc, out, err = r.returncode, r.stdout, r.stderr
    except subprocess.TimeoutExpired:
        rc, out, err = None, "", ""
    note = check_note(host, time.time() - start, rc, err)
    if note:
        log(note)
    return out


def srg_state(host, key, known_hosts):
    # a storage stall on the cluster froze the vSRX command line for 14 s; 1.5 s is ten times its normal time
    return srg_state_from(lambda: parse_status(run_remote(host, key, known_hosts, CLI, 1.5)),
                          lambda: parse_log_state(run_remote(host, key, known_hosts, LOG, 2)))


def start_watchers(hosts, fetch, interval=1):
    """One thread per node, so a node that does not answer does not delay the other."""
    states = [None] * len(hosts)

    def watch(i):
        while True:
            states[i] = fetch(hosts[i])
            time.sleep(interval)

    for i in range(len(hosts)):
        threading.Thread(target=watch, args=(i,), daemon=True).start()
    return states


class Vpc:
    def __init__(self, api_key, region):
        self.api_key = api_key
        self.base = f"https://{region}.iaas.cloud.ibm.com/v1"
        self.token, self.expires = None, 0

    def _token(self):
        if time.time() > self.expires - 300:
            body = urllib.parse.urlencode({"grant_type": "urn:ibm:params:oauth:grant-type:apikey",
                                           "apikey": self.api_key}).encode()
            with urllib.request.urlopen(urllib.request.Request(
                    "https://iam.cloud.ibm.com/identity/token", data=body,
                    headers={"User-Agent": "vsrx-fip-mover"}), timeout=10) as r:
                d = json.load(r)
            self.token, self.expires = d["access_token"], d["expiration"]
        return self.token

    def _request(self, method, path, body=None, token=None):
        return urllib.request.Request(f"{self.base}{path}?version=2025-01-01&generation=2", method=method,
                                      data=json.dumps(body).encode() if body else None,
                                      headers={"Authorization": f"Bearer {token}",
                                               "Content-Type": "application/merge-patch+json",
                                               "User-Agent": "vsrx-fip-mover"})

    def _call(self, method, path, body=None):
        req = self._request(method, path, body, self._token())
        with urllib.request.urlopen(req, timeout=15) as r:
            return json.load(r)

    def fip_target(self, fip):
        return self._call("GET", f"/floating_ips/{fip}").get("target", {}).get("id")

    def move_fip(self, fip, vni):
        return self._call("PATCH", f"/floating_ips/{fip}", {"target": {"id": vni}})["target"]["id"]


def main():
    e = os.environ
    vpc = Vpc(e["IBM_API_KEY"], e.get("REGION", "eu-de"))
    fip, vni_a, vni_b = e["FIP_ID"], e["VNI_A"], e["VNI_B"]
    # ssh refuses a key that is readable by a group, and the pod's user does not own the mounted file
    key = "/tmp/id"
    with open(e.get("SSH_KEY", "/keys/id")) as src, open(key, "w") as dst:
        dst.write(src.read())
    os.chmod(key, 0o600)
    hosts = (e["HOST_A"], e["HOST_B"])
    current, checked = vpc.fip_target(fip), time.time()
    log(f"start: floating IP target {current}")
    known_hosts = e.get("KNOWN_HOSTS", "/keys/known_hosts")
    states = start_watchers(hosts, lambda h: srg_state(h, key, known_hosts), interval=0.5)
    last = None
    while True:
        if tuple(states) != last:
            log(f"A={states[0]} B={states[1]}")
            last = tuple(states)
        # another copy may have moved the floating IP
        if time.time() - checked > 5:
            current, checked = vpc.fip_target(fip), time.time()
        want = decide(states[0], states[1], current, vni_a, vni_b)
        if want:
            log(f"moving floating IP to {want}")
            try:
                current = vpc.move_fip(fip, want)
                log(f"moved: target {current}")
            except Exception as ex:
                log(f"move failed: {ex}")
                current, checked = vpc.fip_target(fip), time.time()
        time.sleep(0.2)


if __name__ == "__main__":
    sys.exit(main())
```

| Run | Result |
|---|---|
| Upload to the internet, forced stop of A | B `ACTIVE` 6 s after the ICL went down; the controller moved the floating IP about 1 s later. Pings lost 36 at 0.2 s (about 7 s). The upload paused **14.8 s**, then went on. **Kept** |
| The same upload, A started again | A `ACTIVE`; floating IP moved back 0.9 s later. Pings lost 1. The upload paused **1.2 s**. **Kept** |

Table: Internet upload through a failover with a controller moving the floating IP

The upload's pause was longer than the ping loss because of the client's own resend timing. Its resends came 0.2, 0.7, 1.6, 3.4 and 7.0 s after its last normal packet. The floating IP moved 0.2 s after the last of these, and the next resend came 7.4 s later.

The controller checks each vSRX on its own. When it checked the two vSRX one after the other, it saw B's change 8.5 s late while A did not answer, and pings were lost for about 15 s.

Before the controller, the floating IP was moved by hand with `ibmcloud is floating-ip-update`, in the same two directions. Both uploads were kept, with pauses of 15.0 s and 15.3 s. A download from a server that closes a connection after 60 s with no data did not complete, but the server did not reset it.
<!-- ev: floating-ip-controller -->

## When the controller fails too {#when-the-controller-fails-too}

**Two copies of the controller on different workers survive a worker failure that one copy does not.** With one copy, a worker failure that takes down both the active vSRX and the controller cut internet traffic for almost 4 minutes.

The VNIs in this section are pinned to one worker each, not floating. IBM's known issue says a floating attachment's floating IPs cannot be changed in place, and the controller depends on that change. So each vSRX VM is pinned to its VNI's worker with a `nodeSelector`, and after its worker fails it comes back only on that worker. For the worker tests, A's VNI was detached (after `virtual-network-interface-update --auto-delete false`, because the attachment would otherwise delete it) and attached to the third worker, which ran only this page's VMs. A was pinned there, and its MAC address did not change.

| Run | Result |
|---|---|
| Controller pod force-deleted, at the same moment as a forced stop of A | The new pod ran 2.7 s later, before B was `ACTIVE`. Pings lost 36; the upload paused 15.0 s. **Kept**. No difference from a run without the controller failure |
| **One copy.** A and the controller on the same worker; that worker rebooted with `ibmcloud ks worker reboot` | B `ACTIVE` 10 s after the reboot command. The pod was not started on another worker; the worker was `Ready` again after 2 min 45 s, before the 5-minute eviction. Then its image pulls were refused (`pull QPS exceeded`), and the controller started 68 s after the worker was `Ready`. The floating IP moved 3 min 55 s after the reboot. Pings lost for **3 min 51 s**. The upload was **lost** |
| **Two copies**, on different workers (`podAntiAffinity`), image cached on each worker (`imagePullPolicy: IfNotPresent`). The same reboot | B `ACTIVE` 10 s after the reboot command; the other copy moved the floating IP 9.5 s after that. Pings lost 73 (about 15 s). The upload paused **29.8 s**, then completed. **Kept** |
| The same, A back on its worker | A took over again when it returned; the copy next to it moved the floating IP. Pings lost 1 |

Table: Controller failure runs, with one and with two controller copies

In the two-copy reboot run, the surviving copy's check of B returned nothing for about 8 s, and B's change was seen late. The cause is the cluster's storage; see [A worker reboot freezes the backup's disk](#a-worker-reboot-freezes-the-backups-disk).

After that reboot, the copy that survived never saw A again. It kept an SSH connection shared between its checks (`ControlMaster`), and the connection to the old A never closed. SSH keepalives (`ServerAliveInterval=1`, `ServerAliveCountMax=2`) fixed it: after a forced stop and a start of A, both copies saw A again. When both copies moved the floating IP at the same moment, one got `HTTP Error 409: Conflict` and the other's move stood. Each copy re-reads the floating IP's target every 5 s, so a copy that lost the race did not keep a wrong view.
<!-- ev: controller-two-copies -->

## A worker reboot freezes the backup's disk {#a-worker-reboot-freezes-the-backups-disk}

**In one run, a worker reboot cost about 15 s of internet traffic, not the 7 s of a forced stop, because the vSRX disks were on the cluster's shared storage.** Both vSRX root disks were ODF Ceph RBD volumes (`ocs-storagecluster-ceph-rbd`). The rebooted worker held 4 of the 12 Ceph OSDs and one of the three monitors. Until Ceph marked those OSDs down, part of every RBD volume could not be written. The backup vSRX, on another worker, was affected through its own disk.

This was measured in three more reboots of the same worker, with probes in pods on the two other workers and a 1-second log on B:

| Seen | Result |
|---|---|
| Name lookup, new TCP connections to B's SSH port, SSH running `echo`, SSH reading `/var/log/jsrpd` | Worked through every reboot |
| SSH running B's `cli` | Did not answer for 12 to 14 s from both workers. B's `cli` process was waiting in state `ufs` |
| B's 1-second log | New programs on B did not start for about 10 s (19:56:38 to 19:56:48) and about 6 s (20:04:47 to 20:04:53) |
| Ceph | `4 osds down` at 19:56:46.5 and 20:04:51.6, 16 s after each reboot command |
| A forced stop or a pause of A (`virtctl pause`), the same probes | No stall. Both controller copies saw B `ACTIVE` within 0.3 s |

Table: What the probes saw during three worker reboots

The stall also delayed traffic, not only the controller. In the last run, B was `ACTIVE` at 20:04:45, its command line still answered, and the controller moved the floating IP at 20:04:46.3. Pings through B came back only at 20:04:53, when the freeze on B ended. In the two earlier runs the freeze ended within 1 s of the floating IP move, so those runs cannot separate the two.
<!-- ev: backup-disk-freeze -->

The controller reads B's state from `/var/log/jsrpd` if the command line does not answer within 1.5 s. The command line comes first because the log's last line can be out of date after a vSRX restarts. In the last run the command line answered, so the fallback was not used.

## With the vSRX disks on VPC File {#with-the-vsrx-disks-on-vpc-file}

**With both vSRX disks on File Storage for VPC, the same worker reboot cut internet traffic for 6 to 7.5 s in two runs, the same as a forced stop.** A VPC file share is an NFS share served by the VPC, mounted by each worker over its own network interface, so it does not depend on the other workers.

Each disk was copied while its VM was stopped, one VM at a time, so the other carried traffic. The class was `ibmc-vpc-file-1000-iops`. The two `ocpvirt` classes did not provision; the cause was a missing IAM role ([35 -- Use File Storage for VPC for VM disks on ROVS](103-use-file-storage-for-vpc-for-vm-disks.md#the-two-ocpvirt-classes-need-one-more-iam-role)). A CDI clone (`DataVolume` with a `pvc` source) failed: its upload pod was `OOMKilled` at its 600 MB memory limit after 28 %, and each retry then failed with `open /data/disk.img: file exists`. Five more CDI clones of a 20 GiB Ceph disk into the same class, run later, all finished with the same limit, in 2 to 6 minutes. Two of them ran at the same time on one worker. A pod of our own copied each 20 GiB disk in about 2 minutes, with direct writes so the page cache did not count against its memory:

```
dd if=/dev/src of=/data/disk.img bs=4M oflag=direct conv=sparse
```

`/dev/src` was the old Ceph volume (`volumeDevices`), and `/data` the new file volume. Each VM's root volume then became a `persistentVolumeClaim` of the new volume. The VM's `dataVolumeTemplates` entry had to be removed in the same change, or the change is refused (`DataVolumeTemplate entry spec.dataVolumeTemplate[0] must be referenced in the VMI template's 'volumes' list`). Both vSRX came back with `Encrypted: YES`, `Conn State: UP` and cold sync complete.
<!-- ev: vpc-file-disk-copy -->

| Worker reboot | ICL down to B `ACTIVE` | ICL down to traffic back | Ceph `osds down` |
|---|---|---|---|
| Ceph disks, three runs | 5 s each | 14, 13 and 13 s | 16 s after the reboot command, in the two runs where it was read |
| **VPC File disks**, first run | 5 s | **7.5 s** | 16 s after the reboot command; traffic was back 4.5 s before it |
| **VPC File disks**, second run | 5 s | **6 s** | 16 s after the reboot command; traffic was back 6 s before it |

Table: Worker reboot outage with the vSRX disks on Ceph and on VPC File

In both VPC File runs, B's command line answered throughout. In the second run, B's 1-second log had no gap, the controller moved the floating IP 1.6 s after B was `ACTIVE`, the client lost 34 pings at 0.2 s (6.8 s), and an open upload to the internet paused 7.7 s and went on. In the first run the client's pings were started 10 s after the reboot command, so the table takes the start of each outage from B's log (ICL down).
<!-- ev: vpc-file-reboot-runs -->

**Live migration with the disk on VPC File.** In one run, the two vSRX of this design could not be live migrated at all: each VM spec carries `nodeSelector: kubernetes.io/hostname: <its worker>`, because its VNI is attached to that worker. A migration of the active vSRX left its target pod `Pending` for over 2 minutes ("didn't match Pod's node affinity/selector" and "pod anti-affinity rules"), and the migration was deleted. The pair was unaffected: a client pinging the internet through it, at 0.2 s for 120 s, lost none. To test the disk alone, a Fedora VM with a 22 GiB root disk on `ibmc-vpc-file-1000-iops` (`ReadWriteMany`, `Filesystem` mode) was live migrated from one worker to another. The migration took 1 second (start to end). Inside the guest, a ping to the internet at 0.2 s lost none of 400, and a loop that wrote a timestamp and ran `sync` every 0.2 s showed no gap longer than 0.6 s. One run, one VM, not a vSRX.
<!-- ev: live-migration-vpc-file -->

## Connections that start on the internet

The floating IP design also takes connections that start on the internet. The vSRX translates the destination address and sends the connection to a server on the inside network. The run used a web server on the inside network at `10.19.0.31`, port 8080, and the floating IP `203.0.113.12`.

Three things have to be right:

- **Match the floating IP's public address, not the VNI's address.** With infrastructure NAT off on the VNIs, the vSRX sees the public address as the destination. A rule that matched the VNI addresses `10.250.2.12` and `10.250.2.13` never hit: the vSRX dropped each probe (the flow drop counter rose by 5 for 5 requests) and no policy was hit.
- **Give each rule one destination address.** A second `match destination-address` statement in the same rule replaced the first instead of adding to it.
- **Open the VNI's security group for the port**, here only to the address of the test workstation. The subnet's network ACL already allowed it.

Put the same destination NAT and policy on both vSRX:

```
set security nat destination pool inbound-web address 10.19.0.31/32 port 8080
set security nat destination rule-set from-internet from zone untrust
set security nat destination rule-set from-internet rule web match destination-address 203.0.113.12/32
set security nat destination rule-set from-internet rule web match destination-port 8080
set security nat destination rule-set from-internet rule web then destination-nat pool inbound-web
set security policies from-zone untrust to-zone trust policy in-web match source-address any
set security policies from-zone untrust to-zone trust policy in-web match destination-address any
set security policies from-zone untrust to-zone trust policy in-web match application any
set security policies from-zone untrust to-zone trust policy in-web then permit
```

Results, with the pair as in the floating IP design:

- A request from the internet to `203.0.113.12:8080` returned the page, through the active vSRX.
- A forced stop of the active vSRX cut new requests for about 6 seconds. Then the floating IP had moved and requests worked through the other vSRX.
- **An open download from the internet did not survive.** It was limited to 200 KB/s from a 20 MiB file. After 200 s it had received 11.0 MiB, short of the file, and curl timed out.
- When the stopped vSRX started again, no request failed. It held for a short time, then took the active role back, and requests worked through it again.

The download test ran once.
<!-- ev: inbound-floating-ip -->

## Next steps

- [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md): the Layer 2 with external connectivity pattern.
- [52 -- Build multi-NIC VM networks and VNF routers on ROVS](52-multi-network-vm-topologies.md): multi-network VM topologies that use these routers.

## Where these come from

- MNHA modes, the virtual MAC option and the ICL rules: [Juniper: Multinode High Availability](https://www.juniper.net/documentation/us/en/software/junos/high-availability/topics/concept/mnha-overview.html), [Juniper: MNHA support for vSRX](https://www.juniper.net/documentation/us/en/software/junos/high-availability/topics/concept/multinode-high-availability-vsrx-instances.html), [Juniper: MNHA in a default gateway deployment](https://www.juniper.net/documentation/us/en/software/junos/high-availability/topics/example/mnha-configuration-example-default-gateway-deployment.html).
- The IKE package requirement: [Juniper: prepare for MNHA](https://www.juniper.net/documentation/us/en/software/junos/high-availability/topics/concept/mnha-preparation.html).
- FIPS mode on vSRX 3.0: [Juniper: Common Criteria guide for vSRX 3.0 (22.2R2)](https://www.juniper.net/documentation/us/en/software/ccfips22.2/cc-security-vSRX3.0/cc-security-vSRX3.0.pdf).
- Chassis cluster on KVM: [Juniper: vSRX cluster staging and provisioning for KVM](https://www.juniper.net/documentation/us/en/software/vsrx/vsrx-consolidated-deployment-guide/vsrx-kvm/topics/task/security-vsrx-cluster-stage-provisioning-kvm.html).
- The VRRP virtual MAC address: [RFC 5798](https://www.rfc-editor.org/rfc/rfc5798#section-7.3).
- Port security: [Red Hat: secondary networks](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/multiple_networks/secondary-networks), and OVN read on the cluster. The upstream setting: [openshift/ovn-kubernetes commit 5551f93](https://github.com/openshift/ovn-kubernetes/commit/5551f93f17302e22acb21444c53cc5f8fa04fa2e).
- Worker failure on ROVS: [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md).
