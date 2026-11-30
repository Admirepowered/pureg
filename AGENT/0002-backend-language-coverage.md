# 0002 — 后端子集扩展

**状态**：完成

## 目标

`pg.exe` 产出的 exe 只能跑 `os.printInt(42)` 这种极简程序。
要让 `pg.exe` 能编译自己（`bin/pg.pg`），后端必须覆盖 `pgc` 用到的全部语言构造。

## 补了哪些能力

### 结构体

- `Type.new()` → `HeapAlloc(nfields*4)` + `HEAP_ZERO_MEMORY`
- 字段读写按声明顺序计算偏移（`field_offset`）
- **数组字段必须初始化为真正的空数组句柄**——留 0 就是空指针，后续 `push` 直接崩

### 数组

自建布局，不复用 `lib/rt.pg` 的 `PgIVec`（目标程序没有 C 运行时）：

```
[len:4][cap:4][data...]
```

变量里存的是指向 `len` 的句柄。支持：字面量、`push`、`len`、索引读、索引写。

### 字符串

- `len` / `at` / `sub` / `str` / `trim` / `replaceAll` / `eq` / `toInt` / `toFloat`
- `==` / `!=` 走逐字节比较
- `+` 走 `rt_emit_strcat`
- 全部运行时实现**只用低位寄存器**（见下方教训）

### 跨模块全局

`GLOBALS` 表在代码生成前填充，`.data` 里从偏移 128 起每 4 字节一个槽。
裸标识符查找顺序：局部槽 → 当前模块同名全局；跨模块用 `mod.GLOBAL`。

### 控制流与逻辑

`&&` / `||` 必须**先把操作数归一成 0/1** 再合成。否则长条件链（`lex` 里的
标点判断有 21 项）会误判。

## 关键教训

### 32 位下 `mov [mem], r8` 只能选 al/cl/dl/bl

我最初用 `esi` 存字节值，`modrm` 的 `reg=110` 在 32 位解码成 `dh`，
结果写了高字节，字节缓冲全乱。改成 `edx`（`dl`）才正确。

高位寄存器 `r8-r15` 的字节形式只存在于 x64，32 位代码里用不了。

### 扩容条件的比较方向

```pureg
asm.mov_rm(a, RDX, RBX, ARR_LEN_OFF)
asm.mov_rm(a, RDI, RBX, ARR_CAP_OFF)
asm.cmp_rr(a, RDX, RDI)
asm.jcc(a, asm.CC_L, no_grow, 0)   // 错！这是 cap < len 才跳
```

`cmp a,b` + `jl` 判的是 `a < b`。想表达 `len < cap` 就跳，必须 `cmp len,cap`。
写反会导致**每次 push 都扩容**，进而触发 TD-1（旧句柄失效），
表现为数据静默丢失。

### 结构体数组 push 不能假设接收者是裸变量

`callee.sval == "push"` 时接收者可能是 `items`（裸标识符），也可能是
`toks.items`（字段访问）。统一走「先算句柄进 eax，再压栈取回」的路径。

## 验证

每个特性都有独立的最小用例，全部通过后才进入下一项：

```
struct   -> 25 / 6
数组     -> 3 / 6 / 18 / 113 / 10
字符串   -> 5 / 117 / Pure / 42
逻辑链   -> OK
跨模块全局 -> 7 / 99 / 100
```
