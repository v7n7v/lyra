<#
.SYNOPSIS
  Compiles Windows/Packaging/Lyra.rc (icon, application manifest, version info) into Windows/Packaging/Lyra.res.
.DESCRIPTION
  Windows/Package.swift links Lyra.res into LyraWin.exe, LyraAgentA.exe and LyraAgentB.exe
  (linkerSettings: .unsafeFlags([Packaging/Lyra.res])), so this is the resource-embedding step.
  The output is deterministic and committed, so plain `swift build` / `swift test` work without running this;
  build-release.ps1 runs it again so the version info always matches the release version.
  Needs rc.exe (Windows SDK); the vcvars64 environment provides it.
.PARAMETER Version
  Dotted version (1 to 4 numbers). Default: the Mac app's version, the LYRA_VERSION default in Scripts/bundle_app.sh.
#>
[CmdletBinding()]
param([string]$Version = '')
$ErrorActionPreference = 'Stop'

$windowsDir = Split-Path -Parent $PSScriptRoot
$packaging = Join-Path $windowsDir 'Packaging'

. (Join-Path $PSScriptRoot 'common.ps1')
if (-not $Version) { $Version = Get-LyraVersion }
$parts = @($Version.Split('.') | ForEach-Object { [int]$_ })
while ($parts.Count -lt 4) { $parts += 0 }
$comma = ($parts[0..3] -join ',')
$dotted = ($parts[0..3] -join '.')

$rc = (Get-Command rc.exe -ErrorAction SilentlyContinue).Source
if (-not $rc) { throw 'rc.exe not found: load the Visual Studio (vcvars64) environment first.' }

Push-Location $packaging
try {
    & $rc /nologo /fo Lyra.res /d "LYRA_VER_COMMA=$comma" /d "LYRA_VER_STR=`"$dotted`"" Lyra.rc
    if ($LASTEXITCODE -ne 0) { throw "rc.exe failed ($LASTEXITCODE)" }
} finally { Pop-Location }
Write-Host "Lyra.res: icon, manifest, version $dotted"
