# Manage the lifecycle of a VM on ROVS with virtctl
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-14 -->
<!-- style: v1 -->

Start, stop, restart, pause and delete a VM on ROVS with `virtctl` and `oc`, see how long each takes, and open its console, VNC display or an SSH session.

<!-- ev: lifecycle-run -->

![Diagram: virtctl and oc on your workstation reach the Kubernetes API server of a ROVS cluster. They start, stop, restart and pause the VM my-vm. A running VM has a VMI, and console, VNC and SSH go through the API server.](images/40/vm-lifecycle.drawio.svg)

[Download the diagram](images/40/vm-lifecycle.drawio.svg) to open and edit it in draw.io.

Grey labels exist already or were built in earlier chapters; bold labels are created in this chapter.

1. The VM `my-vm` is the definition. It stays when the VM is stopped.
2. The VMI `my-vm` is created on start and deleted on stop.
3. `virtctl console`, `virtctl vnc` and `virtctl ssh` reach the VM through the API server.

## Terms used in this tutorial

- **VM** (`VirtualMachine`): the persistent definition of a virtual machine. It exists whether the VM is running or not.
- **VMI** (`VirtualMachineInstance`): the running instance. It exists only while the VM is powered on.
- **`virtctl`**: the command-line tool this page uses for start, stop, restart, pause, console, VNC and SSH.
- **`runStrategy`**: the `spec.runStrategy` field of a VM, which determines how OpenShift manages its power state.
- **virt-launcher pod**: the pod that OpenShift creates when a VM starts. The pod is scheduled to a node, and the VM boots inside it.
- **DataVolume**: a disk resource that a VM can own. A `dataVolumeTemplate` in the VM creates one.
- **PVC** (PersistentVolumeClaim): the volume claim behind a DataVolume.
- **`ownerReferences`**: the field on a DataVolume that links it to the VM that owns it.
- **GitOps**: managing VMs from manifests kept in source, which a reconciler applies.
- **ACPI shutdown**: the graceful shutdown request that KubeVirt sends to the guest before it force-stops the VM.

## VM and VMI

The VM and the VMI are two Kubernetes resources, and the lifecycle commands act on one or the other.

- The VM is the persistent definition. Roughly equivalent to the `.vmx` file and the VM entry in the vCenter inventory (an approximate mapping for orientation, not an IBM statement).
- The VMI is the running instance. When you start a VM, a VMI is created. When you stop it, the VMI is deleted. Roughly equivalent to the running VM process on an ESXi host (an approximate mapping for orientation, not an IBM statement).

In vCenter the UI shows one object. In OpenShift the two-resource model is explicit.

List the VMs and the VMIs:

```bash
# View all VMs (persistent definitions, includes stopped VMs)
oc get vm

# View all running VM instances
oc get vmi
```

## Run strategy

Every VM has a `spec.runStrategy` that determines how OpenShift manages its power state. It replaces a simple on/off model.

The field takes five values (`oc explain vm.spec.runStrategy` lists them).

| runStrategy | Behaviour | Roughly equivalent in vSphere |
|---|---|---|
| `Always` | The VM is started automatically, and a new VMI is created if the original stops for any reason. **This is not node-failure HA on ROVS**: Red Hat's node-loss rescheduling depends on a machine health check, and ROVS serves no Machine API, so a failed node's VMs stay down until the `Node` object is deleted. See [50](50-vm-high-availability.md). | Autostart plus HA restart |
| `RerunOnFailure` | The VM is started automatically and restarted on failure, but not restarted after a clean shutdown. | HA restart only |
| `Once` | The VM is started once and **never** restarted, whether it completes successfully or fails. | No equivalent. The closest is a one-shot task VM |
| `Manual` | The VM only starts or stops when you explicitly tell it to. | No autostart, no HA restart |
| `Halted` | The VM is always stopped. Any running VMI is terminated. | Powered off in inventory |

Table: The five runStrategy values (the vSphere column is an approximate mapping for orientation, not an IBM statement)

`Once` reads like a mild version of `Always` and is not: it gives no restart of any kind, including after a node failure.

You set `runStrategy` in the VM spec:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: my-vm
spec:
  runStrategy: Always
  template:
    # ...
```

!!! danger "`virtctl stop` and `virtctl start` rewrite `runStrategy` in the spec"
    They are not power buttons layered on top of a declarative setting. They edit the setting.

    The stop side, from the timed sequence in [Measured timings](#measured-timings), with the VM applied with `runStrategy: Always`:

    ```
    $ oc get vm scratch-ch40-44-vm -n scratch-ch40-44 -o custom-columns=RUNSTRATEGY:.spec.runStrategy,STATUS:.status.printableStatus
    RUNSTRATEGY   STATUS
    Always        Running

    $ virtctl stop scratch-ch40-44-vm -n scratch-ch40-44
    VM scratch-ch40-44-vm was scheduled to stop

    $ oc get vm scratch-ch40-44-vm -n scratch-ch40-44 -o custom-columns=RUNSTRATEGY:.spec.runStrategy,STATUS:.status.printableStatus
    RUNSTRATEGY   STATUS
    Halted        Stopped          # <- the spec was changed, not just the power state
    ```

    The reverse, on a minimal VM applied with `runStrategy: Halted`:

    ```
    $ oc get vm scratch-ch40-rs-check -n scratch-ch40-rs-check -o custom-columns=RUNSTRATEGY:.spec.runStrategy,STATUS:.status.printableStatus
    RUNSTRATEGY   STATUS
    Halted        Provisioning

    $ virtctl start scratch-ch40-rs-check -n scratch-ch40-rs-check
    VM scratch-ch40-rs-check was scheduled to start

    $ oc get vm scratch-ch40-rs-check -n scratch-ch40-rs-check -o custom-columns=RUNSTRATEGY:.spec.runStrategy,STATUS:.status.printableStatus
    RUNSTRATEGY   STATUS
    Always        Starting          # <- and changed back, checked seconds after the command, before it reached Running
    ```

    <!-- ev: runstrategy-rewrite -->

    Two consequences follow. A stopped VM stays stopped: `Always` no longer applies, because it is no longer what the object says. That is the expected result of a power-off, but it is not obvious from the command name. The live object also no longer matches the manifest you applied, so if these VMs are managed by GitOps, a `virtctl stop` is drift that your reconciler will fight or silently undo.

## Starting a VM

Start a VM with `virtctl`, or set `runStrategy` to `Always`:

```bash
# Start a VM using virtctl
virtctl start my-vm

# Alternatively, patch the runStrategy to Always
oc patch vm my-vm --type merge -p '{"spec":{"runStrategy":"Always"}}'
```

When you start a VM, OpenShift creates a VMI and a `virt-launcher` pod. The pod is scheduled to a node, and the VM boots inside it.

Confirm the VMI is running and see the pod:

```bash
# Confirm the VMI is running
oc get vmi my-vm

# See the virt-launcher pod
oc get pods -l vm.kubevirt.io/name=my-vm
```

!!! warning "`kubevirt.io/vm` is not a label KubeVirt sets, so it silently matches nothing"
    `oc get pods -l kubevirt.io/vm=my-vm` is a common form and it is wrong. It returns `No resources found` against a healthy running VM, which reads as "the VM has no pod" and sends you looking for a fault that is not there.

    The labels on a virt-launcher pod:

    ```
    $ oc get pods -n scratch-ch40-44 --show-labels
    NAME                                     READY   STATUS    RESTARTS   AGE   LABELS
    virt-launcher-scratch-ch40-44-vm-2n6fx   2/2     Running   0          19s   kubevirt.io/created-by=00000023-0000-4000-8000-000000000023,kubevirt.io/nodeName=kube-...-rovspoo-00000167,kubevirt.io=virt-launcher,vm.kubevirt.io/name=scratch-ch40-44-vm,vmi.kubevirt.io/id=scratch-ch40-44-vm

    $ oc get pods -n scratch-ch40-44 -l kubevirt.io/vm=scratch-ch40-44-vm
    No resources found in scratch-ch40-44 namespace.

    $ oc get pods -n scratch-ch40-44 -l vm.kubevirt.io/name=scratch-ch40-44-vm
    NAME                                     READY   STATUS    RESTARTS   AGE
    virt-launcher-scratch-ch40-44-vm-2n6fx   2/2     Running   0          20s
    ```

    <!-- ev: label-selector -->

    Use `vm.kubevirt.io/name`. It is the only one of these labels that is guaranteed present.

    This capture shows no `kubevirt.io/domain` label at all. This VM's template set none, so there was nothing for KubeVirt to copy onto the pod. `kubevirt.io/domain` is optional and VM-defined, not controller-guaranteed. Do not select on it.

    PVCs are worse. A disk created from a `dataVolumeTemplate` carries CDI's labels and no VM-name label at all, so no selector finds it. Read the claim names out of the VM object instead:

    ```bash
    oc get vm my-vm -o jsonpath=\
    '{range .spec.template.spec.volumes[*]}{.dataVolume.name}{.persistentVolumeClaim.claimName}{"\n"}{end}'
    ```

    That returned:

    ```
    $ oc get vm scratch-ch40-44-vm -n scratch-ch40-44 -o jsonpath=\
        '{range .spec.template.spec.volumes[*]}{.dataVolume.name}{.persistentVolumeClaim.claimName}{"\n"}{end}'
    scratch-ch40-44-vm
    ```

## Stopping a VM

Stop a VM with `virtctl stop`:

```bash
# Graceful stop (sends ACPI shutdown, then force-stops after timeout)
virtctl stop my-vm
```

Stopping a VM deletes the VMI and its virt-launcher pod. The VM resource remains in the inventory with its configuration intact.

KubeVirt first attempts a graceful ACPI shutdown. If the guest does not respond within the grace period, the VM is force-stopped.

Roughly equivalent to **Shut Down Guest OS** or **Power Off** in vCenter (an approximate mapping for orientation, not an IBM statement).

## Restarting a VM

Restart a VM with `virtctl restart`:

```bash
# Restart (stop + start)
virtctl restart my-vm
```

This deletes the existing VMI and creates a new one. The VM goes through a full reboot cycle.

Roughly equivalent to **Reset** in vCenter (an approximate mapping for orientation, not an IBM statement).

## Pausing and unpausing a VM

Pause and unpause a VM with `virtctl`:

```bash
# Pause the VM (freezes the vCPUs, memory is retained)
virtctl pause vm my-vm

# Unpause the VM
virtctl unpause vm my-vm
```

Pausing freezes the VM's virtual CPUs. The VMI still exists, the virt-launcher pod is still running, and memory is retained. The VM stops executing instructions.

This capture is from the timed sequence in [Measured timings](#measured-timings). Unlike `stop`, pausing leaves both the VMI and the pod in place, and adds a `Paused` condition:

```
$ virtctl pause vm scratch-ch40-44-vm -n scratch-ch40-44
VMI scratch-ch40-44-vm was scheduled to pause

$ oc get vmi scratch-ch40-44-vm -n scratch-ch40-44 \
    -o custom-columns=PHASE:.status.phase,PAUSED:'.status.conditions[?(@.type=="Paused")].status'
PHASE     PAUSED
Running   True

$ oc get pods -n scratch-ch40-44 -l vm.kubevirt.io/name=scratch-ch40-44-vm
NAME                                      READY   STATUS    RESTARTS   AGE
virt-launcher-scratch-ch40-44-vm-kbnhb    2/2     Running   0          12s

$ virtctl unpause vm scratch-ch40-44-vm -n scratch-ch40-44
VMI scratch-ch40-44-vm was scheduled to unpause
```

The phase stays `Running` throughout. A paused VM does not show as stopped, so `oc get vmi` alone does not tell you it is paused. Check the `Paused` condition.

Pausing does not free the CPU the VM has reserved. It stops the guest consuming CPU, but the virt-launcher pod keeps its `requests`, so the scheduler still counts that capacity as taken and nothing else can be placed in it. Pause frees utilisation, not allocation. If you need the capacity back for other workloads, stop the VM. See [44 -- Set CPU, memory, quotas and placement for ROVS VMs](44-resource-management.md#qos-classes).

Roughly equivalent to **Suspend** in vCenter, except that the state stays in memory rather than being written to disk (an approximate mapping for orientation, not an IBM statement).

## Deleting a VM

Delete the VM resource:

```bash
# Delete the VirtualMachine resource
oc delete vm my-vm
```

Deleting a VM removes the VM resource. If the VM is running, the VMI and virt-launcher pod are also terminated. If the VM's DataVolumes and PVCs are owned by the VM (the default when created through the console or templates), they are garbage-collected too. Deleting a VM therefore also deletes its disks, unless you deliberately created the DataVolume separately. KubeVirt's user guide says the same: when the VM is deleted, "the storage provisioned by the DataVolume will automatically be deleted as well" ([KubeVirt: Disks and volumes](https://kubevirt.io/user-guide/storage/disks_and_volumes/)). The owner reference shown in this section has `controller: true` on the VM.
<!-- ev: kubevirt-dv-deleted-with-vm -->

The owner reference on a `dataVolumeTemplate` disk is shown next. The `dataVolumeTemplates` entry here is named the same as the VM itself, following the pattern in [30 -- Create your first VM on ROVS with the console and oc](30-your-first-vm.md). Check your own VM's `dataVolumeTemplates` name rather than assuming a name.

```
$ oc get dv scratch-ch40-44-vm -n scratch-ch40-44 -o jsonpath='{.metadata.ownerReferences}' | jq .
[
  {
    "apiVersion": "kubevirt.io/v1",
    "blockOwnerDeletion": true,
    "controller": true,
    "kind": "VirtualMachine",
    "name": "scratch-ch40-44-vm",
    "uid": "00000024-0000-4000-8000-000000000024"
  }
]
```

`controller: true` and `blockOwnerDeletion: true` are what make the disk disappear with the VM.

In vCenter, "Delete from Disk" removes the VM and its VMDK files. Deleting a VM in OpenShift behaves the same way by default. This comparison is an approximate mapping for orientation, not an IBM statement.

## Console access

The serial console, the VNC console and SSH are the three ways in.

### Serial console

Attach to the VM's serial port:

```bash
# Open a serial console (text-based, like SSH to a terminal)
virtctl console my-vm
```

It works for any VM with a serial console enabled (Linux VMs typically have this by default). Press `Ctrl+]` to disconnect.

### VNC console

Open a VNC viewer connected to the VM's display:

```bash
# Open a graphical VNC console
virtctl vnc my-vm
```

This is useful for Windows VMs or when you need to interact with a graphical boot sequence. It requires a VNC client on your workstation that `virtctl` knows how to start. On a Mac without one, the command stops with `no supported VNC app found for darwin`. Run it with `--proxy-only` instead; it prints a local port, and any VNC client can connect to `127.0.0.1` on that port:

```bash
virtctl vnc my-vm --proxy-only --port 5901
```
<!-- ev: console-vnc-ssh-run -->

The OpenShift web console also provides a built-in VNC console under **Virtualization > VirtualMachines > [your VM] > Console**.

### SSH access

Connect through the API server:

```bash
# SSH into the VM via the Kubernetes API server (no Service required)
virtctl -n my-project ssh user@vm/my-vm

# With an explicit key
virtctl -n my-project ssh user@vm/my-vm -i ~/.ssh/id_rsa

# Username as a flag instead of user@
virtctl -n my-project ssh -l user vm/my-vm
```

`virtctl ssh` tunnels through the API server, so the VM does not need a Service or exposed port. All three forms logged in to a CentOS Stream 9 VM. If your SSH agent holds several keys, add `-t "-o IdentitiesOnly=yes"`, or the guest can close the connection with `Too many authentication failures` before the right key is offered. The VM must have an SSH server running and the user account must exist (typically configured through cloud-init).

!!! warning "The `vm/` prefix is mandatory on 4.21"
    The bare `user@vmname` form fails. OpenShift Virtualization 4.21 documents `virtctl -n <namespace> ssh <username>@vm/<vm_name> -i <ssh_key>` and states: "You must specify the resource type (`vmi/` or `vm/`) before the VM name."

    The bare form is a hard error on 4.21. Adding `--username` or `-l` does not remove the requirement.

    The bare form returns this error. The check needs no running VM. The `target must contain type and name separated by '/'` error is `virtctl` parsing its own argument client-side, before it contacts the cluster, so a deliberately nonexistent VM name shows the same failure:

    ```
    $ virtctl ssh -n default fedora@no-such-vm
    target must contain type and name separated by '/'
    ```

    <!-- ev: ssh-vm-prefix -->

    The `vm/` form parses correctly and reaches the API. It fails for a different reason, because `no-such-vm` does not exist. That shows the prefix is the only thing separating the two outcomes:

    ```
    $ virtctl ssh -n default fedora@vm/no-such-vm
    virtualmachine.kubevirt.io "no-such-vm" not found
    ```

    Against a real VM with no SSH key installed, the `vm/` prefix behaves the same way. It fails at authentication instead of at "not found":

    ```
    $ virtctl ssh -n scratch-w2c-mig fedora@vm/scratch-w2c-vm-virt
    Warning: Permanently added 'vm.scratch-w2c-vm-virt.scratch-w2c-mig' (ED25519) to the list of known hosts.
    Received disconnect from UNKNOWN port 65535:2: Too many authentication failures
    ```

    Source: [Virtualization 4.21 -- using the virtctl ssh command](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/managing-vms#virt-using-virtctl-ssh).

### Match virtctl to the cluster

`virtctl` warns when the client and the KubeVirt server differ. The warning is printed around the real output rather than before it, so it is easy to miss.

```
You are using a client virtctl version that is different from the KubeVirt version running in the cluster
Client Version: 1.9.0
Server Version: v1.7.4
```

Everything in this tutorial worked across that skew. `virtctl version` prints both versions.

## Measured timings

These are wall-clock times from issuing the `virtctl` or `oc` command to the cluster reporting the target state. They were measured on a ROVS cluster against a VM with 1 vCPU, a 2Gi guest, RHEL 9, no guest agent installed and `runStrategy: Always`.

<!-- ev: lifecycle-run -->

A poll loop recorded `$EPOCHREALTIME` (the bash built-in microsecond clock) immediately after issuing each `virtctl` or `oc` command. It then polled the target condition every 0.5 s and recorded `$EPOCHREALTIME` again at the first successful poll. Each figure is that difference. It is the time until the condition was observable, so it includes the 0 to 0.5 s polling granularity on top of the time the cluster took. Read every figure as plus or minus roughly half a second on that account, separate from the run-to-run variance discussed after the table.

| Operation | Time to target state | What was polled |
|---|---|---|
| Stop | ~4.0 s to VM `status.printableStatus=Stopped` and VMI gone | `oc get vm`, `oc get vmi` |
| Start | ~7.1 s to `VMI phase=Running`, ~0.3 s further to the `Ready` condition | `oc get vmi` phase and `Ready` condition |
| Restart | ~40.0 s to new VMI `phase=Running` (new UID confirmed), ~0.4 s further to `Ready` | New VMI UID present, phase and `Ready` condition |
| Pause | ~0.3 s to `Paused` condition True | `Paused` condition on the VMI |
| Unpause | ~0.3 s to `Paused` condition cleared | `Paused` condition on the VMI |
| Delete (VM and owned DataVolume/PVC) | ~26.6 s to VM object gone, ~0.8 s further to DV/PVC gone | `oc get vm`, `oc get dv`, `oc get pvc` |

Table: Time to target state for each lifecycle operation, one run

Read the figures as an order of magnitude, not a guarantee.

Restart took roughly six times longer than start on this run (~40 s against ~7 s). A restart is stop-then-start of the same VM. It tears down a running VMI first and only then repeats the create path that start uses.

Delete took about 27 s. The VM object going away dominated that time, not the DataVolume and PVC cleanup that follows it (~0.8 s).

The relative shape (restart slower than start, delete slower than the other operations) is the result. The exact seconds come from one run.

This VM had no guest agent and nothing running inside it to wait on, so these numbers are close to the platform's own overhead: the launcher pod scheduling, the API round-trips and volume attach and detach. They do not include guest boot time. A real guest with cloud-init, a full boot sequence, or an ACPI shutdown the guest has to act on adds its own time on top, and Windows guests in particular boot far slower than this RHEL 9 test VM.

A stop took single-digit seconds, not minutes. A restart took longer than a plain start.

## VMware comparison summary

Roughly equivalent operations, as an approximate mapping for orientation, not an IBM statement:

| VMware operation | ROVS equivalent |
|---|---|
| Power On | `virtctl start my-vm` |
| Shut Down Guest OS / Power Off | `virtctl stop my-vm` |
| Suspend | `virtctl pause vm my-vm` |
| Resume | `virtctl unpause vm my-vm` |
| Reset | `virtctl restart my-vm` |
| Open Console | `virtctl vnc my-vm` or `virtctl console my-vm` |
| Delete from Disk | `oc delete vm my-vm` |
| vCenter inventory entry | VM resource (persistent, survives power cycles) |
| Running VM on ESXi | VMI (exists only while running) |
| Autostart / HA restart policy | `runStrategy: Always` or `RerunOnFailure` |
| VM powered off in inventory | `runStrategy: Halted` |

Table: Approximate mapping from VMware operations to ROVS commands

## Next steps

- [41 -- Live migrate a running VM between ROVS worker nodes](41-live-migration.md): move a running VM between nodes without stopping it.
- [42 -- Monitor ROVS virtual machines with OpenShift monitoring](42-monitoring-vms.md): watch VM health and resource use.

## Where these come from

- KubeVirt, [Disks and volumes](https://kubevirt.io/user-guide/storage/disks_and_volumes/): the DataVolume of a `dataVolumeTemplates` entry is deleted with the VM.
- Red Hat, [Virtualization 4.21 -- using the virtctl ssh command](https://docs.redhat.com/en/documentation/openshift_container_platform/4.21/html/virtualization/managing-vms#virt-using-virtctl-ssh): the `vm/` or `vmi/` prefix requirement for `virtctl ssh`.
