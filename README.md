# PureG

一个小型、静态类型、能编译自己的系统语言。**纯自举**：用上一版 Release 的二进制
引导源码反复自举到 fixpoint，不经过任何 C 引导链；原生后端直接生成
Windows PE32/PE32+、Linux ELF64 和裸机 ELF64，不依赖 gcc/ld 生成目标程序。

网络与密码学库（SHA-256/384/512、HMAC/HKDF、AES-128-GCM、X25519、P-256/ECDSA、RSA PKCS#1/PSS、X.509 系统证书链校验、DNS、TLS 1.2/1.3）与并发库（有栈协程 `co`、系统线程与同步原语 `sync`、通道 `chan`、集成 `poll` netpoller 的 Go 风格工作窃取调度器 `sched`）以及真 IEEE-754 SSE2 `float` 现已同时支持 Windows x86、Windows x64 与 Linux ELF64；编译器在构建时会内置 `main.pg` 与 `src/` 下全部源码，独立二进制编译引用网络/并发/标准库模块时无需传 `-I src`，也无需在源码中显式 `import`。

## 目标与目录

- `src/core/pgc.pg`：PureG 前端（词法/语法/类型检查）
- `src/core/emit.pg`：Windows 原生后端
- `src/plat/linux/emit_linux.pg`：Linux / 裸机（none）原生后端
- `src/arch/pasm.pg`：文本汇编器（`.pgs` 汇编源）
- `src/arch/`：x86/x64 与 SSE2 浮点编码（`asm.pg` / `flt.pg`）、PE/ELF 打包
- `src/plat/win/`、`src/plat/linux/`、`src/plat/none/`：无 libc 运行时、网络与 `crypt32` 证书链校验、线程/协程运行时片段
- `src/net/`：bytes、SHA-256/384/512、HMAC/HKDF、AES-128-GCM、X25519、P-256/ECDSA、RSA、X.509（系统根证书链校验）、DNS、TLS 1.2/1.3、统一 HTTP/HTTPS 客户端（`http` / `url`）、代理级 TCP 服务端与零分配转发（`tcp`）
- `src/conc/`：有栈协程（`co`）、系统线程与同步原语（`sync`）、Channel（`chan`）、集成 `poll` 网络轮询的 Go 风格协作式调度器（`sched`）
- `examples/`：网络与代理示例（`net_https.pg`、`net_http.pg`、`net_proxy.pg`、`net_dns.pg`、`NET.md`）
- `tests/`：语言、浮点、动态库（`dll_lib` / `dll_t`）、HTTP（`http_t`）、TCP 代理（`tcp_proxy_t`）、后端、网络、密码学、X.509 与并发/网络调度自检（含 `float_t` / `x509_t` / `co` / `thread` / `sched` / `netpoll`）
- `src/plat/none/boot-none.pgs`：裸机引导的 `.pgs` 汇编源

## 编译链

只有一条链：自身引导。引导编译器来自已有产物或 GitHub Release，
反复自举直到连续两代哈希相同（fixpoint）。

```text
引导二进制 --target=linux  main.pg  ->  gen1  ->  gen2  ->  ... 直到 genN == genN+1
```

目标（一次编译可产任意端）：

```text
main.pg --target=x86          -> PE32 (.exe)
main.pg --target=x64          -> PE32+ (.exe)
main.pg --target=x86 --dll    -> PE32 动态库 (.dll，含 .edata + .reloc)
main.pg --target=x64 --dll    -> PE32+ 动态库 (.dll，纯 RIP-relative PIC + .edata)
main.pg --target=linux        -> ELF64 (静态或按需动态可执行文件)
main.pg --target=linux --so   -> ELF64 共享库 (.so，ET_DYN 纯 PIC + DT_INIT)
main.pg --target=none         -> 裸机 ELF64（QEMU PVH 引导，串口输出）
.pgs                          -> 扁平机器码（纯 PureG 文本汇编器 pasm 汇编）
```

`.pgs` 汇编文件示例：`src/plat/none/boot-none.pgs`（裸机引导代码就是它汇编出来的）。

## 快速开始

```powershell
pwsh build.ps1 -Test        # 自动取引导二进制（已有 build/pg-x64.exe 或从 Release 下载）
build\pg.exe --target=x64 -o out.exe examples/main.pg
build\pg.exe --target=x64 --dll -o mylib.dll tests/dll_lib.pg
```

```bash
./tools/linux/build.sh --test
build/pg-linux.elf --target=linux -o out.elf examples/main.pg
build/pg-linux.elf --target=linux --so -o libmylib.so tests/dll_lib.pg
./tools/linux/test-none.sh build/pg-linux.elf   # 裸机目标：编译 + QEMU 启动验证
# .pgs 汇编：
build/pg-linux.elf src/plat/none/boot-none.pgs --base=0x101000 -o boot.bin
```

目标程序的运行时由后端直接发射；Windows 网络使用 Winsock/Bcrypt/kernel32，Linux 使用直接 syscall。

## 语言与内建 API

支持 `int`、`float`、`string`、`bool`、`void`、动态数组 `T[:]` 和字节缓冲 `sb`；支持结构体、模块、循环、数组和字符串方法。位移包括算术右移 `>>` 与逻辑右移 `>>>`。

常用内建：

```text
os.print / printInt / printFloat / write / eprint
os.readFile / writeFile / exists / run / argc / arg / exit
os.sb / recvByte / getHostByName / connectIP / sendBytes / poll / pollFd
os.socket / connect / connectTimeout / listen / listenIP / localPort / accept
os.peerIP / peerPort / shutdown / setNoDelay / send / sendRecvBuf / recv / recvbuf / close
os.verifyCertChain / rand / time / socketU / sendto
os.addr / handleOf / arrayAt / load / store
os.atomicAdd / atomicXchg / atomicCas / futexWait / futexWaitMs / futexWake
os.tcb / threadId / sleepMs / nowMs / cpuCount / threadStart / threadJoin
os.callFn / coInit / coSwitch / coFree
os.dlopen / dlsym / dlclose / loadLibrary / getProcAddress / freeLibrary / call / cstr
```

函数名或 `mod.fn` 可直接作为表达式求值为 `int` 函数地址，配合 `co.create`、`sync.thread_start`、`sched.go` 使用。

`sb.at(i)`、`sb.set(i, byte)` 可读写单个字节。`src/net/bytes.pg` 的多字节编码使用大端序。

### 内联汇编

`.pg` 里可以嵌 `asm { ... }`，内容是 `.pgs` 汇编语法，编译到该语句时由
`arch/pasm.pg` 现场汇编并插入机器码：

```pureg
fn void main(){
    asm {
        mov eax, 0x1234
        nop
    }
}
```

x64/ELF64 保留完整 64 位 `int`；x86 目标按 32 位机器整数截断。完整语法见 [SPEC.md](SPEC.md)。

## 自举验收

CI（`release/ci-linux.sh` / `release/ci-windows.ps1`）与
`tools/linux/build.sh --test` / `tools/win/build.ps1 -Test` 都验证：
三端自举到 fixpoint，以及 `i64`、`lpi`、`sb`、x25519/HKDF/P-256 等回归。
`tools/linux/test-none.sh` 用 QEMU 跑裸机目标。

## 当前状态与限制

- ✅ x64 PE32+、x86 PE32、Linux ELF64 三端自举到 fixpoint
- ✅ 裸机目标 `--target=none`（PVH ELF64，QEMU 可跑）
- ✅ `.pgs` 文本汇编器（`arch/pasm.pg`）与内联汇编 `asm { ... }`
- ✅ 构建时内置编译器及 `src/` 全部源码，内置网络与标准库模块无需 `-I src` 或显式 `import`
- ✅ Windows x86 / x64 与 Linux 全端网络原语、SHA-256/384/512、HMAC/HKDF、AES-128-GCM、X25519、P-256/ECDSA、RSA、X.509 系统证书链、TLS 1.2 / TLS 1.3 完整签名校验，统一 `url` / `http` 客户端，以及代理级 `tcp` 服务端与零堆分配中继（支持 `0.0.0.0`、超时建连、半关闭、`TCP_NODELAY`、Linux `MSG_NOSIGNAL`，内置 HTTP/CONNECT/SOCKS5 代理示例 `examples/net_proxy.pg`）
- ✅ Windows x86 / x64 与 Linux 全端有栈协程（`co`）、1:1 系统线程与同步原语（`sync`）、Channel（`chan`）及集成 `poll` 网络 I/O 轮询的 Go 风格工作窃取调度器（`sched`）
- ✅ 真 IEEE-754 SSE2 `float`（x64 / Linux 64 位 double，x86 32 位 float；精确十进制字面量、四则/比较/NaN/Inf、隐式 `int -> float` 提升与 `sqrt`/`str`/`toFloat`）
- ✅ Windows x86 / x64 `.dll` 与 Linux ELF64 `.so` 动态库原生构建（`--shared` / `--dll` / `--so`，自动导出入口模块 `public fn`），以及 `os.dlopen`/`loadLibrary`、`dlsym`/`getProcAddress`、`dlclose`/`freeLibrary`、`os.call`（0..6 参 FFI）与 `os.cstr`，支持互调 PureG 动态库、系统库（`kernel32.dll` / `libc.so.6`）与 C/Python（`ctypes`）宿主
