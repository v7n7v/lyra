<#
.SYNOPSIS
  Release build of Lyra for Windows: builds LyraWin.exe (staged as Lyra.exe) + the two deck helpers, stages Windows/.dist/Lyra/,
  checks it on a clean PATH and writes the portable zip Lyra-<version>-windows-x64.zip (+ .sha256).
.DESCRIPTION
  Staged folder (what the zip and the MSIX contain):
    Lyra.exe (the LyraWin build product, renamed for the people who unzip it), LyraAgentA.exe, LyraAgentB.exe
    README.txt   plain-language start-up notes (Packaging/README.txt, CRLF for Notepad)
    the Swift runtime DLLs and the MSVC runtime DLLs they import (found by walking the import tables with
    dumpbin /dependents; Windows system DLLs are left alone)
    Narration\{female,male}\   Learn Lyra voices  (the app looks for <exe folder>\Narration)
    Samples\                   Learn Lyra CC0 songs (the app looks for <exe folder>\Samples)
    Sounds\                    the sound pads bundled sounds (the app looks for <exe folder>\Sounds)
    LICENSE
  The version is the Mac app's (the LYRA_VERSION default in Scripts/bundle_app.sh) unless -Version is given.
  Run from any shell; the script loads the Visual Studio (vcvars64) environment itself when rc.exe is missing.
.PARAMETER Version     Dotted version, e.g. 1.1.0. Default: read from Scripts/bundle_app.sh.
.PARAMETER SkipBuild   Reuse the existing release binaries (still re-stages, verifies and zips).
.PARAMETER SkipVerify  Skip the clean-PATH start-up check.
.PARAMETER SwiftRuntime Folder with the Swift runtime DLLs. Default: newest %LOCALAPPDATA%\Programs\Swift\Runtimes\<ver>\usr\bin.
#>
[CmdletBinding()]
param(
    [string]$Version = '',
    [switch]$SkipBuild,
    [switch]$SkipVerify,
    [string]$SwiftRuntime = ''
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

$windowsDir = Get-WindowsDir
$repoRoot = Split-Path -Parent $windowsDir
if (-not $Version) { $Version = Get-LyraVersion }
$dist = Join-Path $windowsDir '.dist'
$stage = Join-Path $dist 'Lyra'
$products = 'LyraWin', 'LyraAgentA', 'LyraAgentB'
$AppExe = 'Lyra.exe'

Initialize-BuildEnvironment
Write-Host "== Lyra $Version for Windows =="

# 1. Icon, manifest and version info -> Packaging/Lyra.res (linked by Package.swift).
& (Join-Path $PSScriptRoot 'build-resources.ps1') -Version $Version

# 2. Release build.
if (-not $SkipBuild) {
    foreach ($product in $products) {
        Write-Host "== swift build -c release: $product =="
        swift build -c release --build-system native --package-path $windowsDir --product $product
        if ($LASTEXITCODE -ne 0) { throw "swift build failed for $product" }
    }
}
$binDir = (swift build -c release --build-system native --package-path $windowsDir --show-bin-path 2>$null | Select-Object -Last 1).Trim()
foreach ($product in $products) {
    if (-not (Test-Path (Join-Path $binDir "$product.exe"))) { throw "$product.exe is missing from $binDir" }
}

# 3. Stage.
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Force $stage | Out-Null
foreach ($product in $products) { Copy-Item (Join-Path $binDir "$product.exe") $stage }
# The build product stays LyraWin.exe (SwiftPM target); the shipped name is Lyra.exe: it is what shows in Task Manager,
# the taskbar tooltip and the unzipped folder. The helpers keep their names (the app looks for LyraAgentA/B.exe next to itself).
Move-Item (Join-Path $stage 'LyraWin.exe') (Join-Path $stage $AppExe)

# Runtime DLLs: the Swift runtime (Foundation, ICU, dispatch, ...) and the MSVC runtime, app-local.
# Microsoft permits redistributing the VC runtime DLLs from the VC\Redist folder with an application, so the
# package does not depend on a separately installed "VC++ Redistributable". The Swift runtime folder carries the
# same DLLs (it is what the Swift toolchain was built against); the Visual Studio copy wins when present.
if (-not $SwiftRuntime) { $SwiftRuntime = Find-SwiftRuntime }
$searchFolders = @(Find-VCRuntimeFolder) + @($SwiftRuntime) | Where-Object { $_ }
Write-Host "Runtime DLL sources: $($searchFolders -join '; ')"
$copied = Copy-DependentDlls -Executables (Get-ChildItem $stage -Filter *.exe | ForEach-Object FullName) -SearchFolders $searchFolders -Destination $stage
Write-Host "Copied $($copied.Count) runtime DLLs"
# The app-local MSVC runtime is a hard requirement (the package must not depend on a separately installed
# "VC++ Redistributable"): the three DLLs must be staged, found by name when no executable imports them directly.
foreach ($required in 'vcruntime140.dll', 'vcruntime140_1.dll', 'msvcp140.dll') {
    if (-not (Test-Path (Join-Path $stage $required))) {
        $source = $searchFolders | ForEach-Object { Join-Path $_ $required } | Where-Object { Test-Path $_ } | Select-Object -First 1
        if ($source) { Copy-Item $source $stage }
    }
    if (-not (Test-Path (Join-Path $stage $required))) {
        throw "$required is not staged. Install the Visual Studio C++ x64 build tools (their VC\Redist\MSVC\<ver>d\Microsoft.VC143.CRT folder is the source) or put it in the Swift runtime folder."
    }
}

# Learn Lyra assets, in the places the app looks (exe folder).
$narration = Join-Path $repoRoot 'Assets/Narration'
foreach ($voice in 'female', 'male') {
    if (Test-Path (Join-Path $narration $voice)) {
        Copy-Item -Recurse (Join-Path $narration $voice) (Join-Path $stage "Narration/$voice")
    } else { Write-Warning "No narration in Assets/Narration/${voice}: the tutorial will be silent." }
}
$samples = Join-Path $repoRoot 'Assets/Samples'
if (Test-Path $samples) {
    New-Item -ItemType Directory -Force (Join-Path $stage 'Samples') | Out-Null
    Copy-Item (Join-Path $samples '*.m4a') (Join-Path $stage 'Samples')
    Copy-Item (Join-Path $samples 'CREDITS.md') (Join-Path $stage 'Samples')
} else { Write-Warning 'No sample songs in Assets/Samples: Learn Lyra will have nothing to play.' }
$sounds = Join-Path $repoRoot 'Assets/Sounds'
if (Test-Path (Join-Path $sounds 'catalog.json')) {
    New-Item -ItemType Directory -Force (Join-Path $stage 'Sounds') | Out-Null
    Copy-Item (Join-Path $sounds '*') (Join-Path $stage 'Sounds')
} else { Write-Warning 'No sounds in Assets/Sounds: the sound pads will have nothing to play.' }
Copy-Item (Join-Path $repoRoot 'LICENSE') $stage

# README.txt: plain language for the person who unzips it (version filled in; CRLF so every Notepad shows lines properly).
$readme = (Get-Content -Raw (Join-Path $windowsDir 'Packaging/README.txt')).Replace('{VERSION}', $Version) -replace "`r?`n", "`r`n"
[System.IO.File]::WriteAllText((Join-Path $stage 'README.txt'), $readme, (New-Object System.Text.UTF8Encoding($false)))

$sizeMb = [Math]::Round((Get-ChildItem $stage -Recurse -File | Measure-Object Length -Sum).Sum / 1MB, 1)
Write-Host "Staged $stage ($sizeMb MB)"

# 4. Clean-PATH check.
if (-not $SkipVerify) { & (Join-Path $PSScriptRoot 'verify-staged.ps1') -Folder $stage }

# 5. Portable zip (a top-level Lyra\ folder, like the Mac zip's Lyra.app) + checksum.
& (Join-Path $PSScriptRoot 'package-zip.ps1') -Version $Version
Write-Host "Next: Scripts/package-msix.ps1 (MSIX), Scripts/sign.ps1 (signing). See docs/release.md."
