<#
.SYNOPSIS
Hides existing SysAid desktop shortcuts without deleting them.
.NOTES
Author: UMD Libraries IT / Codex
Date: 2026-11-18
Version: 1.0.0
Called by the installer as SYSTEM. Its output is captured by the install transcript.
DesktopPaths can be supplied for an isolated manual test.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [AllowEmptyString()][string]$ShortcutName = 'SysAid',
    [string[]]$DesktopPaths
)
begin { $ErrorActionPreference = 'Stop' }
end {
    try {
        if ([string]::IsNullOrWhiteSpace($ShortcutName)) { $ShortcutName = 'SysAid' }
        if ($ShortcutName -match '[\\/:*?"<>|]' -or $ShortcutName -in @('.', '..')) { throw 'Invalid SysAid shortcut name.' }
        $shortcutBaseName = $ShortcutName -replace '(?i)\.(lnk|url)$', ''
        if (-not $DesktopPaths) {
            $DesktopPaths = @([Environment]::GetFolderPath('CommonDesktopDirectory'))
            # SYSTEM's own Desktop is not the users' Desktop. Inspect existing local profiles instead.
            foreach ($profile in @(Get-CimInstance -ClassName Win32_UserProfile -Filter 'Special=False')) {
                if ([string]::IsNullOrWhiteSpace($profile.LocalPath)) { continue }
                $DesktopPaths += Join-Path $profile.LocalPath 'Desktop'
                if (Test-Path -LiteralPath $profile.LocalPath -PathType Container) {
                    foreach ($oneDrive in @(Get-ChildItem -LiteralPath $profile.LocalPath -Directory -Filter 'OneDrive*' -Force)) {
                        $DesktopPaths += Join-Path $oneDrive.FullName 'Desktop'
                    }
                }
            }
        }
        $foundCount = 0
        foreach ($desktop in @($DesktopPaths | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)) {
            foreach ($extension in @('.lnk', '.url')) {
                $shortcutPath = Join-Path $desktop ($shortcutBaseName + $extension)
                if (-not (Test-Path -LiteralPath $shortcutPath -PathType Leaf)) { continue }
                $foundCount++
                $shortcut = Get-Item -LiteralPath $shortcutPath -Force
                if (($shortcut.Attributes -band [IO.FileAttributes]::Hidden) -ne 0) { continue }
                if ($PSCmdlet.ShouldProcess($shortcutPath, 'Set Hidden attribute on SysAid desktop shortcut')) {
                    # Preserve other attributes such as ReadOnly and Archive.
                    $shortcut.Attributes = $shortcut.Attributes -bor [IO.FileAttributes]::Hidden
                    Write-Output "Hidden SysAid desktop shortcut: $shortcutPath"
                }
            }
        }
        if ($foundCount -eq 0) { Write-Output 'No existing SysAid desktop shortcuts found to hide.' }
    } catch { throw }
}
