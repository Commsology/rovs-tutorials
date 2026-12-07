# Route a Layer 2 network out with a Juniper vSRX VM on ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-10-22 note="One vSRX 3.0 VM (Junos 25.2R1.9, UEFI image, 2 vCPU, 4 GiB) between a localnet network on VLAN 190 and a Layer 2 network, with one Fedora VM behind it. The configuration was loaded at first boot from juniper.conf on a CD-ROM built from a Secret. The client reached 1.1.1.1 (40 of 40) and https://www.ibm.com through the vSRX, and the vSRX session table showed the source NAT. A change committed after first boot survived a restart with the CD-ROM still attached. A live migration lost 3 of 900 pings sent at 0.2 s. Two other ways to load the configuration were tried and did not work; the reason was read in the vSRX's own boot scripts. Not run: the BIOS image, routing without NAT, inbound traffic, IPsec, a chassis cluster, Secure Boot, a throughput test, and a restart after a real expiry. The licence end was tested by moving the clock: forwarding stopped at expiry and came back after a restart." -->
<!-- style: v1 -->

A VM on a Layer 2 network has no route out. This page gives it one with a Juniper vSRX VM, with one leg on a VPC subnet and one on the Layer 2 network.

The vSRX is Juniper's virtual SRX firewall. It translates the addresses of the VMs behind it. The same pattern with BSDRP is in [72](72-bsdrp-router-vm.md), and with a Linux VM in [73](73-linux-router-vm.md). This page uses the same network design. The new parts are the vSRX image and how to give it its configuration.

The NAT, restart and live migration results on this page are from one run, with Junos 25.2R1.9 (`junos-vsrx3-uefi-x86-64-25.2R1.9.qcow2`), with a Fedora container disk for the client. The licence end was tested separately; see [The licence](#the-licence).
<!-- ev: run-scope -->

![Diagram: a vSRX between a VPC subnet and a Layer 2 network, with a client VM behind it.](images/74/single-vsrx.drawio.svg)

[Download the diagram](images/74/single-vsrx.drawio.svg) to edit it in draw.io.

The diagram shows the vSRX between a VPC subnet and a Layer 2 network. From left to right: the internet, the public gateway and the VPC subnet 10.250.2.0/24, which is on VLAN 190 and has gateway 10.250.2.1. The vSRX's ge-0/0/0 is 10.250.2.10, on a VNI with MAC 02:00:01:D5:50:E5, and it translates to that address. fxp0 goes to the pod network, for management only. ge-0/0/1 is 10.19.0.1 on the Layer 2 network 10.19.0.0/24 (a ClusterUserDefinedNetwork with IPAM disabled). The client VM is 10.19.0.10 with its default route via 10.19.0.1.

## Terms used in this tutorial

- **vSRX**: Juniper's virtual SRX firewall.
- **Junos**: the name used on this page for the vSRX's configuration syntax (`juniper.conf` is in Junos syntax), the commands run on the vSRX (Junos commands) and its release number (Junos 25.2R1.9).
- **VNI** (virtual network interface): the VPC interface that carries the address `10.250.2.10` and a MAC address. The VPC delivers frames for that MAC only.
- **Layer 2 network**: a ClusterUserDefinedNetwork with IPAM disabled. The localnet network is the one on VLAN 190.
- **Source NAT**: the vSRX translates the addresses of the VMs behind it. The reply went back to the VNI address.
- **Bootstrap ISO**: an ISO image with a file called `juniper.conf` in its root, which the vSRX reads at first boot.

## The design

A vSRX on KVM maps its network adapters in order. **The first adapter is `fxp0`, the management port. The second is `ge-0/0/0`. The third is `ge-0/0/1`.** ([Juniper: Requirements for vSRX on KVM](https://www.juniper.net/documentation/us/en/software/vsrx/vsrx-consolidated-deployment-guide/vsrx-kvm/topics/concept/security-vsrx-system-requirement-with-kvm.html), Table 8.) So the order of the interfaces in the `VirtualMachine` decides which network each Junos interface is on.

## Part 1: The VPC side

| Item | Value used |
|---|---|
| Subnet | `vsrx-north-subnet`, `10.250.2.0/24` in `eu-de-3`, with the public gateway |
| Security group | `vsrx-north-sg`: all inbound from `10.250.0.0/22`, all outbound |
| VNI | `vsrx-north-vni`, address `10.250.2.10`. Both flags at their defaults: spoofing `false`, infrastructure NAT `true` |
| Cluster attachment | `ibmcloud ks vni attach baremetal --cluster-id <id> --vni <vni-id> --vlan 190 --auto-delete` |

Table: VPC resources used for the vSRX

The vSRX translates, so the VNI needs no special flag ([52](52-multi-network-vm-topologies.md#when-each-vni-flag-is-needed-measured)).

The VNI showed no MAC address until it was attached. After the attachment:

```
$ ibmcloud ks vni ls --cluster-id <id>
VNI ID       Worker Node     IP Address    MAC Address         VLAN   Floating   Auto-delete
02d7-9b6e…   …-000003dc      10.250.2.10   02:00:01:D5:50:E5   190    yes        yes
```

The VNI commands are in [14](14-vni-and-vlan-attachments.md).

## Part 2: The two networks

The same as [72](72-bsdrp-router-vm.md#part-2-the-two-networks), with VLAN 190 and namespace `vsrx-test`: a localnet network `vsrx-north` and a Layer 2 network `vsrx-south`, both with `ipam: {mode: Disabled}`.

## Part 3: The image

Juniper publishes the vSRX as a qcow2 file. There are two: one that boots with BIOS and one that boots with UEFI. This run used the UEFI one. The file is 705 MiB. Its virtual size is 18 GiB.

```bash
qemu-img info junos-vsrx3-uefi-x86-64-25.2R1.9.qcow2     # virtual size: 18 GiB
virtctl image-upload dv vsrx-image-uefi -n vsrx-test --size=20Gi \
  --storage-class=ocs-storagecluster-ceph-rbd --access-mode=ReadWriteMany \
  --volume-mode=block --image-path=junos-vsrx3-uefi-x86-64-25.2R1.9.qcow2 --insecure
```

The upload took 9 minutes 10 seconds from a workstation. The VM clones this DataVolume. You need a Juniper account to download the image.

## Part 4: The configuration

### Give it juniper.conf on a CD-ROM, at first boot

Juniper documents a bootstrap ISO for KVM: a file called `juniper.conf`, in Junos syntax, in the root of an ISO image ([Juniper: Load an Initial Configuration on a vSRX with KVM](https://www.juniper.net/documentation/us/en/software/vsrx/vsrx-consolidated-deployment-guide/vsrx-kvm/topics/task/security-vsrx-kvm-bootstrap-config.html)). KubeVirt builds such an ISO from a Secret. Each key in the Secret becomes a file.

```bash
oc create secret generic vsrx-bootstrap -n vsrx-test --from-file=juniper.conf=juniper.conf
```

The `juniper.conf` used here:

```
system {
    host-name vsrx-rovs;
    root-authentication {
        ssh-ed25519 "<your public key>";
    }
    management-instance;
    services {
        ssh {
            root-login allow;
        }
    }
    name-server {
        161.26.0.11;
    }
}
interfaces {
    fxp0 {
        unit 0 {
            family inet {
                dhcp;
            }
        }
    }
    ge-0/0/0 {
        unit 0 {
            family inet {
                address 10.250.2.10/24;
            }
        }
    }
    ge-0/0/1 {
        unit 0 {
            family inet {
                address 10.19.0.1/24;
            }
        }
    }
}
routing-options {
    static {
        route 0.0.0.0/0 next-hop 10.250.2.1;
    }
}
security {
    nat {
        source {
            rule-set trust-to-untrust {
                from zone trust;
                to zone untrust;
                rule snat-all {
                    match {
                        source-address 10.19.0.0/24;
                    }
                    then {
                        source-nat {
                            interface;
                        }
                    }
                }
            }
        }
    }
    policies {
        from-zone trust to-zone untrust {
            policy allow-out {
                match {
                    source-address any;
                    destination-address any;
                    application any;
                }
                then {
                    permit;
                }
            }
        }
    }
    zones {
        security-zone trust {
            host-inbound-traffic {
                system-services {
                    ping;
                    ssh;
                }
            }
            interfaces {
                ge-0/0/1.0;
            }
        }
        security-zone untrust {
            host-inbound-traffic {
                system-services {
                    ping;
                }
            }
            interfaces {
                ge-0/0/0.0;
            }
        }
    }
}
```

The file replaces the whole factory configuration, so it must hold everything. Two lines matter on ROVS:

- **`management-instance`** puts `fxp0` in its own routing table, `mgmt_junos`. `fxp0` gets an address and a default route from the pod network by DHCP.
- **`root-authentication` with a key and no password.** This is how `virtctl ssh root@vmi/vsrx` logs in.

!!! warning "The vSRX reads `juniper.conf` on its first boot only"
    The disk must never have booted before. On this release the boot script `/etc/rc.conf.d/vmguest.compat.rc` skips the bootstrap on a vSRX that already has `/config/juniper.conf.gz`, and the first boot writes that file. Two restarts of a VM that had already booted, one with the ISO as a virtio disk and one as a CD-ROM, both left the factory configuration in place. A new VM with a new disk and the same ISO took the configuration.

### The VM

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: vsrx
  namespace: vsrx-test
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata: {name: vsrx-root}
    spec:
      source: {pvc: {namespace: vsrx-test, name: vsrx-image-uefi}}
      storage:
        storageClassName: ocs-storagecluster-ceph-rbd
        accessModes: [ReadWriteMany]
        volumeMode: Block
        resources: {requests: {storage: 20Gi}}
  template:
    spec:
      domain:
        cpu: {cores: 2}
        memory: {guest: 4Gi}
        firmware:
          bootloader:
            efi: {secureBoot: false}
        devices:
          disks:
          - {name: root, disk: {bus: virtio}, bootOrder: 1}
          - {name: config, cdrom: {bus: sata}}
          interfaces:
          - {name: mgmt, masquerade: {}, model: virtio}
          - {name: north, bridge: {}, model: virtio, macAddress: "02:00:01:D5:50:E5"}
          - {name: south, bridge: {}, model: virtio}
      networks:
      - {name: mgmt, pod: {}}
      - {name: north, multus: {networkName: vsrx-north}}
      - {name: south, multus: {networkName: vsrx-south}}
      volumes:
      - name: root
        dataVolume: {name: vsrx-root}
      - name: config
        secret: {secretName: vsrx-bootstrap}
```

The vSRX disk here is on the generic `ocs-storagecluster-ceph-rbd` class. IBM calls that class *"Supported, but not recommended for VM disks"* and recommends `ocs-storagecluster-ceph-rbd-virtualization` ([35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md)).
<!-- ev: vsrx-generic-class -->

- **2 vCPU and 4 GiB** ran. Juniper's KVM table lists 2 vCPU / 4 GB against releases of "vSRX", but not of "vSRX 3.0"; its vSRX 3.0 rows start at 9 vCPU / 16 GB.
- **The `north` interface has the VNI's MAC address.** The VPC delivers frames for that MAC only.
- **The interface order is the Junos order:** `mgmt` is `fxp0`, `north` is `ge-0/0/0`, `south` is `ge-0/0/1`.

The console log showed the two data interfaces handed to DPDK (`nic_uio0`, `nic_uio1`) and the first one renamed to `fxp0`. The bootstrap commit was stamped about 90 seconds after the `VirtualMachine` was created.

### Two ways that did not work

<!-- ev: config-load-methods -->
**A KubeVirt config drive with a `#junos-config` user data.** Juniper documents this for OpenStack ([Juniper: Use Cloud-Init in an OpenStack Environment](https://www.juniper.net/documentation/us/en/software/vsrx/vsrx-consolidated-deployment-guide/vsrx-contrail/topics/task/security-vsrx-cloud-init-support.html)). KubeVirt's `cloudInitConfigDrive` made a drive with `openstack/latest/user_data`, and the file started with `#junos-config`. The vSRX booted with its factory configuration and no `/var/log/cloud-init.log`. The reason is in the boot script: when the drive has an `openstack` folder, the vSRX runs `/etc/rc.cumulus`. That script reads `meta_data.json` for vMX values. It does not read `user_data`, and it does not look for `juniper.conf`.

What makes the vSRX run cloud-init on OpenStack was not found. The VM's SMBIOS product name on ROVS is `OpenShift Virtualization`, not an OpenStack name.

!!! note "KubeVirt limits inline user data to 2048 bytes"
    The configuration in this section is 2,144 bytes. `cloudInitConfigDrive.userData` refused it: `userdata exceeds 2048 byte limit.` The message names `UserDataSecretRef` as the field for larger data. A Secret has no such limit. The CD-ROM method uses a Secret too.

**The bootstrap ISO on a VM that had already booted.** See the warning "The vSRX reads `juniper.conf` on its first boot only" in this section.

## Part 5: The client VM

The same as the client in [73](73-linux-router-vm.md#the-client-vm), with `10.19.0.10/24` on the Layer 2 network and a default route through `10.19.0.1`. The route to `172.23.0.0/16` covers this cluster's pod network (`172.23.0.0/17`) and keeps `virtctl ssh` working.

## Part 6: What was proven

**The configuration loaded.** The prompt read `vsrx-rovs`. `show system commit` listed one commit, `by root via other`. Both data interfaces had their addresses:

```
ge-0/0/0.0              up    up   inet     10.250.2.10/24
ge-0/0/1.0              up    up   inet     10.19.0.1/24
fxp0.0                  up    up   inet     10.0.2.2/24
```

`show route` showed the default route through `10.250.2.1` in `inet.0`, and the pod network's default route through `10.0.2.1` in `mgmt_junos.inet.0`.
<!-- ev: vsrx-nat-run -->

**Management over the pod network worked.** `virtctl ssh -n vsrx-test root@vmi/vsrx -i <key>` opened the vSRX shell. `cli -c '<command>'` ran Junos commands.

**The vSRX reached the VPC and the internet.** From the vSRX: `ping 10.250.2.1` and `ping 8.8.8.8`, 3 of 3 each.

**A packet crossed the vSRX.** From the client: `ping 10.19.0.1`, 2 of 2; `ping 10.250.2.1`, 3 of 3; `ping -c 40 -i 0.5 1.1.1.1`, 40 of 40; `curl https://www.ibm.com`, HTTP 303. While the ping ran, the vSRX session table showed the translation:

```
Session ID: 55, Policy name: allow-out/4, Timeout: 2, Session State: Valid
  In: 10.19.0.10/3514 --> 1.1.1.1/40;icmp, Conn Tag: 0x0, If: ge-0/0/1.0, Pkts: 1, Bytes: 84,
  Out: 1.1.1.1/40 --> 10.250.2.10/1742;icmp, Conn Tag: 0x0, If: ge-0/0/0.0, Pkts: 1, Bytes: 84,
```

The request came in on `ge-0/0/1` from `10.19.0.10`. The reply went back to `10.250.2.10`, the VNI address.

**A restart kept a later change, with the CD-ROM still attached.** After the first boot, `set interfaces ge-0/0/1 description after-bootstrap-test` was committed. Then `virtctl restart vsrx`. After the restart (`System booted` showed the new time), the description was still there and `show system commit` still listed that commit. Juniper's page says that if the ISO stays attached, later changes are overwritten on the next reboot. On this release, on ROVS, that did not happen. That matches the first-boot-only check in Part 4. Juniper's own advice is still to remove the ISO after the first boot, and nothing here argues against it.

**Live migration worked.** `virtctl migrate vsrx` moved the vSRX from one worker to another. The migration's own record showed one second from start to end. The client sent `ping -i 0.2` to `1.1.1.1` the whole time: **897 of 900 came back.** The three lost replies were in one gap at the moment the migration ended, about 0.6 to 0.8 seconds. After the migration the vSRX ran on the worker named in `ibmcloud ks vni ls`. Before it, it ran on another worker, and traffic worked there too.
<!-- ev: vsrx-nat-run -->

## The licence

The vSRX installed a 60-day evaluation licence by itself at first boot:

```
  Virtual Appliance                     1            1           0    2026-12-16 14:07:59 UTC
  VCPU Scale                            2            2           0    2026-12-16 14:07:59 UTC
```

Source NAT and security policies worked under it.

The licence end was tested separately from the run in Part 6, on other vSRX VMs of the same image. The results of the NAT run are in [Part 6](#part-6-what-was-proven).

<!-- ev: licence-expiry -->
**What happened when the licence ended.** The 60 days were not waited out. A second vSRX (the same image, management interface only) was booted, and its clock was set to 1 January 2027 with `set date`. This tests the expiry date, not a real elapsed 60 days.

- `show system license` then showed `expired` for `Virtual Appliance` and `VCPU Scale`. The other features showed `permanent`.
- Two minor alarms appeared within 24 s: `2 VCPU Scales(292) require a license` and `Virtual Appliance(119) usage requires a license`.
- A configuration change committed (`commit complete`), SSH kept working, and the alarms were unchanged 4 minutes 45 seconds later.

**Traffic stopped when the licence ended.** Measured separately on a third vSRX of the same image with two data interfaces between a client VM and a server VM (the test has no VPC in it). With the trial licence valid, a ping through the vSRX passed (3 of 3), an HTTP request to port 8080 passed with the server seeing the vSRX's own address (source NAT), and a request to port 80 was denied by a policy. About 30 seconds after `set date` moved the clock to 1 January 2027, the licence table showed `license not installed` for `Virtual Appliance` and `VCPU Scale`, the same two alarms appeared, `show chassis fpc pic-status` showed slot 0 `Offline`, and the same checks failed: 5 of 5 pings lost, both HTTP requests timed out, and `show security flow session summary` showed no sessions. SSH to the management interface kept working. The vSRX was not restarted.

**Setting the clock back did not bring it back.** The licence stayed `not installed`, the slot stayed `Offline` and traffic stayed lost for the 4 minutes watched.

**A restart did.** After `virtctl restart`, with the clock at the real date and the licence still `not installed` and the two alarms present, slot 0 was `Online` and the checks passed again (3 of 3 pings, HTTP 200). So an expired vSRX stops forwarding while it runs, and a restart without a licence forwarded again in this run. One run. The clock was moved, not 60 days waited.

Read Juniper's licensing terms before you plan a vSRX into a design.
<!-- ev: licence-restart-after-expiry -->

## Next steps

Four high-availability designs, including Juniper's chassis cluster, are tested in [75](75-vsrx-high-availability.md).

## Where these come from

- Interface mapping and sizes: [Juniper: Requirements for vSRX on KVM](https://www.juniper.net/documentation/us/en/software/vsrx/vsrx-consolidated-deployment-guide/vsrx-kvm/topics/concept/security-vsrx-system-requirement-with-kvm.html).
- The bootstrap ISO: [Juniper: Load an Initial Configuration on a vSRX with KVM](https://www.juniper.net/documentation/us/en/software/vsrx/vsrx-consolidated-deployment-guide/vsrx-kvm/topics/task/security-vsrx-kvm-bootstrap-config.html).
- The `#junos-config` user data: [Juniper: Use Cloud-Init in an OpenStack Environment](https://www.juniper.net/documentation/us/en/software/vsrx/vsrx-consolidated-deployment-guide/vsrx-contrail/topics/task/security-vsrx-cloud-init-support.html).
- Why the config drive and the second-boot ISO were ignored: read on the running vSRX, in `/etc/rc.conf.d/vmguest.compat.rc` and `/etc/rc.cumulus` (Junos 25.2R1.9).
- The network design and the VNI rules: [72](72-bsdrp-router-vm.md), [73](73-linux-router-vm.md), [52](52-multi-network-vm-topologies.md), [14](14-vni-and-vlan-attachments.md).
