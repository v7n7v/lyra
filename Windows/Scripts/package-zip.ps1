<#
.SYNOPSIS
  Zips the staged folder (Windows/.dist/Lyra) as Lyra-<version>-windows-x64.zip with a .sha256 file.
.DESCRIPTION
  Mirrors the Mac release zip (Lyra-<version>-macOS.zip: one top-level Lyra folder, a shasum-format checksum).
  build-release.ps1 calls this; run it again after Scripts/sign.ps1 has signed the staged executables.
#>
[CmdletBinding()]
param([string]$Version = '')
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

if (-not $Version) { $Version = Get-LyraVersion }
$dist = Join-Path (Get-WindowsDir) '.dist'
$stage = Join-Path $dist 'Lyra'
if (-not (Test-Path (Join-Path $stage 'LyraWin.exe'))) { throw "Nothing staged in ${stage}: run Scripts/build-release.ps1 first." }

$zipName = "Lyra-$Version-windows-x64.zip"
$zipPath = Join-Path $dist $zipName
Remove-Item -Force -ErrorAction SilentlyContinue $zipPath, "$zipPath.sha256"
Add-Type -AssemblyName System.IO.Compression.FileSystem
# includeBaseDirectory: entries are Lyra/..., like the Mac zip's Lyra.app/...
[System.IO.Compression.ZipFile]::CreateFromDirectory($stage, $zipPath, [System.IO.Compression.CompressionLevel]::Optimal, $true)
$hash = (Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
[System.IO.File]::WriteAllText("$zipPath.sha256", "$hash  $zipName`n")   # same format as `shasum -a 256`
Write-Host ("Zip: {0} ({1} MB)" -f $zipPath, [Math]::Round((Get-Item $zipPath).Length / 1MB, 1))
Write-Host "SHA-256: $hash"
