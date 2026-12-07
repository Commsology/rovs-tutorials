# Build a Windows target on a DR cluster with RackWare
<!-- evidence: executed cluster=rovs-dr date=2026-09-27 source-cluster=rovs-test-cluster rmm=7.7.4.19 note="run by this series' RackWare proof of concept on these two clusters, 25 September 2026,; the DR namespace, both targets and the secondary CUDN were read back from rovs-dr on 2026-09-25" -->
<!-- style: v1 -->

Copy a Windows Server 2022 image to the DR cluster, build a Windows target from it on the DR network and register that target with RackWare RMM.

By the end of this page you have a Windows Server 2022 target on the DR cluster, on the DR network, with RackWare's SSH service on port 2222, registered with RackWare, and no password left on the cluster.

This is Part 4 of a series. It starts from the DR network, namespace and kubeconfig that Part 1 builds on [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md), which also has the series list and the diagram of both clusters. Every time on this page comes from a same-region link, so the times are a best case. The warning on [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) says why.

![Diagram: the DR cluster pulls a Windows image from a VirtualMachineExport on the source cluster into a DataVolume, builds win-dr2 from it, and the RMM reaches it over SSH.](images/120/windows-image-pull.drawio.svg)

[Download the diagram](images/120/windows-image-pull.drawio.svg) to edit it in draw.io.

The diagram shows two clusters. On the source cluster, in the namespace `rackware-spike-dr`, the DataVolume `win2k22-golden` is cloned from the generalized Windows image. The `VirtualMachineExport` `win2k22-golden` gives a URL ending `disk.img.gz`, with its token in the secret `win2k22-export-token`. On the DR cluster, in the namespace `rackware-dr2`, the secret `win2k22-export-header` holds the token as an HTTP header. The DataVolume `win2k22-golden` pulls `disk.img.gz` from the export URL. It builds the VM `win-dr2` at `192.168.210.21` on `cudn-rackware-dr2`. The RMM at `192.168.200.10` reaches the VM over SSH on ports 22 and 2222.

## Terms used in this tutorial

- **RMM**: RackWare's management machine. Here it stays on the source cluster, holds the images, and reaches the DR targets over SSH.
- **Image**: RackWare's copy of a source, held on the RMM. A failover recovers the image, not the live machine.
- **Failover group**: the RackWare object that drives a failover and names a source's target. Failover is driven by a failover group, not by the DR policy.
- **CUDN** (ClusterUserDefinedNetwork): a network object. The DR network here is a secondary CUDN on a localnet, scoped to one namespace.
- **VNI** (virtual network interface): a VPC interface that holds one machine's address and MAC.

## Part 4: A Windows Target on the DR Cluster

You end with a Windows Server 2022 target on the DR cluster, on the DR network, with RackWare's SSH service on port 2222, registered with RackWare, and no password left on the cluster.

The image copy took 2m 48s, and the machine reached SSH in 4m 16s.
<!-- ev: part-4-timings -->

Before you start, finish [Part 1 steps 1 to 3](64-end-to-end-rackware-dr-across-clusters.md#part-1-a-dr-network-and-a-linux-target): kubeconfig, subnet, security group, namespace, network.

A cluster does not come with a Windows image. The DR cluster's `win2k22` DataSource was empty. Building the target from the same template as the source's also keeps the first recovery small, because RackWare finds Windows' own files already there. [39 -- Build a golden image on ROVS and publish it as a DataSource](39-golden-images-and-datasources.md) covers the image objects.

### Values

```sh
SRC_CTX=<source cluster context>          # from: oc config get-contexts
SRC_NS=rackware-spike-dr                  # a namespace of yours on the source cluster
GOLDEN=sku-sc-win2k22                     # the generalized Windows image there
DR_KCFG=~/.kube/<your-dr-cluster>/admin.kubeconfig
NS=rackware-dr2
WIN_IP=192.168.210.21
RMM=192.168.200.10   RMM_CIDR=192.168.200.0/24
KEY=~/.ssh/rackware_key
```

### Step 1: Clone the image into your own namespace on the source cluster

This makes the export run in your namespace, not in the shared images namespace.

```sh
oc --context $SRC_CTX apply -f - <<EOF
apiVersion: cdi.kubevirt.io/v1beta1
kind: DataVolume
metadata: {name: win2k22-golden, namespace: $SRC_NS}
spec:
  source: {pvc: {name: $GOLDEN, namespace: openshift-virtualization-os-images}}
  storage:
    resources: {requests: {storage: 20Gi}}
    storageClassName: ocs-storagecluster-ceph-rbd-virtualization
    volumeMode: Block
EOF
oc --context $SRC_CTX get dv win2k22-golden -n $SRC_NS -w     # until Succeeded
```

### Step 2: Export it, with a token nobody sees

```sh
TOK=$(openssl rand -hex 24)
oc --context $SRC_CTX create secret generic win2k22-export-token -n $SRC_NS --from-literal=token="$TOK"
oc --context $SRC_CTX apply -f - <<EOF
apiVersion: export.kubevirt.io/v1beta1
kind: VirtualMachineExport
metadata: {name: win2k22-golden, namespace: $SRC_NS}
spec:
  tokenSecretRef: win2k22-export-token
  source: {apiGroup: "", kind: PersistentVolumeClaim, name: win2k22-golden}
EOF
URL=$(oc --context $SRC_CTX get vmexport win2k22-golden -n $SRC_NS -o json |
      jq -r '.status.links.external.volumes[0].formats[]|select(.format=="gzip")|.url')
echo $URL
```

The output shows an address ending `disk.img.gz`. If it is empty, wait for the export to reach `Ready`.

### Step 3: Import it on the DR cluster

The token travels as an HTTP header, from a secret.

```sh
export KUBECONFIG=$DR_KCFG
oc create secret generic win2k22-export-header -n $NS \
  --from-literal=header="x-kubevirt-export-token: $TOK"
oc apply -f - <<EOF
apiVersion: cdi.kubevirt.io/v1beta1
kind: DataVolume
metadata: {name: win2k22-golden, namespace: $NS}
spec:
  source:
    http:
      url: "$URL"
      secretExtraHeaders: [win2k22-export-header]
  storage:
    resources: {requests: {storage: 20Gi}}
    storageClassName: ocs-storagecluster-ceph-rbd-virtualization
    volumeMode: Block
EOF
oc get dv win2k22-golden -n $NS -w     # progress shows N/A for gzip; wait for Succeeded
```

The import of the 20 GiB image took 2m 48s. Then delete the export and both token secrets straight away:

```sh
oc --context $SRC_CTX delete vmexport win2k22-golden -n $SRC_NS
oc --context $SRC_CTX delete secret win2k22-export-token -n $SRC_NS
oc --context $SRC_CTX delete dv win2k22-golden -n $SRC_NS
oc delete secret win2k22-export-header -n $NS
unset TOK
```

### Step 4: Reserve the target's address

As [Part 1 step 4](64-end-to-end-rackware-dr-across-clusters.md#step-4-reserve-the-targets-address), with `--name vni-win-dr2 --rip-address $WIN_IP --rip-name rip-win-dr2`. Read the MAC after the attach.

### Step 5: Render the Windows setup file

It holds the administrator password in clear text. Render it outside any repository and delete it once the ConfigMap exists.

This is the template that was run. Save it as `unattend.xml.tmpl`.

??? example "unattend.xml.tmpl"
    ```xml
    <?xml version="1.0" encoding="utf-8"?>
    <unattend xmlns="urn:schemas-microsoft-com:unattend">
      <settings pass="specialize">
        <!-- ComputerName MUST be here. In oobeSystem it is silently ignored and the
             machine keeps its random WIN-XXXXXXXXXXX name. -->
        <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64"
                   publicKeyToken="31bf3856ad364e35" language="neutral"
                   versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
          <ComputerName>__HOSTNAME__</ComputerName>
          <TimeZone>UTC</TimeZone>
        </component>
      </settings>
      <settings pass="oobeSystem">
        <component name="Microsoft-Windows-International-Core" processorArchitecture="amd64"
                   publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
          <InputLocale>0809:00000809</InputLocale>
          <SystemLocale>en-GB</SystemLocale>
          <UILanguage>en-US</UILanguage>
          <UserLocale>en-GB</UserLocale>
        </component>
        <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64"
                   publicKeyToken="31bf3856ad364e35" language="neutral"
                   versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
          <UserAccounts>
            <AdministratorPassword>
              <Value>{{PASSWORD}}</Value>
              <PlainText>true</PlainText>
            </AdministratorPassword>
          </UserAccounts>
          <AutoLogon>
            <Password>
              <Value>{{PASSWORD}}</Value>
              <PlainText>true</PlainText>
            </Password>
            <Enabled>true</Enabled>
            <LogonCount>1</LogonCount>
            <Username>Administrator</Username>
          </AutoLogon>
          <OOBE>
            <HideEULAPage>true</HideEULAPage>
            <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>
            <NetworkLocation>Work</NetworkLocation>
          </OOBE>
          <FirstLogonCommands>
            <SynchronousCommand wcm:action="add">
              <Order>1</Order>
              <Description>Let the RMM in on port 22 only. The firewall stays ON.</Description>
              <CommandLine>powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "New-NetFirewallRule -DisplayName RackWare-SSH -Direction Inbound -Protocol TCP -LocalPort 22 -RemoteAddress __MGMT_CIDR__ -Action Allow; New-NetFirewallRule -DisplayName RackWare-SMB -Direction Inbound -Protocol TCP -LocalPort 445 -RemoteAddress __MGMT_CIDR__ -Action Allow; New-NetFirewallRule -DisplayName RackWare-ping -Direction Inbound -Protocol ICMPv4 -IcmpType 8 -RemoteAddress __MGMT_CIDR__ -Action Allow"</CommandLine>
            </SynchronousCommand>
            <SynchronousCommand wcm:action="add">
              <Order>2</Order>
              <Description>Remote Desktop, so there is a way in when SSH is not enough</Description>
              <CommandLine>powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -Value 0; Enable-NetFirewallRule -DisplayGroup 'Remote Desktop'; Set-NetFirewallRule -DisplayGroup 'Remote Desktop' -RemoteAddress __MGMT_CIDR__"</CommandLine>
            </SynchronousCommand>
            <SynchronousCommand wcm:action="add">
              <Order>3</Order>
              <Description>Install and start OpenSSH Server</Description>
              <CommandLine>powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Get-WindowsCapability -Online -Name OpenSSH.Server* | Add-WindowsCapability -Online; Set-Service sshd -StartupType Automatic; Start-Service sshd"</CommandLine>
            </SynchronousCommand>
            <SynchronousCommand wcm:action="add">
              <Order>4</Order>
              <Description>Authorised keys for the RMM and the administrator</Description>
              <CommandLine>powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$f='C:\ProgramData\ssh\administrators_authorized_keys'; Set-Content -Path $f -Value @('__KEY1__','__KEY2__') -Encoding ascii; icacls $f /inheritance:r /grant Administrators:F /grant SYSTEM:F"</CommandLine>
            </SynchronousCommand>
            <SynchronousCommand wcm:action="add">
              <Order>5</Order>
              <Description>Marker, so a target that merely boots is not mistaken for a success</Description>
              <CommandLine>powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Set-Content C:\WINDOWS-TARGET-MARKER 'built as a RackWare target'"</CommandLine>
            </SynchronousCommand>
          </FirstLogonCommands>
        </component>
      </settings>
    </unattend>
    ```

Render it, load it, and delete the rendered copy:

```sh
set -a && . ./.env && set +a          # holds WIN_ADMIN_PASSWORD
OUT=$(mktemp)
RMMKEY=$(ssh -i $KEY root@$RMM cat /root/.ssh/id_rsa.pub) MYKEY=$(cat $KEY.pub) OUT=$OUT \
WIN_ADMIN_PASSWORD="$WIN_ADMIN_PASSWORD" python3 - <<'PY'
import os
t = open('unattend.xml.tmpl').read()
for k, v in {'__HOSTNAME__': 'win-dr2', '{{PASSWORD}}': os.environ['WIN_ADMIN_PASSWORD'],
             '__KEY1__': os.environ['RMMKEY'].strip(), '__KEY2__': os.environ['MYKEY'].strip(),
             '__MGMT_CIDR__': '192.168.200.0/24'}.items():
    t = t.replace(k, v)
open(os.environ['OUT'], 'w').write(t)
PY
oc create configmap win-dr2-sysprep -n $NS --from-file=unattend.xml=$OUT
rm -f $OUT
```

`__MGMT_CIDR__` is the RMM's subnet, not the DR subnet: Windows' firewall admits SSH, SMB and ping from that range only. The ConfigMap key must be `unattend.xml`, not `autounattend.xml`. [38 -- Install Windows Server VMs on ROVS with VirtIO and RDP](38-windows-vms.md) has the `sysprep` volume type.

### Step 6: Build the machine

The machine uses EFI with Secure Boot, 2 cores, 6 GiB, a 40 GiB disk cloned from the imported image, and one `bridge` card on `cudn-rackware-dr2` carrying the MAC from step 4. This is the manifest that was run:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: win-dr2
  namespace: rackware-dr2
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: win-dr2-root
    spec:
      source:
        pvc:
          name: win2k22-golden
          namespace: rackware-dr2
      storage:
        resources:
          requests:
            storage: 40Gi
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  template:
    metadata:
      labels:
        kubevirt.io/domain: win-dr2
    spec:
      architecture: amd64
      domain:
        cpu:
          cores: 2
        devices:
          disks:
          - bootOrder: 1
            disk:
              bus: sata
            name: rootdisk
          - cdrom:
              bus: sata
            name: sysprep
          inputs:
          - bus: usb
            name: tablet
            type: tablet
          interfaces:
          - name: net-0
            bridge: {}
            model: virtio
            macAddress: "<MAC from step 4>"
        features:
          acpi: {}
          apic: {}
          smm: {}
        firmware:
          bootloader:
            efi:
              secureBoot: true
        machine:
          type: pc-q35-rhel9.6.0
        memory:
          guest: 6Gi
        resources: {}
      networks:
      - name: net-0
        multus:
          networkName: cudn-rackware-dr2
      volumes:
      - name: rootdisk
        dataVolume:
          name: win-dr2-root
      - name: sysprep
        sysprep:
          configMap:
            name: win-dr2-sysprep
```

Save it as `win-dr2.yaml`, set the MAC, then wait for SSH:

```sh
oc apply -f win-dr2.yaml
until ssh -i $KEY root@$RMM "ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
      Administrator@$WIN_IP hostname" 2>/dev/null | grep -qi win-dr2; do sleep 20; done; date -u +%T
```

SSH answered after 4m 16s. If nothing arrives after 20 minutes, look at the machine's console before changing anything.

### Step 7: Install RackWare's SSH service on port 2222

RackWare gets 2222; Microsoft's OpenSSH stays on 22 for you. The installer, `RWSSHDService-default-2222.msi`, comes from RackWare's FTP site, folder `/my_releases`; copy it to `/root/` on the RMM first.

```sh
ssh -i $KEY root@$RMM '
  K=$(cat /root/.ssh/id_rsa.pub)
  printf "@echo off\r\nmsiexec /quiet /i C:\\Windows\\Temp\\RWSSHDService-default-2222.msi TARGETDIR=\"C:\\Program Files\\\" PORT=\"2222\" RMMSSHKEY=\"%s\"\r\necho msiexec exit code: %%ERRORLEVEL%%\r\nnetsh advfirewall firewall add rule name=\"RackWare SSHD 2222\" dir=in action=allow protocol=TCP localport=2222 remoteip=192.168.200.0/24\r\n" "$K" > /root/rwsshd.cmd
  scp -q /root/RWSSHDService-default-2222.msi /root/rwsshd.cmd Administrator@'$WIN_IP':C:/Windows/Temp/
  ssh Administrator@'$WIN_IP' "C:\\Windows\\Temp\\rwsshd.cmd"
  rm -f /root/rwsshd.cmd
  sleep 5; ssh -o StrictHostKeyChecking=accept-new -p 2222 SYSTEM@'$WIN_IP' hostname'
```

The output shows `msiexec exit code: 0`, `Ok.` from the firewall rule, and `win-dr2` from port 2222. The key goes through a `.cmd` file because 570 characters do not survive a command line.

### Step 8: Remove the password from the cluster

Remove the setup volume from the machine first, then the ConfigMap.

```sh
oc patch vm win-dr2 -n $NS --type json -p '[
  {"op":"test","path":"/spec/template/spec/domain/devices/disks/1/name","value":"sysprep"},
  {"op":"remove","path":"/spec/template/spec/domain/devices/disks/1"},
  {"op":"test","path":"/spec/template/spec/volumes/1/name","value":"sysprep"},
  {"op":"remove","path":"/spec/template/spec/volumes/1"}]'
oc delete configmap win-dr2-sysprep -n $NS
```

The `test` operations stop the patch if the disk order is not what you expect.

### Step 9: Register it with RackWare

```sh
ssh -i $KEY root@$RMM "rw host discover $WIN_IP -n win-dr2 --os windows --type target \
                        --ssh-port 2222 --ssh-only"
```

The output shows `Discovered win-dr2 successfully`.

A first recovery onto this empty target, without a failover group, took 785 s, against 724 s on one cluster. The extra minute is in the copy; Windows' first boot, about 6 minutes, is the same on either cluster. That run was:

```sh
rw image sync win-src-IMG3 --target win-dr2 --filter-file /opt/rackware/win-apprepository.filter
```

It also changed `win-src`'s own target to `win-dr2`. Set it back afterwards with `rw host modify win-src --target <usual target>`.

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [121 -- Fail over and back a Windows VM with RackWare on ROVS](121-rackware-fail-over-windows-across-clusters.md) -- Part 5 fails a Windows machine over and back.
