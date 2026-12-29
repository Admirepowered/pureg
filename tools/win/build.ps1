# =====================================================================
# PureG 构建脚本（Windows）—— 纯自举，不再经过 C 引导链
#
# 引导编译器来源（按顺序）：
#   1. -Boot <路径> 指定
#   2. 仓库里已有的 build/pg-x64.exe
#   3. 从 GitHub Release 下载（-ReleaseTag，默认 v0.2.0）
# 之后反复自举直到连续两代哈希相同（fixpoint），产物：
#   build/pg-x64.exe  build/pg-x86.exe  build/pg.exe（= x64 副本）
#
# 用法：
#   pwsh build.ps1               自举
#   pwsh build.ps1 -Test         自举 + 回归测试
#   pwsh build.ps1 -Clean        先清空 build/
#   pwsh build.ps1 -Boot PATH    用指定编译器作引导
# =====================================================================
param(
    [string]$Boot = '',
    [switch]$Test,
    [switch]$Clean,
    [string]$ReleaseTag = ''
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path))
Set-Location $Root

$Build = Join-Path $Root 'build'
if ($Clean -and (Test-Path $Build)) { Remove-Item -Recurse -Force $Build }
New-Item -ItemType Directory -Path $Build -Force | Out-Null

$tag  = if ($ReleaseTag) { $ReleaseTag } elseif ($env:RELEASE_TAG) { $env:RELEASE_TAG } else { 'v0.2.0' }
$repo = if ($env:GITHUB_REPOSITORY) { $env:GITHUB_REPOSITORY } else { 'Admirepowered/pureg' }

# ---------------------------------------------------------------------
# 0. 内置当前源码（main.pg + src/** -> src/core/embed.pg）
# ---------------------------------------------------------------------
Write-Host "== 内置编译器与标准库源码 (src/core/embed.pg) =="
& (Join-Path $Root 'tools\win\gen-embed.ps1')
if ($LASTEXITCODE -ne 0) { throw "生成 src/core/embed.pg 失败" }

# ---------------------------------------------------------------------
# 1. 引导编译器
# ---------------------------------------------------------------------
if (-not $Boot) {
    $cand = Join-Path $Build 'pg-x64.exe'
    if (Test-Path $cand) { $Boot = $cand }
}
if (-not $Boot) {
    Write-Host "== 下载引导编译器 $tag =="
    $dir = Join-Path $Build 'boot'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $dst = Join-Path $dir 'pureg-x64.exe'
    if (Get-Command gh -ErrorAction SilentlyContinue) {
        gh release download $tag --repo $repo --pattern 'pureg-x64.exe' --dir $dir --clobber
    } else {
        Invoke-WebRequest -Uri "https://github.com/$repo/releases/download/$tag/pureg-x64.exe" -OutFile $dst -UseBasicParsing
    }
    $Boot = $dst
}
if (-not (Test-Path $Boot)) { throw "找不到引导编译器: $Boot" }
$BootAbs = (Resolve-Path $Boot).Path
Write-Host "== 引导编译器: $BootAbs ($((Get-Item $BootAbs).Length) 字节) =="
Write-Host "   $((Get-FileHash $BootAbs -Algorithm SHA256).Hash)"

function Compile-One([string]$exe, [string]$target, [string]$out) {
    $p = Start-Process -FilePath $exe -ArgumentList @("--target=$target", '-I', 'src', '-o', $out, 'main.pg') `
        -NoNewWindow -Wait -PassThru
    if ($p.ExitCode -ne 0) { throw "编译器退出码 $($p.ExitCode): $out" }
    if (-not (Test-Path $out)) { throw "没有产物: $out" }
}

# ---------------------------------------------------------------------
# 2. 自举到 fixpoint
# ---------------------------------------------------------------------
Write-Host ""
Write-Host "== 自举到 fixpoint =="
foreach ($t in @('x64', 'x86')) {
    $prev = $BootAbs
    $round = 1
    $converged = $false
    while ($round -le 8) {
        $cur = Join-Path $Build "self-$t-$round.exe"
        Compile-One $prev $t $cur
        $hp = (Get-FileHash $prev -Algorithm SHA256).Hash
        $hc = (Get-FileHash $cur -Algorithm SHA256).Hash
        $sp = (Get-Item $prev).Length
        $sc = (Get-Item $cur).Length
        Write-Host "  $t round $round : $sp -> $sc  $($hp.Substring(0,16)) -> $($hc.Substring(0,16))"
        if ($hp -eq $hc) {
            Copy-Item -Force $cur (Join-Path $Build "pg-$t.exe")
            $converged = $true
            Write-Host "  第 $round 轮收敛"
            break
        }
        $prev = $cur
        $round = $round + 1
    }
    if (-not $converged) { throw "$t 自举 8 轮仍未收敛" }
}
Copy-Item -Force (Join-Path $Build 'pg-x64.exe') (Join-Path $Build 'pg.exe')

# ---------------------------------------------------------------------
# 3. 回归测试（可选）
# ---------------------------------------------------------------------
if ($Test) {
    Write-Host ""
    Write-Host "== 回归测试（x64 + x86，不传 -I src）=="
    New-Item -ItemType Directory -Path (Join-Path $Build 'rt') -Force | Out-Null
    foreach ($arch in @('x64', 'x86')) {
        $cc = Join-Path $Build "pg-$arch.exe"
        foreach ($t in @('lpi', 'asm_t', 'i64', 'float_t', 'net_hash', 'net_aes', 'sb', 'x25519_t', 'hkdf_t', 'p256_t', 'p256e', 'x509_t', 'co', 'thread', 'sched', 'netpoll', 'http_t', 'tcp_proxy_t')) {
            if ($arch -eq 'x86' -and $t -eq 'i64') { continue }
            $out = Join-Path $Build "rt\$t-$arch.exe"
            Remove-Item $out -Force -ErrorAction SilentlyContinue
            & $cc "--target=$arch" -o $out "tests/$t.pg" | Out-Null
            if (-not (Test-Path $out)) { throw "$arch/$t 编译失败" }
            $p = Start-Process -FilePath $out -NoNewWindow -Wait -PassThru -RedirectStandardOutput (Join-Path $Build "rt\$t-$arch.txt")
            if ($p.ExitCode -ne 0) { throw "$arch/$t 运行失败 exit=$($p.ExitCode)" }
            Write-Host "  OK   $arch/$t"
        }
        # 动态库（DLL）构建 + 双副本重定位 + LoadLibrary / kernel32 FFI
        $dll1 = Join-Path $Build "rt\dll_lib-$arch.dll"
        $dll2 = Join-Path $Build "rt\dll_lib-$arch-copy.dll"
        $dlExe = Join-Path $Build "rt\dll_t-$arch.exe"
        Remove-Item $dll1, $dll2, $dlExe -Force -ErrorAction SilentlyContinue
        & $cc "--target=$arch" --dll -o $dll1 "tests/dll_lib.pg" | Out-Null
        if (-not (Test-Path $dll1)) { throw "$arch/dll_lib.dll 编译失败" }
        Copy-Item $dll1 $dll2 -Force
        & $cc "--target=$arch" -o $dlExe "tests/dll_t.pg" | Out-Null
        if (-not (Test-Path $dlExe)) { throw "$arch/dll_t.exe 编译失败" }
        $dp = Start-Process -FilePath $dlExe -ArgumentList @($dll1, $dll2) -NoNewWindow -Wait -PassThru -RedirectStandardOutput (Join-Path $Build "rt\dll_t-$arch.txt")
        if ($dp.ExitCode -ne 0) { throw "$arch/dll_t 运行失败 exit=$($dp.ExitCode)" }
        Write-Host "  OK   $arch/dll"
    }

    Write-Host ""
    Write-Host "== 独立目录无 -I / 无 import 内置源码测试 =="
    $iso = Join-Path $env:TEMP ("pureg-embed-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $iso -Force | Out-Null
    $isoSrc = Join-Path $iso 'no_import.pg'
    @'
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
	var bc = pasm.assemble("nop\nret\n", 0, 32)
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
	if h == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" && bytes.to_str(pt) == "hi" && bc.len() == 2 && cr == 15 && got == 1 && out[0] == 42 && fv == 8.0 && host_ok && pu.ok && pu.port == 8443 && url.encode("a b") == "a%20b" && lp > 0 {
		os.print("EMBED_OK\n")
		return
	}
	os.print("EMBED_FAIL\n")
	os.exit(1)
}
'@ | Set-Content -Path $isoSrc -Encoding UTF8
    Push-Location $iso
    try {
        foreach ($arch in @('x64', 'x86')) {
            $cc = Join-Path $Build "pg-$arch.exe"
            $out = Join-Path $iso "no_import-$arch.exe"
            & $cc "--target=$arch" -o $out $isoSrc | Out-Null
            if (-not (Test-Path $out)) { throw "$arch 无 import 编译失败" }
            $p = Start-Process -FilePath $out -NoNewWindow -Wait -PassThru -RedirectStandardOutput (Join-Path $iso "out-$arch.txt")
            $got = (Get-Content (Join-Path $iso "out-$arch.txt") -Raw -ErrorAction SilentlyContinue).Trim()
            if ($p.ExitCode -ne 0 -or $got -ne 'EMBED_OK') { throw "$arch 内置源码运行失败 exit=$($p.ExitCode) got='$got'" }
            Write-Host "  OK   $arch/no-import-embedded"
        }
    } finally {
        Pop-Location
        Remove-Item -Recurse -Force $iso -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host "构建完成: build/pg-x64.exe, build/pg-x86.exe, build/pg.exe"
