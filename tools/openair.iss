; Inno Setup script for the Windows installer.
;   flutter build windows --release
;   iscc /DVersion=0.1.0 tools\openair.iss   ->  build\dist\OpenAir-Setup.exe
#ifndef Version
  #define Version "0.1.0"
#endif
#define Bundle "..\build\windows\x64\runner\Release"

[Setup]
AppId={{6F1C2A4E-9B3D-4E57-A0C8-0A7E5D31B2F4}
AppName=OpenAir
AppVersion={#Version}
AppPublisher=OpenAir
DefaultDirName={autopf}\OpenAir
DefaultGroupName=OpenAir
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\build\dist
OutputBaseFilename=OpenAir-Setup
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\OpenAir.exe
LicenseFile=..\LICENSE
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=force

[Files]
Source: "{#Bundle}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\OpenAir"; Filename: "{app}\OpenAir.exe"
Name: "{autodesktop}\OpenAir"; Filename: "{app}\OpenAir.exe"; Tasks: desktopicon

[Tasks]
Name: desktopicon; Description: "Create a desktop shortcut"; Flags: unchecked

[Registry]
; OpenAir adds itself to Run when "Open at login" is on; take that out on uninstall.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "OpenAir"; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "app.openair"; Flags: uninsdeletevalue

[Run]
Filename: "{app}\OpenAir.exe"; Description: "Open OpenAir"; Flags: nowait postinstall skipifsilent
