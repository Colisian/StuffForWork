# Intune expects exit 0 and a line on stdout for a positive detection.
$ErrorActionPreference = 'Stop'
try {
    $productCode = '{57A88951-16BD-4A07-A08B-26BCB430245D}'
    $key = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$productCode"
    $app = Get-ItemProperty -LiteralPath $key -ErrorAction Stop
    if ($app.DisplayVersion -ne '1.30.4') { exit 1 }

    $root = Join-Path $env:ProgramFiles 'UMD Libraries\veraPDF'
    foreach ($file in 'bin\gui-1.30.4.jar', 'bin\cli-1.30.4.jar', 'runtime\bin\javaw.exe') {
        if (-not (Test-Path -LiteralPath (Join-Path $root $file) -PathType Leaf)) { exit 1 }
    }
    Write-Output 'Detected veraPDF 1.30.4 (x64)'
    exit 0
} catch {
    exit 1
}
