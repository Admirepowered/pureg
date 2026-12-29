#!/usr/bin/env bash
# =====================================================================
# PureG 构建脚本（Linux / POSIX）—— 纯自举，不再经过 C 引导链
#
# 引导编译器来源（按顺序）：
#   1. --boot <路径> 指定
#   2. 仓库里已有的 build/pg-linux.elf
#   3. 从 GitHub Release 下载（RELEASE_TAG，默认 v0.2.0）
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
TAG="${RELEASE_TAG:-v0.2.0}"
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
# 0. 内置当前源码（main.pg + src/** -> src/core/embed.pg）
# ---------------------------------------------------------------------
if command -v python3 >/dev/null 2>&1 && [ -f tools/gen-embed.py ]; then
  echo "== 内置编译器与标准库源码 (src/core/embed.pg) =="
  python3 tools/gen-embed.py
fi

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
  for t in lpi asm_t i64 float_t sb x25519_t hkdf_t p256_t p256e x509_t co thread sched netpoll http_t tcp_proxy_t; do
    out="build/rt/$t.elf"
    rm -f "$out"
    if ! ./build/pg-linux.elf --target=linux -o "$out" "tests/$t.pg" >/dev/null 2>&1; then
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
  # 动态库（.so）构建 + 双副本重定位 + dlopen / libc FFI
  rm -f build/rt/libdll_lib.so build/rt/libdll_lib_copy.so build/rt/dll_t.elf
  if ! ./build/pg-linux.elf --target=linux --so -o build/rt/libdll_lib.so tests/dll_lib.pg >/dev/null 2>&1; then
    echo "  FAIL dll_lib.so 编译失败"
    exit 1
  fi
  cp build/rt/libdll_lib.so build/rt/libdll_lib_copy.so
  if ! ./build/pg-linux.elf --target=linux -o build/rt/dll_t.elf tests/dll_t.pg >/dev/null 2>&1; then
    echo "  FAIL dll_t 编译失败"
    exit 1
  fi
  chmod +x build/rt/dll_t.elf
  if ./build/rt/dll_t.elf ./build/rt/libdll_lib.so ./build/rt/libdll_lib_copy.so > build/rt/dll_t.txt 2>&1; then
    echo "  OK   so/dlopen"
  else
    echo "  FAIL so/dlopen 运行失败"
    head -10 build/rt/dll_t.txt
    exit 1
  fi
  # 独立目录无 -I / 无 import 内置源码测试
  ISO="$(mktemp -d)"
  cat > "$ISO/no_import.pg" <<'EOF'
fn void co_add(int a){
	co.yield(a + 10)
}
fn void ch_send(int h){
	chan.send(os.arrayAt(h), 42)
}
fn void main(){
	var h = sha256.hex32(sha256.sha256_str("abc"))
	var k = bytes.unhex("000102030405060708090a0b0c0d0e0f")
	var ctx = gcm.prepare(k)
	var ct = gcm.encrypt(ctx, bytes.new_bytes(12), bytes.new_bytes(0), bytes.from_str("hi"))
	var pt = gcm.decrypt(ctx, bytes.new_bytes(12), bytes.new_bytes(0), ct)
	var bc = pasm.assemble("nop\nret\n", 0, 64)
	var c = co.create(co_add, 5)
	var cr = co.resume(c, 0)
	co.destroy(c)
	var ch = chan.make(1)
	sched.set_workers(2)
	sched.go(ch_send, os.handleOf(ch))
	var out: int[:] = [0]
	var got = chan.recv(ch, out)
	sched.wait_all()
	var fv = (1.5 + 2.5) * 2.0
	var host_ok = x509.match_pattern("*.pureg.test", "api.pureg.test")
	var pu = url.parse("https://example.com:8443/v1?k=1")
	var lfd = tcp.listen("127.0.0.1", 0)
	var lp = tcp.port(lfd)
	tcp.close(lfd)
	if h == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" && bytes.to_str(pt) == "hi" && bc.len() == 2 && cr == 15 && got == 1 && out[0] == 42 && fv == 8.0 && host_ok && pu.ok && pu.port == 8443 && url.encode("a b") == "a%20b" && lp > 0 {
		os.print("EMBED_OK\n")
		return
	}
	os.print("EMBED_FAIL\n")
	os.exit(1)
}
EOF
  ( cd "$ISO" && "$ROOT/build/pg-linux.elf" --target=linux -o "$ISO/no_import.elf" "$ISO/no_import.pg" >/dev/null )
  chmod +x "$ISO/no_import.elf"
  EOUT="$("$ISO/no_import.elf")"
  rm -rf "$ISO"
  if [ "$EOUT" != "EMBED_OK" ]; then
    echo "  FAIL no-import-embedded (got '$EOUT')"
    exit 1
  fi
  echo "  OK   no-import-embedded"
  if [ -f tools/linux/test-none.sh ]; then
    echo
    echo "== none 目标（QEMU）=="
    bash tools/linux/test-none.sh build/pg-linux.elf 2>&1 | tail -4
  fi
fi

echo
echo "构建完成: build/pg-linux.elf"
