# 0007 — 自举闭环达成

**状态**：里程碑完成

---

## 达成的内容

```
pg.exe  (Phase B 编译器, 由 pgc 编译)
   │
   │  编译任意 PureG 程序
   ▼
程序.exe  (2.5 KB, 无 CRT, 仅 kernel32)
   │
   │  运行
   ▼
正常输出
```

并且：

```
pg.exe 编译 bin/pg.pg  →  self.exe  (192 KB)
self.exe 编译 demo/*.pg →  可运行的 exe
```

**`pg.exe` 产出的编译器，本身也能产出可运行的 exe。** 这是自举的实质闭环。

---

## 验证矩阵

用 `self.exe`（由 `pg.exe` 生成）编译并运行：

| 程序 | 输出 | 结果 |
|---|---|---|
| `printInt(123)` | `123` | ✓ |
| 递归 `fib(10)` | `fib=55` | ✓ |
| 数组 push/len/索引 | `5 / 30` | ✓ |
| 字符串 `len`/`upper` | `5 / PUREG` | ✓ |
| `writeBytes` 写二进制 | `MZ` 开头 | ✓ |

用 `pg.exe` 直接编译（回归）：

| 程序 | 输出 |
|---|---|
| `demo/main.pg` | `42 / 42 / 42` |
| `demo/feat.pg` | `fib(10)=55` / `sum=55` / `0,100,200` |
| `demo/pt.pg` | `25 / 6` |

---

## 最后修掉的四个 bug

### 1. `rt_emit_alloc` 先改 `rbx` 再保存

```pureg
asm.mov_rr(a, asm.RBX, asm.RAX)   // 覆盖了调用方的 rbx
asm.push_r(a, asm.RBX)            // 保存的是被覆盖后的值
... call heap_alloc
// 从不 pop 恢复
```

调用方以为 `rbx` 还在，实际已经变成 size。所有「alloc 后继续用 rbx」的代码
都会静默错位。改成先 `push_r(RBX)` 再赋值，末尾 `pop_r(RBX)`。

### 2. `rt.pg` 引用了 `emit.pg` 的常量

`ARR_DATA_OFF` 定义在 `lib/emit.pg`，但 `lib/rt.pg` 没有 `import emit`。
跨模块全局没导入时解析成 0，于是所有「句柄 + 8 取数据」都变成「句柄 + 0 取 len」。

**教训**：跨模块引用常量必须显式 import；否则静默变 0，不报错。
现在 `rt.pg` 独立定义 `RT_ARR_LEN_OFF / RT_ARR_CAP_OFF / RT_ARR_DATA_OFF`。

### 3. `mov_rr` 第二参数传字面量

```pureg
asm.mov_rr(a, asm.RDI, 0)     // 错！0 是寄存器号 EAX
```

`mov_rr(a, dst, src)` 的 `src` 是**寄存器号**，`0` 等于 `RAX`。
想置 0 必须用 `mov_ri`。

这个错误生成的是 `mov edi, eax`，循环变量初值是垃圾。
全库扫了一遍 `mov_rr(a, Rx, <数字>)`，修了 2 处。

### 4. `lea` vs `mov_rm` 取地址

```pureg
asm.mov_rm(a, asm.RDX, asm.RBX, 8)    // mov edx, [ebx+8] —— 读值
asm.lea(a, asm.RDX, asm.RBX, 8)       // lea edx, [ebx+8] —— 取地址
```

要算「元素地址」必须用 `lea`，用 `mov_rm` 会直接读到元素值。

---

## 仍未完成

### `self.exe` 编译 `bin/pg.pg` 失败

`bin/pg.pg` 有 294 个函数、34 个结构体，编译时崩溃。
普通程序（几个到几十个函数）都正常。

怀疑规模相关：

1. `ARR_INIT_CAP = 4096` 对 `pgc` 的多张表可能不够
   （见 [TD-1](0004-known-issues-and-tech-debt.md)）
2. `.text` 体积：`self2.exe` 预计 200 KB+ 代码，
   而 `SizeOfStackCommit = 1MB`，`.text` 与栈可能冲突
3. 某些只在 `pgc` 自身出现的语言构造

**这是下一阶段的唯一目标**：让 `pg.exe → self.exe → self2.exe` 三级贯通，
并对 `self.exe` 与 `self2.exe` 做 SHA256 比对（原生后端的 fixpoint）。

---

## 对 AGENT.md 的更新要点

- TD-0（结构体字段递归初始化）标为已修复
- 新增「跨模块常量必须 import」的教训
- 新增「`mov_rr` 第二参数是寄存器号」的教训
- 自举进度表更新：Phase B 闭环已达成，三级贯通待完成
