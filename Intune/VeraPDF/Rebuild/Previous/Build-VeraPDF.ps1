<#
.SYNOPSIS
Build the internal x64 veraPDF 1.30.4 MSI and Company Portal package on Windows.
.DESCRIPTION
Supply the extracted vendor installer JAR, Eclipse Temurin 17.0.21.1+2 x64 JRE ZIP,
WiX 3.14.1 binaries directory and Microsoft's IntuneWinAppUtil.exe.
Run from a normal PowerShell session. Use a new BuildDir for each build.
For an update, review the hashes, increase the MSI version, and issue a new
Product Id. Keep the UpgradeCode stable for this package family.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallerJar,
    [Parameter(Mandatory)][string]$RuntimeZip,
    [Parameter(Mandatory)][string]$WixDirectory,
    [Parameter(Mandatory)][string]$ContentPrepTool,
    [Parameter(Mandatory)][string]$BuildDir
)
$ErrorActionPreference = 'Stop'
$InstallerJar = (Resolve-Path -LiteralPath $InstallerJar).Path
$RuntimeZip = (Resolve-Path -LiteralPath $RuntimeZip).Path
$WixDirectory = (Resolve-Path -LiteralPath $WixDirectory).Path
$ContentPrepTool = (Resolve-Path -LiteralPath $ContentPrepTool).Path
if ((Get-FileHash $InstallerJar).Hash -ne '81FF553CCEA73DD262CCE65D4C9918800754A50432424EC799E9D141E38E72BB') {
    throw 'The vendor installer does not match the verified 1.30.4 release.'
}
if ((Get-FileHash $RuntimeZip).Hash -ne '739D8F2FD286DC2736D55CC8C9260980BAEFD275AD48CDA242335BB0F08E0795') {
    throw 'The Temurin runtime archive does not match the expected x64 release.'
}
if (Test-Path -LiteralPath $BuildDir) { throw 'Choose a new build directory.' }
$BuildDir = (New-Item -ItemType Directory -Path $BuildDir).FullName
$payload = (New-Item -ItemType Directory -Path "$BuildDir\payload").FullName
$msiDir = (New-Item -ItemType Directory -Path "$BuildDir\msi").FullName
$intuneDir = (New-Item -ItemType Directory -Path "$BuildDir\intune").FullName
$ProgressPreference = 'SilentlyContinue'
Expand-Archive -LiteralPath $RuntimeZip -DestinationPath "$BuildDir\jre"
$runtime = (Get-ChildItem -Directory -Path "$BuildDir\jre").FullName
Copy-Item -LiteralPath $runtime -Destination "$payload\runtime" -Recurse
$vendorStage = "$BuildDir\vendor"
$xmlPath = [Security.SecurityElement]::Escape($vendorStage)
@"
<AutomatedInstallation langpack="eng">
  <com.izforge.izpack.panels.htmlhello.HTMLHelloPanel id="welcome"/>
  <com.izforge.izpack.panels.target.TargetPanel id="install_dir"><installpath>$xmlPath</installpath></com.izforge.izpack.panels.target.TargetPanel>
  <com.izforge.izpack.panels.packs.PacksPanel id="sdk_pack_select">
    <pack index="0" name="veraPDF GUI" selected="true"/>
    <pack index="1" name="veraPDF CLI" selected="true"/>
    <pack index="2" name="veraPDF Documentation" selected="true"/>
    <pack index="3" name="veraPDF Sample Plugins" selected="false"/>
  </com.izforge.izpack.panels.packs.PacksPanel>
  <com.izforge.izpack.panels.install.InstallPanel id="install"/>
  <com.izforge.izpack.panels.finish.FinishPanel id="finish"/>
</AutomatedInstallation>
"@ | Set-Content -LiteralPath "$BuildDir\install.xml" -Encoding UTF8
& "$payload\runtime\bin\java.exe" -jar $InstallerJar "$BuildDir\install.xml"
if ($LASTEXITCODE) { throw "Vendor staging failed ($LASTEXITCODE)." }
foreach ($folder in 'bin','documents','plugins') {
    Copy-Item -LiteralPath "$vendorStage\$folder" -Destination $payload -Recurse
}
# Keep the vendor terminal launchers usable on PCs without Java on PATH.
foreach ($name in 'verapdf.bat','verapdf-gui.bat') {
    $launcher = [IO.File]::ReadAllText("$vendorStage\$name")
    $original = 'if "%JAVACMD%"=="" set JAVACMD=java'
    if (-not $launcher.Contains($original)) { throw "Review runtime selection in $name." }
    $updated = $launcher.Replace($original, 'if "%JAVACMD%"=="" set "JAVACMD=%BASEDIR%\runtime\bin\java.exe"')
    [IO.File]::WriteAllText("$payload\$name", $updated, [Text.Encoding]::ASCII)
}
# The all-users shortcut runs Java using this argument file from INSTALLDIR.
@'
-classpath
"etc;bin/*"
-XX:+IgnoreUnrecognizedVMOptions
-Dfile.encoding=UTF8
"-Dapp.name=VeraPDF validation GUI"
-Dapp.repo=bin
-Dapp.home=.
-Dbasedir=.
--add-exports=java.base/sun.security.pkcs=ALL-UNNAMED
org.verapdf.apps.GreenfieldGuiWrapper
--frameScale
1.0
'@ | Set-Content -LiteralPath "$payload\gui.args" -Encoding ASCII
@'
<Wix xmlns="http://schemas.microsoft.com/wix/2006/wi">
  <Product Id="{57A88951-16BD-4A07-A08B-26BCB430245D}" Name="veraPDF (UMD Libraries)" Language="1033"
           Version="1.30.4" Manufacturer="UMD Libraries" UpgradeCode="{6C26CA92-8173-44BC-A7F0-BCA38BEB6CA8}">
    <Package InstallerVersion="500" Compressed="yes" InstallScope="perMachine" Platform="x64"/>
    <MajorUpgrade DowngradeErrorMessage="A newer version is already installed."/>
    <MediaTemplate EmbedCab="yes"/>
    <Directory Id="TARGETDIR" Name="SourceDir">
      <Directory Id="ProgramFiles64Folder"><Directory Id="OrgDir" Name="UMD Libraries">
        <Directory Id="INSTALLDIR" Name="veraPDF"/>
      </Directory></Directory>
      <Directory Id="ProgramMenuFolder"/>
    </Directory>
    <Feature Id="Application" Title="veraPDF" Level="1">
      <ComponentGroupRef Id="AppFiles"/>
    </Feature>
  </Product>
</Wix>
'@ | Set-Content -LiteralPath "$BuildDir\product.wxs" -Encoding UTF8
Push-Location -LiteralPath $BuildDir
try {
    & "$WixDirectory\heat.exe" dir $payload -nologo -scom -sreg -sfrag -srd -ag -dr INSTALLDIR -cg AppFiles -var var.Payload -out files.wxs
    if ($LASTEXITCODE) { throw 'WiX file harvesting failed.' }
    # Tie the all-users shortcut to its executable so MSI owns both together.
    [xml]$files = Get-Content -LiteralPath files.wxs -Raw
    $javaw = $files.SelectSingleNode('//*[local-name()="File" and @Source="$(var.Payload)\runtime\bin\javaw.exe"]')
    if (-not $javaw) { throw 'The GUI runtime executable is missing.' }
    $shortcut = $files.CreateElement('Shortcut', $javaw.NamespaceURI)
    $attributes = @{Id='StartVeraPDF'; Directory='ProgramMenuFolder'; Name='veraPDF'; Advertise='yes'; Arguments='@gui.args'; WorkingDirectory='INSTALLDIR'}
    foreach ($key in $attributes.Keys) { $shortcut.SetAttribute($key, $attributes[$key]) }
    [void]$javaw.AppendChild($shortcut)
    $files.Save("$BuildDir\files.wxs")
    & "$WixDirectory\candle.exe" -nologo -arch x64 "-dPayload=$payload" product.wxs files.wxs
    if ($LASTEXITCODE) { throw 'WiX compilation failed.' }
    $name = 'veraPDF-1.30.4-x64.msi'
    & "$WixDirectory\light.exe" -nologo -spdb -out "$msiDir\$name" product.wixobj files.wixobj
    if ($LASTEXITCODE) { throw 'WiX linking failed.' }
    & $ContentPrepTool -c $msiDir -s $name -o $intuneDir -q
    if ($LASTEXITCODE -or !(Test-Path "$intuneDir\veraPDF-1.30.4-x64.intunewin")) { throw 'Intune packaging failed.' }
} finally {
    Pop-Location
}
