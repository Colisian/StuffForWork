<#
.SYNOPSIS
Runs the packaged SysAid uninstall script from Intune's PowerShell script installer.
.NOTES
Author: UMD Libraries IT / Codex
Date: 2026-12-23
Version: 1.0.0
The packaged script owns the transcript and MSI exit codes.
#>
[CmdletBinding(SupportsShouldProcess)]
param()
begin { $ErrorActionPreference = 'Stop' }
end {
    try {
        $ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
        $wrapper = Join-Path $ScriptDir 'Uninstall-SysAidAgent.ps1'
        if (-not (Test-Path -LiteralPath $wrapper -PathType Leaf) -or $wrapper -eq $PSCommandPath) {
            throw 'Expected the SysAid wrapper in the extracted Win32 package.'
        }
        $systemDir = if ([Environment]::Is64BitProcess) { 'System32' } else { 'Sysnative' }
        $hostPath = Join-Path $env:WINDIR "$systemDir\WindowsPowerShell\v1.0\powershell.exe"
        if ($PSCmdlet.ShouldProcess($env:COMPUTERNAME, 'Uninstall SysAid using the bundled wrapper')) {
            & $hostPath -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $wrapper
            exit $LASTEXITCODE
        }
    } catch {
        Write-Error $_ -ErrorAction Continue
        exit 1
    }
}
