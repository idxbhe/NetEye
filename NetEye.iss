; NetEye Inno Setup script
; Compile: "C:\Program Files\Inno Setup 7\ISCC.exe" NetEye.iss

#define MyAppName "NetEye"
#define MyAppVersion "1.0.0"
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
DefaultDirName={pf}\{#MyAppName}
DefaultGroupName={#MyAppName}
AllowNoIcons=yes
LicenseFile=
OutputDir=installer
OutputBaseFilename=NetEye-Setup-{#MyAppVersion}
SetupIconFile=NetEye.ico
Compression=lzma
SolidCompression=yes
; NetEye writes its runtime data (NetEye.db, NetEye_config.json,
; NetEye_state.json, NetEye_window.pos) into its own folder. With the default
; install dir under Program Files that requires admin rights, so this install
; asks for elevation. (Running the exe from a user-writable folder - e.g. the
; Desktop - stays portable and needs no elevation.)
PrivilegesRequired=admin
Uninstallable=yes
ChangesEnvironment=no
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked
Name: "quicklaunchicon"; Description: "{cm:CreateQuickLaunchIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked; OnlyBelowVersion: 6.1

[Files]
; NetEye.exe is the GUI (built by build.bat). Only files the app actually
; loads at runtime are packaged: its own SQLite DLL + TLS deps live in the
; exe/DLL, the tray/titlebar/settings icons, and the embedded Lato fonts.
; The icon doubles as the tray icon and is loaded from the install folder.
; (nettime.png / gear.jpg / gear.png / download.png / gui_preview.png /
; _s_settings2.png are dev-time source images and screenshots the app never
; loads at runtime, so they are not installed.)
Source: "NetEye.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "sqlite3_64.dll"; DestDir: "{app}"; Flags: ignoreversion
; OpenSSL 1.1 (64-bit) - loaded at runtime by the HTTPS speed test
; (libssl-1_1-x64.dll / libcrypto-1_1-x64.dll, OpenSSL 1.1.1w). Without these
; the speed test fails on a clean install; monitoring/dashboard still work.
Source: "libssl-1_1-x64.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "libcrypto-1_1-x64.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "NetEye.ico"; DestDir: "{app}"; Flags: ignoreversion
Source: "start_gui.bat"; DestDir: "{app}"; Flags: ignoreversion
Source: "setting_normal.png"; DestDir: "{app}"; Flags: ignoreversion
Source: "setting_hover.png"; DestDir: "{app}"; Flags: ignoreversion
Source: "setting_disable.png"; DestDir: "{app}"; Flags: ignoreversion
Source: "Lato-Regular.ttf"; DestDir: "{app}"; Flags: ignoreversion
Source: "Lato-Bold.ttf"; DestDir: "{app}"; Flags: ignoreversion

; NetEye.db / NetEye_config.json / NetEye_state.json / NetEye_window.pos are
; created at first run inside {app} - never ship a user's DB/config/state.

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
