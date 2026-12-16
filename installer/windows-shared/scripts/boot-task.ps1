#Requires -Version 5.1
<#
.SYNOPSIS
    Windows startup task wrapper for the shared WeKnora WSL service.

.DESCRIPTION
    Starts the WSL-side boot watchdog and maintains Windows loopback port
    proxies so that every Windows user can reach the service at 127.0.0.1.
    The WSL service listens on 0.0.0.0:<WslPort>; the Windows-facing ports
    are separate, which avoids depending on WSL localhost forwarding.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Distro,
    [Parameter(Mandatory = $true)][int]$ApiPort,
    [Parameter(Mandatory = $true)][int]$UiPort,
    [int]$WslApiPort = 28080,
    [int]$WslUiPort = 28081,
    [string]$LogFile = ""
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
if (-not $LogFile) { $LogFile = Join-Path $env:ProgramData 'WeKnoraShared\logs\boot-task.log' }
function Log([string]$m) {
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path $LogFile) | Out-Null
        Add-Content -Path $LogFile -Value ("{0}  {1}" -f (Get-Date).ToString('s'), $m) -Encoding UTF8
    } catch { }
}

$wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
$netsh = Join-Path $env:SystemRoot 'System32\netsh.exe'

function Get-WslAddress {
    try {
        $out = & $wsl -d $Distro -u root -- ip -4 route get 1.1.1.1 2>$null | Out-String
        if ($out -match '\bsrc\s+([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)') { return $Matches[1] }
        $out = & $wsl -d $Distro -u root -- hostname -I 2>$null | Out-String
        foreach ($part in ($out -split '\s+')) {
            if ($part -match '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' -and $part -notlike '172.30.*') { return $part }
        }
    } catch { }
    return $null
}

function Get-WslHostGateway {
    try {
        $out = & $wsl -d $Distro -u root -- ip -4 route show default 2>$null | Out-String
        if ($out -match '\bdefault via ([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)') { return $Matches[1] }
    } catch { }
    return $null
}

function Set-PortProxy([string]$Address, [int]$ListenPort, [int]$ConnectPort) {
    & $netsh interface portproxy delete v4tov4 listenaddress=127.0.0.1 listenport=$ListenPort 2>$null | Out-Null
    $out = & $netsh interface portproxy add v4tov4 listenaddress=127.0.0.1 listenport=$ListenPort connectaddress=$Address connectport=$ConnectPort 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Log "portproxy $ListenPort -> ${Address}:$ConnectPort failed: $(($out -replace '\s+', ' ').Trim())" }
}

function Remove-PortProxy([int]$ListenPort) {
    & $netsh interface portproxy delete v4tov4 listenaddress=127.0.0.1 listenport=$ListenPort 2>$null | Out-Null
}

function Set-LmStudioBridge([string]$Address) {
    # LM Studio normally listens only on Windows 127.0.0.1. Publish that
    # loopback endpoint on the Windows-side WSL network address so containers
    # can reach it through host.docker.internal. Only the WSL-facing address
    # is used; LM Studio is not exposed to the LAN.
    & $netsh interface portproxy delete v4tov4 listenaddress=$Address listenport=1234 2>$null | Out-Null
    $out = & $netsh interface portproxy add v4tov4 listenaddress=$Address listenport=1234 connectaddress=127.0.0.1 connectport=1234 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) {
        Log "LM Studio bridge 1234 -> 127.0.0.1:1234 failed: $(($out -replace '\s+', ' ').Trim())"
    } else {
        try { Set-ItemProperty -Path 'HKLM:\SOFTWARE\WeKnoraShared' -Name 'LmStudioBridgeAddress' -Value $Address -ErrorAction SilentlyContinue } catch { }
    }
}

function Remove-LmStudioBridge([string]$Address) {
    if ($Address) {
        & $netsh interface portproxy delete v4tov4 listenaddress=$Address listenport=1234 2>$null | Out-Null
    }
}

function Ensure-LmStudioFirewall {
    $ruleName = 'WeKnoraShared LM Studio Bridge'
    try {
        if (-not (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue)) {
            New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Action Allow -Protocol TCP `
                -LocalPort 1234 -RemoteAddress '172.16.0.0/12' -Profile Any -ErrorAction Stop | Out-Null
            Log 'created firewall rule for the LM Studio host bridge'
        }
    } catch {
        Log "could not create the LM Studio bridge firewall rule: $($_.Exception.Message)"
    }
}

# WSL boots asynchronously; the watchdog inside Linux handles Docker and the
# WeKnora stack. This process must stay alive so the WSL session is not idle.
$wslArgs = @('-d', $Distro, '-u', 'root', '--', '/opt/weknora/scripts/weknora-wsl-boot.sh')
Log "starting WSL boot watchdog: $Distro"
$logDir = Split-Path -Parent $LogFile
$wslOutLog = Join-Path $logDir 'wsl-watchdog.out.log'
$wslErrLog = Join-Path $logDir 'wsl-watchdog.err.log'
try {
    $child = Start-Process -FilePath $wsl -ArgumentList $wslArgs -WindowStyle Hidden -PassThru `
        -RedirectStandardOutput $wslOutLog -RedirectStandardError $wslErrLog -ErrorAction Stop
} catch {
    Log "could not start the WSL watchdog: $($_.Exception.Message)"
    exit 1
}
$lastIp = $null
$lastHostIp = $null
try {
    Ensure-LmStudioFirewall
    while (-not $child.HasExited) {
        Start-Sleep -Seconds 5
        $ip = Get-WslAddress
        if ($ip -and ($ip -ne $lastIp -or -not $lastHostIp)) {
            Set-PortProxy $ip $ApiPort $WslApiPort
            Set-PortProxy $ip $UiPort $WslUiPort
            $lastIp = $ip
            Log "portproxy ready: 127.0.0.1:$ApiPort -> ${ip}:$WslApiPort ; 127.0.0.1:$UiPort -> ${ip}:$WslUiPort"
            $hostGateway = Get-WslHostGateway
            if ($hostGateway) {
                Set-LmStudioBridge $hostGateway
                $lastHostIp = $hostGateway
                Log "LM Studio bridge ready: ${hostGateway}:1234 -> 127.0.0.1:1234"
            }
        }
    }
    $code = $child.ExitCode
    Log "WSL boot watchdog exited with code $code"
    try {
        if (Test-Path $wslErrLog) {
            $tail = Get-Content $wslErrLog -Tail 20 -ErrorAction SilentlyContinue
            if ($tail) { Log ("wsl stderr tail: " + (($tail -join ' ') -replace '\s+', ' ')) }
        }
    } catch { }
} catch {
    Log "boot wrapper error: $($_.Exception.Message)"
    $code = 1
} finally {
    Remove-PortProxy $ApiPort
    Remove-PortProxy $UiPort
    Remove-LmStudioBridge $lastHostIp
}
if ($null -eq $code) { $code = 1 }
exit $code
