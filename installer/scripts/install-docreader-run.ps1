#Requires -Version 5.1
<#
.SYNOPSIS
    安装器调用 docreader 安装脚本的薄包装：永远返回 0，避免 docreader 失败中断主安装。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InstallDir,
    [Parameter(Mandatory = $true)][string]$DataDir,
    [ValidateSet('all', 'import')][string]$Stage = 'all'
)

$ErrorActionPreference = 'Continue'
$script = Join-Path $InstallDir 'scripts\install-docreader.ps1'
$statusFile = Join-Path $DataDir 'docreader-status.txt'
if (-not (Test-Path $script)) { exit 0 }

Remove-Item $statusFile -Force -ErrorAction SilentlyContinue
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script -InstallDir $InstallDir -DataDir $DataDir -Stage $Stage
$code = $LASTEXITCODE
$status = ''
if (Test-Path $statusFile) { $status = (Get-Content $statusFile -Raw -ErrorAction SilentlyContinue).Trim() }

function Show([string]$text) {
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.MessageBox]::Show($text, 'WeKnora Lite',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
    } catch { }
}

if ($code -eq 2 -or $status -eq 'no-vt') {
    Show("文档解析组件（docreader）需要 CPU 虚拟化，但这台电脑没有开启。" + "`r`n`r`n" +
        "请在 BIOS / UEFI 中开启 VT-x（Intel）或 AMD-V，保存重启后重新运行安装包，" + "`r`n" +
        "或手动执行：" + "`r`n$script -InstallDir `"$InstallDir`" -DataDir `"$DataDir`" -Stage import" + "`r`n`r`n" +
        "WeKnora 本体已安装好，可以正常建库和检索；只是 PDF / Office 解析暂不可用。")
    exit 0
}

if ($code -eq 3010) {
    Show("文档解析组件（docreader）已准备好，但需要重启 Windows 才能完成。" + "`r`n`r`n" +
        "重启并登录后会自动继续；若没有自动继续，可稍后手动运行：" + "`r`n" +
        "$script -InstallDir `"$InstallDir`" -DataDir `"$DataDir`" -Stage import")
    exit 0
}

if ($code -ne 0) {
    Show("文档解析组件（docreader）安装未完成（退出码 $code）。" + "`r`n`r`n" +
        "日志：$DataDir\logs\docreader-install.log" + "`r`n`r`n" +
        "WeKnora 本体不受影响，但 PDF / Office 解析暂不可用。")
}
exit 0
