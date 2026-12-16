#Requires -Version 5.1
<#
.SYNOPSIS
    从零制作 docreader 的 WSL2 rootfs，供 build-lite-windows.ps1 打进安装包。

.DESCRIPTION
    docreader 负责 PDF/Office 解析，运行在 WSL2 发行版里。build-lite-windows.ps1
    只使用现成的 <仓库>\.build\docreader\out\docreader-rootfs.tar，不会制作它；
    本脚本负责制作这个 tar。

    流程（与 v0.9.1 交付包一致）：
      1) 下载 Ubuntu 22.04 base 并导入临时 WSL2 发行版
      2) apt 安装 Python、LibreOffice、OpenJDK 17、中文字体等系统依赖
      3) 安装 uv，把上游 docreader 源码复制到 /opt/WeKnora/docreader
      4) 强制用 Python 3.12 执行 uv sync --locked --no-dev（系统 3.10 不满足要求，
         uv 自动挑 3.15 会导致 onnxruntime 无 wheel）
      5) 生成 proto，放入 build\docreader\start.sh 并做 50051 端口冒烟测试
      6) 导出 rootfs.tar，默认清理临时发行版

    前提：构建机已启用 WSL2 且能执行 wsl --import（通常需要管理员权限）；
    能访问外网（Ubuntu base、apt 源、PyPI 镜像、GitHub）。

    产物：<WorkDir>\out\docreader-rootfs.tar

    注意：WSL 运行时 MSI 不由本脚本下载。若目标机可能没有 WSL，请把
    WSL 3.0.5.0 x64 MSI 放到 <WorkDir>\wsl.msi（或 wsl.*.msi），
    build-lite-windows.ps1 会自动把它一起打进安装包。

.PARAMETER SourceDir
    WeKnora 上游源码根目录（含 docreader\pyproject.toml），例如 D:\src\WeKnora。

.PARAMETER WorkDir
    工作目录，默认 <仓库根>\.build\docreader。

.PARAMETER Distro
    构建用临时 WSL 发行版名，默认 WeKnoraDocreaderBuild。不要填目标机使用的
    WeKnoraDocreader。

.PARAMETER InstallDir
    临时发行版的 WSL 注册目录，默认 C:\WSL\WeKnoraDocreaderBuild。

.PARAMETER PythonVersion
    uv 安装并使用 Python 版本，默认 3.12。

.PARAMETER PyPiIndex
    依赖镜像源，默认阿里云镜像（清华源对 textract 返回 403）。

.PARAMETER UbuntuBaseUrl
    Ubuntu 22.04 base rootfs 下载地址。

.PARAMETER ReplaceDistro
    已存在同名构建发行版或 InstallDir 时，先 unregister 发行版并删除该目录再重建。

.PARAMETER KeepDistro
    导出后保留临时发行版和 InstallDir（便于进 WSL 排查）；下次重建需加 -ReplaceDistro。

.EXAMPLE
    .\build\build-docreader-rootfs.ps1 -SourceDir D:\weknora\.src\WeKnora

.EXAMPLE
    .\build\build-docreader-rootfs.ps1 -SourceDir D:\src\WeKnora -ReplaceDistro -KeepDistro
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$SourceDir,

    [string]$WorkDir = "",

    [string]$Distro = "WeKnoraDocreaderBuild",

    [string]$InstallDir = "C:\WSL\WeKnoraDocreaderBuild",

    [string]$PythonVersion = "3.12",

    [string]$PyPiIndex = "https://mirrors.aliyun.com/pypi/simple",

    [string]$UbuntuBaseUrl = "https://cdimage.ubuntu.com/ubuntu-base/releases/22.04/release/ubuntu-base-22.04.5-base-amd64.tar.gz",

    [switch]$ReplaceDistro,

    [switch]$KeepDistro
)

$ErrorActionPreference = "Stop"

function Write-Step([string]$msg) { Write-Host ""; Write-Host "=== $msg ===" -ForegroundColor Cyan }
function Fail([string]$msg) { Write-Host ""; Write-Host "构建失败: $msg" -ForegroundColor Red; exit 1 }

$RepoRoot = Split-Path -Parent $PSScriptRoot
if (-not $WorkDir) { $WorkDir = Join-Path $RepoRoot ".build\docreader" }
$WorkDir = [System.IO.Path]::GetFullPath($WorkDir)
$InstallDir = [System.IO.Path]::GetFullPath($InstallDir)
$startScript = Join-Path $PSScriptRoot "docreader\start.sh"

function Invoke-WslRoot([string]$Command, [string]$What) {
    Write-Host "  [wsl] $What"
    & wsl.exe -d $Distro -u root -- bash -lc $Command
    if ($LASTEXITCODE -ne 0) { Fail "$What 失败（wsl 退出码 $LASTEXITCODE）" }
}

function Quote-Bash([string]$Value) {
    return "'" + $Value.Replace("'", "'\''") + "'"
}

function Convert-ToWslPath([string]$WindowsPath) {
    $full = [System.IO.Path]::GetFullPath($WindowsPath)
    if ($full.StartsWith("\\")) { throw "不支持 UNC 路径: $full" }
    $drive = $full.Substring(0, 1).ToLowerInvariant()
    $rest = $full.Substring(2).Replace('\', '/')
    return "/mnt/$drive$rest"
}

# ---------------------------------------------------------------- 0. 参数检查
Write-Step "0/7 检查参数与环境"

if (-not (Test-Path (Join-Path $SourceDir "docreader\pyproject.toml"))) {
    Fail "SourceDir 不像 WeKnora 源码根目录（缺 docreader\pyproject.toml）: $SourceDir"
}
$SourceDir = (Resolve-Path $SourceDir).Path
if (-not (Test-Path -LiteralPath $startScript)) { Fail "缺启动脚本: $startScript" }
if ([System.IO.Path]::GetPathRoot($InstallDir) -eq $InstallDir) {
    Fail "InstallDir 不能是磁盘根目录: $InstallDir"
}
if ($Distro -eq "WeKnoraDocreader") {
    Fail "Distro 不能用目标机发行版名 WeKnoraDocreader，请用单独的构建名（默认 WeKnoraDocreaderBuild）"
}
if (-not (Get-Command "wsl.exe" -ErrorAction SilentlyContinue)) {
    Fail "找不到 wsl.exe：请先在构建机启用 WSL2"
}
if (-not (Get-Command "curl.exe" -ErrorAction SilentlyContinue)) {
    Fail "找不到 curl.exe：Windows 10/11 自带，或在 PATH 中提供"
}

# 同名发行版 / 目录已存在时，必须显式 -ReplaceDistro 才允许清理重建
$distroExists = $false
$listOut = & wsl.exe --list --quiet 2>$null
if ($LASTEXITCODE -eq 0) {
    $lines = (($listOut -join "`n") -replace "`0", "") -split "`r?`n"
    foreach ($line in $lines) {
        if ($line.Trim() -eq $Distro) { $distroExists = $true }
    }
}
$installDirExists = Test-Path -LiteralPath $InstallDir
if ($distroExists -or $installDirExists) {
    if (-not $ReplaceDistro) {
        Fail "构建发行版或目录已存在（发行版: $Distro / 目录: $InstallDir）。重建请加 -ReplaceDistro（会先 unregister 该发行版并删除该目录）"
    }
    if ($distroExists) {
        Write-Host "  移除已有构建发行版 $Distro"
        & wsl.exe --terminate $Distro 2>$null | Out-Null
        & wsl.exe --unregister $Distro | Out-Null
        if ($LASTEXITCODE -ne 0) { Fail "无法移除已有发行版 $Distro" }
    }
    if ($installDirExists) {
        Remove-Item -LiteralPath $InstallDir -Recurse -Force
    }
}

New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null

# ---------------------------------------------------------------- 1. Ubuntu base
Write-Step "1/7 准备 Ubuntu 22.04 base"
$base = Join-Path $WorkDir "ubuntu-base.tar.gz"
if (-not (Test-Path -LiteralPath $base)) {
    Write-Host "  下载 $UbuntuBaseUrl"
    & curl.exe -L --fail --ssl-no-revoke --max-time 900 -o $base $UbuntuBaseUrl
    if ($LASTEXITCODE -ne 0) { Fail "下载 Ubuntu base 失败: $UbuntuBaseUrl" }
} else {
    Write-Host "  复用已有 $base"
}
if ((Get-Item -LiteralPath $base).Length -lt 1MB) { Fail "Ubuntu base 文件过小，可能下载不完整: $base" }

# ---------------------------------------------------------------- 2. 导入 WSL
Write-Step "2/7 导入临时 WSL2 发行版 $Distro"
New-Item -ItemType Directory -Path (Split-Path -Parent $InstallDir) -Force | Out-Null
& wsl.exe --import $Distro $InstallDir $base --version 2
if ($LASTEXITCODE -ne 0) { Fail "wsl --import 失败（发行版: $Distro，目录: $InstallDir）" }

# ---------------------------------------------------------------- 3. 系统依赖
Write-Step "3/7 安装系统依赖（apt）"
Invoke-WslRoot "export DEBIAN_FRONTEND=noninteractive; apt-get update > /tmp/rootfs-apt.log 2>&1 && apt-get install -y --no-install-recommends python3 python3-venv python3-pip ca-certificates curl antiword libreoffice-writer libreoffice-calc libreoffice-impress openjdk-17-jre-headless libxinerama1 libfontconfig1 libcairo2 libcups2 fonts-noto-cjk >> /tmp/rootfs-apt.log 2>&1 || { tail -40 /tmp/rootfs-apt.log; exit 1; }" "apt install"

# ---------------------------------------------------------------- 4. 源码与依赖
Write-Step "4/7 安装 uv、复制源码并同步 Python 依赖"
Invoke-WslRoot "curl -LsSf https://astral.sh/uv/install.sh -o /tmp/uv-install.sh && env UV_INSTALL_DIR=/usr/local/bin sh /tmp/uv-install.sh > /tmp/rootfs-uv.log 2>&1 || { tail -30 /tmp/rootfs-uv.log; exit 1; }" "安装 uv"

$sourceWsl = Convert-ToWslPath (Join-Path $SourceDir "docreader")
Invoke-WslRoot ("rm -rf /opt/WeKnora/docreader && mkdir -p /opt/WeKnora && cp -r " + (Quote-Bash $sourceWsl) + " /opt/WeKnora/docreader") "复制 docreader 到 /opt/WeKnora/docreader"

$uvCmd = "export PATH=/usr/local/bin:`$PATH; export UV_DEFAULT_INDEX=$(Quote-Bash $PyPiIndex); cd /opt/WeKnora/docreader && (uv python install $PythonVersion && uv sync --locked --no-dev --python $PythonVersion) > /tmp/rootfs-uvsync.log 2>&1 || { tail -40 /tmp/rootfs-uvsync.log; exit 1; }"
Invoke-WslRoot $uvCmd "uv python install $PythonVersion + uv sync"

# ---------------------------------------------------------------- 5. proto 与启动脚本
Write-Step "5/7 生成 proto、写入 start.sh"
Invoke-WslRoot "cd /opt/WeKnora/docreader && PATH=/opt/WeKnora/docreader/.venv/bin:`$PATH bash scripts/generate_proto.sh > /tmp/rootfs-proto.log 2>&1 || { tail -40 /tmp/rootfs-proto.log; exit 1; }" "generate_proto.sh"

$startWsl = Convert-ToWslPath $startScript
Invoke-WslRoot ("cp " + (Quote-Bash $startWsl) + " /opt/WeKnora/docreader/start.sh && chmod 755 /opt/WeKnora/docreader/start.sh") "放入 start.sh"

# ---------------------------------------------------------------- 6. 冒烟测试
Write-Step "6/7 启动冒烟测试（127.0.0.1:50051）"
Invoke-WslRoot "pkill -f '[d]ocreader.main' || true; GRPC_AUTH_TOKEN=build-smoke-test nohup /opt/WeKnora/docreader/start.sh > /tmp/rootfs-docreader.log 2>&1 & sleep 15; if (exec 3<>/dev/tcp/127.0.0.1/50051) 2>/dev/null; then echo 'DOCREADER-PORT-OK'; else echo 'DOCREADER-PORT-FAIL'; tail -40 /tmp/rootfs-docreader.log; exit 1; fi" "启动并探测 50051"
Invoke-WslRoot "pkill -f '[d]ocreader.main' || true; sleep 1" "停止冒烟测试进程"

# ---------------------------------------------------------------- 7. 导出
Write-Step "7/7 导出 rootfs"
$outDir = Join-Path $WorkDir "out"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$tar = Join-Path $outDir "docreader-rootfs.tar"
if (Test-Path -LiteralPath $tar) { Remove-Item -LiteralPath $tar -Force }

& wsl.exe --terminate $Distro 2>$null | Out-Null
Start-Sleep -Seconds 2
& wsl.exe --export $Distro $tar
if ($LASTEXITCODE -ne 0) { Fail "wsl --export 失败" }
if (-not (Test-Path -LiteralPath $tar)) { Fail "没有生成 $tar" }
$sizeMB = [math]::Round((Get-Item -LiteralPath $tar).Length / 1MB, 0)
if ($sizeMB -lt 100) { Fail "导出的 rootfs 过小（$sizeMB MB），不像是完整的发行版" }

if (-not $KeepDistro) {
    & wsl.exe --unregister $Distro | Out-Null
    if (Test-Path -LiteralPath $InstallDir) {
        Remove-Item -LiteralPath $InstallDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    Write-Host "  已清理临时发行版 $Distro"
} else {
    Write-Host "  保留临时发行版 $Distro（-KeepDistro）；下次重建需加 -ReplaceDistro"
}

$msi = Get-ChildItem (Join-Path $WorkDir "wsl.*.msi") -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $msi) {
    Write-Host ""
    Write-Host "提示：未找到 WSL 运行时 MSI。若目标机可能没有 WSL，请把 WSL 3.0.5.0 x64 MSI 放到 $WorkDir\wsl.msi。" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "ROOTFS-READY: $tar（$sizeMB MB）" -ForegroundColor Green
Write-Host "下一步：.\build\build-lite-windows.ps1 -SourceDir $SourceDir -Version v0.9.1"
