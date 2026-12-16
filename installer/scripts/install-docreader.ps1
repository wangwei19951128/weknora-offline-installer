#Requires -Version 5.1
<#
.SYNOPSIS
    安装/启用 docreader（WSL2 发行版），由 WeKnora 安装器调用。

.DESCRIPTION
    阶段化执行，支持"需要重启"的两步安装：
      -Stage all     启用 Windows 功能 → 安装 WSL MSI → 尝试导入发行版并启动
                     若系统要求重启，则登记 RunOnce（登录后自动执行 -Stage import）并返回 3010
      -Stage import  只做导入 + 启动 + 探活（重启后由 RunOnce 调用）

    发行版固定为 WeKnoraDocreader，导入到 <DataDir>\wsl，tar 来自 <InstallDir>\docreader\rootfs.tar。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InstallDir,
    [Parameter(Mandatory = $true)][string]$DataDir,
    [ValidateSet('all', 'import')][string]$Stage = 'all'
)

$ErrorActionPreference = 'Stop'
$distro = 'WeKnoraDocreader'
$rootfsVersion = 'v1'
$wslDir = Join-Path $DataDir 'wsl'
$tar = Join-Path $InstallDir 'docreader\rootfs.tar'
$msi = Join-Path $InstallDir 'docreader\wsl.msi'
$marker = Join-Path $DataDir 'docreader-pending-reboot.marker'
$log = Join-Path $DataDir 'logs\docreader-install.log'

New-Item -ItemType Directory -Force -Path (Split-Path $log) | Out-Null
function Log([string]$m) {
    $line = "{0}  {1}" -f (Get-Date).ToString('s'), $m
    Add-Content -Path $log -Value $line -Encoding UTF8
    Write-Host "[docreader] $m"
}

function Test-Port([int]$port) {
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $task = $client.ConnectAsync('127.0.0.1', $port)
        $ok = $task.Wait(1500) -and $client.Connected
        $client.Close()
        return $ok
    } catch { return $false }
}

function Set-Status([string]$value) {
    try { Set-Content -Path (Join-Path $DataDir 'docreader-status.txt') -Value $value -Encoding UTF8 } catch { }
}

function Test-Virtualization {
    # HypervisorPresent 为真说明已有虚拟化在跑（Hyper-V/WSL/VBS）；
    # 否则看 CPU 的固件虚拟化开关。后者在 Hyper-V 占用 VT-x 时会误报 false，故优先前者。
    try {
        $computer = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
        if ($computer.HypervisorPresent) { return 'on' }
        $cpu = Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1
        if ($cpu.VirtualizationFirmwareEnabled -eq $true) { return 'on' }
        if ($cpu.VirtualizationFirmwareEnabled -eq $false) { return 'off' }
        return 'unknown'
    } catch {
        return 'unknown'
    }
}

function Test-Feature([string]$name) {
    $out = & dism.exe /online /get-featureinfo /featurename:$name 2>&1 | Out-String
    return ($out -match '已启用|Enabled')
}

function Enable-Feature([string]$name) {
    if (Test-Feature $name) { Log "功能已启用：$name"; return $false }
    Log "启用功能：$name"
    # 加超时：Windows Update 正在装包时 DISM 可能等很久，不能把安装器卡死
    $proc = Start-Process -FilePath 'dism.exe' -WindowStyle Hidden -PassThru -ArgumentList @(
        '/online', '/enable-feature', "/featurename:$name", '/all', '/norestart'
    )
    if (-not $proc.WaitForExit(300000)) {
        try { $proc.Kill() } catch { }
        Log "启用功能超时（5 分钟）：$name，可能需要重启后重试"
        return $true
    }
    return ($proc.ExitCode -eq 0 -or $proc.ExitCode -eq 3010)
}

function WslReady {
    $out = & wsl.exe --status 2>&1 | Out-String
    return ($LASTEXITCODE -eq 0 -and $out -notmatch 'WSL_E_|未安装|not installed')
}

function Start-Docreader {
    if (Test-Port 50051) { Log '50051 已在监听'; return $true }
    Log '启动 docreader 发行版'
    $tokenFile = Join-Path $DataDir 'docreader-token.txt'
    if (-not (Test-Path $tokenFile)) {
        $bytes = New-Object byte[] 16
        [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
        $token = (($bytes | ForEach-Object { $_.ToString('x2') }) -join '')
        [System.IO.File]::WriteAllText($tokenFile, $token, (New-Object System.Text.UTF8Encoding($false)))
        Log '已生成 docreader 访问 token'
    }
    $token = (Get-Content $tokenFile -Raw).Trim()
    # 用 WSLENV 把 token 传进 Linux，避免命令行拼接（含空格/特殊字符会被 Windows 拆开）
    $env:GRPC_AUTH_TOKEN = $token
    $env:WSLENV = if ($env:WSLENV) { "$($env:WSLENV):GRPC_AUTH_TOKEN" } else { 'GRPC_AUTH_TOKEN' }
    Start-Process -FilePath 'wsl.exe' -ArgumentList '-d', $distro, '-u', 'root', '--', '/opt/WeKnora/run.sh' -WindowStyle Hidden
    for ($i = 0; $i -lt 60; $i++) {
        Start-Sleep -Seconds 2
        if (Test-Port 50051) { Log 'docreader 已就绪（50051）'; return $true }
    }
    Log 'docreader 未在 120 秒内就绪'
    return $false
}

function Import-Distro {
    $list = & wsl.exe -l -q 2>$null
    if ($list -match $distro) {
        $version = ''
        $out = & wsl.exe -d $distro -u root -- cat /opt/WeKnora/rootfs-version 2>$null
        if ($LASTEXITCODE -eq 0) { $version = ($out | Out-String).Trim() }
        if ($version -eq $rootfsVersion) { Log "发行版已存在且版本匹配（$version），复用"; return $true }
        if (-not $version) {
            # 老包没有版本标记：只要能找到 docreader 就视为可用，补写标记避免重复导入 2.6 GB
            & wsl.exe -d $distro -u root -- test -f /opt/WeKnora/docreader/main.py 2>$null
            if ($LASTEXITCODE -eq 0) {
                Log '发行版缺少版本标记但内容完整，补写标记后复用'
                & wsl.exe -d $distro -u root -- sh -c "echo $rootfsVersion > /opt/WeKnora/rootfs-version" 2>&1 | Out-Null
                return $true
            }
        }
        Log "发行版版本不匹配或内容不完整（标记='$version'），重新导入"
        & wsl.exe --unregister $distro 2>&1 | Out-Null
        Start-Sleep -Seconds 2
    }
    if (-not (Test-Path $tar)) { Log "缺少 rootfs：$tar"; return $false }
    New-Item -ItemType Directory -Force -Path $wslDir | Out-Null
    # 发行版是机器级共享的，必须让普通用户也能读写 VHDX，否则其他 Windows 账号起不来
    & icacls.exe $wslDir /grant "*S-1-5-32-545:(OI)(CI)M" /T /C /Q 2>&1 | Out-Null
    Log "导入 $distro（rootfs $(('{0:N0}' -f ((Get-Item $tar).Length / 1MB))) MB）"
    $importOut = & wsl.exe --import $distro $wslDir $tar --version 2 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) {
        Log "导入失败（退出码 $LASTEXITCODE）：$(($importOut -replace '\s+', ' ').Trim())"
        if ($importOut -match '0x80370102|HCS_E_HYPERV_NOT_INSTALLED|虚拟化') { Set-Status 'no-vt' }
        return $false
    }
    & wsl.exe -d $distro -u root -- sh -c "mkdir -p /opt/WeKnora && echo $rootfsVersion > /opt/WeKnora/rootfs-version" 2>&1 | Out-Null
    return $true
}

function Ensure-RunScript {
    # 启动脚本把日志写到 Windows 侧目录（/mnt/c/...），资源管理器可直接打开，重导发行版也不丢
    try {
        $local = Join-Path $DataDir 'run-docreader.sh'
        $mnt = '/mnt/' + $DataDir.Substring(0, 1).ToLower() + $DataDir.Substring(2).Replace('\', '/')
        $logPath = "$mnt/logs/docreader.log"
        $content = "#!/usr/bin/env bash`nmkdir -p '$mnt/logs'`nexec /opt/WeKnora/docreader/start.sh >> '$logPath' 2>&1`n"
        [System.IO.File]::WriteAllText($local, $content, (New-Object System.Text.UTF8Encoding($false)))
        & wsl.exe -d $distro -u root -- cp "$mnt/run-docreader.sh" /opt/WeKnora/run.sh 2>&1 | Out-Null
        & wsl.exe -d $distro -u root -- chmod 755 /opt/WeKnora/run.sh 2>&1 | Out-Null
        Log "已就位 docreader 启动脚本（日志：$DataDir\logs\docreader.log）"
    } catch {
        Log "写入启动脚本失败：$($_.Exception.Message)"
    }
}

$virtualization = Test-Virtualization
Log "CPU 虚拟化状态：$virtualization"
if ($virtualization -eq 'off') {
    Set-Status 'no-vt'
    Log 'BIOS/UEFI 未开启虚拟化（VT-x / AMD-V），WSL2 与 docreader 无法运行'
    exit 2
}

# ---------------------------------------------------------------- 主流程
if ($Stage -eq 'all') {
    $changed = $false
    # 先看 WSL 是否已经能用（新版 WSL 走 Store/MSI 包，不需要旧的可选功能；
    # 这时去 DISM 启用功能既多余，又会被 Windows Update 的服务操作长时间阻塞）
    $wslOk = WslReady
    if ($wslOk) {
        Log 'WSL 已可用，跳过启用 Windows 可选功能'
    } else {
        $changed = (Enable-Feature 'Microsoft-Windows-Subsystem-Linux') -or $changed
        $changed = (Enable-Feature 'VirtualMachinePlatform') -or $changed
    }

    if (-not (Test-Path $msi)) { Log "缺少 WSL 安装包：$msi" }
    else {
        if (-not $wslOk) {
            Log '安装 WSL 运行时（MSI）'
            $msiProc = Start-Process -FilePath 'msiexec.exe' -WindowStyle Hidden -PassThru -ArgumentList @(
                '/i', "`"$msi`"", '/qn', '/norestart'
            )
            if (-not $msiProc.WaitForExit(600000)) {
                try { $msiProc.Kill() } catch { }
                Log '安装 WSL 运行时超时（10 分钟）'
            }
            $changed = $true
        } else { Log 'WSL 运行时已安装' }
    }

    if ($changed) {
        Log '系统需要重启后 WSL2 才能使用；已登记登录后自动继续'
        Set-Content -Path $marker -Value (Get-Date).ToString('s') -Encoding UTF8
        $cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$InstallDir\scripts\install-docreader-run.ps1`" -InstallDir `"$InstallDir`" -DataDir `"$DataDir`" -Stage import"
        Set-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce' -Name 'WeKnoraDocreaderSetup' -Value $cmd
        exit 3010
    }
}

if (-not (Import-Distro)) { exit 1 }
Ensure-RunScript

function Get-WslDefaultVersion {
    $value = (Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' `
        -Name DefaultVersion -ErrorAction SilentlyContinue).DefaultVersion
    if ($null -ne $value) { return [int]$value }
    return 0
}

# 只在默认版本不是 2 时才改，避免影响现有环境
if ((Get-WslDefaultVersion) -ne 2) {
    Log '把 WSL 默认版本设为 2'
    & wsl.exe --set-default-version 2 2>&1 | Out-Null
} else {
    Log 'WSL 默认版本已是 2，保持不变'
}
if (Start-Docreader) {
    Remove-Item $marker -Force -ErrorAction SilentlyContinue
    Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce' -Name 'WeKnoraDocreaderSetup' -ErrorAction SilentlyContinue
    exit 0
}
exit 1
