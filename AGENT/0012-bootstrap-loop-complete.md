# 0012 — 自举闭环完成

**状态**：✅ 达成

---

## 最终结果

```
pg.exe  (393 KB, 由 pgc 编译)
   │ 编译 bin/pg.pg
   ▼
self.exe   (196 608 字节)
   │ 编译 bin/pg.pg
   ▼
self2.exe  (196 608 字节)   ← SHA256 与 self.exe 完全相同
   │ 编译 bin/pg.pg
   ▼
self3.exe  (196 608 字节)   ← 与 self2 相同，fixpoint 稳定
```

**原生后端 fixpoint 达成：`self.exe == self2.exe == self3.exe`。**

`self.exe` 可以直接产出可运行的 exe，不需要任何外部工具链：

```
self.exe demo/main.pg → 3072 字节 PE32 → 输出 Hello World3, 5
```

PE 只导入 `kernel32.dll`，节为 `.data` / `.idata` / `.text`，无 CRT。

---

## 最后一处 bug：`sb_push_byte` 扩容丢字节

### 症状

```pureg
var b = os.sb()
var i = 0
while i < 9 { b.pushChar(65 + i); i = i + 1 }
b.str()   →  "ABCDEFGH\x08"   ← 第 9 个字符 'I'(73) 变成 8
```

### 根因

`rt_emit_sb_push_byte` 把待写入的字节放进 `edx`（因为 32 位下
`mov [mem], r8` 只能选 `al/cl/dl/bl`）。扩容时调用 `gen_arr_grow_bytes`，
而后者**把 `edx` 当循环临时变量用**（存 len、存偏移）。

扩容后没有恢复 `edx`，于是跨越 cap 边界的那一个字节写成了垃圾值。

**这解释了此前所有"第 8/16 字节变成 08"的现象** —— 8 是 `ARR_INIT_CAP`，
而 08 恰好出现在每次扩容的边界位置。

### 修复

```pureg
// 扩容会破坏 edx，所以先把待写入的字节推到栈上，扩容后再取回
asm.push_r(a, asm.RDX)
asm.mov_rr(a, asm.RAX, asm.RBX)
gen_arr_grow_bytes(a, p, r)
asm.mov_rr(a, asm.RBX, asm.RAX)
asm.pop_r(a, asm.RDX)
```

### 连锁影响

这一个 bug 同时解释了四件事：

1. `os.sb()` 第 9 个字符丢失
2. 字符串常量池第 8/16 字节被写成 `0x08`
3. `s.at(8)` 返回 8（池里那一位真的是 8）
4. `Hello World` 打印成 `Hello Wo\x08ld`（池被污染）

**根因只有一个，症状散布在四处。** 这是本项目最典型的一类问题：
底层一个寄存器没保护，上层表现为"字符串莫名损坏"。

---

## 完整能力矩阵

用 `self.exe`（原生后端的产物）编译并运行：

| 测试 | 输出 | 结果 |
|---|---|---|
| `print` + `printInt` | `hi42` | ✓ |
| 500 元素数组跨多次扩容 | `500, 499` | ✓ |
| 结构体双数组字段 300 元素 | `300, 598` | ✓ |
| 递归 `fib(15)` | `610` | ✓ |
| 字符串 `len` / `upper` / `at` | `14 / PUREG COMPILER / 109` | ✓ |
| `pe.pe_new()` 数据区 | `256` | ✓ |

CLI：

```
pg                     当前目录找 main.pg
pg demo                目录模式
pg demo/main.pg        指定文件
pg -o name.exe src.pg  指定输出
pg -I dir              import 搜索路径
pg -h                  帮助
```

---

## 本轮修的 bug 汇总

| # | 问题 | 影响 |
|---|---|---|
| 1 | `sb_push_byte` 扩容丢 `edx` | 池/字符串每扩容一次损坏 1 字节 |
| 2 | `gen_arr_new` 用栈暂存头指针 | 改为数据槽 `RT_SCRATCH3` |
| 3 | 跨模块常量裸名静默变 0 | `rt_slot(0)` 命中 `RT_STDOUT` |
| 4 | `.data` 节从未分配 | 所有 `rt_slot` 写入落在节外 |
| 5 | 栈帧固定 256 字节 | `gen_expr` 需 356B，局部槽溢出 |

---

## 目标达成确认

| 目标 | 状态 |
|---|---|
| `pg.exe` 直接产出可运行的 Windows PE | ✅ 3072 字节，仅导入 kernel32 |
| `pg.exe` 能编译 `pg.exe` 自身 | ✅ `pg.exe → self.exe`（196 KB） |
| 自举闭环 | ✅ `self.exe → self2.exe → self3.exe` 逐字节相同 |
| exe 保持精简 | ✅ 最小程序 2.5–3 KB，无 CRT |
| 代码推送 | ✅ https://github.com/Admirepowered/pureg |
