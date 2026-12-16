#Requires -Version 5.1
<#
.SYNOPSIS
    更改当前 Windows 账号的知识库数据目录（带迁移，不丢数据）。

.DESCRIPTION
    - 还没建实例时：只记住选择，首次启动直接把数据建到该目录。
    - 已有实例时：停止服务 → 迁移数据目录 → 改 instance.json → 重新启动并等健康检查；
      迁移或启动失败会自动回滚到原目录。
    网络盘（UNC 或映射的网络驱动器）会被拒绝：SQLite 在网络盘上会锁坏。

.PARAMETER TargetDir
    目标目录。省略时弹出文件夹选择框。
.PARAMETER Quiet
    不弹任何对话框，只写日志（供自动化/无人值守使用）。
#>
[CmdletBinding()]
param(
    [string]$TargetDir = "",
    [switch]$Quiet
)

$ErrorActionPreference = "Stop"
$scriptDir = $PSScriptRoot
. (Join-Path $scriptDir "_common.ps1")
Add-Type -AssemblyName System.Windows.Forms

$root = Get-WkRoot
$instance = Read-WkInstance
$current = if ($instance -and $instance.dataDir) { [string]$instance.dataDir } else { Join-Path $root "data" }

function Write-MoveLog([string]$message) {
    try {
        $dir = Join-Path $root "logs"
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        Add-Content -Path (Join-Path $dir "move-data.log") -Value ("{0}  {1}" -f (Get-Date).ToString("s"), $message) -Encoding UTF8
    } catch { }
}

function Say([string]$text, [string]$icon = "Information") {
    Write-MoveLog $text
    if (-not $Quiet) { Show-WkMessage $text "WeKnora Lite" $icon }
}

# ---------------------------------------------------------------- 1. 选目录
if (-not $TargetDir) {
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = "选择 WeKnora 知识库数据存放目录（建议放在本机非系统盘）"
    $dialog.ShowNewFolderButton = $true
    if (Test-Path $current) { $dialog.SelectedPath = $current }
    if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { exit 0 }
    $TargetDir = $dialog.SelectedPath
}

if (-not $TargetDir) { exit 0 }
$target = [System.IO.Path]::GetFullPath($TargetDir).TrimEnd('\')

# ---------------------------------------------------------------- 2. 校验
function Test-IsNetworkPath([string]$path) {
    if ($path.StartsWith("\\")) { return $true }
    try {
        $drive = [System.IO.Path]::GetPathRoot($path)
        if (-not $drive) { return $false }
        return ((New-Object System.IO.DriveInfo $drive).DriveType -eq [System.IO.DriveType]::Network)
    } catch { return $false }
}

if (Test-IsNetworkPath $target) {
    Say "不能把数据目录放在网络盘上（SQLite 会锁坏），请选本机磁盘：$target" "Error"
    exit 1
}
if ($target -eq [System.IO.Path]::GetFullPath($current).TrimEnd('\')) {
    Say "这就是当前的数据目录：$target"
    exit 0
}
if (Test-Path $target) {
    $existing = @(Get-ChildItem $target -Force -ErrorAction SilentlyContinue)
    if ($existing.Count -gt 0) {
        Say "目标目录必须为空：$target" "Error"
        exit 1
    }
}

# ---------------------------------------------------------------- 3. 还没建实例：只记偏好
if (-not $instance) {
    if (-not (Test-Path $root)) { New-Item -ItemType Directory -Path $root -Force | Out-Null }
    $prefs = @{ dataDir = $target } | ConvertTo-Json
    [System.IO.File]::WriteAllText((Join-Path $root "prefs.json"), $prefs, (New-Object System.Text.UTF8Encoding($false)))
    Say "已记住数据目录，首次启动会把知识库建在这里：$target"
    exit 0
}

# ---------------------------------------------------------------- 4. 迁移
function Move-WkData([string]$from, [string]$to) {
    $parent = Split-Path $to -Parent
    if ($parent -and -not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $sameVolume = ([System.IO.Path]::GetPathRoot($from) -eq [System.IO.Path]::GetPathRoot($to))
    if ($sameVolume) {
        Move-Item -LiteralPath $from -Destination $to -Force
        return
    }
    # 跨盘：robocopy 迁移（退出码 <8 视为成功）
    & robocopy $from $to /E /MOVE /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy 失败（退出码 $LASTEXITCODE）" }
}

$proc = Get-WkServerProcess $instance
if ($proc) {
    try { Stop-Process -Id $proc.Id -Force } catch { }
    Start-Sleep -Milliseconds 600
}
Remove-Item (Get-WkPidFile) -Force -ErrorAction SilentlyContinue

$moved = $false
try {
    if (Test-Path $current) {
        Move-WkData $current $target
        $moved = $true
    } else {
        New-Item -ItemType Directory -Path $target -Force | Out-Null
    }
    $instance.dataDir = $target
    Save-WkInstance $instance
}
catch {
    if ($moved -and (Test-Path $target) -and -not (Test-Path $current)) {
        try { Move-WkData $target $current } catch { }
    }
    Say "迁移失败，已保留原目录：$($_.Exception.Message)" "Error"
    exit 1
}

# ---------------------------------------------------------------- 5. 重启并验证
$startArgs = @{ Quiet = $true }
if ($instance.appDir) { $startArgs.AppDir = [string]$instance.appDir }
try {
    & (Join-Path $scriptDir "user-start.ps1") @startArgs | Out-Null
} catch { }

$healthy = $false
for ($i = 0; $i -lt 30; $i++) {
    if (Test-WkHealthy ([int]$instance.port)) { $healthy = $true; break }
    Start-Sleep -Seconds 2
}

if ($healthy) {
    Say "数据目录已改为 $target，服务已在新目录上启动"
    exit 0
}

# 启动失败：回滚
try {
    if (Test-Path $target) { Move-WkData $target $current }
    $instance.dataDir = $current
    Save-WkInstance $instance
    & (Join-Path $scriptDir "user-start.ps1") @startArgs | Out-Null
} catch { }

Say "新目录启动失败，已回滚到 $current，详见 logs\bootstrap.log" "Error"
exit 1
