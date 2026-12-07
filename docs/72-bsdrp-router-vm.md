# Build a BSDRP router VM between a VPC subnet and Layer 2
<!-- evidence: executed cluster=rovs-prod date=2026-10-08 note="One BSDRP 2.2 router VM with NAT, one Fedora VM behind it, one VPC subnet on VLAN 180. Ping from the VM behind the router reached 1.1.1.1 with 0% loss and the router's PF state table showed the translation. Not run: the router with no NAT (pure routing), a firewall rule set, a second VM behind the router, live migration of the router, and the VNI setting enable-infrastructure-nat=false. every value here was re-chosen and re-run." -->
<!-- style: v1 -->

A BSDRP router VM on ROVS, with one leg on a VPC subnet and one on a Layer 2 network, did source NAT, and a VM behind it reached the internet.

A VM on a Layer 2 network has no route out. This page builds one router VM that gives it one. The router has one leg on a VPC subnet and one leg on a Layer 2 network. It uses [BSDRP](https://bsdrp.net/), a FreeBSD-based router image.

[52 -- Build multi-NIC VM networks and VNF routers on ROVS](52-multi-network-vm-topologies.md) describes the pattern (Use Case 2). This page builds it with a BSDRP VM.

![Diagram: from the internet through a public gateway to a VPC subnet, a BSDRP router VM with two legs, a Layer 2 network, and a VM behind the router.](images/72/bsdrp-path.drawio.svg)

[Download the diagram](images/72/bsdrp-path.drawio.svg) to edit it in draw.io.

The diagram shows the path from left to right. The internet reaches a public gateway attached to the VPC subnet `10.250.1.0/24`, on VLAN 180, whose gateway is `10.250.1.1`. The BSDRP router VM has two legs. `vtnet0`, at `10.250.1.10`, is the address of the VNI `bsdrp-north-vni`. `vtnet1`, at `10.18.0.1`, is on the Layer 2 network `10.18.0.0/24`, which has no gateway of its own and has `ipam: Disabled`. The VM behind the router, at `10.18.0.10`, is on that network. The router does source NAT with `nat on vtnet0 from 10.18.0.0/24 to any -> (vtnet0)`. Its default route is via `10.250.1.1`, and the VM's is via `10.18.0.1`.

- **North leg.** A localnet network on VLAN 180. The VPC subnet gives it a real VPC address.
- **South leg.** A Layer 2 network that exists only inside the cluster.
- **Both networks have `ipam: Disabled`.** OVN-Kubernetes does not hand out addresses. If it did, it would drop forwarded packets whose addresses it did not assign. You set the addresses in the VMs.

## Before you begin

- The `ibmcloud` CLI, logged in to the account that owns the cluster, as set up in [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).
- A logged-in `oc` session on the cluster, as set up in [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).
- A localnet CUDN, built in [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md).

## Terms used in this tutorial

- **BSDRP**: a FreeBSD-based router image, published as a raw disk image compressed with xz.
- **VNI** (virtual network interface): the VPC network interface whose address is the router's north-leg address.
- **Localnet network**: the network on the north leg, on VLAN 180.
- **Layer 2 network**: the network on the south leg. It exists only inside the cluster.
- **IPAM**: address management. `ipam: Disabled` means OVN-Kubernetes does not hand out addresses on the network.
- **Source NAT**: the router rewrites the source address of a packet to the VNI address.
- **PF state table**: the router's table that showed both sides of the translation.
- **DataVolume**: the object the BSDRP image is uploaded to. The router VM clones it.
- **cloud-init**: supplies the router's user data, including its addresses and settings.

## Step 1: Build the VPC side

Build the VPC side before the cluster side:

| Item | Value used |
|---|---|
| Subnet | `10.250.1.0/24` in `eu-de-3`, with a public gateway attached |
| Security group | all inbound from `10.250.0.0/22`, all outbound |
| Reserved IP | `10.250.1.10` |
| VNI | `bsdrp-north-vni`, address `10.250.1.10`, `--allow-ip-spoofing true` (in one run; a pod run ([52](52-multi-network-vm-topologies.md#when-each-vni-flag-is-needed-measured)) showed that a router that translates does not need it) |
| Cluster attachment | `ibmcloud ks vni attach baremetal --cluster-id <id>` with `--vlan 180`, floating |

Table: VPC resources for the router's north leg

The VNI and attachment commands are in [52](52-multi-network-vm-topologies.md#vni-requirements-for-vnfs) and [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md). The VLAN number must be the same on the VNI attachment and in the localnet network in Step 2.

Check the attachment:

```bash
ibmcloud ks vni ls --cluster-id <id>
```

The row for VLAN 180 showed `Floating yes` and `Auto-delete yes`.
<!-- ev: vni-attachment-row -->

!!! note "A pod run showed a router that translates does not need `--allow-ip-spoofing true`"
    The run set `--allow-ip-spoofing true` and left `--enable-infrastructure-nat` at `true`. Later runs ([52](52-multi-network-vm-topologies.md#when-each-vni-flag-is-needed-measured)) showed a router that translates works with spoofing `false`, and that infrastructure NAT made no difference. That run used a router pod, not this BSDRP VM. A router that only forwards needs spoofing `true`, and the API then requires infrastructure NAT `true`.

## Step 2: Create the two networks {#part-2-the-two-networks}

Create the localnet network and the Layer 2 network. Both have IPAM disabled.

```yaml
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: bsdrp-north
spec:
  namespaceSelector:
    matchExpressions:
    - {key: kubernetes.io/metadata.name, operator: In, values: [bsdrp-test]}
  network:
    topology: Localnet
    localnet:
      role: Secondary
      physicalNetworkName: vpc-vlans
      ipam: {mode: Disabled}
      vlan: {mode: Access, access: {id: 180}}
---
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: bsdrp-south
spec:
  namespaceSelector:
    matchExpressions:
    - {key: kubernetes.io/metadata.name, operator: In, values: [bsdrp-test]}
  network:
    topology: Layer2
    layer2:
      role: Secondary
      ipam: {mode: Disabled}
```

`physicalNetworkName: vpc-vlans` is the name of the bridge mapping on the cluster's nodes in one run. Use the name your own mapping has.

## Step 3: Upload the router image

BSDRP is published as a raw disk image, compressed with xz. Download it, convert it to qcow2, and upload it to a DataVolume:

```bash
xz -dk BSDRP-2.2-full-amd64.img.xz
qemu-img convert -f raw -O qcow2 BSDRP-2.2-full-amd64.img bsdrp-2.2.qcow2
virtctl image-upload dv bsdrp-image -n bsdrp-test --size=6Gi \
  --storage-class=ocs-storagecluster-ceph-rbd --access-mode=ReadWriteMany \
  --volume-mode=block --image-path=bsdrp-2.2.qcow2 --insecure
```

The download was 333 MB. The upload took about 19 minutes from a workstation. The router VM clones this DataVolume.

## Step 4: Create the router VM

Three details matter:

- **The north NIC has a pinned MAC address.** It must be the MAC of the VNI: `macAddress: "02:00:01:D4:41:2C"`. The VPC only delivers frames for that MAC to this port.
- **Both NICs use `bridge: {}`.** The addresses come from cloud-init. The VPC does answer DHCP for a VNI's MAC on a VLAN ([33 -- Assign a ROVS VM an IP from VPC DHCP with a matching MAC](33-vm-with-dhcp-and-mac.md); seen again in [73 -- Build a Linux router VM with nftables on ROVS](73-linux-router-vm.md)). The run set the addresses by hand, so it did not depend on it.
- **`config save`.** BSDRP runs from a read-only root. `runcmd` mounts it read-write, sets values with `sysrc`, and saves.

The cloud-init user data:

```yaml
#cloud-config
users:
- name: admin
  homedir: /etc/home/admin
  sudo: ALL=(ALL) NOPASSWD:ALL
  ssh_authorized_keys:
  - "<your public key>"
runcmd:
- mount -uw /
- mkdir -p /etc/home
- ln -sf /etc/home /home
- sysrc ifconfig_vtnet0="inet 10.250.1.10/24"
- sysrc ifconfig_vtnet1="inet 10.18.0.1 netmask 255.255.255.0"
- sysrc defaultrouter="10.250.1.1"
- printf "nameserver 161.26.0.11\n" > /etc/resolv.conf
- sysrc gateway_enable="YES"
- sysrc pf_enable="YES"
- sysrc nuageinit_enable="NO"
- printf 'nat on vtnet0 from 10.18.0.0/24 to any -> (vtnet0)\npass all\n' > /etc/pf.conf
- service netif restart
- service routing restart
- service pf start
- /usr/local/sbin/config save
```

`10.250.1.1` is the first usable address of the VPC subnet. The VM has two interfaces and 2 vCPUs, 2 GiB of memory.

!!! warning "The source guide sets a root password in clear text"
    The internal guide this came from puts a root password in its cloud-init and gives the same one to every router. The run used a key for the `admin` user and no password.

!!! note "SSH is off in the image"
    `sshd_enable` is `NO`. The first access is `virtctl console -n bsdrp-test bsdrp-router`, log in as `root`, then `sysrc sshd_enable=YES; service sshd start`. On the console, logging in as `root` from a script gave a shell prompt without asking for a password. Check root login before you expose the router.

## Step 5: Create a VM behind the router

Create a Fedora VM with two interfaces. The first is the pod network, for `virtctl ssh`. The second is on `bsdrp-south` with the static address `10.18.0.10/24`:

```yaml
networkData: |
  version: 2
  ethernets:
    enp1s0: {dhcp4: true}
    enp2s0:
      addresses: [10.18.0.10/24]
```

Cloud-init does not set a default route on `enp2s0`. Add one by hand. **Do this only for the test.** A lower-metric default route on the second interface stops new `virtctl ssh` connections, because the replies leave by the wrong interface; add it and remove it in the same session, or use the fixes in [52](52-multi-network-vm-topologies.md#a-default-route-on-the-second-interface-breaks-virtctl-ssh-measured):

```bash
sudo ip route add default via 10.18.0.1 dev enp2s0 metric 50
```

## Step 6: Check the router and the translation

The router did source NAT, and the VM behind it reached the internet, in one run with BSDRP 2.2 and a Fedora 44 cloud image.
<!-- ev: page-results -->

The router's north leg reached the VPC and the internet. From the router console:

```
64 bytes from 10.250.1.1: icmp_seq=0 ttl=63 time=2.045 ms
3 packets transmitted, 3 packets received, 0.0% packet loss      (to 10.250.1.1)
3 packets transmitted, 3 packets received, 0.0% packet loss      (to 8.8.8.8)
```
<!-- ev: north-leg -->

The south leg answered. From the VM behind the router, `ping -c2 10.18.0.1` returned 0% loss.
<!-- ev: south-leg -->

A packet crossed the router. With the default route in place, `ping -c 30 -i 0.5 1.1.1.1` from the VM behind the router returned 30 of 30. While it ran, the router's state table showed both sides of the translation:

```
all icmp 1.1.1.1:8 <- 10.18.0.10:16272
all icmp 10.250.1.10:1297 (10.18.0.10:16272) -> 1.1.1.1:8
```
<!-- ev: translation -->

The first line is the packet as it arrived from `10.18.0.10`. The second line shows the router rewriting its source to `10.250.1.10`, the VNI address. `pfctl -sn` showed the rule: `nat on vtnet0 inet from 10.18.0.0/24 to any -> (vtnet0)`.

The VM behind the router saw the same public address with and without the router (`203.0.113.11`). The pod network and the VNI subnet use the same public gateway. So `curl ifconfig.me` does not prove the path. The PF state table does.
<!-- ev: not-shown -->

## Next steps

- [73 -- Build a Linux router VM with nftables on ROVS](73-linux-router-vm.md): build the same router with Linux.
- [74 -- Route a Layer 2 network out with a Juniper vSRX VM on ROVS](74-vsrx-router-vm.md): build the same router with Juniper vSRX.

## Where these come from

- The VNI and attachment rules: [52 -- Build multi-NIC VM networks and VNF routers on ROVS](52-multi-network-vm-topologies.md) and [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md).
- BSDRP: <https://bsdrp.net/>
