# Prepare a RackWare Pilot Light recovery on ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-27 rmm=7.7.4.19 note="All three parts run by this series' RackWare proof of concept with the source, the RMM and the target on the one cluster rovs-test-cluster. Part 2 (Pilot Light: failover, card move, record correction) run 20 September 2026. Part 1 (failover onto a machine built in advance, and failback) and Part 3 (retention, file restore, writing an older version onto a machine) run 21 September 2026. NOT run: failback from the machine RackWare created on one cluster (Part 2; it was run once on the DR cluster, 8 October 2026); the automation after the stage 2 hook (Part 2); retention by time window, what happens when the version count is exceeded, and file restore onto Windows (Part 3)." -->
<!-- style: v1 -->

Prepare a ROVS cluster for a RackWare Pilot Light recovery: check the RMM, give RackWare a cluster account and a policy, and ready the failover group.

By the end of this page the RMM is checked, RackWare has an account in the cluster and a DR policy, and the failover group is ready for the failover on [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md). The run behind this page used a RHEL 9.8 source and OpenShift 4.21.27.
<!-- ev: pilot-light-prepare-runs -->

![Diagram: the four phases of a Pilot Light failover onto a localnet, from RackWare creating the machine on the pod network to RackWare correcting its record.](images/95/pilot-light-phases.drawio.svg)

[Download the diagram](images/95/pilot-light-phases.drawio.svg) to edit it in draw.io.

The diagram, also on page 95, shows the four phases of the recovery from left to right. In phase 1, RackWare creates the machine in the namespace `rackware-spike-dr` and writes the disk, and the machine is on the pod network. In phase 2, IBM Cloud reserves the address `192.168.200.30` and its MAC address is read. In phase 3, OpenShift moves the machine onto the localnet `cudn-rackware-spike` and restarts it. In phase 4, RackWare's record is corrected to the new address.

## Terms used in this tutorial

- **RMM**: the RackWare machine that the `rw` commands run on, through the `r` function in the Values block.
- **Pilot Light**: no target exists before the disaster, and RackWare creates it during the failover.
- **Hot or Warm**: a target built before the disaster and kept up to date. See [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md).
- **Source**: the machine RackWare protects. Here it is a Linux machine, `rackware-src`.
- **Image**: the RackWare copy of the source that a failover recovers from.
- **DR policy and failover group**: the two RackWare objects this page creates or checks. The policy holds the schedule. The group names the source and its image.
- **Pod network**: the cluster's own network. Nothing outside the cluster can reach it.
- **Localnet**: the kind of OpenShift network that gives a machine an address on a VPC subnet. [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md) moves the machine onto one.
- **DR namespace**: the OpenShift namespace in which RackWare creates the machine (`rackware-spike-dr` here).

!!! warning "This works only with the RMM inside the cluster that holds the recovered machine"
    Here the RMM, the source and the recovered machine were all on one cluster. **With the RMM on another cluster, or on a VPC server beside the DR cluster, RackWare cannot reach the machine it creates.** The failover fails after 25 minutes with `Failed to find reachable IP addresses for new VM.` [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#pilot-light-needs-an-rmm-inside-the-dr-cluster) has that run, and what it means for placing RMMs and licences.

    **It also needs workarounds**: a one-line change to RackWare's own code on the RMM, and the four phases described in "Why it takes four phases". **A target built in advance needs neither.** Use [68 -- Recover a VM onto a RackWare target built in advance](68-rackware-dr-recovery-on-one-cluster.md) whenever you can.

## Why it takes four phases

RackWare always attached the machine it created to the cluster's **pod network**, whatever network it was told to use. The pod network is the cluster's own network, and nothing outside the cluster can reach it. No setting avoided this.

**RackWare has not confirmed this as a defect.** It was seen on RMM 7.7.4.19 only; no later release was tried.

This recovery uses that behaviour. The RMM reaches the new machine over the pod network to write its disk. You then move the machine onto its real network.

Table: The four phases, and the page and steps that cover each.

| Phase | What happens | Where | Page and steps |
|---|---|---|---|
| 1 | Create the machine and write the disk | RackWare | This page, Steps 1 to 6; then [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md), Step 1 |
| 2 | Reserve a VPC address and read its MAC | IBM Cloud | 95, Steps 2 and 3 |
| 3 | Move the machine onto the localnet and restart it | OpenShift | 95, Steps 4 to 7 |
| 4 | Correct the address in RackWare's records | RackWare | 95, Step 8 |

If you skip phase 3, the machine runs with the right data and nobody can reach it. If you skip phase 4, failback looks for an address that no longer exists.

## Before you start

- **An RMM inside the DR cluster, with a pod-network card**, and routes for the cluster's own pod and service ranges on that card. Step 2 checks them.
- A Linux source discovered in RackWare, a cloud user for the cluster, a DR policy with a schedule, and a failover group. The next section has the commands that were run.
- The one-line change to RackWare's code on the RMM. Step 3 checks it.
- A localnet network in the DR namespace (`cudn-rackware-spike`) on VLAN 200, and its VPC subnet and security group.
- The guest uses DHCP on its card, and cloud-init has not pinned the MAC.

## Values

These are the values this page uses. The Values block of 95 adds the ones for the move.

```sh
RMM=192.168.200.10         RMM_VM=rackware-rmm      RMM_NS=rackware-spike
SRC=rackware-src           SRC_IP=192.168.200.20
IMG=rackware-src-IMG
POLICY=spike-dr            SCHED=s1
GROUP=spike-fg
NS=rackware-spike-dr                        # where RackWare creates the machine
KEY=~/.ssh/rackware_key
r() { ssh -i $KEY root@$RMM "$@"; }         # run on the RMM
```

## Give RackWare an account in the cluster, and a policy

Do this once. These are the commands from the first run.

Discover the source. **Both `--os` and `--type` are required**:

```sh
r "rw host discover $SRC_IP -n $SRC --os linux --type source"
```

**Expect** `Discovered rackware-src successfully`.

RackWare must create objects in the DR namespace. Do not give it your own login. RackWare's own help warns that tokens expire, so make a service account with a token that does not. Everything that writes is limited to the DR namespace. The cluster-wide part only reads:

```sh
oc apply -f - <<'EOF'
apiVersion: v1
kind: ServiceAccount
metadata:
  name: rackware
  namespace: rackware-spike-dr
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: rackware-admin
  namespace: rackware-spike-dr
subjects:
- kind: ServiceAccount
  name: rackware
  namespace: rackware-spike-dr
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: admin
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: rackware-inventory
rules:
- apiGroups: [""]
  resources: ["namespaces"]
  verbs: ["get", "list"]
- apiGroups: ["project.openshift.io"]
  resources: ["projects"]
  verbs: ["get", "list"]
- apiGroups: ["storage.k8s.io"]
  resources: ["storageclasses"]
  verbs: ["get", "list"]
- apiGroups: ["k8s.cni.cncf.io"]
  resources: ["network-attachment-definitions"]
  verbs: ["get", "list"]
- apiGroups: ["kubevirt.io"]
  resources: ["virtualmachines", "virtualmachineinstances"]
  verbs: ["get", "list"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: rackware-inventory
subjects:
- kind: ServiceAccount
  name: rackware
  namespace: rackware-spike-dr
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: rackware-inventory
---
apiVersion: v1
kind: Secret
metadata:
  name: rackware-token
  namespace: rackware-spike-dr
  annotations:
    kubernetes.io/service-account.name: rackware
type: kubernetes.io/service-account-token
EOF

oc auth can-i create virtualmachines.kubevirt.io -n rackware-spike-dr \
    --as=system:serviceaccount:rackware-spike-dr:rackware
oc auth can-i create datavolumes.cdi.kubevirt.io -n rackware-spike-dr \
    --as=system:serviceaccount:rackware-spike-dr:rackware
```

Both checks must say `yes`.

Use the cluster's **private** API address. It keeps the traffic inside IBM Cloud. Find it:

```sh
ibmcloud oc cluster get --cluster <your-cluster> | grep -i "service endpoint"
```

Copy the token to the RMM in a file, so that it never appears on screen, then register the account:

```sh
oc get secret rackware-token -n rackware-spike-dr -o jsonpath='{.data.token}' \
  | base64 -d > /tmp/sa-token
scp -i $KEY /tmp/sa-token root@$RMM:/root/.sa-token
rm -f /tmp/sa-token

ssh -i $KEY root@$RMM '
  chmod 600 /root/.sa-token
  TOK=$(cat /root/.sa-token)
  rw clouduser add rackware-ocp -p openshift \
     --apiurl https://<the cluster private service endpoint> \
     --certificate NONE --token "$TOK"
'
r "rw clouduser show rackware-ocp"
```

**Expect** `Status: Ready`. **`rw clouduser show` prints the whole token in clear text.** Do not share its output without removing the token.

Create the DR policy:

```sh
r "rw drpolicy create $POLICY -t flex
   rw drpolicy apply $POLICY --source-host $SRC
   rw drpolicy add-schedule $POLICY --sched-name $SCHED --daily '23:00'
   rw drpolicy show $POLICY"
```

**Expect** `Status: Active`, a schedule named `s1`, and `rackware-src` under Policy Hosts. Step 5 sets how the machine is created, and Step 6 creates the failover group.

## Check the RMM and prepare the failover group

### Step 1: Check the RMM is licensed and running

```sh
r "rwadm status; rw rmm show | sed -n '/License Data/,\$p'"
```

**Expect** `running: rmm`, `Functional Type : Disaster Recovery` and `Validity : Valid`.

### Step 2: Check the RMM's pod-network card and its routes

```sh
oc get vmi $RMM_VM -n $RMM_NS \
  -o jsonpath='{range .status.interfaces[*]}{.name}={.linkState} {end}{"\n"}'
r "ip route get 172.17.0.1"
```

**Expect** `default=up net-0=up`, and the route to leave by `eth0`.

**Without the pod-network card the recovery hangs for 25 to 30 minutes and leaves a half-built machine behind.** This was seen on the cluster used.

If the route leaves by `eth1`, the RMM is missing its routes for the cluster's own ranges. DHCP on the second card installs a default route with a better metric, and cluster traffic goes the wrong way. Read the ranges from the cluster rather than copying them:

```sh
oc get network.config cluster \
  -o jsonpath='{.spec.clusterNetwork[0].cidr} {.spec.serviceNetwork[0]}'
```

On the cluster used, the RMM needed:
<!-- ev: rmm-routes -->

```
172.17.0.0/17 via 10.0.2.1 dev eth0     # pod range
172.21.0.0/16 via 10.0.2.1 dev eth0     # service range
```

**Set them on the NetworkManager connection profile**, not in `/etc/sysconfig/network-scripts/route-eth0`. A file there is ignored when NetworkManager owns the device, and the routes go away the first time the card is cycled. The exact `nmcli` command that was used was not recorded.

### Step 3: Check the code change and the rescue image

RackWare uploads a rescue image into the cluster to boot the empty machine. **On the cluster used, the upload failed its certificate check**: the authority list that the cluster publishes did not sign the certificate that its upload proxy presented. The workaround is one line in RackWare's code on the RMM, at `/opt/rackware/utils/provisioning/openshift/openshift_utils/api.py`, line 287:
<!-- ev: rescue-upload-certificate -->

```diff
-                    verify=certfile.name
+                    verify=True
```

This makes the upload check the cluster's certificate against the RMM's own authority store. **Certificate checking stays on.** It is a workaround on one copy of the product, not a fix, and **an RMM upgrade removes it.** Check it before every recovery:

```sh
r "sed -n '287p' /opt/rackware/utils/provisioning/openshift/openshift_utils/api.py"
r "ls -lh /opt/iso/"
```

**Expect** `verify=True`, and `systemrescue-7.01-amd64.iso`.

If line 287 says `verify=certfile.name`, the RMM was upgraded and the change was lost. Apply it again, or the recovery fails at the rescue-image upload. A backup of the original file is at `api.py.orig` on the RMM.

### Step 4: Check the DR namespace is empty

```sh
oc get vm,vmi,dv,pvc -n $NS
```

**Expect** `No resources found`. If anything is left from an earlier attempt, clear it as in "Clean up" in [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md).

### Step 5: Check the source is protected, and set how the machine is created

```sh
r "rw host show $SRC | head -8; rw image show"
```

**Expect** `DR Enabled : True` and an image in state `CAPTURED`. If it says `SYNCING`, wait. If there is no image, run a copy first:

```sh
r "rw drpolicy sync $POLICY --stage1 --schedule $SCHED"
```

Read the creation settings. **`-j` goes before the command.** Plain `rw host show` does not print them.

```sh
r "rw -j host show $SRC" \
  | python3 -c "import sys,json;print(json.dumps(json.load(sys.stdin)[0]['payload']['flex_info']['ap_spec'],indent=2))"
```

**Expect** `"ap_type": "AP_DP"` (dynamic provisioning), a `cloud_user`, a `project`, and the storage class in the field named `disk_speed`. The field name is borrowed from other clouds; the value is correct.

If they are not set:

```sh
r "rw host modify $SRC --target-ap-type dyn --target-clouduser rackware-ocp
   rw host config-ap $SRC \
     --project $NS \
     --storage-class ocs-storagecluster-ceph-rbd-virtualization \
     --ap-cores 2 --ap-memory 4 \
     --provision-disk-type paravirtualized \
     --vnic-attachment-type virtio"
```

**Do not set `--network-attachment-definition`.** RackWare accepts it, stores it, checks it against the cluster, and then does not use it. Phase 3 does the network.

### Step 6: Record the namespace as empty, and prepare the failover group

This file is your evidence that the machine did not exist before the failover:

```sh
{ echo "=== BEFORE, $(date -u +%Y-%m-%dT%H:%M:%SZ) ==="
  oc get vm,vmi,pvc,dv -n $NS; } | tee before-failover.txt
r "rw failover-group show $GROUP"
```

**Expect** `Status: Idle`, `$SRC` as `ORIGIN`, an `IMAGE`, and an **empty `TARGET`**. If a target is listed from an earlier run, clear it first (see "Clean up" in [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md)).

If the group does not exist:

```sh
r "rw failover-group add $GROUP
   rw failover-group add-host $GROUP --origin $SRC --image $IMG"
```

## Where these come from

- RackWare's own help, for the warning that tokens expire (Step "Give RackWare an account in the cluster, and a policy").
<!-- ev: series-level-sources -->
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md#pilot-light-needs-an-rmm-inside-the-dr-cluster), for the run with the RMM outside the DR cluster.

## Next steps

- [95 -- Fail over a RackWare Pilot Light machine onto a localnet](95-rackware-pilot-light-fail-over-and-localnet.md): the failover and the move onto a localnet.
- [96 -- Keep recovery points of a machine with RackWare](96-rackware-recovery-points-and-versions.md): several recovery points of a machine.
- [97 -- Restore files and older versions with RackWare](97-rackware-restore-files-and-older-versions.md): restore files and older versions.
- [58 -- Protect ROVS VMs with RackWare RMM disaster recovery](58-rackware-disaster-recovery.md): what these patterns mean for a DR design, and what they cost.
- [67 -- Build the RackWare RMM network and VPC address on ROVS](67-rackware-dr-building-and-operating-the-rmm.md): the RMM these procedures run on.
