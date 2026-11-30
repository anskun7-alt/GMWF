# scripts/remove_autostart.ps1
# Cleans up GMWF Windows startup entries on uninstallation.

param(
    [string]$AppDir = "C:\Program Files\GMWF"
)

$ErrorActionPreference = "SilentlyContinue"

try {
    # 1. Remove Scheduled Tasks
    & schtasks.exe /Delete /TN "GMWF" /F 2>$null
    & schtasks.exe /Delete /TN "GMWF Server" /F 2>$null

    # 2. Remove Registry Run Keys
    Remove-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run" -Name "GMWF" -ErrorAction SilentlyContinue
    Remove-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run" -Name "GMWF" -ErrorAction SilentlyContinue

    # 3. Remove Startup Folder Shortcuts
    $startupFolders = @(
        [System.Environment]::GetFolderPath('CommonStartup'),
        [System.Environment]::GetFolderPath('Startup')
    )
    foreach ($folder in $startupFolders) {
        if (-not [string]::IsNullOrWhiteSpace($folder) -and (Test-Path $folder)) {
            $lnk = Join-Path $folder "GMWF.lnk"
            if (Test-Path $lnk) {
                Remove-Item -Path $lnk -Force -ErrorAction SilentlyContinue
            }
        }
    }
} catch {}
exit 0
