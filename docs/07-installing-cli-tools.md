# Install the ibmcloud, oc and virtctl CLIs for ROVS
<!-- evidence: executed cluster=rovs-test-cluster date=2026-09-14 -->
<!-- style: v1 -->

Install ibmcloud, oc, kubectl and virtctl, log in, and prove each tool can reach your Red Hat OpenShift Virtualization Service on IBM Cloud (ROVS) cluster.

![Diagram: on your workstation, ibmcloud reaches the cluster object in IBM Cloud. oc, kubectl and virtctl use the kubeconfig file, and oc login adds credentials so they reach the cluster API server.](images/07/cli-tools.drawio.svg)

[Download the diagram](images/07/cli-tools.drawio.svg) to edit it in draw.io.

Grey labels exist already; bold labels are the tools this chapter installs. The numbers match the steps named in each item.

1. `ibmcloud` drives the IBM Cloud layer beneath OpenShift: the cluster object, workers and VPC (Step 2).
2. `oc` drives everything inside OpenShift (Step 5).
3. `kubectl` is the Kubernetes subset of what `oc` does (Step 5).
4. `virtctl` runs the VM operations `oc` cannot do (Step 7).

## Before you begin

- A ROVS cluster, ordered as in [04 -- Order a ROVS cluster](04-ordering-a-rovs-cluster.md).
- An IBM Cloud account with access to that cluster.
- A workstation where you can install command-line tools.

## Terms used in this tutorial

- **`oc`**: the command that drives everything inside OpenShift: VMs, storage, networks, projects.
- **`kubectl`**: the Kubernetes subset of what `oc` does.
- **`virtctl`**: the command for VM operations `oc` cannot do: console, VNC, SSH, live migration, image upload.
- **`ibmcloud`**: the command for the IBM Cloud layer beneath OpenShift: the cluster object, worker nodes, VPC.
- **kubeconfig**: the file (`~/.kube/config` by default) that holds three things: clusters (API endpoints and CA certificates), users (credentials) and contexts.
- **Context**: a named cluster, user and namespace triple in the kubeconfig.
- **Cask**: how Homebrew packages the IBM Cloud CLI (`ibm-cloud-cli`). It is a cask, not a formula.

## What this tutorial installs

The rest of this series assumes you have four command-line tools installed and authenticated. This tutorial installs them, logs them in, and proves each one can reach your cluster.

Nothing here is ROVS-specific until [Step 6](#step-6-get-a-kubeconfig-for-your-rovs-cluster), where getting a working kubeconfig takes **two commands, not one**. That is the step people get wrong, and it produces a confusing `system:anonymous` error rather than an honest failure.

<!-- ev: opening-note -->

Table: The four tools and what each drives, with a roughly equivalent VMware tool (an approximate mapping for orientation, not an IBM statement)

| Tool | What it drives | Roughly equivalent VMware tool |
|---|---|---|
| **`oc`** | Everything inside OpenShift -- VMs, storage, networks, projects | PowerCLI |
| **`kubectl`** | The Kubernetes subset of the same thing | -- |
| **`virtctl`** | VM operations `oc` cannot do -- console, VNC, SSH, live migration, image upload | `vmrun` / `vim-cmd` |
| **`ibmcloud`** | The IBM Cloud layer beneath OpenShift -- the cluster object, worker nodes, VPC | vCenter web client / `govc` |

The split between `oc` and `ibmcloud` is roughly equivalent to the split between vCenter and the physical estate (an approximate mapping for orientation, not an IBM statement). `oc` manages what runs on the cluster. `ibmcloud` manages the cluster itself and the network it sits in. On ROVS, IBM owns the worker nodes, so `ibmcloud` is the *only* way to touch them.

If you only want to create and run VMs, `oc` and `virtctl` are enough. You need `ibmcloud` the moment you attach a VM to a VPC subnet ([14 -- Attach a VNI to a ROVS cluster with a VLAN attachment](14-vni-and-vlan-attachments.md)), which is the first thing most VMware administrators want to do.

## Step 1: Set variables

Set these once and use them throughout.

```bash
region="eu-de"                          # One of the five ROVS regions
resource_group="Default"
cluster_name="my-rovs-cluster"
```

ROVS runs in five regions only -- `us-south`, `us-east`, `ca-tor`, `ca-mon` and `eu-de`. See [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md) if you have not ordered a cluster yet.

## Step 2: Install the IBM Cloud CLI

### macOS

```bash
brew install --cask ibm-cloud-cli
```

`brew install ibmcloud-cli` fails, because there is no formula by that name. The IBM Cloud CLI is packaged as the cask `ibm-cloud-cli`.

The cask installs a `.pkg`, which shells out to `sudo installer`. In a non-interactive shell (no terminal to type a password into) the install fails with `sudo: a terminal is required to read the password`. Run it from an ordinary interactive terminal, where it prompts for your password once. The `ibmcloud version` output in the Verify section of this step shows an older release than a fresh cask install gives.
<!-- ev: cask-install -->

Or use IBM's installer script, which is what [IBM's own installation documentation](https://cloud.ibm.com/docs/cli?topic=cli-install-ibmcloud-cli) recommends:

```bash
curl -fsSL https://clis.cloud.ibm.com/install/osx | sh
```

### Linux

```bash
curl -fsSL https://clis.cloud.ibm.com/install/linux | sh
```

<!-- ev: linux-windows-ibmcloud-urls -->
<!-- ev: linux-install-run -->

### Windows

Run this in an elevated PowerShell session:

```powershell
iex (New-Object Net.WebClient).DownloadString('https://clis.cloud.ibm.com/install/powershell')
```

<!-- ev: linux-windows-ibmcloud-urls -->

On Windows Server 2022 the script printed `Install complete. Please restart to make the modification effective.` A new PowerShell window found `ibmcloud` without a restart, and `ibmcloud version` printed `ibmcloud 2.48.1`.
<!-- ev: windows-install-run -->

### Verify

```bash
ibmcloud version
```

The `ibmcloud version` command on the macOS machine printed:
<!-- ev: ibmcloud-version -->

```
ibmcloud 2.45.0 (0a80377fb-2026-06-25T14:47:51+00:00)
```

## Step 3: Install the plug-ins

The base CLI does almost nothing on its own. Two plug-ins are mandatory for ROVS work, and two more are used in this series.

```bash
# Mandatory
ibmcloud plugin install container-service      # ibmcloud ks -- clusters and worker nodes
ibmcloud plugin install vpc-infrastructure     # ibmcloud is -- VPCs, subnets, VNIs, routes

# Useful later
ibmcloud plugin install tg-cli                 # ibmcloud tg -- Transit Gateway (Tutorial 18)
ibmcloud plugin install cloud-dns-services     # ibmcloud dns -- private DNS zones (Tutorial 19)
```

Every plug-in has a canonical package name and one or more shorter aliases, and tutorials disagree about which to use. The table in this step gives the names as the plug-in repository reports them. The plug-in you install is not the command you type.

Table: Plug-in package names and the commands they provide

| Install this | Type this | What it does |
|---|---|---|
| `container-service` | `ibmcloud ks` (or `ibmcloud oc`) | Clusters, worker nodes, add-ons, VNI attachments |
| `vpc-infrastructure` | `ibmcloud is` | VPC, subnets, VNIs, security groups, routing |
| `tg-cli` | `ibmcloud tg` | Transit Gateway |
| `cloud-dns-services` | `ibmcloud dns` | DNS Services zones and resolvers |

The aliases (`kubernetes-service`, `infrastructure-service`, `tg`, `dns`) also resolve on install, so an older tutorial telling you to install `kubernetes-service` is not wrong. `container-service` is the name the repository actually publishes, and it is the name that appears in `ibmcloud plugin list`.

Verify:

```bash
ibmcloud plugin list
```

`ibmcloud plugin list` printed:
<!-- ev: plugin-list -->

```
Plugin Name                                     Version
cloud-dns-services[dns/dns-svcs]                0.8.6
container-service[kubernetes-service/ks]        1.0.788
tg-cli[tg]                                      0.8.24
vpc-infrastructure[infrastructure-service/is]   16.11.0
```

The bracketed names are the aliases. That is where `ks` and `is` come from.

## Step 4: Log in and target a region

<!-- ev: login-run -->

### API key, for scripts and repeatable work

```bash
ibmcloud login --apikey <your-api-key> -r $region
```

To create a key if you do not have one:

```bash
ibmcloud iam api-key-create rovs-admin --output json | jq -r '.apikey'
```

`ibmcloud iam api-key-create` prints the secret exactly once and IBM cannot recover it. Put it straight into a secrets manager or a `.env` file that is in your `.gitignore`. Never commit it.

### Single sign-on, for interactive use

```bash
ibmcloud login --sso
```

Follow the URL printed to your terminal. Use this if your organisation federates IBM Cloud IAM to a corporate identity provider.

### Target a region and resource group

```bash
ibmcloud target -r $region -g $resource_group
ibmcloud target
```

!!! warning "`ibmcloud is` refuses to run without a region -- `ibmcloud ks` does not care"
    This trips people up because the two plug-ins behave differently, and the difference is not documented anywhere obvious.

    **`ibmcloud is` is region-scoped and hard-fails without a target.** With no region set, every VPC command returns:

    ```
    FAILED
    No region targeted. Run 'ibmcloud target -r <REGION>' to target a region.
    ```

    If you target the *wrong* region it succeeds and shows you a different region's VPCs, so a subnet you know exists appears to be missing. Check `ibmcloud target` before you conclude a VPC resource is gone.

    **`ibmcloud ks clusters` is account-wide.** In `container-service` 1.0.788 it lists clusters in every region regardless of what you have targeted, and works with no region targeted at all. If you have read elsewhere that you must target a region before you can see your clusters, that was not true in that version.

## Step 5: Install `oc` and `kubectl`

`oc` is a superset of `kubectl`: every `kubectl` command works under `oc`, plus the OpenShift-specific ones. Install `oc`; install `kubectl` as well only if you have other Kubernetes clusters to manage.

### Download from your own cluster

Your cluster serves the matching client binaries. In the web console, click the **?** icon, then **Command line tools**. Or read the download links straight off the cluster:

```bash
oc get consoleclidownload oc-cli-downloads \
  -o jsonpath='{range .spec.links[*]}{.text}{"  ->  "}{.href}{"\n"}{end}'
```

That command needs a working `oc` already, so it is the upgrade path rather than the bootstrap path.

The object listed sixteen links in total: fifteen platform downloads and a `LICENSE` link. The platform downloads were Linux (x86_64, ARM64, IBM Power, IBM Z, each with plain and RHEL8/RHEL9 variants), Mac (x86_64 and ARM64), and Windows. A representative few:
<!-- ev: oc-cluster-download -->

```
Download oc for Linux for x86_64        ->  https://downloads-openshift-console.<cluster-domain>/amd64/linux/oc.tar
Download oc for Mac for ARM 64           ->  https://downloads-openshift-console.<cluster-domain>/arm64/mac/oc.zip
Download oc for Windows for x86_64       ->  https://downloads-openshift-console.<cluster-domain>/amd64/windows/oc.zip
```

Running `oc version --client` against the downloaded Mac ARM64 build gave:

```
Client Version: 4.21.0-202607290151.p2.g0276efa.assembly.stream.el9-0276efa
Kustomize Version: v5.7.1
```

The cluster's own `oc version` reported `openshiftVersion: "4.21.27"` server-side. The cluster-served client's minor version (4.21) matched the server's minor version. The Homebrew build installed in the macOS section of this step (4.22.12) is a minor version ahead. Both are inside normal version-skew tolerance, but the cluster download is the closer match, which is the same pattern Step 7 shows for `virtctl`.

### macOS

```bash
brew install openshift-cli     # oc
brew install kubernetes-cli    # kubectl
```

`brew install openshift-cli` installs the current upstream stable release. This formula tracks upstream stable, so the version you get is newer over time.
<!-- ev: oc-brew-install -->

### Linux

Pull the client that matches your cluster's minor version rather than whatever `stable` happens to point at. ROVS clusters are 4.21 or later:

```bash
OC_VERSION=$(curl -s https://mirror.openshift.com/pub/openshift-v4/clients/ocp/stable-4.21/release.txt \
  | grep 'Version:' | awk '{print $2}')

curl -sLO "https://mirror.openshift.com/pub/openshift-v4/clients/ocp/${OC_VERSION}/openshift-client-linux.tar.gz"
tar -xzf openshift-client-linux.tar.gz
sudo mv oc kubectl /usr/local/bin/
```

<!-- ev: oc-linux-windows-urls -->
<!-- ev: linux-install-run -->

### Windows

The zip has to be downloaded first. The Linux section of this step fetches its tarball; this needs the same step, against the same version-pinned URL:

```powershell
$release = (Invoke-WebRequest -UseBasicParsing "https://mirror.openshift.com/pub/openshift-v4/clients/ocp/stable-4.21/release.txt").Content
$ocVersion = ($release -split "`n" | Select-String '^\s*Version:' | Select-Object -First 1).ToString().Split()[-1]

Invoke-WebRequest -UseBasicParsing "https://mirror.openshift.com/pub/openshift-v4/clients/ocp/$ocVersion/openshift-client-windows.zip" -OutFile openshift-client-windows.zip

Expand-Archive openshift-client-windows.zip -DestinationPath C:\tools\oc
[Environment]::SetEnvironmentVariable("PATH", $env:PATH + ";C:\tools\oc", "User")
```

<!-- ev: oc-linux-windows-urls -->

On Windows Server 2022 these lines fetched `4.21.37` and unpacked `oc.exe` into `C:\tools\oc`. A new PowerShell window then ran `oc version --client`:

```
Client Version: 4.21.37
Kustomize Version: v5.7.1
```
<!-- ev: windows-install-run -->

### Verify

```bash
oc version --client
```

A 4.16 client printed:

```
Client Version: 4.16.7
Kustomize Version: v5.0.4-0.20230601165947-6ce0bf390ce3
```

After `brew install openshift-cli` installed a current client, `oc version --client` gave:
<!-- ev: oc-brew-install -->

```
Client Version: 4.22.12
Kustomize Version: v5.7.1
```

Kubernetes tolerates a client one or two minor versions either side of the server. This is documented `kubectl`/`oc` version-skew policy. If you see `the server could not find the requested resource` on a resource you know exists, the skew is too wide. Pull a client from the cluster itself and try again.
<!-- ev: skew-policy -->

## Step 6: Get a kubeconfig for your ROVS cluster

<!-- ev: step-6-run -->

This is the step that catches people. On a ROVS cluster it takes **two commands**.

```bash
# 1. Download the cluster's connection details and add a context
ibmcloud ks cluster config --cluster $cluster_name
```

```
OK
The configuration for my-rovs-cluster was downloaded successfully.

Added context for my-rovs-cluster to the current kubeconfig file.
```

That message is honest but incomplete. It has written a context pointing at the right API server and **no credentials**. Run `oc whoami` now and you get:

```
Error from server (Forbidden): users.user.openshift.io "~" is forbidden:
User "system:anonymous" cannot get resource "users" in API group "user.openshift.io"
```

The context exists; the user is empty. You still have to authenticate:

```bash
# 2. Get the API server URL, then log in
master_url=$(ibmcloud ks cluster get --cluster $cluster_name --output json | jq -r '.masterURL')

oc login -u apikey -p <your-api-key> --server=$master_url
```

```
Login successful.

You have access to 81 projects, the list has been suppressed.
Using project "default".
```

A ROKS Kubernetes cluster needs only one command, because the token on an OpenShift cluster is issued by the cluster's own OAuth server, not by IBM Cloud IAM directly. `ibmcloud ks cluster config` can hand you the endpoint and the CA, but it cannot mint the OpenShift token for you. `oc login -u apikey -p <api-key>` exchanges your IBM Cloud API key for one.

The alternative, if you are working interactively, is the console route: click your username in the top-right of the OpenShift web console, choose **Copy login command**, then **Display Token**, and paste the `oc login --token=sha256~... --server=...` command it gives you. That token expires, typically after 24 hours, and you repeat the process. The API key route does not expire.

`oc login` is roughly equivalent to `Connect-VIServer`, and the token model is the same one vCenter SSO uses: authenticate once, receive a session token, present it on every subsequent call (an approximate mapping for orientation, not an IBM statement).

Confirm:

```bash
oc whoami
oc get nodes
```

```
IAM#you@example.com
NAME                                                      STATUS   ROLES    AGE   VERSION
kube-<cluster-id>-rovstest-rovspoo-00000167    Ready    worker   36d   v1.34.9
kube-<cluster-id>-rovstest-rovspoo-000002a1    Ready    worker   36d   v1.34.9
kube-<cluster-id>-rovstest-rovspoo-0000039f    Ready    worker   36d   v1.34.9
```

Three workers, all `Ready`, all with the `worker` role and no `control-plane` role: that is what a healthy ROVS cluster looks like. The control plane is IBM's and you never see it.

## Step 7: Install `virtctl`

`virtctl` handles the VM operations that have no `oc` equivalent: serial and VNC consoles, SSH tunnelling through the API server, triggering live migration, and uploading disk images.

!!! warning "Do not install `virtctl` from the upstream KubeVirt releases page using your OpenShift Virtualization version"
    A widely copied snippet reads the OpenShift Virtualization operator version and feeds it to the upstream KubeVirt release URL:

    ```bash
    # This does not work
    VIRT_VERSION=$(oc get csv -n openshift-cnv -o jsonpath='...spec.version')   # -> 4.21.16
    curl -sLO "https://github.com/kubevirt/kubevirt/releases/download/v${VIRT_VERSION}/virtctl-..."
    ```

    OpenShift Virtualization is versioned **4.21.16**; upstream KubeVirt is versioned **v1.7.4**. There is no `v4.21.16` tag in the KubeVirt repository, so that URL returns a 404. Both numbers come from a ROVS cluster.

### Download from the cluster

Your cluster serves a `virtctl` built for exactly the OpenShift Virtualization version it is running. In the console, go to **Virtualization > Overview** and click **Download virtctl**. Or take the link off the cluster:

```bash
# List every platform the cluster offers
oc get consoleclidownload virtctl-clidownloads-kubevirt-hyperconverged \
  -o jsonpath='{range .spec.links[*]}{.text}{"  ->  "}{.href}{"\n"}{end}'
```

The object listed seven links in total: Linux (x86_64, ARM64, IBM Z), Mac (x86_64, ARM64) and Windows (x86_64, ARM64). The listing printed:
<!-- ev: virtctl-cluster-download -->

```
Download virtctl for Linux for x86_64  ->  https://hyperconverged-cluster-cli-download-openshift-cnv.<cluster-domain>/amd64/linux/virtctl.tar.gz
Download virtctl for Mac for ARM 64    ->  https://hyperconverged-cluster-cli-download-openshift-cnv.<cluster-domain>/arm64/mac/virtctl.zip
Download virtctl for Windows for x86_64 -> https://hyperconverged-cluster-cli-download-openshift-cnv.<cluster-domain>/amd64/windows/virtctl.zip
```

Then fetch and install it. For Linux on x86_64:

```bash
url=$(oc get consoleclidownload virtctl-clidownloads-kubevirt-hyperconverged \
  -o jsonpath='{.spec.links[?(@.text=="Download virtctl for Linux for x86_64")].href}')

curl -sL -o virtctl.tar.gz "$url"
tar -xzf virtctl.tar.gz
chmod +x virtctl
sudo mv virtctl /usr/local/bin/virtctl
```

The route is public: no token is needed to download.

Downloading the Mac ARM64 build from the cluster link (into a scratch directory, not installed) and running `virtctl version --client` against it gave:
<!-- ev: virtctl-version-check -->

```
Client Version: version.Info{GitVersion:"v1.7.4", GitCommit:"b4d2e17dfaa03baa3bb29129993dffe44bf1cfbb", GitTreeState:"clean", BuildDate:"2026-08-04T07:49:57Z", GoVersion:"go1.24.13 (Red Hat 1.24.13-5.el9_6) X:strictfipsruntime", Compiler:"gc", Platform:"darwin/arm64"}
```

`v1.7.4` is an exact match for the `kubevirt-hyperconverged-operator.v4.21.16` CSV installed on that cluster, which is the same OpenShift Virtualization 4.21.16 and upstream KubeVirt v1.7.4 pairing named in the Step 7 warning. The cluster-served `virtctl` reported the version the cluster actually runs; the Homebrew build (`1.9.0`, see the macOS via Homebrew section) does not.

The CSV version differs between clusters: another ROVS cluster carried `kubevirt-hyperconverged-operator.v4.21.17`. Read your own:

```bash
oc get csv -n openshift-cnv | grep kubevirt-hyperconverged
```

A `virtctl` taken from the cluster, not from a package manager, matches the version the cluster runs.

### macOS via Homebrew

```bash
brew install virtctl
```

Homebrew gives you upstream KubeVirt, which runs ahead of the cluster. Homebrew's `virtctl` was **1.9.0** while the cluster's OpenShift Virtualization 4.21.16 ships **v1.7.4**. To match the cluster, replace the Homebrew build with the one from your cluster.

<!-- ev: virtctl-homebrew -->

### Verify

`virtctl` has no authentication of its own; it reads the same kubeconfig `oc` does. Once `oc login` has succeeded, `virtctl` is logged in too.

```bash
virtctl version --client
```

The exact string depends on which install path you took, not just on the tool being installed correctly. The cluster-served build and the Homebrew build report different numbers on purpose. Via Homebrew, the command printed:
<!-- ev: virtctl-homebrew -->

```
Client Version: version.Info{GitVersion:"1.9.0", GitCommit:"$Format:%H$", GitTreeState:"", BuildDate:"1970-01-01T00:00:00Z", GoVersion:"go1.26.5", Compiler:"gc", Platform:"darwin/arm64"}
```

A `virtctl` downloaded from the cluster itself reported the cluster's own build, `v1.7.4`, as the version check under "Download from the cluster" showed.
<!-- ev: virtctl-version-check -->

Drop `--client` to see the server version as well. If the server line is missing or errors, you are not authenticated; go back to Step 6.

## Step 8: Verify everything against the cluster

<!-- ev: step-8-run -->

Run this once. It exercises all three layers: IBM Cloud, OpenShift, and the virtualisation stack.

```bash
echo "--- ibmcloud: the cluster as IBM Cloud sees it ---"
ibmcloud ks cluster get --cluster $cluster_name --output json \
  | jq -r '"state=\(.state)  version=\(.masterKubeVersion)  workers=\(.workerCount)"'

echo "--- ibmcloud: the virtualisation add-on ---"
ibmcloud ks cluster addon ls --cluster $cluster_name

echo "--- oc: nodes ---"
oc get nodes --no-headers | awk '{print $1, $2}'

echo "--- oc: the three pre-installed operators ---"
oc get csv -A --no-headers \
  | awk '{print $2}' | sort -u \
  | grep -E "kubevirt-hyperconverged|nmstate|node-maintenance"

echo "--- virtctl: client and server ---"
virtctl version
```

On a healthy cluster the output looks like this. The add-on list also shows any storage add-ons you ordered with the cluster:

```
--- ibmcloud: the cluster as IBM Cloud sees it ---
state=normal  version=4.21.35_1537_openshift  workers=3
--- ibmcloud: the virtualisation add-on ---
OK
Name                        Version   Required   Health State   Health Status
ibm-storage-operator        1.0       no         normal         Addon Ready. For more info: http://ibm.biz/addon-state (H1500)
openshift-data-foundation   4.21.0    no         normal         Addon Ready. For more info: http://ibm.biz/addon-state (H1500)
openshift-virtualization    4.21      yes        normal         Addon Ready. For more info: http://ibm.biz/addon-state (H1500)
vpc-file-csi-driver         2.0       no         normal         Addon Ready. For more info: http://ibm.biz/addon-state (H1500)
--- oc: nodes ---
kube-...-default-000001da Ready
kube-...-default-0000021e Ready
kube-...-default-000003dc Ready
--- oc: the three pre-installed operators ---
kubernetes-nmstate-operator.4.21.0-202610150841
kubevirt-hyperconverged-operator.v4.21.17
node-maintenance-operator.v5.6.1
--- virtctl: client and server ---
Client Version: version.Info{GitVersion:"1.9.1", ...}
Server Version: version.Info{GitVersion:"v1.7.4", ...}
```

Do not grep for `mtv` here. A version of this check that circulated internally used `grep -E "kubevirt|odf|nmstate|mtv"`. On a stock ROVS cluster the `mtv` term matches nothing, because **IBM does not pre-install the Migration Toolkit for Virtualization**. A reader following that check reads the empty result as a broken cluster.

IBM pre-installs exactly three operators: OpenShift Virtualization, NMState, and Node Maintenance. See [00 -- Understand ROKS and OpenShift Virtualization Service](00-introduction.md) for what each does and [05 -- Understand what the virtualization add-on does on ROVS](05-the-virtualization-addon.md) for how the add-on that owns them behaves. MTV is a normal OperatorHub install you do yourself; see [37 -- Migrate VMware vSphere VMs to ROVS with the MTV operator](37-migrating-vms-with-mtv.md).

`odf` matches if you ordered the cluster with OpenShift Data Foundation, ([35 -- Choose ODF storage classes for VM disks on ROVS](35-vm-storage-with-odf.md)), but it is a storage add-on rather than part of the virtualisation set.

## Work with more than one cluster

The kubeconfig file (`~/.kube/config` by default) holds three things: **clusters** (API endpoints and CA certificates), **users** (credentials), and **contexts** (a named cluster, user and namespace triple).

Contexts are roughly equivalent to saved vCenter connections, or PowerCLI's `$global:DefaultVIServer` (an approximate mapping for orientation, not an IBM statement). They decide which environment your next command lands on.

```bash
oc config get-contexts          # all contexts, current one marked with *
oc config current-context       # just the current one
oc config use-context <name>    # switch
```

### Setting a default namespace

Rather than `-n my-vms` on every command:

```bash
oc config set-context --current --namespace=my-vms
oc project my-vms                    # the OpenShift equivalent, does the same thing
```

This is roughly equivalent to setting a default folder or resource pool in vCenter, so subsequent operations do not need the scope spelled out (an approximate mapping for orientation, not an IBM statement).

## Troubleshooting

### `system:anonymous cannot get resource ...`

You ran `ibmcloud ks cluster config` and stopped. The context has no credentials. Finish Step 6:

```bash
oc login -u apikey -p <your-api-key> --server=$(ibmcloud ks cluster get --cluster $cluster_name --output json | jq -r '.masterURL')
```

### `Unauthorized` on every `oc` command

A console token has expired; they last about 24 hours. Either fetch a new one from **Copy login command** in the console, or switch to the API key route in Step 6, which does not expire.

### `No region targeted` from `ibmcloud is`

```bash
ibmcloud target -r $region
```

### A VPC resource you know exists is not listed

You are almost certainly targeted at the wrong region. Check with `ibmcloud target` and re-target. `ibmcloud is` shows one region at a time and reports an empty list rather than an error.

### `virtctl: server version unavailable`

```bash
oc whoami                                                  # authenticated?
oc get pods -n openshift-cnv -l kubevirt.io=virt-api       # is virt-api up?
```

If `oc whoami` fails, the problem is authentication, not `virtctl`.

### `ibmcloud ks` not found

```bash
ibmcloud plugin install container-service --force
ibmcloud plugin list | grep container-service
```

### Commands landing on the wrong cluster

```bash
oc config current-context
oc config get-contexts
oc config use-context <correct-context>
```

## Key takeaways

Table: Install, authenticate and the common mistake for each tool

| Tool | Install | Authenticate | Gotcha |
|---|---|---|---|
| `ibmcloud` | `brew install --cask ibm-cloud-cli`, or the installer script | `ibmcloud login --apikey` or `--sso` | It is a **cask**, not a formula |
| `ibmcloud ks` | `ibmcloud plugin install container-service` | Inherits the `ibmcloud` session | The package is `container-service`; the command is `ks` |
| `ibmcloud is` | `ibmcloud plugin install vpc-infrastructure` | Inherits the `ibmcloud` session | Hard-fails without `ibmcloud target -r` |
| `oc` | Cluster download, `brew install openshift-cli`, or the OpenShift mirror | `oc login -u apikey -p <key> --server=<masterURL>` | `ks cluster config` alone leaves you anonymous |
| `virtctl` | Download from the cluster's own route | Inherits the `oc` kubeconfig | Its version is KubeVirt's (`v1.7.4`), not OpenShift Virtualization's (`4.21.16`) |

## Where these come from

- [IBM's own installation documentation](https://cloud.ibm.com/docs/cli?topic=cli-install-ibmcloud-cli)

## Next steps

- [04 -- Order a ROVS cluster from the console, CLI or Terraform](04-ordering-a-rovs-cluster.md): if you do not have a cluster yet, this is where the CLI you just installed does its first real job.
- [02 -- Check the nodes and operators of a ROVS cluster](02-exploring-your-cluster.md): what to look at first now that `oc` works.
- [10 -- Understand VPC networking for ROVS on IBM Cloud](10-vpc-networking-overview.md): the VPC layer that `ibmcloud is` manages.
- [90 -- CLI Cheatsheet](90-cli-cheatsheet.md): the command reference this tutorial is the prerequisite for.
