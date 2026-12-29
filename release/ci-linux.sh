#!/usr/bin/env bash
#
# Linux x64 ELF 自举验证
#
# 用法：
#   ./release/ci-linux.sh                    # 从 Release 下载，再验证
#   ./release/ci-linux.sh dist/pureg-linux.elf   # 用指定二进制，跳过下载
#
# 环境变量：
#   RELEASE_TAG          默认 v0.2.0
#   GITHUB_REPOSITORY    默认 Admirepowered/pureg
#
# 验证内容：
#   1. 自举到 fixpoint：反复自举直到连续两代哈希相同
#   2. gen1 编出的小程序能运行，输出 9 / 123 / 7
#   3. gen1 编出的 HTTP 客户端能访问 http://baidu.com
#
set -euo pipefail

cd "$(dirname "$0")/.."

TAG="${RELEASE_TAG:-v0.2.0}"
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

# ---------- 1. 自举到 fixpoint ----------
#
# Release 里的二进制可能是旧版本编译器：它编出的 gen1 与「新版自己编自己」
# 的 gen2 必然不同，这不是错误。真正要验证的是「源码能达到自举不动点」，
# 所以一直自举到连续两代哈希相同为止。
echo
echo "== 自举 fixpoint =="
H0=$(sha256sum < "$BIN_ABS" | cut -d' ' -f1)
echo "  release : $H0  $(stat -c%s "$BIN_ABS")"

prev="$BIN_ABS"
round=1
converged=0
while [ "$round" -le 8 ]; do
  cur="$WORK/gen$round.elf"
  "$prev" --target=linux -I src -o "$cur" main.pg
  chmod +x "$cur"

  hp=$(sha256sum < "$prev" | cut -d' ' -f1)
  hc=$(sha256sum < "$cur"  | cut -d' ' -f1)
  echo "  gen$round    : $hc  $(stat -c%s "$cur")"

  if [ "$hp" = "$hc" ]; then
    echo "  第 $round 轮收敛"
    converged=1
    break
  fi

  prev="$cur"
  round=$((round + 1))
done

if [ "$converged" != "1" ]; then
  echo "::error::linux 自举 8 轮仍未收敛"
  exit 1
fi
echo "  fixpoint OK"
# 收敛出来的编译器才是「当前源码」的编译器：后面的功能检查都用它，
# 不要用下载的旧 Release 二进制（旧版本可能还不认识某些新语法）。
NEW_BIN="$cur"
echo "  用收敛后的编译器: $NEW_BIN ($(sha256sum < "$NEW_BIN" | cut -d' ' -f1))"

# ---------- 2. 生成的 ELF 可执行 ----------
echo
echo "== 生成的 ELF 可执行 =="
"$NEW_BIN" --target=linux -I src -o "$WORK/hello.elf" tests/lpi.pg
chmod +x "$WORK/hello.elf"
GOT=$("$WORK/hello.elf" | tr '\n' ',' | sed 's/,$//')
WANT='9,123,7'
echo "  got : $GOT"
if [ "$GOT" != "$WANT" ]; then
  echo "::error::生成的 ELF 输出不符（期望 $WANT）"
  exit 1
fi
echo "  OK"

# ---------- 2.5 .pgs 汇编器 ----------
echo
echo "== .pgs 汇编器 =="
"$NEW_BIN" --target=linux -I src -o "$WORK/pasm_t.elf" tests/pasm_t.pg
chmod +x "$WORK/pasm_t.elf"
POUT=$("$WORK/pasm_t.elf" || true)
echo "  $POUT"
if ! echo "$POUT" | grep -q 'fails=0'; then
  echo "::error::pasm 自检失败"
  exit 1
fi
"$NEW_BIN" src/plat/none/boot-none.pgs --base=0x101000 -o "$WORK/boot.bin"
BSZ=$(stat -c%s "$WORK/boot.bin")
echo "  boot-none.pgs -> $BSZ 字节"
if [ "$BSZ" -lt 200 ]; then
  echo "::error::boot-none.pgs 汇编结果异常"
  exit 1
fi
echo "  OK"

# ---------- 2.6 内联汇编 asm{} ----------
echo
echo "== 内联汇编 asm{} =="
"$NEW_BIN" --target=linux -I src -o "$WORK/asm_t.elf" tests/asm_t.pg
chmod +x "$WORK/asm_t.elf"
AOUT=$("$WORK/asm_t.elf" || true)
echo "$AOUT" | sed 's/^/  /'
if ! echo "$AOUT" | grep -q 'after'; then
  echo "::error::内联汇编测试失败"
  exit 1
fi
echo "  OK"

# ---------- 2.7 内置源码（无 -I src / 无 import） ----------
echo
echo "== 内置源码（无 -I src / 无 import）=="
mkdir -p "$WORK/iso"
cat > "$WORK/iso/embed_t.pg" <<'EOF'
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
	if h == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" && bytes.to_str(pt) == "hi" && cr == 15 && got == 1 && out[0] == 42 && fv == 8.0 && host_ok && pu.ok && pu.port == 8443 && url.encode("a b") == "a%20b" && lp > 0 {
		os.print("EMBED_OK\n")
		return
	}
	os.print("EMBED_FAIL\n")
	os.exit(1)
}
EOF
( cd "$WORK/iso" && "$NEW_BIN" --target=linux -o "$WORK/iso/embed_t.elf" "$WORK/iso/embed_t.pg" )
chmod +x "$WORK/iso/embed_t.elf"
EOUT=$("$WORK/iso/embed_t.elf")
echo "  $EOUT"
if [ "$EOUT" != "EMBED_OK" ]; then
  echo "::error::内置源码无 import 测试失败"
  exit 1
fi
echo "  OK"

# ---------- 2.8 浮点 / X.509 / 并发与网络调度 ----------
echo
echo "== 浮点 / X.509 / 并发与网络调度测试 =="
for c in float_t x509_t co thread sched netpoll http_t tcp_proxy_t; do
  "$NEW_BIN" --target=linux -o "$WORK/$c.elf" "tests/$c.pg"
  chmod +x "$WORK/$c.elf"
  set +e
  COUT=$(timeout 30 "$WORK/$c.elf" 2>&1)
  CRC=$?
  set -e
  echo "  [$c] rc=$CRC $(echo "$COUT" | tail -1)"
  if [ "$CRC" -ne 0 ] || ! echo "$COUT" | grep -q 'fails=0'; then
    echo "::error::并发测试 $c 失败 (rc=$CRC)"
    echo "$COUT" | tail -20
    exit 1
  fi
done
echo "  OK"

# ---------- 2.9 动态库 .so 构建与 dlopen / FFI ----------
echo
echo "== 动态库 .so 构建与 dlopen / FFI =="
"$NEW_BIN" --target=linux --so -o "$WORK/libdll_lib.so" tests/dll_lib.pg
cp "$WORK/libdll_lib.so" "$WORK/libdll_lib_copy.so"
"$NEW_BIN" --target=linux -o "$WORK/dll_t.elf" tests/dll_t.pg
chmod +x "$WORK/dll_t.elf"
set +e
DLOUT=$(timeout 30 "$WORK/dll_t.elf" "$WORK/libdll_lib.so" "$WORK/libdll_lib_copy.so" 2>&1)
DLRC=$?
set -e
echo "  [so/dlopen] rc=$DLRC $(echo "$DLOUT" | tail -1)"
if [ "$DLRC" -ne 0 ] || ! echo "$DLOUT" | grep -q 'fails=0'; then
  echo "::error::动态库 .so / dlopen 测试失败 (rc=$DLRC)"
  echo "$DLOUT" | tail -20
  exit 1
fi
echo "  OK"

# ---------- 3. 网络 ----------
echo
echo "== 网络 http://baidu.com =="
"$NEW_BIN" --target=linux -I src -o "$WORK/http.elf" tests/h4.pg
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
