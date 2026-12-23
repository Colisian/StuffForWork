#Requires -RunAsAdministrator
<#
.SYNOPSIS
Stops only the December 23 SysAid pilot wrapper if it is still waiting after MSI success.
.NOTES
Author: UMD Libraries IT / Codex
Date: 2026-12-23
Version: 1.0.0
Run locally in elevated 64-bit PowerShell. Supports -WhatIf.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact='High')]
param()
begin { $ErrorActionPreference = 'Stop' }
end {
    try {
        if ($env:COMPUTERNAME -ne 'LIBRWK6L5KC14' -or -not [Environment]::Is64BitProcess) {
            throw 'Run in elevated 64-bit PowerShell on LIBRWK6L5KC14 only.'
        }
        $process = Get-Process -Id 18356 -ErrorAction SilentlyContinue
        if (-not $process) { Write-Output 'Wrapper has exited. Sync Company Portal.'; return }
        $expected = 'C:\Windows\IMECache\acc40bac-530b-4997-b589-94106896f146_5\9c60aad5-296c-438e-86be-f9ebbc96b8b2.ps1'
        $info = Get-CimInstance Win32_Process -Filter 'ProcessId=18356'
        if ($process.ProcessName -ne 'powershell' -or $process.SessionId -ne 0 -or
            $process.StartTime.ToString('yyyyMMddHHmm') -ne '202612230933' -or
            $info.CommandLine -notmatch ('(?i)\s-File\s+"?' + [regex]::Escape($expected) + '"?\s*$')) {
            throw 'Process identity differs from the pilot transcript. Nothing stopped.'
        }
        $agent = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\SysAid\InstalledProducts\SysAid'
        $marker = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\UMDLibraries\SysAidAgent' -ErrorAction SilentlyContinue
        if ($agent.DisplayVersion -ne '25.4.50.252' -or (Get-Service SysAidAgent).Status -ne 'Running' -or
            [int]$marker.PackageRevision -ge 4) {
            throw 'Agent state changed or revision 4 is complete. Nothing stopped.'
        }
        if ($PSCmdlet.ShouldProcess('LIBRWK6L5KC14 PowerShell PID 18356', 'Stop the SysAid pilot wrapper')) {
            if ($process.HasExited) { Write-Output 'Wrapper already exited.'; return }
            if (Get-CimInstance Win32_Process -Filter 'ParentProcessId=18356') {
                throw 'The wrapper still has a child process. Nothing stopped.'
            }
            Stop-Process -InputObject $process -Force -Confirm:$false
            Write-Output 'Wrapper stopped. Let Intune record the result, then use Company Portal Settings > Sync.'
        }
    } catch { throw }
}
