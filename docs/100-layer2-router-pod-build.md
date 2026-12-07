# Build a router pod to connect Layer 2 VMs on ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-10-08 note="Option B: the in-cluster half was first run on rovs-test-cluster (10 September 2026) with no VPC leg. On 8 October 2026 a minimal router pod (a plain Pod, no ConfigMap, RBAC, SCC, PDB or probes) was run on rovs-prod with the VPC leg: VNI, VLAN attachment and VPC route. A Fedora VM behind it reached a second localnet pod and 8.8.8.8, and the VPC-route negative control failed as it should. The full Deployment of Step 3 was not re-run." -->
<!-- style: v1 -->

Build a router pod on ROVS that connects a Layer 2 network to the VPC: a VNI, a VPC route, a privileged Deployment, and VMs that use it as gateway.

By the end of this page you have a router pod that forwards between a Layer 2 CUDN and a localnet CUDN, a VPC route to it, and VMs that use it as their gateway.

![Diagram: a router pod with one interface on a Layer 2 CUDN and one on a localnet CUDN, forwarding traffic from VMs to the VPC subnet.](images/100/router-pod-pattern.drawio.svg)

[Download the diagram](images/100/router-pod-pattern.drawio.svg) to edit it in draw.io.

The diagram shows the Layer 2 CUDN `192.168.100.0/24` on the OVN overlay, with VM-1 at `.100.2` and VM-2 at `.100.3`. Both use `.100.1` as their default gateway. The router pod has the interface `int1` at `.100.1` on the Layer 2 side, IP forwarding with iptables, and the interface `ext` at `.250.254` on the localnet CUDN `172.16.250.0/24`, which is the VPC network. The VPC subnet reaches the internet and on-premises through VPC routing. A VPC route table entry sends `192.168.100.0/24` to the next hop `172.16.250.254`.

## Before you begin

1. A **localnet CUDN**: [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md). On ROVS the OVS bridge and bridge mapping it depends on are already there; you only create the CUDN and the VNI attachment.
2. A **Layer 2 CUDN**: [24 -- Create a Layer 2 CUDN overlay network on ROVS](24-cudn-layer2-networking.md).
3. Both CUDNs must include the namespace where the router pod will run in their `namespaceSelector`.
4. Permission to create a custom SecurityContextConstraint and run a privileged pod.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud.
- **CUDN** (ClusterUserDefinedNetwork): a network that the cluster defines. This page uses Layer 2, localnet, primary and secondary CUDNs.
- **Layer 2 CUDN**: an isolated overlay. It exists entirely within OVN, with no physical network mapping and no VPC subnet association.
- **Localnet CUDN**: a CUDN that is mapped directly to a VPC subnet.
- **UDN** (User Defined Network): the namespace-level counterpart of a CUDN, named in IBM's page titles that this page cites.
- **VNI** (virtual network interface): the VPC resource that Step 2 creates and attaches to the cluster on a VLAN, so the VPC knows about the router's traffic.
- **SCC** (SecurityContextConstraints): an OpenShift security policy. The router's SCC grants `NET_ADMIN`, `NET_RAW` and `SYS_MODULE`.
- **PDB** (PodDisruptionBudget): a policy that keeps at least one router pod available during cluster maintenance.
- **Multus**: the component that attaches secondary networks to a pod, as named in the `k8s.v1.cni.cncf.io/networks` annotation.
- **IPAM** (IP address management): the assignment of an address to an interface. With `ipam.mode: Disabled`, nothing assigns one.

Option A, the BGP pattern, is on [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md). This page is Option B.

Names in the captured output on this page are replaced with example names (`team-alpha-*`). Only the names changed. Every other value is as captured.

## Option B: The Router Pod Pattern

Option B is a pod with one interface on the Layer 2 CUDN and one on a localnet CUDN, forwarding between them.

### A pod on a localnet CUDN is documented by both vendors

Both vendors say that pods attach to a localnet network. IBM: *"An OVN Localnet network provides virtual servers and pods with direct VLAN access to the underlying VPC network infrastructure"*. Its [network design page](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-network-design) names *"a gateway pod or virtual server that is connected to an OVN Localnet to provide ingress and egress to the VPC subnet and a VPC route"*, which is this pattern. Red Hat: *"If omitted, users must configure static IP addresses for the pods."*

A regular pod attaches to a localnet CUDN, is admitted, and runs. IPAM is disabled, so nothing assigns the pod an address, and you supply it. You can supply it with an `ips` list in the Multus annotation (for endpoints, not for the router's own interfaces), or by hand inside the container, which is what the setup script in Step 3 does. See [21 -- Choose and configure CUDN and UDN networks on ROVS](21-understanding-cudn-and-udn.md#pods-on-localnet).

A router pod of exactly this shape ran on a ROVS cluster, with one interface on a Layer 2 secondary CUDN and one on a localnet CUDN:
<!-- ev: localnet-pod-found -->

```
$ oc get pod pod-router-... -o jsonpath='{.metadata.annotations.k8s\.v1\.cni\.cncf\.io/networks}'
[{"interface":"net1","name":"team-alpha-layer2-routed-vdi","namespace":"team-alpha-pod-routers"},
 {"interface":"net2","name":"team-alpha-localnet-rtr-uplink","namespace":"team-alpha-pod-routers",
  "mac":"02:00:01:CC:C1:AF"}]
```

Option B was then built from scratch, as [What actually happens when you run this](101-layer2-router-pod-verify-and-operate.md#what-actually-happens-when-you-run-this-measured) shows. It worked.

### Supportability is open

What is open is supportability, not possibility. IBM's network design names *"a gateway pod or virtual server that is connected to an OVN Localnet"*, but it names a shape rather than shipping a procedure. IBM's [localnet UDN examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples) page attaches only virtual servers, and no `virtualization-solutions` topic builds a gateway pod. Option A, by contrast, has enabling steps that IBM publishes verbatim. For a routed segment built from IBM-published steps, use Option A, or give each VM its own localnet interface instead of routing through a pod.

### Why a router pod

A Layer 2 CUDN exists entirely within OVN. There is no physical network mapping, no VPC subnet association, and no path to anything outside the cluster's overlay. If a VM on a Layer 2 network sends a packet to an external IP, the packet has nowhere to go.

A localnet CUDN, by contrast, is mapped directly to a VPC subnet. Traffic on a localnet reaches the VPC and, from there, the internet or on-premises networks.

The router pod connects these two worlds. It has one interface on the Layer 2 CUDN and another on the localnet CUDN, with IP forwarding enabled. VMs on the Layer 2 network use the router pod as their default gateway. The router receives their traffic on its Layer 2 interface and forwards it out through its localnet interface into the VPC.

## How the router pod forwards traffic

The diagram at the top of this page shows the layout.

The flow for a VM reaching the internet:

1. VM-1 (192.168.100.2) sends a packet to an external IP. Its default gateway is 192.168.100.1.
2. The packet arrives at the router pod's `int1` interface on the Layer 2 CUDN.
3. The router pod has IP forwarding enabled. It forwards the packet out its `ext` interface on the localnet CUDN.
4. The packet enters the VPC subnet (172.16.250.0/24) and follows VPC routing to its destination.
5. Return traffic arrives at the VPC subnet, hits the VPC route for 192.168.100.0/24 with next-hop 172.16.250.254, and reaches the router pod's `ext` interface.
6. The router pod forwards the return packet to VM-1 via the Layer 2 CUDN.

## Step 1: Set variables

The following variables are used throughout the remaining steps. Adjust them for your environment.

```bash
cluster_name="sno3"
region="eu-de"
zone="eu-de-2"
resource_group="${cluster_name}-rg"
vpc_name="${cluster_name}-vpc"
vm_subnet_name="${cluster_name}-vm-01"
security_group_name="${cluster_name}-sg"
cluster_id="<cluster-id>"      # from `ibmcloud ks clusters`

rtr_name="cudn-router-1"
rtr_namespace="project-cudn-1"
vlan_id=250                                # must match the localnet CUDN's vlan.access.id
int1_cidr="192.168.100.0/24"
ext_cidr="172.16.250.0/24"
ext_if_cidr="172.16.250.254/24"
int1_if_cidr="192.168.100.1/24"
gw_ip="172.16.250.1"
cudn_ext="vlan250"                         # your localnet CUDN
cudn_int1="cudn-layer2"                    # your Layer 2 CUDN
```

- `vlan_id` is the VLAN ID shared by the localnet CUDN and the VNI attachment. The range is 1-500; use 2-500.
- `ext_if_cidr` is the IP address of the router's external (localnet) interface. It must be an available IP on the VPC subnet.
- `int1_if_cidr` is the IP address of the router's internal (Layer 2) interface. VMs use this as their default gateway.
- `gw_ip` is the VPC subnet gateway, used as the router pod's default route.

## Step 2: Create IBM Cloud resources

The router pod needs a reserved IP on the VPC subnet and a VNI so the VPC knows about its traffic. You also need a VPC route so that return traffic for the Layer 2 CIDR is sent to the router pod's VPC IP.

```bash
ibmcloud target -r $region
ibmcloud target -g $resource_group

# Reserve an IP address for the router on the VPC subnet
ibmcloud is subnet-reserved-ip-create $vm_subnet_name \
  --name ${rtr_name}-rip \
  --address $(echo "$ext_if_cidr" | cut -d'/' -f1)

# Create the VNI in VPC, allowing IP spoofing because this router forwards
# packets whose source addresses are not its own (it does not translate them).
# A router that translates does not need the flag: see chapter 52.
rip_id=$(ibmcloud is subnet-reserved-ips $vm_subnet_name --output JSON \
  | jq -r --arg n "${rtr_name}-rip" '.[] | select(.name==$n) | .id')

ibmcloud is virtual-network-interface-create \
  --name ${rtr_name}-vni \
  --vpc $vpc_name \
  --rip $rip_id \
  --sgs $security_group_name \
  --allow-ip-spoofing true \
  --auto-delete false

vni_id=$(ibmcloud is virtual-network-interface ${rtr_name}-vni --output JSON | jq -r '.id')

# Attach it to the cluster. Use --worker WORKER_ID instead of --cluster-id
# if you want it pinned to the node the router pod runs on.
ibmcloud ks vni attach baremetal \
  --cluster-id $cluster_id \
  --vni $vni_id \
  --vlan $vlan_id \
  --auto-delete

# Create a VPC route: Layer 2 CIDR → router's external IP
default_route_table_id=$(ibmcloud is vpc-routing-tables $vpc_name \
  --output json | jq -r '.[] | select(.is_default == true) | .id')

ibmcloud is vpc-routing-table-route-create \
  $vpc_name \
  $default_route_table_id \
  --zone $zone \
  --destination $int1_cidr \
  --next-hop $(echo "$ext_if_cidr" | cut -d'/' -f1) \
  --name route-to-ocp-internal-network-1 \
  --action deliver \
  --priority 2 \
  --advertise true
```

The VPC route is critical. Without it, the VPC drops return traffic destined for 192.168.100.0/24, because the VPC has no knowledge of the OVN overlay network. The route tells the VPC: "to reach 192.168.100.0/24, send traffic to 172.16.250.254 (the router pod's VNI IP)."

Set `--allow-ip-spoofing` when you create the VNI for a floating attachment. A VNI attached with `--cluster-id` cannot have its properties changed in place. That includes the IP spoofing setting, security groups and infrastructure NAT. If you need to change one, run `ibmcloud ks vni detach`, change it with `ibmcloud is virtual-network-interface-update`, then attach again. See [14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md).

## Step 3: Deploy the router pod

The router's `ext` interface must carry the MAC address of the VNI from Step 2, because the VPC delivers the router's traffic to that MAC. Read it from the attachment:

```bash
ext_mac=$(ibmcloud ks vni ls --cluster-id $cluster_id 2>/dev/null \
  | awk -v ip="$(echo "$ext_if_cidr" | cut -d'/' -f1)" '$3==ip {print tolower($4)}')
echo $ext_mac
```

Without the `mac` entry in the annotation, the router pod ran and reached the VM behind it, but a ping from the VPC to that VM never arrived on `ext`: the interface had a random MAC, not the VNI's.
<!-- ev: router-mac-run -->

The router pod is a CentOS Stream 9 container with privileged network capabilities. It requires several Kubernetes resources to operate correctly.

| Resource | Purpose |
|---|---|
| **ConfigMap** | Shell script that configures IP forwarding and iptables rules. Separating config from the image makes it easy to modify routing logic without rebuilding containers. |
| **ServiceAccount** | Identity for the pod, required for RBAC and to run with specific security contexts. |
| **ClusterRole** | Grants permission to read network and node resources if needed for routing decisions. |
| **ClusterRoleBinding** | Links the ServiceAccount to the ClusterRole. |
| **SecurityContextConstraints** | OpenShift security policy granting `NET_ADMIN`, `NET_RAW`, and `SYS_MODULE` capabilities required for configuring routing and iptables. |
| **Deployment** | Manages the router pod with rolling updates, liveness/readiness probes, and automatic restart on failure. |
| **PodDisruptionBudget** | Ensures at least one router pod remains available during cluster maintenance, preventing network outages for L2 VMs. |

Table: Resources that the Step 3 manifest creates

The full manifest:

```bash
cat << EOF | oc apply -f -
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: ${rtr_name}-config
  namespace: $rtr_namespace
data:
  setup-routing.sh: |
    #!/bin/bash
    set -e

    # Install required packages
    dnf install -y procps-ng iproute iptables iputils net-tools tcpdump bind-utils

    # Enable IP forwarding
    sysctl -w net.ipv4.ip_forward=1

    # Configure interface IPs statically
    ip addr add \${ext_if_cidr} dev ext
    ip addr add \${int1_if_cidr} dev int1

    # Bring interfaces up
    ip link set ext up
    ip link set int1 up

    # Remove the default route created via eth0 (the pod network)
    ip route del default

    # Set new default route via the localnet interface
    ip route add default via \${gw_ip} dev ext

    # Allow forwarding between interfaces
    iptables -A FORWARD -i ext -o int1 -j ACCEPT
    iptables -A FORWARD -i int1 -o ext -j ACCEPT

    # Allow established and related connections
    iptables -A FORWARD -m state --state ESTABLISHED,RELATED -j ACCEPT

    echo "Layer 3 routing configured successfully"

    # Keep container running and monitor interfaces
    while true; do
      if ! ip link show ext &>/dev/null || ! ip link show int1 &>/dev/null; then
        echo "Network interfaces not available, waiting..."
        sleep 5
        continue
      fi
      echo "\$(date): Routing table status"
      ip route show
      sleep 30
    done
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: ${rtr_name}-sa
  namespace: $rtr_namespace
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: ${rtr_name}-role
rules:
- apiGroups: [""]
  resources: ["nodes"]
  verbs: ["get", "list"]
- apiGroups: ["k8s.cni.cncf.io"]
  resources: ["network-attachment-definitions"]
  verbs: ["get", "list"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: ${rtr_name}-binding
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: ${rtr_name}-role
subjects:
- kind: ServiceAccount
  name: ${rtr_name}-sa
  namespace: $rtr_namespace
---
apiVersion: security.openshift.io/v1
kind: SecurityContextConstraints
metadata:
  name: ${rtr_name}-scc
allowHostDirVolumePlugin: true
allowHostIPC: false
allowHostNetwork: false
allowHostPID: false
allowHostPorts: false
allowPrivilegedContainer: true
allowPrivilegeEscalation: true
allowedCapabilities:
- NET_ADMIN
- NET_RAW
- SYS_MODULE
- SYS_ADMIN
defaultAddCapabilities: null
fsGroup:
  type: RunAsAny
priority: 10
readOnlyRootFilesystem: false
requiredDropCapabilities:
- KILL
- MKNOD
- SETUID
- SETGID
runAsUser:
  type: RunAsAny
seLinuxContext:
  type: MustRunAs
supplementalGroups:
  type: RunAsAny
users:
- system:serviceaccount:$rtr_namespace:${rtr_name}-sa
volumes:
- configMap
- emptyDir
- projected
- secret
- hostPath
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${rtr_name}
  namespace: $rtr_namespace
  labels:
    app: ${rtr_name}
spec:
  replicas: 1
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 1
      maxSurge: 1
  selector:
    matchLabels:
      app: ${rtr_name}
  template:
    metadata:
      labels:
        app: ${rtr_name}
      annotations:
        k8s.v1.cni.cncf.io/networks: |
          [
            {
              "name": "$cudn_ext",
              "interface": "ext",
              "mac": "$ext_mac"
            },
            {
              "name": "$cudn_int1",
              "interface": "int1"
            }
          ]
    spec:
      serviceAccountName: ${rtr_name}-sa
      securityContext:
        runAsNonRoot: false
        runAsUser: 0
      affinity:
        podAntiAffinity:
          preferredDuringSchedulingIgnoredDuringExecution:
          - weight: 100
            podAffinityTerm:
              labelSelector:
                matchExpressions:
                - key: app
                  operator: In
                  values:
                  - ${rtr_name}
              topologyKey: kubernetes.io/hostname
      containers:
      - name: ${rtr_name}
        image: quay.io/centos/centos:stream9
        command: ["/bin/bash"]
        args: ["/scripts/setup-routing.sh"]
        securityContext:
          capabilities:
            add:
            - NET_ADMIN
            - NET_RAW
            - SYS_MODULE
          privileged: true
          allowPrivilegeEscalation: true
        resources:
          requests:
            cpu: 100m
            memory: 128Mi
          limits:
            cpu: 500m
            memory: 512Mi
        volumeMounts:
        - name: config
          mountPath: /scripts
        - name: modules
          mountPath: /lib/modules
          readOnly: true
        env:
        - name: ext_if_cidr
          value: "$ext_if_cidr"
        - name: int1_if_cidr
          value: "$int1_if_cidr"
        - name: gw_ip
          value: "$gw_ip"
        - name: ext_cidr
          value: "$ext_cidr"
        - name: int1_cidr
          value: "$int1_cidr"
        livenessProbe:
          exec:
            command:
            - /bin/bash
            - -c
            - |
              ip link show ext && ip link show int1
          initialDelaySeconds: 60
          periodSeconds: 30
          timeoutSeconds: 5
          failureThreshold: 3
        readinessProbe:
          exec:
            command:
            - /bin/bash
            - -c
            - |
              iptables -L FORWARD | grep -q ACCEPT
          initialDelaySeconds: 30
          periodSeconds: 10
          timeoutSeconds: 5
          failureThreshold: 3
      volumes:
      - name: config
        configMap:
          name: ${rtr_name}-config
          defaultMode: 0755
      - name: modules
        hostPath:
          path: /lib/modules
          type: Directory
      restartPolicy: Always
      dnsPolicy: ClusterFirst
      terminationGracePeriodSeconds: 30
---
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: ${rtr_name}-pdb
  namespace: $rtr_namespace
spec:
  minAvailable: 1
  selector:
    matchLabels:
      app: ${rtr_name}
---
EOF

# Bind the SCC to the service account
oc adm policy add-scc-to-user ${rtr_name}-scc \
  system:serviceaccount:$rtr_namespace:${rtr_name}-sa
```

## Understanding the Deployment

### Three interfaces

The router pod gets three network interfaces:

- `eth0` is the default pod network, used for Kubernetes health checks and management traffic. It is not used for routing.
- `ext` is attached to the localnet CUDN (`$cudn_ext`). This is the VPC-facing interface.
- `int1` is attached to the Layer 2 CUDN (`$cudn_int1`). This is the internal-facing interface.

The `k8s.v1.cni.cncf.io/networks` annotation tells Multus which secondary networks to attach and what to name each interface inside the pod.

### Static IP assignment

The setup script assigns the IPs of `ext` and `int1`, not IPAM. This is essential because the external IP must match the reserved VPC IP, and the internal IP must be the gateway address that VMs are configured to use.

An `ips` list in the `k8s.v1.cni.cncf.io/networks` annotation also configures an interface before the container starts. It worked for **endpoint** pods on a localnet CUDN with `ipam.mode: Disabled` ([21 -- Choose and configure CUDN and UDN networks on ROVS](21-understanding-cudn-and-udn.md#pods-on-localnet)). **Do not use it on the router's own Layer 2 interface.** With `ips` on `int1`, a VM's packets for an address beyond the router reached the Layer 2 network but never arrived at the router. With the address set by hand, they arrived (see [the run with the VPC leg](101-layer2-router-pod-verify-and-operate.md#the-router-pod-with-the-vpc-leg-measured)). That is why the script form is the one used here.

### Privileged security context

The router pod needs `NET_ADMIN` to configure IP forwarding and iptables rules, `NET_RAW` for ICMP diagnostics, and `SYS_MODULE` to load kernel modules if needed. The custom SCC grants these capabilities while still dropping unnecessary ones like `KILL` and `SETUID`.

### Pod anti-affinity

If you scale the deployment to multiple replicas, the anti-affinity rule prefers scheduling router pods on different nodes for resilience.

### Liveness and readiness probes

The liveness probe checks that both network interfaces exist. The readiness probe checks that iptables forwarding rules are in place. If either fails, Kubernetes restarts or stops routing traffic to the pod.

### ConfigMap-based configuration

The routing logic lives entirely in the ConfigMap. Environment variables supply the IP addresses and CIDRs. This separation means you can change routing behaviour by editing the ConfigMap without rebuilding or changing the container image.

## Step 4: Verify the router pod

```bash
# Check pod status
oc get pods -l app=${rtr_name} -n $rtr_namespace

# Check logs for successful setup
oc logs -l app=${rtr_name} -n $rtr_namespace

# Open a shell in the router pod
oc exec -it deployment/${rtr_name} -n $rtr_namespace -- /bin/bash
```

Inside the router pod, verify the routing table. The next block is the captured output of the Step 3 Deployment, with `ext` on `192.168.199.250/24` and `int1` on `192.168.160.1/24`:

```
$ oc logs deploy/${rtr_name} -n $rtr_namespace | tail -9
net.ipv4.ip_forward = 1
Layer 3 routing configured successfully
Thu Sep 10 05:51:29 UTC 2026: Routing table status
default via 192.168.199.1 dev ext
100.64.0.0/16 via 172.17.2.1 dev eth0
169.254.64.5 via 172.17.2.1 dev eth0
172.17.0.0/17 via 172.17.2.1 dev eth0
172.17.2.0/24 dev eth0 proto kernel scope link src 172.17.2.158
172.21.0.0/16 via 172.17.2.1 dev eth0
192.168.160.0/24 dev int1 proto kernel scope link src 192.168.160.1
192.168.199.0/24 dev ext proto kernel scope link src 192.168.199.250
```

Confirm these four things:

- The default route goes via `ext` (the localnet interface), not `eth0`.
- The Layer 2 CIDR is routed via `int1` (the Layer 2 interface).
- Both `ext` and `int1` have the expected IP addresses.
- The remaining `eth0` routes are the cluster's own: pod, service and masquerade CIDRs. **Read yours off your cluster; they are not `10.128.x`.** In this capture the pod network was `172.17.0.0/17` and the service network `172.21.0.0/16`.

Verify external reachability from the internal interface:

```bash
oc exec deploy/${rtr_name} -n $rtr_namespace -- ping -c2 -I ${int1_if_cidr%/*} 1.1.1.1
```

This step tells you whether the VNI attachment took. A successful ping means the router can forward Layer 2 traffic out to the VPC and beyond. A failure here points to the VNI attachment, not the pod. The router pod builds identically whether or not a VNI is attached on `$vlan_id`; the difference only shows up at this ping.

Without the VNI attachment (Step 2 skipped), everything up to this point looked perfect, and the ping did this:

```
$ oc exec deploy/scratch-w3c-rtr -n scratch-w3c-net -- ping -c 2 -W 3 192.168.199.1
2 packets transmitted, 0 received, +2 errors, 100% packet loss

$ oc exec deploy/scratch-w3c-rtr -n scratch-w3c-net -- ip neigh show dev ext
192.168.199.251 lladdr 0a:58:c0:a8:c7:fb REACHABLE     # another pod, same worker node
192.168.199.252 FAILED                                 # another pod, different worker node
192.168.199.1   FAILED                                 # the VPC subnet gateway
```

`ip neigh` is the faster diagnostic: `FAILED` is ARP getting no answer, which means the frames are leaving `br-eth1` on your VLAN and nothing in the VPC is picking them up.

## Step 5: Configure VMs to use the router

VMs on the Layer 2 CUDN need to set the router pod's internal IP as their default gateway. With cloud-init:

```yaml
cloudInitNoCloud:
  userData: |-
    #cloud-config
    user: centos
    password: changeme
    chpasswd: { expire: False }
    bootcmd:
    - nmcli -g NAME connection show | grep -qx eth0-static || nmcli connection add type ethernet con-name eth0-static ifname eth0
    - nmcli connection modify eth0-static ipv4.addresses 192.168.100.2/24
    - nmcli connection modify eth0-static ipv4.gateway 192.168.100.1
    - nmcli connection modify eth0-static ipv4.method manual
    - nmcli connection modify eth0-static ipv4.dns 10.68.70.4,10.68.70.5
    - nmcli connection up eth0-static
```

The gateway `192.168.100.1` is the router pod's `int1` interface. DNS servers need to be addresses reachable via the VPC (such as the IBM Cloud DNS resolvers for your region).

This cloud-init assumes the VM's **only** interface is the Layer 2 CUDN, which is the shape [32 -- Create a VM on a Layer 2 CUDN overlay network on ROVS](32-vm-on-layer2.md) builds: one `multus` network, no pod-network interface, so the guest names it `eth0`. If your VM also has a `masquerade` interface on the default pod network, the Layer 2 NIC is the *second* one, and this `nmcli` block reconfigures the wrong interface. It does so silently, because the commands still succeed. Check with `ip -br addr` in the guest before writing the addresses in.

Once the VM boots, ping an address in the VPC from it. [What actually happens when you run this](101-layer2-router-pod-verify-and-operate.md#what-actually-happens-when-you-run-this-measured) shows the measured run through the router pod.

## Where these come from

IBM statements on this page come from the following pages.

- [Designing your network for Red Hat OpenShift virtualization on IBM Cloud VPC](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-network-design). Two sentences from it carry the router pattern, verbatim: *"An OVN Localnet network provides virtual servers and pods with direct VLAN access to the underlying VPC network infrastructure"*, and *"They require a gateway pod or virtual server that is connected to an OVN Localnet to provide ingress and egress to the VPC subnet and a VPC route."*
- [Localnet UDN examples](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-localnet-udn-examples).

Quotes are verbatim; if one reads oddly, that is IBM's wording.

## Next steps

- [101 -- Check and troubleshoot the Layer 2 router pod on ROVS](101-layer2-router-pod-verify-and-operate.md): what the router pod did when run, then updating, troubleshooting and cleanup.
