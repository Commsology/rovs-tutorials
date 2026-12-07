# Back up a SQL Server database in a ROVS VM with IBM's agent
<!-- evidence: executed cluster=rovs-prod date=2026-10-22 note="A Windows Server 2022 VM on the pod network ran SQL Server 2022 Developer. IBM Backup and Recovery's backup agent and Connector Agent were installed in the guest and connected to an eu-de instance. The guest was registered as a Windows host with the SQL application, and a native SQL protection group backed up one database three times (full, full, incremental) while a script committed about 400 to 700 rows a second. Each backup was restored over the original database. All three came back ONLINE with 0 DBCC CHECKDB errors, an unchanged checksum on a fixed table and no gaps in the rows written. Not run: restore to another VM, point-in-time restore, log backups, more than one database, a database larger than 220 MB, a VM on a secondary network, PostgreSQL." -->
<!-- style: v1 -->

Install IBM Cloud Backup and Recovery's agent inside a Windows VM on ROVS, back up a SQL Server database under load, and restore it whole from each backup.

This tutorial backs up a SQL Server database that runs in a VM on ROVS, with IBM Cloud Backup and Recovery's
backup agent installed inside the guest. The agent asks SQL Server to make the backup itself. That is
an application-aware backup: the database writes a consistent copy, so a restore does not depend on how
the disk looked at one moment.

This is a different route from the VM backup in [43 -- Back up ROVS VMs with IBM Cloud Backup and Recovery](107-ibm-cloud-backup-and-recovery-for-rovs-vms.md#ibm-cloud-backup-and-recovery).
That route copies the VM's disks from outside, which is a crash-consistent copy: like a disk after a power
cut. In chapter 43, five of nine restores of a busy PostgreSQL VM copied that way (with CSI snapshots off)
came back damaged. By the route in this tutorial, three of three restores of a busy SQL Server database came
back whole. These are different databases, so the two results are not a like-for-like comparison.

Table: The VM backup route compared with the agent-in-the-guest route

| | VM backup (chapter 43) | Agent in the guest (this tutorial) |
|---|---|---|
| What the service sees | The cluster, its namespaces and VMs | One Windows or Linux host, and its database |
| What is copied | The whole VM: definition and disks | The database, through SQL Server's own backup |
| Installed on the cluster | Connector, Velero, data mover, a cluster-admin service account | Nothing |
| IBM's status | Test and proof of concept, `au-syd` only | SQL Server on VPC virtual servers and VMware is documented; inside a ROVS VM it is not mentioned |
| Busy database, restored | 5 of 9 damaged (PostgreSQL, CSI snapshots off) | 3 of 3 whole (SQL Server) |

**IBM does not say that its agent is supported in a VM on ROVS.** IBM lists its database agents for VPC
virtual servers and VMware only
([IBM: Getting started with Backup and Recovery](https://cloud.ibm.com/docs/backup-recovery?topic=backup-recovery-getting-started-backup-recovery)).
This tutorial shows that it works. It does not make it supported.

On the cluster used, a Windows Server 2022 VM on the pod network ran SQL Server 2022 Developer. The agent backed up one database three times and each backup was restored. The result is under [What happened](#what-happened).
<!-- ev: sql-backup-restore -->

![Diagram: SQL Server, a backup agent and a Connector Agent inside a Windows VM on the pod network; the Connector Agent connects out to the Backup and Recovery instance, and nothing is installed on the cluster.](images/77/agent-in-guest.drawio.svg)

[Download the diagram](images/77/agent-in-guest.drawio.svg) to edit it in draw.io.

The diagram shows a Windows VM named `sql` on a ROVS cluster, on the pod network with masquerade, with the guest address `10.0.2.2`. It runs SQL Server 2022 Developer, the backup agent (service `CohesityAgent`) and the Connector Agent (service `ConnectorAgent`), which listens on `127.0.0.1:8080` only. The backup agent asks SQL Server to make the backup. The Connector Agent connects out to the IBM Cloud Backup and Recovery instance at `GUID.REGION.backup-recovery.cloud.ibm.com`. There, the guest is registered as a `kPhysical` source with host type `kWindows` and the application `kSQL`, and a native SQL protection group covers it. Nothing is installed on the cluster for this route.

## Terms used in this tutorial

- **Application-aware backup**: the database writes a consistent copy, so a restore does not depend on how the disk looked at one moment.
- **Crash-consistent copy**: a copy of a VM's disks taken from outside, like a disk after a power cut.
- **Tenant ID**: the identifier of the instance that every command needs, in `extensions.tenant-id` of the instance.
- **Backup agent**: the program (service `CohesityAgent`) that does the backup work on the host.
- **Connector Agent**: the program (service `ConnectorAgent`) that connects the host to your instance. It replaces a separate connector VM, and it connects outwards only.
- **Native protection group**: a protection group in which SQL Server makes the backup through the agent.

## Which databases

IBM documents application-aware backup for SQL Server, Db2 on Linux, SAP HANA, and Oracle on VMware only
([IBM: Getting started](https://cloud.ibm.com/docs/backup-recovery?topic=backup-recovery-getting-started-backup-recovery)).
**PostgreSQL is not offered.** It is not in IBM's list, and the service did not offer it either:

- The instance's web console offered six source types to register: DB2, SAP HANA, Physical,
  Microsoft SQL, Oracle and Kubernetes Cluster. Its agent download offered the Linux and Windows
  agents only.
- The Linux agent (7.3.13) contains scripts for Oracle and none for PostgreSQL. PostgreSQL needs a
  separate PostgreSQL connector package as well as the agent, as IBM's Redpaper on Storage Defender
  shows ([REDP-5730, chapter 6](https://www.redbooks.ibm.com/abstracts/redp5730.html)).
- The service's API does list PostgreSQL, as a source type and as an installer platform. But asking
  it for the PostgreSQL installer returned `Failed to get installer filename for host: PostgreSQL`.
  The Linux installer downloaded from the same service.
- The service's source registration accepts `kPostgres`, and a `kUDA` registration with source type
  `kPostgreSQL`. Both were tried with IBM Storage Defender's PostgreSQL
  connector 7.4.1 installed next to the service's Linux agent (7.3.13) and Connector Agent (7.3.13),
  in an AlmaLinux 9 VM with PostgreSQL 15. The Linux host registered. The PostgreSQL registration
  did not: the service answered `Failed to connect to 10.0.2.2` with `No handler registered for
  CallType=1`, and the Connector Agent's log shows `No specific handler for CallType=1`. The
  service's command line does not offer `kPostgres` at all; only the API does.

So a PostgreSQL backup through IBM's service could not be made. This tutorial does not show a
PostgreSQL backup.
<!-- ev: postgresql-not-offered -->

## Before you begin

- A ROVS cluster with OpenShift Virtualization, and `oc` and `jq`.
- A Windows Server image as a PVC that the cluster can clone. This run used Windows Server 2022, generalised
  with sysprep. See [38 -- Install Windows Server VMs on ROVS with VirtIO and RDP](38-windows-vms.md) for how to make one.
- The IBM Cloud CLI with the `backup-recovery` plug-in, version 1.5.0 or later.
- An IBM Cloud Backup and Recovery instance (plan `premium`), in the same region as the cluster. Steps for
  creating one are in [chapter 43, step 1](107-ibm-cloud-backup-and-recovery-for-rovs-vms.md#1-create-the-service-instance).
  The instance is billed by the GB of backup it holds.
- The VM must reach the internet, or the instance's private endpoint, to download SQL Server and to connect
  the agent. The default pod network did both in this run.

Set these once. The tenant ID is in `extensions.tenant-id` of the instance. **Every command needs it with a
trailing slash.**

```bash
INST=<instance-name>
GUID=$(ibmcloud resource service-instance $INST --output json | jq -r '.[0].guid')
T="$(ibmcloud resource service-instance $INST --output json | jq -r '.[0].extensions["tenant-id"]')/"
REGION=<region>
ibmcloud backup-recovery config set service-url https://$GUID.$REGION.backup-recovery.cloud.ibm.com/v2
ibmcloud backup-recovery config set connector-service-url https://$GUID.$REGION.backup-recovery.cloud.ibm.com
```

The plug-in keeps one service URL for every session on the machine. Set it again when you work with another
instance.

## Step 1: Create the Windows VM

The VM is a clone of the image, with a 60 GiB root disk. 20 GiB is too small for SQL Server's install media
and a database. An answer file sets the administrator password, so that Windows starts with no setup pages.

```bash
NS=<namespace>
oc create ns $NS
```

Write the answer file as `unattend.xml`, with your password in it. Use the example in
[36 -- Configure ROVS VMs on first boot with cloud-init and sysprep](36-cloud-init-and-sysprep.md#basic-windows-sysprep-example). **The Secret key must be `unattend.xml`.** Windows ignores
`autounattend.xml` on a sysprep CD-ROM. The file holds the password in clear text: keep it out of logs and
delete it afterwards.

```bash
oc create secret generic win-sysprep --from-file=unattend.xml=./unattend.xml -n $NS
```

A clone from another namespace needs permission in the image's namespace:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata: {name: allow-clone-<namespace>, namespace: <image-namespace>}
rules:
- apiGroups: ["cdi.kubevirt.io"]
  resources: ["datavolumes/source"]
  resourceNames: ["<image-pvc>"]
  verbs: ["create"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: allow-clone-<namespace>, namespace: <image-namespace>}
subjects:
- {kind: ServiceAccount, name: default, namespace: <namespace>}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role, name: allow-clone-<namespace>}
---
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata: {name: sql, namespace: <namespace>}
spec:
  runStrategy: Always
  instancetype: {name: u1.xlarge}            # 4 vCPU, 16 GiB
  preference: {name: windows.2k22.virtio}
  dataVolumeTemplates:
  - metadata: {name: sql-root}
    spec:
      source:
        pvc: {name: <image-pvc>, namespace: <image-namespace>}
      storage:
        storageClassName: ocs-storagecluster-ceph-rbd-virtualization
        accessModes: [ReadWriteMany]
        volumeMode: Block
        resources: {requests: {storage: 60Gi}}
  template:
    spec:
      domain:
        devices:
          disks:
          - {name: rootdisk, disk: {bus: virtio}}
          - {name: sysprep, cdrom: {bus: sata}}
          interfaces:
          - {name: default, masquerade: {}}
      networks:
      - {name: default, pod: {}}
      volumes:
      - {name: rootdisk, dataVolume: {name: sql-root}}
      - {name: sysprep, sysprep: {secret: {name: win-sysprep}}}
```

```bash
oc apply -f sql-vm.yaml
oc get dv,vmi -n $NS        # the clone took under 4 minutes; the VM was Running soon after
```

On the cluster used, the clone took under 4 minutes, and the VM was Running soon after.
<!-- ev: clone-time -->

### Run commands in the guest without a network login

Every guest command in this tutorial was run through the QEMU guest agent. That needs no RDP, no SSH and no
Service in front of the VM. This helper sends a PowerShell command and prints its output:

```bash
#!/bin/bash
# wx.sh '<powershell command>' [timeout seconds]   runs in VM $VM in namespace $NS, as SYSTEM
POD=$(oc get pod -n $NS -l kubevirt.io=virt-launcher,vm.kubevirt.io/name=$VM -o name | head -1)
DOM="${NS}_${VM}"
B64=$(printf "%s" "\$ProgressPreference='SilentlyContinue'; $1" | iconv -t UTF-16LE | base64)
REQ=$(jq -cn --arg c "$B64" '{execute:"guest-exec",arguments:{path:"powershell.exe",
      arg:["-NoProfile","-NonInteractive","-EncodedCommand",$c],"capture-output":true}}')
PID=$(oc exec -n $NS $POD -c compute -- virsh qemu-agent-command "$DOM" "$REQ" | jq -r .return.pid)
for i in $(seq 1 ${2:-60}); do
  R=$(oc exec -n $NS $POD -c compute -- virsh qemu-agent-command "$DOM" \
      "{\"execute\":\"guest-exec-status\",\"arguments\":{\"pid\":$PID}}")
  [ "$(echo "$R" | jq -r .return.exited)" = true ] && break; sleep 1
done
echo "$R" | jq -r '.return["out-data"] // empty' | base64 -d
```

```bash
export NS VM=sql
./wx.sh 'hostname; (Get-NetIPAddress -AddressFamily IPv4 | ? IPAddress -ne "127.0.0.1").IPAddress'
# WIN-72T90HML0DB
# 10.0.2.2          <- the guest's address behind masquerade. The agent is registered on this address.
```

Grow the C: partition to fill the 60 GiB disk:

```bash
./wx.sh 'Resize-Partition -DriveLetter C -Size (Get-PartitionSupportedSize -DriveLetter C).SizeMax; (Get-Partition -DriveLetter C).Size'
# 63450365440
```

## Step 2: Install SQL Server

SQL Server 2022 **Developer** edition is free for test use and needs no licence key. Do not use it for
production. The ISO downloaded in 5 seconds:

```bash
./wx.sh 'New-Item -ItemType Directory -Force C:\sql | Out-Null
Invoke-WebRequest -UseBasicParsing -OutFile C:\sql\SQLServer2022-x64-ENU-Dev.iso `
  -Uri https://download.microsoft.com/download/3/8/d/38de7036-2433-4207-8eae-06e247e17b25/SQLServer2022-x64-ENU-Dev.iso
(Get-Item C:\sql\SQLServer2022-x64-ENU-Dev.iso).Length' 600
# 1163053056
```

Setup runs as a scheduled task as `SYSTEM`. On a VPC virtual server, setup failed from an SSH
session with `Access is denied`, and the scheduled task worked. The switch
`/IACCEPTSQLSERVERLICENSETERMS` accepts Microsoft's licence terms.

```bash
./wx.sh '@"
`$m = Mount-DiskImage -ImagePath C:\sql\SQLServer2022-x64-ENU-Dev.iso -PassThru
`$dl = (`$m | Get-Volume).DriveLetter
`$p = Start-Process -FilePath "`${dl}:\setup.exe" -Wait -PassThru -ArgumentList "/Q","/ACTION=Install",
  "/IACCEPTSQLSERVERLICENSETERMS","/UPDATEENABLED=0","/FEATURES=SQLENGINE","/INSTANCENAME=MSSQLSERVER",
  "/TCPENABLED=1","/SQLSYSADMINACCOUNTS=BUILTIN\Administrators"
"exit " + `$p.ExitCode | Out-File C:\sql\inst.log
"@ | Out-File -Encoding ascii C:\sql\inst.ps1
schtasks /Create /TN sqlinst /TR "powershell -NoProfile -ExecutionPolicy Bypass -File C:\sql\inst.ps1" /SC ONCE /ST 00:00 /RU SYSTEM /RL HIGHEST /F
schtasks /Run /TN sqlinst'
```

Wait for `C:\sql\inst.log`. On the cluster used, it said `exit 0` after **2 minutes 44 seconds**, and the `MSSQLSERVER`
service was `Running`.
<!-- ev: install-time -->

## Step 3: Make a test database you can check

SQL's command-line tools are not installed, so a small PowerShell function runs each statement. Save it in
the guest as `C:\sql\q.ps1`:

```powershell
function Q($sql){ $c=New-Object System.Data.SqlClient.SqlConnection "Server=localhost;Integrated Security=True;TrustServerCertificate=True"
  $c.Open(); $k=$c.CreateCommand(); $k.CommandTimeout=600; $k.CommandText=$sql; $r=$k.ExecuteReader(); $o=@()
  do { while($r.Read()){ $v=@(); for($i=0;$i -lt $r.FieldCount;$i++){$v+=$r.GetValue($i)}; $o+=($v -join ",") } } while($r.NextResult())
  $c.Close(); $o }
```

The database has two tables. `items` is filled once and never changes: its checksum must survive every
restore. `writes` is filled by a script during each backup, one row per transaction, numbered 1, 2, 3 and so
on: after a restore its numbers must have no gaps.

```powershell
. C:\sql\q.ps1
Q "CREATE DATABASE labdb"
Q "ALTER DATABASE labdb SET RECOVERY FULL"
Q "USE labdb; CREATE TABLE dbo.items(id int IDENTITY PRIMARY KEY, payload nvarchar(200) NOT NULL)"
Q "USE labdb; CREATE TABLE dbo.writes(seq bigint PRIMARY KEY, at datetime2 NOT NULL DEFAULT SYSUTCDATETIME(), payload nvarchar(200) NOT NULL)"
Q "USE labdb; INSERT dbo.items(payload) SELECT TOP (100000) CONVERT(nvarchar(200), NEWID()) + REPLICATE('x',100) FROM sys.all_objects a CROSS JOIN sys.all_objects b"
Q "USE labdb; SELECT COUNT(*), CHECKSUM_AGG(BINARY_CHECKSUM(id,payload)) FROM dbo.items" | Out-File C:\sql\labdb-before.txt
# 100000,-790783947      (yours will differ: the rows hold random text)
```

The backup agent runs as `LocalSystem`, so **that login must be a SQL Server `sysadmin`**:

```powershell
Q "IF SUSER_ID('NT AUTHORITY\SYSTEM') IS NULL CREATE LOGIN [NT AUTHORITY\SYSTEM] FROM WINDOWS"
Q "ALTER SERVER ROLE sysadmin ADD MEMBER [NT AUTHORITY\SYSTEM]"
Q "SELECT IS_SRVROLEMEMBER('sysadmin','NT AUTHORITY\SYSTEM')"     # 1
```

## Step 4: Install the backup agent and the Connector Agent

Two programs go into the guest, the backup agent and the Connector Agent (see Terms used in this tutorial).

Download both on your workstation:

```bash
ibmcloud backup-recovery agent-download --xibm-tenant-id $T --platform kWindows --output-file win-agent.exe
TOK=$(ibmcloud iam oauth-tokens --output json | jq -r .iam_token)
curl -s -o connector_agent_installer.exe -H "Authorization: $TOK" -H "X-IBM-Tenant-ID: $T" \
  "https://$GUID.$REGION.backup-recovery.cloud.ibm.com/v2/connector-agents/download/kWindows"
# 21,952,176 and 75,942,400 bytes (agent 7.3.13)
```

To get them into the guest without a network login, serve them from a pod in the same namespace, and fetch
them from the guest:

```bash
oc run files -n $NS --image=registry.access.redhat.com/ubi9/python-311 --restart=Never \
  --command -- python3 -m http.server 8000 --directory /tmp
oc wait pod/files -n $NS --for=condition=Ready
oc cp win-agent.exe $NS/files:/tmp/win-agent.exe
oc cp connector_agent_installer.exe $NS/files:/tmp/connector_agent_installer.exe
IP=$(oc get pod files -n $NS -o jsonpath='{.status.podIP}')
./wx.sh "foreach(\$f in 'win-agent.exe','connector_agent_installer.exe'){ Invoke-WebRequest -UseBasicParsing http://${IP}:8000/\$f -OutFile C:\sql\\\$f }" 300
oc delete pod files -n $NS
```

Install both, silently:

```bash
./wx.sh 'Start-Process C:\sql\win-agent.exe -ArgumentList "/type=onlyagent","/ACCEPTEULA=yes","/verysilent" -Wait
"y" | & C:\sql\connector_agent_installer.exe -install
Get-Service CohesityAgent,ConnectorAgent | Select Name,Status' 400
# CohesityAgent  Running
# ConnectorAgent Running     (it listens on 127.0.0.1:8080 only)
```

**Claim the Connector Agent.** The claim gives it to your instance. The registration token is a secret:
never print it, and delete the file inside the guest after the claim.

```bash
TOKEN=$(ibmcloud backup-recovery connector-agent config-get --xibm-tenant-id $T --output json | jq -r .registrationToken)
CJ=$(jq -nc --arg t "$TOKEN" '{registrationToken:$t,connectionName:"<connection-name>",joinExistingConnection:false}')
./wx.sh "Set-Content C:\sql\claim.json '$CJ' -Encoding ascii
\$r = Invoke-WebRequest -UseBasicParsing -Method POST -ContentType 'application/json' -InFile C:\sql\claim.json -Uri http://localhost:8080/v1/connector-agents/registration
Remove-Item C:\sql\claim.json; '{0} {1}' -f \$r.StatusCode, \$r.Headers['X-Registration-Status']"
# 204 registered
unset TOKEN CJ
```

```bash
ibmcloud backup-recovery connector-agent list --tenant-id $T --xibm-tenant-id $T --output json \
  | jq -c '.connectorAgents[] | {connectionId, connectionName, connected: .connectivityStatus.isConnected}'
# {"connectionId":"5371137326050820591","connectionName":"<connection-name>","connected":true}
```

It showed as connected at the first check, a few seconds after the claim. Keep the `connectionId`.

## Step 5: Register SQL Server

Register the guest as a Windows host, on its own address (`10.0.2.2` behind masquerade), with the SQL
application. **Use `forceRegister`.** In tests on a VPC virtual server, adding SQL to an existing registration
returned success and registered nothing.

```bash
C=<connectionId>
ibmcloud backup-recovery protection-source register --environment kPhysical --xibm-tenant-id $T \
  --data-source-connection-id $C --output json \
  --physical-params '{"endpoint":"10.0.2.2","hostType":"kWindows","physicalType":"kHost","applications":["kSQL"],"forceRegister":true}' \
  | jq -c '{id, physicalParams}'
# {"id":452,"physicalParams":{"endpoint":"10.0.2.2","hostType":"kWindows","physicalType":"kHost"}}
```

Check it. The four checks show `kPass`:

```bash
TOK=$(ibmcloud iam oauth-tokens --output json | jq -r .iam_token)
API=https://$GUID.$REGION.backup-recovery.cloud.ibm.com/irisservices/api/v1/public
curl -s "$API/protectionSources/registrationInfo?ids=<source-id>" -H "Authorization: $TOK" -H "X-IBM-Tenant-ID: $T" \
  | jq -c '.rootNodes[].registrationInfo.registeredAppsInfo[] | [.hostSettingsCheckResults[] | "\(.checkType)=\(.resultType)"]'
# ["kAreSQLInstancesRunning=kPass","kCheckServiceLoginsConfig=kPass","kIsAgentRunning=kPass","kCheckSQLDiskSpace=kPass"]
```

Find the database's ID. The CLI cannot read a Windows host's source tree, so use the API:

```bash
curl -s "$API/protectionSources?environments=kSQL&allUnderHierarchy=true" -H "Authorization: $TOK" -H "X-IBM-Tenant-ID: $T" \
  | jq -c '[.. | objects | select(has("protectionSource")) | .protectionSource | select(.environment=="kSQL") | {id,name}]'
# [..., {"id":455,"name":"MSSQLSERVER/labdb"}]
```

The registration had finished at the first check, 13 seconds after the command.
<!-- ev: registration-time -->

## Step 6: Create a policy and a protection group

The group is native: SQL Server makes the backup through the agent. It is paused, so it runs only when
you start it.

```bash
P=$(ibmcloud backup-recovery protection-policy create --xibm-tenant-id $T --name <policy-name> --output json \
  --backup-policy '{"regular":{"incremental":{"schedule":{"unit":"Days","daySchedule":{"frequency":1}}},"primaryBackupTarget":{"useDefaultBackupTarget":true},"retention":{"unit":"Days","duration":7}}}' \
  | jq -r .id)
G=$(ibmcloud backup-recovery protection-group create --xibm-tenant-id $T --environment kSQL --name <group-name> \
  --policy-id $P --is-paused --output json \
  --mssql-params '{"protectionType":"kNative","nativeProtectionTypeParams":{"objects":[{"id":<database-id>}],"numStreams":3,"backupSystemDbs":false,"fullBackupsCopyOnly":false,"userDbBackupPreferenceType":"kBackupAllDatabases"}}' \
  | jq -r .id)
```

## Step 7: Back up while the database is busy

This script commits one row at a time into `writes`, as fast as it can, until a file `C:\sql\stop`
exists. Every 5 seconds it logs the last number committed. Save it in the guest as `C:\sql\load.ps1`:

```powershell
$c = New-Object System.Data.SqlClient.SqlConnection "Server=localhost;Database=labdb;Integrated Security=True;TrustServerCertificate=True"
$c.Open(); $k = $c.CreateCommand()
$k.CommandText = "SELECT ISNULL(MAX(seq),0) FROM dbo.writes"; $seq = [long]$k.ExecuteScalar()
$k.CommandText = "INSERT dbo.writes(seq, payload) VALUES (@s, REPLICATE('w',150))"
$p = $k.Parameters.Add("@s", [System.Data.SqlDbType]::BigInt); $t0 = Get-Date
while (-not (Test-Path C:\sql\stop)) {
  $seq++; $p.Value = $seq; [void]$k.ExecuteNonQuery()
  if (((Get-Date) - $t0).TotalSeconds -ge 5) { "$(Get-Date -Format o) $seq" | Add-Content C:\sql\load.log; $t0 = Get-Date }
}
"$(Get-Date -Format o) $seq stopped" | Add-Content C:\sql\load.log
```

Start it as a task, so that it keeps running after the guest command returns:

```bash
./wx.sh 'schtasks /Create /TN sqlload /TR "powershell -NoProfile -ExecutionPolicy Bypass -File C:\sql\load.ps1" /SC ONCE /ST 00:00 /RU SYSTEM /RL HIGHEST /F
schtasks /Run /TN sqlload; Start-Sleep 20; Get-Content C:\sql\load.log'
# ... 4208
# ... 6336       <- about 420 commits a second
```

Start a backup while it runs. `kRegular` follows the policy (the first run is full, later runs are
incremental). `kFull` forces a full one.

```bash
ibmcloud backup-recovery protection-group-run create --id $G --run-type kRegular --xibm-tenant-id $T
ibmcloud backup-recovery protection-group-run list --id $G --xibm-tenant-id $T --include-object-details --output json \
  | jq -c '.runs[0].objects[] | {n:.object.name, a:(.archivalInfo.archivalTargetResults[0] | {status, snapshotId, bytesRead:.stats.bytesRead})}'
# {"n":"10.0.2.2","a":{"status":"SucceededWithWarning",...}}
# {"n":"MSSQLSERVER/labdb","a":{"status":"Succeeded","snapshotId":"eyJh...","bytesRead":54648832}}
```

The database object is the one that counts. The host object said `SucceededWithWarning` on two of the three
runs, with no message. The same happened on a VPC virtual server.
<!-- ev: succeeded-with-warning -->

## Step 8: Restore the database and check it

Stop the load, then drop the database, so the restore cannot be mistaken for the old copy:

```bash
./wx.sh '. C:\sql\q.ps1; New-Item C:\sql\stop -Force | Out-Null; Start-Sleep 3
Q "ALTER DATABASE labdb SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE labdb"'
```

Restore the snapshot over the original database:

```bash
SNAP=<snapshotId of the labdb object>
jq -n --arg s "$SNAP" '{recoverAppParams:[{snapshotId:$s, targetEnvironment:"kSQL", sqlTargetParams:{recoverToNewSource:false,
  originalSourceConfig:{overwritingPolicy:"Overwrite", captureTailLogs:false, withNoRecovery:false}}}], recoveryAction:"RecoverApps"}' > rec.json
ibmcloud backup-recovery recovery create --name <restore-name> --snapshot-environment kSQL --xibm-tenant-id $T --mssql-params @rec.json
ibmcloud backup-recovery recovery list --xibm-tenant-id $T --output json | jq -r '.recoveries[] | select(.name=="<restore-name>") | .status'
# Running, then Succeeded
```

Check the restored database. Save this as `C:\sql\verify.ps1` and run it with `./wx.sh '& C:\sql\verify.ps1' 300`:

```powershell
. C:\sql\q.ps1
"state:    " + (Q "SELECT state_desc FROM sys.databases WHERE name=N'labdb'")
$e = Q "SET NOCOUNT ON; CREATE TABLE #r(Error int, Level int, State int, MessageText nvarchar(2048), RepairLevel nvarchar(64), Status int, DbId int, DbFragId int, ObjectId int, IndexId int, PartitionId bigint, AllocUnitId bigint, RidDbId int, RidPruId int, [File] int, Page int, Slot int, RefDbId int, RefPruId int, RefFile int, RefPage int, RefSlot int, Allocation int); INSERT #r EXEC('DBCC CHECKDB(N''labdb'') WITH TABLERESULTS, NO_INFOMSGS, ALL_ERRORMSGS'); SELECT COUNT(*) FROM #r"
"checkdb:  $e errors"
"items:    before " + (Get-Content C:\sql\labdb-before.txt) + "  after " + (Q "USE labdb; SELECT COUNT(*), CHECKSUM_AGG(BINARY_CHECKSUM(id,payload)) FROM dbo.items")
$w = (Q "USE labdb; SELECT COUNT(*), ISNULL(MAX(seq),0), ISNULL(MIN(seq),0) FROM dbo.writes") -split ","
"writes:   rows $($w[0])  min $($w[2])  max $($w[1])  gaps " + ([long]$w[1] - [long]$w[2] + 1 - [long]$w[0])
```

```
state:    ONLINE
checkdb:  0 errors
items:    before 100000,-790783947  after 100000,-790783947
writes:   rows 20520  min 1  max 20520  gaps 0
```

A restore is expected to lose the rows written after the backup. It must not lose rows in the middle.

### Before the next backup: point the group at the new database

**A restore gives the database a new ID in the service** (here 455 became 459). The group still points at
the old ID, so its next run protects nothing and says only `SucceededWithWarning`. Refresh the source, find
the new ID, and update the group:

```bash
curl -s -X POST "$API/protectionSources/refresh/<source-id>" -H "Authorization: $TOK" -H "X-IBM-Tenant-ID: $T"
# then list the kSQL sources again, as in step 5, until labdb shows a new id (it did at the next check here)
ibmcloud backup-recovery protection-group update --xibm-tenant-id $T --id $G --environment kSQL --name <group-name> \
  --policy-id $P --is-paused \
  --mssql-params '{"protectionType":"kNative","nativeProtectionTypeParams":{"objects":[{"id":<new-database-id>}],"numStreams":3,"backupSystemDbs":false,"fullBackupsCopyOnly":false,"userDbBackupPreferenceType":"kBackupAllDatabases"}}'
```

## What happened

<!-- ev: sql-backup-restore -->

On the cluster used, one database, 150 to 220 MB, on a VM on the pod network, was backed up three times. Each backup was taken while the load script ran.
<!-- ev: sql-backup-restore-detail -->

Table: Backup size and timing for each of the three runs

| Run | Type | Backup started (UTC) | Database copy took | Read |
|---|---|---|---|---|
| 1 | first (full) | 06:09:43 | 10 s | 54.6 MB |
| 2 | full | 06:13:02 | 5 s | 63.0 MB |
| 3 | incremental | 06:14:02 | 2 s | 25.3 MB |

Table: Restore result for each of the three runs

| Run | Writes per second during the database copy | Restore took | Restored copy |
|---|---|---|---|
| 1 | about 420 | 30 s | `ONLINE`, 0 `CHECKDB` errors, checksum equal, rows 1 to 20,520, no gaps |
| 2 | about 450 | 27 s | the same, rows 1 to 46,031, no gaps |
| 3 | about 390 | 51 s | the same, rows 1 to 69,626, no gaps |

In every run, the last row restored matched the time the database copy started, at the write rate in the log.
So each restore was a whole copy of the database at the start of its backup.

Run 3 was an incremental backup taken after run 2's full one. It was restored after run 2's restore had been
checked.

## Clean up

In this order: the protection group with its snapshots, the source registration, the Connector Agent's
connection, then the VM and its namespace, and the clone permission in the image's namespace. The order for
the service objects, and how to delete the instance itself, are in
[76 -- Delete an IBM Cloud Backup and Recovery instance](76-delete-a-backup-and-recovery-instance.md).

```bash
oc delete role,rolebinding allow-clone-<namespace> -n <image-namespace>
oc delete ns <namespace>
```

Removing a registration of this kind does not touch the cluster: nothing was installed there. Removing a
**cluster** registration does, as [43 -- Back up ROVS VMs with IBM Cloud Backup and Recovery](107-ibm-cloud-backup-and-recovery-for-rovs-vms.md#removing-a-clusters-registration-deletes-the-velero-crds-even-oadps)
shows.

## Next steps

- [43 -- Protect ROVS VMs with snapshots and pick a backup tool](43-backup-and-snapshots.md): compare the other ways to back up VMs.
- [107 -- Back up ROVS VMs with IBM Cloud Backup and Recovery](107-ibm-cloud-backup-and-recovery-for-rovs-vms.md): set up the IBM Cloud Backup and Recovery service itself.

## Where these come from

- [IBM: Getting started with Backup and Recovery](https://cloud.ibm.com/docs/backup-recovery?topic=backup-recovery-getting-started-backup-recovery)
- [REDP-5730, chapter 6](https://www.redbooks.ibm.com/abstracts/redp5730.html)
