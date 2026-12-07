# OpenShift Virtualization Service tutorials

Tutorials for VMware administrators who run virtual machines on **Red Hat OpenShift Virtualization
Service (ROVS)** on IBM Cloud. They cover ordering a cluster, VPC networking, OVN networking
(CUDN Layer 2 and localnet), running and migrating VMs, backup and disaster recovery, and day-2
operations.

This is not an IBM product and IBM does not support it. It is the author's own work, written for
readers who know VMware. Red Hat, OpenShift and IBM Cloud are trademarks of their owners.

## Read the tutorials

The tutorials are published at <https://www.commsology.com/tutorials/rovs/>. This repository holds
their source: the chapters in `docs/`, the screenshots and diagrams in `docs/images/`, and the
example manifests and templates the chapters tell you to apply in `docs/examples/`.

## Status

The chapters were written and run on a set of lab clusters in IBM Cloud, and most report what the
run showed. A chapter says what it did not test. Chapter 08 explains how to read the results.
Product behaviour changes: check a procedure against your own cluster before you rely on it.
Cluster names, IDs and addresses in the examples are placeholders or generic example values.
Replace them with your own.

## Requirements to build the site locally

- Python 3.9 or later
- `mkdocs-material`, listed in `requirements.txt`

## Build and view

```
pip install -r requirements.txt
mkdocs serve
```

Open <http://localhost:8000>. `mkdocs build` writes the static site to `site/`.

## Use the examples

`docs/examples/126` holds the Terraform, scripts and manifests that chapters 126 and 127 use to build
a FortiGate pair in a VPC next to a ROVS cluster. Keep the folder layout. The chapter says which file
to run and which values to replace with your own.

## Contributions

This repository is published from a private source repository, and each publish replaces its files.
Pull requests and issues are not accepted here. To contact the author, use the contact details on
<https://www.commsology.com>.

## Licence

Apache License 2.0. See `LICENSE`.
