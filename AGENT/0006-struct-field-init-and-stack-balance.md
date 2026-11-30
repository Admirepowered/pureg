# 0006 — 结构体字段递归初始化与 substr 栈不平衡

**状态**：已修复

这两个 bug 让 `self.exe` 前进了一大步：它现在**能成功编译出程序**。

---

## 一、结构体字段递归初始化（TD-新）

### 现象

```pureg
struct Node {
    public int kind
    public NodeList kids
}
struct NodeList {
    public Node[:] items
}

fn void addk(Node n, Node k){ n.kids.items.push(k) }
```

`addk(fa, e)` 崩溃，退出码 `0xC0000005`。

### 根因

`Type.new()` 只给**数组字段**分配了空数组句柄，**结构体类型字段留了 0（空指针）**。

```
fa.kids = 0            // 空指针
fa.kids.items          // 解引用空指针 -> AV
```

上一轮我只处理了 `is_arr(ftype)`，漏了 `struct_exists(ftype)`。

### 修复

抽出 `gen_struct_new(c, tn)` 递归构造函数，`Type.new()` 对两种字段都初始化：

```pureg
if pgc.is_arr(ft2) || pgc.struct_exists(ft2) {
    if pgc.is_arr(ft2) {
        gen_arr_new(c)              // 空数组句柄
    } else {
        gen_struct_new(c, ft2)      // 递归构造结构体
    }
    // 写回字段
}
```

### 验证

```
[1][2][3] / 1 / 21    单层嵌套字段 push
[1][2][3] / 1         结构体字段作为函数实参
```

### 教训

**结构体的默认值不能是 0。** 任何复合类型字段（数组、结构体）都必须在
`Type.new()` 里递归初始化，否则第一次字段访问就是空指针解引用。

---

## 二、`rt_emit_substr` 栈不平衡

### 现象

```pureg
var kl: string[:] = []
kl.push(s.sub(0, 1))       // 崩溃
```

而 `var x = s.sub(0, 1)` 单独用是好的。

### 根因

`rt_emit_substr` 压了 4 个寄存器，只弹了 2 个：

```pureg
asm.push_r(a, asm.RDX)
asm.push_r(a, asm.RBX)
asm.push_r(a, asm.RSI)
asm.push_r(a, asm.RDI)
...
asm.pop_r(a, asm.RBX)      // 少了 RSI / RDI
asm.pop_r(a, asm.RDX)
```

调用返回后栈比调用前低 8 字节，调用方的局部变量槽被推移。

单独用 `sub` 时，栈错位不影响后续代码（后面没有依赖精确 `esp` 的操作），
所以看不出来。一旦把 `sub` 嵌进 `arr.push(...)`——此时我的实现需要在
栈上暂存数组句柄——错位立刻暴露。

### 修复

补齐 4 个 `pop`。

### 教训

**每个 `emit_*` 运行时片段必须是栈平衡的。** 这个错误能潜伏很久，
只在特定嵌套场景爆发。写这类片段时，push/pop 要成对列出来核对。

---

## 三、`writeBytes` 需要把 int 数组压成字节流

### 现象

`self.exe` 成功编译程序后，产出的 `.exe` 前 4 字节是 `M\x00\x00\x00`，
Windows 报"不是有效的 Win32 应用程序"。

### 根因

PE 生成器里 `pb(w, b)` 往 `int[:]` 里 push，每个字节占一个 int（4 字节）。
`writeBytes` 却把整个数组按原始内存写出去，于是每个字节后面跟 3 个 0。

### 修复

写入前先 `HeapAlloc(len)` 一块紧凑缓冲，逐元素取低字节填入，再写这块缓冲。

### 教训

`int[:]` 当字节缓冲用时，**写文件必须显式压紧**。修改后 `self.exe`
产出的 exe 才能被加载器识别。

---

## 进度

```
self.exe：
  lex                     ✓ 完全通过
  parse_module            ✓ 通过
  parse_primary           ✓ 通过
  parse_postfix (. 分支)  ✓ 通过（本轮修复）
  compile_program 全流程   → 仍有一处崩溃，待下轮定位
```

`self.exe` 已能输出 `pg: demo/noimp.pg -> demo/noimp.exe (N bytes)`，
但生成的 exe 内容仍有问题（本轮已修 writeBytes，需重新验证）。
