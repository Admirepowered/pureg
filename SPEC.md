# PureG 语言规范 v1.0

PureG 是一门静态类型、C 风格语法的小型系统语言。设计目标是纯自举：用上一版编译器编译自身，不依赖 C 引导链，并能编译自身。

---

## 1. 词法

| 类别 | 形式 |
|---|---|
| 标识符 | `[A-Za-z_][A-Za-z0-9_]*` |
| 整数 | 十进制或 `0x` 十六进制；语义按目标位宽回绕 |
| 浮点 | `[0-9]+\.[0-9]+` / `[0-9]+[eE][+-]?[0-9]+` |
| 字符串 | `"..."`，支持 `\" \\ \n \t \r \0` |
| 注释 | `//` 行注释、`/* */` 块注释 |
| 关键字 | `import public fn let var if else while break continue return true false void int float string bool struct` |
| 运算符 | `+ - * / % = == != < <= > >= && || ! . , ( ) { } [ ] [:] ++ -- += -= & | ^ << >> >>>` |

`[:]` 是数组类型后缀，例如 `int[:]`。

---

## 2. 类型与目标位宽

```text
int       目标机器字宽的有符号整数
float     目标机器字宽的 IEEE-754 浮点（x64/ELF64 为 64 位 double，x86 为 32 位 float，SSE2 实现）
string    NUL 结尾的不可变字节串
bool      布尔
void      无返回值
T[:]      动态数组，T 为元素类型
sb        字节缓冲，支持二进制数据
```

x64 PE32+ 与 ELF64 的 `int` 为 64 位、`float` 为 64 位 IEEE-754 双精度；x86 PE32 的 `int` 为 32 位、`float` 为 32 位 IEEE-754 单精度。支持 `int -> float` 隐式提升、`int.float()`、`float.int()`、`float.sqrt()`、`float.str()`、`string.toFloat()` 与 `sb.pushFloat()`。
网络和密码学库已全面适配 32 位与 64 位目标（Windows x86 / x64 与 Linux ELF64 均可运行）。数组是引用类型，结构体和整数按值语义由后端实现。

---

## 3. 模块、内建模块与可见性

一个文件就是一个模块，文件名去掉 `.pg` 即模块名。模块内的顶层 `fn` 需 `public` 才能被其它模块 `import` 后使用。点号表示目录层级，例如 `import arch.asm`。

内建 `os` API 包括：

```text
print / printInt / printFloat / printChar / write / eprint
readFile / writeFile / exists / run / argc / arg / exit / now / time / rand
sb / socket / connect / connectTimeout / listen / listenIP / localPort / accept
peerIP / peerPort / shutdown / setNoDelay / send / sendRecvBuf / recv / recvbuf / close
recvByte / getHostByName / connectIP / sendBytes / poll / pollFd / verifyCertChain
socketU / sendto
addr / handleOf / arrayAt / load / store
atomicAdd / atomicXchg / atomicCas / futexWait / futexWaitMs / futexWake
tcb / threadId / sleepMs / nowMs / cpuCount / threadStart / threadJoin
callFn / coInit / coSwitch / coFree
dlopen / dlsym / dlclose / loadLibrary / getProcAddress / freeLibrary / call / cstr
```

动态库与 FFI 说明：
- 传入 `--shared` / `--dll` / `--so`（或 `-o` 以 `.dll`/`.so` 结尾）将入口模块中的全部 `public fn` 导出为原生动态库（Windows PE32/PE32+ DLL 或 Linux `ET_DYN` `.so`），`main()` 可省略。
- `os.dlopen` / `os.loadLibrary` 加载动态库返回句柄（失败返回 `0`）；`os.dlsym` / `os.getProcAddress` 解析导出符号地址（未找到返回 `0`）；`os.dlclose` 返回 `0` 表示成功、`-1` 表示失败；`os.freeLibrary` 按 Win32 `BOOL` 约定返回非 `0` 表示成功、`0` 表示失败。
- `os.call(addr, a1..aN)` 支持 0..6 个整型/指针/字符串参数，自动按目标 ABI（Win64 / Win32 cdecl+stdcall / Linux SysV AMD64）传参并保持 16 字节栈对齐；`os.cstr(ptr)` 将外部 C 函数返回的 `char*` 零拷贝转为 `string`（若指向库内静态段，须在卸载库前使用或拷贝）。

裸机目标（`--target=none`）不提供线程与协程，并发内建统一返回 0。

`os.print` 在 C 运行时带换行；原生后端保留历史上的不换行行为。`os.write` 不换行。

---

## 4. 声明、语句与表达式

```text
let x = 1
var y = 1
var z: int = 0
var a: int[:] = []

if cond { ... } else { ... }
while cond { ... }
break
continue
return expr
```

表达式优先级从低到高：`||`、`&&`、比较、`+ -`、`* / %`、位运算与移位、一元运算、调用/字段/下标。
`>>` 是算术右移，`>>>` 是逻辑右移。数组下标为 `a[i]`。

函数地址表达式：裸函数名 `f` 或跨模块函数 `mod.f` 作为值使用时求值为 `int`（函数代码地址，只读，不可赋值），可用于 `co.create`、`sync.thread_start`、`sched.go` 与 `os.callFn`。

内联汇编语句：

```
asm {
    mov eax, 0x1234
    nop
}
```

花括号内是 `.pgs` 汇编语法（`src/arch/pasm.pg`），在生成到该语句时由编译器
现场汇编并插入当前代码流。标签和相对跳转以当前代码地址为基址；
寄存器/栈由程序员自行保证（编译器不会分析你的 asm 块）。

字节缓冲方法：`b.push(x)`、`b.pushInt(x)`、`b.pushFloat(x)`、`b.pushChar(x)`、`b.len()`、`b.at(i)`、`b.set(i, x)`、`b.str()`、`b.clear()`。
`b.at` 越界返回 0，`b.set` 越界忽略；字节值写入低 8 位。

---

## 5. 编译器项目结构、密码学库与并发库

```text
src/core/pgc.pg       PureG 前端（词法/语法/类型检查）
src/core/emit.pg      Windows 原生后端
src/plat/win/         Windows 无 libc 运行时、网络、crypt32 证书链校验与并发原语（rt.pg / rt_conc.pg / rt_cert.pg）
src/plat/linux/       Linux / 裸机（none）原生后端与运行时（emit_linux.pg / lrt.pg / lrt_conc.pg）
src/plat/none/        裸机引导源（boot-none.pgs）与内嵌模块
src/arch/             指令、SSE2 浮点（flt.pg）、PE、ELF 编码器、文本汇编器 pasm（.pgs，也用于 asm{} 内联汇编）
src/net/              bytes、SHA-256/384/512、HMAC/HKDF、AES-128-GCM、X25519、P-256/ECDSA、RSA、X.509、DNS、TLS 1.2/1.3、统一 HTTP/HTTPS 客户端（http / url）、代理级 TCP 工具（tcp）
src/conc/             有栈协程（co）、系统线程与同步原语（sync）、通道（chan）、集成 poll netpoller 的协作式调度器（sched）
```

`src/net/bytes.pg` 提供字节数组、大小端读写、切片、拼接、比较和 hex 工具。
SHA-2 遵循 FIPS 180-4；HMAC 遵循 FIPS 198-1；TLS PRF 使用 RFC 5246 的 P_SHA256；
AES-128 遵循 FIPS 197；GCM 遵循 NIST SP 800-38D；X25519 / P-256 / RSA / X.509 与 TLS 1.3 / TLS 1.2 支持 x86、x64 与 Linux ELF64 目标，默认通过系统根证书库（Windows `crypt32.dll` / Linux 系统 CA PEM 束）校验证书链、主机名及握手签名（`CertificateVerify` / `ServerKeyExchange` / `Finished`）。上层内置 `url` / `http` 客户端自动按 URL 协商 HTTP 或 HTTPS（优先 TLS 1.3，遇仅 1.2 站点自动回退 TLS 1.2），提供 `url.get`/`post`/`post_json`/`post_form`/`put`/`patch`/`delete`/`head`/`options`/`new_request`/`add_header`/`send` 与全局/单次跳过证书校验（`url.set_insecure(true)` / `req.insecure = true`）。
`src/conc/` 提供 `co`（`create`/`resume`/`yield`/`status`/`destroy`）、`sync`（`thread_start`/`thread_join`/`mutex_*`/`cond_*`/`sem_*`/`once_*`/`wg_*`）、`chan`（`make`/`send`/`recv`/`try_send`/`try_recv`/`close`）与 `sched`（`go`/`yield`/`sleep_ms`/`wait_fd`/`wait_read`/`wait_write`/`recv`/`accept`/`wait_all`/`set_workers`），三端一致且协作式调度。编译器构建时会内嵌 `src/` 全部源码，用户程序可直接调用内置模块而无需 `-I src` 或显式 `import`。

---

## 6. 自举验收

引导编译器来自上一版 Release 的二进制（不再有 C 引导链）；x86、x64、Linux 三端分别自举到 fixpoint（连续两代哈希相同）。网络冒烟、浮点、动态库、HTTP、TCP 代理、密码学向量、X.509 与并发/网络调度测试见 `tests/float_t.pg`、`tests/dll_lib.pg`、`tests/dll_t.pg`、`tests/http_t.pg`、`tests/tcp_proxy_t.pg`、`tests/netprim.pg`、`tests/net_hash.pg`、`tests/net_aes.pg`、`tests/x509_t.pg`、`tests/co.pg`、`tests/thread.pg`、`tests/sched.pg`、`tests/netpoll.pg`。
