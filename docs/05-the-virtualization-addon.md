# Understand what the virtualization add-on does on ROVS
<!-- evidence: executed cluster=rovs-prod date=2026-09-18 -->
<!-- style: v1 -->

The IBM-managed openshift-virtualization add-on installs and owns the virtualization stack on a ROVS cluster. See what it installs and how it updates.

Everything that makes a ROVS cluster a virtualization cluster is installed and owned by this one add-on. This page explains what it installs, why you cannot turn it off or configure it, how it maps to your cluster version, and how it updates.

![Diagram: the openshift-virtualization add-on owns a parent operator, a mirrored catalog and three child operators. ODF and MTV are outside it.](images/05/addon-ownership.drawio.svg)

[Download the diagram](images/05/addon-ownership.drawio.svg) to edit it in draw.io.

The diagram shows one large box, the add-on, which is IBM-managed, always on, cannot be disabled and has no options. Inside it, the parent operator in the namespace `ibm-openshift-virt-operator`, with the custom resource `ibmopenshiftvirtualizations.openshiftvirt.ibm.io`, reconciles three child operators: OpenShift Virtualization (HyperConverged) in `openshift-cnv`, NMState in `openshift-nmstate` and Node Maintenance in `openshift-operators`. The three child operators are installed from the mirrored catalog `custom-redhat-operators-openshiftvirt`, a CatalogSource in `openshift-marketplace`. A separate box under it lists two things that are not part of the add-on: OpenShift Data Foundation, which has its own add-on, and the Migration Toolkit for Virtualization, which you install and own.

## Terms used in this tutorial

- **ROVS**: Red Hat OpenShift Virtualization Service on IBM Cloud, the managed offering this page is about.
- **The add-on**: the `openshift-virtualization` cluster add-on that IBM installs and owns. It cannot be disabled and has no configuration options.
- **NMState**: one of the three operators the add-on installs. It handles declarative host network configuration on the bare metal nodes.
- **NNCP** (NodeNetworkConfigurationPolicy): the resources NMState drives. On ROVS they create the OVS bridge and the bridge mapping used by localnet.
- **OVS** (Open vSwitch): the virtual switch whose bridge the NNCP resources create.
- **CatalogSource**: the resource that holds a catalog of operators. The add-on sets up a custom one with mirrored copies of the operators it manages.
- **MTV** (Migration Toolkit for Virtualization): the operator used to migrate VMs off vSphere. The add-on does not install it.
- **ODF** (OpenShift Data Foundation): a separate create-time integration on ROVS, chosen against File Storage for VPC when you order the cluster.
- **CDI** (Containerized Data Importer): named in the add-on's core capability, with KubeVirt and VM networking.
- **KubeVirt**: named in the add-on's core capability, with CDI and VM networking.
- **HyperConverged**: the name given to the OpenShift Virtualization operator in the table of the three operators.
- **OADP** and **Veeam Kasten**: operators the page lists as not blocked.
- **Z-stream update**: a patch update, for example 4.21.1 to 4.21.2.

## Where these come from

Every IBM statement on this page is from [Managing the OpenShift Virtualization add-on](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-addon-virtualization), [the ROVS limitations page](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-limitations) or [the ROVS overview](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-overview). Three statements are quoted word for word, because the page rests on them:

- "Disabling the OpenShift Virtualization add-on is not supported on Virtualization Service clusters (Phase 1). The add-on is a core component of the Virtualization Service and cannot be removed"
- "Installation of OpenShift Virtualization, NMState, and Node Maintenance operators from Red Hat OperatorHub is blocked on Virtualization Service clusters"
- "It is highly recommended to update the add-on version to match your cluster version for optimal compatibility and support." (from [Managing the OpenShift Virtualization add-on](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-addon-virtualization))

<!-- ev: ibm-source-check -->

For orientation, the add-on is roughly equivalent to a VIB set that VMware installs on every host and reserves the right to patch (an approximate mapping for orientation, not an IBM statement). You depend on it, and you do not get to swap it out.

## What the add-on is

The `openshift-virtualization` add-on is enabled automatically on every OpenShift Virtualization Service cluster. IBM describes it as providing "a one-click experience to set up the virtualization platform".

Three characteristics matter more than anything else on this page.

| Characteristic | What it means for you |
|---|---|
| **Automatically enabled** | Enabled when the cluster is created. You cannot enable it manually through the CLI or console. There is nothing to enable, it is already on. |
| **Cannot be disabled** | Disabling is not supported. The option is absent from the console, and attempting it via the CLI returns an error. |
| **No configuration options** | The add-on exposes no user-configurable parameters at all. |

Table: Characteristics of the openshift-virtualization add-on

The `options` command lists the settings the add-on accepts:

```bash
# There are no options to set
ibmcloud ks cluster addon options --addon openshift-virtualization
```

The output is:

```
FAILED
No addon installation options are available for openshift-virtualization.
```

`FAILED` is the expected answer, not a fault.

## What the add-on installs

The add-on installs and manages exactly three operators, and nothing else.

| Operator | Namespace | Purpose | Roughly equivalent in vSphere |
|---|---|---|---|
| **OpenShift Virtualization** (HyperConverged) | `openshift-cnv` | The core virtualization capability: KubeVirt, CDI, VM networking. | The hypervisor itself |
| **NMState** | `openshift-nmstate` | Declarative host network configuration on the bare metal nodes. On ROVS the NNCP resources it drives (the OVS bridge and the bridge mapping used by localnet) are already created for you. | Configuring physical uplinks and vSwitches on an ESXi host |
| **Node Maintenance** | `openshift-operators` | Node maintenance for VM workloads: cordon, drain and evacuate a node before you work on it. | ESXi maintenance mode |

Table: The three operators the add-on installs. The vSphere column is an approximate mapping for orientation, not an IBM statement.

!!! warning "Installing these three from OperatorHub is blocked"
    IBM blocks installation of OpenShift Virtualization, NMState and Node Maintenance from Red Hat OperatorHub on Virtualization Service clusters. They are managed exclusively by the add-on.

    **Every other operator installs normally.** OADP, Veeam Kasten, the Migration Toolkit for Virtualization, monitoring and logging operators: none of these are blocked. Only those three are.

### What the add-on does not install

**OpenShift Data Foundation is not part of this add-on.** ODF is a separate create-time integration on ROVS, chosen against File Storage for VPC when you order the cluster. It shows up under its own add-on (`ibm-storage-operator` and the ODF operator in `openshift-storage`), not under `openshift-virtualization`.

**The Migration Toolkit for Virtualization is not installed at all.** If you are migrating VMs off vSphere, installing MTV is your job. `mtv-operator` installed cleanly and reached `Succeeded`. Its own subscription later upgraded it, so you own its lifecycle. See [37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md).
<!-- ev: mtv-installs -->

### How to tell what the add-on owns on your own cluster

Do not take the list of three operators on trust, and do not reason from a manifest not mentioning something: an absence is the weakest kind of evidence. The cluster labels what the add-on owns directly. Every Subscription the add-on created carries `app.kubernetes.io/created-by: addon-openshift-virtualization`:

```bash
oc get subscription -A \
  -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,\
SOURCE:.spec.source,OWNER:.metadata.labels.app\.kubernetes\.io/created-by
```

The command printed these rows:
<!-- ev: addon-owner-label -->

```
NS                     NAME                                  SOURCE                                  OWNER
openshift-cnv          ibm-openshift-virt-hyperconverged     custom-redhat-operators-openshiftvirt   addon-openshift-virtualization
openshift-nmstate      ibm-openshift-virt-nmstate            custom-redhat-operators-openshiftvirt   addon-openshift-virtualization
openshift-operators    ibm-openshift-virt-node-maintenance   custom-redhat-operators-openshiftvirt   addon-openshift-virtualization
openshift-mtv          mtv-operator                          redhat-operators                        <none>
```

Two independent signals agree. The add-on's three operators came from IBM's own mirrored catalog (`custom-redhat-operators-openshiftvirt`) and carried the ownership label. MTV came from the stock `redhat-operators` catalog and carried no label, because a person installed it.

The label is not only descriptive. [56 -- Check what a ROVS virtual machine runs as on the host](56-vm-security.md) shows the admission policy `ibm-operators-subscriptions-policy-rovs`. It denies creating a Subscription named `kubevirt-hyperconverged`, `kubernetes-nmstate-operator` or `node-maintenance-operator` unless it carries exactly that label. It is the mechanical form of "these three are the add-on's".

Use the same command to answer "is this operator IBM's problem or mine?" for anything else you find on a ROVS cluster. If it has no `created-by` label, it is yours.

## The resources the add-on creates

### The parent operator

A parent "meta" operator lives in its own namespace and reconciles the three child operators.

| Resource | Location |
|---|---|
| Parent operator namespace | `ibm-openshift-virt-operator` |
| Parent custom resource | `ibmopenshiftvirtualizations.openshiftvirt.ibm.io`, in `ibm-openshift-virt-operator` |
| Mirrored operator catalog | `custom-redhat-operators-openshiftvirt`, a CatalogSource in `openshift-marketplace` |

Table: Resources of the parent operator

The first command shows the parent custom resource, the top of the chain. The second shows everything running in the parent namespace:

```bash
# The parent custom resource -- this is the top of the chain
oc get ibmopenshiftvirtualizations.openshiftvirt.ibm.io -n ibm-openshift-virt-operator -o yaml

# Everything running in the parent namespace
oc get all -n ibm-openshift-virt-operator
```

### The mirrored catalog

The add-on does not pull directly from the public Red Hat operator catalog. It sets up a custom CatalogSource containing mirrored copies of the operators it manages. This is created automatically during add-on enablement.

The first command shows the catalog the add-on installs from. The second shows what that catalog offers:

```bash
# The catalogue the add-on installs from
oc get catalogsource custom-redhat-operators-openshiftvirt -n openshift-marketplace

# What that catalogue offers
oc get packagemanifests -n openshift-marketplace | grep "Custom Redhat Operators for Openshift Virtualization"
```

Operator versions on a ROVS cluster therefore do not always track what the public catalog shows: the add-on decides what is in the mirror.

## Version binding

The add-on version is bound to the cluster version, and the binding has a specific shape.

**Add-on version *n* supports cluster versions *n* and *n+1*.** Add-on version 4.21 can be used with Virtualization Service versions 4.21 and 4.22. Add-on version 4.20 supports 4.20 and 4.21.

That one-version overlap is what makes cluster upgrades possible: you upgrade the cluster first, running temporarily with an add-on one minor version behind, then bring the add-on forward.

The `versions` command lists the add-on versions that exist and the cluster versions each supports:

```bash
# What add-on versions exist, and which cluster versions each supports
ibmcloud ks cluster addon versions --addon openshift-virtualization
```

The output is:

```
Name                       Version   Supported Kubernetes Range   Supported OpenShift Range   Kubernetes Default   OpenShift Default
openshift-virtualization   4.19      unsupported                  >=4.19.0 <4.21.0            -                    >=4.19.0 <4.21.0
openshift-virtualization   4.21      unsupported                  >=4.21.0 <4.23.0            -                    >=4.21.0 <4.23.0
```

IBM recommends keeping the add-on version matched to the cluster version ([Managing the OpenShift Virtualization add-on](https://cloud.ibm.com/docs/openshift?topic=openshift-rovs-addon-virtualization)).

## How the add-on updates

There are two update paths, and they behave very differently.

### Patch updates: automatic

Patch (Z-stream) updates, 4.21.1 to 4.21.2 for example, are applied **automatically** to all clusters. You do not approve them and you cannot defer them indefinitely.

- The add-on subscribes its operators to the `stable` channel with the **Automatic Approval** strategy.
- IBM notifies you at least one week before rolling a patch update out to production, with change details.
- All dependent operators are updated automatically if newer versions exist in the mirrored catalog.

The update sequence is: restart the parent operator, reconcile the catalog source, then update the three child operators from their `stable` channel subscriptions.

!!! warning "Do not manage these subscriptions yourself"
    On a self-managed OpenShift cluster you would find the subscription in `openshift-cnv`, set `installPlanApproval: Manual`, and approve install plans by hand. On ROVS that model does not apply: the add-on owns the subscriptions and uses Automatic Approval. Patching them by hand fights the reconciler.

### Minor version upgrades: manual, and cluster first

Moving the add-on from 4.20 to 4.21 is a deliberate, two-step operation, and the order matters.

First upgrade the cluster to the target version, then update the add-on to match. The commands are in [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md).

The version-binding rule is what makes this safe: while the cluster is on 4.21 and the add-on is still on 4.20, you are inside the supported *n+1* window.

Some accounts need the feature flag. IBM gates several of the `ibmcloud ks cluster addon` subcommands behind an account feature flag for some accounts, so the `update` subcommand may not be available to your account. If `addon get`, `addon versions` or `addon options` are unavailable to you, the console and the cluster details page show the add-on status. For how add-on updates fit into the wider update cycle, see [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md).

## Checking add-on health

The first command lists all add-ons on the cluster:

```bash
# List all add-ons on the cluster
ibmcloud ks cluster addon ls --cluster $cluster_name
```

The output is:

```
Name                       Version   Health State   Health Status
ibm-storage-operator       1.0       normal         Addon Ready. For more info: http://ibm.biz/addon-state (H1500)
openshift-virtualization   4.21      normal         Addon Ready. For more info: http://ibm.biz/addon-state (H1500)
```

The second command shows the details for the virtualization add-on:

```bash
# Details for the virtualization add-on specifically
ibmcloud ks cluster addon get --addon openshift-virtualization --cluster $cluster_name
```

A healthy add-on shows **Health State** `normal` and **Health Status** `Addon Ready`.

## Trying to disable the add-on

Disabling is not supported on Virtualization Service clusters. This is the command that attempts it:

```bash
ibmcloud ks cluster addon disable openshift-virtualization --cluster $cluster_name
```

The console offers no such option, and the CLI command returns an error.

In the console, every other installed add-on carried an options menu and the virtualization one did not:

![The cluster's Add-ons panel. Four add-ons are Installed and all Normal: OpenShift Data Foundation v4.21.0, File Storage for VPC v2.0 marked Beta, IBM Storage Operator v1.0, and OpenShift Virtualization operator v4.21. The first three each show a three-dot options menu beside their Docs link. The OpenShift Virtualization row shows only Docs, with no options menu. Below, under "Available to install", Red Hat Advanced Cluster Management offers an Install button.](images/05/addons-installed.jpg)

In the console, the three storage add-ons could be configured or removed from that menu. OpenShift Virtualization had no menu to open.
<!-- ev: console-addons -->

IBM's exact wording is that disabling is "not supported on Virtualization Service clusters (Phase 1)". IBM publishes nothing about what a later phase would allow. IBM calls the add-on a core component of the Virtualization Service that cannot be removed.

If you need a cluster without the virtualization stack, order a standard OpenShift cluster instead. See [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md).

## Gathering diagnostics

IBM asks for this set of output when a support case is opened about the add-on. It is also a top-to-bottom health sweep of the virtualization stack:

```bash
# --- Parent operator ---
oc get ibmopenshiftvirtualizations.openshiftvirt.ibm.io -n ibm-openshift-virt-operator -o yaml
oc get all -n ibm-openshift-virt-operator

# --- OpenShift Virtualization ---
oc get csv -n openshift-cnv
oc get hco -n openshift-cnv kubevirt-hyperconverged -o yaml
oc get all -n openshift-cnv

# --- NMState ---
oc get csv -n openshift-nmstate
oc get all -n openshift-nmstate
oc get nmstate nmstate -o yaml
oc get nncp

# --- Node Maintenance ---
oc get csv -n openshift-operators
oc get all -n openshift-operators

# --- Mirrored catalogue ---
oc get catalogsource custom-redhat-operators-openshiftvirt -n openshift-marketplace
oc get packagemanifests -n openshift-marketplace | grep "Custom Redhat Operators for Openshift Virtualization"
```

`oc get nncp` is a read, not a build step. On ROVS the NodeNetworkConfigurationPolicy resources that create the OVS bridge and the localnet bridge mapping are pre-configured by the add-on. Read their names off the cluster with `oc get nncp -o yaml` and use whatever you find. Do not create your own.

## Next steps

- [06 -- Check the limits of ROVS and when not to use it](06-rovs-limits-and-when-not-to-use-it.md): what this managed model costs you in flexibility.
- [02 -- Check the nodes and operators of a ROVS cluster](02-exploring-your-cluster.md): verifying the stack the add-on installed.
- [46 -- Update and maintain a ROVS cluster: workers, add-on, drains](46-updates-and-maintenance.md): how add-on updates fit into the wider cluster update cycle.
