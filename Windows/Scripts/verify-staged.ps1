<#
.SYNOPSIS
  Starts the staged app and helper on a clean PATH (System32 only: no Swift, no Visual Studio) to prove the
  folder carries every DLL it needs.
.DESCRIPTION
  1. LyraWin.exe --seconds 5: must start and stay up for 5 seconds. If it has not exited by itself shortly after
     (the app currently ignores --seconds), the script closes its window (WM_CLOSE) and expects exit code 0.
  2. LyraAgentA.exe --deck A --parent-pid <short-lived process>: the helper initialises WebView2, watches that
     parent, and must exit 0 once the parent is gone (the helper has no --help; this is its quick-exit path).
.PARAMETER Folder  The staged folder. Default: Windows/.dist/Lyra.
#>
[CmdletBinding()]
param([string]$Folder = '')
$ErrorActionPreference = 'Stop'
if (-not $Folder) { $Folder = Join-Path (Split-Path -Parent $PSScriptRoot) '.dist/Lyra' }
$Folder = (Resolve-Path $Folder).Path
$failed = $false
$script:CheckDataDir = Join-Path ([IO.Path]::GetTempPath()) ("lyra-verify-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force $script:CheckDataDir | Out-Null

function Start-CleanProcess([string]$Exe, [string[]]$Arguments) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.WorkingDirectory = $Folder
    $psi.UseShellExecute = $false
    foreach ($a in $Arguments) { $psi.ArgumentList.Add($a) }
    # Only the system folders: whatever the developer shell had (Swift toolchain, VS, SDK) must not help.
    $system = Join-Path $env:SystemRoot 'System32'
    $psi.Environment['PATH'] = "$system;$env:SystemRoot"
    foreach ($name in 'SDKROOT', 'VCINSTALLDIR', 'VCToolsInstallDir', 'VCToolsRedistDir', 'INCLUDE', 'LIB', 'LIBPATH', 'WindowsSdkDir') {
        $psi.Environment.Remove($name) | Out-Null
    }
    # Throwaway data and WebView2 folders, so the check never writes into the user's real Lyra data.
    $psi.Environment['LYRA_DATA_DIR'] = $script:CheckDataDir
    $psi.Environment['LYRA_WEBVIEW2_USER_DATA'] = Join-Path $script:CheckDataDir 'WebView2'
    return [System.Diagnostics.Process]::Start($psi)
}

# --- LyraWin.exe -------------------------------------------------------------------------------------------
Write-Host "Clean-PATH check: LyraWin.exe --seconds 5"
$app = Start-CleanProcess (Join-Path $Folder 'LyraWin.exe') @('--seconds', '5')
Start-Sleep -Seconds 5
if ($app.HasExited) {
    Write-Host "  exited after <= 5 s with code $($app.ExitCode)"
    if ($app.ExitCode -ne 0) { $failed = $true; Write-Host '  FAIL: LyraWin.exe died early (a missing DLL shows as 0xC0000135).' }
} else {
    Write-Host '  running after 5 s: OK; closing the window'
    $null = $app.CloseMainWindow()
    if (-not $app.WaitForExit(15000)) {
        Write-Host '  FAIL: still running 15 s after WM_CLOSE; killing it'
        Stop-Process -Id $app.Id -Force
        $failed = $true
    } else {
        Write-Host "  exited with code $($app.ExitCode)"
        if ($app.ExitCode -ne 0) { $failed = $true }
    }
}
# The app launches its deck helpers; make sure none outlives the check.
Get-Process -Name LyraAgentA, LyraAgentB -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$Folder*" } | Stop-Process -Force

# --- LyraAgentA.exe ----------------------------------------------------------------------------------------
Write-Host 'Clean-PATH check: LyraAgentA.exe --deck A --parent-pid <short-lived process>'
$parent = Start-CleanProcess (Join-Path $env:SystemRoot 'System32\ping.exe') @('-n', '4', '127.0.0.1')   # about 3 s
$agent = Start-CleanProcess (Join-Path $Folder 'LyraAgentA.exe') @('--deck', 'A', '--parent-pid', "$($parent.Id)")
if (-not $agent.WaitForExit(30000)) {
    Write-Host '  FAIL: the helper did not exit 30 s after its parent ended; killing it'
    Stop-Process -Id $agent.Id -Force
    $failed = $true
} else {
    Write-Host "  exited with code $($agent.ExitCode)"
    if ($agent.ExitCode -ne 0) { $failed = $true; Write-Host '  FAIL: non-zero exit.' }
}
if (-not $parent.HasExited) { Stop-Process -Id $parent.Id -Force }
Start-Sleep -Milliseconds 500   # let the helper's WebView2 processes release the throwaway profile
Remove-Item -Recurse -Force $script:CheckDataDir -ErrorAction SilentlyContinue

if ($failed) { throw 'Clean-PATH verification failed.' }
Write-Host 'Clean-PATH verification passed.'
