# Create and power ROVS VMs with Ansible and kubevirt.core
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-14 -->
<!-- style: v1 -->

Create, power on, power off and restart ROVS virtual machines with kubevirt_vm, wait for them to be ready, and read the IP address the guest reports.

By the end of this page you have a playbook that creates a VM, power tasks that you run one at a time, a readiness wait, and the VM's IP address read back.

![Diagram: A playbook run with the kubevirt.core collection creates the VM web-server-05 in prod-vms. Its boot disk web-server-05-root is cloned from the DataSource rhel9 in openshift-virtualization-os-images.](images/111/ansible-creates-vm.drawio.svg)

[Download the diagram](images/111/ansible-creates-vm.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The playbook uses the `kubevirt_vm` module.
2. The VM `web-server-05` in `prod-vms` is created, powered on and off and waited for. It uses the Secret `vm-cloudinit-prod`.
3. The boot disk `web-server-05-root` is a 40Gi clone of the DataSource `rhel9`.

## Terms used in this tutorial

- **AAP** (Ansible Automation Platform): provides the survey and the approval node in this chapter.
- **Survey**: the AAP catalogue request form.
- **VMI** (VirtualMachineInstance): the object whose spec the `kubevirt_vm` module takes under `spec:`.
- **CUDN** (ClusterUserDefinedNetwork): the network object OVN-Kubernetes turns into a NAD in every namespace the CUDN's `namespaceSelector` matches.
- **DataSource**: the boot source a VM's disk is cloned from. `sourceRef` points at it.
- **QEMU guest agent**: the agent inside the guest. For a VM on a localnet or Layer 2 CUDN, the address appears only once this agent is running and reporting it.
- **ODF**: the storage that holds the VM disks and the `VirtualMachineSnapshot` objects in this chapter.

## The shape of kubevirt_vm

The module builds the `VirtualMachine` object for you. It does **not** accept one.

Reading the module's own constructor, this is what each parameter becomes.

| Module parameter | Where it lands in the object |
|---|---|
| `name` / `generate_name` | `metadata.name` / `metadata.generateName` |
| `namespace` | `metadata.namespace` |
| `labels`, `annotations` | `metadata.*` **and** `spec.template.metadata.*` |
| `running` (bool) | `spec.running` |
| `run_strategy` (str) | `spec.runStrategy` -- mutually exclusive with `running` |
| `instancetype`, `preference` | `spec.instancetype`, `spec.preference` |
| `data_volume_templates` (list) | `spec.dataVolumeTemplates` |
| **`spec` (dict)** | **`spec.template.spec` -- the VMI spec** |

Table: Where each kubevirt_vm parameter lands

So `spec:` is the block that starts at `domain:` in a hand-written manifest. Everything before that line is a separate top-level module parameter.

### The mistake that stops every playbook

Passing a whole `VirtualMachine` spec under `spec:` -- `spec.running`, `spec.dataVolumeTemplates`, `spec.template.spec.domain` -- produces an object whose real body is `spec.template.spec.running`, `spec.template.spec.dataVolumeTemplates` and `spec.template.spec.template.spec.domain`.

Rendered through the module's constructor and submitted to a ROVS 4.21.27 cluster with `oc create --dry-run=server`, that object was rejected:
<!-- ev: dry-run-reject -->

```
The request is invalid: : spec.template.spec.domain in body is required
```

It fails at admission, not at parse time, so `--syntax-check` and `ansible-lint` both pass it. The only way to catch it is to run it.

Two shapes, side by side:

```yaml
# WRONG -- a VirtualMachine spec passed to a parameter that wants a VMI spec
- name: Create VM
  kubevirt.core.kubevirt_vm:
    state: running                # not a valid state either -- see below
    name: web-server-05
    namespace: prod-vms
    spec:
      running: true
      dataVolumeTemplates: [...]
      template:
        spec:
          domain: { ... }
```

```yaml
# RIGHT -- run state and DataVolume templates are module parameters;
#          spec: begins at the VMI spec
- name: Create VM
  kubevirt.core.kubevirt_vm:
    state: present
    name: web-server-05
    namespace: prod-vms
    run_strategy: Always
    data_volume_templates:
      # - metadata: {...}
      #   spec: {...}       -- see the full playbook in [112 -- Snapshot, restore and provision ROVS VMs with Ansible](112-snapshot-and-provision-vms-with-ansible.md#the-full-provisioning-workflow)
    spec:
      # domain:   {...}
      # networks: [...]
      # volumes:  [...]
```

!!! warning "That `# RIGHT` block has no `host:` or `api_key:` -- so it will use your kubeconfig and try it for real"
    It is written as a shape illustration, but nothing about it is inert. With no connection
    parameters the module falls back to `~/.kube/config` and submits the object. Run the `# RIGHT` block
    as-is and you get this, from a live cluster:

    ```
    fatal: [localhost]: FAILED! => {"msg": "Failed to create object: namespaces
    \"prod-vms\" not found", "reason": "Not Found"}
    ```

    It failed only because the namespace in the example did not exist on that cluster when this
    was run -- the error message is the proof. (`prod-vms` is created by the workflow's own
    Step 1 in [112 -- Snapshot, restore and provision ROVS VMs with Ansible](112-snapshot-and-provision-vms-with-ansible.md#the-full-provisioning-workflow), which is why the RBAC capture in [55 -- Set up Ansible and kubevirt.core to automate ROVS VMs](55-ansible-for-vms.md#why-the-single-rolebinding-is-not-enough) shows the module *patching* it rather than
    creating it.) On a machine whose kubeconfig points at a cluster that *does* have a `prod-vms`,
    the same paste creates a VM.
    Every runnable playbook in this series passes `host:` and `api_key:` explicitly for
    exactly this reason.

<!-- ev: right-block-run -->

### Do not write [...] as a YAML placeholder

`data_volume_templates: [...]` is valid YAML for *a list containing the string `...`*, and the argument spec types that parameter as a list of dicts. The module rejects it before it reaches the cluster:

```
Elements value for option 'data_volume_templates' is of type <class 'str'>
and we were unable to convert to dict
```

Comment placeholders out, as the `# RIGHT` block does. The same applies to `{ ... }` for a dict.

### state is not the power switch you expect

```
value of state must be one of: absent, present, restarted, started, stopped, got: running
```

That is the module's own error, produced by pointing `host:` at an unreachable endpoint rather than by a cluster run. Argument validation happens before the client connects, so the shape error surfaces without touching the API server. See [Test playbooks without a cluster](113-self-service-and-decommission-vms-with-ansible.md#test-playbooks-without-a-cluster) for the technique.
<!-- ev: unreachable-errors -->

`state: running` -- which appears in a lot of example code -- is not a valid value. The five that exist:

| `state` | Effect | vCenter equivalent |
|---|---|---|
| `present` | Create or patch the `VirtualMachine`; run state comes from `running`/`run_strategy` | Register / reconfigure |
| `started` | Ensure the VM is running (subresource call) | Power On |
| `stopped` | Ensure the VM is stopped | Shut Down Guest |
| `restarted` | Restart the VM | Restart Guest |
| `absent` | Delete the `VirtualMachine` | Delete from Disk |

Table: The five state values (the vCenter column is an approximate mapping for orientation, not an IBM statement)

`started`, `stopped` and `restarted` were added in `kubevirt.core` 2.3.0. On anything older only `present` and `absent` exist, and you drive power state through `running: true|false` with `state: present`.

### running versus run_strategy

They are mutually exclusive -- the module says so itself:

```
parameters are mutually exclusive: running|run_strategy
```

That string was produced the same way as the `state` error, against an unreachable endpoint.

Prefer `run_strategy`. Every VM on the ROVS cluster carried `spec.runStrategy` and none carried `spec.running`; `running` is the older field and KubeVirt normalises it away. The values in use on that cluster were `Always`, `Halted`, `Manual` and `RerunOnFailure` -- but the field accepts **five**, and `Once` is the one that goes missing from most guidance. Read the set off your own cluster with `oc explain vm.spec.runStrategy`; [50 -- Keep ROVS VMs running through node failure and maintenance](50-vm-high-availability.md) explains why `Once` matters. `run_strategy` also expresses things `running` cannot -- `RerunOnFailure` is the restart policy most VMware administrators actually want and has no boolean equivalent.
<!-- ev: runstrategy-in-use -->

## Create a VM

This playbook was run against a ROVS 4.21.27 cluster, not just validated. From `ansible-playbook` to a `Running` VM with a cloned 40 GiB boot disk took 32 seconds:
<!-- ev: create-vm-run -->

```
PLAY [Provision a RHEL 9 VM on ROVS] *******************************************
TASK [Create the VirtualMachine] ***********************************************
changed: [localhost]
TASK [Report] ******************************************************************
ok: [localhost] => {"msg": "VM web-server-05 created in prod-vms (changed=True)"}
localhost : ok=2  changed=1  unreachable=0  failed=0
```

The object the module built came back from the API server like this. `cores` is an integer, the machine type was written in by the webhook, and `running` is null because `run_strategy` was used:

```json
{"runStrategy": "Always", "running": null,
 "preference": {"name": "rhel.9"},
 "cpu": {"cores": 2, "sockets": 1, "threads": 1},
 "machine": {"type": "pc-q35-rhel9.6.0"},
 "networks": [{"name": "vmnet", "multus": {"networkName": "prod-vms/vlan250"}}]}
```

The playbook:

```yaml
# playbooks/create_vm.yml
---
- name: Provision a RHEL 9 VM on ROVS
  hosts: localhost
  gather_facts: false
  vars_files:
    - ../vars/ocp_connection.yml     # ocp_host, ocp_api_key, validate_certs
  vars:
    vm_name: "web-server-05"
    vm_namespace: "prod-vms"
    vm_cpu_cores: 2
    vm_memory: "4Gi"
    vm_disk_size: "40Gi"
    storage_class: "ocs-storagecluster-ceph-rbd-virtualization"
    boot_source: "rhel9"                                  # a DataSource name
    boot_source_namespace: "openshift-virtualization-os-images"
    cudn_nad: "prod-vms/vlan250"                          # <namespace>/<CUDN name>

  tasks:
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
          app: web-server
          env: prod
          managed-by: ansible
        preference:
          name: rhel.9
        data_volume_templates:
          - metadata:
              name: "{{ vm_name }}-root"
            spec:
              sourceRef:
                kind: DataSource
                name: "{{ boot_source }}"
                namespace: "{{ boot_source_namespace }}"
              storage:
                accessModes:
                  - ReadWriteMany
                volumeMode: Block
                storageClassName: "{{ storage_class }}"
                resources:
                  requests:
                    storage: "{{ vm_disk_size }}"
        spec:
          domain:
            # Templated as a whole dict so `cores` stays an integer -- see below
            cpu: "{{ {'cores': vm_cpu_cores | int, 'sockets': 1, 'threads': 1} }}"
            memory:
              guest: "{{ vm_memory }}"
            devices:
              disks:
                - name: rootdisk
                  disk:
                    bus: virtio
                - name: cloudinitdisk
                  disk:
                    bus: virtio
              interfaces:
                - name: vmnet
                  bridge: {}
          networks:
            - name: vmnet
              multus:
                networkName: "{{ cudn_nad }}"
          volumes:
            - name: rootdisk
              dataVolume:
                name: "{{ vm_name }}-root"
            - name: cloudinitdisk
              cloudInitNoCloud:
                secretRef:
                  name: "vm-cloudinit-prod"
        wait: true
        wait_timeout: 900
        wait_sleep: 10
      register: vm_result

    - name: Report
      ansible.builtin.debug:
        msg: "VM {{ vm_name }} created in {{ vm_namespace }} (changed={{ vm_result.changed }})"
```

Six things in that playbook are deliberate and differ from most published examples.

**`storageClassName: ocs-storagecluster-ceph-rbd-virtualization`, always named explicitly.** On a ROVS cluster `ocs-storagecluster-ceph-rbd` is the *cluster* default, so a plain PVC that omits the field lands there. That class is not wrong about access modes -- it grants `ReadWriteMany` on Block just as the virtualisation class does, which is exactly why the mistake survives every check a reader is likely to run. What it lacks is `mapOptions: krbd:rxbounce`, and IBM has not validated it for VM workloads. [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md) has the detail and the PromQL query that finds VMs already on the wrong class.

**`sourceRef: DataSource`, not `source: pvc:`.** Chasing a "golden image PVC" by name or label does not work here. On the cluster the `rhel9` DataSource resolved to a **VolumeSnapshot**, not a PVC, so a PVC lookup in `openshift-virtualization-os-images` finds nothing to clone. `sourceRef` is the indirection that survives the boot source being refreshed underneath you -- see [39 -- Build a golden image on ROVS and publish it as a DataSource](39-golden-images-and-datasources.md).

**No `machine: type:`.** The webhook writes the cluster-wide default in for you either way. The reason to leave it out is **not** migration -- every worker advertises the same `q35*`/`pc-q35*` globs, so pinning a `pc-q35-*` value does not block live migration. It is that a pinned value freezes the guest-visible chipset at that version instead of following the cluster default forward across upgrades. See [38 -- Install Windows Server VMs on ROVS with VirtIO and RDP](38-windows-vms.md#leave-the-machine-type-out-and-expect-to-see-it-anyway).

**`run_strategy: Always`, not `running: true`.** See running versus run_strategy.

**`networkName: "<namespace>/<CUDN name>"`.** The namespaced form. A bare name resolves against the VM's own namespace and is a common cause of a VM that starts but has no network.

**`preference: rhel.9`** sets the guest-tuned defaults (bus types, features) without pinning CPU and memory, which the survey supplies. `virtualmachineclusterpreferences` on the cluster lists the full set; `rhel.9`, `rhel.9.desktop` and the Windows equivalents were all present.

### cores: "{{ vm_cpu_cores | int }}" sends a string, and the cluster rejects it

This is the sharpest edge in the chapter, because the `| int` filter makes it look handled.

Outside `jinja2_native` mode -- which is off by default -- a module argument whose value is a quoted single template renders to a **string**. `"{{ 2 | int }}"` becomes `"2"`, not `2`. Against `ansible-core` 2.16.19, `type_debug` reported `str`.
<!-- ev: cores-string -->

KubeVirt's `domain.cpu.cores` is a `uint32`. Submitting the string version to the cluster produced:

```
admission webhook "mutatevirtualmachines.kubemacpool.io" denied the request:
json: cannot unmarshal string into Go struct field
VirtualMachineInstanceTemplateSpec.spec.template.spec of type uint32
```

Template the enclosing **dictionary** instead of the scalar. Ansible evaluates a whole-dict template back into a real dictionary and the integer survives:

```yaml
cpu: "{{ {'cores': vm_cpu_cores | int, 'sockets': 1, 'threads': 1} }}"
```

That form yielded `cores` of type `int` even when the value arrived as a string from `-e vm_cpu_cores=8` or an AAP survey.

The same trap applies to any other integer you template into a manifest: replica counts, `bootOrder`, `terminationGracePeriodSeconds`. Quantity fields such as `memory.guest` and `storage` are strings in the API, so they are unaffected.

### secretRef is the field name

KubeVirt's Go struct field is called `UserDataSecretRef`, and the API reference prints that name in its description. The JSON and YAML key is `secretRef`. Checked against the `virtualmachines.kubevirt.io` CRD on a 4.21.27 cluster, `cloudInitNoCloud` accepted `userData`, `userDataBase64`, `secretRef`, `networkData`, `networkDataBase64` and `networkDataSecretRef`. There was no `userDataSecretRef` key. Do not correct `secretRef` to `userDataSecretRef`.
<!-- ev: secretref-crd -->

A manifest using `userDataSecretRef` is rejected with a message that names neither field:

```
spec.template.spec.volumes[0].cloudInitNoCloud: must have at least one
userdatasource or one networkdatasource set
```

The asymmetry is real and it is confusing: user data is `secretRef`, network data is `networkDataSecretRef`. Both are correct.

The secret itself must carry the user data under the key `userdata`:

```bash
oc create secret generic vm-cloudinit-prod -n prod-vms \
  --from-file=userdata=cloud-init.yaml
```

### Generate the password before the heredoc

A pattern that recurs across cloud-init examples:

```bash
# BROKEN -- the quoted heredoc suppresses substitution
oc create secret generic vm-cloudinit-prod \
  --from-literal=userdata="$(base64 -w0 <<'EOF'
#cloud-config
password: $(openssl rand -base64 16)
EOF
)"
```

`<<'EOF'` -- with the quotes -- disables command substitution inside the heredoc. The literal 25 characters `$(openssl rand -base64 16)` become the password, identically on every machine that ever runs this. Generate first, interpolate second:

```bash
vm_password=$(openssl rand -base64 16)
cat > cloud-init.yaml <<EOF
#cloud-config
user: cloud-user
password: ${vm_password}
chpasswd: { expire: false }
EOF
oc create secret generic vm-cloudinit-prod -n prod-vms --from-file=userdata=cloud-init.yaml
rm cloud-init.yaml
```

## Power operations

```yaml
# tasks/vm_power_ops.yml
---
- name: Start a VM
  kubevirt.core.kubevirt_vm:
    host: "{{ ocp_host }}"
    api_key: "{{ ocp_api_key }}"
    name: "{{ vm_name }}"
    namespace: "{{ vm_namespace }}"
    state: started
    wait: true
    wait_timeout: 600

- name: Stop a VM
  kubevirt.core.kubevirt_vm:
    host: "{{ ocp_host }}"
    api_key: "{{ ocp_api_key }}"
    name: "{{ vm_name }}"
    namespace: "{{ vm_namespace }}"
    state: stopped
    wait: true
    wait_timeout: 600

- name: Restart a VM
  kubevirt.core.kubevirt_vm:
    host: "{{ ocp_host }}"
    api_key: "{{ ocp_api_key }}"
    name: "{{ vm_name }}"
    namespace: "{{ vm_namespace }}"
    state: restarted
    wait: true

- name: Force restart (no grace period)
  kubevirt.core.kubevirt_vm:
    host: "{{ ocp_host }}"
    api_key: "{{ ocp_api_key }}"
    name: "{{ vm_name }}"
    namespace: "{{ vm_namespace }}"
    state: restarted
    grace_period_seconds: 0

- name: Delete a VM
  kubevirt.core.kubevirt_vm:
    host: "{{ ocp_host }}"
    api_key: "{{ ocp_api_key }}"
    name: "{{ vm_name }}"
    namespace: "{{ vm_namespace }}"
    state: absent
```

`grace_period_seconds` accepts only `null` (the default grace period) or `0` (immediate) when used with `state: restarted`. With `state: stopped` it behaves as an ordinary grace period.

### The file is a menu, not a sequence

Every published version of this snippet lists the power operations one after another, and the obvious thing to do with a `tasks/` file is `include_tasks` it. Doing that killed the play on the third task:
<!-- ev: power-ops-sequence -->

```
TASK [Start a VM] ****   ok: [localhost]
TASK [Stop a VM]  ****   changed: [localhost]
TASK [Restart a VM] **   fatal: [localhost]: FAILED! => {"msg": "Failed to restart
  VirtualMachine 'web-server-05': 409 Conflict ... RunStategy Halted does not support
  manual restart requests"}
```

`RunStategy` is KubeVirt's own spelling, not a transcription error -- search for it exactly if you are grepping logs.

Split these into separate task files, or guard each one with a `when:`. Never include them all.

### state: stopped and state: started rewrite runStrategy

This is what causes the 409 in the previous section, and it has a consequence well beyond it. On a VM created with `run_strategy: Always`:
<!-- ev: runstrategy-rewrite -->

| Task | `spec.runStrategy` afterwards | `printableStatus` |
|---|---|---|
| *(as created)* | `Always` | `Running` |
| `state: stopped` | **`Halted`** | `Stopped` |
| `state: started` | **`Always`** | `Running` |

Table: runStrategy after each power task

A VM you deliberately created with `RerunOnFailure` comes back as `Always` the first time an operator stops and starts it through Ansible. If the run strategy is part of your design, assert it after any power operation, or set it explicitly with a `state: present` task afterwards.

### wait: true on state: restarted returns before the restart has happened

The module waits on the VM's `Ready` condition, and immediately after a restart request that condition is still `True` from the VMI that is about to go away. The task therefore returned `changed` in about a second. Running the two restart tasks in `tasks/vm_power_ops.yml` back to back made the second one hit a live restart:
<!-- ev: restart-wait -->

```
TASK [Restart a VM] ****************   changed: [localhost]      # ~1s
TASK [Force restart (no grace period)] ***
fatal: [localhost]: FAILED! => {"msg": "Failed to restart VirtualMachine
  'web-server-05': 500 ... Internal error occurred: unable to complete request:
  stop/start already underway"}
```

Each task on its own succeeds. If you need to know a restart finished, poll for it explicitly -- wait for `AgentConnected` on the VMI, or for a new `status.migrationState`/VMI UID -- rather than trusting `wait` on this particular state.

### What state: absent deletes

Deleting the `VirtualMachine` removes the DataVolumes created from its `dataVolumeTemplates`, because they are owned by it. It does **not** remove a `DataVolume` or PVC you created separately and referenced by name, and it does not remove `VirtualMachineSnapshot` objects. Both outlive the VM and both cost storage. The decommission playbook at the end of this chapter cleans up explicitly rather than assuming.

## Wait for readiness

Most published examples wrap `k8s_info` in a hand-rolled `until:` / `retries:` / `delay:` loop. That works, but the modules already have the logic, and the built-in version watches the resource rather than polling it into a rate limit.

### Use the module's own wait

```yaml
- name: Ensure the VM is up and wait for readiness
  kubevirt.core.kubevirt_vm:
    host: "{{ ocp_host }}"
    api_key: "{{ ocp_api_key }}"
    name: "{{ vm_name }}"
    namespace: "{{ vm_namespace }}"
    state: started
    wait: true
    wait_timeout: 900        # default is 120 -- far too short for a clone
    wait_sleep: 10
```

The condition the module waits on is the VM's `Ready` condition. A VM created by `create_vm.yml` and left to settle reported:
<!-- ev: ready-condition -->

```
$ oc get vmi web-server-05 -o jsonpath='{range .status.conditions[*]}{.type}={.status} {end}'
Ready=True DataVolumesReady=True LiveMigratable=True StorageLiveMigratable=True AgentConnected=True
```

A stopped VM reports `Ready=False` with reason `VMINotExists` -- which is exactly what `wait` looks for when `state: stopped`.

### Ready is not booted

`Ready=True` means the VMI exists and its launcher pod is up. The guest is still booting. This is the single most consequential gap between what `wait` gives you and what a provisioning workflow needs. The [full workflow](112-snapshot-and-provision-vms-with-ansible.md#the-full-provisioning-workflow) sets `wait: true` on both the VM task and the `kubevirt_vmi_info` task, and it printed:
<!-- ev: ready-not-booted -->

```
"IP        : not reported (guest agent?)"
```

for a VM that had a perfectly good address about a minute later:

```
$ oc get vmi wf-vm-01 -o jsonpath='{.status.interfaces}'
[{"name":"vmnet","ipAddress":"172.16.213.2","infoSource":"domain, guest-agent, multus-status",...}]
```

Nothing failed. The workflow asked too early, and reported an absence as if it were a finding. If a downstream step needs the address, wait for **`AgentConnected`** and for the interface entry to actually carry `ipAddress`, rather than for `Ready`:

```yaml
- name: Wait until the guest agent reports an address on vmnet
  kubevirt.core.kubevirt_vmi_info:
    host: "{{ ocp_host }}"
    api_key: "{{ ocp_api_key }}"
    name: "{{ vm_name }}"
    namespace: "{{ vm_namespace }}"
  register: vmi
  until: >-
    vmi.resources | default([]) | length > 0 and
    (vmi.resources[0].status.interfaces | default([])
      | selectattr('name', 'equalto', 'vmnet')
      | selectattr('ipAddress', 'defined') | list | length) > 0 and
    (vmi.resources[0].status.conditions | default([])
      | selectattr('type', 'equalto', 'AgentConnected')
      | selectattr('status', 'equalto', 'True') | list | length) > 0
  retries: 60
  delay: 10
```
<!-- ev: wait-loop-run -->

Both halves of the condition are needed. On a pod-network interface the address appears before the guest has booted, filled in from the domain rather than the guest agent: a loop on the address alone returned after 3 attempts with `infoSource` `domain`. With the `AgentConnected` check it returned after 5 attempts, with `infoSource` `domain, guest-agent`.

This is the one place in the chapter where a hand-rolled `until:` loop beats the module's own `wait`, because the condition you care about is not one the module knows how to watch.

### The wait_timeout default

`wait_timeout` defaults to 120 seconds, which expires on a slow clone. A `wait` that expires fails the task even though the VM goes on to start perfectly, and in a workflow that means the approval-gated job reports failure for a VM that exists and works. Set `wait_timeout` explicitly on every task where you set `wait: true`.

## Read the VM's IP address

```yaml
- name: Wait for the VMI and read its interfaces
  kubevirt.core.kubevirt_vmi_info:
    host: "{{ ocp_host }}"
    api_key: "{{ ocp_api_key }}"
    name: "{{ vm_name }}"
    namespace: "{{ vm_namespace }}"
    wait: true
    wait_timeout: 600
  register: vmi

- name: Set the VM IP from the named interface
  ansible.builtin.set_fact:
    vm_ip: >-
      {{ (vmi.resources[0].status.interfaces | default([])
          | selectattr('name', 'defined')
          | selectattr('name', 'equalto', 'vmnet')
          | map(attribute='ipAddress')
          | select('defined') | list | first) | default('') }}

- name: Fail loudly if no address was reported
  ansible.builtin.fail:
    msg: >-
      VM {{ vm_name }} is running but reported no IP on interface 'vmnet'.
      Install the QEMU guest agent in the boot source, or assign the address
      from DHCP/cloud-init and record it out of band.
  when: vm_ip | length == 0
```

### The default([]) is load-bearing

The trailing `| default('')` does **not** on its own make the expression safe. If `vmi.resources` comes back empty, `vmi.resources[0]` raises before any filter runs and the task dies with a template error -- so the "Fail loudly" task that follows it never executes and never prints its message:

```
The task includes an option with an undefined variable.
The error was: list object has no element 0
```

This was reproduced against `ansible-core` 2.16.19 with `vmi: {resources: []}`. `default` can rescue an *undefined* value; it cannot rescue an index error while the value is still being computed.

`| default([])` immediately after `.interfaces` fixes it, because Jinja resolves the whole `resources[0].status.interfaces` chain to a single Undefined that `default` then catches -- `vm_ip` becomes `''` and the `fail` task fires with the message you wrote. An explicit `when: vmi.resources | default([]) | length > 0` on the `set_fact` works too; pick one, and do not rely on the trailing filter alone.

### status.interfaces[0].ipAddress is not the VM's IP

Reading index `0` and assuming an address is there is the single most common failure in VM provisioning playbooks, and on ROVS it fails more often than elsewhere. Observed on the ROVS cluster:
<!-- ev: interfaces-observed -->

| VM | `status.interfaces` |
|---|---|
| Secondary CUDN only, no guest agent | `[('net-0', None)]` -- index 0 has **no address at all** |
| Pod network + secondary, agent running | `[('default', None), ('net-0', '192.168.199.7')]` -- index 0 is empty, the address is at index 1 |
| Pod network only | `[('default', '172.17.2.247')]` |
| Windows with agent | `[('nic1', '10.206.0.45'), (None, '127.0.0.1')]` -- loopback is in the list |

Table: status.interfaces for four kinds of VM

Two rules follow. **Select the interface by name, never by index** -- the name matches the `interfaces:` entry you declared in the VM spec. And **for a VM on a localnet or Layer 2 CUDN, the address only appears once the QEMU guest agent is running and reporting it**; KubeVirt has no other way to learn it, because it is not doing the IPAM. The `AgentConnected` condition on the VMI tells you whether that has happened.

If your boot source does not include `qemu-guest-agent`, do not build a workflow that depends on reading the address back. Either add the agent (it is in the Red Hat boot sources already) or drive addressing from a reservation you already know.

### Wait for SSH

Then, and only then, wait for SSH:

```yaml
- name: Wait for SSH
  ansible.builtin.wait_for:
    host: "{{ vm_ip }}"
    port: 22
    timeout: 300
    state: started
  delegate_to: localhost
```

That last task also requires the control node to have a route to the CUDN. From a laptop it has none. Against a VM that was running and reachable from inside the cluster, it ended like this:
<!-- ev: ssh-timeout -->

```
TASK [Wait for SSH] ************************************************************
fatal: [localhost]: FAILED! => {"elapsed": 300, "msg": "Timeout when waiting for 172.16.213.2:22"}
```

Five minutes of nothing, and a failure that looks like a broken VM. From an AAP execution node inside the VPC, or with Transit Gateway in place, it works -- see [18 -- Reach ROVS VMs over Transit Gateway and Direct Link](18-transit-gateway-and-direct-link.md). If your control node is outside the VM network, delete this task rather than raising the timeout.

## Where these come from

- The storage class IBM has and has not validated for VM workloads: [35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md).

## Next steps

- [112 -- Snapshot, restore and provision ROVS VMs with Ansible](112-snapshot-and-provision-vms-with-ansible.md)
