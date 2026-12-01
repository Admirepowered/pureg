# Windows PE 自举验证
#
# 用法：
#   pwsh release/ci-windows.ps1
#   pwsh release/ci-windows.ps1 -BinDir dist     # 用已有二进制，跳过下载
#
# 环境变量：
#   RELEASE_TAG          默认 v0.1.2
#   GITHUB_REPOSITORY    默认 Admirepowered/pureg
#
# 验证内容：
#   1. 两个二进制各自 -h 能跑（最小冒烟）
#   2. 分级冒烟：tiny / ints / arr 三级最小程序
#   3. 自举 fixpoint：release == gen1 == gen2（x86 + x64）
#   4. 生成的 PE 能运行，输出 9 / 123 / 7
#   5. 生成的 HTTP 客户端能访问 http://baidu.com
#
# 说明：这里刻意不用 here-string，也不在 run: 里内联大段脚本 ——
# 之前把 @'...'@ 写进 YAML 块标量时，结尾的 '@ 顶到第 0 列会把
# 块标量截断，导致 workflow 直接语法错误。

param(
    [string]$BinDir = ''
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $repoRoot

$tag  = if ($env:RELEASE_TAG) { $env:RELEASE_TAG } else { 'v0.1.2' }
$repo = if ($env:GITHUB_REPOSITORY) { $env:GITHUB_REPOSITORY } else { 'Admirepowered/pureg' }

$work = Join-Path $env:TEMP ("pureg-ci-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work -Force | Out-Null

$script:failures = @()

function Add-Failure([string]$what) {
    $script:failures += $what
    Write-Host "::error::$what" -ForegroundColor Red
}

# --------------------------------------------------------------------
# 取二进制
# --------------------------------------------------------------------
if (-not $BinDir) {
    Write-Host "== 下载 Release $tag ==" -ForegroundColor Cyan
    $BinDir = 'dist'
    $distAbs = Join-Path $repoRoot $BinDir
    New-Item -ItemType Directory -Path $distAbs -Force | Out-Null
    gh release download $tag --repo $repo --pattern 'pureg-*.exe' --dir $distAbs
}

# BinDir 可能是绝对路径（CI 里由脚本自己算出来），
# 也可能是相对仓库根的路径（本地手动传）。
# Join-Path 遇到绝对路径会把它拼到前面，所以要显式判断。
if ([System.IO.Path]::IsPathRooted($BinDir)) {
    $distAbs = $BinDir
} else {
    $distAbs = Join-Path $repoRoot $BinDir
}

$x86 = Join-Path $distAbs 'pureg-x86.exe'
$x64 = Join-Path $distAbs 'pureg-x64.exe'
foreach ($p in @($x86, $x64)) {
    if (-not (Test-Path $p)) { throw "找不到二进制: $p" }
}

Write-Host "== 校验和 ==" -ForegroundColor Cyan
foreach ($p in @($x86, $x64)) {
    $h = (Get-FileHash $p -Algorithm SHA256).Hash
    "{0,-18} {1,8}  {2}" -f (Split-Path $p -Leaf), (Get-Item $p).Length, $h | Write-Host
}

# --------------------------------------------------------------------
# 辅助：跑一条命令并收集结果
# --------------------------------------------------------------------
function Invoke-Captured {
    param(
        [string]$FilePath,
        [string[]]$Arguments,
        [string]$Tag
    )
    $out = Join-Path $work "$Tag.out"
    $err = Join-Path $work "$Tag.err"
    $p = Start-Process -FilePath $FilePath -ArgumentList $Arguments `
           -NoNewWindow -Wait -PassThru `
           -RedirectStandardOutput $out -RedirectStandardError $err
    return [pscustomobject]@{
        ExitCode = $p.ExitCode
        Stdout   = (Get-Content $out -Raw -ErrorAction SilentlyContinue)
        Stderr   = (Get-Content $err -Raw -ErrorAction SilentlyContinue)
    }
}

# --------------------------------------------------------------------
# 1. 最小冒烟：两个二进制各跑 -h
# --------------------------------------------------------------------
Write-Host ""
Write-Host "== 最小冒烟 ==" -ForegroundColor Cyan
foreach ($t in @('x86', 'x64')) {
    $exe = if ($t -eq 'x86') { $x86 } else { $x64 }
    $r = Invoke-Captured -FilePath $exe -Arguments @('-h') -Tag "smoke-$t"
    $soLen = if ($r.Stdout) { $r.Stdout.Length } else { 0 }
    $seLen = if ($r.Stderr) { $r.Stderr.Length } else { 0 }
    Write-Host "  [$t] exit=$($r.ExitCode) stdout=${soLen}B stderr=${seLen}B"
    # main.pg 的 usage 走 os.eprint，即 stderr
    if ($soLen -eq 0 -and $seLen -eq 0) {
        Add-Failure "$t 连 -h 都没有输出"
    }
}

# --------------------------------------------------------------------
# 2. 分级冒烟：tiny / ints / arr
# --------------------------------------------------------------------
Write-Host ""
Write-Host "== 分级冒烟（定位崩溃边界）==" -ForegroundColor Cyan

# 用 here-string 构建源文件内容，但这段代码在独立 .ps1 里，
# 不受 YAML 块标量的列约束，所以安全。
$srcTiny = @'
fn void main(){ os.print("hi") }
'@

$srcInts = @'
fn void main(){
	os.printInt(1)
	os.printInt(22)
	os.printInt(333)
}
'@

$srcArr = @'
struct B { public int[:] v }
fn void main(){
	var b = B.new()
	b.v.push(7)
	os.printInt(b.v.len())
}
'@

$cases = @(
    @{ Name = 'tiny'; Src = $srcTiny },
    @{ Name = 'ints'; Src = $srcInts },
    @{ Name = 'arr';  Src = $srcArr  }
)

foreach ($c in $cases) {
    $srcPath = Join-Path $work "$($c.Name).pg"
    Set-Content -Path $srcPath -Value $c.Src -Encoding UTF8
}

foreach ($t in @('x86', 'x64')) {
    $exe = if ($t -eq 'x86') { $x86 } else { $x64 }
    foreach ($c in $cases) {
        $srcPath = Join-Path $work "$($c.Name).pg"
        $outExe  = Join-Path $work "sm-$t-$($c.Name).exe"
        Remove-Item $outExe -Force -ErrorAction SilentlyContinue

        $r = Invoke-Captured -FilePath $exe `
               -Arguments @("--target=$t", '-I', 'src', '-o', $outExe, $srcPath) `
               -Tag "sm-$t-$($c.Name)"

        $ok = Test-Path $outExe
        Write-Host "  [$t/$($c.Name)] exit=$($r.ExitCode) 产物=$(if ($ok) { '有' } else { '无' })"
        if (-not $ok) {
            Write-Host "    stdout: $($r.Stdout)"
            Write-Host "    stderr: $($r.Stderr)"
            Add-Failure "$t/$($c.Name) 未能生成产物 (exit=$($r.ExitCode))"
        }
    }
}

# --------------------------------------------------------------------
# 3. 自举 fixpoint
# --------------------------------------------------------------------
Write-Host ""
Write-Host "== 自举 fixpoint ==" -ForegroundColor Cyan

foreach ($t in @('x86', 'x64')) {
    $exe  = if ($t -eq 'x86') { $x86 } else { $x64 }
    $gen1 = Join-Path $work "gen1-$t.exe"
    $gen2 = Join-Path $work "gen2-$t.exe"
    Remove-Item $gen1, $gen2 -Force -ErrorAction SilentlyContinue

    $r1 = Invoke-Captured -FilePath $exe `
            -Arguments @("--target=$t", '-I', 'src', '-o', $gen1, 'main.pg') `
            -Tag "gen1-$t"
    Write-Host "  [$t gen1] exit=$($r1.ExitCode)"
    if ($r1.Stdout) { Write-Host "    $($r1.Stdout.Trim())" }
    if ($r1.Stderr) { Write-Host "    stderr: $($r1.Stderr.Trim())" }

    if (-not (Test-Path $gen1)) {
        Add-Failure "$t gen1 未生成 (exit=$($r1.ExitCode))"
        continue
    }

    $r2 = Invoke-Captured -FilePath $gen1 `
            -Arguments @("--target=$t", '-I', 'src', '-o', $gen2, 'main.pg') `
            -Tag "gen2-$t"
    Write-Host "  [$t gen2] exit=$($r2.ExitCode)"

    if (-not (Test-Path $gen2)) {
        Add-Failure "$t gen2 未生成 (exit=$($r2.ExitCode))"
        continue
    }

    $h0 = (Get-FileHash $exe  -Algorithm SHA256).Hash
    $h1 = (Get-FileHash $gen1 -Algorithm SHA256).Hash
    $h2 = (Get-FileHash $gen2 -Algorithm SHA256).Hash

    Write-Host "    release : $h0  $((Get-Item $exe).Length)"
    Write-Host "    gen1    : $h1  $((Get-Item $gen1).Length)"
    Write-Host "    gen2    : $h2  $((Get-Item $gen2).Length)"

    if ($h1 -ne $h2) {
        Add-Failure "$t fixpoint 失败 (gen1 != gen2)"
    } elseif ($h0 -ne $h1) {
        Add-Failure "$t release 二进制未能复现自身"
    } else {
        Write-Host "    $t fixpoint OK" -ForegroundColor Green
    }
}

# --------------------------------------------------------------------
# 4. 生成的 PE 可执行
# --------------------------------------------------------------------
Write-Host ""
Write-Host "== 生成的 PE 可执行 ==" -ForegroundColor Cyan

foreach ($t in @('x86', 'x64')) {
    $exe  = if ($t -eq 'x86') { $x86 } else { $x64 }
    $hello = Join-Path $work "hello-$t.exe"
    Remove-Item $hello -Force -ErrorAction SilentlyContinue

    $rb = Invoke-Captured -FilePath $exe `
            -Arguments @("--target=$t", '-I', 'src', '-o', $hello, 'tests/lpi.pg') `
            -Tag "hello-build-$t"
    if (-not (Test-Path $hello)) {
        Add-Failure "$t 生成 PE 失败 (exit=$($rb.ExitCode))"
        continue
    }

    $rr = Invoke-Captured -FilePath $hello -Arguments @() -Tag "hello-run-$t"
    $got = if ($rr.Stdout) {
        ($rr.Stdout -split "`r?`n" | Where-Object { $_ -ne '' }) -join ','
    } else { '' }

    Write-Host "  [$t] exit=$($rr.ExitCode) got='$got'"
    if ($got -ne '9,123,7') {
        Add-Failure "$t 生成的 PE 输出不符（期望 9,123,7，实际 '$got'）"
    } else {
        Write-Host "    OK" -ForegroundColor Green
    }
}

# --------------------------------------------------------------------
# 5. 网络
# --------------------------------------------------------------------
Write-Host ""
Write-Host "== 网络 http://baidu.com ==" -ForegroundColor Cyan

$httpExe = Join-Path $work "http-win.exe"
Remove-Item $httpExe -Force -ErrorAction SilentlyContinue
$rbh = Invoke-Captured -FilePath $x64 `
         -Arguments @('--target=x64', '-I', 'src', '-o', $httpExe, 'tests/whttp.pg') `
         -Tag 'http-build'
if (-not (Test-Path $httpExe)) {
    Add-Failure "HTTP 客户端编译失败 (exit=$($rbh.ExitCode))"
} else {
    $rrh = Invoke-Captured -FilePath $httpExe -Arguments @() -Tag 'http-run'
    Write-Host "  exit=$($rrh.ExitCode)"
    if ($rrh.Stdout) { $rrh.Stdout.Trim() -split "`r?`n" | Select-Object -First 8 | ForEach-Object { "    $_" } }
    if ($rrh.Stdout -match 'HTTP/1.0 301') {
        Write-Host "    OK" -ForegroundColor Green
    } else {
        Add-Failure "HTTP 未返回预期状态行"
    }
}

# --------------------------------------------------------------------
# 汇总
# --------------------------------------------------------------------
Write-Host ""
if ($script:failures.Count -gt 0) {
    Write-Host "失败项：" -ForegroundColor Red
    $script:failures | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
    exit 1
}

Write-Host "全部通过" -ForegroundColor Green
if (Test-Path $work) { Write-Host "临时目录: $work" }
