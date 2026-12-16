#Requires -Version 5.1
<#
.SYNOPSIS
    Sign a WeKnora Windows installer with an Authenticode certificate.

.DESCRIPTION
    Uses a certificate already in Cert:\CurrentUser\My, or imports a PFX.
    A timestamp server is optional (recommended for a publicly trusted cert).
    The script updates <Exe>.sha256 after signing.

.EXAMPLE
    .\build\sign-windows-installer.ps1 -Exe .\dist\WeKnora-Shared-Setup-v0.9.1.exe `
      -Thumbprint 0950897BA80EF7F9FD30DFE901514F65BFCE3342

.EXAMPLE
    .\build\sign-windows-installer.ps1 -Exe .\dist\WeKnora-Shared-Setup-v0.9.1.exe `
      -PfxPath D:\secure\company-codesign.pfx -PfxPassword '***' `
      -TimestampServer http://timestamp.digicert.com
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [string]$Thumbprint = '',
    [string]$PfxPath = '',
    [string]$PfxPassword = '',
    [string]$TimestampServer = ''
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path $Exe)) { throw "file not found: $Exe" }
$cert = $null
if ($PfxPath) {
    if (-not (Test-Path $PfxPath)) { throw "PFX not found: $PfxPath" }
    $secure = ConvertTo-SecureString -String $PfxPassword -AsPlainText -Force
    $imported = Import-PfxCertificate -FilePath $PfxPath -CertStoreLocation 'Cert:\CurrentUser\My' -Password $secure
    if ($imported -is [array]) { $cert = $imported[0] } else { $cert = $imported }
} elseif ($Thumbprint) {
    $cert = Get-ChildItem -Path "Cert:\CurrentUser\My\$Thumbprint" -ErrorAction Stop
} else {
    $cert = Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert | Where-Object { $_.Subject -eq 'CN=WeKnora Shared Self-Signed' } | Select-Object -First 1
}
if (-not $cert) { throw 'signing certificate not found' }
if (-not $cert.HasPrivateKey) { throw 'signing certificate has no private key' }

$params = @{
    FilePath = $Exe
    Certificate = $cert
    HashAlgorithm = 'SHA256'
    Force = $true
}
if ($TimestampServer) { $params.TimestampServer = $TimestampServer }
$sig = Set-AuthenticodeSignature @params
$hash = (Get-FileHash -Path $Exe -Algorithm SHA256).Hash.ToLowerInvariant()
$sidecar = "$Exe.sha256"
[IO.File]::WriteAllText($sidecar, "$hash  $(Split-Path -Leaf $Exe)`n", (New-Object Text.UTF8Encoding($false)))
Write-Host "signature status: $($sig.Status)"
Write-Host "signer: $($cert.Subject)"
Write-Host "thumbprint: $($cert.Thumbprint)"
Write-Host "sha256: $hash"
Write-Host "sidecar: $sidecar"
if ($sig.Status -ne 'Valid') {
    Write-Host 'NOTE: the signature is embedded; status is not Valid because the signing root is not trusted on this machine or the timestamp failed.'
}
