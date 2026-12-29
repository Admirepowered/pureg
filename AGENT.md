# AGENT.md — PureG 开发指南

> 本文件随项目演进持续更新。每轮实质变更记录在 [AGENT/](AGENT/) 目录下的独立 md 文件中，
> 命名格式 `AGENT/NNNN-<slug>.md`，编号递增。

---

## 项目是什么

PureG 是一门小型静态类型语言。只有一条编译链：**纯自举**。引导编译器来自上一版 Release 的二进制，反复自举到 fixpoint；C 引导链（`src/boot/pg0.c`、`runtime/pg_runtime.h`）已删除，只在 git 历史里。

| 链 | 输入 | 输出 | 依赖外部工具链？ |
|---|---|---|---|
| 自举 | 任意 `.pg` | Windows PE32/PE32+（`.exe`/`.dll`）、Linux ELF64（可执/`.so`）、裸机 ELF64 | **不需要**，纯手写机器码 |
| 汇编 | `.pgs` | 扁平机器码（`arch/pasm.pg` 文本汇编器） | **不需要** |

`pg.exe` 自己拼 x86 指令、PE/ELF 头和运行时，不依赖 CRT。网络密码学库与并发库（有栈协程 `conc.co`、1:1 系统线程与同步原语 `conc.sync`、通道 `conc.chan`、工作窃取调度器 `conc.sched`）同时支持 x64、x86（PE32）与 Linux ELF64；编译器构建时会将 `main.pg` 与 `src/` 下全部源码内置，编译时使用内置模块无需 `-I src`，也不必显式 `import`。

---

## 目录职责

```
main.pg                 ★ 编译器入口（驱动 + 前端 + 目标选择）
src/core/pgc.pg         PureG 前端：词法/语法/类型检查与内置模块自动加载
src/core/embed.pg       构建时自动生成的内置源码库（main.pg + src/**）
src/core/emit.pg        Windows PE32/PE32+ 原生后端
src/arch/asm.pg         x86/x64、SSE2 标量浮点与 PIC/重定位指令编码器
src/arch/flt.pg         跨三端 SSE2 浮点运行时片段（str_to_float / ftoa）
src/arch/pe.pg          PE 文件布局、导入表、导出表（.edata）与基址重定位（.reloc）
src/arch/elf.pg         ELF64 打包器（静态 EXEC、动态 dlopen EXEC、ET_DYN .so、裸机 PVH）
src/arch/pasm.pg        .pgs 文本汇编器
src/plat/win/rt.pg      Windows 无 libc 运行时与网络原语（栈/TCB 线程安全）
src/plat/win/rt_conc.pg Windows 线程、协程、原子、futex 运行时片段
src/plat/win/rt_cert.pg Windows crypt32.dll 系统证书链校验片段
src/plat/linux/lrt.pg   Linux syscall 运行时、TCP/UDP/poll（栈/TCB/分配器锁线程安全）
src/plat/linux/lrt_conc.pg  Linux clone/futex/mmap 线程与协程运行时片段
src/plat/linux/emit_linux.pg  Linux / none 原生代码生成
src/plat/none/          裸机目标：boot-none.pgs + bootsrc.pg
src/net/                 bytes、SHA-256/384/512、HMAC/HKDF、AES-GCM、X25519、P-256/ECDSA、RSA、X.509（系统根证书链校验）、DNS、TLS 1.2/1.3、统一 HTTP/HTTPS 客户端（http / url）、代理级 TCP 服务端与零分配转发（tcp）
src/conc/                并发标准库：co（有栈协程）、sync（线程/同步原语）、chan（通道）、sched（集成 poll netpoller 的协作式调度器）
examples/                示例程序与模块（含 net_https / net_http / net_proxy / net_dns 与 NET.md）
tests/                    语言、浮点、动态库、HTTP、TCP 代理、后端、网络、密码学、X.509 与并发/网络调度自检（含 float_t / dll_lib / dll_t / http_t / tcp_proxy_t / x509_t / co / thread / sched / netpoll）
tools/win/               Windows 构建脚本与开发工具
tools/linux/             Linux/POSIX 构建脚本
build.ps1                根目录薄入口，转发到 tools/win/build.ps1
```

**根目录只有一个 `.pg` 文件：`main.pg`，它就是编译器。**
```

---

## 构建

```powershell
pwsh build.ps1 -Test      # 完整构建 + fixpoint + 测试
```

产物按目标区分：

| 产物 | 说明 |
|---|---|
| `build/pg-x86.exe` | 原生 PE32 编译器 |
| `build/pg-x64.exe` / `build/pg.exe` | 原生 PE32+ 编译器 |
| `build/pg-linux.elf` | 原生 ELF64 编译器（WSL/Linux 中运行） |

三端各自自举到 fixpoint（连续两代 SHA256 相同）是验收条件。

---

## 关键设计约束（改动前必读）

### 1. 编译器输出必须逐字节确定（fixpoint 的前提）

模块按 import 的后序 DFS、函数按声明顺序、无哈希遍历、无时间戳。
任何非确定性都会让 fixpoint 失败。

### 2. Phase B 的节布局

`.data` 的基址保持 RVA `0x1000`，`.idata` 默认从 RVA `0x4000` 开始，`.text`
默认从 RVA `0x5000` 开始；当 `.data` 超过预留空间时，`pe_layout()` 会按节对齐
把 `.idata/.text` 顺延。代码生成必须使用布局计算后的 `data_rva/idata_rva/text_rva`，
不能再写死旧的 `0x2000/0x3000`。Linux ELF64 则使用独立的 ELF 布局和固定数据区。

原因：绝对地址在代码生成期必须对应最终布局；动态顺延解决了全局表、接收缓冲和
网络运行时扩大后覆盖 `.idata/.text` 的问题。

### 2.5 跨模块常量必须写 `mod.NAME`（**已踩坑两次**）

`src/rt.pg` 引用 `src/emit.pg` 的 `ARR_DATA_OFF` 而没 import → 解析成 0。
`src/emit.pg` 引用 `src/rt.pg` 的 `RT_SCRATCH` 而漏写 `rt.` 前缀 → 解析成 0，
导致 `rt_slot(0)` 命中 `RT_STDOUT`，每次数组扩容都把 stdout 句柄写成 cap 值，
表现为「程序能跑但什么都不打印」。

**规则：跨模块引用任何全局常量/变量必须写 `mod.NAME`。**
裸名找不到时**静默变 0 且不报错**，是本项目最难查的一类 bug。

全库自查：
```powershell
Select-String -Path lib\*.pg -Pattern '\bRT_[A-Z0-9_]+' |
  Where-Object { $_.Line -notmatch 'rt\.RT_' }
```

### 2.6 `mov_rr` 第二参数是寄存器号，不是立即数

```pureg
asm.mov_rr(a, asm.RDI, 0)     // 错：0 == RAX，生成 mov edi,eax
asm.mov_ri(a, asm.RDI, 0)     // 对
```

`lea` 取地址、`mov_rm` 读值，也不能混用。

### 3. Phase B 的寄存器约定

- PE32：cdecl/栈参数，返回值 `eax`；字节写入只能使用 `al/cl/dl/bl`。
- PE32+：Windows x64 ABI，前 4 个参数在 `rcx/rdx/r8/r9`，其余在 shadow-space
  之后的栈上；`mov_imm64`、REX.W 和 `sext_rax` 必须成套使用。
- ELF64：Linux SysV ABI，前 6 个参数在 `rdi/rsi/rdx/rcx/r8/r9`，第 7 个起在
  `[rbp+16]` 等栈槽；调用方按源码顺序压栈后，函数端需反向定位。
- x64 的 `int`/指针/数组元素按 64 位代码生成；x86 仅保留 32 位兼容目标。
- 表达式中间值通常压栈或放临时槽；每个运行时片段必须严格栈平衡。

### 3.5 栈帧大小必须按函数实际局部槽数分配

`gen_function` 曾写死 `sub esp, 256`（64 槽）。而 `slot_add` 是**函数级作用域且不重用槽位**，
每个 `var`（含嵌套 if 块内的）各占 4 字节。

`gen_expr` 有 89 个 var = 356 字节 → 局部槽 `[ebp-356]` 落在 `esp` 之下，
被后续 `call` 压入的返回地址覆盖。**症状不是崩溃，而是「生成的代码随机丢几条指令」。**

Windows 后端按 AST 估算槽位并保留余量；Linux 后端为复杂网络/密码学表达式保留 64KB 固定帧。
新增 `gen_*` 函数时仍必须检查临时槽是否成对 mark/release。

### 4. 入口桩不能"掉"进函数体

`.text` 布局必须是 `[常量池][入口桩][函数体...]`，入口桩末尾是
`call main; mov eax,0; call ExitProcess`，绝不能顺延执行到函数体，
否则函数体的 `ret` 会弹出加载器没压过的地址。

### 4.5 每个 `emit_*` 运行时片段必须栈平衡

`rt_emit_substr` 曾压 4 个寄存器只弹 2 个。单独用看不出问题，
嵌进 `arr.push(sub(...))` 时立刻崩溃（因为 push 需要在栈上暂存句柄）。
写这类片段时把 push/pop 成对列出来核对。

### 5. 全局变量必须在 `.data` 里显式分配槽位

`GLOBALS` 表由 `build` 在代码生成前填充。裸标识符查找顺序是
**局部槽 → 当前模块同名全局 → 当前模块函数地址（`f_<mod>.<name>`）**，跨模块用 `mod.GLOBAL` / `mod.fn`。

### 6. 线程安全与 TCB 约束（并发改动必读）

- **禁止在 `.data` 中放「每调用/每线程」临时槽**：`win_call*` / `rt_emit_alloc` 对齐 `rsp` 时原 `rsp` 保存在新建栈帧顶部；`printInt` / `rand` / `time` / `poll` / `connect` / `sendto` / `WSAStartup` 缓冲均放在栈上；`itoa` 与 `os.recv` 缓冲放在每线程 512 字节 TCB 内（Windows 通过 TEB TLS 槽，Linux 通过 `fs:[0]`）。
- **TCB 布局三端一致**：`+0 SELF`、`+8 ROOTSP`、`+16 CUR`（当前协程）、`+24 FN`、`+32 ARG`、`+40 HANDLE/TID`、`+48 DONE`、`+56 WORKER`、`+64 STACK`、`+72 RECVBUF`、`+80 NUMBUF`、`+144 TMP`、`+176 SOCKADDR`、`+208 TASK`（当前 `sched` 任务）。
- **协程切换保存全部通用寄存器**：PureG 生成的函数不遵守 callee-saved 约定，会任意修改 `rbx`/`rsi`/`rdi`/`r8..r15`，因此 `os.coSwitch` 必须全量压栈保存并恢复。
- **Linux `clone` 必须使用 `CLONE_PARENT_SETTID | CLONE_CHILD_SETTID | CLONE_CHILD_CLEARTID`**：由内核负责写入和清零 `TCB_TID`，禁止父线程事后回写（否则短命线程先退出会导致 `threadJoin` 永久死锁）；且 `threadJoin` 等待 `TCB_TID` 时**必须使用非 private 的 `FUTEX_WAIT (0)`**（内核 `mm_release()` 发的是非 private `FUTEX_WAKE`，与 `FUTEX_WAIT_PRIVATE` 哈希键不匹配，会在真实 Linux 内核上永久死锁）。

### 7. 新增 `os.*` 内建的四处落点

新增任何 `os.<name>` 内建时，必须同步更新以下四处：
1. `src/core/pgc.pg` 的 `builtin_os_ret` 登记返回类型；
2. Windows 后端：`src/core/emit.pg`（`gen_call` / `gen_conc_call`）+ `src/plat/win/rt*.pg`；
3. Linux 后端：`src/plat/linux/emit_linux.pg`（`lgen_call` / `lgen_conc_call`）+ `src/plat/linux/lrt*.pg`；
4. 裸机模式（`--target=none`，`LBARE` / `LRT_BARE`）：显式返回 0 或安全桩，避免发射依赖 OS 的 syscall。

---

## 已知技术债

按风险从高到低排列。**新增已知问题时必须在此登记。**

### TD-7 调度器协作式切换与阻塞网络 I/O（已补齐 netpoller）

`conc.sched` 为协作式调度（无抢占），网络 I/O 现已通过 `os.pollFd` 接入调度器 netpoller（`sched.wait_fd` / `wait_read` / `wait_write` / `recv` / `accept`，见 [0021](AGENT/0021-float-netpoll-x509.md)）。任务内直接调用同步 `sync.mutex_*` 或原生阻塞 `os.recv` 仍会占用工作线程，应优先使用 `chan` 与 `sched.*`。

### TD-8 Windows 协程栈固定提交（低风险）

Windows 协程/任务栈当前为预留（x64 1MB / x86 512KB）+ 顶部固定提交（x64 256KB / x86 128KB）+ `PAGE_GUARD` 溢出检测，触发保护页时进程以 `0x80000001` 退出，尚不支持 VEH 动态扩展提交区。

### TD-9 Futex 低 32 位比较约束（低风险）

Windows `WaitOnAddress(..., 4, ...)` 与 Linux `futex` 均只比较低 32 位，因此基于 futex 的同步状态/计数须保持在 `[0, 2^31)` 内（`src/conc/` 内部已保证）。

### TD-6 网络与密码学库 32 位兼容（已修复）

原 `src/net` 与 Windows 网络原语仅支持 64 位目标；现已完成 x86-32 适配（见 [0019](AGENT/0019-x86-https-and-embed-src.md)），Windows x86 / x64 与 Linux 均可运行 SHA-256/384/512、AES-GCM、X25519、P-256 及 TLS 1.2/1.3 HTTPS。

### TD-0 结构体字段必须递归初始化（已修复，留档警示）

`Type.new()` 曾只给数组字段分配空数组句柄，结构体类型字段留 0（空指针）。
`fa.kids.items.push(x)` 直接解引用空指针。

已修复：抽出 `gen_struct_new` 递归构造。**新增复合类型字段时，
必须同步检查 `Type.new()` 的初始化逻辑。**

### TD-1 数组扩容后旧句柄失效（**已修复**）

**现象**：`items.push(x)` 触发扩容时，`gen_arr_grow` 会 `HeapAlloc` 新块并
把旧数据拷过去，返回新句柄。但调用方变量（如 `items`）仍指向**旧块**，
后续所有读写都落到已废弃的内存上。

**已修复**：改为「固定头 + 可搬移数据」。句柄指向永不移位的头
`[len][cap][data_ptr]`，扩容只替换 `data_ptr`。
验收：10000 元素跨多次扩容，读写全部正确。

保留原始分析供参考：

**为什么没修**：两个正经修法成本都高。

| 方案 | 代价 |
|---|---|
| 固定头 + 可搬移数据（头在堆上稳定，头内存 data 指针） | 所有数组访问多一次间接寻址，`gen_index`/`push`/`len` 全要改 |
| 句柄即指针，扩容时要求调用方回写 | 需要改动调用约定的返回值语义，`arr.push()` 不再能当语句丢弃 |

**风险场景**（未来一定会遇到）：

- 单个数组元素数 > 4096（例如解析大文件的行索引、收集所有 token）
- 递归深度 × 数组分配量放大（`pgc` 自己就有 `toks`、`mods`、`fns` 等多张表）
- 用户写 `while` 循环收集数据的程序，很容易突破 4096

**触发后的表现**：不崩溃，但**读到旧数据 / 写入丢失**，是最难查的一类 bug。

**建议修复顺序**：先做「固定头 + 可搬移数据」——把数组改成
`struct { int[:] data }` 的句柄语义，头本身不移动。改动集中在
`ARR_*` 常量与 `gen_arr_*` 三个函数，后端其余部分不用动。

### TD-2 无内存回收（中风险）

`HeapAlloc` 只借不还。编译器是短命批处理进程无所谓，但用户程序如果长时间
运行 + 循环里分配字符串，会持续增长。**当前不做 GC，明确接受。**

### TD-3 float 按整数截断（已修复）

三端现已改为真 IEEE-754 SSE2 浮点（x64 / ELF64 64 位 `double`，x86 32 位 `float`，见 [0021](AGENT/0021-float-netpoll-x509.md)）。

### TD-4 trim/replaceAll/substr 返回堆内存（低风险）

每次都 `HeapAlloc` 新串，不释放。配合 TD-2，长循环里拼接字符串会涨内存。

### TD-5 字符串比较是逐字节线性扫描（低风险）

`==` 走 `rt_emit_streq`，O(n)。没有长度前缀，所以必须先扫到 NUL。

---

## 系统调用：实测结论

32 位 Windows 的用户态→内核入口是 `int 0x2E`，参数契约 `eax=服务号、edx=指向栈上参数数组`。

**本机（Win11 x64 + WOW64）实测**：

- 无参数调用能进内核并返回 `STATUS_SUCCESS`
- 任何带指针参数的调用都会 `0xC0000005`

原因：WOW64 把 32 位 `int 0x2E` 转成 64 位调用，参数契约与原生 x86 不同。

**因此当前策略**：

| 阶段 | 系统调用 |
|---|---|
| x86-32（当前） | kernel32 导入 —— 稳定、已验证 |
| x64（计划） | 原生 `syscall` + 版本化 SSDT 表 |

索引表与探测代码保留在 `src/ntsys.pg`，x64 阶段复用。

---

## 调试方法论（这个项目踩过的坑总结）

1. **不要相信 PowerShell 的 `%ERRORLEVEL%`**——`cmd /c "prog & echo %ERRORLEVEL%"` 会提前展开。
   用 `Start-Process -PassThru` 读 `.ExitCode`。

2. **PE 崩溃先看退出码**：
   - `0xC0000005` → 访问冲突（越界/空指针/未映射页）
   - `0xC0000135` → DLL NOT FOUND（导入表 dll 名错）
   - `0xC0000139` → ENTRYPOINT_NOT FOUND（INT/IAT 指向错误）
   - "不是有效的 Win32 应用程序" → PE 头结构错误

3. **`objdump -D -b binary -m i386 --adjust-vma=<rva>`** 是验证生成代码的主要手段。
   先算出节的 raw 偏移，dump 出来再反汇编，逐条对照预期。

4. **Python `struct` 手工解析 PE** 比任何工具都快：
   ```python
   lf = struct.unpack_from('<I', d, 0x3c)[0]
   opt = lf + 24
   ```
   用来验证字段偏移、节表、导入链。

5. **探针法定位编译器崩溃**：在后端目标函数里插 `os.eprint("[marker]")`，
   重新编译后跑，看最后一个打印的 marker。比读代码快十倍。

6. **`pfill` 只向后填充**：如果当前长度已经超过目标偏移，它静默什么都不做，
   导致后续所有写入错位。写节内容时必须严格按 raw 偏移递增。

---

## 验收条件

以下全部满足即视为闭环完成：

1. `pwsh build.ps1 -Test` 全部 OK（自举 fixpoint + 回归）
2. `pg.exe -I src -o self.exe src/pg.pg` 成功
3. `self.exe` 编译 `src/pg.pg` 得到 `self2.exe`
4. **`self.exe` 与 `self2.exe` 的 SHA256 完全相同**
5. `self.exe` 编译的普通程序能运行且输出正确

当前状态：全部达成（见 [0012](AGENT/0012-bootstrap-loop-complete.md)）。

## 变更日志

| 编号 | 日期 | 摘要 |
|---|---|---|
| [0001](AGENT/0001-bootstrap-and-native-backend.md) | 初始 | Phase A 自举 fixpoint + Phase B 原生 PE 后端 |
| [0002](AGENT/0002-backend-language-coverage.md) | 后续 | 后端子集扩展：struct / 数组 / 字符串 / 全局 |
| [0003](AGENT/0003-sb-and-global-string-pool.md) | 后续 | sb 字节缓冲 + 全局字符串常量池（关键修复） |
| [0004](AGENT/0004-known-issues-and-tech-debt.md) | 本轮 | 数组扩容技术债登记 + 栈大小 + 自举进度 |
| [0005](AGENT/0005-nested-struct-field-push.md) | 本轮 | 嵌套结构体字段 push 崩溃定位 |
| [0006](AGENT/0006-struct-field-init-and-stack-balance.md) | 本轮 | 结构体字段递归初始化 + substr 栈平衡 + writeBytes 压紧 |
| [0007](AGENT/0007-bootstrap-loop-closed.md) | 本轮 | **自举闭环达成** + alloc/mov_rr/lea 三个编码陷阱 |
| [0008](AGENT/0008-array-fixed-header-redesign.md) | 本轮 | TD-1 根治：数组改固定头 + 可搬移数据 |
| [0009](AGENT/0009-three-stage-bootstrap.md) | 本轮 | 三级自举贯通；原生 fixpoint 待达成 |
| [0010](AGENT/0010-cross-module-constant-silent-zero.md) | 本轮 | **跨模块常量裸名静默变 0**（stdout 被写成 cap）+ .data 节从未分配 |
| [0011](AGENT/0011-fixed-stack-frame-overflow.md) | 本轮 | 栈帧固定 256 字节导致局部槽溢出 |
| [0012](AGENT/0012-bootstrap-loop-complete.md) | 本轮 | **自举闭环完成** + sb 扩容丢字节（最后一个根因） |
| [0013](AGENT/0013-native-network-crypto.md) | 本轮 | 三端原生目标、网络原语、SHA/HMAC/AES-GCM 基础与回归测试 |
| [0019](AGENT/0019-x86-https-and-embed-src.md) | 本轮 | Windows x86 HTTPS 完善、构建时内置全部源码与内置模块免导入 |
| [0020](AGENT/0020-concurrency.md) | 本轮 | 有栈协程、1:1 系统线程、同步原语、Channel、Go 风格调度器与三端线程安全整改 |
| [0021](AGENT/0021-float-netpoll-x509.md) | 本轮 | 真 IEEE-754 SSE2 浮点、调度器 poll netpoller、Windows crypt32 / Linux 系统 CA 证书链与 RSA/ECDSA/TLS 签名校验 |
| [0022](AGENT/0022-dll-so-dlopen.md) | 本轮 | Windows x64/x86 DLL 与 Linux ELF64 `.so` 动态库构建、`LoadLibrary`/`dlopen` 运行时加载与跨 ABI `os.call` FFI |
| [0023](AGENT/0023-http-url-client.md) | 本轮 | 统一 HTTP/HTTPS 客户端（`url.get`/`post`/`put`/`patch`/`delete`/`head`）、自动 TLS 1.3/1.2 协商与跳过证书验证 |
| [0024](AGENT/0024-tcp-proxy-and-examples.md) | 本轮 | 代理级 TCP 原语（`listenIP`/`shutdown`/`setNoDelay`/`peerIP`/`connectTimeout`/`sendRecvBuf`/Linux `MSG_NOSIGNAL`）、`net.tcp` 模块、多协议代理示例与 HTTPS 演示整理 |
