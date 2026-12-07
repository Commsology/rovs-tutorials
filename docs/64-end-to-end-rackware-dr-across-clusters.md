# Build a RackWare DR network and Linux target on ROVS
<!-- evidence: executed cluster=rovs-dr date=2026-09-27 source-cluster=rovs-test-cluster rmm=7.7.4.19 note="run by this series' RackWare proof of concept on these two clusters, 25 September 2026,; the DR namespace, both targets and the secondary CUDN were read back from rovs-dr on 2026-09-25" -->
<!-- style: v1 -->

Build the DR network on a second ROVS cluster and a running Linux target on it, so the RackWare RMM on the source cluster can fail machines over to it.

By the end of this page you have a VM network on the DR cluster, a Linux target on it with a fixed VPC address, and an RMM on the source cluster that can reach it over SSH.

![Diagram: two ROVS clusters in eu-de-3 and eu-de-2, each on its own VPC subnet and VLAN, joined by a transit gateway.](images/64/dr-network-layout.drawio.svg)

[Download the diagram](images/64/dr-network-layout.drawio.svg) to edit it in draw.io.

The diagram shows the source cluster on the VPC subnet `192.168.200.0/24`, on localnet VLAN 200. It holds the RMM (`192.168.200.10`), `rackware-src` (`192.168.200.20`) and `win-src` (`192.168.200.40`). The DR cluster is on the new VPC subnet `192.168.210.0/24`, on the new localnet VLAN 210, in the namespace `rackware-dr2`. It holds `dr2-tgt` (`192.168.210.20`) and `win-dr2` (`192.168.210.21`). A transit gateway joins the two.

## The series

- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md): this page. The terms, what the series builds, and Part 1: a DR network and a Linux target on the DR cluster.
- [119 -- Fail over Linux VMs and Direct Assign with RackWare on ROVS](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md): Part 2, a Linux machine failed over and back, and Part 3, Direct Assign between the clusters.
- [120 -- Build a Windows target on a DR cluster with RackWare](120-rackware-build-a-windows-target-on-the-dr-cluster.md): Part 4, a Windows target built on the DR cluster.
- [121 -- Fail over and back a Windows VM with RackWare on ROVS](121-rackware-fail-over-windows-across-clusters.md): Part 5, a Windows machine failed over and back, then removing it all.

[58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) explains what RackWare is doing and what it costs. This chapter is only the procedure. It covers a Linux machine and a Windows machine, each failed over and failed back, plus a direct copy with no image in between.

The run used RackWare RMM `7.7.4.19`, with the source cluster in `eu-de-3` and the DR cluster in `eu-de-2`. Behaviour differs between RMM builds; do not carry these results to another one.
<!-- ev: run-environment -->
<!-- ev: chapter-test-dates -->

!!! warning "Both clusters are in Frankfurt. Every timing here is over a same-region link."
    The two clusters stand in for two regions, because between regions the only difference is the transit gateway connection, and that changes none of the pass-or-fail checks in this chapter. **It does change the timings.** The RMM reached the DR target in 1.35 ms. A real cross-region link is longer and a transfer over it may be slower. Treat every time in this chapter as a best case.

This chapter does not cover RackWare creating the recovered machine itself during the failover (the Pilot Light pattern), because that fails when the RMM is outside the DR cluster. See [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#pilot-light-needs-an-rmm-inside-the-dr-cluster). Every target here is built in advance and running.

## Terms used in this tutorial

- **RMM**: RackWare's management machine. Here it stays on the source cluster, holds the images, and reaches the DR targets over SSH.
- **Image**: RackWare's copy of a source, held on the RMM. A failover recovers the image, not the live machine.
- **Failover group**: the RackWare object that drives a failover and names a source's target. Failover is driven by a failover group, not by the DR policy.
- **Direct Assign**: bringing a target up to date straight from the source, with no image kept on the RMM.
- **Passthrough** (`--passthrough`): a Direct Assign mode in which the RMM relays the data between the source and the target.
- **Pilot Light**: the pattern in which RackWare creates the recovered machine itself during the failover.
- **CUDN** (ClusterUserDefinedNetwork): a network object. The DR network here is a secondary CUDN on a localnet, scoped to one namespace.
- **VNI** (virtual network interface): a VPC interface that holds one machine's address and MAC.

## What We Are Building

- **The RMM stays on the source cluster.** Its licence belongs to it. It reaches the DR targets over SSH through the transit gateway.
- **The DR network is a secondary CUDN** on a localnet, scoped to one namespace, with one VPC virtual network interface per target. Nothing cluster-wide changes on the DR cluster, so it can be shared with other work.
- **No route, gateway or firewall change is needed on the source side** for Parts 1, 2, 4 and 5. [Part 3](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md#part-3-direct-assign-between-the-clusters)'s plain mode is the exception, and says so.

| Part | What | Result (same-region link) |
|---|---|---|
| [1](#part-1-a-dr-network-and-a-linux-target) | DR network and a Linux target | About 15 minutes |
| [2](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md#part-2-fail-a-linux-machine-over-and-back) | Linux failover and failback | Failover 6m 05s, failback 2m 53s |
| [3](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md#part-3-direct-assign-between-the-clusters) | Direct Assign, no image | 159 s with `--passthrough` for 1 GB |
| [4](120-rackware-build-a-windows-target-on-the-dr-cluster.md#part-4-a-windows-target-on-the-dr-cluster) | Copy a Windows image across and build a Windows target | Image 2m 48s, machine 4m 16s |
| [5](121-rackware-fail-over-windows-across-clusters.md#part-5-fail-a-windows-machine-over-and-back) | Windows failover and failback | Failover 487 s, failback 644 s |

Table: The five parts and their timings

You need the following in place.

| Thing | Check |
|---|---|
| An RMM on the source cluster, on a VPC subnet (here `192.168.200.0/24`) | `ssh root@<rmm address> rw rmm show` answers |
| The sources already registered with RackWare, each with an image and a failover group ([Part 2](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md#part-2-fail-a-linux-machine-over-and-back) and [Part 5](121-rackware-fail-over-windows-across-clusters.md#part-5-fail-a-windows-machine-over-and-back) show the group commands) | `rw host show <source>` |
| Protected Linux sources keep their data on LVM | `vgs` on the source |
| Both clusters' VPCs on the same transit gateway | `ibmcloud tg connections <gateway>` lists both VPCs |
| The DR cluster's workers in one zone | `ibmcloud ks worker ls --cluster <dr cluster>` |
| An OVS bridge with a localnet mapping on the DR cluster -- see [22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md) | `oc get nncp` shows a mapping, here `vpc-vlans` |

Table: Prerequisites and how to check each

No RackWare licence slot is used by anything in this chapter. The licence counts source servers, once each. These sources were already registered, and targets never count.

---

## Part 1: A DR Network and a Linux Target

You end with a VM network on the DR cluster, a Linux target on it with a fixed VPC address, and an RMM on the source cluster that can reach it over SSH. Part 1 took about 15 minutes.
<!-- ev: part-1-timing -->

### Values

Set these once. Change them for your environment, not the commands.

```sh
DR_CLUSTER=<your-dr-cluster>
DR_RG=<your-dr-resource-group>
DR_VPC=<your-dr-vpc>
DR_ZONE=eu-de-2
DR_CIDR=192.168.210.0/24
DR_GW=192.168.210.1
VLAN=210
NS=rackware-dr2
TARGET_IP=192.168.210.20
RMM=192.168.200.10
RMM_CIDR=192.168.200.0/24
VPN_CIDR=<admin_vpn_range>     # the address range of your admin VPN; put your own here
KEY=~/.ssh/rackware_key          # the key you use to reach the RMM
```

Pick a range no other VPC on the transit gateway uses. List them all first:

```sh
ibmcloud is vpcs --all-resource-groups --output json | jq -r '.[]|"\(.id) \(.name)"' |
while read id n; do
  ibmcloud is vpc-address-prefixes $id --output json | jq -r --arg n $n '.[]|"\($n) \(.cidr)"'
done | sort -k2
```

### Step 1: Sign in with a kubeconfig of your own

Never merge the DR cluster into `~/.kube/config`. Another session can switch the current context under you, and a command that is valid on both clusters then runs on the wrong one.

```sh
set -a && . ./.env && set +a          # wherever you keep IBMCLOUD_API_KEY
ibmcloud login --apikey "$IBMCLOUD_API_KEY" -r eu-de -g $DR_RG -q
mkdir -p ~/.kube/$DR_CLUSTER
ibmcloud oc cluster config --cluster $DR_CLUSTER --admin --output yaml \
  > ~/.kube/$DR_CLUSTER/admin.kubeconfig
export KUBECONFIG=~/.kube/$DR_CLUSTER/admin.kubeconfig
oc config current-context | cut -d/ -f1
oc get nodes
```

The output shows the DR cluster's name, then its three workers. Export `KUBECONFIG` again in every new shell.

### Step 2: Address range, subnet and security group

```sh
ibmcloud is vpc-address-prefix-create cidr-${DR_CIDR//[.\/]/-} $DR_VPC $DR_ZONE $DR_CIDR
ibmcloud is subnet-create rackware-dr2-subnet $DR_VPC \
    --zone $DR_ZONE --ipv4-cidr-block $DR_CIDR --resource-group-name $DR_RG

SG=$(ibmcloud is security-group-create rackware-dr2-sg $DR_VPC \
       --resource-group-name $DR_RG --output json | jq -r .id)
ibmcloud is security-group-rule-add $SG outbound any --remote 0.0.0.0/0 --name outbound-all
ibmcloud is security-group-rule-add $SG inbound any  --remote $RMM_CIDR --name from-rmm-subnet
ibmcloud is security-group-rule-add $SG inbound any  --remote $DR_CIDR  --name from-our-subnet
ibmcloud is security-group-rule-add $SG inbound tcp --port-min 22 --port-max 22 \
    --remote $VPN_CIDR --name ssh-from-vpn
ibmcloud is security-group-rule-add $SG inbound icmp --icmp-type 8 --remote $VPN_CIDR --name ping-from-vpn
```

Do not use the VPC's default security group. Others may change it. See [15 -- Control VM traffic with VPC security groups on ROVS](15-security-groups.md).

### Step 3: Namespace and VM network

```sh
oc create namespace $NS
oc apply -f - <<EOF
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: cudn-$NS
spec:
  namespaceSelector:
    matchExpressions:
    - key: kubernetes.io/metadata.name
      operator: In
      values: [$NS]
  network:
    topology: Localnet
    localnet:
      role: Secondary
      physicalNetworkName: vpc-vlans
      ipam:
        mode: Disabled
      vlan:
        mode: Access
        access:
          id: $VLAN
EOF
oc get net-attach-def -n $NS
```

The output shows `cudn-rackware-dr2` in the namespace. The secondary CUDN reaches only the namespaces you list, so it touches nobody else's machines. [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md) explains the object.

### Step 4: Reserve the target's address

One VPC virtual network interface per machine. It holds the address and the MAC.

```sh
VNI=$(ibmcloud is virtual-network-interface-create --name vni-dr2-tgt \
    --subnet rackware-dr2-subnet --vpc $DR_VPC \
    --auto-delete false --enable-infrastructure-nat true \
    --rip-address $TARGET_IP --rip-auto-delete false --rip-name rip-dr2-tgt \
    --sgs rackware-dr2-sg --resource-group-name $DR_RG --output json | jq -r .id)

CLUSTER_ID=$(ibmcloud oc cluster get --cluster $DR_CLUSTER --output json | jq -r .id)
ibmcloud ks vni attach baremetal --cluster-id $CLUSTER_ID --vni $VNI --vlan $VLAN
```

These commands leave out `--allow-ip-spoofing`. The machine sends only from its own address, so the flag is not needed: a VM of that shape with its own VNI at the defaults (spoofing off) reached the VPC gateway, a second endpoint and the internet, and was reached back (measured in [52 -- Build multi-NIC VM networks and VNF routers on ROVS](52-multi-network-vm-topologies.md#when-each-vni-flag-is-needed-measured)). Leaving it out also removes the need for the IAM **IP Spoofing Operator** role.
<!-- ev: allow-ip-spoofing -->

Use `--cluster-id`, not `--worker`, so the interface follows the machine between workers. Then check it floats and read its MAC:

```sh
ibmcloud ks vni ls --cluster-id $CLUSTER_ID --output json |
  jq -r '.data.node.networkAttachments.edges[].node |
         "\(.virtualNetworkInterface.name) vlan \(.vlanID) float \(.canFloat)"'
ibmcloud is virtual-network-interface vni-dr2-tgt --output json | jq -r .mac_address
```

The output shows `float true`. The MAC appears only after the attach.

### Step 5: Build the target machine

The rules that matter:

- **Same firmware as the source** -- BIOS or UEFI.
- **One `bridge` card on the DR network**, carrying the MAC from step 4, address by DHCP.
- **The network named plainly**: `cudn-rackware-dr2`, not `rackware-dr2/cudn-rackware-dr2`.
- **Disks at least as large as each of the source's.** Leave the second disk **blank**: RackWare builds the source's LVM volume group on it itself.
- **Your public key and the RMM's in `root`'s authorised keys.** Read the RMM's with `ssh -i $KEY root@$RMM cat /root/.ssh/id_rsa.pub`.

This is the manifest that was run. It is shaped like the source: RHEL 9, BIOS, 2 cores, 4 GiB, a 30 GiB root and a 40 GiB blank disk.

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: dr2-tgt
  namespace: rackware-dr2
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: dr2-tgt-root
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
      name: dr2-tgt-lvm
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
        kubevirt.io/domain: dr2-tgt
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
          - name: dr2-tgt-lvm
            serial: dr2-tgt-lvm
            disk:
              bus: scsi
          interfaces:
          - name: net-0
            bridge: {}
            model: virtio
            macAddress: "<MAC from step 4>"
      networks:
      - name: net-0
        multus:
          networkName: cudn-rackware-dr2
      volumes:
      - name: rootdisk
        dataVolume:
          name: dr2-tgt-root
      - name: dr2-tgt-lvm
        dataVolume:
          name: dr2-tgt-lvm
      - name: cloudinit
        cloudInitNoCloud:
          networkData: |
            version: 2
            ethernets:
              id0:
                match:
                  name: "e*"
                dhcp4: true
          userData: |
            #cloud-config
            hostname: dr2-tgt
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
            - touch /srv/PREBUILT-TARGET-MARKER
            - sync
```

Save it as `dr2-tgt.yaml`, fill in the three placeholders, then:

```sh
oc apply -f dr2-tgt.yaml
oc get vmi dr2-tgt -n $NS -w
```

Keep this machine running. RackWare will not start a stopped target: a failover onto one returns `No syncs were started` and never contacts it. [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#a-warm-target-cannot-be-powered-off) has what that does to the cost.

### Step 6: Check the RMM can reach it

```sh
ssh -i $KEY root@$RMM "ssh -o StrictHostKeyChecking=accept-new root@$TARGET_IP \
    'hostname; ip -4 -br addr; ip route | head -2'"
```

The output shows `dr2-tgt`, `$TARGET_IP` on `eth0`, and `default via $DR_GW`. If it times out, check in this order: the VPN is connected; the interface shows `float true`; the security group admits `$RMM_CIDR`.

### Step 7: Tell RackWare about it

```sh
ssh -i $KEY root@$RMM "
  rw host discover $TARGET_IP -n dr2-tgt --os linux --type target --source <source name>
  rw host modify <source name> --target dr2-tgt --sync-type stage12
  rw failover-group show <group>"
```

The output shows the failover group naming `dr2-tgt` as the source's target.

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [119 -- Fail over Linux VMs and Direct Assign with RackWare on ROVS](119-rackware-fail-over-linux-and-direct-assign-across-clusters.md) -- Part 2 fails a Linux machine over and back, and Part 3 runs Direct Assign between the clusters.
