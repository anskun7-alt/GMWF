# scripts/setup_autostart.ps1
# Configures GMWF to automatically open at Windows startup on any user logon.
# Uses Windows Task Scheduler with HighestAvailable privileges to bypass UAC prompts
# and Windows Explorer elevation blocks (RUNASADMIN), plus Registry and Startup folder redundancy.

param(
    [string]$AppDir = "C:\Program Files\GMWF"
)

$ErrorActionPreference = "SilentlyContinue"

try {
    $exePath = Join-Path $AppDir "gmwf.exe"
    if (-not (Test-Path $exePath)) {
        Write-Warning "[GMWF AutoStart] Target binary not found at $exePath"
        exit 0
    }

    # 1. Clean up legacy or broken task entries
    & schtasks.exe /Delete /TN "GMWF Server" /F 2>$null
    & schtasks.exe /Delete /TN "GMWF" /F 2>$null

    # 2. Register modern Scheduled Task:
    #    - Trigger: AtLogOn (for any user)
    #    - WorkingDirectory: AppDir (ensures all DLLs, data/app.so, and Python scripts resolve)
    #    - RunLevel: HighestAvailable (elevated without UAC prompt)
    #    - Power Settings: Allow on battery & don't stop on battery (vital for laptops / UPS)
    $registered = $false
    try {
        $action = New-ScheduledTaskAction -Execute $exePath -WorkingDirectory $AppDir
        $trigger = New-ScheduledTaskTrigger -AtLogOn
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Days 0) -Priority 4
        $principal = New-ScheduledTaskPrincipal -GroupId "BUILTIN\Users" -RunLevel Highest
        Register-ScheduledTask -TaskName "GMWF" -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
        $registered = $true
        Write-Host "[GMWF AutoStart] Registered scheduled task GMWF via CIM/PowerShell."
    } catch {
        Write-Warning "[GMWF AutoStart] PowerShell cmdlet failed, attempting UTF-16 XML fallback: $_"
    }

    if (-not $registered) {
        # Fallback: Register task via UTF-16 XML with schtasks.exe
        $xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>Automatically launches GMWF Management System at Windows startup</Description>
    <URI>\GMWF</URI>
  </RegistrationInfo>
  <Triggers>
    <LogonTrigger>
      <Enabled>true</Enabled>
    </LogonTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <GroupId>BUILTIN\Users</GroupId>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>true</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <IdleSettings>
      <StopOnIdleEnd>false</StopOnIdleEnd>
      <RestartOnIdle>false</RestartOnIdle>
    </IdleSettings>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>false</Hidden>
    <RunOnlyIfIdle>false</RunOnlyIfIdle>
    <WakeToRun>false</WakeToRun>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
    <Priority>4</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>$exePath</Command>
      <WorkingDirectory>$AppDir</WorkingDirectory>
    </Exec>
  </Actions>
</Task>
"@
        $tmpXml = Join-Path $env:TEMP "gmwf_autostart_$PID.xml"
        [System.IO.File]::WriteAllText($tmpXml, $xml, [System.Text.Encoding]::Unicode)
        & schtasks.exe /Create /TN "GMWF" /XML $tmpXml /F 2>$null
        Remove-Item $tmpXml -Force -ErrorAction SilentlyContinue
    }

    # 3. Registry Run Key (Redundancy fallback)
    try {
        Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run" -Name "GMWF" -Value "`"$exePath`"" -Force -ErrorAction SilentlyContinue
        Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run" -Name "GMWF" -Value "`"$exePath`"" -Force -ErrorAction SilentlyContinue
    } catch {}

    # 4. Startup Folder Shortcut (Redundancy fallback)
    try {
        $wsh = New-Object -ComObject WScript.Shell
        $startupFolders = @(
            [System.Environment]::GetFolderPath('CommonStartup'),
            [System.Environment]::GetFolderPath('Startup')
        )
        foreach ($folder in $startupFolders) {
            if (-not [string]::IsNullOrWhiteSpace($folder) -and (Test-Path $folder)) {
                $lnkPath = Join-Path $folder "GMWF.lnk"
                $shortcut = $wsh.CreateShortcut($lnkPath)
                $shortcut.TargetPath = $exePath
                $shortcut.WorkingDirectory = $AppDir
                $icoPath = Join-Path $AppDir "gmwf.ico"
                if (Test-Path $icoPath) {
                    $shortcut.IconLocation = $icoPath
                }
                $shortcut.Save()
            }
        }
    } catch {}

    Write-Host "[GMWF AutoStart] Startup configuration completed successfully."
} catch {
    Write-Warning "[GMWF AutoStart] Error configuring autostart: $_"
}
exit 0
