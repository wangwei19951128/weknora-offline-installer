#Requires -Version 5.1
<#
.SYNOPSIS
    弹出文件夹选择框，把选择结果写到 -OutFile（取消时写空字符串）。

.DESCRIPTION
    由 DSH 插件的「首次使用：选择数据存放位置」调用：浏览器里没法弹原生对话框，
    所以由 Host 进程起这个脚本，插件轮询结果文件。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$OutFile,
    [string]$InitialDir = ""
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms

$dialog = New-Object System.Windows.Forms.FolderBrowserDialog
$dialog.Description = "选择 WeKnora 知识库数据存放的位置（建议本机非系统盘，不要网络盘）"
$dialog.ShowNewFolderButton = $true
if ($InitialDir -and (Test-Path $InitialDir)) { $dialog.SelectedPath = $InitialDir }

# 用一个最小化窗口当父窗口，保证对话框弹到前台
$top = New-Object System.Windows.Forms.Form
$top.TopMost = $true
$top.ShowInTaskbar = $false
$top.WindowState = [System.Windows.Forms.FormWindowState]::Minimized
$top.Show()

try {
    if ($dialog.ShowDialog($top) -eq [System.Windows.Forms.DialogResult]::OK) {
        [System.IO.File]::WriteAllText($OutFile, $dialog.SelectedPath, (New-Object System.Text.UTF8Encoding($false)))
    } else {
        [System.IO.File]::WriteAllText($OutFile, "", (New-Object System.Text.UTF8Encoding($false)))
    }
} finally {
    try { $top.Close() } catch { }
}
