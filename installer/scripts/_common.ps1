#Requires -Version 5.1
<#
    公共函数：每个 Windows 用户自己的实例目录、端口、健康检查。
    被 user-start.ps1 / user-stop.ps1 / user-backup.ps1 / user-reset.ps1 点源引用（. _common.ps1）。
#>

$script:WkProductName = "WeKnora Lite"

function Get-WkRoot {
    # 每个 Windows 用户各自一份：%LOCALAPPDATA%\WeKnora Lite
    return (Join-Path $env:LOCALAPPDATA $script:WkProductName)
}

function Get-WkInstanceFile { return (Join-Path (Get-WkRoot) "instance.json") }
function Get-WkPidFile      { return (Join-Path (Get-WkRoot) "server.pid") }
function Get-WkEnvFile      { return (Join-Path (Get-WkRoot) "env.lite") }

function Read-WkInstance {
    $f = Get-WkInstanceFile
    if (-not (Test-Path $f)) { return $null }
    try { return (Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function Save-WkInstance($obj) {
    $root = Get-WkRoot
    if (-not (Test-Path $root)) { New-Item -ItemType Directory -Path $root -Force | Out-Null }
    $json = $obj | ConvertTo-Json
    [System.IO.File]::WriteAllText((Get-WkInstanceFile), $json, (New-Object System.Text.UTF8Encoding($false)))
}

function New-WkHex([int]$byteCount) {
    $bytes = New-Object byte[] $byteCount
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    return (($bytes | ForEach-Object { $_.ToString("x2") }) -join "")
}

function Test-WkPortFree([int]$port) {
    $listener = $null
    try {
        $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $port)
        $listener.Start()
        return $true
    } catch {
        return $false
    } finally {
        if ($listener) { try { $listener.Stop() } catch { } }
    }
}

function Find-WkFreePort([int]$from = 18080, [int]$to = 18160) {
    for ($p = $from; $p -le $to; $p++) {
        if (Test-WkPortFree $p) { return $p }
    }
    throw "找不到空闲端口（$from-$to 都被占用）"
}

function Test-WkHealthy([int]$port) {
    try {
        $r = Invoke-WebRequest -Uri "http://127.0.0.1:$port/health" -UseBasicParsing -TimeoutSec 2 -ErrorAction Stop
        return ($r.StatusCode -eq 200)
    } catch {
        return $false
    }
}

function Get-WkServerProcess($instance) {
    # 优先按 pid 文件，其次按端口反查；只认我们自己的 WeKnora-lite.exe
    $exe = $null
    if ($instance -and $instance.appDir) { $exe = Join-Path $instance.appDir "WeKnora-lite.exe" }

    $pidFile = Get-WkPidFile
    if (Test-Path $pidFile) {
        $serverPid = 0
        if ([int]::TryParse((Get-Content $pidFile -Raw).Trim(), [ref]$serverPid)) {
            $p = Get-Process -Id $serverPid -ErrorAction SilentlyContinue
            if ($p -and (-not $exe -or $p.Path -eq $exe)) { return $p }
        }
    }

    if ($instance -and $instance.port) {
        $conn = Get-NetTCPConnection -LocalPort ([int]$instance.port) -State Listen -ErrorAction SilentlyContinue |
                Select-Object -First 1
        if ($conn) {
            $p = Get-Process -Id $conn.OwningProcess -ErrorAction SilentlyContinue
            if ($p -and (-not $exe -or $p.Path -eq $exe)) { return $p }
        }
    }
    return $null
}

function Show-WkMessage([string]$text, [string]$title = $script:WkProductName, [string]$icon = "Information") {
    Add-Type -AssemblyName System.Windows.Forms
    $msgIcon = [System.Windows.Forms.MessageBoxIcon]::Information
    if ($icon -eq "Error")   { $msgIcon = [System.Windows.Forms.MessageBoxIcon]::Error }
    if ($icon -eq "Warning") { $msgIcon = [System.Windows.Forms.MessageBoxIcon]::Warning }
    [System.Windows.Forms.MessageBox]::Show($text, $title,
        [System.Windows.Forms.MessageBoxButtons]::OK, $msgIcon) | Out-Null
}
