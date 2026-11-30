# 0001 — 自举链与原生后端

**状态**：完成

## 背景

初始模板是 `main.pg` / `suanshu.pg`，用 `import` + `public fn` + `let` + `a.b()` 调用。
目标是写一个能编译自己的编译器，然后让它直接产出 Windows 可执行文件。

## 做了什么

### Phase A（C 引导的自举链）

```
stage0/pg0.c  (2750 行 C)  →  pg0.exe
                  │
self/pgc.pg  ──(pg0)──> pg1.c ──gcc──> pg1.exe
                  │
             ──(pg1)──> pg2.c ──gcc──> pg2.exe
                  │
             ──(pg2)──> pg3.c           fixpoint：与 pg2.c 逐字节相同
```

关键约束：
- `runtime/pg_runtime.h` 只有一份，两个 stage 共用，语义不可能分叉
- 输出必须确定性：模块按 import 后序 DFS、函数按声明顺序、无哈希遍历
- `build.ps1 -Test` 做 stage0 与 stage2 的差分比对

### Phase B（原生后端）

`bin/pg.pg` 复用 `pgc` 的前端（lexer/parser/typecheck），换上自己的 x86 后端：

| 组件 | 文件 | 说明 |
|---|---|---|
| 机器码编码 | `lib/asm.pg` | 手写 opcode，标签 + 前向回填 |
| PE 生成 | `lib/pe.pg` | DOS 头 / COFF / 可选头 / 节表 / 导入表 |
| 运行时 | `lib/rt.pg` | 无 libc，print/printInt/alloc 全汇编写出 |
| 代码生成 | `lib/emit.pg` | AST → 机器码 |

产出的 exe 只有 2.5–4 KB，不依赖 CRT，只导入 kernel32 的若干个函数。

## 踩过的坑

| 现象 | 根因 |
|---|---|
| `0xC0000135` DLL NOT FOUND | 导入描述符字段写成了绝对地址，必须全为 RVA |
| `0xC0000139` ENTRYPOINT_NOT_FOUND | INT/IAT 指向了名字字符串，必须指向 `IMAGE_IMPORT_BY_NAME` 的 hint 起点 |
| `0xC0000005` 入口即崩 | 入口桩"掉"进第一个函数体，其 `ret` 弹出加载器没压过的返回地址 |
| "不是有效的 Win32 应用程序" | `.text` 超过 4KB 后与 `.data` 的 RVA 重叠 |
| 节内容错位、导入表全零 | `pfill` 只向后填充，长度已超过目标偏移时静默跳过 |

## 调试方法论沉淀

1. PowerShell 的 `%ERRORLEVEL%` 在 `cmd /c "prog & echo %ERRORLEVEL%"` 里会提前展开，
   必须用 `Start-Process -PassThru` 读 `.ExitCode`。
2. `objdump -D -b binary -m i386 --adjust-vma=<rva>` 验证生成代码。
3. Python `struct` 手工解析 PE 头，比任何工具都快。
4. 用 Python 生成一份参照 PE 做 A/B 对照——README 里那个 `mkpe.py` 就是这么来的，
   它一次性证明了"导入表字段必须是 RVA"和"INT/IAT 必须指向 hint 起点"两条规则。

## 系统调用实测

`int 0x2E` 在 WOW64 下：无参数调用能进内核返回 `STATUS_SUCCESS`，
但**任何带指针参数的调用都会 AV**。WOW64 把 32 位 `int 0x2E` 转成 64 位调用，
参数契约与原生 x86 不同。

结论：32 位阶段走 kernel32 导入；x64 阶段再换原生 `syscall`。
索引表留在 `lib/ntsys.pg`。
