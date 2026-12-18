#!/usr/bin/env bash
#
# tools/linux/test-none.sh —— 裸机目标（--target=none）的 QEMU 冒烟测试
#
# 用法：
#   ./tools/linux/test-none.sh [编译器路径] [源文件]
# 默认编译器 build/pg，默认源文件 tests/none_hello.pg。
#
# 需要：qemu-system-x86_64（Debian/Ubuntu 包名 qemu-system-x86）
#
# 流程：
#   1. 编译出 bare ELF（PVH 引导，串口输出）
#   2. qemu-system-x86_64 -kernel 启动（-nographic 把串口接到 stdio）
#   3. 检查输出里的关键行，退出码须为 1
#      （isa-debug-exit 的退出码是 (值<<1)|1，程序 exit(0) -> QEMU 返回 1）
#
set -euo pipefail

cd "$(dirname "$0")/../.."

CC="${1:-build/pg}"
SRC="${2:-tests/none_hello.pg}"
OUT="$(mktemp -d)/none.elf"

if ! command -v qemu-system-x86_64 >/dev/null 2>&1; then
  echo "跳过：找不到 qemu-system-x86_64" >&2
  exit 0
fi

echo "== 编译 $SRC -> $OUT =="
"$CC" --target=none -I src -o "$OUT" "$SRC"

echo "== QEMU 运行 =="
LOG="$(mktemp)"
set +e
timeout 30 qemu-system-x86_64 \
  -kernel "$OUT" \
  -nographic -no-reboot \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  >"$LOG" 2>&1
RC=$?
set -e

# 去掉 QEMU/SeaBIOS 启动噪声：只看我们程序打印的部分
echo "---- 串口输出 ----"
sed -e 's/\x1b\[[0-9;?]*[a-zA-Z]//g' "$LOG" | tr -d '\r' | grep -v -E '^(SeaBIOS|iPXE|Booting from ROM|Press Ctrl-B)' | sed 's/.*Booting from ROM\.\.//'
echo "------------------"

FAIL=0
for want in "hello from bare metal" "你好，世界" "G_COUNT = 42" "123 + 456 = 579" "array len = 5" "sb-ok" "done"; do
  if grep -q -- "$want" "$LOG"; then
    echo "  OK   $want"
  else
    echo "  FAIL 缺少: $want"
    FAIL=1
  fi
done

# exit(0) -> isa-debug-exit 值 0 -> QEMU 退出码 1
if [ "$RC" != "1" ]; then
  echo "  FAIL QEMU 退出码 $RC（期望 1，即程序 exit(0)）"
  FAIL=1
else
  echo "  OK   QEMU 退出码 1（程序 exit(0)）"
fi

if [ "$FAIL" != "0" ]; then
  echo "none 测试失败"
  rm -f "$LOG"
  exit 1
fi
rm -f "$LOG"
echo "none 测试通过"
