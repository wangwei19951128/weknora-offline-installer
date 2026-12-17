#Requires -Version 5.1
<#
.SYNOPSIS
    Inno Setup / manual wrapper around install-windows-shared.ps1.

.DESCRIPTION
    Calls the real installer, shows a clear message for reboot/error/success,
    and always exits 0 so the installer does not roll back after a partial but
    recoverable failure.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InstallDir,
    [Parameter(Mandatory = $true)][string]$DataDir,
    [ValidateSet('all', 'import')][string]$Stage = 'all',
    [int]$ApiPort = 0,
    [int]$UiPort = 0,
    [string]$TaskUser = '',
    [string]$TaskPassword = ''
)

$ErrorActionPreference = 'Continue'
$code = 1
$script = Join-Path $InstallDir 'scripts\install-windows-shared.ps1'
$log = Join-Path $DataDir 'logs\install.log'

function Show([string]$text, [string]$icon = 'Information') {
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $i = [System.Windows.Forms.MessageBoxIcon]::Information
        if ($icon -eq 'Error') { $i = [System.Windows.Forms.MessageBoxIcon]::Error }
        if ($icon -eq 'Warning') { $i = [System.Windows.Forms.MessageBoxIcon]::Warning }
        [System.Windows.Forms.MessageBox]::Show($text, 'WeKnora Shared',
            [System.Windows.Forms.MessageBoxButtons]::OK, $i) | Out-Null
    } catch { }
}

if (-not (Test-Path $script)) {
    Show "WeKnora installer script is missing: $script" 'Error'
    exit 0
}

try {
    $args = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script, '-InstallDir', $InstallDir, '-DataDir', $DataDir, '-Stage', $Stage)
    if ($ApiPort -gt 0) { $args += @('-ApiPort', "$ApiPort") }
    if ($UiPort -gt 0) { $args += @('-UiPort', "$UiPort") }
    if ($TaskUser) { $args += @('-TaskUser', $TaskUser) }
    if ($TaskPassword) { $args += @('-TaskPassword', $TaskPassword) }
    if (-not $TaskPassword) {
        $who = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $whoamiExe = Join-Path $env:SystemRoot 'System32\whoami.exe'
        $msa = $false
        try {
            $groups = & $whoamiExe /groups /fo csv 2>$null | Out-String
            $msa = [bool]($groups -match 'MicrosoftAccount\\')
        } catch { }
        if ($msa) {
            Show "Microsoft account detected.`r`n`r`nWeKnora will use a passwordless S4U scheduled task with a self-healing 1-minute trigger, so no Windows password prompt is needed. Other Windows users still need no WSL or Docker." 'Information'
        } else {
            Show "WeKnora installs a background Windows service under $who.`r`n`r`nWindows will ask for that account's Windows password (not the Windows Hello PIN). The account must have a password. The password is stored by the local Windows service manager and is not written into the WeKnora data directory.`r`n`r`nOther Windows users still need no WSL or Docker." 'Information'
        }
    }
    & powershell.exe @args
    $code = $LASTEXITCODE
} catch {
    $code = 1
}

switch ($code) {
   0 {
        try {
            $state = Get-ItemProperty -Path 'HKLM:\SOFTWARE\WeKnoraShared' -ErrorAction Stop
            $ui = $state.UiPort
            $realData = $state.DataDir
            Show "WeKnora Shared is ready.`r`n`r`nWeb UI: http://127.0.0.1:$ui`r`nAdministrator credentials: $realData\admin-login.txt`r`n`r`nThe WeKnora Windows service now starts at boot without any user logon. Other Windows users can open the same UI URL without WSL or Docker. Configure models/embedding in the Web UI before uploading documents." 'Information'
        } catch {
            Show "WeKnora Shared is ready.`r`n`r`nCredentials: $DataDir\admin-login.txt" 'Information'
        }
    }
    2 {
        Show "WSL2 requires CPU virtualization (VT-x/AMD-V). Enable it in BIOS/UEFI, reboot, and run this installer again." 'Error'
    }
    3010 {
        Show "Windows needs a reboot to finish enabling WSL2.`r`n`r`nReboot, sign in as the same administrator, and run this installer again. The installed files are kept; the WSL distro will be imported on the next run.`r`n`r`nLog: $log" 'Information'
    }
    default {
        Show "WeKnora Shared installation did not complete (exit $code).`r`n`r`nLog: $log`r`n`r`nYou can rerun the installer. If it asks about WSL2, reboot first." 'Error'
    }
}
exit 0
