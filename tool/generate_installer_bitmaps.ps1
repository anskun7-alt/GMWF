# Generates the setup wizard's logo bitmaps from the real GMWF logo.
#
#   powershell -ExecutionPolicy Bypass -File tool\generate_installer_bitmaps.ps1
#
# Output (Installer\):
#   gmwf_logo_60.bmp .. gmwf_logo_120.bmp  sidebar logo, one per DPI step
#                                          (100/125/150/175/200 %), drawn on the
#                                          sidebar colour (emerald 900, #0C3B29).
#   gmwf_wizard_small.bmp                  55x55 logo on white, used by the
#                                          uninstaller's small header image.
# Run it again only if the logo or the sidebar colour changes.

Add-Type -AssemblyName System.Drawing

$root = Split-Path -Parent $PSScriptRoot
$logoPath = Join-Path $root 'assets\logo\gmwf-1.png'
$outDir = Join-Path $root 'Installer'
$logo = [System.Drawing.Image]::FromFile($logoPath)

$sidebar = [System.Drawing.Color]::FromArgb(0x0C, 0x3B, 0x29)   # emerald 900
$gold    = [System.Drawing.Color]::FromArgb(0xD4, 0xA8, 0x53)   # gold 400
$white   = [System.Drawing.Color]::White

function New-Canvas([int]$size, [System.Drawing.Color]$bg) {
    $bmp = New-Object System.Drawing.Bitmap($size, $size, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
    $g.Clear($bg)
    return @($bmp, $g)
}

function Draw-LogoFit($g, [single]$x, [single]$y, [single]$box) {
    # Keep the logo's aspect ratio inside a square box.
    $ratio = [Math]::Min($box / $logo.Width, $box / $logo.Height)
    $w = $logo.Width * $ratio; $h = $logo.Height * $ratio
    $g.DrawImage($logo, [single]($x + ($box - $w) / 2), [single]($y + ($box - $h) / 2), [single]$w, [single]$h)
}

# 1. Sidebar logo: white disc with a thin gold ring, logo inside.
foreach ($size in 60, 75, 90, 105, 120) {
    $c = New-Canvas $size $sidebar; $bmp = $c[0]; $g = $c[1]
    $ring = [single]([Math]::Max(1.5, $size / 40.0))
    $g.FillEllipse((New-Object System.Drawing.SolidBrush($gold)), [single]0.5, [single]0.5, [single]($size - 1), [single]($size - 1))
    $g.FillEllipse((New-Object System.Drawing.SolidBrush($white)), [single](0.5 + $ring), [single](0.5 + $ring), [single]($size - 1 - 2 * $ring), [single]($size - 1 - 2 * $ring))
    $pad = $size * 0.15
    Draw-LogoFit $g $pad $pad ($size - 2 * $pad)
    $bmp.Save((Join-Path $outDir "gmwf_logo_$size.bmp"), [System.Drawing.Imaging.ImageFormat]::Bmp)
    $g.Dispose(); $bmp.Dispose()
}

# 2. Small header image (uninstaller): logo on white.
$c = New-Canvas 55 $white; $bmp = $c[0]; $g = $c[1]
Draw-LogoFit $g 2 2 51
$bmp.Save((Join-Path $outDir 'gmwf_wizard_small.bmp'), [System.Drawing.Imaging.ImageFormat]::Bmp)
$g.Dispose(); $bmp.Dispose()

$logo.Dispose()
Write-Output "GMWF installer bitmaps written to $outDir"
