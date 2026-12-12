#!/usr/bin/env bash
#
# Linux 端自举验证（在 WSL 里由 Windows runner 调用）
#
# 用法（在仓库根目录）：
#   ./release/verify-linux-in-wsl.sh
#
# 与 ci-linux.sh 的区别：
#   ci-linux.sh 会自己下载 Release 二进制；
#   本脚本假定 dist/pureg-linux.elf 已存在（由 release.yml 的构建步骤产出），
#   只做验证，不下载。

set -euo pipefail

cd "$(dirname "$0")/.."

BIN=dist/pureg-linux.elf
if [ ! -f "$BIN" ]; then
    echo "::error::找不到 $BIN" >&2
    exit 1
fi
chmod +x "$BIN"
mkdir -p build

echo "== linux 端自举 fixpoint =="
"$BIN" --target=linux -o build/l1.elf main.pg
chmod +x build/l1.elf
./build/l1.elf --target=linux -o build/l2.elf main.pg

H0=$(sha256sum < "$BIN"        | cut -d' ' -f1)
H1=$(sha256sum < build/l1.elf  | cut -d' ' -f1)
H2=$(sha256sum < build/l2.elf  | cut -d' ' -f1)

echo "  release : $H0  $(stat -c%s "$BIN")"
echo "  gen1    : $H1  $(stat -c%s build/l1.elf)"
echo "  gen2    : $H2  $(stat -c%s build/l2.elf)"

[ "$H1" = "$H2" ] || { echo "::error::linux fixpoint 失败 (gen1 != gen2)" >&2; exit 1; }
[ "$H0" = "$H1" ] || { echo "::error::linux 二进制未能复现自身" >&2; exit 1; }
echo "  fixpoint OK"

echo
echo "== linux 端功能自检 =="
"$BIN" -o build/hello-l.elf tests/lpi.pg
chmod +x build/hello-l.elf
GOT=$(./build/hello-l.elf | tr '\n' ',' | sed 's/,$//')
echo "  hello: $GOT"
[ "$GOT" = '9,123,7' ] || { echo "::error::linux 产物输出不符" >&2; exit 1; }
echo "  OK"
