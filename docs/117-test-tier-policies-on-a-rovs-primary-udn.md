# Apply and test tier policies on a ROVS primary UDN
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-09 -->
<!-- style: v1 -->

Check which interface a policy governs, prove the tier flows work with no policies, apply four NetworkPolicy objects, and tell refused from dropped.

By the end of this page you have four NetworkPolicy objects in force and a tested matrix of allowed and denied flows between the tiers.

This page continues from [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md). It uses the namespaces, the CUDN, the three VMs and the variables from that page.

![Diagram: web, app and db tiers in three namespaces on one primary Layer 2 network; web to app on 8080 and app to db on 5432 succeed, web to db and db to app are dropped.](images/117/tier-policies.drawio.svg)

[Download the diagram](images/117/tier-policies.drawio.svg) to edit it in draw.io.

The diagram shows three tiers in three namespaces on one primary Layer 2 CUDN, `scratch-3tier-net`: `web-vm`, `app-vm` at `10.200.0.4` in the namespace `scratch-3tier-app`, and `db-vm` at `10.200.0.5`. Four `NetworkPolicy` objects are in force. The database tier's namespace has `default-deny-ingress` and `allow-app-tier-to-db`, which admits namespaces labelled `tier: app` on TCP 5432. The app tier's namespace has `default-deny-ingress` and `allow-web-tier-to-app`, which admits namespaces labelled `tier: web` on TCP 8080. The web tier has no policy. Web to app on 8080 and app to db on 5432 succeeded. Web to db on 5432 and db to app on 8080 timed out, because the policy dropped the packets. On `app-vm`, the interface `ovn-udn1` is primary and has `default: true`, which is the interface a `NetworkPolicy` governs. `eth0`, `172.17.1.153`, is infrastructure-locked.

## Before you begin

- The three-tier application built in [62 -- Build a three-tier app on a ROVS primary Layer 2 UDN](62-end-to-end-three-tier-app.md): its namespaces, the CUDN, the three VMs and the variables.
- A logged-in `oc` session on the cluster, as set up in [07 -- Install the ibmcloud, oc and virtctl CLIs for ROVS](07-installing-cli-tools.md).

## Terms used in this tutorial

- **UDN** (user-defined network): A **primary** UDN replaces the pod network for the namespaces it covers, so an ordinary `NetworkPolicy` governs it.
- **Primary network** and **secondary network**: the primary network is the one a primary UDN replaces the pod network with. A secondary network is an interface on a VM that is not its primary one.
- **OVN** and **OVS**: OVN enforces `NetworkPolicy` as ACLs in OVS on the node.
- **cloud-init**: first-boot configuration of the guest, covered in [36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md).

## Step 6: Confirm which interface a policy governs

Before writing a policy, read off the cluster which of the VM's interfaces OVN considers primary. This one command is the difference between a policy that works and a policy that is decorative.

```bash
oc get pod -n ${ns_app} -l vm.kubevirt.io/name=app-vm \
  -o jsonpath='{.items[0].metadata.annotations.k8s\.ovn\.org/pod-networks}' \
  | jq -r 'to_entries[] | "\(.key) -> role=\(.value.role // "secondary") ips=\(.value.ip_addresses)"'
```

```
default                            -> role=infrastructure-locked ips=["172.17.1.153/24"]
scratch-3tier-app/scratch-3tier-net -> role=primary              ips=["10.200.0.4/16"]
```

The CNI's own view:

```bash
oc get pod -n ${ns_app} -l vm.kubevirt.io/name=app-vm \
  -o jsonpath='{.items[0].metadata.annotations.k8s\.v1\.cni\.cncf\.io/network-status}' \
  | jq -c '.[] | {interface, ips, default}'
```

```json
{"interface":"eth0","ips":["172.17.1.153"],"default":null}
{"interface":"ovn-udn1","ips":["10.200.0.4"],"default":true}
```

**`ovn-udn1` carries `"default": true`. That is the interface a `NetworkPolicy` governs.** The tier addresses live on it, so the policies in Step 8 do real work.

Against a VM whose tier network is a `multus` secondary, the same command shows `role=secondary` with `"default"` absent -- the configuration in which `NetworkPolicy` does nothing. [Step 11](118-find-the-limits-of-tier-isolation-on-rovs.md#step-11-see-the-boundary-you-do-not-get) demonstrates it end to end.

Make this a habit. Any time someone hands you a `NetworkPolicy` and a claim, run this command against the pod it selects. If the traffic in question is not on the interface marked `default: true`, the policy is not what controls it.

## Step 7: Prove the positive case first, with no policies

**Before applying any policy, confirm that the flows you are about to deny currently succeed.** If they do not succeed now, a later failure tells you nothing.

Log into a VM over the serial console (`centos` / the password you set in cloud-init, `Ctrl+]` to exit):
<!-- ev: baseline-no-policies -->

```bash
virtctl console db-vm -n ${ns_db}
```

Confirm the database tier is listening:

```bash
systemctl is-active tier-app.service
ss -ltn | grep 5432
```

```
active
LISTEN 0  5  0.0.0.0:5432  0.0.0.0:*
```

Now, from `app-vm` **and** from `web-vm`, reach it:

```bash
virtctl console app-vm -n ${ns_app}
# then, in the guest:
nc -zv -w 5 10.200.0.5 5432
```

```
Ncat: Connected to 10.200.0.5:5432.
```

```bash
virtctl console web-vm -n ${ns_web}
nc -zv -w 5 10.200.0.5 5432
```

```
Ncat: Connected to 10.200.0.5:5432.
```

Do the same for the app tier's port 8080 from `web-vm` and from `db-vm`, and for the web tier's 8080 from `app-vm` and `db-vm`. In one run, **all six connected.** Every tier is a destination as well as a source here, which is what makes each denial in Step 8 falsifiable.

**This baseline is the whole experiment.** Both flows succeed before the policies. If you only run the test that must fail, you cannot distinguish "the policy denied it" from "the service was never up", "the guest never ran cloud-init", "the address was wrong", or "the VM was still booting". Those four causes produce output that looks like proof of segmentation.

## Step 8: Apply the tier policies and re-test, positive first

Four policies: a default-deny for each protected tier, and one allow rule each.

```bash
cat <<EOF | oc apply -f -
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: default-deny-ingress, namespace: ${ns_db}}
spec:
  podSelector: {}
  policyTypes: [Ingress]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: allow-app-tier-to-db, namespace: ${ns_db}}
spec:
  podSelector: {}
  policyTypes: [Ingress]
  ingress:
  - from:
    - namespaceSelector:
        matchLabels: {tier: app}
    ports:
    - {protocol: TCP, port: 5432}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: default-deny-ingress, namespace: ${ns_app}}
spec:
  podSelector: {}
  policyTypes: [Ingress]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: allow-web-tier-to-app, namespace: ${ns_app}}
spec:
  podSelector: {}
  policyTypes: [Ingress]
  ingress:
  - from:
    - namespaceSelector:
        matchLabels: {tier: web}
    ports:
    - {protocol: TCP, port: 8080}
EOF
```

The policies use `podSelector: {}` rather than `vm.kubevirt.io/name`. Here the tier **is** the namespace, so selecting every workload in it is simpler and harder to get subtly wrong. Selecting `vm.kubevirt.io/name` is not itself the bug in the source walkthrough -- the bug was the interface -- but a per-VM selector silently stops covering a VM you rename or add.

Give OVN a few seconds, then run the matrix. Run the positive cases first, every time.

| From | To | Port | Expected |
|---|---|---|---|
| `app-vm` | `db-vm` | 5432 | must SUCCEED |
| `web-vm` | `app-vm` | 8080 | must SUCCEED |
| `web-vm` | `db-vm` | 5432 | must FAIL |
| `db-vm` | `app-vm` | 8080 | must FAIL |

Table: The four-row test matrix after the policies

The result was:
<!-- ev: matrix-after-policies -->

```
-- app-vm -> db-vm:5432   (MUST SUCCEED) --
Ncat: Connected to 10.200.0.5:5432.

-- web-vm -> app-vm:8080  (MUST SUCCEED) --
Ncat: Connected to 10.200.0.4:8080.

-- web-vm -> db-vm:5432   (MUST FAIL) --
Ncat: TIMEOUT.

-- db-vm  -> app-vm:8080  (MUST FAIL) --
Ncat: TIMEOUT.
```

To confirm the allowed path carries real application traffic and not just an open socket, the next check goes past the TCP handshake:

```bash
# from app-vm
curl -s -m 6 -o /dev/null -w "HTTP=%{http_code}\n" http://10.200.0.5:5432/
```

```
HTTP=200
```

**That is a proven boundary.** The same command, from two different tiers, against a service confirmed to be running, with one succeeding at the application layer and one dropped -- and with a documented baseline in which both succeeded.

### What kind of traffic these boundaries cover

Everything in Steps 7 and 8 is pod-IP and ClusterIP traffic. `NodePort`, `LoadBalancer` and `ExternalIP` Services are a documented exception to **UDN isolation** -- the warning in [Step 4](62-end-to-end-three-tier-app.md#step-4-create-one-cudn-spanning-all-three-namespaces) carries the citations and the measurement. A tier exposed with a `NodePort` becomes reachable from the cluster default network and from other UDNs, by a path the network's isolation does not cover.

The four policies policed that path too. With them in force, the same `NodePort` on the db tier -- which answered `HTTP 403` from outside the network when no policies existed -- timed out from both a default-network pod and a pod on another primary UDN. Traffic arriving through a `NodePort` is source-NATed to the node, so it matches no `namespaceSelector`, and `default-deny-ingress` drops it.
<!-- ev: nodeport-with-policies -->

**The default-deny is what makes the boundary hold, not the network topology.** An architecture described as "these tiers are on separate networks, therefore they are isolated" loses its boundary when someone adds a `NodePort`, with nothing in the API to object.

## Step 9: Tell "refused" from "dropped"

This check separates a denied connection from a dead service.

```
Ncat: Connection refused.   ← something answered: nothing is LISTENING on that port
Ncat: TIMEOUT.              ← nothing answered: a policy DROPPED the packet
```

An OVN ACL deny does not send a TCP reset. It drops. So a denied connection **hangs and times out**; a connection to a dead service is **refused immediately**.

Both signatures, from the same VM:

```bash
# From app-vm: a port on itself where nothing listens
nc -zv -w 4 127.0.0.1 9999
# Ncat: Connection refused.

# From app-vm: a port on db-vm that the policy does not allow
nc -zv -w 6 10.200.0.5 9999
# Ncat: TIMEOUT.
```

The source walkthrough's instruction was *"Expected: Connection refused / timed out"*, treating the two as interchangeable. They are opposites. **`Connection refused` is what a broken build produces.** Accepting it as evidence of enforcement ships a false security claim. A check whose pass condition is also produced by a dead service is not a check.

`nc` prints the distinction. `curl` does not. Exit code **7** is *"Failed to connect to host"*, and it covers a refusal, a missing route and an unreachable network alike -- the message that comes with it (`Connection refused` versus `No route to host`) tells you which. Exit **28** is the timeout. An acceptance test built around `curl` has to print the message, not just the code, or it reintroduces the same conflation in a different tool.

## Where these come from

The network and policy resources are sourced in [21 -- Choose and configure CUDN and UDN networks on ROVS](21-understanding-cudn-and-udn.md#where-these-come-from) and [26 -- Enforce network policies on ROVS pods and VMs](26-network-policies-and-security.md#where-these-come-from).

## Next steps

[118 -- Test the limits of tier isolation for VMs on ROVS](118-find-the-limits-of-tier-isolation-on-rovs.md) checks the web tier's front door, shows the boundary you do not get, covers three configurations the API accepts and does not honour, and cleans up.
