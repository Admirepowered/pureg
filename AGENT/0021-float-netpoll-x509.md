# 0021 — 真 IEEE-754 SSE2 浮点、调度器网络 poll 集成与系统证书链 / X.509 签名校验

## 背景

`v0.2.0` 之后 README 中还剩两项限制：
1. `float` 仍按整数路径截断；
2. 证书链 / X.509 签名校验缺失，以及网络 I/O 尚未接入 `conc.sched` 调度器。

本轮一次性在 Windows x64（PE32+）、Windows x86（PE32）与 Linux ELF64 三端全部补齐，同时保持 `--target=none`（QEMU 裸机）与三端纯自举 fixpoint。

---

## 一、真 IEEE-754 SSE2 `float`

- **位宽与存储**：x64 / Linux ELF64 为 64 位 IEEE-754 `double`（SSE2 `*sd`），x86-32 为 32 位 IEEE-754 `float`（SSE2 `*ss`）。值按位模式存放在通用寄存器 / 栈槽 / 结构体字段 / 数组元素中，运算时通过 `movq`/`movd` 在 GPR 与 `xmm0..xmm2` 之间切换，不改变函数调用约定、结构体布局与 `coSwitch` 协程切换。
- **精确编译期字面量解析**：[src/core/pgc.pg](../src/core/pgc.pg) 新增纯整数 15-bit-limb 十进制解析器 `flit_hi64`/`flit_lo64`/`flit_bits32`（round-to-nearest-even，涵盖规格数、次规格数与溢出），让 32 位 x86 编译器与 64 位编译器交叉编译时产出逐字节相同的 IEEE-754 常量。
- **跨平台 SSE2 运行时**：[src/arch/asm.pg](../src/arch/asm.pg) 新增全套 SSE2 标量编码（算术、NaN 语义严格的 `ucomisd/ss` 比较、`cvtsi2f`/`cvttf2si`、`sqrt`）；[src/arch/flt.pg](../src/arch/flt.pg) 提供跨三端的 `flt_emit_str_to_float` 与 `flt_emit_ftoa_into`（处理 `NaN`/`±Inf`/`±0`/定点与科学计数法，每次 `float.str()` 分配独立 48B 缓冲，线程安全）。
- **语言与标准库接入**：支持 `+ - * /`、一元 `-`、复合赋值 `+= -= *= /=`、混合 `int`/`float` 运算与比较、隐式 `int -> float` 提升（局部/全局/赋值/返回值/函数实参/数组字面量/`arr.push`）、`int.float()`、`float.int()`、`float.sqrt()`、`float.str()`、`string.toFloat()`、`sb.pushFloat()`、`sb.pushInt()`、`os.printFloat()` 与 `os.print`/`write`/`eprint` 浮点重载。
- 顺带修复了 [src/core/emit.pg](../src/core/emit.pg) 中 `string.sub`/`replaceAll`/`indexOf`/`contains`/`startsWith` 在接收者为表达式调用（如 `f.str().sub(0, 4)`）时寄存器被破坏的历史隐患。

---

## 二、网络 I/O 接入 `conc.sched`（`poll` netpoller）

- **新增 OS 原语**：在 [src/core/pgc.pg](../src/core/pgc.pg)、[src/plat/win/rt.pg](../src/plat/win/rt.pg) / [src/core/emit.pg](../src/core/emit.pg)（Winsock `WSAPoll`/`bind`/`listen`/`getsockname`/`accept`/`setsockopt`）和 [src/plat/linux/lrt.pg](../src/plat/linux/lrt.pg) / [src/plat/linux/emit_linux.pg](../src/plat/linux/emit_linux.pg)（Linux `SYS_POLL`/`SYS_BIND`/`SYS_LISTEN`/`SYS_GETSOCKNAME`/`SYS_ACCEPT`/`SYS_SETSOCKOPT`，裸机返回安全桩）中实现：
  - `os.pollFd(fd, events, timeout_ms)`：统一事件掩码（`1=READ`, `2=WRITE`, `4=ERR/HUP/NVAL`）
  - `os.listen(port)`（绑定 `127.0.0.1:port` + `SO_REUSEADDR`）、`os.localPort(fd)`、`os.accept(fd)`
- **调度器 netpoller**：[src/conc/sched.pg](../src/conc/sched.pg) 在 `worker_main` 中加入非阻塞 netpoll 轮询表（复用 `chan_park`/`chan_wake` 两阶段原子交接协议，避免任何唤醒竞争；空闲 worker 在有挂起 socket 时将 `futexWaitMs` 上限收敛到 5ms），公开：
  - `sched.POLL_READ` / `sched.POLL_WRITE` / `sched.POLL_ERR`
  - `sched.wait_fd` / `sched.wait_read` / `sched.wait_write` / `sched.recv` / `sched.accept` / `sched.netpoll_pending`
- [tests/netpoll.pg](../tests/netpoll.pg) 在 `sched.set_workers(1)` 单工作线程下同时挂起 3 条空闲 TCP 连接，验证计算任务不被阻塞、数据按到达顺序唤醒、超时与写就绪在三端均通过。

---

## 三、系统证书链 + X.509 / TLS 握手签名校验

- **系统根证书信任策略**：
  - **Windows（x64 / x86）**：[src/plat/win/rt_cert.pg](../src/plat/win/rt_cert.pg) 实现 `os.verifyCertChain(host, chain_sb)`，直接调用 `crypt32.dll`（`CertCreateCertificateContext` + `CertOpenStore(CERT_STORE_PROV_MEMORY)` + `CertAddEncodedCertificateToStore` + `CertGetCertificateChain` + `CertVerifyCertificateChainPolicy(CERT_CHAIN_POLICY_SSL)`），走系统根证书存储并原生校验证书链、有效期、主机名与 EKU。
  - **Linux（ELF64）**：`os.verifyCertChain` 返回 `-1`，[src/net/x509.pg](../src/net/x509.pg) 懒加载系统 CA PEM 束（`/etc/ssl/certs/ca-certificates.crt` 等，线程安全 CAS 初始化），以 PureG 完成 X.509 链、BasicConstraints、`pathLenConstraint`、Y2038 安全的 UTC 有效期（`(YYYYMMDD, HHMMSS)`）、RFC 6125 主机名/通配符/IPv4 SAN 匹配与整链签名校验。
- **密码学验签原语（32/64 位通用）**：
  - [src/net/rsa.pg](../src/net/rsa.pg)：15-bit-limb CIOS Montgomery 模幂（零大数除法、x86-32 不溢出）、RSASSA-PKCS1-v1_5（SHA-256/384/512）与 RSASSA-PSS（SHA-256/384/512 + MGF1）。
  - [src/net/p256.pg](../src/net/p256.pg)：新增 `ecdsa_verify_rs` 与 `ecdsa_verify_der`（含曲线点合法性检验 $y^2 \equiv x^3 - 3x + b \pmod p$ 与阶 $n$ 模运算）。
- **TLS 1.3 与 TLS 1.2 强校验**：
  - [src/net/tls.pg](../src/net/tls.pg)：默认校验证书链与主机名、校验 `CertificateVerify`（RSA-PSS-SHA256/384/512、ECDSA-P256-SHA256）与服务端 `Finished` HMAC；新增 `set_insecure(bool)` 与 `connect_to(addr_host, sni_host, port, rnd)`。
  - [src/net/tls12.pg](../src/net/tls12.pg)：支持 `0xC02F`（ECDHE-RSA）与 `0xC02B`（ECDHE-ECDSA），默认校验证书链与主机名、校验 `ServerKeyExchange` 签名与服务端 `Finished` verify_data，兼容 CCS 前可选 `NewSessionTicket`；新增 `set_insecure(bool)` 与 `connect_to(...)`。

---

## 四、自举基线推进与验收

- 随 SSE2 浮点、`rt_cert` 与新标准库纳入，编译器 ELF64 `.text` 达 ~1.15 MB，超出 `v0.1.8` 的旧 1 MB `.data` RVA 上限，因此在构建与 CI 脚本中将默认引导版本推进至已发布的 `v0.2.0`（2 MB `.data` RVA，剩余 ~900 KB 余量）。
- 重新生成 [src/core/embed.pg](../src/core/embed.pg)（39 文件），验证 `tools/gen-embed.py` 与 `tools/win/gen-embed.ps1 -ForcePurePs` 产出 SHA256 一致。
- 验证项：
  - `tests/float_t.pg`、`tests/netpoll.pg`、`tests/x509_t.pg` 在 Windows x64 / x86 / Linux ELF64 全通过；
  - 真实 HTTPS（TLS 1.2 `www.baidu.com` 与 TLS 1.3 `www.163.com`）在三端均通过系统证书链与握手签名校验，且错误主机名均被拒绝；
  - 三端从 `v0.2.0` 自举收敛到 fixpoint，全量回归与 `--target=none` QEMU 裸机测试通过。
