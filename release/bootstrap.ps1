# 自举构建脚本（Windows）
#
# 用 release 里的二进制从源码重建编译器，并验证 fixpoint。
# 不依赖 gcc —— 除了最初的 C bootstrap，后续全部走自举。
#
# 用法：
#   pwsh release/bootstrap.ps1

$ErrorActionPreference = 'Stop'
Set-Location (Split-Path -Parent $PSScriptRoot)

$out = "build"
New-Item -ItemType Directory -Path $out -Force | Out-Null

function Test-Fixpoint($name, $compiler, $target, $entry) {
    Write-Host "=== ${name} ===" -ForegroundColor Cyan
    $g1 = "$out/$name-gen1.exe"
    $g2 = "$out/$name-gen2.exe"
    Remove-Item $g1, $g2 -Force -ErrorAction SilentlyContinue

    & $compiler "--target=$target" -I src -o $g1 $entry
    if (-not (Test-Path $g1)) { throw "${name}: gen1 build failed" }
    & $g1 "--target=$target" -I src -o $g2 $entry
    if (-not (Test-Path $g2)) { throw "${name}: gen2 build failed" }

    $h1 = (Get-FileHash $g1 -Algorithm SHA256).Hash
    $h2 = (Get-FileHash $g2 -Algorithm SHA256).Hash
    $s1 = (Get-Item $g1).Length

    if ($h1 -eq $h2) {
        Write-Host "  fixpoint OK  ($s1 bytes, SHA256 $($h1.Substring(0,16)))" -ForegroundColor Green
        return $true
    } else {
        Write-Host "  fixpoint FAILED" -ForegroundColor Red
        Write-Host "    gen1 $($h1.Substring(0,16)) $s1"
        Write-Host "    gen2 $($h2.Substring(0,16)) $((Get-Item $g2).Length)"
        return $false
    }
}

$ok = $true
$ok = (Test-Fixpoint "x86" "release/pureg-x86.exe" "x86" "main.pg") -and $ok
$ok = (Test-Fixpoint "x64" "release/pureg-x64.exe" "x64" "main.pg") -and $ok

if ($ok) {
    Write-Host ""
    Write-Host "Windows x86 / x64 自举 fixpoint 全部通过" -ForegroundColor Green
} else {
    Write-Host ""
    Write-Host "存在失败的平台" -ForegroundColor Red
    exit 1
}
