'# 0016 — 裸机目标（`--target=none`）

> 注：本轮（0017）起引导代码改为 `.pgs` 汇编源（`src/plat/none/boot-none.pgs`），
> 由纯 PureG 汇编器 `arch/pasm.pg` 汇编；本文中的 `tools/linux/boot-none.S`、
> `gen-boot.py` 与 `boot.pg` 字节表已删除，仅作历史记录。'

**状态**：`--target=none` 可产出不依赖 OS 的 ELF64，QEMU 直接启动，
串口输出正常。`tools/linux/test-none.sh` 跑通。

---

## 目标

纯 PureG 已有的目标：

| 目标 | 产物 | 运行环境 |
|---|---|---|
| `--target=x86` | PE32 | Windows |
| `--target=x64` | PE32+ | Windows |
| `--target=linux` | ELF64 | Linux（syscall） |

缺一个「没有 OS」的目标：`--target=none` 产出裸机 ELF64，
不调任何 syscall，输出走 COM1 串口，退出走 QEMU `isa-debug-exit`。
用 `qemu-system-x86_64 -kernel` 直接启动验证。

## 怎么启动

QEMU 支持 PVH 方式引导 ELF64（Xen 的直接启动 ABI）：ELF 里放一个
PT_NOTE 段，包含 `XEN_ELFNOTE_PHYS32_ENTRY`（type=18），desc 是
32 位物理入口地址。QEMU 加载各 PT_LOAD 段后，CPU 在 **32 位保护模式、
分页关闭**下从该地址开始执行。

所以需要一个很小的 32 位引导代码把 CPU 带进长模式：

1. 清页表区 `0x110000..0x114000`
2. 建 PML4 → PDPT → 512 个 2MB 页，恒等映射前 1GB
3. 写 GDT（64 位代码段 0x08 / 数据段 0x10），`lgdt`
4. 置 `CR4.PAE`、`EFER.LME`、`CR3`、`CR0.PG|PE`
5. far jump → 64 位代码，设段寄存器、栈 `0x300000`
6. 初始化 COM1（115200 8N1）
7. 从 `0x400000` 读 8 字节入口地址并跳转

引导代码源文件：`tools/linux/boot-none.S`，用 `as`/`ld`/`objcopy`
汇编成 299 字节，由 `tools/linux/gen-boot.py` 生成
`src/plat/none/boot.pg`（字节数组，编译进编译器本体）。

## 内存布局

| 地址 | 用途 |
|---|---|
| `0x100000` | 引导段（ELF 头 + 引导代码） |
| `0x101000` | 32 位引导入口 |
| `0x110000..0x114000` | 页表 + GDT（引导代码运行时写） |
| `0x300000` | 初始栈顶 |
| `0x400000` | 程序段 ELF_BASE（与 linux 目标相同） |
| `0x400000` | 前 8 字节：真实入口地址（引导代码读取） |
| `0x401000` | 程序 text（字符串池在前，入口号在池后） |
| `0x500000` | 程序 data（全局变量 + 运行时槽） |
| `0x800000` | 堆（bump 分配器） |

程序段 `p_vaddr = 0x400000`，与 linux 目标完全一致，所以后端生成的
绝对地址（`elf_imgbase(64) + ELF_*_RVA`）不用改。

## 运行时（`lrt.pg` 的 `LRT_BARE` 分支）

`lrt_emit_*` 是代码生成期调用的函数。`LRT_BARE = true` 时改为：

| 调用 | 裸机实现 |
|---|---|
| `write` | COM1 串口 0x3F8（先等 LSR bit5） |
| `exit` | `out 0xF4, al`（isa-debug-exit）+ `cli; hlt` |
| `alloc` | `0x800000` 起的 bump 分配器 |
| `time` / `rand` | `rdtsc` |
| socket / file | 返回 -1（裸机没有） |

`LBARE` / `LRT_BARE` 由 `emit_linux.none_build` 在代码生成前设置。

## QEMU 测试

```
as tools/linux/boot-none.S -o /tmp/stub.o
ld -Ttext=0x101000 /tmp/stub.o -o /tmp/stub.elf
objcopy -O binary -j .text /tmp/stub.elf /tmp/stub.bin
python3 tools/linux/gen-boot.py /tmp src/plat/none/boot.pg

pg --target=none -I src -o hello.elf tests/none_hello.pg
qemu-system-x86_64 -kernel hello.elf -nographic -no-reboot \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04
```

或直接 `tools/linux/test-none.sh <编译器>`。

`isa-debug-exit` 的退出码是 `(值 << 1) | 1`，所以程序 `exit(0)`
时 QEMU 返回 1。

`tests/none_hello.pg` 覆盖：字符串打印、UTF-8、全局变量、整数运算、
数组与循环、`os.sb`、`os.time`。

## 踩过的坑

1. **入口不是 0x401000**。代码最前面是字符串池，真正的入口在池后面
   （`entry_rva = ELF_TEXT_RVA + pool_size`）。第一次跑直接跳进字符串
   池，CPU 把数据当指令执行，页错误 → 无 IDT → 三重故障。
   改为：程序段头 8 字节放入口地址，引导代码从 `0x400000` 读出后跳转。

2. **跨模块全局变量赋值是坏的**。`lrt.LRT_BARE = false` 被编译成
   对空指针的写（`mov [0], rcx`），导致新编出的 Linux 编译器一编译\n   `--target=linux` 就段错误。
   这是本轮之前就存在的编译器缺陷（跨模块读没问题，写不行）。
   绕过：在 lrt.pg 里加 `lrt_set_bare(bool)` 函数，跨模块调函数。

3. **空数组字面量**。`var out: int[:] = []` 再整体赋值会写空指针。
   改为两条路径各自 `var out = ...` 初始化。

4. **QEMU 默认 RAM 128MB**：堆从 8MB 开始，够用；超过要被 QEMU
   回收内存时自己加 `-m`。

## 验证

- `tests/none_hello.pg` 在 QEMU 8.2 下输出全部预期行，QEMU 退出码 1
- x86/x64/linux 三端自举收敛：x64 `52258ABD`、x86 `BE25C303`、
  linux `69EAFA56`
- 同一个 none ELF：Windows x64 编译器与 Linux 编译器产出**逐字节相同**
- 回归：i64 / net_hash / net_aes / netprim / sb / x25519 / hkdf / p256 全过
