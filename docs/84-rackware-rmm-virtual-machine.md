# Build the RackWare RMM virtual machine on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="Run by this series' RackWare proof of concept on rovs-test-cluster. Part 1 (build the RMM) run 18-19 September 2026, licence in use by 20 September. Part 2: OADP backup run 19 September 2026 and its record read back from the cluster on 27 September; a VirtualMachineSnapshot of the RMM was taken. NOT run: any restore (same cluster or another cluster), the snapshot rollback, and rwadm backup/restore. Part 3 (second sync node) run 23-25 September 2026." -->
<!-- style: v1 danger=2 reason="answering No to installer question 5 or 9 makes a later recovery fail; an enabled node breaks passthrough direct syncs and strands the target" -->

Create the RackWare RMM as a virtual machine on ROVS: RHEL 8.10, a localnet network card, a 500 GB second disk and a Red Hat subscription.

By the end of this page the RMM virtual machine runs on its VPC address, `192.168.200.10`. It answers over SSH, keeps its address without pinning the MAC address, is registered with Red Hat, and has the packages the RackWare installer needs.

![Diagram: the RMM virtual machine rackware-rmm with a boot disk, a 500 GiB second disk and a cloud-init disk, a pod network card and a localnet card that holds 192.168.200.10.](images/84/rmm-vm.drawio.svg)

[Download the diagram](images/84/rmm-vm.drawio.svg) to edit it in draw.io.

The diagram shows the virtual machine `rackware-rmm` in the namespace `rackware-spike` on the ROVS cluster: RHEL 8.10, 4 CPUs, 32 GiB of memory and BIOS boot. It has three disks. The boot disk, `rootdisk`, is 70 GiB and comes from the `rhel8` DataSource. The second disk, `zfsdisk`, is a blank 500 GiB disk that becomes the store for the images of protected machines. The `cloudinit` disk sets `192.168.200.10/24` on `eth1`. The machine has two network cards. The card `default` is on the pod network and gives outbound internet for the install. The card `net-0`, `eth1`, is a bridge on the localnet network `cudn-rackware-spike`. It carries the MAC address of the virtual network interface `vni-rackware-rmm`, which holds `192.168.200.10` in the VPC, and has a route for `10.0.0.0/8` through `192.168.200.1`.

## Terms used in this tutorial

- **RMM** (RackWare Management Module): the RackWare server that this series builds as a virtual machine on a ROVS cluster.
- **Localnet**: the kind of OpenShift network that gives a virtual machine a real VPC address. See [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md).
- **CUDN** (ClusterUserDefinedNetwork): the OpenShift network object. [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md) creates one in its Step 7.
- **VNI** (virtual network interface): the VPC interface for each machine. It holds that machine's reserved address and MAC ([14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md)).

## Before you start

The previous page, [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md), leaves you with a VPC subnet, an OpenShift network named `cudn-rackware-spike`, a security group, and a virtual network interface that holds `192.168.200.10`, attached to the cluster. You have the interface's MAC address written down.

This page also needs:

- Cluster admin, with `oc` working, and the VPN connected.
- A Red Hat subscription. The commands read `RHEL_ORG_ID` and `RHEL_ACTIVATION_KEY` from `.env`.
- The namespace `rackware-spike`, set in `NS` and created in 67.

The values this page uses are the ones set in 67: `NS=rackware-spike`, the RMM address `192.168.200.10`, and the SSH key `~/.ssh/rackware_key`. The VM definition in Step 3 holds the namespace, the network name and the address literally, in YAML. Change them there too.

## Build the virtual machine

### Step 1: Make an SSH key

```sh
ssh-keygen -t ed25519 -N "" -C "rackware-spike" -f ~/.ssh/rackware_key
```

### Step 2: Choose the operating system

RackWare supports RHEL, Oracle Linux, Rocky Linux or AlmaLinux, version 8.x. This page builds RHEL 8.10.

The `rhel8` image built into OpenShift Virtualization is not registered and has no package repositories. The RackWare installer must fetch dependencies, so it fails with that image unless the machine is registered with a Red Hat subscription, as in Step 6.
<!-- ev: rocky-not-tested -->

### Step 3: Create the machine

Put the MAC address you wrote down at the end of Step 10 in 67 in the two places marked in the YAML. The marks say "step 9" because the MAC belongs to the interface created there. Use upper case in the first place and lower case in the second.

```sh
PUB=$(cat ~/.ssh/rackware_key.pub)
oc apply -f - <<EOF
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: rackware-rmm
  namespace: rackware-spike
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: rackware-rmm-root
    spec:
      sourceRef:
        kind: DataSource
        name: rhel8
        namespace: openshift-virtualization-os-images
      storage:
        resources:
          requests:
            storage: 70Gi
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  - metadata:
      name: rackware-rmm-zfs
    spec:
      source:
        blank: {}
      storage:
        resources:
          requests:
            storage: 500Gi
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  template:
    metadata:
      labels:
        kubevirt.io/domain: rackware-rmm
    spec:
      domain:
        cpu:
          cores: 4
        memory:
          guest: 32Gi
        firmware:
          bootloader:
            bios: {}
        devices:
          disks:
          - name: rootdisk
            disk:
              bus: virtio
            bootOrder: 1
          - name: zfsdisk
            disk:
              bus: virtio
          - name: cloudinit
            disk:
              bus: virtio
          interfaces:
          - name: default
            masquerade: {}
            model: virtio
          - name: net-0
            bridge: {}
            model: virtio
            macAddress: "<MAC FROM STEP 9>"      # <-- the MAC from step 9
      networks:
      - name: default
        pod: {}
      - name: net-0
        multus:
          networkName: cudn-rackware-spike
      volumes:
      - name: rootdisk
        dataVolume:
          name: rackware-rmm-root
      - name: zfsdisk
        dataVolume:
          name: rackware-rmm-zfs
      - name: cloudinit
        cloudInitNoCloud:
          networkData: |
            version: 2
            ethernets:
              eth1:
                match:
                  macaddress: "<mac from step 9>"   # <-- same MAC, lower case
                set-name: eth1
                addresses:
                - 192.168.200.10/24
                routes:
                - to: 10.0.0.0/8
                  via: 192.168.200.1
          userData: |
            #cloud-config
            hostname: rackware-rmm
            ssh_pwauth: false
            disable_root: false
            users:
            - name: root
              ssh_authorized_keys:
              - $PUB
            - name: rmmadmin
              sudo: ALL=(ALL) NOPASSWD:ALL
              groups: wheel
              shell: /bin/bash
              ssh_authorized_keys:
              - $PUB
            write_files:
            - path: /etc/selinux/config
              permissions: '0644'
              content: |
                SELINUX=disabled
                SELINUXTYPE=targeted
            runcmd:
            - setenforce 0 || true
EOF
```

Table: Settings in the machine definition and why each is there

| Setting | Why |
|---|---|
| Two network cards | The pod network card gives outbound internet, which the install needs. The localnet card is the one the VPN reaches. |
| BIOS boot | RackWare requires Secure Boot off on the RMM. BIOS boot removes the question. |
| A route for `10.0.0.0/8` | VPN traffic arrives with a translated source address in `10.x`. Without this route, replies leave by the wrong card. |
| SELinux disabled | RackWare requires it. |
| 4 CPUs, 32 GB, 70 GB boot, 500 GB second disk | RackWare's sizing. The second disk becomes the store for the images of protected machines. |
| No `nodeSelector` | You need one only if you attached the VPC interface to one worker in Step 10 of 67. |

### Step 4: Wait for the machine, then log in

```sh
oc get vm,dv -n $NS
```

Wait until the machine shows `Running`. The boot disk is copied first, which takes a few minutes. Then:

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 "cat /etc/redhat-release; ip -4 -br addr"
```

Expect RHEL 8.10, and `eth1` holding `192.168.200.10/24`. If the machine does not answer, go back to [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md), Step 10: Attach the interface to the cluster, and check `canFloat`.
<!-- ev: build-os -->

### Step 5: Stop the guest pinning its MAC

The `match: macaddress` in Step 3 makes cloud-init write an `HWADDR=` line into `/etc/sysconfig/network-scripts/ifcfg-eth1`. If you move this machine to another cluster, its new VPC interface has a different MAC, and the guest does not recognise its own card. Remove the line now.

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 \
    "sed -i '/^HWADDR=/d' /etc/sysconfig/network-scripts/ifcfg-eth1; reboot"
```

Wait, then check:

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 "ip -4 -br addr | grep eth1"
```

Expect `eth1` with its address. `DEVICE=eth1` alone is enough. A reboot during the build, with the line removed, left `eth1` with its address.
<!-- ev: hwaddr-reboot -->

### Step 6: Register with Red Hat

```sh
set -a && . ./.env && set +a
ssh -i ~/.ssh/rackware_key root@192.168.200.10 \
    "subscription-manager register --org='$RHEL_ORG_ID' --activationkey='$RHEL_ACTIVATION_KEY' --force"
ssh -i ~/.ssh/rackware_key root@192.168.200.10 "dnf repolist"
```

Expect `rhel-8-for-x86_64-baseos-rpms` and `rhel-8-for-x86_64-appstream-rpms`. If the list is empty, nothing later works.

### Step 7: Install the packages the installer needs

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 \
    "dnf -y install tar wget ftp tmux && dnf -y update && dnf makecache && dnf -y install kernel-devel && reboot"
```

`kernel-devel` must match the running kernel, so you update and reboot in the same step. After the reboot:

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 "uname -r; rpm -q kernel-devel"
```

Expect two identical versions.

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [85 -- Install RackWare on the RMM and apply a licence](85-rackware-rmm-install-and-licence.md) -- the installer, the licence, and what to check afterwards.
- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- uses this RMM to fail machines over to a second cluster and back.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what these results mean for a DR design, and what it costs.
- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) -- OADP and snapshots for ordinary virtual machines.
