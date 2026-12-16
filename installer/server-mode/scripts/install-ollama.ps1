#Requires -Version 5.1
<#
.SYNOPSIS
    （可选）把 Ollama 注册成 Windows 服务，并指向离线模型目录。

.DESCRIPTION
    前提：<InstallDir>\ollama\ollama.exe 存在（从已安装 Ollama 的机器整体拷贝安装目录，
    或解包 OllamaSetup.exe 得到），并且 <ModelDir> 里已有离线模型。

    离线准备（在联网机器上）：
        set OLLAMA_MODELS=D:\ollama-models
        ollama pull qwen2.5:7b
        ollama pull bge-m3
        :: 然后把 D:\ollama-models 整个目录拷到目标机
    拷 Ollama 程序目录：C:\Users\<你>\AppData\Local\Programs\Ollama
    （新版 Ollama 的 runner 在 lib\ollama\runners 下，必须一起拷）

.EXAMPLE
    .\install-ollama.ps1 -InstallDir "C:\Program Files\WeKnora Lite" -DataDir "C:\ProgramData\WeKnora" -ModelDir D:\ollama-models
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InstallDir,
    [Parameter(Mandatory = $true)][string]$DataDir,
    [string]$ModelDir = "",
    [string]$OllamaDir = "",
    [string]$ServiceId = "WeKnoraOllama",
    [string]$ServiceName = "WeKnora Ollama",
    [int]$Port = 11434
)

$ErrorActionPreference = "Stop"
$InstallDir = $InstallDir.TrimEnd('\')
$DataDir = $DataDir.TrimEnd('\')
if (-not $OllamaDir) { $OllamaDir = Join-Path $InstallDir "ollama" }
if (-not $ModelDir) { $ModelDir = Join-Path $DataDir "ollama-models" }

function Die([string]$m) { Write-Host "[WeKnora][错误] $m" -ForegroundColor Red; exit 1 }

if (-not (Test-Path (Join-Path $OllamaDir "ollama.exe"))) {
    Die "找不到 $OllamaDir\ollama.exe。请先把 Ollama 程序目录整体拷到 $OllamaDir。"
}
if (-not (Test-Path $ModelDir)) { New-Item -ItemType Directory -Path $ModelDir -Force | Out-Null }

$winswSrc = Join-Path $InstallDir "service\WeKnoraLite.exe"
if (-not (Test-Path $winswSrc)) { Die "缺少 WinSW 服务壳：$winswSrc" }
$winsw = Join-Path $InstallDir "service\WeKnoraOllama.exe"
if (-not (Test-Path $winsw)) { Copy-Item $winswSrc $winsw -Force }

$xml = @"
<service>
  <id>$ServiceId</id>
  <name>$ServiceName</name>
  <description>Ollama 本地模型服务（仅供 WeKnora 使用，监听 127.0.0.1:$Port）</description>
  <executable>$OllamaDir\ollama.exe</executable>
  <arguments>serve</arguments>
  <workingdirectory>$OllamaDir</workingdirectory>
  <startmode>Automatic</startmode>
  <delayedAutoStart>true</delayedAutoStart>
  <onfailure action="restart" delay="10 sec"/>
  <stoptimeout>15 sec</stoptimeout>
  <logpath>$DataDir\logs</logpath>
  <log mode="roll-by-size">
    <sizeThreshold>10240</sizeThreshold>
    <keepFiles>4</keepFiles>
  </log>
  <env name="OLLAMA_MODELS" value="$ModelDir"/>
  <env name="OLLAMA_HOST" value="127.0.0.1:$Port"/>
  <env name="OLLAMA_KEEP_ALIVE" value="30m"/>
</service>
"@
$xmlPath = Join-Path $InstallDir "service\WeKnoraOllama.xml"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($xmlPath, $xml, $utf8NoBom)

Get-Service -Name $ServiceId -ErrorAction SilentlyContinue | ForEach-Object {
    & $winsw stop 2>&1 | Out-Null
    Start-Sleep -Seconds 2
    & $winsw uninstall 2>&1 | Out-Null
    Start-Sleep -Seconds 1
}

& $winsw install 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { Die "Ollama 服务注册失败（退出码 $LASTEXITCODE）" }
& $winsw start 2>&1 | Out-Null

Write-Host "[WeKnora] 等待 Ollama 就绪..."
$ok = $false
$deadline = (Get-Date).AddSeconds(90)
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 2
    try {
        $r = Invoke-WebRequest -Uri "http://127.0.0.1:$Port/api/tags" -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop
        if ($r.StatusCode -eq 200) { $ok = $true; break }
    } catch { }
}

if ($ok) {
    Write-Host "[WeKnora] Ollama 已就绪：http://127.0.0.1:$Port" -ForegroundColor Green
    Write-Host "[WeKnora] 已在 .env.lite 里把 OLLAMA_BASE_URL 指向它；到界面「设置 → 模型」填模型名与维度即可。"
} else {
    Write-Host "[WeKnora][警告] Ollama 未在 90s 内就绪，请查看 $DataDir\logs" -ForegroundColor Yellow
    Write-Host "常见原因：拷来的目录缺 lib\runners；或模型目录权限不足（服务以 LocalSystem 运行）。"
    exit 1
}
