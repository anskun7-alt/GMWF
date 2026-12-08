# Sets up windows\tesseract (the card text reader built into every Windows
# build; see windows\CMakeLists.txt and lib\services\card_photo_reader.dart).
# The folder is not in git (137 MB). Run once on a build PC:
#
#   1. Install Tesseract 5.4.0 (UB Mannheim Windows build, from
#      https://github.com/UB-Mannheim/tesseract/releases, file
#      tesseract-ocr-w64-setup-5.4.0.20240606.exe, 50,175,248 bytes).
#   2. powershell -ExecutionPolicy Bypass -File tool\setup_tesseract.ps1
#
# Copies only the reader (no training tools, no text-drawing libraries) and
# downloads the Urdu data (tessdata_best urd.traineddata, 7,994,323 bytes).

$ErrorActionPreference = 'Stop'
$src = Join-Path $env:ProgramFiles 'Tesseract-OCR'
$dst = Join-Path $PSScriptRoot '..\windows\tesseract'
if (-not (Test-Path "$src\tesseract.exe")) { throw "Tesseract is not installed in $src (step 1)." }

New-Item -ItemType Directory -Force "$dst\tessdata", "$dst\doc" | Out-Null
Copy-Item "$src\tesseract.exe" $dst -Force
$dlls = 'libarchive-13','libb2-1','libbz2-1','libcrypto-3-x64','libdeflate','libexpat-1','libgcc_s_seh-1','libgif-7',
  'libiconv-2','libjbig-0','libjpeg-8','libleptonica-6','libLerc','liblz4','liblzma-5','libopenjp2-7','libpng16-16',
  'libsharpyuv-0','libstdc++-6','libtesseract-5','libtiff-6','libwebp-7','libwebpmux-3','libwinpthread-1','libzstd','zlib1'
foreach ($d in $dlls) { Copy-Item "$src\$d.dll" $dst -Force }
Copy-Item "$src\tessdata\eng.traineddata", "$src\tessdata\osd.traineddata" "$dst\tessdata" -Force
Copy-Item "$src\doc\*" "$dst\doc" -Force

$urd = "$dst\tessdata\urd.traineddata"
if (-not (Test-Path $urd) -or (Get-Item $urd).Length -ne 7994323) {
  curl.exe -L --retry 10 --retry-all-errors -C - -s -S -o $urd 'https://github.com/tesseract-ocr/tessdata_best/raw/main/urd.traineddata'
}
if ((Get-Item $urd).Length -ne 7994323) { throw 'urd.traineddata is incomplete; run the script again.' }

& "$dst\tesseract.exe" --list-langs --tessdata-dir "$dst\tessdata"
Write-Output "Done: $dst"
