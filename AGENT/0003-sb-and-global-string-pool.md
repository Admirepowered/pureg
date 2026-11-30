# 0003 — sb 字节缓冲与全局字符串常量池

**状态**：完成

这两个是目前为止影响最大的修复，值得单独记录。

---

## 一、sb 字节缓冲

`pgc.lex()` 里处理字符串字面量和注释要用 `os.sb()`。后端完全没有这个类型，
`self.exe` 一进入 `lex` 就崩。

### 实现

复用数组布局 `[len][cap][data]`，元素 1 字节：

| 方法 | 说明 |
|---|---|
| `pushChar(c)` | 追加一个字节 |
| `push(s)` | 追加整个字符串 |
| `len()` | 当前长度 |
| `str()` | 原地补 NUL 后返回 `&data[0]` |
| `clear()` | len 归零 |

### 三个独立 bug

1. **字节寄存器选错**：`mov [mem], r8` 用了 `esi` → 实际写成 `dh`。
   改走 `edx`/`dl`。
2. **扩容条件比较方向反了**：`cmp cap,len` + `jl` 表达不了 `len < cap`，
   导致每次都扩容。
3. **`sb.str()` 的 NUL 写错位置**：要先算 `data[len] = 0` 再返回 `&data[0]`，
   我一开始把 `[rax]` 写成了 0，直接覆盖了 len 字段。

---

## 二、全局字符串常量池（影响面最大）

### 现象

```pureg
var g1: string = "hello"

fn void main(){
    os.print(g1)        // 打印出 \x89%4@  这种机器码
    os.printInt(g1.len())  // 7 而不是 5
}
```

### 根因

`build()` 里收集字符串常量只遍历了 `N_FUNC`：

```pureg
if d2.kind == pgc.N_FUNC { collect_strings(c, d2) }
```

全局变量初始化表达式里的字符串**完全没进常量池**。于是 `ctx_str` 返回的
addend 相对一个空池计算，最终指向 `.text` 起点——也就是入口桩的机器码。

### 后果链

这个 bug 的破坏力远超表面。`pgc` 的整个关键字表和错误信息全靠全局字符串：

```pureg
var keys: string = "import public fn let var if else ..."
```

`keys` 指向机器码 → `split_keys()` 切出垃圾 → `keylist` 全错 →
`is_keyword("fn")` 返回 false → **所有关键字被当成标识符** →
`parse_module` 报 "unexpected top-level token 'fn'"。

一个 collect 的遗漏，表现为解析器完全不工作。

### 修复

```pureg
if d2.kind == pgc.N_FUNC || d2.kind == pgc.N_GLOBAL {
    collect_strings(c, d2)
}
```

### 教训

**常量池/字面量表的收集必须覆盖所有会生成代码的 AST 节点类型。**
新增节点类型（如未来的 `enum`、`match`）时要同步检查 `collect_strings`。

---

## 三、栈大小

`SizeOfStackCommit` 从 4KB 提到 1MB。

`parse_expr → parse_or → parse_and → parse_eq → parse_rel → parse_bitor
→ ... → parse_primary` 是 7 层递归，每层帧 256 字节。加上 `pgc` 自身的
多层调用，4KB 提交页在多级递归下耗尽。

**这一条对任何递归深度大的用户程序都适用**，不只是编译器。

---

## 四、`toInt` / `toFloat`

后端的字符串转整数缺失。`lex` 处理数字 token 时 `w.toInt()` 直接崩。

实现 `rt_emit_str_to_int`：支持可选负号、十进制数字、遇非数字停止。
`toFloat` 暂时复用同一实现（float 按整数截断，见 TD-3）。
