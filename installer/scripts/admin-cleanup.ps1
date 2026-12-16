#Requires -Version 5.1
<#
.SYNOPSIS
    安装/升级/卸载前清理：停止所有 WeKnora Lite 实例（含其他 Windows 账号的）。

.DESCRIPTION
    由安装器以管理员身份调用：
      - 停止所有 WeKnora-lite.exe 进程（否则升级时 exe 被占用、文件写不进去）
      - 删除每个用户启动目录里的"登录后自动启动"快捷方式
    不删除任何用户数据。
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Continue"

# 1. 停止所有实例
Get-Process -Name "WeKnora-lite" -ErrorAction SilentlyContinue | ForEach-Object {
    try { Stop-Process -Id $_.Id -Force -ErrorAction Stop } catch { }
}
Start-Sleep -Milliseconds 500

# 2. 清理各用户的"启动"文件夹快捷方式
$startupTail = "Microsoft\Windows\Start Menu\Programs\Startup"
foreach ($profileDir in @("$env:ProgramData", "$env:SystemDrive\Users")) {
    if (-not (Test-Path $profileDir)) { continue }
    if ($profileDir -like "*\Users") {
        Get-ChildItem $profileDir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $lnk = Join-Path $_.FullName "$startupTail\WeKnora Lite.lnk"
            if (Test-Path $lnk) { Remove-Item $lnk -Force -ErrorAction SilentlyContinue }
        }
    }
}

exit 0
