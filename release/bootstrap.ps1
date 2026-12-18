# 自举构建脚本（Windows）
#
# 用 release/ 里的二进制从源码重建编译器，并验证 fixpoint。
# 不再依赖 C 引导链。
#
# 用法：
#   pwsh release/bootstrap.ps1
#   pwsh release/bootstrap.ps1 -Boot path\to\pureg-x64.exe

param(
    [string]$Boot = ''
)

$ErrorActionPreference = 'Stop'
Set-Location (Split-Path -Parent $PSScriptRoot)

$out = "build"
New-Item -ItemType Directory -Path $out -Force | Out-Null

function Test-Fixpoint($name, $compiler, $target, $entry) {
    Write-Host "=== ${name} ===" -ForegroundColor Cyan
    $prev = $compiler
    $round = 1
    $converged = $false
    while ($round -le 8) {
        $cur = "$out/$name-gen$round.exe"
        Remove-Item $cur -Force -ErrorAction SilentlyContinue
        & $prev "--target=$target" -I src -o $cur $entry
        if (-not (Test-Path $cur)) { throw "${name}: gen$round build failed" }

        $hp = (Get-FileHash $prev -Algorithm SHA256).Hash
        $hc = (Get-FileHash $cur  -Algorithm SHA256).Hash
        $sp = (Get-Item $prev).Length
        $sc = (Get-Item $cur).Length
        Write-Host "  round $round : $sp -> $sc  $($hp.Substring(0,16)) -> $($hc.Substring(0,16))"

        if ($hp -eq $hc) {
            $converged = $true
            Write-Host "  fixpoint OK  ($sc bytes, SHA256 $($hc.Substring(0,16)))" -ForegroundColor Green
            break
        }
        $prev = $cur
        $round = $round + 1
    }
    if (-not $converged) {
        Write-Host "  fixpoint FAILED" -ForegroundColor Red
        return $false
    }
    return $true
}

$boot64 = if ($Boot) { $Boot } else { 'release/pureg-x64.exe' }
$boot32 = if ($Boot) { $Boot } else { 'release/pureg-x86.exe' }
if (-not (Test-Path $boot64)) { throw "找不到引导编译器: $boot64（可用 -Boot 指定）" }

$ok = $true
$ok = (Test-Fixpoint "x64" $boot64 "x64" "main.pg") -and $ok
if (Test-Path $boot32) {
    $ok = (Test-Fixpoint "x86" $boot32 "x86" "main.pg") -and $ok
} else {
    $ok = (Test-Fixpoint "x86" $boot64 "x86" "main.pg") -and $ok
}

if ($ok) {
    Write-Host ""
    Write-Host "Windows x86 / x64 自举 fixpoint 全部通过" -ForegroundColor Green
} else {
    Write-Host ""
    Write-Host "存在失败的平台" -ForegroundColor Red
    exit 1
}
