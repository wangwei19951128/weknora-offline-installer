#Requires -Version 5.1
<#
.SYNOPSIS
    备份 WeKnora Lite 数据（停服 → 打包 → 起服），保证 SQLite WAL 一致。

.DESCRIPTION
    打包内容：db\、files\、.env.lite（含 SYSTEM_AES_KEY）。
    .env.lite 请另外抄一份到密码库——它丢了，加密的模型/存储凭据就解不开了。

.EXAMPLE
    .\backup.ps1 -InstallDir "C:\Program Files\WeKnora Lite" -OutDir D:\backups
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InstallDir,
    [string]$OutDir = "",
    [string]$ServiceId = "WeKnoraLite",
    [switch]$KeepServiceRunning
)

$ErrorActionPreference = "Stop"
$InstallDir = $InstallDir.TrimEnd('\')

$dataDir = Join-Path $env:ProgramData "WeKnora"
if (Test-Path (Join-Path $InstallDir "install-state.json")) {
    $s = Get-Content (Join-Path $InstallDir "install-state.json") -Raw | ConvertFrom-Json
    if ($s.dataDir) { $dataDir = $s.dataDir }
    if ($s.serviceId) { $ServiceId = $s.serviceId }
}
if (-not $OutDir) { $OutDir = Join-Path $dataDir "backups" }
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }

$winsw = Join-Path $InstallDir "service\WeKnoraLite.exe"
$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$zip = Join-Path $OutDir "weknora-backup-$stamp.zip"
$stage = Join-Path $env:TEMP "weknora-backup-$stamp"

Write-Host "[WeKnora] 停止服务（保证数据库一致）"
if (-not $KeepServiceRunning) {
    & $winsw stop 2>&1 | Out-Null
    $deadline = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $deadline) {
        $svc = Get-Service -Name $ServiceId -ErrorAction SilentlyContinue
        if (-not $svc -or $svc.Status -eq 'Stopped') { break }
        Start-Sleep -Seconds 1
    }
}

try {
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    Write-Host "[WeKnora] 收集数据到临时目录"
    foreach ($name in @("db", "files")) {
        $src = Join-Path $dataDir $name
        if (Test-Path $src) { Copy-Item $src (Join-Path $stage $name) -Recurse -Force }
    }
    $envFile = Join-Path $InstallDir ".env.lite"
    if (Test-Path $envFile) { Copy-Item $envFile (Join-Path $stage ".env.lite") -Force }

    Write-Host "[WeKnora] 压缩到 $zip"
    if (Test-Path $zip) { Remove-Item $zip -Force }
    Compress-Archive -Path (Join-Path $stage "*") -DestinationPath $zip -CompressionLevel Optimal
} finally {
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue }
    if (-not $KeepServiceRunning) {
        Write-Host "[WeKnora] 启动服务"
        & $winsw start 2>&1 | Out-Null
    }
}

if (Test-Path $zip) {
    $mb = [math]::Round((Get-Item $zip).Length / 1MB, 2)
    Write-Host ""
    Write-Host "[WeKnora] 备份完成：$zip ($mb MB)" -ForegroundColor Green
    Write-Host "[WeKnora] 恢复方法：停服 → 解压回 db\ 与 files\ → 把 .env.lite 放回安装目录 → 起服"
} else {
    Write-Host "[WeKnora] 备份失败：没有生成 zip" -ForegroundColor Red
    exit 1
}
