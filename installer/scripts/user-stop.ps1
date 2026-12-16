#Requires -Version 5.1
<#
.SYNOPSIS
    停止当前 Windows 用户的 WeKnora Lite 后台实例（不影响其他账号的实例）。
#>
[CmdletBinding()]
param([switch]$Quiet)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "_common.ps1")

$instance = Read-WkInstance
if (-not $instance) {
    if (-not $Quiet) { Show-WkMessage "本账号还没有初始化过 WeKnora Lite。" }
    exit 0
}

$proc = Get-WkServerProcess $instance
if ($proc) {
    try { Stop-Process -Id $proc.Id -Force } catch { }
    Start-Sleep -Milliseconds 500
}
Remove-Item (Get-WkPidFile) -Force -ErrorAction SilentlyContinue

if (-not $Quiet) { Show-WkMessage "已停止当前账号的 WeKnora Lite。`r`n数据保留在：$($instance.dataDir)" }
exit 0
