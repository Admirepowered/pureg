# PureG

一个小型、静态类型、**能编译自己**的编程语言。
用 C 引导，由 PureG 自己编译自己，最终可以直接产出 Windows 原生可执行文件 —— 不经过 gcc、ld 或任何汇编器。

目标场景：写简单的文档工具与网络交互程序，因此二进制保持精简。

---

## 两条独立的编译链

### Phase A — 编译器自举（输出 C）

```
stage0/pg0.c  (C)                ──> pg0.exe
                     │ 编译 self/pgc.pg
                     ▼
self/pgc.pg  ──(pg0)──> pg1.c ──gcc──> pg1.exe     PureG 编译器（第一次由 C 造出）
                     │ 编译自己
                     ▼
             ──(pg1)──> pg2.c ──gcc──> pg2.exe     纯自举编译器
                     │ 再编译一次
                     ▼
             ──(pg2)──> pg3.c                      必须与 pg2.c 逐字节相同
```

`pg2.c == pg3.c`（SHA256 一致）即 fixpoint：编译器能用自己生产自己，不再需要 stage0。

### Phase B — 原生后端（输出 exe，不经过任何外部工具链）

```
bin/pg.pg  ──(pg2)──> pg_native.c ──gcc──> pg.exe
                                              │
                                              │ 直接生成 PE32 机器码
                                              ▼
                                    你的程序.exe
```

`pg.exe` 内置完整后端：

| 组件 | 文件 | 作用 |
|---|---|---|
| 机器码编码器 | [lib/asm.pg](lib/asm.pg) | x86-32 指令编码，标签与前向回填 |
| PE 生成器 | [lib/pe.pg](lib/pe.pg) | DOS 头 / COFF / 可选头 / 节表 / 导入表 |
| 运行时 | [lib/rt.pg](lib/rt.pg) | 无 libc：print / printInt / alloc，全部手写汇编 |
| 系统调用 | [lib/ntsys.pg](lib/ntsys.pg) | int 0x2E 与 SSDT 索引表（含实测结论） |
| 代码生成 | [lib/emit.pg](lib/emit.pg) | AST → 机器码 |
| 驱动 | [bin/pg.pg](bin/pg.pg) | 命令行、入口发现、依赖递归 |

---

## 快速开始

```powershell
pwsh build.ps1 -Test        # 完整构建 + fixpoint + 测试

# 编译 PureG 程序为 Windows exe
build\pg.exe demo\main.pg
build\pg.exe demo            # 目录里找 main.pg
build\pg.exe -o out.exe -I lib demo\main.pg
```

生成的 exe 只有 **2.5 KB**，不依赖 CRT，只导入 kernel32 的 5 个函数。

---

## 语言

```pureg
import suanshu

fn int fib(int n){
    if n < 2 { return n }
    return fib(n - 1) + fib(n - 2)
}

fn void main(){
    os.print("fib(10) =")
    os.printInt(fib(10))
}
```

- 类型：`int` `float` `string` `bool` `void` `T[:]` `sb`
- 绑定：`let` 不可变 / `var` 可变
- 结构体：`struct` + `Type.new()` 零值构造，字段可赋值
- 数组：`int[:]`，`push` / `len` / `truncate`
- 控制流：`if/else` `while` `break` `continue` `return`
- 内建 `os`：`print printInt eprint readFile writeFile exists run argc arg exit sb`
- 模块：`import` 递归加载，`mod.fn()` / `mod.GLOBAL` 跨模块访问

完整语法见 [SPEC.md](SPEC.md)。

---

## 为什么能自举

自举的难点不是"写两遍编译器"，而是**让两份实现的输出完全一致**。三条硬约束：

1. **共用运行时**。`runtime/pg_runtime.h` 只有一份。stage0 生成的 C 和 stage1 生成的 C 调用同一批 `pg_*` 函数，字符串、数组、打印的语义不可能分叉。

2. **确定性输出**。模块按 import 的后序 DFS、函数按声明顺序、结构体按登记顺序输出；没有哈希表遍历、没有并行、没有时间戳。同输入必然同字节。

3. **差分测试**。`build.ps1 -Test` 把测试分别喂给 `pg0` 和 `pg2`，逐行比对生成的 C。

被移植的编译器本身也只用 `pgc.pg` 能表达的子集写成 —— 这是鸡生蛋问题的解法：**stage0 只需支持"写编译器所需的最小语言"，不必支持完整语言。**

---

## 系统调用：实测结论

32 位 Windows 的用户态→内核入口是 `int 0x2E`（参数契约：`eax` 服务号、`edx` 指向栈上参数数组；调用约定同 stdcall）。

在本机（Windows 11 x64 + WOW64）实测：

- 无参数调用能进内核并返回 `STATUS_SUCCESS`
- **任何带指针参数的调用都会 AV（0xC0000005）**

原因是 WOW64 会把 32 位 `int 0x2E` 转成 64 位调用，参数契约与原生 x86 不同。因此：

| 阶段 | 系统调用策略 |
|---|---|
| x86-32（当前） | kernel32 导入 —— 稳定、已验证 |
| x64（计划） | 原生 `syscall` 指令 + 版本化 SSDT 表 |

索引表与探测代码保留在 [lib/ntsys.pg](lib/ntsys.pg)，供 x64 阶段复用。

---

## 踩过的坑

| 现象 | 根因 |
|---|---|
| `0xC0000135` DLL NOT FOUND | 导入描述符字段写成了绝对地址，必须是 RVA |
| `0xC0000139` ENTRYPOINT_NOT_FOUND | INT/IAT 指向了名字字符串，必须指向 `IMAGE_IMPORT_BY_NAME` 的 hint 起点 |
| `0xC0000005` 入口即崩 | 入口桩会"掉"进第一个函数体，它的 `ret` 弹出加载器没压过的返回地址 |
| "不是有效的 Win32 应用程序" | `.text` 超过 4KB 后与 `.data` 的 RVA 重叠 |
| 节内容错位 | `pfill` 只向后填充，一旦当前长度已超过目标偏移就静默跳过，后续写入全部错位 |
| `--` 编译卡死 | 字符串池去重循环漏了 `k = k + 1` |

---

## 目录

```
stage0/pg0.c      C 引导编译器
self/pgc.pg       PureG 写的编译器（输出 C）
bin/pg.pg         原生后端编译器（输出 exe）
lib/              asm / pe / rt / ntsys / x86 / emit
runtime/          两个 stage 共用的 C 运行时
tests/            语言测试与各层自检
demo/             示例程序
build.ps1         完整构建
```

---

## 当前状态

- ✅ Phase A 自举 fixpoint（`pg2.c == pg3.c`）
- ✅ Phase B 直接产 exe（2.5 KB，无 CRT）
- ✅ `pg.exe` 能编译自身源码并运行
- 🚧 原生后端子集目前覆盖 `int` / 函数调用 / 控制流 / `print` / `printInt`；
  结构体、数组、字符串方法尚未在后端实现，因此 `pg.exe` 还不能编译出功能对等的自己
