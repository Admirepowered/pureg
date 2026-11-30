# 0009 — 三级自举贯通，但原生 fixpoint 未达成

**状态**：里程碑 + 已知缺陷

---

## 达成

```
pg.exe      (由 pgc 编译, 386 KB)
   │ 编译 bin/pg.pg
   ▼
self.exe    (194 048 字节, 可运行)
   │ 编译 bin/pg.pg
   ▼
self2.exe   (194 048 字节, 可运行)
```

**三级贯通。** `self.exe` 能编译任意普通程序并产出可运行的 exe：

```
self.exe demo/main.pg  →  42 / 42 / 42   ✓
```

## 但 fixpoint 未达成

```
self.exe   380B237F...89C48
self2.exe  A4DF037E...534FB     ← 大小相同 (194048)，内容不同
```

`self2.exe` 虽然能启动，但字符串处理有缺陷：

```
self2.exe demo/main.pg
  → "unexpected top-level token 'fn'"（应该编译成功）
  → 错误信息里混有损坏字符
  → 路径匹配失败（"找不到源文件"）
```

**说明 `self.exe` 生成的代码与 `pg.exe` 生成的存在差异。**
`pg.exe` 编译 `pgc.pg` 时正确，但 `self.exe`（同样一段逻辑、不同的机器码）编译
`pgc.pg` 时在字符串/常量池上出了偏差。

---

## TD-1 已根治

原设计「句柄即数据块」在扩容后让调用方持有失效指针。
新设计「固定头 + 可搬移数据」：

```
变量 ──► [ len ][ cap ][ data_ptr ] ──► [ data... ]
          ↑ 头地址恒定        ↑ 扩容只换这里
```

**验收**（跨越多次扩容）：

```pureg
var xs: int[:] = []
while i < 10000 { xs.push(i); i = i + 1 }
xs.len()   → 10000  ✓
xs[0]      → 0      ✓
xs[9999]   → 9999   ✓
xs[5000]   → 5000   ✓
```

`ARR_INIT_CAP` 从 4096 降回 8（真正的倍增扩容），内存占用大幅下降。

这也是本次三级贯通的前提：`bin/pg.pg` 有 293 个函数，
`PgOut` 要 push 十多万字节，4096 容量根本不够。

---

## 顺带修掉的 `truncate`

`pgc.scope_restore` 用 `arr.truncate(n)` 恢复块作用域。后端没实现这个方法，
导致 `self.exe` 里块作用域从不恢复，报「变量在同一块内重复声明」。

补上：

```pureg
if callee.sval == "truncate" && argc == 1 {
    // 头.len = n
}
```

---

## 下一步：定位 self → self2 的差异

怀疑方向（按可能性排序）：

### 1. 字符串常量池地址计算

`ctx_str` 返回 `IMAGE_BASE + TEXT_RVA + off`。`self.exe` 编译时如果
`TEXT_RVA` 常量读错（跨模块 `pe.TEXT_RVA` 未被 import 到 `emit` 以外），
所有字符串字面量都会指向错误位置。

**验证方法**：让 `self2.exe` 打印它自己的 `keys` 全局，看是否等于关键字表。

### 2. `.idata` 大小差异

```
pg.exe 生成的 self.exe :  .idata vs=360
```
`self.exe` 生成的 `self2.exe` 也是 360。这个看起来一致。

### 3. `rt_emit_*` 片段在 `self.exe` 里的编码差异

`self.exe` 由 `pg.exe` 生成，它的 `rt_emit_*` 函数体与 `pg.exe` 自己的
（C 编译的）实现可能有细微差别，导致生成的机器码不同。

**验证方法**：对比 `pg.exe` 与 `self.exe` 编译同一份 `demo/main.pg` 产出的 exe，
逐字节 diff，找出第一处差异。

---

## 教训

「三级贯通」不等于「fixpoint」。前者证明链路能走通，
后者才证明编译器对自己是**行为一致**的。

`pg.exe → self.exe` 这一段是 C 后端产物，`self.exe → self2.exe` 是原生后端
自产自销。两者行为不同的地方，就是原生后端还没完全对齐 C 后端的地方。

---

## 补充验证（本轮实测）

`pg.exe` 与 `self.exe` 在下列输入上产出**逐字节相同**的 exe：

| 输入 | 大小 | SHA256 前缀 |
|---|---|---|
| `printInt(7)` | 2560 | `4DF96746D67099A1` |
| 多字符串（4 个） | 2560 | `53d4088dae600095` |
| 200 个全局字符串 | — | `B007B74B7D87A5A0` |

数组完整性：

| 测试 | 结果 |
|---|---|
| 20000 元素跨多次扩容，值校验 | `bad=0` ✓ |
| 10000 元素 len/首/尾/中 | `10000/0/9999/5000` ✓ |

字符串 `at()` + `& 0xFF`：两版本均输出 `97..102` ✓

**结论**：原生后端与 C 后端在常规规模上已完全对齐。
差异只在 `bin/pg.pg`（293 函数 / 19 万字节 `.text` / 约 4.7 万元素常量池）时出现，
且有 48 字节的池大小偏差与个别字节损坏。

下一步需要针对超大输入做专项排查：
1. 在 `pgc.pg` 里插入「池长度自检」，对比 `collect` 结束时的 `pool.len()`
2. 检查 `gen` 阶段是否有 `ctx_str` 追加了 `collect` 未收录的字符串
3. 若确认为池地址越界，检查 `TEXT_RVA + off` 在大偏移下的溢出