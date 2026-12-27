# 0022 — Windows DLL / Linux `.so` 动态库构建与 `LoadLibrary` / `dlopen` FFI

## 背景与目标

为 PureG 三端（Windows x64 PE32+、Windows x86 PE32、Linux ELF64）补齐完整的动态链接库能力，无任何外部工具链依赖：

1. **运行时动态加载与跨 ABI FFI 调用**：
   - `os.dlopen(path: string) -> int`（别名 `os.loadLibrary(path)`）
   - `os.dlsym(handle: int, name: string) -> int`（别名 `os.getProcAddress(handle, name)`）
   - `os.dlclose(handle: int) -> int`（成功 `0`、失败 `-1`）
   - `os.freeLibrary(handle: int) -> int`（Win32 `BOOL` 语义：成功非 `0`、失败 `0`）
   - `os.call(fn_addr: int, a1..aN) -> int`（可变参 0..6 参，自动按目标 ABI 传参并保持 16 字节栈对齐）
   - `os.cstr(ptr: int) -> string`（将外部函数返回的 `char*` 指针零拷贝视为 `string`）
2. **原生构建动态库（`.dll` / `.so`）**：
   - CLI 参数：`--shared` / `--dll` / `--so`（或 `-o` 以 `.dll` / `.so` 结尾自动启用）。
   - 自动导出入口模块中的全部 `public fn`；私有函数不导出；`main()` 可省略。
   - 生成的 `.dll` 与 `.so` 既可被 PureG 自身加载，也可被外部 C（`gcc`）与 Python（`ctypes.CDLL`）直接调用，且支持同进程同时加载多份副本（完整重定位与独立全局数据段）。

---

## 关键实现

### 1. 位置无关代码（PIC）与重定位基础设施（`src/arch/asm.pg`）

- 为 `Asm` 新增 `pic: bool` 与 `relocs: int[:]` 及 `asm_set_pic(a, v)`。
- **x64（Windows x64 DLL & Linux `.so`）**：所有代码对 `.data` / `.idata` / 字符串池的访问（`call_ea`、`mov_r_ea`、`mov_ea_r`、`lea_ea`、`mov_bai`、`push_ea`、`push_ea_addr`、`N_STR`）全部生成 `[rip + disp32]` 相对寻址，实现 **100% 纯 PIC、零 `.text` 重定位**（Linux 无 `DT_TEXTREL`，Windows x64 DLL 可被 ASLR 自由重定位到任意地址）。
- **x86（Windows PE32 DLL）**：开启 `pic` 时，上述指令自动把 32 位绝对地址补丁偏移登记到 `a.relocs`，供 PE 打包器生成 `.reloc` 节（`IMAGE_REL_BASED_HIGHLOW = 3`）。
- 扩展 `call_r` 支持 `R8..R15` 寄存器间接调用。

### 2. Windows PE32 / PE32+ DLL（`src/arch/pe.pg`、`src/plat/win/rt.pg`、`src/core/emit.pg`）

- **镜像打包（`pe.pg`）**：
  - `DLL_IMAGE_BASE = 0x10000000`（32/64 位宿主交叉编译完全一致），新增 `pe_add_export`、`build_edata`（导出名表按 ASCII 严格字典序排序以满足 `GetProcAddress` 二分查找）与 `build_reloc`（按 4KB 页分组输出 `HIGHLOW` / `DIR64` 基址重定位块）。
  - DLL PE 头特征：`Characteristics` 置 `IMAGE_FILE_DLL`（x64 `0x2022` / x86 `0x2102`），`DllCharacteristics` 置 `DYNAMIC_BASE | NX_COMPAT`（x64 另含 `HIGH_ENTROPY_VA`，`0x0160`；x86 `0x0140`），填充 DataDirectory[0]（`.edata`）与 DataDirectory[5]（x86 `.reloc`）。非 DLL `.exe` 输出保持逐字节不变。
- **运行时与 ABI（`rt.pg`、`emit.pg`）**：
  - 从 `kernel32.dll` 导入 `LoadLibraryA`、`GetProcAddress`、`FreeLibrary`；修正 `rt.pg` 中 5 处 `RT_WRITTEN` / `RT_WSA_INITED` 绝对地址为 `push_ea_addr` / `lea_ea`，保证运行时片段完全可重定位。
  - `DllMain` 遵守 Win64 / Win32 `stdcall`（x86 末尾 `ret 12`），仅在 `fdwReason == DLL_PROCESS_ATTACH (1)` 时初始化运行时、独立 TLS 槽与模块全局变量，返回 `TRUE (1)`。
  - DLL 内所有函数在序言/尾声完整保护 callee-saved 寄存器（x64：`rbx/rsi/rdi/r12..r15`；x86：`ebx/esi/edi`）。
  - `os.call`（`gen_native_call`）：
    - x64：动态 16 字节对齐栈、预留 32 字节 shadow space，前 4 参入 `rcx/rdx/r8/r9`，第 5..6 参入 `[rsp+32]` / `[rsp+40]`。
    - x86：压栈前保存 `mov ebx, esp`，从右向左压参调用后用 `mov esp, ebx` 恢复，**统一兼容 `cdecl`（C / PureG DLL）与 `stdcall`（Win32 API 如 `kernel32.dll`）**。

### 3. Linux ELF64 `.so` 与动态 `dlopen`（`src/arch/elf.pg`、`src/plat/linux/lrt.pg`、`src/plat/linux/lrt_conc.pg`、`src/plat/linux/emit_linux.pg`）

- **按需动态可执行文件（`elf_build_dyn_exec`）**：
  - 编译期通过 `lscan_uses_dl()` 扫描 AST：普通程序仍保持零依赖静态 `ET_EXEC`；**仅当程序调用了 `dlopen`/`dlsym`/`dlclose`（或其 Win32 别名）时**自动切到动态 ELF64，发射 `PT_INTERP`（`/lib64/ld-linux-x86-64.so.2`）、`PT_LOAD` 与 `PT_DYNAMIC`，声明 `DT_NEEDED`（`libdl.so.2` + `libc.so.6`，兼容新旧 glibc），通过 3 条 `R_X86_64_GLOB_DAT` 重定位把 `dlopen`/`dlsym`/`dlclose` 函数地址填入 `.data+32/+40/+48`。
  - **与 glibc TLS 共存（`LRT_USE_GS`）**：动态可执行模式下，PureG 线程控制块（TCB）自动由 `fs:[0]` 切换为 `gs:[0]`（主线程和 `clone` 子线程均通过 `arch_prctl(ARCH_SET_GS, tcb)` 设置，且 `clone` 不传 `CLONE_SETTLS`），彻底避免覆盖 glibc 的 `fs:[0]` TLS，保证 `os.dlopen` 与 PureG 线程/协程可同进程并发使用。
- **共享库 `.so`（`elf_build_so`）**：
  - 生成纯 PIC `ET_DYN`（`ELF_BASE = 0`、`e_entry = 0`），含 2 个 `PT_LOAD` 段（`R-X` 代码与 `.dynstr`/`.dynsym`/`.hash` + 可选 `.rela.dyn`；`RW-` 数据段与 `.dynamic`，文件偏移紧随代码段页对齐，无 1 MB 空洞）及 `PT_DYNAMIC`。
  - `DT_INIT` 保存 SysV callee-saved 寄存器（`rbx/r12..r15`）并按 16 字节对齐栈后初始化全局变量，不触碰宿主 `fs:[0]`；所有 `.so` 函数同样完整保护 SysV callee-saved 寄存器。
  - 若 `.so` 自身也调用了 `os.dlopen`，自动附带 `DT_NEEDED` 与 `DT_RELA`（支持嵌套动态加载）。
  - `os.call`（`lgen_native_call`）按 SysV AMD64 ABI 将 0..6 个参数放入 `rdi/rsi/rdx/rcx/r8/r9`，并在调用前动态 16 字节对齐 `rsp`（避免被调库内 SSE `movaps` 崩溃）。

---

## 注意事项

- `os.cstr(ptr)` 返回指向外部缓冲区的零拷贝视图；若被调库返回的是库内只读段字符串（如 C `.so` 的字符串字面量），须在 `os.dlclose` / `os.freeLibrary` 卸载库之前读取或拷贝。
- Linux `.so` 的 `DT_INIT` 故意不改写宿主进程的 `fs:[0]`/`gs:[0]`；跨语言（C / Python）宿主调用 PureG `.so` 时适合导出纯计算、堆分配、字符串、文件/密码学等函数。

---

## 验证

- 新增跨平台测试源 `tests/dll_lib.pg`（含全局初始化、6 参 ABI、私有函数隐藏、堆字符串返回、调用内置 `sha256`）与 `tests/dll_t.pg`（单库加载、双副本同进程重定位隔离、以及 `kernel32.dll` / `libc.so.6` 原生系统库调用）。
- Windows x64 / x86、Linux ELF64 全部通过 `dll_t: fails=0`，双副本重定位生效且跨宿主（x64/x86/Linux）产物 SHA256 完全一致。
- 实测外部跨语言互操作全部通过：Windows Python `ctypes.CDLL`、Linux `python3` `ctypes.CDLL`、Linux `gcc` C 宿主加载 PureG `.so`、PureG Linux 加载 `gcc -shared -fPIC` C `.so`、嵌套 DLL/`.so` 调用 `dlopen`/`LoadLibrary`、以及 Linux `os.dlopen` + 线程/协程并发组合。
- `tools/win/build.ps1 -Test`、`tools/linux/build.sh --test`、`release/ci-windows.ps1`、`release/ci-linux.sh` 已纳入动态库构建与加载测试，三端从 `v0.2.0` 自举到 fixpoint 全部通过。
