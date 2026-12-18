# 0017 — `.pgs` 文本汇编器；删除 C 引导链，全面纯自举

**状态**：完成。`pg foo.pgs -o foo.bin` 可用；裸机引导代码改为 `.pgs` 汇编源；
`src/boot/pg0.c`、`runtime/pg_runtime.h` 与 `pgc.pg` 的 C 后端已删除；
所有构建链都从上一版 Release 的二进制自举到 fixpoint。

---

## 一、为什么需要 `.pgs`

上一轮的 `--target=none` 引导代码（299 字节）是用 GNU `as/ld/objcopy`
汇编后嵌进编译器的（`tools/linux/boot-none.S` + `gen-boot.py` → 字节表）。
这留下了一个外部工具链依赖。本轮把汇编器做进 PureG 自己：
`.pgs` 源文件 → `arch/pasm.pg` → 机器码。

## 二、`.pgs` 汇编形式

Intel 风格、一行一句、`;` 或 `#` 起注释。

```
.bits 32
_start:
    cli
    cld
    mov esp, 0x300000
    mov edi, 0x110000
    xor eax, eax
    mov ecx, 0x1000
    rep stosd
    mov dword [0x110000], 0x111003
    ...
    jmp 0x08:long_mode
.bits 64
long_mode:
    mov ax, 0x10
    mov ds, ax
    mov rax, 0x400000
    mov rax, [rax]
    jmp rax
```

伪指令：`.bits 32|64`、`.byte/.db`、`.word/.dw`、`.long/.dd`、`.quad/.dq`、
`.ascii/.asciz`、`.align N`、`.equ NAME, value`。
标签 `name:`。

指令子集（32/64 位）：
- `cli cld hlt nop ret`、`rep stosd`、`rdmsr wrmsr`
- `in al, dx` / `out dx, al`
- `lgdt [mem]`
- `mov`：r←imm、r/m←imm、r←r/m、r/m←r、sreg←r16、r←cr、cr←r
- `xor/or/add/sub/and/cmp/test`（r,r 或 r,imm）、`inc/dec/shl/shr`
- `jmp label|reg|sel:label`、`jz/jnz/je/jne/jl/jge/ja/jb/jbe/jae`

内存操作数：`[reg]`、`[reg+disp]`、`[disp]`（32 位 disp32；64 位 SIB 绝对形式）。
尺寸前缀：`byte/word/dword/qword`。

SLOT：单遍发射 + 事后 fixup（所有跳转都用 rel32，尺寸固定），
标签地址用 `base + 当前偏移` 计算。

## 三、汇编器在编译器里的用法

```
pg src/plat/none/boot-none.pgs --base=0x101000 -o boot.bin
pg hello.pgs -o hello.bin --bits=64
```

`--target=none` 的编译流程里直接 `pasm.assemble(bootsrc.boot_asm(), 0x101000, 32)`
得到引导字节，不再读文件、不再依赖外部工具。
`src/plat/none/bootsrc.pg` 是 `boot-none.pgs` 内嵌成字符串的模块
（由 `tools/linux/gen-bootsrc.py` 生成，入库）。

## 四、删除 C 引导链

- 删除 `src/boot/pg0.c`（3008 行）、`runtime/pg_runtime.h`（460 行）
- `src/core/pgc.pg`：调用图分析找出只被 C 驱动可达的 38 个函数
  （`nlk/ein/eini/c_type/c_escape/gen_*/emit_*/main/usage` 等），
  按花括号边界精确删除，共删 1434 行；`pgc.pg` 从 3507 行降到 2071 行，
  现在是纯前端（词法/语法/类型检查）
- 删除 `main_linux.pg`（已被 `main.pg --target=linux` 取代）
- 构建脚本改为纯自举：
  - `tools/linux/build.sh` / `tools/win/build.ps1`：
    找引导编译器（参数 → 已有产物 → GitHub Release 下载），
    循环自举到 fixpoint，产物 `build/pg-linux.elf` / `build/pg-x64.exe` 等
  - `release/build-release.sh`：从引导二进制收敛后产三端
  - `release/bootstrap.sh/.ps1`：改为 `main.pg --target=...` + 循环
  - `.github/workflows/release.yml`：去掉 C 链回退说明，
    `BOOTSTRAP_TAG` 默认指向上一版 Release

## 五、验证

| 项 | 结果 |
|---|---|
| `pwsh tools/win/build.ps1 -Boot … -Test` | x64 647680 `C69C96C9`、x86 369152 `61703FF4`，9 项回归通过 |
| `bash tools/linux/build.sh --boot … --test` | linux 1146944 `635B5B45`，7 项回归通过，QEMU none 通过 |
| 三端产物交叉一致性 | Linux 编译器产出的 x86/x64 与 Windows 编译器产出逐字节相同 |
| `tests/pasm_t.pg` | 字节精确（cli/ret/mov）、前向 jmp fixup、boot-none.pgs 汇编，fails=0 |
| QEMU 裸机目标 | 输出全部预期行，退出码 1 |

## 六、已知问题（既有）

Linux 目标编译器编译 `tests/net_hash.pg` / `tests/net_aes.pg` 会段错误
（它们含超长数组字面量 `LENS` 与数万字符的字符串常量；旧的 Linux 编译器
同样崩）。所以 `tools/linux/build.sh --test` 暂不列这两项。
