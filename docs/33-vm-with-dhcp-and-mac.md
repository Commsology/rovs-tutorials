# Assign a ROVS VM an IP from VPC DHCP with a matching MAC
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-09 -->
<!-- style: v1 -->

A ROVS VM gets its reserved IP from VPC DHCP when its MAC matches the VNI's. This tutorial sets the MAC and covers VMs that keep their own MAC, and DR.

<!-- ev: executed-run -->

IBM's own guidance for VMs on a localnet CUDN is to pin the attachment's MAC to the VNI's:
*"The `macAddress` must match the VNI so that `DHCP` assigns the expected IP address"*
([Localnet UDN examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples)). Static configuration inside the guest ([31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md)) is the alternative, not the default.
<!-- ev: ibm-recommendation -->

![Diagram: a VM sends a DHCP Discover through the OVS bridge and a VLAN to the VPC subnet, and the VPC DHCP server answers with the reserved IP of the VNI whose MAC matches.](images/33/dhcp-by-mac.drawio.svg)

[Download the diagram](images/33/dhcp-by-mac.drawio.svg) to edit it in draw.io.

The diagram shows two steps. In step 1, the VM with the MAC `02:00:10:CA:A5:31` on `eth0` sends a DHCP Discover through the OVS bridge, on VLAN 320, to the VPC subnet `172.16.250.0/24`. The VPC DHCP server matches the MAC to the VNI and its reserved IP. In step 2, the server answers with a DHCP Offer: `172.16.250.30`, the subnet mask, the gateway `172.16.250.1` and the DNS servers. The values come from the captured run on this page.

## Terms used in this tutorial

- **VNI** (virtual network interface): the VPC interface that holds the reserved IP. The VPC DHCP server associates the reserved IP with the VNI's MAC address.
- **Reserved IP**: an address reserved on a VPC subnet for a VNI.
- **MAC address**: the hardware address of a network interface. Every VM interface has one.
- **DHCP** (Dynamic Host Configuration Protocol): the service that hands an address to a guest when it boots. On a VPC subnet it is provided automatically.
- **CUDN** (ClusterUserDefinedNetwork): the network object a VM's localnet interface attaches to. [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md) creates one.
- **KubeMacPool**: the component that allocates MAC addresses for VM network interfaces from the cluster's shared pool.
- **Floating attachment**: a VNI attachment made with `--cluster-id`. It follows the VM during live migration within one zone only.
- **VMI** (VirtualMachineInstance): the running instance of a VM. `oc get vmi` lists it.
- **NetworkManager** and **`nmcli`**: the guest's network service and its command line.
- **ARP table**: the table in which a machine records the MAC address it uses for an IP address.
- **ODF Regional DR**: the disaster recovery method used in the DR sections. [81 -- Protect a ROVS virtual machine with ODF Regional DR](81-regional-dr-protect-a-vm.md) sets it up.
- **DRPC**: the Regional DR object whose `Protected` status reports whether a VM is protected.
- **CDI** (Containerized Data Importer): the component that made a VM disk from the `fedora` `DataSource` in the DR section.
- **Velero** and **OADP**: the backup and restore tool and the operator used in the restore section.
- **COS** (Cloud Object Storage): where the backup bucket was.
- **SMBIOS `family` value**: the value from which a guest chose its per-site address. [71 -- Read the site name inside a ROVS VM with SMBIOS family](71-how-a-vm-knows-which-site-it-runs-on.md) explains it.

## Before you begin

- A working localnet CUDN. See [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md).
- The IBM Cloud CLI with both the `is` and `ks` plug-ins.

## Why DHCP with MAC matching?

[31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md) configures a static IP inside the VM with cloud-init `bootcmd` and `nmcli`. The alternative is to let the VPC subnet's DHCP server assign the IP.

KubeMacPool allocates each VM interface a MAC from the cluster's shared pool. The MAC is unique and stable across reboots, but unrelated to the VNI's MAC. Red Hat: *"KubeMacPool allocates MAC addresses for virtual machine (VM) network interfaces from a shared MAC address pool... A virtual machine instance created from that VM retains the assigned MAC address across reboots."* ([Managing MAC address pools](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/networking)). The VPC DHCP server associates the reserved IP with the MAC address of the VNI. If the VM's MAC address does not match the VNI's MAC address, the DHCP response goes to the wrong place.

The method has four parts:

1. Create the VNI and attach it to the cluster as usual.
2. Read the MAC address from the VNI attachment.
3. Set that MAC address explicitly in the VM's interface spec.
4. Let DHCP handle IP assignment, with no static IP configuration in cloud-init.

Setting a specific MAC address on a VM's NIC in vCenter to match a DHCP reservation is similar. This is an approximate mapping for orientation, not an IBM statement.

## Step 1: Reserve the IP and create the VNI

Set the variables:

```bash
vm_name="dhcp-vm"
vm_subnet_name="vm-subnet-zone1"       # same zone as the workers
vpc_name="my-vpc"
cluster_id="<cluster-id>"      # from `ibmcloud ks clusters`
security_group_name="my-vm-sg"
vlan_id=320                            # must match the localnet CUDN; use 2-500
```

Reserve the IP:

```bash
ibmcloud is subnet-reserved-ip-create $vm_subnet_name \
  --name ${vm_name}-rip \
  --address 172.16.250.30
```

Create the VNI in VPC and attach it to the cluster. The worker nodes belong to IBM, so the attachment goes through `ibmcloud ks vni`, not `ibmcloud is bare-metal-server-*`. See [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md).

```bash
# --rip takes the reserved IP's ID and must NOT be combined with --subnet.
# IBM's own CLI example shows --rip and --subnet together; the CLI rejects that combination.
rip_id=$(ibmcloud is subnet-reserved-ips $vm_subnet_name --output JSON \
  | jq -r --arg n "${vm_name}-rip" '.[] | select(.name==$n) | .id')

ibmcloud is virtual-network-interface-create \
  --name ${vm_name}-vni \
  --vpc $vpc_name \
  --rip $rip_id \
  --sgs $security_group_name \
  --auto-delete false

vni_id=$(ibmcloud is virtual-network-interface ${vm_name}-vni --output JSON | jq -r '.id')

ibmcloud ks vni attach baremetal \
  --cluster-id $cluster_id \
  --vni $vni_id \
  --vlan $vlan_id \
  --auto-delete
```

The VNI's subnet must be in the same zone as the worker. A floating attachment (`--cluster-id`) follows the VM during live migration within one zone only. While attached as a floating VNI, its name, security groups, floating IP and infrastructure NAT setting cannot be changed: detach, change, reattach.

These steps are identical to the localnet tutorial. The difference comes next.

## Step 2: Get the MAC address from the VNI

List the cluster's attachments. The MAC is in the table alongside the VLAN and IP:

```bash
ibmcloud ks vni ls --cluster-id $cluster_id
```

In the output, columns are trimmed to fit, and `Floating` and `Auto-delete` print `yes` or `no`, not `true` or `false`:
<!-- ev: step2-mac -->

```
VNI ID                                      Worker Node        IP Address      MAC Address         VLAN   Floating   Auto-delete
02d7-0000001f-0000-4000-8000-00000000001f   kube-...-000002a1  172.16.250.30   02:00:10:CA:A5:31   320    yes        yes
```

The MAC can also be read from the VNI directly:

```bash
vm_mac=$(ibmcloud is virtual-network-interface ${vm_name}-vni --output JSON | jq -r '.mac_address')
echo "VNI MAC address: $vm_mac"
```

This returned `02:00:10:CA:A5:31`, the same value in the same casing.
<!-- ev: step2-mac -->

The MAC is upper case here and lower case in the manifest in Step 3. It does not matter: KubeVirt normalises the address. The VM in Step 3 was created with the lower-case form of exactly this MAC and DHCP matched it. Do not spend time converting case.
<!-- ev: step2-mac -->

The MAC goes into the VM spec in the next step.

## Step 3: Create the VM with macAddress

Save the following as `dhcp-vm.yaml`. It differs from the static IP approach in two ways:

1. The interface spec includes `macAddress` matching the VNI's MAC.
2. The cloud-init section does not include `bootcmd` with `nmcli` static IP commands.

The manifest names no storage class, and the rest of this series names one. The `dataVolumeTemplates` give only a size. That resolved correctly: the PVC bound to `ocs-storagecluster-ceph-rbd-virtualization`, because a DataVolume with no class takes the virt default (`storageclass.kubevirt.io/is-default-virt-class`) rather than the cluster default. <!-- ev: storage-class-default -->

For anything you keep, add the three lines that [34 -- Create VM templates and instance types on ROVS](34-vm-templates-and-instancetypes.md) and [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) ask for: `storageClassName: ocs-storagecluster-ceph-rbd-virtualization`, `accessModes: [ReadWriteMany]`, `volumeMode: Block`. Naming the class means the manifest does not depend on an annotation you do not control.

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: dhcp-vm
  namespace: my-project
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: dhcp-vm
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
            macAddress: "02:00:10:ca:a5:31"
          rng: {}
        memory:
          guest: 4Gi
      networks:
      - name: localnet-net
        multus:
          networkName: my-project/my-localnet-cudn
      volumes:
      - dataVolume:
          name: dhcp-vm
        name: rootdisk
      - cloudInitNoCloud:
          userData: |
            #cloud-config
            user: centos
            password: <vm-password>
            chpasswd: { expire: False }
        name: cloudinitdisk
```

The `macAddress` value is the MAC from Step 2 in lower case. If your VNI has a different MAC, replace the value with yours.

To script it, use `envsubst` or `sed` to inject the MAC:

```bash
# Using sed to replace the placeholder
sed "s/macAddress: .*/macAddress: \"$vm_mac\"/" dhcp-vm.yaml | oc apply -f -
```

Or generate the YAML programmatically:

```bash
oc apply -f - <<EOF
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: dhcp-vm
  namespace: my-project
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: dhcp-vm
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
            macAddress: "$vm_mac"
          rng: {}
        memory:
          guest: 4Gi
      networks:
      - name: localnet-net
        multus:
          networkName: my-project/my-localnet-cudn
      volumes:
      - dataVolume:
          name: dhcp-vm
        name: rootdisk
      - cloudInitNoCloud:
          userData: |
            #cloud-config
            user: centos
            password: <vm-password>
            chpasswd: { expire: False }
        name: cloudinitdisk
EOF
```

## Step 4: Verify DHCP assignment

Start outside the VM. The VMI reports the address it actually has:

```bash
oc get vmi dhcp-vm -n my-project
```

The output shows:
<!-- ev: vm-running -->

```
NAME      AGE   PHASE     IP              NODENAME            READY
dhcp-vm   68s   Running   172.16.250.30   kube-...-00000167   True
```

That is the VNI's reserved IP, handed out by VPC DHCP because the MACs match.

The VM does not have to land on the worker the VNI attached to. `ks vni attach baremetal --cluster-id` put the VNI on worker `...000002a1`, and the VM was scheduled on `...00000167`. It still got the address. That is what a floating attachment means, and it is why you pass `--cluster-id` rather than `--worker`.
<!-- ev: vm-running -->

Then connect to it:

```bash
virtctl console dhcp-vm -n my-project
```

Inside the VM, run:

```bash
# Check that DHCP assigned the correct IP
ip -br a

# Verify the default route
ip route

# Address, gateway and DNS as DHCP supplied them
nmcli -f IP4 device show eth0

# Ping the gateway
ping -c 3 172.16.250.1

# Ping external
ping -c 3 8.8.8.8
```

All five commands gave this output:
<!-- ev: inside-guest -->

```
[centos@dhcp-vm ~]$ ip -br a
lo     UNKNOWN   127.0.0.1/8 ::1/128
eth0   UP        172.16.250.30/24 fe80::10ff:feca:a531/64

[centos@dhcp-vm ~]$ ip route
default via 172.16.250.1 dev eth0 proto dhcp src 172.16.250.30 metric 100
172.16.250.0/24 dev eth0 proto kernel scope link src 172.16.250.30 metric 100

[centos@dhcp-vm ~]$ nmcli -f IP4 device show eth0
IP4.ADDRESS[1]:  172.16.250.30/24
IP4.GATEWAY:     172.16.250.1
IP4.DNS[1]:      10.243.128.62
IP4.DNS[2]:      10.243.0.4

[centos@dhcp-vm ~]$ ping -c 3 172.16.250.1
3 packets transmitted, 3 received, 0% packet loss
rtt min/avg/max/mdev = 0.395/0.451/0.536/0.060 ms

[centos@dhcp-vm ~]$ ping -c 3 8.8.8.8
3 packets transmitted, 3 received, 0% packet loss
rtt min/avg/max/mdev = 1.143/1.178/1.202/0.025 ms
```

The VM received `172.16.250.30` from DHCP, the same address reserved for the VNI, along with the subnet's gateway and DNS servers. The DNS servers come from the VPC subnet, not from anything you configured.

Two lease-checking commands failed. `cat /var/lib/NetworkManager/dhclient-*.lease` and `nmcli connection show eth0` both failed, and neither failure means DHCP is broken.
<!-- ev: lease-commands -->

```
[centos@dhcp-vm ~]$ nmcli connection show eth0
Error: eth0 - no such connection profile.

[centos@dhcp-vm ~]$ ls /var/lib/NetworkManager/
ls: cannot open directory '/var/lib/NetworkManager/': Permission denied
```

- The connection profile is not called `eth0`. NetworkManager auto-created it as `System eth0` on this image. `nmcli -t -f NAME,DEVICE connection show` returns `System eth0:eth0`. Address the device instead, with `nmcli -f IP4 device show eth0`, and the name stops mattering.
- There are no `dhclient` lease files. RHEL 9 and CentOS Stream 9 use NetworkManager's internal DHCP client, which keeps no `dhclient-*.lease`, and the directory is root-only anyway.
<!-- ev: lease-commands -->

To see the lease itself rather than the resulting configuration, `nmcli -f DHCP4 device show eth0` prints the options as received. The client identifier was the VNI's MAC, which is the whole mechanism in one line:
<!-- ev: lease-commands -->

```
DHCP4.OPTION[1]:  dhcp_client_identifier = 01:02:00:10:ca:a5:31
DHCP4.OPTION[2]:  dhcp_lease_time = 300
DHCP4.OPTION[3]:  dhcp_server_identifier = 172.16.250.1
DHCP4.OPTION[4]:  domain_name_servers = 10.243.128.62 10.243.0.4
DHCP4.OPTION[6]:  ip_address = 172.16.250.30
DHCP4.OPTION[8]:  ntp_servers = 161.26.0.6
```

The lease is 300 seconds. VPC renews it continuously; it is not a five-minute address.

## How it works

1. The VM boots with the VNI's MAC address on its `eth0` interface.
2. The guest OS sends a DHCP discover broadcast on the localnet CUDN.
3. The traffic exits through the OVS bridge and VLAN attachment onto the VPC subnet.
4. The VPC DHCP server sees the MAC address and matches it to the VNI's reserved IP.
5. The DHCP server responds with the reserved IP, subnet mask, gateway, and DNS servers.
6. The guest OS configures `eth0` with the DHCP-assigned address.

Because the MAC matches, the VPC associates the VM's traffic with the VNI, so the VNI's security group rules and routing apply to it.

## What If the VM Keeps Its Own MAC?

A VM migrated from another platform often has a MAC that something depends on, such as a software licence tied to the MAC, so you may not want to change it to the VNI's.

Three Fedora VMs ran on one localnet network (VLAN 316, subnet `10.250.1.0/26`). Each VNI was created on a reserved IP of its own. A control VM used its VNI's MAC with DHCP, on a VNI pinned to its worker. The two test VMs used MACs that were not their VNIs' (`02:aa:00:00:00:20` and `...:30`), on floating VNIs, and ran on a different worker from the control VM.
<!-- ev: own-mac-static-vs-dhcp -->

| VM's MAC | Address | Result |
|---|---|---|
| The VNI's MAC | DHCP | Got its reserved IP. Traffic in both directions. |
| Its own MAC | Static, the VNI's reserved IP set in the guest | Ping and HTTP in both directions, across workers. Still worked after a live migration to another worker (0.8 s of pings lost) and after a restart. |
| Its own MAC | DHCP | No address. NetworkManager logged `state changed no lease`. |

Table: Results for a VM with the VNI's MAC and a VM with its own MAC
<!-- ev: own-mac-static-vs-dhcp -->

IBM's sentence quoted at the start holds for DHCP: the MAC must match for DHCP to hand out the address. With a static address in the guest, the VM can keep its own MAC.

Other machines see the VNI's MAC, not the VM's. The control VM's ARP table listed the test VM's address at the VNI's MAC (`02:00:02:D5:95:52`), while the guest itself reported `02:aa:00:00:00:20`. `ibmcloud ks vni ls` shows only the VNI's MAC. When you troubleshoot such a VM, expect two MACs for one address: the guest's own, and the VNI's on the network.
<!-- ev: own-mac-static-vs-dhcp -->

This was one run. A failover to another cluster with ODF Regional DR is in [What changes at a DR site](#what-changes-at-a-dr-site).

## Windows guests with their own MAC

A Windows Server 2022 evaluation guest (Red Hat `windows-efi-installer` image, with `qemu-guest-agent`) ran on a localnet CUDN, VLAN 326, subnet `10.250.3.64/26`. Its VNI was created with `--subnet` and no `--rip-address`: the VPC chose `10.250.3.68` and gave the reserved IP a generated name. The VM had no `macAddress`, so KubeMacPool gave it `02:85:a7:72:77:b2`; the VNI's MAC is `02:00:01:D5:9C:35`. A Fedora VM on another worker, with its VNI's MAC and DHCP, was the peer.
<!-- ev: windows-own-mac -->

| Step | Result |
|---|---|
| Windows with its own MAC, before it had a static address | Only a `169.254.x.x` address: no DHCP lease, as for Linux |
| Static `10.250.3.68/26` set in the guest at first logon (the VPC's gateway and DNS) | The guest agent reported `10.250.3.68`. The peer pinged it, 4 of 4, across workers. |
| What the peer's ARP table held for `10.250.3.68` | `02:00:01:d5:9c:35`, the VNI's MAC, not the guest's |
| The peer pinging the gateway | Worked |
| Restart the VM | Same address and MAC back in about 40 seconds, ping worked |

Table: Results for a Windows guest with its own MAC
<!-- ev: windows-own-mac -->

The Linux result held for a Windows guest, and for a VNI whose address the VPC chose. Windows needs its firewall to allow ping in before the peer's ping gets an answer: the first-logon command added that rule. The static address was set by a first-logon `PowerShell` command; it was not tried with `Cloudbase-Init`.

The VNI was pinned to one worker, so there was no live migration there. A restore onto another cluster, with a Linux guest, is in the ODF Regional DR run in [What changes at a DR site](#what-changes-at-a-dr-site).

### A live migration with a floating VNI

A new Windows Server 2022 guest, on VLAN 318 (subnet `192.168.241.0/26`), had its own MAC (`02:aa:00:00:00:31`) and the static address `192.168.241.20`, on a floating VNI on the reserved IP `192.168.241.20`. A Fedora peer on another worker, with its VNI's MAC and DHCP, pinged it every 0.2 s. `virtctl migrate` moved the Windows VM from one worker to another in 11 s (the migration object's start to end). 596 of 600 pings came back. The four lost were in one gap, about 0.8 s. The peer's ARP table held the VNI's MAC (`02:00:01:d5:c3:55`) before and after. This is the same loss as the Linux guest in the first table of [What If the VM Keeps Its Own MAC?](#what-if-the-vm-keeps-its-own-mac). It was one run.
<!-- ev: windows-live-migration -->

The static address was set by hand in the guest. An answer file that set it at first logon did not get that far on this cluster; see [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md#sysprep-for-windows-vms).

## Setting the static address: networkData or nmcli

Fedora VMs on different workers (eu-de-3) used localnet VLAN 123, subnet `10.123.4.0/24`, one floating VNI with its own reserved IP per VM, and no `macAddress` in the VM manifest, so KubeMacPool gave each VM a MAC of its own (`02:85:a7:...`).
<!-- ev: networkdata-and-mac-rewrite -->

How the address is set matters. With `nmcli` in `runcmd`, cloud-init still writes its own DHCP profile for the interface (`cloud-init enp1s0`, priority 120). The guest's MAC is not the VNI's, so that profile never got a lease. On every start, NetworkManager tried it 4 times for 45 seconds each, and the VM had no network for about 3 minutes (312 seconds from restart to the address being back). Lowering the `nmcli` profile to priority 100 did not help. The alternative is the address in `cloudInitNoCloud.networkData` (version 2: `addresses`, a default route through the gateway, and `nameservers` `161.26.0.7` and `161.26.0.8`):

| | `nmcli` in `runcmd` | `networkData` |
|---|---|---|
| DHCP attempts on the interface | 4 x 45 s on every start | 0 |
| Address after the VM is Ready | after about 3 minutes | 25 s |
| Restart, until the address is back | 312 s | 58 s |
| Live migration, pings lost (600 pings, 0.2 s apart) | not measured | 3 (about 0.6 s) |

Table: Setting the static address with nmcli in runcmd and with networkData
<!-- ev: networkdata-and-mac-rewrite -->

The `nmcli` pattern in [31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md) has the same delay on restart: about 5 minutes. See the measurement in that chapter.

The VPC rewrote the MACs in both directions. `tcpdump -e` on both guests, with a ping from `app02` to `app01`, showed that `app02` sent to the destination MAC of `app01`'s VNI (`02:00:01:d5:9a:50`). `app01` received the frame with destination its own guest MAC (`02:85:a7:72:77:a1`) and source `app02`'s VNI MAC (`02:00:02:d5:9a:50`), not `app02`'s guest MAC. `app01` never saw `app02`'s ARP request; the VPC answered it with the VNI MAC. So neither guest ever saw the other guest's own MAC.
<!-- ev: networkdata-and-mac-rewrite -->

The gateway, internet, HTTP and `rsync` over localnet and over a Layer 2 secondary, and a `MultiNetworkPolicy` on the Layer 2 secondary, all behaved as in the other methods.

## Choosing the MAC and the address: three ways

A localnet VM's interface needs a MAC and an address. There are three working combinations. The table says what each did on ROVS, and what it costs.

| | VNI's MAC, DHCP (this chapter) | VNI's MAC, static address | VM's own MAC, static address |
|---|---|---|---|
| Gets its address | From VPC DHCP | From cloud-init in the guest ([31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md)) | From cloud-init in the guest |
| Result on ROVS | Works | Works | Works across workers, through a live migration and a restart ([What If the VM Keeps Its Own MAC?](#what-if-the-vm-keeps-its-own-mac); [31](31-vm-on-localnet.md) ran this way too) |
| The VM's own MAC with DHCP | -- | -- | No address |
| Extra work per VM | Read the VNI's MAC after the attach, then set it in the VM before it starts | Read and set the MAC; write the address into cloud-init | Write the address into cloud-init. No MAC to read |
| A guest that must keep its MAC (a licence tied to it) | Not possible: the guest gets the VNI's MAC | Not possible | Yes |
| What you see when troubleshooting | One MAC everywhere | One MAC everywhere | Two MACs for one address: the guest's own, and the VNI's in other machines' ARP tables and in `ibmcloud ks vni ls` |
| DNS, gateway and routes | From DHCP | Yours to set | Yours to set |
| Works on a Layer 2 CUDN | No (no VPC DHCP there) | Yes | Yes |

Table: Three combinations of MAC and address for a localnet VM

The VNI's MAC with DHCP gives one MAC everywhere, and the VPC manages the address. It is the pairing in IBM's [Localnet UDN examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples), and it suits VMs with nothing tied to the MAC. The VM's own MAC with a static address means nobody has to change MACs, which suits migrated VMs whose software checks the MAC, or a migration with many VMs; the cost is two MACs when you troubleshoot. On Layer 2 networks the address is static, and the MAC choice does not matter there.

## What changes at a DR site

A VNI gets its MAC when it is attached, and IBM assigns it, so a VNI on a DR cluster always has a different MAC from the one in your VM definition.

The production cluster (eu-de-3) and the DR cluster (eu-de-2) were in separate VPCs. Each VPC got a subnet with the same range, `192.168.240.0/26`, and two VNIs on the same reserved IPs, `.10` and `.20`, attached on VLAN 317. The DR VNIs got different MACs (`02:00:01:DB:02:7F`, `02:00:02:DB:02:7F`) from the production ones (`02:00:01:D5:95:78`, `02:00:02:D5:95:78`). Two VMs were protected with the `odf-dr-policy-5m` policy (steps in [81 -- Protect a ROVS virtual machine with ODF Regional DR](81-regional-dr-protect-a-vm.md#step-4-protect-a-vm)) and failed over:
<!-- ev: regional-dr-macs -->

| VM on production | On the DR cluster after failover |
|---|---|
| `vm-dhcp`: the VNI's MAC, DHCP | Kept the production MAC. No DHCP lease, so no address. Its disk data arrived. Given `192.168.240.10` by hand, with the MAC unchanged, it reached the DR gateway and the other VM. |
| `vm-static`: its own MAC, static `192.168.240.20` | Kept its MAC and its address, and worked: it reached the DR VPC's gateway (`192.168.240.1`, a DR MAC) and the other VM, with no change made at failover. |

Table: Two VMs on the DR cluster after an ODF Regional DR failover
<!-- ev: regional-dr-macs -->

Both VMs were `Running` on the DR cluster about 66 seconds after the failover. The restored VM definitions held the production MACs unchanged.

Let a new VM settle before you rely on its first replica. Protected about three minutes after the VMs first booted, the static VM came up on the DR cluster without its static address and with `sshd` failed, because files written at first boot were not yet in the replicated disk. Protected after the guests had run `sync` and settled, it worked as shown. Disk copies are crash-consistent ([82 -- Fail over and relocate a ROVS VM with Regional DR](82-regional-dr-fail-over-and-relocate.md#failover-and-relocate)).
<!-- ev: first-replica-settle -->

With ODF Regional DR:

- The VNI's MAC with DHCP needs a step at failover: change each VM's MAC to its DR VNI's, or give it its address another way. Otherwise the VM has no address.
- The own MAC with a static address came up working, if the DR site has a VNI holding the same address in a subnet with the same range. The two VPCs in this test were joined by a transit gateway and both held `192.168.240.0/26`; nothing used that range across the link.

Each was one run. The DR VNI had a different MAC, so a VM with the VNI's MAC and DHCP needed a different answer from a VM with its own MAC and a static address. A Velero restore, a per-site address and a disk that could not be protected are in the next section.

## More tests on the DR clusters

Three further tests used the same two clusters.

### A Velero restore

The same two clusters, each with a new subnet `192.168.240.0/26` and a floating VNI on the reserved IP `192.168.240.20`, VLAN 317. The VNI MACs differed (`02:00:01:D5:C2:94` on production, `02:00:01:DB:30:D5` on DR). On production, a Fedora VM had its own MAC, `02:aa:00:00:00:21`, and the static address `192.168.240.20/26` on a localnet network. OADP 1.5.8 backed the namespace up to a COS bucket. The DR cluster got a read-only backup location on the same bucket.
<!-- ev: velero-restore-own-mac -->

- A running VM was refused. With its disk objects (`PersistentVolumeClaim` and `DataVolume`) left out of the backup, Velero's `kubevirt` plugin failed the VM with `VM cannot be safely backed up`, and the backup ended `PartiallyFailed`. The same backup of the stopped VM ended `Completed`.
- The restore on the DR cluster ended `Completed` with 16 warnings (not read). The restored VM definition held `02:aa:00:00:00:21` on its localnet interface, as on production.
- The restored VM worked. Started on DR, the guest showed `02:aa:00:00:00:21` and `192.168.240.20/26`, and reached the DR VPC's gateway, 3 of 3. The gateway's MAC in its ARP table was the DR one.
- The disk was not restored. The restore ran with `restorePVs: false`, and the disk objects were not in the backup, so the VM got a new disk from the Fedora `DataSource`. This tests the VM definition and its network, not disk data.
- A new security group has no outbound rule. Created with the CLI, it allowed nothing out until `outbound all` was added. Pings to the gateway failed before that and worked after.

The restore ran once.
<!-- ev: velero-restore-own-mac -->

### A per-site address chosen at boot

The same two clusters, with a new subnet `192.168.240.0/26` in each VPC, a floating VNI on VLAN 317, and the reserved IP `.20` on production and `.30` on the DR cluster. The VM kept its own MAC (`02:aa:00:00:00:33`) and had no address in its definition. A script saved by cloud-init chose the address from the cluster's SMBIOS `family` value ([71 -- Read the site name inside a ROVS VM with SMBIOS family](71-how-a-vm-knows-which-site-it-runs-on.md)). After a failover the guest had `192.168.240.30/26` and reached the DR gateway, 3 of 3. After a relocate back it had `192.168.240.20/26` and reached the gateway, 2 of 2. Files written on each side were there after each move. Details and limits are in chapter 71. There was one run of each.
<!-- ev: per-site-address -->

### A disk cloned from a golden image could not be protected

The first VM's disk was a CDI clone from the `fedora` `DataSource`, which CDI made as a snapshot clone. Regional DR never started. The Ceph CSI log said `failed to enable mirroring on image ... parent image ... is not enabled for mirroring`, and the DRPC stayed at `Protected=False` for 27 minutes. A second VM with the disk imported from a registry was protected within two minutes. See [81 -- Protect a ROVS virtual machine with ODF Regional DR](81-regional-dr-protect-a-vm.md#step-4-protect-a-vm).
<!-- ev: snapshot-clone-unprotectable -->

## Key takeaways

| Concept | Summary |
|---|---|
| MAC matching | Setting the VM's MAC to match the VNI's MAC ensures DHCP assigns the correct reserved IP. |
| `macAddress` field | Set in `spec.template.spec.domain.devices.interfaces[].macAddress`. |
| Simpler cloud-init | No `bootcmd`/`nmcli` needed: DHCP handles IP, gateway, and DNS. |
| VPC DHCP | Provided automatically on VPC subnets; assigns IPs based on VNI MAC address. It also supplied the gateway, the subnet's DNS servers and NTP, on a 300-second lease. |
| Scripting | Extract the MAC with `ibmcloud is virtual-network-interface` and inject it into the YAML. Case does not matter. |
| Floating attachment | The VNI attached to one worker and the VM was scheduled on another, and DHCP still worked. That is what `--cluster-id` provides. |
| Checking the lease | `nmcli -f IP4 device show eth0` and `nmcli -f DHCP4 device show eth0`. Not `nmcli connection show eth0`, because the profile is called `System eth0`; and there are no `dhclient` lease files on RHEL 9 or CentOS Stream 9. |

Table: Key points of the DHCP and MAC method

## Where these come from

- IBM: [Localnet UDN examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples), the sentence that the `macAddress` must match the VNI.
- Red Hat: [Managing MAC address pools](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/networking), how KubeMacPool allocates MAC addresses.

## Next steps

- [34 -- Create VM templates and instance types on ROVS](34-vm-templates-and-instancetypes.md): parameterise your VM definitions for repeatable deployments.
- [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md): detailed cloud-init and Windows sysprep reference.
