<#
.SYNOPSIS
Manages the shared SysAid Start menu entry and removes recognized legacy desktop links.
.NOTES
Author: UMD Libraries IT / Codex
Date: 2026-12-23
Version: 1.1.0
The parent wrapper records the transcript. Path overrides allow isolated testing.
#>
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName='Install')]
param(
    [Parameter(Mandatory, ParameterSetName='Install')][string]$InstallLocation,
    [Parameter(Mandatory, ParameterSetName='Install')][uri]$ServerUrl,
    [Parameter(ParameterSetName='Install')][AllowEmptyString()][string[]]$ShortcutName = @('SysAid','SysAid Agent'),
    [Parameter(ParameterSetName='Install')][string[]]$DesktopPaths,
    [Parameter(Mandatory, ParameterSetName='Remove')][switch]$Remove,
    [string]$ProgramsPath = [Environment]::GetFolderPath('CommonPrograms')
)
begin { $ErrorActionPreference = 'Stop' }
end {
    $shell = $null
    try {
        $startPath = Join-Path $ProgramsPath 'SysAid - UMD Libraries.lnk'
        $description = 'Open the SysAid portal for UMD Libraries'
        $shell = New-Object -ComObject WScript.Shell
        $exists = Test-Path -LiteralPath $startPath -PathType Leaf
        if ($exists -and ((Get-Item -LiteralPath $startPath -Force).LinkType -or
            $shell.CreateShortcut($startPath).Description -ne $description)) {
            if ($Remove) { Write-Warning 'Preserving an unmanaged Start menu link.'; return }
            throw "An unmanaged shortcut already exists at $startPath."
        }
        if ($Remove) {
            if ($exists -and $PSCmdlet.ShouldProcess($startPath, 'Remove managed Start menu shortcut')) {
                Remove-Item -LiteralPath $startPath -Force
            }
            return
        }
        if (-not $ServerUrl.IsAbsoluteUri -or $ServerUrl.Scheme -ne 'https' -or $ServerUrl.UserInfo) {
            throw 'Expected an HTTPS SysAid portal URL without credentials.'
        }
        # Explorer hands the URL to the signed-in user's default browser.
        $target = Join-Path $env:WINDIR 'explorer.exe'
        $arguments = '"' + $ServerUrl.AbsoluteUri + '"'
        if ($PSCmdlet.ShouldProcess($startPath, 'Create or refresh shared SysAid portal shortcut')) {
            $link = $shell.CreateShortcut($startPath)
            $link.TargetPath = $target
            $link.Arguments = $arguments
            $link.Description = $description
            $icon = Join-Path $InstallLocation 'sysaid.ico'
            if (Test-Path -LiteralPath $icon -PathType Leaf) { $link.IconLocation = "$icon,0" }
            $link.Save()
            $saved = $shell.CreateShortcut($startPath)
            if ($saved.TargetPath -ine $target -or $saved.Arguments -cne $arguments -or $saved.Description -ne $description) {
                throw 'The shared SysAid Start menu shortcut failed verification.'
            }
            Write-Output "Verified all-users Start menu shortcut at $startPath"
        }
        if (-not $PSBoundParameters.ContainsKey('DesktopPaths')) {
            $DesktopPaths = @([Environment]::GetFolderPath('CommonDesktopDirectory'))
            foreach ($userProfile in @(Get-CimInstance -ClassName Win32_UserProfile -Filter 'Special=False')) {
                $root = $userProfile.LocalPath
                if ($root -notmatch '^[A-Za-z]:\\' -or -not (Test-Path -LiteralPath $root -PathType Container)) { continue }
                if ((Get-Item -LiteralPath $root -Force).LinkType) { continue }
                $DesktopPaths += Join-Path $root 'Desktop'
                foreach ($drive in @(Get-ChildItem -LiteralPath $root -Directory -Filter 'OneDrive*' -Force -ErrorAction SilentlyContinue)) {
                    if (-not $drive.LinkType) { $DesktopPaths += Join-Path $drive.FullName 'Desktop' }
                }
            }
        }
        $names = @($ShortcutName | Where-Object { $_ -and $_ -notmatch '[\\/:*?"<>|]' } |
            ForEach-Object { $_ -replace '\.(lnk|url)$', '' } | Sort-Object -Unique)
        $agentTargets = foreach ($file in 'SysAidSessionUtilities.exe','SysAidSM.exe','SysAidWorker.exe','SysAidAgent.exe') {
            Join-Path $InstallLocation $file
        }
        $portal = '^' + [regex]::Escape($ServerUrl.GetLeftPart('Authority')) + '(?:[/?#]|$)'
        foreach ($desktop in @($DesktopPaths | Where-Object { $_ } | Sort-Object -Unique)) {
            $folder = Get-Item -LiteralPath $desktop -Force -ErrorAction SilentlyContinue
            if (-not $folder.PSIsContainer -or $folder.LinkType) { continue }
            foreach ($name in $names) {
                foreach ($extension in '.lnk','.url') {
                    $path = Join-Path $desktop ($name + $extension)
                    $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
                    if (-not $item -or $item.PSIsContainer -or $item.LinkType) { continue }
                    # Never run or promote a user's link. Preserve unrelated same-name shortcuts.
                    try {
                        if ($extension -eq '.url') {
                            $url = Get-Content -LiteralPath $path -TotalCount 64 | Where-Object { $_ -match '^URL=' } | Select-Object -First 1
                            $recognized = ($url -replace '^URL=', '') -match $portal
                        } else {
                            $old = $shell.CreateShortcut($path)
                            $recognized = $old.TargetPath -in $agentTargets -or $old.TargetPath -match $portal -or
                                ($old.Arguments.Trim('"') -match $portal)
                        }
                    } catch { Write-Warning "Could not inspect shortcut at $path"; continue }
                    if (-not $recognized) { Write-Warning "Preserving unrecognized shortcut at $path"; continue }
                    if ($PSCmdlet.ShouldProcess($path, 'Remove verified SysAid desktop shortcut')) {
                        Remove-Item -LiteralPath $path -Force
                        Write-Output "Removed desktop shortcut at $path"
                    }
                }
            }
        }
    } finally {
        if ($shell) { [Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell) | Out-Null }
    }
}
