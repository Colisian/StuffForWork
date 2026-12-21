#Requires -RunAsAdministrator
<#
.SYNOPSIS
    SysAid patch prep (Pre) and post-patch verification (Post) for UMD Libraries SysAid servers.

.DESCRIPTION
    -Mode Pre  (run BEFORE the patch)
        * Checks: SysAid service, free disk space, HTTPS connector, keystore, cert expiry
        * Backs up: tomcat\conf, keystore files, root\WEB-INF\conf, wrapper config, tomcat_old\conf
        * Records a baseline (state.json): connectors, keystore hashes, served cert, ports, Java version
        * Keeps the newest -KeepBackups runs and removes older ones

    -Mode Post (run AFTER the patch)
        * Waits for SysAid to come back up
        * Compares the server against the latest Pre baseline and reports PASS / WARN / FAIL
        * Restore switches (each asks you to confirm; add -WhatIf for a dry run):
            -RestoreKeystore      Copies back keystore files that are MISSING. Never overwrites a
                                  keystore that only changed - that is usually a cert renewal.
            -RestoreSslConnector  Copies ONLY the HTTPS connector from the baseline server.xml into
                                  the patched one. Keeps everything else the patch changed. (Preferred)
            -RestoreServerXml     Replaces the WHOLE server.xml with the baseline copy. Fallback only,
                                  for when Tomcat won't start after -RestoreSslConnector. Shows the
                                  differences first and warns if the patch upgraded Tomcat.
          -RestoreSslConnector and -RestoreServerXml can't be used together.
          After any restore, restart SysAid and run -Mode Post again.

    Output: C:\ProgramData\UMDLibraries\SysAidPatch\<timestamp>-<Mode>\
    The folder is locked to Administrators + SYSTEM because backups contain passwords
    (server.xml keystore password, serverConf.xml database settings).

    Database backups and VM snapshots are NOT handled here - this covers the app config only.

.PARAMETER Mode
    Pre or Post.

.PARAMETER HostName
    Site name used for SNI and the public check. Prod: ticketing.lib.umd.edu  Dev: ticketingdev.lib.umd.edu

.EXAMPLE
    .\Invoke-SysAidPatchPrep.ps1 -Mode Pre
    # ...run the SysAid patch...
    .\Invoke-SysAidPatchPrep.ps1 -Mode Post

.EXAMPLE
    .\Invoke-SysAidPatchPrep.ps1 -Mode Post -RestoreSslConnector
    Get-Service *SysAid* | Restart-Service
    .\Invoke-SysAidPatchPrep.ps1 -Mode Post

.EXAMPLE
    .\Invoke-SysAidPatchPrep.ps1 -Mode Post -RestoreKeystore -RestoreSslConnector -WhatIf
    # Dry run: shows what would be restored without changing anything.

.EXAMPLE
    .\Invoke-SysAidPatchPrep.ps1 -Mode Post -RestoreServerXml
    # Fallback: full server.xml restore. Shows the differences and asks before replacing.

.EXAMPLE
    .\Invoke-SysAidPatchPrep.ps1 -Mode Pre -HostName ticketingdev.lib.umd.edu

.NOTES
    Author : UMD Libraries ITFO
    Tested : Windows PowerShell 5.1
    Exit   : 0 = no FAIL results, 1 = at least one FAIL
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Pre', 'Post')]
    [string]$Mode,

    [string]$SysAidRoot  = 'D:\SysAidServer',
    [string]$HostName    = 'ticketing.lib.umd.edu',
    [int]   $HttpsPort   = 443,
    [int]   $HttpPort    = 8080,
    [int]   $KeepBackups = 5,
    [int]   $MinFreeGB   = 10,
    [int]   $CertWarnDays = 30,
    [int]   $WaitSeconds = 300,
    [switch]$SkipPublicCheck,
    [switch]$RestoreKeystore,
    [switch]$RestoreSslConnector,
    [switch]$RestoreServerXml
)

# ---------------------------------------------------------------------------
# Paths and setup
# ---------------------------------------------------------------------------
$BaseDir   = 'C:\ProgramData\UMDLibraries\SysAidPatch'
$Stamp     = Get-Date -Format 'yyyyMMdd-HHmmss'
$TomcatDir = Join-Path $SysAidRoot 'tomcat'
$ConfDir   = Join-Path $TomcatDir 'conf'
$ServerXml = Join-Path $ConfDir 'server.xml'
$RunDir    = Join-Path $BaseDir "$Stamp-$Mode"

if (-not (Test-Path $BaseDir)) {
    New-Item -ItemType Directory -Path $BaseDir -Force | Out-Null
    # Administrators (S-1-5-32-544) + SYSTEM (S-1-5-18) only - backups contain secrets
    & icacls.exe $BaseDir /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' | Out-Null
}
New-Item -ItemType Directory -Path $RunDir -Force | Out-Null
Start-Transcript -Path (Join-Path $RunDir "SysAidPatch-$Mode.log") | Out-Null

Write-Host "SysAid patch $Mode check - $env:COMPUTERNAME - $(Get-Date)" -ForegroundColor Cyan
Write-Host "Output: $RunDir`n"

$Results = New-Object System.Collections.Generic.List[object]
function Add-Result {
    param([string]$Check, [ValidateSet('PASS', 'WARN', 'FAIL', 'INFO')][string]$Status, [string]$Detail)
    $Results.Add([pscustomobject]@{ Check = $Check; Status = $Status; Detail = $Detail })
    $color = @{ PASS = 'Green'; WARN = 'Yellow'; FAIL = 'Red'; INFO = 'Gray' }[$Status]
    Write-Host ("[{0}] {1}: {2}" -f $Status, $Check, $Detail) -ForegroundColor $color
}

# ---------------------------------------------------------------------------
# Helper functions
# ---------------------------------------------------------------------------
function Resolve-TomcatPath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    if ([System.IO.Path]::IsPathRooted($Path)) { return $Path }
    return (Join-Path $TomcatDir $Path)   # relative paths are relative to CATALINA_BASE
}

function Get-ConnectorInfo([string]$Path) {
    # Parses server.xml as XML, so commented-out connectors are ignored. Never returns passwords.
    [xml]$x = Get-Content -Path $Path -Raw
    foreach ($c in $x.SelectNodes('//Service/Connector')) {
        $ks = ''; $ksType = ''; $alias = ''
        $cert = $c.SelectSingleNode('SSLHostConfig/Certificate')
        if ($cert) {
            $ks     = $cert.GetAttribute('certificateKeystoreFile')
            if (-not $ks) { $ks = $cert.GetAttribute('certificateFile') }
            $ksType = $cert.GetAttribute('certificateKeystoreType')
            $alias  = $cert.GetAttribute('certificateKeyAlias')
        } elseif ($c.GetAttribute('keystoreFile')) {
            $ks     = $c.GetAttribute('keystoreFile')
            $ksType = $c.GetAttribute('keystoreType')
            $alias  = $c.GetAttribute('keyAlias')
        }
        $resolved = Resolve-TomcatPath $ks
        [pscustomobject]@{
            Port         = [int]$c.GetAttribute('port')
            Protocol     = $c.GetAttribute('protocol')
            SSLEnabled   = ($c.GetAttribute('SSLEnabled') -eq 'true')
            RedirectPort = $c.GetAttribute('redirectPort')
            Keystore     = $resolved
            KeystoreType = $ksType
            KeyAlias     = $alias
        }
    }
}

function Get-ServedCert([string]$Target, [string]$Sni, [int]$Port) {
    # Connects with TLS 1.2 and returns the certificate the endpoint presents.
    $script:TlsErrors = $null
    $tcp = $null; $ssl = $null
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $iar = $tcp.BeginConnect($Target, $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne(5000)) { throw "Timed out connecting to ${Target}:$Port" }
        $tcp.EndConnect($iar)
        $cb = [System.Net.Security.RemoteCertificateValidationCallback] {
            param($s, $certificate, $chain, $errors)
            $script:TlsErrors = $errors
            return $true
        }
        $ssl = New-Object System.Net.Security.SslStream($tcp.GetStream(), $false, $cb)
        $ssl.AuthenticateAsClient($Sni, $null, [System.Security.Authentication.SslProtocols]::Tls12, $false)
        $c = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($ssl.RemoteCertificate)
        [pscustomobject]@{
            Subject    = $c.Subject
            Issuer     = $c.Issuer
            NotAfter   = $c.NotAfter.ToString('s')
            DaysLeft   = [int]($c.NotAfter - (Get-Date)).TotalDays
            Thumbprint = $c.Thumbprint
            TlsErrors  = "$script:TlsErrors"
            Error      = $null
        }
    } catch {
        $msg = if ($_.Exception.InnerException) { $_.Exception.InnerException.Message } else { $_.Exception.Message }
        [pscustomobject]@{ Subject = $null; Thumbprint = $null; Error = $msg }
    } finally {
        if ($ssl) { $ssl.Dispose() }
        if ($tcp) { $tcp.Close() }
    }
}

function Get-KeystoreFiles([object[]]$Connectors) {
    $files = @()
    $files += Get-ChildItem -Path (Join-Path $SysAidRoot '*') -File -Include *.keystore, *.jks, *.pfx, *.p12 -ErrorAction SilentlyContinue
    foreach ($c in $Connectors) {
        if ($c.Keystore -and (Test-Path $c.Keystore)) { $files += Get-Item $c.Keystore }
    }
    $files | Sort-Object FullName -Unique
}

function Get-TomcatVersion {
    # Reads the version from tomcat\lib\catalina.jar (e.g. "Apache Tomcat/9.0.98"). Returns $null if unknown.
    $jar = Join-Path $TomcatDir 'lib\catalina.jar'
    if (-not (Test-Path $jar)) { return $null }
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::OpenRead($jar)
        try {
            $entry = $zip.GetEntry('org/apache/catalina/util/ServerInfo.properties')
            if (-not $entry) { return $null }
            $reader = New-Object System.IO.StreamReader($entry.Open())
            try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
            $m = [regex]::Match($text, '(?m)^server\.info=(.+)$')
            if ($m.Success) { return $m.Groups[1].Value.Trim() }
            return $null
        } finally { $zip.Dispose() }
    } catch { return $null }
}

function Get-ActiveXmlLines([string]$Path) {
    # One line per active XML element with its attributes. Comments and whitespace are ignored,
    # and any attribute with "pass" in its name is masked.
    [xml]$x = Get-Content -Path $Path -Raw
    foreach ($n in $x.SelectNodes('//*')) {
        $attrs = foreach ($a in $n.Attributes) {
            $v = if ($a.Name -match '(?i)pass') { '****' } else { $a.Value }
            "$($a.Name)=`"$v`""
        }
        "<$($n.Name) $($attrs -join ' ')>".Replace(' >', '>')
    }
}

function Get-SysAidState {
    $connectors = @(Get-ConnectorInfo $ServerXml)
    $keystores  = @(Get-KeystoreFiles $connectors | ForEach-Object {
        [pscustomobject]@{ Path = $_.FullName; SHA256 = (Get-FileHash $_.FullName -Algorithm SHA256).Hash; LastWrite = $_.LastWriteTime.ToString('s') }
    })
    $listening = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
        Where-Object { $_.LocalPort -in @($HttpsPort, $HttpPort) } |
        Select-Object -ExpandProperty LocalPort -Unique | Sort-Object)
    $services  = @(Get-Service -Name '*SysAid*' -ErrorAction SilentlyContinue |
        ForEach-Object { [pscustomobject]@{ Name = $_.Name; Status = "$($_.Status)" } })

    $javaVer = $null
    $java = Join-Path $SysAidRoot 'jre\bin\java.exe'
    if (Test-Path $java) {
        try { $javaVer = "$(& $java -version 2>&1 | Select-Object -First 1)" } catch { $javaVer = 'unknown' }
    }

    $local  = if ($connectors | Where-Object { $_.SSLEnabled -and $_.Port -eq $HttpsPort }) {
                  Get-ServedCert -Target '127.0.0.1' -Sni $HostName -Port $HttpsPort } else { $null }
    $public = if (-not $SkipPublicCheck) { Get-ServedCert -Target $HostName -Sni $HostName -Port 443 } else { $null }

    [pscustomobject]@{
        Timestamp     = (Get-Date).ToString('s')
        Computer      = $env:COMPUTERNAME
        HostName      = $HostName
        ServerXml     = $ServerXml
        ServerXmlHash = (Get-FileHash $ServerXml -Algorithm SHA256).Hash
        Connectors    = $connectors
        Keystores     = $keystores
        ListeningPorts = $listening
        Services      = $services
        JavaVersion   = $javaVer
        TomcatVersion = Get-TomcatVersion
        LocalCert     = $local
        PublicCert    = $public
    }
}

function Copy-IfExists([string]$Source, [string]$Dest) {
    if (Test-Path $Source) {
        Copy-Item -Path $Source -Destination $Dest -Recurse -Force -ErrorAction Stop
        return $true
    }
    return $false
}

function Write-Summary {
    $Results | Export-Csv -Path (Join-Path $RunDir 'results.csv') -NoTypeInformation
    $fail = @($Results | Where-Object Status -eq 'FAIL').Count
    $warn = @($Results | Where-Object Status -eq 'WARN').Count
    Write-Host "`n==== Summary: $fail FAIL, $warn WARN ====" -ForegroundColor Cyan
    Write-Host "Log and results: $RunDir"
    Stop-Transcript | Out-Null
    if ($fail -gt 0) { exit 1 } else { exit 0 }
}

# ---------------------------------------------------------------------------
# Basic checks (both modes)
# ---------------------------------------------------------------------------
if (-not (Test-Path $ServerXml)) {
    Add-Result 'server.xml' 'FAIL' "Not found at $ServerXml - check -SysAidRoot"
    Write-Summary
}

# ===========================================================================
# PRE MODE
# ===========================================================================
if ($Mode -eq 'Pre') {

    # --- Service ---
    $svc = @(Get-Service -Name '*SysAid*' -ErrorAction SilentlyContinue)
    if ($svc.Count -eq 0) { Add-Result 'SysAid service' 'FAIL' 'No service matching *SysAid* found' }
    elseif ($svc | Where-Object Status -ne 'Running') { Add-Result 'SysAid service' 'WARN' (($svc | ForEach-Object { "$($_.Name)=$($_.Status)" }) -join ', ') }
    else { Add-Result 'SysAid service' 'PASS' (($svc | ForEach-Object { "$($_.Name)=Running" }) -join ', ') }

    # --- Disk space (the patch makes a full tomcat_old copy) ---
    $drive  = Get-PSDrive -Name $SysAidRoot.Substring(0, 1)
    $freeGB = [math]::Round($drive.Free / 1GB, 1)
    if ($freeGB -ge $MinFreeGB) { Add-Result 'Free disk space' 'PASS' "$freeGB GB free on $($drive.Name):" }
    else { Add-Result 'Free disk space' 'FAIL' "$freeGB GB free on $($drive.Name): (minimum $MinFreeGB GB)" }

    # --- Baseline state ---
    $state = Get-SysAidState
    $sslConn = $state.Connectors | Where-Object { $_.SSLEnabled -and $_.Port -eq $HttpsPort } | Select-Object -First 1

    if ($sslConn) {
        Add-Result 'HTTPS connector' 'PASS' "Port $HttpsPort, keystore $($sslConn.Keystore)"
        if ($sslConn.Keystore -and (Test-Path $sslConn.Keystore)) {
            Add-Result 'Keystore file' 'PASS' $sslConn.Keystore
            if ($sslConn.Keystore -like "$ConfDir*") {
                Add-Result 'Keystore location' 'WARN' 'Keystore is inside tomcat\conf - a patch can replace it. Consider moving it to the SysAid root folder.'
            }
        } else {
            Add-Result 'Keystore file' 'FAIL' "Keystore not found: $($sslConn.Keystore)"
        }
    } else {
        Add-Result 'HTTPS connector' 'WARN' "No SSL connector on port $HttpsPort. Expected only if TLS ends at the load balancer and Tomcat uses plain HTTP."
    }

    foreach ($pair in @(@('Tomcat cert (local)', $state.LocalCert), @('Public cert', $state.PublicCert))) {
        $name = $pair[0]; $cert = $pair[1]
        if (-not $cert) { continue }
        if ($cert.Error) { Add-Result $name 'WARN' "Could not connect: $($cert.Error)"; continue }
        $detail = "$($cert.Subject) | expires $($cert.NotAfter) ($($cert.DaysLeft) days) | $($cert.TlsErrors)"
        if ($cert.Subject -match 'O=SysAid') { Add-Result $name 'FAIL' "SysAid default self-signed cert is being served. $detail" }
        elseif ($cert.DaysLeft -lt $CertWarnDays) { Add-Result $name 'WARN' "Expires soon. $detail" }
        else { Add-Result $name 'PASS' $detail }
    }

    Add-Result 'Java' 'INFO' "$($state.JavaVersion)"
    Add-Result 'Tomcat' 'INFO' $(if ($state.TomcatVersion) { $state.TomcatVersion } else { 'Version not detected' })

    # --- Backups ---
    $bk = Join-Path $RunDir 'backup'
    New-Item -ItemType Directory -Path $bk -Force | Out-Null
    try {
        Copy-IfExists $ConfDir (Join-Path $bk 'tomcat-conf') | Out-Null
        Add-Result 'Backup tomcat\conf' 'PASS' "$bk\tomcat-conf"
    } catch { Add-Result 'Backup tomcat\conf' 'FAIL' $_.Exception.Message }

    $ksDir = Join-Path $bk 'keystores'
    New-Item -ItemType Directory -Path $ksDir -Force | Out-Null
    foreach ($k in $state.Keystores) {
        try { Copy-Item $k.Path -Destination $ksDir -Force -ErrorAction Stop; Add-Result 'Backup keystore' 'PASS' $k.Path }
        catch { Add-Result 'Backup keystore' 'FAIL' "$($k.Path): $($_.Exception.Message)" }
    }

    $webInfConf = Join-Path $SysAidRoot 'root\WEB-INF\conf'
    try {
        if (Copy-IfExists $webInfConf (Join-Path $bk 'root-WEB-INF-conf')) { Add-Result 'Backup WEB-INF\conf' 'PASS' $webInfConf }
        else { Add-Result 'Backup WEB-INF\conf' 'INFO' "Not found: $webInfConf" }
    } catch { Add-Result 'Backup WEB-INF\conf' 'FAIL' $_.Exception.Message }

    $wrapperDir = Join-Path $bk 'wrapper'
    $wrappers = @(Get-ChildItem -Path $SysAidRoot -Filter '*wrapper*.conf' -Recurse -Depth 2 -File -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notlike '*\tomcat_old\*' })
    if ($wrappers.Count -gt 0) {
        New-Item -ItemType Directory -Path $wrapperDir -Force | Out-Null
        $wrappers | ForEach-Object { Copy-Item $_.FullName -Destination $wrapperDir -Force }
        Add-Result 'Backup wrapper config' 'PASS' (($wrappers.FullName) -join ', ')
    }

    $oldConf = Join-Path $SysAidRoot 'tomcat_old\conf'
    if (Copy-IfExists $oldConf (Join-Path $bk 'tomcat_old-conf')) {
        Add-Result 'Existing tomcat_old' 'INFO' 'Found from an earlier patch; conf backed up because the next patch may replace it.'
    }

    # --- Save baseline ---
    $state | ConvertTo-Json -Depth 6 | Set-Content -Path (Join-Path $RunDir 'state.json') -Encoding UTF8
    Add-Result 'Baseline saved' 'PASS' (Join-Path $RunDir 'state.json')

    # --- Prune old runs (only this script's own folders) ---
    foreach ($suffix in 'Pre', 'Post') {
        Get-ChildItem -Path $BaseDir -Directory -Filter "*-$suffix" |
            Sort-Object Name -Descending | Select-Object -Skip $KeepBackups |
            ForEach-Object { Remove-Item $_.FullName -Recurse -Force; Write-Host "Removed old run: $($_.Name)" -ForegroundColor DarkGray }
    }

    Write-Summary
}

# ===========================================================================
# POST MODE
# ===========================================================================
if ($Mode -eq 'Post') {

    $baseRun = Get-ChildItem -Path $BaseDir -Directory -Filter '*-Pre' |
        Where-Object { Test-Path (Join-Path $_.FullName 'state.json') } |
        Sort-Object Name -Descending | Select-Object -First 1
    if (-not $baseRun) {
        Add-Result 'Baseline' 'FAIL' "No Pre baseline found in $BaseDir - run -Mode Pre first next time"
        Write-Summary
    }
    $base = Get-Content (Join-Path $baseRun.FullName 'state.json') -Raw | ConvertFrom-Json
    $baseServerXml = Join-Path $baseRun.FullName 'backup\tomcat-conf\server.xml'
    Add-Result 'Baseline' 'INFO' "Comparing against $($baseRun.Name)"

    $baseSsl = $base.Connectors | Where-Object { $_.SSLEnabled -and $_.Port -eq $HttpsPort } | Select-Object -First 1
    $curSsl  = Get-ConnectorInfo $ServerXml | Where-Object { $_.SSLEnabled -and $_.Port -eq $HttpsPort } | Select-Object -First 1

    # =======================================================================
    # Optional restore actions (each one asks for confirmation; -WhatIf = dry run)
    # =======================================================================
    $restored = @()

    if ($RestoreSslConnector -and $RestoreServerXml) {
        Add-Result 'Restore options' 'FAIL' 'Use -RestoreSslConnector OR -RestoreServerXml, not both. Try -RestoreSslConnector first.'
        Write-Summary
    }

    # --- Put back keystore files that are MISSING (never overwrite a changed one) ---
    if ($RestoreKeystore) {
        $ksBackupDir = Join-Path $baseRun.FullName 'backup\keystores'
        $anyMissing  = $false
        foreach ($k in @($base.Keystores)) {
            $backupFile = Join-Path $ksBackupDir (Split-Path $k.Path -Leaf)
            if (Test-Path $k.Path) {
                if ((Get-FileHash $k.Path -Algorithm SHA256).Hash -ne $k.SHA256) {
                    Add-Result 'Restore keystore' 'WARN' "Not restored: $($k.Path) exists but changed (often a cert renewal). Backup copy: $backupFile"
                }
                continue
            }
            $anyMissing = $true
            if (-not (Test-Path $backupFile)) {
                Add-Result 'Restore keystore' 'FAIL' "Missing, and no backup copy found: $($k.Path)"; continue
            }
            if ((Get-FileHash $backupFile -Algorithm SHA256).Hash -ne $k.SHA256) {
                Add-Result 'Restore keystore' 'FAIL' "Backup copy doesn't match the baseline hash - not restored: $backupFile"; continue
            }
            if ($PSCmdlet.ShouldProcess($k.Path, "Copy keystore back from $backupFile")) {
                $parent = Split-Path $k.Path -Parent
                if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
                Copy-Item $backupFile -Destination $k.Path -Force
                Add-Result 'Restore keystore' 'PASS' "Restored $($k.Path)"
                $restored += 'keystore'
            }
        }
        if (-not $anyMissing) { Add-Result 'Restore keystore' 'INFO' 'No keystore files are missing - nothing to restore.' }
    }

    # --- Replace the WHOLE server.xml with the baseline copy (fallback) ---
    if ($RestoreServerXml) {
        if (-not (Test-Path $baseServerXml)) {
            Add-Result 'Restore server.xml' 'FAIL' "Backup not found: $baseServerXml"
        } elseif ((Get-FileHash $ServerXml -Algorithm SHA256).Hash -eq (Get-FileHash $baseServerXml -Algorithm SHA256).Hash) {
            Add-Result 'Restore server.xml' 'INFO' 'server.xml already matches the baseline - nothing to restore.'
        } else {
            Write-Host "`n==== Active settings that differ (comments/whitespace ignored, passwords masked) ====" -ForegroundColor Cyan
            Write-Host '  BASELINE only = comes back after restore   |   PATCHED only = will be LOST' -ForegroundColor Cyan
            $diff = Compare-Object @(Get-ActiveXmlLines $baseServerXml) @(Get-ActiveXmlLines $ServerXml)
            if (-not $diff) { Write-Host '  (none - the files differ only in comments or formatting)' }
            foreach ($d in $diff) {
                if ($d.SideIndicator -eq '<=') { Write-Host "  BASELINE only: $($d.InputObject)" -ForegroundColor Green }
                else                           { Write-Host "  PATCHED only:  $($d.InputObject)" -ForegroundColor Yellow }
            }
            Write-Host "  Full view: code --diff `"$baseServerXml`" `"$ServerXml`"`n"

            $msg = "Replace the whole file with $baseServerXml"
            $curTomcat = Get-TomcatVersion
            if ($base.TomcatVersion -and $curTomcat -and ($curTomcat -ne $base.TomcatVersion)) {
                Write-Host "WARNING: Tomcat was upgraded ($($base.TomcatVersion) -> $curTomcat). The old server.xml may not work with the new version, or may undo its changes. -RestoreSslConnector is safer." -ForegroundColor Red
                $msg += ' (Tomcat was upgraded - higher risk)'
            }
            if ($PSCmdlet.ShouldProcess($ServerXml, $msg)) {
                Copy-Item $ServerXml (Join-Path $RunDir 'server.xml.patched') -Force
                Copy-Item $baseServerXml -Destination $ServerXml -Force
                Add-Result 'Restore server.xml' 'PASS' "Replaced with baseline. Patched version saved: $RunDir\server.xml.patched"
                $restored += 'server.xml'
            }
        }
    }

    # --- Put ONLY the HTTPS connector back (preferred) ---
    if ($RestoreSslConnector) {
        if ($curSsl) {
            Add-Result 'Restore HTTPS connector' 'INFO' 'Current server.xml already has an HTTPS connector - nothing to restore.'
        } elseif (-not $baseSsl -or -not (Test-Path $baseServerXml)) {
            Add-Result 'Restore HTTPS connector' 'FAIL' 'Baseline has no HTTPS connector or backup server.xml is missing.'
        } elseif ($PSCmdlet.ShouldProcess($ServerXml, "Copy the port $HttpsPort connector from $baseServerXml")) {
            Copy-Item $ServerXml (Join-Path $RunDir 'server.xml.before-restore') -Force
            $src = New-Object System.Xml.XmlDocument; $src.PreserveWhitespace = $true; $src.Load($baseServerXml)
            $dst = New-Object System.Xml.XmlDocument; $dst.PreserveWhitespace = $true; $dst.Load($ServerXml)
            $node    = $src.SelectSingleNode("//Service/Connector[@port='$HttpsPort' and @SSLEnabled='true']")
            $service = $dst.SelectSingleNode('//Service')
            $anchor  = $dst.SelectSingleNode("//Service/Connector[@port='$HttpPort']")
            $imported = $dst.ImportNode($node, $true)
            if ($anchor) {
                [void]$service.InsertAfter($imported, $anchor)
                $anchor.SetAttribute('redirectPort', "$HttpsPort")
            } else {
                [void]$service.InsertBefore($imported, $dst.SelectSingleNode('//Service/Engine'))
            }
            $dst.Save($ServerXml)
            Add-Result 'Restore HTTPS connector' 'PASS' "Restored from baseline. Old copy: $RunDir\server.xml.before-restore"
            $restored += 'connector'
        }
    }

    if ($restored.Count -gt 0) {
        Write-Host "`nNext: Get-Service *SysAid* | Restart-Service   then run -Mode Post again (no restore switches)." -ForegroundColor Yellow
        Write-Summary
    }

    # --- Wait for SysAid to listen again ---
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    $wantPorts = @($base.ListeningPorts)
    do {
        $up = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
            Where-Object { $_.LocalPort -in $wantPorts } | Select-Object -ExpandProperty LocalPort -Unique)
        if ($up.Count -ge $wantPorts.Count) { break }
        Write-Host "Waiting for ports $($wantPorts -join ', ') ... ($([int]($deadline - (Get-Date)).TotalSeconds)s left)" -ForegroundColor DarkGray
        Start-Sleep -Seconds 10
    } while ((Get-Date) -lt $deadline)

    $cur = Get-SysAidState
    $cur | ConvertTo-Json -Depth 6 | Set-Content -Path (Join-Path $RunDir 'state.json') -Encoding UTF8

    # --- Services ---
    $down = @($cur.Services | Where-Object Status -ne 'Running')
    if ($cur.Services.Count -eq 0) { Add-Result 'SysAid service' 'FAIL' 'No SysAid service found' }
    elseif ($down.Count -gt 0) { Add-Result 'SysAid service' 'FAIL' (($down | ForEach-Object { "$($_.Name)=$($_.Status)" }) -join ', ') }
    else { Add-Result 'SysAid service' 'PASS' 'Running' }

    # --- Ports ---
    $missing = @($base.ListeningPorts | Where-Object { $_ -notin $cur.ListeningPorts })
    if ($missing.Count -gt 0) { Add-Result 'Listening ports' 'FAIL' "Not listening: $($missing -join ', ')" }
    else { Add-Result 'Listening ports' 'PASS' ($cur.ListeningPorts -join ', ') }

    # --- server.xml ---
    if ($cur.ServerXmlHash -ne $base.ServerXmlHash) {
        Add-Result 'server.xml changed' 'INFO' "The patch replaced server.xml. Compare: code --diff `"$baseServerXml`" `"$ServerXml`""
    } else {
        Add-Result 'server.xml changed' 'PASS' 'Unchanged'
    }

    # --- HTTPS connector ---
    if ($baseSsl -and -not $curSsl) {
        Add-Result 'HTTPS connector' 'FAIL' "Port $HttpsPort connector is gone. Fix: re-run with -Mode Post -RestoreSslConnector (add -RestoreKeystore if a keystore is missing)"
    } elseif ($baseSsl -and $curSsl) {
        if ($curSsl.Keystore -eq $baseSsl.Keystore) { Add-Result 'HTTPS connector' 'PASS' "Keystore $($curSsl.Keystore)" }
        else { Add-Result 'HTTPS connector' 'FAIL' "Keystore changed: was $($baseSsl.Keystore), now $($curSsl.Keystore)" }
    } else {
        Add-Result 'HTTPS connector' 'INFO' 'No HTTPS connector in baseline (TLS likely ends at the load balancer)'
    }

    # --- Keystore files ---
    foreach ($k in $base.Keystores) {
        $now = $cur.Keystores | Where-Object { $_.Path -eq $k.Path }
        if (-not $now) { Add-Result 'Keystore file' 'FAIL' "Missing: $($k.Path). Fix: re-run with -Mode Post -RestoreKeystore" }
        elseif ($now.SHA256 -ne $k.SHA256) { Add-Result 'Keystore file' 'WARN' "Changed: $($k.Path)" }
        else { Add-Result 'Keystore file' 'PASS' "Unchanged: $($k.Path)" }
    }

    # --- Served certificates ---
    foreach ($pair in @(@('Tomcat cert (local)', $base.LocalCert, $cur.LocalCert), @('Public cert', $base.PublicCert, $cur.PublicCert))) {
        $name = $pair[0]; $b = $pair[1]; $c = $pair[2]
        if (-not $b -or -not $b.Thumbprint) { continue }
        if (-not $c) { Add-Result $name 'FAIL' 'Not checked - no HTTPS connector in current server.xml'; continue }
        if ($c.Error) { Add-Result $name 'FAIL' "Could not connect: $($c.Error)"; continue }
        if ($c.Thumbprint -eq $b.Thumbprint) { Add-Result $name 'PASS' "Same cert: $($c.Subject), expires $($c.NotAfter)" }
        elseif ($c.Subject -match 'O=SysAid') { Add-Result $name 'FAIL' 'SysAid default self-signed cert is being served - HTTPS connector/keystore was reset' }
        else { Add-Result $name 'WARN' "Different cert: $($c.Subject) (was $($b.Subject))" }
    }

    # --- Java (patches often bundle a new JRE) ---
    if ($cur.JavaVersion -ne $base.JavaVersion) { Add-Result 'Java' 'INFO' "Changed: $($base.JavaVersion) -> $($cur.JavaVersion)" }
    else { Add-Result 'Java' 'PASS' "$($cur.JavaVersion)" }

    # --- Tomcat (an upgrade means a full server.xml restore is riskier) ---
    if (-not $base.TomcatVersion) { Add-Result 'Tomcat' 'INFO' "Now $($cur.TomcatVersion) (baseline did not record a version)" }
    elseif ($cur.TomcatVersion -ne $base.TomcatVersion) { Add-Result 'Tomcat' 'WARN' "Upgraded: $($base.TomcatVersion) -> $($cur.TomcatVersion). Prefer -RestoreSslConnector over -RestoreServerXml." }
    else { Add-Result 'Tomcat' 'PASS' "$($cur.TomcatVersion)" }

    Write-Summary
}