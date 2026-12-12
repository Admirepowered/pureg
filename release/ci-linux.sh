#!/usr/bin/env bash
#
# Linux x64 ELF 自举验证
#
# 用法：
#   ./release/ci-linux.sh                    # 从 Release 下载，再验证
#   ./release/ci-linux.sh dist/pureg-linux.elf   # 用指定二进制，跳过下载
#
# 环境变量：
#   RELEASE_TAG          默认 v0.1.3
#   GITHUB_REPOSITORY    默认 Admirepowered/pureg
#
# 验证内容：
#   1. 自举 fixpoint：release == gen1 == gen2
#   2. gen1 编出的小程序能运行，输出 9 / 123 / 7
#   3. gen1 编出的 HTTP 客户端能访问 http://baidu.com
#
set -euo pipefail

cd "$(dirname "$0")/.."

TAG="${RELEASE_TAG:-v0.1.3}"
REPO="${GITHUB_REPOSITORY:-Admirepowered/pureg}"
BIN="${1:-}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# ---------- 取二进制 ----------
if [ -z "$BIN" ]; then
  echo "== 下载 Release $TAG =="
  mkdir -p dist
  gh release download "$TAG" --repo "$REPO" \
    --pattern 'pureg-linux.elf' --dir dist
  BIN=dist/pureg-linux.elf
fi

if [ ! -f "$BIN" ]; then
  echo "找不到二进制: $BIN" >&2
  exit 1
fi

BIN_ABS="$(cd "$(dirname "$BIN")" && pwd)/$(basename "$BIN")"
chmod +x "$BIN_ABS"

echo "== 校验和 =="
sha256sum "$BIN_ABS"

# ---------- 1. 自举 fixpoint ----------
echo
echo "== 自举 fixpoint =="
H0=$(sha256sum < "$BIN_ABS" | cut -d' ' -f1)

"$BIN_ABS" --target=linux -o "$WORK/gen1.elf" main.pg
chmod +x "$WORK/gen1.elf"
"$WORK/gen1.elf" --target=linux -o "$WORK/gen2.elf" main.pg

H1=$(sha256sum < "$WORK/gen1.elf" | cut -d' ' -f1)
H2=$(sha256sum < "$WORK/gen2.elf" | cut -d' ' -f1)

echo "  release : $H0  $(stat -c%s "$BIN_ABS")"
echo "  gen1    : $H1  $(stat -c%s "$WORK/gen1.elf")"
echo "  gen2    : $H2  $(stat -c%s "$WORK/gen2.elf")"

if [ "$H1" != "$H2" ]; then
  echo "::error::linux fixpoint 失败 (gen1 != gen2)"
  exit 1
fi
if [ "$H0" != "$H1" ]; then
  echo "::error::release 二进制未能复现自身"
  exit 1
fi
echo "  fixpoint OK"

# ---------- 2. 生成的 ELF 可执行 ----------
echo
echo "== 生成的 ELF 可执行 =="
"$BIN_ABS" -o "$WORK/hello.elf" tests/lpi.pg
chmod +x "$WORK/hello.elf"
GOT=$("$WORK/hello.elf" | tr '\n' ',' | sed 's/,$//')
WANT='9,123,7'
echo "  got : $GOT"
if [ "$GOT" != "$WANT" ]; then
  echo "::error::生成的 ELF 输出不符（期望 $WANT）"
  exit 1
fi
echo "  OK"

# ---------- 3. 网络 ----------
echo
echo "== 网络 http://baidu.com =="
"$BIN_ABS" -o "$WORK/http.elf" tests/h4.pg
chmod +x "$WORK/http.elf"
OUT=$(timeout 30 "$WORK/http.elf" 2>&1 || true)
echo "$OUT" | head -8 | sed 's/^/  /'
if ! echo "$OUT" | grep -q 'HTTP/1.0 301'; then
  echo "::error::HTTP 未返回预期状态行"
  exit 1
fi
echo "  OK"

echo
echo "全部通过"
