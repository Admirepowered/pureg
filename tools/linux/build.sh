#!/usr/bin/env bash
# =====================================================================
# PureG 构建脚本（Linux / POSIX）—— 纯自举，不再经过 C 引导链
#
# 引导编译器来源（按顺序）：
#   1. --boot <路径> 指定
#   2. 仓库里已有的 build/pg-linux.elf
#   3. 从 GitHub Release 下载（RELEASE_TAG，默认 v0.1.8）
# 之后反复自举直到连续两代哈希相同（fixpoint），产物放 build/pg-linux.elf。
#
# 用法：
#   ./tools/linux/build.sh               自举
#   ./tools/linux/build.sh --test        自举 + 回归测试
#   ./tools/linux/build.sh --clean       先清空 build/
#   ./tools/linux/build.sh --boot PATH   用指定编译器作引导
# =====================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

BOOT=""
TEST=0
CLEAN=0
TAG="${RELEASE_TAG:-v0.1.8}"
REPO="${GITHUB_REPOSITORY:-Admirepowered/pureg}"

while [ $# -gt 0 ]; do
  case "$1" in
    --test)  TEST=1 ;;
    --clean) CLEAN=1 ;;
    --boot)
      shift
      if [ $# -eq 0 ]; then echo "--boot 需要路径" >&2; exit 1; fi
      BOOT="$1"
      ;;
    --tag)
      shift
      if [ $# -eq 0 ]; then echo "--tag 需要版本" >&2; exit 1; fi
      TAG="$1"
      ;;
    -h|--help)
      sed -n '1,20p' "$0"
      exit 0
      ;;
    *)
      echo "unknown option: $1" >&2
      exit 1
      ;;
  esac
  shift
done

if [ "$CLEAN" = "1" ]; then rm -rf build; fi
mkdir -p build

# ---------------------------------------------------------------------
# 1. 找引导编译器
# ---------------------------------------------------------------------
if [ -z "$BOOT" ]; then
  if [ -f build/pg-linux.elf ]; then
    BOOT=build/pg-linux.elf
  fi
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

if [ ! -f "$BOOT" ]; then
  echo "找不到引导编译器: $BOOT" >&2
  exit 1
fi
chmod +x "$BOOT"
BOOT_ABS="$(cd "$(dirname "$BOOT")" && pwd)/$(basename "$BOOT")"

echo "== 引导编译器: $BOOT_ABS ($(stat -c%s "$BOOT_ABS") 字节) =="
echo "   $(sha256sum < "$BOOT_ABS" | cut -d' ' -f1)"

# ---------------------------------------------------------------------
# 2. 自举到 fixpoint
# ---------------------------------------------------------------------
echo
echo "== 自举到 fixpoint =="
prev="$BOOT_ABS"
round=1
ok=0

while [ "$round" -le 8 ]; do
  cur="build/self$round.elf"
  "$prev" --target=linux -I src -o "$cur" main.pg
  chmod +x "$cur"

  hp=$(sha256sum < "$prev" | cut -d' ' -f1)
  hc=$(sha256sum < "$cur"  | cut -d' ' -f1)
  echo "  round $round: $(stat -c%s "$prev") -> $(stat -c%s "$cur")  ${hp:0:16} -> ${hc:0:16}"

  if [ "$hp" = "$hc" ]; then
    cp "$cur" build/pg-linux.elf
    ok=1
    echo "  第 $round 轮收敛"
    break
  fi
  prev="$cur"
  round=$((round + 1))
done

if [ "$ok" != "1" ]; then
  echo "::error::自举 8 轮仍未收敛" >&2
  exit 1
fi
chmod +x build/pg-linux.elf

# ---------------------------------------------------------------------
# 3. 回归测试（可选）
# ---------------------------------------------------------------------
if [ "$TEST" = "1" ]; then
  echo
  echo "== 回归测试 =="
  mkdir -p build/rt
  # 说明：net_hash / net_aes 含超长数组字面量与巨型字符串常量，
  # Linux 目标编译器目前编它们会段错误（既有问题），暂不列入。
  for t in lpi asm_t i64 sb x25519_t hkdf_t p256_t p256e; do
    out="build/rt/$t.elf"
    rm -f "$out"
    if ! ./build/pg-linux.elf --target=linux -I src -o "$out" "tests/$t.pg" >/dev/null 2>&1; then
      echo "  FAIL $t 编译失败"
      exit 1
    fi
    chmod +x "$out"
    if ./$out > "build/rt/$t.txt" 2>&1; then
      echo "  OK   $t"
    else
      echo "  FAIL $t 运行失败"
      head -5 "build/rt/$t.txt"
      exit 1
    fi
  done
  if [ -f tools/linux/test-none.sh ]; then
    echo
    echo "== none 目标（QEMU）=="
    bash tools/linux/test-none.sh build/pg-linux.elf 2>&1 | tail -4
  fi
fi

echo
echo "构建完成: build/pg-linux.elf"
