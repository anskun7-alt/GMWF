# Build script for the GMWF web app on erp.gmwf.pk (site root).
# The old public_html/new/ folder is retired (user, 2026-12-09).
Write-Host "Building GMWF web app for erp.gmwf.pk (root)..." -ForegroundColor Cyan
flutter build web --release --base-href "/"
if ($LASTEXITCODE -eq 0) {
    Copy-Item web/.htaccess build/web/.htaccess -Force
    Write-Host "Build complete! Upload the contents of build/web/ to the erp.gmwf.pk site root on Hostinger" -ForegroundColor Green
} else {
    Write-Host "Build failed with exit code $LASTEXITCODE" -ForegroundColor Red
}