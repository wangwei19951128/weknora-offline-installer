#Requires -Version 5.1
<#
.SYNOPSIS
    WeKnora Lite 体检：服务状态、端口、/health、数据目录、最近日志。

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File health-check.ps1 -InstallDir "C:\Program Files\WeKnora Lite"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InstallDir
)

$ErrorActionPreference = "Continue"
$InstallDir = $InstallDir.TrimEnd('\')
$stateFile = Join-Path $InstallDir "install-state.json"

$port = 8080
$dataDir = Join-Path $env:ProgramData "WeKnora"
$serviceId = "WeKnoraLite"
if (Test-Path $stateFile) {
    try {
        $s = Get-Content $stateFile -Raw | ConvertFrom-Json
        if ($s.port) { $port = [int]$s.port }
        if ($s.dataDir) { $dataDir = $s.dataDir }
        if ($s.serviceId) { $serviceId = $s.serviceId }
    } catch { }
}

Write-Host "== WeKnora Lite 体检 ==" -ForegroundColor Cyan
Write-Host "安装目录 : $InstallDir"
Write-Host "数据目录 : $dataDir"
Write-Host "端口     : $port"

$svc = Get-Service -Name $serviceId -ErrorAction SilentlyContinue
if ($svc) {
    $color = if ($svc.Status -eq 'Running') { 'Green' } else { 'Red' }
    Write-Host "服务状态 : $($svc.Status) / 启动类型 $($svc.StartType)" -ForegroundColor $color
} else {
    Write-Host "服务状态 : 未安装（找不到 $serviceId）" -ForegroundColor Red
}

$listen = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue
if ($listen) {
    Write-Host "端口监听 : 是（PID $($listen[0].OwningProcess)）" -ForegroundColor Green
} else {
    Write-Host "端口监听 : 否" -ForegroundColor Red
}

try {
    $r = Invoke-WebRequest -Uri "http://127.0.0.1:$port/health" -UseBasicParsing -TimeoutSec 5 -ErrorAction Stop
    Write-Host "健康检查 : HTTP $($r.StatusCode)  $($r.Content)" -ForegroundColor Green
} catch {
    Write-Host "健康检查 : 失败 - $($_.Exception.Message)" -ForegroundColor Red
}

$db = Join-Path $dataDir "db\weknora.db"
if (Test-Path $db) {
    $size = [math]::Round((Get-Item $db).Length / 1MB, 2)
    Write-Host "数据库   : $db ($size MB)"
} else {
    Write-Host "数据库   : 不存在 $db" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "最近日志（尾 15 行）：" -ForegroundColor Cyan
$log = Get-ChildItem (Join-Path $dataDir "logs") -Filter "*.log" -ErrorAction SilentlyContinue |
       Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($log) {
    Write-Host "  $($log.FullName)"
    Get-Content $log.FullName -Tail 15
} else {
    Write-Host "  （无日志文件）"
}
