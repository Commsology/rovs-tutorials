# Check ROVS VM disk encryption, images and security controls
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-09 -->
<!-- ev: page-review-2026-11-03 -->
<!-- style: v1 -->

Check disk encryption, image scanning and guest hardening for ROVS VMs, then run a security checklist and compare each control with its VMware equivalent.

By the end of this page you can check disk encryption, image scanning and guest hardening, run the hardening checklist, and map each control to VMware.

The values on this page come from the reference cluster described in [56 -- Check what a ROVS virtual machine runs as on the host](56-vm-security.md#the-cluster-used-for-the-measurements).

![Diagram: A person or automation passes IBM Cloud IAM, OpenShift RBAC and admission policies before reaching a virt-launcher pod and guest OS in a restricted namespace. The VM disk sits on ODF, whose encryption needs an HPCS key manager. Audit logging and image scanning are separate controls.](images/116/security-controls-map.drawio.svg)

[Download the diagram](images/116/security-controls-map.drawio.svg) to edit it in draw.io.

The diagram shows where each control on this page applies. IBM Cloud IAM, OpenShift RBAC and the admission policies decide who may act on VMs. The `virt-launcher` pod and the guest run in a namespace labelled for Pod Security `restricted`. The disk is stored on ODF. Activity logging and image scanning act outside that path.

1. IBM Cloud IAM grants platform and service access roles.
2. OpenShift RBAC sits under IBM Cloud IAM and decides who may act on `kubevirt.io` objects.
3. Fifteen `ValidatingAdmissionPolicy` objects define the platform owner's boundary and bind `cluster-admin` too.
4. The `virt-launcher` pod runs non-root as UID 107 with all capabilities dropped.
5. In the guest you apply your own hardening baseline, install `qemu-guest-agent`, and can encrypt with LUKS or BitLocker.
6. ODF encryption at rest is a parameter on the add-on. VM disks belong on `ocs-storagecluster-ceph-rbd-virtualization`.
7. ODF encryption needs a Hyper Protect Crypto Services key manager.
8. Activity logging uses `ibmcloud ks cluster master audit-webhook set`.
9. RHACS or Quay with Clair scans container disk images. It is licensed separately.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud, IBM's managed offering of OpenShift Virtualization.
- **SCC** (SecurityContextConstraint): an OpenShift object that a pod is admitted under. The pod's `openshift.io/scc` annotation records which one.
- **`virt-launcher`**: the pod behind every running VM. One VM has exactly one.
- **`virt-handler`**: the KubeVirt node agent that runs on each worker. It runs the device plugin, sets up the VM's networking in the launcher's namespace, and manages the libvirt socket.
- **Pod Security admission**: Kubernetes' built-in replacement for PodSecurityPolicy. It classifies a pod against three standards, `privileged`, `baseline` and `restricted`, and a namespace label decides whether a violating pod is rejected (`enforce`), logged (`audit`) or warned about (`warn`).
- **`ValidatingAdmissionPolicy`**: an object holding CEL expressions that the API server evaluates on every matching request. A policy takes effect through a separate binding object.
- **UDN / CUDN**: the user defined network objects that VM interfaces attach to. This tutorial refers to localnet and Layer 2 CUDN attachments and to the primary UDN.
- **`MultiNetworkPolicy`**: the resource that can filter a VM's secondary interfaces.
- **RBAC** (role-based access control): the OpenShift mechanism that decides who may act on which objects.
- **IAM**: IBM Cloud Identity and Access Management. OpenShift RBAC sits under it on ROVS.
- **ODF** (OpenShift Data Foundation): the storage add-on whose StorageClasses carry the VM disks.
- **HPCS** (Hyper Protect Crypto Services): the key manager that the ODF add-on's key-management parameters name.
- **OVE** (OpenShift Virtualization Engine): the licence under which ROVS is licensed.
- **RHACS** (Red Hat Advanced Cluster Security): an image-scanning product that is licensed separately.

## Variables used in this tutorial

```bash
cluster_name="<your-cluster>"
vm_namespace="production"
storage_class="ocs-storagecluster-ceph-rbd-virtualization"
```

## Disk encryption and guest hardening

### Encryption at rest is not enabled on the reference cluster

```bash
oc get storagecluster -n openshift-storage -o jsonpath='{.items[0].spec.encryption}'
```
```
{"keyRotation":{"schedule":"@weekly"},"kms":{}}
```

```bash
oc get sc -o custom-columns='NAME:.metadata.name,ENCRYPTED:.parameters.encrypted,KMS:.parameters.encryptionKMSID'
```
```
NAME                                         ENCRYPTED   KMS
localblock                                   <none>      <none>
ocs-storagecluster-ceph-rbd                  <none>      <none>
ocs-storagecluster-ceph-rbd-virtualization   <none>      <none>
ocs-storagecluster-cephfs                    <none>      <none>
```

No KMS is configured and no StorageClass carries `encrypted: "true"`.

ODF encryption at rest was offered, and it was not a creation-time-only choice. `clusterEncryption` was a parameter on the `openshift-data-foundation` add-on, with a default of `false`.
<!-- ev: odf-encryption -->

The key manager differs from the one used for cluster secrets. Every key-management parameter on that add-on is prefixed `hpcs`: `hpcsInstanceId`, `hpcsBaseUrl`, `hpcsTokenUrl`, `hpcsSecretName`, `hpcsServiceName`. They name Hyper Protect Crypto Services. A cluster whose *secrets* are encrypted with a Key Protect root key, which is what `--kms-instance` and `--crk` take at creation, cannot reuse that key for ODF. The two are separate decisions with separate key managers.

The add-on parameter can be set, and it was not enabled on the cluster used for this tutorial. Whether it can be turned on for an ODF deployment that already holds data, as opposed to at enable time, is untested, and is the question to ask before promising it in a design.

See [35](35-vm-storage-with-odf.md) for the rest of the ODF add-on parameters.

Encryption inside the guest, LUKS on RHEL or BitLocker on Windows, keeps the key in your control rather than the platform's. If you are bringing already-encrypted VMs across from vSphere, [37 — Migrating VMs with MTV](37-migrating-vms-with-mtv.md) covers LUKS and BitLocker guests specifically, including the passphrase handling MTV needs.

### Use the virtualization storage class for every VM disk

`ocs-storagecluster-ceph-rbd-virtualization` carries `mapOptions: krbd:rxbounce` and is the class IBM validates for VM workloads. The generic `ocs-storagecluster-ceph-rbd` does not:

```bash
oc get sc -o custom-columns='NAME:.metadata.name,DEFAULT:.metadata.annotations.storageclass\.kubernetes\.io/is-default-class,VIRT:.metadata.annotations.storageclass\.kubevirt\.io/is-default-virt-class,MAPOPTS:.parameters.mapOptions'
```
```
ocs-storagecluster-ceph-rbd                  true    <none>   <none>
ocs-storagecluster-ceph-rbd-virtualization   <none>  true     krbd:rxbounce
```

The cluster **default** class is the generic one. Name the virtualization class explicitly on every DataVolume; do not rely on the default.

### Guest hardening

Hardening a RHEL or Windows guest is not OpenShift-specific. Apply your existing CIS or STIG baseline, deliver it through cloud-init or Sysprep ([36 — cloud-init and Sysprep](36-cloud-init-and-sysprep.md)), and bake it into the image rather than applying it per VM ([39 — Golden Images and DataSources](39-golden-images-and-datasources.md)).

Install `qemu-guest-agent` in every guest. It runs inside the guest, under the guest's own service manager. Without it the platform cannot report the guest's IP addresses, quiesce filesystems for a consistent snapshot, or trigger a graceful shutdown. Its absence degrades the backup story.

## Image scanning

Red Hat Advanced Cluster Security (RHACS) is entitled under neither OVE nor a standard OpenShift subscription. It is a separate purchase whichever cluster type you buy. The same is true of **Red Hat Quay** and **Red Hat Advanced Cluster Management**. ROVS is licensed under OpenShift Virtualization Engine (OVE), which is narrower still. See the licence table in [47 — Observability and Logging](47-observability-and-logging.md).

Nothing in the cluster enforces your entitlement. `oc get csv -A` is an audit tool, not a permission system.

If you hold an RHACS licence, VM disk images delivered as container disks are ordinary OCI images and scan like any other:

```bash
roxctl image scan  --image=quay.io/your-org/rhel9-vm-disk:latest --output=table
roxctl image check --image=quay.io/your-org/rhel9-vm-disk:latest
```

An RHACS policy can then block deployments that reference an image with critical CVEs:

```yaml
name: "Block VM with critical CVEs in disk image"
description: "Prevents deployment of VMs referencing container-disk images with critical vulnerabilities"
severity: CRITICAL_SEVERITY
lifecycleStages: [DEPLOY]
categories: [Vulnerability Management]
scope:
  - cluster: rovs-prod
    namespace: production
criteria:
  - fieldName: "Fixed Severity"
    op: GREATER_THAN_OR_EQUALS
    value: "CRITICAL"
enforcementActions: [FAIL_KUBE_REQUEST_ENFORCEMENT]
```

If golden images live in Quay, Clair scanning is available on the repository:

```bash
# GET on the manifest-digest route -- not POST, and not an /image/<id>/ path
curl -sX GET \
  "https://quay.io/api/v1/repository/your-org/rhel9-golden/manifest/<manifest-digest>/security?vulnerabilities=true" \
  -H "Authorization: Bearer $QUAY_TOKEN"
```

This covers container disks only. Most production VMs on ROVS boot from a PVC populated from a DataSource, not from a container disk. A PVC-backed disk is a block device, and RHACS and Clair cannot see inside it. For those, scan a **golden image at build time**, before it becomes a DataSource, in your pipeline, and record the result against the DataSource version. See [39 — Golden Images and DataSources](39-golden-images-and-datasources.md).

## Hardening checklist

Run this against a namespace before you call it production. Every check tests something that is true on ROVS.

```bash
ns="$vm_namespace"

echo "== 1. Namespace is NOT weakened with enforce: privileged =="
oc get ns "$ns" -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}{"\n"}'
# Expect: empty, "restricted" or "baseline".  If it says "privileged", remove it.

echo "== 2. Every launcher pod runs under kubevirt-controller, not privileged =="
oc get pods -n "$ns" -l kubevirt.io=virt-launcher \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.metadata.annotations.openshift\.io/scc}{"\n"}{end}'
# Expect: kubevirt-controller for every pod.

echo "== 3. Nobody in this namespace has been granted the privileged SCC =="
oc get rolebindings,clusterrolebindings -A -o json \
  | jq -r --arg ns "$ns" '.items[] | select(.roleRef.name | test("privileged"))
      | select((.subjects // [])[]? .namespace == $ns) | .metadata.name'
# Expect: nothing.

echo "== 4. Production VMs carry deletion protection =="
oc get vm -n "$ns" -o json | jq -r '.items[] |
  select((.metadata.labels["kubevirt.io/vm-delete-protection"] // "") | test("^(true|True)$") | not)
  | "UNPROTECTED: " + .metadata.name'
# Expect: nothing, or a deliberate list.

echo "== 5. Primary-network policy exists (and you know its limits) =="
oc get networkpolicy -n "$ns"
oc get egressfirewall -n "$ns"
# Remember: neither covers CUDN secondary interfaces. See docs/26.

echo "== 6. VM secondary interfaces are accounted for =="
oc get vm -n "$ns" -o json | jq -r '.items[] as $vm | ($vm.spec.template.spec.networks // [])[]
  | select(.pod == null) | $vm.metadata.name + " -> " + (.multus.networkName // .name)'
# Every line here is traffic a NetworkPolicy does NOT see.

echo "== 7. No credentials in manifests or annotations =="
oc get vm -n "$ns" -o json | jq -r '.items[] |
  {name: .metadata.name,
   annotations: (.metadata.annotations | keys),
   inlineUserData: [.spec.template.spec.volumes[]? | select(.cloudInitNoCloud.userData or .cloudInitNoCloud.userDataBase64) | .name]}'
# inlineUserData should be empty -- use secretRef instead.

echo "== 8. Every VM disk uses the virtualization storage class =="
oc get pvc -n "$ns" -o custom-columns=NAME:.metadata.name,SC:.spec.storageClassName
# Expect: ocs-storagecluster-ceph-rbd-virtualization on every row.
# Read the PVC, NOT the DataVolume. `.spec.storage.storageClassName` on a DV is
# empty whenever the DV omits the class or uses the older `spec.pvc` form, so a
# DV-based check cannot tell "correct" apart from "did not say" -- both print blank.
# CDI then binds the PVC to the default *virt* class, which is usually right;
# anything that creates PVCs without going through CDI gets the cluster default.

echo "== 9. Console access is granted deliberately =="
oc get rolebindings -n "$ns" -o json | jq -r '.items[] |
  select(.roleRef.name | test("admin|edit|console")) | .metadata.name + " -> " + .roleRef.name'
# Anyone with admin or edit can open a console on every VM here.

echo "== 10. The audit webhook is configured (cluster-wide, run once) =="
ibmcloud ks cluster master audit-webhook get --cluster "$cluster_name"
# E0140 means no audit trail exists for this cluster at all.
```

Check 8 found something on the reference cluster. Run against `my-vms`:

```
NAME                                          SC
dv-rhel8-vm-08-disk-black-carp-39-yt7yqh      ocs-storagecluster-ceph-rbd-virtualization
rhel8-vm-08-volume                            ocs-storagecluster-ceph-rbd-virtualization
rhel9-vm-02-volume                            ocs-storagecluster-ceph-rbd-virtualization
ttt-vm-1057-nv4zw                             ocs-storagecluster-ceph-rbd-virtualization
ttt-vm-1059-ft9jx                             ocs-storagecluster-ceph-rbd-virtualization
wave-0-pilot-web-vm-01-plan-vm-1141-5p799     ocs-storagecluster-ceph-rbd
wave-0-pilot-rhel9-vm-02-plan-vm-1060-vw4ww   ocs-storagecluster-ceph-rbd
wave-0-pilot-rhel9-vm-02-plan-vm-1060-w4d79   ocs-storagecluster-ceph-rbd
```

Three PVCs are on the generic `ocs-storagecluster-ceph-rbd` class, not the virtualization one. The Migration Toolkit for Virtualization created all three, as the `wave-0-pilot-*` names show. MTV provisions the target PVC itself and takes the *cluster* default class (`ocs-storagecluster-ceph-rbd`), not the *virt* default (`ocs-storagecluster-ceph-rbd-virtualization`).

The cost is small. Both classes use the same provisioner and the same Ceph RBD pool, both StorageProfiles offer `Block` with `ReadWriteMany`, and all eight PVCs in the output landed on `Block` / `RWX`, so these three VMs can still live-migrate. The entire difference between the two classes is two parameters:

```bash
diff <(oc get sc ocs-storagecluster-ceph-rbd -o yaml) \
     <(oc get sc ocs-storagecluster-ceph-rbd-virtualization -o yaml)
```

```
> mapOptions: krbd:rxbounce
> mounter: rbd
```

`krbd:rxbounce` is the reason the virtualization class exists: it makes the kernel RBD client bounce unaligned reads, which is the documented workaround for data corruption with Windows guests. Missing it is not a broken VM and not a security hole. It is a VM that skipped a correctness workaround it was meant to get, on a class chosen by whichever tool created the PVC. The checklist reads the PVC for that reason.

The same run against the DataVolumes found nothing: two of the three DVs in that namespace leave `.spec.storage.storageClassName` empty and print a blank field, which is what a correctly unset DV prints. Check 8 reads the PVC for that reason.

Three checks that appear in most published checklists are not in this one:

- `oc get ns ... | grep pod-security` expecting `privileged` checks for the wrong value, and passing it means the namespace was weakened.
- `oc get apiserver cluster -o jsonpath='{.spec.audit.profile}'` always returns `None` on ROVS and cannot be changed. Check the webhook instead.
- `jq '... select(.hostDisk != null)'` looking for `hostDisk` volumes finds none: a tenant cannot create one, because the feature gate is off and the API rejects it.

## Summary: VMware controls and their ROVS equivalents

These pairings are an approximate mapping for orientation, not an IBM statement.

| Security control | ROVS | VMware equivalent |
|---|---|---|
| **Hypervisor process trust** | `virt-launcher` runs **non-root (UID 107), all capabilities dropped, seccomp-confined, SELinux MCS-labelled, no host namespaces, no hostPath**. `/dev/kvm` arrives as a device-plugin resource. | `vmx` runs as root in the VMkernel. ROVS is tighter on this axis. |
| **Host-privileged agent** | `virt-handler`, a 3-pod IBM-managed DaemonSet under the `kubevirt-handler` SCC. Not yours to configure or patch. | The ESXi hypervisor and its agents, patched by the platform vendor. |
| **Namespace hardening** | Pod Security `restricted` works with no exemption. **Do not set `enforce: privileged`.** Plus `NetworkPolicy` on the primary network only. | Resource pool plus VLAN or NSX segment isolation. |
| **What the platform owner reserves** | **Fifteen `ValidatingAdmissionPolicy` objects**, readable with `oc get`, that print the reason when you hit one. They bind `cluster-admin` too. | A support-policy document, and whatever vCenter privileges the provider withheld. |
| **Protecting an individual VM from deletion** | Label `kubevirt.io/vm-delete-protection: "true"`, enforced by admission. Guards the object, not the disk. | Removing the Delete privilege from a role, or an alarm on `VmRemovedEvent`. |
| **Change authorisation** | OpenShift RBAC on `kubevirt.io` and `subresources.kubevirt.io`, **under** IBM Cloud IAM, **under** the admission policies. | The vCenter permissions model, which is the end of the argument. |
| **Activity logging** | `ibmcloud ks cluster master audit-webhook set`: one webhook, two fixed policy levels, no in-cluster configuration and no control plane node to read. | vCenter event log with syslog forwarding, configurable per component. |
| **Image vulnerability scanning** | RHACS or Quay/Clair on container disks, at build time for golden images. **Separately licensed, outside OVE.** | vCenter scanning integrations. |
| **Secrets handling** | Kubernetes `Secret` referenced by `cloudInitNoCloud.secretRef`. Readable from inside the guest: a delivery mechanism, not a vault. | vRA property encryption or a credential store. |
| **Encryption at rest** | **A parameter on the ODF add-on that needs an HPCS key manager.** Use LUKS or BitLocker in the guest. | vSAN encryption or VM Encryption with a KMS. |

Table: VMware security controls and their ROVS counterparts

## Key takeaways

| Point | Summary |
|---|---|
| **VMs are not privileged workloads** | All 33 launcher pods run under `kubevirt-controller`: non-root UID 107, `allowPrivilegeEscalation: false`, all capabilities dropped but `NET_BIND_SERVICE`, seccomp applied, no host namespaces, no `hostPath`. |
| **`/dev/kvm` is a device-plugin resource** | It is not a privileged mount. That is why the pod does not need privilege. |
| **Pod Security `restricted` works** | A VM ran in a namespace labelled `enforce: restricted`. Do not label a VM namespace `enforce: privileged`. |
| **It held for the hard cases too** | SR-IOV, GPU passthrough and dedicated-CPU/real-time VMs produced an identical launcher security context. `hostDisk` is rejected outright. |
| **No SCC grant is needed** | The launcher's SCC comes from the operator's identity, not the tenant's. Granting `privileged` to a tenant is an escalation with no use for VMs. |
| **Fifteen admission policies define the managed boundary** | The whole `config.openshift.io` API frozen, six operator Subscriptions gated behind add-on labels, the primary-UDN namespace label immutable. They bind `cluster-admin` too. |
| **`kubevirt.io/vm-delete-protection`** | A per-VM deletion guard, enforced cluster-side. Case-sensitive, guards only the VM object, and hangs a namespace deletion until removed. |
| **Audit logging is off and locked** | `spec.audit.profile: None`, the resource is frozen, and there is no control plane node. The only route is `ibmcloud ks cluster master audit-webhook set`. |
| **`NetworkPolicy` does not see CUDN interfaces** | `MultiNetworkPolicy` is off by default on the reference cluster. On the reference cluster as delivered, VM-to-VM traffic on a secondary interface has no enforcement point. It worked once turned on, but IBM does not officially support turning it on ([26](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)). |
| **Encryption at rest is an ODF add-on parameter** | It needs an HPCS key manager. Encrypt in the guest. |

Table: Key points of this tutorial

## Where these come from

Every other statement on this page is output from the reference cluster, shown with the command that produced it.

## Next steps

- **[51 — RBAC and Multitenancy](51-rbac-and-multitenancy.md)**: projects, roles, ServiceAccounts and quotas, plus the IBM Cloud IAM layer above them.
- **[26 — Network Policies and Security](26-network-policies-and-security.md)**: the full policy picture, including which resource covers which topology and where the gaps are.
- **[15 — Security Groups](15-security-groups.md)**: VPC-level controls and the same-worker bypass.
- **[47 — Observability and Logging](47-observability-and-logging.md)**: getting logs out of the guests themselves, and the OVE licence boundary in full.
- **[43 — Backup and Snapshots](43-backup-and-snapshots.md)**: what deletion protection does not replace.
