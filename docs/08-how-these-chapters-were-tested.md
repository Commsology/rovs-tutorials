# How to read the test results in these ROVS chapters
<!-- evidence: executed cluster=rovs-prod date=2026-10-21 note="No procedure. The description of the three lab clusters was read from them on 21 October 2026: the production and DR clusters are ROVS clusters with three bare metal workers each, in different zones and VPCs; the hub is a standard OpenShift cluster of three virtual servers with no virtualization." -->
<!-- style: v1 -->

Most ROVS chapters report a run on a real cluster. This page explains the lab clusters, how a result is worded, and what to check on your own cluster.

The tests ran on three lab clusters in `eu-de` (Frankfurt).
<!-- ev: lab-clusters -->

![Diagram: three lab clusters in eu-de. The hub cluster, a standard OpenShift cluster, coordinates disaster recovery between the lab production cluster and the lab DR cluster, which are both ROVS clusters.](images/08/lab-clusters.drawio.svg)

[Download the diagram](images/08/lab-clusters.drawio.svg) to edit it in draw.io.

The diagram shows the three lab clusters in Frankfurt (`eu-de`) as the table of clusters describes them. The lab production cluster and the lab DR cluster are ROVS clusters with three bare metal workers each, in separate VPCs and zones. The lab hub cluster is a standard OpenShift cluster of three virtual servers, with no virtualization, and it coordinates disaster recovery between the other two.

## Terms used in this tutorial

- **Evidence file**: the project's record of how each statement in one chapter was tested. There is one per chapter. It is not published.

## The clusters used

Table: The three lab clusters and the role each has.

| Name in the chapters | What it is | Role |
|---|---|---|
| the lab production cluster | A ROVS cluster, three bare metal workers, OpenShift Virtualization 4.21 | Runs the test VMs. Most chapters were run here. |
| the lab DR cluster | A second ROVS cluster of the same size, in a separate VPC and another zone | The second site for disaster recovery tests. |
| the lab hub cluster | A standard OpenShift cluster of three virtual servers, with no virtualization | Runs the management layer that coordinates disaster recovery between the other two. |

A few early runs used a shared test cluster of the same kind. A chapter says so where it matters.

## How a chapter states what was tested

<!-- ev: reading-conventions -->
A chapter states a result as a plain statement. It carries no "Tested on" or "Measured" line, no test date and no cluster name. Those details are kept in the chapter's evidence file.

A result seen in one or a few runs is written in the past tense, for example "the VM was protected" or "on two of three moves". It describes what happened in those runs. It is not a promise about your cluster. Present tense is for behaviour that is documented or always true. Many chapters pair a number, such as a timing, with the command that prints it, so you can check it on your own cluster.

A chapter also says what it does not show, where a reader is likely to assume it works. You may meet wording such as "was not run" or "it is not known whether". Both mean the page does not show that result.

Boxes are kept for warnings. A *warning* box marks a step that fails, misleads or is unsupported. A *danger* box marks a step that can lose data or cause an outage.

## Evidence markers

Every chapter has one of these, hidden in the page source.

Table: The evidence markers a chapter can carry.

| Marker | Meaning |
|---|---|
| `executed` | The procedure was run on a cluster the project could still query. |
| `cited` | The chapter rests on IBM or Red Hat documentation that was read and linked. Nothing was run. |
| `blocked` | The chapter depends on something the project could not obtain, and says what. |
| `none` | The chapter is not yet evidenced. A chapter with no marker counts as `none`. |

## Using the values you see

Names, addresses and identifiers in the chapters come from the lab. **Replace them with your own.** Where a value depends on your cluster, the chapter shows how to read it. Where a chapter shows a cluster name, write your own in its place.

## Versions

The tests ran on OpenShift Virtualization 4.21 on ROVS. IBM updates the managed add-on, so behaviour can change.

## Next steps

- [01 -- Learn OpenShift concepts for VMware admins on ROVS](01-openshift-basics-for-vmware-admins.md): start the series with the OpenShift concepts a VMware admin needs.

## Where these come from

This page describes how the series is built. It makes no statement about IBM or Red Hat products that needs a source.
