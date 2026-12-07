# Read the site name inside a ROVS VM with SMBIOS family
<!-- evidence: executed cluster=rovs-prod date=2026-10-08 note="Parts 1 to 3 (set the value, read it in a CentOS Stream 9 guest, run a NetworkManager dispatcher script on every boot) were run on one cluster. Part 4 (Windows): the Get-CimInstance line was run once, against the default family value; a custom value and the scheduled task were not. A failover between two clusters was run on 21 October 2026 (see the box before "What this does not do", and chapter 33): a Fedora 42 VM failed over and relocated back, and a dispatcher script chose its address from the family value on each side. the commands were re-run. The cluster refused the narrow patch form, and the dispatcher script needed a guard for the loopback interface." -->
<!-- style: v1 -->

Set a different SMBIOS family value on each ROVS cluster so a VM can read which cluster it runs on after a failover, with no network call and no credentials.

After a failover, a VM starts on a different cluster. It often needs to behave differently there: another DNS server, another route, another set of service addresses. This tutorial shows how the VM finds out which cluster it is on.

It builds on [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md), constraint 4: the network does not follow the VM.

The Linux steps (Steps 1 to 3) were run on one CentOS Stream 9 VM.
<!-- ev: linux-run -->

![Diagram: the same VM reads a different SMBIOS family and gets a different address on a production cluster and on a DR cluster.](images/71/smbios-family-failover.drawio.svg)

[Download the diagram](images/71/smbios-family-failover.drawio.svg) to edit it in draw.io.

The diagram shows a production cluster in `eu-de-3` and a DR cluster in `eu-de-2`. Each has its own SMBIOS family, set on the HyperConverged resource to the cluster name. The same Fedora VM, with the MAC `02:aa:00:00:00:33`, runs on the production cluster. It reads `product_family` as production, and its localnet address is `192.168.240.20/26`. After a failover with the policy `odf-dr-policy-5m` it runs on the DR cluster, reads DR, and uses `192.168.240.30/26`. A relocate back returns it to the production values. Each cluster's VPC has the subnet `192.168.240.0/26`, on VLAN 317.

## Before you begin

- A logged-in `oc` session on the cluster, as set up in [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).
- Permission to annotate the `HyperConverged` resource in `openshift-cnv`.
- A VM to read the value from.

## Terms used in this tutorial

- **SMBIOS**: a block of data that firmware gives to an operating system at boot. It holds the machine's maker, product name, version and family.
- **Family**: the SMBIOS `family` string. You can set it for the whole cluster. Each VM reads it from inside, as if it were a hardware label.
- **`jsonpatch` annotation**: an annotation on the `HyperConverged` resource. The operator copies the patch into the KubeVirt configuration.
- **NetworkManager dispatcher script**: a script that NetworkManager runs each time an interface comes up.
- **QEMU guest agent**: the way the `Get-CimInstance` line was run in the Windows VM.

## The idea

KubeVirt builds the SMBIOS block for every VM. Give each cluster its own `family` value. A VM that moves to another cluster reads a different value the next time it boots.

## Step 1: Set the value on the cluster

Check the current value first. A new cluster reports the default:

```bash
oc get kubevirt -n openshift-cnv \
  -o jsonpath='{.items[0].spec.configuration.smbios}{"\n"}'
```

```
{"family":"Red Hat","manufacturer":"Red Hat","product":"OpenShift Virtualization","version":"4.21.17"}
```

Set the family with a `jsonpatch` annotation on the `HyperConverged` resource. The operator copies the patch into the KubeVirt configuration. Use the cluster's own name as the value:

```bash
oc annotate --overwrite -n openshift-cnv hyperconverged kubevirt-hyperconverged \
  kubevirt.kubevirt.io/jsonpatch='[{"op":"add","path":"/spec/configuration/smbios","value":{"family":"<your-cluster>","manufacturer":"Red Hat","product":"OpenShift Virtualization","version":"4.21.17"}}]'
```

**Set the whole `smbios` object, and repeat the other three fields exactly as they are now.** The narrow form, with the path `/spec/configuration/smbios/family`, is refused:

```
admission webhook "validate-hco.kubevirt.io" denied the request: invalid jsonPatch in the
kubevirt.kubevirt.io/jsonpatch annotation: add operation does not apply: doc is missing
path: "/spec/configuration/smbios/family": missing value
```

The whole-object form replaces the whole `smbios` object, so the other three fields must be in it. Read them from the first command and copy them.
<!-- ev: linux-parts-1-to-3 -->

Run this once on each cluster, with a different `family` on each. Read it back:

```bash
oc get kubevirt -n openshift-cnv \
  -o jsonpath='{.items[0].spec.configuration.smbios}{"\n"}'
```

```
{"family":"<your-cluster>","manufacturer":"Red Hat","product":"OpenShift Virtualization","version":"4.21.17"}
```

!!! warning "The operator marks the cluster as tainted"
    After the annotation, the `HyperConverged` resource reports `TaintedConfiguration=True` with the message `Unsupported feature was activated via an HCO annotation`. The operator's documentation says a `jsonpatch` change is not reconciled back to the defaults, and the condition records that you made one. The cluster stayed healthy (`Available=True`, `Degraded=False`) in one run. Decide whether your support terms allow it before you do this on a production cluster.
    <!-- ev: linux-parts-1-to-3 -->

A VM that is already running does not change. After the annotation, the test VM still returned the old value. Restart the VM so that it starts again with the new value.
<!-- ev: linux-parts-1-to-3 -->

## Step 2: Read the value inside a Linux VM

The kernel exposes the value as a file. This needs no extra package:

```bash
cat /sys/class/dmi/id/product_family
```

```
<your-cluster>
```

`dmidecode` shows the same value with the rest of the block. It needs root:

```bash
sudo dmidecode -t system | awk '$1 == "Family:" {print $2}'
```

```
<your-cluster>
```

Before the annotation, the same VM reported `Red Hat`. After the annotation and a restart, it reported the lab production cluster. The manufacturer, product name and version did not change.
<!-- ev: linux-parts-1-to-3 -->

The `awk` command prints only the first word, so it works for a family value with no spaces. Use a value with no spaces, or read the sysfs file.

## Step 3: Act on the value at every boot

Do not put this in `cloud-init`. By default, `cloud-init` runs its `runcmd` steps only on the first boot of a new instance. A VM that fails over is restarted. It is not created again.
<!-- ev: cloud-init-not-tested -->

A NetworkManager dispatcher script runs each time an interface comes up, so it runs on every boot. Save this as `/etc/NetworkManager/dispatcher.d/10-site-config` and make it executable. This version writes a log line. Replace the log line with the `nmcli` changes your site needs:

```bash
#!/bin/bash
[ "$2" = "up" ] || exit 0
case "$1" in lo) exit 0 ;; esac

SITE=$(dmidecode -t system 2>/dev/null | awk '$1 == "Family:" {print $2}')

case "$SITE" in
  <your-cluster>)
    logger -t site-config "site $SITE: interface $1 is up"
    # site-specific changes go here, for example:
    # nmcli device modify "$1" ipv4.dns "192.0.2.53"
    ;;
  *)
    logger -t site-config "unknown family '$SITE': no site configuration applied"
    ;;
esac
```

```bash
chmod +x /etc/NetworkManager/dispatcher.d/10-site-config
```

The `lo` line is not in the original method. NetworkManager runs the script for the loopback interface too. Without that line, a command such as `nmcli device modify` runs against `lo` as well. The run showed both interfaces:

```
$ sudo journalctl -t site-config --no-pager -b
Oct 08 02:14:14 site-probe site-config[744]: site <your-cluster>: interface lo is up
Oct 08 02:14:14 site-probe site-config[766]: site <your-cluster>: interface eth0 is up
```

After a restart, the log line appeared on its own. The guest ran SELinux in Enforcing mode, and the script was not blocked.
<!-- ev: linux-parts-1-to-3 -->

Test the script before you trust it. Bring the connection up by hand and read the log:

```bash
sudo nmcli connection up "System eth0"
sudo journalctl -t site-config -n 5 --no-pager
```

## Step 4: Read the value in a Windows VM

On a Windows Server 2022 VM, the `Get-CimInstance` line in this step was run once, through the QEMU guest agent. It returned `Red Hat`, the cluster's default family value: `oc get kubevirt ... -o jsonpath='{.spec.configuration.smbios}'` showed `"family":"Red Hat"`, and the `HyperConverged` resource had no `jsonpatch` annotation. So the command reads the SMBIOS family.
<!-- ev: windows-run -->

Windows exposes the same value through WMI:

```powershell
(Get-CimInstance -ClassName Win32_ComputerSystem).SystemFamily
```

## A failover and a relocate back

A failover between two clusters was run with a different `family` value on each cluster (its own cluster name), set as in Step 1. The clusters were a production cluster (eu-de-3) and a DR cluster (eu-de-2), in separate VPCs. Each VPC had a subnet with the same range, `192.168.240.0/26`, and a floating VNI on VLAN 317. The reserved IP was `192.168.240.20` on production and `192.168.240.30` on the DR cluster.

A Fedora 42 VM (imported from a registry) had its own MAC, `02:aa:00:00:00:33`, on a localnet network. It had no address in its definition. A script like the one in Step 3, saved by cloud-init, read `/sys/class/dmi/id/product_family` and wrote the address for that family. It reads sysfs, not `dmidecode`; the image had no need of root for this. The VM was protected with the `odf-dr-policy-5m` policy ([81 -- Protect a ROVS virtual machine with ODF Regional DR](81-regional-dr-protect-a-vm.md#step-4-protect-a-vm)).

| Step | Family the guest read | Address on the localnet interface | Result |
|---|---|---|---|
| Running on production | the lab production cluster | `192.168.240.20/26` | Reached the VPC gateway |
| After failover (`Running` 74 s after the patch) | the lab DR cluster | `192.168.240.30/26` | Reached the DR gateway, 3 of 3. The script had replaced the production address, which the disk still held. The MAC was unchanged and a file written before the last sync was there. |
| After relocate back | the lab production cluster | `192.168.240.20/26` | Reached the gateway, 2 of 2. A file written on the DR side was there. |

Table: One failover and one relocate back of a Fedora 42 VM

<!-- ev: dr-run -->

This was one run of each step. The two addresses were in the same range, so it does not show a change of subnet. On each start the localnet interface had no IPv4 address for about two minutes, although the script had written the profile within seconds of boot. The log showed NetworkManager trying DHCP on the interface (`Wired connection 1`) first.

## What this does not do

- **It is a label, not a security boundary.** Anyone with a shell in the VM can read the value.
- **It applies to the whole cluster.** You cannot give one VM its own value this way.
- **It does not move any address.** The VM learns where it is. It still needs the target cluster's network objects to exist. See [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md), constraint 4.
- **One failover and one relocate were run, with one VM.** The results are in the section "A failover and a relocate back".
<!-- ev: limits -->

## Remove the annotation

Remove the annotation to go back to the defaults:

```bash
oc annotate -n openshift-cnv hyperconverged kubevirt-hyperconverged kubevirt.kubevirt.io/jsonpatch-
```

The KubeVirt configuration returned to `"family":"Red Hat"` and the `TaintedConfiguration` condition went away. Restart each VM to make it read the default again.
<!-- ev: linux-parts-1-to-3 -->

## Next steps

- [70 -- Isolate a RackWare DR site on IBM Cloud with the RMM](70-rackware-dr-network-isolation.md): isolate the DR site from the source network.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md): the RackWare disaster recovery design.

## Where these come from

- The `jsonpatch` annotation, and the fact that it is not reconciled back: [HyperConverged cluster configuration, "jsonpatch Annotations"](https://github.com/kubevirt/hyperconverged-cluster-operator/blob/main/docs/cluster-configuration.md#jsonpatch-annotations).
