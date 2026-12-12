; ══════════════════════════════════════════════════════════════
; GMWF Installer — Premium Edition v1.6.7 (x86 / 32-bit)
; ──────────────────────────────────────────────────────────────
; Features:
;   • Premium dark-themed modern UI with GMWF emerald/gold branding
;   • License & Terms of Use agreement page
;   • "Start at Windows startup" checked by default
;   • Safe upgrades: kills running instance, cleans Hive locks
;   • Preserves all local data, sync queues, Python environments
;   • VC++ Runtime & GMWF certificate auto-provisioning
;   • Task Scheduler integration for server mode
;   • Professional finish page with launch option
; ══════════════════════════════════════════════════════════════

#define MyAppVersion "1.6.7.6"
#define MyAppIdRaw "B7E4D2A1-5C38-4F6E-9A10-2D8F6C3B9E47"
#define MyArchLabel "32-bit"

[Setup]
AppId={{{#MyAppIdRaw}}
AppName=GMWF
AppVersion={#MyAppVersion}
AppVerName=GMWF Management System v{#MyAppVersion} (32-bit)
AppPublisher=GMWF
AppPublisherURL=https://gmwf.pk/
AppSupportURL=https://gmwf.pk/
AppUpdatesURL=https://gmwf.pk/
AppComments=Developed by Ans for GMWF
AppCopyright=Copyright (C) 2026 GMWF. Developed by Ans.

ArchitecturesAllowed=x86

; Install to Program Files (x86)
DefaultDirName={pf}\GMWF
DefaultGroupName=GMWF

; Output
OutputDir=installer
OutputBaseFilename=GMWF-v{#MyAppVersion}-x86
SetupIconFile=Installer\gmwf.ico

; Compression
Compression=lzma2/ultra64
SolidCompression=yes

; Privileges
PrivilegesRequired=admin

; ── Premium Modern UI ────────────────────────────────────────
; Inno Setup 7: Windows 11 look, follows light / dark mode, title bar styled too.
WizardStyle=modern dynamic windows11 includetitlebar
; GMWF stone backgrounds (gmwf_ui tokens) instead of plain grey.
WizardBackColor=#FBF8F1
WizardBackColorDynamicDark=#111814
WizardSizePercent=150,135

WizardImageStretch=no
WizardImageFile=Installer\gmwf_wizard_large.bmp
WizardSmallImageFile=Installer\gmwf_wizard_small.bmp
DisableDirPage=no
DisableProgramGroupPage=yes
DisableFinishedPage=yes
SetupLogging=yes
UsePreviousTasks=no

; License Agreement
LicenseFile=Installer\LICENSE_EULA.txt

; Uninstall display
UninstallDisplayIcon={app}\gmwf.exe
UninstallDisplayName=GMWF Management System (32-bit)

; ── Upgrade behavior ────────────────────────────────────────
CloseApplications=force
CloseApplicationsFilter=*.exe,*.lock,*.hive
RestartApplications=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Messages]
SetupWindowTitle=GMWF Management System — Setup Wizard (32-bit)
WelcomeLabel1=Welcome to GMWF
WelcomeLabel2=This setup wizard will guide you through the installation of GMWF Management System v{#MyAppVersion} (32-bit) on your computer.%n%nGMWF is a comprehensive welfare management platform for dispensaries, donations, attendance, madrassa, and branch operations.%n%nClick Next to continue, or Cancel to exit.
ReadyLabel1=Ready to Install
ReadyLabel2a=The installer is ready to begin. Review your settings below, then click Install to proceed.
FinishedHeadingLabel=Installation Complete
FinishedLabelNoIcons=GMWF Management System has been successfully installed on your computer.%n%nYour local data, records, and configurations have been fully preserved.
FinishedLabel=GMWF Management System has been successfully installed on your computer.%n%nYour local data, records, and configurations have been fully preserved.%n%nClick Finish to close this wizard.

[Files]
; ── Wizard files (dontcopy): MUST stay first in [Files] ─────────
; Solid compression: to pull out one file, Setup first unpacks every
; file listed before it. Listed after the app (~300 MB) they made the
; wizard wait for the whole app to unpack before it could appear.
Source: "Installer\LICENSE_EULA.txt"; DestDir: "{tmp}"; Flags: dontcopy
Source: "Installer\gmwf_logo_60.bmp";  DestDir: "{tmp}"; Flags: dontcopy
Source: "Installer\gmwf_logo_75.bmp";  DestDir: "{tmp}"; Flags: dontcopy
Source: "Installer\gmwf_logo_90.bmp";  DestDir: "{tmp}"; Flags: dontcopy
Source: "Installer\gmwf_logo_105.bmp"; DestDir: "{tmp}"; Flags: dontcopy
Source: "Installer\gmwf_logo_120.bmp"; DestDir: "{tmp}"; Flags: dontcopy
; Sidebar artwork: gradient, logo, step icons, lattice; one set per window scale
; (drawn by tool\installer_art.ps1 into Installer\wizard_art).
Source: "Installer\wizard_art\*.png"; DestDir: "{tmp}"; Flags: dontcopy

; ── Main Flutter Release Build ───────────────────────────────
Source: "build\windows\x64\runner\Release\*"; \
    DestDir: "{app}"; \
    Flags: recursesubdirs createallsubdirs ignoreversion

; ── Standalone Python Runtime (x86 / 32-bit) ──────────────────
; Bundled with pyzk & firebase-admin pre-installed (Zero setup / 100% offline)
; Overwrites and repairs missing/corrupted runtime DLLs (python312.dll, python3.dll, vcruntime140.dll)
Source: "Installer\python-3.12.10-embed-win32\*"; \
    DestDir: "{app}\python"; \
    Flags: recursesubdirs createallsubdirs ignoreversion

; ── Background Sync Scripts & Configs ────────────────────────
Source: "scripts\*"; \
    DestDir: "{app}\scripts"; \
    Excludes: "pending_punches.json,synced_keys.json,config.json,*.tmp,__pycache__,serviceAccountKey*.json"; \
    Flags: recursesubdirs createallsubdirs ignoreversion

; ── GMWF Digital Certificate ─────────────────────────────────
Source: "Installer\gmwf_trusted.cer"; \
    DestDir: "{tmp}"; \
    Flags: deleteafterinstall

; ── VC++ Redistributable ─────────────────────────────────────
Source: "Installer\vc_redist.x64.exe"; \
    DestDir: "{tmp}"; \
    Flags: deleteafterinstall

; ── App icon ─────────────────────────────────────────────────
Source: "Installer\gmwf.ico"; \
    DestDir: "{app}"; \
    Flags: ignoreversion

[Icons]
Name: "{group}\GMWF";          Filename: "{app}\gmwf.exe"; WorkingDir: "{app}"; IconFilename: "{app}\gmwf.ico"
Name: "{commondesktop}\GMWF";  Filename: "{app}\gmwf.exe"; WorkingDir: "{app}"; IconFilename: "{app}\gmwf.ico"; Tasks: desktopicon
Name: "{commonstartup}\GMWF";  Filename: "{app}\gmwf.exe"; WorkingDir: "{app}"; IconFilename: "{app}\gmwf.ico"; Tasks: startupicon
Name: "{userstartup}\GMWF";    Filename: "{app}\gmwf.exe"; WorkingDir: "{app}"; IconFilename: "{app}\gmwf.ico"; Tasks: startupicon

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Shortcuts:"
Name: "startupicon"; Description: "Launch GMWF automatically when Windows starts"; GroupDescription: "Startup:"; Flags: checkablealone
Name: "runasadmin"; Description: "Always run GMWF as administrator (Required for Biometrics & Local Server)"; GroupDescription: "Privileges:"; Flags: checkablealone

[Registry]
; Configure Windows AppCompatFlags so GMWF always launches with administrator privileges
Root: HKLM; Subkey: "SOFTWARE\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers"; ValueType: string; ValueName: "{app}\gmwf.exe"; ValueData: "~ RUNASADMIN"; Tasks: runasadmin; Flags: uninsdeletevalue
Root: HKCU; Subkey: "SOFTWARE\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers"; ValueType: string; ValueName: "{app}\gmwf.exe"; ValueData: "~ RUNASADMIN"; Tasks: runasadmin; Flags: uninsdeletevalue

; Register GMWF to run at Windows startup via Registry Run keys (redundant with Task Scheduler + Startup folder)
Root: HKLM; Subkey: "SOFTWARE\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "GMWF"; ValueData: """{app}\gmwf.exe"""; Tasks: startupicon; Flags: uninsdeletevalue
Root: HKCU; Subkey: "SOFTWARE\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "GMWF"; ValueData: """{app}\gmwf.exe"""; Tasks: startupicon; Flags: uninsdeletevalue

[Run]
Filename: "{cmd}"; \
    Parameters: "/c certutil -addstore -f ""Root"" ""{tmp}\gmwf_trusted.cer"" & certutil -addstore -f ""TrustedPublisher"" ""{tmp}\gmwf_trusted.cer"""; \
    StatusMsg: "Registering GMWF security certificate..."; \
    Flags: runhidden waituntilterminated

Filename: "{tmp}\vc_redist.x64.exe"; \
    Parameters: "/install /quiet /norestart"; \
    StatusMsg: "Installing Microsoft Visual C++ Runtime..."; \
    Flags: waituntilterminated

; 3. Configure robust automatic launch at Windows startup (Task Scheduler + Registry + Startup folder)
Filename: "powershell.exe"; \
  Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\scripts\setup_autostart.ps1"" -AppDir ""{app}"""; \
  Tasks: startupicon; \
  StatusMsg: "Configuring automatic launch at Windows startup..."; \
  Flags: runhidden waituntilterminated

; ── Permanent Inbound & Outbound Windows Firewall Rules ──────
Filename: "{cmd}"; \
    Parameters: "/c netsh advfirewall firewall show rule name=""GMWF Application (Inbound)"" >nul 2>&1 || netsh advfirewall firewall add rule name=""GMWF Application (Inbound)"" dir=in action=allow program=""{app}\gmwf.exe"" enable=yes profile=any"; \
    StatusMsg: "Configuring Windows Defender Firewall (Inbound: gmwf.exe)..."; \
    Flags: runhidden waituntilterminated

Filename: "{cmd}"; \
    Parameters: "/c netsh advfirewall firewall show rule name=""GMWF Application (Outbound)"" >nul 2>&1 || netsh advfirewall firewall add rule name=""GMWF Application (Outbound)"" dir=out action=allow program=""{app}\gmwf.exe"" enable=yes profile=any"; \
    StatusMsg: "Configuring Windows Defender Firewall (Outbound: gmwf.exe)..."; \
    Flags: runhidden waituntilterminated

Filename: "{cmd}"; \
    Parameters: "/c netsh advfirewall firewall show rule name=""GMWF Python Service (Inbound)"" >nul 2>&1 || netsh advfirewall firewall add rule name=""GMWF Python Service (Inbound)"" dir=in action=allow program=""{app}\python\python.exe"" enable=yes profile=any"; \
    StatusMsg: "Configuring Windows Defender Firewall (Inbound: Python Service)..."; \
    Flags: runhidden waituntilterminated

Filename: "{cmd}"; \
    Parameters: "/c netsh advfirewall firewall show rule name=""GMWF Python Service (Outbound)"" >nul 2>&1 || netsh advfirewall firewall add rule name=""GMWF Python Service (Outbound)"" dir=out action=allow program=""{app}\python\python.exe"" enable=yes profile=any"; \
    StatusMsg: "Configuring Windows Defender Firewall (Outbound: Python Service)..."; \
    Flags: runhidden waituntilterminated

; 4. Auto-launch app after install (handled reliably in [Code] via LaunchGMWFApplication with error recovery)
; Filename: "{app}\gmwf.exe"; Flags: nowait runascurrentuser skipifsilent

[UninstallRun]
Filename: "{cmd}"; \
    Parameters: "/c taskkill /f /im gmwf.exe /im python.exe /im pythonw.exe >nul 2>&1"; \
    Flags: runhidden waituntilterminated; \
    RunOnceId: "KillGMWF"

Filename: "powershell.exe"; \
    Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\scripts\remove_autostart.ps1"" -AppDir ""{app}"""; \
    Flags: runhidden waituntilterminated; \
    RunOnceId: "RemoveGMWFAutoStart"

Filename: "{cmd}"; \
    Parameters: "/c netsh advfirewall firewall delete rule name=""GMWF Application (Inbound)"" & netsh advfirewall firewall delete rule name=""GMWF Application (Outbound)"" & netsh advfirewall firewall delete rule name=""GMWF Python Service (Inbound)"" & netsh advfirewall firewall delete rule name=""GMWF Python Service (Outbound)"" & netsh advfirewall firewall delete rule name=""GMWF LAN Sync and ADMS (TCP-In)"" & netsh advfirewall firewall delete rule name=""GMWF LAN Sync and ADMS (TCP-Out)"" & netsh advfirewall firewall delete rule name=""GMWF UDP Discovery and Biometrics (UDP-In)"" & netsh advfirewall firewall delete rule name=""GMWF UDP Discovery and Biometrics (UDP-Out)"""; \
    Flags: runhidden waituntilterminated; \
    RunOnceId: "RemoveGMWFFirewallRules"

[InstallDelete]
; Firebase admin key (full database access) is no longer shipped (user, 2026-12-05);
; remove the copy older installers left on the PC. Uploads use the app itself.
Type: files; Name: "{app}\scripts\serviceAccountKey*.json"

[UninstallDelete]
Type: filesandordirs; Name: "{app}\logs"
Type: filesandordirs; Name: "{app}\*.log"
Type: filesandordirs; Name: "{app}\python"
Type: files; Name: "{commonstartup}\GMWF.lnk"
Type: files; Name: "{userstartup}\GMWF.lnk"
; Type: filesandordirs; Name: "{userappdata}\com.example\gmwf"

[Code]
#include "Installer\GMWF_DesignSystem.isi"

// ── Utility: Kill Process ───────────────────────────────────
function KillProcessByName(ExeName: String): Boolean;
var
  ResultCode: Integer;
begin
  Exec('taskkill.exe', '/f /im ' + ExeName,
       '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Result := (ResultCode = 0) or (ResultCode = 128);
end;

procedure DeleteHiveLockFiles();
var
  HiveDir: String;
  FindRec: TFindRec;
begin
  HiveDir := ExpandConstant('{userappdata}\com.example\gmwf\gmwf_hive\');
  if not DirExists(HiveDir) then
    Exit;
  if FindFirst(HiveDir + '*.lock', FindRec) then
  begin
    try
      repeat
        DeleteFile(HiveDir + FindRec.Name);
      until not FindNext(FindRec);
    finally
      FindClose(FindRec);
    end;
  end;
end;

function IsPythonInstalled(): Boolean;
var
  AppPython, AppDll: String;
begin
  AppPython := ExpandConstant('{app}\python\python.exe');
  AppDll := ExpandConstant('{app}\python\python312.dll');
  Result := FileExists(AppPython) and FileExists(AppDll);
end;

function ShouldInstallPython(): Boolean;
begin
  // Always install and repair Python runtime to prevent missing python312.dll errors
  Result := True;
end;

function IsUpgrade(): Boolean;
begin
  Result := FileExists(ExpandConstant('{app}\gmwf.exe'));
end;


function UpdateReadyMemo(Space, NewLine, MemoUserInfoInfo, MemoDirInfo, MemoTypeInfo, MemoComponentsInfo, MemoGroupInfo, MemoTasksInfo: String): String;
var
  S: String;
begin
  S := '';
  if IsUpgrade() then
    S := S + 'INSTALLATION MODE' + NewLine + Space + 'Seamless Upgrade (all local data preserved)' + NewLine + NewLine
  else
    S := S + 'INSTALLATION MODE' + NewLine + Space + 'Fresh Installation' + NewLine + NewLine;

  if IsPythonInstalled() then
    S := S + 'PYTHON RUNTIME' + NewLine + Space + 'Updating & repairing bundled Python 3.12 runtime (32-bit)' + NewLine + NewLine
  else
    S := S + 'PYTHON RUNTIME' + NewLine + Space + 'Installing bundled Python 3.12 embedded runtime (32-bit)' + NewLine + NewLine;

  S := S + MemoDirInfo + NewLine + NewLine;
  if MemoTasksInfo <> '' then
    S := S + MemoTasksInfo + NewLine + NewLine;

  S := S + 'COMPONENTS' + NewLine;
  S := S + Space + 'GMWF Management System v{#MyAppVersion} (32-bit)' + NewLine;
  S := S + Space + 'Python 3.12 Embedded Runtime (x86)' + NewLine;
  S := S + Space + 'Background Sync Scripts' + NewLine;
  S := S + Space + 'Visual C++ Runtime' + NewLine;
  S := S + Space + 'GMWF Security Certificate' + NewLine;
  Result := S;
end;



// ══════════════════════════════════════════════════════════════
// PROFESSIONAL MODERN UI — InitializeWizard
// ══════════════════════════════════════════════════════════════
procedure InitializeWizard();
begin
  SetupGMWFDesignSystemLayout();

  // Ensure All Options are Checked by Default
  WizardSelectTasks('desktopicon');
  WizardSelectTasks('startupicon');
  WizardSelectTasks('runasadmin');
end;

// ══════════════════════════════════════════════════════════════
// PAGE CHANGE — update design system layout and steps
// ══════════════════════════════════════════════════════════════
procedure CurPageChanged(CurPageID: Integer);
begin
  UpdateGMWFPage(CurPageID);
end;

// ══════════════════════════════════════════════════════════════
// PRE-INSTALL — kill running instances, release file locks, clean locks
// ══════════════════════════════════════════════════════════════
procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssInstall then
  begin
    // Terminate application and background python daemons so python312.dll is not locked
    KillProcessByName('gmwf.exe');
    KillProcessByName('python.exe');
    KillProcessByName('pythonw.exe');
    Sleep(1000);
    DeleteHiveLockFiles();
  end;

  if CurStep = ssPostInstall then
  begin
    GMarkInstallSucceeded();
  end;
end;

procedure DeinitializeSetup();
begin
  GHandleDeinitializeSetup();
end;

// ══════════════════════════════════════════════════════════════
// UNINSTALL CLEANUP
// ══════════════════════════════════════════════════════════════
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
  begin
    KillProcessByName('gmwf.exe');
    KillProcessByName('python.exe');
    KillProcessByName('pythonw.exe');
    Sleep(800);
  end;

  if CurUninstallStep = usPostUninstall then
  begin
    if (not UninstallSilent) and
       (MsgBox('Also delete GMWF local data (records, sync queues, credentials)?' + #13#10 +
               'Choose No to keep your data for a future reinstall.',
               mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES) then
      DelTree(ExpandConstant('{userappdata}\com.example\gmwf'), True, True, True);
  end;
end;
