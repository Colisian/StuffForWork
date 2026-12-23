# SysAid Windows Agent Intune Deployment

Revision 4 deploys SysAid Agent **25.4.50.252** to Windows x64 devices and adds **SysAid - UMD Libraries** to Start for all users. The shared shortcut opens [the UMD Libraries ticketing portal](https://ticketing.lib.umd.edu/) in the user's browser. The agent enrolls under `umlibraryitd`.

---

## Table of Contents

- [[#Updating the Intune App]]
- [[#Start Menu and Desktop]]
- [[#Deployment Files]]
- [[#Intune App Setup]]
- [[#Pilot and Verification]]
- [[#Network and Security]]
- [[#Troubleshooting]]
- [[#Uninstall and Rollback]]
- [[#Rebuilding and Updating]]
- [[#Validation and Sources]]

---

## Updating the Intune App
> [[#Table of Contents|↑ Back to TOC]]

1. Review the current assignments before saving changes. If the existing app is required across the fleet, use a separate pilot app with no overlapping assignments.
2. Replace the Win32 content with `Build\Output\Install-SysAidAgent.intunewin`. Set the displayed version to `25.4.50.252`.
3. For **PowerShell script installer**, upload `Intune\Invoke-SysAidInstall.ps1` and `Intune\Invoke-SysAidUninstall.ps1` in the corresponding fields. For **Command line**, keep the commands below. Keep install behavior set to **System**.
4. Replace the detection rule with `Intune\Detect-SysAidAgent.ps1`. An existing `SysAidSessionUtilities.exe` can satisfy a file-exists rule on the previous release and skip the upgrade.
5. Test a fresh install and an upgrade from `24.4.60.68`. Existing healthy agents at or above the minimum version receive shortcut setup without an MSI downgrade. Confirm the revision 4 marker and asset check-in.

The November pilot's MSI returned 0, but the old wrapper then checked for `SysAidAgent.exe`. This release checks `SysAidSM.exe`, the MSI key file for the `SysAidAgent` service. If logs still show the earlier message, check the latest transcript timestamp and replace any older install script stored separately in Intune.

---

## Start Menu and Desktop
> [[#Table of Contents|↑ Back to TOC]]

- The transform and install command set `ALLOWSUBMITSR=0`. The wrapper also updates the existing `AllowSubmitSR` registry preference when needed.
- The installer creates and verifies `%ProgramData%\Microsoft\Windows\Start Menu\Programs\SysAid - UMD Libraries.lnk`. This is an All apps entry. It does not pin anything to Start or the taskbar.
- The helper checks the Public desktop, local profile desktops and standard OneDrive desktop paths for `.lnk` and `.url` files named SysAid, SysAid Agent, or the configured shortcut name. It removes recognized SysAid targets, including previously hidden links. Unrecognized targets are preserved. Check the install transcript for warnings.
- In the [SysAid Agent Settings profile](https://documentation.sysaid.com/classic/docs/agent-settings-form) applied to the pilot computers, clear **Install Submit Service Record Shortcut**. Check the profile for existing devices too. The wrapper runs during installation. It does not monitor future server policy changes or newly synced desktop files.

After a check-in and another sign-in, open Start as a standard user, search for **SysAid - UMD Libraries**, and verify the portal opens and the desktop stays clear. Repeat with a second profile. In the signed-in user's PowerShell session, check the desktop paths and saved link with these commands.

```powershell
$start = Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'SysAid - UMD Libraries.lnk'
if (Test-Path -LiteralPath $start) {
    (New-Object -ComObject WScript.Shell).CreateShortcut($start) | Select-Object TargetPath, Arguments
}
$desktops = [Environment]::GetFolderPath('CommonDesktopDirectory'), [Environment]::GetFolderPath('DesktopDirectory')
Get-ChildItem -LiteralPath $desktops -Force -File |
    Where-Object { $_.Extension -in '.lnk', '.url' -and $_.BaseName -like '*SysAid*' }
```

---

## Deployment Files
> [[#Table of Contents|↑ Back to TOC]]

| Item | Location or value |
|---|---|
| Upload package | `Build\Output\Install-SysAidAgent.intunewin` in this project folder |
| Detection script to upload | `Intune\Detect-SysAidAgent.ps1` in this project folder |
| PowerShell installer uploads | `Intune\Invoke-SysAidInstall.ps1`, `Intune\Invoke-SysAidUninstall.ps1` |
| Wrappers inside the package | `Source\Install-SysAidAgent.ps1`, `Source\Uninstall-SysAidAgent.ps1` |
| Bundled shortcut helper | `Source\Set-SysAidDesktopShortcut.ps1` |
| Staged package contents | `Build\Staging` in this project folder |
| Local build configuration | `Build\BuildConfig.json` in this project folder |
| Build hashes and metadata | `Build\Output\Build-Manifest.json` in this project folder |
| Endpoint deployment logs | `C:\ProgramData\UMDLibraries\SysAid` |
| Reviewed MSI | `Build\Source\SysAidAgentMSI_12-22\SysAidAgentx64_WIX.msi`, version `25.4.50.252`, x64 |
| Agent service and executable | Service `SysAidAgent`; executable `SysAidSM.exe` |
| Deployment revision | 4 with installer version 1.1.0 |
| Product code | `{A7D33BB7-42C0-47D8-A7FF-2640577D1CA1}` |
| MSI SHA256 | `8418651F697B4D00C645EF4C35A7200D93B252AA49DBD933375CD097CA9BF124` |

The MSI has a valid SysAid Technologies signature. The generated transform supplies `ACCOUNTID`, `SERVERURL`, and `SERIAL` without modifying the original signed MSI. Use `ACCOUNTID` for this MSI.

The staged source contains the two deployment scripts, shortcut helper, MSI, transform, and public deployment metadata. The serial stays in the build configuration and transform. Keep both private. Build configuration, transform, output, and review images are organized under this project folder. The populated `Build` folder is excluded from Git and retains restricted local access; it is inside OneDrive and subject to that folder's synchronization and sharing settings.

Revision 3 is preserved under `Build\Archive\24.4.60.68-r3`. Limit access to archived packages and transforms as well as the current build.

---

## Intune App Setup
> [[#Table of Contents|↑ Back to TOC]]

For a new deployment in the Intune admin center, create **Windows app (Win32)** and upload the package listed above.

### Method A Command line

This is the default deployment method. The scripts are versioned inside the package.

**Install command:**

```text
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Install-SysAidAgent.ps1
```

**Uninstall command:**

```text
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Uninstall-SysAidAgent.ps1
```

Both scripts automatically enter 64-bit Windows PowerShell if Intune starts a 32-bit host. They require no PowerShell 7 installation.

| Setting | Value |
|---|---|
| Name | UMD Libraries SysAid Agent |
| Publisher | SysAid Technologies LTD |
| Install behavior | System |
| Installation time | 30 minutes |
| Device restart behavior | Determine behavior based on return codes |
| Allow available uninstall | No |
| Architecture | x64 only; exclude x86 and ARM64 |
| Minimum OS | Select the supported Windows 11 release baseline for your fleet |
| Dependencies | None added by these wrappers |
| Assignments | Required to a Windows pilot **device** group first |

The vendor installer determines its prerequisites. The wrapper does not automatically enable legacy .NET features. Confirm the chosen agent release is compatible with your SysAid server before broad deployment.

| Return code | Intune type | Meaning |
|---|---|---|
| 0 | Success | Installation or removal completed |
| 1 | Failed | Validation, configuration, or installer failure; inspect logs |
| 3010 | Soft reboot | Restart required; verify service after restarting |
| 1618 | Retry | Another MSI installation is running |

### Detection

Choose **Use a custom detection script** and upload the generated `Intune\Detect-SysAidAgent.ps1`.

- **Run script as 32-bit process on 64-bit clients:** No.
- **Enforce script signature check:** No for the supplied unsigned script, or sign it with your approved certificate before requiring signature validation.

Detection requires revision 4 or later, the expected server/account, version `25.4.50.252` or later, the agent executable, service registration, and the shared Start menu shortcut file. It emits one success line with exit 0; otherwise it exits 1 without success output. It deliberately accepts a temporarily stopped service, so routine service restarts do not trigger repeated application installs. Service health belongs in verification or a separate Remediation.

Upload this custom script even if Intune offers an automatically inferred MSI rule. A product-code-only rule cannot verify the enrollment target or completion marker.

### Method B PowerShell script installer

Use the same `.intunewin`. Select PowerShell script installer and supply `Intune\Invoke-SysAidInstall.ps1` for installation and `Intune\Invoke-SysAidUninstall.ps1` for removal. Each launches the matching wrapper inside the extracted package in noninteractive 64-bit Windows PowerShell and returns its exit code. This avoids keeping a separate copy of the wrapper in Intune.

Both scripts are below 50 KB and locate bundled files through the script directory or extracted package working directory. The transform and metadata remain bundled files; neither the serial nor the MSI belongs in the script editor. Use the same System context, return codes, requirements, and custom detection as Method A.

Reference: [Microsoft Intune Win32 app setup](https://learn.microsoft.com/en-us/intune/app-management/deployment/add-win32).

---

## Pilot and Verification
> [[#Table of Contents|↑ Back to TOC]]

1. Select 3-5 Windows x64 devices: a staff PC, a lab PC, and a laptop tested on campus and away from campus with the normal VPN workflow.
2. Include an existing agent installation if you plan to upgrade deployed agents. The wrapper stops for a different server/account or an existing x86 agent; handle these as separate migrations.
3. Assign the app as Required to the pilot device group. Sync the devices and review Intune installation status.
4. On each pilot device, run the read-only checks below in elevated PowerShell.
5. Confirm the asset appears in SysAid, reports the expected computer/user details, and continues checking in. Test after reboot and VPN reconnection. If absent after several minutes, inspect communication and proxy settings rather than repeatedly reinstalling.
6. Review hotkey, screenshot, and remote-control behavior with the pilot users. Then expand in stages: IT staff, one staff group, one lab, remaining fleet.

```powershell
Get-Service -Name SysAidAgent | Select-Object Name, Status, StartType

Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\SysAid\InstalledProducts\SysAid' |
    Select-Object DisplayVersion, ServerURL, AccountID, InstallLocation, AllowSubmitSR, SubmitSRShortcut

Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\UMDLibraries\SysAidAgent' |
    Select-Object PackageRevision, ServerUrl, AccountId, InstalledAt

Resolve-DnsName ticketing.lib.umd.edu
Test-NetConnection ticketing.lib.umd.edu -Port 443
Invoke-WebRequest -Uri 'https://ticketing.lib.umd.edu' -Method Head -UseBasicParsing -TimeoutSec 20 |
    Select-Object StatusCode
```

Use **64-bit** PowerShell for these registry commands. The detection script itself explicitly selects the 64-bit registry view. The HTTP check can return an authentication or method-related status; distinguish that response from DNS, connection, or certificate failure. An interactive-user test does not prove SYSTEM can reach the server through the same proxy.

For a manual pilot, securely copy the six staged source files into `C:\ProgramData\UMDLibraries\SysAid\Pilot` on a designated test endpoint. Run elevated:

```powershell
& "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive `
    -ExecutionPolicy Bypass -File 'C:\ProgramData\UMDLibraries\SysAid\Pilot\Install-SysAidAgent.ps1'
$LASTEXITCODE
```

Restrict the pilot folder to administrators and SYSTEM, and remove the copied transform when the manual test is complete. Test the Intune assignment afterward as well; a manual test alone does not verify Intune delivery.

---

## Network and Security
> [[#Table of Contents|↑ Back to TOC]]

The installer adds no firewall rules. Ensure the endpoint can resolve the configured hostname and reach HTTPS on TCP 443, with a trusted server certificate and complete chain. Test connectivity as SYSTEM during the pilot if machine proxy or certificate behavior differs from the signed-in user.

The deployment-tool port and Remote Registry instructions in the vendor guide concern network-push deployment. This package installs locally through Intune. Confirm any additional agent or remote-control traffic against your actual SysAid configuration. If inbound 8193 is needed, implement a separate Intune firewall policy scoped to approved management sources and profiles after confirming TCP/UDP requirements. The supplied guide references UDP 8193; the old configuration script created an unrestricted TCP rule. [SysAid deployment guide](https://documentation.sysaid.com/docs/agent-deployment-guide)

Keep **AlwaysInstallElevated** disabled or unconfigured. Intune System context provides the needed rights for this managed install. Microsoft identifies AlwaysInstallElevated as a substantial privilege-escalation risk. [Microsoft security guidance](https://learn.microsoft.com/en-us/windows/win32/msi/alwaysinstallelevated)

The wrappers disable the desktop shortcut and make no antivirus exclusions. Review SysAid's centrally managed remote-control consent and permissions, screenshot hotkey, scripting, and patch-management settings before expanding the pilot. Check CrowdStrike events for agent/service activity. If a verified conflict occurs, use a narrowly scoped approved exception; confirm Rapid7 continues reporting normally.

Treat the serial as enrollment material. The MST and `.intunewin` packaging are not secret storage; administrators can recover their contents, and the vendor stores agent configuration on the endpoint. Restrict build artifacts, logs, and package-sharing access. Property masking and standard MSI logging reduce accidental disclosure, but vendor custom actions may still log sensitive data. Review logs before sharing them. The deployment log folder is restricted to SYSTEM and local administrators.

---

## Troubleshooting
> [[#Table of Contents|↑ Back to TOC]]

Start with the service, expected enrollment target, and local logs:

```powershell
Get-ChildItem -LiteralPath 'C:\ProgramData\UMDLibraries\SysAid' -File |
    Sort-Object LastWriteTime -Descending |
    Select-Object Name, LastWriteTime, Length

Get-Content -LiteralPath 'C:\ProgramData\UMDLibraries\SysAid\Install-SysAidAgent.log' -Tail 60
```

| Symptom | Next action |
|---|---|
| Intune says installed; no asset check-in | Verify server URL/account, SYSTEM connectivity, certificate chain, VPN, and proxy. Use the vendor Agent Healthcheck Utility if needed. |
| Exit 1618 | Let the other MSI finish; Intune retries using the configured return-code mapping. |
| Exit 3010 | Restart at the approved time, then confirm Automatic startup, Running state, and asset check-in. |
| Transcript stops after MSI code 0 with no opening revision line | Check the separately uploaded installer. The revision 3 wrapper omits two mandatory parameters for the revision 4 shortcut helper. Use the launchers above. Let the current attempt finish or time out before retrying. |
| MSI exit 1603 | Review the newest protected `MSI-Install-*.log`, EDR events, prerequisites, and prior installation state. |
| MSI exit 1638 or downgrade message | Check the installed release. The wrapper accepts a healthy newer agent rather than downgrading it. |
| Different server/account or x86 agent | Stop the rollout for that device and plan its migration; no automatic re-enrollment or architecture removal is attempted. |
| Same baseline version but missing executable/service | The installer attempts an MSI repair with the bundled package. A damaged newer version needs its matching installer. |
| Agent is installed but Intune detection fails | Confirm the generated detection script is selected, the completion marker is revision 4 or newer, the shared link is present, and the enrollment target matches the deployed build. |
| Uninstall leaves a service | Check for a legacy EXE install, uninstall protection, or a pending restart. The wrapper fails rather than claiming successful removal. |

Intune delivery logs remain in `C:\ProgramData\Microsoft\IntuneManagementExtension\Logs`; inspect `AppWorkload.log`, `AppActionProcessor.log`, and `IntuneManagementExtension.log` alongside the package logs. These Intune-managed paths are separate from the logs generated by these wrappers.

---

## Uninstall and Rollback
> [[#Table of Contents|↑ Back to TOC]]

1. Remove the device from the Required install assignment or exclude it from that assignment.
2. Assign Uninstall to the intended rollback device group. Avoid conflicting install/uninstall assignments.
3. Confirm removal, handle a 3010 restart, and review `Uninstall-SysAidAgent.log` and the matching MSI log.

The uninstaller discovers registered SysAid Agent MSI product GUIDs, so it can handle a product code changed by a later MSI upgrade. It validates the product name, publisher, and MSI registration, then uses `msiexec /x`. It never queries `Win32_Product` or executes arbitrary registry uninstall strings. Legacy EXE installations need their own reviewed removal method.

The uninstaller removes the managed Start menu link and completion marker after successful removal or an MSI-reported pending restart. Deployment logs remain under ProgramData. Removal does not delete asset records from the SysAid server. To roll back an agent version, pilot uninstall followed by a reviewed server-compatible older installer; do not install an older MSI over a newer agent.

---

## Rebuilding and Updating
> [[#Table of Contents|↑ Back to TOC]]

The local configuration is already populated. To rebuild after a reviewed script change, open PowerShell in this project folder:

```powershell
.\Build-SysAidIntunePackage.ps1
```

Or invoke the builder with a different local configuration/tool path:

```powershell
.\Build-SysAidIntunePackage.ps1 `
    -ConfigPath '.\Build\BuildConfig.json' `
    -ContentPrepTool '..\.tools\IntuneWinAppUtil.exe'
```

The builder checks the original MSI hash and signature, generates the transform, stages the six package files in `Build\Staging`, generates matching detection, and runs Microsoft's Win32 Content Prep Tool with `-s Install-SysAidAgent.ps1`. Output is written to `Build\Output`, outside the staged source folder. Upload the package and detection file from the same build. Endpoint deployment logs continue to use `C:\ProgramData\UMDLibraries\SysAid`.

For a new MSI release, add the vendor download under `Build\Source` and update `MsiSource` with its relative path. Review its signature, architecture, product/upgrade codes, property names, version, and hash before updating `Package-Metadata.json`. Increment `PackageRevision` when a new wrapper configuration must run on devices that already meet the agent version baseline. Rebuild and pilot again. If the URL/account changes, update both metadata and local configuration, and plan existing-agent migration separately.

For another build machine, copy `SysAidConfig.example.json` to `Build\BuildConfig.json` in this project folder, restrict the build folder to the builder, SYSTEM, and administrators, and enter the serial from SysAid's Downloads page. Keep the populated file out of Git and shared documentation. [SysAid enrollment values](https://documentation.sysaid.com/docs/downloads)

---

## Validation and Sources
> [[#Table of Contents|↑ Back to TOC]]

Automated checks cover PowerShell 5.1 syntax, the original MSI signature/hash, actual transform generation/application with test enrollment data, mocked installation/removal, success/failure/retry/reboot codes, detection identity/version/completion checks, and `-WhatIf`. Tests create real links under temporary desktop and Programs directories and check cleanup, repeated runs, and uninstall. The tests never install the agent. Local launch checks exercise 32-bit and 64-bit command-line hosts and the script-editor form without making endpoint changes.

To rerun the automated checks from the project folder:

```powershell
& "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive `
    -ExecutionPolicy Bypass -Command "Import-Module Pester; Invoke-Pester -Script '.\Tests\SysAidAgent.Tests.ps1'"
```

The tests use Pester 3 or later and isolated HKCU registry fixtures. Test artifacts use temporary directories under `Tests\Artifacts` in this project folder and are removed afterward. Live installation, server registration, remote control, and fleet deployment still require the pilot.

- Local vendor reference: [[SysAid Agent Deployment Guide (1).pdf]]
- [SysAid Agent Deployment Guide](https://documentation.sysaid.com/docs/agent-deployment-guide)
- [SysAid Network Discovery Downloads](https://documentation.sysaid.com/docs/downloads)
- [Microsoft Intune Win32 app setup and custom detection](https://learn.microsoft.com/en-us/intune/app-management/deployment/add-win32)
- [Microsoft MSI transform generation](https://learn.microsoft.com/en-us/windows/win32/msi/database-generatetransform)
- [Microsoft MSI property masking](https://learn.microsoft.com/en-us/windows/win32/msi/msihiddenproperties)

macOS deployment is a separate Jamf package and privacy-permission workflow; this Windows package does not configure Macs.
