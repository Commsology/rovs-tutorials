# Create VM templates and instance types on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-09 -->
<!-- style: v1 -->

Create reusable VM definitions on ROVS from OpenShift Templates, instance types and preferences, then deploy new VMs from them consistently.
<!-- ev: tutorial-run -->

`oc process | oc apply` created a VM that was stopped, not running. Step 2 shows how to start it.
<!-- ev: stopped-vm-summary -->

![Diagram: In a ROVS cluster, you create a Template, an instance type, a preference and a golden image. The VM db-server uses the instance type custom.db-large.](images/34/templates-instancetypes.drawio.svg)

[Download the diagram](images/34/templates-instancetypes.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The Template `centos-stream9-localnet`.
2. The instance type `custom.db-large`.
3. The preference `custom.rhel9-server`.
4. The DataVolume `ubuntu-2404-golden` and the DataSource `ubuntu-2404`.
5. The VM `db-server` uses `custom.db-large` and the preference `centos.stream9`.

## Before you begin

- A logged-in `oc` session on the cluster, as set up in [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).
- A project (namespace) to hold the VMs.

## Terms used in this tutorial

- **Template**: parameterised YAML that creates a full VirtualMachine custom resource.
- **Instance type**: a reusable compute profile (CPU, memory). A VM references it by name.
- **Preference**: OS-specific defaults, such as disk bus, NIC model, boot order and machine type.
- **DataSource**: a pointer to a golden image PVC.
- **Golden image**: the disk image that new VMs are created from.
- **DataVolume**: the object that holds a VM disk. Its `storage` section sets the storage class, access mode and volume mode.
- **PVC**: persistent volume claim, the volume a DataVolume creates.
- **RWX**: `ReadWriteMany`, the access mode used on every DataVolume in this tutorial.
- **CDI**: the component that enforces cross-namespace clone permissions through RBAC on the `datavolumes/source` subresource.

## The three mechanisms

OpenShift Virtualization provides three complementary mechanisms for standardising VM creation. You can use them independently or together. Instance types and preferences separate "what OS" from "how much compute".

| Mechanism | Purpose |
|---|---|
| **Templates** | Parameterised YAML that creates a full VirtualMachine CR |
| **Instance types** | Reusable compute profiles (CPU, memory) |
| **Preferences** | OS-specific defaults (disk bus, NIC model, boot order) |

Table: The three mechanisms for standardising VM creation

## Name the storage class in every definition you standardise

Whatever mechanism you use, name **`ocs-storagecluster-ceph-rbd-virtualization`** with `accessModes: [ReadWriteMany]` and `volumeMode: Block` on every DataVolume in the VM definitions you standardise. A template or a golden image makes the setting once, and every VM built from it carries it silently. Every manifest in this tutorial does this.

Do not use the generic `ocs-storagecluster-ceph-rbd` class. It sets no `mapOptions: krbd:rxbounce` and no `mounter: rbd`, and IBM has not validated it for virtual machine workloads.

This is a guest **data-correctness** exposure, not a migration one. A VM on the generic class live migrates perfectly well, and will keep migrating while the problem accumulates. It is **not** `ReadWriteOnce` either. Volumes on the generic class are provisioned `ReadWriteMany`/`Block` like any other, so access mode does not identify an affected VM. Audit by storage class name, or on the metric `kubevirt_ssp_vm_rbd_block_volume_without_rxbounce`.

## Step 1: Inspect the pre-installed templates

OpenShift Virtualization ships with templates for common operating systems in the `openshift` namespace. These templates are available to all users.

List the VM templates, and then the templates for one OS:

```bash
# List all VM templates
oc get templates -n openshift -l template.kubevirt.io/type=base

# See templates for a specific OS
oc get templates -n openshift -l os.template.kubevirt.io/centos-stream9=true
oc get templates -n openshift -l os.template.kubevirt.io/rhel9=true
oc get templates -n openshift -l os.template.kubevirt.io/win2k22=true
oc get templates -n openshift -l os.template.kubevirt.io/fedora=true
```

Each template defines:

- A VirtualMachine CR with defaults for that OS.
- Parameters you can override at deploy time (VM name, storage size, etc.).
- Labels that identify the OS, workload type, and flavour (small, medium, large).

To inspect a template:

```bash
oc get template centos-stream9-server-small -n openshift -o yaml
```

## Step 2: Deploy a VM from a pre-installed template

From the console:

1. Go to **Virtualization > Catalog**.
2. Select an OS tile (for example, **CentOS Stream 9**).
3. Choose a size (small, medium, large).
4. Fill in the parameters (name, namespace).
5. Click **Create VirtualMachine**.

From the CLI, `oc process` takes a template, substitutes the parameters, and outputs the resulting YAML. Piping to `oc apply` creates the resources. List the template's parameters first, as Step 3 shows:

```bash
oc process centos-stream9-server-small -n openshift \
  -p NAME=my-centos-vm | oc apply -f - -n my-project
```

The VM this creates is **stopped**. The console wizard starts one; `oc process` does not. Forty seconds after that pipe, the disk was fully provisioned and the VM was not running:
<!-- ev: stopped-vm-forty-seconds -->

```
$ oc get vm,dv,pvc -n my-project
NAME                                      AGE   STATUS    READY
virtualmachine.kubevirt.io/my-centos-vm   40s   Stopped   False

NAME                                      PHASE       PROGRESS
datavolume.cdi.kubevirt.io/my-centos-vm   Succeeded   100.0%

$ oc get vm my-centos-vm -n my-project -o jsonpath='{.spec.runStrategy}'
Halted
```

The Red Hat templates ship `runStrategy: Halted`, and the console's **Create VirtualMachine** wizard flips it for you with its *Start this VirtualMachine after creation* checkbox. On the CLI nothing flips it. Start it yourself:

```bash
virtctl start my-centos-vm -n my-project
```

### The shipped templates name no storage class

For the `centos-stream9-server-small` template, `oc get template centos-stream9-server-small -n openshift -o yaml | grep storageClassName` returned nothing, and the resulting PVC bound to `ocs-storagecluster-ceph-rbd-virtualization`, RWX, 30Gi.
<!-- ev: no-storage-class-result -->

The **virt** default does this: a DataVolume with no class resolves via `storageclass.kubevirt.io/is-default-virt-class`, not the cluster default. So the shipped templates land VM disks on the right class without naming it.

The rule in [Name the storage class in every definition you standardise](#name-the-storage-class-in-every-definition-you-standardise) still holds: name the class in every definition **you** standardise. Your manifests are the ones that get copied, edited and inherited, and a named class does not depend on an annotation you do not own.

## Step 3: List a template's parameters

Always list a template's real parameters before you process it:

```bash
oc get template <name> -n openshift \
  -o jsonpath='{range .parameters[*]}{.name}{"\n"}{end}'
```

For `centos-stream9-server-small` this returned four parameters:

```
$ oc get template centos-stream9-server-small -n openshift \
    -o jsonpath='{range .parameters[*]}{.name}{"\n"}{end}'
NAME
DATA_SOURCE_NAME
DATA_SOURCE_NAMESPACE
CLOUD_USER_PASSWORD
```

`oc process` hard-errors on a parameter the template does not declare. Passing `NAMESPACE` returned `error: unknown parameter name "NAMESPACE"` with exit code 1. The common VM templates expose exactly four parameters.
<!-- ev: no-namespace-parameter -->

Choose the target namespace with `-n` on the `oc apply` at the end of the pipe, not with a template parameter. `NAMESPACE` *is* a parameter on many of the non-VM OpenShift sample templates. It does not carry over to the Red Hat VM templates.

## Step 4: Create a custom template

When the pre-installed templates do not fit your needs, create your own. Examples are a different golden image, custom cloud-init, or a specific network configuration.

This example creates a CentOS Stream 9 VM with a localnet interface and static IP configuration:

```yaml
apiVersion: template.openshift.io/v1
kind: Template
metadata:
  name: centos-stream9-localnet
  namespace: my-project
  labels:
    template.kubevirt.io/type: vm
    os.template.kubevirt.io/centos-stream9: "true"
  annotations:
    description: "CentOS Stream 9 VM on localnet CUDN with static IP"
    openshift.io/display-name: "CentOS Stream 9 - Localnet"
parameters:
- name: NAME
  description: VM name
  required: true
- name: IP_ADDRESS
  description: Static IP address (e.g., 172.16.250.5/24)
  required: true
- name: GATEWAY
  description: Default gateway
  value: "172.16.250.1"
- name: DNS_SERVERS
  description: DNS server addresses
  value: "161.26.0.7,161.26.0.8"
- name: PASSWORD
  description: User password
  value: "changeme"
  required: true
- name: SSH_KEY
  description: SSH public key for the centos user
  required: false
- name: STORAGE_SIZE
  description: Root disk size
  value: "30Gi"
- name: CUDN_NAME
  description: Name of the localnet CUDN
  value: "my-localnet-cudn"
objects:
- apiVersion: kubevirt.io/v1
  kind: VirtualMachine
  metadata:
    name: ${NAME}
    labels:
      app: ${NAME}
      os: centos-stream9
  spec:
    runStrategy: Always
    dataVolumeTemplates:
    - metadata:
        name: ${NAME}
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
              storage: ${STORAGE_SIZE}
    template:
      metadata:
        labels:
          app: ${NAME}
          kubevirt.io/domain: ${NAME}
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
            networkName: ${CUDN_NAME}
        volumes:
        - dataVolume:
            name: ${NAME}
          name: rootdisk
        - cloudInitNoCloud:
            userData: |
              #cloud-config
              user: centos
              password: ${PASSWORD}
              chpasswd: { expire: False }
              ssh_authorized_keys:
              - ${SSH_KEY}
              bootcmd:
              - nmcli -g NAME connection show | grep -qx eth0-static || nmcli connection add type ethernet con-name eth0-static ifname eth0
              - nmcli connection modify eth0-static ipv4.addresses ${IP_ADDRESS}
              - nmcli connection modify eth0-static ipv4.gateway ${GATEWAY}
              - nmcli connection modify eth0-static ipv4.method manual
              - "nmcli connection modify eth0-static ipv4.dns \"${DNS_SERVERS}\""
              - nmcli connection up eth0-static
              packages:
              - qemu-guest-agent
              runcmd:
              - systemctl enable --now qemu-guest-agent
          name: cloudinitdisk
```

Create the template:

```bash
oc apply -f centos-stream9-localnet-template.yaml
```

Deploy a VM from it:

```bash
oc process centos-stream9-localnet -n my-project \
  -p NAME=web-server \
  -p IP_ADDRESS=172.16.250.20/24 \
  -p SSH_KEY="ssh-ed25519 AAAA...your-key" | oc apply -f - -n my-project
```

The example changes only the name and the IP address. Every other setting comes from the template.

## Step 5: List the instance types

Instance types define reusable compute resource profiles. Instead of specifying CPU and memory in every VM definition, you reference an instance type by name.

OpenShift Virtualization provides pre-installed `VirtualMachineClusterInstancetype` resources:

```bash
# List available instance types
oc get virtualmachineclusterinstancetype
```

Common instance types follow a naming convention based on workload type:

| Series | Description | Example |
|---|---|---|
| `u1.*` | General Purpose -- shared CPU resources, no dedicated placement | `u1.nano`, `u1.micro`, `u1.small`, `u1.medium`, `u1.large` |
| `d1.*` | Dedicated -- dedicated CPU placement with isolated emulator thread | `d1.nano`, `d1.micro`, `d1.small`, `d1.medium`, `d1.large` |
| `cx1.*` | Compute Exclusive -- dedicated CPU with NUMA topology and hugepages | `cx1.medium`, `cx1.large` |
| `m1.*` | Memory Intensive -- higher memory-to-CPU ratio with hugepages | `m1.large`, `m1.xlarge` |
| `n1.*` | Network Intensive -- dedicated CPU with 1Gi hugepages, optimised for DPDK | `n1.medium`, `n1.large` |
| `o1.*` | Overcommitted -- shared CPU with 50% memory overcommit | `o1.large`, `o1.xlarge` |
| `rt1.*` | Real-Time -- dedicated CPU for real-time workloads | `rt1.small`, `rt1.medium`, `rt1.large` |

Table: Instance type series by workload type

The `d1` series is similar to `u1` but uses dedicated (pinned) CPUs, which provides more predictable performance at the cost of reduced scheduling flexibility.

`oc get virtualmachineclusterinstancetype <name> -o jsonpath='{.spec.cpu.guest} {.spec.memory.guest}'` returned these vCPU and memory values for the `u1` (General Purpose) series.
<!-- ev: u1-sizes -->

| Instance Type | vCPUs | Memory |
|---|---|---|
| `u1.nano` | 1 | 512Mi |
| `u1.micro` | 1 | 1Gi |
| `u1.small` | 1 | 2Gi |
| `u1.medium` | 1 | 4Gi |
| `u1.large` | 2 | 8Gi |
| `u1.xlarge` | 4 | 16Gi |
| `u1.2xlarge` | 8 | 32Gi |

Table: The vCPU and memory of each `u1` instance type

`u1.medium` is **one** vCPU with 4Gi, not two. Up to `u1.large`, the `u1` series scales memory faster than CPU.

Inspect an instance type:

```bash
oc get virtualmachineclusterinstancetype u1.medium -o yaml
```

## Step 6: Create a custom instance type and use it in a VM

If the pre-installed instance types do not match your needs, create your own:

```yaml
apiVersion: instancetype.kubevirt.io/v1beta1
kind: VirtualMachineClusterInstancetype
metadata:
  name: custom.db-large
  labels:
    instancetype.kubevirt.io/vendor: my-org
spec:
  cpu:
    guest: 8
  memory:
    guest: 32Gi
```

```bash
oc apply -f custom-instancetype.yaml
```

For namespace-scoped instance types (visible only within a single project), use `VirtualMachineInstancetype` instead of `VirtualMachineClusterInstancetype`.

Reference the instance type in the VM spec instead of defining CPU and memory inline:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: db-server
  namespace: my-project
spec:
  instancetype:
    name: custom.db-large
    kind: VirtualMachineClusterInstancetype
  preference:
    name: centos.stream9
    kind: VirtualMachineClusterPreference
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: db-server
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
            storage: 100Gi
  template:
    spec:
      domain:
        devices:
          interfaces:
          - name: default
            masquerade: {}
          rng: {}
      networks:
      - name: default
        pod: {}
      volumes:
      - dataVolume:
          name: db-server
        name: rootdisk
      - cloudInitNoCloud:
          userData: |
            #cloud-config
            user: centos
            password: <vm-password>
            chpasswd: { expire: False }
        name: cloudinitdisk
```

The `domain` section does not specify `cpu` or `memory`. Those come from the instance type. The `domain.devices` section still defines disks and interfaces because those are VM-specific, not part of the compute profile.

## Step 7: List and inspect the preferences

Preferences define OS-specific defaults that apply to VMs. They handle things like:

- Default disk bus type (`virtio` for Linux, `sata` for some Windows versions).
- Default NIC model.
- Boot order (disk first, then network).
- Clock and timezone settings for Windows guests.
- Preferred machine type.

List the cluster preferences:

```bash
# List all cluster preferences
oc get virtualmachineclusterpreference
```

The list includes entries such as `centos.stream9`, `rhel.9`, `fedora`, `windows.2k22`, and others.

Inspect one preference:

```bash
oc get virtualmachineclusterpreference centos.stream9 -o yaml
```

## Step 8: Create a custom preference

Create your own preference when the pre-installed ones do not match:

```yaml
apiVersion: instancetype.kubevirt.io/v1beta1
kind: VirtualMachineClusterPreference
metadata:
  name: custom.rhel9-server
spec:
  devices:
    preferredDiskBus: virtio
    preferredInterfaceModel: virtio
    preferredRng: {}
  machine:
    preferredMachineType: pc-q35-rhel9.6.0   # optional -- omit and the cluster default applies
  features:
    preferredAcpi: {}
```

```bash
oc apply -f custom-preference.yaml
```

## Step 9: Create a golden image with a custom DataSource

The pre-installed DataSources cover common OS images, but you may need to create your own. Examples are Ubuntu, a custom RHEL build, or an appliance image.

!!! warning "Put your own images in your own namespace"
    `openshift-virtualization-os-images` is where the built-in images live, and it is where a lot of golden-image guidance tells you to put your own. **Do not.** That namespace is managed content. The HyperConverged operator and its SSP component reconcile it, and on ROVS the whole virtualisation stack is owned by the `openshift-virtualization` add-on, which cannot be disabled and has no configuration options. Resources you add there may be reverted or replaced on an operator update, with no warning and no obvious cause.

Create the DataVolume and DataSource in **your own namespace** and reference it with `sourceRef.namespace`. The worked example in this step does this, using `my-project`. It works identically and nothing else reconciles it. Reading *from* the built-in DataSources in that namespace is fine and is what the earlier templates on this page do. Writing into it is what gets reverted.

```yaml
sourceRef:
  kind: DataSource
  name: ubuntu-2404
  namespace: my-golden-images
```

You will also need to allow the consuming namespaces to clone from it. CDI enforces cross-namespace clone permissions through RBAC on the `datavolumes/source` subresource.

### Import the image with a DataVolume

```yaml
apiVersion: cdi.kubevirt.io/v1beta1
kind: DataVolume
metadata:
  name: ubuntu-2404-golden
  namespace: my-project
spec:
  source:
    http:
      url: "https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img"
  storage:
    storageClassName: ocs-storagecluster-ceph-rbd-virtualization
    accessModes:
      - ReadWriteMany
    volumeMode: Block
    resources:
      requests:
        storage: 10Gi
```

```bash
oc apply -f ubuntu-golden-dv.yaml
```

Monitor the import:

```bash
oc get dv ubuntu-2404-golden -n my-project -w
```

Importing the Ubuntu 24.04 cloud image reached `Succeeded` at 100.0% in 61 seconds:
<!-- ev: ubuntu-import-result -->

```
NAME                 PHASE       PROGRESS   RESTARTS   AGE
ubuntu-2404-golden   Succeeded   100.0%                61s
```

An `http` source on a plain **DataVolume** works, as here. It is only a **DataImportCron** that rejects one. See [39 -- Build a golden image on ROVS and publish it as a DataSource](39-golden-images-and-datasources.md#step-5-keep-it-current-with-a-dataimportcron).

### Create a DataSource

Once the DataVolume completes and its PVC exists, create a DataSource that points to it:

```yaml
apiVersion: cdi.kubevirt.io/v1beta1
kind: DataSource
metadata:
  name: ubuntu-2404
  namespace: my-project
spec:
  source:
    pvc:
      name: ubuntu-2404-golden
      namespace: my-project
```

```bash
oc apply -f ubuntu-datasource.yaml
```

Now you can reference `ubuntu-2404` in your VM's `dataVolumeTemplates.sourceRef`, just like the built-in `centos-stream9` DataSource.

## Clean up

This chapter creates VMs, a template, a DataVolume and DataSource, and two cluster-scoped objects. Remove the VMs first, because they use the other objects.

Delete the three VMs. Each VM owns the disk that its `dataVolumeTemplates` section created, so the disk goes with it:

```bash
oc delete vm my-centos-vm web-server db-server -n my-project
```

Delete the DataSource, then the DataVolume that it points to. The DataVolume holds the imported Ubuntu image:

```bash
oc delete datasource ubuntu-2404 -n my-project
oc delete datavolume ubuntu-2404-golden -n my-project
```

Delete the custom template that you created in `my-project`:

```bash
oc delete template centos-stream9-localnet -n my-project
```

The instance type and the preference are cluster-scoped. Deleting a namespace does not remove them, so delete each by name:
<!-- ev: cleanup-step -->

```bash
oc delete virtualmachineclusterinstancetype custom.db-large
oc delete virtualmachineclusterpreference custom.rhel9-server
```

Do not delete the pre-installed templates, instance types, preferences or DataSources. The cluster manages them.

## VMware comparison

The table is an approximate mapping for orientation, not an IBM statement.

| VMware concept | OpenShift Virtualization equivalent |
|---|---|
| **VM Template** (in content library) | **Template** (parameterised YAML) + **DataSource** (golden image) |
| **VM Configuration** (CPU/RAM settings in template) | **VirtualMachineClusterInstancetype** (reusable compute profile) |
| **Guest OS Customization** (disk bus, tools settings) | **VirtualMachineClusterPreference** (OS-specific defaults) |
| **Content Library** | `openshift-virtualization-os-images` namespace with DataSources |
| **Deploy from Template** wizard | `oc process <template> -p NAME=... \| oc apply -f -` or console Catalog |
| **Clone VM** | DataVolume with `source.pvc` pointing to an existing VM's PVC |

Table: Approximate mapping from VMware concepts to OpenShift Virtualization

The main conceptual difference is that VMware bundles everything into a single template (hardware config + disk image + customisation). OpenShift Virtualization separates these concerns:

- **DataSource** = the disk image
- **Instance type** = the compute profile
- **Preference** = OS-specific defaults
- **Template** = the glue that combines them with parameters

This separation means you can change the compute profile without touching the disk image, or use the same disk image across multiple templates with different network configurations.

## Where these come from

The template and instance type resources are sourced in [30 -- Create your first VM on ROVS with the console and oc](30-your-first-vm.md#where-these-come-from) and [39 -- Build a golden image on ROVS and publish it as a DataSource](39-golden-images-and-datasources.md#where-these-come-from).

## Next steps

- [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) -- Understanding the storage layer that backs your VM disks.
- [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md) -- Advanced guest bootstrapping for Linux and Windows.
