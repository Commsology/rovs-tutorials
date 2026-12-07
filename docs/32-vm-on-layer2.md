# Create a VM on a Layer 2 CUDN overlay network on ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-09-18 -->
<!-- style: v1 -->

Create a VM on a Layer 2 CUDN, an overlay network stretched across all cluster nodes, give it a static address with cloud-init, and check what it can reach.

A Layer 2 CUDN does not map to a VPC subnet directly, unlike localnet. External connectivity is provided by the router pod pattern in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md).

Two VMs on a `role: Secondary` Layer 2 CUDN with `ipam.mode: Disabled`, in two different namespaces on two different workers, produced the VM manifest, the cloud-init, the boot behaviour and every VM-to-VM result in this tutorial.
<!-- ev: l2-run -->

The router pod is not built in this tutorial. The page shows what a Layer 2 VM does when the router is absent, which is the state you are in the first time you run this. Only the failure with no router answering was measured (Step 3). Reaching `192.168.100.1`, the VPC or the internet is described, not measured.

![Diagram: a Layer 2 CUDN holding two VMs, and a router pod, localnet gateway and VPC subnet drawn dashed because the page does not build them.](images/32/l2-with-router-pod.drawio.svg)

[Download the diagram](images/32/l2-with-router-pod.drawio.svg) to edit it in draw.io.

The diagram shows the Layer 2 CUDN `192.168.100.0/24`. It holds VM-A at `.10`, VM-B at `.11` and a router pod whose Layer 2 interface is `.1`. A Geneve overlay tunnel joins the VMs across the nodes. The router pod, the localnet gateway and the VPC subnet are drawn dashed: the page describes them but does not build them or measure them.

## Terms used in this tutorial

- **CUDN** (ClusterUserDefinedNetwork): a network the cluster defines. A **Layer 2 CUDN** is an overlay network stretched across all cluster nodes using Geneve tunnels. A **localnet** CUDN maps to a VPC subnet directly.
- **IPAM** (IP address management): with `ipam.mode: Disabled` the cluster does not allocate addresses, and the subnet range exists only in the guests' configuration.
- **NAD** (NetworkAttachmentDefinition): the object a CUDN renders into every namespace its `namespaceSelector` matches.
- **Router pod**: a pod that provides the default gateway for VMs and bridges the Layer 2 CUDN to the VPC network.
- **cloud-init**: the configuration the VM applies at boot. This tutorial uses it to set the static address.

## Before you begin

Complete these tutorials first:

- [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md): explains the Layer 2 CUDN with IPAM disabled that this tutorial uses.
- [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md): a router pod providing the default gateway for the Layer 2 network. Step 3 needs it for external connectivity.

This tutorial uses a Layer 2 CUDN named `my-layer2-cudn` that selects the namespace `my-project`. Chapter 24 creates a CUDN with a different name and selector, so create this one before Step 1. A CUDN is the cluster-wide network object that gives each namespace it selects a NetworkAttachmentDefinition. Create the namespace and the CUDN:

```bash
oc create namespace my-project
```

```yaml
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: my-layer2-cudn
spec:
  namespaceSelector:
    matchExpressions:
    - key: kubernetes.io/metadata.name
      operator: In
      values: ["my-project"]
  network:
    topology: Layer2
    layer2:
      role: Secondary
      ipam:
        mode: Disabled
```

Save the manifest as `my-layer2-cudn.yaml` and apply it:

```bash
oc apply -f my-layer2-cudn.yaml
```

## How a Layer 2 CUDN works

A Layer 2 CUDN creates an isolated broadcast domain spanning all worker nodes. VMs on this network communicate with each other using Layer 2 (Ethernet) or Layer 3 (IP) within the segment. For traffic to leave the cluster, it must be routed through a router pod that bridges the Layer 2 CUDN to a localnet CUDN.

A Layer 2 CUDN is similar to a VXLAN-backed segment in NSX-T: an isolated Layer 2 domain that spans multiple hosts without physical network configuration. The router pod acts like a Tier-1 gateway providing north-south connectivity. This comparison is an approximate mapping for orientation, not an IBM statement.

## Layer 2 compared with localnet

| Feature | Localnet | Layer 2 |
|---|---|---|
| Connectivity | Direct on VPC subnet | Isolated; needs router for external access |
| IP allocation | VPC reserved IPs | You manage the IP range |
| VPC resource cost | One VNI per VLAN attachment. A **floating** (cluster-scoped) attachment serves every worker in the zone, so one attachment covers all VMs on all workers. | One VNI for the router pod only |
| VPC security groups | Applied per VNI | Applied at the router pod's VNI |
| Live migration | Works, **provided the VLAN attachment is floating** (`ibmcloud ks vni attach baremetal --cluster-id ...`). A pinned attachment leaves the VM's network behind on the source worker. **Same zone only.** | Works natively -- the Geneve overlay exists on every node, so nothing has to move with the VM. **Same zone only.** |
| Use case | VMs that need to be directly reachable on VPC | Internal workloads, application tiers, isolated environments |

Table: Localnet and Layer 2 CUDNs compared

### Live migration is same-zone on ROVS, whichever topology you pick

Neither topology changes this: on OpenShift Virtualization Service, live migration works **within a single zone only**, and cross-zone movement requires a shutdown. VNIs cannot float between zones either. Plan placement within a zone -- see [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md).

## Step 1: Verify the Layer 2 CUDN

Confirm your Layer 2 CUDN exists and is configured with IPAM disabled:

```bash
oc get clusteruserdefinednetwork my-layer2-cudn \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.message}{"\n"}{end}'
```

Expected output:

```
NetworkAllocationSucceeded=True Network allocation succeeded for all synced nodes.
NetworkCreated=True NetworkAttachmentDefinition has been created in following namespaces: [my-project]
```

Check the conditions, not just that the object exists. `oc get clusteruserdefinednetwork` prints only name and age on 4.21, with nothing about whether the network was created ([24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md#check-the-cudn)).

The spec shows `ipam.mode: Disabled`. `subnets` **must be absent** when IPAM is disabled; the CRD rejects the combination. The subnet range you use (for example, `192.168.100.0/24`) exists only in the guests' configuration. OVN does not know the range.

## Step 2: Create the VM

The VM disk uses the storage class **`ocs-storagecluster-ceph-rbd-virtualization`** with `ReadWriteMany` and `volumeMode: Block`. This is the class VM disks must use on ROVS. The generic `ocs-storagecluster-ceph-rbd` class is not a VM class, and access mode does not tell them apart, because the generic class grants `ReadWriteMany` as well ([35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#why-not-the-generic-class)).

Save the following as `layer2-vm.yaml`:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: layer2-vm
  namespace: my-project
spec:
  runStrategy: Always
  dataVolumeTemplates:
  - metadata:
      name: layer2-vm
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
          - name: l2-net
            bridge: {}
            model: virtio
          rng: {}
        memory:
          guest: 4Gi
      networks:
      - name: l2-net
        multus:
          networkName: my-project/my-layer2-cudn
      volumes:
      - dataVolume:
          name: layer2-vm
        name: rootdisk
      - cloudInitNoCloud:
          userData: |
            #cloud-config
            user: centos
            password: <vm-password>
            chpasswd: { expire: False }
            bootcmd:
            - nmcli -g NAME connection show | grep -qx eth0-static || nmcli connection add type ethernet con-name eth0-static ifname eth0
            - nmcli connection modify eth0-static ipv4.addresses 192.168.100.10/24
            - nmcli connection modify eth0-static ipv4.gateway 192.168.100.1
            - nmcli connection modify eth0-static ipv4.method manual
            - nmcli connection modify eth0-static ipv4.dns "161.26.0.7,161.26.0.8"
            - nmcli connection up eth0-static
        name: cloudinitdisk
```

Apply it:

```bash
oc apply -f layer2-vm.yaml
```

Applying the manifest unchanged imported the disk (`DataVolume` `Succeeded`, 100%), took the VM to `Running`, and cloud-init applied the static address: `oc get vmi` reported **192.168.100.10**, the address the cloud-init data in the manifest sets.
<!-- ev: vm-run -->

The CUDN reported exactly the two conditions Step 1 tells you to check:

```
NetworkCreated=True NetworkAttachmentDefinition has been created in following namespaces: [my-project]
NetworkAllocationSucceeded=True Network allocation succeeded for all synced nodes.
```

The console shows the interface as a **Bridge** attached to the CUDN by its `namespace/name`:

![The VirtualMachine's Network interfaces tab. One row: name l2-net, model virtio, Network "my-project/my-layer2-cudn", a green connected icon, Type Bridge, and a MAC address.](images/32/vm-network-interface.jpg)

### The network section

```yaml
networks:
- name: l2-net
  multus:
    networkName: my-project/my-layer2-cudn
```

The multus `networkName` references the Layer 2 CUDN. Like localnet, the VM uses bridge mode to connect directly to the network.

### The static address in cloud-init

```yaml
bootcmd:
- nmcli -g NAME connection show | grep -qx eth0-static || nmcli connection add type ethernet con-name eth0-static ifname eth0
- nmcli connection modify eth0-static ipv4.addresses 192.168.100.10/24
- nmcli connection modify eth0-static ipv4.gateway 192.168.100.1
- nmcli connection modify eth0-static ipv4.method manual
- nmcli connection modify eth0-static ipv4.dns "161.26.0.7,161.26.0.8"
- nmcli connection up eth0-static
```

The gateway (`192.168.100.1`) is the router pod's IP on the Layer 2 CUDN. All traffic leaving the Layer 2 segment goes through this router.

!!! danger "Guard `nmcli connection add` in `bootcmd` -- it is not idempotent"
    **`bootcmd` runs on every boot**, and a bare `nmcli connection add` creates a *new* profile each time rather than updating the existing one. After a single restart of a VM built with a bare `nmcli connection add` in `bootcmd`, the cloud-init log and the profile list showed:
    <!-- ev: bootcmd-duplicate -->

    ```
    [   66.528521] cloud-init[1015]: Warning: There is another connection with the
      name 'eth0-static'. Reference the connection by its uuid
      '0000001b-0000-4000-8000-00000000001b'
    ```

    ```
    $ nmcli -g NAME,UUID connection show
    eth0-static:0000001c-0000-4000-8000-00000000001c
    lo:0000001d-0000-4000-8000-00000000001d
    System eth0:0000001e-0000-4000-8000-00000000001e
    eth0-static:0000001b-0000-4000-8000-00000000001b
    ```

    Two profiles had the same name after one reboot, and one more is added on every subsequent boot. Which one NetworkManager activates is then decided by autoconnect priority and ordering, not by you. That is why the first line of the preceding block ends with the `grep -qx eth0-static ||` guard: it creates the profile only if none of that name exists. With the guard, a VM had one `eth0-static` profile after two restarts.
    <!-- ev: static-address-guarded-bootcmd -->

    `runcmd` also avoids the duplicate, because it runs on the first boot only. But then nothing activates `eth0-static` after a restart, and the address waits for the image's DHCP profile to give up: 283 to 284 s after each restart in one run, against 82 s with the guarded `bootcmd`. [31 -- Connect a ROVS VM to a VPC subnet with a localnet network](31-vm-on-localnet.md#after-a-restart-the-address-takes-about-5-minutes-to-return-when-runcmd-sets-it) has the times, and [33 -- Give a ROVS VM a DHCP address and a MAC address on a localnet network](33-vm-with-dhcp-and-mac.md) shows `networkData`, which needs no `nmcli` and brought the address back in 21 to 22 s. Those runs were on a Layer 2 secondary network with no IPAM on one cluster. Separately, `runcmd` runs after `packages:` and `bootcmd` runs before it, which matters for other reasons: see [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md).

### DNS servers

The DNS servers must be addresses of DNS infrastructure that is reachable through the router. Options:

- IBM Cloud private DNS (`161.26.0.7`, `161.26.0.8`) if the router forwards to VPC.
- An IBM Cloud DNS Services **custom resolver** in the VPC. See [19 -- Resolve ROVS VM names with IBM Cloud DNS Services](19-ibm-cloud-dns-for-vms.md), which is the route to use if you want your VMs to resolve names you own.
- A DNS server running on your own network, reached over the router.

Adjust the DNS addresses to match your environment.

## Step 3: Verify Connectivity (Positive Case First)

Test what works before you test what does not. A VM on a Layer 2 segment that fails every test looks the same whether the network is fine and the service is down, the network is fine and cloud-init never ran, or the network is broken. A positive result first gives every later failure a meaning.

Connect to the VM:

```bash
virtctl console layer2-vm -n my-project
```

### First: is the interface configured?

```
$ ip -br addr
lo               UNKNOWN        127.0.0.1/8 ::1/128
eth0             UP             192.168.100.10/24 fe80::1f24:1321:dd32:b501/64

$ ip route
default via 192.168.100.1 dev eth0 proto static metric 100
192.168.100.0/24 dev eth0 proto kernel scope link src 192.168.100.10 metric 100
```

The cloud-init in Step 2 produced this output: `eth0` **UP** with `192.168.100.10/24`, and a default route via `192.168.100.1`. If `eth0` has no address here, cloud-init did not run or the `nmcli` commands failed. Look at the console scrollback before touching the network.

### Second: reach another VM on the same segment

These two checks need a second VM at `192.168.100.11` and a listener on port 5432 that this page does not build. Confirm the destination is listening before you test reachability to it:

```
# on 192.168.100.11
$ systemctl is-active my-listener.service
active
$ ss -ltn | grep 5432
LISTEN 0      5            0.0.0.0:5432      0.0.0.0:*
```

Then, from `192.168.100.10`:

```
$ ping -c 3 192.168.100.11
64 bytes from 192.168.100.11: icmp_seq=1 ttl=64 time=3.89 ms
64 bytes from 192.168.100.11: icmp_seq=2 ttl=64 time=0.840 ms
64 bytes from 192.168.100.11: icmp_seq=3 ttl=64 time=0.714 ms
3 packets transmitted, 3 received, 0% packet loss

$ curl -s -m 6 -o /dev/null -w "HTTP=%{http_code}\n" http://192.168.100.11:5432/
HTTP=200
```

The two VMs were in different namespaces on different workers. That is the Geneve overlay working, and it is the result that makes everything after it interpretable.

### Third: the gateway and the outside world

```
$ ping -c 2 192.168.100.1
From 192.168.100.10 icmp_seq=1 Destination Host Unreachable

$ ping -c 2 8.8.8.8
From 192.168.100.10 icmp_seq=1 Destination Host Unreachable

$ ip neigh
192.168.100.1 dev eth0 FAILED
192.168.100.11 dev eth0 lladdr 02:93:9d:63:e3:6c REACHABLE
```

The gateway did not answer, and that is the expected result: `ping -c 3 192.168.100.1` returned **100% packet loss**. No router pod had been built on this segment. A Layer 2 CUDN with IPAM disabled is an isolated segment. The address in `ipv4.gateway` is only a promise that something will be there, and until you build it, nothing is.
<!-- ev: gateway-no-answer -->

This is the result with no router pod built, which is the state before [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md). This tutorial does not show the result with a router.

### Fourth: DNS

Do not test DNS until the router works. With no route off the segment there is nothing to ask, and `nslookup` will time out, which tells you nothing the gateway ping in the third check did not.

## Tell the three failure signatures apart

Table: Three failures that look alike and what each means

| What you see | What it means |
|---|---|
| `Destination Host Unreachable`, `ip neigh` shows `FAILED` | **ARP got no reply on the segment.** Nothing holds that address. Your router pod is missing, stopped, or on a different address than you configured. |
| Hangs, then `curl` exit 28 / `Ncat: TIMEOUT.` | **Something dropped the packet.** A policy, a firewall, a black-holed route. The destination may be perfectly healthy. |
| `Connection refused` / `Ncat: Connection refused.` | **Something answered and said no.** The path works end to end; nothing is listening on that port. This is *not* enforcement. |

Reading the third as evidence of isolation is the most common way a segmentation statement turns out to be false. [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md) has the long version.

## Boot behaviour to expect

Two things happened on a VM whose only interface is a Layer 2 secondary CUDN, and neither was a fault.
<!-- ev: l2-run -->

### Boot takes about a minute longer

`NetworkManager-wait-online` cannot bring the interface to a fully-connected state without a reachable default gateway, so it runs to its timeout and fails:

```
[FAILED] Failed to start Network Manager Wait Online.
See 'systemctl status NetworkManager-wait-online.service' for details.
         Starting Cloud-init: Network Stage...
[   66.409491] cloud-init[1015]: Cloud-init v. 24.4-8.el9.1 running 'init' ...
                                 Up 66.39 seconds.
```

Cloud-init then ran normally and the VM came up correctly. If the delay matters, for example a fleet of VMs restarting after a maintenance window, `systemctl disable NetworkManager-wait-online.service` in your image removes it. Once a router pod is answering on the segment, the delay goes away on its own; the router was not built here, so the page does not show that.

### `oc get vmi` may report a link-local IPv6 address instead of yours

During boot:

```
NAME          PHASE     IP                        NODENAME
layer2-vm-b   Running   fe80::93:9dff:fe63:e36c   kube-...-000002a1
```

A minute later, the same VM:

```
NAME          PHASE     IP                        NODENAME
layer2-vm-b   Running   192.168.100.11            kube-...-000002a1
```

The address in `.status.interfaces` is whatever the interface holds at the time it is read. With no guest agent and no DHCP, that is the kernel's link-local address until cloud-init applies your static configuration. Do not read the early value as a failure, and do not script against it without waiting.

## What a Layer 2 VM Gives Up

The manifest in Step 2 gives the VM **one** interface, on a secondary CUDN, and no pod network. It is a legitimate design, and the tightest attachment surface a VM can have. The table lists the consequences, all of which were observed.

| | On a Layer 2 secondary CUDN |
|---|---|
| Cluster DNS (CoreDNS) | **No path.** See [Cluster DNS is not reachable](#cluster-dns-is-not-reachable). |
| Package installation at first boot | **No path.** `packages:` in cloud-init will fail. Bake what you need into the image, or give the VM a second interface. |
| `NetworkPolicy` | **Does not apply.** See the `NetworkPolicy` warning after this table. |
| `EgressFirewall` | **Does not apply.** See [27 -- Control VM egress with EgressFirewall and EgressIP on ROVS](27-egress-ip-and-firewall.md#does-an-egressfirewall-cover-a-secondary-cudn-no). |
| VPC security groups | Not involved; there is no VNI and no VPC presence. |
| Live migration | Works, and nothing has to move with the VM -- the overlay exists on every node. Same zone only. |

Table: What a VM on a Layer 2 secondary CUDN does not get

!!! warning "A `NetworkPolicy` in this namespace will not protect this VM"
    `deny-all-ingress` (`podSelector: {}`) was applied to the destination VM's namespace. The policy was genuinely in force: an ordinary pod in the same namespace went from `HTTP 403` to `curl` exit 28. Over the Layer 2 interface, the result was unchanged:
    <!-- ev: networkpolicy-no-effect -->

    ```
    $ ping -c 2 192.168.100.11
    2 packets transmitted, 2 received, 0% packet loss

    $ curl -s -m 6 -o /dev/null -w "HTTP=%{http_code}\n" http://192.168.100.11:5432/
    HTTP=200
    ```

    `NetworkPolicy` polices a pod's **primary** network. This is not it. `MultiNetworkPolicy` is the right resource. It is **off by default on ROVS**, and IBM says turning it on is not officially supported ([26](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)). On a cluster as delivered, your controls on this segment are the guest firewall, a router pod chokepoint, and the CUDN's own `namespaceSelector`, and that last one is all-or-nothing. [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#what-actually-polices-a-secondary-cudn-nothing) has the full result.

### Cluster DNS is not reachable

A Layer 2 VM cannot use the cluster's CoreDNS service. `dns-default` in `openshift-dns` answers on a ClusterIP, `172.21.0.10` on the cluster checked for this series. That address lives in the service network and is reachable only from inside the cluster network namespace. The router pod in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md) forwards between the overlay and a VPC subnet, not into the service network, and nothing on the overlay has a route to a ClusterIP.

This is the general rule, not a quirk of one topology: **a VM on a secondary network has no path to cluster DNS at all.** [19 -- Resolve ROVS VM names with IBM Cloud DNS Services](19-ibm-cloud-dns-for-vms.md) sets out what each topology gets instead. Pointing a Layer 2 VM at CoreDNS produces resolution timeouts that look like a routing fault and are not.

## Create several VMs on the same Layer 2 CUDN

A common pattern is to deploy several VMs on the same Layer 2 segment, for example a web server, an application server and a database, all communicating over the private Layer 2 network.

Assign each VM a unique IP in the range:

| VM | IP Address | Role |
|---|---|---|
| `web-vm` | 192.168.100.10 | Web server |
| `app-vm` | 192.168.100.11 | Application server |
| `db-vm` | 192.168.100.12 | Database |
| Router pod | 192.168.100.1 | Default gateway |

Table: Example addresses for several VMs on one Layer 2 CUDN

Each VM uses the same network section (pointing to the Layer 2 CUDN) but has a unique IP address in its cloud-init configuration. There is no need to create VNI/VLAN attachments for each VM. Only the router pod needs a VNI to bridge traffic to the VPC.

The VMs do **not** have to be in the same namespace. A CUDN renders a NAD into every namespace its `namespaceSelector` matches, and one flat L2 domain spans all of them.

Two VMs in two different namespaces reached each other with no additional configuration at all.
<!-- ev: l2-run -->

!!! warning "That is also the problem"
    One CUDN across several namespaces is one unfiltered broadcast domain across several namespaces, and **nothing in the cluster can subdivide it** -- see [What a Layer 2 VM Gives Up](#what-a-layer-2-vm-gives-up). If two tiers must not reach each other, either give them separate CUDNs, or make the tier network a **primary** UDN and use ordinary `NetworkPolicy`, which is what [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md) builds and measures.

## Troubleshooting

### VMs cannot reach each other on the Layer 2 CUDN

1. **Verify both VMs reference the same CUDN:**
   ```bash
   oc get vm layer2-vm -n my-project -o jsonpath='{.spec.template.spec.networks}'
   ```

   Output:

   ```
   [{"multus":{"networkName":"scratch-w2b-l2a/scratch-w2b-cudn-layer2"},"name":"l2-net"}]
   ```

   The `networkName` is `<namespace>/<cudn-name>`, and the namespace is the **VM's own** namespace, not some central one -- it names the NAD the CUDN rendered there.

2. **Check that the CUDN reached the namespace your VMs are in:**
   ```bash
   oc get clusteruserdefinednetwork my-layer2-cudn \
     -o jsonpath='{.status.conditions[?(@.type=="NetworkCreated")].message}'
   ```
   ```
   NetworkAttachmentDefinition has been created in following namespaces: [my-project]
   ```
   If your namespace is not in that list, the selector did not match it and there is no NAD to attach to. Equally: if a namespace you did not intend is in that list, your cluster-scoped CUDN has reached someone else's project.

3. **Verify IP addresses are on the same subnet:**
   Ensure all VMs use the same subnet mask (for example, `/24`) and are in the same IP range.

### VMs reach each other but not the internet

1. **Check the router pod is running and has IP forwarding enabled:**
   ```bash
   oc get pods -n <router-namespace> -l app=router
   ```

2. **Check the VPC route table:**
   The VPC route table must have a route for the Layer 2 subnet (`192.168.100.0/24`) pointing to the router pod's VNI.

3. **Verify the VM's gateway points to the router pod:**
   ```bash
   # Inside the VM:
   ip route | grep default
   ```

## Step 4: Clean up

The `layer2-vm` VM keeps running and keeps its disk until you delete it. Delete it:

```bash
oc delete vm layer2-vm -n my-project
```

The disk is a DataVolume that the VM's `dataVolumeTemplates` section created, so the VM owns it. Deleting the VM removes the DataVolume and its volume. Check that nothing is left:

```bash
oc get datavolume,pvc -n my-project
```

If you also created the extra VMs from the section on several VMs, delete each one the same way, using its own name and namespace:

```bash
oc delete vm <vm-name> -n <namespace>
```

The Layer 2 CUDN `my-layer2-cudn` is not removed, because the chapters that follow reuse it. A CUDN is cluster-scoped, so deleting `my-project` does not remove it. To remove it, delete every VM that uses it first, then run:

```bash
oc delete clusteruserdefinednetwork my-layer2-cudn
```
<!-- ev: cleanup-step -->


## Summary

| Concept | Summary |
|---|---|
| **Layer 2 CUDN** | An overlay L2 segment spanning all nodes and every namespace the selector matches. Two VMs, two namespaces and two workers worked with no VLAN or VNI.<!-- ev: l2-run --> |
| **Bridge mode** | VM NIC connects directly to the Layer 2 segment. |
| **Router pod** | Provides the default gateway for VMs, bridging Layer 2 to the VPC network. Not built in this tutorial. |
| **No VNI per VM** | Only the router pod needs VPC resources; VMs use the overlay network. |
| **Static IP via guarded `bootcmd`** | A bare `nmcli connection add` in `bootcmd` created a duplicate profile on every boot, so the block guards it with `grep -qx`.<!-- ev: bootcmd-duplicate --> `runcmd` avoids the duplicate, but the address then waits for DHCP after each restart. `networkData` is fastest ([33](33-vm-with-dhcp-and-mac.md)).<!-- ev: static-address-guarded-bootcmd --> |
| **Guest MTU** | 8900, set by the CNI. Do not change it. The largest working ICMP payload was 8872 ([24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md#what-a-guest-actually-gets-measured)). |
| **No in-cluster policy** | A `NetworkPolicy` shown to be in force in the namespace did not touch this interface. Guest firewall or router chokepoint only.<!-- ev: networkpolicy-no-effect --> |
| **Slower boot** | About a minute, from `NetworkManager-wait-online` failing with no reachable gateway. Expected, not a fault. |
| **DNS** | Must be routable through the router pod to reach DNS resolvers. Never cluster CoreDNS. |

Table: Summary of the Layer 2 VM tutorial

## Where these come from

The network resources and policy behaviour in this page are sourced in [21 -- Choose and configure CUDN and UDN networks on ROVS](21-understanding-cudn-and-udn.md#where-these-come-from) and [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#where-these-come-from).

## Next steps

- [61 -- Run two VMs on an isolated Layer 2 network on ROVS](61-end-to-end-layer2-isolated-vms.md): Layer 2 without a router (VMs can ping each other but cannot reach the internet).
- [33 -- Assign a ROVS VM an IP from VPC DHCP with a matching MAC](33-vm-with-dhcp-and-mac.md): use DHCP for IP assignment by matching MAC addresses to VNIs.
- [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md): advanced cloud-init configuration including package installation, SSH keys, and the QEMU guest agent.
