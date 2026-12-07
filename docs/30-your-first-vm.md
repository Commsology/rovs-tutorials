# Create your first VM on ROVS with the console and oc
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-09 -->
<!-- style: v1 -->

Create a virtual machine on ROVS with the OpenShift console or the oc CLI, read its VirtualMachine manifest, and connect to it with virtctl.

<!-- ev: cli-run -->

The page shows the CLI route with its output.
<!-- ev: console-route -->

![Diagram: oc apply creates the VirtualMachine my-first-vm. Starting it creates a VMI and a virt-launcher pod. A DataVolume clones the DataSource golden image into a 30Gi PVC that the pod uses as its disk.](images/30/first-vm.drawio.svg)

[Download the diagram](images/30/first-vm.drawio.svg) to edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The VirtualMachine `my-first-vm` is the definition you apply (Steps 2 and 3).
2. The VMI is the running instance, created when the VM starts (Step 4).
3. The `virt-launcher` pod is the pod that holds the running VM (Step 4).
4. The DataVolume `my-first-vm` clones the golden image (Step 4).
5. The PVC `my-first-vm`, 30Gi, holds the VM's boot disk (Step 4).

## Before you begin

- A logged-in `oc` session on the cluster, as set up in [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).
- `virtctl` installed, from the same page.
- A project (namespace) to hold the VM.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **VirtualMachine CR**: the VirtualMachine custom resource, the YAML resource that defines everything about your VM: compute, storage, network and boot configuration.
- **VMI** (VirtualMachineInstance): the running representation of the VM.
- **PVC** (PersistentVolumeClaim): the volume that holds a VM disk.
- **CDI** (Containerized Data Importer): the component that creates a PVC and fills it with data from a golden image.
- **DataVolume**: an abstraction provided by CDI that clones a golden image into a PVC for the VM's boot disk.
- **DataSource**: a pointer to a golden image PVC. The OpenShift Virtualization operator pre-populates DataSources for common operating systems.
- **cloud-init**: guest bootstrapping. It sets users, passwords, SSH keys and network configuration at first boot.
- **virtctl**: the VM-specific CLI for console access, SSH, start and stop, and migration.
- **masquerade**: the default network mode for the pod network. The VM gets a cluster-internal IP, with NAT to external networks.

## Step 1: Create a VM from the OpenShift console

In the OpenShift console:
<!-- ev: console-create-form -->

1. Log in to the OpenShift console.
2. Pick the project (namespace) for the VM in the **Project** selector at the top of the page. The VM is created there.
3. In the left-hand menu, click **Virtualization > VirtualMachines**, then **Create > From template**. The **Template catalog** tab lists the default templates.

    ![The Create new VirtualMachine page on the Template catalog tab, with the project set to ch30-console. Default templates is selected on the left and 11 items are listed. The first three cards are CentOS Stream 9 VM (centos-stream9-server-small), Fedora VM and Red Hat Enterprise Linux 7 VM, each showing Architecture amd64, Project openshift, a boot source, Workload Server, CPU 1 and Memory 2 GiB. The first two carry a "Source available" label.](images/30/template-catalog.jpg)

4. Click a template, for example **CentOS Stream 9 VM**. A panel opens with the template's details and a **Quick create VirtualMachine** form. The form has a **VirtualMachine name** that is pre-filled with a random name, the **Project**, the **Public SSH key** (not configured by default), and a **Start this VirtualMachine after creation** box that is ticked.

    ![The CentOS Stream 9 VM template panel. The upper part shows Template info and a Storage section with Disk source "Template default" and Disk size 30 GiB. The lower part is headed Quick create VirtualMachine: a VirtualMachine name field holding a random name, Project ch30-console, Public SSH key "Not configured", and a ticked "Start this VirtualMachine after creation (RerunOnFailure)" box. The buttons are Quick create VirtualMachine, Customize VirtualMachine and Cancel.](images/30/quick-create.jpg)

5. Replace the name with your own (for example, `my-first-vm`).
6. To change the storage class, CPU, memory or network, click **Customize VirtualMachine** instead of **Quick create VirtualMachine**. The **Disks** tab lists each disk with its source, size, drive, interface and storage class.

    ![The Disks tab of Customize and create VirtualMachine for the CentOS Stream 9 template. Two disks are listed: cloudinitdisk, source Other, and rootdisk, marked bootable, source "PVC (auto import)", 30 GiB, drive Disk, interface virtio. The Storage class column is empty ("-") for both.](images/30/customize-disks.jpg)

7. Open the menu at the end of the **rootdisk** row and click **Edit**. Set the **StorageClass** to `ocs-storagecluster-ceph-rbd-virtualization`, then click **Save**. On a ROVS cluster with ODF this is the *virt* default for VirtualMachines, but confirm it rather than accepting whatever is pre-selected: the field offered `ocs-storagecluster-ceph-rbd`, the generic class. After the change, the dialog notes that the storage class differs from the boot source's and that the clone may take several minutes. See the warning "Pick the virtualization storage class, not the generic one" that follows these steps.

    ![The Edit disk dialog for rootdisk. "Use this disk as a boot source" is ticked, Name is rootdisk, Disk size is 30 GiB, Type is Disk and Interface is VirtIO. The StorageClass field shows ocs-storagecluster-ceph-rbd. "Enable preallocation" is unticked and Advanced settings is closed. The buttons are Save and Cancel.](images/30/edit-disk-storageclass.jpg)

8. Click **Create VirtualMachine**.

The console opens the VM's **Overview** tab. The status moved from `Starting` to `Running` 18 seconds after **Create VirtualMachine** was pressed. The disk clone finished in 2 seconds, and no `Provisioning` status appeared. The **Disks** tab's storage class is the one the disk was created on.
<!-- ev: console-create-run -->

Creating a VM from a template in the console is roughly equivalent to deploying a VM from a template in vCenter (an approximate mapping for orientation, not an IBM statement): you select a template, give it a name, choose a resource pool (namespace), and optionally customise the hardware before deploying.

!!! warning "Pick the virtualization storage class, not the generic one"
    On a ROVS cluster with ODF, VM disks belong on **`ocs-storagecluster-ceph-rbd-virtualization`**. IBM pre-configures it with `ReadWriteMany` support through RBD block mode, and states that virtual servers using it "can live migrate without extra configuration".

    The generic `ocs-storagecluster-ceph-rbd` class is not a VM class. It offers the same access modes, so a VM on it can look perfectly healthy, but it sets no `mapOptions: krbd:rxbounce` and IBM states it is *"not explicitly validated for virtual machine workload operations"* ([ODF for VM workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads)). Do not check access mode to tell the two apart -- it will not. [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class) sets out why, and how to audit an estate you inherited.

    See [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md) for the full picture.

## Step 2: Write the VirtualMachine manifest

For repeatable, version-controlled VM creation, define a VirtualMachine as YAML and apply it with `oc`. The sections after Step 4 explain each part of it.

Save the following to a file called `my-first-vm.yaml`:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: my-first-vm
  namespace: my-project
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: my-first-vm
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
    spec:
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
          - name: default
            masquerade: {}
            model: virtio
          rng: {}
        memory:
          guest: 2Gi
      networks:
      - name: default
        pod: {}
      volumes:
      - dataVolume:
          name: my-first-vm
        name: rootdisk
      - cloudInitNoCloud:
          userData: |
            #cloud-config
            user: centos
            password: <vm-password>
            chpasswd: { expire: False }
        name: cloudinitdisk
```

## Step 3: Apply the manifest

Apply it:

```bash
oc apply -f my-first-vm.yaml
```

## Step 4: Watch the VM start

Monitor the VM as it provisions:

```bash
# Watch the VM status
oc get vm my-first-vm -n my-project -w

# Watch the DataVolume progress (disk cloning)
oc get dv my-first-vm -n my-project -w

# Watch the virt-launcher pod appear
oc get pods -n my-project -l kubevirt.io=virt-launcher -w
```

The VM reached `Running` in under 40 seconds. About 40 seconds after `oc apply`, the output was:
<!-- ev: cli-run-output -->

```
$ oc get vm,dv,pvc,vmi -n my-project
NAME                                     AGE   STATUS    READY
virtualmachine.kubevirt.io/my-first-vm   37s   Running   True

NAME                                     PHASE       PROGRESS   RESTARTS   AGE
datavolume.cdi.kubevirt.io/my-first-vm   Succeeded   100.0%                38s

NAME                                STATUS   CAPACITY   ACCESS MODES   STORAGECLASS
persistentvolumeclaim/my-first-vm   Bound    30Gi       RWX            ocs-storagecluster-ceph-rbd-virtualization

NAME                                             AGE   PHASE     IP             NODENAME
virtualmachineinstance.kubevirt.io/my-first-vm   39s   Running   172.17.1.200   kube-...-00000167
```

The disk is a CSI snapshot clone of the golden image on this storage class, which is why 30 Gi provisioned in seconds rather than minutes.

## The VirtualMachine manifest, field by field

The VirtualMachine CR has several sections. This part covers `metadata`, `spec.runStrategy` and `spec.dataVolumeTemplates`.

### metadata

```yaml
metadata:
  name: my-first-vm
  namespace: my-project
```

- **name** -- The VM's name, used as its hostname and the name of its associated resources (DataVolume, PVC, virt-launcher pod).
- **namespace** -- The project where the VM lives. All associated resources (disks, network attachments) are created in the same namespace.
- **labels** -- Optional key-value pairs for organisation. Templates often add labels like `app`, `os.template.kubevirt.io/centos-stream9`, and `vm.kubevirt.io/template`.

### spec.runStrategy

```yaml
spec:
  runStrategy: Always
```

The `runStrategy` field controls the VM's power state behaviour. It has five values, read from `oc explain vm.spec.runStrategy` on a live 4.21 cluster.
<!-- ev: runstrategy-values -->

Table: The five `runStrategy` values, with an approximate VMware mapping for orientation, not an IBM statement

| Run Strategy | Behaviour | VMware Equivalent |
|---|---|---|
| `Always` | VM is started and restarted automatically if it stops | VM with HA restart policy |
| `Halted` | VM is stopped; will not start until the strategy is changed | VM powered off |
| `Manual` | VM state is controlled by explicit `virtctl start` and `virtctl stop` commands | VM managed manually via vCenter |
| `RerunOnFailure` | VM restarts only on failure, not on graceful shutdown | Custom HA policy |
| `Once` | VM runs once and is **never** restarted, whether it finished cleanly or failed | No equivalent -- closest is a one-shot task VM |

`Once` is the one to know about precisely because it looks harmless. It gives you no restart of any kind, so a VM set to it stays down after a node failure. See [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md).

`Always` keeps the VM running, similar to how vSphere HA restarts VMs after a failure. This comparison is an approximate mapping for orientation, not an IBM statement.

### spec.dataVolumeTemplates

```yaml
dataVolumeTemplates:
- metadata:
    name: my-first-vm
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
```

This section tells CDI to create a PVC and populate it with data from a golden image. The DataVolume is created inline with the VM. When you delete the VM, the DataVolume and its PVC are also deleted.

Key fields:

- **sourceRef** -- Points to a DataSource (explained in the DataSource section) that references the golden image.
- **storage.storageClassName** -- Name the storage class explicitly rather than relying on any default. `ocs-storagecluster-ceph-rbd-virtualization` is the **virt** default (`storageclass.kubevirt.io/is-default-virt-class`) on a ROVS cluster with ODF, which is what a DataVolume with no class resolves to. The **cluster** default is a different class, `ocs-storagecluster-ceph-rbd`, and that is what a plain PVC with no class resolves to. Naming it removes the question.
- **storage.accessModes** and **storage.volumeMode** -- `ReadWriteMany` plus `Block` is what makes the disk live-migratable. The virtualization storage class supports this out of the box; a custom storage class needs both set.
- **storage.resources.requests.storage** -- The size of the disk. Must be at least as large as the source image.

!!! note "If your cluster uses File Storage for VPC instead of ODF"
    The `ocs-*` classes will not exist. Run `oc get sc` and substitute the appropriate file storage class. File Storage for VPC has its own constraints. The IBM VPC File CSI driver does not clone a volume directly: its feature list marks volume cloning as not supported, and the controller does not declare the clone capability ([`IBM/ibm-vpc-file-csi-driver` README](https://github.com/IBM/ibm-vpc-file-csi-driver#supported-features); [`ibm_csi_driver.go`](https://github.com/IBM/ibm-vpc-file-csi-driver/blob/6c9356575a45e3c42e9070d56e34fea50f21a337/pkg/ibmcsidriver/ibm_csi_driver.go#L92-L101)). So CDI clones a disk through a snapshot instead; this works once the storage driver has the IAM role `Share Snapshot Operator` ([Snapshots and clones on File Storage for VPC](103-use-file-storage-for-vpc-for-vm-disks.md#settled-snapshots)). Snapshots are limited to **one per minute** per file share, which can delay provisioning several VMs from the same boot volume at once. Source: [File Storage for VPC with OpenShift Virtualization](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-file-storage-vpc-virtualization).

## The virtual hardware, volumes and network

This part covers `spec.template.spec.domain`, `volumes` and `networks`.

### spec.template.spec.domain

```yaml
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
    - name: default
      masquerade: {}
      model: virtio
    rng: {}
  memory:
    guest: 2Gi
```

This defines the virtual hardware presented to the guest OS. The VMware comparisons in this list are approximate mappings for orientation, not IBM statements.

- **cpu** -- Number of cores, sockets, and threads. The guest sees `sockets * cores * threads` vCPUs.
- **devices.disks** -- The disks attached to the VM. Each disk references a volume by name. The `bus: virtio` setting uses the paravirtual VirtIO driver for best performance (equivalent to VMware Paravirtual SCSI).
- **devices.interfaces** -- Network interfaces. `masquerade` mode provides NAT-based connectivity through the pod network. `model: virtio` uses the paravirtual NIC (equivalent to VMXNET3).
- **devices.rng** -- Provides a random number generator device to the guest, improving entropy for cryptographic operations.
- **memory.guest** -- The amount of memory visible to the guest OS.
- **machine.type** -- The emulated chipset. It is **not set in this manifest**, and it does not need to be: the KubeVirt webhook writes the cluster-wide default into every VM it admits.

On the VM created in Steps 2 to 4, the stored object held this machine type:
<!-- ev: machine-type -->

```
$ oc get vm my-first-vm -n my-project -o jsonpath='{.spec.template.spec.domain.machine.type}'
pc-q35-rhel9.6.0
```

This is a modern Q35 chipset with PCIe support, present in the stored object even though it was never typed. Leave `machine.type` out so your VMs follow the cluster default across upgrades. See [38 -- Install Windows Server VMs on ROVS with VirtIO and RDP](38-windows-vms.md#leave-the-machine-type-out-and-expect-to-see-it-anyway).

### spec.template.spec.volumes

```yaml
volumes:
- dataVolume:
    name: my-first-vm
  name: rootdisk
- cloudInitNoCloud:
    userData: |
      #cloud-config
      user: centos
      password: <vm-password>
      chpasswd: { expire: False }
  name: cloudinitdisk
```

Volumes connect storage backends to the disks defined in the domain section. Each volume's `name` must match a disk name:

- **dataVolume** -- References the DataVolume defined in `dataVolumeTemplates`. This is the boot disk.
- **cloudInitNoCloud** -- An ephemeral volume that presents cloud-init configuration to the guest. The guest's cloud-init agent reads this at first boot to configure users, passwords, SSH keys, and network settings.

### spec.template.spec.networks

```yaml
networks:
- name: default
  pod: {}
```

This connects the VM to the cluster's pod network. The `pod: {}` entry means the VM gets an IP address from the cluster's internal network, just like any other pod. Traffic to external networks is NAT'd through the node (masquerade mode).

For direct connectivity to VPC subnets, use multus with localnet or Layer 2 CUDNs instead. They are covered in [31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md) and [32 -- Create a VM on a Layer 2 CUDN overlay network on ROVS](32-vm-on-layer2.md).

## DataVolumes and DataSources

Two concepts underpin how VM disks are provisioned.

### DataSource

A DataSource is a pointer to a golden image PVC. The OpenShift Virtualization operator pre-populates DataSources in the `openshift-virtualization-os-images` namespace for common operating systems:

```bash
# List available golden images
oc get datasource -n openshift-virtualization-os-images
```

The list includes entries like `centos-stream9`, `rhel9` and `fedora`, which the operator downloads and keeps updated. It **also** includes Windows entries such as `win2k22`, but the operator creates only the DataSource *object* for those. Red Hat cannot redistribute Windows media, so no image is fetched and the DataSource stays unpopulated (`Ready=False`) until you build one yourself. Red Hat: *"For some operating systems, a boot source is automatically provided. If it is not provided, then an administrator must prepare a custom boot source."* ([Creating virtual machines from Red Hat images](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/creating-a-virtual-machine)). See [38 -- Install Windows Server VMs on ROVS with VirtIO and RDP](38-windows-vms.md).

DataSources are like VM templates stored in a content library, and the operator keeps them current. This comparison is an approximate mapping for orientation, not an IBM statement.

### DataVolume

A DataVolume is an abstraction provided by CDI. When you create a DataVolume, CDI:

1. Creates a PVC with the requested size and storage class.
2. Clones or imports the source image into the PVC.
3. Reports progress until the operation completes.

In the VirtualMachine CR, DataVolumes are defined inline in `dataVolumeTemplates`. This ties the disk's lifecycle to the VM: deleting the VM also deletes the DataVolume and its PVC.

```bash
# Watch DataVolume progress
oc get dv my-first-vm -n my-project -w

# Check the resulting PVC
oc get pvc my-first-vm -n my-project
```

## Step 5: Open the serial console

Once the VM is running, connect to it with `virtctl`. Open a serial console to the VM:

```bash
virtctl console my-first-vm -n my-project
```

This opens a text-mode serial console. Log in with the credentials you set in cloud-init (user: `centos`, password: `<vm-password>`). To disconnect from the console, press `Ctrl+]`.

The serial console is roughly equivalent to connecting to a VM's serial port in vCenter (an approximate mapping for orientation, not an IBM statement).

## Step 6: Connect with virtctl ssh

`virtctl ssh` does not log in to the VM this manifest creates:

```bash
virtctl -n my-project ssh centos@vm/my-first-vm
```

`virtctl ssh` tunnels the connection through the Kubernetes API server, so you do not need direct network access to the VM's IP. This is useful when the VM is on the pod network with no external connectivity.

**`virtctl ssh` needs an SSH key on the VM. The manifest in Step 2 sets a password and no key, so use `virtctl console` for that VM.** `virtctl ssh` runs an ordinary `ssh` client, and CentOS Stream 9's sshd has `PasswordAuthentication no` for cloud images.

On the VM built from this page's manifest, the attempt failed like this:
<!-- ev: ssh-without-key -->

```
$ virtctl -n my-project ssh centos@vm/my-first-vm
Received disconnect from UNKNOWN port 65535:2: Too many authentication failures
```

To make `virtctl ssh` work, put a key in the cloud-init rather than a password:

```yaml
- cloudInitNoCloud:
    userData: |
      #cloud-config
      user: centos
      ssh_authorized_keys:
      - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA... you@workstation
  name: cloudinitdisk
```

Then connect with the matching private key. Against a VM built that way, the command returned the VM's hostname:
<!-- ev: ssh-with-key -->

```
$ virtctl -n my-project ssh centos@vm/my-vm -i ~/.ssh/id_ed25519 -c 'hostname'
my-vm
```

### If virtctl ssh fails

- **`Too many authentication failures` on a VM with no key in its cloud-init.** There is no key on the VM for the client to offer. This is the failure from the VM built with this page's manifest.
- **`Too many authentication failures` on a VM that does have your key.** `ssh` offers every key in your agent first, and the VM refuses the connection after six, before it reaches the one you passed with `-i`. Run with the agent out of the way (`SSH_AUTH_SOCK= virtctl ... -i <key>`).
- **`target must contain type and name separated by '/'`.** The resource type prefix is mandatory: `virtctl -n NS ssh centos@my-first-vm` fails. It is `vm/` or `vmi/`.

The last two are `ssh` client behaviour, not ROVS.

## Step 7: Verify the VM

After connecting, verify the VM is working as expected. Inside the VM created in Steps 2 to 4, over `virtctl console`, the checks returned this:
<!-- ev: inside-guest -->

```
[centos@my-first-vm ~]$ ip -br a
lo        UNKNOWN   127.0.0.1/8 ::1/128
eth0      UP        10.0.2.2/24 fe80::93:9dff:fe63:e36a/64

[centos@my-first-vm ~]$ lsblk
NAME   MAJ:MIN RM  SIZE RO TYPE MOUNTPOINTS
vda    252:0    0   30G  0 disk
├─vda1 252:1    0    1M  0 part
├─vda2 252:2    0  200M  0 part /efi /boot/efi
├─vda3 252:3    0    1G  0 part /boot
└─vda4 252:4    0 28.8G  0 part /
vdb    252:16   0    1M  0 disk

[centos@my-first-vm ~]$ nproc
1

[centos@my-first-vm ~]$ free -h
               total        used        free      shared  buff/cache   available
Mem:           1.6Gi       402Mi       1.1Gi       8.0Mi       248Mi       1.2Gi

[centos@my-first-vm ~]$ systemctl is-active qemu-guest-agent
active
```

Three things in that output surprise people:

- **The guest's address is `10.0.2.2`, not the `172.17.1.200` the VMI reports.** That is `masquerade` mode: the guest sits behind NAT inside its own pod and never sees the pod IP. Nothing is wrong. On a localnet or Layer 2 CUDN the guest does see the real address; see [31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md) and [32 -- Create a VM on a Layer 2 CUDN overlay network on ROVS](32-vm-on-layer2.md).
- **`vdb` is a 1 MiB disk.** That is the `cloudinitdisk` volume, not a fault.
- **`free -h` shows 1.6 Gi for a `memory.guest: 2Gi` VM.** The kernel reserves the difference; the guest was given 2 Gi.

From outside the VM, check the VirtualMachineInstance:

```bash
# View the running VM instance
oc get vmi my-first-vm -n my-project

# Detailed status including IP addresses and guest agent info
oc describe vmi my-first-vm -n my-project
```

## Step 8: Start, stop and restart the VM

With your VM running, these are the essential lifecycle commands:

```bash
# Stop a VM (graceful shutdown)
virtctl stop my-first-vm -n my-project

# Start a stopped VM
virtctl start my-first-vm -n my-project

# Restart a VM
virtctl restart my-first-vm -n my-project

# Delete a VM and its disks
oc delete vm my-first-vm -n my-project
```

These are roughly equivalent to right-clicking a VM in vCenter and choosing Power On, Shut Down Guest OS, Reset, or Delete from Disk (an approximate mapping for orientation, not an IBM statement).

## Key concepts

Table: Concepts from this tutorial

| Concept | Summary |
|---|---|
| **VirtualMachine CR** | The YAML resource that defines everything about your VM: compute, storage, network, and boot configuration. |
| **runStrategy** | Controls automatic start and restart behaviour. `Always` keeps the VM running. |
| **DataSource** | A pointer to a golden image. Pre-populated by the operator for common OS images. |
| **DataVolume** | CDI abstraction that clones a golden image into a PVC for your VM's boot disk. |
| **cloud-init** | Guest bootstrapping: sets users, passwords, SSH keys, and network config at first boot. |
| **virtctl** | The VM-specific CLI for console access, SSH, start/stop, and migration. `virtctl ssh` needs a **key** in cloud-init -- a password is not enough -- and the target must be `vm/NAME`, not bare `NAME`. |
| **Pod network (masquerade)** | Default networking mode; the VM gets a cluster-internal IP with NAT to external networks. The guest itself sees `10.0.2.2`, not the pod IP. |

## Where these come from

- IBM: [ODF for VM workloads](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-odf-for-vm-workloads)
- IBM: [File Storage for VPC with OpenShift Virtualization](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-file-storage-vpc-virtualization)
- Red Hat: [Creating virtual machines from Red Hat images](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/creating-a-virtual-machine)

## Next steps

This VM uses the pod network, which provides basic outbound connectivity but limited inbound access. For VMs that need direct connectivity on VPC subnets, continue with:

- [31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md): direct connectivity to a VPC subnet via VLAN attachment.
- [32 -- Create a VM on a Layer 2 CUDN overlay network on ROVS](32-vm-on-layer2.md): connectivity on an isolated Layer 2 segment with router-based external access.
