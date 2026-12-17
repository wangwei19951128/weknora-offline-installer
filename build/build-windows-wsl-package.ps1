#Requires -Version 5.1
<#
.SYNOPSIS
    Assemble and compile the WeKnora Shared Windows/WSL2 installer.

.DESCRIPTION
    Inputs:
      - rootfs.tar: WSL rootfs containing Ubuntu 22.04 userland, Docker engine,
        compose, the five offline WeKnora images and the WSL boot scripts.
      - wsl.msi:    WSL runtime installer for machines where WSL is not ready.
    The rootfs is built separately in Linux/WSL (see installer/windows-shared).

.EXAMPLE
    .\build\build-windows-wsl-package.ps1
#>
[CmdletBinding()]
param(
    [string]$Version = '0.9.1',
    [string]$VersionTag = 'v0.9.1',
    [string]$RootfsTar = '',
    [string]$WslMsi = '',
    [string]$OutputDir = '',
    [string]$Iscc = ''
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot
$Work = Join-Path $RepoRoot '.build\windows-shared'
$Payload = Join-Path $Work 'payload'
if (-not $OutputDir) { $OutputDir = Join-Path $RepoRoot 'dist' }
if (-not $RootfsTar) { $RootfsTar = Join-Path $Work 'rootfs.tar' }
if (-not $WslMsi) { $WslMsi = Join-Path $RepoRoot 'dist\payload\docreader\wsl.msi' }
if (-not $Iscc) {
    $candidates = @(
        "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
        'C:\Program Files (x86)\Inno Setup 6\ISCC.exe',
        'C:\Program Files\Inno Setup 6\ISCC.exe'
    )
    foreach ($c in $candidates) { if (Test-Path $c) { $Iscc = $c; break } }
}

function Fail([string]$m) { Write-Host "build failed: $m" -ForegroundColor Red; exit 1 }
if (-not (Test-Path $Iscc)) { Fail 'ISCC.exe not found; pass -Iscc' }
if (-not (Test-Path $RootfsTar)) { Fail "rootfs tar not found: $RootfsTar" }
if (-not (Test-Path $WslMsi)) { Fail "wsl.msi not found: $WslMsi" }
$Nssm = Join-Path $RepoRoot 'installer\windows-shared\tools\nssm.exe'
if (-not (Test-Path $Nssm)) { Fail "NSSM service wrapper not found: $Nssm" }

Remove-Item -Path $Payload -Recurse -Force -ErrorAction SilentlyContinue
foreach ($d in @('scripts', 'docs', 'wsl', 'tools')) { New-Item -ItemType Directory -Force -Path (Join-Path $Payload $d) | Out-Null }
Copy-Item -Path (Join-Path $RepoRoot 'installer\windows-shared\scripts\*') -Destination (Join-Path $Payload 'scripts') -Force
Copy-Item -Path (Join-Path $RepoRoot 'installer\windows-shared\docs\README-WindowsShared.md') -Destination (Join-Path $Payload 'docs') -Force
Copy-Item -Path (Join-Path $RepoRoot 'installer\windows-shared\tools\*') -Destination (Join-Path $Payload 'tools') -Force
Copy-Item -Path $RootfsTar -Destination (Join-Path $Payload 'wsl\rootfs.tar') -Force
Copy-Item -Path $WslMsi -Destination (Join-Path $Payload 'wsl\wsl.msi') -Force
Copy-Item -Path (Join-Path $RepoRoot 'installer\windows-shared\weknora.ico') -Destination (Join-Path $Payload 'weknora.ico') -Force
[IO.File]::WriteAllText((Join-Path $Payload 'VERSION'), "$Version`n", (New-Object Text.UTF8Encoding($false)))

# Basic ASCII check for the PowerShell files (Windows PowerShell 5.1 reads
# UTF-8 without BOM as ANSI; keep these scripts ASCII-only).
Get-ChildItem (Join-Path $Payload 'scripts') -Filter *.ps1 | ForEach-Object {
    $raw = [IO.File]::ReadAllText($_.FullName)
    if ($raw.ToCharArray() | Where-Object { [int]$_ -gt 127 } | Select-Object -First 1) {
        Fail "non-ASCII character in $($_.Name); keep PowerShell installer scripts ASCII-only"
    }
}

$iss = Join-Path $RepoRoot 'installer\windows-shared\weknora-shared.iss'
Write-Host "[build] compiling $iss"
& $Iscc "/DAppVersion=$Version" "/DAppVersionTag=$VersionTag" "/DPayloadDir=$Payload" "/DOutputDir=$OutputDir" $iss
if ($LASTEXITCODE -ne 0) { Fail "ISCC exited with $LASTEXITCODE" }
$exe = Join-Path $OutputDir "WeKnora-Shared-Setup-$VersionTag.exe"
if (-not (Test-Path $exe)) { Fail "expected installer not found: $exe" }
$hash = (Get-FileHash -Path $exe -Algorithm SHA256).Hash.ToLowerInvariant()
$side = "$exe.sha256"
[IO.File]::WriteAllText($side, "$hash  $(Split-Path -Leaf $exe)`n", (New-Object Text.UTF8Encoding($false)))
Write-Host "[build] output: $exe"
Write-Host "[build] SHA256: $hash"
