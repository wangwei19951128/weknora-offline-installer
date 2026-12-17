; WeKnora Shared (Windows/WSL2) installer.
; Installs one shared WeKnora standard stack in a dedicated WSL2 distro.
; Build payload with build\build-windows-wsl-package.ps1 and compile with ISCC.
#ifndef AppVersion
  #define AppVersion "0.9.1"
#endif
#ifndef AppVersionTag
  #define AppVersionTag "v0.9.1"
#endif
#ifndef PayloadDir
  #define PayloadDir "..\..\.build\windows-shared\payload"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\dist"
#endif

#define AppName "WeKnora Shared"
#define AppPublisher "Tencent WeKnora (MIT)"
#define AppURL "https://github.com/Tencent/WeKnora"

[Setup]
AppId={{E6B7C726-1A7F-4E0E-9B4D-75A9D2A5B3C1}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersionTag}
AppPublisher={#AppPublisher}
AppPublisherURL={#AppURL}
AppSupportURL={#AppURL}
DefaultDirName={autopf}\WeKnora Shared
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.19041
OutputDir={#OutputDir}
OutputBaseFilename=WeKnora-Shared-Setup-{#AppVersionTag}
Compression=lzma2/fast
SolidCompression=yes
WizardStyle=modern
SetupLogging=yes
UninstallDisplayName={#AppName}
SetupIconFile=weknora.ico
UninstallDisplayIcon={app}\weknora.ico
CloseApplications=no
AllowNoIcons=yes
UsePreviousAppDir=yes

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"

[Files]
Source: "{#PayloadDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{commonprograms}\{#AppName}\Open WeKnora"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""{app}\scripts\weknora-windows.ps1"" open"; WorkingDir: "{app}"; IconFilename: "{app}\weknora.ico"; Comment: "Open the shared WeKnora Web UI"
Name: "{commonprograms}\{#AppName}\Status"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -NoExit -File ""{app}\scripts\weknora-windows.ps1"" status"; WorkingDir: "{app}"; IconFilename: "{app}\weknora.ico"
Name: "{commonprograms}\{#AppName}\Administrator credentials"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -NoExit -File ""{app}\scripts\weknora-windows.ps1"" credentials"; WorkingDir: "{app}"; IconFilename: "{app}\weknora.ico"
Name: "{commonprograms}\{#AppName}\Uninstall {#AppName}"; Filename: "{uninstallexe}"; IconFilename: "{app}\weknora.ico"

[Run]
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\scripts\install-windows-shared-run.ps1"" -InstallDir ""{app}"" -DataDir ""{code:GetDataDir}"""; StatusMsg: "Installing the WeKnora background startup mechanism and starting the shared stack (first run can take several minutes; Microsoft accounts use a passwordless S4U task, local accounts use a Windows service)..."; Flags: waituntilterminated runhidden

[UninstallRun]
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\scripts\uninstall-windows-shared.ps1"" -InstallDir ""{app}"" {code:GetUninstallArgs}"; Flags: runhidden waituntilterminated; RunOnceId: "StopWeKnoraShared"

[Code]
var
  DataDirPage: TInputDirWizardPage;
  PurgeData: Boolean;

function GetUninstallArgs(Param: String): String;
begin
  if PurgeData then
    Result := '-PurgeData'
  else
    Result := '';
end;

function InitializeUninstall(): Boolean;
begin
  PurgeData := False;
  Result := True;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
  begin
    if SuppressibleMsgBox(
      'Delete all WeKnora data too?' + #13#10#13#10 +
      'Yes: remove the WSL2 distro, knowledge base, uploaded files, secrets and backups. This cannot be undone.' + #13#10 +
      'No (default): keep the data and WSL2 distro for a future reinstall.' + #13#10#13#10 +
      'The WeKnora Windows service and/or S4U startup task, plus program files, are removed either way.',
      mbConfirmation, MB_YESNO or MB_DEFBUTTON2, IDNO) = IDYES then
      PurgeData := True;
  end;
end;

procedure InitializeWizard;
begin
  DataDirPage := CreateInputDirPage(wpSelectDir,
    'WeKnora data directory',
    'Choose the shared WeKnora data directory.',
    'All WeKnora data is stored in a WSL2 virtual disk inside this directory. ' +
    'Use a local fixed disk. Normal Windows users cannot read this directory. ' +
    'The default is C:\ProgramData\WeKnoraShared.',
    False,
    'New Folder');
  DataDirPage.Add('');
  DataDirPage.Values[0] := ExpandConstant('{commonappdata}\WeKnoraShared');
end;

function GetDataDir(Param: String): String;
begin
  Result := DataDirPage.Values[0];
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if CurPageID = DataDirPage.ID then
  begin
    if Trim(DataDirPage.Values[0]) = '' then
    begin
      MsgBox('Please choose a data directory.', mbError, MB_OK);
      Result := False;
    end;
  end;
end;
