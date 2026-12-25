# 0019 — Windows x86 HTTPS 访问与编译器内置源码

**状态**：完成。Windows x86（PE32）已完整支持 TLS 1.3 / TLS 1.2 HTTPS 访问；构建编译器时自动将 `main.pg` 与 `src/` 下全部源码无损压缩并内嵌到 `src/core/embed.pg`；使用内置的 `src/` 网络及其他模块时无需传 `-I src`，也无需在用户源码中显式 `import`。

---

## 一、Windows x86 HTTPS 完善

此前 Windows x86 无法运行网络密码学与 HTTPS，有两个层面的原因：

### 1. 后端与运行时（`src/core/emit.pg`、`src/plat/win/rt.pg`）

- **移除共享路径里的 x64 专用寄存器 `R8`/`R9`**：`os.connect`、`os.send`、`os.recv`、`os.connectIP`、`os.sendBytes` 及 `rt_emit_connect`/`rt_emit_send`/`rt_emit_recv`/`rt_emit_poll` 统一改为使用低 8 个寄存器（`RCX`/`RDX`/`RSI`/`RDI`/`RBX`），避免在 32 位模式下编码出非法 REX 字节（`inc ecx/esp/ebp`）。
- **补齐 Windows `os.socketU` 与 `os.sendto`**（`ws2_32!sendto`），使 `net.dns` 的 UDP 查询回退路径在 Windows x86/x64 下同样可用。
- **修复 `rt_emit_time` 在 x86-32 下的实现**：读取完整 64 位 `FILETIME`（`[ft]` + `[ft+4]`），64 位无符号减去 `0x019DB1DE_D53E8000`（1601→1970 的 100ns 差值），再以 `div ecx`（10000000）得到准确 Unix 秒数。
- **修复 `.data` 布局重叠**：
  - `RT_POLLPFD` 从 `112` 迁到 `160`（x64 偏移 320），避开 `SLOT_RSP_SAVE2 (0xE8)` 与实参区 `256..319`。
  - `emit.global_base()` 迁到 `45056`（落在 `RT_SOCKADDR` / `RT_WSA` / `RT_RECVBUF` 之后），全局变量无论多少都不再覆盖网络缓冲；并在 `pe.pe_layout(img)` 之后同步更新 `a.base`。
- **修复两个顺带暴露的运行时缺陷**：
  - `rt_emit_itoa` 改为从 `buf+31` 起写并先补 NUL（原 `buf+40` 在 x86 上会落进 `RT_TMP1=56` 导致数字后出现乱码）。
  - `gen_arr_grow_bytes` 多分配 1 字节，避免 `sb.len() == sb.cap()` 时 `sb.str()` 写 NUL 越界。

### 2. 密码学与 TLS 协议栈 32/64 位通用化（`src/net/`）

- `sha256.pg`：末尾 64 位比特长度改用两个 `put32`（`n >>> 29` 与 `n << 3`），补齐 `tail` 至 64 字节。
- `sha512.pg`：64 位字全部拆成 `(hi32, lo32)` 对实现（16 位半字进位 `add64`、`rotr64`、`shr64`），SHA-384 / SHA-512 在 x86 与 x64 下结果完全一致。
- `gcm.pg`：GHASH 累加器与 `H` 改为 4 个 32 位字（替代 2 个 64 位字），长度块改用 `put32`。
- `x25519.pg`：从 10×26 位 limb 改为 20×13 位 limb（单次乘法累加 `< 20*2^26 = 1.34e9 < 2^31 - 1`），`decode`/`encode` 直接按字节流转换；同时修复原实现中 `add_fold` 进位回卷到 `a[0]` 而非 `a[1]` 的潜在缺陷。
- `p256.pg`：改为 32×8 位小端字节表示 + FIPS 186-4 D.2.3 Solinas 快速约减（`+5*P` 保证非负、算术右移传播带符号进位），32/64 位通用且速度较原逐位长除快约一个数量级。
- `tls.pg` / `tls12.pg`：
  - `make_nonce` 与 `seq_bytes` 不再使用 `>>> 32..56`（x86 移位计数按 mod 32 取模会污染高 4 字节）。
  - `bytes.parse_ip` 判定改为 `!= -1`（x86 有符号 32 位下高八位 `>= 128` 为负数）。
  - `tls.read_app` 循环跳过服务端握手后发送的 `NewSessionTicket` 等 post-handshake 握手记录（`REC_TYPE == 22`），修复对接 OpenSSL / 标准 TLS 1.3 服务端时 `http_get` 返回空串的问题。

---

## 二、构建编译器时内置源码与免导入加载

### 1. 无损打包（`tools/gen-embed.py`、`tools/win/gen-embed.ps1` → `src/core/embed.pg`）

- 构建脚本（`tools/win/build.ps1`、`tools/linux/build.sh`、`release/build-release.sh`）在自举前自动收集 `main.pg` 与 `src/` 下全部 `.pg`/`.pgs` 文件（排除生成的 `src/core/embed.pg`），按 POSIX 路径排序并统一 LF。
- 逐文件使用 UTF-8 字符边界安全的纯可打印 ASCII LZ77（转义符 `~` + 90 字符表）无损压缩：29 个文件共 481 KB 压到 215 KB（44.6%），并按 `<= 3500` 字节分片，保证旧版 v0.1.8 引导编译器也能编译。
- `tools/gen-embed.py` 与原生无 Python 依赖的 `tools/win/gen-embed.ps1` 算法一致，经实测产物 SHA256 逐字节相同。
- 为 `"src/core/embed.pg"` 本身提供最小桩，保证即使脱离仓库目录直接引用 `core.pgc` / `core.emit` 也不会缺模块。

### 2. 前端解析与自动按需加载（`src/core/pgc.pg`）

- `resolve_import` 保留磁盘优先（支持开发期本地修改与自举），新增第 6 级内置兜底（`@embed/src/...`），同时补全 `src/net/` 等子目录搜索。
- `load_module` 在处理完显式 `import` 后扫描当前模块 AST 中的 `ident.member`：若 `ident` 不是局部/参数/当前模块全局/结构体且命中 `embed.mod_path(ident)`，则自动按需加载对应内置 `src/` 模块及其传递依赖。
- 效果：独立编译器二进制放到任意空目录（无 `src/`、不传 `-I src`）下，无论是显式 `import net.tls` 还是完全不写 `import` 直接调用 `tls.connect` / `tls12.connect` / `dns.resolve` / `bytes.*` / `sha256.*` / `gcm.*` / `pasm.*` 等内置模块，均可直接编译通过；未被引用的模块不会被编进目标产物。

### 3. Linux 后端顺带修复（`src/arch/elf.pg`、`src/plat/linux/emit_linux.pg`）

- 当非裸机 ELF 的字符串常量池超过 64 KB（例如内嵌全量源码的编译器本体）时，在代码生成前通过 `elf.elf_set_data_rva(0x200000)` 将 `.data` RVA 抬高到 2 MB，避免 `.text` 超过旧的 1 MB 边界；普通程序与 `--target=none` 保持 1 MB 布局不变。
- 移除 `emit_linux.pg` 中 `string.eq()` 硬编码的 4096 字节截断上限（原上限会导致长度 ≥ 4096 的字符串字面量在 `lpool_find` 永远失配）。

---

## 三、验证

- **三端从 v0.1.8 引导自举到 fixpoint**（第 3 轮收敛），且 Windows 与 Linux 交叉产出三端逐字节一致：
  - Windows x64 (`pg-x64.exe`): 932352 字节
  - Windows x86 (`pg-x86.exe`): 628224 字节
  - Linux ELF64 (`pg-linux.elf`): 2195520 字节
- **x86 + x64 全量密码学与语言回归（不传 `-I src`）**：`lpi` / `asm_t` / `net_hash`（211 组 SHA-256/384/512）/ `net_aes`（70 组 GCM+篡改 / 70 组 HMAC / 40 组 AES）/ `sb` / `x25519_t` / `hkdf_t` / `p256_t` / `p256e` 全部通过。
- **独立临时目录（无 `src/`、无 `-I`、源码零 `import`）实测 Windows x86 HTTPS**：
  - TLS 1.3（X25519 + HKDF-SHA256 + AES-128-GCM）对接本地 Python TLS 1.3 服务端：`HTTP/1.1 200 OK`
  - TLS 1.2（P-256 + PRF-SHA256 + AES-128-GCM + DNS）对接 `https://www.baidu.com/`：`HTTP/1.1 200 OK`
- **Linux / QEMU / CI**：`tools/linux/build.sh --test`、QEMU `--target=none`、`release/ci-linux.sh`、`release/ci-windows.ps1` 全部通过。
