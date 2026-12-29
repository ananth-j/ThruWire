; ThruWire Windows Installer Script (Inno Setup 7)
;
; Build the Flutter Windows release first:
;   flutter build windows --release
;
; Then compile this installer:
;   "%LOCALAPPDATA%\Programs\Inno Setup 7\ISCC.exe" windows\installer\thruwire.iss
;
; Override version or build directory from the command line if needed:
;   ISCC.exe /DAppVersion=1.2.3 windows\installer\thruwire.iss

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif

#ifndef BuildDir
  #define BuildDir "..\..\build\windows\x64\runner\Release"
#endif

#define MyAppName "ThruWire"
#define MyAppPublisher "ThruWire"
#define MyAppURL "https://github.com/ananth-j/ThruWire"
#define MyAppExeName "ThruWire.exe"

[Setup]
; Unique application identifier (keep unchanged across releases for clean upgrades)
AppId={{786BAFE1-84FF-4E30-B036-CA36E05021C7}
AppName={#MyAppName}
AppVersion={#AppVersion}
AppVerName={#MyAppName} {#AppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}/issues
AppUpdatesURL={#MyAppURL}/releases
AppCopyright=Copyright (C) 2026 ANANTHARAJ SEKAR and ThruWire Contributors

; Inno Setup 7: build a native 64-bit installer executable.
; x64compatible allows x64 Windows 10/11 AND Windows 11 on ARM (via emulation).
SetupArchitecture=x64
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0

; Allow non-admin per-user install by default; users can also choose All Users.
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
DefaultDirName={autopf}\{#MyAppName}
DisableProgramGroupPage=yes

; Appearance & metadata
WizardStyle=modern dynamic
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
UninstallDisplayName={#MyAppName}
LicenseFile=..\..\LICENSE

; Version info embedded in the Setup .exe
VersionInfoVersion={#AppVersion}.0
VersionInfoProductName={#MyAppName}
VersionInfoProductVersion={#AppVersion}
VersionInfoCompany={#MyAppPublisher}
VersionInfoDescription={#MyAppName} Windows Setup

; Output (stored under build/, which is gitignored)
OutputDir=..\..\build\windows\installer
OutputBaseFilename={#MyAppName}-Setup-{#AppVersion}-x64

; Compression
Compression=lzma2/ultra64
SolidCompression=yes

; Upgrade handling
CloseApplications=yes
RestartApplications=no

; Uncomment to sign the installer executable with SignTool configured in Inno Setup:
; SignTool=signtool sign /fd sha256 /tr http://timestamp.digicert.com /td sha256 $f
; SignedUninstaller=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#BuildDir}\{#MyAppExeName}"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#BuildDir}\*"; DestDir: "{app}"; Excludes: "{#MyAppExeName}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent
