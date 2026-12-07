# Offer ROVS VM self-service and delete VMs with Ansible
<!-- evidence: executed cluster=rovs-prod date=2026-11-04 -->
<!-- ev: page-review-2026-11-03 -->
<!-- style: v1 -->

Configure Ansible Automation Platform with a survey, an approval node and a quota for ROVS VM requests, delete a VM, and test playbooks without a cluster.

By the end of this page you have an AAP job template with a survey, an approval node and a quota, a decommission playbook, and a way to test playbooks without a cluster.

## Terms used in this tutorial

- **vRA** (vRealize Automation): gave a VMware administrator a catalogue item, an approval chain and a repeatable build.
- **AAP** (Ansible Automation Platform): provides the survey and the approval node in this chapter.
- **Survey**: the AAP catalogue request form.
- **Execution environment**: the AAP environment a job runs in. One way to build one is `ansible-builder`, so that it holds the collections.
- **VMI** (VirtualMachineInstance): the object whose spec the `kubevirt_vm` module takes under `spec:`.
- **FQCN** (fully qualified collection name): a module name with its collection prefix, such as `kubernetes.core.k8s_auth`.
- **CUDN** (ClusterUserDefinedNetwork): the network object OVN-Kubernetes turns into a NAD in every namespace the CUDN's `namespaceSelector` matches.
- **NAD** (NetworkAttachmentDefinition): the per-namespace object that OVN-Kubernetes generates from a CUDN.
- **DataSource**: the boot source a VM's disk is cloned from. `sourceRef` points at it.
- **QEMU guest agent**: the agent inside the guest. For a VM on a localnet or Layer 2 CUDN, the address appears only once this agent is running and reporting it.
- **ODF**: the storage that holds the VM disks and the `VirtualMachineSnapshot` objects in this chapter.

## Configure AAP for self-service provisioning

This is the part of the chapter that survives contact with reality best, because it is AAP configuration rather than KubeVirt API shape. It is also the part that makes the vRA comparison land.

The steps and screens in this section were run on AWX 24.6.1, the open-source upstream of the Ansible Automation Platform controller, because no AAP subscription was available. The menus (**Resources**, **Views**, **Workflow Approvals**) and the fields are the ones this section names. Features that exist only in AAP are not covered.

### Inventory

AAP needs an inventory even for a `hosts: localhost` playbook:

```yaml
# inventories/rovs/hosts.yml
all:
  hosts:
    localhost:
      ansible_connection: local
      ansible_python_interpreter: "{{ ansible_playbook_python }}"
```

### Credential

Go to **Resources > Credentials > Add** and choose the type **OpenShift or Kubernetes API Bearer Token**:

| Field | Value |
|---|---|
| OpenShift or Kubernetes API Endpoint | the cluster's `masterURL`, e.g. `https://c100-e.eu-de.containers.cloud.ibm.com:<port>` |
| API Authentication Bearer Token | the service account token from [Option B](55-ansible-for-vms.md#option-b-a-service-account-token-the-one-to-use-for-automation) |
| Certificate Authority Data | the cluster CA |

Table: Fields of the bearer token credential

AAP injects this as `K8S_AUTH_HOST`, `K8S_AUTH_API_KEY` and friends, which `kubernetes.core` and `kubevirt.core` pick up from the environment. **If you use the credential, delete `host:`, `api_key:` and `validate_certs:` from the tasks** -- an explicit parameter overrides the injected environment variable, and leaving a hard-coded endpoint in a playbook is how a job aimed at dev provisions into prod. In `decommission_vm.yml`, the `vars_files` list holds only `../vars/ocp_connection.yml`, so delete the whole `vars_files` key.

![The credential's details page: type OpenShift or Kubernetes API Bearer Token, the API endpoint, the bearer token shown as Encrypted, and Verify SSL enabled.](images/113/awx-credential.jpg)

With this credential and no connection parameters in the tasks, the job reached the cluster API at the endpoint in the credential. The service account behind it needs `get`, `patch` and `create` on `namespaces`: with only `get`, the first task failed with `Forbidden` on `patch`, because the task sets a label on the namespace.
<!-- ev: awx-credential -->

### Execution environment

The default AAP execution environment does not contain `kubevirt.core` or `redhat.openshift_virtualization`. Either build one with `ansible-builder` from the `requirements.yml` from Install kubevirt.core, or add a `collections/requirements.yml` to the project so AAP installs them at project sync. The build-one path is better: an execution environment pinned to a collection version is the only thing that stops a collection upgrade silently changing the shape of `state:` under a job template you are not watching.

A `collections/requirements.yml` in the project also worked: after a project sync, the jobs found `kubernetes.core` and `kubevirt.core` on the default execution environment.
<!-- ev: awx-collections -->

### Job template

Go to **Resources > Templates > Add > Job Template**:

| Field | Value |
|---|---|
| Name | Provision VM |
| Inventory | rovs |
| Project | vm-automation |
| Playbook | `playbooks/provision_vm_workflow.yml` |
| Credentials | the bearer token credential |
| Execution Environment | the one you built |
| Survey | Enabled |

Table: Fields of the Provision VM job template

Launched with the survey answers as extra variables, the job ran the provisioning playbook to the end: `ok=8 changed=2 skipped=2`, the VM `Running` and the summary reporting `awx-l2` as the network, 38 seconds after the launch.
<!-- ev: awx-provision-run -->

## Build the survey

The survey is the catalogue request form. Constrain everything you can -- the point of self-service is that the requester cannot ask for something the platform will not give them.

```json
{
  "name": "VM Provisioning Request",
  "description": "Request a new virtual machine",
  "spec": [
    { "question_name": "VM Name", "variable": "vm_name", "type": "text",
      "required": true, "min": 3, "max": 63 },
    { "question_name": "Target Namespace", "variable": "vm_namespace",
      "type": "multiplechoice", "required": true,
      "choices": ["dev-vms", "prod-vms"] },
    { "question_name": "Operating System", "variable": "boot_source",
      "type": "multiplechoice", "required": true,
      "choices": ["rhel9", "rhel10", "centos-stream9", "win2k22", "win2k25"] },
    { "question_name": "Guest Preference", "variable": "vm_preference",
      "type": "multiplechoice", "required": true,
      "choices": ["rhel.9", "rhel.10", "centos.stream9", "windows.2k22", "windows.2k25"] },
    { "question_name": "vCPUs", "variable": "vm_cpu_cores", "type": "integer",
      "required": true, "min": 1, "max": 16, "default": 2 },
    { "question_name": "Memory", "variable": "vm_memory", "type": "multiplechoice",
      "required": true, "choices": ["2Gi", "4Gi", "8Gi", "16Gi", "32Gi"], "default": "4Gi" },
    { "question_name": "Disk Size", "variable": "vm_disk_size", "type": "multiplechoice",
      "required": true, "choices": ["20Gi", "40Gi", "80Gi", "160Gi", "320Gi"], "default": "40Gi" },
    { "question_name": "Environment", "variable": "vm_env", "type": "multiplechoice",
      "required": true, "choices": ["dev", "staging", "prod"], "default": "dev" }
  ]
}
```

![The Survey tab of the Provision VM job template, listing VM Name, Target Namespace, Operating System, Guest Preference, vCPUs and Memory with their types and defaults.](images/113/awx-survey.jpg)

The launch API rejected answers outside the survey with a 400 error before any job started: a namespace that was not in the choices, a name of two characters against the minimum of three, 17 vCPUs against the maximum of 16, and a memory size that was not in the choices.
<!-- ev: awx-survey-limits -->

### The 20Gi disk choice fails clone validation

Every boot source's `VolumeSnapshot` on the cluster -- `rhel8`, `rhel9`, `rhel10`, `centos-stream9`, `centos-stream10` and `fedora` -- reported `status.restoreSize: 30Gi`. A `dataVolumeTemplates` clone into a smaller target failed immediately, before the VM was created and before any webhook was involved:
<!-- ev: disk-size-clone -->

```
$ oc get datavolume -n <namespace>
NAME       PHASE
t5-vm-01-root  Pending

$ oc get events -n <namespace>
... CloneValidationFailed  datavolume/t5-vm-01-root  The clone doesn't meet the validation
  requirements: target resources requests storage size is smaller than the source
  8589934592 < 32212254720
```

The **`20Gi`** choice in the `Disk Size` survey question is smaller than every boot source's restore size and fails this way for every requester who picks it, on that cluster. Either drop it from the survey or read the real minimum off your own cluster before publishing the choices:

```bash
oc get volumesnapshot -n openshift-virtualization-os-images \
  -o custom-columns='NAME:.metadata.name,RESTORE-SIZE:.status.restoreSize'
```

The `DataVolume` sits in `Pending` rather than failing outright, so a workflow that only checks for `changed`/error on the `kubevirt_vm` task -- rather than watching the `DataVolume` -- will report success and then time out on `wait:` waiting for a VM that can never come up.

### The namespace choices must match the CUDN's namespaceSelector

The `vm_namespace` choices above are `dev-vms` and `prod-vms` because those are the two namespaces the [CUDN defined in 112 -- Snapshot, restore and provision ROVS VMs with Ansible](112-snapshot-and-provision-vms-with-ansible.md#no-hand-written-networkattachmentdefinition) selects:

```yaml
namespaceSelector:
  matchExpressions:
    - key: kubernetes.io/metadata.name
      operator: In
      values: ["prod-vms", "dev-vms"]
```

Offer a third -- `staging-vms`, say -- and every request for it fails at **Step 3** with this playbook's own message: *"The `ClusterUserDefinedNetwork`'s `namespaceSelector` does not match this namespace, so OVN-Kubernetes has not generated the NAD."* The VM never gets created, and the requester is told about a cluster resource they cannot see or change.

Adding a namespace is therefore **two** edits, and the CUDN one comes first: add it to `values:`, confirm the NAD appeared with `oc get net-attach-def -n <ns>`, add the target-namespace RoleBinding from [Option B: a service account token (the one to use for automation)](55-ansible-for-vms.md#option-b-a-service-account-token-the-one-to-use-for-automation), and only then add the choice to the survey.

A CUDN's `topology` and its `localnet`/`layer2` config block **are** immutable -- the CRD marks each with `self == oldSelf` -- so you cannot repoint an existing network at a different VLAN or physical network without replacing it. The **`namespaceSelector` is not immutable**: adding a namespace to `values:` is an ordinary patch ([CUDN CRD](https://github.com/openshift/ovn-kubernetes/blob/release-4.21/go-controller/pkg/crd/userdefinednetwork/v1/cudn.go)). Decide the VLAN and physical network before you build the network; the namespace list you can grow.

Check before relying on it on your own cluster:

```bash
oc patch cudn vlan250 --type merge --dry-run=server \
  -p '{"spec":{"namespaceSelector":{"matchExpressions":[{"key":"kubernetes.io/metadata.name","operator":"In","values":["dev-vms","prod-vms","staging-vms"]}]}}}'
```

### Keep the boot source and the preference choices in step

The `boot_source` and `vm_preference` lists are independent -- nothing stops a requester picking `win2k22` with `rhel.9`. A survey cannot express a dependency between questions. Either collapse them into one question whose value your playbook maps to both (a dictionary in `vars/vm_defaults.yml` keyed by a friendly OS name), or validate the pairing in an early `assert` task so the job fails in two seconds rather than after a 40 GiB clone.

The DataSource and preference names in those lists are the ones present on the ROVS cluster used to check this chapter -- `oc get datasource -n openshift-virtualization-os-images` and `oc get virtualmachineclusterpreferences` are the two commands that tell you what yours has.

Present is not the same as usable. `win2k22` and `windows.2k22` both exist, but the DataSource reports `Ready=False`, as every Windows source and `rhel7` do on the ROVS cluster used here. Add the `READY` column to that first command and drop anything that is not `True` from the survey:

```
$ oc get datasource -n openshift-virtualization-os-images \
    -o custom-columns='NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status'
centos-stream9   True     rhel9     True      win2k22   False
fedora           True     rhel10    True      win2k25   False
```

## Add the approval node and a quota

Go to **Resources > Templates > Add > Workflow Template**, then in the visualiser:

![Diagram: the workflow starts with an approval node, then runs the Provision VM job template, or the Notify Rejection job template on denial or failure.](images/113/aap-approval-workflow.drawio.svg)

[Download the diagram](images/113/aap-approval-workflow.drawio.svg) to edit it in draw.io.

The diagram shows the workflow from left to right. It starts at `START`, then reaches the approval node "VM Provisioning Approval". If the request is approved, the job template "Provision VM" runs. On denial or failure, the job template "Notify Rejection" runs.

![The workflow visualiser: START, then VM Provisioning Approval; a green line from the approval to Provision VM and a red line to Notify Rejection; a red line from Provision VM to Notify Rejection.](images/113/awx-workflow-visualizer.jpg)

Put the survey from the previous section on the **workflow template** as well as on the job template. The answers on the workflow reach the Provision VM job as extra variables.

The approval node in this chapter is set as follows:

- **Timeout** -- 48 hours. The approval list showed `Expires on` two days after the request.
- **Description** -- the text `{{ vm_name }}: {{ vm_cpu_cores }} vCPU / {{ vm_memory }} in {{ vm_namespace }}`. The approval is not templated: the list and the details page show the braces as typed. The approver sees the request's values under **Workflow job details** on the approval's page.
- **Notifications** -- attach a notification template to the workflow template's **Approval** notifications. AWX sends one message when the approval needs review, one when it is approved and one when it is denied. The message goes to the destination set in the template, such as a webhook URL or a fixed list of email addresses; AWX does not look up the requester. The text is fixed and names the approval node, not the request's values.
<!-- ev: awx-approval-notifications -->

![The Workflow Approvals list with one pending approval that expires in two days, one denied and one approved.](images/113/awx-workflow-approvals.jpg)

![The details of an approval: the description with its braces unexpanded, the approver, and under Workflow job details the request's variables.](images/113/awx-approval-details.jpg)

An approved request ran Provision VM, which finished in 86 seconds for the whole workflow. A denied request ran Notify Rejection and never ran Provision VM. Approving from the list's thumbs-up button also worked.

By default a workflow template runs one job at a time. A second request stayed `pending` behind the first, which was waiting for approval, and no approval appeared for it. After **Enable concurrent jobs** was switched on for the workflow template, both requests had their own pending approval.
<!-- ev: awx-approval-workflow -->

Roughly equivalent to a vRA approval policy (an approximate mapping for orientation, not an IBM statement): the AAP workflow approval node. Unlike most of the mapping in this chapter, it is a like-for-like swap.

### Back the survey with a quota

A survey constrains what a requester can *ask* for. It does not constrain how many times they ask. Put a `ResourceQuota` on each target namespace so the tenth request fails at admission rather than filling a worker -- [44 -- Set CPU, memory, quotas and placement for ROVS VMs](44-resource-management.md) covers the shapes. A survey with a 32Gi memory option and no quota behind it is a self-service outage generator.

## Decommission a VM

```yaml
# playbooks/decommission_vm.yml
---
- name: Decommission a VM
  hosts: localhost
  gather_facts: false
  vars_files:
    - ../vars/ocp_connection.yml
  vars:
    take_final_snapshot: true

  pre_tasks:
    - name: Require a name and a namespace
      ansible.builtin.assert:
        that:
          - vm_name is defined and vm_name | length > 0
          - vm_namespace is defined and vm_namespace | length > 0

  tasks:
    - name: Stop the VM and wait for it to be down
      kubevirt.core.kubevirt_vm:
        host: "{{ ocp_host }}"
        api_key: "{{ ocp_api_key }}"
        validate_certs: "{{ validate_certs }}"
        name: "{{ vm_name }}"
        namespace: "{{ vm_namespace }}"
        state: stopped
        wait: true
        wait_timeout: 600

    - name: Take a final snapshot
      kubernetes.core.k8s:
        host: "{{ ocp_host }}"
        api_key: "{{ ocp_api_key }}"
        validate_certs: "{{ validate_certs }}"
        state: present
        definition:
          apiVersion: snapshot.kubevirt.io/v1beta1
          kind: VirtualMachineSnapshot
          metadata:
            name: "{{ vm_name }}-final-{{ '%Y%m%d%H%M%S' | strftime }}"
            namespace: "{{ vm_namespace }}"
            labels:
              snapshot-of: "{{ vm_name }}"
              retention: decommission
          spec:
            source:
              apiGroup: kubevirt.io
              kind: VirtualMachine
              name: "{{ vm_name }}"
            failureDeadline: 30m
        wait: true
        wait_condition:
          type: Ready
          status: "True"
        wait_timeout: 1800
      when: take_final_snapshot | bool

    - name: Delete the VirtualMachine
      kubevirt.core.kubevirt_vm:
        host: "{{ ocp_host }}"
        api_key: "{{ ocp_api_key }}"
        validate_certs: "{{ validate_certs }}"
        name: "{{ vm_name }}"
        namespace: "{{ vm_namespace }}"
        state: absent
        wait: true
        wait_timeout: 600

    - name: Find snapshots left behind
      kubernetes.core.k8s_info:
        host: "{{ ocp_host }}"
        api_key: "{{ ocp_api_key }}"
        validate_certs: "{{ validate_certs }}"
        api_version: snapshot.kubevirt.io/v1beta1
        kind: VirtualMachineSnapshot
        namespace: "{{ vm_namespace }}"
      register: leftover

    - name: Report or remove them
      ansible.builtin.debug:
        msg: >-
          Snapshots still present for {{ vm_name }}:
          {{ leftover.resources | selectattr('spec.source.name', 'equalto', vm_name)
             | map(attribute='metadata.name') | list }}
          These are NOT deleted with the VM and continue to consume Ceph capacity.
```

Run end to end on a VM this chapter's own `create_vm.yml` had made, it took sixteen seconds, and the last task tells you the truth about what is left behind. As with the provisioning workflow this is retyped rather than pasted -- the `pre_tasks` assert and the per-task timings are trimmed:
<!-- ev: decommission-run -->

```
TASK [Stop the VM and wait for it to be down] ***  ok: [localhost]      # already stopped
TASK [Take a final snapshot] ******************  changed: [localhost]
TASK [Delete the VirtualMachine] **************  changed: [localhost]
TASK [Find snapshots left behind] *************  ok: [localhost]
TASK [Report or remove them] ******************  ok: [localhost] => {
  "msg": "Snapshots still present for web-server-05: ['web-server-05-final-20260910065629',
          'web-server-05-snap-20260910065320']
          These are NOT deleted with the VM and continue to consume Ceph capacity." }
```

Checked against the cluster afterwards, the `VirtualMachine`, its `DataVolume` and its PVC were all gone; both `VirtualMachineSnapshot` objects remained.

Run as an AWX job template with the same credential on a running VM, the playbook took 31 seconds (`ok=6 changed=3`): the stop task changed the VM, the final snapshot was taken, the VM was deleted, and the last task listed the final snapshot as left behind.
<!-- ev: awx-decommission -->

!!! danger "The final snapshot is on the same storage as the VM you just deleted"
    A `VirtualMachineSnapshot` lives on the same ODF cluster as the disk it captured. As a decommission artefact it protects you against "we deleted the wrong VM", and nothing else -- it does not survive a cluster loss and it is not an archive. If the reason for the snapshot is retention or compliance, export the disk off the cluster instead. [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) and [53 -- Choose a disaster recovery design for ROVS VMs](53-disaster-recovery.md) cover the paths that leave the cluster.

    Note also that the snapshot keeps consuming capacity after the VM is gone, and nothing reaps it. Decide a retention period and automate the deletion, or the storage cost of a decommissioned estate grows quietly forever.

## Test playbooks without a cluster

Two of the defects this chapter corrects are invisible to every static check. `--syntax-check` and `ansible-lint` both pass a `kubevirt_vm` task carrying a full `VirtualMachine` spec, because `spec:` is a free-form dictionary as far as the argument spec is concerned.

What each tool actually catches:

| Check | Catches | Misses |
|---|---|---|
| `ansible-playbook --syntax-check` | YAML errors, unknown task keywords | Every module argument problem |
| `ansible-lint` | Style, deprecated syntax, missing FQCNs | Wrong argument shapes |
| Running the task against an unreachable endpoint | Invalid parameter names, bad `choices`, mutually exclusive pairs | Anything the API server decides |
| `oc create --dry-run=server` on the rendered object | Schema violations, webhook rejections, wrong field names | Nothing about the playbook itself |

Table: What each static or dry-run check catches and misses

The third row is a cheap and under-used trick. Point `host:` at `https://127.0.0.1:1`, set `ignore_errors: true`, and run the play. Argument validation happens before the client connects, so a shape error surfaces as a clear message while a correct task fails with a connection error instead:

```
"value of state must be one of: absent, present, restarted, started, stopped, got: running"
"parameters are mutually exclusive: running|run_strategy"
```

Both of those were produced exactly that way.

The fourth row is the one that matters most, and it needs a cluster -- but only read access. Render what the module would build, then dry-run it:

```bash
oc create --dry-run=server -f rendered-vm.yaml
```

`--dry-run=server` runs the full admission chain, including the KubeVirt webhooks, and changes nothing. It is how the manifests in this chapter were confirmed against ROVS 4.21.27.
<!-- ev: dry-run-server -->

## Summary

Roughly equivalent to the vSphere module in the last column (an approximate mapping for orientation, not an IBM statement):

| Task | Module | vSphere equivalent |
|---|---|---|
| Create a VM | `kubevirt_vm`, `state: present` with `run_strategy` | `vmware_guest` |
| Power on / off / restart | `kubevirt_vm`, `state: started`/`stopped`/`restarted` -- one at a time, never as a sequence | `vmware_guest_powerstate` |
| Wait for readiness | `kubevirt_vm` or `kubevirt_vm_info` with `wait: true` | `vmware_guest_info` in a loop |
| Read the guest IP | `kubevirt_vmi_info`, select interface by name | `vmware_guest_info` |
| Snapshot / restore | `kubernetes.core.k8s` with `wait_condition` | `vmware_guest_snapshot` |
| Delete a VM | `kubevirt_vm`, `state: absent` | `vmware_guest`, `state: absent` |
| Self-service form | AAP survey | vRA catalogue item |
| Approval | AAP workflow approval node | vRA approval policy |
| Credential storage | AAP bearer-token credential | vRA property encryption |

Table: Task, module and vSphere equivalent

### The nine things most likely to be wrong in an existing playbook

1. **A `VirtualMachine` spec passed to `kubevirt_vm`'s `spec:`.** It wants the VMI spec. `run_strategy` and `data_volume_templates` are separate top-level parameters.
2. **`state: running`.** Not a valid value. It is `started`.
3. **`wait_timeout` left at its 120-second default**, which expires on a slow clone.
4. **`status.interfaces[0].ipAddress`** read as if it were the VM's address.
5. **`pod-security.kubernetes.io/enforce: privileged`** applied to namespaces that do not need it.
6. **Self-referencing play variables** -- `vm_env: "{{ vm_env | default('dev') }}"` -- which fail the moment nobody supplies the variable.
7. **A templated integer sent as a string** -- `cores: "{{ vm_cpu_cores | int }}"` -- which the KubeVirt webhook rejects.
8. **The power-operation tasks run as a sequence.** `state: stopped` rewrites `runStrategy` to `Halted`, so the next `state: restarted` returns 409.
9. **Treating `Ready=True` as "the VM has an address".** It is not even "the guest has booted". Wait for `AgentConnected` and for `status.interfaces[].ipAddress` to exist.

<!-- ev: what-was-checked -->

## Where these come from

- The CUDN `topology` and `namespaceSelector` rules: the [CUDN CRD](https://github.com/openshift/ovn-kubernetes/blob/release-4.21/go-controller/pkg/crd/userdefinednetwork/v1/cudn.go).
- The AAP job template, survey, credential and approval node: Red Hat's product behaviour.

## Next steps

- [39 -- Build a golden image on ROVS and publish it as a DataSource](39-golden-images-and-datasources.md) -- what `sourceRef: DataSource` is pointing at, and how to publish your own.
- [44 -- Set CPU, memory, quotas and placement for ROVS VMs](44-resource-management.md) -- the quota that has to sit behind any self-service form.
- [47 -- Observe ROVS VMs with IBM Cloud Logs, Monitoring and RHACM](47-observability-and-logging.md) -- the OVE entitlement boundary in full, which decides where AAP is allowed to run.
- [51 -- Control VM access and tenant isolation on ROVS with RBAC](51-rbac-and-multitenancy.md) -- scoping the automation service account beyond the single-namespace RoleBinding shown here.
