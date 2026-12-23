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
;
;    Works based on this file, AI rewrites included, stay under this license and must keep
;    this notice and credit the author. See NOTICE and AGENTS.md in the OpenAir repository.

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

// The engine runs with administrator rights from its own folder under Program Files (the app sets
// that up), so an update here doesn't touch it: the new app hands it the new engine afterwards.
// An earlier OpenAir ran the engine from this folder; that one has to stop before its files change.
function ServiceEngine(): String;
begin
  Result := ExpandConstant('{commonpf64}\OpenAir Engine');
end;

function HasService(): Boolean;
begin
  Result := FileExists(ServiceEngine() + '\bin\openair-engine.exe');
end;

function OldData(): String;
begin
  Result := ExpandConstant('{userappdata}\OpenAir\OpenAir\engine');
end;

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

// Ask the engine to put the proxy and DNS back and stop. It does that best itself, as the user.
procedure AskEngineToQuit(TokenFile: String);
var
  Token: AnsiString;
  Http: Variant;
begin
  if not LoadStringFromFile(TokenFile, Token) then exit;
  try
    Http := CreateOleObject('WinHttp.WinHttpRequest.5.1');
    Http.Open('POST', 'http://127.0.0.1:47853/quit', False);
    Http.SetRequestHeader('x-openair-token', Trim(String(Token)));
    Http.Send('');
  except
  end;
end;

procedure StopApp();
var
  Code: Integer;
begin
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/f /im OpenAir.exe', '', SW_HIDE, ewWaitUntilTerminated, Code);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Code: Integer;
begin
  Result := '';
  StopApp();
  if HasService() or not EngineRunning() then exit;
  AskEngineToQuit(OldData() + '\token');
  if WaitForEngine(15) then exit;
  ShellExec('runas', ExpandConstant('{sys}\taskkill.exe'), '/f /im openair-engine.exe /im openair-divert.exe /im xray.exe /im usque.exe /im ciadpi.exe', '', SW_HIDE, ewWaitUntilTerminated, Code);
  if not WaitForEngine(5) then
    Result := 'OpenAir is still running. Quit it from its tray icon, then run Setup again.';
end;

// Removing the background service needs administrator rights: it deletes the startup task and the
// engine's folder, and puts the proxy and DNS back if the engine couldn't.
function InitializeUninstall(): Boolean;
var
  Code: Integer;
begin
  Result := True;
  StopApp();
  if EngineRunning() then
  begin
    AskEngineToQuit(ServiceEngine() + '\data\token');
    AskEngineToQuit(OldData() + '\token');
    WaitForEngine(15);
  end;
  if HasService() or EngineRunning() or DirExists(OldData()) then
    ShellExec('runas', ExpandConstant('{app}\bin\openair-engine.exe'), 'uninstall --old-data "' + OldData() + '"', '', SW_HIDE, ewWaitUntilTerminated, Code);
end;
