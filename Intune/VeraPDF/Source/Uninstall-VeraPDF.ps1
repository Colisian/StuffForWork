# The registered MSI product code supports removal after the Intune content cache expires.
[CmdletBinding(SupportsShouldProcess)]
param()

$ErrorActionPreference = 'Stop'
$productCode = '{57A88951-16BD-4A07-A08B-26BCB430245D}'
try {
    if (-not $PSCmdlet.ShouldProcess($productCode, 'Uninstall veraPDF 1.30.4')) { exit 0 }
    $logDir = Join-Path $env:ProgramData 'UMDLibraries\veraPDF'
    [void][IO.Directory]::CreateDirectory($logDir)
    $log = Join-Path $logDir ("Uninstall-VeraPDF-{0:yyyyMMdd-HHmmss}-{1}.log" -f (Get-Date), $PID)
    $arguments = '/x {0} /qn /norestart /L*v "{1}"' -f $productCode, $log
    $process = Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden
    Write-Output "Windows Installer returned $($process.ExitCode). Log: $log"
    # An unknown or already uninstalled product satisfies the requested removal.
    if ($process.ExitCode -in 1605, 1614) { exit 0 }
    exit $process.ExitCode
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
