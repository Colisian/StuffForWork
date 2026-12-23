<#
.SYNOPSIS
    Collects Canon UFR II 3.50 publisher and SetupAPI evidence on the affected PC.
.NOTES
    Author: Codex
    Date: 2026-12-23
    Version: 1.0.0
    Use 64-bit Windows PowerShell as SYSTEM or administrator. No trust or driver changes.
#>
[CmdletBinding()]
param()
begin {
    $ErrorActionPreference = 'Stop'
    $thumbprint = '4CF4A14CD67950C1FE54331AA90D82E56A4928F0'
    $folder = 'C:\ProgramData\UMDLibraries\StaffPrinters'
    $log = Join-Path $folder 'Get-CanonDriverTrust.log'
}
end {
    try {
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        $trusted = Test-Path "Cert:\LocalMachine\TrustedPublisher\$thumbprint"
        $blocked = Test-Path "Cert:\LocalMachine\Disallowed\$thumbprint"
        $driver = Get-PrinterDriver -Name 'Canon Generic Plus UFR II' -ErrorAction SilentlyContinue |
            Select-Object -First 1
        $report = @(
            "$(Get-Date -Format o) $env:COMPUTERNAME $([Security.Principal.WindowsIdentity]::GetCurrent().Name)"
            "Canon signer $thumbprint TrustedPublisher=$trusted Disallowed=$blocked"
            "Registered INF: $($driver.InfPath)"
            # Restrict the search to recent log lines and retain nearby signing errors.
            $hits = Get-Content -LiteralPath "$env:windir\INF\setupapi.dev.log" -Tail 30000 |
                Select-String 'cnlb0ma64\.inf|cnlb0m\.cat|[e8]00[0f]0242' -Context 3,5 |
                Select-Object -Last 12
            if (!$hits) { 'No matches in recent SetupAPI history.' }
            foreach ($hit in $hits) {
                $hit.Context.DisplayPreContext
                $hit.Line
                $hit.Context.DisplayPostContext
            }
        )
        $report | Add-Content -LiteralPath $log -Encoding UTF8
        Write-Output "$env:COMPUTERNAME TrustedPublisher=$trusted Disallowed=$blocked Report=$log"
    } catch {
        Write-Error "Canon diagnostic failed: $($_.Exception.Message)" -ErrorAction Continue
        exit 1
    }
}
