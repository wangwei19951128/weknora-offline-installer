#Requires -Version 5.1
<#
.SYNOPSIS
    探测本机推理服务，并把模型预置成该用户的 config\builtin_models.yaml。

.DESCRIPTION
    目标机模型由外部单独安装，WeKnora 只需要知道"用哪个模型"：
      1. 列出推理服务上的模型（Ollama /api/tags 或 OpenAI 兼容 /v1/models）
      2. 校验对话/向量/视觉模型是否存在
      3. 用一条短文本实测 embedding，得到真实维度（维度错了建库就废）
      4. 生成 builtin_models.yaml（每个 Windows 用户一份），WeKnora 启动时自动同步进 models 表

.PARAMETER Endpoint
    Ollama 默认 http://127.0.0.1:11434；OpenAI 兼容服务填到 /v1 之前，如 http://127.0.0.1:8000

.PARAMETER Protocol
    ollama 或 openai

.EXAMPLE
    .\model-config.ps1 -Endpoint http://127.0.0.1:11434 -ChatModel qwen2.5:7b `
        -EmbeddingModel bge-m3 -VlmModel qwen2.5vl:7b
#>
[CmdletBinding()]
param(
    [string]$Endpoint = "http://127.0.0.1:11434",
    [ValidateSet("ollama", "openai")][string]$Protocol = "ollama",
    [string]$ChatModel = "",
    [string]$EmbeddingModel = "",
    [int]$EmbeddingDim = 0,
    [string]$VlmModel = "",
    [string]$ApiKey = "",
    [string]$OutFile = ""
)

$ErrorActionPreference = "Stop"

function Fail([string]$m) { Write-Host "[model-config][错误] $m" -ForegroundColor Red; exit 1 }
function Info([string]$m) { Write-Host "[model-config] $m" }

if (-not $OutFile) { $OutFile = Join-Path $env:LOCALAPPDATA "WeKnora Lite\builtin_models.yaml" }
$Endpoint = $Endpoint.TrimEnd('/')
if (-not $ChatModel -and -not $EmbeddingModel) { Fail "至少要给一个 -ChatModel 或 -EmbeddingModel" }

$headers = @{}
if ($ApiKey) { $headers["Authorization"] = "Bearer $ApiKey" }

# ---------------------------------------------------------------- 1. 列模型
$available = @()
if ($Protocol -eq "ollama") {
    try {
        $tags = Invoke-RestMethod -Uri "$Endpoint/api/tags" -TimeoutSec 10 -Headers $headers
        $available = @($tags.models | ForEach-Object { $_.name })
    } catch {
        Fail "连不上 Ollama：$Endpoint（$($_.Exception.Message)）"
    }
} else {
    $base = if ($Endpoint.EndsWith("/v1")) { $Endpoint } else { "$Endpoint/v1" }
    try {
        $list = Invoke-RestMethod -Uri "$base/models" -TimeoutSec 10 -Headers $headers
        $available = @($list.data | ForEach-Object { $_.id })
    } catch {
        Fail "连不上 OpenAI 兼容服务：$base/models（$($_.Exception.Message)）"
    }
}
Info "发现 $($available.Count) 个模型"

function Test-Present([string]$name) {
    if (-not $name) { return $true }
    $hit = $available | Where-Object { $_ -eq $name -or $_ -like "$name*" -or $_ -eq "$name:latest" }
    return [bool]$hit
}

if ($ChatModel -and -not (Test-Present $ChatModel)) { Fail "服务里没有对话模型「$ChatModel」。可用：$($available -join ', ')" }
if ($EmbeddingModel -and -not (Test-Present $EmbeddingModel)) { Fail "服务里没有向量模型「$EmbeddingModel」。可用：$($available -join ', ')" }
if ($VlmModel -and -not (Test-Present $VlmModel)) { Fail "服务里没有视觉模型「$VlmModel」。可用：$($available -join ', ')" }

# ---------------------------------------------------------------- 2. 实测维度
if ($EmbeddingModel) {
    $probe = "dimension probe"
    try {
        if ($Protocol -eq "ollama") {
            $body = @{ model = $EmbeddingModel; input = $probe } | ConvertTo-Json
            $resp = Invoke-RestMethod -Uri "$Endpoint/api/embed" -Method Post -Body $body `
                -ContentType "application/json" -TimeoutSec 60
            $measured = @($resp.embeddings[0]).Count
        } else {
            $base = if ($Endpoint.EndsWith("/v1")) { $Endpoint } else { "$Endpoint/v1" }
            $body = @{ model = $EmbeddingModel; input = $probe } | ConvertTo-Json
            $resp = Invoke-RestMethod -Uri "$base/embeddings" -Method Post -Body $body `
                -ContentType "application/json" -Headers $headers -TimeoutSec 60
            $measured = @($resp.data[0].embedding).Count
        }
    } catch {
        Fail "向量模型探测失败（$EmbeddingModel）：$($_.Exception.Message)"
    }

    if ($measured -le 0) { Fail "向量模型返回空向量，无法确定维度" }
    if ($EmbeddingDim -le 0) {
        $EmbeddingDim = $measured
        Info "实测向量维度：$measured"
    } elseif ($EmbeddingDim -ne $measured) {
        Fail "配置维度 $EmbeddingDim 与实测 $measured 不一致。建库后维度不可改，请以实测值为准。"
    } else {
        Info "向量维度校验通过：$measured"
    }
}

# ---------------------------------------------------------------- 3. 生成 YAML
$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("# 由 model-config.ps1 生成：$([DateTime]::Now.ToString('s'))")
$lines.Add("# 指向本机推理服务（$Protocol @ $Endpoint）；WeKnora 每次启动会同步进 models 表。")
$lines.Add("builtin_models:")

$sourceKind = if ($Protocol -eq "ollama") { "local" } else { "remote" }

if ($ChatModel) {
    $lines.Add("  - id: builtin-chat-default")
    $lines.Add("    type: KnowledgeQA")
    $lines.Add("    source: $sourceKind")
    $lines.Add("    is_default: true")
    $lines.Add("    name: $ChatModel")
    if ($Protocol -eq "openai") {
        $lines.Add("    parameters:")
        $lines.Add("      base_url: $Endpoint/v1")
        $lines.Add("      provider: openai")
        if ($ApiKey) { $lines.Add("      api_key: $ApiKey") }
    }
}

if ($EmbeddingModel) {
    $lines.Add("  - id: builtin-embedding-default")
    $lines.Add("    type: Embedding")
    $lines.Add("    source: $sourceKind")
    $lines.Add("    is_default: true")
    $lines.Add("    name: $EmbeddingModel")
    $lines.Add("    parameters:")
    if ($Protocol -eq "openai") {
        $lines.Add("      base_url: $Endpoint/v1")
        $lines.Add("      provider: openai")
        if ($ApiKey) { $lines.Add("      api_key: $ApiKey") }
    }
    $lines.Add("      embedding_parameters:")
    $lines.Add("        dimension: $EmbeddingDim")
    $lines.Add("        truncate_prompt_tokens: 0")
}

if ($VlmModel) {
    $lines.Add("  - id: builtin-vlm-default")
    $lines.Add("    type: VLLM")
    $lines.Add("    source: $sourceKind")
    $lines.Add("    is_default: true")
    $lines.Add("    name: $VlmModel")
    if ($Protocol -eq "openai") {
        $lines.Add("    parameters:")
        $lines.Add("      base_url: $Endpoint/v1")
        $lines.Add("      provider: openai")
        if ($ApiKey) { $lines.Add("      api_key: $ApiKey") }
    }
}

$dir = Split-Path -Parent $OutFile
if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
[System.IO.File]::WriteAllText($OutFile, (($lines -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))

Info "已写入 $OutFile"
Write-Host ("SUMMARY chat={0} embedding={1} dim={2} vlm={3}" -f $ChatModel, $EmbeddingModel, $EmbeddingDim, $VlmModel)

# 把端点与模型信息写进实例文件：插件初始化知识库时用它兜底（模型记录的 base_url 可能为空）
try {
    $root = Split-Path -Parent $OutFile
    $instFile = Join-Path $root "instance.json"
    if (Test-Path $instFile) {
        $inst = Get-Content $instFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $baseUrl = if ($Protocol -eq "openai") { if ($Endpoint.EndsWith("/v1")) { $Endpoint } else { "$Endpoint/v1" } } else { $Endpoint }
        $inst | Add-Member -NotePropertyName modelEndpoint -NotePropertyValue $baseUrl -Force
        $inst | Add-Member -NotePropertyName modelName -NotePropertyValue $EmbeddingModel -Force
        $inst | Add-Member -NotePropertyName modelDim -NotePropertyValue $EmbeddingDim -Force
        $inst | Add-Member -NotePropertyName modelProtocol -NotePropertyValue $Protocol -Force
        if ($VlmModel) { $inst | Add-Member -NotePropertyName vlmModel -NotePropertyValue $VlmModel -Force }
        [System.IO.File]::WriteAllText($instFile, ($inst | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($false)))
    }
} catch {
    Write-Host "[model-config][警告] 写入实例文件失败：$($_.Exception.Message)"
}
exit 0
