# Shared helpers for the Windows packaging scripts (dot-source: `. (Join-Path $PSScriptRoot 'common.ps1')`).

function Get-WindowsDir { Split-Path -Parent $PSScriptRoot }

# The version is defined once, for both platforms: the LYRA_VERSION default in the Mac Scripts/bundle_app.sh.
function Get-LyraVersion {
    $bundle = Join-Path (Split-Path -Parent (Get-WindowsDir)) 'Scripts/bundle_app.sh'
    $match = Select-String -Path $bundle -Pattern 'LYRA_VERSION:-([0-9][0-9.]*)' | Select-Object -First 1
    if (-not $match) { throw "Could not read the version from $bundle" }
    return $match.Matches[0].Groups[1].Value
}

# 1.1.0 -> 1.1.0.0 (MSIX and file versions have four parts).
function ConvertTo-FourPartVersion([string]$Version) {
    $parts = @($Version.Split('.') | ForEach-Object { [int]$_ })
    while ($parts.Count -lt 4) { $parts += 0 }
    return ($parts[0..3] -join '.')
}

# Loads the Visual Studio x64 build environment (rc.exe, dumpbin.exe, link.exe) when it is not loaded already;
# makes sure swift.exe is on PATH too.
function Initialize-BuildEnvironment {
    if (-not (Get-Command rc.exe -ErrorAction SilentlyContinue) -or -not (Get-Command dumpbin.exe -ErrorAction SilentlyContinue)) {
        $roots = @(${env:ProgramFiles(x86)}, $env:ProgramFiles) | Where-Object { $_ }
        $vcvars = $roots | ForEach-Object { Get-ChildItem "$_\Microsoft Visual Studio\*\*\VC\Auxiliary\Build\vcvars64.bat" -ErrorAction SilentlyContinue } |
            Sort-Object FullName -Descending | Select-Object -First 1
        if (-not $vcvars) { throw 'Visual Studio Build Tools (C++ x64 tools + Windows SDK) not found.' }
        Write-Host "Loading $($vcvars.FullName)"
        cmd /c "`"$($vcvars.FullName)`" >nul && set" | ForEach-Object {
            if ($_ -match '^([^=]+)=(.*)$') { Set-Item -Path "env:$($matches[1])" -Value $matches[2] }
        }
    }
    if (-not $env:SDKROOT) { $env:SDKROOT = [Environment]::GetEnvironmentVariable('SDKROOT', 'User') }
    if (-not (Get-Command swift.exe -ErrorAction SilentlyContinue)) {
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User') + ';' + $env:Path
    }
    foreach ($tool in 'swift.exe', 'rc.exe', 'dumpbin.exe') {
        if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "$tool not found on PATH" }
    }
}

# The Swift runtime redistributable (the DLLs an installed app needs), newest version.
function Find-SwiftRuntime {
    $base = Join-Path $env:LOCALAPPDATA 'Programs\Swift\Runtimes'
    $dir = Get-ChildItem $base -Directory -ErrorAction SilentlyContinue |
        Sort-Object { try { [version]$_.Name } catch { [version]'0.0' } } -Descending |
        ForEach-Object { Join-Path $_.FullName 'usr\bin' } | Where-Object { Test-Path (Join-Path $_ 'swiftCore.dll') } | Select-Object -First 1
    if (-not $dir) {
        # Fall back to the toolchain's own bin folder.
        $dir = Split-Path -Parent (Get-Command swift.exe).Source
        if (-not (Test-Path (Join-Path $dir 'swiftCore.dll'))) { throw 'Swift runtime DLLs not found; pass -SwiftRuntime <folder>.' }
    }
    return $dir
}

# The MSVC runtime from Visual Studio's redistributable folder (VC\Redist\MSVC\<ver>\x64\Microsoft.VC143.CRT), if installed.
function Find-VCRuntimeFolder {
    $candidates = @()
    if ($env:VCToolsRedistDir) { $candidates += Join-Path $env:VCToolsRedistDir 'x64' }
    $roots = @(${env:ProgramFiles(x86)}, $env:ProgramFiles) | Where-Object { $_ }
    foreach ($r in $roots) {
        $candidates += Get-ChildItem "$r\Microsoft Visual Studio\*\*\VC\Redist\MSVC\*\x64" -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Parent.Name -match '^\d' } | Sort-Object { $_.Parent.Name } -Descending | ForEach-Object FullName
    }
    foreach ($c in $candidates) {
        $crt = Get-ChildItem $c -Directory -Filter 'Microsoft.VC*.CRT' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($crt -and (Test-Path (Join-Path $crt.FullName 'vcruntime140.dll'))) { return $crt.FullName }
    }
    return $null
}

# The DLL names an executable or DLL imports (static imports; dumpbin /dependents).
function Get-ImportedDlls([string]$Path) {
    $lines = dumpbin /nologo /dependents $Path 2>&1
    foreach ($line in $lines) {
        if ($line -match '^\s+(\S+\.dll)\s*$') { $matches[1] }
    }
}

# Walks the import tables from the executables and copies every DLL found in $SearchFolders (first folder wins).
# DLLs that are in none of them (kernel32, user32, api-ms-win-*, d3d11, ...) are Windows' own and stay out.
function Copy-DependentDlls([string[]]$Executables, [string[]]$SearchFolders, [string]$Destination) {
    $copied = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    $queue = New-Object System.Collections.Generic.Queue[string]
    foreach ($exe in $Executables) { $queue.Enqueue($exe) }
    while ($queue.Count -gt 0) {
        $current = $queue.Dequeue()
        foreach ($dll in (Get-ImportedDlls $current)) {
            $key = $dll.ToLowerInvariant()
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = $true
            $source = $SearchFolders | ForEach-Object { Join-Path $_ $dll } | Where-Object { Test-Path $_ } | Select-Object -First 1
            if (-not $source) { continue }
            Copy-Item $source $Destination -Force
            $copied.Add($dll)
            $queue.Enqueue((Join-Path $Destination $dll))
        }
    }
    return $copied
}
