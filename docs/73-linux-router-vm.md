# Build a Linux router VM with nftables on ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-10-08 note="One CentOS Stream 9 router VM (forwarding on, nftables NAT and a forward rule) between a localnet network on VLAN 184 and a Layer 2 network, with one Fedora VM behind it. The client reached 8.8.8.8 and the VPC gateway through the router; the translation was read from conntrack; the first attempt, with a mistyped forward rule, was dropped. Everything came back after a restart of the router VM. Not run: inbound traffic (DNAT), a RHEL image, a second client, live migration. The idea comes from the owner's example 19 on a different platform; none of its text was reused." -->
<!-- style: v1 -->

A Linux VM with three interfaces, IP forwarding on and nftables NAT gave a VM on a Layer 2 network a route out, and no appliance image was needed.

This is the plainest router. A VM on a Layer 2 network has no route out. This VM gives it one.

The same pattern with BSDRP is in [72 -- Build a BSDRP router VM between a VPC subnet and Layer 2](72-bsdrp-router-vm.md), with a Juniper vSRX in [74](74-vsrx-router-vm.md), with VyOS in [52](52-multi-network-vm-topologies.md#what-was-run-vyos-on-the-lab-production-cluster), and as a pod in [25](101-layer2-router-pod-verify-and-operate.md#the-router-pod-with-the-vpc-leg-measured).

![Diagram: a Linux router VM with a VPC leg on eth1 and a Layer 2 leg on eth2, and a client VM behind it.](images/73/nftables-router-path.drawio.svg)

[Download the diagram](images/73/nftables-router-path.drawio.svg) to edit it in draw.io.

The diagram shows the path from left to right. The VPC subnet `10.250.1.0/24`, on VLAN 184, has the gateway `10.250.1.1`. The router VM runs CentOS Stream 9. Its `eth1`, at `10.250.1.10`, is the address of the VPC VNI. Its `eth0` is on the pod network, for `virtctl ssh` only. Its `eth2`, at `192.168.170.1`, is on the Layer 2 network `192.168.170.0/24`. The client VM at `192.168.170.10` is on that network, with its default route via `192.168.170.1`. IP forwarding is on, and nftables translates with masquerade, so the client's source address becomes the VNI address.

## Terms used in this tutorial

- **VNI** (virtual network interface): the VPC network interface whose address the router VM uses on the VPC subnet.
- **Localnet network**: the network that carries the router's VPC-facing interface; here it is VLAN 184.
- **Layer 2 network**: the network behind the router, where the client VM has no route out until the router gives it one.
- **NAT**: the router translates (`masquerade`) the client's source address to the VNI address.
- **conntrack**: the table in which the translation was read on the router.

## The design

The diagram at the top of this page shows the design.

The router **translates** (`masquerade`). [52](52-multi-network-vm-topologies.md#when-each-vni-flag-is-needed-measured) measured that a router that translates needs no special VNI flag. So the VNI here was created with both flags at their defaults:

| Item | Value used |
|---|---|
| Subnet | `10.250.1.0/24` in `eu-de-3`, with the public gateway. It must fit inside an address prefix of the VPC |
| Security group | all inbound from `10.250.0.0/22`, all outbound |
| Reserved IP and VNI | `10.250.1.10`; the VNI had no `--allow-ip-spoofing` and no `--enable-infrastructure-nat` |
| Cluster attachment | `ibmcloud ks vni attach baremetal --cluster-id <id> --vni <id> --vlan 184 --auto-delete` |

Table: The VPC side of the router

The VNI commands are in [14](14-vni-and-vlan-attachments.md). The two networks are the same as in [72](72-bsdrp-router-vm.md#part-2-the-two-networks): a localnet network (here VLAN 184) and a Layer 2 network, both with `ipam: {mode: Disabled}`.

## The router VM

The root disk is a clone of the cluster's `centos-stream9` DataSource, an image the cluster offers:

```yaml
dataVolumeTemplates:
- metadata: {name: router-root}
  spec:
    sourceRef: {kind: DataSource, name: centos-stream9, namespace: openshift-virtualization-os-images}
    storage:
      resources: {requests: {storage: 30Gi}}
```

The VM has three interfaces, in this order: the pod network (`masquerade`), the localnet network with the **VNI's MAC address** pinned, and the Layer 2 network:

```yaml
interfaces:
- {name: default, masquerade: {}}
- {name: external, bridge: {}, model: virtio, macAddress: "02:00:01:D4:48:54"}
- {name: internal, bridge: {}, model: virtio}
```

The pod network is only there so `virtctl ssh` works. The router's internet path is `eth1`.

Cloud-init user data:

```yaml
#cloud-config
ssh_authorized_keys:
- "<your public key>"
packages: [nftables]
write_files:
- path: /etc/sysctl.d/90-router.conf
  content: |
    net.ipv4.ip_forward = 1
- path: /etc/nftables/router.nft
  content: |
    table ip nat {
      chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
        oifname "eth1" ip saddr 192.168.170.0/24 masquerade
      }
    }
    table inet filter {
      chain forward {
        type filter hook forward priority filter; policy drop;
        ct state established,related accept
        iifname "eth2" oifname "eth1" accept
      }
    }
runcmd:
- sysctl --system
- echo 'include "/etc/nftables/router.nft"' >> /etc/sysconfig/nftables.conf
- systemctl enable --now nftables
```

and the network data:

```yaml
version: 2
ethernets:
  eth0:
    dhcp4: true
    routes:
    - {to: 172.23.0.0/16, via: 10.0.2.1}
  eth1:
    dhcp4: false
    addresses: [10.250.1.10/24]
    nameservers: {addresses: [161.26.0.10]}
    routes:
    - {to: 0.0.0.0/0, via: 10.250.1.1, metric: 50}
  eth2:
    addresses: [192.168.170.1/24]
```

The `172.23.0.0/16` route is the pod network range of this cluster; use your own. It is the fix from [52](52-multi-network-vm-topologies.md#a-default-route-on-the-second-interface-breaks-virtctl-ssh-measured). Without it, the default route on `eth1` sends the replies to `virtctl ssh` out of the wrong interface.

## The client VM

The client is a Fedora VM, from a Fedora container disk, with the pod network and the Layer 2 network. Its network data has the same two routes:

```yaml
version: 2
ethernets:
  enp1s0:
    dhcp4: true
    routes:
    - {to: 172.23.0.0/16, via: 10.0.2.1}
  enp2s0:
    addresses: [192.168.170.10/24]
    routes:
    - {to: 0.0.0.0/0, via: 192.168.170.1, metric: 50}
```

## What was proven

With the default route already in place from cloud-init, `virtctl ssh` to both VMs worked from the first boot. This applied the fix from chapter 52 through cloud-init instead of by hand.
<!-- ev: ssh-from-first-boot -->

**A forward rule that names the wrong interface drops the traffic.** With `iifname "enp3s0"` in the forward chain, when the interface is `eth2`, the client reached the router's own address (`ping 192.168.170.1`, 2 of 2) and could not reach anything beyond (`ping 8.8.8.8`, 0 of 3). The `policy drop` did its job. After `sed` replaced the name and `systemctl restart nftables`, the client reached the internet and the VPC gateway through the router:

```
$ ping -c3 8.8.8.8          3 packets transmitted, 3 received, 0% packet loss
$ ping -c3 10.250.1.1       3 packets transmitted, 3 received, 0% packet loss   (the VPC gateway)
$ curl -m 8 https://www.ibm.com     HTTP 303
```
<!-- ev: router-nat-run -->

The translation, read on the router:

```
ipv4 2 icmp 1 26 src=192.168.170.10 dst=8.8.8.8 type=8 ... src=8.8.8.8 dst=10.250.1.10 type=0 ...
```

The request left from `192.168.170.10`. The reply came back to `10.250.1.10`, the VNI address, so the router had rewritten the source.
<!-- ev: translation-read -->

**A restart changed nothing.** After `virtctl restart router`, `net.ipv4.ip_forward` was `1`, `nftables` was `active`, both addresses were present, the forward rule was in place, and the client reached `8.8.8.8` again, 3 of 3. The rule file and the sysctl file were on the disk, and the `nftables` service was enabled.
<!-- ev: restart-survived -->

## Problems and their fixes

- **The interface names are `eth0`, `eth1`, `eth2` on this CentOS Stream 9 image, not `enp1s0`.** The Fedora container disk uses `enp1s0`. Using `enp` names in the network data and in the nftables rules fails: NetworkManager created profiles for those names and they matched nothing; the interfaces came up with DHCP instead. Check with `ip -br link` before you write names into network data.
- **The VPC answered DHCP on the localnet interface.** With no static configuration, `eth1` got `10.250.1.10/24` and a default route through `10.250.1.1` by DHCP, because the interface had the VNI's MAC. This is what [33](33-vm-with-dhcp-and-mac.md) describes. The build set the address by hand anyway, so the router does not depend on DHCP.
- **`nftables` is not in the image.** `systemctl enable --now nftables` failed, and cloud-init's `runcmd` module reported an error (`cloud-init status` said `error`). Adding `packages: [nftables]` fixed it. Cloud-init installed the package over the pod network.
<!-- ev: build-problems -->

## Next steps

- [74 -- Route a Layer 2 network out with a Juniper vSRX VM on ROVS](74-vsrx-router-vm.md): build a Juniper vSRX router VM.
- [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md): the Layer 2 with external connectivity pattern these routers implement.

## Where these come from

- The pattern: an IBM design that names *"a gateway pod or virtual server that is connected to an OVN Localnet"* ([25](25-layer2-with-router-pattern.md)), and the owner's example 19 on a different platform. The addresses, the cloud-init and the rules here were written for this run.
- The VNI flags and the `virtctl ssh` routes: [52](52-multi-network-vm-topologies.md).
