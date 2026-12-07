# Build a ROVS VM on a localnet network with internet access
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-09 -->
<!-- style: v1 danger=2 reason="an empty security group drops all VM traffic, and deleting the pre-configured NNCPs breaks localnet for every network on the cluster" -->

Go from a new ROVS cluster to a CentOS VM on a localnet network with a VPC-routable address, and confirm it reaches the internet by pinging `1.1.1.1`.

This tutorial ties together the pre-configured OVS bridge, an OVN localnet CUDN, a VPC virtual network interface attached through the cluster, and a VM with cloud-init. In the walkthrough, the VM reached `1.1.1.1`.
<!-- ev: walkthrough-run -->

![Diagram: the internet, a public gateway and a VPC subnet with a VNI on VLAN 250, then the worker eth1, the OVS bridge, a localnet CUDN and the VM.](images/60/localnet-vm-path.drawio.svg)

[Download the diagram](images/60/localnet-vm-path.drawio.svg) to edit it in draw.io.

The diagram shows the path from left to right. The internet connects to a public gateway, which connects to the VPC subnet `10.240.1.0/24`. In the subnet, the VNI `10.240.1.20` is on VLAN 250 and has a security group. The command `ks vni attach baremetal` attaches the VNI to a bare metal worker. On the worker, `eth1` on VLAN 250 leads to the IBM-managed OVS bridge, then to the localnet CUDN, then to the VM at `10.240.1.20`.

## Terms used in this tutorial

- **ROVS** (Red Hat OpenShift Virtualization Service on IBM Cloud): the managed offering this tutorial runs on.
- **NNCP** (NodeNetworkConfigurationPolicy): a resource that the `openshift-virtualization` add-on installs and manages, with the NMState operator. It builds the OVS bridge and the bridge mapping.
- **OVS** (Open vSwitch): the virtual switch that provides the bridge.
- **Bridge mapping**: the link that gives OVN a bridge on `eth1` to send localnet traffic through. It carries the localnet name.
- **CUDN** (ClusterUserDefinedNetwork): an OVN network. A localnet CUDN is an OVN logical switch mapped to the bridge on a VLAN.
- **NAD** (NetworkAttachmentDefinition): the object that the CUDN creates automatically in each namespace its selector matches.
- **VNI** (virtual network interface): the VPC object that gives the VM an identity on the VPC subnet.
- **Reserved IP**: an address held on a VPC subnet for the VM.
- **Floating attachment**: a VNI attachment made with `--cluster-id`. It follows the VM between workers in the same zone, so the VM can live migrate.
- **cloud-init**: the tool that configures the VNI's address in the guest.

## What ROVS already did for you

On ROVS the NMState operator and the NNCP resources that build the OVS bridge and bridge mapping are installed and managed by the `openshift-virtualization` add-on. You do not create them. Step 2 reads their real names off the cluster so the rest of the walkthrough uses values that exist.

## Before you begin

- A ROVS cluster (4.21 or later) with bare metal workers and all operators healthy -- see [02a -- Check storage, templates and health of a ROVS cluster](02a-check-storage-templates-and-health-of-a-rovs-cluster.md).
- The `oc`, `virtctl` and `ibmcloud` CLIs, with the `is` and `ks` plugins.
- A VPC subnet **in the same zone as your workers**, with a public gateway attached for outbound internet access.
- IAM: **Operator** on Kubernetes Service, **Editor** or **Administrator** on VPC Infrastructure Services.

## What you are building

The tutorial builds five layers, each in its own step.

| Layer | What | Who builds it |
|---|---|---|
| **OVS bridge + mapping** (NNCP) | Gives OVN a bridge on `eth1` to send localnet traffic through | **IBM.** You verify it and read its names. |
| **Localnet CUDN** | An OVN logical switch mapped to that bridge on a VLAN | You |
| **Security group** | Controls what the VPC allows in and out | You |
| **VNI + cluster attachment** | Gives the VM an identity on the VPC subnet | You |
| **VM + cloud-init** | Runs the VM with the VNI's address configured in the guest | You |

Table: The five layers and who builds each

## Step 1: Set variables

Set these once and use them throughout.

```bash
# Cluster
cluster_id="<cluster-id>"      # from `ibmcloud ks clusters`

# VPC
vpc_name="my-vpc"
vm_subnet="vm-subnet-zone1"            # must be in the same zone as the workers
sg_name="vm-sg"                        # security group for the VM

# Networking
vlan_id=250                            # 2-500; must not clash on this subnet
cudn_name="e2e-localnet-cudn"

# VM
project="e2e-test"
vm_name="e2e-test-vm"
vm_ip="10.240.1.20"
vm_cidr="10.240.1.20/24"
vm_gateway="10.240.1.1"                # VPC subnet gateway (first usable IP)
dns_servers="161.26.0.7,161.26.0.8"    # IBM Cloud private DNS
storage_class="ocs-storagecluster-ceph-rbd-virtualization"
```

Confirm the workers and note their zone. The VPC subnet must match it.

```bash
ibmcloud ks workers --cluster $cluster_id
```

Confirm the subnet has a public gateway, which outbound internet access requires.

```bash
ibmcloud is subnet $vm_subnet --output JSON | \
  jq '{name: .name, zone: .zone.name, cidr: .ipv4_cidr_block, public_gateway: .public_gateway.name}'
```

If `public_gateway` is `null`, attach one before continuing.

```bash
ibmcloud is subnet-update $vm_subnet --pgw <your-public-gateway-name>
```

VNIs, subnets and workers are all zonal. A VNI on a subnet in `us-south-2` cannot be attached to a worker in `us-south-1`, and a VNI can never float between zones. Check the subnet's zone against the worker zones before you go further.

## Step 2: Read the pre-configured bridge and localnet names

ROVS created the OVS bridge and the bridge mapping. IBM's [localnet troubleshooting topic](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-localnet-udn-not-working) names them -- `br-eth1` and `vpc-vlans`, as NNCPs that already exist -- and they matched the cluster used here. That page tells you what to check; it does not guarantee what your cluster has. Read the names from your cluster.

```bash
oc get nncp
```

```bash
# localnet name -> bridge name
oc get nncp -o jsonpath='{range .items[*]}{range .spec.desiredState.ovn.bridge-mappings[*]}{.localnet}{" -> "}{.bridge}{"\n"}{end}{end}'
```

Capture the localnet name. This is the value your CUDN needs.

```bash
localnet_name=$(oc get nncp -o jsonpath='{.items[*].spec.desiredState.ovn.bridge-mappings[0].localnet}')
echo "physicalNetworkName: $localnet_name"
```

Both policies report `Available`. This is captured output from a ROVS cluster:

```
NAME        STATUS      REASON
br-eth1     Available   SuccessfullyConfigured
vpc-vlans   Available   SuccessfullyConfigured
```

```
vpc-vlans -> br-eth1
physicalNetworkName: vpc-vlans
```

<!-- ev: walkthrough-run -->

Confirm the mapping reached OVS on a node.

```bash
node=$(oc get nodes -o jsonpath='{.items[0].metadata.name}')

oc debug node/$node -- chroot /host \
  ovs-vsctl get Open_vSwitch . external_ids:ovn-bridge-mappings
```

```
"vpc-vlans:br-eth1,physnet:br-ex"
```

The output shows the `localnet:bridge` pair from the `ovs-vsctl` command. The second pair, `physnet:br-ex`, is OVN-Kubernetes' own mapping on the node's primary interface. Leave it alone and never put `physnet` in a CUDN.

If the NNCPs are missing entirely on a ROVS cluster, do not create them by hand -- see the troubleshooting section of [22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md).

## Step 3: Create the localnet CUDN

The CUDN creates an OVN logical switch mapped to the bridge through the localnet name from Step 2. Its VLAN ID must match the VNI attachment you create in Step 5.

```bash
oc new-project $project
```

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
    topology: Localnet
    localnet:
      role: Secondary
      physicalNetworkName: $localnet_name
      ipam:
        mode: Disabled
      vlan:
        mode: Access
        access:
          id: $vlan_id
EOF
```

Verify the CUDN is ready and the NAD was auto-created.

```bash
oc get clusteruserdefinednetwork $cudn_name \
  -o jsonpath='{range .status.conditions[*]}{.type}{" | "}{.status}{" | "}{.message}{"\n"}{end}'
oc get net-attach-def -n $project
```

```
NetworkCreated | True | NetworkAttachmentDefinition has been created in following namespaces: [e2e-test]

NAME                    AGE
e2e-localnet-cudn       9s
```

`oc get clusteruserdefinednetwork` on its own shows only `NAME` and `AGE`. The CRD has no status printer column, so the plain table has no `Ready` to wait for. `NetworkCreated = True` in the conditions is the readiness signal. The message lists exactly which namespaces the selector matched, so read it as a check on your selector too.

If the CUDN does not report `NetworkCreated = True`, the `physicalNetworkName` does not match the bridge mapping. Re-run Step 2 and compare the strings exactly.

## Step 4: Configure the security group

The VPC security group controls what traffic reaches the VNI. Security groups block inbound traffic by default.

```bash
ibmcloud is security-group-rules $sg_name
```

!!! danger "Do not skip this step -- an empty security group breaks everything downstream"
    A security group created with `ibmcloud is security-group-create` has **no rules at all**, and a VNI carrying it drops traffic in both directions. The wording is exactly this, with your own group's name in place of `vm-sg`:

    ```
    Listing rules of security group vm-sg under account ... as user ...
    No rules were found.
    ```

    <!-- ev: empty-security-group -->
    A VM behind that group booted normally, configured the right address, showed the right default route, and got 100% packet loss pinging its own subnet gateway. That looks exactly like a VLAN or bridge-mapping fault and sends you debugging the wrong layer. **Three** rules were added in the next command and the gateway ping came back with no other change. **Two of them are what fixed it** -- inbound ICMP and outbound `any`. The SSH rule is there so you can get into the VM and changes nothing about ICMP.

Add the rules you need.

```bash
# These two are what restore the gateway ping
ibmcloud is security-group-rule-add $sg_name inbound icmp
ibmcloud is security-group-rule-add $sg_name outbound any

# This one is for your own SSH access, not for ping
ibmcloud is security-group-rule-add $sg_name inbound tcp --port-min 22 --port-max 22
```

Security groups do not see same-worker traffic. Traffic between two VMs on the same worker node is switched inside OVS and never reaches the VPC fabric, so security group rules do not apply to it. Use Kubernetes network policies for that boundary -- see [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md).

## Step 5: Create the VNI and attach it to the cluster

Reserve the address, create the VNI in VPC, then attach it through the **cluster** API. The worker nodes are in IBM's account, so `ibmcloud is bare-metal-server-network-attachment-create` has no valid target here. This step differs most from a self-managed cluster.

```bash
# Reserve the address
ibmcloud is subnet-reserved-ip-create $vm_subnet \
  --name ${vm_name}-rip \
  --address $vm_ip

# --rip takes the reserved IP's ID, not its name, and must not be combined
# with --subnet. See the section on the --rip flag after this command.
rip_id=$(ibmcloud is subnet-reserved-ips $vm_subnet --output JSON \
  | jq -r --arg n "${vm_name}-rip" '.[] | select(.name==$n) | .id')

# Create the VNI
ibmcloud is virtual-network-interface-create \
  --name ${vm_name}-vni \
  --vpc $vpc_name \
  --rip $rip_id \
  --sgs $sg_name \
  --auto-delete false

vni_id=$(ibmcloud is virtual-network-interface ${vm_name}-vni --output JSON | jq -r '.id')
echo "VNI: $vni_id"

# Attach it to the cluster as a floating attachment
ibmcloud ks vni attach baremetal \
  --cluster-id $cluster_id \
  --vni $vni_id \
  --vlan $vlan_id \
  --auto-delete
```

Table: Flags of `ibmcloud ks vni attach baremetal` used in this step

| Flag | Purpose |
|---|---|
| `--cluster-id` | Makes this a **floating** attachment: it follows the VM between workers in the same zone, so the VM can live migrate. Use `--worker WORKER_ID` instead to pin it to one node. |
| `--vni` | The VNI to attach. It must not already have a target. |
| `--vlan` | Must match the CUDN's `vlan.access.id`. Range 1-500; use 2-500. |
| `--auto-delete` | Deletes the VNI when it leaves the cluster. It does **not** release the reserved IP -- see Step 8. |

### The `--rip` flag takes an ID and cannot be used with `--subnet`

The two flags are mutually exclusive. IBM's published example uses the combination that fails. The second example under `ibmcloud is virtual-network-interface-create` reads `--rip cli-rip-1 --subnet my-subnet --vpc vpc-cli-1`, in the local plug-in's `--help` and in the [VPC CLI reference](https://cloud.ibm.com/docs/cli?topic=cli-vpc-reference). This was checked against `vpc-infrastructure` 16.11.0. IBM may correct the example, so check the current page before concluding this is out of date. IBM also documents `--rip` as taking an *"ID or name"*; the ID is what worked here.
<!-- ev: rip-flag-conflict -->

Passing both flags fails:

```
Incorrect Usage: Options --rip can not be set along with options
--rip-address, --rip-auto-delete, --rip-name, --subnet.
```

Dropping `--subnet` while passing the reserved IP by *name* fails the other way:

```
Incorrect Usage: Option --subnet must be supplied if the supplied
reserved IP is in name format.
```

Pass the reserved IP by **ID**, with `--vpc` and no `--subnet`. That is what the `rip_id` lookup in the Step 5 command is for. Full detail is in [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md#step-3-create-the-vni-in-vpc).

### Verify the attachment and capture the MAC address

```bash
ibmcloud ks vni ls --cluster-id $cluster_id
```

```bash
vm_mac=$(ibmcloud is virtual-network-interface ${vm_name}-vni --output JSON | jq -r '.mac_address')
echo "VNI MAC: $vm_mac"
```

The MAC read happens after the attach only because that is the order this walkthrough runs in. A VNI has its MAC as soon as it reaches `lifecycle_state: stable`, a few seconds after creation and with `target` still `null`. This was measured in [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md#step-3-create-the-vni-in-vpc). What does return `null` is the `virtual-network-interface-create` response itself, because the VNI is still `pending` at that instant. If you script this, wait for `stable` rather than reading the create output.

```bash
until [ "$(ibmcloud is virtual-network-interface $vni_id --output JSON | jq -r '.lifecycle_state')" = stable ]; do
  sleep 2
done
```

IBM documents that while a VNI is attached with `--cluster-id` you cannot change its name, security groups, infrastructure NAT setting or floating IP, and calls the limitation temporary. The source is [Known issues for networking](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-known-issues-for-networking). In one run the CLI accepted a name change and an infrastructure-NAT change on a floating-attached VNI, but the values were never read back. That shows the command returned, not that anything changed. [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md#pinned-and-floating-attachments) has the read-back check to settle it on your own cluster. Detach, change, reattach always works.

## Step 6: Create the VM

The VM uses a bridge-mode interface on the localnet CUDN. Two details matter:

- **`macAddress`** is set to the VNI's MAC. This is what lets VPC DHCP recognise the interface and hand it the reserved address. It also means the static configuration in cloud-init is a second safeguard, not the only thing holding the address in place.
- **`storageClassName`** is set explicitly to the virtualization storage class. It supports `ReadWriteMany` through RBD block mode, which is what makes the VM live migratable.

```bash
cat <<EOF | oc apply -n $project -f -
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: $vm_name
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: $vm_name
    spec:
      sourceRef:
        kind: DataSource
        name: centos-stream9
        namespace: openshift-virtualization-os-images
      storage:
        storageClassName: $storage_class
        resources:
          requests:
            storage: 30Gi
  template:
    metadata:
      labels:
        kubevirt.io/domain: $vm_name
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
          networkName: $project/$cudn_name
      volumes:
      - dataVolume:
          name: $vm_name
        name: rootdisk
      - cloudInitNoCloud:
          userData: |
            #cloud-config
            user: centos
            password: changeme
            chpasswd: { expire: False }
            bootcmd:
            - nmcli -g NAME connection show | grep -qx eth0-static || nmcli connection add type ethernet con-name eth0-static ifname eth0
            - nmcli connection modify eth0-static ipv4.addresses $vm_cidr
            - nmcli connection modify eth0-static ipv4.gateway $vm_gateway
            - nmcli connection modify eth0-static ipv4.method manual
            - "nmcli connection modify eth0-static ipv4.dns \"$dns_servers\""
            - nmcli connection up eth0-static
            packages:
            - qemu-guest-agent
            runcmd:
            - systemctl enable --now qemu-guest-agent
        name: cloudinitdisk
EOF
```

A localnet CUDN is always a secondary network. It cannot be a VM's primary network. The interface in this VM is an additional NIC; the VM still has its pod-network interface. If you need the VM's *primary* network to be user-defined -- which is what MTV requires in order to preserve a migrated VM's static IP -- you need a Layer 2 **primary** UDN instead. See [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md).

Watch the VM come up.

```bash
oc get vm $vm_name -n $project -w
```

Wait until `READY` is `True`. First boot takes a few minutes while the DataVolume clones the base image.

```bash
oc get dv $vm_name -n $project -w
```

## Step 7: Verify connectivity

Open the VM console.

```bash
virtctl console $vm_name -n $project
```

Log in with `centos` / `changeme`, then run the four checks that follow. The output shown is real output from a VM built by following this walkthrough. The addresses are that run's (`172.16.250.0/24`), not the `10.240.1.0/24` used in the example variables.

```bash
ip a show eth0
```

```
2: eth0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 9000 qdisc fq_codel state UP group default qlen 1000
    link/ether 02:00:08:ca:a5:31 brd ff:ff:ff:ff:ff:ff
    altname enp1s0
    inet 172.16.250.31/24 brd 172.16.250.255 scope global noprefixroute eth0
       valid_lft forever preferred_lft forever
```

The MAC matches the VNI's, lower-cased, because Step 6 pinned it. The MTU of 9000 is inherited from the VPC.

```bash
ip route
```

```
default via 172.16.250.1 dev eth0 proto static metric 100
172.16.250.0/24 dev eth0 proto kernel scope link src 172.16.250.31 metric 100
```

```bash
ping -c 3 172.16.250.1      # the VPC subnet gateway
ping -c 3 1.1.1.1           # external, via the public gateway
ping -c 3 ibm.com           # DNS plus external
```

```
--- 172.16.250.1 ping statistics ---
3 packets transmitted, 3 received, 0% packet loss, time 2047ms
rtt min/avg/max/mdev = 0.403/0.802/1.517/0.506 ms

--- 1.1.1.1 ping statistics ---
3 packets transmitted, 3 received, 0% packet loss, time 2004ms
rtt min/avg/max/mdev = 12.619/13.002/13.752/0.530 ms

--- ibm.com ping statistics ---
3 packets transmitted, 3 received, 0% packet loss, time 2001ms
rtt min/avg/max/mdev = 6.664/6.793/6.930/0.108 ms
```

In the walkthrough, all three pings succeeded and `ibm.com` resolved. Press `Ctrl+]` to exit the console.

Use `ping` or `getent hosts` to test DNS, not `nslookup`. The `centos-stream9` image does not ship `bind-utils`, so `nslookup` returns `command not found`, which reads as a DNS failure when DNS is working.

The guest agent installed by cloud-init was also up in the walkthrough, which is what lets `oc` report the VM's address from outside.

```bash
oc get vmi $vm_name -n $project -o jsonpath='{.status.interfaces[0].ipAddress}{"\n"}'
oc get vmi $vm_name -n $project -o jsonpath='{range .status.conditions[*]}{.type}={.status} {end}{"\n"}'
```

```
172.16.250.31
Ready=True DataVolumesReady=True LiveMigratable=True StorageLiveMigratable=True AgentConnected=True
```

`LiveMigratable=True` confirms the two things this walkthrough set up for it: an RWX volume on the virtualization storage class, and a floating VNI attachment.

The floating attachment followed the VM. The VNI in this run was attached while the cluster placed it on worker `...-0000039f`; once the VM was running on `...-00000167`, `ibmcloud ks vni ls` reported the attachment there instead. Nothing was re-run to make that happen.
<!-- ev: floating-follows-vm -->

### If ping fails

Work through these checks in order.

1. **No IP on `eth0`?** Cloud-init may not have finished. Check `nmcli connection show`. If `eth0-static` is missing, wait a minute and look again.

2. **IP is right but the gateway is unreachable?** This is a VLAN or bridge-mapping problem. From outside the VM:

   ```bash
   # Does the CUDN's VLAN match the attachment's VLAN?
   oc get clusteruserdefinednetwork $cudn_name -o jsonpath='{.spec.network.localnet.vlan}'
   ibmcloud ks vni ls --cluster-id $cluster_id

   # Does the CUDN's physicalNetworkName match the live bridge mapping?
   oc get clusteruserdefinednetwork $cudn_name -o jsonpath='{.spec.network.localnet.physicalNetworkName}'
   oc get nncp -o jsonpath='{range .items[*]}{range .spec.desiredState.ovn.bridge-mappings[*]}{.localnet}{" -> "}{.bridge}{"\n"}{end}{end}'
   ```

   VPC DHCP can respond even when the VLAN is mismatched, so having an address proves nothing.

3. **Is the VM on the right worker?** This applies only if you used `--worker` instead of `--cluster-id`. A pinned VNI only serves the worker it is attached to:

   ```bash
   oc get vmi $vm_name -n $project -o jsonpath='{.status.nodeName}'
   ```

4. **Gateway pings but `1.1.1.1` does not?** Check whether the subnet has a public gateway:

   ```bash
   ibmcloud is subnet $vm_subnet --output JSON | jq '.public_gateway.name'
   ```

5. **Security group blocking?**

   ```bash
   ibmcloud is security-group-rules $sg_name
   ```

## Step 8: Clean Up

Remove everything in reverse order.

```bash
# Delete the VM (also removes the DataVolume and PVC)
oc delete vm $vm_name -n $project

# Delete the CUDN
oc delete clusteruserdefinednetwork $cudn_name

# Detach the VNI. --auto-delete on the attachment deletes the VNI, but the
# reserved IP is a separate resource and is NOT released -- see below.
worker_id=$(ibmcloud ks vni ls --cluster-id $cluster_id --output json | \
  jq -r --arg v "$vni_id" '.data.node.networkAttachments.edges[].node
    | select(.virtualNetworkInterface.externalID==$v) | .attachedTo.id')

# Do not run the detach with an empty worker ID -- it will not fail loudly.
[ -n "$worker_id" ] || { echo "worker ID not found for $vni_id"; exit 1; }

ibmcloud ks vni detach --worker $worker_id --vni $vni_id -f

# --auto-delete removed the VNI, but NOT the reserved IP. Delete it yourself.
ibmcloud is subnet-reserved-ip-delete $vm_subnet ${vm_name}-rip --force

# Delete the project
oc delete project $project
```

!!! danger "Never delete the pre-configured NNCPs"
    The OVS bridge and bridge mapping policies are managed by the `openshift-virtualization` add-on and shared by every localnet network on the cluster. Deleting them breaks localnet for everyone and the add-on will fight you.

### `--auto-delete` did not release the reserved IP

The `--auto-delete` flag on the attachment does not delete the reserved IP, so cleanup was not one command. The VNI was deleted: `ibmcloud is virtual-network-interface $vni_id` returned `not_found` immediately afterwards. The reserved IP created by `subnet-reserved-ip-create` remained, unbound and still allocated on the subnet. This is the output captured on the VPC behind a ROVS cluster, straight after deleting the VNI that held the address (other rows on the subnet omitted):
<!-- ev: auto-delete-reserved-ip -->

```
$ ibmcloud is subnet-reserved-ips omnissa-sno-vm-01
Listing reserved IPs of subnet omnissa-sno-vm-01 under account ROKS Virtualization as user ...
ID                                          Name                Address         Auto delete   Owner   Target   Target type
02d7-0000000e-0000-4000-8000-00000000000e   scratch-w1fix-rip   172.16.250.77   false         user    -        -
```

The table had seven columns. The orphan was the row whose **Target** and **Target type** are both `-`: the address is allocated and pointing at nothing. **Auto delete** was `false` on it, which is the cause. `subnet-reserved-ip-create` sets the address's own `auto_delete` to `false`, and `--auto-delete` on the *attachment* has no bearing on it. This happened on every teardown. Left alone, the address never comes back and never shows up in any VM listing.

To avoid the extra step, create the reserved IP inline on the VNI in Step 5 with `--rip-address`, `--rip-name` and `--rip-auto-delete true` instead of calling `subnet-reserved-ip-create`. This was verified to release the address with the VNI. See [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md#step-3-create-the-vni-in-vpc).

Finish by confirming both are gone.

```bash
ibmcloud ks vni ls --cluster-id $cluster_id | grep $vni_id || echo "detached"
ibmcloud is subnet-reserved-ips $vm_subnet | grep ${vm_name}-rip || echo "address released"
```

### `ibmcloud ks vni ls --output json` does not return a flat array

A wrong reading here leaves you paying for a VNI you think you deleted. `--output json` returns a **GraphQL envelope**, not a top-level list of flat objects. This was verified against a live ROVS cluster:
<!-- ev: vni-ls-json-envelope -->

```json
{"data":{"node":{"networkAttachments":{"edges":[{"node":{
  "attachedTo": {"id": "kube-...-00000167"},
  "canFloat": true,
  "virtualNetworkInterface": {
    "autoDelete": false,
    "externalID": "02d7-00000026-0000-4000-8000-000000000026",
    "macAddress": "02:00:05:CC:C1:B1",
    "name": "vm-bulk-3",
    "primaryIPAddress": "172.16.48.8"
  },
  "vlanID": 221
}}]}}}}
```

There is no `vniID` field and no `workerID` field. The VNI id is `virtualNetworkInterface.externalID` and the worker is `attachedTo.id`. A `jq` filter written against the flat shape returns an **empty string**, and `ibmcloud ks vni detach --worker "" ...` does not fail in a way you will notice -- the attachment survives and keeps billing.

The `jq` filter in the Step 8 cleanup command was run as written against this envelope and returned the correct worker ID. A simpler alternative also works for a floating attachment: `ibmcloud ks vni detach --cluster-id $cluster_id --vni $vni_id -f` accepts `--cluster-id` in place of `--worker`, so you can skip the lookup entirely.

If you would rather not parse the envelope, read the worker ID straight out of the table form, which is stable and human-readable.

```bash
ibmcloud ks vni ls --cluster-id $cluster_id
```

Always confirm the attachment is gone before you consider the cleanup finished.

```bash
ibmcloud ks vni ls --cluster-id $cluster_id | grep $vni_id || echo "detached"
```

## Summary

Table: The resources this tutorial creates and the commands that create them

| Step | Resource | Command |
|---|---|---|
| Bridge + mapping | Pre-configured NNCPs | `oc get nncp` -- verify only |
| Localnet network | CUDN | `oc apply` |
| Firewall rules | Security group rules | `ibmcloud is security-group-rule-add` |
| VPC identity | Reserved IP + VNI + cluster attachment | `ibmcloud is subnet-reserved-ip-create`, `ibmcloud is virtual-network-interface-create`, `ibmcloud ks vni attach baremetal` |
| VM | VirtualMachine with matching MAC and cloud-init | `oc apply` |
| Verify | Console + ping | `virtctl console` + `ping 1.1.1.1` |
| Tear down | VM, CUDN, attachment, **and the reserved IP** | `oc delete`, `ibmcloud ks vni detach`, `ibmcloud is subnet-reserved-ip-delete` |

The Step 2, 3, 7 and 8 output blocks were captured from that run and carry its own addresses (`172.16.250.0/24`), not the `10.240.1.0/24` used in the example variables. Two blocks are not transcripts of a single run and say so where they appear: the empty security group in Step 4 shows the exact message with this page's example group name substituted, and the orphaned reserved IP in Step 8 was captured separately to get the real seven-column table.

## Where these come from

- [Localnet troubleshooting topic](https://cloud.ibm.com/docs/openshift?topic=openshift-ts-virt-localnet-udn-not-working): the names `br-eth1` and `vpc-vlans` for the pre-configured NNCPs.
- [VPC CLI reference](https://cloud.ibm.com/docs/cli?topic=cli-vpc-reference): the `virtual-network-interface-create` examples.
- [Known issues for networking](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-known-issues-for-networking): the restriction on editing a floating-attached VNI.

## Next steps

Clean up with Step 8, then read the tutorial for the layer you want in detail:

- [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md): VNIs and attachments.
- [22 -- Verify the pre-configured NNCP and OVS bridge on ROVS](22-nncp-and-ovs-bridge-setup.md): the pre-configured bridge.
- [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md): the CUDN.
- [31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md) and [33 -- Assign a ROVS VM an IP from VPC DHCP with a matching MAC](33-vm-with-dhcp-and-mac.md): the VM.
