#Requires -Version 5.1
<#
.SYNOPSIS
    Repair the WeKnora Windows service logon.

.DESCRIPTION
    For a failed service start caused by a Microsoft account being configured
    with its local profile alias, this script asks for the real Windows
    password, grants the local account "Log on as a service", configures the
    service to log on as MicrosoftAccount\email, starts the service and waits
    for the shared WeKnora health endpoint.
#>
[CmdletBinding()]
param(
    [switch]$NoPause
)

$ErrorActionPreference = 'Stop'
$ServiceName = 'WeKnoraSharedService'
$StateKey = 'HKLM:\SOFTWARE\WeKnoraShared'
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
if ($dataDir) {
    $script:LogFile = Join-Path $dataDir 'logs\repair-service.log'
    try { New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:LogFile) | Out-Null } catch { }
}

# Microsoft-account service logon fails on Windows; delegate to the S4U task
# repair path instead of asking for a password that the service manager rejects.
$whoamiExe = Join-Path $env:SystemRoot 'System32\whoami.exe'
try {
    $groups = & $whoamiExe /groups /fo csv 2>$null | Out-String
    if ($groups -match 'MicrosoftAccount\\') {
        Write-Host '[weknora] Microsoft account detected; switching to S4U task repair.'
        & (Join-Path $PSScriptRoot 'repair-windows-use-task.ps1') -NoPause
        exit $LASTEXITCODE
    }
} catch { }

$svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if (-not $svc) { Fail "Windows service $ServiceName is not installed; run the WeKnora installer again" }

$nssm = ''
if ($dataDir) {
    $candidate = Join-Path $dataDir 'tools\nssm.exe'
    if (Test-Path -LiteralPath $candidate) { $nssm = $candidate }
}
if (-not $nssm -and $installDir) {
    $candidate = Join-Path $installDir 'tools\nssm.exe'
    if (Test-Path -LiteralPath $candidate) { $nssm = $candidate }
}
if (-not $nssm) { Fail 'NSSM service wrapper is missing; run the installer again' }

$currentUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$account = $currentUser
$msaEmail = ''
$whoamiExe = Join-Path $env:SystemRoot 'System32\whoami.exe'
try {
    $whoamiGroups = & $whoamiExe /groups /fo csv 2>$null | Out-String
    if ($whoamiGroups -match 'MicrosoftAccount\\([^\s"]+)') {
        $msaEmail = "MicrosoftAccount\$($Matches[1])"
    }
} catch { }
Write-RepairLog "repairing $ServiceName; service logon account: $account"

function Test-ServiceLogonFailure {
    param([datetime]$since)
    try {
        $events = Get-WinEvent -FilterHashtable @{LogName='System'; Id=7038; StartTime=$since} -MaxEvents 20 -ErrorAction Stop
        foreach ($event in $events) {
            if ($event.Message -match [regex]::Escape($ServiceName)) { return $true }
        }
    } catch { }
    return $false
}
function Set-ServiceLogonAccount {
    param([string]$AccountName, [string]$Password)
    $sc = Join-Path $env:SystemRoot 'System32\sc.exe'
    $oldPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if ($AccountName -like 'MicrosoftAccount\*') {
            $localAlias = ".\$env:USERNAME"
            $out = & $nssm set $ServiceName ObjectName $localAlias $Password 2>&1 | Out-String
            if ($LASTEXITCODE -eq 0) {
                $out = & $sc config $ServiceName obj= $AccountName password= $Password 2>&1 | Out-String
                if ($LASTEXITCODE -eq 0) { return $true }
                Write-RepairLog 'sc.exe could not configure the MicrosoftAccount service logon'
            } else {
                Write-RepairLog 'NSSM could not grant service logon using the local account alias'
            }
            $out = & $nssm set $ServiceName ObjectName $AccountName $Password 2>&1 | Out-String
            if ($LASTEXITCODE -eq 0) { return $true }
            $out = & $sc config $ServiceName obj= $AccountName password= $Password 2>&1 | Out-String
            return ($LASTEXITCODE -eq 0)
        }
        $out = & $nssm set $ServiceName ObjectName $AccountName $Password 2>&1 | Out-String
        if ($LASTEXITCODE -eq 0) { return $true }
        $out = & $sc config $ServiceName obj= $AccountName password= $Password 2>&1 | Out-String
        return ($LASTEXITCODE -eq 0)
    } finally {
        $ErrorActionPreference = $oldPreference
    }
}
function Test-Health([int]$port) {
    try {
        $r = Invoke-WebRequest -Uri "http://127.0.0.1:$port/health" -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop
        return ($r.StatusCode -eq 200)
    } catch {
        return $false
    }
}

if ($svc.Status -ne 'Stopped') {
    Write-RepairLog 'stopping the existing service before changing its logon account'
    try { Stop-Service -Name $ServiceName -Force -ErrorAction SilentlyContinue } catch { }
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
        if (-not $svc -or $svc.Status -eq 'Stopped') { break }
        Start-Sleep -Milliseconds 500
    }
}

$serviceAccounts = @($account)
if ($msaEmail -and ($serviceAccounts -notcontains $msaEmail)) { $serviceAccounts += $msaEmail }
$started = $false
$activeAccount = $account
for ($attempt = 0; $attempt -lt 3 -and -not $started; $attempt++) {
    try {
        $cred = Get-Credential -UserName $account -Message (
            "Enter the Windows password (not the Windows Hello PIN) for $account. " +
            "This repairs the WeKnora Windows service logon. No data is changed."
        )
    } catch {
        $cred = $null
    }
    if (-not $cred) { Fail 'password entry was cancelled' }
    $password = $cred.GetNetworkCredential().Password
    if (-not $password) { Fail 'the Windows account password cannot be empty' }

    try {
        $svcKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName"
        New-ItemProperty -Path $svcKey -Name 'LoadUserProfile' -Value 1 -PropertyType DWord -Force | Out-Null
    } catch {
        Write-RepairLog "could not set LoadUserProfile: $($_.Exception.Message)"
    }

    $allLogonFailures = $true
    $fatalStart = $false
    foreach ($candidate in $serviceAccounts) {
        if (-not (Set-ServiceLogonAccount -AccountName $candidate -Password $password)) {
            Write-RepairLog "could not configure the service logon account $candidate"
            $allLogonFailures = $false
            continue
        }
        $attemptTime = Get-Date
        try {
            Start-Service -Name $ServiceName -ErrorAction Stop
            $started = $true
            $activeAccount = $candidate
            break
        } catch {
            Write-RepairLog "Start-Service failed for service account $candidate"
            Start-Sleep -Milliseconds 750
            if (Test-ServiceLogonFailure -Since $attemptTime.AddSeconds(-2)) {
                Write-RepairLog "service logon failed for account $candidate"
                continue
            }
            $fatalStart = $true
            $allLogonFailures = $false
            break
        }
    }
    if ($started) { break }
    if ($fatalStart -or -not $allLogonFailures) {
        Write-RepairLog 'service could not be started'
        break
    }
    Write-RepairLog 'Windows service logon failed; enter the Windows account password again'
}
if (-not $started) {
    Fail "could not start $ServiceName; check the Windows service account password and event log"
}
Write-RepairLog "Windows service running as $activeAccount"
try {
    Set-ItemProperty -Path $StateKey -Name TaskUser -Value $activeAccount -ErrorAction Stop
} catch { }

$apiPort = [int]$state.ApiPort
$healthy = $false
for ($i = 0; $i -lt 90; $i++) {
    if ($apiPort -gt 0 -and (Test-Health $apiPort)) { $healthy = $true; break }
    $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if (-not $svc -or $svc.Status -eq 'Stopped') { break }
    Start-Sleep -Seconds 2
}
if (-not $healthy) {
    Fail "the service is running but WeKnora health did not become ready at http://127.0.0.1:$apiPort/health; check $dataDir\logs\boot-task.log and service-stderr.log"
}

Write-RepairLog "service is running; UI: http://127.0.0.1:$([int]$state.UiPort)"
Write-Host ''
Write-Host 'WeKnora Windows service repaired. The old scheduled task is not needed.'
Write-Host 'You can now sign out this account, sign in as another Windows user, and open the UI URL.'
Write-Host "Log: $script:LogFile"
if (-not $NoPause) { Read-Host 'Press Enter to close' }
