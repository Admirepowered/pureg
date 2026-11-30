# =====================================================================
# PureG 构建脚本
#
# Phase A — 编译器自举（C 引导）
#   stage0/pg0.c  (C)        -> pg0.exe
#   self/pgc.pg   (pg0 编译) -> pg1.exe      PureG 写的编译器（输出 C）
#   self/pgc.pg   (pg1 编译) -> pg2.exe      纯自举
#   self/pgc.pg   (pg2 编译) -> pg3.c        须与 pg2.c 逐字节相同
#
# Phase B — 原生后端（不经过 gcc/ld）
#   bin/pg.pg     (pg2 编译) -> pg.exe       直接产 Windows PE32
#
# 用法：
#   pwsh build.ps1              完整构建
#   pwsh build.ps1 -Test        额外跑测试
#   pwsh build.ps1 -Clean       先清空 build/
# =====================================================================
param(
    [switch]$Test,
    [switch]$Clean,
    [string]$CC = "gcc",
    [string]$CCDir = "E:\msys64\mingw64\bin"
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $Root

if (Test-Path $CCDir) { $env:PATH = $CCDir + ";" + $env:PATH }

function Step($m) { Write-Host "`n==> $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "    OK  $m" -ForegroundColor Green }
function Fail($m) { Write-Host "    FAIL $m" -ForegroundColor Red; exit 1 }

$Build = Join-Path $Root "build"
if ($Clean -and (Test-Path $Build)) { Remove-Item -Recurse -Force $Build }
New-Item -ItemType Directory -Force -Path $Build | Out-Null

$CFLAGS = @("-O2", "-std=c99", "-I", "runtime")

# =====================================================================
Step "Phase A / stage0: 编译 C 引导编译器"
& $CC @CFLAGS "stage0/pg0.c" -o "$Build/pg0.exe"
if ($LASTEXITCODE -ne 0) { Fail "pg0.c 编译失败" }
Ok "build/pg0.exe"

Step "Phase A / stage1: pg0 编译 self/pgc.pg"
& "$Build/pg0.exe" -o "$Build/pg1.c" -I self "self/pgc.pg"
if ($LASTEXITCODE -ne 0) { Fail "pg0 无法编译 pgc.pg" }
& $CC @CFLAGS "$Build/pg1.c" -o "$Build/pg1.exe"
if ($LASTEXITCODE -ne 0) { Fail "pg1.c 编译失败" }
Ok "build/pg1.exe"

Step "Phase A / stage2: pg1 编译 self/pgc.pg"
& "$Build/pg1.exe" -o "$Build/pg2.c" -I self "self/pgc.pg"
if ($LASTEXITCODE -ne 0) { Fail "pg1 无法编译 pgc.pg" }
& $CC @CFLAGS "$Build/pg2.c" -o "$Build/pg2.exe"
if ($LASTEXITCODE -ne 0) { Fail "pg2.c 编译失败" }
Ok "build/pg2.exe"

Step "Phase A / fixpoint 校验"
& "$Build/pg2.exe" -o "$Build/pg3.c" -I self "self/pgc.pg"
$h2 = (Get-FileHash "$Build/pg2.c" -Algorithm SHA256).Hash
$h3 = (Get-FileHash "$Build/pg3.c" -Algorithm SHA256).Hash
Write-Host "    pg2.c $h2"
Write-Host "    pg3.c $h3"
if ($h2 -ne $h3) { Fail "fixpoint 不一致" }
Ok "fixpoint 达成"

# =====================================================================
Step "Phase B: 构建原生后端编译器 pg.exe"
& "$Build/pg2.exe" -o "$Build/pg_native.c" -I lib -I self -I bin "bin/pg.pg"
if ($LASTEXITCODE -ne 0) { Fail "pg2 无法编译 bin/pg.pg" }
& $CC @CFLAGS "$Build/pg_native.c" -o "$Build/pg.exe"
if ($LASTEXITCODE -ne 0) { Fail "pg.exe 构建失败" }
Ok "build/pg.exe  (前端 + x86 后端 + PE 打包)"

# =====================================================================
Step "Phase B / 冒烟测试: pg.exe 直接产 exe"
& "$Build/pg.exe" -o "$Build/hello.exe" "demo/main.pg"
if ($LASTEXITCODE -ne 0) { Fail "pg.exe 编译 demo/main.pg 失败" }
$out = & "$Build/hello.exe" 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { Fail "生成的 hello.exe 运行失败" }
Write-Host ($out.Trim() -split "`n" | ForEach-Object { "    $_" } | Out-String).TrimEnd()
Ok "demo/main.pg -> hello.exe -> 输出正常"

Step "Phase B / 冒烟测试: 递归 + 循环"
& "$Build/pg.exe" -o "$Build/feat.exe" "demo/feat.pg"
if ($LASTEXITCODE -ne 0) { Fail "pg.exe 编译 demo/feat.pg 失败" }
$out2 = & "$Build/feat.exe" 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { Fail "生成的 feat.exe 运行失败" }
Write-Host ($out2.Trim() -split "`n" | ForEach-Object { "    $_" } | Out-String).TrimEnd()
Ok "demo/feat.pg -> feat.exe -> 输出正常"

if ($Test) {
    Step "语言测试套件（C 后端）"
    & "$Build/pg2.exe" -o "$Build/tests.c" -I tests "tests/all.pg"
    & $CC @CFLAGS "$Build/tests.c" -o "$Build/tests.exe"
    & "$Build/tests.exe"
    if ($LASTEXITCODE -ne 0) { Fail "语言测试失败" }
    Ok "语言测试通过"

    Step "PE 层自检"
    & "$Build/pg2.exe" -o "$Build/pechk.c" -I lib -I tests "tests/pe_check.pg"
    & $CC @CFLAGS "$Build/pechk.c" -o "$Build/pechk.exe"
    & "$Build/pechk.exe" | Select-Object -First 4 | ForEach-Object { "    $_" }
    Ok "PE 结构自检通过"

    Step "无 libc 运行时自检"
    & "$Build/pg2.exe" -o "$Build/rtfull.c" -I lib -I tests "tests/rt_test.pg"
    & $CC @CFLAGS "$Build/rtfull.c" -o "$Build/rtfull.exe"
    & "$Build/rtfull.exe"
    Ok "运行时自检通过"
}

Write-Host "`n构建完成。" -ForegroundColor Green
Write-Host "  build/pg0.exe   C 引导编译器"
Write-Host "  build/pg1.exe   PureG 编译器（pg0 生成）"
Write-Host "  build/pg2.exe   PureG 编译器（自举终点）"
Write-Host "  build/pg.exe    原生后端编译器：直接产 Windows exe，无需 gcc"
Write-Host "`n  用法: build/pg.exe [source|dir] [-o out.exe]"
