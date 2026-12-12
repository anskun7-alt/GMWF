; ══════════════════════════════════════════════════════════════
; GMWF setup wizard: LOOK PREVIEW ONLY
; ──────────────────────────────────────────────────────────────
; A tiny Setup that shows every wizard page with the real design
; (Installer\GMWF_DesignSystem.isi + Installer\wizard_art) and installs
; NOTHING: no program files, no shortcuts, no registry, no uninstaller,
; no administrator rights. Use it to check a design change in seconds
; instead of building the 200 MB installer.
;
;   "C:\Program Files\Inno Setup 7\ISCC.exe" tool\installer_preview.iss
;   build\installer_preview\GMWF-setup-preview.exe
;
; Clicking Install only makes an empty folder in your temp folder.
; ══════════════════════════════════════════════════════════════

#ifndef MyAppVersion
  #define MyAppVersion "1.6.7.6"
#endif
; Not the real app's id: the preview never reads or touches the real install.
#define MyAppIdRaw "0F0E0D0C-1111-4222-8333-0A0B0C0D0E0F"
#define MyArchLabel "64-bit"

[Setup]
AppId={{{#MyAppIdRaw}}
AppName=GMWF
AppVersion={#MyAppVersion}
AppVerName=GMWF Management System v{#MyAppVersion} (look preview)
AppPublisher=GMWF
DefaultDirName={tmp}\GMWF-setup-preview
DisableDirPage=no
DisableProgramGroupPage=yes
DisableFinishedPage=no
Uninstallable=no
CreateUninstallRegKey=no
PrivilegesRequired=lowest
OutputDir=..\build\installer_preview
OutputBaseFilename=GMWF-setup-preview
SetupIconFile=..\Installer\gmwf.ico
Compression=lzma2/fast
SolidCompression=yes

; Same look settings as GMWFSetup.iss.
WizardStyle=modern dynamic windows11 includetitlebar
WizardBackColor=#FBF8F1
WizardBackColorDynamicDark=#111814
WizardSizePercent=150,135
WizardImageStretch=no
WizardImageFile=..\Installer\gmwf_wizard_large.bmp
WizardSmallImageFile=..\Installer\gmwf_wizard_small.bmp
LicenseFile=..\Installer\LICENSE_EULA.txt
UsePreviousTasks=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Messages]
SetupWindowTitle=GMWF Management System — Setup Wizard (look preview)

[Files]
Source: "..\Installer\gmwf_logo_75.bmp"; DestDir: "{tmp}"; Flags: dontcopy
Source: "..\Installer\wizard_art\*.png"; DestDir: "{tmp}"; Flags: dontcopy

[Tasks]
; Shown so the Options page appears; they do nothing here.
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Shortcuts:"
Name: "startupicon"; Description: "Launch GMWF automatically when Windows starts"; GroupDescription: "Startup:"; Flags: checkablealone
Name: "runasadmin"; Description: "Always run GMWF as administrator (Required for Biometrics & Local Server)"; GroupDescription: "Privileges:"; Flags: checkablealone

[Code]
#include "..\Installer\GMWF_DesignSystem.isi"

procedure InitializeWizard();
begin
  SetupGMWFDesignSystemLayout();
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  UpdateGMWFPage(CurPageID);
end;

// Walk the install stages so the Installing page shows them (nothing is installed).
procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssInstall then GSetInstallStage(2);
  if CurStep = ssPostInstall then GSetInstallStage(5);
end;
