# Prepare a Windows source for RackWare RMM on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="Run by this series' RackWare proof of concept on rovs-test-cluster: Part 1 on 21-23 September 2026." -->
<!-- style: v1 -->

Prepare a Windows Server 2022 machine as a RackWare RMM source on ROVS: build it, add RackWare's SSH service and exclusions, and take a first image.

By the end of this page you have a Windows Server 2022 machine on OpenShift Virtualization that RackWare has discovered as a source. It has the antivirus exclusions, VSS storage and the `AppRepository` filter in place, and a first image captured **without TNG**.

![Diagram: the RackWare RMM reaches a Windows source on TCP 22 and TCP 445, behind a Windows firewall that admits only the RMM subnet.](images/69/rmm-to-windows-source.drawio.svg)

[Download the diagram](images/69/rmm-to-windows-source.drawio.svg) to edit it in draw.io.

The diagram shows the RMM at `192.168.200.10` and the source `win-src` at `192.168.200.40`. The RMM reaches the source on TCP 22, for the RackWare SSH service, and on TCP 445 (SMB), to copy `wmi.vbs`. The Windows firewall on the source admits TCP 22, TCP 445, ping and Remote Desktop from `192.168.200.0/24` only. The RackWare SSH service runs on port 22 in option B, which was run on `win-src`, and on port 2222 in option A, which `win-src` does not use. The first image is written to `/srv/images` on the RMM, in a directory named by a UUID.

## The series

- [69 -- Prepare a Windows source for RackWare RMM on ROVS](69-rackware-dr-windows-sources-and-testing-a-dr-copy.md): this page. Prepare a Windows source: build it, install RackWare's SSH service, add the antivirus exclusions, and take the first image.
- [123 -- Check a Windows image before recovery with RackWare](123-rackware-check-a-windows-image-before-recovery.md): check a Windows image on the RMM with a short script, then recover from a version made without TNG.
- [124 -- Bubble test a Hot Linux target with RackWare on ROVS](124-rackware-bubble-test-a-hot-linux-target.md): test a Hot Linux target by booting a copy of its disks on a network that can reach nothing.
- [125 -- Bubble test a Hot Windows target with RackWare on ROVS](125-rackware-bubble-test-a-windows-target.md): the same test for a Windows target, with the console and PowerShell.

!!! danger "Never recover Windows from a TNG image version"
    **On RMM `7.7.4.19`, a TNG image of Windows (an image made by a sync run with `--tng`) can hold registry hives that their own logs cannot bring up to date.** The recovered machine then stops at boot with `0x74`, or RackWare's preparation fails. This was reproduced on demand. Some TNG recoveries boot anyway, by chance. **Recover Windows only from a version made by a sync without `--tng`.** Also, a sync without TNG followed by a sync with TNG fails on `DataStore.edb` every time. [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#rpo-is-an-engine-choice) explains what TNG is and what this costs.

<!-- ev: tng-windows-recovery -->

## Terms used in this tutorial

- **RMM**: the RackWare server that holds the images and runs the `rw` commands. [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md) starts the series that builds it.
- **Source** and **target**: a source is a machine RackWare protects. A new source uses one licence slot; a target never does.
- **Hot target**: a target built before the disaster, running all the time, and updated after every sync. See [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#hot-warm-and-pilot-light-on-rovs).
- **Image** and **version**: an image is a directory on the RMM under `/srv/images/`, named by a UUID, with one `.img` file for each volume. Each sync adds a version to it. A recovery with no `--version` uses the newest version.
- **Stage 1** and **stage 2**: stage 1 is a sync from a source into an image. Stage 2 is a sync from an image onto a target.
- **TNG**: a RackWare sync option, selected with `--tng`. A TNG sync prints `[TNG Delta Sync]` next to the volume. [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#rpo-is-an-engine-choice) explains what it is.
- **VSS**: RackWare takes a VSS snapshot of each volume of a Windows source. `vssadmin` sets the storage for it.
- **SMB**: the protocol on TCP port 445 that the RMM needs to reach a Windows source, to copy `wmi.vbs`.
- **WinPE**: RackWare's WinPE shows on the console during a Windows recovery. It boots with Secure Boot on.
- **Bubble test**: a test of a Hot target that does not touch it. You boot a copy of its disks on a network that can reach nothing.

## What this page covers

This page is the first of four that cover jobs the RackWare DR procedures in [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) assume are already done. It prepares a Windows Server 2022 machine as a RackWare source, and takes its first image **without TNG**.

The results on this page are for RackWare RMM `7.7.4.19`. The RMM, the sources and the targets were in the same ROVS cluster. RackWare takes no part in the bubble tests in [124 -- Bubble test a Hot Linux target with RackWare on ROVS](124-rackware-bubble-test-a-hot-linux-target.md) and [125 -- Bubble test a Hot Windows target with RackWare on ROVS](125-rackware-bubble-test-a-windows-target.md). Behaviour differs between RMM builds; do not carry these results to another one.

<!-- ev: windows-and-bubble-runs -->

## Results of the runs

On a Windows Server 2022 Standard Evaluation machine (`10.0.20348`, `win-src`) the runs gave these results:

| | Result |
|---|---|
| Machine start to key-based SSH | About 4 minutes |
| RackWare's SSH service, installed from `cmd.exe` | Exit 0, first time |
| **First capture, 14.2 GB, without TNG** | **762 s with the antivirus exclusions, 1,827 s without them** |
| Later sync, nothing changed | 181 s with the exclusions, 816 s without |

Table: Results on `win-src`

<!-- ev: part1-results -->

### Before you start

- The RMM is built and reachable. See [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md).
- The source's address is reserved on the cluster network, as in [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md#step-4-reserve-the-targets-address), Part 1 step 4.
- `.env` holds `WIN_ADMIN_PASSWORD`. The cluster has the generalized Windows Server 2022 image. The image used here was `sku-sc-win2k22`.
- **A new source uses one licence slot.** Targets never use one. Deleting a host does not return its slot. Registering the same server again, with the same name and address, is free. On the RMM used here, all 10 slots were in use.
<!-- ev: part1-setup -->

Two rules apply before anything else:

1. **Never pass `--tng` for a Windows source.** See the danger box at the top of this page.
2. **Do not stop Microsoft's OpenSSH over SSH.** That removes your own way in. Step 3 does the stop and the install in one script for that reason.

### Values

```sh
RMM=192.168.200.10   RMM_CIDR=192.168.200.0/24
SRC=win-src          SRC_IP=192.168.200.40
NS=rackware-spike
IMG=win-src-IMG3
FILTER=/opt/rackware/win-apprepository.filter
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }        # run on the RMM
```

### Step 1: Build the Windows machine

Use Windows Server 2022, EFI, 2 cores and **6 GiB** of memory, and a disk of at least 40 GiB. **4 GiB was not enough.** Secure Boot can be on: RackWare's WinPE boots with it on.
<!-- ev: part1-setup -->

Render the setup file outside any repository. **It holds the administrator password in clear text.** The template is `unattend.xml.tmpl` from [64 -- Build a Windows target on a DR cluster with RackWare on ROVS](120-rackware-build-a-windows-target-on-the-dr-cluster.md#step-5-render-the-windows-setup-file), Part 4 step 5.

```sh
set -a && . ./.env && set +a
RMMKEY=$(ssh -i $KEY root@$RMM cat /root/.ssh/id_rsa.pub) MYKEY=$(cat $KEY.pub) \
WIN_ADMIN_PASSWORD="$WIN_ADMIN_PASSWORD" python3 - <<'PY'
import os
t = open('unattend.xml.tmpl').read()
for k, v in {'__HOSTNAME__': 'win-src', '{{PASSWORD}}': os.environ['WIN_ADMIN_PASSWORD'],
             '__KEY1__': os.environ['RMMKEY'].strip(), '__KEY2__': os.environ['MYKEY'].strip(),
             '__MGMT_CIDR__': '192.168.200.0/24'}.items():
    t = t.replace(k, v)
open('/tmp/unattend.xml', 'w').write(t)
PY
oc create configmap win-src-sysprep -n $NS --from-file=unattend.xml=/tmp/unattend.xml
rm -f /tmp/unattend.xml
```

**The ConfigMap key must be `unattend.xml`.** With `autounattend.xml` only, the machine stops at the "Hi there" screen and does not say why.

The template keeps the Windows firewall on. It admits TCP 22, TCP 445, ping and Remote Desktop from `__MGMT_CIDR__` only. **RackWare needs TCP 445 as well as SSH**, to copy `wmi.vbs`.

Build the machine from a definition like the one in [64 -- Build a Windows target on a DR cluster with RackWare on ROVS](120-rackware-build-a-windows-target-on-the-dr-cluster.md#step-6-build-the-machine), Part 4 step 6, with your own name, namespace, MAC and network, and the `sysprep` volume pointing at `win-src-sysprep`. This page does not show `win-src`'s own machine definition.

Wait for key-based SSH, from the RMM:

```sh
until ssh -i $KEY root@$RMM "ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
      Administrator@$SRC_IP hostname" 2>/dev/null | grep -qi win-src; do sleep 20; done; date -u +%T
```

Key-based SSH answered after about 4 minutes. If nothing answers after 20 minutes, look at the machine's console before you change anything. Do not use `ping` to decide: a new Windows Server blocks it.
<!-- ev: part1-setup -->

Then remove the password from the cluster. Take the `sysprep` volume off the machine **first**, then delete the ConfigMap, as in [64 -- Build a Windows target on a DR cluster with RackWare on ROVS](120-rackware-build-a-windows-target-on-the-dr-cluster.md#step-8-remove-the-password-from-the-cluster), Part 4 step 8.

### Step 2: Check that the RMM can reach TCP 22 and 445

```sh
r "ssh -o StrictHostKeyChecking=no Administrator@$SRC_IP hostname"
r "timeout 5 bash -c '(echo > /dev/tcp/$SRC_IP/445) && echo 445-open || echo 445-shut'"
```

The output shows the hostname and `445-open`. If 445 is shut, discovery fails later with `Cannot copy wmi.vbs script onto host because TCP port 445 looks blocked.`

## Install RackWare's SSH service

### Step 3: Install RackWare's SSH service

**This is not optional.** RackWare's RMM v7.7 Planning guide, §7.3.2, requires it on every Windows origin. Without it, discovery fails with errors that look like product defects.

RackWare's service takes port 22, so Microsoft's `sshd` must be stopped and disabled first. **Do the stop and the install in one script, from the machine's console, never over SSH.** The installer is on the RMM at `/opt/rackware/utils/winbash/rwsshdservice-msi/amd64/RWSSHDService_x64.msi`. Copy it to `C:\Windows\Temp`. Then run this **from `cmd.exe`, not PowerShell**:

```bat
msiexec /quiet /i C:\Windows\Temp\RWSSHDService_x64.msi ^
    TARGETDIR="C:\Program Files\" PORT="22" RMMSSHKEY="<the RMM public key>"
```

Leave out `SVCUSERNAME` and `PASSWORD`, so that the service runs as `SYSTEM`.
<!-- ev: sshd-port-2222 -->

In one run, the install exited 0. In PowerShell, check the installation:

```powershell
(Get-ItemProperty HKLM:\SOFTWARE\Rackware).Version     # 2.2.0
Test-Path "C:\Program Files\Rackware-winutil"          # True
```

From the RMM, the host key has changed. Clear it with `r "ssh-keygen -R $SRC_IP"`. RackWare's service then reports `OpenSSH_10.4`; Microsoft's reported `8.1`.

## Protect and register the source

### Step 4: Add the antivirus exclusions

**Do this before the first sync.** Without the exclusions, Defender scans every file that RackWare reads. On `win-src` a sync with nothing changed took 816 s without them and 181 s with them. Nothing in RackWare warns you.

<!-- ev: part1-results -->

The lists are in the RMM v7.7 Planning guide, §7.3.3, pages 32 to 33. The PowerShell to set them is in §7.3.3.1, page 34. The guide's example is `Add-MpPreference -ExclusionProcess "rwattr.exe"`.

| Kind | Exclude |
|---|---|
| Processes | `rsync.exe`, `rwattr.exe`, `rwchangesvc.exe`, `rw_tngsync_util.exe`, `rwchangedrv.sys`, `rwsh.exe` |
| Folders and files | `C:\Windows\Temp\Rackware-winutil\`, `C:\Program Files\Rackware-winutil\`, `C:\Program Files\RackWare Inc\RWSyncModule\`, `C:\Windows\System32\rwchangesvc.exe`, `C:\Windows\System32\Drivers\RwChangeDrv.sys` |

Table: The Planning guide's lists of antivirus exclusions (6 process entries and 5 path entries; the lists on `win-src` held 10 and 6)

Check, in PowerShell on the source:

```powershell
(Get-MpPreference).ExclusionProcess
(Get-MpPreference).ExclusionPath
```

The output shows every name in the table. On `win-src` the lists held 10 process entries and 6 path entries, more than the table. If both lists are empty, this step was not done.

### Step 5: Give VSS its storage

RackWare takes a VSS snapshot of each volume. The Planning guide, §7.3.1, asks for shadow storage of at least 15% of each volume's used space, and at least 1 GB free on `C:`.

```bat
vssadmin list shadowstorage
vssadmin add shadowstorage /for=C: /on=C: /maxsize=2560MB
vssadmin list writers
```

The output shows `Successfully added the shadow copy storage association`, and every writer `[1] Stable`. On `win-src` the first command answered `No items found that satisfy the query.` The value `2560MB` was 20% of `win-src`'s used space. Size it for your machine.

### Step 6: Register the source with RackWare

The command run on `win-src`:

```sh
r "rw host discover $SRC_IP -n $SRC --os windows --type source --ssh-only
   rw host show $SRC"
```

The output shows:

```
Deploying management framework to win-src
Management framework deployed to win-src
Examining win-src
win-src examined
Removing management framework from win-src
Management framework removed from win-src
Discovered win-src successfully
```

`rw host show` gives `Username : SYSTEM` and the SSH port. **`SYSTEM` is correct**; do not add `--user`. RackWare copies its management framework for each operation and removes it afterwards. It is not a resident agent.

## Filter the host and take the first image

### Step 7: Put the `AppRepository` filter on the host

Without this filter, a Windows recovery fails on `C:\ProgramData\Microsoft\Windows\AppRepository\...\ActivationStore.dat` with `Permission denied`, and can leave the target unable to boot. **Set the filter before the first recovery.**

<!-- ev: apprepository-filter -->

On the RMM, create `$FILTER` with this one line. The trailing backslash matches the folder:

```
- C:\ProgramData\Microsoft\Windows\AppRepository\
```

Then set the filter on the source host, so that every failover uses it:

```sh
r "rw host config-stage2 $SRC --filter-file $FILTER
   rw -j host show $SRC | grep -i -A4 filter"
```

The output shows the path under `stage2.filter_paths`. `rw host modify` has no `--filter-file` option; it answers `ERROR: Invalid option '--filter-file'`.

**The filter has a cost.** The recovered machine keeps the **target's** own package database. If the source's packaged applications differ from the target's, Windows lists a package whose files do not exist, and reports it as `Ok`. Keep a pre-built target's packaged applications the same as the source's.

### Step 8: Take the first image, without TNG

```sh
date -u +%T
r "rw host capture $SRC --image $IMG"
```

The capture of 14.2 GB (`EFI`, `C:`, `WINRE`) took 762 s with the exclusions and 1,827 s without them. The output shows `Host capture done:` with the origin and image names. It also shows `Capturing file system metadata from C:`, which is the NTFS permission pass. Then search the job log that the command printed:

<!-- ev: part1-results -->

```sh
r "grep -aE 'SYNC_ERROR|WAVE_ITEM_FAILED|Sync ended with error' /var/log/rackware/by-jobid/<jobid>.log"
```

The search returned no lines.
<!-- ev: part1-results -->

A capture into a new image moves the host to that image, with no warning. Later syncs into an older image are refused with `Attempted a stage 1 sync with unrelated source and image.`

From now on, refresh the image **without** `--tng`:

```sh
r "rw image sync $SRC --image $IMG"
```

A sync with nothing changed took 181 s, and one with 1 GB changed took 208 s. `rw host show` then reads `TNG State` `NO_TNG`. That means the last sync did not use TNG. It is the correct state.

<!-- ev: part1-results -->

Next, check the image before you recover from it ([123 -- Check a Windows image before recovery with RackWare](123-rackware-check-a-windows-image-before-recovery.md)). To fail over and back across clusters, see [64 -- Fail over and back a Windows VM with RackWare on ROVS](121-rackware-fail-over-windows-across-clusters.md#part-5-fail-a-windows-machine-over-and-back), Part 5.

## If something goes wrong, and how to stop protecting the source

| You see | It means | Do |
|---|---|---|
| `msiexec` returns 1639, and `/l*v` writes no log | It was run from PowerShell, which breaks the long key | Run it from `cmd.exe` |
| `Host at <ip> does not appear to be a Windows host: ver: 'ver"' is not recognized` | RackWare reached Microsoft's OpenSSH, not its own service | Step 3. Check the port you gave `--ssh-port` |
| `Cannot copy wmi.vbs script onto host because TCP port 445 looks blocked.` | SMB from the RMM is blocked | Open TCP 445 from the RMM's subnet |
| You lost SSH during Step 3 | Microsoft's `sshd` was stopped from an SSH session | Recover from the console. Run the stop and the install in one script from the console |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | RackWare's service replaced Microsoft's on port 22 | `r "ssh-keygen -R $SRC_IP"` |
| A sync with nothing changed takes about 13 minutes | The antivirus exclusions are missing | Step 4 |
| `SYNC_ERROR_TNG_APPLY_DELTA` on `DataStore.edb` | A `--tng` sync followed a sync without it | Do not use `--tng`. The next sync without it is a full sync |
| `Sync validation failed: Attempted a stage 1 sync with an unknown image.` | There is no image with that name yet | Use `rw host capture` first. There is no `rw image create` |

Table: Symptoms, causes and actions

<!-- ev: part1-troubleshooting -->

### Stop protecting the source

```sh
r "rw host delete $SRC
   rw image delete $IMG"
oc delete vm $SRC -n $NS
```

Then remove its virtual network interface and reserved address. **Deleting the host does not return its licence slot.**

## Where these come from

The RackWare document this page cites is the RMM v7.7 Planning guide (§7.3.1, §7.3.2, §7.3.3 and §7.3.3.1).
<!-- ev: series-level-sources -->

## Next steps

Check the image before you recover from it: [123 -- Check a Windows image before recovery with RackWare](123-rackware-check-a-windows-image-before-recovery.md).
