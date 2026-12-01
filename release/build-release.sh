#!/usr/bin/env bash
#
# 从源码构建三个平台的发布二进制，并验证自举 fixpoint。
#
# 用法：
#   ./release/build-release.sh              # 输出到 dist/
#   OUT=out ./release/build-release.sh      # 自定义输出目录
#
# 前置：
#   - gcc
#   - 一个可用的 C bootstrap 起点：
#       Windows：build/pg2.exe（由 build.ps1 产出）
#       Linux  ：脚本会用 src/boot/pg0.c 现场重建（见下）
#
# 流程：
#   1. 准备 boot（完整自举编译器的本机可执行）
#      - 若 build/pg2 或 build/pg2.exe 已存在，直接用
#      - 否则从 src/boot/pg0.c 起，经 pgc.pg → main.pg 走完 C bootstrap
#   2. boot 自举一轮得到第二代（C bootstrap 产物是第一代，
#      x64 / linux 的尺寸与纯自举产物有差异）
#   3. 第二代产三端发布二进制
#   4. linux 端做 fixpoint 验证
#   5. 输出 SHA256SUMS

set -euo pipefail

cd "$(dirname "$0")/.."

OUT="${OUT:-dist}"
mkdir -p "$OUT" build

# --------------------------------------------------------------------
# 1. 准备 boot
# --------------------------------------------------------------------
echo "== 准备 bootstrap 编译器 =="

# 找到本机能真正执行的 pg2。
# 注意：不能只靠「能跑 -h」判断 —— PE 文件在 Linux 上 exec 失败，
# 但 shell 返回的退出码可能被误读。这里用文件格式判断。
BOOT=""
HOST_OS="$(uname -s)"
for cand in build/pg2 build/pg2.exe; do
    [ -f "$cand" ] || continue

    if command -v file >/dev/null 2>&1; then
        fmt="$(file -b "$cand" 2>/dev/null || echo unknown)"
    else
        fmt="unknown"
    fi

    case "$HOST_OS" in
        MINGW*|MSYS*|CYGWIN*)
            # Windows：要 PE
            case "$fmt" in
                *PE32*) BOOT="$cand"; break ;;
                unknown) BOOT="$cand"; break ;;
            esac
            ;;
        *)
            # Linux：要 ELF
            case "$fmt" in
                *ELF*) BOOT="$cand"; break ;;
            esac
            ;;
    esac
done

if [ -z "$BOOT" ]; then
    echo "  未找到可用的 pg2，从 src/boot/pg0.c 重建整条链"
    if [ ! -f src/boot/pg0.c ]; then
        echo "::error::缺少 src/boot/pg0.c，无法重建" >&2
        exit 1
    fi

    gcc -O2 -std=c99 -I runtime src/boot/pg0.c -o build/pg0
    ./build/pg0 -o build/pg1.c -I src src/core/pgc.pg
    gcc -O2 -std=c99 -I runtime build/pg1.c -o build/pg1
    ./build/pg1 -o build/pg2.c -I src main.pg
    gcc -O2 -std=c99 -I runtime build/pg2.c -o build/pg2
    BOOT=build/pg2
fi
echo "  使用 $BOOT"

# --------------------------------------------------------------------
# 2. 自举一轮，拿到第二代
# --------------------------------------------------------------------
echo
echo "== 自举收敛到第二代 =="
"$BOOT" --target=x86 -I src -o build/stage1-x86.exe main.pg
"$BOOT" --target=x64 -I src -o build/stage1-x64.exe main.pg
"$BOOT" -I src -o build/stage1-linux.elf main_linux.pg
chmod +x build/stage1-linux.elf
echo "  stage1 就绪"

# --------------------------------------------------------------------
# 3. 第二代产三端发布二进制
# --------------------------------------------------------------------
# stage1-*.exe 是 PE，只有 Windows 能跑；Linux 上只能用 stage1-linux.elf。
# 因此：
#   - 本机是 Windows 时，三端都能由 stage1 生成
#   - 本机是 Linux 时，Windows 两端只能取 stage1 本身（第一代），
#     linux 端取第二代
#
# CI 里用 windows-latest 跑完整三端；这个脚本在 ubuntu 上也能跑，
# 只是 Windows 产物停在第一代（功能等价，fixpoint 由 Windows job 验证）。
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        HOST=windows
        ;;
    *)
        HOST=linux
        ;;
esac
echo
echo "== 生成三端二进制（host=$HOST）=="

if [ "$HOST" = "windows" ]; then
    ./build/stage1-x86.exe --target=x86 -I src -o "$OUT/pureg-x86.exe" main.pg
    ./build/stage1-x64.exe --target=x64 -I src -o "$OUT/pureg-x64.exe" main.pg
else
    # Windows 产物直接用 stage1（第一代）
    cp build/stage1-x86.exe "$OUT/pureg-x86.exe"
    cp build/stage1-x64.exe "$OUT/pureg-x64.exe"
fi

# linux 端：无论 host 都能继续用 ELF 自举
OUT_ABS="$(cd "$OUT" && pwd)"
chmod +x build/stage1-linux.elf
./build/stage1-linux.elf -o "$OUT_ABS/pureg-linux.elf" main_linux.pg

if [ ! -f "$OUT_ABS/pureg-linux.elf" ]; then
    echo "::error::pureg-linux.elf 未生成" >&2
    exit 1
fi
chmod +x "$OUT_ABS/pureg-linux.elf"

for f in pureg-x86.exe pureg-x64.exe pureg-linux.elf; do
    printf '  %-20s %8s bytes\n' "$f" "$(stat -c%s "$OUT/$f")"
done

# --------------------------------------------------------------------
# 4. linux 端 fixpoint
# --------------------------------------------------------------------
echo
echo "== linux 端 fixpoint =="
"$OUT/pureg-linux.elf" -o build/rel-gen1.elf main_linux.pg
chmod +x build/rel-gen1.elf
./build/rel-gen1.elf -o build/rel-gen2.elf main_linux.pg

H0=$(sha256sum < "$OUT/pureg-linux.elf" | cut -d' ' -f1)
H1=$(sha256sum < build/rel-gen1.elf   | cut -d' ' -f1)
H2=$(sha256sum < build/rel-gen2.elf   | cut -d' ' -f1)
echo "  release : $H0"
echo "  gen1    : $H1"
echo "  gen2    : $H2"

if [ "$H1" != "$H2" ]; then
    echo "::error::linux fixpoint 失败 (gen1 != gen2)" >&2
    exit 1
fi
if [ "$H0" != "$H1" ]; then
    echo "::warning::linux release 与 gen1 不同（host 非 Windows 时可能出现，属正常收敛）"
fi
echo "  OK"

# --------------------------------------------------------------------
# 5. 校验和
# --------------------------------------------------------------------
echo
echo "== SHA256 =="
( cd "$OUT" && sha256sum pureg-x86.exe pureg-x64.exe pureg-linux.elf \
    | tee SHA256SUMS )

echo
echo "产物目录: $OUT"
