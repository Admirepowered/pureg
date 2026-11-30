# 0011 — 栈帧固定 256 字节导致局部槽溢出

**状态**：已修复（但未解决 `at()` 的最终问题）

---

## 现象

`self.exe` 生成的程序里，`s.at(8)` 返回 `8` 而不是 `'0'`(48)，
且生成的目标代码里 `8B 05`（读绝对地址）出现 **0 次** ——
说明 `at()` 里那条 `mov_r_ea(RCX, slot)` 根本没生成。

## 排查路径

1. 单独验证 `asm.mov_r_ea` —— 两版都正确产生 6 字节 ✓
2. 单独验证 `mov_ea_r(slot, RAX)` 作为语句 —— 正确 ✓
3. 验证 `rt_slot(...)` 作为实参 —— 正确 ✓
4. 统计 `gen_call` 的 `var` 数量 —— 31 个（124 字节，够）
5. **统计 `gen_expr` —— 89 个 var = 356 字节**

`gen_function` 里写的是：

```pureg
// 采用 64 槽 = 256 字节，足够本子集使用。
asm.sub_ri(a, asm.RSP, 256)
```

`gen_expr` 需要 356 字节 → **局部槽 `[ebp-356]` 落在 `esp` 之下**，
被后续 `call` 压入的返回地址和参数覆盖。

`slot_add` 是函数级作用域且**不重用槽位**：
每个 `var`（含嵌套 if 块里的）各占 4 字节。

### 溢出函数清单

| 函数 | var 数 | 需要 | 256 字节够吗 |
|---|---|---|---|
| `gen_expr` | 89 | 356 B | ✗ |
| `gen_index` | 67 | 268 B | ✗ |
| `gen_function` | 65 | 260 B | ✗ |
| `gen_call` | 31 | 124 B | ✓ |
| `gen_stmt` | 13 | 52 B | ✓ |

## 修复

```pureg
var nslots = count_local_vars(fnode) + 8
if nslots < 1280 { nslots = 1280 }
asm.sub_ri(a, asm.RSP, nslots * 4)
```

配套新增 `count_local_vars` / `count_vars_in` 递归统计 `N_LET` 节点。

1280 槽 = 5 KB 保底，覆盖最大的 `gen_expr`，同时不至于让深递归栈过早耗尽
（`parse_expr` 链 7 层 × 5 KB = 35 KB，加上 1 MB 栈提交足够）。

## 效果

- `pg.exe` 编 `demo/atm.pg` 从「返回值错误」变成完全正确
- `pg.exe` 编 `demo/main.pg` / `feat.pg` 回归正常
- **`self.exe` 编同一程序仍返回 8**

## 仍未解决

`self.exe` 的 `at()` 仍不生成 `mov_r_ea`。帧大小已排除，
`asm.mov_r_ea` 本身已排除，`rt_slot` 实参已排除。

**下一个怀疑点**：`count_local_vars` 在 `self.exe` 里对第二个函数崩溃
（`cv.pg` 测试：`pg.exe` 输出 `9,1`，`self.exe` 只输出 `9` 就崩）。
说明 `count_vars_in` 的递归在 `self.exe` 生成的代码里有缺陷 ——
这可能与 `at()` 的问题同源（都是递归 + 索引组合）。

## 教训

**栈帧大小不能写死。** 只要函数的局部变量数随代码演进增长，
固定帧就一定会溢出，且症状是「生成的代码随机丢几条指令」——
比崩溃更难查，因为编译器本身不报错。

**登记规则**：任何 `gen_*` 函数新增 `var` 时，帧大小自动跟着涨（已改成动态），
不需要手动维护。
