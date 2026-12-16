#Requires -Version 5.1
<#
.SYNOPSIS
    为本用户实例准备只读 MCP 端点，并把 DSH 侧 bundle 渲染到用户目录（幂等）。

.DESCRIPTION
    1. 用 credentials.json 里的 API Key 在本机实例上找端点「DSH MCP 接入」：
       没有就创建（只开检索/问答/wiki，限速 120/分钟）；已存在就轮换 token
       （token 只在创建或轮换时返回一次，所以每次重建都必须轮换）。
    2. 把安装包铺好的模板（默认 C:\ProgramData\WeKnora\plugin\weknora-mcp）复制到
       %LOCALAPPDATA%\WeKnora Lite\mcp-bundle\weknora-mcp，
       再按 cordis.patch.template.yml 渲染出含真实 token 的 cordis.patch.yml。
    3. 目标 patch 已存在且未加 -Force 时直接跳过。任何失败只写日志，退出码仍为 0。

    渲染出来的目录交给用户在 DSH 里「插件 → 添加本地插件」安装；本脚本不碰 DSH 配置。

.PARAMETER Port
    实例端口；省略时读 instance.json。
.PARAMETER TemplateDir
    模板目录；省略时用 ProgramData 下安装包铺好的副本。
.PARAMETER Force
    强制重建：轮换 token 并覆盖已生成的 patch。
#>
[CmdletBinding()]
param(
    [int]$Port = 0,
    [string]$TemplateDir = "",
    [switch]$Force
)

$ErrorActionPreference = "Stop"
$scriptDir = $PSScriptRoot
. (Join-Path $scriptDir "_common.ps1")

$endpointName = "DSH MCP 接入"
$root = Get-WkRoot
$logFile = Join-Path $root "logs\mcp-endpoint.log"

function Write-McpLog([string]$message) {
    try {
        $dir = Split-Path $logFile -Parent
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        Add-Content -Path $logFile -Value ("{0}  {1}" -f (Get-Date).ToString("s"), $message) -Encoding UTF8
    } catch { }
}

function Invoke-McpApi([string]$Method, [string]$Uri, $Body) {
    $headers = @{ "X-API-Key" = $script:apiKey }
    if ($null -eq $Body) {
        return Invoke-RestMethod -Uri $Uri -Method $Method -Headers $headers -TimeoutSec 30 -ErrorAction Stop
    }
    $json = $Body | ConvertTo-Json -Depth 6 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    return Invoke-RestMethod -Uri $Uri -Method $Method -Headers $headers `
        -ContentType "application/json; charset=utf-8" -Body $bytes -TimeoutSec 30 -ErrorAction Stop
}

try {
    $instance = Read-WkInstance
    if (-not $Port) {
        if (-not $instance -or -not $instance.port) { Write-McpLog "没有实例，跳过"; exit 0 }
        $Port = [int]$instance.port
    }
    if (-not (Test-WkHealthy $Port)) { Write-McpLog "服务未就绪（端口 $Port），跳过"; exit 0 }

    $credFile = Join-Path $root "credentials.json"
    if (-not (Test-Path $credFile)) { Write-McpLog "缺少 credentials.json，跳过"; exit 0 }
    $cred = Get-Content $credFile -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $cred.apiKey) { Write-McpLog "credentials.json 里没有 apiKey，跳过"; exit 0 }
    $script:apiKey = $cred.apiKey

    if (-not $TemplateDir) { $TemplateDir = Join-Path $env:ProgramData "WeKnora\plugin\weknora-mcp" }
    $templateFile = Join-Path $TemplateDir "cordis.patch.template.yml"
    if (-not (Test-Path $templateFile)) { Write-McpLog "模板缺失：$templateFile"; exit 0 }

    $bundleDir = Join-Path $root "mcp-bundle\weknora-mcp"
    $patchFile = Join-Path $bundleDir "cordis.patch.yml"
    if ((Test-Path $patchFile) -and -not $Force) { exit 0 }

    $base = "http://127.0.0.1:$Port/api/v1"
    $list = Invoke-McpApi "GET" "$base/mcp-endpoints" $null
    $existing = @($list.data) | Where-Object { $_ -and $_.name -eq $endpointName } | Select-Object -First 1

    if ($existing) {
        $resp = Invoke-McpApi "POST" "$base/mcp-endpoints/$($existing.id)/rotate-token" $null
    } else {
        $resp = Invoke-McpApi "POST" "$base/mcp-endpoints" @{
            name                 = $endpointName
            description          = "DSH 只读接入：检索 / 问答 / wiki"
            enabled              = $true
            tools                = @(
                "list_knowledge_bases", "search_knowledge", "grep_chunks",
                "list_documents", "read_document", "ask",
                "wiki_search", "wiki_read_page", "wiki_index"
            )
            rate_limit_per_minute = 120
        }
    }

    $token = $resp.data.token
    $path = $resp.data.path
    if (-not $token -or -not $path) { Write-McpLog "端点响应里没有 token/path，跳过"; exit 0 }

    if (-not (Test-Path $bundleDir)) { New-Item -ItemType Directory -Path $bundleDir -Force | Out-Null }
    foreach ($item in @("package.json", "README.md", "icon.svg")) {
        $src = Join-Path $TemplateDir $item
        if (Test-Path $src) { Copy-Item $src (Join-Path $bundleDir $item) -Force }
    }
    $localeSrc = Join-Path $TemplateDir "locale"
    if (Test-Path $localeSrc) {
        $localeDst = Join-Path $bundleDir "locale"
        if (-not (Test-Path $localeDst)) { New-Item -ItemType Directory -Path $localeDst -Force | Out-Null }
        Copy-Item (Join-Path $localeSrc "*.json") $localeDst -Force
    }

    $url = "http://127.0.0.1:$Port$path"
    # 用 .NET 读，避免 Get-Content 在无 BOM 时按 ANSI 解码
    $text = [System.IO.File]::ReadAllText($templateFile, [System.Text.Encoding]::UTF8)
    $text = $text.Replace("__MCP_URL__", $url).Replace("__MCP_TOKEN__", $token)
    [System.IO.File]::WriteAllText($patchFile, $text, (New-Object System.Text.UTF8Encoding($false)))

    Write-McpLog "已生成 bundle：$bundleDir（端点「$endpointName」，$url）"
}
catch {
    Write-McpLog "失败：$($_.Exception.Message)"
}
exit 0
