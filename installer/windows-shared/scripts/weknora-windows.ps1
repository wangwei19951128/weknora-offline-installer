#Requires -Version 5.1
<#
.SYNOPSIS
    Administrative CLI for the shared WeKnora Windows/WSL installation.

.EXAMPLE
    weknora-windows.ps1 status
    weknora-windows.ps1 start
    weknora-windows.ps1 stop
    weknora-windows.ps1 open
    weknora-windows.ps1 credentials
    weknora-windows.ps1 logs
    weknora-windows.ps1 backup
    weknora-windows.ps1 purge -Yes
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Command = 'info',
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'
$StateKey = 'HKLM:\SOFTWARE\WeKnoraShared'
$TaskName = 'WeKnoraShared'
$ServiceName = 'WeKnoraSharedService'
$Distro = 'WeKnoraShared'
$Wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
$Netsh = Join-Path $env:SystemRoot 'System32\netsh.exe'

function Fail([string]$m) { Write-Host "[weknora] ERROR: $m" -ForegroundColor Red; exit 1 }
function Need-Admin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { Fail 'this command requires an elevated PowerShell' }
}
if (-not (Test-Path $StateKey)) { Fail 'WeKnora Shared is not installed (missing HKLM:\SOFTWARE\WeKnoraShared)' }
$state = Get-ItemProperty -Path $StateKey
$DataDir = [string]$state.DataDir
$TaskName = if ($state.TaskName) { [string]$state.TaskName } else { 'WeKnoraShared' }
$ServiceName = if ($state.ServiceName) { [string]$state.ServiceName } else { 'WeKnoraSharedService' }
$Distro = if ($state.Distro) { [string]$state.Distro } else { 'WeKnoraShared' }
$ApiPort = [int]$state.ApiPort
$UiPort = [int]$state.UiPort
$UiUrl = "http://127.0.0.1:$UiPort"
$AdminFile = Join-Path $DataDir 'admin-login.txt'

function Test-Health {
    try {
        $r = Invoke-WebRequest -Uri "http://127.0.0.1:$ApiPort/health" -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop
        return ($r.StatusCode -eq 200)
    } catch { return $false }
}
function Remove-PortProxy([int]$p) {
    try { & $Netsh interface portproxy delete v4tov4 listenaddress=127.0.0.1 listenport=$p 2>$null | Out-Null } catch { }
}
function Stop-WeKnoraService {
    $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if ($svc) {
        try { Stop-Service -Name $ServiceName -Force -ErrorAction SilentlyContinue } catch { }
        $deadline = (Get-Date).AddSeconds(30)
        while ((Get-Date) -lt $deadline) {
            $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
            if (-not $svc -or $svc.Status -eq 'Stopped') { break }
            Start-Sleep -Milliseconds 500
        }
    } else {
        try { Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue | Out-Null } catch { }
    }
    try { Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue | Out-Null } catch { }
    Remove-PortProxy $ApiPort
    Remove-PortProxy $UiPort
    if ($state.LmStudioBridgeAddress) {
        try { & $Netsh interface portproxy delete v4tov4 listenaddress=$state.LmStudioBridgeAddress listenport=1234 2>$null | Out-Null } catch { }
    }
    try { & $Wsl --terminate $Distro 2>&1 | Out-Null } catch { }
}
function Start-WeKnoraService {
    $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if ($svc) {
        try { Start-Service -Name $ServiceName -ErrorAction Stop } catch { Fail "could not start the WeKnora Windows service: $($_.Exception.Message)" }
    } else {
        try { Start-ScheduledTask -TaskName $TaskName -ErrorAction Stop | Out-Null } catch { Fail "could not start task: $($_.Exception.Message)" }
    }
    for ($i = 0; $i -lt 120; $i++) {
        if (Test-Health) { return $true }
        Start-Sleep -Seconds 2
    }
    return $false
}
function Save-Credentials {
    if (Test-Path $AdminFile) { return $false }
    $text = & $Wsl -d $Distro -u root -- cat /srv/weknora/secrets/admin-login.txt 2>$null | Out-String
    if ($LASTEXITCODE -ne 0 -or -not $text.Trim()) { return $false }
    $text = $text -replace "`0", ''
    $text = $text -replace "http://127\.0\.0\.1:28080", "http://127.0.0.1:$ApiPort"
    try {
        [IO.File]::WriteAllText($AdminFile, $text, (New-Object Text.UTF8Encoding($false)))
    } catch {
        return $false
    }
    try {
        $sid = ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value
        & icacls.exe $AdminFile /inheritance:r /grant:r "*S-1-5-18:F" "*S-1-5-32-544:F" "*${sid}:F" /C /Q 2>&1 | Out-Null
    } catch { }
    return $true
}

switch ($Command.ToLower()) {
    'info' {
        Write-Host "WeKnora Shared $($state.Version)"
        Write-Host "Web UI:    $UiUrl"
        Write-Host "API:       http://127.0.0.1:$ApiPort/api/v1"
        Write-Host "Data dir:  $DataDir (WSL VHD: $(Join-Path $DataDir 'wsl\ext4.vhdx'))"
        if (Get-Service -Name $ServiceName -ErrorAction SilentlyContinue) {
            Write-Host "Service:   $ServiceName"
        } else {
            Write-Host "Task:      $TaskName (S4U)"
        }
        Write-Host "WSL:       $Distro"
        Write-Host "Admin:     $AdminFile"
    }
    'status' {
        $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
        if ($svc) { Write-Host "service: $($svc.Status)" } else { Write-Host 'service: missing' }
        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($task) { Write-Host "task: $($task.State)" }
        try { & $Wsl -l -v 2>$null | Out-String | Write-Host } catch { }
        Write-Host "health: $(if (Test-Health) { 'ok' } else { 'not ready' })"
    }
    'start' {
        Need-Admin
        if (Start-WeKnoraService) { Write-Host "started: $UiUrl" } else { Fail 'service did not become healthy; try: weknora-windows.ps1 logs' }
    }
    'stop' {
        Need-Admin
        Stop-WeKnoraService
        Write-Host 'stopped (data preserved)'
    }
    'restart' {
        Need-Admin
        Stop-WeKnoraService
        Start-Sleep -Seconds 2
        if (Start-WeKnoraService) { Write-Host "restarted: $UiUrl" } else { Fail 'service did not become healthy' }
    }
    'open' { Start-Process $UiUrl | Out-Null; Write-Host "opened $UiUrl" }
    'credentials' {
        if (-not (Test-Path $AdminFile)) { Save-Credentials | Out-Null }
        if (Test-Path $AdminFile) {
            try {
                $text = Get-Content -Path $AdminFile -Raw -ErrorAction Stop
                Write-Host $text
                break
            } catch { }
        }
        # The elevated installer may have created a High-integrity file that
        # a normal PowerShell cannot read. Fetch the same secret through WSL
        # instead, which works for the installing user at medium integrity.
        $text = & $Wsl -d $Distro -u root -- cat /srv/weknora/secrets/admin-login.txt 2>$null | Out-String
        if ($LASTEXITCODE -eq 0 -and $text.Trim()) {
            $text = $text -replace "`0", ''
            $text = $text -replace "http://127\.0\.0\.1:28080", "http://127.0.0.1:$ApiPort"
            Write-Host $text
        } else {
            Fail "admin credentials not found: $AdminFile"
        }
    }
    'logs' {
        Need-Admin
        Write-Host '--- service log ---'
        $l = Join-Path $DataDir 'logs\boot-task.log'
        if (Test-Path $l) { Get-Content $l -Tail 60 | Write-Host }
        $s = Join-Path $DataDir 'logs\service-stderr.log'
        if (Test-Path $s) {
            Write-Host '--- service stderr ---'
            Get-Content $s -Tail 30 | Write-Host
        }
        Write-Host '--- WSL boot log ---'
        & $Wsl -d $Distro -u root -- tail -n 120 /srv/weknora/logs/boot.log 2>$null | Out-String | Write-Host
    }
    'backup' {
        Need-Admin
        if ($DataDir -notmatch '^[A-Za-z]:\\') { Fail 'data directory must be a local drive path for backup' }
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $backupDir = Join-Path $DataDir 'backups'
        New-Item -ItemType Directory -Force -Path $backupDir | Out-Null
        $name = "weknora-data-$stamp.tar.gz"
        $winBackup = Join-Path $backupDir $name
        $drive = $DataDir.Substring(0, 1).ToLower()
        $rest = $DataDir.Substring(2).Replace('\', '/')
        $wslBackup = "/mnt/$drive$rest/backups/$name"
        Stop-WeKnoraService
        try {
            & $Wsl -d $Distro -u root -- tar -C /srv --exclude=weknora/backups -czf $wslBackup weknora
            if ($LASTEXITCODE -ne 0) { throw "tar exited with $LASTEXITCODE" }
            try {
                $sid = ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value
                & icacls.exe $winBackup /inheritance:r /grant:r "*S-1-5-18:F" "*S-1-5-32-544:F" "*${sid}:F" /C /Q 2>&1 | Out-Null
            } catch { }
            Write-Host "backup: $winBackup"
        } finally {
            Start-Sleep -Seconds 1
            if (-not (Start-WeKnoraService)) { Write-Host '[weknora] WARNING: service did not restart after backup' -ForegroundColor Yellow }
        }
    }
    'purge' {
        Need-Admin
        if (-not $Yes) { Fail 'purge deletes the WSL distro and ALL WeKnora data; add -Yes to confirm' }
        if (-not $DataDir -or $DataDir -match '^[A-Za-z]:\\?$') { Fail 'refusing to purge an unsafe data directory' }
        Stop-WeKnoraService
        try { & schtasks.exe /Delete /TN $TaskName /F 2>&1 | Out-Null } catch { }
        try {
            $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
            if ($svc) {
                $sc = Join-Path $env:SystemRoot 'System32\sc.exe'
                & $sc delete $ServiceName 2>&1 | Out-Null
            }
        } catch { }
        if ($state.LmStudioBridgeAddress) {
            try { & $Netsh interface portproxy delete v4tov4 listenaddress=$state.LmStudioBridgeAddress listenport=1234 2>$null | Out-Null } catch { }
        }
        try {
            Get-NetFirewallRule -DisplayName 'WeKnoraShared LM Studio Bridge' -ErrorAction SilentlyContinue |
                Remove-NetFirewallRule -ErrorAction SilentlyContinue
        } catch { }
        try { & $Wsl --unregister $Distro 2>&1 | Out-Null } catch { }
        if (Test-Path $DataDir) { Remove-Item -Path $DataDir -Recurse -Force -ErrorAction Stop }
        Remove-Item -Path $StateKey -Force -ErrorAction SilentlyContinue
        Write-Host 'WSL distro, data directory and installation state removed'
    }
    default {
        Write-Host 'Usage: weknora-windows.ps1 [info|status|start|stop|restart|open|credentials|logs|backup|purge [-Yes]]'
        exit 64
    }
}
