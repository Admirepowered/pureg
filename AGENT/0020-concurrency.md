# 0020 — 有栈协程、系统线程、Channel 与 Go 风格调度器

**状态**：完成。Windows x64（PE32+）、Windows x86（PE32）与 Linux ELF64 三端均已完整支持函数地址表达式、线程控制块（TCB）、原子/futex 原语、1:1 系统线程、有栈协程、同步原语、Channel 及工作窃取式 M:N 调度器；全部并发库内置在 `src/core/embed.pg` 中，用户程序无需 `-I src` 或显式 `import` 即可直接使用；三端从 `v0.1.8` 引导自举到 fixpoint 保持通过。

---

## 一、语言前端改动（`src/core/pgc.pg`）

- **函数地址表达式**：`check_expr` 在解析 `N_IDENT`（裸函数名）与 `N_FIELDACC`（`mod.fn`）时，若未命中局部变量/全局变量，则查找同名函数并将其类型设为 `int`、`csym` 标记为 `f_<mod>.<name>`；`check_assign` 禁止对函数地址赋值。
- **后端取址**：
  - Windows x64 / Linux ELF64 使用新增的 `asm.lea_rip`（RIP 相对 `lea r64, [rip + label]`）；
  - Windows x86 使用 `asm.lea_label`（32 位绝对地址）。
- **入口约定**：线程、协程与调度器任务入口统一为 `fn void f(int arg)`（无参函数同样兼容，需要传递数组/结构体时使用 `os.handleOf` / `os.arrayAt` 传递句柄）。
- **新增 `os.*` 并发内建**（统一登记在 `pgc.builtin_os_ret`，三端一致，裸机 `--target=none` 返回 0）：
  - 内存与句柄转换：`os.addr(arr, i)`、`os.handleOf(a)`、`os.arrayAt(p)`、`os.load(p)`、`os.store(p, v)`
  - 原子操作：`os.atomicAdd(p, d)`、`os.atomicXchg(p, v)`、`os.atomicCas(p, expect, new)`
  - Futex：`os.futexWait(p, expect)`、`os.futexWaitMs(p, expect, ms)`、`os.futexWake(p, n)`
  - 线程与时钟：`os.tcb()`、`os.threadId()`、`os.sleepMs(ms)`、`os.nowMs()`、`os.cpuCount()`、`os.threadStart(fn, arg)`、`os.threadJoin(tcb)`
  - 协程与间接调用：`os.callFn(fn, arg)`、`os.coInit(fn, arg, finish)`、`os.coSwitch(fromSp, toSp)`、`os.coFree(sp)`
- **模块解析**：`resolve_import` 的子目录搜索列表新增 `src/conc/`。

---

## 二、运行时线程安全整改与并发地基

### 1. 线程控制块 TCB（每线程 512 字节，三端偏移一致）

| 偏移 | 名称 | 用途 |
|---:|---|---|
| `+0` | `TCB_SELF` | 指向 TCB 自身（Linux 下即 `fs:[0]`） |
| `+8` | `TCB_ROOTSP` | 线程根上下文 sp 保存 |
| `+16` | `TCB_CUR` | 当前协程控制块句柄（0 = 线程根） |
| `+24` / `+32` | `TCB_FN` / `TCB_ARG` | 线程入口函数地址与参数 |
| `+40` | `TCB_HANDLE` / `TCB_TID` | Windows 线程句柄 / Linux 内核 tid（退出清零） |
| `+48` | `TCB_DONE` | 结束标志（备用） |
| `+56` | `TCB_WORKER` | 调度器 worker 序号（`-1` = 非工作线程） |
| `+64` | `TCB_STACK` | Linux 线程栈基址（`0` = 主线程） |
| `+72` | `TCB_RECVBUF` | 每线程懒分配的 32KB `os.recv` 接收缓冲 |
| `+80` | `TCB_NUMBUF` | 64 字节整数转字符串缓冲（`itoa`） |
| `+144` | `TCB_TMP` | 32 字节临时区（`WaitOnAddress` 期望值 / `VirtualProtect` 旧保护等） |
| `+176` | `TCB_SOCKADDR` | 32 字节地址临时区 |
| `+208` | `TCB_TASK` | 调度器当前任务句柄（仅在 `sched` 任务内非 0） |

- **Windows（`src/plat/win/rt.pg`、`src/plat/win/rt_conc.pg`、`src/arch/pe.pg`）**：
  - 启动时分配主线程 TCB，通过 `TlsAlloc`/`TlsSetValue` 绑定并扫描 TEB 记录槽偏移 `RT_TLSOFF`，之后 `os.tcb()` 直接读 TEB（x64 `gs:[30h]` / x86 `fs:[18h]`）无 API 开销。
  - 修复 `pe.pe_iat_addr` 在多 DLL 交错导入时的索引计算，使 `kernelbase.dll`（`WaitOnAddress`/`WakeByAddressSingle`/`WakeByAddressAll`）可与 `kernel32.dll` 任意交错登记。
  - 消除所有 `.data` 进程级临时槽：`win_call` / `win_call_pushed` / `rt_emit_alloc` 改将原 `rsp` 保存在新建对齐栈帧顶部（不再用 `SLOT_RSP_SAVE*` / `WIN_ALLOC_RSP`）；`emit.pg` 中 `RT_SCRATCH*` 改为栈上 `push`/`pop`；`printInt` / `rand` / `time` / `poll` / `connect` / `sendto` / `WSAStartup` 的 `WSADATA` 及文件读写缓冲全部迁至栈或 TCB；`RT_WSA_INITED` 改为 `lock cmpxchg` 原子初始化；`os.recv` 缓冲改为每线程懒分配。
  - 协程栈采用 `VirtualAlloc` 预留（x64 1MB / x86 512KB）+ 顶部提交（x64 256KB / x86 128KB）+ `PAGE_GUARD` 保护页。
- **Linux（`src/plat/linux/lrt.pg`、`src/plat/linux/lrt_conc.pg`、`src/plat/linux/emit_linux.pg`）**：
  - 主线程通过 `arch_prctl(ARCH_SET_FS)` 建立 `fs:[0]`，子线程通过 `clone(CLONE_VM|FS|FILES|SIGHAND|THREAD|SYSVSEM|SETTLS|PARENT_SETTID|CHILD_CLEARTID|CHILD_SETTID)` 创建，由内核在子线程运行前写入 `TCB_TID`、退出时清零并唤醒 `futex`。
  - 进程退出系统调用由 `exit (60)` 改为 `exit_group (231)`，子线程退出单独使用 `SYS_THREAD_EXIT (60)`。
  - `lrt_emit_alloc` 分配路径加入 `xchg` + `pause` 自旋锁，保证多线程安全分配；`printInt` / `connect` / `sendto` / `rand` / `poll` 全部栈上化，`os.recv` 缓冲迁至 TCB。
  - 线程栈与协程栈均为 `mmap` 8MB（惰性提交）+ 4KB `PROT_NONE` 保护页。
  - 顺带修复 Linux 后端 `os.readFile` 在文件 ≥ 240KB 扩容时错误将已读字节数 `vC` 清零的历史缺陷，改为按容量倍增扩容并关闭已打开的 fd。

### 2. 标准库可重入整改（`src/net/`）

- `gcm.pg`：移除模块级 `Y0..Y3` 全局累加器，改为按参数传入 `int[:]`。
- `sha256.pg` / `sha512.pg`：移除共享工作数组 `W` / `S5_WH` / `S5_WL` 及临时全局变量 `A64_H/L` / `R64_H/L`，每次调用局部分配。
- `aes.pg`、`p256.pg`（`build_p` / `build_inv_exp` / `build_base`）、`dns.pg`（`dns_init`）：惰性初始化表全部改为 `atomicCas` + `futexWait`/`futexWake` 三态同步，防止多线程并发初始化竞态。

---

## 三、并发标准库（`src/conc/`）

| 模块 | 主要 API | 说明 |
|---|---|---|
| `src/conc/co.pg` | `co.create` / `resume` / `yield` / `status` / `destroy` | 有栈协程，控制块 7 槽，入口返回自动 `ret` 至 `co.__finish` |
| `src/conc/sync.pg` | `thread_start` / `thread_join` / `thread_id` / `sleep_ms`；`mutex_*` / `lock_at` / `unlock_at`；`cond_*`；`sem_*`；`once_*`；`wg_*` | Drepper 三态 futex 互斥、序数条件变量、信号量、Once、WaitGroup |
| `src/conc/chan.pg` | `chan.make` / `send` / `recv` / `try_send` / `try_recv` / `close` / `cap` / `count` / `closed` | 支持无缓冲与有缓冲通道；等待块自动区分 `sched` 任务（`TCB_TASK != 0` 时 park 协程）与普通线程/独立协程（futex 阻塞线程），同一 API 两端互通 |
| `src/conc/sched.pg` | `sched.go` / `yield` / `sleep_ms` / `wait_all` / `set_workers` / `workers` / `live` | 协作式 M:N 工作窃取调度器：默认 `os.cpuCount()` 个 worker，每 worker 1024 槽本地环 + 全局溢出队列 + 偷半窃取 + 定时器表 + 带超时空闲休眠 |

---

## 四、审计与收尾阶段修复的关键缺陷

1. **Windows 文件 I/O 运行时在 x86/x64 下的栈偏移缺陷（`src/plat/win/rt.pg`）**：
   - `rt_emit_read_file`：`GetFileSize` 参数计数由 1 修正为 2（消除 x64 8 字节栈泄漏与未初始化 `lpFileSizeHigh`）；`ReadFile` 的 `&read` 偏移由写死的 `+8` 修正为 `+slot`，读取与退栈在 x86/x64 统一。
   - `rt_emit_write_file`：`WriteFile` 的 `&written` 与退栈统一为 `slot`；恢复 `rsi`/`rbx` 调整到 `add rsp, 2*slot` 之前。
   - `rt_emit_write_bytes`：`&written` 偏移修正为 `+slot`，`WriteFile` 返回后 `handle` 偏移修正为 `[rsp+slot]` 并退 `2*slot`。
2. **Linux `clone` / `threadJoin` / `cpuCount` 真实内核缺陷（`src/plat/linux/lrt_conc.pg`）**：
   - `CLONE_FLAGS` 补充 `CLONE_PARENT_SETTID | CLONE_CHILD_SETTID`（`0x13D0F00`）并移除父线程事后回写 `TCB_TID`，根治极短命子线程先退出清零后被父线程写回非零 `tid` 导致 `threadJoin` 永久死锁的竞态，并保证子线程首条指令即可读到非零 `threadId`。
   - `lrt_conc_emit_thread_join` 将等待 `TCB_TID` 的 futex 操作由 `FUTEX_WAIT_PRIVATE (128)` 改为非 private 的 `FUTEX_WAIT (0)`：真实 Linux 内核在 `mm_release()` 清理 `CLONE_CHILD_CLEARTID` 时调用的是非 private `FUTEX_WAKE (1)`（带 `FUT_OFF_MMSHARED`），用 `FUTEX_WAIT_PRIVATE` 会落入不同哈希桶而永久收不到唤醒。
   - `lrt_conc_emit_cpu_count` 改为仅按 `sched_getaffinity` 返回的字节数 `rax` 统计置位数，避免读取未初始化栈字节。
   - `lrt_conc_emit_futex_wait_ms` 对负毫秒值夹紧为 0，避免 `idiv` 触发 `#DE`。
   - `lrt_emit_connect`（`src/plat/linux/lrt.pg`）修正 `sockaddr` 与 `pop` 顺序，保证结构位于 `rsp` 之上。
3. **Windows `threadStart` 失败检查（`src/plat/win/rt_conc.pg`）**：`CreateThread` 返回 0 时正确返回 0 而非 TCB 指针。
4. **并发库竞态修复（`src/conc/chan.pg`、`src/conc/sched.pg`）**：
   - `chan.try_send` / `chan.try_recv` 改为全程持锁完成非阻塞收发，消除解锁后再调 `send`/`recv` 的 TOCTOU 阻塞竞态。
   - `chan.mk_waiter` 改判 `TCB_TASK`（`+208`）而非 `TCB_CUR`（`+16`），避免在已启动 `sched` 的进程中普通 `co.create` 协程调用 channel 时误入 `chan_park`。
   - `sched.pg` 增加原子计数 `TM_CNT` 替代 `worker_main` 中对 `TM_DEAD.len()` 的无锁读取，并处理 `d == 0` 边界与唤醒后 `W_WAKE` 复置。
5. **内置源码打包与 `v0.1.8` 引导兼容（`tools/gen-embed.py`、`tools/win/gen-embed.ps1`）**：
   - 修复 PowerShell `Sort-Object` 按本地化序将 `_` 排在 `.` 之前导致与 Python 产出不一致的问题（改用 `StringComparer.Ordinal`）。
   - 对内嵌的 `.pg` 副本剥离字符串外的 `//` 行注释与行尾空白（保留换行以保持精确行号），将 `src/core/embed.pg` 从 272 KB 压至 152 KB（35 个文件，402 KB → 141 KB，35.2%），确保受 `v0.1.8` 240 KB `readFile` 缺陷与 1 MB `.text` 上限约束的旧版 Linux 引导编译器仍可无障碍完成自举；Python 与纯 PowerShell 生成器实测 SHA256 逐字节一致。

---

## 五、验证结果

- **三端从 `v0.1.8` 引导自举到 fixpoint**（均在第 3 轮收敛），且 Windows 与 Linux 交叉编译产物三端逐字节完全一致：
  - `pg-x64.exe`：914,944 字节（`5d19f32bc3fb46b4...`）
  - `pg-x86.exe`：589,312 字节（`2f00e34bf0858bd8...`）
  - `pg-linux.elf`：2,107,576 字节（`4c0553dc6c9f3741...`）
- **新增测试**：`tests/co.pg`、`tests/thread.pg`、`tests/sched.pg` 已加入 `tools/win/build.ps1 -Test`、`tools/linux/build.sh --test`、`release/ci-windows.ps1`、`release/ci-linux.sh`；独立目录零 `-I` / 零 `import` 测试同步覆盖 `co`、`chan`、`sched`。
- **压力测试**：`co`、`thread`、`sched` 在 Windows x64、Windows x86、Linux ELF64 三端各连续执行 20 轮，180/180 全部通过（`fails=0`）。
- **全量回归与 CI**：`pwsh build.ps1 -Test`、`tools/linux/build.sh --test`（含 QEMU `--target=none`）、`release/ci-windows.ps1`（从 `v0.1.8`）、`release/ci-linux.sh`（从 `v0.1.8`）全部通过；`objdump` 抽查 `lock xadd` / `lock cmpxchg` / `coSwitch` / 线程入口桩编码无误。

---

## 六、已知取舍与后续方向

- 调度器为**协作式**（仅在 `sched.yield` / `sched.sleep_ms` / `chan` / `wait_all` 处切换），无抢占；阻塞式 socket 调用会占用工作线程，网络 I/O 与调度器 `poll` 集成留作后续（TD-7）。
- 任务内调用 `sync.mutex_*` / `cond_*` / `sem_*` 会阻塞底层工作线程，任务间同步推荐使用 `chan`（如容量为 1 的通道）。
- Windows 协程/任务栈为固定顶部提交 + `PAGE_GUARD` 溢出检测（不自动扩展），VEH 动态增栈登记为技术债（TD-8）。
- futex 仅比较低 32 位，同步原语的状态值须保持在 `[0, 2^31)` 内（库内已保证，TD-9）。
