#Requires -Version 5.1
<#
.SYNOPSIS
    Stop the shared WeKnora service before uninstall.

.DESCRIPTION
    Always removes the startup service, legacy startup task, port-proxy rules and stops the WSL
    instance. By default it keeps the WSL distro and the data directory so a
    reinstall keeps the knowledge base. With -PurgeData it also unregisters
    the WSL distro and deletes the data directory (the uninstaller asks the
    user before passing this switch).
#>
[CmdletBinding()]
param(
    [string]$InstallDir = '',
    [string]$DataDir = '',
    [switch]$PurgeData
)

$ErrorActionPreference = 'SilentlyContinue'
$stateKey = 'HKLM:\SOFTWARE\WeKnoraShared'
$taskName = 'WeKnoraShared'
$serviceName = 'WeKnoraSharedService'
$distro = 'WeKnoraShared'
$apiPort = 18080
$uiPort = 18081
$state = $null
$bridgeAddress = $null
try {
    $state = Get-ItemProperty -Path $stateKey
    if ($state.Distro) { $distro = $state.Distro }
    if ($state.ApiPort) { $apiPort = [int]$state.ApiPort }
    if ($state.UiPort) { $uiPort = [int]$state.UiPort }
    if ($state.ServiceName) { $serviceName = [string]$state.ServiceName }
    if ($state.LmStudioBridgeAddress) { $bridgeAddress = [string]$state.LmStudioBridgeAddress }
    if ($state.DataDir -and -not $DataDir) { $DataDir = [string]$state.DataDir }
} catch { }

try {
    $svc = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
    if ($svc) {
        Stop-Service -Name $serviceName -Force -ErrorAction SilentlyContinue
        $deadline = (Get-Date).AddSeconds(30)
        while ((Get-Date) -lt $deadline) {
            $svc = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
            if (-not $svc -or $svc.Status -eq 'Stopped') { break }
            Start-Sleep -Milliseconds 500
        }
        $sc = Join-Path $env:SystemRoot 'System32\sc.exe'
        & $sc delete $serviceName 2>&1 | Out-Null
        $deadline = (Get-Date).AddSeconds(30)
        while ((Get-Date) -lt $deadline) {
            if (-not (Get-Service -Name $serviceName -ErrorAction SilentlyContinue)) { break }
            Start-Sleep -Milliseconds 500
        }
    }
} catch { }
try { Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue | Out-Null } catch { }
try { & schtasks.exe /Delete /TN $taskName /F 2>&1 | Out-Null } catch { }
$netsh = Join-Path $env:SystemRoot 'System32\netsh.exe'
& $netsh interface portproxy delete v4tov4 listenaddress=127.0.0.1 listenport=$apiPort 2>$null | Out-Null
& $netsh interface portproxy delete v4tov4 listenaddress=127.0.0.1 listenport=$uiPort 2>$null | Out-Null
if ($bridgeAddress) {
    & $netsh interface portproxy delete v4tov4 listenaddress=$bridgeAddress listenport=1234 2>$null | Out-Null
}
try {
    Get-NetFirewallRule -DisplayName 'WeKnoraShared LM Studio Bridge' -ErrorAction SilentlyContinue |
        Remove-NetFirewallRule -ErrorAction SilentlyContinue
} catch { }
try { & wsl.exe --terminate $distro 2>&1 | Out-Null } catch { }

if ($PurgeData) {
    $failed = $false
    if ($DataDir -and $DataDir -notmatch '^[A-Za-z]:\\?$') {
        try { & wsl.exe --unregister $distro 2>&1 | Out-Null } catch { }
        Start-Sleep -Seconds 2
        if (Test-Path -LiteralPath $DataDir) {
            try { Remove-Item -LiteralPath $DataDir -Recurse -Force -ErrorAction Stop } catch { $failed = $true }
        }
        if (-not $failed) {
            try { Remove-Item -Path $stateKey -Recurse -Force -ErrorAction Stop } catch { }
        }
    } else {
        $failed = $true
    }
    if ($failed) {
        # Leave the registry state so the user can retry with
        # weknora-windows.ps1 purge -Yes; program files will still be removed
        # by the uninstaller after this script returns.
        Write-Host '[weknora] WARNING: WSL unregister/data deletion did not complete; rerun weknora-windows.ps1 purge -Yes as administrator.'
    }
}
exit 0
