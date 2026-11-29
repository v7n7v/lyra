<#
.SYNOPSIS
    One build and the full test run for Lyra on Windows (what a CI runner or a developer runs before a merge).

.DESCRIPTION
    1. Sets up the environment: swift on PATH, SDKROOT, and the Visual Studio x64 build environment (vswhere, then
       vcvars64.bat). Works from a plain PowerShell window and on a CI runner that has set them up already.
    2. `swift build --build-system native --build-tests` for the root package, then for `--package-path Windows`.
    3. The tests, in slices. A whole-target `--filter` on the big targets fails with Windows error 206 ("file name is
       invalid": the generated test list is too long for one command line), so LyraCoreTests and LyraDSPTests run as
       letter slices, and every other target as its own filter. Each slice runs `swift test --skip-build`.
    4. Parses "Executed N tests, with F failures" of every slice and prints a summary table.

    Exit code 1 when a build fails, a slice fails (F > 0 or a non-zero exit code), or a slice executed 0 tests.
    Skipped tests (XCTSkip) count as executed. Full logs of every step go to Windows\.ci\ (git-ignored).

    Measured on a development machine (full run): 605 s in all, both builds about 65 s each, DSP [D-L] 127 s,
    Agent 70 s, WinAudio 61 s; every other slice is under 45 s. See docs/release.md, section 7.

.PARAMETER Skip
    Slices to leave out. Accepts a slice name (Core.A-L, DSP.D-L, Agent, ...), the target name (LyraWinAgentTests) or the
    filter text. Several: -Skip Agent,UI

.PARAMETER Quick
    Leaves out the slow DSP.D-L slice and everything -NoDevice leaves out (which includes the slow Agent slice).
    For a fast pre-push check; not enough for a merge.

.PARAMETER NoDevice
    Leaves out the slices that need a desktop session, the WebView2 runtime or an audio output device: Agent (spawns
    LyraAgentA.exe: WebView2 + loopback capture), UI (creates native windows) and Console (renders through D3D and opens
    windows). Nothing in the tests reads an environment variable for this; the remaining device tests (WinAudio, WinDSP,
    AppModel, MIDI) already skip themselves per test with XCTSkip when there is no render endpoint or MIDI input.

.PARAMETER SkipBuild
    Reuse the existing build (tests only). For repeated local runs.

.EXAMPLE
    Windows\Scripts\ci.ps1
    Windows\Scripts\ci.ps1 -NoDevice          # GitHub-hosted runner
    Windows\Scripts\ci.ps1 -Quick -Skip Cast
#>
[CmdletBinding()]
param(
    [string[]]$Skip = @(),
    [switch]$Quick,
    [switch]$NoDevice,
    [switch]$SkipBuild
)

$ErrorActionPreference = 'Continue'   # native stderr must not abort the script; exit codes are checked explicitly
# `pwsh -File ci.ps1 -Skip a,b` passes "a,b" as one string; accept both forms.
$Skip = @($Skip | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$logDir = Join-Path $repo 'Windows\.ci'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

# --------------------------------------------------------------------------------------------------------------
# Environment

function Initialize-CiEnvironment {
    # swift.exe: the installer puts it on the machine/user PATH; a shell that started earlier may not have it.
    $have = @($env:Path -split ';' | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\').ToLowerInvariant() })
    foreach ($scope in 'Machine', 'User') {
        foreach ($entry in ([Environment]::GetEnvironmentVariable('Path', $scope) -split ';' | Where-Object { $_ })) {
            if ($have -notcontains $entry.TrimEnd('\').ToLowerInvariant()) { $env:Path += ';' + $entry; $have += $entry.TrimEnd('\').ToLowerInvariant() }
        }
    }
    # SDKROOT: CI may set it for the process; otherwise the user or machine variable the Swift installer wrote.
    if (-not $env:SDKROOT) {
        foreach ($scope in 'User', 'Machine') {
            $value = [Environment]::GetEnvironmentVariable('SDKROOT', $scope)
            if ($value) { $env:SDKROOT = $value; break }
        }
    }
    # The Visual Studio x64 environment (link.exe, the Windows SDK, INCLUDE/LIB), unless it is loaded already.
    if (-not ((Get-Command cl.exe -ErrorAction SilentlyContinue) -and $env:VCINSTALLDIR)) {
        $install = $null
        $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
        if (Test-Path $vswhere) {
            $install = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null |
                Select-Object -First 1
        }
        $vcvars = $null
        if ($install) { $vcvars = Join-Path $install 'VC\Auxiliary\Build\vcvars64.bat' }
        if (-not ($vcvars -and (Test-Path $vcvars))) {
            # Default install locations.
            $vcvars = @(${env:ProgramFiles(x86)}, $env:ProgramFiles) | Where-Object { $_ } | ForEach-Object {
                Get-ChildItem "$_\Microsoft Visual Studio\*\*\VC\Auxiliary\Build\vcvars64.bat" -ErrorAction SilentlyContinue
            } | Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
        }
        if (-not $vcvars) { throw 'Visual Studio Build Tools (C++ x64 tools and a Windows SDK) not found: vswhere found nothing and vcvars64.bat is not in the default folders.' }
        Write-Host "Environment: $vcvars"
        cmd /c "`"$vcvars`" >nul && set" | ForEach-Object {
            if ($_ -match '^([^=]+)=(.*)$') { Set-Item -Path "env:$($Matches[1])" -Value $Matches[2] }
        }
    }
    if (-not (Get-Command swift.exe -ErrorAction SilentlyContinue)) { throw 'swift.exe is not on PATH (install Swift for Windows, or set up Swift in the CI job).' }
    if (-not $env:SDKROOT) { throw 'SDKROOT is not set (user/machine variable written by the Swift installer, or $env:SDKROOT in the CI job).' }
    Write-Host "Environment: $((& swift.exe --version 2>&1 | Select-Object -First 1))"
    Write-Host "Environment: SDKROOT=$env:SDKROOT"
}

# --------------------------------------------------------------------------------------------------------------
# Running swift with a full log and a condensed console echo

function Invoke-Swift {
    param([string]$LogName, [string[]]$Arguments, [scriptblock]$Echo)
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $watch = [Diagnostics.Stopwatch]::StartNew()
    & swift.exe @Arguments 2>&1 | ForEach-Object {
        $text = "$_"
        $lines.Add($text)
        if (& $Echo $text) { Write-Host $text }
    }
    $code = $LASTEXITCODE
    $watch.Stop()
    [IO.File]::WriteAllLines((Join-Path $logDir "$LogName.log"), $lines)
    return [pscustomobject]@{ ExitCode = $code; Lines = $lines; Seconds = $watch.Elapsed.TotalSeconds }
}

$echoBuild = { param($l) $l -notmatch '^\[\d+/\d+\] ' -and $l.Trim() -ne '' }
$echoTest  = { param($l) $l -match 'error:|failed|Fatal|fatal|crash|Executed |skipped|Test Suite .* (passed|failed)' -and $l -notmatch "^Test Case .* passed" }

# --------------------------------------------------------------------------------------------------------------
# The slices. Id, package, filter regex, device-dependent, slow.

$slices = @(
    @{ Id = 'Core.A-L';  Pkg = 'root';    Target = 'LyraCoreTests';       Filter = 'LyraCoreTests\.[A-L]'; Device = $false; Slow = $false },
    @{ Id = 'Core.M-Z';  Pkg = 'root';    Target = 'LyraCoreTests';       Filter = 'LyraCoreTests\.[M-Z]'; Device = $false; Slow = $false },
    @{ Id = 'DSP.A';     Pkg = 'root';    Target = 'LyraDSPTests';        Filter = 'LyraDSPTests\.A';      Device = $false; Slow = $false },
    @{ Id = 'DSP.B-C';   Pkg = 'root';    Target = 'LyraDSPTests';        Filter = 'LyraDSPTests\.[B-C]';  Device = $false; Slow = $false },
    @{ Id = 'DSP.D-L';   Pkg = 'root';    Target = 'LyraDSPTests';        Filter = 'LyraDSPTests\.[D-L]';  Device = $false; Slow = $true  },   # ~130 s
    @{ Id = 'DSP.M-R';   Pkg = 'root';    Target = 'LyraDSPTests';        Filter = 'LyraDSPTests\.[M-R]';  Device = $false; Slow = $false },
    @{ Id = 'DSP.S-Z';   Pkg = 'root';    Target = 'LyraDSPTests';        Filter = 'LyraDSPTests\.[S-Z]';  Device = $false; Slow = $false },
    @{ Id = 'WinDSP';    Pkg = 'root';    Target = 'LyraWinDSPTests';     Filter = 'LyraWinDSPTests';      Device = $false; Slow = $false },
    @{ Id = 'WinAudio';  Pkg = 'root';    Target = 'LyraWinAudioTests';   Filter = 'LyraWinAudioTests';    Device = $false; Slow = $false },   # ~60 s
    @{ Id = 'UI';        Pkg = 'windows'; Target = 'LyraWinUITests';      Filter = 'LyraWinUITests';       Device = $true;  Slow = $false },   # native windows
    @{ Id = 'Console';   Pkg = 'windows'; Target = 'LyraWinConsoleTests'; Filter = 'LyraWinConsoleTests';  Device = $true;  Slow = $false },   # native windows
    @{ Id = 'AppModel';  Pkg = 'windows'; Target = 'LyraWinAppModelTests'; Filter = 'LyraWinAppModelTests'; Device = $false; Slow = $false },
    @{ Id = 'Agent';     Pkg = 'windows'; Target = 'LyraWinAgentTests';   Filter = 'LyraWinAgentTests';    Device = $true;  Slow = $true  },   # ~70 s, WebView2
    @{ Id = 'MIDI';      Pkg = 'windows'; Target = 'LyraWinMIDITests';    Filter = 'LyraWinMIDITests';     Device = $false; Slow = $false },
    @{ Id = 'Cast';      Pkg = 'windows'; Target = 'LyraWinCastTests';    Filter = 'LyraWinCastTests';     Device = $false; Slow = $false }
)

function Test-Skipped($slice) {
    foreach ($token in $Skip) {
        if ($token -and ($token -ieq $slice.Id -or $token -ieq $slice.Target -or $token -eq $slice.Filter)) { return "-Skip $token" }
    }
    if (($Quick -or $NoDevice) -and $slice.Device) { return $(if ($Quick) { '-Quick' } else { '-NoDevice' }) }
    if ($Quick -and $slice.Slow) { return '-Quick' }
    return $null
}

# --------------------------------------------------------------------------------------------------------------
# Run

$overall = [Diagnostics.Stopwatch]::StartNew()
$failed = $false
$buildRows = @()
$rows = @()

Initialize-CiEnvironment
Set-Location $repo

if (-not (Test-Path (Join-Path $repo 'Windows\.deps\webview2'))) {
    Write-Host 'Fetching the WebView2 SDK (Windows\Scripts\fetch-webview2.ps1)'
    & (Join-Path $PSScriptRoot 'fetch-webview2.ps1')
}

$built = @{ root = $true; windows = $true }
foreach ($pkg in @(@{ Name = 'root'; Extra = @() }, @{ Name = 'windows'; Extra = @('--package-path', 'Windows') })) {
    if ($SkipBuild) { $buildRows += [pscustomobject]@{ Name = "build $($pkg.Name)"; Result = 'SKIPPED'; Seconds = 0 }; continue }
    Write-Host "`n=== swift build --build-tests ($($pkg.Name) package) ==="
    $result = Invoke-Swift -LogName "build-$($pkg.Name)" -Arguments (@('build', '--build-system', 'native', '--build-tests') + $pkg.Extra) -Echo $echoBuild
    if ($result.ExitCode -ne 0) {
        $built[$pkg.Name] = $false
        $failed = $true
        $buildRows += [pscustomobject]@{ Name = "build $($pkg.Name)"; Result = "FAIL (exit $($result.ExitCode))"; Seconds = $result.Seconds }
    } else {
        $buildRows += [pscustomobject]@{ Name = "build $($pkg.Name)"; Result = 'ok'; Seconds = $result.Seconds }
    }
}

$executedPattern = 'Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures?'
foreach ($slice in $slices) {
    $row = [ordered]@{ Slice = $slice.Id; Executed = '-'; Skipped = '-'; Failures = '-'; Seconds = 0.0; Result = '' }
    $reason = Test-Skipped $slice
    if ($reason) { $row.Result = "skipped ($reason)"; $rows += [pscustomobject]$row; continue }
    if (-not $built[$slice.Pkg]) { $row.Result = 'NOT RUN (build failed)'; $rows += [pscustomobject]$row; continue }

    Write-Host "`n=== tests: $($slice.Id) ($($slice.Filter)) ==="
    $swiftArgs = @('test', '--skip-build', '--build-system', 'native')
    if ($slice.Pkg -eq 'windows') { $swiftArgs += @('--package-path', 'Windows') }
    $swiftArgs += @('--filter', $slice.Filter)
    $result = Invoke-Swift -LogName ("test-" + ($slice.Id -replace '[^A-Za-z0-9.-]', '_')) -Arguments $swiftArgs -Echo $echoTest
    $row.Seconds = [math]::Round($result.Seconds, 1)

    $match = $null
    foreach ($line in $result.Lines) { $m = [regex]::Match($line, $executedPattern); if ($m.Success) { $match = $m } }   # the last one is the total
    if ($match) {
        $row.Executed = [int]$match.Groups[1].Value
        $row.Skipped = if ($match.Groups[2].Success) { [int]$match.Groups[2].Value } else { 0 }
        $row.Failures = [int]$match.Groups[3].Value
    }
    if ($result.ExitCode -ne 0 -or -not $match -or $row.Failures -gt 0 -or $row.Executed -eq 0) {
        $failed = $true
        $row.Result = if (-not $match -or $row.Executed -eq 0) { "FAIL (executed 0 tests, exit $($result.ExitCode))" }
                      elseif ($row.Failures -gt 0) { "FAIL ($($row.Failures) failures)" }
                      else { "FAIL (exit $($result.ExitCode))" }
    } else {
        $row.Result = 'ok'
    }
    $rows += [pscustomobject]$row
}

$overall.Stop()

# --------------------------------------------------------------------------------------------------------------
# Summary

Write-Host "`n==================== Lyra Windows CI summary ===================="
$buildRows | ForEach-Object { '{0,-14} {1,-22} {2,7:N0} s' -f $_.Name, $_.Result, $_.Seconds } | Write-Host
Write-Host ('{0,-10} {1,8} {2,8} {3,9} {4,8}  {5}' -f 'slice', 'executed', 'skipped', 'failures', 'seconds', 'result')
foreach ($r in $rows) { Write-Host ('{0,-10} {1,8} {2,8} {3,9} {4,8}  {5}' -f $r.Slice, $r.Executed, $r.Skipped, $r.Failures, $r.Seconds, $r.Result) }
$total = ($rows | Where-Object { $_.Executed -is [int] } | Measure-Object -Property Executed -Sum).Sum
$totalFail = ($rows | Where-Object { $_.Failures -is [int] } | Measure-Object -Property Failures -Sum).Sum
Write-Host ('Total: {0} tests executed, {1} failures, {2:N0} s ({3:N1} min). Logs: {4}' -f $total, $totalFail, $overall.Elapsed.TotalSeconds, $overall.Elapsed.TotalMinutes, $logDir)
Write-Host $(if ($failed) { 'RESULT: FAILED' } else { 'RESULT: PASSED' })

if ($env:GITHUB_STEP_SUMMARY) {
    $md = @('### Lyra Windows CI', '', '| step | executed | skipped | failures | seconds | result |', '|---|---:|---:|---:|---:|---|')
    foreach ($b in $buildRows) { $md += "| $($b.Name) | | | | $([math]::Round($b.Seconds)) | $($b.Result) |" }
    foreach ($r in $rows) { $md += "| $($r.Slice) | $($r.Executed) | $($r.Skipped) | $($r.Failures) | $($r.Seconds) | $($r.Result) |" }
    Add-Content -Path $env:GITHUB_STEP_SUMMARY -Value $md
}

exit $(if ($failed) { 1 } else { 0 })
