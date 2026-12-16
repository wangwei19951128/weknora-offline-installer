#Requires -Version 5.1
<#
.SYNOPSIS
    备份当前 Windows 用户的 WeKnora Lite 数据（停服 → 打包 → 起服）。

.DESCRIPTION
    打包：data\db、data\files、env.lite（含 SYSTEM_AES_KEY）。
    输出：<数据目录>\backups\weknora-backup-<账号>-<时间>.zip
#>
[CmdletBinding()]
param([switch]$KeepRunning)

$ErrorActionPreference = "Stop"
$scriptDir = $PSScriptRoot
. (Join-Path $scriptDir "_common.ps1")

$instance = Read-WkInstance
if (-not $instance) { Show-WkMessage "本账号还没有初始化过 WeKnora Lite。" -icon Warning; exit 1 }

$dataDir = $instance.dataDir
$backupDir = Join-Path $dataDir "backups"
if (-not (Test-Path $backupDir)) { New-Item -ItemType Directory -Path $backupDir -Force | Out-Null }

$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$userPart = ($env:USERNAME.ToLower() -replace '[^a-z0-9._-]', '')
$zip = Join-Path $backupDir ("weknora-backup-$userPart-$stamp.zip")
$stage = Join-Path $env:TEMP ("weknora-backup-$userPart-$stamp")

$proc = Get-WkServerProcess $instance
$wasRunning = $false
if ($proc -and -not $KeepRunning) {
    $wasRunning = $true
    try { Stop-Process -Id $proc.Id -Force } catch { }
    Start-Sleep -Milliseconds 800
}

try {
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    foreach ($name in @("db", "files")) {
        $src = Join-Path $dataDir $name
        if (Test-Path $src) { Copy-Item $src (Join-Path $stage $name) -Recurse -Force }
    }
    $envFile = Get-WkEnvFile
    if (Test-Path $envFile) { Copy-Item $envFile (Join-Path $stage "env.lite") -Force }

    if (Test-Path $zip) { Remove-Item $zip -Force }
    Compress-Archive -Path (Join-Path $stage "*") -DestinationPath $zip -CompressionLevel Optimal
} finally {
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue }
    if ($wasRunning) {
        $ps = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
        Start-Process -FilePath $ps `
            -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$scriptDir\user-start.ps1`"", "-Quiet") `
            -WindowStyle Hidden
    }
}

if (Test-Path $zip) {
    $mb = [math]::Round((Get-Item $zip).Length / 1MB, 2)
    Show-WkMessage "备份完成。`r`n`r`n$zip`r`n($mb MB)`r`n`r`n恢复：停止 WeKnora 后，把 db、files 覆盖回 $dataDir，env.lite 放回 $env:LOCALAPPDATA\WeKnora Lite。"
} else {
    Show-WkMessage "备份失败：没有生成 zip。" -icon Error
    exit 1
}
