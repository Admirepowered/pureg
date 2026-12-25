#!/usr/bin/env bash
#
# 从源码自举构建三个平台的发布二进制，并验证 fixpoint。
#
# 不再有 C 引导链：引导编译器来自已有产物或 GitHub Release。
#
# 用法：
#   ./release/build-release.sh              # 输出到 dist/
#   OUT=out ./release/build-release.sh      # 自定义输出目录
#   BOOT=path/to/pureg-linux.elf ./release/build-release.sh
#
# 引导编译器来源（按顺序）：
#   1. 环境变量 BOOT
#   2. build/pg-linux.elf
#   3. 从 Release 下载（RELEASE_TAG，默认 v0.1.8）
#
# 流程：
#   1. 引导编译器自举到 fixpoint（linux 目标，连续两代哈希相同）
#   2. 用收敛后的编译器产出三端二进制
#   3. 输出 SHA256SUMS

set -euo pipefail

cd "$(dirname "$0")/.."

OUT="${OUT:-dist}"
TAG="${RELEASE_TAG:-v0.1.8}"
REPO="${GITHUB_REPOSITORY:-Admirepowered/pureg}"
mkdir -p "$OUT" build

if command -v python3 >/dev/null 2>&1 && [ -f tools/gen-embed.py ]; then
    echo "== 内置编译器与标准库源码 (src/core/embed.pg) =="
    python3 tools/gen-embed.py
fi

# --------------------------------------------------------------------
# 1. 找引导编译器
# --------------------------------------------------------------------
BOOT="${BOOT:-}"
if [ -z "$BOOT" ] && [ -f build/pg-linux.elf ]; then
    BOOT=build/pg-linux.elf
fi
if [ -z "$BOOT" ]; then
    echo "== 下载引导编译器 $TAG =="
    mkdir -p build/boot
    if [ -x "$(command -v gh || true)" ]; then
        gh release download "$TAG" --repo "$REPO" --pattern 'pureg-linux.elf' --dir build/boot --clobber
    else
        curl -fsSL -o build/boot/pureg-linux.elf \
            "https://github.com/$REPO/releases/download/$TAG/pureg-linux.elf"
    fi
    BOOT=build/boot/pureg-linux.elf
fi
[ -f "$BOOT" ] || { echo "找不到引导编译器: $BOOT" >&2; exit 1; }
chmod +x "$BOOT"
echo "  引导编译器: $BOOT  $(sha256sum < "$BOOT" | cut -d' ' -f1)"

# --------------------------------------------------------------------
# 2. 自举到 fixpoint
# --------------------------------------------------------------------
echo
echo "== 自举到 fixpoint =="
prev="$BOOT"
round=1
converged=0
while [ "$round" -le 8 ]; do
    cur="build/rel-gen$round.elf"
    "$prev" --target=linux -I src -o "$cur" main.pg
    chmod +x "$cur"
    hp=$(sha256sum < "$prev" | cut -d' ' -f1)
    hc=$(sha256sum < "$cur"  | cut -d' ' -f1)
    echo "  round $round: $(stat -c%s "$prev") -> $(stat -c%s "$cur")  ${hp:0:16} -> ${hc:0:16}"
    if [ "$hp" = "$hc" ]; then
        cp "$cur" build/pg-linux.elf
        chmod +x build/pg-linux.elf
        converged=1
        echo "  第 $round 轮收敛"
        break
    fi
    prev="$cur"
    round=$((round + 1))
done
[ "$converged" = "1" ] || { echo "自举 8 轮仍未收敛" >&2; exit 1; }

# --------------------------------------------------------------------
# 3. 产出三端二进制
# --------------------------------------------------------------------
echo
echo "== 生成三端二进制 =="
./build/pg-linux.elf --target=linux -I src -o "$OUT/pureg-linux.elf" main.pg
./build/pg-linux.elf --target=x86   -I src -o "$OUT/pureg-x86.exe"   main.pg
./build/pg-linux.elf --target=x64   -I src -o "$OUT/pureg-x64.exe"   main.pg
chmod +x "$OUT/pureg-linux.elf"

for f in pureg-x86.exe pureg-x64.exe pureg-linux.elf; do
    [ -f "$OUT/$f" ] || { echo "缺少 $OUT/$f" >&2; exit 1; }
    printf '  %-20s %8s bytes\n' "$f" "$(stat -c%s "$OUT/$f")"
done

# --------------------------------------------------------------------
# 4. 校验和
# --------------------------------------------------------------------
echo
echo "== SHA256 =="
( cd "$OUT" && sha256sum pureg-x86.exe pureg-x64.exe pureg-linux.elf | tee SHA256SUMS )

echo
echo "产物目录: $OUT"
