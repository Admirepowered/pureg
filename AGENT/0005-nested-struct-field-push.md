# 0005 — 嵌套结构体数组 push 崩溃（本轮定位）

**状态**：已复现，未修复

---

## 现象

`self.exe` 的 `parse_postfix` 处理 `.` 字段访问时崩溃。

探针定位到精确语句：

```pureg
if is_punct(".") {
    var ln = cur_line()
    tp = tp + 1
    var fa = mknode(N_FIELDACC)
    fa.line = ln                  // [D2] 通过
    fa.sval = expect_member()     // [D3] 通过
    addk(fa, e)                   // <-- 崩在这里
    e = fa
    continue
}
```

---

## 最小复现

```pureg
struct Node {
    public int kind
    public string sval
    public NodeList kids
}

struct NodeList {
    public Node[:] items
}

fn void addk(Node n, Node k){ n.kids.items.push(k) }

fn Node mkn(int k, string s){
    var n = Node.new()
    n.kind = k
    n.sval = s
    return n
}

fn Node parse_primary(){ return mkn(21, "os") }

fn void main(){
    var e = parse_primary()
    os.print("[1]")            // 通过
    var fa = mkn(27, "printInt")
    os.print("[2]")            // 通过
    addk(fa, e)                // 崩溃
    os.print("[3]")
}
```

输出 `[1][2]` 后退出码 `0xC0000005`。

---

## 反汇编证据

```
403111: 8b 40 08    mov 0x8(%eax),%eax    ; fa.kids  (Node 偏移 8)
403117: 8b 45 f8    mov -0x8(%ebp),%eax   ; <-- 直接跳去取 k，中间少了 items 的解引用
```

`fa.kids` 拿到的是 `NodeList*`，还需要一次 `mov (%eax),%eax` 才能得到
`items`（`NodeList` 里唯一的字段，偏移 0）。生成代码**跳过了这一步**。

---

## 已排除的可能（均有独立最小用例）

| 检查项 | 结果 |
|---|---|
| 单层结构体字段数组 push（`box.items.push(t)`） | ✓ `2 / 1 / aa` |
| 全局结构体字段数组 push | ✓ `start / after push / 1` |
| 数组索引 + 字段赋值（`items[0].kind = 42`） | ✓ `42` |
| 全局数组嵌套字段赋值（`toks.items[i].ival = v`） | ✓ `1 / 77` |
| 跨模块结构体全局读写 | ✓ `1 / 1` |
| `while true` + 嵌套 `while` + `break`/`continue` | ✓ `CALL / ARG / CLOSE / DONE` |
| 同名 `var n` 出现在不同 `if` 块 | ✓ `21 / os / 42` |
| 10 层函数调用链 | ✓ `10` |
| `is_punct` 双函数调用字符串比较 | ✓ `0 / 1 / 1` |

注意：**单层 `box.items.push(t)` 是好的**，只有**两层嵌套**（`fa.kids.items`，
即「结构体 → 结构体字段 → 该结构体内的数组」）才崩。

---

## 怀疑方向

`gen_field` 在字段类型本身是**结构体**（`kids: NodeList`）时，
返回的是指针值本身而非解引用。当它作为 `push` 的接收者时，
`gen_call` 里对 `recv` 求值得到 `NodeList*`，但后续 `gen_arr_push_reg`
期望的是**数组句柄**（即 `items` 的值，位于 `NodeList + 0`）。

也就是说 `gen_call` 的 push 分支没有对「接收者是嵌套字段」的情况
再做一次解引用。

**下一步**：在 `gen_call` 的 `push` 分支里，对 `recv` 求值后
检查 `recv.tname` 是否为 `is_arr(...)`；若不是（说明拿到的是中间结构体指针），
补一次 `mov (%eax),%eax`。更稳妥的做法是让 `gen_field` 在
「字段类型是结构体」时明确返回指针、由使用方决定是否解引用，
并在类型检查阶段给节点打上标记。

---

## 对技术债的影响

这个 bug 与 [TD-1（数组扩容）](0004-known-issues-and-tech-debt.md) **无关**，
是独立的字段访问层级问题。修好之后 `self.exe` 应该能继续推进到
`parse_postfix` 的 `.` 分支之后。
