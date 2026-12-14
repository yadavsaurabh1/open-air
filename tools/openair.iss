;    OpenAir
;    Copyright (C) 2026 Saurabh Kumar Yadav
;
;    This program is free software: you can redistribute it and/or modify
;    it under the terms of the GNU General Public License as published by
;    the Free Software Foundation, either version 3 of the License, or
;    (at your option) any later version.
;
;    This program is distributed in the hope that it will be useful,
;    but WITHOUT ANY WARRANTY; without even the implied warranty of
;    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;    GNU General Public License for more details.
;
;    You should have received a copy of the GNU General Public License
;    along with this program.  If not, see <https://www.gnu.org/licenses/>.

; Inno Setup script for the Windows installer.
;   flutter build windows --release
;   iscc /DVersion=1.0.0 tools\openair.iss   ->  build\dist\OpenAir-Setup.exe
#ifndef Version
  #define Version "1.0.0"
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
Source: "{#Bundle}\*"; Excludes: "WinDivert64.sys,WinDivert.dll"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
; the WinDivert driver stays loaded after openair-divert exits, which locks its file: compare
; versions, so an update only touches it when WinDivert itself changes
Source: "{#Bundle}\bin\WinDivert64.sys"; DestDir: "{app}\bin"
Source: "{#Bundle}\bin\WinDivert.dll"; DestDir: "{app}\bin"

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
; an update from inside the app runs this silently with /relaunch=1 (window) or 2 (tray)
Filename: "{app}\OpenAir.exe"; Parameters: "{code:RelaunchArgs}"; Flags: nowait runasoriginaluser; Check: Relaunch

[Code]
function Relaunch: Boolean;
begin
  Result := ExpandConstant('{param:relaunch|0}') <> '0';
end;

function RelaunchArgs(Param: String): String;
begin
  if ExpandConstant('{param:relaunch|0}') = '2' then Result := '--background' else Result := '';
end;

// The engine runs with administrator rights, so this installer can't replace its files while it
// runs. Ask it to quit (which also puts the proxy and DNS back), and only if it won't, ask for
// administrator rights to end it.
function EngineRunning(): Boolean;
var
  Locator, Wmi, Found: Variant;
begin
  Result := False;
  try
    Locator := CreateOleObject('WbemScripting.SWbemLocator');
    Wmi := Locator.ConnectServer('.', 'root\CIMV2');
    Found := Wmi.ExecQuery('SELECT ProcessId FROM Win32_Process WHERE Name = ''openair-engine.exe'' OR Name = ''openair-divert.exe''');
    Result := Found.Count > 0;
  except
  end;
end;

function WaitForEngine(Seconds: Integer): Boolean;
var
  I: Integer;
begin
  for I := 1 to Seconds * 2 do
  begin
    if not EngineRunning() then
    begin
      Result := True;
      exit;
    end;
    Sleep(500);
  end;
  Result := not EngineRunning();
end;

procedure StopOpenAir();
var
  Code: Integer;
  Token: AnsiString;
  Http: Variant;
begin
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/f /im OpenAir.exe', '', SW_HIDE, ewWaitUntilTerminated, Code);
  if not EngineRunning() then exit;
  if LoadStringFromFile(ExpandConstant('{userappdata}\OpenAir\OpenAir\engine\token'), Token) then
  try
    Http := CreateOleObject('WinHttp.WinHttpRequest.5.1');
    Http.Open('POST', 'http://127.0.0.1:47853/quit', False);
    Http.SetRequestHeader('x-openair-token', Trim(String(Token)));
    Http.Send('');
  except
  end;
  if WaitForEngine(15) then exit;
  ShellExec('runas', ExpandConstant('{sys}\taskkill.exe'), '/f /im openair-engine.exe /im openair-divert.exe /im xray.exe /im usque.exe /im ciadpi.exe', '', SW_HIDE, ewWaitUntilTerminated, Code);
  WaitForEngine(5);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  StopOpenAir();
  if EngineRunning() then
    Result := 'OpenAir is still running. Quit it from its tray icon, then run Setup again.'
  else
    Result := '';
end;

function InitializeUninstall(): Boolean;
begin
  StopOpenAir();
  Result := True;
end;
