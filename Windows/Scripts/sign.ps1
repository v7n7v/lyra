<#
.SYNOPSIS
  Signs the Lyra executables and/or the MSIX with signtool, using the owner's code-signing certificate.
.DESCRIPTION
  This machine never creates, imports or trusts a certificate; the owner supplies one:
    -PfxPath <file.pfx> with the password in $env:LYRA_PFX_PASSWORD (or -PfxPassword as a SecureString), or
    -Thumbprint <sha1> for a certificate already in the owner's certificate store (hardware token, HSM, cloud signing).
  SHA-256 file digest and an RFC 3161 timestamp (so signatures outlive the certificate).
  For the MSIX the certificate Subject must equal the Publisher in its manifest (package-msix.ps1 -Publisher);
  this script checks that before signing.
.PARAMETER Target        Exes (staged LyraWin/LyraAgentA/LyraAgentB.exe in .dist/Lyra), Msix (.dist/Lyra-<ver>-windows-x64.msix) or All.
.PARAMETER PfxPath       The .pfx file.
.PARAMETER PfxPassword   Its password as a SecureString (alternative: $env:LYRA_PFX_PASSWORD).
.PARAMETER Thumbprint    Certificate in the current user's / machine's store instead of a file.
.PARAMETER TimestampUrl  RFC 3161 timestamp server. Default: DigiCert's.
.PARAMETER Version       Version of the MSIX to sign. Default: the Mac app's.
.PARAMETER Path          Sign these files instead of the -Target ones.
#>
[CmdletBinding()]
param(
    [ValidateSet('Exes', 'Msix', 'All')][string]$Target = 'All',
    [string]$PfxPath = '',
    [securestring]$PfxPassword,
    [string]$Thumbprint = '',
    [string]$TimestampUrl = 'http://timestamp.digicert.com',
    [string]$Version = '',
    [string[]]$Path = @()
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

if (-not $PfxPath -and -not $Thumbprint) { throw 'Give -PfxPath (with the password) or -Thumbprint.' }
$signtool = (Get-Command signtool.exe -ErrorAction SilentlyContinue).Source
if (-not $signtool) {
    $signtool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe" -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
}
if (-not $signtool) { throw 'signtool.exe not found (install the Windows 10/11 SDK).' }

if (-not $Version) { $Version = Get-LyraVersion }
$dist = Join-Path (Get-WindowsDir) '.dist'
$files = @()
if ($Path.Count -gt 0) { $files = $Path }
else {
    if ($Target -in 'Exes', 'All') { $files += 'LyraWin.exe', 'LyraAgentA.exe', 'LyraAgentB.exe' | ForEach-Object { Join-Path $dist "Lyra/$_" } }
    if ($Target -in 'Msix', 'All') { $files += Join-Path $dist "Lyra-$Version-windows-x64.msix" }
}
foreach ($f in $files) { if (-not (Test-Path $f)) { throw "Not found: $f" } }

$certArguments = @()
$certificate = $null
if ($PfxPath) {
    $password = ''
    if ($PfxPassword) { $password = [System.Net.NetworkCredential]::new('', $PfxPassword).Password }
    elseif ($env:LYRA_PFX_PASSWORD) { $password = $env:LYRA_PFX_PASSWORD }
    # Read the file only to learn its subject; nothing is imported into any store.
    $certificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($PfxPath, $password)
    $certArguments = @('/f', $PfxPath)
    if ($password) { $certArguments += @('/p', $password) }
} else {
    $certificate = Get-ChildItem Cert:\CurrentUser\My, Cert:\LocalMachine\My -ErrorAction SilentlyContinue | Where-Object Thumbprint -eq $Thumbprint | Select-Object -First 1
    $certArguments = @('/sha1', $Thumbprint)
}

foreach ($f in $files) {
    if ($f -like '*.msix' -and $certificate) {
        # The manifest's Publisher must equal the certificate Subject, or signing fails with 0x8007000B.
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::OpenRead($f)
        try {
            $reader = New-Object System.IO.StreamReader ($zip.GetEntry('AppxManifest.xml').Open())
            $xml = [xml]$reader.ReadToEnd()
            $reader.Dispose()
        } finally { $zip.Dispose() }
        $publisher = $xml.Package.Identity.Publisher
        if ($publisher -ne $certificate.Subject) {
            throw "Publisher in the MSIX manifest ('$publisher') does not match the certificate subject ('$($certificate.Subject)'). Rebuild with package-msix.ps1 -Publisher '$($certificate.Subject)'."
        }
    }
    Write-Host "Signing $f"
    & $signtool sign /fd SHA256 /tr $TimestampUrl /td SHA256 @certArguments $f
    if ($LASTEXITCODE -ne 0) { throw "signtool sign failed for $f" }
    & $signtool verify /pa $f
    if ($LASTEXITCODE -ne 0) { Write-Warning "signtool verify /pa reports a problem for $f (expected for a certificate that is not trusted on this machine)." }
}
Write-Host 'Signed. After signing the staged executables, re-run Scripts/package-zip.ps1 and Scripts/package-msix.ps1 so the packages carry the signed files.'
