# Restores the WebView2 SDK (headers + WebView2LoaderStatic.lib) into Windows/.deps/webview2 (git-ignored).
# The version matches what the helper was built against.
param([string]$Version = "1.0.4370.26")

$ErrorActionPreference = "Stop"
$deps = Join-Path $PSScriptRoot "..\.deps"
$target = Join-Path $deps "webview2"
if (Test-Path (Join-Path $target "build\native\include\WebView2.h")) {
    Write-Host "WebView2 SDK already present at $target"
    return
}
New-Item -ItemType Directory -Force $deps | Out-Null
$zip = Join-Path $env:TEMP "Microsoft.Web.WebView2.$Version.zip"
Invoke-WebRequest -Uri "https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/$Version" -OutFile $zip
Expand-Archive -Path $zip -DestinationPath $target -Force
Remove-Item $zip
Write-Host "WebView2 SDK $Version restored to $target"
