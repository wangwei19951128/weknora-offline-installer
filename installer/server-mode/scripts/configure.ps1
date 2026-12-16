#Requires -Version 5.1
<#
.SYNOPSIS
    安装/升级 WeKnora Lite Windows 服务（由安装器调用，也可手工执行）。

.DESCRIPTION
    1. 建数据目录（db / files / logs / backups）
    2. 生成或沿用 .env.lite（复用旧的 SYSTEM_AES_KEY / JWT_SECRET）
    3. 生成 WinSW 服务定义并（重）装服务
    4. 放行防火墙端口
    5. 健康检查 http://127.0.0.1:<port>/health
    6. 建桌面/开始菜单快捷方式，写 install-state.json

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File configure.ps1 `
        -InstallDir "C:\Program Files\WeKnora Lite" `
        -DataDir "C:\ProgramData\WeKnora" -Port 8080 -AdminEmail "admin@corp.local"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InstallDir,
    [Parameter(Mandatory = $true)][string]$DataDir,
    [int]$Port = 8080,
    [string]$AdminEmail = "",
    [string]$ServiceId = "WeKnoraLite",
    [string]$ServiceName = "WeKnora Lite",
    [string]$OllamaUrl = "http://127.0.0.1:11434",
    [int]$HealthTimeoutSec = 120
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

function Step([string]$m) { Write-Host "[WeKnora] $m" }
function Die([string]$m)  { Write-Host "[WeKnora][错误] $m" -ForegroundColor Red; exit 1 }

function New-Hex([int]$byteCount) {
    $bytes = New-Object byte[] $byteCount
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    return (($bytes | ForEach-Object { $_.ToString("x2") }) -join "")
}

function Test-PortFree([int]$p) {
    $listener = $null
    try {
        $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Any, $p)
        $listener.Start()
        return $true
    } catch {
        return $false
    } finally {
        if ($listener) { try { $listener.Stop() } catch { } }
    }
}

# ------------------------------------------------------------ 0. 基本校验
$InstallDir = $InstallDir.TrimEnd('\')
$DataDir = $DataDir.TrimEnd('\')

if (-not (Test-Path (Join-Path $InstallDir "WeKnora-lite.exe"))) {
    Die "安装目录里没有 WeKnora-lite.exe：$InstallDir"
}
if ($Port -lt 1 -or $Port -gt 65535) { Die "端口非法：$Port" }
if ($AdminEmail -and ($AdminEmail -notmatch '^[^@\s]+@[^@\s]+$')) { Die "管理员邮箱格式不正确：$AdminEmail" }

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Die "需要管理员权限（右键以管理员身份运行）。"
}

# ------------------------------------------------------------ 1. 数据目录
Step "准备数据目录：$DataDir"
foreach ($sub in @("db", "files", "logs", "backups")) {
    $p = Join-Path $DataDir $sub
    if (-not (Test-Path $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
}
# 服务以 LocalSystem 运行；管理员需要能读日志/备份
& icacls.exe "$DataDir" /grant "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" /T /C /Q 2>&1 | Out-Null

# ------------------------------------------------------------ 2. .env.lite
$envFile = Join-Path $InstallDir ".env.lite"
$aesKey = ""; $jwtSecret = ""

if (Test-Path $envFile) {
    Step "检测到已有 .env.lite，沿用其中的密钥（升级模式）"
    $old = Get-Content $envFile -Raw
    if ($old -match '(?m)^SYSTEM_AES_KEY=([0-9a-fA-F]{32})\s*$') { $aesKey = $Matches[1] }
    if ($old -match '(?m)^JWT_SECRET=([0-9A-Za-z/_+=-]{16,})\s*$')   { $jwtSecret = $Matches[1] }
    # 升级前先停服务，避免文件被占用
    $winsw = Join-Path $InstallDir "service\WeKnoraLite.exe"
    if (Test-Path $winsw) { & $winsw stop 2>&1 | Out-Null; Start-Sleep -Seconds 2 }
}
if (-not $aesKey)    { $aesKey = New-Hex 16 }      # 32 个 hex 字符 = 32 字节
if (-not $jwtSecret) { $jwtSecret = New-Hex 32 }   # 64 个 hex 字符

$tplPath = Join-Path $InstallDir "scripts\.env.lite.template"
if (-not (Test-Path $tplPath)) { Die "缺少配置模板：$tplPath" }
# 必须按 UTF-8 读：模板里有中文注释，Windows PowerShell 5.1 的 Get-Content 默认按 ANSI 解码会乱码
$utf8 = New-Object System.Text.UTF8Encoding($false)
$tpl = [System.IO.File]::ReadAllText($tplPath, [System.Text.Encoding]::UTF8)

$dataDirFwd = $DataDir.Replace('\', '/')
$content = $tpl
$content = $content.Replace('@@TZ@@', 'Asia/Shanghai')
$content = $content.Replace('@@DATA_DIR@@', $dataDirFwd)
$content = $content.Replace('@@PORT@@', "$Port")
$content = $content.Replace('@@AES_KEY@@', $aesKey)
$content = $content.Replace('@@JWT_SECRET@@', $jwtSecret)
$content = $content.Replace('@@ADMIN_EMAIL@@', $AdminEmail)
$content = $content.Replace('@@OLLAMA_URL@@', $OllamaUrl)

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($envFile, $content, $utf8NoBom)
Write-Host "[WeKnora] 已写入 $envFile"

# 密钥文件只允许 SYSTEM / Administrators 读取
& icacls.exe "$envFile" /inheritance:r /grant:r "*S-1-5-18:F" "*S-1-5-32-544:F" 2>&1 | Out-Null

# 密钥副本放进数据目录：卸载保留数据时，加密凭据仍可恢复
Copy-Item $envFile (Join-Path $DataDir ".env.lite.bak") -Force

# ------------------------------------------------------------ 3. 服务
Step "生成服务定义并注册"
$winsw = Join-Path $InstallDir "service\WeKnoraLite.exe"
if (-not (Test-Path $winsw)) { Die "缺少服务壳：$winsw" }

$xmlTplPath = Join-Path $InstallDir "scripts\WeKnoraLite.xml.template"
if (-not (Test-Path $xmlTplPath)) { Die "缺少服务模板：$xmlTplPath" }
$xml = [System.IO.File]::ReadAllText($xmlTplPath, [System.Text.Encoding]::UTF8)
$xml = $xml.Replace('@@SERVICE_ID@@', $ServiceId)
$xml = $xml.Replace('@@SERVICE_NAME@@', $ServiceName)
# XML 转义：路径里可能出现 & < > 等字符
$xml = $xml.Replace('@@APP_DIR@@', [System.Security.SecurityElement]::Escape($InstallDir))
$xml = $xml.Replace('@@DATA_DIR@@', [System.Security.SecurityElement]::Escape($DataDir))
$xml = $xml.Replace('@@PORT@@', "$Port")
$xmlPath = Join-Path $InstallDir "service\WeKnoraLite.xml"
[System.IO.File]::WriteAllText($xmlPath, $xml, $utf8NoBom)

# 已存在则先卸载（WinSW 的 install 不接受重名）
$svc = Get-Service -Name $ServiceId -ErrorAction SilentlyContinue
if ($svc) {
    Step "服务已存在，先停止并卸载旧定义"
    & $winsw stop 2>&1 | Out-Null
    Start-Sleep -Seconds 2
    & $winsw uninstall 2>&1 | Out-Null
    Start-Sleep -Seconds 1
}

if (-not (Test-PortFree $Port)) {
    Die "端口 $Port 已被其他程序占用，请换一个端口或先释放该端口。"
}

& $winsw install 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { Die "服务注册失败（WinSW install 退出码 $LASTEXITCODE），详见 $DataDir\logs" }

Step "启动服务"
& $winsw start 2>&1 | Out-Null

# ------------------------------------------------------------ 4. 防火墙
$ruleName = "WeKnora Lite (TCP $Port)"
Step "配置防火墙规则：$ruleName"
Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Protocol TCP `
    -LocalPort $Port -Action Allow -Profile Any -ErrorAction SilentlyContinue | Out-Null

# ------------------------------------------------------------ 5. 健康检查
Step "等待服务就绪（最长 $HealthTimeoutSec 秒）"
$url = "http://127.0.0.1:$Port/health"
$healthy = $false
$deadline = (Get-Date).AddSeconds($HealthTimeoutSec)
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 2
    try {
        $resp = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop
        if ($resp.StatusCode -eq 200) { $healthy = $true; break }
    } catch {
        if (-not (Get-Service -Name $ServiceId -ErrorAction SilentlyContinue)) { break }
    }
}

if (-not $healthy) {
    Write-Host "[WeKnora][错误] 服务未在 ${HealthTimeoutSec}s 内就绪。" -ForegroundColor Red
    $log = Get-ChildItem (Join-Path $DataDir "logs") -Filter "*.log" -ErrorAction SilentlyContinue |
           Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($log) {
        Write-Host "---- 最近日志（$($log.FullName)）----" -ForegroundColor Yellow
        Get-Content $log.FullName -Tail 30 | ForEach-Object { Write-Host $_ }
        Write-Host "------------------------------------" -ForegroundColor Yellow
    }
    exit 1
}
Write-Host "[WeKnora] 服务已就绪：$url"

# ------------------------------------------------------------ 6. 快捷方式 + 状态
Step "创建快捷方式"
$shortcutTargets = @()
$publicDesktop = [Environment]::GetFolderPath("CommonDesktopDirectory")
if ($publicDesktop) { $shortcutTargets += (Join-Path $publicDesktop "WeKnora Lite.url") }
$startMenu = Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs\WeKnora Lite"
if (-not (Test-Path $startMenu)) { New-Item -ItemType Directory -Path $startMenu -Force | Out-Null }
$shortcutTargets += (Join-Path $startMenu "WeKnora Lite.url")

foreach ($target in $shortcutTargets) {
    try {
        $ini = "[InternetShortcut]`r`nURL=http://localhost:$Port/`r`nIconFile=$InstallDir\WeKnora-lite.exe`r`nIconIndex=0`r`n"
        [System.IO.File]::WriteAllText($target, $ini, [System.Text.Encoding]::ASCII)
    } catch { Write-Host "[WeKnora][警告] 创建快捷方式失败：$target" }
}

try {
    $ws = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut((Join-Path $startMenu "数据目录.lnk"))
    $lnk.TargetPath = $DataDir
    $lnk.IconLocation = "imageres.dll,3"
    $lnk.Save()
} catch { }

$state = [ordered]@{
    product     = "WeKnora Lite"
    installDir  = $InstallDir
    dataDir     = $DataDir
    port        = $Port
    serviceId   = $ServiceId
    adminEmail  = $AdminEmail
    installedAt = (Get-Date).ToString("s")
}
$stateJson = $state | ConvertTo-Json
[System.IO.File]::WriteAllText((Join-Path $InstallDir "install-state.json"), $stateJson, $utf8NoBom)

Write-Host ""
Write-Host "安装完成。" -ForegroundColor Green
Write-Host "  访问地址 : http://localhost:$Port/   （内网：http://<本机IP>:$Port/）"
Write-Host "  安装目录 : $InstallDir"
Write-Host "  数据目录 : $DataDir"
Write-Host "  服务名   : $ServiceId"
Write-Host "  下一步   : 用 $AdminEmail 注册账号，然后到「设置 → 模型」配置模型服务"
exit 0
