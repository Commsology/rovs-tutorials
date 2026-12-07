# Connect a ROVS VM to a VPC subnet with a localnet network
<!-- evidence: executed cluster=rovs-prod date=2026-09-18 -->
<!-- style: v1 -->

Give a ROVS virtual machine a reserved IP address on a VPC subnet, through a VNI and a localnet network, so other VPC resources reach it directly.

<!-- ev: end-to-end-run -->

![Diagram: a VPC subnet's reserved IP and VNI reach a ROVS worker over VLAN 250, through an OVS bridge and localnet CUDN, to a VM.](images/31/localnet-vm.drawio.svg)
<!-- ev: diagram -->

[Download the diagram](images/31/localnet-vm.drawio.svg) to edit it in draw.io.

The diagram shows one VPC subnet, `172.16.250.0/24`. A reserved IP, `172.16.250.5`, is bound to a VNI that carries a security group and is attached to the ROVS cluster on VLAN 250. On the bare metal worker, traffic on VLAN 250 passes through the OVS bridge that IBM creates, then the localnet CUDN, to the VM's bridge-mode interface. A public gateway on the subnet gives internet access.

The VM is on the VPC subnet the way a vSphere VM is on a VLAN-backed port group of a distributed switch. This comparison is an approximate mapping for orientation, not an IBM statement.

## Terms used in this tutorial

- **VNI** (virtual network interface): a VPC network interface that holds an address on a subnet and its security groups.
- **CUDN** (ClusterUserDefinedNetwork): a network the cluster defines for VMs and pods. A **localnet** CUDN maps to a VLAN on the physical network.
- **OVS** (Open vSwitch): the virtual switch on each worker.
- **Floating attachment**: a VNI attachment that follows the VM to whichever worker in the zone runs it.

## Addresses in this tutorial

The commands use the subnet `172.16.250.0/24` and the address `172.16.250.5`. The example outputs use two other sets of addresses: subnet `10.250.1.0/24` with the reserved address `10.250.1.5`, and subnet `172.16.250.0/24` with the reserved address `172.16.250.30`. Use your own subnet and address throughout.

## What you will build

By the end you have:

- a reserved IP address on a VPC subnet, bound to a virtual network interface (VNI);
- the VNI attached to the cluster on a VLAN, as a floating attachment that follows the VM between workers in one zone;
- a VM whose only network interface is on the localnet network, with the reserved address;
- a VM that answers on the VPC subnet and resolves names. Other VPC resources reach it directly, on-premises networks reach it through a Transit Gateway, and the internet reaches it through a floating IP or a public gateway.

## Before you begin

- Complete [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md). You need a working localnet CUDN.
- Have a VPC with a subnet in the same zone as your workers, a security group (Step 3 adds its rules), and, for internet access, a public gateway on the subnet.
- Install the IBM Cloud CLI with the VPC infrastructure plug-in (`ibmcloud is`) and the Kubernetes Service plug-in (`ibmcloud ks`).
- Read the names of the OVS bridge and its bridge mapping from your cluster, as [22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md) shows. On ROVS, IBM creates and manages them; you do not build them.

These limits apply to everything that follows:

| Limit | Detail |
|---|---|
| VLAN range | The CLI accepts 1-500 ([VNIs for OpenShift Virtualization](https://cloud.ibm.com/docs/openshift?topic=openshift-vni-virtualization)). IBM's localnet tutorial narrows it to **2-500**, never VLAN 1 ([Localnet UDN examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples)). 501-4094 are restricted. |
| Zone | The VNI's subnet must be in the **same zone** as the worker it is attached to. A VNI cannot move between zones. |
| Live migration | A floating VNI follows the VM **within one zone only**. Moving a VM to another zone needs a shutdown. |
| Role | Localnet is always a **secondary** network. Most VMs also keep a pod-network interface. KubeVirt does not require one: a VM whose only interface is the localnet one runs, with no pod-network connectivity. |

Table: Limits on localnet VMs and VNIs

## Step 1: Set variables and check the zone

Set variables for the names this tutorial uses:

```bash
vm_name="localnet-vm"
vm_subnet_name="vm-subnet-zone1"       # VPC subnet for VMs, same zone as the workers
vpc_name="my-vpc"
cluster_id="<cluster-id>"      # from `ibmcloud ks clusters`
security_group_name="my-vm-sg"
vlan_id=250                            # must match the localnet CUDN
```

List your workers, and confirm the subnet is in the same zone:

```bash
ibmcloud ks workers --cluster $cluster_id
ibmcloud is subnet $vm_subnet_name --output JSON | jq '.zone.name'
```

## Step 2: Reserve an IP address

Reserve the address the VM will use:

```bash
ibmcloud is subnet-reserved-ip-create $vm_subnet_name \
  --name ${vm_name}-rip \
  --address 172.16.250.5
```

No other resource can claim `172.16.250.5` now. Step 4 binds it to the VNI.

## Step 3: Add rules to the security group

The security group you apply to the VNI governs everything the VM sends and receives. A group created with `ibmcloud is security-group-create` starts **empty**, and an empty group denies all traffic in both directions: the VM boots and sets its address, but cannot ping its own subnet gateway.
<!-- ev: security-group-rules -->

Check the group:

```bash
ibmcloud is security-group-rules $security_group_name
```

```
Listing rules of security group my-vm-sg ...
No rules were found.
```

Add rules for ping, SSH and outbound traffic:

```bash
ibmcloud is security-group-rule-add $security_group_name inbound icmp
ibmcloud is security-group-rule-add $security_group_name inbound tcp --port-min 22 --port-max 22
ibmcloud is security-group-rule-add $security_group_name outbound any
```

The inbound ICMP rule and the outbound rule are the two that matter: with only those two added, the VM went from 100% packet loss to a working gateway ping. The SSH rule is for reaching the guest; connectivity does not need it. [23](23-cudn-localnet-networking.md) shows the two-rule minimum. Rules added after the VNI exists take effect immediately.
<!-- ev: security-group-rules -->

## Step 4: Create the VNI and attach it to the cluster

On ROVS the workers are in IBM's account, so `ibmcloud is bare-metal-server-*` commands cannot address them. Create the VNI in VPC, then attach it through the cluster. [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md) is the full reference.

```bash
# Create the VNI in VPC. --rip takes the reserved IP's ID, and must NOT be
# combined with --subnet -- the CLI rejects that combination. See Tutorial 14.
rip_id=$(ibmcloud is subnet-reserved-ips $vm_subnet_name --output JSON \
  | jq -r --arg n "${vm_name}-rip" '.[] | select(.name==$n) | .id')

ibmcloud is virtual-network-interface-create \
  --name ${vm_name}-vni \
  --vpc $vpc_name \
  --rip $rip_id \
  --sgs $security_group_name \
  --auto-delete false

vni_id=$(ibmcloud is virtual-network-interface ${vm_name}-vni --output JSON | jq -r '.id')

# Attach it to the cluster as a floating attachment so it follows
# the VM during live migration within the zone
ibmcloud ks vni attach baremetal \
  --cluster-id $cluster_id \
  --vni $vni_id \
  --vlan $vlan_id \
  --auto-delete
```

The options:

| Option | What it does |
|---|---|
| `--vpc` | The VPC the VNI belongs to. A VNI created with only `--rip <id>` takes its subnet and VPC from the reserved IP. With CLI plug-in 17.2.0 and `--sgs`, the CLI refused the command without `--vpc`, so the command passes it. |
| `--rip` | Binds the reserved IP from Step 2. Takes the reserved IP's **ID**. Cannot be combined with `--subnet`. Use `--subnet` instead only when VPC should pick the address. IBM's [VPC CLI reference](https://cloud.ibm.com/docs/cli?topic=cli-vpc-reference) shows `--rip` and `--subnet` in one command; the CLI rejected that combination. |
| `--sgs` | Applies the security group from Step 3. |
| `--auto-delete false` (create) | Required. The VPC API rejects `true` on a VNI with no target. |
| `--cluster-id` (attach) | Makes the attachment **floating**, so it follows the VM between workers in one zone. `--worker WORKER_ID` pins it to one worker instead. |
| `--vlan` (attach) | Must match the CUDN's `vlan.access.id`. Use 2-500. |
| `--auto-delete` (attach) | Deletes the VNI when it leaves the cluster. It does **not** release the reserved IP; see [Clean up](#clean-up). |

Table: Options used to create and attach the VNI

### Leave IP spoofing and infrastructure NAT at their defaults

Neither `--allow-ip-spoofing` nor `--enable-infrastructure-nat` is needed for localnet. Neither of IBM's pages on VNIs for clusters requires them: [Managing VNIs for OpenShift Virtualization](https://cloud.ibm.com/docs/openshift?topic=openshift-vni-virtualization) and [Understanding VNIs in VPC clusters](https://cloud.ibm.com/docs/openshift?topic=openshift-vpc-vni).
<!-- ev: vni-flag-defaults -->

Working localnet VMs show these values on their VNIs:
<!-- ev: vni-flag-defaults -->

```
$ ibmcloud is virtual-network-interface $vni_id --output json
"allow_ip_spoofing":          false
"enable_infrastructure_nat":  true
```

Both are the VPC defaults, so the create command passes neither option. Set `--allow-ip-spoofing true` **only** for a router that forwards traffic with another source address without translating it ([52 -- Build multi-NIC VM networks and VNF routers on ROVS](52-multi-network-vm-topologies.md#when-each-vni-flag-is-needed-measured)). On an ordinary VM it removes an anti-spoofing check.

[IBM states](https://cloud.ibm.com/docs/vpc?topic=vpc-vni-about) that infrastructure NAT translates the destination address of traffic arriving on a floating IP to the private address. `true` is what an ordinary VM wants, and the API requires it to be `true` when spoofing is `true`.

## Step 5: Check the attachment

List the attachments:

```bash
ibmcloud ks vni ls --cluster-id $cluster_id
```

The output shows the VNI ID, the worker, the IP address, the MAC address, the VLAN, whether the attachment is floating, and its auto-delete setting.

## Step 6: Create the VM

Save the following as `localnet-vm.yaml`:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: localnet-vm
  namespace: my-project
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: localnet-vm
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
          - name: localnet-net
            bridge: {}
            model: virtio
          rng: {}
        memory:
          guest: 4Gi
      networks:
      - name: localnet-net
        multus:
          networkName: my-project/my-localnet-cudn
      volumes:
      - dataVolume:
          name: localnet-vm
        name: rootdisk
      - cloudInitNoCloud:
          userData: |
            #cloud-config
            user: centos
            password: <vm-password>
            chpasswd: { expire: False }
            bootcmd:
            - nmcli -g NAME connection show | grep -qx eth0-static || nmcli connection add type ethernet con-name eth0-static ifname eth0
            - nmcli connection modify eth0-static ipv4.addresses 172.16.250.5/24
            - nmcli connection modify eth0-static ipv4.gateway 172.16.250.1
            - nmcli connection modify eth0-static ipv4.method manual
            - nmcli connection modify eth0-static ipv4.dns "161.26.0.7,161.26.0.8"
            - nmcli connection up eth0-static
        name: cloudinitdisk
```

Replace `my-project/my-localnet-cudn` with your CUDN's namespace and name, and replace `172.16.250.5/24` and `172.16.250.1` with your reserved address and your subnet's gateway.

Apply it:

```bash
oc apply -f localnet-vm.yaml
```

[How the manifest connects the VM](#how-the-manifest-connects-the-vm) explains each part.

## Step 7: Check the VM from outside the guest

Check that the VM is `Running` and that `oc get vmi` reports the reserved address:

```bash
oc get vmi localnet-vm -n my-project
```
<!-- ev: run-2026-09-18 -->

The console's **Network interfaces** tab for the VM shows the interface as a **Bridge** on the localnet CUDN. In that run the CUDN was named `vlan250`:

![The VirtualMachine's Network interfaces tab. One row: name localnet-net, model virtio, Network "my-project/vlan250", a green connected icon, Type Bridge, and a MAC address.](images/31/vm-network-interface.jpg)

The floating attachment follows the VM. If the VM is scheduled onto a different worker from the one the VNI was first attached to, `ibmcloud ks vni ls` shows the VNI on the worker running the VM:
<!-- ev: run-2026-09-18 -->

```
VNI ID         Worker Node                    IP Address   VLAN   Floating   Auto-delete
02d7-f6216add  kube-...-default-0000021e      10.250.1.5   250    yes        yes
```

The same VNI read `allow_ip_spoofing: false` and `enable_infrastructure_nat: true`, with neither option passed on create.

The VM's disk lands on the virtualization storage class, though the manifest names no class. CDI (the Containerized Data Importer) creates the disk from the `centos-stream9` DataSource, which points to a golden image:
<!-- ev: storage-class-from-profile -->

```
$ oc get pvc -n my-project
NAME          STATUS   CAPACITY   ACCESS MODES   STORAGECLASS
localnet-vm   Bound    30Gi       RWX            ocs-storagecluster-ceph-rbd-virtualization
```

The cluster default class is `ocs-storagecluster-ceph-rbd`. CDI resolves the class from the DataSource's storage profile, not from the cluster default. `RWX` on the virtualization class is what makes the VM live migratable. To name the class rather than rely on the profile, set `storageClassName: ocs-storagecluster-ceph-rbd-virtualization` under `storage:`, as [60](60-end-to-end-localnet-vm.md) does.

Confirm from VPC that the VNI holds the address:

```bash
ibmcloud is virtual-network-interface ${vm_name}-vni --output JSON | \
  jq '{name: .name, primary_ip: .primary_ip.address, mac: .mac_address}'
```

```json
{
  "name": "localnet-vm-vni",
  "primary_ip": "172.16.250.30",
  "mac": "02:00:04:CA:A5:31"
}
```

## Step 8: Check connectivity inside the guest

Connect to the VM's console:

```bash
virtctl console localnet-vm -n my-project
```

At the VM's console, check that the reserved address is on the interface, that the default route points at the VPC subnet gateway, and that **the gateway answers**:
<!-- ev: run-2026-09-18 -->

```
$ ip -br addr
lo               UNKNOWN        127.0.0.1/8 ::1/128
eth0             UP             10.250.1.5/24 fe80::f318:9f7c:3206:f658/64

$ ip route
default via 10.250.1.1 dev eth0 proto static metric 100
10.250.1.0/24 dev eth0 proto kernel scope link src 10.250.1.5 metric 100

$ ping -c 3 10.250.1.1
64 bytes from 10.250.1.1: icmp_seq=1 ttl=63 time=1.19 ms
64 bytes from 10.250.1.1: icmp_seq=2 ttl=63 time=0.212 ms
--- 10.250.1.1 ping statistics ---
0% packet loss
```

That is the whole chain working: reserved IP, VNI on the VLAN, localnet CUDN, bridge interface, and a route off the segment through VPC. The address in the guest is the address that was reserved.

The next checks look at the interface, the connection profile, internet access and DNS. Their example outputs use subnet `172.16.250.0/24`.
<!-- ev: end-to-end-run -->

Check the interface:

```bash
ip a show eth0
```

```
2: eth0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 9000 qdisc fq_codel state UP group default qlen 1000
    link/ether 02:93:9d:63:e3:69 brd ff:ff:ff:ff:ff:ff
    altname enp1s0
    inet 172.16.250.30/24 brd 172.16.250.255 scope global noprefixroute eth0
       valid_lft forever preferred_lft forever
```

The guest's MAC address is one KubeVirt generates, not the VNI's. Other machines see the VNI's MAC for this address. This does not stop anything working. [33 -- Assign a ROVS VM an IP from VPC DHCP with a matching MAC](33-vm-with-dhcp-and-mac.md) compares this with using the VNI's MAC, with and without DHCP, and covers licences tied to a MAC and DR.

Check the route:

```bash
ip route
```

```
default via 172.16.250.1 dev eth0 proto static metric 100
172.16.250.0/24 dev eth0 proto kernel scope link src 172.16.250.30 metric 100
```

Check the connection profile:

```bash
nmcli -t -f NAME,DEVICE,STATE connection show
```

```
eth0-static:eth0:activated
lo:lo:activated
System eth0::
```

`eth0-static` is the profile cloud-init created, and it must read `activated`. The stock `System eth0` profile stays present but inactive.

Ping the subnet gateway:

```bash
ping -c 3 172.16.250.1          # the VPC subnet gateway
```

```
3 packets transmitted, 3 received, 0% packet loss, time 2024ms
rtt min/avg/max/mdev = 0.330/0.754/1.487/0.520 ms
```

Ping an internet address. This needs a public gateway on the subnet:

```bash
ping -c 3 1.1.1.1               # external, needs a public gateway on the subnet
```

```
3 packets transmitted, 3 received, 0% packet loss, time 2003ms
rtt min/avg/max/mdev = 12.477/13.012/13.685/0.502 ms
```

Check DNS. The `centos-stream9` image does not include `nslookup` (package `bind-utils`), so use `getent hosts` or `ping` with a name. Both are in the base image:
<!-- ev: nslookup-missing -->

```bash
getent hosts ibm.com            # DNS
ping -c 2 ibm.com
```

```
2a02:26f0:480:582::3831 ibm.com
PING ibm.com (84.53.165.138) 56(84) bytes of data.
2 packets transmitted, 2 received, 0% packet loss, time 1001ms
```

Confirm the resolvers cloud-init set:

```bash
cat /etc/resolv.conf
```

```
# Generated by NetworkManager
nameserver 161.26.0.7
nameserver 161.26.0.8
```

## How the manifest connects the VM

Three parts of the manifest differ from the pod-network VM in [30 -- Create your first VM on ROVS with the console and oc](30-your-first-vm.md).

### The network

```yaml
networks:
- name: localnet-net
  multus:
    networkName: my-project/my-localnet-cudn
```

Instead of `pod: {}`, the network references a Multus network. `networkName` takes the form `<namespace>/<cudn-name>` and names your localnet CUDN. Multus is the CNI plug-in that gives a VM interfaces on networks beyond the pod network.

### The interface

```yaml
interfaces:
- name: localnet-net
  bridge: {}
  model: virtio
```

The interface uses `bridge` mode instead of `masquerade`. Bridge mode connects the VM's virtual NIC directly to the external network, so its traffic appears on the VLAN without NAT. Localnet needs it, because the VM must appear on the VPC subnet as itself.

### The address, set by cloud-init

```yaml
bootcmd:
- nmcli -g NAME connection show | grep -qx eth0-static || nmcli connection add type ethernet con-name eth0-static ifname eth0
- nmcli connection modify eth0-static ipv4.addresses 172.16.250.5/24
- nmcli connection modify eth0-static ipv4.gateway 172.16.250.1
- nmcli connection modify eth0-static ipv4.method manual
- nmcli connection modify eth0-static ipv4.dns "161.26.0.7,161.26.0.8"
- nmcli connection up eth0-static
```

`bootcmd` runs on every boot. It uses `nmcli` to:

1. Create a connection profile for `eth0`, unless one named `eth0-static` already exists.
2. Set the static address, `172.16.250.5/24`. It must match the reserved IP.
3. Set the gateway, `172.16.250.1`, the VPC subnet's default gateway.
4. Set the method to `manual` (static, not DHCP).
5. Set the DNS servers. `161.26.0.7` and `161.26.0.8` are IBM Cloud's private DNS service endpoints; use your own resolver's address if you run one on VPC.
6. Bring the connection up.

Keep the first line of the block, the one with `grep -qx`. `bootcmd` runs on every boot, and `nmcli connection add` is not idempotent, so without the guard each reboot adds another profile with the same name. NetworkManager then picks between them by priority, not by your intent.<!-- ev: runcmd-not-bootcmd --> [32 -- Create a VM on a Layer 2 CUDN overlay network on ROVS](32-vm-on-layer2.md) shows the same problem.

Do not use `runcmd` for the address. It runs on the first boot only, so after a restart nothing activates `eth0-static` and the address waits for DHCP to give up ([the next section](#after-a-restart-the-address-takes-about-5-minutes-to-return-when-runcmd-sets-it) has the times). The guarded `bootcmd` brings the address back sooner. [33 -- Give a ROVS VM a DHCP address and a MAC address on a localnet network](33-vm-with-dhcp-and-mac.md) shows the fastest form: the address in `networkData`, with no `nmcli`.
<!-- ev: bootcmd-guarded-static -->

## After a restart, the address takes about 5 minutes to return when `runcmd` sets it

If the address is set with `nmcli` in `runcmd`, on CentOS Stream 9 and with no `macAddress` (so the guest MAC is not the VNI's), the address takes about 5 minutes to return after each restart. `oc get vmi` reports the address it gets from the guest agent. The next table is that measurement. The manifest in Step 6 uses `bootcmd`, which does not wait this long.
<!-- ev: restart-address-delay -->

| Event | Time from `Ready` to the address |
|---|---|
| First boot, when `runcmd` sets the address | 77 s |
| Restart 1 | 280 s (300 s after the restart command) |
| Restart 2 | 280 s (301 s after the restart command) |

Table: Time for the VM's address to appear after it is Ready

For those minutes the VM is `Ready` and has only an IPv6 link-local address. The image's own DHCP profile, `System eth0`, tries 4 times for 45 s each. `runcmd` does not run after the first boot, so nothing asks for `eth0-static` until those attempts end.<!-- ev: static-address-bootcmd-or-runcmd --> [33](33-vm-with-dhcp-and-mac.md) shows the same delay for a VM with an `nmcli` address and found 4 DHCP attempts of 45 s each. It also shows that setting the address in `networkData` brings the VM back in 58 s.

A later test put the three forms side by side, one VM each, on a Layer 2 secondary network with no IPAM, on one cluster (OpenShift 4.21.35, CentOS Stream 9), one run each. The time from `Ready` to the address was:

| Where the address is set | First boot | Restart 1 | Restart 2 |
|---|---|---|---|
| `runcmd` | 84 s | 284 s | 283 s |
| `bootcmd`, with the `grep -qx` guard | 82 s | 82 s | 82 s |
| `networkData` | 24 s | 21 s | 22 s |

Table: Time for the VM's address to appear after it is Ready, by where the address is set

With the guarded `bootcmd`, the `nmcli connection up` line runs on every boot and cuts the DHCP wait short. `networkData` puts the address on `System eth0` itself, so there are no DHCP attempts, and it brings the address back fastest. No run left a second `eth0-static` profile. This is one run per VM on a network with no DHCP server, so treat the times as a guide, not a guarantee.
<!-- ev: static-address-bootcmd-or-runcmd -->

## If the VM has no network

1. **Check the CUDN.** Its VLAN ID must match the VLAN of the VNI attachment.
   ```bash
   oc get clusteruserdefinednetwork my-localnet-cudn -o yaml
   ```

2. **Check the bridge mapping.** The `localnet:` value must match your CUDN's `physicalNetworkName` exactly. IBM pre-configures these NNCPs on ROVS: read them, do not edit or recreate them.
   ```bash
   oc get nncp -o jsonpath='{range .items[*]}{range .spec.desiredState.ovn.bridge-mappings[*]}{.localnet}{" -> "}{.bridge}{"\n"}{end}{end}'
   ```

3. **Check the security group rules.** They must allow the traffic you expect: ICMP for ping, TCP 22 for SSH.
   ```bash
   ibmcloud is security-group-rules $security_group_name --output JSON | jq '.rules[]'
   ```

4. **Check the VNI attachment and its VLAN.** If the attachment is pinned with `--worker`, the VM must run on that worker:
   ```bash
   ibmcloud ks vni ls --cluster-id $cluster_id
   ```
   Check which worker runs the VM:
   ```bash
   oc get vmi localnet-vm -n my-project -o jsonpath='{.status.nodeName}'
   ```

5. **Check inside the VM that `nmcli` configured the interface.**
   ```bash
   virtctl console localnet-vm -n my-project
   # Inside the VM:
   nmcli connection show
   nmcli connection show eth0-static
   ```

## Clean up

Remove the VM and its VPC resources:

```bash
# Delete the VM (also deletes the DataVolume and PVC)
oc delete vm localnet-vm -n my-project

# Detach the VNI. --cluster-id works for a floating attachment, so you do
# not need to look up which worker currently holds it.
ibmcloud ks vni detach --cluster-id $cluster_id --vni $vni_id -f

# --auto-delete on the attachment removed the VNI, but NOT the reserved IP.
# Delete that yourself, every time:
ibmcloud is subnet-reserved-ip-delete $vm_subnet_name ${vm_name}-rip --force

# Without --auto-delete on the attachment, delete the VNI too:
#   ibmcloud is virtual-network-interface-delete $vni_id --force
```

Confirm nothing is left:

```bash
ibmcloud ks vni ls --cluster-id $cluster_id | grep $vni_id || echo "detached"
ibmcloud is subnet-reserved-ips $vm_subnet_name | grep ${vm_name}-rip || echo "address released"
```

`--auto-delete` does not release the reserved IP. A reserved IP made with `subnet-reserved-ip-create` has its own `auto_delete: false`, so it outlives the VNI and stays allocated on the subnet, unbound, absent from any VM listing, and still consuming an address. <!-- ev: reserved-ip-survives -->

To release the address with the VNI, create the reserved IP inline on the VNI with `--rip-auto-delete true`, instead of `subnet-reserved-ip-create`. See [14](14-vni-and-vlan-attachments.md#step-3-create-the-vni-in-vpc).

## Summary

| Part | What it does |
|---|---|
| **Reserved IP** | Holds a specific address on the VPC subnet for the VM. |
| **VNI and cluster attachment** | `virtual-network-interface-create` makes the VPC identity; `ks vni attach baremetal` binds it to a worker or to the cluster on a VLAN. |
| **Localnet CUDN** | The OVN network that maps to the VLAN and connects the VM to the physical network. |
| **Bridge mode** | The VM's NIC connects directly to the external network, without NAT. |
| **cloud-init `bootcmd` and `nmcli`** | Set the static address, gateway and DNS in the guest on every boot, with a guard so the profile is created once. `networkData` ([33](33-vm-with-dhcp-and-mac.md)) is faster after a restart. |
| **Floating attachment** | `--cluster-id` lets the VNI follow the VM between workers **within one zone**, so the VM can live migrate. It cannot move to another zone. |
| **Floating attachment changes** | While attached with `--cluster-id`, the VNI's name, security groups, floating IP and NAT setting cannot be changed. Detach, change, reattach. |

Table: The parts of a localnet VM

## Where these come from

- [VNIs for OpenShift Virtualization](https://cloud.ibm.com/docs/openshift?topic=openshift-vni-virtualization)
- [Localnet UDN examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples)
- [VPC CLI reference](https://cloud.ibm.com/docs/cli?topic=cli-vpc-reference)
- [Understanding VNIs in VPC clusters](https://cloud.ibm.com/docs/openshift?topic=openshift-vpc-vni)
- [IBM states](https://cloud.ibm.com/docs/vpc?topic=vpc-vni-about)

## Next steps

- [32 -- Create a VM on a Layer 2 CUDN overlay network on ROVS](32-vm-on-layer2.md): a VM on an isolated Layer 2 CUDN, with a router for external traffic.
- [33 -- Assign a ROVS VM an IP from VPC DHCP with a matching MAC](33-vm-with-dhcp-and-mac.md): DHCP instead of a static address, by matching MAC addresses.
- [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md): cloud-init and Windows sysprep in detail.
