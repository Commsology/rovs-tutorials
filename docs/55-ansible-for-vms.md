# Set up Ansible and kubevirt.core to automate ROVS VMs
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-14 -->
<!-- style: v1 -->

Install the kubevirt.core collection, authenticate Ansible to a ROVS cluster with a service account token, and grant the rights that provisioning needs.

By the end of this page you have installed the collection, authenticated Ansible to the cluster with a service account token, and granted that token the rights the provisioning workflow needs.

## The series

- [55 -- Set up Ansible and kubevirt.core to automate ROVS VMs](55-ansible-for-vms.md): this page. The collection, authentication and the rights the workflow needs.
- [111 -- Create and power ROVS VMs with Ansible and kubevirt.core](111-create-and-power-vms-with-ansible.md): the `kubevirt_vm` module, creating a VM, power operations, readiness and the IP address.
- [112 -- Snapshot, restore and provision ROVS VMs with Ansible](112-snapshot-and-provision-vms-with-ansible.md): snapshot and restore, the full provisioning workflow, and what it changes from published examples.
- [113 -- Offer ROVS VM self-service and delete VMs with Ansible](113-self-service-and-decommission-vms-with-ansible.md): AAP, the survey, the approval node and quota, decommissioning and testing without a cluster.

![Diagram: Ansible with the kubevirt.core collection signs in to a ROVS cluster as the service account vm-automation. Three grants let it create namespaces, read boot sources and manage VMs.](images/55/ansible-service-account.drawio.svg)

[Download the diagram](images/55/ansible-service-account.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The `kubevirt.core` collection is installed.
2. The service account `vm-automation` in the namespace `vm-automation`, and its token Secret `vm-automation-token`.
3. Grant 1: the ClusterRole `vm-automation-namespaces`, to create and label namespaces.
4. Grant 2: a Role to read boot sources in `openshift-virtualization-os-images`.
5. Grant 3: the `edit` role on `dev-vms` and `prod-vms`.

## Terms used in this tutorial

- **vRA** (vRealize Automation): gave a VMware administrator a catalogue item, an approval chain and a repeatable build.
- **AAP** (Ansible Automation Platform): provides the survey and the approval node in this chapter.
- **Survey**: the AAP catalogue request form.
- **Execution environment**: the AAP environment a job runs in. One way to build one is `ansible-builder`, so that it holds the collections.
- **VMI** (VirtualMachineInstance): the object whose spec the `kubevirt_vm` module takes under `spec:`.
- **FQCN** (fully qualified collection name): a module name with its collection prefix, such as `kubernetes.core.k8s_auth`.
- **Galaxy** (Ansible Galaxy): the public index that `ansible-galaxy` installs collections from.
- **Automation Hub**: where Red Hat publishes certified content, at `console.redhat.com`.
- **OVE** (OpenShift Virtualization Engine): the licence ROVS is licensed under, exclusively.
- **CUDN** (ClusterUserDefinedNetwork): the network object OVN-Kubernetes turns into a NAD in every namespace the CUDN's `namespaceSelector` matches.
- **NAD** (NetworkAttachmentDefinition): the per-namespace object that OVN-Kubernetes generates from a CUDN.
- **DataSource**: the boot source a VM's disk is cloned from. `sourceRef` points at it.
- **ODF**: the storage that holds the VM disks and the `VirtualMachineSnapshot` objects in this chapter.

## What this chapter covers

vRealize Automation gave a VMware administrator a catalogue item, an approval chain and a repeatable build. This chapter reproduces that on ROVS with Ansible: the `kubevirt_vm` module for create, power and delete; `kubernetes.core.k8s` for the resources that have no dedicated module; and Ansible Automation Platform for the survey and the approval node.

`kubevirt_vm` is roughly equivalent to `community.vmware.vmware_guest` (an approximate mapping for orientation, not an IBM statement). Where `vmware_guest` speaks to vCenter, `kubevirt_vm` speaks to the Kubernetes API server, so the credential you hand it is a service account token rather than a vCenter login. An AAP Job Template with a survey and a workflow approval node is roughly equivalent to a vRA catalogue item with an approval policy (an approximate mapping for orientation, not an IBM statement). The Job Template is the part of this chapter that needs the least correcting.

The chapter is longer than it looks, because **the module does not take the YAML you already know**. `kubevirt_vm` accepts a *VirtualMachineInstance* spec under `spec:`, not a `VirtualMachine` spec. Paste a working `VirtualMachine` manifest into it and the API server rejects the result. That one fact accounts for most of the corrections in this chapter, and it is the first thing this chapter proves.

The playbooks were run on the pod network, not on the CUDN `vmnet` network the examples show.
<!-- ev: recheck-14-sep -->
<!-- ev: run-scope -->

For the manifests themselves rather than the automation around them, see [30 -- Create your first VM on ROVS with the console and oc](30-your-first-vm.md) and [39 -- Build a golden image on ROVS and publish it as a DataSource](39-golden-images-and-datasources.md). This chapter assumes you can already build a VM by hand.

## What is yours to install, and what the licence covers

Three operators arrive with a ROVS cluster and IBM manages them: OpenShift Virtualization, NMState and Node Maintenance. Ansible is not one of them, and nor is anything Ansible-shaped. There is no add-on to enable, nothing to switch on in the console, and no IBM-managed component involved anywhere in this chapter.

That means three separate installation decisions, all yours.

| Piece | Where it runs | Who installs it |
|---|---|---|
| `ansible-core` and the collections | Your laptop, a build host, or an AAP execution node | You |
| `ansible-navigator` and execution environments | The same | You |
| Ansible Automation Platform (AAP) | A host or cluster of your choosing | You, under a separate Red Hat subscription |

Table: Who installs each Ansible piece

!!! warning "Do not run AAP on the ROVS cluster"
    ROVS is licensed exclusively under **OpenShift Virtualization Engine (OVE)**. AAP appears nowhere in the OVE entitlement table, and deploying it onto the ROVS cluster would be *container-based user application hosting* -- the category that is explicitly outside OVE. [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md) sets out the entitlement boundary line by line, including the "VMs only" rows and what "infra workload" does and does not mean; read that section rather than reasoning about it here.

    Run AAP somewhere else -- an existing AAP estate, a standard OpenShift cluster, or a RHEL host -- and point it at the ROVS cluster's API endpoint. The API server does not care where the playbook runs from.

    The same reasoning applies to a self-hosted execution environment registry, and to running `ansible-navigator` in a container on a worker node. Neither belongs on this cluster.

## Get the collection

### Where redhat.openshift_virtualization is published

`redhat.openshift_virtualization` is not on Ansible Galaxy. It is Red Hat certified content, published to Red Hat Automation Hub (`console.redhat.com`), and reaching it needs a subscription and an offline token configured in `ansible.cfg`. A bare `ansible-galaxy collection install redhat.openshift_virtualization` on a machine with default Galaxy settings fails with a dependency-resolution error, not a helpful one.

In one run, from a clean `ansible-core` 2.16.19 virtualenv, Galaxy's collection index returned **404** for both `redhat/openshift_virtualization` and `redhat/openshift`, and the install failed:
<!-- ev: galaxy-404 -->

```
$ curl -sL -o /dev/null -w '%{http_code}\n' \
    https://galaxy.ansible.com/api/v3/plugin/ansible/content/published/collections/index/redhat/openshift_virtualization/
404
$ curl -sL -o /dev/null -w '%{http_code}\n' \
    .../collections/index/kubevirt/core/
200

$ ansible-galaxy collection install redhat.openshift_virtualization
ERROR! Failed to resolve the requested dependencies map. Could not satisfy the following requirements:
* redhat.openshift_virtualization:* (direct request)
Hint: Pre-releases hosted on Galaxy or Automation Hub are not installed by default unless a
specific version is requested. To enable pre-releases globally, use --pre.
```

The error blames dependency resolution and offers a hint about pre-releases, which sends people looking for a version pin. The collection is not there. A keyword search for `openshift_virtualization` does return rows -- `netapp.trident`, `zer0glitch.ocpv` and similar -- so search hits are not evidence the collection is there; the index lookup is. The Galaxy-published equivalent of `redhat.openshift` is `community.okd`.

### Install kubevirt.core

The upstream, publicly installable equivalent is `kubevirt.core`. It ships the same three modules under the same names with the same argument specs, and Red Hat builds the certified collection from it.

```bash
ansible-galaxy collection install kubevirt.core kubernetes.core
```

A `requirements.yml` is better for anything you intend to run twice:

```yaml
# requirements.yml
collections:
  - name: kubevirt.core
    version: ">=2.3.0"      # 2.3.0 added state: started/stopped/restarted
  - name: kubernetes.core
    version: ">=3.0.0"
  - name: community.okd     # provides openshift_auth; also what the
    version: ">=2.3.0"       # kubernetes.core.k8s_auth redirect resolves to
```

```bash
ansible-galaxy collection install -r requirements.yml
```

The control node also needs the Python client:

```bash
pip install kubernetes PyYAML jsonpatch
```

```
$ ansible-galaxy collection install -r requirements.yml
$ ansible-galaxy collection list
Collection      Version
community.okd   6.0.0
kubernetes.core 6.5.0
kubevirt.core   2.3.0
```

The playbooks in this chapter were run against those versions. `kubevirt.core` ships exactly three modules -- `kubevirt_vm`, `kubevirt_vm_info` and `kubevirt_vmi_info` -- and this chapter uses two of them.
<!-- ev: collection-versions -->

### Which module name to use

Every playbook in this chapter uses `kubevirt.core.` prefixes, because that is the collection the shapes here were validated against (`kubevirt.core` 2.3.0, `kubernetes.core` 6.5.0).

The playbooks in this chapter are written for `kubevirt.core` 2.3.0. The `state: started`, `stopped` and `restarted` values arrived upstream in 2.3.0.

## Variables used in this chapter

```bash
cluster_name="<your-cluster>"
region="eu-de"
ocp_host="https://c100-e.eu-de.containers.cloud.ibm.com:<port>"
vm_namespace="prod-vms"
sa_namespace="vm-automation"
storage_class="ocs-storagecluster-ceph-rbd-virtualization"
cudn_name="vlan250"
localnet_name="vpc-vlans"
```

Read the API endpoint off the cluster rather than typing it:

```bash
ibmcloud ks cluster get --cluster "$cluster_name" --output json | jq -r '.masterURL'
```

## Authenticate from Ansible

### Option A: kubeconfig (laptop, or an AAP execution node with a mounted config)

```yaml
- name: Create VM
  kubevirt.core.kubevirt_vm:
    kubeconfig: "~/.kube/config"
    context: "<your-cluster>/c100-e-eu-de-containers-cloud-ibm-com:<port>/IAM#you@example.com"
    state: present
    name: web-server-05
    namespace: prod-vms
    # ... run_strategy, data_volume_templates and spec as below
```

`namespace` is required by the argument spec, so a fragment that omits it fails validation before the module ever connects.

On IBM Cloud, the kubeconfig that `ibmcloud ks cluster config --cluster ...` produces carries the server and the CA but no token. Interactively you follow it with `oc login`. A playbook cannot. Either run `oc login -u apikey -p $IBMCLOUD_API_KEY --server=...` before the playbook and let it use the resulting context, or use Option B, which is far better for anything unattended.

### Option B: a service account token (the one to use for automation)

```bash
oc create namespace vm-automation

oc create serviceaccount vm-automation -n vm-automation
```

Grant it what it needs and no more. `cluster-admin` is the lazy answer; scope each grant to the narrowest thing that still lets the workflow run.

If all your playbook does is manage VMs in one namespace, one RoleBinding is enough:

```bash
# Rights over VMs in one namespace only
oc create rolebinding vm-automation-edit \
  --clusterrole=edit \
  --serviceaccount=vm-automation:vm-automation \
  -n prod-vms
```

Kubernetes 1.24 and later stopped auto-generating token secrets, so create one explicitly:

```bash
cat <<EOF | oc apply -f -
apiVersion: v1
kind: Secret
metadata:
  name: vm-automation-token
  namespace: vm-automation
  annotations:
    kubernetes.io/service-account.name: vm-automation
type: kubernetes.io/service-account-token
EOF

oc get secret vm-automation-token -n vm-automation \
  -o jsonpath='{.data.token}' | base64 -d
```

Store the result as an **OpenShift or Kubernetes API Bearer Token** credential in AAP, or as `OCP_API_KEY` in the environment for local runs.

## Grant the rights the provisioning workflow needs

### Why the single RoleBinding is not enough

The [full provisioning workflow](112-snapshot-and-provision-vms-with-ansible.md#the-full-provisioning-workflow) does two things that a namespace-scoped `edit` binding in `prod-vms` is forbidden to do, and it does them before it touches a VM.

| Step | What it does | Why the single binding fails |
|---|---|---|
| Step 1 | Creates a `Namespace` | `Namespace` is **cluster-scoped**. A `RoleBinding` grants nothing outside its own namespace, so this is a 403 on the first task. |
| Step 2 | Reads a `DataSource` in `openshift-virtualization-os-images` | That is a **different namespace**. Another 403. |

Table: What the single RoleBinding cannot do

`oc auth can-i patch namespaces --as=system:serviceaccount:scratch-t5-automation:t5-automation`, against a real service account holding only a namespace-scoped `edit` RoleBinding, returned `no`.
<!-- ev: rbac-403 -->

A service account holding only the single `edit` RoleBinding from Option B, running the full workflow, died on task one. The transcript comes from the failing playbook run:
<!-- ev: rbac-403 -->
<!-- ev: rbac-403-record -->

```
TASK [Ensure the target namespace exists] ***************************************
fatal: [localhost]: FAILED! => {"msg": "Failed to patch object: namespaces
\"prod-vms\" is forbidden: User \"system:serviceaccount:vm-automation:vm-automation\"
cannot patch resource \"namespaces\" in API group \"\" ... code: 403"}
```

It is `patch`, not `create`, that is refused -- the namespace already existed, so the module went straight to updating its labels. Either verb needs the cluster-scoped grant.

### The three grants

Three grants cover the whole workflow. Keep them separate so each one is visibly narrow:

```bash
# 1. Create and label namespaces (cluster-scoped -- needs a ClusterRole
#    binding, but only over namespaces, not over everything).
oc create clusterrole vm-automation-namespaces \
  --verb=get,list,create,patch \
  --resource=namespaces

oc create clusterrolebinding vm-automation-namespaces \
  --clusterrole=vm-automation-namespaces \
  --serviceaccount=vm-automation:vm-automation

# 2. Read boot sources from the image namespace. A Role there, NOT a
#    ClusterRole -- see Tutorial 39 on why a `namespace:` field inside a
#    ClusterRole rule is silently pruned.
oc create role vm-automation-bootsources \
  --verb=get,list \
  --resource=datasources.cdi.kubevirt.io,datavolumes.cdi.kubevirt.io \
  -n openshift-virtualization-os-images

oc create rolebinding vm-automation-bootsources \
  --role=vm-automation-bootsources \
  --serviceaccount=vm-automation:vm-automation \
  -n openshift-virtualization-os-images

# 3. Manage VMs in each target namespace -- repeat per namespace the
#    survey offers. This is the grant that stays narrow as you grow.
#    `edit` does not cover NetworkAttachmentDefinitions, which Step 3 of the
#    workflow reads, so add a Role for them in the same namespaces.
for ns in dev-vms prod-vms; do
  oc create rolebinding vm-automation-edit \
    --clusterrole=edit \
    --serviceaccount=vm-automation:vm-automation \
    -n "$ns"
  oc create role vm-automation-nads \
    --verb=get,list \
    --resource=network-attachment-definitions.k8s.cni.cncf.io \
    -n "$ns"
  oc create rolebinding vm-automation-nads \
    --role=vm-automation-nads \
    --serviceaccount=vm-automation:vm-automation \
    -n "$ns"
done
```

With these grants and the token from Option B, the full provisioning workflow ran to the end as the service account, created the VM and reported its address. Without the NetworkAttachmentDefinition Role, it stopped at Step 3 with `403 Forbidden`.
<!-- ev: grants-run -->

Grant 2 matters only for an image namespace of your own. In `openshift-virtualization-os-images`, the built-in RoleBinding `os-images.kubevirt.io:view` already gives every authenticated user and service account read access and `create` on `datavolumes/source`.

If your platform team creates namespaces out of band, drop grant 1 and delete Step 1 from the playbook -- that is the tighter arrangement, and the one to prefer if you can get it. Cloning a boot source across namespaces also needs `create` on `datavolumes/source` in the image namespace; [39 -- Build a golden image on ROVS and publish it as a DataSource](39-golden-images-and-datasources.md) has the exact rule.

### The k8s_auth redirect

A great deal of published example code calls `kubernetes.core.k8s_auth` to exchange a username and password for a token. There is no module file of that name in `kubernetes.core` -- its `plugins/modules/` directory holds `k8s`, `k8s_info`, `k8s_exec`, `k8s_log`, `k8s_scale`, `k8s_drain`, `k8s_json_patch`, `k8s_service`, `k8s_taint`, `k8s_cp`, `k8s_rollback`, `k8s_cluster_info`, `kubeconfig` and the Helm modules, and nothing else.

The FQCN still resolves, because `kubernetes.core/meta/runtime.yml` redirects it, and that redirect chains through `community.okd`:

```
# kubernetes.core/meta/runtime.yml
modules:
  k8s_auth:
    redirect: community.okd.k8s_auth      # -> community.okd.openshift_auth

$ ansible-doc kubernetes.core.k8s_auth
> COMMUNITY.OKD.OPENSHIFT_AUTH  (.../community/okd/plugins/modules/openshift_auth.py)
```

The control, `ansible-doc kubernetes.core.k8s_definitely_not_a_module`, reports *"was not found"*.

So the practical failure is a missing dependency, not a missing module: `kubernetes.core.k8s_auth` fails to resolve only when `community.okd` is not installed. If you are debugging existing code that calls it, install `community.okd` before you go looking for a typo.

Write `community.okd.openshift_auth` in new code anyway (`redhat.openshift.openshift_auth` in the certified build) -- the redirect is a compatibility shim and naming the real module is clearer. On ROVS it is rarely the right tool at all: IBM Cloud IAM sits in front of the OpenShift OAuth server, so a service account token is both simpler and more durable than a username/password exchange.

### Connection parameters and the cluster defaults file

Once you have a token, every module in this chapter takes the same three parameters:

```yaml
# vars/ocp_connection.yml
ocp_host: "https://c100-e.eu-de.containers.cloud.ibm.com:<port>"
ocp_api_key: "{{ lookup('env', 'OCP_API_KEY') }}"
validate_certs: true
```

The playbooks in [111 -- Create and power ROVS VMs with Ansible and kubevirt.core](111-create-and-power-vms-with-ansible.md), [112 -- Snapshot, restore and provision ROVS VMs with Ansible](112-snapshot-and-provision-vms-with-ansible.md) and [113 -- Offer ROVS VM self-service and delete VMs with Ansible](113-self-service-and-decommission-vms-with-ansible.md) also load a second vars file for the things that are properties of the *cluster* rather than of a request. Create it now, because [the provisioning workflow](112-snapshot-and-provision-vms-with-ansible.md#the-full-provisioning-workflow) fails on an undefined variable without it:

```yaml
# vars/vm_defaults.yml
# Platform facts, not request parameters. Read each one off your own cluster.

# oc get sc | grep virtualization
storage_class: "ocs-storagecluster-ceph-rbd-virtualization"

# oc get datasource -A
boot_source_namespace: "openshift-virtualization-os-images"

# oc get clusteruserdefinednetwork
# The CUDN name is also the name of the NAD it renders into each matched
# namespace, so the playbook uses it for both the lookup and networkName.
cudn_name: "vlan250"

# oc get nncp -o jsonpath='{.items[*].spec.desiredState.ovn.bridge-mappings[0].localnet}'
# Only needed by the platform-automation play that creates the CUDN itself.
localnet_name: "vpc-vlans"
```

`storage_class`, `boot_source_namespace` and `cudn_name` are properties of the cluster, not choices for the requester. Putting them in `vars/vm_defaults.yml` means one edit changes every future VM, and a survey answer cannot override them into something the cluster will reject. The values in the example are the ones on the ROVS cluster used to check this chapter; the comment before each is the command that tells you yours.

## Clean up

<!-- ev: cleanup-step -->

The service account and its grants stay on the cluster until you remove them. Chapters 111, 112 and 113 use them, so keep them if you continue the series. The commands in this step remove them when you finish.

Delete the bindings and roles from the three grants. Do this first, so that the service account has no rights left. The `for` loop covers the namespaces from grant 3:

```bash
for ns in dev-vms prod-vms; do
  oc delete rolebinding vm-automation-edit vm-automation-nads -n "$ns"
  oc delete role vm-automation-nads -n "$ns"
done

oc delete rolebinding vm-automation-bootsources -n openshift-virtualization-os-images
oc delete role vm-automation-bootsources -n openshift-virtualization-os-images
```

The namespace-creation grant is cluster-scoped. Deleting the `vm-automation` namespace does not remove it, so delete the binding and then the ClusterRole by name:

```bash
oc delete clusterrolebinding vm-automation-namespaces
oc delete clusterrole vm-automation-namespaces
```

Delete the `vm-automation` namespace. This removes the service account and the `vm-automation-token` Secret:

```bash
oc delete namespace vm-automation
```

The Ansible collections, the Python packages and the `vars/` files exist on your own machine, not on the cluster. You can leave them in place.

## Where these come from

- The entitlement boundary between OVE and AAP: [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md).

## Next steps

- [111 -- Create and power ROVS VMs with Ansible and kubevirt.core](111-create-and-power-vms-with-ansible.md)
