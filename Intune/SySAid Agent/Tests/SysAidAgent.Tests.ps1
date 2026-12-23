<#
.SYNOPSIS
Validates SysAid scripts with isolated fixtures and mocked endpoint changes; never installs the agent.
.NOTES
Author: UMD Libraries IT / Codex
Date: 2026-12-23
Version: 1.1.0
Run with Windows PowerShell 5.1 and Pester 3 or later. Test registry data is isolated under HKCU.
#>
$ErrorActionPreference = 'Stop'
$projectDir = Split-Path -Parent $PSScriptRoot
$packageMetadata = Get-Content -LiteralPath (Join-Path $projectDir 'Package-Metadata.json') -Raw | ConvertFrom-Json
$testId = [guid]::NewGuid().ToString()
$testArtifactsRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'Artifacts'))
$testDir = Join-Path $testArtifactsRoot $testId
$registryRelative = 'SOFTWARE\UMDLibraries\SysAidTests\' + $testId
$registryRoot = 'HKCU:\' + $registryRelative
New-Item -ItemType Directory -Path $testDir -Force | Out-Null
$testSid = '*' + [Security.Principal.WindowsIdentity]::GetCurrent().User.Value + ':(OI)(CI)F'
& icacls.exe $testDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' $testSid | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Test directory ACL failed.' }
try {
    Describe 'SysAid source validation' {
        It 'parses all new PowerShell scripts in Windows PowerShell 5.1' {
            $files = @(Get-ChildItem -LiteralPath (Join-Path $projectDir 'Source') -Filter '*.ps1')
            $files += Get-Item -LiteralPath (Join-Path $projectDir 'Build-SysAidIntunePackage.ps1'), (Join-Path $projectDir 'New-SysAidTransform.ps1')
            foreach ($file in $files) {
                $tokens = $null; $parseErrors = $null
                [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$parseErrors) | Out-Null
                $parseErrors.Count | Should Be 0
            }
        }
        It 'keeps the original reviewed MSI unchanged and signed' {
            $metadata = Get-Content -LiteralPath (Join-Path $projectDir 'Package-Metadata.json') -Raw | ConvertFrom-Json
            (Get-FileHash -LiteralPath (Join-Path $projectDir $metadata.MsiSource)).Hash | Should Be $metadata.MsiSha256
            (Get-AuthenticodeSignature -LiteralPath (Join-Path $projectDir $metadata.MsiSource)).Status | Should Be 'Valid'
        }
        It 'uses the actual executable key file of the MSI service component' {
            $installer = New-Object -ComObject WindowsInstaller.Installer
            $database = $installer.OpenDatabase((Join-Path $projectDir $packageMetadata.MsiSource), 0)
            $view = $null; $record = $null
            try {
                # Follow service -> component -> key file; a service name need not match its executable.
                $query = "SELECT ``File``.``FileName`` FROM ``ServiceInstall``, ``Component``, ``File`` WHERE ``ServiceInstall``.``Name``='SysAidAgent' AND ``ServiceInstall``.``Component_``=``Component``.``Component`` AND ``Component``.``KeyPath``=``File``.``File``"
                $view = $database.OpenView($query); $view.Execute(); $record = $view.Fetch()
                $fileName = $record.GetType().InvokeMember('StringData', 'GetProperty', $null, $record, @(1))
                ($fileName -split '\|')[-1] | Should Be $packageMetadata.AgentExecutable
                $view.Close()
            } finally {
                foreach ($comObject in @($record, $view, $database, $installer)) {
                    if ($comObject) { [Runtime.InteropServices.Marshal]::FinalReleaseComObject($comObject) | Out-Null }
                }
            }
        }
        It 'creates a transform with ACCOUNTID and applies it to an MSI database without installing' {
            $configFile = Join-Path $testDir 'Fixture.json'
            @{ ServerUrl = 'https://fixture.invalid'; AccountId = "fixture'account"; Serial = 'TEST-ONLY-DO-NOT-DEPLOY' } |
                ConvertTo-Json | Set-Content -LiteralPath $configFile -Encoding UTF8
            $msiPath = Join-Path $projectDir $packageMetadata.MsiSource
            $mstPath = Join-Path $testDir 'Fixture.mst'
            & (Join-Path $projectDir 'New-SysAidTransform.ps1') -MsiPath $msiPath -ConfigPath $configFile -OutputPath $mstPath
            $installer = New-Object -ComObject WindowsInstaller.Installer
            $copyPath = Join-Path $testDir 'Fixture.msi'
            Copy-Item -LiteralPath $msiPath -Destination $copyPath
            $database = $installer.OpenDatabase($copyPath, 1)
            try {
                $database.ApplyTransform($mstPath, 0)
                foreach ($name in @('ACCOUNTID', 'SERVERURL', 'SERIAL', 'ALLOWSUBMITSR', 'MsiHiddenProperties')) {
                    $view = $database.OpenView("SELECT ``Value`` FROM ``Property`` WHERE ``Property``='$name'")
                    $view.Execute(); $record = $view.Fetch()
                    $value = $record.GetType().InvokeMember('StringData', 'GetProperty', $null, $record, @(1))
                    switch ($name) {
                        'ACCOUNTID' { $value | Should Be "fixture'account" }
                        'SERVERURL' { $value | Should Be 'https://fixture.invalid' }
                        'SERIAL' { $value | Should Be 'TEST-ONLY-DO-NOT-DEPLOY' }
                        'ALLOWSUBMITSR' { $value | Should Be '0' }
                        'MsiHiddenProperties' { $value | Should Match '(^|;)SERIAL(;|$)' }
                    }
                    $view.Close()
                    [Runtime.InteropServices.Marshal]::FinalReleaseComObject($record) | Out-Null
                    [Runtime.InteropServices.Marshal]::FinalReleaseComObject($view) | Out-Null
                }
            } finally {
                [Runtime.InteropServices.Marshal]::FinalReleaseComObject($database) | Out-Null
                [Runtime.InteropServices.Marshal]::FinalReleaseComObject($installer) | Out-Null
            }
        }
    }
    Describe 'Real shell shortcuts in isolated desktop and Start menu folders' {
        BeforeEach {
            $script:helper = Join-Path $projectDir 'Source\Set-SysAidDesktopShortcut.ps1'
            $script:programs = Join-Path $testDir 'Programs'
            $script:publicDesktop = Join-Path $testDir 'Public Desktop'
            $script:oneDrive = Join-Path $testDir 'OneDrive - Test\Desktop'
            New-Item -ItemType Directory -Path $programs,$publicDesktop,$oneDrive -Force | Out-Null
            $script:startLink = Join-Path $programs 'SysAid - UMD Libraries.lnk'
            $script:options = @{
                InstallLocation = $testDir
                ServerUrl = 'https://ticketing.lib.umd.edu'
                DesktopPaths = @($publicDesktop,$oneDrive)
                ProgramsPath = $programs
                ShortcutName = @('SysAid','Help Desk.lnk','','SysAid Agent')
            }
            $script:wsh = New-Object -ComObject WScript.Shell
        }
        It 'leaves both folders untouched in WhatIf mode' {
            $url = Join-Path $oneDrive 'Help Desk.url'
            Set-Content -LiteralPath $url -Value '[InternetShortcut]','URL=https://ticketing.lib.umd.edu/' -Encoding ASCII
            & $helper @options -WhatIf
            Test-Path -LiteralPath $url | Should Be $true
            Test-Path -LiteralPath $startLink | Should Be $false
        }
        It 'removes visible and hidden agent links and verifies the shared portal shortcut twice' {
            $url = Join-Path $oneDrive 'Help Desk.url'
            Set-Content -LiteralPath $url -Value '[InternetShortcut]','URL=https://ticketing.lib.umd.edu/login.jsp' -Encoding ASCII
            $oldLink = Join-Path $publicDesktop 'SysAid.lnk'
            $old = $wsh.CreateShortcut($oldLink)
            $old.TargetPath = Join-Path $testDir 'SysAidSessionUtilities.exe'
            $old.Save()
            (Get-Item -LiteralPath $oldLink -Force).Attributes = [IO.FileAttributes]::Hidden
            $unrelated = Join-Path $oneDrive 'SysAid.url'
            Set-Content -LiteralPath $unrelated -Value 'URL=https://ticketing.lib.umd.edu.example.org/' -Encoding ASCII
            $unrelatedLink = Join-Path $oneDrive 'SysAid Agent.lnk'
            $other = $wsh.CreateShortcut($unrelatedLink)
            $other.TargetPath = Join-Path $env:WINDIR 'notepad.exe'
            $other.Save()
            1..2 | ForEach-Object { & $helper @options -WarningAction SilentlyContinue | Out-Null }
            Test-Path -LiteralPath $oldLink | Should Be $false
            Test-Path -LiteralPath $url | Should Be $false
            Test-Path -LiteralPath $unrelated | Should Be $true
            Test-Path -LiteralPath $unrelatedLink | Should Be $true
            $start = $wsh.CreateShortcut($startLink)
            $start.TargetPath | Should Be (Join-Path $env:WINDIR 'explorer.exe')
            $start.Arguments | Should Be '"https://ticketing.lib.umd.edu/"'
        }
        It 'removes the managed link on uninstall and tolerates an absent link' {
            & $helper @options -WarningAction SilentlyContinue | Out-Null
            Test-Path -LiteralPath $startLink | Should Be $true
            & $helper -ProgramsPath $programs -Remove
            & $helper -ProgramsPath $programs -Remove
            Test-Path -LiteralPath $startLink | Should Be $false
        }
        It 'preserves an unmanaged Start menu entry during uninstall' {
            $other = $wsh.CreateShortcut($startLink)
            $other.TargetPath = Join-Path $env:WINDIR 'notepad.exe'
            $other.Description = 'unmanaged'
            $other.Save()
            & $helper -ProgramsPath $programs -Remove -WarningAction SilentlyContinue
            $wsh.CreateShortcut($startLink).Description | Should Be 'unmanaged'
        }
    }
    Describe 'SysAid installer return codes and verification' {
        BeforeEach {
            $global:sysAidFixture = @{ Installed = $false; ExitCode = 0; WrongAccount = $false; StartFails = $false; ExecutableExists = $true; Version = '25.4.50.252'; Preference = '0' }
            $global:sysAidFakeConfig = '{"MsiFile":"Fixture.msi","MsiSha256":"test","TransformSha256":"test","MinimumVersion":"25.4.50.252","AgentExecutable":"SysAidSM.exe","ServerUrl":"https://ticketing.lib.umd.edu","AccountId":"umlibraryitd","PackageRevision":4}'
            $source = Get-Content -LiteralPath (Join-Path $projectDir 'Source\Install-SysAidAgent.ps1') -Raw
            # Only the elevation check is bypassed in this test copy. Every endpoint mutation is mocked.
            $source = $source.Replace('if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))', 'if ($false)')
            $script:installFixture = Join-Path $testDir 'Install-Fixture.ps1'
            Set-Content -LiteralPath $installFixture -Value $source -Encoding UTF8
            # Keep installer tests isolated; the real shortcut helper is exercised on test files below.
            Set-Content -LiteralPath (Join-Path $testDir 'Set-SysAidDesktopShortcut.ps1') -Value '[CmdletBinding(SupportsShouldProcess)]param([string[]]$ShortcutName, $ServerUrl, $InstallLocation,[switch]$Remove)' -Encoding UTF8
            Mock Get-Content { $global:sysAidFakeConfig } -ParameterFilter { $LiteralPath -like '*Deployment.json' }
            Mock Get-FileHash { [pscustomobject]@{ Hash = 'test' } }
            Mock Test-Path { $global:sysAidFixture.Installed } -ParameterFilter { $LiteralPath -eq 'HKLM:\SOFTWARE\SysAid\InstalledProducts\SysAid' }
            Mock Test-Path { $false } -ParameterFilter { $Path -like '*WOW6432Node*' }
            Mock Test-Path { $global:sysAidFixture.ExecutableExists } -ParameterFilter { $LiteralPath -like '*SysAidSM.exe' }
            Mock Test-Path { $false } -ParameterFilter { $LiteralPath -eq 'HKLM:\SOFTWARE\UMDLibraries\SysAidAgent' }
            Mock Get-ItemProperty { [pscustomobject]@{ DisplayVersion = $global:sysAidFixture.Version; AllowSubmitSR = $global:sysAidFixture.Preference; ServerURL = 'https://ticketing.lib.umd.edu'; AccountID = $(if ($global:sysAidFixture.WrongAccount) { 'different' } else { 'umlibraryitd' }); InstallLocation = 'C:\Program Files\SysAid' } }
            Mock Get-Service {
                if ($global:sysAidFixture.Installed) {
                    $service = [pscustomobject]@{ Status = 'Running' }
                    $service | Add-Member ScriptMethod WaitForStatus { param($Status, $Timeout) }
                    $service
                }
            }
            Mock Start-Process { if ($global:sysAidFixture.ExitCode -in @(0, 3010)) { $global:sysAidFixture.Installed = $true; $global:sysAidFixture.Version = '25.4.50.252' }; [pscustomobject]@{ ExitCode = $global:sysAidFixture.ExitCode } }
            Mock Start-Service { if ($global:sysAidFixture.StartFails) { throw 'Fixture service start failure' } }
            Mock Set-Service {}
            Mock Set-ItemProperty {}
            Mock New-Item {}
            Mock Start-Transcript {}
            Mock Stop-Transcript {}
            Mock Write-Error {}
            Mock icacls.exe { $global:LASTEXITCODE = 0 }
        }
        It 'returns 0 only after successful install verification and completion marker' {
            & $installFixture | Out-Null
            $LASTEXITCODE | Should Be 0
            Assert-MockCalled Set-ItemProperty -Times 4 -Exactly -Scope It
        }
        It 'upgrades the previous release with the desktop option disabled' {
            $global:sysAidFixture.Installed = $true
            $global:sysAidFixture.Version = '24.4.60.68'
            & $installFixture | Out-Null
            $LASTEXITCODE | Should Be 0
            Assert-MockCalled Start-Process -Scope It -Times 1 -Exactly -ParameterFilter { $ArgumentList -like '/i * ALLOWSUBMITSR=0 *' }
        }
        It 'disables the old shortcut preference without downgrading a newer agent' {
            $global:sysAidFixture.Installed = $true
            $global:sysAidFixture.Version = '26.1.0.0'
            $global:sysAidFixture.Preference = '1'
            & $installFixture | Out-Null
            $LASTEXITCODE | Should Be 0
            Assert-MockCalled Start-Process -Scope It -Times 0 -Exactly
            Assert-MockCalled Set-ItemProperty -Scope It -Times 1 -Exactly -ParameterFilter { $Name -eq 'AllowSubmitSR' -and $Value -eq '0' }
        }
        It 'completes a previously successful MSI install without reinstalling or repairing it' {
            $global:sysAidFixture.Installed = $true
            & $installFixture | Out-Null
            $LASTEXITCODE | Should Be 0
            Assert-MockCalled Start-Process -Times 0 -Exactly -Scope It
            Assert-MockCalled Set-ItemProperty -Times 1 -Exactly -Scope It -ParameterFilter { $Name -eq 'PackageRevision' -and $Value -eq 4 }
        }
        It 'still rejects a missing real service executable without writing completion' {
            $global:sysAidFixture.ExecutableExists = $false
            & $installFixture | Out-Null
            $LASTEXITCODE | Should Be 1
            Assert-MockCalled Set-ItemProperty -Times 0 -Exactly -Scope It
        }
        It 'preserves MSI retry code 1618 without writing a completion marker' {
            $global:sysAidFixture.ExitCode = 1618
            & $installFixture | Out-Null
            $LASTEXITCODE | Should Be 1618
            Assert-MockCalled Set-ItemProperty -Times 0 -Exactly -Scope It
        }
        It 'preserves MSI reboot code 3010 when the service needs a reboot' {
            $global:sysAidFixture.ExitCode = 3010; $global:sysAidFixture.StartFails = $true
            & $installFixture -WarningAction SilentlyContinue | Out-Null
            $LASTEXITCODE | Should Be 3010
            Assert-MockCalled Set-ItemProperty -Times 4 -Exactly -Scope It
        }
        It 'reports failure and does not mark an MSI failure complete' {
            $global:sysAidFixture.ExitCode = 1603
            & $installFixture | Out-Null
            $LASTEXITCODE | Should Be 1
            Assert-MockCalled Set-ItemProperty -Times 0 -Exactly -Scope It
        }
        It 'refuses an existing installation enrolled in another account' {
            $global:sysAidFixture.Installed = $true; $global:sysAidFixture.WrongAccount = $true
            & $installFixture | Out-Null
            $LASTEXITCODE | Should Be 1
            Assert-MockCalled Start-Process -Times 0 -Exactly -Scope It
        }
        It 'makes no endpoint changes with WhatIf' {
            & $installFixture -WhatIf | Out-Null
            Assert-MockCalled Start-Process -Times 0 -Exactly -Scope It
            Assert-MockCalled Set-ItemProperty -Times 0 -Exactly -Scope It
            Assert-MockCalled New-Item -Times 0 -Exactly -Scope It
        }
    }
    Describe 'SysAid uninstaller safety and return codes' {
        BeforeEach {
            $global:sysAidRemovalFixture = @{ Product = $true; Removed = $false; ExitCode = 0 }
            $source = Get-Content -LiteralPath (Join-Path $projectDir 'Source\Uninstall-SysAidAgent.ps1') -Raw
            $source = $source.Replace('if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))', 'if ($false)')
            $script:uninstallFixture = Join-Path $testDir 'Uninstall-Fixture.ps1'
            Set-Content -LiteralPath $uninstallFixture -Value $source -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $testDir 'Set-SysAidDesktopShortcut.ps1') -Value '[CmdletBinding(SupportsShouldProcess)]param([switch]$Remove)' -Encoding UTF8
            Mock Get-ChildItem { if ($global:sysAidRemovalFixture.Product) { [pscustomobject]@{ PSPath = 'HKLM:\FixtureProduct' } } } -ParameterFilter { $LiteralPath -like 'HKLM:*' }
            Mock Get-ItemProperty { [pscustomobject]@{
                DisplayName = 'SysAid Agent'; Publisher = 'SysAid'; WindowsInstaller = 1
                PSChildName = '{A7D33BB7-42C0-47D8-A7FF-2640577D1CA1}'; PSPath = 'HKLM:\FixtureProduct'
            } }
            Mock Test-Path {
                if ($LiteralPath -like '*WOW6432Node*') { return $false }
                if ($LiteralPath -eq 'HKLM:\FixtureProduct') { return (-not $global:sysAidRemovalFixture.Removed) }
                return $true
            } -ParameterFilter { $LiteralPath -like 'HKLM:*' }
            Mock Get-Service {
                if ($global:sysAidRemovalFixture.Product -and -not $global:sysAidRemovalFixture.Removed) { [pscustomobject]@{ Status = 'Running' } }
            }
            Mock Start-Process {
                if ($global:sysAidRemovalFixture.ExitCode -in @(0, 1605, 1614)) { $global:sysAidRemovalFixture.Removed = $true }
                [pscustomobject]@{ ExitCode = $global:sysAidRemovalFixture.ExitCode }
            }
            Mock New-Item {}
            Mock Remove-Item {}
            Mock Start-Transcript {}
            Mock Stop-Transcript {}
            Mock Write-Error {}
            Mock icacls.exe { $global:LASTEXITCODE = 0 }
        }
        It 'removes the MSI by GUID and clears the marker after verification' {
            & $uninstallFixture | Out-Null
            $LASTEXITCODE | Should Be 0
            Assert-MockCalled Start-Process -Times 1 -Exactly -Scope It -ParameterFilter { $ArgumentList -like '/x {A7D33BB7-42C0-47D8-A7FF-2640577D1CA1}*' }
            Assert-MockCalled Remove-Item -Times 1 -Exactly -Scope It
        }
        It 'returns 0 if the agent is already absent' {
            $global:sysAidRemovalFixture.Product = $false
            & $uninstallFixture | Out-Null
            $LASTEXITCODE | Should Be 0
            Assert-MockCalled Start-Process -Times 0 -Exactly -Scope It
        }
        It 'preserves retry code 1618 and the completion marker' {
            $global:sysAidRemovalFixture.ExitCode = 1618
            & $uninstallFixture | Out-Null
            $LASTEXITCODE | Should Be 1618
            Assert-MockCalled Remove-Item -Times 0 -Exactly -Scope It
        }
        It 'preserves reboot code 3010 even if removal is pending a restart' {
            $global:sysAidRemovalFixture.ExitCode = 3010
            & $uninstallFixture | Out-Null
            $LASTEXITCODE | Should Be 3010
        }
        It 'reports failure and retains the marker for an MSI uninstall failure' {
            $global:sysAidRemovalFixture.ExitCode = 1603
            & $uninstallFixture | Out-Null
            $LASTEXITCODE | Should Be 1
            Assert-MockCalled Remove-Item -Times 0 -Exactly -Scope It
        }
        It 'does not remove anything with WhatIf' {
            & $uninstallFixture -WhatIf | Out-Null
            Assert-MockCalled Start-Process -Times 0 -Exactly -Scope It
            Assert-MockCalled Remove-Item -Times 0 -Exactly -Scope It
        }
    }
    Describe 'SysAid detection against isolated user registry fixtures' {
        BeforeEach {
            $script:agentPath = Join-Path $registryRoot 'Agent'
            $script:markerPath = Join-Path $registryRoot 'Marker'
            New-Item -Path $agentPath, $markerPath -Force | Out-Null
            foreach ($path in @($agentPath, $markerPath)) {
                Set-ItemProperty -LiteralPath $path -Name ServerUrl -Value 'https://ticketing.lib.umd.edu'
                Set-ItemProperty -LiteralPath $path -Name AccountId -Value 'umlibraryitd'
            }
            Set-ItemProperty -LiteralPath $agentPath -Name DisplayVersion -Value '25.4.50.252'
            Set-ItemProperty -LiteralPath $agentPath -Name InstallLocation -Value $testDir
            Set-ItemProperty -LiteralPath $markerPath -Name PackageRevision -Value $packageMetadata.PackageRevision
            Set-Content -LiteralPath (Join-Path $testDir $packageMetadata.AgentExecutable) -Value 'Non-executable test fixture'
            $detection = Get-Content -LiteralPath (Join-Path $projectDir 'Intune\Detect-SysAidAgent.ps1') -Raw
            $detection = $detection.Replace("::OpenBaseKey('LocalMachine', 'Registry64')", "::OpenBaseKey('CurrentUser', 'Registry64')")
            $detection = $detection.Replace('SOFTWARE\SysAid\InstalledProducts\SysAid', ($registryRelative + '\Agent')).Replace('SOFTWARE\UMDLibraries\SysAidAgent', ($registryRelative + '\Marker'))
            $script:fixtureLink = Join-Path $testDir 'SysAid - UMD Libraries.lnk'
            Set-Content -LiteralPath $fixtureLink -Value 'start link fixture'
            $detection = $detection.Replace("[Environment]::GetFolderPath('CommonPrograms')", "'" + $testDir.Replace("'", "''") + "'")
            $script:detectionFixture = Join-Path $testDir 'Detect-Fixture.ps1'
            Set-Content -LiteralPath $detectionFixture -Value $detection -Encoding UTF8
            Mock Get-Service { [pscustomobject]@{ Status = 'Stopped' } }
        }
        It 'detects the configured agent even when the service is temporarily stopped' {
            $output = @(& $detectionFixture)
            $LASTEXITCODE | Should Be 0
            $output.Count | Should Be 1
        }
        It 'accepts a newer agent after a SysAid-managed update' {
            Set-ItemProperty -LiteralPath $agentPath -Name DisplayVersion -Value '26.1.0.0'
            & $detectionFixture | Out-Null
            $LASTEXITCODE | Should Be 0
        }
        It 'rejects another server with no success output' {
            Set-ItemProperty -LiteralPath $agentPath -Name ServerUrl -Value 'https://wrong.invalid'
            $output = @(& $detectionFixture)
            $LASTEXITCODE | Should Be 1
            $output.Count | Should Be 0
        }
        It 'rejects an older agent' {
            Set-ItemProperty -LiteralPath $agentPath -Name DisplayVersion -Value '24.4.60.68'
            & $detectionFixture | Out-Null
            $LASTEXITCODE | Should Be 1
        }
        It 'rejects missing shared Start menu links' {
            Remove-Item -LiteralPath $fixtureLink -Force
            & $detectionFixture | Out-Null
            $LASTEXITCODE | Should Be 1
        }
        It 'rejects missing completion markers' {
            Remove-Item -LiteralPath $markerPath -Recurse -Force
            & $detectionFixture | Out-Null
            $LASTEXITCODE | Should Be 1
        }
        It 'rejects a missing agent executable' {
            Remove-Item -LiteralPath (Join-Path $testDir $packageMetadata.AgentExecutable) -Force
            & $detectionFixture | Out-Null
            $LASTEXITCODE | Should Be 1
        }
        It 'rejects an obsolete completion revision so corrected validation runs' {
            Set-ItemProperty -LiteralPath $markerPath -Name PackageRevision -Value 3
            & $detectionFixture | Out-Null
            $LASTEXITCODE | Should Be 1
        }
    }
} finally {
    Remove-Variable -Name sysAidFixture, sysAidFakeConfig, sysAidRemovalFixture -Scope Global -ErrorAction SilentlyContinue
    if ($registryRoot.StartsWith('HKCU:\SOFTWARE\UMDLibraries\SysAidTests\')) {
        if (Test-Path -LiteralPath $registryRoot) { Remove-Item -LiteralPath $registryRoot -Recurse -Force }
    }
    $resolvedTest = [IO.Path]::GetFullPath($testDir)
    if ($resolvedTest.StartsWith(($testArtifactsRoot + '\'), [StringComparison]::OrdinalIgnoreCase)) {
        if (Test-Path -LiteralPath $resolvedTest) { Remove-Item -LiteralPath $resolvedTest -Recurse -Force }
    }
}
