# Secure ROVS VM secrets, network traffic and audit logging
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-09 -->
<!-- ev: page-review-2026-11-03 -->
<!-- style: v1 -->

Pass secrets to a ROVS VM with cloud-init, see which network controls apply to it, and read VM activity from the IBM audit webhook on a managed cluster.

By the end of this page you can build a cloud-init Secret, state which traffic a NetworkPolicy does not see, and read a VM console session in the audit webhook's events.

The values on this page come from the reference cluster described in [56 -- Check what a ROVS virtual machine runs as on the host](56-vm-security.md#the-cluster-used-for-the-measurements).

![Diagram: the API server's audit webhook sends events to an in-cluster collector, which writes to stdout for a logging agent that forwards them to IBM Cloud Logs.](images/115/audit-chain.drawio.svg)

[Download the diagram](images/115/audit-chain.drawio.svg) to edit it in draw.io.

The diagram shows the chain from left to right. The API server in the control plane sends audit events through the webhook. The `--remote-server` URL is dialled from the master, through `127.0.0.1:2040`. The in-cluster collector in the namespace `ibm-kube-audit` receives them: the Deployment `ibmcloud-kube-audit`, the Service `ibmcloud-kube-audit-service`, and a NetworkPolicy that admits only the master's agents. The collector writes to stdout. A logging agent forwards the events to IBM Cloud Logs. The webhook does not post to IBM Cloud Logs directly. The cluster must already be connected to a Cloud Logs instance, or the events stop at the collector.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud, IBM's managed offering of OpenShift Virtualization.
- **UDN / CUDN**: the user defined network objects that VM interfaces attach to. This tutorial refers to localnet and Layer 2 CUDN attachments and to the primary UDN.
- **`MultiNetworkPolicy`**: the resource that can filter a VM's secondary interfaces.
- **RBAC** (role-based access control): the OpenShift mechanism that decides who may act on which objects.
- **IAM**: IBM Cloud Identity and Access Management. OpenShift RBAC sits under it on ROVS.
- **Hosted control plane**: the arrangement on ROVS where the API server runs in IBM's account, not on a node you can see.

## Variables used in this tutorial

```bash
cluster_name="<your-cluster>"
vm_namespace="production"
# The audit webhook targets an in-cluster collector, not a Cloud Logs host -- see the
# "The IBM audit webhook" section. This is the Cloud Logs instance the *logging agent* forwards to.
logs_endpoint="https://<your-logs-instance>.ingress.eu-de.logs.cloud.ibm.com"
```

## Secrets for cloud-init

Credentials injected into a guest at first boot are a common place for VM manifests to leak secrets. Put them in a `Secret` and reference it.

### Generate the user data and watch the quoting

```bash
# Generate the password FIRST, into a variable
vm_password="$(openssl rand -base64 20 | tr -d '=+/')"

# Note the UNquoted heredoc delimiter: EOF, not 'EOF'
cat > cloud-init-userdata.yaml <<EOF
#cloud-config
password: ${vm_password}
chpasswd: { expire: false }
ssh_pwauth: false
ssh_authorized_keys:
  - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5... ops-team@example.com
runcmd:
  - systemctl enable --now firewalld
  - firewall-cmd --set-default-zone=drop
EOF
```

Published tutorials contain this form, including in the section about not hardcoding credentials:

```bash
cat > cloud-init-userdata.yaml <<'EOF'      # <-- quoted delimiter
#cloud-config
password: $(openssl rand -base64 20 | tr -d '=+/')
EOF
```

A **quoted** heredoc delimiter (`<<'EOF'`) suppresses all shell substitution. The guest's password becomes the literal 38-character string `$(openssl rand -base64 20 | tr -d '=+/')`, the same on every VM built from that snippet and published in the tutorial.

Read the file back before you turn it into a Secret:

```bash
grep '^password:' cloud-init-userdata.yaml
# Wrong: password: $(openssl rand -base64 20 | tr -d '=+/')
# Right: password: <the generated password, as plain text>
```

### Create the Secret and reference it

```bash
oc create secret generic vm-cloudinit-prod \
  --from-file=userdata=cloud-init-userdata.yaml \
  -n "$vm_namespace"

rm -f cloud-init-userdata.yaml     # do not leave it on disk

oc get secret vm-cloudinit-prod -n "$vm_namespace"   # confirm, do not print data
```

The key name matters: `userdata` for `secretRef`, `networkdata` for `networkDataSecretRef`.

```yaml
spec:
  template:
    spec:
      domain:
        devices:
          disks:
            - name: rootdisk
              disk:
                bus: virtio
            - name: cloudinitdisk      # the cloud-init volume MUST have a matching disk
              disk:
                bus: virtio
      volumes:
        - name: rootdisk
          dataVolume:
            name: web-server-01-root
        - name: cloudinitdisk
          cloudInitNoCloud:
            secretRef:
              name: vm-cloudinit-prod            # user data
            networkDataSecretRef:
              name: vm-cloudinit-netconfig       # network data, optional
```

`secretRef` is the correct key. `userDataSecretRef` does not exist. Several published corrections claim the YAML key is `userDataSecretRef`, and acting on that advice breaks working manifests. The Go struct field is named `UserDataSecretRef`; the **YAML key is `secretRef`**:

```bash
oc explain virtualmachine.spec.template.spec.volumes.cloudInitNoCloud
```
```
  secretRef             <Object>  UserDataSecretRef references a k8s secret that contains NoCloud userdata.
  networkDataSecretRef  <Object>  NetworkDataSecretRef references a k8s secret that contains NoCloud networkdata.
```

`userDataSecretRef` is silently pruned by the API server, after which the VM is rejected with an error that does not point at the real cause:

```
The request is invalid: spec.template.spec.volumes[1].cloudInitNoCloud:
... must have at least one userdatasource or one networkdatasource set.
```

### There is no `projected` volume type in a VirtualMachine

Published examples combine several secrets with a `projected:` volume. A `VirtualMachine` volume is not a pod volume, and `projected` is not one of its source types:

```
The request is invalid: spec.template.spec.volumes[1]:
... must have exactly one source type set
```

To supply both user data and network data, use the two fields on the same `cloudInitNoCloud` volume, as in "Create the Secret and reference it". To hand a guest an arbitrary file, mount a `Secret` as its own disk instead:

```yaml
volumes:
  - name: credsdisk
    secret:
      secretName: app-credentials
```

```bash
oc explain virtualmachine.spec.template.spec.volumes | grep -E '^\s+\w+\s+<'
# cloudInitConfigDrive, cloudInitNoCloud, configMap, containerDisk, dataVolume,
# downwardAPI, downwardMetrics, emptyDisk, ephemeral, hostDisk, memoryDump,
# persistentVolumeClaim, secret, serviceAccount, sysprep
```

### A cloud-init Secret is a delivery mechanism, not a vault

KubeVirt renders the Secret into an ISO9660 config-drive image and attaches it to the VM as a disk. Anyone who can open a console on that guest, or who has root inside it, can read the user data in plaintext. It is mounted, or reachable at `/dev/sr0`, for the whole life of the VM. It is also readable by anyone with `get secrets` in the namespace.

It suits first-boot bootstrapping: SSH keys, an initial password you force a change on, an agent enrolment token with a short life. It does not suit long-lived application credentials. Deliver those to the running guest through your normal secrets tooling, as you would on a vSphere VM.

Updating the `Secret` does not affect running VMs. The new value is picked up on the next boot, because cloud-init only reads the config drive at start. "Rotated" and "in effect" are therefore different dates.

## Network security

[26 — Network Policies and Security](26-network-policies-and-security.md) and [15 — Security Groups](15-security-groups.md) cover network policy. This section states the boundary.

!!! warning "A `NetworkPolicy` does not see a VM's secondary interfaces"
    A Kubernetes `NetworkPolicy` governs the **primary pod network only**. If a VM's application traffic rides a localnet or Layer 2 CUDN attachment, which is the topology most of this site's chapters build, a `NetworkPolicy` on that namespace does not filter it. The resource that could is `MultiNetworkPolicy`. On the reference cluster it is **off by default**: `useMultiNetworkPolicy` is `false` and the CRD is not served. It worked once turned on, but IBM says turning it on is not officially supported on ROVS ([26](26-network-policies-and-security.md#enabling-it-is-a-cluster-wide-change-and-ibm-says-it-is-not-officially-supported-on-rovs)).

    ```bash
    oc get network.operator cluster -o jsonpath='{.spec.useMultiNetworkPolicy}'   # false
    oc api-resources --api-group=k8s.cni.cncf.io                                  # no multi-networkpolicies
    ```

VPC security groups are not the substitute. IBM states that **traffic between workloads on the same worker node can bypass VPC security controls**, because the switching happens inside OVS on the node and never reaches the VPC fabric where the rules are evaluated. IBM, verbatim: *"Some network switching occurs within OVS on the worker node and never reaches the VPC infrastructure"* and *"Security group rules are applied only to traffic that traverses the VPC network fabric"* ([Designing your network](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-network-design)).
<!-- ev: sg-bypass-source -->

On the reference cluster as delivered, VM-to-VM traffic on a CUDN secondary interface has no enforcement point. Options include a primary UDN per tier with ordinary `NetworkPolicy`, a router pod, or guest firewalls. [26 — Network Policies and Security](26-network-policies-and-security.md) sets out the options and which topology each one covers.

What is served on the cluster for the primary network:

```bash
oc api-resources | grep -E 'networkpolicies|adminnetworkpolicies|egressfirewalls'
```
```
networkpolicies                netpol   networking.k8s.io/v1                 true    NetworkPolicy
adminnetworkpolicies           anp      policy.networking.k8s.io/v1alpha1    false   AdminNetworkPolicy
baselineadminnetworkpolicies   banp     policy.networking.k8s.io/v1alpha1    false   BaselineAdminNetworkPolicy
egressfirewalls                         k8s.ovn.org/v1                       true    EgressFirewall
```

## Audit logging on ROVS

vCenter writes an event log you can forward to syslog, and many VMware shops have a compliance story built on it. The roughly equivalent OpenShift record is the API server audit log: every request, with the user, verb, resource and source IP (an approximate mapping for orientation, not an IBM statement). On ROVS, getting at it works differently from non-managed OpenShift guides.

### Three facts that hold on ROVS

```bash
# 1. Audit logging is OFF
oc get apiserver cluster -o jsonpath='{.spec.audit}'
```
```
{"profile":"None"}
```

```bash
# 2. You cannot turn it on -- the APIServer resource is frozen by admission
oc patch apiserver cluster --type=merge \
  -p '{"spec":{"audit":{"profile":"WriteRequestBodies"}}}' --dry-run=server
```
```
denied request: This resource cannot be created, updated, or deleted.
Please ask your administrator to modify the resource in the HostedCluster object.
```

```bash
# 3. There is no control plane node to read a log file from
oc get nodes -l node-role.kubernetes.io/master
```
```
No resources found
```

ROVS uses a **hosted control plane**: the API server runs in IBM's account, not on a node you can see. Recipes that begin `oc debug node/<control-plane-node> -- chroot /host cat /var/log/kube-apiserver/audit.log`, and `oc adm must-gather -- /usr/bin/gather_audit_logs`, cannot run here. There is no node, no file and no `spec.audit` you may edit.

If a controls document says to enable the `WriteRequestBodies` audit profile and add a custom rule for the `kubevirt.io` API group, that control cannot be satisfied on ROVS. The IBM audit webhook is the supported route.

The custom rule in that widely-copied snippet would not work anywhere: `spec.audit.customRules[].group` names a **user group the requester must belong to**, not an API group. `oc explain apiserver.spec.audit.customRules` says so. `group: kubevirt.io` matches nobody.

## The IBM audit webhook

IBM exposes a per-cluster webhook that forwards the API server's audit events to a remote collector. The webhook was set up on a ROVS cluster and events were confirmed arriving. The shape is not what the flag name suggests: `--remote-server` is **not** your Cloud Logs host.
<!-- ev: audit-webhook-built -->

The chain is:

The diagram at the top of this page shows the chain.

Three things have to be true before any of it works:

- **The logging integration must already exist.** The collector only writes to stdout; something has to ship that. If the cluster is not connected to a Cloud Logs instance, audit events reach the collector and stop there.
- **You run the collector yourself.** It is a Deployment and a ClusterIP Service in a namespace of its own, from an IBM-published image, plus a NetworkPolicy that admits only the master's own agents. IBM publishes the manifest.
- **`--remote-server` is an API-server proxy URL, not a cluster IP.** It is dialled *from the master*, so the `127.0.0.1` in it is the master's loopback, not yours. You cannot test it with `curl` from your laptop, and its unreachability from there is not a fault.

The client certificate and key come out of the **admin** kubeconfig, and the CA from the cluster. Nothing takes effect until the API servers restart, so a master refresh is part of the procedure.

The webhook does not post to IBM Cloud Logs directly. Every `--remote-server` value IBM documents is an in-cluster collector reached through the API server proxy, and the `set` command has no field for an ingest key, only `--ca-cert`, `--client-cert` and `--client-key`.

IBM's path has three parts: *"The Kubernetes audit system in your cluster consists of an audit webhook, a log collection service and web server app, and a logging agent... Finally, the logging agent forwards the logs from the web server app to IBM Cloud Logs."* You deploy the `ibmcloud-kube-audit` collector into an `ibm-kube-audit` namespace, point the webhook at it through the proxy, and let a logging agent forward from there.

Source: [Forwarding cluster audit logs](https://cloud.ibm.com/docs/openshift?topic=openshift-health-audit).
<!-- ev: audit-webhook-source -->

Four constraints apply:

- **One webhook per cluster.** There is no second sink and no fan-out. If more than one team wants the events, fan out at the collector.
- **Two policy levels, `default` and `verbose`, and no custom policy.** You cannot write a rule that raises the level for `kubevirt.io` alone. You take one of IBM's two policies for the whole cluster.
- **It captures API server activity only.** It does not capture anything that happens inside a guest. Guest-level auditing is `auditd`, the Windows Security event log, and a log agent; see [47 — Observability and Logging](47-observability-and-logging.md), which covers getting agent output out of a ROVS VM and the fact that a ROVS VM is not a VPC virtual server instance for IAM purposes.
- **It is not on by default.** Set it up deliberately, and check it after every cluster operation that refreshes the master.

### Commands for the webhook

On an unconfigured cluster:

```bash
ibmcloud ks cluster master audit-webhook get --cluster "$cluster_name"
```

```
FAILED
The cluster does not have an associated audit-webhook configuration. (E0140)
To create an audit-webhook configuration for the cluster, use the
'ibmcloud ks cluster master audit-webhook set' command.
```

The command family and its flags:

```
ibmcloud ks cluster master audit-webhook set --cluster CLUSTER
   [--remote-server SERVER]   URL or IP of the remote logging service
   [--ca-cert CERT]           CA cert used to verify the remote service
   [--client-cert CERT]       Client cert for mutual TLS
   [--client-key KEY]         Corresponding client key
   [--policy POLICY]          default | verbose        (default: "default")

ibmcloud ks cluster master audit-webhook get   --cluster CLUSTER
ibmcloud ks cluster master audit-webhook unset --cluster CLUSTER
```

```bash
ibmcloud ks cluster master audit-webhook set \
  --cluster "$cluster_name" \
  --remote-server "https://127.0.0.1:2040/api/v1/namespaces/ibm-kube-audit/services/http:ibmcloud-kube-audit-service:http/proxy/post" \
  --ca-cert cluster-ca.pem \
  --client-cert kubeconfig-cert.pem \
  --client-key kubeconfig-key.pem \
  --policy verbose

# Applying the configuration requires a master refresh
ibmcloud ks cluster master refresh --cluster "$cluster_name"

ibmcloud ks cluster master audit-webhook get --cluster "$cluster_name"
```

## The webhook captured a VM console session

Console and VNC are served by KubeVirt's *aggregated* API server (`virt-api`), not by the main Kubernetes API server, so the question was whether the cluster's audit webhook sees them. A `virtctl console` session on a live VM, with the webhook set to the `default` policy, produced this in the collector:

```json
{
  "verb": "get",
  "objectRef": {
    "apiGroup": "subresources.kubevirt.io",
    "resource": "virtualmachineinstances",
    "subresource": "console",
    "name": "ch37-src-1",
    "namespace": "ch37-migration"
  },
  "user": { "username": "KubeCert#IBMid-..." },
  "requestURI": ".../virtualmachineinstances/ch37-src-1/console",
  "responseStatus": { "code": 101 }
}
```

The event names the VM, the namespace, the user and the time. Response code `101` is the WebSocket upgrade, which is what a successful console attach looks like, so alert on `101`, not on `200`.

Two things apply before you build a control on this:

- **Grep the fields, not the text.** The resource and the subresource are separate JSON fields. Searching the raw log for the string `virtualmachineinstances/console` returned nothing, because that string only appears in `requestURI`. Match `objectRef.subresource` against `console` and `vnc` (VNC was not captured).
- **The username tells you who; the source IP does not.** Requests arrived with the cluster's ingress address, not the operator's workstation. In this capture, a console opened from a laptop and an unrelated user's API calls carried the *same* `sourceIPs` value. Identify people by `user.username`. A `kubeconfig` from `--admin` shows up as `KubeCert#...` rather than as an IAM identity.
<!-- ev: console-audit -->

IBM does not publish the verb and subresource coverage of the `default` and `verbose` policies, and the policy cannot be customised. The capture in this section covers a console session under `default`.

### Find VM console and VNC access in the events

To find who opened a console on which VM, and when: console, VNC and serial access all go through the `subresources.kubevirt.io` API group, so they are one `requestURI` match away.

Export a window of events from your collector as newline-delimited JSON (in IBM Cloud Logs, a query on the audit source exported as JSONL), then:

```bash
python3 - <<'PY' < audit-events.jsonl
import sys, json

for line in sys.stdin:
    try:
        e = json.loads(line)
    except ValueError:
        continue
    uri = e.get("requestURI", "")
    if any(k in uri for k in ("/console", "/vnc", "/serial", "/portforward")):
        print(json.dumps({
            "time":     e.get("requestReceivedTimestamp"),
            "user":     e.get("user", {}).get("username"),
            "groups":   e.get("user", {}).get("groups"),
            "verb":     e.get("verb"),
            "uri":      uri,
            "sourceIP": e.get("sourceIPs"),
            "response": e.get("responseStatus", {}).get("code"),
        }))
PY
```

A console session produces an event of this shape:

```json
{
  "time": "2026-09-08T14:32:10.123456Z",
  "user": "IAM#ops-engineer@example.com",
  "groups": ["system:authenticated"],
  "verb": "get",
  "uri": "/apis/subresources.kubevirt.io/v1/namespaces/production/virtualmachineinstances/web-server-01/console",
  "sourceIP": ["10.20.30.40"],
  "response": 101
}
```

A console session is a WebSocket, so a successful one carries a `101` protocol-upgrade status rather than a `200`. A `403` is an attempt that RBAC refused, and those are the ones worth alerting on. Confirm the exact shape against your own sink before you write a detection rule on it: the fields in the example are the standard Kubernetes audit event schema, but looking at your sink is the only way to settle which of them IBM's policy populates.

To check the collector directly, open a VM console, then grep the collector for `/console`:

```bash
oc logs -n ibm-kube-audit deploy/ibmcloud-kube-audit --tail=500 | grep -i console
```

If the events are absent, the `VirtualMachineInstance` `Guest OS` and `console` events and the launcher pod logs are the fallback signals. Neither identifies the user.

Roughly equivalent vCenter features (an approximate mapping for orientation, not an IBM statement):

| vCenter | ROVS |
|---|---|
| Events tab, `VmAcquiredTicketEvent` for a console session | API server audit event on `subresources.kubevirt.io/.../console` |
| Syslog forwarding configured per vCenter | One audit webhook per cluster, `ibmcloud ks cluster master audit-webhook set` |
| Log level configurable per component | Two levels, `default` or `verbose`, cluster-wide |
| Events retained in the vCenter database | Retention is the collector's, not the cluster's |
| Guest OS activity: VM Tools + in-guest agent | Identical — `auditd` or the Windows event log, plus an agent |

Table: vCenter audit features and their ROVS counterparts

## Where these come from

- IBM, [Designing your network](https://cloud.ibm.com/docs/virtualization-solutions?topic=virtualization-solutions-virt-sol-openshift-network-design): the statement that traffic between workloads on the same worker node can bypass VPC security controls.
- IBM, [Forwarding cluster audit logs](https://cloud.ibm.com/docs/openshift?topic=openshift-health-audit): the audit webhook, the in-cluster collector and the logging agent.

Every other statement on this page is output from the reference cluster, shown with the command that produced it.

## Next steps

- [116 -- Check ROVS VM disk encryption, images and security controls](116-vm-encryption-and-security-checklist.md)
