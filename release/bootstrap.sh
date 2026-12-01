#!/usr/bin/env bash
# 自举构建脚本（Linux）
#
# 用 release 里的 ELF 从源码重建编译器并验证 fixpoint。
#
# 用法：
#   ./release/bootstrap.sh

set -euo pipefail
cd "$(dirname "$0")/.."

OUT=build
mkdir -p "$OUT"

COMPILER=release/pureg-linux.elf
chmod +x "$COMPILER" 2>/dev/null || true

echo "=== linux x64 ==="
G1="$OUT/linux-gen1.elf"
G2="$OUT/linux-gen2.elf"
rm -f "$G1" "$G2"

"$COMPILER" -o "$G1" main_linux.pg
chmod +x "$G1"
"$G1" -o "$G2" main_linux.pg

H1=$(sha256sum < "$G1" | cut -d' ' -f1)
H2=$(sha256sum < "$G2" | cut -d' ' -f1)
S1=$(stat -c%s "$G1")

if [ "$H1" = "$H2" ]; then
    echo "  fixpoint OK  ($S1 bytes, SHA256 ${H1:0:16})"
else
    echo "  fixpoint FAILED"
    echo "    gen1 ${H1:0:16} $S1"
    echo "    gen2 ${H2:0:16} $(stat -c%s "$G2")"
    exit 1
fi

# 顺带确认产物可执行
echo "=== 产物自检 ==="
"$G2" -h 2>&1 | head -1 || true

echo ""
echo "Linux x64 自举 fixpoint 通过"
