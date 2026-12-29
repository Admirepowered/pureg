# Windows PE 自举验证
#
# 用法：
#   pwsh release/ci-windows.ps1
#   pwsh release/ci-windows.ps1 -BinDir dist     # 用已有二进制，跳过下载
#
# 环境变量：
#   RELEASE_TAG          默认 v0.2.0
#   GITHUB_REPOSITORY    默认 Admirepowered/pureg
#
# 验证内容：
#   1. 两个二进制各自 -h 能跑（最小冒烟）
#   2. 分级冒烟：tiny / ints / arr 三级最小程序
#   3. 自举到 fixpoint：反复自举直到连续两代哈希相同（x86 + x64）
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

$tag  = if ($env:RELEASE_TAG) { $env:RELEASE_TAG } else { 'v0.2.0' }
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
# 3. 自举到 fixpoint
# --------------------------------------------------------------------
#
# Release 里的二进制可能是旧版编译器：它编出的 gen1 与「新版自己编自己」
# 的 gen2 必然不同，这不是错误。真正要验证的是「源码能达到自举不动点」，
# 所以一直自举到连续两代哈希相同为止。
Write-Host ""
Write-Host "== 自举 fixpoint ==" -ForegroundColor Cyan

$script:conv = @{}
foreach ($t in @('x86', 'x64')) {
    $exe = if ($t -eq 'x86') { $x86 } else { $x64 }

    $h0 = (Get-FileHash $exe -Algorithm SHA256).Hash
    Write-Host "  [$t] release : $h0  $((Get-Item $exe).Length)"

    $prev = $exe
    $round = 1
    $converged = $false
    while ($round -le 8) {
        $cur = Join-Path $work "gen$round-$t.exe"
        Remove-Item $cur -Force -ErrorAction SilentlyContinue

        $r = Invoke-Captured -FilePath $prev `
               -Arguments @("--target=$t", '-I', 'src', '-o', $cur, 'main.pg') `
               -Tag "gen$round-$t"
        if (-not (Test-Path $cur)) {
            Add-Failure "$t gen$round 未生成 (exit=$($r.ExitCode))"
            break
        }

        $hp = (Get-FileHash $prev -Algorithm SHA256).Hash
        $hc = (Get-FileHash $cur  -Algorithm SHA256).Hash
        Write-Host "  [$t] gen$round    : $hc  $((Get-Item $cur).Length)"

        if ($hp -eq $hc) {
            Write-Host "  第 $round 轮收敛" -ForegroundColor Green
            $converged = $true
            $script:conv[$t] = $cur
            break
        }

        $prev = $cur
        $round = $round + 1
    }

    if (-not $converged) {
        Add-Failure "$t 自举 8 轮仍未收敛"
    }
}

# 收敛出来的编译器才是「当前源码」的编译器：后面的功能检查都用它，
# 不要用下载的旧 Release 二进制（旧版本可能还不认识新语法）。
if ($script:conv.ContainsKey('x64')) { $x64 = $script:conv['x64'] }
if ($script:conv.ContainsKey('x86')) { $x86 = $script:conv['x86'] }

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
# 4.5 内联汇编 asm{}
# --------------------------------------------------------------------
Write-Host ""
Write-Host "== 内联汇编 asm{} ==" -ForegroundColor Cyan

$asmExe = Join-Path $work "asm-x64.exe"
Remove-Item $asmExe -Force -ErrorAction SilentlyContinue
$ra1 = Invoke-Captured -FilePath $x64 `
         -Arguments @('--target=x64', '-I', 'src', '-o', $asmExe, 'tests/asm_t.pg') `
         -Tag 'asm-build'
if (-not (Test-Path $asmExe)) {
    Add-Failure "asm_t 编译失败 (exit=$($ra1.ExitCode))"
} else {
    $ra2 = Invoke-Captured -FilePath $asmExe -Arguments @() -Tag 'asm-run'
    Write-Host "  exit=$($ra2.ExitCode)"
    if ($ra2.Stdout) { Write-Host "  $($ra2.Stdout.Trim())" }
    if ($ra2.ExitCode -eq 0 -and ($ra2.Stdout -match 'before') -and ($ra2.Stdout -match 'after')) {
        Write-Host "  OK" -ForegroundColor Green
    } else {
        Add-Failure "asm_t 输出不符"
    }
}

# --------------------------------------------------------------------
# 4.6 独立目录无 -I / 无 import 内置源码（x86 + x64）
# --------------------------------------------------------------------
Write-Host ""
Write-Host "== 内置源码（无 -I src / 无 import）==" -ForegroundColor Cyan

$isoDir = Join-Path $work 'iso'
New-Item -ItemType Directory -Path $isoDir -Force | Out-Null
$isoSrc = Join-Path $isoDir 'embed_t.pg'
$embedCode = @'
fn void co_add(int a){
	co.yield(a + 10)
}
fn void ch_send(int h){
	chan.send(os.arrayAt(h), 42)
}
fn void main(){
	var h = sha256.hex32(sha256.sha256_str("abc"))
	var k = bytes.unhex("000102030405060708090a0b0c0d0e0f")
	var ctx = gcm.prepare(k)
	var ct = gcm.encrypt(ctx, bytes.new_bytes(12), bytes.new_bytes(0), bytes.from_str("hi"))
	var pt = gcm.decrypt(ctx, bytes.new_bytes(12), bytes.new_bytes(0), ct)
	var c = co.create(co_add, 5)
	var cr = co.resume(c, 0)
	co.destroy(c)
	var ch = chan.make(1)
	sched.set_workers(2)
	sched.go(ch_send, os.handleOf(ch))
	var out: int[:] = [0]
	var got = chan.recv(ch, out)
	sched.wait_all()
	var fv = (1.5 + 2.5) * 2.0
	var host_ok = x509.match_pattern("*.pureg.test", "api.pureg.test")
	var pu = url.parse("https://example.com:8443/v1?k=1")
	var lfd = tcp.listen("127.0.0.1", 0)
	var lp = tcp.port(lfd)
	tcp.close(lfd)
	if h == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" && bytes.to_str(pt) == "hi" && cr == 15 && got == 1 && out[0] == 42 && fv == 8.0 && host_ok && pu.ok && pu.port == 8443 && url.encode("a b") == "a%20b" && lp > 0 {
		os.print("EMBED_OK\n")
		return
	}
	os.print("EMBED_FAIL\n")
	os.exit(1)
}
'@
Set-Content -Path $isoSrc -Value $embedCode -Encoding UTF8

Push-Location $isoDir
try {
    foreach ($t in @('x86', 'x64')) {
        $exe = if ($t -eq 'x86') { $x86 } else { $x64 }
        $emOut = Join-Path $isoDir "embed-$t.exe"
        Remove-Item $emOut -Force -ErrorAction SilentlyContinue
        $re1 = Invoke-Captured -FilePath $exe -Arguments @("--target=$t", '-o', $emOut, $isoSrc) -Tag "embed-build-$t"
        if (-not (Test-Path $emOut)) {
            Add-Failure "$t 内置源码无 import 编译失败 (exit=$($re1.ExitCode))"
            continue
        }
        $re2 = Invoke-Captured -FilePath $emOut -Arguments @() -Tag "embed-run-$t"
        $eg = if ($re2.Stdout) { $re2.Stdout.Trim() } else { '' }
        Write-Host "  [$t] exit=$($re2.ExitCode) got='$eg'"
        if ($re2.ExitCode -eq 0 -and $eg -eq 'EMBED_OK') {
            Write-Host "    OK" -ForegroundColor Green
        } else {
            Add-Failure "$t 内置源码运行结果不符 ('$eg')"
        }
    }
} finally {
    Pop-Location
}

# --------------------------------------------------------------------
# 4.7 浮点 / X.509 / 并发与网络调度（x86 + x64）
# --------------------------------------------------------------------
Write-Host ""
Write-Host "== 浮点 / X.509 / 并发与网络调度测试（x86 + x64）==" -ForegroundColor Cyan

foreach ($t in @('x86', 'x64')) {
    $exe = if ($t -eq 'x86') { $x86 } else { $x64 }
    foreach ($c in @('float_t', 'x509_t', 'co', 'thread', 'sched', 'netpoll', 'http_t', 'tcp_proxy_t')) {
        $cExe = Join-Path $work "$c-$t.exe"
        Remove-Item $cExe -Force -ErrorAction SilentlyContinue
        $rc1 = Invoke-Captured -FilePath $exe -Arguments @("--target=$t", '-o', $cExe, "tests/$c.pg") -Tag "conc-build-$c-$t"
        if (-not (Test-Path $cExe)) {
            Add-Failure "$t/$c 编译失败 (exit=$($rc1.ExitCode))"
            continue
        }
        $rc2 = Invoke-Captured -FilePath $cExe -Arguments @() -Tag "conc-run-$c-$t"
        Write-Host "  [$t/$c] exit=$($rc2.ExitCode)"
        if ($rc2.ExitCode -eq 0 -and ($rc2.Stdout -match 'fails=0')) {
            Write-Host "    OK" -ForegroundColor Green
        } else {
            Add-Failure "$t/$c 运行失败 (exit=$($rc2.ExitCode))"
        }
    }
}

# --------------------------------------------------------------------
# 4.8 动态库 DLL 构建与 LoadLibrary / FFI（x86 + x64）
# --------------------------------------------------------------------
Write-Host ""
Write-Host "== 动态库 DLL 构建与 LoadLibrary / FFI（x86 + x64）==" -ForegroundColor Cyan

foreach ($t in @('x86', 'x64')) {
    $exe = if ($t -eq 'x86') { $x86 } else { $x64 }
    $dll1 = Join-Path $work "dll_lib-$t.dll"
    $dll2 = Join-Path $work "dll_lib-$t-copy.dll"
    $dlExe = Join-Path $work "dll_t-$t.exe"
    Remove-Item $dll1, $dll2, $dlExe -Force -ErrorAction SilentlyContinue
    $rd1 = Invoke-Captured -FilePath $exe -Arguments @("--target=$t", '--dll', '-o', $dll1, 'tests/dll_lib.pg') -Tag "dll-lib-$t"
    if (-not (Test-Path $dll1)) {
        Add-Failure "$t/dll_lib.dll 编译失败 (exit=$($rd1.ExitCode))"
        continue
    }
    Copy-Item $dll1 $dll2 -Force
    $rd2 = Invoke-Captured -FilePath $exe -Arguments @("--target=$t", '-o', $dlExe, 'tests/dll_t.pg') -Tag "dll-t-$t"
    if (-not (Test-Path $dlExe)) {
        Add-Failure "$t/dll_t.exe 编译失败 (exit=$($rd2.ExitCode))"
        continue
    }
    $rd3 = Invoke-Captured -FilePath $dlExe -Arguments @($dll1, $dll2) -Tag "dll-run-$t"
    Write-Host "  [$t/dll] exit=$($rd3.ExitCode) $($rd3.Stdout.Trim())"
    if ($rd3.ExitCode -eq 0 -and ($rd3.Stdout -match 'fails=0')) {
        Write-Host "    OK" -ForegroundColor Green
    } else {
        Add-Failure "$t/dll_t 运行失败 (exit=$($rd3.ExitCode))"
    }
}

# --------------------------------------------------------------------
# 5. 网络（x64 + x86）
# --------------------------------------------------------------------
Write-Host ""
Write-Host "== 网络 http://baidu.com（x64 + x86）==" -ForegroundColor Cyan

foreach ($t in @('x64', 'x86')) {
    $exe = if ($t -eq 'x86') { $x86 } else { $x64 }
    $httpExe = Join-Path $work "http-win-$t.exe"
    Remove-Item $httpExe -Force -ErrorAction SilentlyContinue
    $rbh = Invoke-Captured -FilePath $exe `
             -Arguments @("--target=$t", '-o', $httpExe, 'tests/whttp.pg') `
             -Tag "http-build-$t"
    if (-not (Test-Path $httpExe)) {
        Add-Failure "$t HTTP 客户端编译失败 (exit=$($rbh.ExitCode))"
    } else {
        $rrh = Invoke-Captured -FilePath $httpExe -Arguments @() -Tag "http-run-$t"
        Write-Host "  [$t] exit=$($rrh.ExitCode)"
        if ($rrh.Stdout) { $rrh.Stdout.Trim() -split "`r?`n" | Select-Object -First 4 | ForEach-Object { "    $_" } }
        if ($rrh.Stdout -match 'HTTP/1.0 301') {
            Write-Host "    OK" -ForegroundColor Green
        } else {
            Add-Failure "$t HTTP 未返回预期状态行"
        }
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
