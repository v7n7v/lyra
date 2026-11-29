<#
.SYNOPSIS
  Generates the Windows app icon (Lyra.ico) and the MSIX visual assets from the repo's icon master.
.DESCRIPTION
  Reads Assets/AppIconSource.png (the 1024 px master the Mac build also uses; re-render it with
  Scripts/render_icon.swift) and writes
    Windows/Packaging/Lyra.ico            16, 24, 32, 48, 64, 128 and 256 px (PNG-compressed entries)
    Windows/Packaging/Assets/*.png        the MSIX tile / logo images AppxManifest.xml refers to
  Uses System.Drawing only (no extra tools). The outputs are committed; run this only when the master changes.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$windowsDir = Split-Path -Parent $PSScriptRoot
$master = Join-Path (Split-Path -Parent $windowsDir) 'Assets/AppIconSource.png'
$outDir = Join-Path $windowsDir 'Packaging'
$assetDir = Join-Path $outDir 'Assets'
New-Item -ItemType Directory -Force $assetDir | Out-Null

$src = [System.Drawing.Image]::FromFile($master)

# Renders the master centred on a transparent width x height canvas, the icon filling `fill` of the shorter side.
function New-IconBitmap([int]$width, [int]$height, [double]$fill = 1.0) {
    $bmp = New-Object System.Drawing.Bitmap $width, $height, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.Clear([System.Drawing.Color]::Transparent)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $side = [Math]::Round([Math]::Min($width, $height) * $fill)
    $g.DrawImage($src, [int](($width - $side) / 2), [int](($height - $side) / 2), [int]$side, [int]$side)
    $g.Dispose()
    return $bmp
}
function ConvertTo-PngBytes($bmp) {
    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    return , $ms.ToArray()
}

# --- Lyra.ico ---------------------------------------------------------------------------------------------
$sizes = 16, 24, 32, 48, 64, 128, 256
$images = foreach ($s in $sizes) {
    $bmp = New-IconBitmap $s $s
    $bytes = ConvertTo-PngBytes $bmp
    $bmp.Dispose()
    [pscustomobject]@{ Size = $s; Bytes = $bytes }
}
$ms = New-Object System.IO.MemoryStream
$bw = New-Object System.IO.BinaryWriter $ms
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$images.Count)   # ICONDIR: reserved, type = icon, count
$offset = 6 + 16 * $images.Count
foreach ($image in $images) {
    $dim = if ($image.Size -ge 256) { 0 } else { $image.Size }                    # 0 means 256
    $bw.Write([byte]$dim); $bw.Write([byte]$dim); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32)                                   # planes, bits per pixel
    $bw.Write([uint32]$image.Bytes.Length); $bw.Write([uint32]$offset)
    $offset += $image.Bytes.Length
}
foreach ($image in $images) { $bw.Write($image.Bytes) }
$bw.Flush()
[System.IO.File]::WriteAllBytes((Join-Path $outDir 'Lyra.ico'), $ms.ToArray())
Write-Host "Lyra.ico: $($sizes -join ', ') px"

# --- MSIX visual assets -----------------------------------------------------------------------------------
# name, width, height, how much of the shorter side the icon fills (wide tiles get breathing room).
$tiles = @(
    @('StoreLogo', 50, 50, 1.0), @('StoreLogo.scale-200', 100, 100, 1.0),
    @('Square44x44Logo', 44, 44, 1.0), @('Square44x44Logo.scale-200', 88, 88, 1.0),
    @('Square44x44Logo.targetsize-24_altform-unplated', 24, 24, 1.0),
    @('Square44x44Logo.targetsize-48_altform-unplated', 48, 48, 1.0),
    @('Square44x44Logo.targetsize-256_altform-unplated', 256, 256, 1.0),
    @('Square71x71Logo', 71, 71, 0.8), @('Square150x150Logo', 150, 150, 0.8), @('Square150x150Logo.scale-200', 300, 300, 0.8),
    @('Wide310x150Logo', 310, 150, 0.8), @('Wide310x150Logo.scale-200', 620, 300, 0.8),
    @('Square310x310Logo', 310, 310, 0.8)
)
foreach ($t in $tiles) {
    $bmp = New-IconBitmap $t[1] $t[2] $t[3]
    $bmp.Save((Join-Path $assetDir ($t[0] + '.png')), [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
}
Write-Host "MSIX assets: $($tiles.Count) images in $assetDir"
$src.Dispose()
