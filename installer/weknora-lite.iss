;  ============================================================================
;  WeKnora Lite —— 共用电脑版安装器（Inno Setup 6.3+）
;
;  形态：机器级安装一次（Program Files）；每个 Windows 账号第一次点桌面图标时，
;        在自己的 %LOCALAPPDATA% 下建立独立实例（独立数据目录、独立端口、独立密钥）。
;
;  由 build\build-lite-windows.ps1 调用；构建脚本会先生成 build-defines.iss
;  （AppVersion / PayloadDir / OutputDir），这里用 #ifexist 自动引入。
;  ============================================================================

#ifexist "build-defines.iss"
  #include "build-defines.iss"
#endif

#ifndef AppVersion
  #define AppVersion "0.0.0-dev"
#endif
#ifndef AppVersionTag
  #define AppVersionTag "0.0.0-dev"
#endif
#ifndef PayloadDir
  #define PayloadDir "..\dist\payload"
#endif
#ifndef OutputDir
  #define OutputDir "..\dist"
#endif

#define AppName "WeKnora Lite"
#define AppPublisher "Tencent WeKnora (MIT)"
#define AppURL "https://github.com/Tencent/WeKnora"

[Setup]
; AppId 固定不变，升级安装才能原地覆盖
AppId={{3C81B5D7-6E42-4A19-8F0C-1B7A9D2E5F63}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersionTag}
AppPublisher={#AppPublisher}
AppPublisherURL={#AppURL}
AppSupportURL={#AppURL}
DefaultDirName={autopf}\WeKnora Lite
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputDir={#OutputDir}
OutputBaseFilename=WeKnora-Lite-Setup-{#AppVersionTag}
Compression=lzma2/fast
SolidCompression=yes
WizardStyle=modern
SetupLogging=yes
UninstallDisplayName={#AppName}
UninstallDisplayIcon={app}\WeKnora-lite.exe
; 后台实例不是 Restart Manager 注册的"应用"，关闭动作交给 admin-cleanup.ps1
CloseApplications=no
AllowNoIcons=yes

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"

; 升级时先清掉旧版本的程序目录，避免残留文件混用
[InstallDelete]
Type: filesandordirs; Name: "{app}\web"
Type: filesandordirs; Name: "{app}\config"
Type: filesandordirs; Name: "{app}\migrations"
Type: filesandordirs; Name: "{app}\scripts"

[Files]
; payload 直接铺到 {app}：WeKnora-lite.exe / web\ / config\ / migrations\ / scripts\
Source: "{#PayloadDir}/*"; DestDir: "{app}"; Excludes: "plugin\*"; Flags: ignoreversion recursesubdirs createallsubdirs
; DSH 插件放到可写的机器级目录，安装后由用户在 DSH 里从本地目录安装
Source: "{#PayloadDir}\plugin\*"; DestDir: "{commonappdata}\WeKnora\plugin"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
; 不建桌面图标、不建"启动"入口：WeKnora 由 DSH 拉起，用户不应感知。
; 只保留公共开始菜单里的"维护"分组，供 IT 排障。
Name: "{commonprograms}\WeKnora Lite\维护\打开维护页（仅本机）"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\scripts\open-maintenance.ps1"""; WorkingDir: "{app}\scripts"; IconFilename: "{app}\WeKnora-lite.exe"; Comment: "打开 http://127.0.0.1:<port>/ 维护页（仅 IT 用）"
Name: "{commonprograms}\WeKnora Lite\维护\启动服务"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\scripts\user-start.ps1"" -Quiet"; WorkingDir: "{app}\scripts"; Comment: "后台启动当前账号的实例"
Name: "{commonprograms}\WeKnora Lite\维护\停止服务"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\scripts\user-stop.ps1"""; WorkingDir: "{app}\scripts"; Comment: "停止当前账号的实例"
Name: "{commonprograms}\WeKnora Lite\维护\备份我的数据"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\scripts\user-backup.ps1"""; WorkingDir: "{app}\scripts"; Comment: "备份当前账号的数据"
Name: "{commonprograms}\WeKnora Lite\维护\重置（换目录/清空）"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\scripts\user-reset.ps1"""; WorkingDir: "{app}\scripts"; Comment: "重置当前账号：换数据目录或清空"
Name: "{commonprograms}\WeKnora Lite\维护\更改数据目录"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\scripts\user-move-data.ps1"""; WorkingDir: "{app}\scripts"; Comment: "把知识库数据迁到别的目录（带迁移，不丢数据）"
Name: "{commonprograms}\WeKnora Lite\卸载 WeKnora Lite"; Filename: "{uninstallexe}"

[Registry]
; 本机推理服务（Ollama / LM Studio / vLLM）在 127.0.0.1 上，WeKnora 的 SSRF 校验默认会拒绝；
; 机器级放行回环地址，避免每个用户各自配置。
Root: HKLM; Subkey: "SYSTEM\CurrentControlSet\Control\Session Manager\Environment"; \
  ValueType: string; ValueName: "SSRF_WHITELIST_EXTRA"; ValueData: "127.0.0.1,localhost"; \
  Flags: preservestringtype uninsdeletevalue

[Run]
; 安装 docreader（WSL2 发行版）。失败不会中断主安装；需要重启时会弹窗提示，登录后自动继续。
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; \
  Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\scripts\install-docreader-run.ps1"" -InstallDir ""{app}"" -DataDir ""{commonappdata}\WeKnora"""; \
  StatusMsg: "正在安装文档解析组件（docreader），首次可能需要几分钟..."; \
  Flags: waituntilterminated runhidden

[UninstallRun]
; 删文件之前停掉所有账号的实例，否则 exe 被占用、卸载不干净
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; \
  Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\scripts\admin-cleanup.ps1"""; \
  Flags: runhidden waituntilterminated; \
  RunOnceId: "StopAllWeKnoraInstances"

[Code]
procedure CurStepChanged(CurStep: TSetupStep);
var
  ResultCode: Integer;
  CleanupScript: String;
begin
  { 覆盖安装前先停掉正在运行的实例，否则 WeKnora-lite.exe 写不进去 }
  if CurStep = ssInstall then
  begin
    CleanupScript := ExpandConstant('{app}\scripts\admin-cleanup.ps1');
    if FileExists(CleanupScript) then
      Exec('powershell.exe',
        '-NoProfile -ExecutionPolicy Bypass -File "' + CleanupScript + '"',
        '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  end;
end;
