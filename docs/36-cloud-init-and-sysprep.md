# Configure ROVS VMs on first boot with cloud-init and sysprep
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-14 -->
<!-- style: v1 -->

Set up first boot on ROVS VMs: cloud-init for Linux, sysprep and Cloudbase-Init for Windows. It covers users, SSH keys, networks, packages and scripts.

This page is a detailed reference for bootstrapping Linux VMs with cloud-init and Windows VMs with sysprep. These tools handle first-boot configuration: user creation, password setting, SSH keys, network configuration, package installation and custom scripts.

Cloud-init is the counterpart of a VMware Guest OS Customization Specification for Linux. Sysprep, through the KubeVirt `sysprep` volume type, is the counterpart of a Windows Customization Specification in vCenter. This comparison is an approximate mapping for orientation, not an IBM statement.

![Diagram: In the project my-project, a Secret feeds cloud-init to a Linux VM. A ConfigMap feeds an answer file to the Windows VM win-server through a sysprep volume.](images/36/cloud-init-and-sysprep.drawio.svg)

[Download the diagram](images/36/cloud-init-and-sysprep.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The Secret `my-vm-cloudinit` with the key `userData`.
2. The Linux VM reads it through the volume `cloudinitdisk`.
3. The ConfigMap `win-server-sysprep` with the key `unattend.xml`.
4. The VM `win-server` gets it as the CD-ROM `sysprep` on the `sata` bus.

## Terms used in this tutorial

- **cloud-init**: a widely used standard for Linux guest initialisation. It runs during the first boot of a VM and configures the system from the metadata and user data the platform provides.
- **NoCloud datasource**: the way the `cloudInitNoCloud` volume type presents data, which cloud-init recognises and processes automatically.
- **QEMU guest agent**: the package that gives the platform guest information such as IP addresses, hostname and OS details. It also enables graceful shutdown and filesystem quiescing for snapshots. It is the counterpart of VMware Tools.
- **Sysprep**: Windows first-boot configuration through an `unattend.xml` answer file.
- **Answer file**: the `unattend.xml` file that Windows reads from a CD-ROM during setup.
- **OOBE** (out-of-box experience): the first-boot phase in which the `oobeSystem` pass runs.
- **VirtIO**: the `virtio` disk bus and NIC model. Windows guests get its drivers from the VirtIO ISO after first boot.
- **CUDN**: the network type, localnet or Layer 2, that chapters [31](31-vm-on-localnet.md) and [52](52-multi-network-vm-topologies.md) use for VMs.
- **OVE** (OpenShift Virtualization Engine): the licence ROVS is licensed under. It covers the platform running your VMs.
- **Cloudbase-Init**: a separate program from Cloudbase Solutions that makes a `cloudInitNoCloud` volume work on Windows. It is not part of Windows or of the VirtIO tools. You install it in the golden image.

## Cloud-init for Linux VMs

In KubeVirt, cloud-init data reaches the VM through a special volume. The guest's cloud-init agent reads that volume at boot.

### How cloud-init is delivered

In the VirtualMachine CR, cloud-init configuration is defined as a volume:

```yaml
volumes:
- cloudInitNoCloud:
    userData: |
      #cloud-config
      user: centos
      password: <vm-password>
      chpasswd: { expire: False }
  name: cloudinitdisk
```

The corresponding disk entry in the domain section:

```yaml
devices:
  disks:
  - disk:
      bus: virtio
    name: cloudinitdisk
```

The `cloudInitNoCloud` volume type presents the data using the NoCloud datasource, which cloud-init recognises and processes automatically.

### Put the data in a Secret with secretRef

The field for a Secret is `secretRef`. `userDataSecretRef` does not exist, and the API server prunes it. A lot of material elsewhere puts cloud-init data in a Secret with `cloudInitNoCloud: userDataSecretRef: {name: ...}`. What happens next depends on what else is in the volume:

- If the volume has no other user-data source, the webhook rejects the VM outright. The server-side dry run returned:

```
$ oc create -f vm.yaml --dry-run=server
The request is invalid: spec.template.spec.volumes[0].cloudInitNoCloud:
must have at least one userdatasource or one networkdatasource set.
```

<!-- ev: secretref-pruned -->

- If the volume also carries inline `userData`, the pruning is silent: the VM is admitted, the inline data is used, and the Secret you thought you were referencing is not there.

`secretRef` survives admission unchanged. The server-side dry run returned:

```
$ oc create -f vm.yaml --dry-run=server -o jsonpath='{.spec.template.spec.volumes}'
[{"cloudInitNoCloud":{"secretRef":{"name":"my-vm-cloudinit"}},"name":"cloudinitdisk"}]
```

<!-- ev: secretref-pruned -->

The Secret's key must be `userData` (and `networkData` for network config). Reference the Secret from the volume:

```yaml
volumes:
- cloudInitNoCloud:
    secretRef:
      name: my-vm-cloudinit
  name: cloudinitdisk
```

Create the Secret with the data under the key `userData`:

```bash
oc create secret generic my-vm-cloudinit \
  --from-file=userData=cloud-init.yaml \
  -n my-project
```

A VM built this way (key `userData`) was confirmed over `virtctl ssh` with the matching private key. It ran as the `centos` user with `qemu-guest-agent` active, and the `ssh_authorized_keys` entry in the Secret was the only way in.
<!-- ev: tip5-end-to-end -->

Store sensitive data in a Secret like this one instead of embedding passwords in the VirtualMachine YAML.

### Create users and set authentication

#### Set a password

```yaml
userData: |
  #cloud-config
  user: centos
  password: <vm-password>
  chpasswd: { expire: False }
```

This sets the password for the default user. Setting `expire: False` prevents the user from being forced to change the password at first login.

#### Add SSH keys

```yaml
userData: |
  #cloud-config
  user: centos
  ssh_authorized_keys:
  - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample... user@workstation
  - ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQExample... another-key
```

This adds public keys to the user's `~/.ssh/authorized_keys` file, enabling passwordless SSH login.

#### Create multiple users

```yaml
userData: |
  #cloud-config
  users:
  - name: admin
    groups: wheel
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
    - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample...
  - name: appuser
    shell: /bin/bash
    lock_passwd: false
    passwd: $6$rounds=4096$salt$hashedpassword...
```

The `passwd` field accepts a hashed password. Generate one with:

```bash
openssl passwd -6 '<vm-password>'      # SHA-512 crypt
# (Python's `crypt` module was removed in 3.13, so the old python3 -c one-liner now fails)
```

#### The python3 crypt recipe fails on Python 3.13 and later

You will find this widely quoted:

```bash
python3 -c 'import crypt; print(crypt.crypt("<vm-password>", crypt.mksalt(crypt.METHOD_SHA512)))'
```

The `crypt` module was deprecated in Python 3.11 and removed in 3.13. On Python 3.13 and later the one-liner fails outright. On Python 3.14.7 it returned:

```
ModuleNotFoundError: No module named 'crypt'
```

<!-- ev: python-crypt -->

`openssl passwd -6` produces the same SHA-512 crypt format and is present everywhere. `mkpasswd -m sha-512` (from `whois` on Debian, `expect` on RHEL) is the other common option.

### Configure the network with nmcli

For VMs on localnet or Layer 2 CUDNs, you configure static IPs using `nmcli` commands in the `bootcmd` section. This runs early in the boot process, before networking is fully initialised.

Chapters [31](31-vm-on-localnet.md) and [52](52-multi-network-vm-topologies.md) cover the VPC and CUDN networking behind these addresses.

#### Static IP configuration

```yaml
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
```

Table: What each nmcli command in the static IP example does

| Command | Purpose |
|---|---|
| `nmcli ... grep -qx eth0-static \|\| nmcli connection add ...` | Creates a connection profile for `eth0`, unless one of that name already exists |
| `ipv4.addresses 172.16.250.5/24` | Sets the IP address and subnet mask |
| `ipv4.gateway 172.16.250.1` | Sets the default gateway |
| `ipv4.method manual` | Disables DHCP; uses static configuration |
| `ipv4.dns "161.26.0.7,161.26.0.8"` | Sets DNS servers |
| `nmcli connection up ...` | Activates the connection |

#### bootcmd and runcmd

- **bootcmd** runs on every boot, very early in the cloud-init process, before networking is configured. This is essential for network configuration because the default network manager can use DHCP before your static config is applied.
- **runcmd** runs once (on first boot only), after networking is already up. It suits application setup, not network configuration.

Cloud-init runs on first boot only, except for `bootcmd`. To test a cloud-init change again, delete the VM and create a new one. A restart does not re-run it.

Because `bootcmd` runs on every boot, a bare `nmcli connection add` adds another `eth0-static` profile on each restart. Without the `grep` guard, a CentOS Stream 9 VM had two profiles of that name after one restart. With it, it had one after two boots, and in both cases the VM came up on its static address and reached a second VM on the same Layer 2 network.
<!-- ev: nmcli-static-run -->

Do not move these lines to `runcmd`. On a Layer 2 secondary network with no IPAM, on OpenShift 4.21.35 and CentOS Stream 9, one run each, the address was back 82 s after `Ready` on every boot with the guarded `bootcmd`. With `runcmd` it took 84 s on the first boot and 283 to 284 s after each restart, because `runcmd` does not run again and the image's DHCP profile has to give up first. Putting the address in `networkData` took 21 to 24 s and needs no `nmcli`; [33 -- Give a ROVS VM a DHCP address and a MAC address on a localnet network](33-vm-with-dhcp-and-mac.md) shows the form.
<!-- ev: static-address-bootcmd-or-runcmd -->

## Install packages and run commands on Linux VMs

### Install packages

Install packages during first boot:

```yaml
userData: |
  #cloud-config
  packages:
  - qemu-guest-agent
  - vim
  - curl
  - net-tools
  package_update: true
  package_upgrade: false
```

- **packages**: the list of packages to install.
- **package_update**: update the package cache before installing (`yum update` / `apt update`).
- **package_upgrade**: upgrade all installed packages (`yum upgrade` / `apt upgrade`). Set it to `false` if you want a fast first boot.

#### On RHEL-family guests, rpm -q vim reports vim as not installed

On a centos-stream9 VM, `packages: [qemu-guest-agent, vim, curl, net-tools]` ran as `dnf -y install qemu-guest-agent vim curl net-tools`. `cloud-init status --long` reported `status: done` with no errors.

`rpm -q vim` afterward said `package vim is not installed`. DNF resolves the name `vim` to the real package `vim-enhanced`: `which vim` gave `/usr/bin/vim`, and `rpm -qf /usr/bin/vim` gave `vim-enhanced-8.2...`. That is the package name `rpm -q` needs. The cloud-init step is not broken. `rpm -q vim` checks the wrong name.
<!-- ev: vim-rpm-q -->

Verify with `which vim && rpm -qf $(which vim)`, or `dnf list installed vim-enhanced`, not `rpm -q vim`.

### Install the QEMU guest agent

The QEMU guest agent is the counterpart of VMware Tools. It provides the platform with guest information (IP addresses, hostname, OS details) and enables operations like graceful shutdown and filesystem quiescing for snapshots. Without it, the platform cannot report guest IP addresses, cannot perform graceful shutdowns and cannot quiesce the filesystem for snapshots.

```yaml
userData: |
  #cloud-config
  packages:
  - qemu-guest-agent
  runcmd:
  - systemctl enable --now qemu-guest-agent
```

This installs the agent and starts it immediately. Once it is running, the OpenShift console and `oc describe vmi` show detailed guest information. Always install it.

### Run commands after boot with runcmd

The `runcmd` section runs commands once, on first boot only, after the system is fully initialised:

```yaml
userData: |
  #cloud-config
  runcmd:
  - systemctl enable --now qemu-guest-agent
  - echo "Hello from cloud-init" > /etc/motd
  - curl -o /tmp/setup.sh https://example.com/setup.sh && bash /tmp/setup.sh
  - firewall-cmd --permanent --add-service=http
  - firewall-cmd --reload
```

Use `runcmd` for:

- Starting services.
- Running setup scripts.
- Configuring firewalls.
- Any one-time initialisation tasks.

### Set the hostname

```yaml
userData: |
  #cloud-config
  hostname: web-server-01
  fqdn: web-server-01.example.com
  manage_etc_hosts: true
```

The `manage_etc_hosts: true` option updates `/etc/hosts` to include the hostname.

### Complete Linux example

This configuration combines the Linux settings from the preceding sections. Change the key, the addresses and the gateway to your own; with those changed, every setting in it was applied on a CentOS Stream 9 VM.
<!-- ev: nmcli-static-run -->

```yaml
cloudInitNoCloud:
  userData: |
    #cloud-config
    hostname: app-server
    fqdn: app-server.example.com
    manage_etc_hosts: true

    users:
    - name: admin
      groups: wheel
      sudo: ALL=(ALL) NOPASSWD:ALL
      shell: /bin/bash
      ssh_authorized_keys:
      - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample...
    - name: appuser
      shell: /bin/bash

    bootcmd:
    - nmcli -g NAME connection show | grep -qx eth0-static || nmcli connection add type ethernet con-name eth0-static ifname eth0
    - nmcli connection modify eth0-static ipv4.addresses 172.16.250.5/24
    - nmcli connection modify eth0-static ipv4.gateway 172.16.250.1
    - nmcli connection modify eth0-static ipv4.method manual
    - nmcli connection modify eth0-static ipv4.dns "161.26.0.7,161.26.0.8"
    - nmcli connection up eth0-static

    packages:
    - qemu-guest-agent
    - vim
    - curl
    package_update: true

    runcmd:
    - systemctl enable --now qemu-guest-agent
```

A centos-stream9 VM built with a `cloudInitNoCloud` volume using `secretRef` was checked from inside the guest over `virtctl ssh`. The `hostname:` key was applied. The `centos` user was in the `wheel` group, and `sudo -n whoami` returned `root`. The `ssh_authorized_keys` entry was installed. `appuser`, created with a `passwd` hash from `openssl passwd -6`, appeared in `getent passwd` with a real shell. `curl`, `qemu-guest-agent` and `net-tools` matched `rpm -q`, and `systemctl is-active qemu-guest-agent` returned `active`.
<!-- ev: linux-path -->

## Sysprep for Windows VMs

Windows VMs use a different bootstrapping mechanism. Instead of cloud-init with `cloudInitNoCloud`, Windows reads an `unattend.xml` answer file from a CD-ROM during setup. KubeVirt delivers it with a dedicated `sysprep` volume type, which builds that CD-ROM from a ConfigMap or Secret.

The sysprep delivery mechanism was run. [38 -- Install Windows Server VMs on ROVS with VirtIO and RDP](38-windows-vms.md) ran a real Windows Server 2022 evaluation guest through the same delivery this section documents: a ConfigMap-backed `sysprep` volume with `cdrom: {bus: sata}`, read correctly through the `specialize` and `auditUser` passes. That covers the volume type, the ConfigMap key and the `name`-not-`secretName` field.
<!-- ev: sysprep-delivery -->

That run used an unattended-and-shut-down answer file with neither a password nor `FirstLogonCommands`.

### You supply the Windows licences

ROVS is licensed under OpenShift Virtualization Engine, which covers the platform running your VMs. All guest operating system licences remain yours, including Windows. The OVE entitlement does not include RHEL guest subscriptions either. Plan Windows Server licensing for the bare metal workers your VMs can run on, exactly as you would size host-based licensing for an ESXi cluster. Live migration means a VM can run on any worker in its zone.

The Windows VM manifest later in this section uses `ocs-storagecluster-ceph-rbd-virtualization` with `ReadWriteMany` and `volumeMode: Block`, like every other VM in this series. Windows VMs are the guests `krbd:rxbounce` exists to protect, so the storage class matters most here. It is not a live-migration question: a VM on the generic `ocs-storagecluster-ceph-rbd` class migrates perfectly well. It is a guest data-correctness question. See [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class).

### Use the sysprep volume, not cloudInitConfigDrive

Material elsewhere delivers the unattend file through a `cloudInitConfigDrive` volume with the XML in `userData`. That does not work. `cloudInitConfigDrive` builds an OpenStack config drive, which Windows setup has no knowledge of. The manifest applies cleanly and the VM boots. The answer file is never read: you land in an ordinary OOBE with nothing customised and no error anywhere to explain it.

Use `sysprep: {configMap: {name: ...}}` or `sysprep: {secret: {name: ...}}`, and attach the volume as a `cdrom`, not a `disk`. [38 -- Install Windows Server VMs on ROVS with VirtIO and RDP](38-windows-vms.md) walks the whole Windows build end to end.

### Use secret with name, not secretName

`sysprep.secret` is a Kubernetes `LocalObjectReference`, whose only field is `name`. Writing `secretName:` is silently pruned by the API server. The VM is admitted, finds no secret, and the sysprep never runs. This is a schema and admission check, not a Windows-guest one. A server-side dry run with `--dry-run=server -o jsonpath='{.spec.template.spec.volumes}'` returned:

```
# secretName: win-server-sysprep      -> the whole reference is gone
[{"name":"sysprep","sysprep":{}}]

# secret: {name: win-server-sysprep}  -> survives intact
[{"name":"sysprep","sysprep":{"secret":{"name":"win-server-sysprep"}}}]
```

<!-- ev: secretname-pruned -->

The pruned form leaves `sysprep: {}`, not an empty `name`. The check under [How sysprep is delivered](#how-sysprep-is-delivered) (`oc get vm ... -o jsonpath='{...volumes[?(@.name=="sysprep")]}'`) shows the difference immediately.

## Deliver an answer file with the sysprep volume

### How sysprep is delivered

Put the answer file in a ConfigMap (or a Secret, if it carries credentials) under the key `unattend.xml`:

```bash
oc create configmap win-server-sysprep \
  --from-file=unattend.xml=./unattend.xml \
  -n my-project
```

Reference it as a `sysprep` volume:

```yaml
volumes:
- sysprep:
    configMap:
      name: win-server-sysprep
  name: sysprep
```

The `sysprep` volume type builds an ISO 9660 image from that object and presents it to the VM as a CD-ROM, which is where Windows setup looks for `unattend.xml`.

The corresponding device entry is a `cdrom`, on the `sata` bus:

```yaml
devices:
  disks:
  - cdrom:
      bus: sata
    name: sysprep
```

KubeVirt rejects a virtio CD-ROM at admission with `Bus type virtio is invalid for CD-ROM device`, because virtio is incompatible with CD-ROM on q35 machine types. You get an error, not a silent failure. The same throwaway dry-run spec with `disks[1].cdrom.bus: virtio` returned exactly `spec.template.spec.domain.devices.disks[1].cdrom.bus: Bus type virtio is invalid for CD-ROM device`, with no Windows image needed to trigger it. Separately, the answer file is read during the specialize and OOBE passes, before any VirtIO driver is loaded, so virtio would be no use even if it were accepted. Red Hat's own 4.21 boot-order example publishes a `cdrom` on `bus: virtio`, which their admitter rejects.

Confirm the volume survived admission unchanged before you power the VM on:

```bash
oc get vm win-server -n my-project \
  -o jsonpath='{.spec.template.spec.volumes[?(@.name=="sysprep")]}{"\n"}'
```

### Basic Windows sysprep example

The answer file itself. Save this as `unattend.xml`:

```xml
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend">
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral"
               versionScope="nonSxS"
               xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
      <ComputerName>WIN-SERVER-01</ComputerName>
      <TimeZone>Eastern Standard Time</TimeZone>
    </component>
    <component name="Microsoft-Windows-International-Core"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral"
               versionScope="nonSxS">
      <InputLocale>en-US</InputLocale>
      <SystemLocale>en-US</SystemLocale>
      <UILanguage>en-US</UILanguage>
      <UserLocale>en-US</UserLocale>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core"
               processorArchitecture="amd64"
               publicKeyToken="31bf3856ad364e35"
               language="neutral"
               versionScope="nonSxS">
      <InputLocale>en-US</InputLocale>
      <SystemLocale>en-US</SystemLocale>
      <UILanguage>en-US</UILanguage>
      <UserLocale>en-US</UserLocale>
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
          <Value>REPLACE_ME</Value>
          <PlainText>true</PlainText>
        </AdministratorPassword>
      </UserAccounts>
      <AutoLogon>
        <Enabled>true</Enabled>
        <Username>Administrator</Username>
        <Password>
          <Value>REPLACE_ME</Value>
          <PlainText>true</PlainText>
        </Password>
        <LogonCount>1</LogonCount>
      </AutoLogon>
      <FirstLogonCommands>
        <SynchronousCommand wcm:action="add">
          <Order>1</Order>
          <CommandLine>powershell -Command "Set-ExecutionPolicy RemoteSigned -Force"</CommandLine>
          <Description>Set execution policy</Description>
        </SynchronousCommand>
        <SynchronousCommand wcm:action="add">
          <Order>2</Order>
          <CommandLine>powershell -Command "Install-WindowsFeature -Name Web-Server"</CommandLine>
          <Description>Install IIS</Description>
        </SynchronousCommand>
      </FirstLogonCommands>
    </component>
  </settings>
</unattend>
```

Two parts of this file are easy to lose. Each `<component>` that uses `wcm:action` must declare the `xmlns:wcm` namespace itself; without it, setup stopped with `Windows could not parse or process unattend answer file [D:\unattend.xml]. The answer file is invalid. The error was detected at line 54 column 9`. And the `Microsoft-Windows-International-Core` component must be in the `oobeSystem` pass as well as `specialize`; with it in `specialize` only, setup stopped on the "Hi there" region page and no first-logon command ran. With both in place, a VM from a Windows Server 2022 golden image came up with the name `WIN-SERVER-01` and the `Eastern Standard Time` zone, logged on as `Administrator` with no one at the console, and served the IIS default page on port 80.
<!-- ev: windows-sysprep-run -->

This file sets an administrator password, so it goes in a Secret, not a ConfigMap:

```bash
oc create secret generic win-server-sysprep \
  --from-file=unattend.xml=./unattend.xml \
  -n my-project
```

```yaml
volumes:
- sysprep:
    secret:
      name: win-server-sysprep
  name: sysprep
```

Use `sysprep: {configMap: {name: ...}}` only when the answer file carries no credentials.

### Key sections of unattend.xml

Table: The two unattend.xml passes this page uses

| Section | Purpose | When it runs |
|---|---|---|
| `specialize` | Machine-specific settings: hostname, timezone, locale | During sysprep specialize pass |
| `oobeSystem` | User experience: admin password, auto-logon, first-run commands | During the OOBE (first boot) phase |

### Set the hostname and timezone

In the `specialize` pass:

```xml
<ComputerName>WIN-SERVER-01</ComputerName>
<TimeZone>Eastern Standard Time</TimeZone>
```

### Set the administrator password

In the `oobeSystem` pass:

```xml
<UserAccounts>
  <AdministratorPassword>
    <Value>REPLACE_ME</Value>
    <PlainText>true</PlainText>
  </AdministratorPassword>
</UserAccounts>
```

Windows' own "encoded" form is base64 of the password with `AdministratorPassword` appended, which is obfuscation, not encryption. Anyone with the file recovers the password, so the protection has to come from where the file lives.

An answer file with a password goes in a Secret, not a ConfigMap. `unattend.xml` carries the local administrator password in cleartext. Put that file in a Secret and reference it as `sysprep: {secret: {name: ...}}`. Never put it in a ConfigMap and never commit it to a repository:

```bash
oc create secret generic win-server-sysprep \
  --from-file=unattend.xml=./unattend.xml \
  -n my-project
```

To keep the password off disk, generate the file at creation time:

```bash
sed "s/REPLACE_ME/$(openssl rand -base64 18)/" autounattend.template.xml \
  | oc create secret generic win-server-sysprep \
      --from-file=unattend.xml=/dev/stdin -n my-project
```

Rotate the administrator password on first logon, and delete the Secret once setup has completed. It is read only during specialize and OOBE.

## Run first-logon commands

### Run post-setup scripts

Use `FirstLogonCommands` for one-time setup tasks:

```xml
<FirstLogonCommands>
  <SynchronousCommand wcm:action="add">
    <Order>1</Order>
    <CommandLine>powershell -File C:\setup\configure.ps1</CommandLine>
    <Description>Run configuration script</Description>
  </SynchronousCommand>
</FirstLogonCommands>
```

### A generalized image stopped at the region page

The image was a Windows Server 2022 evaluation image from the build in [38 -- Install Windows Server VMs on ROVS with VirtIO and RDP](38-windows-vms.md), booted with the answer file as a `sysprep` Secret on a `sata` CD-ROM. The first answer file set `HideEULAPage`, `HideLocalAccountScreen`, `HideOnlineAccountScreens`, `ProtectYourPC`, `AdministratorPassword`, `AutoLogon` and three `FirstLogonCommands`. The VM ran, the guest agent connected, and the screen stayed on "Hi there ... What's your home country/region?". No `FirstLogonCommands` ran.
<!-- ev: region-page-16-oct -->

The second file added an `oobeSystem` `Microsoft-Windows-International-Core` component (`en-US` for all four locale fields), `HideWirelessSetupInOOBE`, `SkipMachineOOBE` and `SkipUserOOBE`. Windows then went through setup with no input, logged on as `Administrator` and ran all three commands.

Each setting was then tested alone. Five VMs were cloned from the same image at the same time, each with the first answer file and one change. The first-logon command in each was a web request to a listener pod, so the listener's log shows which VMs got past setup. After 12 minutes:
<!-- ev: region-page-19-oct -->

Table: Whether the first-logon command ran, by change to the first answer file

| Change to the first answer file | Ran the first-logon command? |
|---|---|
| none | no |
| `Microsoft-Windows-International-Core`, `en-US` for all four fields | **yes**, within 90 s |
| `HideWirelessSetupInOOBE` | no |
| `SkipMachineOOBE` | **yes**, within 90 s |
| `SkipUserOOBE` | no |

Either the locale component or `SkipMachineOOBE` was enough. The other three did not help alone. This was one run of each. The three that did not run were not looked at on a screen, so the table says they did not run the command, not that they stopped on the region page.

A repeat did not reproduce this. Five Windows VMs were built from the same image, each with a second, localnet network interface. None ran its first-logon command, and no user logged on. The answer files, in order: the first file with the secret key `unattend.xml`; the same file with the key `autounattend.xml`; that file with `SkipMachineOOBE` added; that file with the locale component added as well; and the locale file from the earlier run with only its command changed. On a screen, the third and fourth stopped on the "Hi there" region page. The others were not looked at.
<!-- ev: region-page-20-oct-not-reproduced -->

The cause was the secret key. Windows reads `unattend.xml` from the CD-ROM after setup. It does not read `autounattend.xml`. Three VMs with only the pod network, cloned from the same image, were given an answer file under the key `autounattend.xml`: the locale file, the same with `SkipMachineOOBE`, and the same with `SkipMachineOOBE`, `SkipUserOOBE` and `HideWirelessSetupInOOBE`. All three stopped on the "Hi there" region page, and none called the listener. The setup log, `C:\Windows\Panther\setupact.log`, shows no search of the CD-ROM and ends with "No unattend file was present, skipping unattend settings passes".

A fourth clone of the same image, given an answer file with `SkipMachineOOBE` and `SkipUserOOBE` under the key `unattend.xml`, logged "Found unattend file at [D:\unattend.xml]", wrote the file its first-logon command creates, and logged on `Administrator` with no one at the console. So the second network interface was not the cause. A copy of the image with the cached `C:\Windows\Panther\unattend.xml` deleted and `sysprep /generalize /oobe` run again also failed with the key `autounattend.xml`, so that cached file was not the cause either.
<!-- ev: region-page-20-oct-cause -->

## Complete Windows VM example

A full VirtualMachine CR for a Windows Server 2022 VM with sysprep:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: win-server
  namespace: my-project
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: win-server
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
        firmware:
          bootloader:
            efi:
              secureBoot: true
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
        devices:
          disks:
          - disk:
              bus: sata
            name: rootdisk
          - cdrom:
              bus: sata
            name: sysprep
          interfaces:
          - name: default
            masquerade: {}
            model: e1000e
          inputs:
          - type: tablet
            bus: usb
            name: tablet
          tpm: {}
          rng: {}
        features:
          smm:
            enabled: true
          acpi: {}
          apic: {}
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
          name: win-server
        name: rootdisk
      - sysprep:
          secret:
            name: win-server-sysprep
        name: sysprep
```

Key Windows-specific settings:

- **firmware** and **features.smm**: UEFI with Secure Boot, which needs SMM. A Windows Server 2022 image built for UEFI does not boot without them: the same manifest with no `firmware` block started SeaBIOS, which printed `No bootable device`.
<!-- ev: windows-sysprep-run -->

- **clock/timer**: Hyper-V enlightened timers for accurate time keeping in the guest.
- **features.hyperv**: enables Hyper-V enlightenments that Windows guests use for better performance (similar to VMware's hardware-assisted virtualisation features).
- **inputs.tablet**: USB tablet device for accurate mouse tracking in VNC.
- **tpm**: emulated TPM 2.0. Required by Windows 11; on Windows Server 2022 it is needed only for features such as BitLocker and Credential Guard. The shipped `windows.2k22` preference enables it (`preferredTPM: {persistent: true}`), so include it either way, and always with `persistent: true`, or BitLocker recovery is required on every boot ([38 -- Install Windows Server VMs on ROVS with VirtIO and RDP](38-windows-vms.md)).
- **model: e1000e**: Intel e1000e NIC model. Windows has inbox drivers for this. After the VM boots, install VirtIO drivers from the VirtIO ISO and switch to `model: virtio` for better performance. Boot with the `e1000e` NIC and the `sata` disk bus first, then update the VM spec to use `virtio`.

## Cloud-init on Windows with Cloudbase-Init

Sysprep sets a Windows VM up once, at first boot. If you want a `cloudInitNoCloud` volume to work on Windows as it does on Linux, the guest needs Cloudbase-Init. You install it in the golden image.

### What the defaults did

Cloudbase-Init 1.1.8 (`CloudbaseInitSetup_Stable_x64.msi`, SHA-256 `0e7fa42e0cbc0ce7657f85730b0c6cc7afc4087a3639df0ff51a721a0be19bd5`) was installed on a clone of the Windows Server 2022 evaluation image from [38 -- Install Windows Server VMs on ROVS with VirtIO and RDP](38-windows-vms.md). The VM got the installer on a second CD-ROM, so it needed no internet. It had a `cloudInitNoCloud` volume whose user data began with `#ps1_sysnative` and wrote `C:\ci-ran.txt`.
<!-- ev: cloudbase-nocloud -->

The silent install (`msiexec /i ... /qn`) left the service `cloudbase-init` as `Stopped` with start type `Auto`. It was not `Manual`. After a reboot the service ran, and `C:\ci-ran.txt` did not exist. The log showed repeated tries to `http://169.254.169.254/openstack/latest/meta_data.json`, which timed out. The installed `cloudbase-init.conf` has no `metadata_services` line. The `cloudbase-init-unattend.conf` default list is `ConfigDriveService`, `HttpService`, `EC2Service` and `MaaSHttpService`. None of them is the NoCloud service.

### What fixed it

One change to `C:\Program Files\Cloudbase Solutions\Cloudbase-Init\conf\cloudbase-init.conf` fixed it: name the NoCloud service and the plugins that you want.

```ini
[DEFAULT]
username=Administrator
groups=Administrators
inject_user_password=true
config_drive_raw_hhd=true
config_drive_cdrom=true
config_drive_vfat=true
bsdtar_path=C:\Program Files\Cloudbase Solutions\Cloudbase-Init\bin\bsdtar.exe
mtools_path=C:\Program Files\Cloudbase Solutions\Cloudbase-Init\bin\
verbose=true
debug=true
log_dir=C:\Program Files\Cloudbase Solutions\Cloudbase-Init\log\
log_file=cloudbase-init.log
local_scripts_path=C:\Program Files\Cloudbase Solutions\Cloudbase-Init\LocalScripts\
check_latest_version=false
metadata_services=cloudbaseinit.metadata.services.nocloudservice.NoCloudConfigDriveService
plugins=cloudbaseinit.plugins.common.sethostname.SetHostNamePlugin,cloudbaseinit.plugins.common.userdata.UserDataPlugin
allow_reboot=false
stop_service_on_exit=false
```

After the next boot the log said `Metadata service loaded: 'NoCloudConfigDriveService'`. Cloudbase-Init ran the user data (`User_data script ended with return code: 0`). `C:\ci-ran.txt` held the text. The computer name became the VM name (`CBI-1`). Cloudbase-Init found the data on a disk, not on a drive letter: the log says `ISO9660 disk found on <Disk: \\.\PHYSICALDRIVE1>`. Windows showed no volume labelled `cidata`. That is why `config_drive_raw_hhd=true` matters.

Cloudbase-Init logged warnings that `config_drive_raw_hhd`, `config_drive_cdrom` and `config_drive_vfat` are deprecated. They still worked on 1.1.8.

Set the service to start at boot with `sc config cloudbase-init start= auto`. On a fresh 1.1.8 install it already was `Auto`, so this only matters if your image build changes it.

### Seal the image with sysprep, then clone it

The same installer (1.1.8, same SHA-256) and the same Windows Server 2022 image were used. The installer, the two config files and a `SetupComplete.cmd` were on a CD-ROM. `SetupComplete.cmd` wrote `C:\setupcomplete-ran.txt` and made a web request to a listener pod. The build VM's first-logon command installed the MSI, copied `cloudbase-init.conf` and an identical `cloudbase-init-unattend.conf` into the `conf` folder, copied `SetupComplete.cmd` to `C:\Windows\Setup\Scripts\`, and ran sysprep with the answer file that Cloudbase-Init installs, `conf\Unattend.xml`.
<!-- ev: cloudbase-clone -->

Red Hat's command for generalizing a Windows image is `sysprep.exe /generalize /shutdown /oobe /mode:vm` ([Red Hat: Generalize a Windows VM image](https://github.com/openshift/openshift-docs/blob/main/modules/virt-generalizing-windows-sysprep.adoc)). The command below has no `/mode:vm`. Microsoft says `/mode:vm` generalizes a disk for redeployment on the same VM or hypervisor with the same hardware profile, and that the only extra switches it takes are `/reboot`, `/shutdown` and `/quit` ([Microsoft: Sysprep command-line options](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/sysprep-command-line-options)). Cloudbase-Init's flow passes `/unattend`, so it cannot also use `/mode:vm`. The clones here booted and ran Cloudbase-Init without it.

Two clones of the same Windows Server 2022 image were generalized from an answer file's first-logon command, one with `/mode:vm` and one without. They shut down after 80 and 110 seconds. A clone of each disk then booted with a new answer file that set a computer name. Both took the name and logged on `Administrator` with no one at the console, 51 and 55 seconds after `Running`. Each was one run. Neither used `/unattend`, which Microsoft says cannot be combined with `/mode:vm`.
<!-- ev: sysprep-mode-vm-run -->
<!-- ev: sysprep-mode-vm -->

Two things stopped sysprep, and neither is in Cloudbase-Init's own steps:

- **With the full path in quotes, sysprep showed its usage text and waited.** The command was `sysprep.exe /generalize /oobe /shutdown /unattend:"C:\Program Files\Cloudbase Solutions\Cloudbase-Init\conf\Unattend.xml"`, started from PowerShell. The VM stayed `Running` for 14 minutes. Run from the `conf` folder with a plain name, `/unattend:Unattend.xml`, sysprep took the arguments.
- **Then sysprep stopped at validation.** `C:\Windows\System32\Sysprep\Panther\setupact.log` said `Package Microsoft.MicrosoftEdge.Stable_155.0.4283.62_neutral__8wekyb... Failed to remove apps for the current user: 0x80073cf2`. This command removed the package, and the next run worked:

```powershell
Get-AppxPackage -AllUsers *MicrosoftEdge.Stable* | Remove-AppxPackage -AllUsers
```

The VM stopped about one minute after sysprep started its generalize phase.

Two VMs were then cloned from the stopped disk. Each had only a `cloudInitNoCloud` volume: no `sysprep` Secret. The user data wrote `C:\ci-ran.txt` and made a web request.

- **Cloudbase-Init ran the user data in both clones** about one minute after the VMs were created. At that point both clones had the same generated computer name, `WIN-ECPGAHMS8H9`.
- **`SetupComplete.cmd` ran in both clones** about 35 seconds later. By then the computer names were the VM names, `CBI-CLONE1` and `CBI-CLONE2`.
- The clones went through Windows setup with no answer file from outside. `conf\Unattend.xml` did that.

The clones were not looked at on a screen. The account of the clones comes from what they sent to the listener.

## VMware comparison summary

Table: Approximate mapping from VMware concepts to KubeVirt, for orientation, not an IBM statement

| VMware concept | KubeVirt equivalent |
|---|---|
| Guest OS Customization Spec (Linux) | cloud-init `cloudInitNoCloud` volume with `userData` |
| Guest OS Customization Spec (Windows) | `sysprep` volume referencing a ConfigMap or Secret keyed `unattend.xml`, attached as a `cdrom` |
| Customization spec: hostname | cloud-init `hostname` / sysprep `ComputerName` |
| Customization spec: static IP | cloud-init `bootcmd` with `nmcli` commands |
| Customization spec: DNS | cloud-init `nmcli` DNS settings / sysprep DNS settings |
| VMware Tools | `qemu-guest-agent` package (install via cloud-init `packages`) |
| Post-deploy script | cloud-init `runcmd` / sysprep `FirstLogonCommands` |

## Summary

- **cloud-init**: Linux first-boot configuration: users, SSH keys, packages, network, scripts.
- **cloudInitNoCloud**: the volume type for delivering cloud-init data to the VM.
- **bootcmd**: runs early, every boot. Use it for network configuration with `nmcli`.
- **runcmd**: runs once on first boot. Use it for application setup and service configuration.
- **QEMU guest agent**: the counterpart of VMware Tools. Install it with cloud-init `packages`.
- **sysprep**: Windows first-boot configuration via unattend.xml.
- **`sysprep` volume**: the volume type that delivers `unattend.xml` to Windows, as a CD-ROM built from a ConfigMap or Secret. Not `cloudInitConfigDrive`: Windows setup does not read an OpenStack config drive, and the answer file is silently ignored. The field is `secret: {name: ...}`, never `secretName`, which the API server prunes.
- **`secretRef`**: the field for putting cloud-init data in a Secret, keyed `userData`. Not `userDataSecretRef`, which does not exist: the API server prunes it, and if the volume also has inline `userData` it does so silently.

## Where these come from

- [Red Hat: Generalize a Windows VM image](https://github.com/openshift/openshift-docs/blob/main/modules/virt-generalizing-windows-sysprep.adoc)
- [Microsoft: Sysprep command-line options](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/sysprep-command-line-options)

## Next steps

- [30 -- Create your first VM on ROVS with the console and oc](30-your-first-vm.md): create your first VM with basic cloud-init.
- [31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md): a full example of cloud-init with a static IP on localnet.
- [34 -- Create VM templates and instance types on ROVS](34-vm-templates-and-instancetypes.md): embed cloud-init in reusable templates.
