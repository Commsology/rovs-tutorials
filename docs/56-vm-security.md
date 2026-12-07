# Check what a ROVS virtual machine runs as on the host
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-09 -->
<!-- style: v1 -->

Read what a ROVS virtual machine may do on its worker: the SCC, user, capabilities and Pod Security standard of its virt-launcher pod, with live output.

By the end of this page you know which SCC, user and capabilities a VM's launcher pod runs under, how it reaches `/dev/kvm` without privilege, and which pod holds host privilege.

![Diagram: the virt-handler device plugin advertises kvm, tun and vhost-net, the kubelet and container runtime inject /dev/kvm into the virt-launcher pod, and two other IBM-managed pods are listed with their SCCs.](images/56/launcher-privilege.drawio.svg)

[Download the diagram](images/56/launcher-privilege.drawio.svg) to edit it in draw.io.

The diagram shows one bare metal worker. The `virt-handler` pod runs under the SCC `kubevirt-handler`, which is host-privileged, and runs the device plugin. The plugin advertises `devices.kubevirt.io/kvm`, `tun` and `vhost-net` to the kubelet. The kubelet requests the device, and the plugin returns a device node specification. The container runtime injects `/dev/kvm` into the `virt-launcher` pod, which runs as UID 107 under the SCC `kubevirt-controller`. Two other IBM-managed pods are shown in the diagram. `kube-cni-linux-bridge-plugin` runs under the SCC `linux-bridge`, which is privileged and uses `hostPath`. `bridge-marker` runs under its own SCC, `bridge-marker`, which is not privileged.

## The series

- [56 -- Check what a ROVS virtual machine runs as on the host](56-vm-security.md): what a VM runs as on its worker, how QEMU reaches `/dev/kvm`, and where host privilege lives.
- [114 -- Check ROVS admission policies, VM deletion protection and RBAC](114-vm-admission-policies-and-rbac.md): the fifteen admission policies, VM deletion protection, and RBAC and tenancy.
- [115 -- Secure ROVS VM secrets, network traffic and audit logging](115-vm-secrets-network-and-audit.md): cloud-init Secrets, network security, and audit logging with the IBM audit webhook.
- [116 -- Check ROVS VM disk encryption, images and security controls](116-vm-encryption-and-security-checklist.md): disk encryption, image scanning, the hardening checklist, and the VMware comparison.

A VMware administrator evaluating OpenShift Virtualization asks what a VM gets to do on the host. In vSphere, `vmx` runs as a trusted process inside a hypervisor you control, and the isolation story is the hypervisor's. On OpenShift, a VM runs inside a pod.

This tutorial answers the question with output from a live ROVS cluster. It then covers the parts of the security model that are specific to IBM's managed offering: the **fifteen admission policies** that decide what a tenant may change, the **VM deletion guard**, and the fact that **cluster audit logging is off and cannot be turned on from inside the cluster**.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud, IBM's managed offering of OpenShift Virtualization.
- **SCC** (SecurityContextConstraint): an OpenShift object that a pod is admitted under. The pod's `openshift.io/scc` annotation records which one.
- **`virt-launcher`**: the pod behind every running VM. One VM has exactly one.
- **`virt-handler`**: the KubeVirt node agent that runs on each worker. It runs the device plugin, sets up the VM's networking in the launcher's namespace, and manages the libvirt socket.
- **Pod Security admission**: Kubernetes' built-in replacement for PodSecurityPolicy. It classifies a pod against three standards, `privileged`, `baseline` and `restricted`, and a namespace label decides whether a violating pod is rejected (`enforce`), logged (`audit`) or warned about (`warn`).
- **VMI** (VirtualMachineInstance): a different kind of object from the `VirtualMachine`.
- **UDN / CUDN**: the user defined network objects that VM interfaces attach to. This tutorial refers to localnet and Layer 2 CUDN attachments and to the primary UDN.
- **ODF** (OpenShift Data Foundation): the storage add-on whose StorageClasses carry the VM disks.

## The cluster used for the measurements

The values on this page come from one ROVS cluster in eu-de with three bare metal workers. This page calls it the reference cluster.
<!-- ev: tested-on -->

Other teams' names in the captured output are replaced with this series' example names (`my-vms`, `vdi-project`, `web-vm-01`, `rhel8-vm-08`, `rhel9-vm-02`). Only the names changed; every other value is as captured.

## Variables used in this tutorial

```bash
cluster_name="<your-cluster>"
region="eu-de"
vm_namespace="production"
vm_name="web-server-01"
```

## Older guidance that was false on the reference cluster

Published material, including internal Red Hat and IBM tutorial drafts, states that `virt-launcher` requires the **`privileged`** SCC, requires the **`NET_ADMIN`** capability, and that VM namespaces **must** be labelled `pod-security.kubernetes.io/enforce: privileged` or VMs will not start.

Each of those claims was false on the reference cluster. The commands are in the next two sections.
<!-- ev: unlearn-claims -->

Labelling a namespace `enforce: privileged` lowers the floor for every other pod in the namespace.

## What a VM runs as

Every running VM has exactly one `virt-launcher` pod behind it. This command asks the cluster which SCC each launcher pod was admitted under:

```bash
# Across every namespace on the cluster
oc get pods -A -l kubevirt.io=virt-launcher \
  -o jsonpath='{range .items[*]}{.metadata.annotations.openshift\.io/scc}{"\n"}{end}' \
  | sort | uniq -c
```

The label selector matches every `virt-launcher` pod, not only the running ones. On the reference cluster that is 33 pods: 16 in phase `Running`, one for each of the 16 Running VMs, and 17 in phase `Succeeded`, the terminated launchers left behind by VMs that were since stopped. All 33 returned the same answer. They cover Linux and Windows guests, pod-network and CUDN-attached VMs, and three namespaces:

```
  33 kubevirt-controller
```

None used `privileged`. The `openshift.io/scc` annotation is written once at admission and never revised, so the 17 completed pods record that every VM that had run on this cluster was admitted the same way. This command shows what `kubevirt-controller` permits:

```bash
oc get scc -o custom-columns='NAME:.metadata.name,PRIV:.allowPrivilegedContainer,CAPS:.allowedCapabilities'
```

The cluster returned 33 SCCs. These are the eight this tutorial refers to; the `...` marks rows trimmed from the real output:

```
NAME                             PRIV    CAPS
...
ibm-privileged-scc               true    [*]
ibm-restricted-scc               false   []
kubevirt-controller              false   [SYS_NICE NET_BIND_SERVICE]
kubevirt-handler                 true    <nil>
...
privileged                       true    [*]
restricted                       false   <nil>
restricted-v2                    false   [NET_BIND_SERVICE]
restricted-v3                    false   [NET_BIND_SERVICE]
```

`allowPrivilegedContainer` is `false`. The SCC permits two capabilities at most, and `NET_ADMIN` and `NET_RAW` are not among them.

Ten of the 33 SCCs are privileged, three of them in the eight-row excerpt. List them all:

```bash
oc get scc -o json | jq -r '.items[] | select(.allowPrivilegedContainer) | .metadata.name'
```

```
ceph-csi-op-scc
ibm-privileged-scc
insights-runtime-extractor-scc
kubevirt-handler
linux-bridge
node-exporter
pod-router-scc
privileged
rook-ceph
rook-ceph-csi
```

`rook-ceph`, `rook-ceph-csi` and `ceph-csi-op-scc` belong to ODF. `node-exporter` and `insights-runtime-extractor-scc` belong to monitoring. `pod-router-scc` belongs to the IBM pod router. `linux-bridge` belongs to the CNI helper DaemonSet covered in the section "Where host privilege lives". `kubevirt-handler` is the KubeVirt node agent, covered in the same section. None of them is used by a `virt-launcher` pod. The cluster has ten privileged SCCs, and the pod running a VM does not use one.

### The launcher pod in full

```bash
pod=$(oc get pod -n "$vm_namespace" -l vm.kubevirt.io/name="$vm_name" -o name | head -1)

oc get "$pod" -n "$vm_namespace" -o json | jq '{
  scc:        .metadata.annotations."openshift.io/scc",
  hostNetwork: .spec.hostNetwork,
  hostPID:     .spec.hostPID,
  hostIPC:     .spec.hostIPC,
  podSecurityContext: .spec.securityContext,
  volumeTypes: [.spec.volumes[] | keys[] | select(. != "name")] | unique,
  compute:     (.spec.containers[] | select(.name=="compute") | {securityContext, limits: .resources.limits})
}'
```

The result was identical on every launcher pod on the cluster:

```json
{
  "scc": "kubevirt-controller",
  "hostNetwork": null,
  "hostPID": null,
  "hostIPC": null,
  "podSecurityContext": {
    "fsGroup": 107,
    "runAsGroup": 107,
    "runAsUser": 107,
    "runAsNonRoot": true,
    "seccompProfile": {
      "type": "Localhost",
      "localhostProfile": "kubevirt/kubevirt.json"
    }
  },
  "volumeTypes": ["emptyDir", "persistentVolumeClaim"],
  "compute": {
    "securityContext": {
      "allowPrivilegeEscalation": false,
      "capabilities": { "add": ["NET_BIND_SERVICE"], "drop": ["ALL"] },
      "runAsGroup": 107,
      "runAsNonRoot": true,
      "runAsUser": 107
    },
    "limits": {
      "devices.kubevirt.io/kvm": "1",
      "devices.kubevirt.io/tun": "1",
      "devices.kubevirt.io/vhost-net": "1"
    }
  }
}
```

The list answers the opening question:

| Property | Value | What it means |
|---|---|---|
| `runAsUser` / `runAsGroup` | **107**, `runAsNonRoot: true` | QEMU runs as an unprivileged user. It is not root on the worker. |
| `allowPrivilegeEscalation` | **`false`** | The `no_new_privs` bit is set. A `setuid` binary inside the container cannot gain privilege. |
| `capabilities` | **drop `ALL`**, add `NET_BIND_SERVICE` | No `NET_ADMIN`, no `NET_RAW`, no `SYS_ADMIN`. One capability, and it only permits binding a port under 1024. |
| `seccompProfile` | `Localhost: kubevirt/kubevirt.json` | A KubeVirt-authored syscall filter is applied to the process. |
| `hostNetwork` / `hostPID` / `hostIPC` | all unset | The pod cannot see the worker's network namespace, process table or IPC namespace. |
| volume types | `emptyDir`, `persistentVolumeClaim` only | No `hostPath`. The pod has no window onto the worker's filesystem. |
| SELinux | per-pod MCS level, e.g. `s0:c66,c965` | Each launcher gets its own unique category pair, so two VMs on the same worker are mutually isolated by SELinux as well. |

Table: Security properties of the launcher pod on the reference cluster

## How QEMU reaches `/dev/kvm` without privilege

Older guidance argues that KVM needs host access. The launcher pod's limits show how it gets the device:

```json
"limits": {
  "devices.kubevirt.io/kvm": "1",
  "devices.kubevirt.io/tun": "1",
  "devices.kubevirt.io/vhost-net": "1"
}
```

`/dev/kvm` is not a `hostPath` mount and it is not obtained by running privileged. It is a Kubernetes extended resource, advertised by a device plugin that `virt-handler` runs on each worker:

```bash
oc get nodes -o json | jq -r '.items[] | .metadata.name + " " +
  (.status.allocatable | to_entries | map(select(.key | startswith("devices.kubevirt.io"))) | tostring)'
```

```
kube-...-00000167 [{"key":"devices.kubevirt.io/kvm","value":"1k"},{"key":"devices.kubevirt.io/tun","value":"1k"},{"key":"devices.kubevirt.io/vhost-net","value":"1k"}]
```

The kubelet requests the device from the plugin, the plugin returns a device node specification, and the container runtime injects exactly that one device, with the right ownership for UID 107, into the container. The pod gets `/dev/kvm` and nothing else. A GPU operator uses the same mechanism to hand a card to a pod, and it exists so that hardware access does not require privilege.

## Where host privilege lives

Something on the worker does need host access. This command lists which SCC each pod in `openshift-cnv` uses:

```bash
oc get pods -n openshift-cnv -o json | jq -r '
  .items[] | .metadata.annotations."openshift.io/scc" + " " +
             (.metadata.labels."kubevirt.io" // .metadata.labels.name // "other")' \
  | sort | uniq -c | sort -rn
```

```
   3 kubevirt-handler  virt-handler                 # the node agent, one per worker
   3 bridge-marker     bridge-marker                # its own SCC, NOT privileged
   3 linux-bridge      kube-cni-linux-bridge-plugin # privileged, and uses hostPath
   2 restricted-v2     virt-api
   2 restricted-v2     virt-controller
   2 restricted-v2     virt-operator
   2 restricted-v2     virt-template-validator
   2 restricted-v2     virt-exportproxy
   1 restricted-v2     hyperconverged-cluster-operator
   1 restricted-v2     cdi-operator
   ...                                              # 30 pods on restricted-v2 in total
```

The privileged surface on a ROVS worker is small and IBM-managed. Each part uses a different SCC:

- **`virt-handler`** (3 pods) runs under the **`kubevirt-handler`** SCC.
- **`kube-cni-linux-bridge-plugin`** (3 pods) runs under the **`linux-bridge`** SCC, which is privileged and uses `hostPath`. This is the second privileged SCC on the cluster and the one most often missed.
- **`bridge-marker`** (3 pods) runs under its own **`bridge-marker`** SCC, which is not privileged.

Everything else in `openshift-cnv` runs on `restricted-v2`: 30 pods, including the API server, the controller and the operator. `virt-handler` needs `allowPrivilegedContainer`, `hostPID` and `hostDirVolumePlugin` because it is the node agent.

`virt-handler` is roughly equivalent to the ESXi hypervisor agent (an approximate mapping for orientation, not an IBM statement): host-privileged, and delivered and patched by the platform vendor, in IBM's case as part of the managed add-on. `virt-launcher` is roughly equivalent to the `vmx` process for one VM (an approximate mapping for orientation, not an IBM statement). `vmx` runs as root in the VMkernel. The launcher is a non-root, capability-stripped, seccomp-confined, SELinux-labelled process that can see nothing of the host but one character device.

On ROVS you do not patch `virt-handler`. It is IBM's, delivered by the `openshift-virtualization` add-on, and you cannot install or replace it from OperatorHub. See [05 — The Virtualization Add-on](05-the-virtualization-addon.md).

## Pod Security standards: a VM namespace needs no label

Given the launcher's security context, a pod that runs non-root, drops all capabilities, sets `allowPrivilegeEscalation: false`, applies a seccomp profile and mounts nothing from the host satisfies `restricted`, the strictest standard Kubernetes defines.

### Test it on your own cluster

Create a namespace, put the strictest enforcement on it, and start a VM in it.

```bash
oc create namespace psa-test

# The strictest standard, enforced -- pods that violate it are rejected outright
oc label namespace psa-test \
  pod-security.kubernetes.io/enforce=restricted \
  pod-security.kubernetes.io/enforce-version=latest --overwrite
```

```yaml
# vm-psa-test.yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: psa-test-vm
  namespace: psa-test
spec:
  runStrategy: Always
  dataVolumeTemplates:
    - metadata:
        name: psa-test-vm-root
      spec:
        sourceRef:
          kind: DataSource
          name: fedora
          namespace: openshift-virtualization-os-images
        storage:
          resources:
            requests:
              storage: 30Gi
          storageClassName: ocs-storagecluster-ceph-rbd-virtualization
  template:
    spec:
      domain:
        cpu:
          cores: 1
        memory:
          guest: 2Gi
        devices:
          disks:
            - name: rootdisk
              disk:
                bus: virtio
          interfaces:
            - name: default
              masquerade: {}
      networks:
        - name: default
          pod: {}
      volumes:
        - name: rootdisk
          dataVolume:
            name: psa-test-vm-root
```

```bash
oc apply -f vm-psa-test.yaml
oc get vm,vmi,pod -n psa-test
```

```
NAME                                     AGE   STATUS    READY
virtualmachine.kubevirt.io/psa-test-vm   83s   Running   True

NAME                                             AGE   PHASE     IP             READY
virtualmachineinstance.kubevirt.io/psa-test-vm   21s   Running   172.17.1.130   True

NAME                                  READY   STATUS    RESTARTS   AGE
pod/virt-launcher-psa-test-vm-fnpw6   2/2     Running   0          21s
```

```bash
# No Pod Security violations were recorded
oc get events -n psa-test | grep -i -E 'podsecurity|violate'   # returns nothing
```

The VM ran under `enforce: restricted`, with no exemption, no SCC grant and no privileged label.

### What VM namespaces on the reference cluster look like

```bash
oc get ns -o json | jq -r '.items[] |
  select(.metadata.labels["pod-security.kubernetes.io/enforce"] == null) |
  .metadata.name' | wc -l
```

On the reference cluster, 52 of 81 namespaces carry no `enforce` label at all, including every namespace that runs VMs.

| Namespace | `enforce` | `warn` / `audit` | VMs |
|---|---|---|---|
| `my-vms` | *(none)* | `baseline` | 5 (4 Running) |
| `vdi-project` | *(none)* | `privileged` | 13 (10 Running) |
| `openshift-virtualization-os-images` | *(none)* | *(none)* | 2 (2 Running) |

Table: VM namespaces and their Pod Security labels on the reference cluster

These are the same 20 VirtualMachines, 16 of them Running, as in "The cluster used for the measurements". `my-vms` had been running VMs for weeks while set to warn at `baseline`, and not one of them needed an exemption to start.

A Pod Security `warn` violation is returned as an HTTP warning header to the API client that created the pod, here virt-controller. It is not an event, and not in any log a tenant can query. `oc get events -n my-vms | grep -i podsecurity` returns nothing whether the launcher violates `baseline` or not, so that silence is not evidence. The evidence is the `enforce: restricted` test in "Test it on your own cluster": enforcement rejects the pod outright rather than warning about it, and the VM started.

A freshly created namespace on the reference cluster gets these labels by default:

```bash
oc create namespace fresh && oc get ns fresh --show-labels
```

```
pod-security.kubernetes.io/audit=restricted,pod-security.kubernetes.io/warn=restricted
```

Warn and audit are at `restricted`, and enforce is unset.

!!! warning "Do not label VM namespaces `pod-security.kubernetes.io/enforce: privileged`"
    This is a commonly repeated piece of advice about OpenShift Virtualization. VMs ran at `restricted` without it. Pod Security is a namespace-wide setting, so `enforce: privileged` permits every other pod deployed in that namespace to run as root, mount `hostPath`, use `hostNetwork` and hold `CAP_SYS_ADMIN`.

    If a cluster already has the label, you can remove it without restarting anything:

    ```bash
    oc label ns "$vm_namespace" pod-security.kubernetes.io/enforce-
    oc label ns "$vm_namespace" pod-security.kubernetes.io/enforce-version-
    ```

    Existing pods are not re-evaluated; the next VM start is checked against the new setting. Set `warn=restricted` first if you want a dry run.

### The cluster-wide default cannot be changed on ROVS

IBM exposes a `pod-security` command for IKS clusters. It is refused for OpenShift:

```bash
ibmcloud ks cluster master pod-security get --cluster "$cluster_name"
```
```
FAILED
Pod Security admission configuration is not supported for OpenShift clusters. (E9c89)
```

Namespace labels are the only lever, and the test in "Test it on your own cluster" showed VMs run without changing them.

## No SCC grant is needed to run a VM

A tenant does not choose the SCC their VM runs under. The OpenShift Virtualization operator creates the launcher pod, and the SCC binding follows the operator's identity:

```bash
oc get scc kubevirt-controller -o jsonpath='{.users}{"\n"}'
```

```
["system:serviceaccount:openshift-cnv:kubevirt-controller"]
```

The launcher pod itself runs with the namespace's `default` ServiceAccount and is annotated `security.openshift.io/validated-scc-subject-type: user`. Two consequences follow for tenancy design:

- A project owner never needs `oc adm policy add-scc-to-user` to run VMs.
- Granting a tenant the `privileged` SCC gains them nothing with respect to VMs. It is a privilege escalation with no use for VMs. This command checks that a project `admin` does not have it and does not need it:

```bash
sa="system:serviceaccount:$vm_namespace:tenant"
oc auth can-i use scc/privileged --as="$sa" -n "$vm_namespace"      # no
oc auth can-i create virtualmachines.kubevirt.io --as="$sa" -n "$vm_namespace"   # yes
```

## Do the hard cases change the answer?

The reference fleet is ordinary Linux and Windows guests. Features that historically needed privilege are SR-IOV, PCI passthrough, real-time CPU pinning and host disks. For each, a VM requesting the feature was created on the reference cluster and the resulting launcher pod was read.
<!-- ev: hard-cases -->

| VM feature | Result on ROVS |
|---|---|
| **SR-IOV interface** (`interfaces: [{sriov: {}}]`) | Launcher created with the **`kubevirt-controller`** SCC, identical security context, admitted under `enforce: restricted`. The VF appears as an extra resource limit (`openshift.io/<vf-pool>: 1`) alongside the KVM device-plugin resources. |
| **PCI / GPU passthrough** (`devices.gpus`, `devices.hostDevices`) | Same. `nvidia.com/<device>: 1` appears as a resource limit; nothing else changes. `spec.permittedHostDevices` on the HyperConverged CR is **empty** on ROVS, so no device is assignable unless IBM configures one; the pod is admitted and then stays `Pending`. |
| **Dedicated CPU + real-time + hugepages** (`dedicatedCpuPlacement`, `realtime`, `hugepages`) | Same SCC, and the same security context **provided the VMI runs as non-root**; see the next paragraphs. Admitted under `restricted`. It does not schedule: all three workers carry `cpumanager: false`, so the kubelet CPU Manager is not available and the pod stays `Pending`. |
| **`hostDisk` volume** | **Rejected at the API.** The `HostDisk` feature gate is not enabled on ROVS: `spec.template.spec.volumes[0]: HostDisk feature gate is not enabled`. A tenant cannot create one. |
| **Persistent TPM / persistent EFI** | Accepted by the API, but `spec.vmStateStorageClass` is unset on the HyperConverged CR, so the VM state PVC has nowhere to go. |

Table: Launcher result for each VM feature on the reference cluster

The relevant part of the SR-IOV launcher, for comparison with the ordinary launcher in "The launcher pod in full":

```json
{
  "scc": "kubevirt-controller",
  "compute": {
    "securityContext": {
      "allowPrivilegeEscalation": false,
      "capabilities": { "add": ["NET_BIND_SERVICE"], "drop": ["ALL"] },
      "runAsNonRoot": true, "runAsUser": 107, "runAsGroup": 107
    },
    "limits": {
      "devices.kubevirt.io/kvm": "1",
      "devices.kubevirt.io/tun": "1",
      "devices.kubevirt.io/vhost-net": "1",
      "openshift.io/probe_sriov_vf": "1"
    }
  }
}
```

The security context is the same. The hardware arrives as another resource, not as another privilege.

The real-time row holds only while the VMI runs as non-root, and a tenant can change that. KubeVirt's `requiredCapabilities()` adds **`SYS_NICE`** to the launcher, which is needed to set the real-time scheduling priority, but only when the VMI runs as root. A non-root launcher gets the priority a different way and the capability is never requested. That is why `scc/kubevirt-controller` permits `[SYS_NICE NET_BIND_SERVICE]` while every launcher on this cluster requests only `NET_BIND_SERVICE`: the SCC has to allow for the root case, and nothing here uses it.

Setting `runAsNonRoot: false` on a VMI gives a launcher running as root with `SYS_NICE` added, and the identical-context statement in the table stops holding. Non-root is the precondition for that statement, which is a reason not to disable it.

Four things are not available on ROVS today for reasons that have nothing to do with security: no permitted host devices, no CPU Manager, no VM state storage class, and no SR-IOV operator. For the limits of ROVS, see [06 — ROVS Limits and When Not to Use It](06-rovs-limits-and-when-not-to-use-it.md).

## Clean up

<!-- ev: cleanup-step -->

The test creates two namespaces. The `psa-test` namespace carries an enforced `restricted` label and holds a running VM. The `fresh` namespace only shows the default labels. Remove both.

Delete the test VM first, so that it shuts down before its namespace goes:

```bash
oc delete vm psa-test-vm -n psa-test
```

Delete the two namespaces. Deleting a namespace removes its labels and anything left inside it:

```bash
oc delete namespace psa-test
oc delete namespace fresh
```

## Where these come from

Every other statement on this page is output from the reference cluster, shown with the command that produced it.

## Next steps

- [114 -- Check ROVS admission policies, VM deletion protection and RBAC](114-vm-admission-policies-and-rbac.md)
