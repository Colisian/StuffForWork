# veraPDF 1.30.4 | Intune Win32 runbook

Publish veraPDF to Company Portal for Windows x64 users. Intune runs the PowerShell installer as SYSTEM. The MSI installs the desktop application, CLI, documentation and a private Eclipse Temurin 17.0.21.1+2 runtime. Users launch **veraPDF** from Start.

## Table of Contents

- [[#Package contents]]
- [[#Company Portal configuration]]
- [[#Pilot verification]]
- [[#Logs and troubleshooting]]
- [[#Rebuilding the package]]

---

## Package contents
> [[#Table of Contents|↑ Back to TOC]]

```text
VeraPDF\
  README.md
  Source\
    Install-VeraPDF.ps1
    Uninstall-VeraPDF.ps1
    Detect-VeraPDF.ps1
    veraPDF-1.30.4-x64.msi
  Output\
    Install-VeraPDF.intunewin
  Rebuild\
    Build-VeraPDF-Msi.ps1
    IntuneWinAppUtil.exe
    OpenJDK17U-jre_x64_windows_hotspot_17.0.21.1_2.zip
    wix314-binaries.zip
    veraPDF-signing-key.asc
    Vendor\
    Previous\
```

The current upload is in `Output`. The installer checks the bundled MSI's SHA-256 before launching Windows Installer. The uninstaller uses MSI product code `{57A88951-16BD-4A07-A08B-26BCB430245D}` and also succeeds if this version has already been removed.

---

## Company Portal configuration
> [[#Table of Contents|↑ Back to TOC]]

Create a **Windows app (Win32)** and upload **`Output\Install-VeraPDF.intunewin`**. On the **Program** page, select the PowerShell script option separately for installation and removal. Upload the exact scripts used to build this package. [Microsoft Win32 app configuration](https://learn.microsoft.com/en-us/intune/app-management/deployment/add-win32)

| Intune field | Value |
|---|---|
| Name / version | veraPDF / 1.30.4 |
| Publisher | veraPDF Consortium (packaged by UMD Libraries) |
| Description | Check PDF files against PDF/A and PDF/UA standards. |
| Installer type / script | **PowerShell script** → `Source\Install-VeraPDF.ps1` |
| Uninstaller type / script | **PowerShell script** → `Source\Uninstall-VeraPDF.ps1` |
| Script parameters | Leave blank for both |
| Install behavior | **System** |
| Architecture / minimum OS | **x64** / your supported Windows desktop baseline |
| Run script as 32-bit process on 64-bit clients | **No** wherever offered, including detection |
| Script signatures | The supplied scripts and internal MSI are unsigned. Follow your organization's signing policy. If trusted script signatures are required, sign the scripts before packaging and upload those same files. |
| Restart behavior | **Determine behavior based on return codes**. Keep the defaults for 0, 3010, 1641 and 1618. |
| Detection rules | **Use a custom detection script** → `Source\Detect-VeraPDF.ps1` |
| Dependencies | None. The runtime ships inside the MSI. |
| Assignment | **Available for enrolled devices** → pilot **user** group |
| Allow available uninstall | **Yes** for Company Portal self-service removal |

Detection checks the 64-bit MSI uninstall registration and version plus the GUI JAR, CLI JAR and private Java GUI executable. A match prints `Detected veraPDF 1.30.4 (x64)` and exits 0. An absent or incomplete installation exits 1 without output.

---

## Pilot verification
> [[#Table of Contents|↑ Back to TOC]]

1. From a standard user account on an enrolled x64 PC, install **veraPDF** in Company Portal. Confirm the status becomes **Installed**.
2. Open **Start → veraPDF**, select a known PDF, and generate a validation report.
3. For a CLI and detection check, open 64-bit PowerShell. Run the detection command from the package root or a pilot copy of the scripts.

   ```powershell
   & "$env:ProgramFiles\UMD Libraries\veraPDF\verapdf.bat" --version
   & .\Source\Detect-VeraPDF.ps1
   $LASTEXITCODE
   ```

4. Close veraPDF, select **Uninstall** in Company Portal, then repeat the detection check. Expect exit 1, removal of the Start shortcut, and **Install** to become available again after reevaluation.

---

## Logs and troubleshooting
> [[#Table of Contents|↑ Back to TOC]]

The wrappers write a timestamped verbose MSI log for each Windows Installer invocation. From the affected device, list the latest attempts with:

```powershell
Get-ChildItem 'C:\ProgramData\UMDLibraries\veraPDF\*.log' |
    Sort-Object LastWriteTime -Descending |
    Select-Object -First 5 Name, LastWriteTime
```

- **An MSI log exists.** Search it for `Return value 3`, then read the preceding lines for the failing action. Code 1618 means another MSI transaction was in progress. Code 3010 means the operation succeeded and requests a reboot.
- **The install failed before MSI started.** Check `AppWorkload.log` and `AppActionProcessor.log` under `C:\ProgramData\Microsoft\IntuneManagementExtension\Logs`. Confirm the uploaded install script matches the package, and compare the MSI hash against `$expectedHash` in that script.
- **A user reported a CrowdStrike block.** Record the device name, local time, time zone and error. Have endpoint security check Falcon for a matching prevention or quarantine action and the associated process and hash. The original manual launcher calls Java on PATH. The Company Portal install runs PowerShell and Windows Installer. For a confirmed prevention, have endpoint security review the matching artifact before expanding the pilot.

---

## Rebuilding the package
> [[#Table of Contents|↑ Back to TOC]]

For a script-only change, run the following from the VeraPDF package root. Publish the resulting file and upload the matching install, uninstall and detection scripts in Intune.

```powershell
& .\Rebuild\IntuneWinAppUtil.exe -c .\Source -s Install-VeraPDF.ps1 -o .\Output -q
```

To regenerate the MSI for the current release, extract `Rebuild\wix314-binaries.zip` to a build directory. Run the build script from the package root with a new staging directory. Adjust the two build paths for your workstation.

```powershell
$build = @{
    InstallerJar = '.\Rebuild\Vendor\verapdf-greenfield-1.30.4\verapdf-izpack-installer-1.30.4.jar'
    RuntimeZip   = '.\Rebuild\OpenJDK17U-jre_x64_windows_hotspot_17.0.21.1_2.zip'
    WixDirectory = 'C:\Build\wix314'
    BuildDir     = 'C:\Build\veraPDF-1.30.4'
}
& .\Rebuild\Build-VeraPDF-Msi.ps1 @build
Get-FileHash (Join-Path $build.BuildDir 'msi\veraPDF-1.30.4-x64.msi')
```

After reviewing the rebuilt MSI, copy it to `Source`, update `$expectedHash` in the installer, and regenerate the Win32 package. For future releases, also update the MSI version, product code, filenames and detection checks together. Keep the MSI upgrade code stable. Include Temurin security updates in this package's patch cycle. [veraPDF unattended installation](https://docs.verapdf.org/install/#automated-installation) · [Eclipse Temurin releases](https://adoptium.net/temurin/releases/)
