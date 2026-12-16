#Requires -Version 5.1
<#
.SYNOPSIS
    卸载 WeKnora Lite 服务（由安装器 [UninstallRun] 调用）。

.DESCRIPTION
    停服务 → 注销服务 → 删防火墙规则 → 删快捷方式。
    默认保留数据目录；-PurgeData 才删除（需再加 -ConfirmPurge 或交互确认）。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InstallDir,
    [string]$ServiceId = "WeKnoraLite",
    [switch]$PurgeData,
    [switch]$ConfirmPurge
)

$ErrorActionPreference = "Continue"
$InstallDir = $InstallDir.TrimEnd('\')

function Step([string]$m) { Write-Host "[WeKnora] $m" }

$stateFile = Join-Path $InstallDir "install-state.json"
$dataDir = $null
$port = 8080
if (Test-Path $stateFile) {
    try {
        $state = Get-Content $stateFile -Raw | ConvertFrom-Json
        $dataDir = $state.dataDir
        if ($state.port) { $port = [int]$state.port }
        if ($state.serviceId) { $ServiceId = $state.serviceId }
    } catch { }
}

# 1. 停服务、注销服务
$winsw = Join-Path $InstallDir "service\WeKnoraLite.exe"
$svc = Get-Service -Name $ServiceId -ErrorAction SilentlyContinue
if ($svc) {
    Step "停止并注销服务：$ServiceId"
    if ($svc.Status -ne 'Stopped') { & $winsw stop 2>&1 | Out-Null; Start-Sleep -Seconds 2 }
    & $winsw uninstall 2>&1 | Out-Null
    Start-Sleep -Seconds 1
    $svc = Get-Service -Name $ServiceId -ErrorAction SilentlyContinue
    if ($svc) {
        Step "WinSW 未能注销，回退 sc.exe delete"
        & sc.exe stop $ServiceId | Out-Null
        Start-Sleep -Seconds 1
        & sc.exe delete $ServiceId | Out-Null
    }
}

# 2. 防火墙规则
Step "清理防火墙规则"
Get-NetFirewallRule -DisplayName "WeKnora Lite (TCP $port)" -ErrorAction SilentlyContinue |
    Remove-NetFirewallRule -ErrorAction SilentlyContinue
Get-NetFirewallRule -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -like "WeKnora Lite (TCP*" } |
    Remove-NetFirewallRule -ErrorAction SilentlyContinue

# 3. 快捷方式
Step "清理快捷方式"
$publicDesktop = [Environment]::GetFolderPath("CommonDesktopDirectory")
if ($publicDesktop) {
    Remove-Item (Join-Path $publicDesktop "WeKnora Lite.url") -Force -ErrorAction SilentlyContinue
}
$startMenu = Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs\WeKnora Lite"
if (Test-Path $startMenu) { Remove-Item $startMenu -Recurse -Force -ErrorAction SilentlyContinue }

# 4. 数据（可选）
if ($PurgeData -and $dataDir -and (Test-Path $dataDir)) {
    $doPurge = $ConfirmPurge.IsPresent
    if (-not $doPurge) {
        $answer = Read-Host "将永久删除数据目录 $dataDir（知识库、文档、密钥）。输入 DELETE 确认"
        $doPurge = ($answer -eq "DELETE")
    }
    if ($doPurge) {
        Step "删除数据目录：$dataDir"
        Remove-Item $dataDir -Recurse -Force -ErrorAction SilentlyContinue
    } else {
        Step "已跳过数据删除，数据保留在：$dataDir"
    }
} elseif ($dataDir) {
    Step "数据保留在：$dataDir（如需删除，运行：uninstall-service.ps1 -InstallDir ... -PurgeData -ConfirmPurge）"
}

exit 0
