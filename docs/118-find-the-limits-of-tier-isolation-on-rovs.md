# Test the limits of tier isolation for VMs on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-09 -->
<!-- style: v1 -->

Check the web tier's front door, see that a secondary interface bypasses the policies, spot three setups the API accepts and ignores, then clean up.

By the end of this page you know where tier isolation stops on ROVS, you have seen three configurations the API accepts but does not honour, and the lab is cleaned up.

This page continues from [117 -- Apply and test tier policies on a ROVS primary UDN](117-test-tier-policies-on-a-rovs-primary-udn.md). It uses the namespaces, the CUDN, the three VMs and the variables set up in [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md).

![Diagram: the web tier's Route returns 503 and its egress works through the node; db-vm's primary address drops web-vm's connection, while its secondary address on a Layer 2 CUDN accepts it.](images/118/tier-limits.drawio.svg)

[Download the diagram](images/118/tier-limits.drawio.svg) to edit it in draw.io.

The diagram shows where tier isolation stops. `web-vm` has a primary interface on the primary Layer 2 CUDN `scratch-3tier-net`, at `10.200.0.3` with gateway `10.200.0.1`, and an `eth0` at `172.17.1.151` that is infrastructure-locked. A `Route` from the ingress router, which is on the default network, returned 503, because no address of the web tier is reachable from the default network. Outbound traffic from `web-vm` works: OVN gives the primary network its own gateway router and sends egress out through the node by SNAT, so `web-vm` reached the internet. A secondary Layer 2 CUDN, `scratch-3tier-legacy-secondary`, `10.210.0.0/24`, was added in the web and db namespaces and attached to both VMs. `db-vm` has the primary address `10.200.0.5/16`, with `NetworkPolicy` in force, a secondary address `10.210.0.2/24`, and an `eth0` at `172.17.1.159`. From `web-vm`, port 5432 on the primary address timed out, and port 5432 on the secondary address connected and served HTTP 200, because no policy applies to the secondary interface.

## Before you begin

- The tier policies applied in [117 -- Apply and test tier policies on a ROVS primary UDN](117-test-tier-policies-on-a-rovs-primary-udn.md).
- The three-tier application from [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md): its namespaces, the CUDN, the three VMs and the variables.
- A logged-in `oc` session on the cluster, as set up in [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).

## Terms used in this tutorial

- **UDN** (user-defined network): A **primary** UDN replaces the pod network for the namespaces it covers, so an ordinary `NetworkPolicy` governs it.
- **CUDN** (ClusterUserDefinedNetwork): the cluster-scoped form of a UDN. One CUDN can span several namespaces, as in [Step 4](62-end-to-end-three-tier-app.md#step-4-create-one-cudn-spanning-all-three-namespaces).
- **Primary network** and **secondary network**: the primary network is the one a primary UDN replaces the pod network with. A secondary network is an interface on a VM that is not its primary one.
- **NAD** (NetworkAttachmentDefinition): the object a CUDN creates in each namespace it covers, naming the underlying network.
- **OVN** and **OVS**: OVN enforces `NetworkPolicy` as ACLs in OVS on the node.
- **MultiNetworkPolicy**: the policy resource for secondary networks.
- **NSX DFW** (NSX Distributed Firewall): a rule set enforced in the hypervisor on every vNIC.
- **ODF** (OpenShift Data Foundation): provides the `ocs-storagecluster-ceph-rbd-virtualization` StorageClass the VMs in this tutorial use.
- **SNAT** (source network address translation): how egress from a primary UDN leaves through the node.
- **BGP** (Border Gateway Protocol): the route advertisement in which OVN advertises the UDN subnet with FRR and VPC routes point it at the worker node IPs, as [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md) describes.
- **VMI** (VirtualMachineInstance): the object that runs, as distinct from the `VirtualMachine` you wrote.
- **cloud-init**: first-boot configuration of the guest, covered in [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md).

## Step 10: Check the web tier's front door and where policy stops

A primary Layer 2 UDN is **not** a closed overlay. The two directions behave differently.

### Outbound: it works

OVN gives a primary UDN its own gateway router and SNATs egress out through the node. A VM on a primary UDN reaches the VPC and the internet. This is how [Step 5](62-end-to-end-three-tier-app.md#step-5-build-the-three-vms) installed `nmap-ncat`, and `nc` is the measuring instrument in Steps [7](117-test-tier-policies-on-a-rovs-primary-udn.md#step-7-prove-the-positive-case-first-with-no-policies), [8](117-test-tier-policies-on-a-rovs-primary-udn.md#step-8-apply-the-tier-policies-and-re-test-positive-first), [9](117-test-tier-policies-on-a-rovs-primary-udn.md#step-9-tell-refused-from-dropped) and 11. With no egress, not one measurement in this tutorial could have been taken.

From `web-vm`:
<!-- ev: egress -->

```bash
curl -s -m 10 -o /dev/null -w 'ext=%{http_code}\n' https://mirror.stream.centos.org/
```

```
ext=200
```

The pod annotation says the same thing structurally. The UDN interface has a gateway; `eth0` does not:

```
default                             role=infrastructure-locked  gw=none
scratch-3tier-web/scratch-3tier-net role=primary                gw=["10.200.0.1"]
```

The rendered NAD carries `"joinSubnet"` and `"transitSubnet"` -- the machinery that carries this network off the node.

Red Hat's support matrix states it. In *Multiple networks*, "UserDefinedNetwork and NetworkAttachmentDefinition support matrix", the **`north-south traffic`** row is ✓ for `Layer2` and `Layer3` on a **primary** network and on a `ClusterUserDefinedNetwork`, and ✗ for `Layer2` and `Layer3` on a **secondary** network. ovn-kubernetes puts it in prose: *"OVN-Kubernetes currently doesn't support north-south traffic for secondary networks... Primary networks on the other hand has full support for all features as present on cluster default network."*

Do not read [61 -- Run two VMs on an isolated Layer 2 network on ROVS](61-end-to-end-layer2-isolated-vms.md) across to this tutorial. That network is closed because it is `role: Secondary`. A `role: Primary` UDN is a different object. **If you need egress containment on a primary UDN, that is an `EgressFirewall` or a VPC-edge control ([27](27-egress-ip-and-firewall.md)) -- it is not a property you get for free from the network.**

### Outbound: a UDN pod cannot reach default-network services

Red Hat: *"A user-defined network pod is isolated from the default network, which means that most default network services are inaccessible. For example, a user-defined network pod cannot currently access the OpenShift Container Platform image registry."*

From `web-vm`, against the `image-registry` ClusterIP:
<!-- ev: registry-cut -->

```
registry=000   curl exit 28 (timed out)
```

External `dnf` worked; the internal registry did not. Source-to-image builds and `oc new-app` from Git do not work in a primary-UDN namespace either. Design your build pipeline outside it.

### Inbound: the front door a primary UDN does not give

Making the web tier reachable from outside is a separate problem. The obvious attempt is a `Service` and a `Route`. **Prove the service first, then try the Route** -- otherwise a failure at the edge is indistinguishable from a dead application.

```bash
cat <<EOF | oc apply -f -
apiVersion: v1
kind: Service
metadata: {name: web-svc, namespace: ${ns_web}}
spec:
  selector: {vm.kubevirt.io/name: web-vm}
  ports: [{name: http, port: 8080, targetPort: 8080, protocol: TCP}]
EOF
```

From a pod **inside** the UDN, all three addressings answered:

```bash
oc run cli-web -n ${ns_web} --image=registry.access.redhat.com/ubi9/ubi:latest --command -- sleep 3600
oc exec -n ${ns_web} cli-web -- curl -s -m 8 -o /dev/null -w 'podIP=%{http_code}\n'     http://${ip_web}:8080/
oc exec -n ${ns_web} cli-web -- curl -s -m 8 -o /dev/null -w 'clusterIP=%{http_code}\n' http://$(oc get svc web-svc -n ${ns_web} -o jsonpath='{.spec.clusterIP}'):8080/
oc exec -n ${ns_web} cli-web -- curl -s -m 8 -o /dev/null -w 'dns=%{http_code}\n'       http://web-svc.${ns_web}.svc.cluster.local:8080/
```

```
podIP=200
clusterIP=200
dns=200
```

That is the positive control: the web tier is listening, the `Service` selects it, and the endpoints resolve. Now the Route:

```bash
oc create route edge web-route --service=web-svc --port=http -n ${ns_web}
curl -sk -o /dev/null -w '%{http_code}\n' \
  https://$(oc get route web-route -n ${ns_web} -o jsonpath='{.spec.host}')/
```

```
503
```

**`503` at the edge against a service that returned `200` from inside the network a moment earlier.** As a second control, the cluster's own console `Route` returned `200` from the same client at the same time, so the ingress path itself was healthy.
<!-- ev: route-503 -->

This is documented, not a cluster fault. In the same support matrix, the **`Routes`** row is ✗ for `Layer2` and `Layer3` on a primary `UserDefinedNetwork` and on a `ClusterUserDefinedNetwork`, while `Services` is ✓. **A `Route` to a primary-UDN workload is not a supported configuration.**

From a pod in an ordinary, non-UDN namespace, *no* address of the web tier was reachable:

```
-> web-vm UDN address    10.200.0.3:8080      curl exit 28 (timed out)
-> web-vm eth0 address   172.17.1.151:8080    curl exit 28 (timed out)
-> web-svc ClusterIP     172.21.248.11:8080   curl exit 28 (timed out)
```

The ingress routers live on the cluster default network, which is where that pod is. The `Service` has two `EndpointSlices`, one per interface:

```bash
oc get endpointslice -n ${ns_web}
```

```
web-svc-6ndm9  IPv4  8080  10.200.0.3      ← the UDN address
web-svc-hpvqt  IPv4  8080  172.17.1.151    ← the infrastructure-locked eth0
```

Do not explain the `503` as the router picking the wrong slice. **Neither** address is reachable from where the router sits. Whichever one it resolves, it gets nothing.

Two paths do work, both covered in [25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md):

1. **BGP route advertisement on the primary network** ([25](25-layer2-with-router-pattern.md) Option A). OVN advertises the UDN subnet with FRR and VPC routes point it at the worker node IPs. The tier network stays primary, so **your `NetworkPolicy` boundaries stay intact**. This is the option to prefer.
2. **A second, localnet attachment on the web VM only.** It puts the web VM on a VPC subnet with a VNI and a security group ([60](60-end-to-end-localnet-vm.md), [16](16-vpc-load-balancers.md)). But a localnet attachment is a **secondary** interface. Read Step 11 before choosing it.

Whichever you choose, the north-south boundary is a VPC security group at the VPC edge, and the same-worker caveat from [15](15-security-groups.md#same-worker-traffic-bypasses-security-groups) applies to it. The in-cluster `NetworkPolicy` boundary and the VPC security group boundary are different mechanisms at different places, enforced by different teams.

## Step 11: See the boundary you do not get

Everything in [Steps 1 to 5](62-end-to-end-three-tier-app.md#step-1-check-what-your-cluster-serves), [Steps 6 to 9](117-test-tier-policies-on-a-rovs-primary-udn.md#step-6-confirm-which-interface-a-policy-governs) and Step 10 holds only for traffic on the primary interface. This step shows what happens when a VM has a second interface. It is the demonstration the whole tutorial is built around.

Add a Layer 2 **secondary** CUDN across the web and db namespaces, attach it to both VMs, and restart them:

```bash
cat <<EOF | oc apply -f -
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: scratch-3tier-legacy-secondary
spec:
  namespaceSelector:
    matchExpressions:
    - key: kubernetes.io/metadata.name
      operator: In
      values: ["${ns_web}", "${ns_db}"]
  network:
    topology: Layer2
    layer2:
      role: Secondary
      ipam: {mode: Enabled, lifecycle: Persistent}
      subnets: ["10.210.0.0/24"]
EOF

for t in web db; do
  oc patch vm ${t}-vm -n scratch-3tier-${t} --type=json -p '[
   {"op":"add","path":"/spec/template/spec/domain/devices/interfaces/-",
    "value":{"name":"legacynet","bridge":{}}},
   {"op":"add","path":"/spec/template/spec/networks/-",
    "value":{"name":"legacynet","multus":{"networkName":"scratch-3tier-'${t}'/scratch-3tier-legacy-secondary"}}}]'
done

virtctl restart web-vm -n ${ns_web}
virtctl restart db-vm  -n ${ns_db}
```

Read the new addresses, and note the roles:
<!-- ev: secondary-open -->

```bash
oc get pod -n ${ns_db} -l vm.kubevirt.io/name=db-vm \
  -o jsonpath='{.items[0].metadata.annotations.k8s\.ovn\.org/pod-networks}' \
  | jq -r 'to_entries[] | "\(.key) role=\(.value.role // "secondary") ips=\(.value.ip_addresses)"'
```

```
default                                  role=infrastructure-locked ips=["172.17.1.159/24"]
scratch-3tier-db/...-legacy-secondary    role=secondary             ips=["10.210.0.2/24"]
scratch-3tier-db/scratch-3tier-net       role=primary               ips=["10.200.0.5/16"]
```

Bring `eth1` up inside each guest (`sudo nmcli device connect eth1`). The **policies from [Step 8](117-test-tier-policies-on-a-rovs-primary-udn.md#step-8-apply-the-tier-policies-and-re-test-positive-first) are still in force and unchanged**. Run the denied flow twice, once to each address of the same destination VM:

```bash
# from web-vm
nc -zv -w 6 10.200.0.5 5432    # db-vm, primary UDN address
nc -zv -w 6 10.210.0.2  5432    # db-vm, secondary CUDN address
curl -s -m 6 -o /dev/null -w "HTTP=%{http_code}\n" http://10.210.0.2:5432/
```

```
Ncat: TIMEOUT.                        ← primary interface: denied
Ncat: Connected to 10.210.0.2:5432.   ← secondary interface: wide open
HTTP=200                              ← and it serves real traffic
```

The source VM, destination VM, port, service and policies were the same. **One address was enforced and one was not.**

Adding the source walkthrough's exact policy shape changes nothing:

```bash
cat <<EOF | oc apply -f -
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: allow-app-to-db-source-style, namespace: ${ns_db}}
spec:
  podSelector:
    matchLabels:
      vm.kubevirt.io/name: db-vm
  policyTypes: [Ingress]
  ingress:
  - from:
    - podSelector:
        matchLabels:
          vm.kubevirt.io/name: app-vm
    ports:
    - {protocol: TCP, port: 5432}
EOF
```

```
# from web-vm, again:
Ncat: Connected to 10.210.0.2:5432.
```

!!! warning "A `NetworkPolicy` does not police a VM's CUDN secondary interfaces"
    This is the headline result, not a subtlety. `NetworkPolicy` covers the primary network -- including a primary UDN. Secondary networks are `MultiNetworkPolicy`'s job, and `MultiNetworkPolicy` is off by default on ROVS.

    So on a ROVS cluster as delivered, **traffic on a Layer 2 or localnet secondary CUDN has no in-cluster enforcement point.** `MultiNetworkPolicy` blocked and allowed traffic correctly once turned on, but IBM says turning it on is not officially supported on ROVS ([26](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)). The options on that segment are a router pod ([25](25-layer2-with-router-pattern.md) Option B) or a guest firewall.

    This also settles the Step 10 trade-off: giving the web VM a localnet attachment for external reachability re-opens exactly this hole on the web VM. If tier isolation matters more than convenience, use BGP advertisement and keep every tier interface primary.

## Step 12: Recognise three configurations the API accepts and does not honour

Nothing in the apply path objects to the three configurations in 12.1 to 12.3. All three are admitted without an error. None of them produces a message at `oc apply` time, so their failure signatures matter.

### 12.1 Two role: Primary CUDNs selecting one namespace

```bash
cat <<EOF | oc apply -f -
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: scratch-3tier-second-primary
spec:
  namespaceSelector:
    matchExpressions:
    - key: kubernetes.io/metadata.name
      operator: In
      values: ["${ns_db}"]
  network:
    topology: Layer2
    layer2:
      role: Primary
      ipam: {mode: Enabled, lifecycle: Persistent}
      subnets: ["10.201.0.0/24"]
EOF
```

```
clusteruserdefinednetwork.k8s.ovn.org/scratch-3tier-second-primary created
```

<!-- ev: two-primary-cudns -->
The second CUDN was created with no error. The truth is only in the status:

```bash
oc get clusteruserdefinednetwork scratch-3tier-second-primary \
  -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.message}{"\n"}{end}'
```

```
NetworkCreated=False primary network already exist in namespace
  "scratch-3tier-db": "scratch-3tier-net"
```

```bash
oc get net-attach-def -n ${ns_db}
```

```
NAME                             AGE
scratch-3tier-legacy-secondary   3m16s   ← from Step 11
scratch-3tier-net                19m     ← the primary network
```

There were two NADs, and neither of them was `scratch-3tier-second-primary`. The second CUDN produced nothing.

**A namespace has exactly one primary network.** Always read `.status.conditions` on a CUDN; `oc get` showing the object is not confirmation of anything.

### 12.2 Attaching a primary UDN via multus

```yaml
      networks:
      - name: tiernet
        multus:
          networkName: scratch-3tier-web/scratch-3tier-net    # a PRIMARY network
```

```
virtualmachine.kubevirt.io/multus-primary-vm created
```

<!-- ev: multus-primary -->
The VM was accepted and the DataVolume provisioned and bound. Then the VM never started:

```bash
oc get vm,vmi -n ${ns_web} | grep multus
```

```
virtualmachine.kubevirt.io/multus-primary-vm          Starting     False
virtualmachineinstance.kubevirt.io/multus-primary-vm  Scheduling   False
```

```bash
oc describe pod -n ${ns_web} -l vm.kubevirt.io/name=multus-primary-vm | tail -5
```

```
Warning  ErrorAllocatingPod  ovnk-controlplane  unexpected primary network
  "cluster_udn_scratch-3tier-net" specified with a NetworkSelectionElement ...
Warning  FailedCreatePodSandBox  kubelet  ... failed to add primary UDN pod
  request: failed to get pod annotation: timed out waiting for annotations
```

It sat in `Scheduling` and retried forever. `multus: networkName:` is the **secondary** attachment mechanism. A primary UDN is injected automatically -- a VM in a primary-UDN namespace does not name it.

### 12.3 A cloud-init volume with no matching devices.disks entry

```yaml
      devices:
        disks:
        - name: rootdisk           # cloudinitdisk is NOT listed here
          disk: {bus: virtio}
      volumes:
      - name: rootdisk
        dataVolume: {name: broken-cloudinit-vm-root}
      - name: cloudinitdisk        # ... but the volume exists
        cloudInitNoCloud:
          userData: |
            #cloud-config
            ...
```

The API accepts it, including under a full server-side dry run:

```bash
oc create --dry-run=server -f broken.yaml
# virtualmachine.kubevirt.io/dryrun-nodisk-vm created (server dry run)
```

The stored `VirtualMachine` keeps the mismatch exactly as written:

```bash
oc get vm broken-cloudinit-vm -n ${ns_web} \
  -o jsonpath='{range .spec.template.spec.domain.devices.disks[*]}{.name}{" "}{end}{"\n"}'
# rootdisk
```

On OpenShift Virtualization 4.21 (KubeVirt v1.7.4) the VMI did not keep the mismatch:
<!-- ev: nodisk-defaulting -->

```bash
oc get vmi broken-cloudinit-vm -n ${ns_web} \
  -o jsonpath='{range .spec.domain.devices.disks[*]}{.name}{" "}{end}{"\n"}'
# rootdisk cloudinitdisk
```

KubeVirt's defaulting added the missing disk when the VMI was created, the config drive was presented, and cloud-init ran. The guest accepted the password cloud-init was meant to set.

This is not a reason to carry on with the mismatch:

- The API does not tell you. `oc apply` succeeds and a server-side dry run succeeds.
- **What you wrote and what ran are different objects.** When a guest behaves unexpectedly, inspect the `VirtualMachineInstance`, not the `VirtualMachine`.
- Defaulting behaviour is a version-dependent kindness, not a contract. Write the `devices.disks` entry.

The source walkthrough omits the disk entry. On this cluster and version the disk was added and cloud-init ran, so the omission did not stop the database installing. The walkthrough's isolation claim is false regardless, for the reason demonstrated in Step 11: the traffic was on secondary interfaces that `NetworkPolicy` never saw.
<!-- ev: earlier-analysis -->

## Step 13: Clean up

The `ClusterUserDefinedNetwork` objects are **cluster-scoped** -- deleting the namespaces does not remove them.

```bash
oc delete vm --all -n ${ns_web}
oc delete vm --all -n ${ns_app}
oc delete vm --all -n ${ns_db}

oc delete ns ${ns_web} ${ns_app} ${ns_db}

oc delete clusteruserdefinednetwork \
  scratch-3tier-net \
  scratch-3tier-legacy-secondary \
  scratch-3tier-second-primary
```

Confirm nothing survives:

```bash
oc get ns | grep scratch-3tier
oc get clusteruserdefinednetwork | grep scratch-3tier
```

Both commands must return nothing.

**If a namespace hangs in `Terminating`,** check for VM deletion protection. A VM carrying the label `kubevirt.io/vm-delete-protection: "true"` blocks garbage collection, and `oc delete ns` reports success and then hangs with `NamespaceDeletionContentFailure`. Remove the label from the VMs first. See [56 -- Check ROVS admission policies, VM deletion protection and RBAC](114-vm-admission-policies-and-rbac.md#vm-deletion-protection).

## Key results

1. **A `NetworkPolicy` selecting a VM does not police that VM's CUDN secondary interfaces.** It covers the primary network only. Check with the `k8s.ovn.org/pod-networks` command in [Step 6](117-test-tier-policies-on-a-rovs-primary-udn.md#step-6-confirm-which-interface-a-policy-governs) before you trust any policy.
2. **Never accept a negative connectivity test as proof of enforcement.** Prove the positive case first, from the same source, against the same service. `Connection refused` means nothing is listening; `TIMEOUT` means something dropped it. They are opposite findings.
3. **Two `role: Primary` CUDNs on one namespace are accepted and then do not work.** So is a primary UDN attached via `multus`, and so is a cloud-init volume with no disk entry. Read `.status.conditions` on CUDNs and read the `VirtualMachineInstance`, not the `VirtualMachine`.
4. **`k8s.ovn.org/primary-user-defined-network` cannot be added after the namespace exists.** Design the namespace layout before you create anything.
5. **Do not put `ocs-storagecluster-ceph-rbd` in a VM manifest.** Name `ocs-storagecluster-ceph-rbd-virtualization` explicitly, on every VM.
6. **Do not assume `MultiNetworkPolicy` is available.** On ROVS as delivered it is off by default (`useMultiNetworkPolicy` is `false`) and the CRD is not served. IBM says turning it on is not officially supported. Run `oc api-resources` first; once it is on, the resource shows as `multi-networkpolicies`.
7. **UDN isolation covers pod IP, ClusterIP and DNS -- not `NodePort`, `LoadBalancer` or `ExternalIP`.** Those reach across UDNs by design. A `default-deny-ingress` policy on the tier is what closes them, so write the boundary as a policy statement, not a topology statement.
8. **A primary UDN has egress; a secondary one does not.** North-south is checked for primary and unsupported for secondary in Red Hat's support matrix. Do not carry "Layer 2 is a closed overlay" across from [61](61-end-to-end-layer2-isolated-vms.md); that network is `role: Secondary`. What a primary UDN *does* cut is access to default-network services, including the internal image registry.

One more result surprises people arriving from NSX: on ROVS, the tier boundary is a **namespace** boundary. It is not a port group, a security group or a VLAN. If two workloads must be separated by policy that the platform enforces, they belong in different namespaces on a shared primary user-defined network. A design that puts them on separate secondary NICs has no platform boundary between them at all.

## Summary

| What | Result |
|---|---|
| Namespaces | 3, each created **with** the primary-UDN label -- it cannot be added later |
| Networks | **1** `ClusterUserDefinedNetwork`, `Layer2` / `Primary`, spanning all three namespaces |
| One CUDN per tier instead? | Pod IP, ClusterIP and DNS all time out -- no path for a policy to permit. `NodePort`, `LoadBalancer` and `ExternalIP` are the documented exception |
| Policies | 4 ordinary `NetworkPolicy` objects, `namespaceSelector` peers |
| Enforcement point | OVN ACLs in OVS on the worker node |
| `app-vm` → `db-vm` 5432 | Allowed -- `Connected`, `HTTP=200` |
| `web-vm` → `db-vm` 5432 | Denied -- `TIMEOUT`, after a baseline in which it connected |
| `web-vm` → `app-vm` 8080 | Allowed -- `Connected` |
| `db-vm` → `app-vm` 8080 | Denied -- `TIMEOUT` |
| Same denied flow over a **secondary** CUDN | **Allowed. `HTTP=200`. No in-cluster enforcement exists on that path as delivered** |
| `MultiNetworkPolicy` | Off by default on ROVS; worked once turned on, but IBM does not officially support turning it on |
| Inbound reachability of the web tier | Not delivered by a primary UDN; an edge `Route` returned `503` against a service proven `200` in-cluster, and `Routes` are ✗ in the UDN support matrix. Use BGP advertisement ([25](25-layer2-with-router-pattern.md)) |
| Outbound from a primary UDN | **Works** -- north-south is ✓ for a primary UDN and ✗ for a secondary one. `dnf` from a mirror succeeded; the internal image registry did not |
| VPC security groups between tiers | Not applicable -- tier-to-tier traffic is east-west in the overlay and never reaches the VPC fabric |

Table: Results of the three-tier build

## Where these come from

The network and policy resources are sourced in [21 -- Choose and configure CUDN and UDN networks on ROVS](21-understanding-cudn-and-udn.md#where-these-come-from) and [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#where-these-come-from).

## Next steps

- **[25 -- Connect Layer 2 VMs to the VPC on ROVS with BGP routes](25-layer2-with-router-pattern.md)** -- the two supported ways to give this stack a front door, and the only mechanism that filters a secondary segment.
- **[26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md)** -- the full policy API inventory, `AdminNetworkPolicy` for a cluster-wide baseline, and the two ROVS isolation gaps in detail.
- **[56 -- Check what a ROVS virtual machine runs as on the host](56-vm-security.md)** -- what a VM actually runs as on ROVS, the fifteen admission policies, and VM deletion protection.
- **[51 -- Control VM access and tenant isolation on ROVS with RBAC](51-rbac-and-multitenancy.md)** -- once tiers are namespaces, tier ownership is an RBAC question too.
- **[54 -- Install OpenShift GitOps and deploy a ROVS VM from Git](54-gitops-for-vms.md)** -- managing a namespace-per-tier layout where namespace creation order is load-bearing.
