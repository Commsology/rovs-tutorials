# Map VMware concepts to OpenShift Virtualization on ROVS
<!-- evidence: cited -->
<!-- style: v1 -->

Look up the OpenShift or ROVS equivalent of a VMware concept, from vCenter and ESXi to vMotion and NSX, and the CLI commands a VMware admin would use.

![Diagram: five VMware concepts on the left, each with an arrow to its ROVS equivalent on the right: vCenter Server, ESXi Host, Virtual Machine, vSAN and vDS Port Group.](images/03/concept-map.drawio.svg)

[Download the diagram](images/03/concept-map.drawio.svg) to edit it in draw.io.

The diagram shows five rows from the Infrastructure, Compute, Storage and Networking tables, as an approximate mapping for orientation, not an IBM statement. vCenter Server maps to the OpenShift API Server and Console. ESXi Host maps to a Bare Metal Worker Node. Virtual Machine maps to the VirtualMachine (VM) CR. vSAN maps to ODF (OpenShift Data Foundation). vDS Port Group maps to ClusterUserDefinedNetwork (CUDN).

## Terms used in this tutorial

- **ROVS**: OpenShift Virtualization Service, the platform this page maps VMware concepts to.
- **CR** (custom resource): a Kubernetes custom resource. The VirtualMachine CR is a custom resource of kind `VirtualMachine`, managed by the OpenShift Virtualization operator.
- **VMI** (`VirtualMachineInstance`): the running instance of a VM.
- **CUDN** (`ClusterUserDefinedNetwork`): a network segment that VMs and pods attach to, created as a Kubernetes custom resource. A **localnet** CUDN bridges to a physical VLAN on the host through an OVS bridge.
- **OVS**: the bridge on the host that a localnet CUDN uses to reach a physical VLAN.
- **NMState**: the operator that manages the configuration of physical interfaces on the bare metal nodes declaratively.
- **VNI** attachment: the uplink equivalent, created with `ibmcloud ks vni attach baremetal`.
- **ODF** (OpenShift Data Foundation): distributed storage that runs on the bare metal workers themselves and uses their local NVMe/SSD drives.
- **PVC** (PersistentVolumeClaim): a request for storage from a StorageClass. Each VM disk is backed by a PVC.
- **CSI**: the storage driver whose clone, snapshot and expand operations happen at the storage level.
- **OADP** (OpenShift APIs for Data Protection): the backup tooling that uses Velero under the hood.

## How to read this page

The VMware column and the comparisons in it are an approximate mapping for orientation, not an IBM statement. Where a row states what IBM or ROVS does, the source is in the row or in "Where these come from". Each section from Infrastructure to Backup and Recovery is a table with the VMware concept, the equivalent on OpenShift or ROVS, and notes. CLI Equivalents compares command-line tools in a table, then workflows in command blocks. The Quick Reference Card tabulates common tasks.

## Next steps

- [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md): order the cluster that the table maps onto.
- [20 -- Understand OVN-Kubernetes networking on a ROVS cluster](20-ovn-kubernetes-overview.md): how OVN-Kubernetes, the networking behind the VM networks, works.

## Where these come from

The mapping itself is this series' own. The ROVS constraints referenced in it (bare metal only, RHCOS only, OVN-Kubernetes only, no Machine API) are from [ROVS limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations), and from the live-cluster results in [02 -- Check the nodes and operators of a ROVS cluster](02-exploring-your-cluster.md). KubeVirt field names and defaults are from the [KubeVirt API reference](https://kubevirt.io/api-reference/). What a VM snapshot holds is from Red Hat's [VM snapshot concepts and components](https://github.com/openshift/openshift-docs/blob/enterprise-4.21/modules/virt-about-vm-snapshots.adoc), the 4.21 documentation source.
<!-- ev: sources -->

## Infrastructure

Table: VMware infrastructure concepts and their OpenShift or ROVS equivalents.

| VMware Concept | OpenShift/ROVS Equivalent | Notes |
|---|---|---|
| vCenter Server | **OpenShift API Server + Console** | The API server is the control point for all operations. The web console provides the GUI. Unlike vCenter, there is no single management VM. On ROVS the control plane is **IBM-managed and runs outside your cluster** -- it never appears in `oc get nodes`. Check its health with `ibmcloud ks cluster get` (Master Status). |
| vCenter Single Sign-On (SSO) | **OAuth / IBM Cloud IAM** | Authentication is handled by the cluster's OAuth server, integrated with IBM Cloud IAM. OIDC and LDAP providers can also be configured. |
| Datacenter | **IBM Cloud VPC + Region** | A VPC in a specific region is the infrastructure boundary, similar to a vSphere Datacenter. |
| vSphere Cluster | **The ROVS cluster itself** | Your ROVS cluster is a single OpenShift cluster. All worker nodes belong to it. |
| ESXi Host | **Bare Metal Worker Node** | Physical servers running Red Hat CoreOS. Managed by OpenShift, not individually administered (no SSH in normal operations). |
| Resource Pool | **Namespace + Resource Quotas** | Namespaces group resources. Resource Quotas on a namespace cap total CPU, memory, and storage usage. |
| VM Folder | **Namespace + Labels** | Namespaces provide logical grouping. Labels provide additional categorisation and filtering within a namespace. |
| Host Profile | **MachineConfig / MachineConfigPool** -- *not on ROVS* | On self-managed OpenShift, declarative host configuration applied by the Machine Config Operator. **On ROVS the workers are IBM's**: no `MachineConfigPool` objects exist and `machineconfigs` is not a served resource. Host configuration is IBM's, reached through `ibmcloud ks worker update\|replace\|reload`. See [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md). |
| vCenter Alarms | **OpenShift Alerts (Prometheus AlertManager)** | Built-in alerting rules with configurable notification channels (email, Slack, PagerDuty). |
| vCenter Tasks & Events | **Events (`oc get events`) + Audit Logs** | Events are per-namespace and auto-expire. Audit logs provide a persistent record of all API operations. |


## Compute

Table: VMware compute concepts and their OpenShift or ROVS equivalents.

| VMware Concept | OpenShift/ROVS Equivalent | Notes |
|---|---|---|
| Virtual Machine | **VirtualMachine (VM) CR** | A Kubernetes custom resource of kind `VirtualMachine`. Managed by the OpenShift Virtualization operator. The running instance is a `VirtualMachineInstance` (VMI). |
| VMX process | **virt-launcher Pod** | Each running VM has a dedicated virt-launcher pod containing the QEMU process. The pod is the scheduling unit. |
| vCPU | **`spec.domain.cpu.cores/sockets/threads`** | CPU topology is defined in the VM spec. You can also use `requests` and `limits` for CPU resource management. |
| Memory (RAM) | **`spec.domain.resources.requests.memory`** | Memory is requested and optionally limited. Overcommit is possible but requires explicit configuration. |
| Memory Balloon | **virtio memory balloon** | Attached to every VM by default -- `spec.domain.devices.autoattachMemBalloon` defaults to `true`. Set it to `false` to remove it. The poll period is set on the KubeVirt CR, not per VM. |
| VM Template | **VirtualMachine Template** | Defines a full VM specification. Available in the openshift namespace for common OS types. Custom templates can be created. |
| VM Template (sizing) | **VirtualMachineClusterInstancetype** (lowercase `t` in "type" -- the other spelling is rejected) | Defines CPU/memory profiles (t-shirt sizes). Separates resource sizing from the VM template, allowing reuse. |
| Content Library | **DataSources + `openshift-virtualization-os-images` namespace** | DataSources reference bootable disk images. The containerised data importer (CDI) manages image lifecycle. |
| OVF / OVA | **DataVolume import from URL, registry, or upload** | VMs are not packaged as OVF/OVA. Instead, disk images are imported as DataVolumes from HTTP URLs, container registries, or direct upload. |
| Snapshot | **VirtualMachineSnapshot** | Point-in-time snapshot of VM state and disks. Requires a CSI driver that supports snapshots (ODF does). |
| Linked Clone | **DataSource clone (PVC clone)** | Creating a VM from a DataSource clones the base image PVC. CSI-level cloning is efficient (copy-on-write with RBD). |
| VMware Tools | **QEMU Guest Agent** | Installed inside the guest. Provides IP reporting, hostname, OS info, graceful shutdown, and filesystem freeze/thaw for consistent snapshots. |
| VM Hardware Version | **Machine Type (`spec.domain.machine.type`)** | The emulated chipset (e.g., `pc-q35-rhel9.6.0`). Do not set it: the cluster writes its own default into every VM. Unlike a vSphere hardware version, it is not something you upgrade per VM. |
| VM Custom Attributes | **Labels and Annotations** | Labels are for selection and filtering. Annotations are for metadata that does not need to be selected on. |


## Storage

Table: VMware storage concepts and their OpenShift or ROVS equivalents.

| VMware Concept | OpenShift/ROVS Equivalent | Notes |
|---|---|---|
| Datastore | **StorageClass** | A StorageClass defines a type of storage with specific characteristics (performance, replication, etc.). |
| VMFS Datastore | **ODF RBD StorageClass** | Block storage backed by Ceph RBD. Used for VM boot disks and data disks. |
| NFS Datastore | **ODF CephFS StorageClass** | File-based shared storage. Supports ReadWriteMany (RWX) access, needed for live migration. |
| vSAN | **ODF (OpenShift Data Foundation)** | Distributed storage running on the Bare Metal workers themselves, using local NVMe/SSD drives -- architecturally similar to vSAN. |
| VMDK (Virtual Disk) | **PersistentVolumeClaim (PVC)** | A PVC requests storage from a StorageClass. Each VM disk is backed by a PVC. |
| Thin Provisioned | **RBD volume -- the default and only mode** | Ceph: *"Ceph Block Device images are thin provisioned. They don't actually use any physical storage until you begin saving data to them."* |
| Thick Provisioned Eager Zeroed | **No equivalent** | Ceph RBD has no eager-zeroed mode. Capacity is consumed as it is written. |
| Storage Policy (SPBM) | **StorageClass parameters** | StorageClass parameters define replication factor, compression, encryption, etc. |
| Datastore Cluster | **StorageClass (with topology)** | Multiple ODF pools can serve the same StorageClass. Topology-aware provisioning distributes volumes. |
| Storage vMotion | **Volume migration (manual)** | Moving a VM's disk between StorageClasses requires creating a new PVC, copying data, and updating the VM spec. Not as seamless as Storage vMotion. |
| VAAI (Array Offload) | **CSI operations** | The CSI driver handles clone, snapshot, and expand operations at the storage level without data passing through the host. |
| Disk Mode: Independent Persistent | **Not applicable** | All KubeVirt disks are persistent by default. There is no independent/dependent distinction. |
| CD-ROM / ISO mount | **`containerDisk` or `DataVolume` as cdrom** | ISO images can be served from container images or imported as DataVolumes and attached as CD-ROM devices. |


## Networking

!!! note "On ROVS, some of the host-side networking is already done for you"
    Two rows in the Networking table deserve a caveat. **NMState is pre-installed** by the `openshift-virtualization` add-on, and so are the **NodeNetworkConfigurationPolicies** that create the OVS bridge on `eth1` and its bridge mapping. You do not write them.

    What you *do* create is the **CUDN** (the port group equivalent) and the **VNI attachment** (the uplink equivalent, via `ibmcloud ks vni attach baremetal`). Treat the NMState rows in the Networking table as "how the platform does it", not "what you configure".

| VMware Concept | OpenShift/ROVS Equivalent | Notes |
|---|---|---|
| vDistributed Switch (vDS) | **OVN-Kubernetes** | The cluster-wide SDN. OVN manages all pod/VM networking using Geneve overlay tunnels between nodes. |
| vDS Port Group | **ClusterUserDefinedNetwork (CUDN)** | CUDNs define network segments that VMs and pods attach to. Created as Kubernetes custom resources. |
| VLAN-backed Port Group | **CUDN with localnet topology** | Localnet CUDNs bridge to a physical VLAN on the host via an OVS bridge, providing direct L2 connectivity to external networks. |
| NSX-T Overlay Segment | **CUDN with Layer 2 topology** | Layer 2 CUDNs provide isolated overlay segments between nodes, similar to NSX overlay segments. |
| NSX-T Geneve Tunnel | **OVN Geneve Tunnel** | Both NSX and OVN use Geneve encapsulation for overlay traffic between hosts/nodes. |
| NSX-T Tier-0/Tier-1 Router | **OVN logical router / Layer 2 with router pattern** | OVN has its own logical routers. For custom routing between CUDNs, a router VM pattern can be used. |
| NSX Distributed Firewall (DFW) | **Kubernetes NetworkPolicies -- on the primary network only** | Label-selector rules, default-deny plus explicit allows. **This is not a like-for-like swap.** NSX DFW enforces on every vNIC; a `NetworkPolicy` enforces on the VM's *primary* interface and does **nothing** on a secondary CUDN -- which is where most VM topologies in this series put VMs. Measured in [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md). Decide this before you design tiers. |
| Physical NIC (vmnic/pNIC) | **Host interface (managed by NMState)** | Physical interfaces on Bare Metal nodes. NMState operator manages their configuration declaratively. |
| VMkernel Port (vmk) | **Node IP / OVS internal port** | The node's primary IP is on the default OVN network. Additional IPs can be assigned via NMState. |
| Port Mirroring | **OVS mirror ports (manual)** | Possible through OVS configuration but not a first-class OpenShift feature. |
| VM NIC / vNIC | **Interface in `spec.domain.devices.interfaces`** | Each VM interface is defined in the VM spec and bound to a network (default pod network or a CUDN). |
| DHCP (NSX or external) | **OVN DHCP / External DHCP via localnet** | OVN can provide DHCP for CUDNs. On localnet CUDNs, VMs can use external DHCP servers on the physical network. |
| DNS | **Kubernetes CoreDNS + cluster DNS** | Cluster DNS resolves service names automatically. VMs on the pod network get DNS via DHCP from the cluster. External DNS for localnet VMs works as it does in VMware. |
| VPC Subnet | **IBM Cloud VPC Subnet** | The underlying network infrastructure. Bare Metal workers sit on VPC subnets. VMs can reach VPC resources via localnet CUDNs. |
| Security Group | **IBM Cloud Security Groups + NetworkPolicies** | Security groups apply at the VNI level, NetworkPolicies at the pod/VM level. **They layer less than you would expect, and neither covers same-node VM-to-VM traffic on a secondary network.** IBM states that *"traffic between virtual servers on the same worker node can bypass VPC security controls"*, because the switching happens inside OVS and never reaches the VPC fabric ([Designing your network](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-network-design)). See [15 -- Control VM traffic with VPC security groups on ROVS](15-security-groups.md) and [56 -- Check what a ROVS virtual machine runs as on the host](56-vm-security.md). |


## Operations

Table: VMware operations concepts and their OpenShift or ROVS equivalents.

| VMware Concept | OpenShift/ROVS Equivalent | Notes |
|---|---|---|
| vMotion (live migration) | **Live Migration** | Moves a running VM between worker nodes. Requires RWX storage (ODF CephFS or RBD block-mode with ReadWriteMany). Triggered via `virtctl migrate <vm>` or the console. |
| DRS (Distributed Resource Scheduler) | **Descheduler** | The Kubernetes scheduler handles initial placement based on resource requests and affinity rules. The descheduler periodically rebalances workloads. |
| vSphere HA | **Pod restart policy + node failure recovery** | If a node fails, Kubernetes reschedules the VM's pod to another healthy node. The VM will restart (not live migrate) -- similar to HA with a restart policy. |
| Maintenance Mode | **`oc adm cordon` + `oc adm drain`** | `cordon` prevents new workloads from scheduling on a node (like entering maintenance mode). `drain` evicts existing workloads (live migrating VMs if possible). |
| Update Manager (VUM) | **`ibmcloud ks cluster master update` + `ibmcloud ks worker reload`** | IBM publishes the versions and updates the control plane; you choose when workers roll ([ROVS limitations](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations)). There is no customer-selectable OSUS channel on ROVS. See [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md). |
| Proactive HA | **Pod Disruption Budgets (PDBs)** | PDBs ensure that a minimum number of VMs remain available during voluntary disruptions (drains, updates). |
| Affinity Rules (VM-VM) | **Pod Affinity / Anti-Affinity** | Define rules to co-locate or separate VMs across nodes. Uses label selectors, similar to DRS affinity/anti-affinity rules. |
| Affinity Rules (VM-Host) | **Node Selectors / Node Affinity** | Pin VMs to specific nodes or node groups using labels. Similar to DRS VM-to-host affinity rules. |
| VM Restart Priority | **PriorityClass** | Kubernetes PriorityClasses control which pods (VMs) get scheduled first when resources are constrained. Higher-priority VMs preempt lower-priority ones. |
| Power On / Power Off | **`virtctl start/stop <vm>`** | Or set `spec.runStrategy` to `Always` / `Halted` in the VM resource. (`spec.running` is deprecated -- see [92 -- Look up KubeVirt YAML and commands for ROVS VMs](92-kubevirt-api-cheatsheet.md).) Console also provides start/stop buttons. |
| Graceful Shutdown | **`virtctl stop <vm>`** | Sends an ACPI shutdown signal. Requires QEMU Guest Agent for the cleanest shutdown. Falls back to a timeout and forced stop. |
| Reset (Hard Reboot) | **`virtctl restart <vm> --force --grace-period=0`** | Immediately terminates the QEMU process and starts a new one. Both flags are required together. |
| Console (VMRC) | **`virtctl console <vm>` (serial) / `virtctl vnc <vm>` (graphical)** | Serial console for text-based access. VNC for graphical console. The web console also provides an embedded VNC viewer. |


## Security

Table: VMware security concepts and their OpenShift or ROVS equivalents.

| VMware Concept | OpenShift/ROVS Equivalent | Notes |
|---|---|---|
| vCenter Roles | **ClusterRoles / Roles** | Define a set of permissions (verbs on resources). ClusterRoles are cluster-wide; Roles are namespace-scoped. |
| vCenter Permissions | **RoleBindings / ClusterRoleBindings** | Bind a role to a user or group, optionally scoped to a namespace. Equivalent to assigning a vCenter role to a user on a specific object. |
| SSO Users & Groups | **Users, Groups, ServiceAccounts** | Users come from IAM/OAuth. Groups aggregate users. ServiceAccounts are identities for automated processes. |
| VM Encryption | **StorageClass encryption + LUKS** | ODF supports encryption at the storage layer. LUKS encryption can be applied to individual volumes. |
| Privilege Escalation Control | **Security Context Constraints (SCCs)** | SCCs control what a pod (and therefore a VM's virt-launcher pod) can do at the OS/kernel level. More granular than vCenter privileges for host-level operations. |
| NSX DFW Microsegmentation | **NetworkPolicies, plus a topology decision** | Default-deny with label-based allows is the same *idea*, but the coverage differs: NSX enforces on every vNIC, a `NetworkPolicy` enforces only on the primary network. On a secondary CUDN, on a cluster as delivered, there is **no in-cluster enforcement point**: `NetworkPolicy` does not police it, and `MultiNetworkPolicy` is off by default. `MultiNetworkPolicy` worked once turned on, but IBM does not officially support turning it on ([26](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)). See [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md) and [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md). |
| Certificate Management | **cert-manager Operator / OpenShift built-in** | TLS certificates for routes and internal services are managed by OpenShift or the cert-manager operator. |
| Audit Logging | **OpenShift Audit Logs** | All API requests are logged. Can be forwarded to external SIEM via the Cluster Logging operator. |


## Monitoring

Table: VMware monitoring concepts and their OpenShift or ROVS equivalents.

| VMware Concept | OpenShift/ROVS Equivalent | Notes |
|---|---|---|
| vRealize Operations (vROps) | **OpenShift built-in monitoring (Prometheus + Grafana)** | Prometheus collects metrics from all components. Pre-built dashboards cover node, pod, and VM metrics. |
| vCenter Performance Charts | **Observe > Dashboards** | Pre-built dashboards for CPU, memory, network, and storage. Custom dashboards can be created. |
| vCenter Alarms | **Alerting Rules (PrometheusRule CRs)** | Alerting rules fire when conditions are met (e.g., node CPU > 90%). Alerts route to receivers via AlertManager. |
| vROps Custom Dashboards | **Custom Grafana Dashboards** | Create custom dashboards using PromQL queries. Community dashboards available for KubeVirt metrics. |
| ESXTOP | **`oc adm top nodes` / `oc adm top pods`** | Quick resource usage summary from the CLI. For deeper analysis, use the Prometheus metrics directly. |
| VM Performance Metrics | **KubeVirt metrics in Prometheus** | Metrics like `kubevirt_vmi_cpu_usage_seconds`, `kubevirt_vmi_memory_available_bytes`, `kubevirt_vmi_network_receive_bytes_total` are available for querying and alerting. |
| Log Insight / Syslog | **Cluster Logging (Loki/ElasticSearch) or IBM Log Analysis** | Cluster Logging operator collects logs from all nodes and pods. Can forward to IBM Cloud Log Analysis for long-term retention. |


## Backup and Recovery

Table: VMware backup and recovery concepts and their OpenShift or ROVS equivalents.

| VMware Concept | OpenShift/ROVS Equivalent | Notes |
|---|---|---|
| VM Snapshot | **VirtualMachineSnapshot** | Point-in-time copy of each CSI volume attached to the VM and of the VM specification and metadata. It holds no memory state. Stored as Kubernetes resources + volume snapshots.<!-- ev: snapshot-contents --> |
| Snapshot Manager | **`oc get vmsnapshot`** | List and manage snapshots via CLI or the console's snapshot tab on the VM details page. |
| Veeam / Commvault Backup | **OADP (OpenShift APIs for Data Protection) / Kasten** | OADP uses Velero under the hood. Kasten (now Veeam Kasten) provides application-aware backup for VMs and their data. |
| Backup Proxy | **Velero + CSI Snapshots** | Backups leverage CSI volume snapshots for crash-consistent or application-consistent backups (with QEMU Guest Agent for filesystem quiescing). |
| Replication (SRM) | **ODF Mirroring / Regional DR** | Ceph RBD mirroring can replicate volumes between clusters. OpenShift GitOps can redeploy VM definitions. Not as integrated as SRM, but achievable. |
| Restore from Backup | **OADP Restore / Kasten Restore** | Restores VM definition (YAML) and disk data (PVCs) together. Can restore to the same or a different namespace/cluster. |


## CLI Equivalents

Table: VMware command-line tools and their OpenShift or ROVS equivalents.

| VMware Tool | OpenShift/ROVS Equivalent | Notes |
|---|---|---|
| **PowerCLI** (`Connect-VIServer`, `Get-VM`, etc.) | **`oc` CLI** | General-purpose cluster management. `oc get`, `oc describe`, `oc apply`, `oc delete`. |
| **PowerCLI VM commands** (`New-VM`, `Start-VM`, `Stop-VM`) | **`virtctl`** | VM-specific operations: `virtctl start`, `virtctl stop`, `virtctl console`, `virtctl migrate`. |
| **DCLI** (vSphere Automation SDK) | **`oc` with `-o json` + `jq`** | Script against the API using `oc` output piped through `jq` for structured data manipulation. |
| **govc** (CLI for vSphere) | **`oc` + `virtctl`** | Combined, these two CLIs cover everything govc does. |
| **ESXCLI** | **`oc debug node/<name>`** | Opens a shell on a node for low-level troubleshooting. Most operations go through the API instead. |
| **PowerCLI `Get-VMHost`** | **`oc get nodes -o wide`** | Lists all nodes with status, roles, IP, and OS version. |
| **PowerCLI `Get-Datastore`** | **`oc get pv` / `oc get sc`** | `pv` lists provisioned volumes. `sc` lists available storage classes. |
| **PowerCLI `Get-VirtualNetwork`** | **`oc get net-attach-def` / `oc get clusteruserdefinednetwork`** | Lists available network definitions. CUDNs are the preferred approach on ROVS. |
| **IBM Cloud CLI** (`ibmcloud`) | No VMware equivalent | Used for VPC infrastructure management (subnets, security groups, floating IPs, load balancers) outside of the OpenShift cluster. |

### Common Workflow Comparisons

#### List all VMs

```
# VMware (PowerCLI)
Get-VM

# OpenShift
oc get virtualmachines -A
```

#### Start a VM

```
# VMware (PowerCLI)
Start-VM -VM "my-vm"

# OpenShift
virtctl start my-vm
```

#### Open a console

```
# VMware (PowerCLI)
Open-VMConsoleWindow -VM "my-vm"

# OpenShift (serial)
virtctl console my-vm

# OpenShift (graphical)
virtctl vnc my-vm
```

#### Check host status

```
# VMware (PowerCLI)
Get-VMHost | Select Name, State, CpuUsageMhz, MemoryUsageGB

# OpenShift
oc get nodes -o wide
oc adm top nodes
```

#### Put a host in maintenance mode

```
# VMware (PowerCLI)
Set-VMHost -VMHost "esxi01" -State Maintenance

# OpenShift
oc adm cordon <node-name>
oc adm drain <node-name> --ignore-daemonsets --delete-emptydir-data
```

#### Create a VM from a template

```
# VMware (PowerCLI)
New-VM -Name "my-vm" -Template "rhel9-template" -ResourcePool "Production"

# OpenShift (from YAML)
oc apply -f my-vm.yaml

# OpenShift (from template via console)
# Virtualization > Catalog > Select template > Fill in parameters > Create
```


## Quick Reference Card

For day-to-day use, here are the most common mappings you will reach for:

Table: Common tasks in VMware and in OpenShift.

| I want to... | VMware | OpenShift |
|---|---|---|
| See all VMs | vCenter VM list | `oc get vm -A` |
| See a VM's details | VM Summary tab | `oc describe vm <name>` |
| Start / stop a VM | Right-click > Power | `virtctl start/stop <name>` |
| Console into a VM | VMRC / Web Console | `virtctl console/vnc <name>` |
| Migrate a VM | Right-click > Migrate | `virtctl migrate <name>` |
| Check host health | Host Summary tab | `oc get nodes -o wide` |
| Check storage | Datastore Summary | `oc get pvc` / `oc get sc` |
| View network config | vDS / NSX Manager | `oc get clusteruserdefinednetwork` |
| Check events | Tasks & Events | `oc get events --sort-by='.lastTimestamp'` |
| View resource usage | Performance tab | `oc adm top nodes` / `oc adm top pods` |
| Set maintenance mode | Maintenance Mode | `oc adm cordon/drain <node>` |
| Create a snapshot | Snapshot Manager | `oc apply -f vm-snapshot.yaml` |


## Further reading

- [00 -- Understand ROKS and OpenShift Virtualization Service](00-introduction.md) -- Architecture and platform overview.
- [01 -- Learn OpenShift concepts for VMware admins on ROVS](01-openshift-basics-for-vmware-admins.md) -- Core concepts explained.
- [02 -- Check the nodes and operators of a ROVS cluster](02-exploring-your-cluster.md) -- Hands-on cluster walkthrough.
- [90 -- CLI Cheatsheet](90-cli-cheatsheet.md) -- Quick-reference command list.
