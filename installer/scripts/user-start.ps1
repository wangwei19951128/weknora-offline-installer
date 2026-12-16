#Requires -Version 5.1
<#
.SYNOPSIS
    WeKnora Lite 无头启动器（每个 Windows 账号一份实例，不弹窗、不开页面）。

.DESCRIPTION
    由 DSH 插件或"维护"快捷方式调用，用当前 Windows 用户身份运行：
      1. 首次运行：在 %LOCALAPPDATA%\WeKnora Lite 下建实例（默认数据目录 data\），随机密钥
      2. 后台隐藏启动 WeKnora-lite.exe（只听 127.0.0.1）
      3. 等 /health 就绪
      4. 静默开户：注册本地账号 + 建 API Key（provision.ps1，幂等）
      5. 预置模型（model-config.ps1，读 models.defaults.json）
    维护页仍可用：-OpenMaintenance 会在浏览器打开 http://127.0.0.1:<port>/。

.PARAMETER DataDir
    指定数据目录（默认 %LOCALAPPDATA%\WeKnora Lite\data）。IT/插件可覆盖。

.PARAMETER NoAutostart
    不创建"登录后自动启动"项（由 DSH 负责拉起时用）。

.PARAMETER OpenMaintenance
    就绪后打开本机维护页（仅 IT 排障用，不建快捷方式）。
#>
[CmdletBinding()]
param(
    [string]$DataDir = "",
    [string]$AppDir = "",
    [switch]$NoAutostart,
    [switch]$OpenMaintenance,
    [switch]$Quiet
)

$ErrorActionPreference = "Stop"
$scriptDir = $PSScriptRoot
. (Join-Path $scriptDir "_common.ps1")

if ($AppDir) { $appDir = $AppDir } else { $appDir = Split-Path -Parent $scriptDir }
$exe = Join-Path $appDir "WeKnora-lite.exe"
$logDir = Join-Path (Get-WkRoot) "logs"
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
$bootLog = Join-Path $logDir "bootstrap.log"

function Log([string]$m) {
    $line = "{0}  {1}" -f (Get-Date).ToString("s"), $m
    try { Add-Content -Path $bootLog -Value $line -Encoding UTF8 } catch { }
    if (-not $Quiet) { Write-Host "[WeKnora] $m" }
}

function Set-WkStartup([bool]$enable) {
    $startup = [Environment]::GetFolderPath("Startup")
    if (-not $startup) { return }
    $lnk = Join-Path $startup "WeKnora Lite.lnk"
    if ($enable) {
        try {
            $ws = New-Object -ComObject WScript.Shell
            $s = $ws.CreateShortcut($lnk)
            $s.TargetPath = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
            $s.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$scriptDir\user-start.ps1`" -Quiet"
            $s.WorkingDirectory = $scriptDir
            $s.IconLocation = "$exe,0"
            $s.Save()
        } catch { Log "创建自启项失败：$($_.Exception.Message)" }
    } elseif (Test-Path $lnk) {
        Remove-Item $lnk -Force -ErrorAction SilentlyContinue
    }
}

function Write-WkEnvFile([string]$dataDir, [int]$port, [string]$adminEmail) {
    $envFile = Get-WkEnvFile
    $aesKey = ""
    $jwtSecret = ""
    if (Test-Path $envFile) {
        $old = [System.IO.File]::ReadAllText($envFile, [System.Text.Encoding]::UTF8)
        if ($old -match '(?m)^SYSTEM_AES_KEY=([0-9a-fA-F]{32})\s*$') { $aesKey = $Matches[1] }
        if ($old -match '(?m)^JWT_SECRET=([0-9A-Za-z/_+=-]{16,})\s*$')   { $jwtSecret = $Matches[1] }
    }
    if (-not $aesKey)    { $aesKey = New-WkHex 16 }
    if (-not $jwtSecret) { $jwtSecret = New-WkHex 32 }

    $tplPath = Join-Path $scriptDir ".env.lite.template"
    if (-not (Test-Path $tplPath)) { throw "缺少配置模板：$tplPath" }
    $tpl = [System.IO.File]::ReadAllText($tplPath, [System.Text.Encoding]::UTF8)

    $content = $tpl.Replace('@@DATA_DIR@@', $dataDir.Replace('\', '/'))
    $content = $content.Replace('@@PORT@@', "$port")
    $content = $content.Replace('@@AES_KEY@@', $aesKey)
    $content = $content.Replace('@@JWT_SECRET@@', $jwtSecret)
    $content = $content.Replace('@@ADMIN_EMAIL@@', $adminEmail)
    $content = $content.Replace('@@OLLAMA_URL@@', 'http://127.0.0.1:11434')
    $content = $content.Replace('@@ROOT@@', (Get-WkRoot).Replace('\', '/'))

    [System.IO.File]::WriteAllText($envFile, $content, (New-Object System.Text.UTF8Encoding($false)))
    return $envFile
}

function Initialize-WkModels {
    $yaml = Join-Path (Get-WkRoot) "builtin_models.yaml"
    if (Test-Path $yaml) { return }
    $defaults = Join-Path $scriptDir "models.defaults.json"
    if (-not (Test-Path $defaults)) { return }

    $d = $null
    try { $d = Get-Content $defaults -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return }
    if (-not $d.chatModel -and -not $d.embeddingModel) {
        Log "models.defaults.json 未填模型名，跳过预置"
        return
    }
    try {
        & (Join-Path $scriptDir "model-config.ps1") `
            -Endpoint $d.endpoint -Protocol $d.protocol `
            -ChatModel $d.chatModel -EmbeddingModel $d.embeddingModel `
            -EmbeddingDim ([int]$d.embeddingDim) -VlmModel $d.vlmModel `
            -ApiKey $d.apiKey -OutFile $yaml | Out-Null
        if ($LASTEXITCODE -ne 0) { Log "模型预置失败（检查推理服务与模型名）" }
        else { Log "模型预置完成" }
    } catch { Log "模型预置异常：$($_.Exception.Message)" }
}

function Start-WkServer($instance, [string]$envFile) {
    $dataDir = $instance.dataDir
    foreach ($sub in @("db", "files", "logs", "backups")) {
        foreach ($base in @($dataDir, (Get-WkRoot))) {
            $p = Join-Path $base $sub
            if (-not (Test-Path $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
        }
    }
    $stdout = Join-Path (Get-WkRoot) "logs\server-out.log"
    $stderr = Join-Path (Get-WkRoot) "logs\server-err.log"

    $env:ENV_FILE = $envFile
    # 分词词典随包放在 <appDir>\dict；不设这个变量，gojieba 会去找编译机的源码路径（别的机器不存在）
    $jiebaDict = Join-Path $appDir "dict"
    if (Test-Path $jiebaDict) { $env:JIEBA_DICT_DIR = $jiebaDict }
    $proc = Start-Process -FilePath $exe -WorkingDirectory $appDir -WindowStyle Hidden -PassThru `
        -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    $proc.Id | Set-Content -Path (Get-WkPidFile) -Encoding ASCII
    return $proc
}

function Wait-WkHealthy([int]$port, [int]$timeoutSec = 120) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        if (Test-WkHealthy $port) { return $true }
        Start-Sleep -Seconds 2
    }
    return $false
}

function Test-WkTcp([int]$port) {
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $task = $client.ConnectAsync('127.0.0.1', $port)
        $ok = $task.Wait(1200) -and $client.Connected
        $client.Close()
        return $ok
    } catch { return $false }
}

function Ensure-WkDocreader {
    # docreader 是 PDF/Office 的解析依赖；装过才拉起，没装就跳过（PDF 会解析失败）
    $wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
    if (-not (Test-Path $wsl)) { return }
    # 先把 token 写进环境：无论 docreader 是否已在跑，之后启动的 WeKnora 都必须带上它
    $tokenFile = Join-Path $env:ProgramData 'WeKnora\docreader-token.txt'
    $token = ''
    if (Test-Path $tokenFile) { $token = (Get-Content $tokenFile -Raw).Trim() }
    if ($token) {
        $env:GRPC_AUTH_TOKEN = $token
        $env:WSLENV = if ($env:WSLENV) { "$($env:WSLENV):GRPC_AUTH_TOKEN" } else { 'GRPC_AUTH_TOKEN' }
    }
    if (Test-WkTcp 50051) { return }
    $distros = & $wsl -l -q 2>$null
    if (-not ($distros -match 'WeKnoraDocreader')) { Log 'docreader 未安装，跳过'; return }
    if (-not $token) { Log 'docreader 缺少 token（安装未完成），跳过'; return }
    Log '启动 docreader'
    & $wsl -d 'WeKnoraDocreader' -u root -- test -f /opt/WeKnora/run.sh 2>$null | Out-Null
    $entry = if ($LASTEXITCODE -eq 0) { '/opt/WeKnora/run.sh' } else { '/opt/WeKnora/docreader/start.sh' }
    Start-Process -FilePath $wsl -ArgumentList '-d', 'WeKnoraDocreader', '-u', 'root', '--', $entry -WindowStyle Hidden
    for ($i = 0; $i -lt 45; $i++) {
        Start-Sleep -Seconds 2
        if (Test-WkTcp 50051) { Log 'docreader 已就绪'; return }
    }
    Log 'docreader 未在 90 秒内就绪（PDF 解析会失败）'
}

function Invoke-WkProvision([int]$port) {
    try {
        & (Join-Path $scriptDir "provision.ps1") -BaseUrl "http://127.0.0.1:$port" | Out-Null
        if ($LASTEXITCODE -ne 0) { Log "自动开户失败，稍后可用维护页手工检查" }
        else { Log "自动开户就绪" }
    } catch { Log "自动开户异常：$($_.Exception.Message)" }
}

function Invoke-WkMcpBundle([int]$port) {
    # 只读 MCP 端点 + DSH 侧 bundle 模板；失败不影响 WeKnora 启动
    try {
        & (Join-Path $scriptDir "mcp-endpoint.ps1") -Port $port | Out-Null
        Log "MCP 接入 bundle 已就绪（%LOCALAPPDATA%\WeKnora Lite\mcp-bundle\weknora-mcp）"
    } catch { Log "MCP 接入准备异常：$($_.Exception.Message)" }
}

# ---------------------------------------------------------------- 0. 安装完整性
if (-not (Test-Path $exe)) {
    Log "安装不完整：找不到 $exe"
    exit 1
}

$instance = Read-WkInstance

# 升级后安装位置可能变化
if ($instance -and $instance.appDir -ne $appDir) {
    $old = Get-WkServerProcess $instance
    if ($old) { try { Stop-Process -Id $old.Id -Force } catch { } }
    $instance.appDir = $appDir
    Save-WkInstance $instance
}

# ---------------------------------------------------------------- 1. 已在运行
if ($instance -and $instance.port -and (Test-WkHealthy ([int]$instance.port))) {
    Log "实例已在运行（端口 $($instance.port)）"
    Invoke-WkProvision ([int]$instance.port)
    Invoke-WkMcpBundle ([int]$instance.port)
    if ($OpenMaintenance) { Start-Process ("http://127.0.0.1:$($instance.port)/") }
    exit 0
}

if ($instance) {
    $stale = Get-WkServerProcess $instance
    if ($stale) { try { Stop-Process -Id $stale.Id -Force } catch { }; Start-Sleep -Milliseconds 800 }
}

# ---------------------------------------------------------------- 2. 首次初始化（静默）
if (-not $instance) {
    $root = Get-WkRoot
    if (-not (Test-Path $root)) { New-Item -ItemType Directory -Path $root -Force | Out-Null }
    # 用户先用「更改数据目录」选过位置时，首次初始化直接建在那里
    if (-not $DataDir) {
        $prefsFile = Join-Path $root "prefs.json"
        if (Test-Path $prefsFile) {
            try {
                $prefs = Get-Content $prefsFile -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($prefs.dataDir) { $DataDir = [string]$prefs.dataDir }
            } catch { }
        }
    }
    if (-not $DataDir) { $DataDir = Join-Path $root "data" }

    $userPart = ($env:USERNAME.ToLower() -replace '[^a-z0-9._-]', '')
    if (-not $userPart) { $userPart = "user" }

    $instance = [pscustomobject]@{
        product    = "WeKnora Lite"
        appDir     = $appDir
        dataDir    = $DataDir
        port       = (Find-WkFreePort)
        adminEmail = "$userPart@weknora.local"
        autostart  = (-not $NoAutostart)
        createdAt  = (Get-Date).ToString("s")
    }
    Save-WkInstance $instance
    Log "已创建实例：数据目录 $DataDir，端口 $($instance.port)"
} elseif ($DataDir -and $instance.dataDir -ne $DataDir) {
    $instance.dataDir = $DataDir
    Save-WkInstance $instance
    Log "数据目录改为 $DataDir"
}

if (-not $NoAutostart) { Set-WkStartup $true } else { Set-WkStartup $false }

# 端口被别的程序抢了就换一个
if (-not (Test-WkPortFree ([int]$instance.port)) -and -not (Get-WkServerProcess $instance)) {
    $instance.port = Find-WkFreePort
    Save-WkInstance $instance
    Log "端口冲突，改用 $($instance.port)"
}

# ---------------------------------------------------------------- 3. 启动
$envFile = Write-WkEnvFile $instance.dataDir ([int]$instance.port) $instance.adminEmail
Ensure-WkDocreader
$proc = Start-WkServer $instance $envFile

if (-not (Wait-WkHealthy ([int]$instance.port))) {
    $err = Join-Path (Get-WkRoot) "logs\server-err.log"
    $tail = ""
    if (Test-Path $err) { $tail = ((Get-Content $err -Tail 10 -ErrorAction SilentlyContinue) -join " | ") }
    Log "启动失败（端口 $($instance.port)）：$tail"
    exit 1
}
Log "服务就绪：http://127.0.0.1:$($instance.port)/"

# ---------------------------------------------------------------- 4. 模型 + 开户
Initialize-WkModels
Invoke-WkProvision ([int]$instance.port)
Invoke-WkMcpBundle ([int]$instance.port)

if ($OpenMaintenance) { Start-Process ("http://127.0.0.1:$($instance.port)/") }
exit 0
