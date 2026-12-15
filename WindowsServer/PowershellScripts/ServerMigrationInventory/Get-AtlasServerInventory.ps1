#requires -Version 5.1
<#
.SYNOPSIS
Collects local Windows, IIS, and Atlas migration inventory.

.DESCRIPTION
Writes a JSON report to a new folder under OutputDirectory. Uses read-only
Windows APIs and optional fixed SQL SELECT queries under Windows Authentication.
Run locally in Windows PowerShell 5.1. Use 64-bit PowerShell on 64-bit Windows.

.PARAMETER EnvironmentLabel
Label written to the report, such as Ares-Dev or ILLiad-Prod.

.PARAMETER OutputDirectory
Local directory for reports. It defaults to AtlasInventory in your TEMP folder.
Use a folder with permissions appropriate for internal infrastructure records.

.PARAMETER IncludeLocalSql
Query running local SQL Database Engine instances over shared memory.

.PARAMETER SqlEndpoint
Also query explicitly named TCP endpoints using host,port and validated TLS.
The certificate must be trusted and match the hostname you supply.
#>
[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()]
    [string]$EnvironmentLabel = 'Unspecified',

    [ValidateNotNullOrEmpty()]
    [string]$OutputDirectory = (Join-Path -Path $env:TEMP -ChildPath 'AtlasInventory'),

    [switch]$IncludeLocalSql,

    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9.-]*,[0-9]{1,5}$')]
    [string[]]$SqlEndpoint = @()
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

if ($env:OS -ne 'Windows_NT' -or $PSVersionTable.PSEdition -ne 'Desktop') {
    throw 'Run this script in Windows PowerShell 5.1 on the server.'
}
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    throw 'Use 64-bit Windows PowerShell on this server.'
}
foreach ($endpoint in $SqlEndpoint) {
    $port = [int]($endpoint.Split(',')[1])
    if ($port -lt 1 -or $port -gt 65535) {
        throw "Invalid TCP port in SQL endpoint '$endpoint'."
    }
}

$resolvedOutput = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if ($resolvedOutput -notmatch '^[A-Za-z]:\\' -or
    [System.IO.DriveInfo]::new($resolvedOutput.Substring(0, 3)).DriveType -ne [System.IO.DriveType]::Fixed) {
    throw 'Specify an output directory on a fixed local drive.'
}

$atlasPattern = '(?i)ILLiad|\bAres\b|Atlas\s+Systems|AtlasSQLAlias'
$servicePattern = '(?i)illiad|\bares\b|^ares(?=system|web|api|service|manager)|atlas\s*systems|^MSSQL(?:SERVER|\$.*|FDLauncher.*|Launchpad.*)|^SQL(?:SERVERAGENT|Agent\$.*|Browser|Writer|TELEMETRY.*)|^AmazonSSMAgent$|^W3SVC$|^WAS$|^SMTPSVC$'
$productPattern = "$atlasPattern|SQL Server|\.NET|ASP\.NET|Visual C\+\+|Web Deploy"
$findings = [System.Collections.Generic.List[object]]::new()

function Add-CollectionNote {
    param([string]$Section, [string]$Message)
    $findings.Add([pscustomobject]@{ Section = $Section; Message = $Message })
}

function Add-CollectionError {
    param([string]$Section, [System.Management.Automation.ErrorRecord]$Failure)
    $cause = $Failure.Exception.GetBaseException()
    $message = "Collection failed ($($cause.GetType().Name), $($Failure.CategoryInfo.Category))."
    if ($cause -is [System.Data.SqlClient.SqlException]) {
        $message = "SQL collection failed (SQL error $($cause.Number)). Check connectivity, certificate trust, and metadata permissions as applicable."
    }
    Add-CollectionNote $Section $message
}

function Get-ServiceExecutable {
    param([string]$CommandLine)
    if ($CommandLine -match '^\s*(?:"(?<file>[^"]+\.exe)"|(?<file>[^"]+?\.exe)(?=\s|$))') {
        $path = [Environment]::ExpandEnvironmentVariables($Matches['file'])
        if ($path -match '^(?:[A-Za-z]:\\|\\\\)[^:<>"|?*/\r\n]+\.exe$') {
            $path
        }
    }
}

function Get-InstalledProducts {
    param([string]$RegistryPath, [string]$RegistryView)
    if (-not (Test-Path -LiteralPath $RegistryPath)) { return }
    foreach ($entry in Get-ItemProperty -Path "$RegistryPath\*") {
        $name = $entry.PSObject.Properties['DisplayName']
        if ($null -ne $name -and $name.Value -match $productPattern) {
            $entry | Select-Object DisplayName, DisplayVersion, Publisher, InstallLocation,
                @{Name = 'RegistryView'; Expression = { $RegistryView }}
        }
    }
}

function Get-IisInventory {
    $assembly = Join-Path $env:windir 'System32\inetsrv\Microsoft.Web.Administration.dll'
    if (-not (Test-Path -LiteralPath $assembly)) {
        Add-CollectionNote 'IIS' 'IIS management assembly is unavailable. Check IIS Manager on web hosts.'
        return
    }

    Add-Type -Path $assembly
    $manager = [Microsoft.Web.Administration.ServerManager]::new()
    try {
        $sites = foreach ($site in $manager.Sites) {
            $applications = foreach ($app in $site.Applications) {
                [pscustomobject]@{
                    Path = $app.Path
                    Pool = $app.ApplicationPoolName
                    Directories = @(
                        $app.VirtualDirectories | Select-Object Path,
                            @{Name = 'PhysicalPath'; Expression = { [Environment]::ExpandEnvironmentVariables($_.PhysicalPath) }}
                    )
                }
            }
            $bindings = foreach ($binding in $site.Bindings) {
                $thumbprint = $null
                $store = $null
                $flags = $null
                if ($binding.Protocol -eq 'https') {
                    try {
                        if ($binding.CertificateHash) {
                            $thumbprint = [BitConverter]::ToString($binding.CertificateHash).Replace('-', '')
                        }
                        $store = $binding.CertificateStoreName
                        $flags = [string]$binding.SslFlags
                    }
                    catch { Add-CollectionError "IIS HTTPS binding on $($site.Name)" $_ }
                }
                [pscustomobject]@{
                    Protocol = $binding.Protocol
                    Address = $binding.BindingInformation
                    CertificateStore = $store
                    Thumbprint = $thumbprint
                    SslFlags = $flags
                }
            }
            [pscustomobject]@{
                Name = $site.Name
                Id = $site.Id
                State = [string]$site.State
                Bindings = @($bindings)
                Applications = @($applications)
            }
        }
        $pools = foreach ($pool in $manager.ApplicationPools) {
            [pscustomobject]@{
                Name = $pool.Name
                State = [string]$pool.State
                Runtime = $pool.ManagedRuntimeVersion
                Pipeline = [string]$pool.ManagedPipelineMode
                Enable32Bit = $pool.Enable32BitAppOnWin64
                IdentityType = [string]$pool.ProcessModel.IdentityType
                CustomIdentity = $pool.ProcessModel.UserName
            }
        }
        [pscustomobject]@{ Sites = @($sites); Pools = @($pools) }
    }
    finally { $manager.Dispose() }
}

function Read-SqlRows {
    param([System.Data.SqlClient.SqlConnection]$Connection, [string]$Query)

    $command = $Connection.CreateCommand()
    try {
        $command.CommandText = $Query
        $command.CommandTimeout = 15
        $reader = $command.ExecuteReader()
        try {
            while ($reader.Read()) {
                $row = [ordered]@{}
                for ($column = 0; $column -lt $reader.FieldCount; $column++) {
                    $value = $null
                    if (-not $reader.IsDBNull($column)) {
                        $value = $reader.GetValue($column)
                        if ($value -is [datetime]) {
                            $value = $value.ToString('yyyy-MM-ddTHH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
                        }
                    }
                    $row[$reader.GetName($column)] = $value
                }
                [pscustomobject]$row
            }
        }
        finally { $reader.Dispose() }
    }
    finally { $command.Dispose() }
}

$sqlQueries = [ordered]@{
    Instance = @'
SELECT CAST(SERVERPROPERTY('ServerName') AS nvarchar(128)) AS server_name,
       CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(128)) AS product_version,
       CAST(SERVERPROPERTY('ProductLevel') AS nvarchar(128)) AS product_level,
       CAST(SERVERPROPERTY('Edition') AS nvarchar(128)) AS edition,
       CAST(SERVERPROPERTY('Collation') AS nvarchar(128)) AS collation,
       CAST(SERVERPROPERTY('IsIntegratedSecurityOnly') AS int) AS windows_auth_only,
       CAST(SERVERPROPERTY('IsClustered') AS int) AS is_clustered,
       CAST(SERVERPROPERTY('IsHadrEnabled') AS int) AS is_hadr_enabled,
       HAS_PERMS_BY_NAME(NULL, NULL, 'VIEW ANY DATABASE') AS can_view_any_database,
       CAST(CONNECTIONPROPERTY('net_transport') AS nvarchar(40)) AS connection_transport,
       CAST(CONNECTIONPROPERTY('local_tcp_port') AS int) AS connection_tcp_port;
'@
    Databases = @'
SELECT name, compatibility_level, collation_name, state_desc, recovery_model_desc,
       is_read_only, is_encrypted, is_cdc_enabled, is_published, is_merge_published,
       is_distributor, is_broker_enabled
FROM sys.databases
WHERE database_id > 4
ORDER BY name;
'@
    DatabaseFiles = @'
SELECT d.name AS database_name, f.name AS logical_name, f.type_desc, f.physical_name,
       CAST(f.size / 128.0 AS decimal(16,2)) AS size_mb
FROM sys.master_files AS f
JOIN sys.databases AS d ON d.database_id = f.database_id
WHERE d.database_id > 4
ORDER BY d.name, f.file_id;
'@
    InstanceSettings = @'
SELECT name, CAST(value_in_use AS int) AS value_in_use
FROM sys.configurations
WHERE name IN ('max server memory (MB)', 'min server memory (MB)',
               'max degree of parallelism', 'cost threshold for parallelism')
ORDER BY name;
'@
    BackupHistory = @'
SELECT b.database_name,
       MAX(CASE WHEN b.type = 'D' AND b.is_copy_only = 0 THEN b.backup_finish_date END) AS last_full,
       MAX(CASE WHEN b.type = 'D' AND b.is_copy_only = 1 THEN b.backup_finish_date END) AS last_copy_only_full,
       MAX(CASE WHEN b.type = 'I' THEN b.backup_finish_date END) AS last_differential,
       MAX(CASE WHEN b.type = 'L' THEN b.backup_finish_date END) AS last_log
FROM msdb.dbo.backupset AS b
JOIN sys.databases AS d ON d.name = b.database_name COLLATE DATABASE_DEFAULT
WHERE b.backup_finish_date >= DATEADD(day, -90, GETDATE())
  AND d.database_id > 4 AND b.type IN ('D', 'I', 'L')
GROUP BY b.database_name
ORDER BY b.database_name;
'@
    AgentJobs = @'
SELECT name, enabled
FROM msdb.dbo.sysjobs
ORDER BY name;
'@
    LinkedServers = @'
SELECT name, product, provider
FROM sys.servers
WHERE is_linked = 1
ORDER BY name;
'@
}

function Get-SqlInventory {
    param([string]$DataSource, [bool]$Encrypt)

    $result = [ordered]@{ DataSource = $DataSource; Connected = $false; QueryStatus = [ordered]@{} }
    $connection = $null
    try {
        # PowerShell treats the builder as a dictionary. Use SqlClient's connection-string keywords.
        $builder = [System.Data.SqlClient.SqlConnectionStringBuilder]::new()
        $builder['Data Source'] = $DataSource
        $builder['Initial Catalog'] = 'master'
        $builder['Integrated Security'] = $true
        $builder['Encrypt'] = $Encrypt
        $builder['TrustServerCertificate'] = $false
        $builder['Connect Timeout'] = 5
        $builder['Pooling'] = $false
        $builder['Application Name'] = 'Atlas Server Inventory'
        $connection = [System.Data.SqlClient.SqlConnection]::new($builder.ToString())
        $connection.Open()
        $result.Connected = $true
        foreach ($section in $sqlQueries.Keys) {
            try {
                $result[$section] = @(Read-SqlRows $connection $sqlQueries[$section])
                $result.QueryStatus[$section] = 'Completed'
            }
            catch {
                $result[$section] = @()
                $result.QueryStatus[$section] = 'Failed'
                Add-CollectionError "SQL $DataSource $section" $_
            }
        }
    }
    catch { Add-CollectionError "SQL $DataSource connection" $_ }
    finally {
        if ($null -ne $connection) { $connection.Dispose() }
    }
    [pscustomobject]$result
}

$report = [ordered]@{
    SchemaVersion = 1
    Environment = $EnvironmentLabel
    ComputerName = $env:COMPUTERNAME
    CollectedUtc = [DateTime]::UtcNow.ToString('o')
    Windows = $null
    NetworkAdapters = @()
    Volumes = @()
    Features = @()
    InstalledProducts = @()
    Services = @()
    SqlRegistryInstances = @()
    SqlEngineListeners = @()
    ScheduledTasks = @()
    Iis = $null
    Certificates = @()
    SqlInspectionRequested = [bool]($IncludeLocalSql -or $SqlEndpoint.Count -gt 0)
    Sql = @()
    CollectionNotes = @()
}

try {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $computer = Get-CimInstance -ClassName Win32_ComputerSystem
    $framework = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -ErrorAction SilentlyContinue
    $frameworkRelease = $null
    if ($null -ne $framework -and $null -ne $framework.PSObject.Properties['Release']) {
        $frameworkRelease = $framework.Release
    }

    $report.Windows = [pscustomobject]@{
        Caption = $os.Caption
        Version = $os.Version
        Build = $os.BuildNumber
        Architecture = $os.OSArchitecture
        LastBoot = $os.LastBootUpTime.ToString('o')
        LogicalProcessors = $computer.NumberOfLogicalProcessors
        MemoryGiB = [Math]::Round($computer.TotalPhysicalMemory / 1GB, 2)
        DomainJoined = $computer.PartOfDomain
        DomainOrWorkgroup = $computer.Domain
        NetFramework4Release = $frameworkRelease
    }
}
catch { Add-CollectionError 'Windows' $_ }

try {
    $report.NetworkAdapters = @(Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -Filter 'IPEnabled = TRUE' |
        Select-Object Description, IPAddress, IPSubnet, DefaultIPGateway, DNSServerSearchOrder)
}
catch { Add-CollectionError 'Network adapters' $_ }

try {
    $report.Volumes = @(Get-CimInstance -ClassName Win32_Volume -Filter 'DriveType = 3' |
        Select-Object DriveLetter, Name, Label, FileSystem,
            @{Name = 'SizeGiB'; Expression = { if ($null -ne $_.Capacity) { [Math]::Round($_.Capacity / 1GB, 2) } }},
            @{Name = 'FreeGiB'; Expression = { if ($null -ne $_.FreeSpace) { [Math]::Round($_.FreeSpace / 1GB, 2) } }})
}
catch { Add-CollectionError 'Volumes' $_ }

try {
    $report.Features = @(Get-WindowsFeature |
        Where-Object { $_.Installed -and $_.Name -match '^Web-|^NET-Framework|^SMTP-Server$|^WAS' } |
        Select-Object Name, DisplayName)
}
catch { Add-CollectionError 'Windows features' $_ }

$uninstallKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
try { $report.InstalledProducts = @(Get-InstalledProducts $uninstallKey 'Native') }
catch { Add-CollectionError 'Installed products (native registry)' $_ }

if ([Environment]::Is64BitOperatingSystem) {
    try {
        $report.InstalledProducts += @(Get-InstalledProducts 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall' '32-bit')
    }
    catch { Add-CollectionError 'Installed products (32-bit registry)' $_ }
}

$engines = @()
try {
    $report.Services = @(Get-CimInstance -ClassName Win32_Service |
        Where-Object { $_.Name -match $servicePattern -or $_.DisplayName -match $servicePattern } |
        Select-Object Name, DisplayName, State, StartMode, StartName, ProcessId,
            @{Name = 'Executable'; Expression = { Get-ServiceExecutable $_.PathName }} |
        Sort-Object Name)

    $engines = @($report.Services |
        Where-Object { $_.Name -match '^MSSQLSERVER$|^MSSQL\$.' -and $_.State -eq 'Running' })
}
catch { Add-CollectionError 'Services and local SQL detection' $_ }

$sqlRegistryRoots = @('HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server')
if ([Environment]::Is64BitOperatingSystem) {
    $sqlRegistryRoots += 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Microsoft SQL Server'
}
foreach ($root in $sqlRegistryRoots) {
    try {
        $instanceKey = Join-Path $root 'Instance Names\SQL'
        if (-not (Test-Path -LiteralPath $instanceKey)) { continue }
        $key = Get-Item -LiteralPath $instanceKey
        foreach ($name in $key.GetValueNames()) {
            $id = [string]$key.GetValue($name)
            if ($id -notmatch '^MSSQL[0-9]+\.[A-Za-z0-9_]+$') { continue }
            $setupPath = Join-Path $root "$id\Setup"
            if (-not (Test-Path -LiteralPath $setupPath)) { continue }
            $setup = Get-Item -LiteralPath $setupPath
            $report.SqlRegistryInstances += [pscustomobject]@{
                Instance = $name
                InstanceId = $id
                Edition = $setup.GetValue('Edition')
                Version = $setup.GetValue('Version')
                PatchLevel = $setup.GetValue('PatchLevel')
                RegistryRoot = $root
            }
        }
    }
    catch { Add-CollectionError 'SQL instance registry' $_ }
}

if ($engines.Count -gt 0) {
    try {
        $engineIds = @($engines.ProcessId | Where-Object { $_ -gt 0 })
        $report.SqlEngineListeners = @(Get-NetTCPConnection -State Listen |
            Where-Object { $_.OwningProcess -in $engineIds } |
            Select-Object LocalAddress, LocalPort, OwningProcess |
            Sort-Object OwningProcess, LocalPort, LocalAddress)
    }
    catch { Add-CollectionError 'Local SQL listeners' $_ }
}

try {
    $report.ScheduledTasks = @(Get-ScheduledTask |
        Where-Object { $_.TaskName -match $atlasPattern -or $_.TaskName -match '^Ares' -or $_.TaskPath -match $atlasPattern } |
        Select-Object TaskPath, TaskName, @{Name = 'State'; Expression = { [string]$_.State }})
}
catch { Add-CollectionError 'Scheduled tasks' $_ }

try { $report.Iis = Get-IisInventory }
catch { Add-CollectionError 'IIS' $_ }

foreach ($store in 'My', 'WebHosting') {
    try {
        $storePath = "Cert:\LocalMachine\$store"
        if (Test-Path -LiteralPath $storePath) {
            $report.Certificates += @(Get-ChildItem -LiteralPath $storePath |
                Select-Object Subject, Issuer, Thumbprint, HasPrivateKey,
                    @{Name = 'Store'; Expression = { $store }},
                    @{Name = 'ExpiresUtc'; Expression = { $_.NotAfter.ToUniversalTime().ToString('o') }})
        }
    }
    catch { Add-CollectionError "Certificates ($store)" $_ }
}

if ($IncludeLocalSql) {
    if ($engines.Count -eq 0) {
        Add-CollectionNote 'SQL' 'No running local SQL engine was detected. Check service discovery and whether SQL is on another host.'
    }
    foreach ($engine in $engines) {
        $instance = 'lpc:.'
        if ($engine.Name -ne 'MSSQLSERVER') {
            $instance = 'lpc:.\' + $engine.Name.Substring(6)
        }
        $report.Sql += @(Get-SqlInventory -DataSource $instance -Encrypt $false)
    }
}
foreach ($endpoint in ($SqlEndpoint | Sort-Object -Unique)) {
    $report.Sql += @(Get-SqlInventory -DataSource "tcp:$endpoint" -Encrypt $true)
}

$report.CollectionNotes = @($findings.ToArray())
$stamp = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')
$runId = [Guid]::NewGuid().ToString('N').Substring(0, 8)
$runDirectory = Join-Path $resolvedOutput "$($env:COMPUTERNAME)-$stamp-$runId"
$reportPath = Join-Path $runDirectory 'AtlasServerInventory.json'
$json = ConvertTo-Json -InputObject $report -Depth 12

[void][System.IO.Directory]::CreateDirectory($runDirectory)
[System.IO.File]::WriteAllText($reportPath, $json, [System.Text.UTF8Encoding]::new($false))
Write-Host "Inventory written to $reportPath"
Write-Host "Collection notes: $($findings.Count). Review CollectionNotes and SQL QueryStatus in the report."
Get-Item -LiteralPath $reportPath
