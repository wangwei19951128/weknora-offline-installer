#Requires -Version 5.1
<#
.SYNOPSIS
    Replace the failed Windows service with a self-healing S4U task.

.DESCRIPTION
    Windows services cannot reliably log on with a Microsoft account. This
    script removes the WeKnora Windows service, registers the original S4U
    scheduled task (no password) with a 1-minute self-healing trigger, and
    starts the shared WeKnora stack. It preserves the WSL distro and data.
#>
[CmdletBinding()]
param(
    [switch]$NoPause
)

$ErrorActionPreference = 'Stop'
$StateKey = 'HKLM:\SOFTWARE\WeKnoraShared'
$TaskName = 'WeKnoraShared'
$ServiceName = 'WeKnoraSharedService'
$script:LogFile = ''

function Fail([string]$m) {
    Write-Host "[weknora] ERROR: $m" -ForegroundColor Red
    if ($script:LogFile) {
        try { Add-Content -Path $script:LogFile -Value ("{0}  ERROR: {1}" -f (Get-Date).ToString('s'), $m) -Encoding UTF8 } catch { }
    }
    exit 1
}
function Write-RepairLog([string]$m) {
    Write-Host "[weknora] $m"
    if ($script:LogFile) {
        try { Add-Content -Path $script:LogFile -Value ("{0}  {1}" -f (Get-Date).ToString('s'), $m) -Encoding UTF8 } catch { }
    }
}
function Test-Admin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-Admin)) {
    Write-Host '[weknora] Requesting administrator privileges...'
    try {
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', "`"$PSCommandPath`""
        ) | Out-Null
    } catch {
        Write-Host "[weknora] ERROR: administrator elevation was cancelled: $($_.Exception.Message)" -ForegroundColor Red
        Read-Host 'Press Enter to close'
        exit 1
    }
    exit 0
}

if (-not (Test-Path $StateKey)) { Fail 'WeKnora Shared is not installed (missing HKLM:\SOFTWARE\WeKnoraShared)' }
try { $state = Get-ItemProperty -Path $StateKey -ErrorAction Stop } catch { Fail "could not read WeKnora state: $($_.Exception.Message)" }
$dataDir = [string]$state.DataDir
$installDir = [string]$state.InstallDir
if ($state.ServiceName) { $ServiceName = [string]$state.ServiceName }
if ($state.TaskName) { $TaskName = [string]$state.TaskName }
$distro = if ($state.Distro) { [string]$state.Distro } else { 'WeKnoraShared' }
$apiPort = [int]$state.ApiPort
$uiPort = [int]$state.UiPort
$wslApiPort = if ($state.WslApiPort) { [int]$state.WslApiPort } else { 28080 }
$wslUiPort = if ($state.WslUiPort) { [int]$state.WslUiPort } else { 28081 }
if ($dataDir) {
    $script:LogFile = Join-Path $dataDir 'logs\repair-use-task.log'
    try { New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:LogFile) | Out-Null } catch { }
}

$bootScript = Join-Path $installDir 'scripts\boot-task.ps1'
if (-not (Test-Path -LiteralPath $bootScript)) { Fail "missing startup wrapper: $bootScript" }
$bootLog = Join-Path $dataDir 'logs\boot-task.log'
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$currentUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$actionArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$bootScript`" -Distro `"$distro`" -ApiPort $apiPort -UiPort $uiPort -WslApiPort $wslApiPort -WslUiPort $wslUiPort -LogFile `"$bootLog`""

Write-RepairLog "removing Windows service $ServiceName and switching to S4U task $TaskName"

$svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if ($svc) {
    try { Stop-Service -Name $ServiceName -Force -ErrorAction SilentlyContinue } catch { }
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
        if (-not $svc -or $svc.Status -eq 'Stopped') { break }
        Start-Sleep -Milliseconds 500
    }
    $sc = Join-Path $env:SystemRoot 'System32\sc.exe'
    & $sc delete $ServiceName 2>&1 | Out-Null
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        if (-not (Get-Service -Name $ServiceName -ErrorAction SilentlyContinue)) { break }
        Start-Sleep -Milliseconds 500
    }
}

foreach ($name in @($TaskName, "${TaskName}Watchdog")) {
    $existing = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    if ($existing) {
        try { Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue | Out-Null } catch { }
        try { Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue | Out-Null } catch { }
    }
}

$action = New-ScheduledTaskAction -Execute $ps -Argument $actionArgs
$startup = New-ScheduledTaskTrigger -AtStartup
$repeat = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1) -RepetitionDuration (New-TimeSpan -Days 3650)
$logon = New-ScheduledTaskTrigger -AtLogOn
$triggers = @($startup, $repeat, $logon)
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Seconds 0) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
    -MultipleInstances IgnoreNew
$principal = New-ScheduledTaskPrincipal -UserId $currentUser -LogonType S4U -RunLevel Highest
try {
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $triggers -Settings $settings -Principal $principal -Force | Out-Null
} catch {
    Fail "could not register S4U task: $($_.Exception.Message)"
}
Write-RepairLog "S4U task registered with startup repetition and any-user logon triggers"

try {
    Start-ScheduledTask -TaskName $TaskName -ErrorAction Stop | Out-Null
} catch {
    Fail "could not start S4U task: $($_.Exception.Message)"
}

$healthy = $false
for ($i = 0; $i -lt 90; $i++) {
    try {
        $r = Invoke-WebRequest -Uri "http://127.0.0.1:$apiPort/health" -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop
        if ($r.StatusCode -eq 200) { $healthy = $true; break }
    } catch { }
    if ($i -ge 10) {
        $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($t -and $t.State -eq 'Ready') { break }
    }
    Start-Sleep -Seconds 2
}
if (-not $healthy) {
    Fail "S4U task did not become healthy at http://127.0.0.1:$apiPort/health; check $dataDir\logs\boot-task.log"
}

Write-RepairLog "S4U task is healthy; UI: http://127.0.0.1:$uiPort"
Write-Host ''
Write-Host 'WeKnora is now managed by the S4U scheduled task with a self-healing 1-minute startup trigger.'
Write-Host 'The failed Windows service was removed; the WSL distro and all data were preserved.'
Write-Host 'You can now sign out this account, sign in as another Windows user, and open the UI URL.'
Write-Host "Log: $script:LogFile"
if (-not $NoPause) { Read-Host 'Press Enter to close' }
