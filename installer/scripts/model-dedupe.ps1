#Requires -Version 5.1
<#
.SYNOPSIS
    清理当前实例里重复注册的模型记录（同名、同类型、同端点）。

.DESCRIPTION
    早期插件版本每次激活都可能重复登记对话模型，导致 /models 里出现十几条同名记录。
    本脚本按「类型 + 名称 + base_url」分组，每组保留：
      * 仍被知识库或 Agent 引用的记录；
      * is_default 为真的记录；
      * 最早创建的一条作为兜底。
    其余通过 DELETE /models/:id 删除；服务端会拒绝删除「在用」模型，脚本跳过并继续。

    默认只列出计划，加 -Apply 才真正删除。

.PARAMETER Port
    实例端口；省略时读 instance.json。
.PARAMETER Apply
    真正执行删除；不加时只打印计划。
#>
[CmdletBinding()]
param(
    [int]$Port = 0,
    [switch]$Apply
)

$ErrorActionPreference = "Stop"
$scriptDir = $PSScriptRoot
. (Join-Path $scriptDir "_common.ps1")

$root = Get-WkRoot
$logFile = Join-Path $root "logs\model-dedupe.log"

function Write-ModelLog([string]$message) {
    try {
        $dir = Split-Path $logFile -Parent
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        Add-Content -Path $logFile -Value ("{0}  {1}" -f (Get-Date).ToString("s"), $message) -Encoding UTF8
    } catch { }
}

$instance = Read-WkInstance
if (-not $Port) {
    if (-not $instance -or -not $instance.port) { Write-Host "没有实例可处理"; exit 0 }
    $Port = [int]$instance.port
}
if (-not (Test-WkHealthy $Port)) { Write-Host "服务未就绪（端口 $Port）"; exit 0 }

$credFile = Join-Path $root "credentials.json"
if (-not (Test-Path $credFile)) { Write-Host "缺少 credentials.json"; exit 0 }
$cred = Get-Content $credFile -Raw -Encoding UTF8 | ConvertFrom-Json
if (-not $cred.apiKey) { Write-Host "credentials.json 里没有 apiKey"; exit 0 }

$apiBase = "http://127.0.0.1:$Port/api/v1"
$headers = @{ "X-API-Key" = $cred.apiKey }
function Get-Api([string]$Path) { return Invoke-RestMethod -Uri "$apiBase$Path" -Headers $headers -TimeoutSec 30 }
function Get-ApiList([string]$Path) {
    $resp = Get-Api $Path
    if ($resp -is [array]) { return @($resp) }
    if ($resp.data) { return @($resp.data) }
    return @()
}

# 函数返回数组时 PowerShell 会解包成单个对象，这里统一用 @() 兜住
$models = @(Get-ApiList "/models")
$kbs = @(Get-ApiList "/knowledge-bases")
$agents = @(Get-ApiList "/agents")

$referenced = New-Object 'System.Collections.Generic.HashSet[string]'
foreach ($kb in $kbs) {
    foreach ($field in @("embedding_model_id", "summary_model_id")) {
        $value = $kb.$field
        if ($value) { [void]$referenced.Add([string]$value) }
    }
    if ($kb.vlm_config -and $kb.vlm_config.model_id) { [void]$referenced.Add([string]$kb.vlm_config.model_id) }
}
foreach ($agent in $agents) {
    $cfg = $agent.config
    if (-not $cfg) { continue }
    foreach ($field in @("model_id", "rerank_model_id", "vlm_model_id", "asr_model_id", "query_understand_model_id")) {
        $value = $cfg.$field
        if ($value) { [void]$referenced.Add([string]$value) }
    }
}

Write-Host ("models={0} kb={1} agents={2}" -f $models.Count, $kbs.Count, $agents.Count)

$groups = @{}
foreach ($model in $models) {
    $baseUrl = ""
    if ($model.parameters -and $model.parameters.base_url) { $baseUrl = [string]$model.parameters.base_url }
    $key = "{0}|{1}|{2}" -f $model.type, $model.name, $baseUrl
    if (-not $groups.ContainsKey($key)) { $groups[$key] = New-Object System.Collections.ArrayList }
    [void]$groups[$key].Add($model)
}

$doomed = New-Object System.Collections.ArrayList
foreach ($key in $groups.Keys) {
    $rows = @($groups[$key] | Sort-Object { [string]$_.created_at })
    if ($rows.Count -lt 2) { continue }
    $keep = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($row in $rows) {
        if ($referenced.Contains([string]$row.id) -or $row.is_default) { [void]$keep.Add([string]$row.id) }
    }
    foreach ($row in $rows) {
        if (-not $keep.Contains([string]$row.id)) { [void]$keep.Add([string]$row.id); break }
    }
    $drop = @($rows | Where-Object { -not $keep.Contains([string]$_.id) -and -not $_.is_builtin })
    Write-Host ("group {0}: total={1} keep={2} drop={3}" -f $key, $rows.Count, $keep.Count, $drop.Count)
    foreach ($row in $drop) { [void]$doomed.Add($row) }
}

if ($doomed.Count -eq 0) { Write-Host "没有重复记录"; exit 0 }

if (-not $Apply) {
    Write-Host ""
    Write-Host "以下记录将被删除（加 -Apply 执行）："
    foreach ($row in $doomed) { Write-Host ("  {0}  {1} [{2}]" -f $row.id, $row.name, $row.type) }
    exit 0
}

$deleted = 0
$refused = 0
foreach ($row in $doomed) {
    try {
        Invoke-RestMethod -Uri "$apiBase/models/$($row.id)" -Method Delete -Headers $headers -TimeoutSec 30 | Out-Null
        $deleted++
    } catch {
        $refused++
        Write-Host ("跳过（在用或不可删）：{0}" -f $row.id)
    }
}
Write-Host ("deleted={0} refused={1}" -f $deleted, $refused)
Write-ModelLog ("dedupe deleted={0} refused={1}" -f $deleted, $refused)
exit 0
