# Snapshot, restore and provision ROVS VMs with Ansible
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-14 -->
<!-- style: v1 -->

Snapshot and restore a ROVS virtual machine with Ansible, then run the full provisioning workflow that checks the boot source and network first.

By the end of this page you have a snapshot and restore task file, and the full provisioning workflow playbook, with the changes it makes to published examples.

![Diagram: Ansible playbooks snapshot a VM, restore it from a snapshot, and provision a new VM from the DataSource rhel9 on a CUDN.](images/112/ansible-snapshot-provision.drawio.svg)

[Download the diagram](images/112/ansible-snapshot-provision.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. A `VirtualMachineSnapshot` named `{{ vm_name }}-snap-` plus a time stamp.
2. A `VirtualMachineRestore` named `restore-{{ vm_name }}-` plus a time stamp.
3. The provisioning workflow creates the VM `{{ vm_name }}` from the DataSource `rhel9`, on the CUDN named by `cudn_name`.

## Terms used in this tutorial

- **AAP** (Ansible Automation Platform): provides the survey and the approval node in this chapter.
- **Survey**: the AAP catalogue request form.
- **VMI** (VirtualMachineInstance): the object whose spec the `kubevirt_vm` module takes under `spec:`.
- **CUDN** (ClusterUserDefinedNetwork): the network object OVN-Kubernetes turns into a NAD in every namespace the CUDN's `namespaceSelector` matches.
- **NAD** (NetworkAttachmentDefinition): the per-namespace object that OVN-Kubernetes generates from a CUDN.
- **DataSource**: the boot source a VM's disk is cloned from. `sourceRef` points at it.
- **QEMU guest agent**: the agent inside the guest. For a VM on a localnet or Layer 2 CUDN, the address appears only once this agent is running and reporting it.
- **ODF**: the storage that holds the VM disks and the `VirtualMachineSnapshot` objects in this chapter.

## Snapshot and restore

There is no dedicated snapshot module in either collection, so `kubernetes.core.k8s` applies the CR directly. `snapshot.kubevirt.io/v1beta1` is the served *and* stored version on ROVS 4.21.27; `v1alpha1` is still served but is not the storage version. Do not use it in new work.

```yaml
# tasks/snapshot_vm.yml
---
- name: Build a snapshot name
  ansible.builtin.set_fact:
    snapshot_name: "{{ vm_name }}-snap-{{ '%Y%m%d%H%M%S' | strftime }}"

- name: Create the VirtualMachineSnapshot and wait for it to be ready
  kubernetes.core.k8s:
    host: "{{ ocp_host }}"
    api_key: "{{ ocp_api_key }}"
    state: present
    definition:
      apiVersion: snapshot.kubevirt.io/v1beta1
      kind: VirtualMachineSnapshot
      metadata:
        name: "{{ snapshot_name }}"
        namespace: "{{ vm_namespace }}"
        labels:
          snapshot-of: "{{ vm_name }}"     # you must add this yourself -- see below
      spec:
        source:
          apiGroup: kubevirt.io
          kind: VirtualMachine
          name: "{{ vm_name }}"
        failureDeadline: 10m
    wait: true
    wait_condition:
      type: Ready
      status: "True"
    wait_timeout: 900
```

Both that task and the restore were run against the cluster. The snapshot completed in under eight seconds and the object it produced is exactly the shape the `wait_condition` in the snapshot task expects:
<!-- ev: snapshot-run -->

```
$ oc get vmsnapshot -o json | jq '.items[0] | {labels:.metadata.labels, phase:.status.phase,
    readyToUse:.status.readyToUse, conditions:[.status.conditions[]|{type,status,reason}]}'
{"labels": {"snapshot-of": "web-server-05"},
 "phase": "Succeeded", "readyToUse": true,
 "conditions": [{"type":"Progressing","status":"False","reason":"Operation complete"},
                {"type":"Ready","status":"True","reason":"Ready"}]}
```

### Two wait_condition traps

**`status` is a string.** The argument spec types it `str` with choices `"True"`, `"False"`, `"Unknown"`. Quote it. An unquoted `True` happens to survive because Ansible stringifies the boolean, but `wait_condition: { type: Ready, status: true }` next to a `status: yes` elsewhere in the same file is the kind of thing that eventually bites.

**`wait_condition` is ignored unless `wait: true` is also set.** It is not an implicit trigger. A task with `wait_condition` and no `wait` returns the moment the object is created, and the next task sees a snapshot that is still `Progressing`.

A `VirtualMachineSnapshot` on this cluster carries `status.conditions` of type `Progressing` and `Ready`, plus a `status.readyToUse` boolean and `status.phase`. Waiting on `Ready=True` is correct; the boolean is a convenience field, not a condition, and `wait_condition` cannot read it.

### Find a VM's snapshots

```yaml
- name: List snapshots belonging to this VM
  kubernetes.core.k8s_info:
    host: "{{ ocp_host }}"
    api_key: "{{ ocp_api_key }}"
    api_version: snapshot.kubevirt.io/v1beta1
    kind: VirtualMachineSnapshot
    namespace: "{{ vm_namespace }}"
  register: all_snapshots

- name: Reduce to this VM's snapshots
  ansible.builtin.set_fact:
    vm_snapshots: >-
      {{ all_snapshots.resources
         | selectattr('spec.source.name', 'equalto', vm_name)
         | map(attribute='metadata.name') | list }}
```

Selecting snapshots with `label_selectors: ["kubevirt.io/vm={{ vm_name }}"]` -- or with `vm.kubevirt.io/name` -- returned nothing. Every existing `VirtualMachineSnapshot` showed `LABELS: <none>`. KubeVirt does not label snapshots after their source VM.
<!-- ev: snapshot-labels -->

Either filter on `spec.source.name`, which always works, or set your own label at creation time (`tasks/snapshot_vm.yml` sets `snapshot-of`) and select on that. Do not select on a label you did not create. Both halves were measured, on a snapshot this chapter's own playbook had just made:

```
$ oc get vmsnapshot -l kubevirt.io/vm=web-server-05
No resources found in prod-vms namespace.

$ oc get vmsnapshot -l snapshot-of=web-server-05
NAME                                SOURCEKIND       SOURCENAME      PHASE       READYTOUSE
web-server-05-snap-20260910065320   VirtualMachine   web-server-05   Succeeded   true
```

### Restore

```yaml
- name: Restore the VM from a snapshot
  kubernetes.core.k8s:
    host: "{{ ocp_host }}"
    api_key: "{{ ocp_api_key }}"
    state: present
    definition:
      apiVersion: snapshot.kubevirt.io/v1beta1
      kind: VirtualMachineRestore
      metadata:
        name: "restore-{{ vm_name }}-{{ '%Y%m%d%H%M%S' | strftime }}"
        namespace: "{{ vm_namespace }}"
      spec:
        target:
          apiGroup: kubevirt.io
          kind: VirtualMachine
          name: "{{ vm_name }}"
        virtualMachineSnapshotName: "{{ snapshot_name }}"
    wait: true
    wait_condition:
      type: Ready
      status: "True"
    wait_timeout: 1800
```

The VM must be stopped before a restore completes. Stop it first with `state: stopped` and `wait: true`, then apply the restore. Stop plus restore took 24 seconds end to end and reported `complete: true` with `Ready=True`.
<!-- ev: restore-run -->

### A restore renames the VM's disk

The restore does not write back into the original PVC. It creates a new DataVolume from the snapshot and rewrites the VM's `dataVolumeTemplates` and `volumes` to point at it. On a VM whose disk started life as `web-server-05-root`:

```
$ oc get vm web-server-05 -o jsonpath='{.spec.template.spec.volumes[0].dataVolume.name}'
restore-00000002-0000-4000-8000-000000000002-rootdisk
```

Ownership is preserved, so `state: absent` still cleans the disk up. What does not survive is any automation that finds a VM's disk by the name your template gave it -- backup selectors, quota reports, capacity scripts. After a restore, read the disk name off `spec.template.spec.volumes`, never off a naming convention. [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md) covers what snapshots are and are not good for on ODF -- short version: they live on the same Ceph cluster as the VM and are a rollback mechanism, not a backup.

## The full provisioning workflow

This is the playbook an AAP Job Template runs. It differs substantially from the usual published version, and the differences are the point.

It was run three ways against a cluster: once on a namespace the CUDN selects (all ten tasks reached, eight run and the two `fail` guards skipped, 37 seconds, VM `Running`), once on a namespace it does not (Step 3 fires its own `fail`), and once with a boot source that is not `Ready` (Step 2 fires its own `fail`). All three outputs follow the playbook, retyped rather than pasted.
<!-- ev: workflow-runs -->

```yaml
# playbooks/provision_vm_workflow.yml
---
- name: Full VM provisioning workflow
  hosts: localhost
  gather_facts: false
  vars_files:
    - ../vars/ocp_connection.yml     # ocp_host, ocp_api_key, validate_certs
    - ../vars/vm_defaults.yml        # storage_class, boot_source_namespace, cudn_name

  # Plain values, not self-referencing defaults -- see the warning below.
  # Survey answers arrive as extra_vars, which outrank play vars, so anything
  # the requester supplies replaces these.
  vars:
    vm_env: dev
    vm_role: general
    vm_cpu_cores: 2
    vm_memory: "4Gi"
    vm_disk_size: "40Gi"
    boot_source: rhel9
    vm_preference: "rhel.9"

  pre_tasks:
    - name: Require the caller to supply a name and a namespace
      ansible.builtin.assert:
        that:
          - vm_name is defined and vm_name | length > 0
          - vm_namespace is defined and vm_namespace | length > 0
        fail_msg: >-
          vm_name and vm_namespace must be supplied as extra_vars.
          The AAP survey does this; from the CLI use
          -e vm_name=... -e vm_namespace=...

  tasks:

    # -- Step 1: namespace ---------------------------------------------------
    - name: Ensure the target namespace exists
      kubernetes.core.k8s:
        host: "{{ ocp_host }}"
        api_key: "{{ ocp_api_key }}"
        validate_certs: "{{ validate_certs }}"
        state: present
        definition:
          apiVersion: v1
          kind: Namespace
          metadata:
            name: "{{ vm_namespace }}"
            labels:
              environment: "{{ vm_env }}"

    # -- Step 2: confirm the boot source is usable ---------------------------
    - name: Check the DataSource is Ready
      kubernetes.core.k8s_info:
        host: "{{ ocp_host }}"
        api_key: "{{ ocp_api_key }}"
        validate_certs: "{{ validate_certs }}"
        api_version: cdi.kubevirt.io/v1beta1
        kind: DataSource
        name: "{{ boot_source }}"
        namespace: "{{ boot_source_namespace }}"
      register: ds

    - name: Fail if the boot source is missing or not ready
      ansible.builtin.fail:
        msg: >-
          DataSource '{{ boot_source }}' in '{{ boot_source_namespace }}' is
          missing or not Ready. Run `oc get datasource -n {{ boot_source_namespace }}`.
      when: >-
        ds.resources | length == 0 or
        (ds.resources[0].status.conditions | default([])
          | selectattr('type', 'equalto', 'Ready')
          | selectattr('status', 'equalto', 'True') | list | length) == 0

    # -- Step 3: confirm the network exists ----------------------------------
    - name: Confirm the CUDN has generated a NetworkAttachmentDefinition here
      kubernetes.core.k8s_info:
        host: "{{ ocp_host }}"
        api_key: "{{ ocp_api_key }}"
        validate_certs: "{{ validate_certs }}"
        api_version: k8s.cni.cncf.io/v1
        kind: NetworkAttachmentDefinition
        name: "{{ cudn_name }}"
        namespace: "{{ vm_namespace }}"
      register: nad

    - name: Fail if the namespace is not selected by the CUDN
      ansible.builtin.fail:
        msg: >-
          No NetworkAttachmentDefinition '{{ cudn_name }}' in '{{ vm_namespace }}'.
          The ClusterUserDefinedNetwork's namespaceSelector does not match this
          namespace, so OVN-Kubernetes has not generated the NAD. Add the
          namespace to the CUDN's selector -- do not hand-write a NAD.
      when: nad.resources | length == 0

    # -- Step 4: create the VM -----------------------------------------------
    - name: Create the VirtualMachine
      kubevirt.core.kubevirt_vm:
        host: "{{ ocp_host }}"
        api_key: "{{ ocp_api_key }}"
        validate_certs: "{{ validate_certs }}"
        state: present
        name: "{{ vm_name }}"
        namespace: "{{ vm_namespace }}"
        run_strategy: Always
        labels:
          app: "{{ vm_role }}"
          env: "{{ vm_env }}"
          managed-by: ansible-aap
        preference:
          name: "{{ vm_preference }}"
        data_volume_templates:
          - metadata:
              name: "{{ vm_name }}-root"
            spec:
              sourceRef:
                kind: DataSource
                name: "{{ boot_source }}"
                namespace: "{{ boot_source_namespace }}"
              storage:
                accessModes: [ReadWriteMany]
                volumeMode: Block
                storageClassName: "{{ storage_class }}"
                resources:
                  requests:
                    storage: "{{ vm_disk_size }}"
        spec:
          domain:
            cpu: "{{ {'cores': vm_cpu_cores | int, 'sockets': 1, 'threads': 1} }}"
            memory:
              guest: "{{ vm_memory }}"
            devices:
              disks:
                - name: rootdisk
                  disk: { bus: virtio }
                - name: cloudinitdisk
                  disk: { bus: virtio }
              interfaces:
                - name: vmnet
                  bridge: {}
          networks:
            - name: vmnet
              multus:
                networkName: "{{ vm_namespace }}/{{ cudn_name }}"
          volumes:
            - name: rootdisk
              dataVolume:
                name: "{{ vm_name }}-root"
            - name: cloudinitdisk
              cloudInitNoCloud:
                secretRef:
                  name: "vm-cloudinit-{{ vm_env }}"
        wait: true
        wait_timeout: 1800
        wait_sleep: 15

    # -- Step 5: read the address back ---------------------------------------
    - name: Read the VMI
      kubevirt.core.kubevirt_vmi_info:
        host: "{{ ocp_host }}"
        api_key: "{{ ocp_api_key }}"
        validate_certs: "{{ validate_certs }}"
        name: "{{ vm_name }}"
        namespace: "{{ vm_namespace }}"
        wait: true
        wait_timeout: 600
      register: vmi

    - name: Set the VM IP, if the guest agent has reported one
      ansible.builtin.set_fact:
        vm_ip: >-
          {{ (vmi.resources[0].status.interfaces | default([])
              | selectattr('name', 'defined')
              | selectattr('name', 'equalto', 'vmnet')
              | map(attribute='ipAddress')
              | select('defined') | list | first) | default('') }}

    - name: Provisioning summary
      ansible.builtin.debug:
        msg:
          - "VM        : {{ vm_name }}"
          - "Namespace : {{ vm_namespace }}"
          - "Boot src  : {{ boot_source }}"
          - "CPU/RAM   : {{ vm_cpu_cores }} / {{ vm_memory }}"
          - "Disk      : {{ vm_disk_size }} on {{ storage_class }}"
          - "Network   : {{ vm_namespace }}/{{ cudn_name }}"
          - "IP        : {{ vm_ip if vm_ip | length > 0 else 'not reported (guest agent?)' }}"
```

### What it looks like when it runs

The happy path. This is retyped, not pasted -- the task names are the playbook's own, the per-task timing columns are dropped, and the `ok=8 changed=2` recap and the summary message are the run's:

```
TASK [Require the caller to supply a name and a namespace] ****************  ok: [localhost]
TASK [Ensure the target namespace exists] ********************************  changed: [localhost]
TASK [Check the DataSource is Ready] *************************************  ok: [localhost]
TASK [Fail if the boot source is missing or not ready] *******************  skipping: [localhost]
TASK [Confirm the CUDN has generated a NetworkAttachmentDefinition here] **  ok: [localhost]
TASK [Fail if the namespace is not selected by the CUDN] *****************  skipping: [localhost]
TASK [Create the VirtualMachine] *****************************************  changed: [localhost]
TASK [Read the VMI] ******************************************************  ok: [localhost]
TASK [Set the VM IP, if the guest agent has reported one] ****************  ok: [localhost]
TASK [Provisioning summary] **********************************************  ok: [localhost] => {
    "VM        : wf-vm-01",
    "Namespace : prod-vms",
    "Boot src  : rhel9",
    "CPU/RAM   : 2 / 8Gi",
    "Disk      : 40Gi on ocs-storagecluster-ceph-rbd-virtualization",
    "Network   : prod-vms/vlan250",
    "IP        : not reported (guest agent?)" }
localhost : ok=8  changed=2  failed=0
```

Ten tasks, two skipped, which is where `ok=8` comes from.

That `IP` line is the workflow being wrong about its own success -- the address arrived shortly afterwards. See [Use the module's own wait](111-create-and-power-vms-with-ansible.md#ready-is-not-booted) for why, and for the `until:` loop that fixes it.

Both guard rails fire correctly. Asking for a namespace the CUDN does not select:

```
TASK [Ensure the target namespace exists] ***  changed: [localhost]      # Step 1 works
TASK [Fail if the namespace is not selected by the CUDN] ***
fatal: [localhost]: FAILED! => {"msg": "No NetworkAttachmentDefinition 'vlan250' in
  'staging-vms'. The ClusterUserDefinedNetwork's namespaceSelector does not match this
  namespace, so OVN-Kubernetes has not generated the NAD. ..."}
```

and asking for a boot source that is present but not `Ready` -- `win2k22` on this cluster:

```
TASK [Fail if the boot source is missing or not ready] ***
fatal: [localhost]: FAILED! => {"msg": "DataSource 'win2k22' in
  'openshift-virtualization-os-images' is missing or not Ready. ..."}
```

### Seven of the shipped boot sources are Ready=False

On the ROVS cluster, `win10`, `win11`, `win2k16`, `win2k19`, `win2k22`, `win2k25` **and `rhel7`** all reported `Ready=False`, every one of them with `reason: NotFound` and `message: PVC not found`. The reason is not the same for all seven. Red Hat cannot redistribute Windows media, so those six ship as placeholders you populate yourself ([38 -- Install Windows Server VMs on ROVS with VirtIO and RDP](38-windows-vms.md)). `rhel7` is not a licensing matter: there is simply no `rhel7` `DataImportCron` on the cluster. The six that exist are `centos-stream9`, `centos-stream10`, `fedora`, `rhel8`, `rhel9` and `rhel10`, so nothing ever populates the `rhel7` PVC that its DataSource points at.
<!-- ev: boot-sources-ready -->

Do not build the survey around "avoid Windows". Build it around the `Ready` condition:

```
$ oc get datasource -n openshift-virtualization-os-images \
    -o custom-columns='NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status'
```

Offering an unready source in the [survey](113-self-service-and-decommission-vms-with-ansible.md#build-the-survey) guarantees a failed job. Step 2 catches it in two seconds with an actionable message, which is the point of Step 2, but the better fix is to leave unready sources out of the survey.

## What the workflow changes from published examples

### vm_env: "{{ vm_env | default('dev') }}" is a recursive loop

This idiom is everywhere in published provisioning playbooks and it is broken. A play variable that references itself has nothing to fall back to, and Ansible fails the play:

```
recursive loop detected in template string: {{ vm_env | default('dev') }}.
maximum recursion depth exceeded
```

This was reproduced against `ansible-core` 2.16.19 while writing this chapter.

What makes it dangerous is that it **appears to work**. Extra variables outrank play variables, so any variable the survey supplies replaces the self-reference before it is ever evaluated. The play runs fine for months. Then someone launches it from the CLI, or you add an optional survey question and leave it blank, and the job dies on a template error with nothing to do with the VM.

A play variable is already a default. Write the plain value, and use `assert` for the ones that genuinely have no default.

### No Pod Security label on the namespace

A lot of guidance tells you to set `pod-security.kubernetes.io/enforce: privileged` on every namespace that hosts VMs, and warns that VMs will not start without it. That is not true on ROVS. On the cluster used here, every namespace running a VM had an empty `pod-security.kubernetes.io/enforce` value, and their VMs ran. Every `virt-launcher` pod on the cluster carried the `openshift.io/scc: kubevirt-controller` annotation, not a privileged SCC. Setting `enforce: privileged` weakens the namespace for no benefit -- and a self-service playbook that does it on every request weakens every namespace it touches.
<!-- ev: pod-security -->

### No hand-written NetworkAttachmentDefinition

Applying a raw NAD with `"topology": "localnet"` and no `physicalNetworkName` produces something that attaches to nothing. On ROVS you create a **`ClusterUserDefinedNetwork`** and OVN-Kubernetes generates the NAD into every namespace the CUDN's `namespaceSelector` matches.

The CUDN play in this section was run on the cluster **under the name `vlan350`, on VLAN 350**, and this is the NAD OVN-Kubernetes generated from it:
<!-- ev: cudn-nad-capture -->

```json
{"cniVersion":"1.1.0","mtu":9000,"name":"cluster_udn_vlan350",
 "netAttachDefName":"prod-vms/vlan350","physicalNetworkName":"vpc-vlans",
 "role":"secondary","topology":"localnet","type":"ovn-k8s-cni-overlay","vlanID":350}
```

The CUDN itself reported `NetworkCreated=True` with reason `NetworkAttachmentDefinitionCreated`, and the NAD appeared in the selected namespace within seconds of the play finishing.

Only three of those nine fields carry the network's own identity -- `name`, `netAttachDefName` and `vlanID`. For the `vlan250` the playbooks in this chapter use, substitute those three and the rest is unchanged:

```json
{"cniVersion":"1.1.0","mtu":9000,"name":"cluster_udn_vlan250",
 "netAttachDefName":"prod-vms/vlan250","physicalNetworkName":"vpc-vlans",
 "role":"secondary","topology":"localnet","type":"ovn-k8s-cni-overlay","vlanID":250}
```

That second block is the substitution, not a capture -- diff your own NAD against the `vlan350` NAD if you want to compare like with like. Every generated localnet NAD on the cluster had exactly this field set and this ordering.

`physicalNetworkName`, `vlanID`, `mtu` and the `cluster_udn_` name prefix are all supplied by the controller. You cannot get those right by hand, and do not try. The playbook therefore *checks* for the NAD and fails with an actionable message rather than creating one.

If you want the CUDN itself under automation, that is a separate, cluster-scoped play -- it belongs with your platform automation, not in a per-request provisioning job:

```yaml
- name: Create the localnet CUDN (platform automation, run once)
  kubernetes.core.k8s:
    host: "{{ ocp_host }}"
    api_key: "{{ ocp_api_key }}"
    state: present
    definition:
      apiVersion: k8s.ovn.org/v1
      kind: ClusterUserDefinedNetwork
      metadata:
        name: vlan250
      spec:
        namespaceSelector:
          matchExpressions:
            - key: kubernetes.io/metadata.name
              operator: In
              values: ["prod-vms", "dev-vms"]
        network:
          topology: Localnet
          localnet:
            role: Secondary
            physicalNetworkName: "{{ localnet_name }}"   # read from the NNCP
            ipam:
              mode: Disabled
            vlan:
              mode: Access
              access:
                id: 250
```

Read `localnet_name` off the cluster rather than typing it, exactly as [23 -- Create a localnet CUDN on ROVS for VMs on a VPC subnet](23-cudn-localnet-networking.md) instructs:

```bash
oc get nncp -o jsonpath='{.items[*].spec.desiredState.ovn.bridge-mappings[0].localnet}'
```

It was `vpc-vlans` on the cluster used to check this chapter, but IBM has not committed to the name and the command costs nothing.

### Boot source is a DataSource, not a PVC

The usual pattern -- `k8s_info` for PersistentVolumeClaims in `openshift-virtualization-os-images` with `label_selectors: ["instancetype.kubevirt.io/default-preference-kind=rhel9"]` -- returned an empty list on the cluster. That label does not select images by OS, and in any case the boot sources here resolve to VolumeSnapshots rather than PVCs. A playbook built on it hits its own `fail` task every time.
<!-- ev: datasource-label -->

## Where these come from

The collections and modules used here are sourced in [55 -- Set up Ansible and kubevirt.core to automate ROVS VMs](55-ansible-for-vms.md#where-these-come-from).

## Next steps

- [113 -- Offer ROVS VM self-service and delete VMs with Ansible](113-self-service-and-decommission-vms-with-ansible.md)
