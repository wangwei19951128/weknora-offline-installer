#Requires -Version 5.1
<#
.SYNOPSIS
    下载并解压 Windows x64 构建机所需的工具链到仓库的 .tools\ 目录。

.DESCRIPTION
    版本与 v0.9.1 交付包实际使用的工具链一致（见 docs\构建记录-v0.9.1.md）：
      Go 1.27.5、Node 22.24.0、w64devkit 2.12.0（gcc）。
    也可以按 docs\构建手册.md 用 winget / MSYS2 手工安装，二者任选其一。
    本脚本只负责把工具放到 .tools\，不会修改系统 PATH；使用时按构建记录设置 PATH。

.PARAMETER ToolsDir
    工具链目录，默认 <仓库根>\.tools。

.PARAMETER GoVersion
    Go 版本，默认 1.27.5。

.PARAMETER NodeVersion
    Node.js 版本，默认 22.24.0。

.PARAMETER W64DevkitVersion
    w64devkit 版本，默认 2.12.0。

.EXAMPLE
    .\build\fetch-tools.ps1

.EXAMPLE
    .\build\fetch-tools.ps1 -ToolsDir D:\build-tools
#>
[CmdletBinding()]
param(
    [string]$ToolsDir = "",
    [string]$GoVersion = "1.27.5",
    [string]$NodeVersion = "22.24.0",
    [string]$W64DevkitVersion = "2.12.0"
)

$ErrorActionPreference = 'Stop'

if (-not $ToolsDir) {
    $ToolsDir = Join-Path (Split-Path -Parent $PSScriptRoot) ".tools"
}
$ToolsDir = [System.IO.Path]::GetFullPath($ToolsDir)
New-Item -ItemType Directory -Path $ToolsDir -Force | Out-Null

function Get-File([string]$url, [string]$out) {
    if (Test-Path -LiteralPath $out) {
        Write-Host "cached $out"
        return
    }
    Write-Host "downloading $url"
    & curl.exe -L --fail --retry 3 --retry-delay 2 -o $out $url
    if ($LASTEXITCODE -ne 0) { throw "download failed: $url" }
    Write-Host ("  size {0:N0} MB" -f ((Get-Item -LiteralPath $out).Length / 1MB))
}

# Go
$goZip = Join-Path $ToolsDir "go.zip"
Get-File "https://go.dev/dl/go$GoVersion.windows-amd64.zip" $goZip
if (-not (Test-Path (Join-Path $ToolsDir "go\bin\go.exe"))) {
    Write-Host "extracting go"
    Expand-Archive -LiteralPath $goZip -DestinationPath $ToolsDir -Force
}
& (Join-Path $ToolsDir "go\bin\go.exe") version
if ($LASTEXITCODE -ne 0) { throw "go.exe 无法运行" }

# Node.js
$nodeDir = "node-v$NodeVersion-win-x64"
$nodeZip = Join-Path $ToolsDir "node.zip"
Get-File "https://nodejs.org/dist/v$NodeVersion/$nodeDir.zip" $nodeZip
if (-not (Test-Path (Join-Path $ToolsDir "$nodeDir\node.exe"))) {
    Write-Host "extracting node"
    Expand-Archive -LiteralPath $nodeZip -DestinationPath $ToolsDir -Force
}
& (Join-Path $ToolsDir "$nodeDir\node.exe") --version
if ($LASTEXITCODE -ne 0) { throw "node.exe 无法运行" }

# MinGW-w64（w64devkit 自解压包）
# 自解压包内还有一层 w64devkit 目录，实际路径是 .tools\w64devkit\w64devkit\bin\gcc.exe；
# 这里同时兼容平铺布局 .tools\w64devkit\bin\gcc.exe。
$w64Exe = Join-Path $ToolsDir "w64devkit.exe"
Get-File "https://github.com/skeeto/w64devkit/releases/download/v$W64DevkitVersion/w64devkit-x64-$W64DevkitVersion.7z.exe" $w64Exe
$gcc = Join-Path $ToolsDir "w64devkit\w64devkit\bin\gcc.exe"
if (-not (Test-Path -LiteralPath $gcc)) { $gcc = Join-Path $ToolsDir "w64devkit\bin\gcc.exe" }
if (-not (Test-Path -LiteralPath $gcc)) {
    Write-Host "extracting w64devkit"
    Push-Location $ToolsDir
    try {
        & $w64Exe -y "-o$ToolsDir\w64devkit" | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "w64devkit 解压失败（退出码 $LASTEXITCODE）" }
    } finally { Pop-Location }
    $gcc = Join-Path $ToolsDir "w64devkit\w64devkit\bin\gcc.exe"
    if (-not (Test-Path -LiteralPath $gcc)) { $gcc = Join-Path $ToolsDir "w64devkit\bin\gcc.exe" }
}
if (-not (Test-Path -LiteralPath $gcc)) { throw "解压后找不到 gcc.exe（$ToolsDir）" }
& $gcc --version | Select-Object -First 1
if ($LASTEXITCODE -ne 0) { throw "gcc.exe 无法运行" }

Write-Host "TOOLS-READY  $ToolsDir"
