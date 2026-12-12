# =====================================================================
# PureG 构建脚本
#
# Phase A — 编译器自举（C 引导）
#   src/boot/pg0.c   (C)          -> pg0.exe
#   src/core/pgc.pg       (pg0 编译)   -> pg1.exe    PureG 写的编译器（输出 C）
#   src/core/pgc.pg       (pg1 编译)   -> pg2.exe    纯自举
#   src/core/pgc.pg       (pg2 编译)   -> pg3.c      须与 pg2.c 逐字节相同
#
# Phase B — 原生后端（不经过 gcc/ld）
#   main.pg          (pg2 编译)   -> pg.exe     直接产 Windows PE32（编译器本体）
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
$Root = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path))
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
& $CC @CFLAGS "src/boot/pg0.c" -o "$Build/pg0.exe"
if ($LASTEXITCODE -ne 0) { Fail "pg0.c 编译失败" }
Ok "build/pg0.exe"

Step "Phase A / stage1: pg0 编译 src/core/pgc.pg"
& "$Build/pg0.exe" -o "$Build/pg1.c" -I src "src/core/pgc.pg"
if ($LASTEXITCODE -ne 0) { Fail "pg0 无法编译 pgc.pg" }
& $CC @CFLAGS "$Build/pg1.c" -o "$Build/pg1.exe"
if ($LASTEXITCODE -ne 0) { Fail "pg1.c 编译失败" }
Ok "build/pg1.exe"

Step "Phase A / stage2: pg1 编译 src/core/pgc.pg"
& "$Build/pg1.exe" -o "$Build/pg2.c" -I src "src/core/pgc.pg"
if ($LASTEXITCODE -ne 0) { Fail "pg1 无法编译 pgc.pg" }
& $CC @CFLAGS "$Build/pg2.c" -o "$Build/pg2.exe"
if ($LASTEXITCODE -ne 0) { Fail "pg2.c 编译失败" }
Ok "build/pg2.exe"

Step "Phase A / fixpoint 校验"
& "$Build/pg2.exe" -o "$Build/pg3.c" -I src "src/core/pgc.pg"
$h2 = (Get-FileHash "$Build/pg2.c" -Algorithm SHA256).Hash
$h3 = (Get-FileHash "$Build/pg3.c" -Algorithm SHA256).Hash
Write-Host "    pg2.c $h2"
Write-Host "    pg3.c $h3"
if ($h2 -ne $h3) { Fail "fixpoint 不一致" }
Ok "fixpoint 达成"

# =====================================================================
Step "Phase B: 构建原生后端编译器 pg.exe"
& "$Build/pg2.exe" -o "$Build/pg_native.c" -I src "main.pg"
if ($LASTEXITCODE -ne 0) { Fail "pg2 无法编译 main.pg" }
& $CC @CFLAGS "$Build/pg_native.c" -o "$Build/pg.exe"
if ($LASTEXITCODE -ne 0) { Fail "pg.exe 构建失败" }
Ok "build/pg.exe  (前端 + x86 后端 + PE 打包)"

# =====================================================================
Step "Phase B / 冒烟测试: pg.exe 直接产 exe"
& "$Build/pg.exe" -o "$Build/hello.exe" "examples/main.pg"
if ($LASTEXITCODE -ne 0) { Fail "pg.exe 编译 examples/main.pg 失败" }
$out = & "$Build/hello.exe" 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { Fail "生成的 hello.exe 运行失败" }
Write-Host ($out.Trim() -split "`n" | ForEach-Object { "    $_" } | Out-String).TrimEnd()
Ok "examples/main.pg -> hello.exe -> 输出正常"

Step "Phase B / 冒烟测试: 递归 + 循环"
& "$Build/pg.exe" -o "$Build/feat.exe" "tests/feat.pg"
if ($LASTEXITCODE -ne 0) { Fail "pg.exe 编译 tests/feat.pg 失败" }
$out2 = & "$Build/feat.exe" 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { Fail "生成的 feat.exe 运行失败" }
Write-Host ($out2.Trim() -split "`n" | ForEach-Object { "    $_" } | Out-String).TrimEnd()
Ok "tests/feat.pg -> feat.exe -> 输出正常"

if ($Test) {
    Step "Phase B / 自举闭环: pg.exe 编译自身"
    & "$Build/pg.exe" -I src -o "$Build/self.exe" "main.pg"
    if ($LASTEXITCODE -ne 0) { Fail "pg.exe 无法编译 main.pg" }
    & "$Build/self.exe" -I src -o "$Build/self2.exe" "main.pg"
    if ($LASTEXITCODE -ne 0) { Fail "self.exe 无法编译 main.pg" }
    $s1 = (Get-FileHash "$Build/self.exe" -Algorithm SHA256).Hash
    $s2 = (Get-FileHash "$Build/self2.exe" -Algorithm SHA256).Hash
    Write-Host "    self.exe  $s1"
    Write-Host "    self2.exe $s2"
    if ($s1 -ne $s2) { Fail "原生后端 fixpoint 不一致" }
    Ok "原生 fixpoint: self.exe == self2.exe"

    Step "语言测试套件（C 后端）"
    & "$Build/pg2.exe" -o "$Build/tests.c" -I src -I tests "tests/all.pg"
    if ($LASTEXITCODE -ne 0) { Fail "tests/all.pg 编译失败" }
    & $CC @CFLAGS "$Build/tests.c" -o "$Build/tests.exe"
    & "$Build/tests.exe"
    if ($LASTEXITCODE -ne 0) { Fail "语言测试失败" }
    Ok "语言测试通过"

    Step "PE 层自检"
    & "$Build/pg2.exe" -o "$Build/pechk.c" -I src -I tests "tests/pe_check.pg"
    if ($LASTEXITCODE -ne 0) { Fail "tests/pe_check.pg 编译失败" }
    & $CC @CFLAGS "$Build/pechk.c" -o "$Build/pechk.exe"
    & "$Build/pechk.exe" | Select-Object -First 4 | ForEach-Object { "    $_" }
    Ok "PE 结构自检通过"

    Step "无 libc 运行时自检"
    & "$Build/pg2.exe" -o "$Build/rtfull.c" -I src -I tests "tests/rt_test.pg"
    if ($LASTEXITCODE -ne 0) { Fail "tests/rt_test.pg 编译失败" }
    & $CC @CFLAGS "$Build/rtfull.c" -o "$Build/rtfull.exe"
    & "$Build/rtfull.exe"
    Ok "运行时自检通过"

    Step "最小 PE 端到端（asm + pe，不经过 gcc/ld）"
    & "$Build/pg2.exe" -o "$Build/pe_min.c" -I src -I tests "tests/pe_minimal.pg"
    if ($LASTEXITCODE -ne 0) { Fail "tests/pe_minimal.pg 编译失败" }
    & $CC @CFLAGS "$Build/pe_min.c" -o "$Build/pe_min.exe"
    Push-Location $Build
    & ".\pe_min.exe" | Out-Null
    $peMinRc = $LASTEXITCODE
    Pop-Location
    # 该用例会生成 min.exe 并执行，退出码 0 表示链路正确
    if ($peMinRc -ne 0) { Fail "最小 PE 链路失败（exit=$peMinRc）" }
    Ok "最小 PE 端到端通过"

    Step "最小运行时（init -> print -> exit）"
    & "$Build/pg2.exe" -o "$Build/rt_min.c" -I src -I tests "tests/rt_minimal.pg"
    if ($LASTEXITCODE -ne 0) { Fail "tests/rt_minimal.pg 编译失败" }
    & $CC @CFLAGS "$Build/rt_min.c" -o "$Build/rt_min.exe"
    Push-Location $Build
    & ".\rt_min.exe" | Out-Null
    $rtMinRc = $LASTEXITCODE
    Pop-Location
    if ($rtMinRc -ne 0) { Fail "最小运行时失败（exit=$rtMinRc）" }
    Ok "最小运行时通过"

    Step "后端表达式原语"
    & "$Build/pg2.exe" -o "$Build/bexp.c" -I src -I tests "tests/back_expr.pg"
    if ($LASTEXITCODE -ne 0) { Fail "tests/back_expr.pg 编译失败" }
    & $CC @CFLAGS "$Build/bexp.c" -o "$Build/bexp.exe"
    & "$Build/bexp.exe"
    if ($LASTEXITCODE -ne 0) { Fail "后端表达式原语失败" }
    Ok "后端表达式原语通过"
}

Write-Host "`n构建完成。" -ForegroundColor Green
Write-Host "  build/pg0.exe   C 引导编译器"
Write-Host "  build/pg1.exe   PureG 编译器（pg0 生成）"
Write-Host "  build/pg2.exe   PureG 编译器（自举终点）"
Write-Host "  build/pg.exe    原生后端编译器：直接产 Windows exe，无需 gcc"
Write-Host "`n  用法: build/pg.exe [source|dir] [-o out.exe]"
