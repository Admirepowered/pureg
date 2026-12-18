#!/usr/bin/env bash
# 自举构建脚本（Linux）
#
# 用 release/ 里的二进制从源码重建编译器并验证 fixpoint。
# 不再依赖 C 引导链。
#
# 用法：
#   ./release/bootstrap.sh
#   BOOT=path/to/pureg-linux.elf ./release/bootstrap.sh

set -euo pipefail
cd "$(dirname "$0")/.."

OUT=build
mkdir -p "$OUT"

COMPILER="${BOOT:-release/pureg-linux.elf}"
[ -f "$COMPILER" ] || { echo "找不到引导编译器: $COMPILER（可用 BOOT= 指定）" >&2; exit 1; }
chmod +x "$COMPILER" 2>/dev/null || true

echo "=== linux x64 自举到 fixpoint ==="
prev="$COMPILER"
round=1
converged=0
while [ "$round" -le 8 ]; do
    cur="$OUT/linux-gen$round.elf"
    "$prev" --target=linux -I src -o "$cur" main.pg
    chmod +x "$cur"
    hp=$(sha256sum < "$prev" | cut -d' ' -f1)
    hc=$(sha256sum < "$cur"  | cut -d' ' -f1)
    echo "  round $round: $(stat -c%s "$prev") -> $(stat -c%s "$cur")  ${hp:0:16} -> ${hc:0:16}"
    if [ "$hp" = "$hc" ]; then
        converged=1
        break
    fi
    prev="$cur"
    round=$((round + 1))
done
[ "$converged" = "1" ] || { echo "自举 8 轮仍未收敛" >&2; exit 1; }
echo "  fixpoint OK ($(stat -c%s "$cur") bytes, SHA256 ${hc:0:16})"

echo "=== 产物自检 ==="
"$cur" -h 2>&1 | head -1 || true

echo ""
echo "Linux x64 自举 fixpoint 通过"
