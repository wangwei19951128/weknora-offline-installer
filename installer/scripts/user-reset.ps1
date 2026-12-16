#Requires -Version 5.1
<#
.SYNOPSIS
    重置当前 Windows 用户的 WeKnora Lite（用于换目录、彻底清空）。

.DESCRIPTION
    1. 停止本账号的实例
    2. 删除 %LOCALAPPDATA%\WeKnora Lite 下的配置与密钥
    3. 询问是否同时删除数据目录里的知识库文件
    4. 删除"登录后自动启动"项
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "_common.ps1")
Add-Type -AssemblyName System.Windows.Forms

$instance = Read-WkInstance
$root = Get-WkRoot

$target = if ($instance) { $instance.dataDir } else { Join-Path $root "data" }
$msg = "将停止并重置本账号的 WeKnora Lite。`r`n`r`n" +
       "配置目录：$root`r`n数据目录：$target`r`n`r`n" +
       "此操作不可撤销（数据目录是否删除会在下一步询问）。继续？"
if ([System.Windows.Forms.MessageBox]::Show($msg, "重置 WeKnora Lite",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Warning) -ne [System.Windows.Forms.DialogResult]::Yes) {
    exit 0
}

if ($instance) {
    $proc = Get-WkServerProcess $instance
    if ($proc) { try { Stop-Process -Id $proc.Id -Force } catch { }; Start-Sleep -Milliseconds 500 }
}
Remove-Item (Get-WkPidFile) -Force -ErrorAction SilentlyContinue

$startup = [Environment]::GetFolderPath("Startup")
if ($startup) { Remove-Item (Join-Path $startup "WeKnora Lite.lnk") -Force -ErrorAction SilentlyContinue }

if (Test-Path $root) { Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue }

# 数据目录若在配置目录之外，单独确认
$rootFull = [System.IO.Path]::GetFullPath($root).TrimEnd('\')
$dataFull = [System.IO.Path]::GetFullPath($target).TrimEnd('\')
if ((Test-Path $dataFull) -and (-not $dataFull.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase))) {
    $ask = "是否同时删除数据目录里的知识库文件？`r`n`r`n$dataFull`r`n`r`n选「否」则只重置配置，文件保留。"
    if ([System.Windows.Forms.MessageBox]::Show($ask, "删除数据文件",
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Warning) -eq [System.Windows.Forms.DialogResult]::Yes) {
        Remove-Item $dataFull -Recurse -Force -ErrorAction SilentlyContinue
    } else {
        Show-WkMessage "已重置配置，数据文件保留在：`r`n$dataFull"
        exit 0
    }
}

Show-WkMessage "已重置。下次点桌面「WeKnora Lite」会重新走首次设置。"
exit 0
