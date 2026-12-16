#Requires -Version 5.1
<#
.SYNOPSIS
    打开本机维护页（仅 IT 排障用；监听 127.0.0.1，不对外）。

.DESCRIPTION
    实例没起来就先拉起（含模型预置与自动开户），然后在默认浏览器打开
    http://127.0.0.1:<port>/。这是唯一会打开 WeKnora 页面的入口，不做成桌面快捷方式。
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$scriptDir = $PSScriptRoot
. (Join-Path $scriptDir "_common.ps1")

$instance = Read-WkInstance
if (-not $instance -or -not (Test-WkHealthy ([int]$instance.port))) {
    & (Join-Path $scriptDir "user-start.ps1") -Quiet
    Start-Sleep -Seconds 1
    $instance = Read-WkInstance
}

if (-not $instance) {
    Show-WkMessage "实例未初始化，且自动启动失败。请查看 `r`n$env:LOCALAPPDATA\WeKnora Lite\logs\bootstrap.log" -icon Error
    exit 1
}

Start-Process ("http://127.0.0.1:$($instance.port)/")
exit 0
