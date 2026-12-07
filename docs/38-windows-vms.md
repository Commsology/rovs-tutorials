# Install Windows Server VMs on ROVS with VirtIO and RDP
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-14 -->
<!-- style: v1 danger=2 reason="an emulated TPM left non-persistent loses BitLocker keys on every restart, and a committed unattend file publishes a working Administrator password" -->

Build a Windows Server 2022 VM on ROVS from an ISO or with the Tekton pipeline, with VirtIO drivers, a persistent TPM, RDP access and sysprep first boot.

## Before you begin

- A logged-in `oc` session on the cluster, as set up in [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).
- `virtctl` installed, from the same page.
- A project (namespace) to hold the VM.

## Terms used in this tutorial

- **ROVS** (Red Hat OpenShift Virtualization Service on IBM Cloud): the managed service this tutorial runs on.
- **OVE** (OpenShift Virtualization Engine): the licence ROVS is under. It covers the platform that runs your VMs and nothing inside them.
- **VirtIO**: the paravirtual bus on which KubeVirt presents storage and network devices to a VM.
- **virtio-win**: the driver ISO for Windows guests. Red Hat distributes it as a container image, and OpenShift Virtualization ships it with the operator.
- **RDP** (Remote Desktop Protocol): the remote access protocol Windows uses in place of SSH.
- **TPM** (Trusted Platform Module): a device Windows uses for features such as BitLocker. KubeVirt emulates one.
- **SMM** (System Management Mode): a VM feature that Secure Boot requires.
- **Answer file**: the `unattend.xml` file that automates Windows setup. The `sysprep` volume type attaches it to a VM as a CD-ROM.
- **Preference**: a cluster resource, such as `windows.2k22`, that sets device defaults for a VM: preferred disk bus, interface model, TPM and firmware.
- **DataSource**: a pointer to the golden image PVC or snapshot that new VMs start from.
- **Guest agent**: `qemu-guest-agent`, which provides graceful shutdown, IP reporting and filesystem quiescing for snapshots.

## What this tutorial covers

Windows needs three things Linux does not: VirtIO paravirtual drivers supplied during installation, a firmware and TPM configuration that satisfies Windows Server 2022's requirements, and RDP rather than SSH for remote access. This tutorial covers all three. It then shows how to automate first boot with sysprep and how to skip most of the manual work with the built-in `windows.2k22` preference.

The flow is familiar to a VMware administrator: boot from ISO, install the OS, install paravirtual drivers, enable remote access. This comparison is an approximate mapping for orientation, not an IBM statement. The one difference that matters is timing. VMware bundles its paravirtual drivers into VMware Tools, which you install after the OS is up. KubeVirt needs the VirtIO **storage** driver loaded *during* setup, because without it the Windows installer cannot see the disk it is meant to install onto.

## Windows licences on ROVS

ROVS is licensed under OVE, which covers the platform that runs your VMs and nothing inside them. IBM states that you supply all guest operating system licences, including Windows ([ROVS limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations)). Nothing in the ROVS subscription, the OVE entitlement, or the bare metal worker charge includes a Windows Server licence, a CAL, or a Windows 11 licence. The same applies to RHEL guests: the OVE entitlement does not include RHEL guest subscriptions.

Two consequences follow:

- **Licence for the hosts, not the VMs.** Windows Server Datacenter is licensed per physical core on every host a VM can run on. Live migration means a VM can land on *any* worker in its zone, so your licensable footprint is the whole zone's worker pool, exactly as it is for an ESXi cluster. Ask Microsoft licensing before you assume otherwise.
- **Bring-your-own-licence is a Microsoft question, not an IBM one.** ROVS runs on IBM-owned bare metal in IBM's account. Whether your existing agreement permits Windows Server on a shared-tenancy provider's hardware is between you and Microsoft. Settle it before you build the estate, not after.

## Two routes to a Windows boot source

There are two ways to get from a blank disk to a bootable Windows image. Route A is the `windows-efi-installer` Tekton pipeline, which Red Hat ships. It does the install unattended and hands back a `DataVolume` and `DataSource` directly. Route B is the manual walkthrough in Steps 1 to 9, which installs onto a VM you build and watch. Which one you can use depends on your entitlement, not your preference.

## Route A: the Tekton pipeline

`windows-efi-installer`, from Red Hat's `kubevirt-tekton-tasks` project, takes a Windows ISO URL and an `autounattend.xml` ConfigMap and produces a golden-image `DataSource` with no VM left running afterward. It is the automated, repeatable route.
<!-- ev: tekton-route-description -->

Using Pipelines here rests on an unconfirmed entitlement assumption. See [Pipelines entitlement under OVE](#pipelines-entitlement-under-ove).

The pipeline was run end to end in a scratch namespace, with a Windows Server 2022 evaluation ISO from Microsoft (180-day term, not a purchased licence). It took 11 minutes 28 seconds and produced a `win2022-task2` DataSource. The pipeline delivered its answer file by `sysprep: {configMap: {name: ...}}` on a `cdrom: {bus: sata}`, and that delivery worked end to end.
<!-- ev: tekton-run-summary -->

OpenShift Virtualization 4.21 does not deploy this pipeline into `openshift-virtualization-os-images`, and installing OpenShift Pipelines does not add it. Take it from the `kubevirt-tekton-tasks` release and apply it in your own namespace. The pipeline fetches its tasks from Artifact Hub when it runs, so the cluster needs outbound HTTPS:

```bash
curl -fsSLO https://raw.githubusercontent.com/kubevirt/kubevirt-tekton-tasks/v0.26.0/release/pipelines/windows-efi-installer/windows-efi-installer.yaml
oc apply -n my-project -f windows-efi-installer.yaml
```
<!-- ev: pipeline-from-release -->

```yaml
apiVersion: tekton.dev/v1
kind: PipelineRun
metadata:
  name: windows-efi-installer-run
  namespace: my-project
spec:
  pipelineRef:
    name: windows-efi-installer
  timeout: 3h0m0s
  params:
  - name: winImageDownloadURL
    value: "https://go.microsoft.com/fwlink/p/?LinkID=2195280&clcid=0x409&culture=en-us&country=US"
  - name: acceptEula
    value: "true"
  - name: autounattendConfigMapName
    value: "windows2k22-autounattend"   # per Red Hat's own ConfigMap set: windows11-autounattend, windows10-efi-autounattend or windows2k25-autounattend for other guests -- only windows2k22-autounattend was run in this chapter's evidence
  - name: instanceTypeName
    value: "u1.large"
  - name: preferenceName
    value: "windows.2k22.virtio"
  - name: baseDvName
    value: "win2022-golden"
  - name: isoDVName
    value: "win2022-golden-iso"
  - name: useBiosMode
    value: "false"
```

`winImageDownloadURL` is fetched **by a task pod inside the cluster**, not from your workstation, so you do not need the ISO locally for this route at all. `acceptEula: "true"` is your acceptance of the Microsoft EULA for each VM this builds, not a formality. Once `wait-for-vmi-status` sees `status.phase == Succeeded`, the pipeline's `create-datasource-root-disk` task creates a `DataSource` pointing at the resulting `DataVolume`. That is a golden image, ready for [39 -- Build a golden image on ROVS and publish it as a DataSource](39-golden-images-and-datasources.md) or for `sourceRef` in Step 9. Only then does the pipeline's `finally` block delete the temporary install VM and clean up the imported ISO and ConfigMaps.

The run took 11 minutes 28 seconds from `PipelineRun` creation to `Succeeded`. Roughly a third of that was the ISO import and answer-file injection, and the rest was the unattended install. The time varies with image size, node load, and how much the autounattend file's `post-install.ps1` step has to do. The ConfigMap used names `Windows Server 2022 SERVERDATACENTER` in its `/IMAGE/NAME`, which is the **Server Core** edition.
<!-- ev: tekton-duration -->

## Pipelines entitlement under OVE

Running Pipelines on ROVS rests on an assumption that IBM and Red Hat have not confirmed.

ROVS is licensed under OVE, and [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md) reproduces IBM's own OVE-versus-OCP comparison table in full. Read that table rather than take this paragraph's word for it. The relevant line is unambiguous: "CI/CD Pipelines" is listed under "Not entitled under OVE at all". It is named explicitly as outside the entitlement.

OpenShift Pipelines was nonetheless installed and running on a ROVS cluster, because OperatorHub does not enforce entitlement.

This series proceeds on the basis that using Pipelines here is covered. That means using it to build a VM boot source, not as a general CI/CD platform, by analogy with the "VMs only" carve-out IBM grants for GitOps. This is not a published Red Hat or IBM statement, and IBM's table, read literally, says the opposite. Whether Pipelines is entitled is open. **If your entitlement position differs, or you would rather not rely on an unconfirmed reading, use Route B**, which stays inside OVE with no assumption required.

## Route B: the manual walkthrough

Steps 1 to 9 use only `virtctl`, CDI `DataVolume`s and KubeVirt `VirtualMachine` objects, with no Pipelines and no assumption. It is more hands-on and, on a fresh install, takes longer. Use it if your entitlement position does not let you accept Route A's reading, or if you want to watch each step rather than trust an unattend file you did not write.

The pipeline stages the Windows ISO as `volumeMode: Filesystem`, not `Block`.
<!-- ev: manual-route-not-run -->

## What a Windows VM needs

### VirtIO drivers

KubeVirt presents storage and network devices on the **VirtIO** paravirtual bus. Windows does not ship VirtIO drivers inbox, so you supply them from the **virtio-win** driver ISO, which Red Hat distributes as a container image and OpenShift Virtualization ships with the operator.

| Driver | Device | Needed for |
|---|---|---|
| `vioscsi` / `viostor` | VirtIO SCSI / block storage | Required: without it the installer cannot see the boot disk |
| `NetKVM` | VirtIO network adapter | Without it the NIC stays on the slower emulated `e1000e` |
| `Balloon` | Memory balloon | Memory reclaim |
| `vioserial` | VirtIO serial port | Required for guest-agent communication |
| `viorng` | VirtIO RNG | Entropy for the guest |
| `qxldod` / `viogpudo` | Display | Optional: accelerated console graphics only |

Table: VirtIO drivers on the virtio-win ISO

VirtIO drivers are the counterpart of VMware Tools, and `qemu-guest-agent`, installed from the same CD, is the counterpart of the VMware Tools guest agent: graceful shutdown, IP reporting, and filesystem quiescing for snapshots all depend on it. This comparison is an approximate mapping for orientation, not an IBM statement.

### Firmware: UEFI and Secure Boot

Windows Server 2022 and Windows 11 expect UEFI firmware with Secure Boot. In KubeVirt that is:

```yaml
firmware:
  bootloader:
    efi:
      secureBoot: true
      persistent: true
features:
  smm: {}
```

`secureBoot: true` requires the `smm` (System Management Mode) feature, and the VM is rejected without it. `persistent: true` gives the VM its own EFI variable store, so boot entries and Secure Boot state survive a restart.

### TPM

Windows 11 requires a TPM 2.0 device. Windows Server 2022 needs one only for particular features: BitLocker, Credential Guard, and any Secured-core configuration. Microsoft lists TPM under *"required only for certain features"* ([Windows Server hardware requirements](https://learn.microsoft.com/en-us/windows-server/get-started/hardware-requirements)). The shipped `windows.2k22` preference enables it regardless, so give both a TPM. KubeVirt emulates one:

```yaml
tpm:
  persistent: true
```

!!! danger "`tpm: {}` on its own loses your BitLocker keys"
    `persistent` defaults to **false**. With `tpm: {}` the emulated TPM is recreated empty every time the VM restarts, so anything sealed to it is gone: **BitLocker recovery is required on every boot**, Credential Guard and Windows Hello state are lost, and any application that sealed a key to the TPM breaks.

    Always write `tpm: { persistent: true }`. The built-in `windows.2k22` preference sets it for you: on OpenShift Virtualization 4.21, its `devices.preferredTPM` was `{persistent: true}`.
    <!-- ev: tpm-preference -->

Red Hat states a limit for VMs with a vTPM: *"cloning a VM with a vTPM device attached to it or creating a new VM from its snapshot is not supported."* ([Red Hat: about VM snapshots, source](https://github.com/openshift/openshift-docs/blob/main/modules/virt-about-vm-snapshots.adoc)). This page clones a disk image into new VMs, not a VM with its vTPM attached.
<!-- ev: vtpm-clone-limit -->

## Machine type, live migration and storage class

### Leave the machine type out, and expect to see it anyway

Older examples write `machine: type: pc-q35-rhel9.6.0` into VM manifests. Leave it out. Omitting the field does not leave it unset: the KubeVirt mutating webhook fills it in with the cluster default, so the stored object carries a machine type either way:

```bash
# The manifest below omits machine.type entirely
oc create --dry-run=server -f windows-vm.yaml \
  -o jsonpath='{.spec.template.spec.domain.machine}{"\n"}'
# {"type":"pc-q35-rhel9.6.0"}
```

That default is **one cluster-wide setting**, not a per-worker property:

```bash
oc get kubevirt -n openshift-cnv kubevirt-kubevirt-hyperconverged \
  -o jsonpath='{.spec.configuration.architectureConfiguration.amd64}{"\n"}'
# {"emulatedMachines":["q35*","pc-q35*"],"machineType":"pc-q35-rhel9.6.0",...}
```

Every worker in the cluster therefore advertises the same `emulatedMachines` globs, so **pinning a `pc-q35-*` value does not by itself block live migration between workers.** A VM pinned to `pc-q35-rhel9.2.0` is admitted and migrates. What is rejected, at admission, is a value outside the glob:

```
spec.template.spec.domain.machine.type is not supported: pc-i440fx-rhel7.6.0
  (allowed values: [q35* pc-q35*])
```

The reason to omit the field is therefore not migration. A pinned value **freezes the guest-visible chipset at the version you wrote**, while an omitted one follows the cluster default forward across OpenShift Virtualization upgrades. Omit it unless you need to hold a guest on an older machine model. The built-in preferences, `windows.2k22` included, set none.

### Live migration and the storage class

IBM documents live migration on ROVS as working **within a zone only** ([ROVS limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations)); moving a VM to another zone requires a shutdown. For migration to be available at all, every VM disk must be `ReadWriteMany` with `volumeMode: Block`.

Pinning a machine type does not block live migration, as [Leave the machine type out](#leave-the-machine-type-out-and-expect-to-see-it-anyway) shows. If live migration fails on ROVS, look at the **access mode** first: a VM on a `ReadWriteOnce` PVC cannot live migrate, on any class, because the volume cannot mount on the destination while it is still attached to the source.

The storage **class name** is a separate problem, and not a migration one. Put every VM disk on **`ocs-storagecluster-ceph-rbd-virtualization`**. Do not use the generic `ocs-storagecluster-ceph-rbd` class for VM disks: it sets no `mapOptions: krbd:rxbounce` and no `mounter: rbd`, and IBM has not validated it for virtual machine workloads. A VM on the generic class was live migrated, so the problem does not surface as a migration failure. The exposure is guest **data corruption** under Windows I/O patterns. Volumes on the generic class are not `ReadWriteOnce` either; they are provisioned `ReadWriteMany`/`Block` like any other, so access mode does not identify an affected VM. Audit by storage class name, or on the metric `kubevirt_ssp_vm_rbd_block_volume_without_rxbounce`. See [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class) and [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md).
<!-- ev: generic-class-migrates -->

## Step 1: Find the virtio-win container disk

Do not guess the image name. The operator publishes the exact image it supports in a ConfigMap in `openshift-cnv`:

```bash
oc get cm virtio-win -n openshift-cnv -o jsonpath='{.data.virtio-win-image}'
```

On a 4.21 ROVS cluster this returns a digest-pinned reference to `registry.redhat.io/container-native-virtualization/virtio-win-rhel9`:

```
registry.redhat.io/container-native-virtualization/virtio-win-rhel9@sha256:b6dbbbec...
```

The image is `virtio-win-rhel9`, not `virtio-win`. Older tutorials use `registry.redhat.io/container-native-virtualization/virtio-win:latest`. On 4.21 the supported image carries the `-rhel9` suffix. Read it from the ConfigMap rather than typing it. The ConfigMap value is a digest, so it also pins you to the exact driver build the operator was tested with.

The same ConfigMap gives you a URL to download the ISO directly, which is useful when you want to install drivers into an already-running VM without attaching a CD:

```bash
oc get cm virtio-win -n openshift-cnv -o jsonpath='{.data.virtio-win-image-download-url}'
```

If your cluster cannot reach `registry.redhat.io`, mirror the image first:

```bash
oc image mirror \
  registry.redhat.io/container-native-virtualization/virtio-win-rhel9@sha256:<digest> \
  your-registry.example.com/cnv/virtio-win-rhel9:4.21
```

## Step 2: Upload the Windows ISO

Windows installation media is yours to supply. Upload it into a PVC in your own namespace with `virtctl image-upload`:

```bash
virtctl image-upload pvc win2022-iso \
  --namespace my-project \
  --size 8Gi \
  --image-path /path/to/WinServer2022.iso \
  --storage-class ocs-storagecluster-ceph-rbd-virtualization \
  --access-mode ReadWriteMany \
  --volume-mode block \
  --uploadproxy-url https://$(oc get route cdi-uploadproxy -n openshift-cnv -o jsonpath='{.spec.host}')
```

Watch it bind and fill:

```bash
oc get pvc win2022-iso -n my-project -w
```

The Windows Server 2022 evaluation ISO is around 5 GB; allow 8 Gi. Run from a pod inside the cluster, the upload of a 5.0 GB evaluation ISO took 40 seconds, and the PVC bound as `ReadWriteMany` in block mode.
<!-- ev: route-b-run -->

### Why the ISO PVC is ReadWriteMany and Block

The ISO PVC is attached to the VM while Windows installs, so its access mode constrains the VM just as the boot disk does. A `ReadWriteOnce` ISO PVC pins the VM to one node for as long as it is attached.

`ReadWriteMany` + `Block` is the **default claim property set** CDI uses for `ocs-storagecluster-ceph-rbd-virtualization`. You can confirm it on your own cluster with `oc get storageprofile ocs-storagecluster-ceph-rbd-virtualization -o yaml`. If you omit the `--access-mode` and `--volume-mode` flags entirely, `virtctl` takes those defaults from the StorageProfile.

`--volume-mode` is lowercase-only. `virtctl` accepts `block` and `filesystem`, and rejects the Kubernetes-style `Block` before the upload starts: `Invalid volume mode 'Block'. Valid values are 'block' and 'filesystem'.` This is the CLI flag only: `volumeMode: Block` in a manifest is the capitalised Kubernetes enum and is correct as written. `--access-mode` is the opposite: it takes the Kubernetes spelling, `ReadWriteMany`.

### A Windows ISO as a CD-ROM from a Block-mode PVC

A Windows Server 2022 evaluation ISO in a `ReadWriteMany` + `Block` volume, attached to the VM as a `sata` CD-ROM, boots: the firmware shows "Press any key to boot from CD or DVD" and Windows Setup starts from it. The volume was filled by a CDI import from Microsoft's download address rather than by `virtctl image-upload`, so the volume is the same kind as the one this step creates.
<!-- ev: block-mode-iso-boot -->

## Step 3: Create the install VM

This VM boots the ISO first, offers the virtio-win drivers second, and installs to a blank 60 Gi disk. Save it as `windows-install-vm.yaml`:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: win2022-install
  namespace: my-project
  labels:
    app: win2022-install
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: win2022-boot
    spec:
      source:
        blank: {}
      storage:
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
        accessModes:
        - ReadWriteMany
        volumeMode: Block
        resources:
          requests:
            storage: 60Gi
  template:
    spec:
      domain:
        cpu:
          cores: 4
          sockets: 1
          threads: 1
        clock:
          timer:
            hpet:
              present: false
            hyperv: {}
            pit:
              tickPolicy: delay
            rtc:
              tickPolicy: catchup
          utc: {}
        firmware:
          bootloader:
            efi:
              secureBoot: true
              persistent: true
        devices:
          disks:
          - disk:
              bus: sata          # VirtIO is not available until drivers are loaded
            name: win2022-boot
            bootOrder: 3
          - cdrom:
              bus: sata
            name: win2022-iso    # Windows installer
            bootOrder: 1
          - cdrom:
              bus: sata
            name: virtio-win     # driver ISO
            bootOrder: 2
          interfaces:
          - name: default
            masquerade: {}
            model: e1000e        # inbox Windows driver; swap for virtio after install
          inputs:
          - type: tablet
            bus: usb
            name: tablet
          tpm:
            persistent: true
          rng: {}
        features:
          acpi: {}
          apic: {}
          smm: {}                # required by secureBoot
          hyperv:
            frequencies: {}
            ipi: {}
            reenlightenment: {}
            relaxed: {}
            reset: {}
            runtime: {}
            spinlocks:
              spinlocks: 8191
            synic: {}
            synictimer:
              direct: {}
            tlbflush: {}
            vapic: {}
            vpindex: {}
        memory:
          guest: 8Gi
      networks:
      - name: default
        pod: {}
      volumes:
      - dataVolume:
          name: win2022-boot
        name: win2022-boot
      - persistentVolumeClaim:
          claimName: win2022-iso
        name: win2022-iso
      - containerDisk:
          image: registry.redhat.io/container-native-virtualization/virtio-win-rhel9@sha256:<digest-from-step-1>
        name: virtio-win
```

```bash
oc apply -f windows-install-vm.yaml

oc get dv win2022-boot -n my-project -w
oc get vm win2022-install -n my-project
```

The `bootOrder` values put the Windows ISO first, the driver ISO second, and the blank disk third. After installation you remove both CD-ROMs and the disk becomes the only bootable device.

### Why the boot disk starts on sata

The boot disk is declared `bus: sata` here, not `virtio`. That is deliberate for an install-from-ISO VM: Windows setup has no VirtIO driver until you load one, and a `virtio` boot disk that the installer cannot read leaves setup stuck at "Where do you want to install Windows?".

You can load the `viostor` driver at that screen and use `virtio` from the start, as Step 4 shows. Starting on `sata` gives you a VM that works either way. The built-in `windows.2k22` preference also chooses `sata` as its preferred disk bus. Once the drivers are in, move the VM to `virtio` (Step 5).

With this VM as written, setup listed the 60 GB disk with no driver loaded:

![The Windows Server 2022 setup page "Where do you want to install the operating system?". The list shows "Drive 0 Unallocated Space", total size 60.0 GB, free space 60.0 GB, with Refresh, Delete, Format, New, Load driver and Extend below it.](images/38/sata-disk-listed.jpg)
<!-- ev: route-b-run -->

## Step 4: Load the VirtIO storage driver during setup

Open the graphical console:

```bash
virtctl vnc win2022-install -n my-project
```

The VM boots from the ISO only if you press a key at **"Press any key to boot from CD or DVD"**. The prompt stays for a few seconds. If you miss it, the VM falls through to the firmware menu: restart the VM and press a key as soon as the console shows the prompt.

This step applies when the boot disk is on `bus: virtio`, as in [Why the boot disk starts on sata](#why-the-boot-disk-starts-on-sata). When setup reaches **"Where do you want to install Windows?"** the list is empty and setup says it could not find any drives: the storage driver is missing.

![The Windows Server 2022 setup page "Where do you want to install the operating system?". The drive list is empty. A warning reads "We couldn't find any drives. To get a storage driver, click Load driver." Refresh, Delete, Format, New, Load driver and Extend are listed below the list.](images/38/no-disks.jpg)

Load it from the virtio-win CD:

1. Click **Load driver**. In the dialog that opens, click **Browse**.
2. Select the virtio-win CD-ROM drive. For example, `D:` was the Windows ISO and `E:` was `virtio-win-1.9.57`, so check the volume name rather than the letter.
3. Navigate to `viostor\2k22\amd64` for Windows Server 2022.
4. Click **OK**, select the driver, and click **Next**.

![The Browse for Folder dialog over the Select the driver to install page. The tree lists This PC with Downloads, Desktop, 3D Objects, Documents, Music, Videos and Pictures, then CD Drive (D:) SSS_X64FREE_EN-US_DV9, CD Drive (E:) virtio-win-1.9.57 and Boot (X:).](images/38/browse-cd-drives.jpg)

![The Select the driver to install page listing one driver: Red Hat VirtIO SCSI controller (E:\viostor\2k22\amd64\viostor.inf).](images/38/driver-found.jpg)

The disk appears, as a single 60 GB unallocated drive. Select it and continue.

![The Where do you want to install the operating system page after the driver loaded. The list shows "Drive 0 Unallocated Space", total size 60.0 GB, free space 60.0 GB.](images/38/disk-listed.jpg)

The per-version folders are:

| Guest | Path on the virtio-win CD |
|---|---|
| Windows Server 2025 | `viostor\2k25\amd64` |
| Windows Server 2022 | `viostor\2k22\amd64` |
| Windows Server 2019 | `viostor\2k19\amd64` |
| Windows Server 2016 | `viostor\2k16\amd64` |
| Windows 11 | `viostor\w11\amd64` |

Table: Storage driver folders on the virtio-win CD, for a boot disk on `bus: virtio`

If you are unsure, point the browser at the root of the CD and let setup search. It finds the right one.

In VMware you can install the PVSCSI driver after the OS is up, because the installer can fall back to an emulated LSI Logic controller it already has a driver for. The fallback here is `sata`. Once drivers are loaded the two platforms behave the same: the paravirtual device performs at near-native speed. This comparison is an approximate mapping for orientation, not an IBM statement.

## Step 5: Install the remaining drivers and move to VirtIO

Once Windows has booted, install the rest of the driver set.

### Install the drivers with the MSI

The virtio-win CD ships an installer for the drivers:

1. Open **File Explorer** and go to the virtio-win CD-ROM drive.
2. Run `virtio-win-gt-x64.msi`. This installs the **drivers only**.
3. Accept the defaults and install all components.
4. Reboot when prompted.

The `qemu-guest-agent` is a **separate installer** on the same CD. Run `guest-agent\qemu-ga-x86_64.msi` now, before you check `AgentConnected`. `virtio-win-gt-x64.msi` installs drivers, not the agent; `virtio-win-guest-tools.exe`, if present, runs both ([Installing the QEMU guest agent](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/managing-vms)). Confirm the guest agent is talking to the cluster by checking `AgentConnected` on the VMI:

```bash
oc get vmi win2022-install -n my-project -o jsonpath='{.status.conditions[?(@.type=="AgentConnected")].status}{"\n"}'
```

`True` means graceful shutdown, IP reporting, and snapshot quiescing all work. Without the agent there is no graceful shutdown or quiesced snapshot.

### Switch the NIC and disk to VirtIO

With `NetKVM` and `vioscsi` installed, move the VM off the emulated devices:

```bash
oc patch vm win2022-install -n my-project --type merge -p '
{"spec":{"template":{"spec":{"domain":{"devices":{
  "interfaces":[{"name":"default","masquerade":{},"model":"virtio"}]
}}}}}}'

virtctl restart win2022-install -n my-project
```

Reconfigure the guest's IP settings if you had set them statically, because Windows treats the VirtIO NIC as a new adapter.

This patch moves the NIC only; the boot disk stays on `sata`. Moving the boot disk takes two restarts. The MSI copies the `viostor` driver into Windows, but Windows installs it only for a VirtIO disk it can see. With the boot disk moved straight to `virtio`, Windows did not start and opened its recovery screen ("Choose your keyboard layout"), and `sc qc viostor` had reported `The specified service does not exist`.

First attach a small temporary VirtIO disk and restart:

```bash
oc patch vm win2022-install -n my-project --type json -p '[
{"op":"add","path":"/spec/dataVolumeTemplates/-","value":{"metadata":{"name":"win2022-tmp"},"spec":{"source":{"blank":{}},"storage":{"storageClassName":"ocs-storagecluster-ceph-rbd-virtualization","accessModes":["ReadWriteMany"],"volumeMode":"Block","resources":{"requests":{"storage":"1Gi"}}}}}},
{"op":"add","path":"/spec/template/spec/domain/devices/disks/-","value":{"name":"win2022-tmp","disk":{"bus":"virtio"}}},
{"op":"add","path":"/spec/template/spec/volumes/-","value":{"name":"win2022-tmp","dataVolume":{"name":"win2022-tmp"}}}]'

virtctl restart win2022-install -n my-project
```

In the guest, `sc qc viostor` then shows `START_TYPE : 0 BOOT_START`. Move the boot disk to `virtio` and remove the temporary disk. The disk, volume and template indexes in this patch are the ones this VM had (`win2022-boot`, `win2022-iso`, `virtio-win`, `win2022-tmp`); the `test` operations stop the patch if yours differ:

```bash
oc patch vm win2022-install -n my-project --type json -p '[
{"op":"test","path":"/spec/template/spec/domain/devices/disks/3/name","value":"win2022-tmp"},
{"op":"remove","path":"/spec/template/spec/domain/devices/disks/3"},
{"op":"remove","path":"/spec/template/spec/volumes/3"},
{"op":"remove","path":"/spec/dataVolumeTemplates/1"},
{"op":"replace","path":"/spec/template/spec/domain/devices/disks/0/disk/bus","value":"virtio"}]'

oc delete dv win2022-tmp -n my-project
virtctl restart win2022-install -n my-project
```

Windows then started from the `virtio` disk and `AgentConnected` returned `True`.
<!-- ev: route-b-run -->

### Use the virtio preference

OpenShift Virtualization ships two preferences per Windows version. On a 4.21 cluster, `windows.2k22` sets `preferredDiskBus: sata` and `preferredInterfaceModel: e1000e`, the install-time pair. `windows.2k22.virtio` sets `preferredDiskBus: virtio`, `preferredInterfaceModel: virtio`, and a `virtio` tablet.

So the "install on emulated devices, then switch" sequence is: build with `windows.2k22`, and once the MSI has run, move the VM to `windows.2k22.virtio`. Both set `preferredTPM: {persistent: true}` and neither pins a machine type. List them with `oc get virtualmachineclusterpreference | grep windows`.

## Step 6: Remove the installation media

Take both CD-ROMs off the VM. Edit it:

```bash
oc edit vm win2022-install -n my-project
```

Delete the `win2022-iso` and `virtio-win` entries from `spec.template.spec.domain.devices.disks` **and** the matching entries from `spec.template.spec.volumes`, then restart:

```bash
virtctl restart win2022-install -n my-project
```

Once no VM references it, delete the ISO PVC to reclaim the space:

```bash
oc delete pvc win2022-iso -n my-project
```

After the restart with both CD-ROMs removed, the VM started from its disk, and the VMI reported `AgentConnected=True` and `LiveMigratable=True`.
<!-- ev: route-b-run -->

Leaving the ISO attached is not just untidy. The PVC counts against your namespace quota, and a `ReadWriteOnce` media PVC left attached stops the VM from live migrating.

## Step 7: Enable and reach RDP

Open PowerShell in the VM (via `virtctl vnc`, or `virtctl console` if you have a serial console configured) and turn RDP on inside the guest:

```powershell
Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' `
  -Name "fDenyTSConnections" -Value 0

Enable-NetFirewallRule -DisplayGroup "Remote Desktop"

Get-NetTCPConnection -LocalPort 3389 -State Listen
```

Then reach it by one of three options.

![Diagram: three routes to the RDP port of a Windows VM: a port-forward through the Kubernetes API, a LoadBalancer Service, and a secondary network on a VPC subnet.](images/38/rdp-routes.drawio.svg)

[Download the diagram](images/38/rdp-routes.drawio.svg) to edit it in draw.io.

The diagram shows three routes to port 3389 on the VM `win2022-install`. In option A, for testing, an RDP client on your workstation connects to `127.0.0.1:3389`, and `virtctl port-forward` carries the connection through the Kubernetes API. In option B, for a persistent connection from outside, an RDP client connects to the external IP of the `LoadBalancer` Service `win2022-rdp` on port 3389. In option C, for production, an RDP client on the VPC, or over Transit Gateway or VPN, connects to the VM's routable address on a secondary CUDN on a VPC subnet.

### Option A: tunnel through the API server (testing)

```bash
virtctl port-forward vm/win2022-install -n my-project 3389:3389
```

Point your RDP client at `127.0.0.1:3389`. Nothing is exposed to the network; the connection rides the Kubernetes API. It suits a quick check, not daily use. An RDP connection request sent to `127.0.0.1:3389` got the server's X.224 Connection Confirm.
<!-- ev: route-b-run -->

### Option B: a VPC load balancer (persistent, from outside)

```yaml
apiVersion: v1
kind: Service
metadata:
  name: win2022-rdp
  namespace: my-project
spec:
  type: LoadBalancer
  selector:
    vm.kubevirt.io/name: win2022-install
  ports:
  - name: rdp
    port: 3389
    protocol: TCP
    targetPort: 3389
```

```bash
oc apply -f win2022-rdp-svc.yaml
oc get svc win2022-rdp -n my-project -w
```

The selector is `vm.kubevirt.io/name`, a label KubeVirt puts on every VM's pod. A selector on `kubevirt.io/domain` matched nothing for the Step 3 VM, whose template sets no labels, and the Service had no endpoints. With `vm.kubevirt.io/name`, both public addresses of the load balancer answered an RDP connection request.
<!-- ev: route-b-run -->

When `EXTERNAL-IP` is populated, connect to it on 3389. [16 -- Distribute traffic to ROVS VMs with a VPC load balancer](16-vpc-load-balancers.md) gives the full picture, including how to keep the listener private to the VPC rather than public.

### Option C: a secondary network on a VPC subnet (production)

Give the VM an interface on a CUDN, so it has a routable address on a VPC subnet and behaves like a VM on a VLAN-backed port group. This is the VMware-style arrangement, as an approximate mapping for orientation, not an IBM statement. See [31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md) and [32 -- Create a VM on a Layer 2 CUDN overlay network on ROVS](32-vm-on-layer2.md).

With a second `virtio` interface on a localnet CUDN, carrying the MAC address of a VNI as chapter 31 builds it, the VM took the VNI's reserved address by DHCP. A VM on the same VPC subnet sent an RDP connection request to that address and got the Connection Confirm, once the VNI's security group allowed TCP 3389 from the subnet.
<!-- ev: route-b-run -->

### Do not put RDP on the public internet

A `LoadBalancer` Service with a public IP puts port 3389 on the internet, where it is scanned continuously. Use a private load balancer, a secondary network reachable only through Transit Gateway or VPN, or a bastion. Whichever you choose, restrict the source range with a security group and network policy. See [15 -- Control VM traffic with VPC security groups on ROVS](15-security-groups.md) and [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md).

## Step 8: Automate first boot with sysprep

To deploy Windows VMs repeatably you need an answer file. KubeVirt has a **dedicated `sysprep` volume type** for this. It takes a ConfigMap or Secret containing an `unattend.xml` and attaches it to the VM as a CD-ROM, which is where Windows setup looks for it.

The `windows-efi-installer` pipeline run in Route A attached its answer file this way: `sysprep: {configMap: {name: ...}}` on a `cdrom: {bus: sata}`. Windows read it correctly through the `specialize` and `auditUser` passes. In that run the `sysprep` volume type and the `cdrom`-on-`sata` requirement worked as documented.
<!-- ev: sysprep-mechanism-run -->

### Use the sysprep volume type, not cloudInitConfigDrive

A lot of Windows-on-KubeVirt material delivers the unattend file through a `cloudInitConfigDrive` volume with the XML in `userData`. That is the wrong mechanism. `cloudInitConfigDrive` builds an OpenStack config drive; Windows setup does not read one, and the answer file is never applied. The VM boots into an ordinary OOBE, with nothing pointing at the cause.

The correct form is:

```yaml
volumes:
- sysprep:
    secret:
      name: win-app-01-sysprep
  name: sysprep
```

[36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md) is the reference for the answer file itself, and it uses this same `sysprep` volume delivery.

### The secret's key must be unattend.xml

A wrong key fails silently, with no error. The KubeVirt v1 CRD on 4.21 documents the field as:

> "Secret references a k8s Secret that contains Sysprep answer file named **autounattend.xml** that should be attached as disk of CDROM type."

That description is not what Windows reads. On a Windows Server 2022 evaluation image that had already been through setup, with the key `autounattend.xml`, Windows stopped on the "Hi there" region page and its setup log showed no search of the CD-ROM. With the key `unattend.xml` on a clone of the same image, the setup log said "Found unattend file at [D:\unattend.xml]", the first-logon command ran and `Administrator` logged on with no one at the console. [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md) has the run. [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) and [69 -- Prepare a Windows source for RackWare RMM on ROVS](69-rackware-dr-windows-sources-and-testing-a-dr-copy.md) found the same for a RackWare DR copy.
<!-- ev: sysprep-key-name-run -->

The `windows-efi-installer` pipeline is a different case. It installs Windows from an ISO, and its answer file is named `autounattend.xml`; Windows read it there. The `unattend.xml` rule is for a VM that boots an image that has already been through setup.
<!-- ev: pipeline-answer-file-name -->

Create the Secret with the key `unattend.xml`. To keep the password out of Git, see [Keep the Administrator password out of Git](#keep-the-administrator-password-out-of-git):

```bash
oc create secret generic win-app-01-sysprep \
  --from-file=unattend.xml=./unattend.xml \
  -n my-project

# Confirm the key
oc get secret win-app-01-sysprep -n my-project -o jsonpath='{.data}' | tr ',' '\n'
```

KubeVirt accepts either name; Windows reads only one. `validateUnattendPresence` in [`pkg/config/sysprep.go`](https://github.com/kubevirt/kubevirt/blob/main/pkg/config/sysprep.go) accepts **either** filename, and matches **case-insensitively**:

```go
const autounattendFilename = "autounattend.xml"
const unattendFilename = "unattend.xml"
...
if f := strings.ToLower(file.Name()); f == autounattendFilename || f == unattendFilename {
    return nil
}
```

So KubeVirt builds the CD-ROM and raises no error for `autounattend.xml`, which is why the wrong key looks like it worked. Use `unattend.xml`.
<!-- ev: kubevirt-source -->

### The field is name, not secretName

```yaml
# WRONG -- silently accepted, silently broken
- sysprep:
    secret:
      secretName: win-app-01-sysprep
  name: sysprep
```

`sysprep.secret` is a Kubernetes `LocalObjectReference`, whose only field is `name`. `secretName` is not part of the schema, so the API server **prunes it** and stores `name: ""`. The manifest applies cleanly and the VM fails to find any secret. On 4.21, submitting that manifest with `--dry-run=server -o yaml` returned `secret: {name: ""}`.

Check what the cluster stored, not what you sent:

```bash
oc get vm win2022-prod -n my-project \
  -o jsonpath='{.spec.template.spec.volumes[?(@.name=="sysprep")]}{"\n"}'
```

### Write the answer file

```bash
cat > unattend.xml <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend">
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral"
               versionScope="nonSxS"
               xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
      <ComputerName>WIN-APP-01</ComputerName>
      <TimeZone>GMT Standard Time</TimeZone>
    </component>
    <component name="Microsoft-Windows-International-Core"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral"
               versionScope="nonSxS">
      <InputLocale>en-GB</InputLocale>
      <SystemLocale>en-GB</SystemLocale>
      <UILanguage>en-GB</UILanguage>
      <UserLocale>en-GB</UserLocale>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral"
               versionScope="nonSxS">
      <InputLocale>en-GB</InputLocale>
      <SystemLocale>en-GB</SystemLocale>
      <UILanguage>en-GB</UILanguage>
      <UserLocale>en-GB</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral"
               versionScope="nonSxS"
               xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
      <OOBE>
        <HideEULAPage>true</HideEULAPage>
        <HideLocalAccountScreen>true</HideLocalAccountScreen>
        <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>
        <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
        <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
        <ProtectYourPC>3</ProtectYourPC>
      </OOBE>
      <UserAccounts>
        <AdministratorPassword>
          <Value>{{ADMINISTRATOR_PASSWORD}}</Value>
          <PlainText>true</PlainText>
        </AdministratorPassword>
      </UserAccounts>
      <FirstLogonCommands>
        <SynchronousCommand wcm:action="add">
          <Order>1</Order>
          <CommandLine>powershell -Command "Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -Value 0"</CommandLine>
          <Description>Enable RDP</Description>
        </SynchronousCommand>
        <SynchronousCommand wcm:action="add">
          <Order>2</Order>
          <CommandLine>powershell -Command "Enable-NetFirewallRule -DisplayGroup 'Remote Desktop'"</CommandLine>
          <Description>Open the RDP firewall rule</Description>
        </SynchronousCommand>
      </FirstLogonCommands>
    </component>
  </settings>
</unattend>
EOF
```

`Microsoft-Windows-International-Core` appears in both `specialize` and `oobeSystem`. With it in `specialize` only, a VM from a Windows Server 2022 golden image stopped on the "Hi there" region page. With it in both, OOBE finished with no input: the guest agent reported the host name `WIN-APP-01` and the time zone `GMT Standard Time`, and `Administrator` signed in with the password from the Secret.

`FirstLogonCommands` run when someone first signs in. This file sets no automatic logon, so RDP stayed closed until `Administrator` signed in at the console; after that, an RDP connection request got the Connection Confirm.
<!-- ev: route-b-run -->

The example contains the placeholder `{{ADMINISTRATOR_PASSWORD}}`. [Keep the Administrator password out of Git](#keep-the-administrator-password-out-of-git) explains why it must stay a placeholder in anything you commit.

### Attach it to the VM

The sysprep volume must be attached as a **CD-ROM on the `sata` bus**. It is read during the specialize/OOBE passes, before any VirtIO driver is loaded, so `virtio` will not work here.

```yaml
devices:
  disks:
  - name: rootdisk
    disk:
      bus: virtio
  - name: sysprep
    cdrom:
      bus: sata
volumes:
- dataVolume:
    name: win2022-prod
  name: rootdisk
- sysprep:
    secret:
      name: win-app-01-sysprep
  name: sysprep
```

A ConfigMap works identically if the answer file holds no secrets:

```yaml
- sysprep:
    configMap:
      name: win-app-01-sysprep
  name: sysprep
```

The sysprep volume is the counterpart of a **Windows Customization Specification** in vCenter. vCenter injects the answer file through its guest customisation agent; OpenShift presents it as a small ISO 9660 CD-ROM that Windows setup finds on its own. This comparison is an approximate mapping for orientation, not an IBM statement.

## Keep the Administrator password out of Git

The answer file in Step 8 holds the local Administrator password.

!!! danger "`{{ADMINISTRATOR_PASSWORD}}` is a placeholder: never commit a real one"
    An unattend file with `<PlainText>true</PlainText>` contains the local Administrator password in clear text. Windows does not delete it: after setup it is left on the system disk at `C:\Windows\Panther\unattend.xml`, readable by anyone who can read the disk. Committing that file to Git publishes a working credential for every VM built from it, permanently, to everyone with repository access.

    Do this instead:

    1. **Keep the password out of the file on disk.** Substitute it at deploy time from a secret store and pipe straight into `oc`, so the real value never touches a file or your shell history:

        ```bash
        sed "s/{{ADMINISTRATOR_PASSWORD}}/$(read -rs -p 'Password: ' P; echo "$P")/" unattend.xml \
          | oc create secret generic win-app-01-sysprep \
              --from-file=unattend.xml=/dev/stdin -n my-project
        ```

        In a pipeline, take the value from External Secrets Operator, Sealed Secrets, or IBM Cloud Secrets Manager, and commit only the template.

    2. **Use the obfuscated form, and know what it is worth.** Setting `<PlainText>false</PlainText>` lets you supply a base64 value. That is UTF-16LE base64 of the password with the literal string `AdministratorPassword` appended, and it is *obfuscation, not encryption*. It stops a casual reader, not an attacker. It is not a substitute for point 1.

    3. **Make the password worthless quickly.** Have `FirstLogonCommands` rotate it, or join the machine to the domain and let Windows LAPS take over the local Administrator account. The build password should be dead within minutes of first boot.

    4. **Delete the residue.** Add a `FirstLogonCommands` entry that removes `C:\Windows\Panther\unattend.xml`, and remember the RBAC point: anyone with `get` on Secrets in the namespace can read the answer file. See [51 -- Control VM access and tenant isolation on ROVS with RBAC](51-rbac-and-multitenancy.md).

## Step 9: The short path with an instance type and preference

Everything in Step 3 (the Hyper-V enlightenments, the clock timers, the EFI and Secure Boot settings, the persistent TPM) is already encoded in the `windows.2k22` cluster preference. For a VM built from an existing Windows golden image, use it:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: win2022-prod
  namespace: my-project
spec:
  runStrategy: Always
  instancetype:
    kind: VirtualMachineClusterInstancetype
    name: u1.large              # 2 vCPU / 8Gi -- check with `oc get vmclusterinstancetype`
  preference:
    kind: VirtualMachineClusterPreference
    name: windows.2k22.virtio   # drivers already in the image
  dataVolumeTemplates:
  - metadata:
      name: win2022-prod
    spec:
      sourceRef:
        kind: DataSource
        name: win2k22
        namespace: openshift-virtualization-os-images
      storage:
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
        accessModes:
        - ReadWriteMany
        volumeMode: Block
        resources:
          requests:
            storage: 60Gi
  template:
    spec:
      domain:
        devices:
          disks:
          - name: rootdisk
            disk:
              bus: virtio
          - name: sysprep
            cdrom:
              bus: sata
          interfaces:
          - name: vm-net
            bridge: {}
            model: virtio          # e1000e if the image has no NetKVM yet
      networks:
      - name: vm-net
        multus:
          networkName: my-project/my-localnet-cudn
      volumes:
      - dataVolume:
          name: win2022-prod
        name: rootdisk
      - sysprep:
          secret:
            name: win-app-01-sysprep
        name: sysprep
```

### A preference does not give the VM a NIC

`windows.2k22.virtio` sets **device defaults**: preferred disk bus, interface model, TPM, firmware. It does not add a `networks` entry or an `interfaces` entry, because a preference cannot know which network you want. Omit them and the VM starts with **no network interface at all**, and nothing in Step 7's RDP setup will reach it.

Confirm it before you power on:

```bash
oc get vm win2022-prod -n my-project \
  -o jsonpath='{.spec.template.spec.networks}{"\n"}{.spec.template.spec.domain.devices.interfaces}{"\n"}'
```

This manifest, with the pod network in place of the CUDN and `sourceRef` pointing at a golden image in the VM's own namespace, created a VM that booted with Secure Boot and the `windows.2k22.virtio` devices and applied the Step 8 answer file.
<!-- ev: route-b-run -->

Two empty lines means no NIC. Substitute your own network here: `pod: {}` with `masquerade: {}` for the pod network, or the localnet CUDN shown above for a routable VPC address. See [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md).

Inspect what a preference gives you before you rely on it:

```bash
oc get virtualmachineclusterpreference | grep windows
oc get virtualmachineclusterpreference windows.2k22 -o yaml
oc get virtualmachineclusterinstancetype | grep '^u1'
```

### win2k22 is a Red Hat-supplied DataSource, not your image

`win2k22` in `openshift-virtualization-os-images` is a **placeholder**. Red Hat cannot redistribute Windows media, so unless someone has already populated it, the DataSource exists but has no bootable disk behind it. Check before you depend on it:

```bash
oc get datasource win2k22 -n openshift-virtualization-os-images \
  -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}{"\n"}'
```

Build your own Windows golden image from the VM you installed in Steps 3 to 6, publish it as a DataSource **in your own namespace**, and point `sourceRef` at that. [39 -- Build a golden image on ROVS and publish it as a DataSource](39-golden-images-and-datasources.md) shows how.

Setting the preference is the counterpart of choosing the **Guest OS type** in vCenter. Telling vCenter a VM is "Microsoft Windows Server 2022" makes it enable the right firmware, controller and device defaults; `windows.2k22` does the same for KubeVirt, and does it as a versioned cluster resource you can inspect. This comparison is an approximate mapping for orientation, not an IBM statement.

## Summary

| Part | What it covers |
|---|---|
| Licensing | ROVS supplies no guest licences. Windows Server, CALs and RHEL guest subscriptions are yours, licensed against every worker a VM can migrate to. |
| virtio-win | A driver ISO shipped as a container disk. The exact digest is in `oc get cm virtio-win -n openshift-cnv`; the image is `virtio-win-rhel9`. |
| `vioscsi` | The storage driver. Load it **during** setup, or start the boot disk on `sata` and switch later. |
| `NetKVM` | The network driver. Install it, then move the NIC from `e1000e` to `virtio`, or move the VM to the `windows.2k22.virtio` preference. |
| UEFI and TPM | `efi: {secureBoot: true, persistent: true}` with `features.smm: {}`, and `tpm: {persistent: true}`. `tpm: {}` alone loses BitLocker and Credential Guard state on every restart. |
| Machine type | Omit `machine.type`. The webhook writes the cluster default (`pc-q35-rhel9.6.0`) in regardless. Pinning does *not* break migration, because every worker accepts `q35*`/`pc-q35*`; it freezes the guest chipset across cluster upgrades. |
| sysprep volume | The answer file goes in a Secret or ConfigMap keyed `unattend.xml`, referenced as `sysprep: {secret: {name: ...}}` or `sysprep: {configMap: {name: ...}}`, attached as `cdrom: {bus: sata}`. Not `cloudInitConfigDrive`, and not `secretName`. The ConfigMap form worked, through the Tekton route's own use of it. |
| Tekton route | `windows-efi-installer` built a boot-source `DataSource` unattended in 11m 28s. Running Pipelines here rests on an unconfirmed assumption about the OVE entitlement. Route B needs no such assumption. |
| Storage | `ocs-storagecluster-ceph-rbd-virtualization` with RWX on the boot disk, and on temporary media too, because an RWO ISO PVC pins the VM to one node while it is attached. A Windows ISO served as a CD-ROM from a Block PVC booted. |
| RDP | `virtctl port-forward` for testing, a private VPC load balancer or a secondary CUDN interface for production. Never public. |
| Preferences | `windows.2k22` for install-time defaults, `windows.2k22.virtio` once drivers are in. Both set a persistent TPM and pin no machine type. |

Table: The parts of a Windows VM on ROVS
<!-- ev: summary-results -->

## Where these come from

- [ROVS limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations): IBM's statements that you supply all guest operating system licences and that live migration works within a zone only.
- [Windows Server hardware requirements](https://learn.microsoft.com/en-us/windows-server/get-started/hardware-requirements): Microsoft's TPM entry, "required only for certain features".
- [`pkg/config/sysprep.go`](https://github.com/kubevirt/kubevirt/blob/main/pkg/config/sysprep.go): the KubeVirt source for the accepted answer file names.
- [Installing the QEMU guest agent](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/managing-vms): Red Hat's documentation of the guest agent installers.
- [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md): IBM's OVE-versus-OCP entitlement table.

## Next steps

- [39 -- Build a golden image on ROVS and publish it as a DataSource](39-golden-images-and-datasources.md): turn the VM you just built into a sysprepped Windows golden image with its own DataSource.
- [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md): the reference for the unattend.xml passes and components, delivered through the same `sysprep` volume.
- [34 -- Create VM templates and instance types on ROVS](34-vm-templates-and-instancetypes.md): wrapping the `windows.2k22` preference in a reusable template.
- [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md): why the storage class, not the machine type, decides whether a VM can migrate.
- [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md): the full IBM OVE-versus-OCP entitlement table that the Tekton assumption is set against.
- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md): protecting Windows VMs, and why the guest agent is a prerequisite for consistent snapshots.
