#Requires -Version 5.1
<#
.SYNOPSIS
    构建 WeKnora Lite 的 Windows 离线安装包（无 Docker）。

.DESCRIPTION
    在联网的 Windows x64 构建机上执行：
      1) 校验工具链（go / node / npm / gcc / ISCC）
      2) 构建前端并铺到 <repo>\web
      3) 以 EDITION=lite + CGO 编译 WeKnora-lite.exe
      4) 组装 dist\payload（exe + web + config + migrations/sqlite + 单用户启动脚本）
      5) 调用 Inno Setup 编译 dist\WeKnora-Lite-Setup-<version>.exe

.PARAMETER SourceDir
    WeKnora 源码根目录（含 cmd\server、frontend、config、migrations）。

.PARAMETER Version
    版本号，写进程序"系统信息"页和安装包文件名。默认读 <repo>\VERSION。

.PARAMETER OutDir
    产物目录，默认 <本仓库>\dist。

.PARAMETER SkipFrontend
    跳过前端构建（复用仓库里已有的 web\ 目录，适合反复调后端）。

.PARAMETER SkipInstaller
    只产出 dist\payload，不编译安装器（没有 Inno Setup 时用）。

.EXAMPLE
    .\build\build-lite-windows.ps1 -SourceDir D:\src\WeKnora -Version v0.9.1

.NOTES
    CGO 需要 gcc。推荐 MSYS2 mingw-w64：
      pacman -S mingw-w64-x86_64-gcc
    并把 C:\msys64\mingw64\bin 放进 PATH（注意别和 C:\msys64\usr\bin 里的 link.exe 混用）。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$SourceDir,

    [string]$Version = "",

    [string]$OutDir = "",

    [switch]$SkipFrontend,

    [switch]$SkipInstaller,

    [string]$InnoSetupPath = "",

    [string]$NpmRegistry = ""
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2.0

$RepoRoot   = Split-Path -Parent $PSScriptRoot          # D:\weknora
$InstallerDir = Join-Path $RepoRoot "installer"
if (-not $OutDir) { $OutDir = Join-Path $RepoRoot "dist" }
$PayloadDir = Join-Path $OutDir "payload"

function Write-Step([string]$msg) { Write-Host ""; Write-Host "=== $msg ===" -ForegroundColor Cyan }
function Write-Ok([string]$msg)   { Write-Host "  [OK] $msg" -ForegroundColor Green }
function Write-Warn2([string]$msg){ Write-Host "  [!!] $msg" -ForegroundColor Yellow }
function Fail([string]$msg)       { Write-Host ""; Write-Host "构建失败: $msg" -ForegroundColor Red; exit 1 }

function Require-Command([string]$name, [string]$hint) {
    $cmd = Get-Command $name -ErrorAction SilentlyContinue
    if (-not $cmd) { Fail "找不到 $name。$hint" }
    return $cmd.Source
}

function Invoke-Native([string]$exe, [string[]]$arguments, [string]$workDir) {
    Push-Location $workDir
    try {
        & $exe @arguments
        $code = $LASTEXITCODE
        if ($code -ne 0) { Fail "$exe 退出码 $code（工作目录: $workDir）" }
    } finally {
        Pop-Location
    }
}

# ---------------------------------------------------------------- 0. 参数检查
Write-Step "0/6 检查参数与工具链"

if (-not (Test-Path (Join-Path $SourceDir "cmd\server\main.go"))) {
    Fail "SourceDir 不像 WeKnora 源码根目录：$SourceDir（应包含 cmd\server\main.go）"
}
$SourceDir = (Resolve-Path $SourceDir).Path

if (-not $Version) {
    $versionFile = Join-Path $SourceDir "VERSION"
    if (Test-Path $versionFile) {
        $Version = ([System.IO.File]::ReadAllText($versionFile, [System.Text.Encoding]::UTF8)).Trim()
        $Version = $Version.TrimStart([char]0xFEFF)   # 去掉可能的 BOM
    }
    else { $Version = "0.0.0-dev" }
}
if ($Version -notmatch '^[A-Za-z0-9._-]+$') { Fail "Version 含非法字符: $Version" }

$go   = Require-Command "go"   "安装 Go 1.26+：https://go.dev/dl/ （文档要求 1.26）"
$node = Require-Command "node" "安装 Node.js 22 LTS+：https://nodejs.org/"
$npm  = Require-Command "npm"  "Node.js 自带 npm；若缺失请重装 Node.js"

$goVersion = (& go version) -join " "
Write-Ok "go   : $goVersion"
Write-Ok "node : $(& node --version)  npm: $(& npm --version)"

# CGO 编译器
$gcc = Get-Command "gcc" -ErrorAction SilentlyContinue
if (-not $gcc) {
    Fail @"
找不到 gcc。sqlite 驱动（mattn/go-sqlite3）需要 CGO + C 编译器。
推荐安装 MSYS2 后执行：
  pacman -S --needed base-devel mingw-w64-x86_64-gcc
然后把 C:\msys64\mingw64\bin 加入 PATH，重开终端再做构建。
"@
}
Write-Ok "gcc  : $($gcc.Source)"

$env:CGO_ENABLED = "1"
$env:CC = "gcc"

# 前端依赖
if (-not $SkipFrontend) {
    if (-not (Test-Path (Join-Path $SourceDir "frontend\package.json"))) {
        Fail "找不到 frontend\package.json；若只想编后端，请加 -SkipFrontend 并确保 web\ 已存在"
    }
}

# ---------------------------------------------------------------- 1. 目录
Write-Step "1/6 准备输出目录"
if (Test-Path $PayloadDir) { Remove-Item $PayloadDir -Recurse -Force }
New-Item -ItemType Directory -Path $PayloadDir -Force | Out-Null
Write-Ok "payload: $PayloadDir"

# ---------------------------------------------------------------- 2. 前端
if ($SkipFrontend) {
    Write-Step "2/6 跳过前端构建（-SkipFrontend）"
    if (-not (Test-Path (Join-Path $SourceDir "web\index.html"))) {
        Fail "跳过前端但 $SourceDir\web\index.html 不存在，安装包会白屏"
    }
} else {
    Write-Step "2/6 构建前端（npm ci + npm run build）"
    $frontend = Join-Path $SourceDir "frontend"
    if ($NpmRegistry) {
        Write-Ok "使用镜像源: $NpmRegistry"
        Invoke-Native $npm @("ci", "--prefer-offline", "--no-audit", "--no-fund", "--registry=$NpmRegistry") $frontend
    } else {
        Invoke-Native $npm @("ci", "--prefer-offline", "--no-audit", "--no-fund") $frontend
    }
    Invoke-Native $npm @("run", "build") $frontend

    $dist = Join-Path $frontend "dist"
    if (-not (Test-Path (Join-Path $dist "index.html"))) { Fail "前端构建没有产出 index.html：$dist" }

    $web = Join-Path $SourceDir "web"
    if (Test-Path $web) { Remove-Item $web -Recurse -Force }
    Copy-Item $dist $web -Recurse
    Write-Ok "前端已铺到 $web"
}

# ---------------------------------------------------------------- 3. 编译
Write-Step "3/6 编译 WeKnora-lite.exe（EDITION=lite，CGO）"

$commit = "unknown"
Push-Location $SourceDir
try {
    $gitOut = & git rev-parse --short HEAD 2>$null
    if ($LASTEXITCODE -eq 0 -and $gitOut) { $commit = ($gitOut -join "").Trim() }
} catch { }
Pop-Location

$buildTime = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd HH:mm:ss 'UTC'")
$goVersionRaw = (& go version) -join " "

# 与官方 scripts/get_version.sh ldflags 保持一致；BuildTime 含空格，必须用单引号包住
$ldflags = @(
    "-w", "-s",
    "-X 'github.com/Tencent/WeKnora/internal/handler.Version=$Version'",
    "-X 'github.com/Tencent/WeKnora/internal/handler.Edition=lite'",
    "-X 'github.com/Tencent/WeKnora/internal/handler.CommitID=$commit'",
    "-X 'github.com/Tencent/WeKnora/internal/handler.BuildTime=$buildTime'",
    "-X 'github.com/Tencent/WeKnora/internal/handler.GoVersion=$goVersionRaw'",
    "-X 'google.golang.org/protobuf/reflect/protoregistry.conflictPolicy=warn'"
) -join " "

$binOut = Join-Path $OutDir "WeKnora-lite.exe"
$env:EDITION = "lite"

# sqlite-vec 的 cgo 包 #include "sqlite3.h"，而 Go 的 sqlite 驱动只提供
# sqlite3-binding.h；这里复制一份并加进 include 路径，否则 Windows 上编译不过。
$cgoFlags = "-Wno-deprecated-declarations"
if ($env:GOMODCACHE) {
    $hdr = Get-ChildItem (Join-Path $env:GOMODCACHE "github.com\mattn") -Recurse -Filter "sqlite3-binding.h" `
        -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($hdr) {
        $incDir = Join-Path $OutDir "sqlite-include"
        New-Item -ItemType Directory -Path $incDir -Force | Out-Null
        Copy-Item $hdr.FullName (Join-Path $incDir "sqlite3.h") -Force
        $cgoFlags += " -I$($incDir.Replace('\','/'))"
        Write-Ok "sqlite3.h -> $incDir"
    }
}
$env:CGO_CFLAGS = $cgoFlags

Push-Location $SourceDir
try {
    Write-Host "  go build -tags `"sqlite_fts5`" ..."
    & go build -tags "sqlite_fts5" -ldflags="$ldflags" -buildvcs=false -o "$binOut" ./cmd/server
    if ($LASTEXITCODE -ne 0) { Fail "go build 失败（退出码 $LASTEXITCODE）" }
} finally {
    Pop-Location
}

if (-not (Test-Path $binOut)) { Fail "没有生成 $binOut" }
$sizeMB = [math]::Round((Get-Item $binOut).Length / 1MB, 1)
Write-Ok "WeKnora-lite.exe  $sizeMB MB"

# ---------------------------------------------------------------- 4. payload
Write-Step "4/6 组装 payload"

Copy-Item $binOut (Join-Path $PayloadDir "WeKnora-lite.exe")
Copy-Item (Join-Path $SourceDir "web") (Join-Path $PayloadDir "web") -Recurse

# gojieba 的默认词典路径来自编译期源码路径（runtime.Caller），换机器必然不存在；
# 把词典随包带上，运行期由 user-start.ps1 通过 JIEBA_DICT_DIR 指过来。
$jiebaDict = ""
Push-Location $SourceDir
try {
    $modDir = (& go list -m -f '{{.Dir}}' github.com/yanyiwu/gojieba 2>$null)
    if ($LASTEXITCODE -eq 0 -and $modDir) {
        $candidate = Join-Path $modDir.Trim() "deps\cppjieba\dict"
        if (Test-Path $candidate) { $jiebaDict = $candidate }
    }
} finally { Pop-Location }
if (-not $jiebaDict) {
    $modRoot = if ($env:GOMODCACHE) { $env:GOMODCACHE } else { Join-Path $RepoRoot ".tools\gopath\pkg\mod" }
    $candidate = Get-ChildItem (Join-Path $modRoot "github.com\yanyiwu") -Directory -Filter "gojieba@*" -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | Select-Object -First 1
    if ($candidate) { $jiebaDict = Join-Path $candidate.FullName "deps\cppjieba\dict" }
}
if ($jiebaDict -and (Test-Path $jiebaDict)) {
    Copy-Item $jiebaDict (Join-Path $PayloadDir "dict") -Recurse -Force
    Write-Ok "分词词典已加入 payload（dict\，$(Get-ChildItem (Join-Path $PayloadDir 'dict') -Recurse -File | Measure-Object).Count 个文件）"
} else {
    Fail "找不到 gojieba 词典目录（deps\cppjieba\dict），装出来的包会在启动时 panic"
}

if (-not (Test-Path (Join-Path $SourceDir "config"))) { Fail "源码缺 config\ 目录（提示词/内置 Agent/模型目录都在这）" }
Copy-Item (Join-Path $SourceDir "config") (Join-Path $PayloadDir "config") -Recurse

$sqliteMig = Join-Path $SourceDir "migrations\sqlite"
if (-not (Test-Path $sqliteMig)) { Fail "源码缺 migrations\sqlite（SQLite 建表迁移，缺了服务起不来）" }
New-Item -ItemType Directory -Path (Join-Path $PayloadDir "migrations\sqlite") -Force | Out-Null
Copy-Item (Join-Path $sqliteMig "*") (Join-Path $PayloadDir "migrations\sqlite") -Recurse

# 可选：docreader 的 WSL 根文件系统 + WSL 运行时 MSI（没有就出不含解析能力的包）
$docreaderRootfs = Join-Path $RepoRoot ".build\docreader\out\docreader-rootfs.tar"
$docreaderMsi = Join-Path $RepoRoot ".build\docreader\wsl.msi"
if (-not (Test-Path $docreaderMsi)) {
    $candidate = Get-ChildItem (Join-Path $RepoRoot ".build\docreader") -Filter "wsl.*.msi" -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($candidate) { $docreaderMsi = $candidate.FullName }
}
if (Test-Path $docreaderRootfs) {
    $drDir = Join-Path $PayloadDir "docreader"
    New-Item -ItemType Directory -Path $drDir -Force | Out-Null
    Copy-Item $docreaderRootfs (Join-Path $drDir "rootfs.tar") -Force
    if (Test-Path $docreaderMsi) {
        Copy-Item $docreaderMsi (Join-Path $drDir "wsl.msi") -Force
        Write-Ok "docreader payload 已加入（rootfs + wsl.msi）"
    } else {
        Write-Warn2 "找到 docreader rootfs 但缺 wsl.msi，目标机需预装 WSL"
    }
} else {
    Write-Warn2 "未找到 docreader rootfs，本次安装包不含 PDF/Office 解析能力"
}

# 可选：DSH 插件（安装到 ProgramData，供目标机从本地目录安装）
$pluginSrc = Join-Path $RepoRoot "dsh-plugin"
if (Test-Path (Join-Path $pluginSrc "package.json")) {
    $pluginDst = Join-Path $PayloadDir "plugin\weknora"
    New-Item -ItemType Directory -Path $pluginDst -Force | Out-Null
    Copy-Item (Join-Path $pluginSrc "*") $pluginDst -Recurse -Force
    Get-ChildItem $pluginDst -Directory -Filter "node_modules" -ErrorAction SilentlyContinue |
        Remove-Item -Recurse -Force
    Write-Ok "DSH 插件已加入 payload（plugin\weknora）"
} else {
    Write-Warn2 "未找到 dsh-plugin，安装包不含 DSH 插件"
}

# 可选：MCP 接入 bundle 模板（只发模板，真实 patch 含每用户 token，由 mcp-endpoint.ps1 渲染）
$mcpSrc = Join-Path $RepoRoot "mcp-bundle\weknora-mcp"
if (Test-Path (Join-Path $mcpSrc "package.json")) {
    $mcpDst = Join-Path $PayloadDir "plugin\weknora-mcp"
    New-Item -ItemType Directory -Path $mcpDst -Force | Out-Null
    Copy-Item (Join-Path $mcpSrc "*") $mcpDst -Recurse -Force
    Remove-Item (Join-Path $mcpDst "cordis.patch.yml") -Force -ErrorAction SilentlyContinue
    Write-Ok "MCP 接入 bundle 模板已加入 payload（plugin\weknora-mcp）"
} else {
    Write-Warn2 "未找到 mcp-bundle，安装包不含 MCP 接入 bundle"
}

# 可选：预置模型（构建时放了才会生效）
$builtinModels = Join-Path $InstallerDir "config\builtin_models.yaml"
if (Test-Path $builtinModels) {
    $content = Get-Content $builtinModels -Raw
    if ($content -notmatch '(?m)^\s*builtin_models:\s*\[\s*\]\s*$') {
        Copy-Item $builtinModels (Join-Path $PayloadDir "config\builtin_models.yaml") -Force
        Write-Ok "已预置 config\builtin_models.yaml"
    }
}

# 单用户启动脚本
# 目标机用 Windows PowerShell 5.1 执行这些脚本：没有 BOM 的 UTF-8 会被按 ANSI 解析，
# 中文注释/提示会乱码，甚至导致语法错误。这里直接卡住。
foreach ($ps in Get-ChildItem (Join-Path $InstallerDir "scripts") -Filter *.ps1) {
    $bytes = [System.IO.File]::ReadAllBytes($ps.FullName)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    if (-not $hasBom) {
        Write-Warn2 "$($ps.Name) 缺少 BOM，自动补写（编辑器里建议统一存为 UTF-8 with BOM）"
        $text = [System.IO.File]::ReadAllText($ps.FullName, [System.Text.Encoding]::UTF8)
        [System.IO.File]::WriteAllText($ps.FullName, $text, (New-Object System.Text.UTF8Encoding($true)))
    }
}

Copy-Item (Join-Path $InstallerDir "scripts") (Join-Path $PayloadDir "scripts") -Recurse

# 许可与说明（MIT 要求保留版权声明）
foreach ($f in @("LICENSE", "VERSION")) {
    $p = Join-Path $SourceDir $f
    if (Test-Path $p) { Copy-Item $p (Join-Path $PayloadDir $f) }
}
$liteDoc = Join-Path $SourceDir "docs\LITE.md"
if (Test-Path $liteDoc) { Copy-Item $liteDoc (Join-Path $PayloadDir "README-LITE.md") }
Set-Content -Path (Join-Path $PayloadDir "BUILD-INFO.txt") -Encoding UTF8 -Value @(
    "WeKnora Lite (Windows offline package)"
    "Version   : $Version"
    "Commit    : $commit"
    "BuildTime : $buildTime"
    "Go        : $goVersionRaw"
    "Builder   : build-lite-windows.ps1"
)

Write-Ok "payload 就绪（$(Get-ChildItem $PayloadDir | Measure-Object).Count 个顶层条目）"

# ---------------------------------------------------------------- 5. 安装器
if ($SkipInstaller) {
    Write-Step "5/6 跳过安装器编译（-SkipInstaller）"
    Write-Host "  payload 位于: $PayloadDir"
    exit 0
}

Write-Step "5/6 编译 Inno Setup 安装器"

if (-not $InnoSetupPath) {
    $candidates = @()
    if (${env:ProgramFiles(x86)}) { $candidates += (Join-Path ${env:ProgramFiles(x86)} "Inno Setup 6\ISCC.exe") }
    if ($env:ProgramFiles)        { $candidates += (Join-Path $env:ProgramFiles "Inno Setup 6\ISCC.exe") }
    $candidates = @($candidates | Where-Object { Test-Path $_ })
    if ($candidates.Count -gt 0) { $InnoSetupPath = $candidates[0] }
    else {
        $isc = Get-Command "ISCC.exe" -ErrorAction SilentlyContinue
        if ($isc) { $InnoSetupPath = $isc.Source }
    }
}
if (-not $InnoSetupPath -or -not (Test-Path $InnoSetupPath)) {
    Fail @"
找不到 ISCC.exe（Inno Setup 6 编译器）。
安装：https://jrsoftware.org/isdl.php
或用 -InnoSetupPath "C:\Program Files (x86)\Inno Setup 6\ISCC.exe"
只想先产出 payload 的话，加 -SkipInstaller。
"@
}
Write-Ok "ISCC: $InnoSetupPath"

$issFile = Join-Path $InstallerDir "weknora-lite.iss"

# 把构建参数写成 ISPP include，避免 /D 参数在路径含空格时的引号转义问题
$definesFile = Join-Path $InstallerDir "build-defines.iss"
$versionNumber = $Version -replace '^[vV]', ''   # Inno 的 AppVersion 需要纯数字（用于版本比较）
$defines = @(
    "; 由 build\build-lite-windows.ps1 自动生成，每次构建覆盖",
    "#define AppVersion    `"$versionNumber`"",
    "#define AppVersionTag `"$Version`"",
    "#define PayloadDir    `"$($PayloadDir.Replace('\','/'))`"",
    "#define OutputDir     `"$($OutDir.Replace('\','/'))`""
) -join "`r`n"
[System.IO.File]::WriteAllText($definesFile, $defines, (New-Object System.Text.UTF8Encoding($false)))

Invoke-Native $InnoSetupPath @($issFile) $InstallerDir

$setup = Join-Path $OutDir ("WeKnora-Lite-Setup-{0}.exe" -f $Version)
if (-not (Test-Path $setup)) {
    $found = Get-ChildItem $OutDir -Filter "WeKnora-Lite-Setup-*.exe" | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($found) { $setup = $found.FullName } else { Fail "安装器没有生成到 $OutDir" }
}

$hash = (Get-FileHash $setup -Algorithm SHA256).Hash.ToLower()
Set-Content -Path "$setup.sha256" -Encoding ASCII -Value ("{0}  {1}" -f $hash, (Split-Path $setup -Leaf))

Write-Step "6/6 完成"
Write-Ok "安装包: $setup"
Write-Ok "大小  : $([math]::Round((Get-Item $setup).Length / 1MB, 1)) MB"
Write-Ok "SHA256: $hash"
Write-Host ""
Write-Host "下一步：在干净虚拟机里试装，按 docs\方案设计.md 第 11 节逐项验证。" -ForegroundColor Cyan
