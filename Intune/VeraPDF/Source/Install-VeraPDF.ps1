# Installs the bundled x64 MSI. Supports Windows PowerShell 5.1 and Intune script upload.
[CmdletBinding(SupportsShouldProcess)]
param()

$ErrorActionPreference = 'Stop'
$msiName = 'veraPDF-1.30.4-x64.msi'
$expectedHash = '2253C4DA99DA24BEB0864E5D9BF1C1873000CDFF20AF1E60CFDED3D3FE6075BB'
try {
    # An uploaded script can reside outside Intune's extracted content directory.
    $paths = @((Join-Path $PSScriptRoot $msiName), (Join-Path $PWD.Path $msiName))
    $msi = $paths | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    if (-not $msi) { throw "Could not find $msiName in the script or working directory." }
    $stream = [IO.File]::OpenRead($msi)
    try { $actualHash = (Get-FileHash -Algorithm SHA256 -InputStream $stream).Hash }
    finally { $stream.Dispose() }
    if ($actualHash -ne $expectedHash) {
        throw "The SHA-256 of '$msi' differs from the approved package."
    }
    if (-not $PSCmdlet.ShouldProcess($msi, 'Install veraPDF 1.30.4 for all users')) { exit 0 }

    $logDir = Join-Path $env:ProgramData 'UMDLibraries\veraPDF'
    [void][IO.Directory]::CreateDirectory($logDir)
    $log = Join-Path $logDir ("Install-VeraPDF-{0:yyyyMMdd-HHmmss}-{1}.log" -f (Get-Date), $PID)
    $arguments = '/i "{0}" /qn /norestart /L*v "{1}"' -f $msi, $log
    $process = Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden
    Write-Output "Windows Installer returned $($process.ExitCode). Log: $log"
    exit $process.ExitCode
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
