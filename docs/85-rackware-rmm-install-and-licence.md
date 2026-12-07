# Install RackWare on the RMM and apply a licence
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="Run by this series' RackWare proof of concept on rovs-test-cluster. Part 1 (build the RMM) run 18-19 September 2026, licence in use by 20 September. Part 2: OADP backup run 19 September 2026 and its record read back from the cluster on 27 September; a VirtualMachineSnapshot of the RMM was taken. NOT run: any restore (same cluster or another cluster), the snapshot rollback, and rwadm backup/restore. Part 3 (second sync node) run 23-25 September 2026." -->
<!-- style: v1 danger=2 reason="answering No to installer question 5 or 9 makes a later recovery fail; an enabled node breaks passthrough direct syncs and strands the target" -->

Install RackWare on the RMM virtual machine: download and check the 11.5 GB installer, answer its questions, send the licence request and apply it.

By the end of this page the RackWare software is installed on the RMM. It has a ZFS pool and the OpenShift rescue image, and `rwadm status` reports `stopped: rmm` because the RMM cannot start without a licence. After the licence is applied it reports `running: rmm`.

![Diagram: The RMM virtual machine at 192.168.200.10 downloads the RackWare installer from the RackWare FTP server. The installer makes the ZFS pool rwzpool and the rescue image, and a licence is then applied.](images/85/rmm-install.drawio.svg)

[Download the diagram](images/85/rmm-install.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The installer `rackware-v7.7.4.19-x86_64.sh`, checked and run in tmux.
2. The ZFS pool `rwzpool` on the second disk.
3. The rescue image `systemrescue-7.01-amd64.iso` in `/opt/iso`.
4. The licence request file, then `rwadm apply-license`.

## Terms used in this tutorial

- **RMM** (RackWare Management Module): the RackWare server that this series builds as a virtual machine on a ROVS cluster.
- **ZFS pool**: the storage on the RMM's second disk. The installer names it `rwzpool`. Without it there is nowhere to keep the images of protected machines.
- **tmux**: the terminal session the installer runs inside, so you can read each question before you answer.
- **`rw` and `rwadm`**: the RackWare command-line tools on the RMM. `rw` runs RackWare operations. `rwadm` holds the admin commands, such as `rwadm status`, `rwadm start` and `rwadm apply-license`.
- **Protected source** and **target**: a protected source is a machine that RackWare replicates. Targets are the machines it writes the copy onto. See [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md).

## Before you start

The previous page, [84 -- Build the RackWare RMM virtual machine on ROVS](84-rackware-rmm-virtual-machine.md), leaves you with the RMM virtual machine running on its VPC address, `192.168.200.10`. It answers over SSH, is registered with Red Hat, and has the packages the installer needs, with `kernel-devel` matching the running kernel.

You also need:

- RackWare FTP credentials, as `rackware_ftp_server`, `rackware_ftp_user` and `rackware_ftp_password` in `.env`.
- The SSH key `~/.ssh/rackware_key` made on the previous page.
- The VPN connected.

Table: Values this page uses

| Value | Setting |
|---|---|
| RMM address | `192.168.200.10` |
| SSH key | `~/.ssh/rackware_key` |
| Installer | `rackware-v7.7.4.19-x86_64.sh` |
| FTP release folder | `ftp://ftp.rackwareinc.com/my_releases/` |

The commands on this page write these values out literally. Change them there too.

## Download the installer

### Step 1: Put the FTP credentials on the machine

Write them into a `.netrc`, not into a command, so they never appear in the process list.

```sh
set -a && . ./.env && set +a
printf 'machine %s\nlogin %s\npassword %s\n' \
    "$rackware_ftp_server" "$rackware_ftp_user" "$rackware_ftp_password" \
  | ssh -i ~/.ssh/rackware_key root@192.168.200.10 \
        "cat > /root/.netrc; chmod 600 /root/.netrc"
```

List the releases:

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 \
    "curl -sn --list-only ftp://ftp.rackwareinc.com/my_releases/ | grep -i rackware-v"
```

**Expect:** a list of `rackware-v...` installers, including `rackware-v7.7.4.19-x86_64.sh`.

### Step 2: Download the installer

The file is about 11.5 GB. Download it onto the machine directly, not over the VPN.

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 \
    "cd /root && nohup curl -sn -O ftp://ftp.rackwareinc.com/my_releases/rackware-v7.7.4.19-x86_64.sh > /dev/null 2>&1 &"
```

Check progress from time to time:

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 "ls -l /root/rackware-v*.sh"
```

### Step 3: Verify the download before you run it

**Do not skip this.** Two downloads of this file stopped near 1.3 GB and failed their own checksums.
<!-- ev: truncated-downloads -->

The installer carries its expected payload size and checksum in its own header.

```sh
F=/root/rackware-v7.7.4.19-x86_64.sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 "
  ls -l $F
  head -c 20000 $F | LC_ALL=C grep -a -m1 -oE 'MD5=\"[0-9a-f]+\"'
  head -c 20000 $F | LC_ALL=C grep -a -m1 -oE 'filesizes=\"[0-9]+\"'
  awk 'NR<=415' $F | wc -c
"
```

For this build:

Table: Header values of the installer for this build

| What | Value |
|---|---|
| File size on disk | 11,504,378,085 |
| `filesizes` (the payload) | 11,504,368,209 |
| Header, 415 lines | 9,876 bytes |
| `MD5` | `df2a9ed6b484e96753e0b9de86195a81` |

**First check:** file size minus payload size must equal the header size. Here 11,504,378,085 − 11,504,368,209 = 9,876.

**Compute the header size. Do not assume it.** Builds have had 9,874, 9,875 and 9,876 bytes.
<!-- ev: header-size -->

**Second check:** the payload's checksum, starting at the header size plus one.

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 \
    "nohup bash -c 'tail -c +9877 $F | md5sum > /root/payload.md5' >/dev/null 2>&1 &"
```

A few minutes later:

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 "cat /root/payload.md5"
```

It must equal the `MD5` from the header. If it does not, delete the file and download it again.

## Run the installer

### Step 4: Start the installer inside tmux

The installer asks questions, and two of its defaults silently break DR. Run it inside `tmux` so you can read each question before you answer.

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 "
  chmod 755 /root/rackware-v7.7.4.19-x86_64.sh
  cd /root && tmux new-session -d -s rmm './rackware-v7.7.4.19-x86_64.sh 2>&1 | tee /root/install.log'
"
```

Read the current question:

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 "tmux capture-pane -p -t rmm | tail -25"
```

Answer it:

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 "tmux send-keys -t rmm 'Y' Enter"
```

**Expect:** first the installer verifies its own archive and unpacks it, for a few minutes. Then the questions start.

### Step 5: Answer the questions

In this order. The table gives the answers that the install used.

Table: The installer's questions and the answers used

| # | Question | Answer | Why |
|---|---|---|---|
| 1 | RackWare's licence agreement | `yes` | A legal agreement. A person must decide, not a script. |
| 2 | Microsoft's licence agreement | `yes` | A second agreement from a different company. It looks almost the same as the first. |
| 3 | Install `perl-CGI`, `epel`, `ntp` | `Y` | Required. You see `Error: Unable to find a match: epel-release`, then it installs EPEL from a URL and succeeds. That error is normal. |
| 4 | Download ISO for vCenter autoprovision (545 MB) | `N` | vCenter is not used. |
| 5 | Download ISO for Linux Cloud Images, OLVM, Openshift and KVM (765.5 MB) | **`Y`** | See the danger box after this table. |
| 6 | Days to retain log files | Enter | The default, 15. |
| 7 | GUI type | `R` | The RackWare Management Module. `Z` is an Azure self-service portal. Not in RackWare's guide. |
| 8 | New password, two times | a generated password | The password for the user `admin`. Store it in `.env`, never in a repository. Not in the guide. |
| 9 | Install and configure ZFS | **`Y`** | See the danger box after this table. |
| 10 | Add disk to RMM Storage Pool | `Y` | |
| 11 | Add, Remove or Finished | `A`, then `/dev/vdb`, then `F` | `/dev/vdb` is the 500 GB disk. **Expect** `Valid device: /dev/vdb`. Not in the guide. |
| 12 | Confirm the disk will be erased | `Y` | First make sure you point at the empty second disk. |
| 13 | Configure an NTP server | `N` | Uses `pool.ntp.org`. The machine already had working time sync. |

!!! danger "Questions 5 and 9 both default to No, and both break DR"
    **Question 5** looks almost the same as question 4, and it is the one OpenShift needs. If you answer No, everything appears correct until a recovery fails, which can be months later. The file that arrives is `systemrescue-7.01-amd64.iso`, **699 MB**, not the 765.5 MB the guide states.

    **Question 9**: without ZFS there is nowhere to keep the images of protected machines.

The ISO file that arrived after answering Yes to question 5 was 699 MB, not the 765.5 MB the question states.
<!-- ev: iso-size -->

### Step 6: Expect the firewall step to fail

A RHEL 8 cloud image has no `firewalld`, and the installer assumes it has:

```
Failed to start firewalld.service: Unit firewalld.service not found.
/opt/rackware/lib/rwadm/redhat-lib: line 707: firewall-cmd: command not found
Failed to add new zone named rmm.
```

**Expect:** the installer prints `Done.` and continues. With no local firewall nothing is blocked, so the install works. But RackWare's own port rules were never applied. If this machine later needs a host firewall, write those rules yourself.
<!-- ev: firewalld -->

### Step 7: Wait for the install to finish

About half an hour after the last question. Watch the log, not the process: a leftover shell can make the process look alive long after the install has finished.

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 "tail -3 /root/install.log; date"
```

**Expect:** `Initialization Done.`, and a log that has stopped growing.

### Step 8: Check the four things that matter

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 "
  ls -lh /opt/iso/
  zpool list
  ls /etc/rackware/
  rwadm status
"
```

**Expect** these four results:

- `systemrescue-7.01-amd64.iso` in `/opt/iso/`. Without it, recovery into OpenShift fails.
- A pool named `rwzpool`, about 496 GB, `ONLINE`.
- A file named `rwlicense_preinstall_<number>`. That is your licence request.
- `stopped: rmm`. **This is correct.** The RMM cannot start without a licence.
<!-- ev: four-checks -->

The web interface answers without a licence, because the web server runs separately:

```sh
curl -sk -o /dev/null -w "%{http_code}\n" https://192.168.200.10/
```

**Expect:** `200`.
<!-- ev: web-200 -->

Take the backup in [86 -- Back up the RackWare RMM to Object Storage with OADP on ROVS](86-back-up-the-rackware-rmm.md) **now**, before the licence is applied.

## Get a licence

### Step 9: Send the request file

```sh
scp -i ~/.ssh/rackware_key \
    root@192.168.200.10:/etc/rackware/rwlicense_preinstall_* .
```

Email it to `licensing@rackwareinc.com`, and ask for:

- **Functional type: Disaster Recovery.** A migration-only licence is not enough.
- A server limit, for example 10.
- The longest expiry they will offer.

Three things apply to the licence:

- It is generated **from this machine**. If you rebuild the machine, you need a new licence. `rwadm relicense` makes a new request file.
- It stops working if the machine is off for more than 8 days.
- Until it is applied, **nothing can be tested**. Every `rw` command fails with `Unable to connect to RMM at 127.0.0.1:12345`.

#### A used-up licence refuses a new source at the first step, discover

On an RMM `7.7.4.19` with a licence in use, `rw rmm show` printed `Total Host Captured: 10`, `Total Hosts Discovered: 10` and a licence line `0/10 remain ... Wed Nov 4 01:17:10 2026 ... Valid`. Every `rw` command also printed `WARNING: License expires after 19 day(s).` The RMM listed 14 hosts then: 4 sources and 10 targets.

`rw host discover 192.168.210.50 -n ibm5-src --os linux --type source` failed with `License limit exhausted for Discover operations. Please renew the license to continue this operation.` The command did not reach the machine. The next command, a target discover with `--source ibm5-src`, failed with `DISC_HOST_ERROR_SOURCE_NOT_FOUND`. A new source cannot start. So check `rw rmm show` **before** you build machines for a test.
<!-- ev: licence-exhausted -->

Deleting an old host did not return its slot. With `0/10 remain`, `rw host delete rackware-ol7` followed by `rw host discover 172.17.2.236 -n rackware-ol7 --os linux --type source` reported `Discovered rackware-ol7 successfully` and still showed `0/10 remain`: RackWare counted the same server once. Clones with the same hostname and SSH host key but a different name and address counted as new servers. The counters (10) and the host list (14) differ because the licence counts source servers only (RackWare's Installation Guide v1.04, section 2.4: "Targets are not counted") and deleted sources keep their slot. A target discover against an existing source on the same exhausted licence worked on 31 October 2026: `rw host discover 192.168.210.25 -n licence-probe-tgt --os linux --type target --source rackware-src` reported `Discovered licence-probe-tgt successfully`, and the counters stayed at 10 with `0/10 remain`.

### Step 10: Apply the licence when it arrives

Copy the licence file into `/etc/rackware` on the machine. Then:

```sh
ssh -i ~/.ssh/rackware_key root@192.168.200.10 "rwadm apply-license; rwadm start; rwadm status"
```

**Expect:** `running: rmm`.

## If something goes wrong

Table: Symptoms during the build, what they mean and what to do

| You see | It means | Do |
|---|---|---|
| The machine is `Running`, but SSH to `192.168.200.10` does not answer | The VPC interface is tied to one worker (`float False`), and the machine runs on another | Step 10 of [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md): detach, then attach again with `--cluster-id` |
| `--direction inbound` is refused | Direction and protocol are positional | Use the form in Step 8 of [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md): `inbound tcp ...`, and `any`, not `all` |
| `dnf repolist` is empty | The `rhel8` image is not registered | Step 6 of [84 -- Build the RackWare RMM virtual machine on ROVS](84-rackware-rmm-virtual-machine.md), or use Rocky Linux 8 (Step 2 of the same page) |
| `uname -r` and `rpm -q kernel-devel` differ | The update did not reboot into the new kernel | Reboot, then check again |
| File size minus payload size is not the header size, or the payload MD5 differs from the header | The download is truncated or damaged | Delete the file and download it again (Step 2) |
| `Error: Unable to find a match: epel-release` | Normal. The installer then installs EPEL from a URL | Continue |
| `firewall-cmd: command not found`, `Failed to add new zone named rmm.` | No `firewalld` on the RHEL 8 cloud image; RackWare's port rules are not applied | Continue. Write the port rules yourself if a host firewall is necessary |
| No `systemrescue-7.01-amd64.iso` in `/opt/iso/` | Question 5 was answered No | Recovery into OpenShift fails. Rebuild the machine and answer `Y` |
| No `rwzpool` | Question 9 was answered No | DR does not work without it. Rebuild the machine and answer `Y` |
| `Unable to connect to RMM at 127.0.0.1:12345` | No licence is applied | Steps 9 and 10 |
| `rwadm status` says `stopped: rmm` before the licence | Correct | Continue to Step 9 |
<!-- ev: troubleshooting-fixes -->

## Find your way around the RMM

RackWare's guides point at a "Rackware Product Operations document". You do not need it. The product describes itself:

```sh
rw help                     # lists all 367 commands
rw host discover --help     # every option for one command, with descriptions
rwadm                       # the admin commands, fully described
rw --json <command>         # machine-readable output, good for scripts
```

The settings for a machine that RackWare creates in OpenShift are under `rw host config-ap`:

Table: Options of `rw host config-ap`

| Option | What it sets |
|---|---|
| `--project` | The namespace to create the machine in |
| `--storage-class` | The storage class for its disks |
| `--ap-cores` | Number of CPUs |
| `--ap-memory` | Memory, in GiB |
| `--network-attachment-definition` | Which network the machine's card uses |
| `--nic` | A card with a set address, netmask, gateway and DNS |
| `--provision-disk-type` | `paravirtualized` or `sata` |
| `--vnic-attachment-type` | `virtio`, `e1000` or `e1000e` |
<!-- ev: rmm-runs-85 -->

## Where these come from

RackWare and IBM statements about the RMM follow the sources listed in [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#where-these-come-from) and [57 -- Migrate non-vSphere VMs to ROVS with RackWare RMM](57-rackware-migration.md#where-these-come-from).
<!-- ev: series-level-sources -->

## Next steps

- [86 -- Back up the RackWare RMM to Object Storage with OADP on ROVS](86-back-up-the-rackware-rmm.md) -- the backup of the RMM, taken before the licence is applied.
- [64 -- Build a RackWare DR network and Linux target on ROVS](64-end-to-end-rackware-dr-across-clusters.md) -- uses this RMM to fail machines over to a second cluster and back.
- [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md) -- Warm and Hot targets, Pilot Light with the RMM inside the cluster, and recovery points.
- [69 -- Prepare a Windows source for RackWare RMM on ROVS](69-rackware-dr-windows-sources-and-testing-a-dr-copy.md) -- protecting Windows machines, and testing a DR copy.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md) -- what these results mean for a DR design, and what it costs.
- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) -- OADP and snapshots for ordinary virtual machines.
