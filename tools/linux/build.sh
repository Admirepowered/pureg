#!/usr/bin/env bash
# =====================================================================
# PureG 构建脚本（Linux / POSIX）
#
# Phase A — 编译器自举（C 引导）
#   src/boot/pg0.c   (C)          -> pg0
#   src/pgc.pg       (pg0 编译)   -> pg1.c -> pg1     PureG 写的编译器（输出 C）
#   src/pgc.pg       (pg1 编译)   -> pg2.c -> pg2     纯自举
#   src/pgc.pg       (pg2 编译)   -> pg3.c            须与 pg2.c 逐字节相同
#
# Phase B — 原生后端（不经过 gcc/ld）
#   main.pg          (pg2 编译)   -> pg.c -> pg       直接产原生可执行文件
#
# 用法：
#   ./build.sh              完整构建
#   ./build.sh --test       额外跑测试
#   ./build.sh --clean      先清空 build/
#
# 注意：Phase B 的原生后端目前只实现 Windows PE32 目标。
# 在 Linux 上 Phase A（自举 fixpoint）完整可用；Phase B 产出的
# exe 需要在 Windows 或 Wine 下运行。原生 ELF 后端是后续工作。
# =====================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CC="${CC:-cc}"
CFLAGS=(-O2 -std=c99 -I runtime)
BUILD="$ROOT/build"
TEST=0

for arg in "$@"; do
    case "$arg" in
        --test)  TEST=1 ;;
        --clean) rm -rf "$BUILD" ;;
        *) echo "unknown option: $arg" >&2; exit 1 ;;
    esac
done

mkdir -p "$BUILD"

step() { printf '\n==> %s\n' "$1"; }
ok()   { printf '    OK  %s\n' "$1"; }
die()  { printf '    FAIL %s\n' "$1" >&2; exit 1; }

# =====================================================================
step "Phase A / stage0: 编译 C 引导编译器"
"$CC" "${CFLAGS[@]}" src/boot/pg0.c -o "$BUILD/pg0" || die "pg0.c 编译失败"
ok "build/pg0"

step "Phase A / stage1: pg0 编译 src/pgc.pg"
"$BUILD/pg0" -o "$BUILD/pg1.c" -I src src/pgc.pg || die "pg0 无法编译 pgc.pg"
"$CC" "${CFLAGS[@]}" "$BUILD/pg1.c" -o "$BUILD/pg1" || die "pg1.c 编译失败"
ok "build/pg1"

step "Phase A / stage2: pg1 编译 src/pgc.pg"
"$BUILD/pg1" -o "$BUILD/pg2.c" -I src src/pgc.pg || die "pg1 无法编译 pgc.pg"
"$CC" "${CFLAGS[@]}" "$BUILD/pg2.c" -o "$BUILD/pg2" || die "pg2.c 编译失败"
ok "build/pg2"

step "Phase A / fixpoint 校验"
"$BUILD/pg2" -o "$BUILD/pg3.c" -I src src/pgc.pg
h2=$(sha256sum "$BUILD/pg2.c" | cut -d' ' -f1)
h3=$(sha256sum "$BUILD/pg3.c" | cut -d' ' -f1)
printf '    pg2.c %s\n' "$h2"
printf '    pg3.c %s\n' "$h3"
[ "$h2" = "$h3" ] || die "fixpoint 不一致"
ok "fixpoint 达成"

# =====================================================================
step "Phase B: 构建原生后端编译器 pg"
"$BUILD/pg2" -o "$BUILD/pg_native.c" -I src main.pg || die "pg2 无法编译 main.pg"
"$CC" "${CFLAGS[@]}" "$BUILD/pg_native.c" -o "$BUILD/pg" || die "pg 构建失败"
ok "build/pg  (前端 + x86 后端 + PE 打包)"

step "Phase B / 冒烟测试: pg 直接产 exe"
"$BUILD/pg" -o "$BUILD/hello.exe" examples/main.pg || die "pg 编译 examples/main.pg 失败"
ok "examples/main.pg -> hello.exe（PE32，需 Windows/Wine 运行）"

if [ "$TEST" = "1" ]; then
    step "Phase B / 自举闭环: pg 编译自身"
    "$BUILD/pg" -I src -o "$BUILD/self.exe" main.pg || die "pg 无法编译 main.pg"
    "$BUILD/self.exe" -I src -o "$BUILD/self2.exe" main.pg 2>/dev/null \
        || echo "    (self.exe 是 PE，Linux 上无法直接执行；此步需要 Wine)"
    ok "自举链已生成（执行需 Windows/Wine）"

    step "语言测试套件（C 后端）"
    "$BUILD/pg2" -o "$BUILD/tests.c" -I src -I tests tests/all.pg
    "$CC" "${CFLAGS[@]}" "$BUILD/tests.c" -o "$BUILD/tests"
    "$BUILD/tests" || die "语言测试失败"
    ok "语言测试通过"

    step "PE 层自检"
    "$BUILD/pg2" -o "$BUILD/pechk.c" -I src -I tests tests/pe_check.pg
    "$CC" "${CFLAGS[@]}" "$BUILD/pechk.c" -o "$BUILD/pechk"
    "$BUILD/pechk" | head -4
    ok "PE 结构自检通过"

    step "无 libc 运行时自检"
    "$BUILD/pg2" -o "$BUILD/rtfull.c" -I src -I tests tests/rt_test.pg
    "$CC" "${CFLAGS[@]}" "$BUILD/rtfull.c" -o "$BUILD/rtfull"
    "$BUILD/rtfull"
    ok "运行时自检通过"
fi

printf '\n构建完成。\n'
printf '  build/pg0   C 引导编译器\n'
printf '  build/pg1   PureG 编译器（pg0 生成）\n'
printf '  build/pg2   PureG 编译器（自举终点）\n'
printf '  build/pg    原生后端编译器：直接产 exe，无需 gcc\n'
printf '\n  用法: build/pg [source|dir] [-o out.exe]\n'
