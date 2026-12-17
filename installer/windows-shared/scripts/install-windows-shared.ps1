#Requires -Version 5.1
<#
.SYNOPSIS
    Install/initialize the shared WeKnora standard stack inside a dedicated WSL2 distro.

.DESCRIPTION
    Runs as the installing administrator. It:
      - enables/installs WSL2 if needed (may return 3010 and require a rerun after reboot),
      - imports the bundled rootfs into <DataDir>\wsl,
      - initializes the Docker stack inside WSL and loads the offline images,
      - registers a startup scheduled task under the installing user,
      - exposes Windows loopback ports through the task wrapper,
      - copies the generated administrator login file to the data directory.

    Administrative actions use the current user's account. The Windows startup task
    uses S4U by default (no saved password); pass -TaskPassword to use a password
    logon instead. The installing account must remain valid.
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

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Distro = 'WeKnoraShared'
$TaskName = 'WeKnoraShared'
$WslApiPort = 28080
$WslUiPort = 28081
$StateKey = 'HKLM:\SOFTWARE\WeKnoraShared'
$WslExe = Join-Path $env:SystemRoot 'System32\wsl.exe'
$NetshExe = Join-Path $env:SystemRoot 'System32\netsh.exe'

$InstallDir = $InstallDir.TrimEnd('\')
$DataDir = $DataDir.TrimEnd('\')
if (-not $TaskUser) { $TaskUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name }

$logDir = Join-Path $DataDir 'logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$logFile = Join-Path $logDir 'install.log'

function Log([string]$m) {
    $m = $m -replace "`0", ''
    $line = "{0}  {1}" -f (Get-Date).ToString('s'), $m
    try {
        Add-Content -Path $logFile -Value $line -Encoding UTF8
        if (Test-Path $logFile) { & icacls.exe $logFile /setintegritylevel M 2>&1 | Out-Null }
    } catch { }
    Write-Host "[weknora] $m"
}
function Die([string]$m, [int]$code = 1) {
    Log "ERROR: $m"
    exit $code
}
function Test-Admin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Test-PortFree([int]$port) {
    $listener = $null
    try {
        $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $port)
        $listener.Start()
        return $true
    } catch { return $false }
    finally { if ($listener) { try { $listener.Stop() } catch { } } }
}
function Find-FreePort([int]$start) {
    for ($p = $start; $p -le 65535; $p++) {
        if (Test-PortFree $p) { return $p }
    }
    throw "no free port found from $start"
}
function Test-Virtualization {
    try {
        $computer = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
        if ($computer.HypervisorPresent) { return 'on' }
        $cpu = Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1
        if ($cpu.VirtualizationFirmwareEnabled -eq $true) { return 'on' }
        if ($cpu.VirtualizationFirmwareEnabled -eq $false) { return 'off' }
        return 'unknown'
    } catch { return 'unknown' }
}
function Test-Feature([string]$name) {
    try {
        $f = Get-WindowsOptionalFeature -Online -FeatureName $name -ErrorAction Stop
        return ($f.State -eq 'Enabled')
    } catch {
        $out = & dism.exe /online /get-featureinfo /featurename:$name 2>&1 | Out-String
        return ($out -match '\bEnabled\b')
    }
}
function Enable-Feature([string]$name) {
    if (Test-Feature $name) { Log "feature already enabled: $name"; return $false }
    Log "enabling Windows feature: $name"
    $proc = Start-Process -FilePath 'dism.exe' -WindowStyle Hidden -PassThru -ArgumentList @(
        '/online', '/enable-feature', "/featurename:$name", '/all', '/norestart'
    )
    if (-not $proc.WaitForExit(300000)) { try { $proc.Kill() } catch { }; Log "feature enable timed out: $name"; return $true }
    return ($proc.ExitCode -eq 0 -or $proc.ExitCode -eq 3010)
}
function Test-WslReady {
    try {
        $out = & $WslExe --status 2>&1 | Out-String
        if ($LASTEXITCODE -eq 0 -and $out -notmatch 'WSL_E_') { return $true }
    } catch { }
    try {
        $ver = & $WslExe --version 2>&1 | Out-String
        if ($LASTEXITCODE -eq 0) { return $true }
    } catch { }
    return $false
}
function Get-State([string]$name) {
    try { return (Get-ItemProperty -Path $StateKey -Name $name -ErrorAction Stop).$name } catch { return $null }
}
function Set-State([string]$name, $value) {
    if (-not (Test-Path $StateKey)) { New-Item -Path $StateKey -Force | Out-Null }
    New-ItemProperty -Path $StateKey -Name $name -Value $value -PropertyType String -Force | Out-Null
}
function Set-DataAcl([string]$path) {
    $sid = ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value
    $sids = @('S-1-5-18', 'S-1-5-32-544', $sid)
    if ($TaskUser) {
        try {
            $tu = New-Object System.Security.Principal.NTAccount($TaskUser)
            $tsid = $tu.Translate([System.Security.Principal.SecurityIdentifier]).Value
            if ($sids -notcontains $tsid) { $sids += $tsid }
        } catch { }
    }
    $dirGrants = @()
    $fileGrants = @()
    foreach ($s in $sids) {
        $dirGrants += "*${s}:(OI)(CI)F"
        $fileGrants += "*${s}:F"
    }
    function Apply-One([string]$p, [string[]]$grants, [bool]$isDir) {
        $a = @($p, '/inheritance:r', '/grant:r') + $grants + @('/C', '/Q')
        & icacls.exe @a 2>$null | Out-Null
        try {
            if ($isDir) {
                & icacls.exe $p /setintegritylevel '(OI)(CI)M' 2>$null | Out-Null
            } else {
                & icacls.exe $p /setintegritylevel M 2>$null | Out-Null
            }
        } catch { }
    }
    if (Test-Path -LiteralPath $path -PathType Container) {
        Apply-One $path $dirGrants $true
        Get-ChildItem -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.PSIsContainer) {
                Apply-One $_.FullName $dirGrants $true
            } else {
                Apply-One $_.FullName $fileGrants $false
            }
        }
    } else {
        Apply-One $path $fileGrants $false
    }
}
function Get-WslDistroVersion {
    try {
        $v = & $WslExe -d $Distro -u root -- cat /opt/weknora/VERSION 2>$null | Out-String
        if ($LASTEXITCODE -eq 0) { return $v.Trim() }
    } catch { }
    return ''
}
function Get-WslInstanceFile {
    try {
        $out = & $WslExe -d $Distro -u root -- cat /etc/weknora/instance.env 2>$null | Out-String
        if ($LASTEXITCODE -eq 0) { return $out }
    } catch { }
    return ''
}
function Test-WslRunning {
    try {
        $list = ((& $WslExe --list --running --quiet 2>$null | Out-String) -replace "`0", '')
        return [bool]($list -match "(?m)^\s*$([regex]::Escape($Distro))\s*$")
    } catch { return $false }
}
function Wait-WslStopped([int]$seconds = 90) {
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-WslRunning)) {
            # Give the WSL VM a moment to finish tearing down after the distro
            # disappears from the running list.
            Start-Sleep -Milliseconds 750
            return $true
        }
        Start-Sleep -Milliseconds 500
    }
    return $false
}
function Stop-ExistingTask {
    try { Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue | Out-Null } catch { }
    try { & schtasks.exe /Delete /TN $TaskName /F 2>&1 | Out-Null } catch { }
}
function Remove-PortProxy([int]$p) {
    try { & $NetshExe interface portproxy delete v4tov4 listenaddress=127.0.0.1 listenport=$p 2>$null | Out-Null } catch { }
}
function Test-LocalHealth([int]$port) {
    try {
        $r = Invoke-WebRequest -Uri "http://127.0.0.1:$port/health" -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop
        return ($r.StatusCode -eq 200)
    } catch { return $false }
}

# ---------------------------------------------------------------- prechecks
if (-not (Test-Admin)) { Die 'This script must run elevated (Administrator).' }
Log "starting (stage=$Stage, install=$InstallDir, data=$DataDir, taskUser=$TaskUser)"
$rootfs = Join-Path $InstallDir 'wsl\rootfs.tar'
if (-not (Test-Path $rootfs)) {
    if (-not (Test-Path (Join-Path $DataDir 'wsl\ext4.vhdx'))) { Die "missing rootfs: $InstallDir\wsl\rootfs.tar" }
}

# Existing install must keep its data directory. A different choice would
# silently create a second, unrelated instance.
$existingData = Get-State 'DataDir'
if ($existingData -and ($existingData.TrimEnd('\') -ne $DataDir)) {
    $DataDir = $existingData.TrimEnd('\')
    Log "existing installation detected; using recorded data directory $DataDir"
}
# wsl.exe emits UTF-16 text for --list; Windows PowerShell can turn that into
# NUL-separated characters, which makes a plain -match fail and causes a rerun
# to attempt an import of the already-registered distro.
$wslList = ((& $WslExe -l -q 2>$null | Out-String) -replace "`0", '')
$existingDistro = [bool]($wslList -match "(?m)^\s*$([regex]::Escape($Distro))\s*$")
$hadExistingInstance = [bool]$existingDistro
$existingVersion = ''
if ($existingDistro) { $existingVersion = Get-WslDistroVersion }
$versionFile = Join-Path $InstallDir 'VERSION'
$packageVersion = ''
if (Test-Path $versionFile) { $packageVersion = (Get-Content $versionFile -Raw).Trim() }
if ($existingDistro -and $existingVersion -and $packageVersion -and ($existingVersion -ne $packageVersion)) {
    Die "existing WSL distro is version $existingVersion but this package is $packageVersion; refusing to replace it in place. Back up the data and remove the old instance first."
}
$refreshPrograms = [bool]($hadExistingInstance -and (Test-Path $rootfs))
if ($hadExistingInstance -and -not $refreshPrograms) {
    Log "existing WSL distro found but $rootfs is missing; program files will not be refreshed"
}
if ($ApiPort -le 0) { $ApiPort = [int](Get-State 'ApiPort') }
if ($UiPort -le 0) { $UiPort = [int](Get-State 'UiPort') }
if (-not $ApiPort -or $ApiPort -le 0) { $ApiPort = Find-FreePort 18080 }
if (-not $UiPort -or $UiPort -le 0) { $UiPort = Find-FreePort 18081 }
if ($ApiPort -eq $UiPort) { $UiPort = Find-FreePort ($ApiPort + 1) }
if (-not (Test-PortFree $ApiPort) -and -not $existingDistro) { Die "API port $ApiPort is already in use" }
if (-not (Test-PortFree $UiPort) -and -not $existingDistro) { Die "UI port $UiPort is already in use" }
Set-State 'InstallDir' $InstallDir
Set-State 'DataDir' $DataDir
Set-State 'Distro' $Distro
Set-State 'ApiPort' "$ApiPort"
Set-State 'UiPort' "$UiPort"
Set-State 'WslApiPort' "$WslApiPort"
Set-State 'WslUiPort' "$WslUiPort"
Set-State 'TaskUser' $TaskUser
Set-State 'Version' $packageVersion

# ---------------------------------------------------------------- virtualization / WSL
$virt = Test-Virtualization
Log "virtualization: $virt"
if ($virt -eq 'off') { Die 'CPU virtualization (VT-x/AMD-V) is disabled in BIOS/UEFI; WSL2 cannot run.' 2 }

$wslReady = Test-WslReady
if ($Stage -eq 'all' -and -not $wslReady) {
    $changed = $false
    $changed = (Enable-Feature 'Microsoft-Windows-Subsystem-Linux') -or $changed
    $changed = (Enable-Feature 'VirtualMachinePlatform') -or $changed
    $msi = Join-Path $InstallDir 'wsl\wsl.msi'
    if (Test-Path $msi) {
        Log 'installing WSL runtime MSI'
        $p = Start-Process -FilePath 'msiexec.exe' -WindowStyle Hidden -PassThru -ArgumentList @('/i', "`"$msi`"", '/qn', '/norestart')
        if (-not $p.WaitForExit(600000)) { try { $p.Kill() } catch { }; Log 'WSL MSI install timed out' }
        $changed = $true
    } else {
        Log "WSL MSI not found: $msi"
    }
    if ($changed) {
        Set-State 'PendingReboot' '1'
        Log 'WSL2 features/runtime were changed; a reboot and rerun of the installer is required.'
        exit 3010
    }
}
if (-not (Test-WslReady)) { Die 'WSL2 is not ready after setup. Reboot Windows and run the installer again.' }

# ---------------------------------------------------------------- data directory and ACL
if (-not (Test-Path $DataDir)) { New-Item -ItemType Directory -Force -Path $DataDir | Out-Null }
$driveRoot = [IO.Path]::GetPathRoot($DataDir)
try {
    $drive = New-Object IO.DriveInfo($driveRoot)
    if ($drive.DriveType -ne [IO.DriveType]::Fixed) { Die "data directory must be on a local fixed disk (drive type: $($drive.DriveType))" }
} catch { }
Set-DataAcl $DataDir
Set-DataAcl (Join-Path $DataDir 'logs')

# ---------------------------------------------------------------- import distro
$wslDir = Join-Path $DataDir 'wsl'
if (-not $existingDistro) {
    if (-not (Test-Path $rootfs)) { Die "missing rootfs: $rootfs" }
    New-Item -ItemType Directory -Force -Path $wslDir | Out-Null
    Set-DataAcl $wslDir
    Log "importing WSL distro $Distro (rootfs $([math]::Round((Get-Item $rootfs).Length / 1MB)) MB); this can take several minutes"
    $out = & $WslExe --import $Distro $wslDir $rootfs --version 2 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) {
        Log ("wsl import failed: " + (($out -replace '\s+', ' ').Trim()))
        exit 1
    }
    $existingDistro = $true
} else {
    Log "reusing existing WSL distro $Distro (version $existingVersion)"
}

if (-not (Test-WslReady)) { Die 'WSL2 became unavailable after import' }
$distroVersion = Get-WslDistroVersion
if (-not $distroVersion) { Die 'the imported WSL distro is incomplete (missing /opt/weknora/VERSION)' }
Log "WSL distro ready, WeKnora $distroVersion"

# If the instance already has internal ports, keep them. The Windows-facing
# ports are stored in the registry above.
$instanceFile = Get-WslInstanceFile
if ($instanceFile -match '(?m)^WK_APP_PORT=(\d+)') { $WslApiPort = [int]$Matches[1] }
if ($instanceFile -match '(?m)^WK_FRONTEND_PORT=(\d+)') { $WslUiPort = [int]$Matches[1] }

# Stop a previous scheduled instance before touching the stack. A newly
# imported distro must not be terminated here: the terminate can race with
# the first boot script and kill it before it initializes anything.
if ($hadExistingInstance) {
    try { Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue | Out-Null } catch { }
    Remove-PortProxy $ApiPort
    Remove-PortProxy $UiPort
    if ($refreshPrograms) {
        Log "stopping existing WSL distro to refresh program files"
        & $WslExe --terminate $Distro 2>$null | Out-Null
        if (-not (Wait-WslStopped 120)) {
            Die 'existing WSL distro did not stop; cannot refresh program files'
        }
        # The rootfs is large, but only /opt/weknora contains the program files.
        # Keep the Docker image store, containers and /srv/weknora data untouched;
        # the package's image tars are also excluded because existing images are
        # already loaded into the Docker data root.
        $wslRootfs = '/mnt/' + $rootfs.Substring(0, 1).ToLowerInvariant() + $rootfs.Substring(2).Replace('\', '/')
        Log "refreshing /opt/weknora from $rootfs"
        $tarArgs = @('-d', $Distro, '-u', 'root', '--', 'tar', '-xf', $wslRootfs,
            '-C', '/', '--exclude=./opt/weknora/images',
            '--exclude=./opt/weknora/images/*', './opt/weknora')
        $refreshOut = ''
        $refreshCode = 0
        try {
            $ErrorActionPreference = 'Continue'
            $refreshOut = & $WslExe @tarArgs 2>&1 | Out-String
            $refreshCode = $LASTEXITCODE
        } catch {
            $refreshCode = 1
            $refreshOut = $_.Exception.Message
        } finally {
            $ErrorActionPreference = 'Stop'
        }
        if ($refreshCode -ne 0) {
            Log ("WSL program refresh failed: " + (($refreshOut -replace '\s+', ' ').Trim()))
            Die 'failed to update program files in the existing WSL distro'
        }
        Log 'program files in existing WSL distro refreshed'
    }
    # Do not terminate the distro again after the refresh. A terminate followed
    # immediately by a new WSL start can race with the WSL VM shutdown and kill
    # the first boot script. The refreshed distro is already running here.
}

# ---------------------------------------------------------------- initialize inside WSL
Log "initializing the stack inside WSL (offline image loading on first run)"
$oldWslEnv = $env:WSLENV
$env:WK_APP_PORT = "$WslApiPort"
$env:WK_FRONTEND_PORT = "$WslUiPort"
$env:WK_UI_URL = "http://127.0.0.1:$UiPort"
$env:WSLENV = 'WK_APP_PORT:WK_FRONTEND_PORT:WK_UI_URL'
if ($oldWslEnv) { $env:WSLENV = "$($env:WSLENV):$oldWslEnv" }
$initOut = ''
$initCode = 0
$oldEap = $ErrorActionPreference
try {
    # The WSL boot script writes its progress to stderr. With
    # ErrorActionPreference=Stop, PowerShell turns the first stderr line into
    # a terminating error and kills the WSL child. Keep Continue for this
    # native call and capture the real exit code.
    $ErrorActionPreference = 'Continue'
    $initOut = & $WslExe -d $Distro -u root -- /opt/weknora/scripts/weknora-wsl-boot.sh --once 2>&1 | Out-String
    $initCode = $LASTEXITCODE
} catch {
    $initCode = 1
    $initOut = $_.Exception.Message
} finally {
    $ErrorActionPreference = $oldEap
    $env:WSLENV = $oldWslEnv
    Remove-Item Env:WK_APP_PORT -ErrorAction SilentlyContinue
    Remove-Item Env:WK_FRONTEND_PORT -ErrorAction SilentlyContinue
    Remove-Item Env:WK_UI_URL -ErrorAction SilentlyContinue
}
if ($initCode -ne 0) {
    Log "in-WSL initialization failed (exit $initCode): $(($initOut -replace '\s+', ' ').Trim())"
    try {
        $tail = & $WslExe -d $Distro -u root -- tail -n 80 /srv/weknora/logs/boot.log 2>&1 | Out-String
        Log "boot log tail:`n$tail"
    } catch { }
    exit 1
}

# ---------------------------------------------------------------- admin credentials
$adminFileWin = Join-Path $DataDir 'admin-login.txt'
try {
    $adminText = & $WslExe -d $Distro -u root -- cat /srv/weknora/secrets/admin-login.txt 2>$null | Out-String
    if ($LASTEXITCODE -eq 0 -and $adminText.Trim()) {
        $adminText = $adminText -replace "`0", ''
        $adminText = $adminText -replace "http://127\.0\.0\.1:$WslApiPort", "http://127.0.0.1:$ApiPort"
        [IO.File]::WriteAllText($adminFileWin, $adminText, (New-Object Text.UTF8Encoding($false)))
        Set-DataAcl $adminFileWin
        Log "administrator credentials copied to $adminFileWin"
    } else {
        Log 'administrator credentials file is not present yet'
    }
} catch { Log "could not copy admin credentials: $($_.Exception.Message)" }

# Leave the WSL instance running. The scheduled-task watchdog can take over
# without a terminate/start race; the one-shot init process has already exited.

# ---------------------------------------------------------------- startup task
$bootScript = Join-Path $InstallDir 'scripts\boot-task.ps1'
if (-not (Test-Path $bootScript)) { Die "missing startup wrapper: $bootScript" }
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$bootLog = Join-Path $DataDir 'logs\boot-task.log'
$actionArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$bootScript`" -Distro `"$Distro`" -ApiPort $ApiPort -UiPort $UiPort -WslApiPort $WslApiPort -WslUiPort $WslUiPort -LogFile `"$bootLog`""
$action = New-ScheduledTaskAction -Execute $ps -Argument $actionArgs
# Start at boot and whenever any Windows user signs in. The task runs as the
# installing account (S4U), so a new user can bring the shared service up even
# if the installing account is signed out; the new user still needs no WSL.
$triggers = @((New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -AtLogOn))
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Seconds 0) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
    -MultipleInstances IgnoreNew
Stop-ExistingTask
$registered = $false
if ($TaskPassword) {
    try {
        Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $triggers -Settings $settings -Force `
            -User $TaskUser -Password $TaskPassword -RunLevel Highest | Out-Null
        $registered = $true
        Log 'startup task registered with password logon'
    } catch { Log "password-logon task registration failed: $($_.Exception.Message)" }
}
if (-not $registered) {
    try {
        $principal = New-ScheduledTaskPrincipal -UserId $TaskUser -LogonType S4U -RunLevel Highest
        Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $triggers -Settings $settings -Principal $principal -Force | Out-Null
        $registered = $true
        Log 'startup task registered with S4U logon'
    } catch { Log "S4U task registration failed: $($_.Exception.Message)" }
}
if (-not $registered) { Die 'could not register the WeKnora startup task' }

# Remove stale proxy rules before starting; the wrapper re-adds them with the current WSL IP.
Remove-PortProxy $ApiPort
Remove-PortProxy $UiPort
try { Start-ScheduledTask -TaskName $TaskName -ErrorAction Stop | Out-Null } catch { Log "Start-ScheduledTask failed: $($_.Exception.Message)" }

$healthy = $false
for ($i = 0; $i -lt 120; $i++) {
    if (Test-LocalHealth $ApiPort) { $healthy = $true; break }
    if ($i -ge 10) {
        try {
            $taskState = (Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop).State
            if ($taskState -eq 'Ready') { Log "startup task exited before the health endpoint became available"; break }
        } catch { }
    }
    Start-Sleep -Seconds 3
}
if ($healthy) {
    # Do not report success if the task dies right after it briefly opened the port.
    Start-Sleep -Seconds 5
    if (-not (Test-LocalHealth $ApiPort)) { $healthy = $false }
}
if (-not $healthy) {
    Log "Windows loopback health check failed for http://127.0.0.1:$ApiPort/health"
    try {
        $info = Get-ScheduledTaskInfo -TaskName $TaskName -ErrorAction Stop
        Log "task last run result: $($info.LastTaskResult), last run: $($info.LastRunTime)"
    } catch { }
    Die "Windows loopback health check failed for http://127.0.0.1:$ApiPort/health"
}

# ---------------------------------------------------------------- success
try {
    if (Test-Path (Join-Path $InstallDir 'wsl\rootfs.tar')) { Remove-Item (Join-Path $InstallDir 'wsl\rootfs.tar') -Force -ErrorAction SilentlyContinue }
} catch { }
Set-State 'PendingReboot' '0'
Log "installation complete: UI http://127.0.0.1:$UiPort, API http://127.0.0.1:$ApiPort"
exit 0
