; NetEye Inno Setup script
; Compile: "C:\Program Files\Inno Setup 7\ISCC.exe" NetEye.iss

; Version is stamped by CI from the pushed tag (/DNetEyeVersion=vX.Y.Z);
; falls back to a local default when compiled by hand.
#ifndef NetEyeVersion
  #define NetEyeVersion "1.0.0"
#endif
#define MyAppName "NetEye"
#define MyAppVersion StringChange(NetEyeVersion, "v", "")
#define MyAppPublisher "NetEye"
#define MyAppURL "https://github.com/neteye"
#define MyAppExeName "NetEye.exe"

[Setup]
AppId={{A1B2C3D4-E5F6-7890-ABCD-1234567890AB}}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}
AppUpdatesURL={#MyAppURL}
; Per-user install (no elevation): all runtime data (config, DB, state,
; extracted fonts/icons) lives under %LOCALAPPDATA%\NetEye, so nothing is
; written to the install folder and the app never needs admin to run.
DefaultDirName={localappdata}\Programs\{#MyAppName}
DefaultGroupName={#MyAppName}
AllowNoIcons=yes
LicenseFile=LICENSE
OutputDir=installer
OutputBaseFilename=NetEye-Setup-{#MyAppVersion}
SetupIconFile=NetEye.ico
Compression=lzma
SolidCompression=yes
PrivilegesRequired=lowest
Uninstallable=yes
ChangesEnvironment=no
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
; The install folder holds ONLY binaries. Everything else the app needs is
; self-contained: the app icon is a Win32 resource inside NetEye.exe, and the
; Lato fonts + setting-gear icons are embedded in the exe and extracted to
; %LOCALAPPDATA%\NetEye\assets on first run. NetEye.db / NetEye_config.json /
; NetEye_state.json / NetEye_window.pos are likewise created under
; %LOCALAPPDATA%\NetEye at runtime - never shipped, never in this folder.
Source: "NetEye.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "sqlite3_64.dll"; DestDir: "{app}"; Flags: ignoreversion
; OpenSSL 3 (64-bit) - loaded at runtime by the HTTPS speed test
; (libssl-3-x64.dll / libcrypto-3-x64.dll, OpenSSL 3.5.9). Without these
; the speed test fails on a clean install; monitoring/dashboard still work.
; OpenSSL 1.1.1 reached end-of-life on 2023-09-11 and no longer gets fixes.
Source: "libssl-3-x64.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "libcrypto-3-x64.dll"; DestDir: "{app}"; Flags: ignoreversion

[InstallDelete]
; Remove the end-of-life OpenSSL 1.1 pair left by an older install/upgrade.
Type: files; Name: "{app}\libssl-1_1-x64.dll"
Type: files; Name: "{app}\libcrypto-1_1-x64.dll"

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{group}\{cm:UninstallProgram,{#MyAppName}}"; Filename: "{uninstallexe}"
Name: "{userdesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "Launch NetEye"; Flags: nowait postinstall skipifsilent

[Code]
function InitializeSetup(): Boolean;
begin
  Result := True;
end;
