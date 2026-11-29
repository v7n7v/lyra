<#
.SYNOPSIS
  Builds Lyra-<version>-windows-x64.msix from the staged folder (Windows/.dist/Lyra) with makeappx.exe.
.DESCRIPTION
  Layout (Windows/.dist/msix-layout): the staged app + Packaging/AppxManifest.xml (tokens filled in) + the visual
  assets from Packaging/Assets. Run Scripts/build-release.ps1 first (and Scripts/sign.ps1 -Target Exes if you sign
  the executables: they are packaged as they are in .dist/Lyra). The MSIX itself is NOT signed here; an unsigned
  package cannot be installed, so run Scripts/sign.ps1 -Target Msix with the owner's certificate.
  Nothing here creates, imports or trusts a certificate, and nothing installs the package.
.PARAMETER Version               Dotted version. Default: the Mac app's (Scripts/bundle_app.sh). MSIX needs 4 parts; 1.1.0 becomes 1.1.0.0.
.PARAMETER IdentityName          Package identity name. PLACEHOLDER by default; use the owner's reserved/chosen name.
.PARAMETER Publisher             Must equal the signing certificate's Subject. PLACEHOLDER by default.
.PARAMETER PublisherDisplayName  Name shown in the installer.
#>
[CmdletBinding()]
param(
    [string]$Version = '',
    [string]$IdentityName = 'Lyra.Placeholder',
    [string]$Publisher = 'CN=Lyra Placeholder',
    [string]$PublisherDisplayName = 'Lyra (placeholder publisher)'
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

$windowsDir = Get-WindowsDir
if (-not $Version) { $Version = Get-LyraVersion }
$msixVersion = ConvertTo-FourPartVersion $Version
$dist = Join-Path $windowsDir '.dist'
$stage = Join-Path $dist 'Lyra'
$layout = Join-Path $dist 'msix-layout'
$packaging = Join-Path $windowsDir 'Packaging'
if (-not (Test-Path (Join-Path $stage 'LyraWin.exe'))) { throw "Nothing staged in ${stage}: run Scripts/build-release.ps1 first." }

$makeappx = (Get-Command makeappx.exe -ErrorAction SilentlyContinue).Source
if (-not $makeappx) {
    $makeappx = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\makeappx.exe" -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
}
if (-not $makeappx) { throw 'makeappx.exe not found (install the Windows 10/11 SDK).' }

if (Test-Path $layout) { Remove-Item -Recurse -Force $layout }
New-Item -ItemType Directory -Force $layout | Out-Null
Copy-Item -Recurse (Join-Path $stage '*') $layout
Copy-Item -Recurse (Join-Path $packaging 'Assets') (Join-Path $layout 'Assets')

$manifest = Get-Content -Raw (Join-Path $packaging 'AppxManifest.xml')
$manifest = $manifest.Replace('@IDENTITY_NAME@', $IdentityName).Replace('@PUBLISHER@', [System.Security.SecurityElement]::Escape($Publisher)).
    Replace('@PUBLISHER_DISPLAY_NAME@', [System.Security.SecurityElement]::Escape($PublisherDisplayName)).Replace('@VERSION@', $msixVersion)
[System.IO.File]::WriteAllText((Join-Path $layout 'AppxManifest.xml'), $manifest, (New-Object System.Text.UTF8Encoding $false))

$msix = Join-Path $dist "Lyra-$Version-windows-x64.msix"
Remove-Item -Force -ErrorAction SilentlyContinue $msix
& $makeappx pack /d $layout /p $msix /o
if ($LASTEXITCODE -ne 0) { throw "makeappx failed ($LASTEXITCODE)" }
Write-Host ("MSIX: {0} ({1} MB), identity {2}, publisher {3}, version {4}" -f $msix, [Math]::Round((Get-Item $msix).Length / 1MB, 1), $IdentityName, $Publisher, $msixVersion)
if ($IdentityName -eq 'Lyra.Placeholder') { Write-Warning 'Placeholder identity/publisher: pass the real values before signing and releasing.' }
