# Look up oc, virtctl and ibmcloud commands for ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-10 -->
<!-- style: v1 danger=2 reason="worker reload, replace and resize destroy a node and its local data, and a drain reboots or migrates every VM on it" -->

Commands for the four CLIs used on Red Hat OpenShift Virtualization Service on IBM Cloud: oc, virtctl, ibmcloud ks and ibmcloud is, with notes from use.

The node **drain** sequence, the `ibmcloud ks worker reload / replace / reboot` family, `worker-pool resize` and `cluster addon update` move or destroy shared infrastructure, and each says so where it appears.
<!-- ev: tested-on -->

![Diagram: You at a terminal use oc for the OpenShift cluster, virtctl for VM lifecycle, ibmcloud ks for the worker nodes and ibmcloud is for VPC infrastructure in your account.](images/90/cli-targets.drawio.svg)

[Download the diagram](images/90/cli-targets.drawio.svg) to edit it in draw.io.

The diagram shows which CLI acts on which part. `oc` acts on the OpenShift cluster: VMs, storage, networking and operators. `virtctl` acts on VM lifecycle, console, snapshots and migration. `ibmcloud ks` acts on the worker nodes, which IBM owns and which are not in your account. `ibmcloud is` acts on VPC infrastructure in your account: subnets, VNIs, security groups, floating IPs and load balancers.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **`oc`**: the OpenShift CLI.
- **`virtctl`**: the CLI for VM lifecycle.
- **`ibmcloud ks`**: the CLI for the cluster and its worker nodes.
- **`ibmcloud is`**: the CLI for VPC infrastructure.
- **VMI**: VM instance, a running VM.
- **VMIM**: VirtualMachineInstanceMigration, listed by `oc get vmim`.
- **DV**: DataVolume, the object that shows disk provisioning status.
- **CSV**: ClusterServiceVersion, an installed operator.
- **CUDN**: ClusterUserDefinedNetwork.
- **NAD**: NetworkAttachmentDefinition.
- **NNCP**: NodeNetworkConfigurationPolicy.
- **NNCE**: NodeNetworkConfigurationEnactment, the per-node status of a policy.
- **VNI**: virtual network interface.

## Which CLI acts on a worker node

On ROVS the worker nodes are **not provisioned in your account**. They belong to IBM. Anything that acts on a worker node, including attaching a VNI, goes through `ibmcloud ks`, not `ibmcloud is`. The `ibmcloud is bare-metal-server-*` family addresses standalone VPC bare metal servers you own, which cluster workers are not.

## oc Commands (OpenShift CLI)

### Cluster Access and Status

Table: Cluster Access and Status commands.

| Command | Description |
|---|---|
| `oc login --server=https://api.cluster.example.com:6443` | Log in to the cluster |
| `oc whoami` | Show current user |
| `oc whoami --show-server` | Show API server URL |
| `oc get nodes` | List all nodes and their status |
| `oc get nodes -o wide` | List nodes with IP addresses and OS info |
| `oc get co` | List cluster operators (all show Available=True when healthy) |
| `oc get clusterversion` | Show cluster version and update status |
| `oc project my-project` | Switch to a project |
| `oc new-project my-project` | Create a new project |
| `oc get projects` | List all projects you have access to |

### Virtual Machines

Table: Virtual Machines commands.

| Command | Description |
|---|---|
| `oc get vm` | List VMs in current project |
| `oc get vm -A` | List VMs across all projects |
| `oc get vmi` | List running VM instances |
| `oc get vmi -o wide` | List VMIs with node placement and IPs |
| `oc describe vm my-vm` | Detailed VM info (events, conditions, status) |
| `oc get vm my-vm -o yaml` | Get VM YAML for inspection or backup |
| `oc get vm -w` | Watch VM status changes in real time |
| `oc apply -f my-vm.yaml` | Create or update a VM from YAML |
| `oc delete vm my-vm` | Delete a VM and its associated resources |

### Storage

Table: Storage commands.

| Command | Description |
|---|---|
| `oc get pvc` | List persistent volume claims (VM disks) |
| `oc get pv` | List persistent volumes (cluster-wide) |
| `oc get sc` | List storage classes. VM disks belong on **`ocs-storagecluster-ceph-rbd-virtualization`** — the generic `ocs-storagecluster-ceph-rbd` is not validated by IBM for VMs. Both offer RWX, so audit by class **name** ([35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md#how-to-audit-for-it)). |
| `oc get dv` | List DataVolumes (disk provisioning status) |
| `oc get storagecluster -n openshift-storage` | Check ODF storage cluster status |
| `oc get cephcluster -n openshift-storage` | Check Ceph health |
| `oc describe pvc my-disk` | Show PVC details and events |

### Networking

Table: Networking commands.

| Command | Description |
|---|---|
| `oc get clusteruserdefinednetwork` | List ClusterUserDefinedNetworks |
| `oc describe clusteruserdefinednetwork my-cudn` | Show CUDN configuration and status |
| `oc get userdefinednetwork -A` | List UserDefinedNetworks across all namespaces |
| `oc get net-attach-def` | List NetworkAttachmentDefinitions in current project |
| `oc get net-attach-def -A` | List NADs across all namespaces |
| `oc describe net-attach-def my-nad` | Show NAD details (includes OVN config) |
| `oc get nncp` | List NodeNetworkConfigurationPolicies |
| `oc get nnce` | List NodeNetworkConfigurationEnactments (per-node status) |
| `oc describe nnce <name>` | Show enactment details (useful for debugging) |
| `oc get nns` | List NodeNetworkStates |

## oc commands for operators, add-on diagnostics and debugging

### Operators

Table: Operators commands.

| Command | Description |
|---|---|
| `oc get csv` | List installed operators (ClusterServiceVersions) |
| `oc get csv -n openshift-cnv` | Virtualisation operator status |
| `oc get sub -A` | List operator subscriptions. The only command that shows where an operator was **really** installed |
| `oc get installplan -A` | List install plans. Write it out in full -- see [`oc get ip` no longer means install plans](#oc-get-ip-no-longer-means-install-plans) |
| `oc describe csv -n openshift-cnv $(oc get csv -n openshift-cnv -o name \| grep kubevirt-hyperconverged)` | Check the virtualization operator's status. A CSV name carries its version suffix; `oc describe` will resolve a bare prefix, `oc get` will not. |

#### `oc get ip` no longer means install plans

On 4.21.27 / Kubernetes 1.34, the short name `ip` resolved to **`ipaddresses.networking.k8s.io`**, the Service CIDR allocator's objects. `oc get ip -A` printed a list of cluster service IPs, headed by the line:

```
Warning: short name "ip" could also match lower priority resource installplans.operators.coreos.com
```
<!-- ev: ip-short-name -->

It is a warning, not an error, so a script that greps that output for an install plan silently finds nothing and reports success. Use `oc get installplan -A`.

#### A CSV listed in a namespace was not necessarily installed there

OLM copies the CSV of an `AllNamespaces` operator into every namespace. In one run, `oc get csv -n openshift-operators` returned Node Maintenance *and* OpenShift Pipelines, and the same two appeared in `default`, `ibm-cert-store` and `openshift-mtv`. `oc get sub -A` lists one row per real subscription and is the answer to "who installed this".
<!-- ev: csv-copies -->

### ROVS Add-on Diagnostics

The virtualisation stack on ROVS is managed by an IBM parent operator, not by you. These are the resources to check when something in that stack looks wrong.

Table: ROVS Add-on Diagnostics commands.

| Command | Description |
|---|---|
| `oc get hyperconverged -n openshift-cnv` | The HyperConverged CR — the top-level virtualisation config |
| `oc get ibmopenshiftvirtualizations.openshiftvirt.ibm.io -n ibm-openshift-virt-operator -o yaml` | IBM's parent CR that drives the add-on |
| `oc get catalogsource custom-redhat-operators-openshiftvirt -n openshift-marketplace` | The mirrored catalogue the add-on installs from |
| `oc get pods -n openshift-nmstate` | NMState operator (pre-installed, add-on-managed) |
| `oc get csv -n openshift-operators \| grep node-maintenance` | Node Maintenance operator (pre-installed, add-on-managed) |
| `oc get nncp` | Pre-configured OVS bridge and bridge-mapping policies |

#### Three operators are IBM's, everything else is yours

OpenShift Virtualization, NMState and Node Maintenance are installed and updated by the add-on, and installing them from OperatorHub is **blocked**. Every other operator — MTV, OADP, Kasten — installs and updates normally, and you own its lifecycle.

### Debugging

Table: Debugging commands.

| Command | Description |
|---|---|
| `oc describe vm my-vm` | Show VM conditions and events |
| `oc describe pod <pod-name>` | Show pod scheduling and container status |
| `oc describe node <node-name>` | Show node conditions and resource pressure |
| `oc logs <pod-name>` | View pod logs |
| `oc logs <pod-name> -c <container>` | View logs for a specific container |
| `oc logs -f <pod-name>` | Follow logs in real time |
| `oc logs -l vm.kubevirt.io/name=my-vm` | View virt-launcher logs for a VM. Do **not** use `kubevirt.io/domain`: it is set only when the VM template carries that label, so it silently misses the VMs that do not. In one count it matched 25 of 34 launcher pods while `vm.kubevirt.io/name` matched all 34. `kubevirt.io/vm` matched **nothing at all** |
| `oc get events --sort-by=.lastTimestamp` | List events sorted by time |
| `oc get events --field-selector involvedObject.name=my-vm` | List events for a specific resource |
| `oc debug node/<node-name>` | Open a debug shell on a node |
| `oc adm top nodes` | Check node resource usage (CPU, memory) |
| `oc adm top pods` | Check pod resource usage. Exits **non-zero** while any pod in the namespace is younger than the metrics scrape interval -- `error: Metrics not available for pod .../virt-launcher-..., age: 2m29s`. Wait, or pass an explicit pod name |
| `oc cp my-file.txt <pod>:/tmp/` | Copy a file into a pod |
| `oc cp <pod>:/tmp/my-file.txt ./` | Copy a file from a pod |

<!-- ev: logs-selector -->


## virtctl Commands

### VM Lifecycle

Table: VM Lifecycle commands.

| Command | Description |
|---|---|
| `virtctl start my-vm` | Start a stopped VM |
| `virtctl stop my-vm` | Graceful shutdown |
| `virtctl stop my-vm --force --grace-period=0` | Immediate power off. **Both flags are required** -- `--force` alone fails with `Must both use --force=true and set --grace-period.` |
| `virtctl restart my-vm` | Restart a VM |
| `virtctl pause vm my-vm` | Pause a VM (freeze in place, keeps resources) |
| `virtctl unpause vm my-vm` | Unpause a paused VM |
| `virtctl migrate my-vm` | Trigger a live migration |

### Console and Remote Access

Table: Console and Remote Access commands.

| Command | Description |
|---|---|
| `virtctl console my-vm` | Open a serial console |
| `virtctl vnc my-vm` | Open a VNC graphical console |
| `virtctl -n my-project ssh user@vm/my-vm` | SSH into a VM (tunnelled through API server) |
| `virtctl -n my-project ssh user@vm/my-vm -i ~/.ssh/id_rsa` | SSH with a specific key |
| `virtctl -n my-project ssh -l user vm/my-vm` | Same, with the username as a flag |
| `virtctl port-forward vm/my-vm 8080:80` | Port-forward a local port to a VM port |

#### `virtctl ssh` requires a `vm/` or `vmi/` prefix on 4.21

The bare `user@vmname` form **no longer works**. OpenShift Virtualization 4.21 documents `virtctl -n <namespace> ssh <username>@vm/<vm_name> -i <ssh_key>` and states: "You must specify the resource type (`vmi/` or `vm/`) before the VM name."

On 4.21 the bare form is a hard error — `target must contain type and name separated by '/'`. Adding `--username`/`-l` does not help; the prefix is still required.

Source: [Virtualization 4.21 — using the virtctl ssh command](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/managing-vms#virt-using-virtctl-ssh).

### Snapshots and Images

Table: Snapshots and Images commands.

| Command | Description |
|---|---|
| `oc apply -f snapshot.yaml` | Create a VM snapshot. `virtctl` has **no `snapshot` subcommand** (checked on 1.9.0) -- use a `VirtualMachineSnapshot` object |
| `oc apply -f restore.yaml` | Restore from a snapshot, via a `VirtualMachineRestore` object |
| `oc get vmsnapshot` | List VM snapshots |
| `virtctl image-upload dv my-disk --size=20Gi --image-path=./image.qcow2` | Upload a disk image to a DataVolume |

### Migration Status

Table: Migration Status commands.

| Command | Description |
|---|---|
| `oc get vmim` | List VM instance migrations. The `VMI` column, not `NAME`, is the VM |
| `oc describe vmim <migration-name>` | Show migration details and progress |

#### A migration object is not named after the VM

In one run, `virtctl migrate scratch-w3a-vm1` created a `VirtualMachineInstanceMigration` called **`kubevirt-migrate-vm-b24c2`**, and `oc describe vmim scratch-w3a-vm1` returned `NotFound`.
<!-- ev: vmim-name -->

Take the name from the `NAME` column of `oc get vmim`, or select on the VM:

```bash
oc get vmim -o custom-columns=NAME:.metadata.name,VMI:.spec.vmiName,PHASE:.status.phase
```

A migration object you write yourself (see [92 -- Look up KubeVirt YAML and commands for ROVS VMs](92-kubevirt-api-cheatsheet.md#virtualmachineinstancemigration)) is named whatever you call it; only `virtctl`-created ones get the generated name.


## ibmcloud ks Commands (Cluster and Workers)

This is the CLI that acts on the cluster itself and on its IBM-owned worker nodes. The commands that move or destroy a node are marked where they appear.

### Clusters and Workers

Table: Clusters and Workers commands.

| Command | Description |
|---|---|
| `ibmcloud ks clusters` | List all clusters in the account |
| `ibmcloud ks cluster get --cluster CLUSTER` | Show cluster details, version and state |
| `ibmcloud ks workers --cluster CLUSTER` | List worker nodes with their IDs, zones and status |
| `ibmcloud ks worker ls --cluster CLUSTER --show-pools` | List workers and the pool each belongs to |
| `ibmcloud ks worker get --cluster CLUSTER --worker WORKER_ID` | Show one worker's details. **Needs a resource group targeted** -- see [`worker get` fails where `workers` succeeds, and the error blames the cluster](#worker-get-fails-where-workers-succeeds-and-the-error-blames-the-cluster) |
| `ibmcloud ks worker reload --worker WORKER_ID` | **Reimage** a worker at the latest patch. The fix-pack path for VPC bare metal. Deletes local data. **`reload` takes no `--cluster`** -- unlike `reboot` and `replace` -- it is addressed by worker ID alone. |
| `ibmcloud ks worker replace --cluster CLUSTER --worker WORKER_ID` | Delete a worker and provision a replacement in the same pool |
| `ibmcloud ks worker reboot --cluster CLUSTER --worker WORKER_ID` | Restart a worker node |
| `ibmcloud ks worker-pool ls --cluster CLUSTER` | List worker pools |
| `ibmcloud ks worker-pool resize --cluster CLUSTER --worker-pool POOL --size-per-zone N` | Change pool size per zone |

#### Bare metal fix packs arrive by reload, not replace

For VPC **bare metal** workers, IBM applies fix packs by **reload**. That reimages the node in place. VPC VSI workers are replaced instead — but ROVS has no VSI workers.

#### `worker get` fails where `workers` succeeds, and the error blames the cluster

On a shared ROVS test cluster with only a region targeted, `ibmcloud ks workers --cluster <your-cluster>` listed all three nodes, but `ibmcloud ks worker get --cluster <your-cluster> --worker <id>` failed with:

```
The specified cluster could not be found. If applicable, make sure that you
target the correct resource group or region. (A0006)
```

The cluster was fine and the ID was correct. Substituting the cluster **ID** for its name changed nothing. What fixed it was targeting the resource group:

```bash
ibmcloud target -r eu-de -g Default
```
<!-- ev: worker-get-a0006 -->

Read that A0006 as "target a resource group", not as "your cluster name is wrong".

!!! danger "These commands move or destroy a node"
    `worker reload`, `worker replace`, `worker reboot` and `worker-pool resize` all move or destroy a node. Note that `reload` takes no `--cluster`.
    <!-- ev: not-run-worker-commands -->

On a bare metal worker that runs ODF, `worker replace --update` deletes the server, so its OSDs are gone. The new worker joins in about 30 minutes, but its disks are not used until you remove the dead OSDs: the four OSD pods stay `Pending` and Ceph stays at 8 of 12 OSDs. Run the `ocs-osd-removal` job for the dead OSD IDs, and ODF then creates new OSDs on the new worker's disks. In one run Ceph was `HEALTH_OK` four minutes after the job started. IBM may also report `Insufficient capacity within the selected zone` and leave the worker in `provision_failed`; replacing the failed worker again worked. A `worker-pool resize` to add a fourth worker was refused the same way, and the worker stayed in `provision_failed` for 12 hours. After `worker rm` on that failed worker the pool still reported four workers per zone, so set the size back with `worker-pool resize`.
<!-- ev: worker-replace-run -->

## ibmcloud ks commands for VNIs, add-ons and flavors

### VNI Attachments

The ROVS path for giving a VM a VPC-routable address. See [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md) for the full flow.

Table: VNI Attachments commands.

| Command | Description |
|---|---|
| `ibmcloud ks vni ls --cluster-id CLUSTER_ID` | List all VNI attachments on the cluster (floating and pinned) |
| `ibmcloud ks vni ls --worker WORKER_ID` | List VNI attachments on one worker |
| `ibmcloud ks vni attach baremetal --cluster-id CLUSTER_ID --vni VNI_ID --vlan VLAN_ID` | **Floating** attachment — follows the VM between workers in the same zone |
| `ibmcloud ks vni attach baremetal --worker WORKER_ID --vni VNI_ID --vlan VLAN_ID` | **Pinned** attachment — bound to one worker |
| `ibmcloud ks vni attach baremetal ... --auto-delete` | Also delete the VNI when it leaves the cluster |
| `ibmcloud ks vni detach --cluster-id CLUSTER_ID --vni VNI_ID` | Remove a floating attachment |
| `ibmcloud ks vni detach --worker WORKER_ID --vni VNI_ID` | Remove a pinned attachment |

Notes from the CLI's own help text:

- `--vlan` accepts **1-500**. It must be unique per VPC subnet; multiple VNIs from the *same* subnet may reuse a VLAN ID.
- `--vni` must reference a VNI with **no current target**. Check the `Target` field in `ibmcloud is virtual-network-interface VNI_ID`.
- `--cluster-id` and `--worker` are mutually exclusive.

### Add-ons

Table: Add-ons commands.

| Command | Description |
|---|---|
| `ibmcloud ks cluster addon ls --cluster CLUSTER` | List enabled add-ons and their versions |
| `ibmcloud ks cluster addon get --addon openshift-virtualization --cluster CLUSTER` | Show the virtualisation add-on's state |
| `ibmcloud ks cluster addon versions --addon openshift-virtualization` | List supported add-on versions |
| `ibmcloud ks cluster addon update openshift-virtualization --cluster CLUSTER --version VERSION` | Minor add-on upgrade. Upgrade the cluster first. |

#### The virtualisation add-on cannot be disabled or configured

`openshift-virtualization` is auto-enabled on ROVS, has no configuration options, and cannot be disabled. It manages exactly three operators — OpenShift Virtualization, NMState and Node Maintenance. Patch updates arrive automatically on the `stable` channel. `addon disable` on it is not a supported action.

### Flavors

Table: Flavors commands.

| Command | Description |
|---|---|
| `ibmcloud ks flavor ls --zone ZONE --provider vpc-gen2` | List available worker flavors in a zone |
| `ibmcloud ks flavor get --flavor FLAVOR --zone ZONE --provider vpc-gen2` | Show a flavor's details |

Look for the **`openshift-vs`** tag — that is what marks a flavor as usable for a Virtualization Service worker pool.

#### The tag is only in `flavor get`, and it does not mean ODF-capable

In `eu-de-3`, `ibmcloud ks flavor ls` had no tag column at all, and its `--output json` carried no tag field either -- so you cannot filter the list by `openshift-vs`. The tag appeared only in `ibmcloud ks flavor get`, in a **`Tags`** block near the end:

```
Tags
Name
memory
openshift-vs
```

The tag is not the ODF signal. Both `mx3.metal.64x512` and `mx3d.metal.64x512` carry `openshift-vs`; only the `d` flavor has the local NVMe:

```
mx3.metal.64x512    Additional Storage: -
mx3d.metal.64x512   Additional Storage: 7.68TB, 7.68TB, 7.68TB, 7.68TB
```

<!-- ev: flavor-tag -->

So check `Additional Storage` in `flavor get`, not the flavor name and not the tag. In the `eu-de-3` run, the `bx2d.metal.96x384` flavor was not offered at all.


## ibmcloud is Commands (VPC Infrastructure)

### VPC and Subnets

Table: VPC and Subnets commands.

| Command | Description |
|---|---|
| `ibmcloud is vpcs` | List VPCs |
| `ibmcloud is vpc my-vpc` | Show VPC details |
| `ibmcloud is vpc-address-prefixes my-vpc` | Show VPC address prefixes |
| `ibmcloud is subnets` | List all subnets |
| `ibmcloud is subnets --vpc my-vpc` | List subnets in a specific VPC |
| `ibmcloud is subnet my-subnet` | Show subnet details |

### Bare Metal Servers (standalone VPC only, not cluster workers)

#### These commands cannot address a ROVS worker node

ROVS worker nodes are provisioned in IBM's account, not yours. They do not appear in `ibmcloud is bare-metal-servers`, and `ibmcloud is bare-metal-server-network-attachment-*` has no valid target for them. Use the `ibmcloud ks vni` commands in [VNI Attachments](#vni-attachments) instead. The commands in this subsection are listed only for standalone VPC bare metal servers you provisioned yourself.

Table: Commands for standalone VPC bare metal servers.

| Command | Description |
|---|---|
| `ibmcloud is bare-metal-servers` | List **standalone** bare metal servers in your account |
| `ibmcloud is bare-metal-server <bms-id>` | Show standalone bare metal server details |

### Virtual Network Interfaces (VNI)

Creating and inspecting the VNI happens here; **attaching** it happens in `ibmcloud ks`.

Table: Virtual Network Interfaces (VNI) commands.

| Command | Description |
|---|---|
| `ibmcloud is virtual-network-interfaces` | List all VNIs |
| `ibmcloud is virtual-network-interface <vni-id>` | Show VNI details (IP, subnet, MAC, security groups, `Target`) |
| `ibmcloud is virtual-network-interface-create --name NAME --vpc VPC --rip RIP_ID --sgs SG --auto-delete false` | Create a VNI bound to an existing reserved IP. `--rip` takes an **ID** and cannot be combined with `--subnet` -- established on the localnet chain ([14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md)), and note IBM's published example shows the two together |
| `ibmcloud is virtual-network-interface-create --name NAME --vpc VPC --subnet SUBNET --rip-address ADDR --rip-name NAME --rip-auto-delete true --sgs SG --auto-delete false` | Create a VNI and its reserved IP in one command; the address is released with the VNI |
| `ibmcloud is virtual-network-interface-update <vni-id> --allow-ip-spoofing true` | Enable IP spoofing. Needed only by a router that forwards without NAT ([52 -- Build multi-NIC VM networks and VNF routers on ROVS](52-multi-network-vm-topologies.md#when-each-vni-flag-is-needed-measured)) |
| `ibmcloud is virtual-network-interface-update <vni-id> --enable-infrastructure-nat true` | Turn infrastructure NAT on (the default). It translates floating-IP traffic; not needed for a router. The API requires `true` when spoofing is `true` |

#### Two VNI rules that catch people out

- **The static VNIs are not yours.** Each worker automatically gets two VNIs from IBM — one for worker/pod/overlay traffic on `eth0`, one carrier for dynamic attachments on `eth1`. Do not modify them: no floating IPs, no security group changes.

- **Floating attachments are immutable.** While a VNI is attached with `--cluster-id`, you cannot change its name, floating IP, infrastructure NAT setting or security groups. `ibmcloud ks vni detach`, make the change, then attach again.

### Security Groups

Table: Security Groups commands.

| Command | Description |
|---|---|
| `ibmcloud is security-groups` | List security groups |
| `ibmcloud is security-group my-sg` | Show security group details |
| `ibmcloud is security-group-rules my-sg` | List rules in a security group |
| `ibmcloud is security-group-rule-add my-sg inbound tcp --port-min 22 --port-max 22` | Add an inbound SSH rule |
| `ibmcloud is security-group-rule-add my-sg outbound any` | Add an allow-all outbound rule. The protocol is `any`, not `all` -- the CLI accepts `any, icmp_tcp_udp, icmp, tcp, udp, ah, gre, ip_in_ip, l2tp, rsvp, sctp, vrrp`. |

### Floating IPs

Table: Floating IPs commands.

| Command | Description |
|---|---|
| `ibmcloud is floating-ips` | List floating IPs |
| `ibmcloud is floating-ip my-fip` | Show floating IP details |
| `ibmcloud is floating-ip-reserve my-fip --vni <vni-id>` | Reserve and bind a floating IP to a VNI. There is no `--target-id`; `--zone` and `--vni` are alternatives, so use `--zone` only when reserving an *unbound* floating IP. |
| `ibmcloud is floating-ip-release my-fip` | Release a floating IP |

### Load Balancers and Routes

Table: Load Balancers and Routes commands.

| Command | Description |
|---|---|
| `ibmcloud is load-balancers` | List load balancers |
| `ibmcloud is load-balancer my-lb` | Show load balancer details |
| `ibmcloud is public-gateways` | List public gateways |
| `ibmcloud is vpc-routing-table-routes my-vpc <rt-id>` | List routes in a routing table |


## Common Workflows

### Deploy a VM and Connect

```bash
oc apply -f my-vm.yaml
oc get vm my-vm -w                    # Wait for Running
virtctl console my-vm                  # Connect via serial console
```

### Drain a Node for Maintenance

!!! danger "This sequence moves every VM on the node"
    A drain live-migrates or shuts down every workload on a worker. [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md) shows a drain with `LiveMigrate` running, and the object-level side of node maintenance is covered in [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md).
    <!-- ev: not-run-drain -->

```bash
oc adm cordon <node-name>             # Prevent new scheduling
oc adm drain <node-name> \
  --ignore-daemonsets \
  --delete-emptydir-data              # Evict pods (VMs live-migrate)
# ... perform maintenance ...
oc adm uncordon <node-name>           # Allow scheduling again
```

### Check Why a VM Is Not Starting

```bash
oc describe vm my-vm                   # Check conditions and events
oc get events -n my-project            # Check namespace events
oc get dv                              # Check disk provisioning status
oc get pod -l vm.kubevirt.io/name=my-vm # Check virt-launcher pod (not kubevirt.io/domain -- see above)
oc describe pod <virt-launcher-pod>    # Check pod scheduling issues
```

`oc get dv` is deliberately unqualified: a DataVolume is named after the **`dataVolumeTemplates` entry**, not after the VM. In one run, a VM called `scratch-w3a-vm1` produced a DataVolume called `scratch-w3a-vm1-rootdisk`, and `oc get dv scratch-w3a-vm1` returned `NotFound`. After a `VirtualMachineRestore` the name changes again, to `restore-<uid>-rootdisk`.
<!-- ev: dv-name -->

### Verify Network Connectivity

```bash
oc get net-attach-def -n my-project    # Check NADs exist
oc get clusteruserdefinednetwork                            # Check CUDN status
oc get nnce                            # Check node network config
virtctl console my-vm                  # Check guest interfaces with ip a
```

### Collect a Networking Snapshot

```bash
echo "=== CUDNs ===" && oc get clusteruserdefinednetwork
echo "=== NADs ===" && oc get net-attach-def -A
echo "=== NNCPs ===" && oc get nncp
echo "=== NNCEs ===" && oc get nnce
echo "=== VMIs ===" && oc get vmi -A -o wide
```

## Next steps

- [91 -- Debug OVN-Kubernetes and OVS networking on ROVS](91-ovn-debug-cheatsheet.md): debug OVN networking.

## Where these come from

- [Virtualization 4.21 — using the virtctl ssh command](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/managing-vms#virt-using-virtctl-ssh)
