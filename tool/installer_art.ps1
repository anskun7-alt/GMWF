# Draws the setup wizard artwork into Installer\wizard_art\.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tool\installer_art.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File tool\installer_art.ps1 -PreviewDir <folder>
#       also writes sidebar_preview_step<n>.png (a picture of the finished sidebar) there.
#
# Redesign 2026-12-09, second round (user: "icons or dots instead of the numbers, done
# steps golden, gradients"): the sidebar is a gradient picture with everything else laid
# over it as transparent PNGs, so nothing is a flat box any more.
#
# The wizard never stretches small artwork (Windows stretches without smoothing), so each
# piece is drawn once per window scale. _s0 … _s6 = the scale of Setup's windows at
# 100 / 125 / 150 / 175 / 200 / 225 / 250 % (Inno Setup's own table: 1.0, 1.3356, 1.668,
# 2.0, 2.134, 2.468, 2.735). GMWF_DesignSystem.isi picks the set (GArtIndex).
#
# Output (Installer\wizard_art\):
#   gmwf_side_bg.png                 emerald gradient with a soft gold glow (stretched)
#   gmwf_side_lattice_s<n>.png       gold eight-point star lattice, fading in (foot)
#   gmwf_logo_s<n>.png               the real GMWF logo, 64 units
#   gmwf_step_todo_<1-6>_s<n>.png    step not reached: quiet disc, the step's icon
#   gmwf_step_cur_<1-6>_s<n>.png     current step: gold disc with a glow, the step's icon
#   gmwf_step_done_s<n>.png          finished step: gold ring with a gold tick
#   gmwf_step_row_s<n>.png           soft highlight behind the current step
#   gmwf_pill_s<n>.png               version pill at the foot
# Sizes below are in wizard units and must match GBuildSidebar in GMWF_DesignSystem.isi.
# Colours are gmwf_ui tokens: emerald 950 / 900 / 800, gold 400.
param([string]$PreviewDir = '')

Add-Type -AssemblyName System.Drawing

$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'Installer\wizard_art'
$logoSrc = Join-Path $root 'assets\logo\gmwf-1.png'
New-Item -ItemType Directory -Force $out | Out-Null

$scales = 1.0, 1.3356, 1.668, 2.0, 2.134, 2.468, 2.735

# Wizard units (the same numbers are in GBuildSidebar).
$U = @{
  SideW = 240; LogoS = 64; LogoX = 24; LogoY = 22
  StepBox = 34; Disc = 26; Glyph = 14
  RowW = 216; RowH = 36; RowR = 9
  PillW = 150; PillH = 26
  LatticeH = 170
}

function Get-Rgb([string]$hex, [int]$a = 255) {
  $c = [System.Drawing.ColorTranslator]::FromHtml($hex)
  return [System.Drawing.Color]::FromArgb($a, $c.R, $c.G, $c.B)
}

function New-Canvas([int]$w, [int]$h) {
  $bmp = New-Object System.Drawing.Bitmap $w, $h, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = 'AntiAlias'
  $g.InterpolationMode = 'HighQualityBicubic'
  $g.PixelOffsetMode = 'HighQuality'
  $g.CompositingQuality = 'HighQuality'
  $g.TextRenderingHint = 'AntiAliasGridFit'
  $g.Clear([System.Drawing.Color]::Transparent)
  return @($bmp, $g)
}

function Save-Png($bmp, $g, [string]$name) {
  $bmp.Save((Join-Path $out $name), [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
}

function New-RoundRect([single]$x, [single]$y, [single]$w, [single]$h, [single]$r) {
  $p = New-Object System.Drawing.Drawing2D.GraphicsPath
  $d = [single]($r * 2)
  $p.AddArc($x, $y, $d, $d, 180, 90)
  $p.AddArc([single]($x + $w - $d), $y, $d, $d, 270, 90)
  $p.AddArc([single]($x + $w - $d), [single]($y + $h - $d), $d, $d, 0, 90)
  $p.AddArc($x, [single]($y + $h - $d), $d, $d, 90, 90)
  $p.CloseFigure()
  return $p
}

# ── Step icons on a 24 x 24 grid (line icons, round ends) ─────────────────────
# Each icon: a list of shapes. 'L' = open line through the points, 'P' = closed
# outline, 'C' = circle (cx, cy, r).
$icons = @{
  1 = @(  # Welcome: house
    @('L', 3.5, 11, 12, 3.8, 20.5, 11),
    @('L', 5.6, 9.6, 5.6, 20, 18.4, 20, 18.4, 9.6),
    @('L', 10, 20, 10, 14.4, 14, 14.4, 14, 20)
  )
  2 = @(  # License: page with lines
    @('P', 6, 3, 14, 3, 19, 8, 19, 21, 6, 21),
    @('L', 14, 3, 14, 8, 19, 8),
    @('L', 9, 12.6, 16, 12.6),
    @('L', 9, 16.6, 16, 16.6)
  )
  3 = @(  # Location: folder
    , @('P', 3, 5.8, 9.2, 5.8, 11.4, 8.6, 21, 8.6, 21, 19.2, 3, 19.2)
  )
  4 = @(  # Options: three sliders
    @('L', 4, 7, 6.6, 7), @('L', 11.4, 7, 20, 7), @('C', 9, 7, 2.3),
    @('L', 4, 12, 12.6, 12), @('L', 17.4, 12, 20, 12), @('C', 15, 12, 2.3),
    @('L', 4, 17, 5.6, 17), @('L', 10.4, 17, 20, 17), @('C', 8, 17, 2.3)
  )
  5 = @(  # Install: arrow into a tray
    @('L', 12, 3.8, 12, 14.6),
    @('L', 7.4, 10.2, 12, 14.8, 16.6, 10.2),
    @('L', 4, 16.4, 4, 20, 20, 20, 20, 16.4)
  )
  6 = @(  # Done: flag
    @('L', 6.2, 21, 6.2, 3.4),
    @('P', 6.2, 4.4, 18.6, 4.4, 15.8, 8.6, 18.6, 12.8, 6.2, 12.8)
  )
  check = @(
    , @('L', 6.4, 12.6, 10.4, 16.5, 17.6, 8)
  )
}

function Draw-Glyph($g, $shapes, [double]$cx, [double]$cy, [double]$size, $color, [double]$stroke) {
  $state = $g.Save()
  $g.TranslateTransform([single]($cx - $size / 2), [single]($cy - $size / 2))
  $s = [single]($size / 24.0)
  $g.ScaleTransform($s, $s)
  # Stroke is given in device pixels; the pen lives in the 24-grid, so divide.
  $pen = New-Object System.Drawing.Pen $color, ([single]($stroke / $s))
  $pen.StartCap = 'Round'; $pen.EndCap = 'Round'; $pen.LineJoin = 'Round'
  foreach ($shape in $shapes) {
    $kind = $shape[0]
    if ($kind -eq 'C') {
      $r = [single]$shape[3]
      $g.DrawEllipse($pen, [single]($shape[1] - $r), [single]($shape[2] - $r), [single]($r * 2), [single]($r * 2))
      continue
    }
    $n = ($shape.Count - 1) / 2
    $pts = New-Object 'System.Drawing.PointF[]' $n
    for ($i = 0; $i -lt $n; $i++) {
      $pts[$i] = New-Object System.Drawing.PointF ([single]$shape[1 + 2 * $i]), ([single]$shape[2 + 2 * $i])
    }
    if ($kind -eq 'P') { $g.DrawPolygon($pen, $pts) } else { $g.DrawLines($pen, $pts) }
  }
  $pen.Dispose()
  $g.Restore($state)
}

function Draw-StepDisc($g, [string]$state, $iconKey, [double]$cx, [double]$cy, [double]$k) {
  $d = $U.Disc * $k
  $r = $d / 2
  $x = [single]($cx - $r); $y = [single]($cy - $r); $ds = [single]$d
  if ($state -eq 'todo') {
    $fill = New-Object System.Drawing.SolidBrush (Get-Rgb '#FFFFFF' 15)
    $g.FillEllipse($fill, $x, $y, $ds, $ds); $fill.Dispose()
    $ring = New-Object System.Drawing.Pen (Get-Rgb '#FFFFFF' 46), ([single][Math]::Max(1.0, 1.0 * $k))
    $g.DrawEllipse($ring, $x, $y, $ds, $ds); $ring.Dispose()
    Draw-Glyph $g $icons[$iconKey] $cx $cy ($U.Glyph * $k) (Get-Rgb '#A9CDBB' 240) ([Math]::Max(1.15, 1.25 * $k))
  }
  elseif ($state -eq 'cur') {
    # Soft gold glow: wide faint rings, tighter and stronger toward the disc.
    for ($i = 6; $i -ge 1; $i--) {
      $gr = $r + $i * 0.62 * $k
      $glow = New-Object System.Drawing.SolidBrush (Get-Rgb '#D4A853' ([int](7 + (6 - $i) * 3)))
      $g.FillEllipse($glow, [single]($cx - $gr), [single]($cy - $gr), [single]($gr * 2), [single]($gr * 2))
      $glow.Dispose()
    }
    $rect = New-Object System.Drawing.RectangleF $x, $y, $ds, $ds
    $gold = New-Object System.Drawing.Drawing2D.LinearGradientBrush $rect, (Get-Rgb '#F0D08A'), (Get-Rgb '#C0903A'), 70.0
    $g.FillEllipse($gold, $x, $y, $ds, $ds); $gold.Dispose()
    $rim = New-Object System.Drawing.Pen (Get-Rgb '#FFF3D6' 120), ([single][Math]::Max(1.0, 0.9 * $k))
    $inset = [single](0.8 * $k)
    $g.DrawEllipse($rim, [single]($x + $inset), [single]($y + $inset), [single]($ds - 2 * $inset), [single]($ds - 2 * $inset))
    $rim.Dispose()
    Draw-Glyph $g $icons[$iconKey] $cx $cy ($U.Glyph * $k) (Get-Rgb '#07261A') ([Math]::Max(1.3, 1.45 * $k))
  }
  else {
    # Done: gold ring, faint gold fill, gold tick.
    $fill = New-Object System.Drawing.SolidBrush (Get-Rgb '#D4A853' 40)
    $g.FillEllipse($fill, $x, $y, $ds, $ds); $fill.Dispose()
    $w = [Math]::Max(1.3, 1.5 * $k)
    $ring = New-Object System.Drawing.Pen (Get-Rgb '#D4A853'), ([single]$w)
    $half = [single]($w / 2)
    $g.DrawEllipse($ring, [single]($x + $half), [single]($y + $half), [single]($ds - $w), [single]($ds - $w))
    $ring.Dispose()
    Draw-Glyph $g $icons['check'] $cx $cy ($U.Glyph * $k) (Get-Rgb '#EBC878') ([Math]::Max(1.5, 1.75 * $k))
  }
}

function Draw-Lattice($g, [int]$w, [int]$h, [double]$k) {
  # Rub el Hizb (two squares, one turned 45 degrees) with a small circle, fading in
  # from nothing at the top to soft gold at the foot.
  $step = 40.0 * $k
  $r = 15.0 * $k
  for ($row = -1; $row -le [int]($h / $step) + 1; $row++) {
    for ($col = -1; $col -le [int]($w / $step) + 1; $col++) {
      $cx = $col * $step + $(if ($row % 2) { $step / 2 } else { 0 })
      $cy = $row * $step + 10 * $k
      $t = [Math]::Max(0.0, [Math]::Min(1.0, $cy / $h))
      $alpha = [int](2 + 54 * $t * $t)
      $pen = New-Object System.Drawing.Pen (Get-Rgb '#D4A853' $alpha), ([single][Math]::Max(1.0, 0.8 * $k))
      $pen.LineJoin = 'Miter'
      foreach ($turn in 0.0, 45.0) {
        $sq = New-Object 'System.Drawing.PointF[]' 4
        for ($q = 0; $q -lt 4; $q++) {
          $a = ($turn + 90.0 * $q) * [Math]::PI / 180.0
          $sq[$q] = New-Object System.Drawing.PointF ([single]($cx + $r * [Math]::Cos($a))), ([single]($cy + $r * [Math]::Sin($a)))
        }
        $g.DrawPolygon($pen, $sq)
      }
      $dot = New-Object System.Drawing.Pen (Get-Rgb '#D4A853' ([int]($alpha * 0.6))), ([single][Math]::Max(1.0, 0.6 * $k))
      $rr = [single](3.5 * $k)
      $g.DrawEllipse($dot, [single]($cx - $rr), [single]($cy - $rr), [single]($rr * 2), [single]($rr * 2))
      $pen.Dispose(); $dot.Dispose()
    }
  }
}

function Draw-Background($g, [int]$w, [int]$h) {
  # Emerald 800 at the top (behind the logo) down to emerald 950 at the foot.
  $rect = New-Object System.Drawing.Rectangle 0, 0, $w, $h
  $lin = New-Object System.Drawing.Drawing2D.LinearGradientBrush $rect, (Get-Rgb '#13523A'), (Get-Rgb '#06231A'), 78.0
  $blend = New-Object System.Drawing.Drawing2D.ColorBlend 3
  $blend.Colors = @((Get-Rgb '#14583F'), (Get-Rgb '#0C3B29'), (Get-Rgb '#062318'))
  $blend.Positions = @([single]0.0, [single]0.46, [single]1.0)
  $lin.InterpolationColors = $blend
  $g.FillRectangle($lin, $rect); $lin.Dispose()

  # Warm gold glow behind the logo.
  $gp = New-Object System.Drawing.Drawing2D.GraphicsPath
  $gr = [single]($w * 0.80)
  $gcx = [single]($w * 0.24); $gcy = [single]($h * 0.11)
  $gp.AddEllipse([single]($gcx - $gr), [single]($gcy - $gr), [single]($gr * 2), [single]($gr * 2))
  $glow = New-Object System.Drawing.Drawing2D.PathGradientBrush $gp
  $glow.CenterPoint = New-Object System.Drawing.PointF $gcx, $gcy
  $glow.CenterColor = Get-Rgb '#D4A853' 24
  $glow.SurroundColors = @((Get-Rgb '#D4A853' 0))
  $g.FillPath($glow, $gp); $glow.Dispose(); $gp.Dispose()

  # Lighter emerald lift at the foot, right side.
  $gp = New-Object System.Drawing.Drawing2D.GraphicsPath
  $gr = [single]($w * 1.05)
  $gcx = [single]($w * 1.0); $gcy = [single]($h * 1.02)
  $gp.AddEllipse([single]($gcx - $gr), [single]($gcy - $gr), [single]($gr * 2), [single]($gr * 2))
  $lift = New-Object System.Drawing.Drawing2D.PathGradientBrush $gp
  $lift.CenterPoint = New-Object System.Drawing.PointF $gcx, $gcy
  $lift.CenterColor = Get-Rgb '#1F8A5F' 58
  $lift.SurroundColors = @((Get-Rgb '#1F8A5F' 0))
  $g.FillPath($lift, $gp); $lift.Dispose(); $gp.Dispose()
}

function Draw-Row($g, [double]$x, [double]$y, [double]$k) {
  $w = $U.RowW * $k; $h = $U.RowH * $k
  $path = New-RoundRect ([single]($x + 0.5)) ([single]($y + 0.5)) ([single]($w - 1)) ([single]($h - 1)) ([single]($U.RowR * $k))
  $rect = New-Object System.Drawing.RectangleF ([single]$x), ([single]$y), ([single]$w), ([single]$h)
  $fill = New-Object System.Drawing.Drawing2D.LinearGradientBrush $rect, (Get-Rgb '#FFFFFF' 36), (Get-Rgb '#FFFFFF' 9), 0.0
  $g.FillPath($fill, $path); $fill.Dispose()
  $edge = New-Object System.Drawing.Drawing2D.LinearGradientBrush $rect, (Get-Rgb '#D4A853' 150), (Get-Rgb '#FFFFFF' 22), 0.0
  $pen = New-Object System.Drawing.Pen $edge, ([single][Math]::Max(1.0, 0.9 * $k))
  $g.DrawPath($pen, $path)
  $pen.Dispose(); $edge.Dispose(); $path.Dispose()
}

function Draw-Pill($g, [double]$x, [double]$y, [double]$k) {
  $w = $U.PillW * $k; $h = $U.PillH * $k
  $path = New-RoundRect ([single]($x + 0.5)) ([single]($y + 0.5)) ([single]($w - 1)) ([single]($h - 1)) ([single](($h - 1) / 2))
  $fill = New-Object System.Drawing.SolidBrush (Get-Rgb '#FFFFFF' 18)
  $g.FillPath($fill, $path); $fill.Dispose()
  $pen = New-Object System.Drawing.Pen (Get-Rgb '#D4A853' 120), ([single][Math]::Max(1.0, 0.9 * $k))
  $g.DrawPath($pen, $path)
  $pen.Dispose(); $path.Dispose()
}

# ── Remove the previous set so no old piece is packed by the wildcard ──
Get-ChildItem $out -Filter '*.png' -ErrorAction SilentlyContinue | Remove-Item -Force

# ── Background: one picture, stretched by the wizard (smooth, so stretching is safe) ──
$bmp, $g = New-Canvas 480 972
Draw-Background $g 480 972
Save-Png $bmp $g 'gmwf_side_bg.png'

$logo = [System.Drawing.Image]::FromFile($logoSrc)
for ($n = 0; $n -lt $scales.Count; $n++) {
  $k = $scales[$n]

  $px = [int][Math]::Round($U.LogoS * $k)
  $bmp, $g = New-Canvas $px $px
  $g.DrawImage($logo, 0, 0, $px, $px)
  Save-Png $bmp $g "gmwf_logo_s$n.png"

  $w = [int][Math]::Round($U.SideW * $k); $h = [int][Math]::Round($U.LatticeH * $k)
  $bmp, $g = New-Canvas $w $h
  Draw-Lattice $g $w $h $k
  Save-Png $bmp $g "gmwf_side_lattice_s$n.png"

  $box = [int][Math]::Round($U.StepBox * $k)
  foreach ($i in 1..6) {
    foreach ($state in 'todo', 'cur') {
      $bmp, $g = New-Canvas $box $box
      Draw-StepDisc $g $state $i ($box / 2.0) ($box / 2.0) $k
      Save-Png $bmp $g "gmwf_step_${state}_${i}_s$n.png"
    }
  }
  $bmp, $g = New-Canvas $box $box
  Draw-StepDisc $g 'done' 'check' ($box / 2.0) ($box / 2.0) $k
  Save-Png $bmp $g "gmwf_step_done_s$n.png"

  $w = [int][Math]::Round($U.RowW * $k); $h = [int][Math]::Round($U.RowH * $k)
  $bmp, $g = New-Canvas $w $h
  Draw-Row $g 0 0 $k
  Save-Png $bmp $g "gmwf_step_row_s$n.png"

  $w = [int][Math]::Round($U.PillW * $k); $h = [int][Math]::Round($U.PillH * $k)
  $bmp, $g = New-Canvas $w $h
  Draw-Pill $g 0 0 $k
  Save-Png $bmp $g "gmwf_pill_s$n.png"
}

# ── Optional: a picture of the finished sidebar, to check the look without running Setup ──
if ($PreviewDir -ne '') {
  New-Item -ItemType Directory -Force $PreviewDir | Out-Null
  $titles = 'Welcome', 'License', 'Location', 'Options', 'Install', 'Done'
  foreach ($active in 2, 5) {
    foreach ($k in 1.0, 1.3356) {
      $fontK = if ($k -gt 1.2) { 1.25 } else { 1.0 }   # text grows with the DPI, not the window scale
      $W = [int][Math]::Round(240 * $k); $H = [int][Math]::Round(486 * $k)
      $bmp, $g = New-Canvas $W $H
      $g.TextRenderingHint = 'ClearTypeGridFit'
      $bgBmp, $bgG = New-Canvas 480 972
      Draw-Background $bgG 480 972
      $g.DrawImage($bgBmp, 0, 0, $W, $H); $bgG.Dispose(); $bgBmp.Dispose()
      $state = $g.Save()
      $g.TranslateTransform(0, [single]($H - $U.LatticeH * $k))
      Draw-Lattice $g $W ([int]($U.LatticeH * $k)) $k
      $g.Restore($state)
      $ls = [single]($U.LogoS * $k)
      $g.DrawImage($logo, [single]($U.LogoX * $k), [single]($U.LogoY * $k), $ls, $ls)

      function Text([string]$s, [double]$x, [double]$y, [double]$pt, [bool]$semi, $color) {
        $name = if ($semi) { 'Segoe UI Semibold' } else { 'Segoe UI' }
        $f = New-Object System.Drawing.Font $name, ([single]($pt * $fontK * 96 / 72)), ([System.Drawing.FontStyle]::Regular), ([System.Drawing.GraphicsUnit]::Pixel)
        $b = New-Object System.Drawing.SolidBrush $color
        $g.DrawString($s, $f, $b, [single]($x * $k - 2), [single]($y * $k))
        $b.Dispose(); $f.Dispose()
      }
      Text 'GMWF' 24 92 18 $true (Get-Rgb '#FBF8F1')
      Text 'Gulzar Madina Welfare Foundation' 24 124 8 $true (Get-Rgb '#D4A853')
      Text 'Management System' 24 141 9 $false (Get-Rgb '#9DC3B0')

      $y0 = 174; $rowH = 40
      for ($i = 1; $i -le 6; $i++) {
        $top = $y0 + ($i - 1) * $rowH
        if ($i -eq $active) { Draw-Row $g (12 * $k) (($top + 2) * $k) $k }
        if ($i -lt 6) {
          $lineColor = if ($i -lt $active) { Get-Rgb '#D4A853' } else { Get-Rgb '#1F5E46' }
          $lb = New-Object System.Drawing.SolidBrush $lineColor
          $g.FillRectangle($lb, [single](36 * $k), [single](($top + 35) * $k), [single][Math]::Max(2, 2 * $k), [single](10 * $k))
          $lb.Dispose()
        }
        $st = if ($i -lt $active) { 'done' } elseif ($i -eq $active) { 'cur' } else { 'todo' }
        $key = if ($st -eq 'done') { 'check' } else { $i }
        Draw-StepDisc $g $st $key (37 * $k) (($top + 20) * $k) $k
        $color = if ($i -eq $active) { Get-Rgb '#FBF8F1' } elseif ($i -lt $active) { Get-Rgb '#E6EFE9' } else { Get-Rgb '#9DC3B0' }
        Text $titles[$i - 1] 64 ($top + 10.5) 10 ($i -eq $active) $color
      }
      Draw-Pill $g (24 * $k) (442 * $k) $k
      Text ('v1.6.7.6  ' + [char]0x00B7 + '  64-bit') 36 447.5 8 $true (Get-Rgb '#D4A853')
      $edge = New-Object System.Drawing.SolidBrush (Get-Rgb '#6E5A2A')
      $g.FillRectangle($edge, [single]($W - 1), 0, 1, $H); $edge.Dispose()
      $tag = if ($k -gt 1.2) { '125' } else { '100' }
      $bmp.Save((Join-Path $PreviewDir "sidebar_preview_step${active}_$tag.png"), [System.Drawing.Imaging.ImageFormat]::Png)
      $g.Dispose(); $bmp.Dispose()
    }
  }
  Write-Output "Preview written to $PreviewDir"
}
$logo.Dispose()
Write-Output "Artwork written to $out"
