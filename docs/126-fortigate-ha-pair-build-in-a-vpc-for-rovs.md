# Build a FortiGate HA pair in an IBM Cloud VPC for ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-11-02 note="Steps 1 to 5 were run on 2 November 2026 in the VPC of the existing cluster rovs-prod, with the FortiGate tile version 8.0.2. The tile was installed from the CLI, not the console. A new VPC, a FortiGate failover and the BYOL tile were not run." -->
<!-- style: v1 -->

Add four subnets to a ROVS cluster's VPC, deploy a pay-as-you-go FortiGate-VM HA pair from the IBM Cloud catalog and load its BGP settings. Part 1 of 2.

By the end of this page you have a FortiGate HA pair with one port in the cluster's worker subnet, open for administration from your address, with BGP configured to accept sessions from the workers. [127 -- Peer a ROVS cluster with a FortiGate HA pair using BGP](127-fortigate-ha-pair-peer-with-rovs-using-bgp.md) is part 2. It peers the cluster with the pair, deploys example VMs and tests the path.

![Diagram: one VPC zone in eu-de. The FortiGate HA pair connects to the port1, port3 and port4 subnets and, through port2, to the worker subnet. Three workers open BGP sessions to port2 and advertise the green-net and white-net overlay networks. A dashed path runs from a jump host in the client subnet to the FortiGate for the DNAT test.](images/126/flash-build-topology.drawio.svg)

[Download the diagram](images/126/flash-build-topology.drawio.svg) to edit it in draw.io.

The diagram shows one zone of an existing cluster VPC. The FortiGate HA pair (AS 64513) has four ports: port1 in `10.254.1.0/24` with the public gateway and the public floating IP, port4 in `10.254.3.0/24` with the management floating IPs that the administrator reaches over HTTPS and SSH, port3 in `10.254.2.0/24` for the unicast heartbeat, and port2 in the worker subnet `10.250.0.0/24` at `10.250.0.250` (active) and `10.250.0.251` (passive). The ROVS cluster uses OVN-Kubernetes. Each of its three workers runs FRR (AS 64512) and opens a BGP session on TCP 179 to port2, advertising the Layer 2 primary overlay networks `green-net` (`10.203.0.0/24`) and `white-net` (`10.203.1.0/24`), where the VMs run. A jump host in the client subnet `10.254.0.0/24` reaches a VM through a DNAT rule on `10.250.0.250:8081`. The key notes a routing table on the worker subnet, which part 2 shows is not needed.

## Terms used in this page

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **FortiGate-VM**: Fortinet's firewall as a virtual server. The tile in this page runs two of them as a high availability (HA) pair, one active and one passive.
- **Tile**: an entry in the IBM Cloud catalog. This one deploys the FortiGate pair with Terraform in IBM Cloud Schematics.
- **PAYG**: pay as you go. IBM bills the FortiGate license on your IBM Cloud invoice. You do not upload a license file.
- **VNI**: virtual network interface. The tile attaches each FortiGate port as a VNI.
- **FGCP**: FortiGate Clustering Protocol, the active/passive HA that the tile configures.
- **BGP** and **AS**: Border Gateway Protocol, and an autonomous system number, which names one side of a BGP session.
- **FRR**: Free Range Routing, the BGP daemon that OVN-Kubernetes runs on each worker when route advertisement is on.
- **CUDN**: ClusterUserDefinedNetwork. A **Layer 2 primary** CUDN replaces the default pod network for the namespaces it selects. See [21 -- Choose and configure CUDN and UDN networks on ROVS](21-understanding-cudn-and-udn.md).
- **ECMP**: equal-cost multi-path. The FortiGate holds one route per worker for each network and spreads traffic across them.
- **Reverse-path check**: the FortiGate drops a packet when its route back to the source does not leave through the port the packet came in on.

## Why a FortiGate pair

The Layer 2 primary networks `10.203.0.0/24` and `10.203.1.0/24` exist only in the cluster overlay, so the VPC does not know them. [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP](25-layer2-with-router-pattern.md) covers VPC routes to the workers and a placeholder BGP peer. This page and part 2 use a real BGP peer: the workers tell the FortiGate where each network is, and VM traffic to and from other networks can pass through the FortiGate.

The HA pair bootstraps with `override disable`, so the node that is primary stays primary until it fails, and with the `system.interface` object as the only object that HA does not copy ([Understanding the default firewall configuration](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-understanding-default-firewall-configuration)). The BGP configuration that you paste in Step 5 therefore reaches the passive node by HA.
<!-- ev: ibm-default-config -->

## Before you begin

1. A ROVS cluster in a VPC, with three bare-metal workers, OpenShift 4.21 or later and OVN-Kubernetes. [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md) creates one. The scripts in this page require `/24` subnets, because the tile has one `NETMASK` input for all four ports.
2. These tools: `terraform` 1.3 or later, `ibmcloud` with the `infrastructure-service` and `kubernetes-service` plug-ins, `jq`, `oc` and `ssh`.
3. An IBM Cloud API key for a dedicated use. The FortiGate SDN connector stores it for HA failover ([Deploying a FortiGate-VM HA Single Zone firewall](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-deploy-ha-single-zone)).
4. IAM access to VPC infrastructure, Kubernetes Service clusters and Schematics workspaces, and the **IP Spoofing Operator** role. IBM says: "Only operators granted the IP Spoofing Operator permission in Identity and Access Management (IAM) are authorized to enable or disable IP spoofing checks on interfaces within a VPC" ([About IP spoofing checks](https://cloud.ibm.com/docs/vpc?topic=vpc-ip-spoofing-about)). <!-- ev: ibm-spoofing-role -->
5. Your public IPv4 address as a `/32`. The `-4` matters, because without it the command can print an IPv6 address:

   ```bash
   curl -4 -s https://ifconfig.me ; echo
   ```

6. The example files for this page and part 2, from the folder `examples/126` of this site: [`1-vpc-existing`](examples/126/1-vpc-existing/main.tf), [`print-tile-inputs.sh`](examples/126/2-firewall-payg/print-tile-inputs.sh), [`configure-after-deploy.sh`](examples/126/2-firewall-payg/configure-after-deploy.sh), [`00-namespaces-udn.yaml`](examples/126/00-namespaces-udn.yaml) and [`deploy-vms.sh`](examples/126/vms/deploy-vms.sh) with [`vm-template.yaml`](examples/126/vms/vm-template.yaml). Keep the folder layout. The commands below start in that folder.

**Where these come from.** The tile, its inputs, outputs, security groups and bootstrap configuration are from IBM's [Deploying a FortiGate-VM HA Single Zone firewall](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-deploy-ha-single-zone), [Accessing your FortiGate-VM firewall](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-access-firewall) and [Understanding the default firewall configuration](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-understanding-default-firewall-configuration).

## What you build

| Item | Value |
|---|---|
| Worker subnet | `10.250.0.0/24` (workers and FortiGate port2) |
| Client subnet | `10.254.0.0/24` (jump host) |
| FortiGate port1 (public) | `10.254.1.0/24` |
| FortiGate port3 (HA heartbeat) | `10.254.2.0/24` |
| FortiGate port4 (HA management) | `10.254.3.0/24` |
| FortiGate port2 addresses | `10.250.0.250` and `10.250.0.251` |
| BGP AS numbers | FortiGate `64513`, cluster `64512` |
| Overlay supernet | `10.203.0.0/16` |

Table 1. Addresses and settings that this page uses. Use your own values where your worker subnet differs.

## Step 1: Add the FortiGate subnets to the cluster VPC

The folder `1-vpc-existing` (files [`main.tf`](examples/126/1-vpc-existing/main.tf), [`variables.tf`](examples/126/1-vpc-existing/variables.tf), [`outputs.tf`](examples/126/1-vpc-existing/outputs.tf), [`versions.tf`](examples/126/1-vpc-existing/versions.tf) and [`terraform.tfvars.example`](examples/126/1-vpc-existing/terraform.tfvars.example)) reads the cluster's VPC, worker subnet and public gateway, and creates one address prefix and four subnets: client, port1, port3 and port4. It never manages the VPC, the worker subnet or the gateway.

1. Pick a free `/22` for the new prefix. It must not overlap any address prefix in the VPC. List them:

   ```bash
   ibmcloud is vpc-address-prefixes <vpc name>
   ```

2. Copy the variables file and edit it:

   ```bash
   cd 1-vpc-existing
   cp terraform.tfvars.example terraform.tfvars
   ```

   Set `region`, `zone`, `resource_group_name`, the names of the VPC, the worker subnet and the zone's public gateway, `admin_cidr` (your `/32`), and the prefix and its four `/24` subnets.

3. Apply. The API key comes from the `IC_API_KEY` environment variable, not from the file:

   ```bash
   export IC_API_KEY=<your API key>
   terraform init
   terraform plan
   terraform apply
   ```

The plan reads `Plan: 5 to add, 0 to change, 0 to destroy.` The apply ends with `Apply complete! Resources: 5 added, 0 changed, 0 destroyed.`
<!-- ev: existing-vpc-subnets -->

A VPC allows one public gateway per zone ([About public gateways](https://cloud.ibm.com/docs/vpc?topic=vpc-about-public-gateways): "Only one public gateway per zone is allowed in a VPC"), so the port1 subnet uses the gateway that the cluster's zone already has. The tile requires a public gateway on the port1 subnet, because the FortiGate instances use it to reach IBM licensing services during first boot. <!-- ev: ibm-one-pgw -->

## Step 2: Print the tile values and create the SSH key

```bash
cd ../2-firewall-payg
export VPC_STATE_DIR=../1-vpc-existing
export FGT_NAME=flashfgt
export SSH_KEY_NAME=flash-fgt-key
./print-tile-inputs.sh --create-key
```

`FGT_NAME` becomes the tile's `CLUSTER_NAME`, which must be lowercase. `SSH_KEY_NAME` is the name of the VPC SSH key that the script creates from `~/.ssh/id_rsa.pub`. To use another public key, set `SSH_PUBKEY=/path/key.pub`. The script defaults to the `../1-vpc` folder, so `VPC_STATE_DIR` is required here.

The script reads the outputs of Step 1 and prints every tile input. It lists these values, among others:

```text
CLUSTER_NAME                flashfgt
SUBNET_2                    <the worker subnet ID>   <- the WORKER subnet, not a new one
FGT1_STATIC_IP_PORT1        10.254.1.4
FGT1_STATIC_IP_PORT2        10.250.0.250
FGT1_STATIC_IP_PORT3        10.254.2.4
FGT1_STATIC_IP_PORT4        10.254.3.4
FGT1_PORT4_MGMT_GATEWAY     10.254.3.1
FGT2_STATIC_IP_PORT2        10.250.0.251
```

<!-- ev: tile-inputs -->
Keep the output on screen for Step 3.

## Step 3: Deploy the tile

The tile is **Fortinet FortiGate-VM NGFW - A/P HA (IBM reseller)**. IBM lists three PayGo entries in the catalog: a single VM, an HA pair in a single zone, and an HA pair across two zones ([FAQ for FortiGate-VM licensed firewall](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-my-service-faq)). Check the tile title, not only the search result. <!-- ev: ibm-tile-steps -->

1. Open the [IBM Cloud console](https://cloud.ibm.com/login) and click **Catalog**.
2. Search for **Fortinet FortiGate-VM NGFW** and select **Fortinet FortiGate VM NGFW - A/P HA (IBM reseller)**. The console writes the name without the hyphen, and the list also holds the BYOL tiles.

    ![The IBM Cloud catalog with "Fortinet FortiGate-VM NGFW" typed in the search box. The suggestions list Fortinet FortiGate VM NGFW (BYOL) - A/P HA, Fortinet FortiGate VM NGFW - A/P HA (IBM reseller), Fortinet FortiGate VM NGFW (BYOL) - Cross Zone A/P HA and Fortinet FortiGate VM NGFW (BYOL) - Single. Behind them, the results read "IBM Cloud catalog (7 results)".](images/126/console-catalog-search.jpg)

3. Check that **IBM Cloud**, the delivery method **Terraform**, the product version and the engine type **Schematics** are selected. All four were already selected.

    ![The tile's Create page. Terraform is selected under "Select a delivery method", product version 8.0.2 is shown, and Schematics is selected under "Select engine type", beside Terraform Enterprise. The Summary panel on the right lists the deployment target, delivery method, a default workspace name, resource group Default and a location, with the Install button greyed out.](images/126/console-tile-options.jpg)

4. Name the workspace. The Schematics location is only where the workspace is stored. The `REGION` variable decides where the firewall goes. The default location differed between two visits to the page (Dallas, then London).
5. Under **Set the input variables**, paste the values from Step 2.

    ![The "Set the input variables" table with columns Parameter, Description and Value. CATALOG_OFFERING_PLAN_CRN holds a plan CRN with a pencil button beside it, CLUSTER_NAME holds "fortigate-terraform", and the FGT1 address fields are empty.](images/126/console-input-variables.jpg)

6. For `CATALOG_OFFERING_PLAN_CRN`, click the pencil button and choose the license (ATP, UTP or Enterprise) and size, then **Save**. The form preselected **8 vCPU UTP**. Prices in the next screenshot are FortiGate list prices at the time of writing; check the current price in the IBM Cloud catalog. IBM says the license plan is fixed at deployment and cannot be changed on an existing instance ([FAQ](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-my-service-faq)). <!-- ev: ibm-plan-fixed -->

    ![The CATALOG_OFFERING_PLAN_CRN dialog, "Select your option". 2 vCPU ATP at $0.17 per vCPU/hr, $248.20 per month (Estimated); 8 vCPU ATP at $0.17, $992.80; 2 vCPU UTP at $0.44, $642.40; 8 vCPU UTP at $0.20, $1,168.00, marked selected; 16 vCPU UTP at $0.21, $2,401.70. Cancel and Save buttons at the bottom.](images/126/console-plan-selector.jpg)

7. Paste the API key into `IBMCLOUD_API_KEY`. The field shows the key in plain text, and the workspace stored it as an ordinary variable. After the install, open the workspace's **Settings**, edit `IBMCLOUD_API_KEY` and tick **Sensitive**.
8. Tick the box agreeing to the third-party terms (**EULA**), then click **Install**. The console opens the Schematics workspace. The pair is ready when the apply job reads **Apply plan successful**; the job list also shows **Cart creation successful**.

    ![The Schematics workspace tutfgt-console-ws with status Active. The latest job reads "Apply plan successful", 29 resources added, 0 resource modified, 0 resource destroyed.](images/126/console-apply-successful.jpg)

<!-- ev: console-install-run -->
9. Save these outputs from the log: `FortiGate_Public_IP`, `FGT1_Public_HA_Management_IP`, `FGT2_Public_HA_Management_IP`, `FGT1_Default_Admin_Password` and `FGT2_Default_Admin_Password`. IBM says that when a password is empty, the instance ID is the initial password ([Accessing your FortiGate-VM firewall](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-access-firewall)). <!-- ev: ibm-access-outputs -->

The install used the 2 vCPU ATP plan of tile version 8.0.2. The Schematics apply took about 2 minutes and ended with `Apply complete! Resources: 29 added, 0 changed, 0 destroyed.` The tile chose the server profile `cx2-2x4` for both nodes.
<!-- ev: tile-deployed -->

The tile created two FortiGate-VM instances with four VNIs each, three floating IPs, two security groups (one for port1 and port4, one for port2 and port3), a log disk per node, and the bootstrap HA and SDN-connector configuration. The floating IPs and the log disks went into the `Default` resource group, whatever `RESOURCE_GRP` said. The instances, VNIs and security groups went into the resource group that was given. Port2 of both nodes is in the worker subnet, because Step 2 passed the worker subnet as `SUBNET_2`.
<!-- ev: tile-resources -->

The tile left three gaps, which Step 4 closes:

- The public security group had no inbound HTTPS and no inbound SSH rule, so the web console and SSH did not answer. IBM says the same: the groups "do not permit management access", and you add an inbound rule before you connect.
- The private security group allowed traffic only to and from itself. No BGP could come in, and the FortiGate could not start a connection to a worker, pod or VM.
- IP spoofing was off on all eight VNIs.

<!-- ev: tile-gaps -->

## Step 4: Open the pair for administration and for the workers

Set the three values that the script needs. `FGT_NAME` is the `CLUSTER_NAME` that Step 2 printed:

```bash
export FGT_NAME=flashfgt
export FGT1_PORT2_IP=10.250.0.250
export FGT2_PORT2_IP=10.250.0.251
export VPC_STATE_DIR=../1-vpc-existing

./configure-after-deploy.sh --dry-run     # review the commands
./configure-after-deploy.sh
```

The script finds the tile's resources by name and:

1. Adds HTTPS and SSH from your `admin_cidr` to the public security group.
2. Adds to the private security group: BGP in from the worker subnet; all traffic in from the client subnet and from `10.203.0.0/16`; all traffic out to the worker subnet and to `10.203.0.0/16`.
3. Turns on IP spoofing on the port2 VNI of both nodes.
4. Writes `fortigate-bgp.txt`, the FortiGate CLI that Step 5 pastes.

The script creates no VPC route. The dry run listed nine commands. The real run applied them without a failure, and `ibmcloud is security-group` showed the new rules and IP spoofing `true` on the port2 VNI of both nodes only.
<!-- ev: configure-script -->

## Step 5: Load the BGP configuration and check HA

`fortigate-bgp.txt` holds the FortiGate CLI for BGP, a static route back to the client subnet, two address objects and two firewall policies. With the values of Table 1 it reads:

```text
config router bgp
    set as 64513
    set ebgp-multipath enable
    config neighbor-group
        edit "cluster-workers"
            set remote-as 64512
            set next-hop-self enable
            set soft-reconfiguration enable
        next
    end
    config neighbor-range
        edit 1
            set prefix 10.250.0.0 255.255.255.0
            set max-neighbor-num 32
            set neighbor-group "cluster-workers"
        next
    end
end

config router static
    edit 2
        set dst 10.254.0.0 255.255.255.0
        set gateway 10.250.0.1
        set device "port2"
    next
end

config firewall address
    edit "udn-supernet"
        set subnet 10.203.0.0 255.255.0.0
    next
    edit "client-subnet"
        set subnet 10.254.0.0 255.255.255.0
    next
end

config firewall policy
    edit 10
        set name "client-to-udn"
        set srcintf "port2"
        set dstintf "port2"
        set srcaddr "client-subnet"
        set dstaddr "udn-supernet"
        set action accept
        set schedule "always"
        set service "ALL"
        set nat enable
    next
    edit 30
        set name "udn-to-udn"
        set srcintf "port2"
        set dstintf "port2"
        set srcaddr "udn-supernet"
        set dstaddr "udn-supernet"
        set action accept
        set schedule "always"
        set service "ALL"
        set nat disable
    next
end
```

- The `neighbor-range` accepts a BGP session from any address in the worker subnet, so a new worker joins without a change on the FortiGate.
- `next-hop-self` makes the FortiGate name itself as the next hop when it passes routes on to the workers. Without it, traffic between the two networks goes from worker to worker and never reaches policy 30.
- The static route sends the client subnet back out of port2. The FortiGate's default route leaves through port1, so without this route its reverse-path check drops traffic from the client subnet.
- No `router-id` is set. HA copies the BGP settings to both nodes, so a fixed `router-id` would be the same on both.

Send the file to the active node over SSH. The tile installs the SSH key from Step 2 for `admin`. `IdentitiesOnly` stops SSH from offering other keys first, which the FortiGate refuses with `Too many authentication failures`:

```bash
printf 'config system console\nset output standard\nend\nget system ha status\n' \
  | ssh -i ~/.ssh/id_rsa -o IdentitiesOnly=yes admin@<FGT1_Public_HA_Management_IP>
```

The output names the node that is primary. If FortiGate 2 is primary, use `FGT2_Public_HA_Management_IP` in the next command. Then paste the file. A pipe needs no terminal, and the first lines stop the `--More--` pager from holding the output:

```bash
{ printf 'config system console\nset output standard\nend\n'; cat fortigate-bgp.txt; \
  printf 'show router bgp\nshow firewall policy\nget system status\nget system ha status\n'; } \
  | ssh -i ~/.ssh/id_rsa -o IdentitiesOnly=yes admin@<active node management IP>
```

The paste printed no error. `show router bgp` listed AS `64513`, `ebgp-multipath enable` and the neighbor group `cluster-workers`. `get system status` showed `License Status: Valid` and `FortiGate-VM64-IBM v8.0.2`. `get router info bgp summary` printed `% No neighbors exist`, because the cluster is not peered yet.
<!-- ev: ssh-and-paste -->

Check HA. IBM says both nodes must show `in-sync` in the **Configuration Status** section of `get system ha status` ([Why is HA synchronization failing after deployment?](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-troubleshoot-ha-sync)). <!-- ev: ibm-ha-check -->

After the tile finished, the secondary showed `out-of-sync` for 8 to 26 minutes and then changed to `in-sync` without any action. During that time `show router bgp` and `show firewall policy` on the secondary already listed the pasted configuration. After `in-sync`, `diagnose sys ha checksum cluster` showed identical checksums on both nodes.
<!-- ev: ha-sync -->

In the web console the same check is **System > HA**:

![Screenshot: the FortiGate System HA page. IBM-HA-Active is Primary with priority 50 and IBM-HA-PASSIVE is Secondary with priority 25; both show the status Synchronized.](images/126/fortigate-ha-status.png)
<!-- ev: gui-screenshots -->

## If it fails

| Symptom | Cause | Fix |
|---|---|---|
| `print-tile-inputs.sh`: `Could not read outputs` | `VPC_STATE_DIR` not set, or Step 1 not applied | Set `VPC_STATE_DIR=../1-vpc-existing` and run `terraform apply` in Step 1 |
| `Address (10.254.1.4) is already in use by reserved IP` during the tile install | A destroyed earlier install left reserved IPs in the worker and FortiGate subnets | List them with `ibmcloud is subnet-reserved-ips <subnet>` and delete them with `ibmcloud is subnet-reserved-ip-delete <subnet> <id> -f` |
| `configure-after-deploy.sh`: `Expected one resource named ...` | The tile is still running, or `FGT_NAME` is wrong | Wait for the log to finish. Check `ibmcloud is instances` for `<FGT_NAME>-fortigate1-<suffix>` |
| The web console or SSH does not answer | Step 4 has not run, or `admin_cidr` is not your current address | Run the script. Check `admin_cidr` in `terraform.tfvars` |
| SSH: `Too many authentication failures` | SSH offers other keys before the tile's key | Add `-o IdentitiesOnly=yes` |
| `License Status` is not `Valid` | The network ACL on the port1 subnet blocks outbound UDP 53, TCP 443 or TCP 8890 | Allow that egress on the port1 subnet ([Deploying a FortiGate-VM HA Single Zone firewall](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-deploy-ha-single-zone)) |

Table 2. Problems and fixes.
<!-- ev: failures -->

IBM says VPC boot volume snapshots and whole-volume restores are not supported for these instances, and that a backup is the exported FortiGate `.conf` file ([FAQ](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-my-service-faq)). <!-- ev: ibm-no-snapshots -->

## Where these come from

- [Understanding the default firewall configuration](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-understanding-default-firewall-configuration)
- [Deploying a FortiGate-VM HA Single Zone firewall](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-deploy-ha-single-zone)
- [About IP spoofing checks](https://cloud.ibm.com/docs/vpc?topic=vpc-ip-spoofing-about)
- [Accessing your FortiGate-VM firewall](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-access-firewall)
- [About public gateways](https://cloud.ibm.com/docs/vpc?topic=vpc-about-public-gateways)
- [FAQ for FortiGate-VM licensed firewall](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-my-service-faq)
- [IBM Cloud console](https://cloud.ibm.com/login)
- [Why is HA synchronization failing after deployment?](https://cloud.ibm.com/docs/licensed-firewall?topic=licensed-firewall-troubleshoot-ha-sync)

## Next steps

- **[127 -- Peer a ROVS cluster with a FortiGate HA pair using BGP](127-fortigate-ha-pair-peer-with-rovs-using-bgp.md)**: part 2. Peer the workers, deploy example VMs and test the path. It also holds the clean-up for both parts.
- **[25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP](25-layer2-with-router-pattern.md)**: the VPC-route option and the BGP settings on the cluster side.
- **[14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md)**: the VNI concept that the tile uses for each FortiGate port.
