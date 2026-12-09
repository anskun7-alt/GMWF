# Draws the setup wizard artwork into Installer\ (user, 2026-12-09: "redesign the installer").
#   powershell -NoProfile -ExecutionPolicy Bypass -File tool\installer_art.ps1
# Output:
#   Installer\gmwf_logo_<px>.png       the real GMWF logo, transparent, crisp at each DPI
#   Installer\gmwf_sidebar_art.png     gold eight-point star lattice fading in, on emerald 900
# Colours are gmwf_ui tokens: emerald 900 #0C3B29, gold 400 #D4A853.
Add-Type -AssemblyName System.Drawing

$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'Installer'
$logoSrc = Join-Path $root 'assets\logo\gmwf-1.png'

function New-Canvas([int]$w, [int]$h) {
  $bmp = New-Object System.Drawing.Bitmap $w, $h, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = 'AntiAlias'
  $g.InterpolationMode = 'HighQualityBicubic'
  $g.PixelOffsetMode = 'HighQuality'
  $g.CompositingQuality = 'HighQuality'
  return @($bmp, $g)
}

# ── Logo at each size the wizard may ask for (72 px at 100 % … 144 px at 200 %) ──
$src = [System.Drawing.Image]::FromFile($logoSrc)
foreach ($px in 72, 90, 108, 126, 144) {
  $bmp, $g = New-Canvas $px $px
  $g.Clear([System.Drawing.Color]::Transparent)
  $g.DrawImage($src, 0, 0, $px, $px)
  $bmp.Save((Join-Path $out "gmwf_logo_$px.png"), [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
}
$src.Dispose()

# ── Sidebar art: 2x size of a 240 x 220 slot (stretched down by the wizard) ──
$W = 480; $H = 440
$bmp, $g = New-Canvas $W $H
$emerald = [System.Drawing.ColorTranslator]::FromHtml('#0C3B29')
$g.Clear($emerald)

function Get-StarPoints([double]$cx, [double]$cy, [double]$r) {
  # Eight-point star (two overlapping squares), the classic Islamic geometric motif.
  $pts = New-Object 'System.Drawing.PointF[]' 16
  for ($i = 0; $i -lt 16; $i++) {
    $a = [Math]::PI * $i / 8.0 - [Math]::PI / 2
    $rr = if ($i % 2 -eq 0) { $r } else { $r * 0.70 }
    $pts[$i] = New-Object System.Drawing.PointF ([float]($cx + $rr * [Math]::Cos($a))), ([float]($cy + $rr * [Math]::Sin($a)))
  }
  return ,$pts
}

$step = 80
$r = 30
for ($row = -1; $row -le [int]($H / $step) + 1; $row++) {
  for ($col = -1; $col -le [int]($W / $step) + 1; $col++) {
    $cx = $col * $step + $(if ($row % 2) { $step / 2 } else { 0 })
    $cy = $row * $step + 20
    # Fade in from the top of the slot (alpha 0) to the bottom (alpha ~70).
    $t = [Math]::Max(0.0, [Math]::Min(1.0, $cy / $H))
    $alpha = [int](8 + 62 * $t * $t)
    $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb($alpha, 212, 168, 83)), 1.6
    $pen.LineJoin = 'Miter'
    # Rub el Hizb: two squares, one turned 45 degrees.
    foreach ($turn in 0.0, 45.0) {
      $sq = New-Object 'System.Drawing.PointF[]' 4
      for ($k = 0; $k -lt 4; $k++) {
        $a = ($turn + 90.0 * $k) * [Math]::PI / 180.0
        $sq[$k] = New-Object System.Drawing.PointF ([float]($cx + $r * [Math]::Cos($a))), ([float]($cy + $r * [Math]::Sin($a)))
      }
      $g.DrawPolygon($pen, $sq)
    }
    $small = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb([int]($alpha * 0.6), 212, 168, 83)), 1.2
    $g.DrawEllipse($small, [float]($cx - 7), [float]($cy - 7), 14, 14)
    $pen.Dispose(); $small.Dispose()
  }
}
# Soft emerald veil at the very top so the art meets the step list without an edge.
$rect = New-Object System.Drawing.Rectangle 0, 0, $W, 120
$veil = New-Object System.Drawing.Drawing2D.LinearGradientBrush $rect, ([System.Drawing.Color]::FromArgb(255, $emerald)), ([System.Drawing.Color]::FromArgb(0, $emerald)), 90.0
$g.FillRectangle($veil, $rect)
$veil.Dispose()
$bmp.Save((Join-Path $out 'gmwf_sidebar_art.png'), [System.Drawing.Imaging.ImageFormat]::Png)
$g.Dispose(); $bmp.Dispose()
Write-Output "Artwork written to $out"
