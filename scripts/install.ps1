<#
.SYNOPSIS
    ops-collect 一键安装器 (Windows)。

.DESCRIPTION
    用法:
      irm https://raw.githubusercontent.com/vxlib/note/main/scripts/install.ps1 | iex
      irm https://raw.githubusercontent.com/vxlib/note/main/scripts/install.ps1 | iex -Arg @{ Prefix = 'D:\ops' }

      # 本地执行（可传参数）
      .\install.ps1 -Prefix 'D:\ops' -Force

      # 卸载
      irm https://raw.githubusercontent.com/vxlib/note/main/scripts/install.ps1 | iex -Arg @{ Uninstall = $true }

    环境变量:
      OPS_COLLECT_REPO    仓库地址（默认 vxlib/note）
      OPS_COLLECT_BRANCH  分支或 tag（默认 main）
      OPS_COLLECT_PREFIX  安装前缀（管道执行时无法传参，用此变量）
      OPS_COLLECT_VERSION 安装版本
      OPS_COLLECT_UNINSTALL 设为 1 则执行卸载
      OPS_COLLECT_FORCE    设为 1 则覆盖已有安装

    安装内容:
      <prefix>\ops-collect.ps1     采集脚本
      <prefix>\version.txt          当前版本号
#>
[CmdletBinding()]
param(
    # 安装前缀（默认: 有管理员权限用 ProgramData，否则用 LocalAppData）
    [string]$Prefix = "",

    # 安装指定版本
    [string]$Version = "",

    # 卸载
    [switch]$Uninstall,

    # 覆盖已存在的安装
    [switch]$Force,

    # 从本地文件安装（跳过下载）
    [string]$FromFile = ""
)

$ErrorActionPreference = 'Stop'

# `irm | iex` 管道执行时 param() 块收不到参数，必须支持环境变量传参。
# 优先级：显式参数 > 环境变量 > 默认值
$Repo   = if ($env:OPS_COLLECT_REPO)   { $env:OPS_COLLECT_REPO }   else { 'vxlib/note' }
$Branch = if ($env:OPS_COLLECT_BRANCH) { $env:OPS_COLLECT_BRANCH } else { 'main' }
$RawBase = "https://raw.githubusercontent.com/$Repo/$Branch/scripts"

if (-not $Version)   { $Version   = if ($env:OPS_COLLECT_VERSION)   { $env:OPS_COLLECT_VERSION }   else { '1.0.0' } }
if (-not $Prefix)    { $Prefix    = if ($env:OPS_COLLECT_PREFIX)    { $env:OPS_COLLECT_PREFIX }    else { '' } }
if ($env:OPS_COLLECT_UNINSTALL -eq '1') { $Uninstall = $true }
if ($env:OPS_COLLECT_FORCE    -eq '1') { $Force    = $true }

function Write-Log { param($m) Write-Host "[install] $m" }
function Die       { param($m) Write-Host "[install] 错误: $m" -ForegroundColor Red; exit 1 }

# ---------------------------------------------------- 定位默认前缀
if (-not $Prefix) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($isAdmin) {
        $Prefix = Join-Path $env:ProgramData 'ops-collect'
    } else {
        $Prefix = Join-Path $env:LOCALAPPDATA 'ops-collect'
        Write-Log "非管理员运行，安装到用户目录 $Prefix（如需系统目录请以管理员身份重跑）"
    }
}

$TargetScript = Join-Path $Prefix 'ops-collect.ps1'
$VersionFile  = Join-Path $Prefix 'version.txt'

# ---------------------------------------------------- 卸载
if ($Uninstall) {
    Write-Log "卸载 ops-collect ($Prefix)"
    Remove-Item -LiteralPath $TargetScript -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $VersionFile -Force -ErrorAction SilentlyContinue
    Write-Log "已卸载"
    exit 0
}

# ---------------------------------------------------- 安装
if ((Test-Path $TargetScript) -and (-not $Force)) {
    Write-Log "检测到已安装: $TargetScript"
    Write-Log "如需覆盖请加 -Force，或先执行 -Uninstall"
    exit 0
}

if (-not (Test-Path $Prefix)) {
    New-Item -ItemType Directory -Path $Prefix -Force | Out-Null
}

if ($FromFile) {
    if (-not (Test-Path $FromFile)) { Die "本地文件不存在: $FromFile" }
    $src = $FromFile
    Write-Log "使用本地文件: $src"
} else {
    $url = "$RawBase/collect-windows.ps1"
    Write-Log "下载: $url"
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ops-collect-" + [Guid]::NewGuid().ToString('N').Substring(0,8) + '.ps1')
    try {
        # 绕过执行策略限制仅下载；实际执行由用户显式触发
        $wc = New-Object Net.WebClient
        $wc.Headers.Add('User-Agent', 'ops-collect-installer')
        $wc.DownloadFile($url, $tmp)
    } catch {
        Die "下载失败: $url`n$($_.Exception.Message)`n请检查网络，或使用 -FromFile 指定本地脚本路径"
    }
    if (-not (Test-Path $tmp) -or (Get-Item $tmp).Length -eq 0) { Die "下载内容为空" }
    $src = $tmp
    Write-Log "下载完成"
}

Copy-Item -LiteralPath $src -Destination $TargetScript -Force

# 确保脚本以 UTF-8 BOM 保存（Windows PowerShell 5.1 解析中文必需）
$content = Get-Content -LiteralPath $TargetScript -Raw -Encoding UTF8
$utf8Bom = New-Object System.Text.UTF8Encoding($true)
[IO.File]::WriteAllText($TargetScript, $content, $utf8Bom)

Set-Content -LiteralPath $VersionFile -Value $Version -Encoding ASCII -NoNewline

Write-Log "安装完成"
Write-Log "  版本   : $Version"
Write-Log "  脚本   : $TargetScript"
Write-Log "  来源   : $(if ($FromFile) { $FromFile } else { "$RawBase/collect-windows.ps1" })"
Write-Host ""
Write-Host "用法:"
Write-Host ('  powershell -ExecutionPolicy Bypass -File "{0}" -OutputPath "C:\ops-collect" -Label CHG-2026-1101' -f $TargetScript)
Write-Host ('  powershell -ExecutionPolicy Bypass -File "{0}" -IncludeSecrets   # 含 BitLocker 恢复密钥等敏感项（谨慎使用）' -f $TargetScript)
Write-Host ('  powershell -ExecutionPolicy Bypass -File "{0}" -List              # 查看采集项清单' -f $TargetScript)
Write-Host ""
Write-Host "接入 Semaphore：见 docs/semaphore.md"
