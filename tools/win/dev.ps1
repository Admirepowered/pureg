# =====================================================================
# 快速构建：用当前源码自举出一个原生后端编译器，并跑指定测试
#
# 与 tools/win/build.ps1 的区别：
#   build.ps1 走完整 C 引导链（pg0 → pg1 → pg2 → pg.exe），用于发布
#   build.ps1 依赖 gcc
#
#   本脚本用「已有的编译器」自举，不依赖 gcc，用于日常开发迭代。
#
# 用法：
#   pwsh tools/win/dev.ps1                     # 自举到 fixpoint
#   pwsh tools/win/dev.ps1 -Boot C3.exe        # 指定引导编译器
#   pwsh tools/win/dev.ps1 -Test netprim       # 跑指定测试
#   pwsh tools/win/dev.ps1 -Target linux       # 产 Linux ELF
# =====================================================================
param(
    [string]$Boot = "",
    [string[]]$Test = @(),
    [ValidateSet('x86','x64','linux')]
    [string]$Target = 'x64',
    [int]$MaxRounds = 8,
    [switch]$Clean
)
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path))
Set-Location $Root

$Work = Join-Path $Root 'build\dev'
$CCDir = Join-Path $Work 'cc'
if ($Clean -and (Test-Path $Work)) { Remove-Item -Recurse -Force $Work }
New-Item -ItemType Directory -Force -Path $CCDir | Out-Null

function Step($m) { Write-Host "`n==> $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "    OK  $m" -ForegroundColor Green }
function Fail($m) { Write-Host "    FAIL $m" -ForegroundColor Red }

# ---- 引导编译器 ----
if (-not $Boot) {
    $dl = Join-Path $Root 'build\boot'
    New-Item -ItemType Directory -Force -Path $dl | Out-Null
    $name = if ($Target -eq 'linux') { 'pureg-linux.elf' }
            elseif ($Target -eq 'x86') { 'pureg-x86.exe' }
            else { 'pureg-x64.exe' }
    $Boot = Join-Path $dl $name
    if (-not (Test-Path $Boot)) {
        $ext = if ($Target -eq 'linux') { '.elf' } else { '.exe' }
        $rel = if ($Target -eq 'linux') { 'pureg-linux.elf' }
               elseif ($Target -eq 'x86') { 'pureg-x86.exe' }
               else { 'pureg-x64.exe' }
        $url = "https://github.com/Admirepowered/pureg/releases/download/v0.1.3/$rel"
        Step "下载引导编译器 $rel"
        Invoke-WebRequest -Uri $url -OutFile $Boot -UseBasicParsing -TimeoutSec 180
    }
}
if (-not [System.IO.Path]::IsPathRooted($Boot)) { $Boot = Join-Path $Root $Boot }
$Boot = (Resolve-Path $Boot).Path
Step "引导编译器: $(Split-Path $Boot -Leaf)  $((Get-Item $Boot).Length) 字节"

# ---- 自举到 fixpoint ----
Step "自举到 fixpoint（最多 $MaxRounds 轮）"
$prev = $Boot
$round = 1
$cur = $null
while ($round -le $MaxRounds) {
    if ($Target -eq 'linux') {
        $ext = '.elf'
    } else {
        $ext = ".exe"
    }
    $out = Join-Path $CCDir "r$round$ext"
    Remove-Item $out -Force -ErrorAction SilentlyContinue

    $p = Start-Process -FilePath $prev `
           -ArgumentList @("--target=$Target", '-I', 'src', '-o', $out, 'main.pg') `
           -NoNewWindow -Wait -PassThru `
           -RedirectStandardOutput (Join-Path $Work "r$round.log") `
           -RedirectStandardError (Join-Path $Work "r$round.err")
    if ($p.ExitCode -ne 0 -or -not (Test-Path $out)) {
        Fail "第 $round 轮编译失败 (exit=$($p.ExitCode))"
        break
    }

    $hp = (Get-FileHash $prev -Algorithm SHA256).Hash
    $hc = (Get-FileHash $out -Algorithm SHA256).Hash
    $sp = (Get-Item $prev).Length
    $sc = (Get-Item $out).Length
    Write-Host ("    r{0}: {1,8} -> {1,8}  {2}" -f $round, $sp, $sc) -NoNewline
    Write-Host ("  {0} -> {1}" -f $hp.Substring(0,8), $hc.Substring(0,12))
    if ($hp -eq $hc) {
        $cur = $out
        Ok "第 $round 轮收敛: $hc"
        break
    }
    $prev = $out
    $round++
}

if (-not $cur) {
    $cur = $prev
    Fail "未收敛，取最后一轮 $prev"
}

$CC = $cur
Write-Host "`n  编译器: $CC" -ForegroundColor Green
if ($Target -ne 'linux') { $env:PATH = "E:\msys64\mingw64\bin;" + $env:PATH }

# ---- 跑测试 ----
if ($Test.Count -gt 0) {
    # 归一化：PowerShell 可能把单个值或逗号串当成一个元素
    $tests = @()
    foreach ($item in $Test) {
        foreach ($part in ($item -split ',')) {
            $part = $part.Trim()
            if ($part) { $tests += $part }
        }
    }
    Step "运行测试: $($tests -join ', ')"
    foreach ($t in $tests) {
        $src = $t
        if (-not ($src -match '\.pg$')) { $src = "tests/$t.pg" }
        if (-not (Test-Path $src)) { Fail "$src 不存在"; continue }
        $base = [System.IO.Path]::GetFileNameWithoutExtension($src)
        $exe = Join-Path $Work "t-$base.exe"
        Remove-Item $exe -Force -ErrorAction SilentlyContinue

        $bp = Start-Process -FilePath $CC `
               -ArgumentList @("--target=$Target", '-I', 'src', '-o', $exe, $src) `
               -NoNewWindow -Wait -PassThru `
               -RedirectStandardOutput (Join-Path $Work "b-$base.log") `
               -RedirectStandardError (Join-Path $Work "b-$base.err")
        if ($bp.ExitCode -ne 0 -or -not (Test-Path $exe)) {
            $e = Get-Content (Join-Path $Work "b-$base.err") -Raw -ErrorAction SilentlyContinue
            Fail "$base 编译失败 exit=$($bp.ExitCode) $e"
            continue
        }

        $rp = Start-Process -FilePath $exe -NoNewWindow -Wait -PassThru `
               -RedirectStandardOutput (Join-Path $Work "o-$base.txt") `
               -RedirectStandardError (Join-Path $Work "o-$base.err")
        $txt = Get-Content (Join-Path $Work "o-$base.txt") -ErrorAction SilentlyContinue
        $lines = ($txt | Measure-Object).Count
        Write-Host "    $base : exit=$($rp.ExitCode)  输出 $lines 行"
        if ($lines -le 12) {
            $txt | ForEach-Object { Write-Host "      $_" }
        } else {
            $txt | Select-Object -First 6 | ForEach-Object { Write-Host "      $_" }
            Write-Host "      ..."
        }
    }
}
Write-Host "`n完成。" -ForegroundColor Green
