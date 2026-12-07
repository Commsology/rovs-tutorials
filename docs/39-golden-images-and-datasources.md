# Build a golden image on ROVS and publish it as a DataSource
<!-- evidence: executed cluster=rovs-prod date=2026-09-17 -->
<!-- style: v1 -->

Build a custom golden image on ROVS, seal it, publish it as a DataSource, keep it current with a DataImportCron, and deploy VMs from it.

<!-- ev: run-summary -->

A **golden image** is a pre-configured, sealed OS disk used as the starting point for new VMs. Every VM built from one gets a private clone of that disk, so changes inside one VM never touch another. The pipeline is the OpenShift Virtualization equivalent of a VMware Content Library with automatic synchronisation.

![Diagram: a DataImportCron imports a registry image into a golden disk, a DataSource points at it, and each VM clones it into its own DataVolume and PVC.](images/39/golden-image-pipeline.drawio.svg)

[Download the diagram](images/39/golden-image-pipeline.drawio.svg) to edit it in draw.io.

The diagram shows two rows. In the first row, a DataImportCron watches a container registry and imports on a schedule into a DataVolume. The DataVolume imports or clones into a PVC or VolumeSnapshot, which is the golden disk. A DataSource points at that disk and holds no data. In the second row, the VM `dataVolumeTemplate` refers to the DataSource through `sourceRef`. CDI clones the golden disk, per VM, into a per-VM DataVolume, which creates a per-VM PVC. The VirtualMachine uses that PVC.

## Before you begin

- A logged-in `oc` session on the cluster, as set up in [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).
- A project (namespace) to hold the build VM.

## Terms used in this tutorial

- **Golden image**: a pre-configured, sealed OS disk used as the starting point for new VMs.
- **Sealing**: stripping machine-specific identity from the disk so clones do not collide.
- **DataSource**: a pointer to a PVC or a VolumeSnapshot. It holds no data.
- **DataVolume**: the resource that imports or clones a disk. Its `sourceRef` points at a DataSource.
- **DataImportCron**: a resource that re-imports an image from a container registry on a schedule and repoints its DataSource at each new version.
- **PVC** (PersistentVolumeClaim): a disk that a VM or a DataSource uses.
- **VolumeSnapshot**: a snapshot of a PVC. On ROVS it is usually what the golden disk is stored as.
- **StorageProfile**: the per-storage-class object that tells CDI how to clone and which format a DataImportCron produces.

## Compared with a VMware Content Library

The pipeline maps onto a Content Library almost field for field. This is an approximate mapping for orientation, not an IBM statement.

| VMware | OpenShift Virtualization |
|---|---|
| Content Library | A namespace holding `DataSource` objects |
| Content Library item (VM template) | `DataSource` plus the PVC or VolumeSnapshot behind it |
| Deploy from template | `DataVolume` with `sourceRef` pointing at a `DataSource` |
| Clone-from-template disk | CDI clone into a per-VM PVC |
| Subscribed library, automatic sync | `DataImportCron` |
| Subscription URL | Registry image URL in the `DataImportCron` |
| Convert VM to template | Shut down, seal, clone the PVC, publish a `DataSource` |
| Library item versions | `importsToKeep`, plus explicitly versioned DataSource names |
| Library permissions | RBAC on `datasources` and `datavolumes/source` |

Table: VMware Content Library features and the OpenShift Virtualization objects that correspond to them

## The pipeline

The diagram at the top of this page shows the pipeline.

Four facts about the pipeline matter before you build anything:

- **A DataSource holds no data.** It is a pointer to a PVC or a VolumeSnapshot. Deleting the DataSource does not delete the image; deleting the backing PVC breaks the DataSource.
- **A VM never modifies the golden disk.** CDI clones it. On `ocs-storagecluster-ceph-rbd-virtualization` that clone is a CSI snapshot clone and is close to instantaneous.
- **On ROVS the golden disk is usually a VolumeSnapshot, not a PVC.** CDI decides this per storage class. To check your own cluster:

    ```bash
    oc get storageprofile ocs-storagecluster-ceph-rbd-virtualization \
      -o jsonpath='{.status.cloneStrategy}{"  "}{.status.dataImportCronSourceFormat}{"\n"}'
    ```

    The answer was `csi-clone  snapshot`, identical for the generic `ocs-storagecluster-ceph-rbd` class. That is why the shipped DataSource points at a snapshot:

    <!-- ev: storageprofile-snapshot -->

    ```
    $ oc get datasource centos-stream9 -n openshift-virtualization-os-images -o jsonpath='{.spec.source}'
    {"snapshot":{"name":"centos-stream9-80f964c34dc8","namespace":"openshift-virtualization-os-images"}}
    ```

    The `snapshot` format applies to what a DataImportCron produces. A golden disk cloned by hand with a `source.pvc` DataVolume (Step 4) was an ordinary PVC. Both are valid `DataSource` sources.

- **A running VM is unaffected when its golden image updates.** It has its own clone. Only VMs created after the update get the new image.

## Where to create golden images

The namespace `openshift-virtualization-os-images` holds the Red Hat-supplied images. The `HyperConverged` resource's `dataImportCronTemplates` create the DataVolumes and VolumeSnapshots there, and Red Hat's procedure for changing the boot source storage class deletes the outdated ones there with the selector `cdi.kubevirt.io/dataImportCron` ([Red Hat: configuring a storage class for boot source images](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/storage)). On ROVS the `openshift-virtualization` add-on owns the virtualisation stack, cannot be disabled and has no configuration options.

The examples in this tutorial create golden images in your own namespace and reference them with `sourceRef.namespace`. Every example in this tutorial uses `my-project`; substitute your own.

Reading from `openshift-virtualization-os-images` is fine and expected: `centos-stream9`, `rhel9` and the rest live there. Writing there causes the problem.

## Step 1: Build the base VM

Start from an official DataSource. List what your cluster ships:

```bash
oc get datasource -n openshift-virtualization-os-images
```

Create the VM you will customise. It uses an instance type and a preference rather than a hand-written domain. That means less to maintain, and no pinned machine type to freeze the guest chipset of every VM cloned from the image.

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: centos-stream9-golden-build
  namespace: my-project
  labels:
    app: golden-build
spec:
  # Manual, NOT Always -- see the warning under Step 3. With Always, the
  # `poweroff` that ends the seal is undone and the seal is lost.
  runStrategy: Manual
  instancetype:
    kind: VirtualMachineClusterInstancetype
    name: u1.medium
  preference:
    kind: VirtualMachineClusterPreference
    name: centos.stream9
  dataVolumeTemplates:
  - metadata:
      name: centos-stream9-golden-build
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
        devices:
          interfaces:
          - name: default
            masquerade: {}
      networks:
      - name: default
        pod: {}
      volumes:
      - dataVolume:
          name: centos-stream9-golden-build
        name: rootdisk
      - cloudInitNoCloud:
          userData: |
            #cloud-config
            user: centos
            ssh_authorized_keys:
            - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIYourPublicKey... you@workstation
            packages:
            - qemu-guest-agent
            runcmd:
            - systemctl enable --now qemu-guest-agent
        name: cloudinitdisk
```

```bash
oc apply -f centos-golden-build-vm.yaml
virtctl start centos-stream9-golden-build -n my-project     # runStrategy: Manual
oc get dv centos-stream9-golden-build -n my-project -w
oc get vm centos-stream9-golden-build -n my-project
```

About a minute after apply, the build VM and its DataVolume looked like this:

<!-- ev: build-vm-running -->

```
NAME                                                     AGE   STATUS    READY
virtualmachine.kubevirt.io/centos-stream9-golden-build   62s   Running   True

NAME                                                     PHASE       PROGRESS
datavolume.cdi.kubevirt.io/centos-stream9-golden-build   Succeeded   100.0%
```

The `domain.devices` section has no `disks:` list and the VM boots anyway. The `centos.stream9` preference supplies the disk bus and the boot order.

### Leave out `machine.type` and the password

The manifest omits two things on purpose.

`machine: type: pc-q35-rhel9.6.0` appears in a lot of older material. Leave it out and let the cluster choose. Omitting it does not leave the field empty: the KubeVirt webhook writes the cluster-wide default (`pc-q35-rhel9.6.0` here) into the stored object either way, so `oc get vm -o yaml` shows it populated. Pinning a `pc-q35-*` value does not block live migration, because every worker accepts the same `q35*`/`pc-q35*` globs. It freezes the guest-visible chipset at that version instead of following the cluster forward across upgrades, which is the reason to leave it out of a golden image every future VM inherits. The full reasoning is in [38 -- Install Windows Server VMs on ROVS with VirtIO and RDP](38-windows-vms.md#leave-the-machine-type-out-and-expect-to-see-it-anyway).

The cloud-init block sets an SSH key, not a password. A build-time password baked into a golden image ships to every VM cloned from it. Use a key, and remove it during sealing.

## Step 2: Customise the VM

Connect to the VM:

```bash
virtctl -n my-project ssh centos@vm/centos-stream9-golden-build
```

The bare `user@name` target form, such as `virtctl ssh centos@centos-stream9-golden-build`, is a hard error on OpenShift Virtualization 4.21:

<!-- ev: virtctl-ssh-target-form -->

```
$ virtctl -n my-project ssh centos@centos-stream9-golden-build
target must contain type and name separated by '/'
```

The documented form is `virtctl -n <namespace> ssh <user>@vm/<name>`, and Red Hat states: *"You must specify the resource type (`vmi/` or `vm/`) before the VM name"* ([OpenShift Virtualization 4.21, virtual machines](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/managing-vms)). See [40 -- Manage the lifecycle of a VM on ROVS with virtctl](40-vm-lifecycle.md) for the full set of connection commands.

What goes into a golden image is an organisational decision, not a technical one. The usual contents follow.

### Updates and a base package set

```bash
sudo dnf update -y
sudo dnf install -y \
  qemu-guest-agent vim curl wget net-tools bind-utils jq git python3
sudo dnf clean all
sudo rm -rf /var/cache/dnf/*
```

### Hardening

```bash
sudo sed -i 's/^#*PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config
sudo sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config

sudo systemctl enable --now firewalld
sudo firewall-cmd --set-default-zone=drop
sudo firewall-cmd --permanent --add-service=ssh
sudo firewall-cmd --reload

sudo tee /etc/sysctl.d/99-golden.conf >/dev/null <<'EOF'
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.conf.all.accept_source_route = 0
kernel.dmesg_restrict = 1
EOF
sudo sysctl --system

sudo systemctl enable auditd
```

### Organisation-specific configuration

```bash
# Internal CA
sudo cp /tmp/internal-ca.crt /etc/pki/ca-trust/source/anchors/
sudo update-ca-trust

# Time
sudo tee /etc/chrony.conf >/dev/null <<'EOF'
server ntp1.example.com iburst
server ntp2.example.com iburst
driftfile /var/lib/chrony/drift
makestep 1.0 3
rtcsync
EOF
sudo systemctl enable --now chronyd
```

### The guest agent

`qemu-guest-agent` is not optional. It is the equivalent of VMware Tools: without it there is no graceful shutdown, no IP address reporting in the console, and no filesystem quiescing when you snapshot.

```bash
sudo systemctl enable --now qemu-guest-agent
```

Confirm from outside the VM that the cluster can see it:

```bash
oc get vmi centos-stream9-golden-build -n my-project \
  -o jsonpath='{.status.conditions[?(@.type=="AgentConnected")].status}{"\n"}'
```

## Step 3: Seal the image

Sealing strips machine-specific identity from the disk so clones do not collide. Without it, every VM from the image shares an SSH host key, a machine ID, and often a DHCP lease.

### Build the image with `runStrategy: Manual`

With `runStrategy: Always`, the seal is silently undone. On a VM with `runStrategy: Always`, a guest `poweroff` was reverted within seconds:

<!-- ev: runstrategy-always-undoes-seal -->

```
$ oc get vmi my-vm -o jsonpath='{.metadata.uid}'
00000021-0000-4000-8000-000000000021

$ virtctl -n my-project ssh centos@vm/my-vm -c 'sudo poweroff'

# 15 seconds later
$ oc get vm,vmi my-vm
my-vm   Running   True
$ oc get vmi my-vm -o jsonpath='{.metadata.uid}'
00000022-0000-4000-8000-000000000022      <-- a different VMI
```

`runStrategy: Always` means that the VM always runs. A guest `poweroff` deletes the VMI and the controller immediately creates a new one. That fresh boot regenerates the SSH host keys and the machine ID that were just deleted, which are the two things the seal exists to remove. The VM comes back up looking fine and the image is not sealed.

There are two ways out, and use both:

- Build the golden image with `runStrategy: Manual` (Step 1 does). Then a guest `poweroff` sticks.
- End the seal with `virtctl stop` from outside, not only `poweroff` from inside. `virtctl stop` sets `runStrategy: Halted` first, so it also worked on an `Always` VM:

    ```
    $ virtctl stop centos-stream9-golden-build -n my-project
    VM centos-stream9-golden-build was scheduled to stop
    $ oc get vm centos-stream9-golden-build -o jsonpath='{.status.printableStatus} {.spec.runStrategy}'
    Stopped Halted
    ```

Shut the VM down before you touch the disk. Sealing operates on the disk. Running a sealing tool against a live disk, or snapshotting one mid-write, corrupts it.

```bash
virtctl stop centos-stream9-golden-build -n my-project
oc get vmi -n my-project        # the VMI must be gone, not Terminating
```

### Option A: seal from inside the guest

Every command in Option A runs in the guest. It needs no privileged pod, and you can verify each step as you go.

Boot the VM one final time, log in, and run the seal:

```bash
virtctl start centos-stream9-golden-build -n my-project
virtctl -n my-project ssh centos@vm/centos-stream9-golden-build
```

```bash
# SSH host keys -- regenerated on first boot of each clone
sudo rm -f /etc/ssh/ssh_host_*

# Machine ID -- systemd regenerates an empty one on first boot.
# The /var/lib/dbus symlink is legacy: that directory does not exist on the
# CentOS Stream 9 cloud image, so create it or the `ln` fails. Harmless either way.
sudo truncate -s 0 /etc/machine-id
sudo rm -f /var/lib/dbus/machine-id
sudo mkdir -p /var/lib/dbus
sudo ln -s /etc/machine-id /var/lib/dbus/machine-id

# Persistent network naming and any leases
sudo rm -f /etc/udev/rules.d/70-persistent-net.rules
sudo rm -f /var/lib/NetworkManager/*.lease
sudo rm -f /var/lib/dhclient/*.lease

# Build credentials -- remove the key you used to get in
sudo rm -f /home/centos/.ssh/authorized_keys
sudo rm -f /root/.ssh/authorized_keys

# History and logs
sudo truncate -s 0 /root/.bash_history
sudo truncate -s 0 /home/centos/.bash_history
sudo find /tmp /var/tmp -mindepth 1 -delete
sudo journalctl --rotate
sudo journalctl --vacuum-time=1s

# Reset cloud-init so it runs again on every clone -- do this LAST
sudo cloud-init clean --logs --seed

# Power off. Do not reboot.
sudo poweroff
```

Run that whole block in one SSH session. `rm /home/centos/.ssh/authorized_keys` removes the key you logged in with, so a second `virtctl ssh` to run the `poweroff` was refused with `Permission denied (publickey)`.

`cloud-init clean` goes last because it removes the state that lets cloud-init run again. Anything you do after it risks being captured as first-boot state in the image. Use `poweroff`, not `reboot`: a reboot regenerates exactly the identity you just removed. On a `runStrategy: Always` VM, `poweroff` behaves like a reboot, as [Build the image with `runStrategy: Manual`](#build-the-image-with-runstrategy-manual) shows.

```bash
oc get vmi -n my-project        # confirm the VMI is gone

# Works regardless of runStrategy
virtctl stop centos-stream9-golden-build -n my-project
```

`cloud-init clean` resets cloud-init's run state, so on the next boot of each clone it processes `userData` again. That is how a clone picks up its own hostname, its own SSH keys, and its own configuration. Combined with the removals in the seal script, the disk carries no identity of its own.

Sealing is what you do before **Convert to Template** in vCenter. For Linux that is running `sys-unconfig` or the equivalent so clones do not fight over identity. VMware then makes the VM a template in place; here you clone the disk and publish a DataSource, which is the next step. This is an approximate mapping for orientation, not an IBM statement.

## Step 4: Publish it as a DataSource

The sealed PVC is still the build VM's disk. Clone it into a stable, named image, then point a DataSource at that.

### Clone the sealed disk

```yaml
apiVersion: cdi.kubevirt.io/v1beta1
kind: DataVolume
metadata:
  name: centos-stream9-custom-v1
  namespace: my-project
  annotations:
    cdi.kubevirt.io/storage.bind.immediate.requested: "true"
spec:
  source:
    pvc:
      name: centos-stream9-golden-build
      namespace: my-project
  storage:
    storageClassName: ocs-storagecluster-ceph-rbd-virtualization
    accessModes:
    - ReadWriteMany
    volumeMode: Block
    resources:
      requests:
        storage: 30Gi
```

```bash
oc apply -f centos-custom-golden-dv.yaml
oc get dv centos-stream9-custom-v1 -n my-project -w
```

The `bind.immediate.requested` annotation makes CDI provision the PVC straight away rather than waiting for a consumer, which is what you want for an image nothing is booting yet.

### Create the DataSource

```yaml
apiVersion: cdi.kubevirt.io/v1beta1
kind: DataSource
metadata:
  name: centos-stream9-custom
  namespace: my-project
spec:
  source:
    pvc:
      name: centos-stream9-custom-v1
      namespace: my-project
```

```bash
oc apply -f centos-custom-datasource.yaml

oc get datasource centos-stream9-custom -n my-project \
  -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}{"\n"}'
```

`True` means the backing PVC exists and the DataSource is usable. `False` with `PVC not found` means the clone has not finished, or you named the wrong PVC.

Across the whole of Step 4, the 30 Gi clone reached `Succeeded 100.0%` in about 40 seconds (a CSI snapshot clone, not a byte copy), and the DataSource reported `True` within seconds of being applied:

<!-- ev: step4-clone -->

```
$ oc get dv,pvc -n my-project
datavolume.cdi.kubevirt.io/centos-stream9-custom-v1   Succeeded   100.0%   41s
persistentvolumeclaim/centos-stream9-custom-v1        Bound       30Gi     RWX   ocs-storagecluster-ceph-rbd-virtualization

$ oc get datasource centos-stream9-custom -n my-project \
    -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}'
True
```

Once the build VM is no longer needed, delete it. The image is independent of it now:

```bash
oc delete vm centos-stream9-golden-build -n my-project
```

## Step 5: Keep it current with a DataImportCron

A DataImportCron re-imports an image from a container registry on a schedule and repoints its DataSource at each new version. This is a subscribed Content Library with automatic synchronisation.

```yaml
apiVersion: cdi.kubevirt.io/v1beta1
kind: DataImportCron
metadata:
  name: centos-stream9-custom-cron
  namespace: my-project
spec:
  managedDataSource: centos-stream9-custom   # the DataSource it keeps updated
  schedule: "0 3 * * *"                      # 03:00 UTC daily
  garbageCollect: Outdated
  importsToKeep: 3
  template:
    spec:
      source:
        registry:
          url: "docker://quay.io/your-org/centos-stream9-custom:latest"
          # Leave pullMethod at its default `pod`. Red Hat: "Use the default `pod`
          # pullMethod and not `node` pullMethod, which is based on the node docker
          # cache." `node` also contradicts the pull secret below -- it exists for the
          # case where the CDI importer cannot authenticate at all.
          secretRef: quay-pull-secret        # optional pull secret
      storage:
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
        accessModes:
        - ReadWriteMany
        volumeMode: Block
        resources:
          requests:
            storage: 30Gi
```

```bash
oc apply -f centos-custom-cron.yaml
oc get dataimportcron centos-stream9-custom-cron -n my-project
oc describe dataimportcron centos-stream9-custom-cron -n my-project
```

### A DataImportCron cannot import from an HTTP URL

You will see examples using `source: http: url: https://cloud.centos.org/.../CentOS-Stream-GenericCloud-9-latest.x86_64.qcow2`. The DataVolume schema does list `http` as a source type, so the manifest looks valid. CDI's `dataimportcron-validate` admission webhook rejects it. On 4.21, `oc create --dry-run=server` returned:

```
admission webhook "dataimportcron-validate.cdi.kubevirt.io" denied the request: Missing source
```

The two cases side by side:

<!-- ev: dataimportcron-http -->

```
# http source
$ oc create -f http-cron.yaml --dry-run=server
Error from server: admission webhook "dataimportcron-validate.cdi.kubevirt.io"
denied the request:  Missing source

# identical manifest with a registry source
$ oc create -f registry-cron.yaml --dry-run=server
dataimportcron.cdi.kubevirt.io/reg-cron created (server dry run)
```

A DataImportCron takes a `registry` source (and a `pvc` source, which also passes validation). For an image published over HTTP you have two options:

- A one-off DataVolume with an `http` source, re-applied when you want a refresh. This is valid and imports correctly.
- Republish the image into a registry as an OCI artifact and point a DataImportCron at that. Scheduled updates need this route.

The one-off HTTP DataVolume, which does validate:

```yaml
apiVersion: cdi.kubevirt.io/v1beta1
kind: DataVolume
metadata:
  name: centos-stream9-upstream-v1
  namespace: my-project
  annotations:
    cdi.kubevirt.io/storage.bind.immediate.requested: "true"
spec:
  source:
    http:
      url: "https://cloud.centos.org/centos/9-stream/x86_64/images/CentOS-Stream-GenericCloud-9-latest.x86_64.qcow2"
  storage:
    storageClassName: ocs-storagecluster-ceph-rbd-virtualization
    accessModes:
    - ReadWriteMany
    volumeMode: Block
    resources:
      requests:
        storage: 15Gi
```

### What happens when the cron fires

1. CDI creates a DataVolume with a content-hashed name.
2. It imports the image into a new PVC, then -- on this storage class -- takes a VolumeSnapshot of it, because the StorageProfile's `dataImportCronSourceFormat` is `snapshot`.
3. On success it repoints the `managedDataSource` at the new object.
4. It garbage-collects superseded versions according to `garbageCollect` and `importsToKeep`.

Because the format is `snapshot`, listing PVCs shows almost nothing. List the snapshots instead:

```bash
# What the cron actually produces on ROVS
oc get volumesnapshot -n my-project

# Where the DataSource is currently pointing
oc get datasource centos-stream9-custom -n my-project -o jsonpath='{.spec.source}{"\n"}'
```

On a first apply the cron does not wait for its schedule: it imported at once, and the DataSource was `Ready` and pointing at a new VolumeSnapshot about a minute later.
<!-- ev: dataimportcron-run -->

Running VMs keep their own clones and are untouched by an update. Only VMs created afterwards get the new image.

Every import writes a full copy of the disk into ODF before it is snapshotted, so an hourly schedule on a 30 Gi image writes 30 Gi into ODF every hour.

A DataImportCron is a Content Library subscription with Automatic Synchronisation enabled. The library pulls the newest item version on a schedule; VMs deployed afterwards get it; existing VMs do not change. This is an approximate mapping for orientation, not an IBM statement.

## Step 6: Deploy VMs from your golden image

Point `sourceRef` at your DataSource, in your namespace:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: app-server-01
  namespace: my-project
spec:
  runStrategy: Always
  instancetype:
    kind: VirtualMachineClusterInstancetype
    name: u1.medium
  preference:
    kind: VirtualMachineClusterPreference
    name: centos.stream9
  dataVolumeTemplates:
  - metadata:
      name: app-server-01
    spec:
      sourceRef:
        kind: DataSource
        name: centos-stream9-custom
        namespace: my-project          # your namespace, not the managed one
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
        devices:
          interfaces:
          - name: default
            masquerade: {}
      networks:
      - name: default
        pod: {}
      volumes:
      - dataVolume:
          name: app-server-01
        name: rootdisk
      - cloudInitNoCloud:
          userData: |
            #cloud-config
            hostname: app-server-01
            user: centos
            ssh_authorized_keys:
            - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIYourPublicKey... you@workstation
        name: cloudinitdisk
```

```bash
oc apply -f app-server-01.yaml
oc get dv app-server-01 -n my-project -w
```

The VM came up in about 90 seconds. Inside it, the check that the seal worked returned a new machine ID (the build VM's was truncated to empty), a regenerated SSH host key named for the clone rather than the build VM, and the hostname from this VM's own cloud-init:

<!-- ev: seal-verified -->

```
$ virtctl -n my-project ssh centos@vm/app-server-01 -i ~/.ssh/id_ed25519 \
    -c 'hostname; cat /etc/machine-id; ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub'
app-server-01
aee961a664154b859abb5f36c3fcf49c
256 SHA256:FbhlvgnyiIGOR21ri6VVyA0gxnmyFvor+V0b4o5LC+o root@app-server-01 (ED25519)
```

If the machine ID or the host key matched the build VM, the seal did not take. Check `runStrategy` first (Step 3).

`sourceRef.namespace` is what makes the "keep images in your own namespace" rule practical. Teams in other namespaces reference your image by name and namespace, exactly as they reference `centos-stream9` in the managed one. What they need is permission, which is the next step.

## Step 7: Grant access to images in another namespace

Cloning a golden image from another namespace needs two permissions, and people usually only think of the first:

1. Read the DataSource in the image namespace.
2. Create `datavolumes/source` in the image namespace. This is CDI's clone-authorisation subresource. Without it, CDI's admission webhook refuses the DataVolume, even when the first permission is held:

    ```
    admission webhook "datavolume-mutate.cdi.kubevirt.io" denied the request:  User system:serviceaccount:team-a:default has insufficient permissions in clone source namespace my-project
    ```

The subject also needs to create DataVolumes in its own namespace, for example through the `edit` role there.

OpenShift ships a ClusterRole for the second one:

```bash
oc get clusterrole cdi.kubevirt.io:clone-sourcer -o yaml
```

That ClusterRole exists and contains exactly one rule:

<!-- ev: clone-sourcer-role -->

```
rules:
- apiGroups: [cdi.kubevirt.io]
  resources: [datavolumes/source]
  verbs: [create]
```

Grant both with a single `Role` in the image namespace, bound to whoever is entitled to the image:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: use-custom-golden-images
  namespace: my-project           # the namespace the IMAGE lives in
rules:
- apiGroups: ["cdi.kubevirt.io"]
  resources: ["datasources"]
  resourceNames: ["centos-stream9-custom"]
  verbs: ["get", "list", "watch"]
- apiGroups: ["cdi.kubevirt.io"]
  resources: ["datavolumes/source"]
  verbs: ["create"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: team-a-use-custom-golden-images
  namespace: my-project
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: use-custom-golden-images
subjects:
- kind: ServiceAccount
  name: default
  namespace: team-a
```

With this `Role` and `RoleBinding` in place, a DataVolume in `team-a` with `sourceRef` pointing at the DataSource in the image namespace was created and reached `Succeeded`.
<!-- ev: cross-namespace-clone-run -->

### A `namespace:` key in a ClusterRole rule does nothing

A pattern that circulates widely is a `ClusterRole` that tries to scope itself with a `namespace` field on the rule:

```yaml
kind: ClusterRole
rules:
- apiGroups: ["cdi.kubevirt.io"]
  resources: ["datasources"]
  resourceNames: ["centos-stream9-custom"]
  verbs: ["get", "list"]
  namespace: my-project        # <-- does not exist
```

`PolicyRule` has no `namespace` field. The API server prunes it and applies the rule anyway. `oc create --dry-run=server -o jsonpath='{.rules}'` returned:

<!-- ev: clusterrole-namespace-pruned -->

```
[{"apiGroups":["cdi.kubevirt.io"],"resourceNames":["centos-stream9-custom"],
  "resources":["datasources"],"verbs":["get","list"]}]
```

The `namespace` line is gone and the rule is intact.

This is worse than an error. The manifest applies, `oc get clusterrole` looks plausible, and the grant you believed was scoped to one namespace now reads that DataSource name in every namespace on the cluster, including namespaces where a different team's image happens to share the name.

Scoping to a namespace is what a `Role` is for. Use a `Role` in the image namespace. Reserve `ClusterRole` for grants that are cluster-wide, and bind them with a `RoleBinding` if you want to scope them.

Check a specific subject's access rather than assuming:

```bash
oc auth can-i create datavolumes/source \
  --as=system:serviceaccount:team-a:default -n my-project
```

See [51 -- Control VM access and tenant isolation on ROVS with RBAC](51-rbac-and-multitenancy.md) for how this fits a wider tenancy model.

## Storage choices for golden images

### Access mode

Table: Access modes for a golden image on `ocs-storagecluster-ceph-rbd-virtualization`

| Access mode | Effect | Use it? |
|---|---|---|
| `ReadWriteMany` (RWX) | Multiple nodes can attach. CDI uses CSI snapshot cloning, which is near-instant and does not copy data over the network. | Yes. This is the default claim property set for `ocs-storagecluster-ceph-rbd-virtualization` and what VMs cloned from it need in order to live migrate. |
| `ReadWriteOnce` (RWO) | One node at a time. Cloning falls back to a host-assisted copy pod. | No. Slow to clone, and a VM on an RWO disk cannot live migrate at all. |

Confirm what your cluster will do:

```bash
oc get storageprofile ocs-storagecluster-ceph-rbd-virtualization -o yaml
```

`claimPropertySets[0]` is the default CDI applies when you omit `accessModes` and `volumeMode`; on a ROVS cluster it is `ReadWriteMany` + `Block`.

### ReadOnlyMany cannot be provisioned

`ReadOnlyMany` looks suited to an image that nothing writes to, but on ODF RBD the PVC did not provision at all. It sat `Pending` and the CSI driver refused it:

<!-- ev: rox-pending -->

```
$ oc get pvc rox-golden -n my-project
NAME         STATUS    STORAGECLASS
rox-golden   Pending   ocs-storagecluster-ceph-rbd-virtualization

$ oc describe pvc rox-golden -n my-project
Warning  ProvisioningFailed  ...  failed to provision volume with StorageClass
"ocs-storagecluster-ceph-rbd-virtualization": rpc error: code = InvalidArgument
desc = readOnly accessMode is supported only with content source
```

"Content source" means a PVC restored from a snapshot or clone, a read-only copy, which is not what a golden image is. The failure is quiet in the sense that a `Pending` PVC gives you nothing until you `describe` it.

ROX is not needed for immutability. CDI never writes to the source: it snapshots or copies it into a new per-VM PVC. The golden disk is already effectively read-only in practice. Use `ReadWriteMany` and protect it with RBAC, not with an access mode.

### Size

A golden PVC must be at least the virtual size of the image it holds. A VM cloning from it may request a larger disk, and the clone is expanded automatically, but never a smaller one. Size the golden image at the smallest disk any VM will ever want.

```bash
oc get pvc centos-stream9-custom-v1 -n my-project \
  -o jsonpath='{.status.capacity.storage}{"\n"}'
```

### Garbage collection

`garbageCollect: Outdated` removes versions the DataSource no longer points at; `importsToKeep` decides how many it retains for rollback. Check what has accumulated. On this storage class that means snapshots, not PVCs:

```bash
oc get volumesnapshot -n my-project
```

## Versioning

A mutable `latest` tag changes what the cron imports without any change on your side. A dated tag pins it:

```yaml
spec:
  template:
    spec:
      source:
        registry:
          url: "docker://quay.io/your-org/centos-stream9-custom:2026-09-01"
```

And publish a versioned DataSource beside the tracking one:

```bash
cat <<'EOF' | oc apply -f -
apiVersion: cdi.kubevirt.io/v1beta1
kind: DataSource
metadata:
  name: centos-stream9-custom-2026-09-01
  namespace: my-project
spec:
  source:
    pvc:
      name: centos-stream9-custom-v20260901
      namespace: my-project
EOF
```

VMs referencing `centos-stream9-custom-2026-09-01` are pinned to that build. VMs referencing `centos-stream9-custom` follow the latest.

This is the discipline of keeping dated template versions in a Content Library rather than overwriting one template in place, with the advantage that the DataSource is a declarative object you can hold in Git. This is an approximate mapping for orientation, not an IBM statement.

## Troubleshooting

### DataSource is not Ready

```bash
oc describe datasource centos-stream9-custom -n my-project
```

Table: Causes and fixes when a DataSource is not Ready

| Symptom | Cause | Fix |
|---|---|---|
| `PVC not found` | The backing PVC or snapshot does not exist, or the name is wrong | Check `spec.source`; re-run the clone or the upload |
| DataVolume `Failed` | Import error -- bad URL, missing pull secret, out of space | `oc describe dv <name>`, then the importer pod's logs |
| `ImportInProgress` for a long time | Large image or slow source | Find the importer pod for that DataVolume and read its log: `oc get pods -n my-project \| grep importer`, then `oc logs -n my-project importer-centos-stream9-custom-v1` |
| Ready, but VMs still clone the old disk | The DataSource was repointed after the VM was created | Expected. Existing VMs keep their own clone; recreate the VM to pick up the new image |

### DataImportCron is not firing

```bash
oc describe dataimportcron centos-stream9-custom-cron -n my-project
oc get cronjob -n my-project
oc get job -n my-project
```

If the `DataImportCron` was rejected outright, re-read the error. An `http` source is the usual reason (see Step 5).

### Cloning is slow

```bash
oc describe dv app-server-01 -n my-project | grep -i clone
```

CSI snapshot cloning is near-instant. If you are seeing a host-assisted copy instead, the usual causes are a source on a different storage class, an access mode that does not permit smart cloning, or a source in a namespace where you lack `datavolumes/source`. Confirm the strategy the class advertises:

```bash
oc get storageprofile ocs-storagecluster-ceph-rbd-virtualization \
  -o jsonpath='{.status.cloneStrategy}{"\n"}'    # csi-clone on ROVS
```

### Nothing appears in the image namespace

If your DataSources or DataImportCrons vanish, check where you created them. Anything in `openshift-virtualization-os-images` is subject to reconciliation by the add-on and can be removed without notice. Move it to your own namespace.

## Where these come from

- [Red Hat: configuring a storage class for boot source images](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/storage)
- [OpenShift Virtualization 4.21, virtual machines](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/managing-vms)

## Next steps

- [34 -- Create VM templates and instance types on ROVS](34-vm-templates-and-instancetypes.md): wrap your DataSource in a template with an instance type and preference.
- [38 -- Install Windows Server VMs on ROVS with VirtIO and RDP](38-windows-vms.md): build a sysprepped Windows golden image through the same pipeline; the sealing step is `sysprep /generalize /oobe /shutdown` inside the guest. Red Hat's command adds `/mode:vm`; see [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md).
- [37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md): turn a disk migrated from vSphere into a golden DataSource.
- [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md): why the storage class, access mode and volume mode are the choices they are.
- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md): snapshot a golden image before letting a DataImportCron replace it.
