# =====================================================================
# PureG 构建脚本（Windows）—— 纯自举，不再经过 C 引导链
#
# 引导编译器来源（按顺序）：
#   1. -Boot <路径> 指定
#   2. 仓库里已有的 build/pg-x64.exe
#   3. 从 GitHub Release 下载（-ReleaseTag，默认 v0.1.7）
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

$tag  = if ($ReleaseTag) { $ReleaseTag } elseif ($env:RELEASE_TAG) { $env:RELEASE_TAG } else { 'v0.1.7' }
$repo = if ($env:GITHUB_REPOSITORY) { $env:GITHUB_REPOSITORY } else { 'Admirepowered/pureg' }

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
    Write-Host "== 回归测试 =="
    New-Item -ItemType Directory -Path (Join-Path $Build 'rt') -Force | Out-Null
    foreach ($t in @('lpi', 'asm_t', 'i64', 'net_hash', 'net_aes', 'sb', 'x25519_t', 'hkdf_t', 'p256_t', 'p256e')) {
        $out = Join-Path $Build "rt\$t.exe"
        Remove-Item $out -Force -ErrorAction SilentlyContinue
        & (Join-Path $Build 'pg-x64.exe') --target=x64 -I src -o $out "tests/$t.pg" | Out-Null
        if (-not (Test-Path $out)) { throw "$t 编译失败" }
        $p = Start-Process -FilePath $out -NoNewWindow -Wait -PassThru -RedirectStandardOutput (Join-Path $Build "rt\$t.txt")
        if ($p.ExitCode -ne 0) { throw "$t 运行失败 exit=$($p.ExitCode)" }
        Write-Host "  OK   $t"
    }
}

Write-Host ""
Write-Host "构建完成: build/pg-x64.exe, build/pg-x86.exe, build/pg.exe"
