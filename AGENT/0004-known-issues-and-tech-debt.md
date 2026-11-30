# 0004 — 数组扩容技术债与自举进度

**状态**：进行中（自举未闭环）

本轮登记一个**已用规避手段绕开、但未来一定会爆发**的问题，并记录自举的当前卡点。

---

## TD-1：数组扩容后旧句柄失效（重要）

### 机制

数组在目标代码里的布局：

```
[ len:4 ][ cap:4 ][ data... ]     ← 变量保存的是指向 len 的指针（"句柄"）
```

`push` 时若 `len == cap`，触发扩容：

```
gen_arr_grow:
    1. HeapAlloc(8 + newcap*4)      分配新块
    2. 把旧块的 [0, len) 拷到新块
    3. 返回新句柄
```

问题在第 3 步：**新句柄只返回给了表达式求值结果，调用方的变量没被更新。**

```pureg
var items: int[:] = []
items.push(1)     // 未扩容，items 仍有效
...
items.push(5000)  // 扩容！返回新块，但 items 还指着旧块
items[0]          // 读旧块 —— 数据是扩容前的快照
items.push(5001)  // 写旧块 —— 新块完全收不到
```

### 表现特征

**不崩溃。** 这是最麻烦的地方：

- 读操作拿到过期数据
- 写操作静默丢失
- 数组 `len` 会"跳回"旧值
- 排查时看着像逻辑 bug，实际是内存模型问题

### 当前规避

```pureg
var ARR_INIT_CAP: int = 4096
```

初始容量给足，正常使用不触发扩容。

### 为什么没正经修

两个方向成本都不低：

| 方案 | 做法 | 代价 |
|---|---|---|
| **A. 固定头 + 可搬移数据** | 句柄指向堆上一个稳定的小头 `{cap, *data}`，扩容只换 `data` | 所有访问多一次间接寻址；`gen_index` / `gen_arr_push_reg` / `gen_arr_push_value` / `len` / `sb_str` 全要改 |
| **B. push 回写句柄** | `arr.push(x)` 返回新句柄，调用方必须回写 | 调用约定要改；`arr.push(x)` 不能再当语句丢弃（现在大量这么用） |

### 风险场景（一定会遇到）

1. **大文件解析**：把整个文件按行/按 token 拆开，元素数轻易过万
   （`pgc` 自己解 `bin/pg.pg` 就有 10 万+ token）
2. **递归 + 收集**：递归函数里往共享数组 push，深度放大分配量
3. **长循环累积**：用户写 `while` 收集数据是最自然的写法，最容易踩到
4. **`pgc` 自身的多张表**：`toks`、`mods`、`fns`、`structs`、`loaded`、
   `include_dirs` —— 任何一张超过 4096 都会静默出错

### 建议修复顺序

**先做方案 A**（固定头 + 可搬移数据）：

```
句柄 → [ cap:4 ][ len:4 ][ data_ptr:4 ]    ← 头在堆上，永不移动
                              ↓
                        HeapAlloc 的数据块
```

改动集中在 `lib/emit.pg` 的 `ARR_*` 常量与三个函数：
`gen_arr_new` / `gen_arr_push_reg` / `gen_arr_push_value`，
加上 `gen_arr_grow` 与 `gen_index`。后端其余部分不受影响。

**修复后必须加的测试**：

```pureg
fn void main(){
    var xs: int[:] = []
    var i = 0
    while i < 10000 {          // 明确跨越扩容边界
        xs.push(i)
        i = i + 1
    }
    os.printInt(xs.len())      // 必须 10000
    os.printInt(xs[0])         // 0
    os.printInt(xs[9999])      // 9999
}
```

---

## 其他技术债

### TD-2 无内存回收

`HeapAlloc` 只借不还。编译器是短命进程无所谓；
用户程序若在循环里反复分配字符串（`trim` / `substr` / `strcat` / `itoa` 都分配），
内存会持续增长。**明确接受，不做 GC。**

### TD-3 float 按整数截断

后端把 float 字面量直接截断成 int。文档/网络场景用不到浮点；
要做统计/图形就必须补定点或 x87。

### TD-4 字符串工具返回堆内存

`trim` / `replaceAll` / `substr` / `strcat` / `itoa` 每次都新分配。
配合 TD-2，长循环里拼接字符串会涨内存。

### TD-5 字符串比较是 O(n)

`==` 走 `rt_emit_streq` 逐字节扫描，直到 NUL。
没有长度前缀，无法提前判长。

### TD-6 `collect_strings` 需要跟着 AST 演进

见 [0003](0003-sb-and-global-string-pool.md)。新增会生成代码的 AST 节点类型时，
必须同步更新 `collect_strings` 的遍历条件，否则该节点里的字符串字面量
会指向 `.text` 起点（机器码）。这个 bug 极难定位。

---

## 自举进度

### 已完成

```
pg.exe 编译 bin/pg.pg  →  self.exe (186 KB)  ✓
self.exe 无参数运行      →  正确输出 "pg: 当前目录没有 main.pg" 并退出 1  ✓
self.exe 读文件          →  ✓
self.exe lex             →  完整通过，14 个 token 全部正确  ✓
```

### 当前卡点

`parse_primary` 的标识符分支执行完 `mknode1` 之后崩溃。

已排除的可能（都有独立最小用例验证通过）：

- 结构体返回 + 调用方写字段：`21 / os / 99` ✓
- token 数组读写 + `peek_kind` 越界保护：`1 / os / 5` ✓
- `is_kw` 的 `||` 链：`0 / 1 / 0 / NO` ✓
- 懒初始化 + 全局数组 push：`0 / 1 / 3 / 0` ✓
- `parse_primary` 完整等价形态：`21 / os / 42 / 1` ✓

### 下一步

在 `parse_primary` 的 `n.line = ln` 与 `return n` 之间插入更细的探针，
重点怀疑：

1. `parse_primary` 内部多个 `var n` 在不同 `if` 块里声明，
   而 `slot_add` 是函数级作用域 → 槽位可能被后续 `if` 块复用覆盖
2. `tok_push` / `mknode1` 的深调用破坏了 `parse_primary` 的帧

---

## 本轮其他修复

- `SizeOfStackCommit` 4KB → 1MB（深度递归必需）
- `collect_strings` 覆盖 `N_GLOBAL`
- `toInt` / `toFloat` 运行时实现
- `sb` 完整实现（pushChar / push / str / len / clear）
