# 0008 — TD-1 根治：数组改为「固定头 + 可搬移数据」

**状态**：已修复

---

## 为什么必须现在修

上一轮用 `ARR_INIT_CAP = 4096` 规避，本轮撞上了：

```
self.exe 编译 70 个函数的程序 → 成功
self.exe 编译 85 个函数的程序 → 崩溃
pg.exe   编译 85 个函数的程序 → 正常
```

定位过程：所有 `emit.build` 阶段探针都打印，崩在 `pe.pe_build()`。
而 `pe_build` 往 `PgOut.b`（`int[:]`）里 push 每个字节——
85 个函数产出约 4600 字节，**正好越过 4096**。

把 `ARR_INIT_CAP` 临时提到 65536，`n=85` 立刻通过。**TD-1 被实证触发。**

这不是"以后可能出问题"，是"现在就在出错"。

---

## 原设计的问题

```
变量 ──► [ len ][ cap ][ data... ]      ← 句柄就是数据块本身
```

扩容时 `HeapAlloc` 新块、拷贝旧数据、返回新句柄，
但**变量里存的还是旧地址**。

---

## 新设计：句柄指向不可移动的头

```
变量 ──► [ cap ][ len ][ data_ptr ] ──► [ data... ]
          ↑ 头永不移动        ↑ 扩容只换这里
```

现在 `push` 扩容时：
1. `HeapAlloc` 新的 data 块
2. 拷贝旧 data
3. **把新 data 指针写回头的 `data_ptr`**（头地址不变）
4. 变量的句柄依然有效

---

## 实现

### 布局常量

```pureg
var ARR_LEN_OFF: int = 0        // 头内：当前长度
var ARR_CAP_OFF: int = 4        // 头内：容量
var ARR_PTR_OFF: int = 8        // 头内：data 指针
var ARR_HDR_SIZE: int = 12      // 头大小
```

（`lib/emit.pg` 的 `ARR_*` 与 `lib/rt.pg` 的 `RT_ARR_*` 必须保持一致）

### `gen_arr_new`

```
头 = HeapAlloc(12)
data = HeapAlloc(cap * 4)
头.len = 0; 头.cap = cap; 头.ptr = data
返回 头
```

### 访问元素

```
地址 = 头.ptr + i * 4        （先读 ptr，再加偏移）
```

### `push` 扩容

```
if 头.len == 头.cap:
    newcap = cap * 2
    newdata = HeapAlloc(newcap * 4)
    拷贝 头.ptr[0..len) -> newdata
    头.cap = newcap
    头.ptr = newdata         ← 关键：写回头里
头.ptr[len] = value
头.len++
```

---

## 改动清单

| 位置 | 改动 |
|---|---|
| `lib/emit.pg` `ARR_*` | 新增 `ARR_PTR_OFF` / `ARR_HDR_SIZE`，语义改为头布局 |
| `lib/emit.pg` `gen_arr_new` | 分配头 + 数据两块 |
| `lib/emit.pg` `gen_arr_grow` | 只换 data，写回头 |
| `lib/emit.pg` `gen_arr_push_reg` | 读 `头.ptr` 定位 |
| `lib/emit.pg` `gen_index` | 读 `头.ptr` 定位 |
| `lib/emit.pg` 索引赋值 | 同上 |
| `lib/rt.pg` `RT_ARR_*` | 同步布局 |
| `lib/rt.pg` `sb_*` | 同步（sb 复用数组布局） |
| `lib/rt.pg` `writeBytes` | 同步读 ptr |

---

## 验收测试

**必须跨越扩容边界**：

```pureg
fn void main(){
    var xs: int[:] = []
    var i = 0
    while i < 10000 {
        xs.push(i)
        i = i + 1
    }
    os.printInt(xs.len())      // 10000
    os.printInt(xs[0])         // 0
    os.printInt(xs[9999])      // 9999
}
```

以及原有的规模测试（85 / 150 / 300 个函数）。

---

## 附带收益

- `ARR_INIT_CAP` 可以回到 8（真正的倍增扩容），内存占用大幅下降
- `PgOut`（PE 字节缓冲）不再有 4KB 上限，能生成任意大小的 exe
- `sb` 字节缓冲不再有上限，`pgc.lex` 能处理任意大的源文件
