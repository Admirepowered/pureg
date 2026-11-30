# 0010 — 跨模块常量未限定名导致静默变 0

**状态**：已修复（重要）

---

## 现象

`self.exe`（原生后端产物）编出的程序里，字符串常量池每 8 字节出现一个 `0x08`：

```
期望: str_pad_0 str_pad_1 str_pad_2
实际: str_pad_ 0x08 str_pad_ 0x08 0
```

`0x08` 正好等于 `ARR_INIT_CAP`。而 `0x08` 落在的地址是 `.data + 0`，
也就是 **`RT_STDOUT`（stdout 句柄）所在的位置**。

后果：stdout 句柄被清零 → 之后所有 `os.print` / `os.printInt` 静默失败
（不报错、不崩溃、就是没输出）。这解释了"程序能跑但什么都不打印"。

## 根因

`lib/emit.pg` 里写的是：

```pureg
asm.mov_ea_r(a, rt.rt_slot(RT_SCRATCH), valreg)
```

`RT_SCRATCH` 定义在 `lib/rt.pg`，而 `emit.pg` 里**没有加 `rt.` 前缀**。

PureG 的跨模块全局引用必须写 `mod.NAME`。裸名在找不到同模块定义时
**静默解析成 0**，不报错。

于是 `rt_slot(0)` 返回 `IMAGE_BASE + DATA_RVA + 0` = `0x401000`，
正是 `RT_STDOUT` 的地址。每次数组扩容都往 stdout 句柄写入 cap 值。

## 修复

```pureg
asm.mov_ea_r(a, rt.rt_slot(rt.RT_SCRATCH), valreg)
asm.mov_r_ea(a, valreg, rt.rt_slot(rt.RT_SCRATCH))
```

## 同时修掉的：`.data` 节从未分配

`pe_new()` 里 `p.data` 一直为空数组，导致：

```pureg
var data_vsize = align_up(p.data.len(), SEC_ALIGN)   // = 0
```

`.data` 虚拟大小为 0。所有 `rt_slot()` 写入都落在节外内存。
之前能用纯粹是运气（`.data` 的 RVA 0x1000 与 `.idata` 0x2000 之间有
1 页对齐空隙，槽 0~40 恰好落在空隙里）。

修复：`pe_new()` 预留 256 字节。

```pureg
var i = 0
while i < 256 {
    p.data.push(0)
    i = i + 1
}
```

## 教训（必须写进 AGENT.md）

**跨模块引用任何全局常量/变量，必须写 `mod.NAME`。**
裸名找不到时静默变 0，不报错 —— 这是本项目最难查的一类 bug，
因为它把一个"读取"静默变成了"写地址 0"。

排查方法：全库 grep 裸名常量引用。

```powershell
Select-String -Path lib\*.pg -Pattern '\bRT_[A-Z0-9_]+' |
  Where-Object { $_.Line -notmatch 'rt\.RT_' }
```

---

## 仍未解决

### `s.at(i)` 在扩容边界返回错误值

`at8.pg`：

```pureg
var pool: int[:] = []
fn void addstr(string s){
    var i = 0
    while i < s.len() {
        pool.push(s.at(i) & 0xFF)
        i = i + 1
    }
}
```

`pg.exe` 编出：`9,115,116,114,95,112,97,100,95,48` ✓
`self.exe` 编出：`9,115,116,114,95,112,97,100,95,8` ✗（最后一个是 8）

前 8 个元素正确，第 9 个（索引 8）错误 —— 而索引 8 正是 `pool` 扩容的那次。

静态分析发现：生成的 exe 里 `0x401050`（`RT_SCRATCH2`）只被引用 **1 次**，
而 `mov_ea_r` + `mov_r_ea` 应该产生 **2 次**。说明 `mov_r_ea` 那条指令
没有生成或被跳过。

**下一步**：在 `at()` 生成代码前后加计数探针，确认 `mov_r_ea` 是否被调用；
若被调用说明 `asm.mov_r_ea` 本身在 `self.exe` 里编码错误。
