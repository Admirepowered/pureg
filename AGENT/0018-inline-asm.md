# 0018 — 内联汇编 `asm { ... }`

**状态**：完成。`.pg` 源文件里可以直接写 `asm { ... }` 块，内容是 `.pgs`
汇编语法（`arch/pasm.pg`），编译到该语句时由编译器现场汇编并插入机器码。
x86 PE32、x64 PE32+、Linux ELF64、裸机 `--target=none` 四类目标都支持。

---

## 语法

```pureg
fn void main(){
    os.print("before\n")
    asm {
        mov eax, 0x1234
        nop
    }
    os.print("after\n")
}
```

`asm` 不是一个保留关键字：词法器在扫到标识符 `asm` 并且后面（跳过空白）
紧跟 `{` 时，把匹配花括号之间的**原文**整体作为一个 `TOK_ASM` token。
块内的内容原样交给 `pasm.assemble`，所以注释 `;`/`#`、`.bits`、标签等
`.pgs` 的写法都能用。

## 实现

| 位置 | 改动 |
|---|---|
| `src/core/pgc.pg` | `TOK_ASM = 7`、`N_ASM = 29`；词法器识别 `asm { ... }`；`parse_stmt` 生成 `N_ASM` 节点（`sval` 存汇编原文）；`check_stmt` 放行 |
| `src/core/emit.pg` | `gen_stmt` 遇到 `N_ASM`：按 `a.mode`（32/64）在当前地址 `a.base + a.buf.len()` 处调用 `pasm.assemble`，把字节 `asm.b8` 追加进代码流；汇编失败打印错误并退出 |
| `src/plat/linux/emit_linux.pg` | `lgen_stmt` 同样的处理（固定 64 位） |
| `src/arch/pasm.pg` | 新增 `syscall`（0F 05）、`int3`（CC） |

汇编的基址取当前代码地址，因此块内的标签和相对跳转按实际位置修正；
块内绝对地址当然就是最终加载地址（固定基址模型）。

## 验证

- `tests/asm_t.pg`（x64 PE / x86 PE / Linux ELF / none）：输出 before/after，
  并且产物里能找到 `B8 34 12 00 00 90`（`mov eax,0x1234; nop`）
- `tests/asm_exit_t.pg`（Linux ELF）：`asm { mov eax, 60; mov edi, 42; syscall }`
  → 进程以 42 退出（先打印 `inline ok`）
- 三端自举收敛：x64 651776 `F0BD0173`、x86 371712 `C124F568`、
  linux 1146944 `B4C4770C`
- 构建脚本回归已加入 `asm_t`；CI（ci-linux.sh）加入内联汇编步骤
