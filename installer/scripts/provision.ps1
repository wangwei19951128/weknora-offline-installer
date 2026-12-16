#Requires -Version 5.1
<#
.SYNOPSIS
    为当前 Windows 用户静默开户：注册本地账号 → 建 API Key → 落盘凭据。

.DESCRIPTION
    Plan A：用户永远不知道 WeKnora 有"账号"这回事。本脚本由启动器/DSH 插件调用，幂等：
      1. 已有凭据且 API Key 仍有效 → 直接退出
      2. 否则注册（409 视为已存在）→ 登录 → 建 key（full_access）
      3. 把 API Key 与 DPAPI 加密的密码写到 %LOCALAPPDATA%\WeKnora Lite\credentials.json
      4. 目录 ACL 只允许当前用户与管理员

.PARAMETER BaseUrl
    默认从 instance.json 的端口拼出 http://127.0.0.1:<port>

.PARAMETER Rotate
    强制重新登录并换一把新的 API Key
#>
[CmdletBinding()]
param(
    [string]$BaseUrl = "",
    [string]$Email = "",
    [string]$Password = "",
    [string]$Username = "",
    [switch]$Rotate
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "_common.ps1")

function Fail([string]$m) { Write-Host "[provision][错误] $m" -ForegroundColor Red; exit 1 }
function Info([string]$m) { Write-Host "[provision] $m" }

$root = Get-WkRoot
if (-not $root) { Fail "拿不到用户目录" }

$instance = Read-WkInstance
if (-not $BaseUrl) {
    if (-not $instance) { Fail "实例未初始化（先运行 user-start.ps1）" }
    $BaseUrl = "http://127.0.0.1:$($instance.port)"
}
$BaseUrl = $BaseUrl.TrimEnd('/')
$api = "$BaseUrl/api/v1"

$credFile = Join-Path $root "credentials.json"
$pwdFile = Join-Path $root "password.dpapi"
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Get-ExistingCredential {
    if (-not (Test-Path $credFile)) { return $null }
    try { return (Get-Content $credFile -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function Test-ApiKey([string]$key) {
    if (-not $key) { return $false }
    try {
        $r = Invoke-WebRequest -Uri "$api/knowledge-bases" -Headers @{ "X-API-Key" = $key } `
            -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
        return ($r.StatusCode -eq 200)
    } catch {
        return $false
    }
}

function Restore-Password {
    if (-not (Test-Path $pwdFile)) { return "" }
    try {
        $enc = [System.IO.File]::ReadAllText($pwdFile)
        $sec = ConvertTo-SecureString $enc
        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
        try { return [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
        finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    } catch { return "" }
}

# ---------------------------------------------------------------- 0. 已有凭据
$existing = Get-ExistingCredential
if ($existing -and (-not $Rotate)) {
    if (Test-ApiKey $existing.apiKey) {
        Info "已有有效凭据，跳过开户"
        exit 0
    }
    Info "旧 API Key 失效，尝试用保存的密码重新登录"
    if (-not $Email) { $Email = $existing.email }
    if (-not $Password) { $Password = Restore-Password }
}

# ---------------------------------------------------------------- 1. 默认身份
$userPart = ($env:USERNAME.ToLower() -replace '[^a-z0-9._-]', '')
if (-not $userPart) { $userPart = "user" }
if (-not $Email) { $Email = "$userPart@weknora.local" }
if (-not $Username) { $Username = $userPart }
if (-not $Password) {
    $Password = "Wk" + (New-WkHex 12)   # 24 字符，含字母数字
}

# ---------------------------------------------------------------- 2. 健康检查
if (-not (Test-WkHealthy ([int]($instance.port)))) {
    Fail "WeKnora 还没就绪：$BaseUrl（先等 /health 返回 200）"
}

# ---------------------------------------------------------------- 3. 注册
$registered = $false
try {
    $body = @{ username = $Username; email = $Email; password = $Password } | ConvertTo-Json
    Invoke-RestMethod -Uri "$api/auth/register" -Method Post -Body $body `
        -ContentType "application/json" -TimeoutSec 20 | Out-Null
    $registered = $true
    Info "已注册本地账号：$Email"
} catch {
    $status = 0
    if ($_.Exception.Response -and $_.Exception.Response.StatusCode) { $status = [int]$_.Exception.Response.StatusCode }
    if ($status -eq 409) {
        Info "账号已存在，直接登录"
        if (-not $Password) { Fail "账号已存在且没有可用密码，无法登录" }
    } else {
        Fail "注册失败（HTTP $status）：$($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------- 4. 登录
try {
    $login = Invoke-RestMethod -Uri "$api/auth/login" -Method Post `
        -Body (@{ email = $Email; password = $Password } | ConvertTo-Json) `
        -ContentType "application/json" -TimeoutSec 20
} catch {
    Fail "登录失败：$($_.Exception.Message)。若账号已存在但密码不同，请用 -Rotate -Password 指定，或重置该用户数据。"
}

$token = $login.token
if (-not $token) { Fail "登录响应里没有 token：$($login | ConvertTo-Json -Compress)" }
$tenantId = $null
if ($login.active_tenant) { $tenantId = $login.active_tenant.id }
if (-not $tenantId -and $login.memberships -and $login.memberships.Count -gt 0) { $tenantId = $login.memberships[0].tenant_id }
if (-not $tenantId) { Fail "登录成功但没有工作空间（active_tenant 为空），无法建 API Key" }

# ---------------------------------------------------------------- 5. 建 API Key
$apiKey = $null
try {
    $resp = Invoke-RestMethod -Uri "$api/tenants/$tenantId/api-keys" -Method Post `
        -Headers @{ Authorization = "Bearer $token" } `
        -Body (@{ name = "dsh-local"; full_access = $true } | ConvertTo-Json) `
        -ContentType "application/json" -TimeoutSec 20
    # 创建接口的明文在 data.token（api_key 字段常被掩码或加密），依次尝试
    foreach ($candidate in @($resp.data.token, $resp.data.api_key, $resp.token, $resp.api_key, $resp.key)) {
        if ($candidate) { $apiKey = $candidate; break }
    }
} catch {
    Fail "创建 API Key 失败：$($_.Exception.Message)"
}
if (-not $apiKey) { Fail "创建 API Key 的响应里找不到 key：$($resp | ConvertTo-Json -Compress)" }

if (-not (Test-ApiKey $apiKey)) { Fail "新建的 API Key 校验不通过" }

# ---------------------------------------------------------------- 6. 落盘
$cred = [ordered]@{
    product    = "WeKnora Lite"
    baseUrl    = $BaseUrl
    apiBase    = $api
    email      = $Email
    username   = $Username
    tenantId   = $tenantId
    apiKey     = $apiKey
    createdAt  = (Get-Date).ToString("s")
}
[System.IO.File]::WriteAllText($credFile, ($cred | ConvertTo-Json), $utf8)

if ($registered -or -not (Test-Path $pwdFile)) {
    $sec = ConvertTo-SecureString $Password -AsPlainText -Force
    [System.IO.File]::WriteAllText($pwdFile, (ConvertFrom-SecureString $sec), $utf8)
}

# 只允许当前用户读取（Administrators 可接管所有权，不额外授权，避免非管理员时授权失败）
$sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
foreach ($p in @($credFile, $pwdFile)) {
    if (-not (Test-Path $p)) { continue }
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & icacls.exe "$p" /inheritance:r /grant:r "*${sid}:F" 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) { Write-Host "[provision][警告] 收紧 $([System.IO.Path]::GetFileName($p)) 权限失败（不影响使用）" }
    } catch {
        Write-Host "[provision][警告] 收紧权限异常：$($_.Exception.Message)"
    } finally {
        $ErrorActionPreference = $prev
    }
}

Info "开户完成：tenant=$tenantId  key=$($apiKey.Substring(0, [Math]::Min(8, $apiKey.Length)))..."
Write-Host "SUMMARY email=$Email tenant=$tenantId"
exit 0
