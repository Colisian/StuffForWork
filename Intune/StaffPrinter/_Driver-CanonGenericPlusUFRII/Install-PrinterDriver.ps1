<#
.SYNOPSIS
    Validates the Canon 3.50 x64 bundle, trusts its pinned publisher and registers the driver.
.DESCRIPTION
    Run as SYSTEM. The machine publisher entry persists across uninstall.
    For a new release review all three hashes, signer and detection minimum together.
    Exit 0 = verified, 1 = failure, 3010 = verified with reboot requested.
.NOTES
    Author: Oji (cmcleod1@umd.edu)
    Date: 2026-12-23
    Version: 1.3.0
    Log: C:\ProgramData\UMDLibraries\StaffPrinters\Driver-Install.log
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$DriverName = 'Canon Generic Plus UFR II',
    [string]$InfName = 'CNLB0MA64.INF'
)

begin {
    $ErrorActionPreference = 'Stop'

    if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess -and $PSCommandPath) {
        $ps64 = Join-Path $env:WINDIR 'SysNative\WindowsPowerShell\v1.0\powershell.exe'
        $relaunchArgs = @('-ExecutionPolicy', 'Bypass', '-NoProfile', '-File', $PSCommandPath) + @('-DriverName', $DriverName, '-InfName', $InfName)
        if ($WhatIfPreference) { $relaunchArgs += '-WhatIf' }
        & $ps64 @relaunchArgs
        exit $LASTEXITCODE
    }

    # Intune's uploaded-script method may run this from its own temp folder (PSScriptRoot set
    # but wrong) or with no file at all (PSScriptRoot empty); CWD is the package either way.
    $ScriptDir = @($PSScriptRoot, (Get-Location).Path) |
        Where-Object { $_ -and (Test-Path (Join-Path $_ 'Driver')) } | Select-Object -First 1
    if (-not $ScriptDir) { $ScriptDir = (Get-Location).Path }
    $logDir = 'C:\ProgramData\UMDLibraries\StaffPrinters'
    $sentinel = 'HKLM:\SOFTWARE\UMDLibraries\StaffPrinters\Driver'
    $thumbprint = '4CF4A14CD67950C1FE54331AA90D82E56A4928F0'
    $hashes = @{
        'cnlb0m.cat'    = 'AA325EB31A6B10194CAB8A9617C064A7329AF01C9014511251F9D702596119C1'
        'CNLB0MA64.INF' = '48EF2B19BC159BF2DE8179AF2D1BBC6D2E42F3F6C68752C6A5B2016EE88184B4'
        'gpb0.cab'      = 'EC3B99A60A14DF524B42B787EDD22998AB5EC7F24E9DE052A80978B094DA91A6'
    }

    function ConvertTo-DriverVersion {
        <#
        .SYNOPSIS
            Unpacks the four 16-bit fields of a spooler driver version.
        .NOTES
            Author: Oji
            Date: 2026-12-23
            Version: 1.0.0
        #>
        [CmdletBinding()]
        param([uint64]$Value)
        begin { $ErrorActionPreference = 'Stop' }
        end {
            [version]('{0}.{1}.{2}.{3}' -f ($Value -shr 48), (($Value -shr 32) -band 65535), (($Value -shr 16) -band 65535), ($Value -band 65535))
        }
    }
}

end {
    $exitCode = 0
    $transcribing = $false
    $phase = 'Initialize'
    try {
        if (-not $WhatIfPreference) {
            New-Item -Path $logDir -ItemType Directory -Force | Out-Null
            Start-Transcript -Path (Join-Path $logDir 'Driver-Install.log') -Append | Out-Null
            $transcribing = $true
        }
        Write-Output "Canon installer 1.3.0 on $env:COMPUTERNAME, source $ScriptDir"
        if (-not [Environment]::Is64BitProcess) { throw 'Use 64-bit Windows PowerShell.' }
        $phase = 'Validate bundle'
        if ($InfName -ne 'CNLB0MA64.INF') { throw "Unapproved INF: $InfName" }
        $folder = Join-Path $ScriptDir 'Driver'
        foreach ($name in $hashes.Keys) {
            $stream = [IO.File]::OpenRead((Join-Path $folder $name))
            try { $hash = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash }
            finally { $stream.Dispose() }
            if ($hash -ne $hashes[$name]) { throw "SHA256 mismatch: $name ($hash)" }
        }
        $inf = Get-Item -LiteralPath (Join-Path $folder $InfName)
        $verLine = Select-String -LiteralPath $inf.FullName -Pattern '^\s*DriverVer\s*=\s*[^,]+,\s*([\d.]+)' | Select-Object -First 1
        $packagedVersion = [version]$verLine.Matches[0].Groups[1].Value
        Write-Output "Verified SHA256 for INF, CAT and CAB. Packaged: $DriverName $packagedVersion"

        $phase = 'Validate publisher'
        $signature = Get-AuthenticodeSignature -LiteralPath (Join-Path $folder 'cnlb0m.cat')
        $cert = $signature.SignerCertificate
        Write-Output "Catalog: $($signature.Status) signer=$($cert.Subject) thumbprint=$($cert.Thumbprint) expires=$($cert.NotAfter)"
        # Windows evaluates the signed timestamp even after the leaf certificate expires.
        if ($signature.Status -ne 'Valid' -or !$signature.TimeStamperCertificate -or $cert.Thumbprint -ne $thumbprint) {
            throw "Expected valid timestamped Canon catalog signed by $thumbprint. $($signature.StatusMessage)"
        }
        if (Test-Path "Cert:\LocalMachine\Disallowed\$thumbprint") { throw 'Canon signer explicitly distrusted by this machine.' }
        $publisherPath = "Cert:\LocalMachine\TrustedPublisher\$thumbprint"
        $trusted = Test-Path $publisherPath
        Write-Output "Machine TrustedPublisher present: $trusted"
        $phase = 'Read spooler'
        $current = Get-PrinterDriver -ErrorAction Stop | Where-Object Name -eq $DriverName | Select-Object -First 1
        if ($current) {
            $version = ConvertTo-DriverVersion $current.DriverVersion
            Write-Output "Currently registered: $version from $($current.InfPath)"
        }
        if ($current -and $version -ge $packagedVersion) {
            Write-Output 'Already compliant. Skipping trust and driver changes.'
        } elseif ($PSCmdlet.ShouldProcess($DriverName, "Ensure machine publisher trust for $thumbprint and install $packagedVersion")) {
            $phase = 'Import publisher'
            if (!$trusted) {
                # Add only the verified leaf directly, without a temporary certificate file.
                $store = [Security.Cryptography.X509Certificates.X509Store]::new('TrustedPublisher','LocalMachine')
                try {
                    $store.Open('ReadWrite, OpenExistingOnly')
                    $store.Add($cert)
                } finally { $store.Close() }
                if (!(Test-Path $publisherPath)) { throw 'Publisher missing after import. Check certificate policy.' }
                Write-Output "Imported and verified LocalMachine\TrustedPublisher\$thumbprint"
            }
            $phase = 'Stage driver'
            $pnputil = Join-Path $env:windir 'System32\pnputil.exe'
            Write-Output "pnputil /add-driver $($inf.FullName) /install"
            # Windows PowerShell treats native stderr as errors. Capture both streams before checking the exit code.
            if (!(Test-Path -LiteralPath $pnputil)) { throw "Missing $pnputil" }
            try {
                $ErrorActionPreference = 'Continue'
                $global:LASTEXITCODE = $null
                $messages = & $pnputil /add-driver $inf.FullName /install 2>&1
                $code = $LASTEXITCODE
            } finally { $ErrorActionPreference = 'Stop' }
            foreach ($message in $messages) { Write-Output "$message" }
            if ($null -eq $code) { throw 'PnPUtil did not return an exit code.' }
            Write-Output ('PnPUtil exit {0} (0x{0:X8})' -f $code)
            if ($code -eq -536870334) { throw 'Publisher trust still missing. Check policy and %windir%\INF\setupapi.dev.log.' }
            if ($code -notin 0,259,3010) { throw "PnPUtil failed ($code). See %windir%\INF\setupapi.dev.log." }
            if ($code -eq 3010) { $exitCode = 3010 }

            # Confirm staging even for 259 (no matching device), then force the exact version.
            $staged = Get-WindowsDriver -Online | Where-Object {
                (Split-Path $_.OriginalFileName -Leaf) -eq $inf.Name -and [version]$_.Version -eq $packagedVersion
            } | Select-Object -First 1
            if (!$staged) { throw "Driver store missing $InfName $packagedVersion." }
            $phase = 'Register driver'
            Write-Output "Add-PrinterDriver -InfPath $($staged.OriginalFileName)"
            Add-PrinterDriver -Name $DriverName -InfPath $staged.OriginalFileName
            $phase = 'Verify installation'
            $installed = Get-PrinterDriver -Name $DriverName -ErrorAction Stop | Select-Object -First 1
            $version = ConvertTo-DriverVersion $installed.DriverVersion
            if ($version -lt $packagedVersion) { throw "Registered $version, expected at least $packagedVersion." }
            if (!(Test-Path $sentinel)) { New-Item -Path $sentinel -Force | Out-Null }
            Set-ItemProperty -Path $sentinel -Name Name -Value $DriverName -Force
            Set-ItemProperty -Path $sentinel -Name Version -Value "$version" -Force
            Write-Output "SUCCESS: $DriverName $version installed. Exit $exitCode."
        }
    } catch {
        Write-Error "Canon install failed [$phase] line $($_.InvocationInfo.ScriptLineNumber): $($_.Exception.Message)" -ErrorAction Continue
        $exitCode = 1
    } finally {
        if ($transcribing) { Stop-Transcript | Out-Null }
    }
    exit $exitCode
}
