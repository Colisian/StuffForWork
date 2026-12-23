---
tags: [intune, printer, driver]
---
# Staff Printer Driver - Canon Generic Plus UFR II (Intune Win32)

Shared driver app. Every staff printer app lists this as a **dependency**, so the driver is uploaded once and removing one printer never removes the driver.

## What to drop in here
Place the extracted x64 INF, CAT and CAB directly in `.\Driver\`. Installer 1.3.0 pins all three SHA256 hashes and the Canon signer thumbprint. Review and update these pins and the detection minimum before changing releases. The installer adds the verified signing certificate to LocalMachine\TrustedPublisher when upgrading or installing. This machine-wide trust persists after uninstall.

```
_Driver-CanonGenericPlusUFRII\
  Install-PrinterDriver.ps1
  Uninstall-PrinterDriver.ps1
  Detect-PrinterDriver.ps1
  Driver\            <- extracted Canon Generic Plus UFR II (x64) - folder containing the .inf
```

Confirm the model string inside the INF matches `Canon Generic Plus UFR II` exactly:
```powershell
Select-String -Path .\Driver\**\*.inf -Pattern '"Canon Generic Plus UFR II"' -List
```
If it differs, change `$DriverName` in all three scripts **and** the `DriverName` column in `_Build\StaffPrinters-DirectIP.csv`, then re-run the generator.

## Package
```powershell
.\_Build\New-StaffPrinterPackages.ps1 -IntuneWinAppUtil <path>\IntuneWinAppUtil.exe -Name _Driver-CanonGenericPlusUFRII
```

## Intune app settings
| Setting | Value |
|---|---|
| Name | `Staff Printer Driver - Canon Generic Plus UFR II` |
| Installer type | **PowerShell script** -> upload the updated `Install-PrinterDriver.ps1` separately whenever the installer changes |
| Uninstaller type | **PowerShell script** -> upload `Uninstall-PrinterDriver.ps1` |
| Script options | Run as 32-bit: **No** - Enforce signature check: **No** |
| *(alt) Command line* | `powershell.exe -ExecutionPolicy Bypass -NoProfile -File .\Install-PrinterDriver.ps1` / `...\Uninstall-PrinterDriver.ps1` |
| Install behavior | System |
| Detection | Custom script `Detect-PrinterDriver.ps1` |
| Assignment | **None** - Intune installs it automatically as a dependency; it never appears in Company Portal |

## Verify
```powershell
Get-PrinterDriver -Name 'Canon Generic Plus UFR II' | Format-List Name, DriverVersion, InfPath
Get-ItemProperty 'HKLM:\SOFTWARE\UMDLibraries\StaffPrinters\Driver'
Get-Content C:\ProgramData\UMDLibraries\StaffPrinters\Driver-Install.log -Tail 30
```
