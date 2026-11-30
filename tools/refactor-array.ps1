# 把数组从「句柄即数据块」改成「固定头 + 可搬移数据」
# 一次性、可重复执行的重构脚本

$ErrorActionPreference = "Stop"
$Root = "E:\Project\pureg"
Set-Location $Root

# =====================================================================
# 1) lib/emit.pg
# =====================================================================
$p = "lib/emit.pg"
$src = [System.IO.File]::ReadAllText($p).Replace("`r`n", "`n")
[System.IO.File]::WriteAllText($p, $src)

# --- 1a. 布局常量 + gen_arr_new ---
$oldBlock = @'
var ARR_LEN_OFF: int = 0
var ARR_CAP_OFF: int = 4
var ARR_DATA_OFF: int = 8
var ARR_INIT_CAP: int = 4096

// 新建空数组：eax = 句柄
fn void gen_arr_new(Ctx c){
	var a = c.a
	asm.mov_ri(a, asm.RAX, ARR_DATA_OFF + ARR_INIT_CAP * 4)
	rt.rt_emit_alloc(a, c.img, c.rti)
	asm.mov_ri(a, asm.RCX, ARR_INIT_CAP)
	asm.mov_mr(a, asm.RAX, ARR_CAP_OFF, asm.RCX)
	asm.mov_ri(a, asm.RCX, 0)
	asm.mov_mr(a, asm.RAX, ARR_LEN_OFF, asm.RCX)
}
'@
$newBlock = @'
// 固定头 + 可搬移数据：
//
//   变量 ──► [ len ][ cap ][ data_ptr ] ──► [ elem0 ][ elem1 ]...
//             ↑ 头地址恒定        ↑ 扩容只换这里
//
// 头不移动，所以「扩容后调用方持有旧句柄」不再是问题。
var ARR_LEN_OFF: int = 0
var ARR_CAP_OFF: int = 4
var ARR_PTR_OFF: int = 8
var ARR_HDR_SIZE: int = 12
var ARR_INIT_CAP: int = 8

// 新建空数组：eax = 头地址
fn void gen_arr_new(Ctx c){
	var a = c.a
	asm.mov_ri(a, asm.RAX, ARR_HDR_SIZE)
	rt.rt_emit_alloc(a, c.img, c.rti)
	asm.push_r(a, asm.RAX)
	asm.mov_ri(a, asm.RAX, ARR_INIT_CAP * 4)
	rt.rt_emit_alloc(a, c.img, c.rti)
	asm.mov_rr(a, asm.RCX, asm.RAX)
	asm.pop_r(a, asm.RAX)
	asm.mov_mr(a, asm.RAX, ARR_PTR_OFF, asm.RCX)
	asm.mov_ri(a, asm.RCX, ARR_INIT_CAP)
	asm.mov_mr(a, asm.RAX, ARR_CAP_OFF, asm.RCX)
	asm.mov_ri(a, asm.RCX, 0)
	asm.mov_mr(a, asm.RAX, ARR_LEN_OFF, asm.RCX)
}
'@
if (-not $src.Contains($oldBlock)) { throw "1a: block not found" }
$src = $src.Replace($oldBlock, $newBlock)

# --- 1b. gen_arrlit ---
$oldLit = @'
	gen_arr_new(c)                          // eax = 数组句柄
	var i = 0
	while i < pgc.nkids(e) {
		asm.push_r(a, asm.RAX)               // 句柄存栈
		gen_expr(c, ft, pgc.kid(e, i))
		asm.push_r(a, asm.RAX)
		asm.mov_rr(a, asm.RAX, asm.RSP)
		asm.mov_rm(a, asm.RAX, asm.RAX, 4)   // eax = 句柄
		gen_arr_push_value(c)
		asm.add_ri(a, asm.RSP, 4)
		asm.push_r(a, asm.RAX)
		i = i + 1
	}
	asm.pop_r(a, asm.RAX)
'@
$src = [regex]::Replace($src, 'fn void gen_arrlit\(Ctx c, FnTable ft, pgc\.Node e\)\{[\s\S]*?\n\}\n', @"
fn void gen_arrlit(Ctx c, FnTable ft, pgc.Node e){
	var a = c.a
	gen_arr_new(c)
	var i = 0
	while i < pgc.nkids(e) {
		asm.push_r(a, asm.RAX)
		gen_expr(c, ft, pgc.kid(e, i))
		asm.mov_rr(a, asm.RCX, asm.RAX)
		asm.pop_r(a, asm.RAX)
		gen_arr_push_reg(c, asm.RCX)
		i = i + 1
	}
}

"@)

# --- 1c. gen_arr_push_reg ---
$i = $src.IndexOf("// eax = 数组句柄，rcx = 值：追加")
$j = $src.IndexOf("// 栈顶是值，eax 是数组句柄；把值追加到末尾")
if ($i -lt 0 -or $j -lt 0) { throw "1c: push_reg markers not found" }
$pushReg = @'
// eax = 头地址，rcx = 值：追加。返回 eax = 头（不变）
fn void gen_arr_push_reg(Ctx c, int valreg){
	var a = c.a
	var no_grow = asm.asm_label(a)

	asm.mov_rr(a, asm.RBX, asm.RAX)                // rbx = 头
	asm.mov_rm(a, asm.RDX, asm.RBX, ARR_LEN_OFF)
	asm.mov_rm(a, asm.RDI, asm.RBX, ARR_CAP_OFF)
	asm.cmp_rr(a, asm.RDX, asm.RDI)
	asm.jcc(a, asm.CC_L, no_grow, 0)
	asm.push_r(a, valreg)
	asm.mov_rr(a, asm.RAX, asm.RBX)
	gen_arr_grow(c)
	asm.pop_r(a, valreg)

	asm.asm_bind(a, no_grow)
	asm.mov_rm(a, asm.RDX, asm.RBX, ARR_LEN_OFF)
	asm.mov_rm(a, asm.RSI, asm.RBX, ARR_PTR_OFF)
	asm.mov_rr(a, asm.RDI, asm.RDX)
	asm.shl_ri(a, asm.RDI, 2)
	asm.add_rr(a, asm.RSI, asm.RDI)
	asm.mov_mr(a, asm.RSI, 0, valreg)
	asm.inc_r(a, asm.RDX)
	asm.mov_mr(a, asm.RBX, ARR_LEN_OFF, asm.RDX)
	asm.mov_rr(a, asm.RAX, asm.RBX)
}

'@
$src = $src.Substring(0, $i) + $pushReg + $src.Substring($j)

# --- 1d. 删除旧的 gen_arr_push_value（整段）---
$i = $src.IndexOf("// 栈顶是值，eax 是数组句柄；把值追加到末尾")
if ($i -lt 0) { throw "1d: push_value marker not found" }
$tail = $src.Substring($i)
$braceIdx = $tail.IndexOf("}")
# 找该函数结尾：从 marker 开始找第一个单独的 "}" 行
$lines = $src.Substring($i).Split("`n")
$endOffset = 0
foreach ($ln in $lines) {
    $endOffset += $ln.Length + 1
    if ($ln.Trim() -eq "}") { break }
}
$src = $src.Substring(0, $i) + $src.Substring($i + $endOffset)

# --- 1e. gen_arr_grow ---
$i = $src.IndexOf("// eax = arr（会被破坏），扩容到 cap*2")
$j = $src.IndexOf("// 把寄存器里的值归一成 0 或 1")
if ($i -lt 0 -or $j -lt 0) { throw "1e: grow markers not found" }
$grow = @'
// eax = 头地址：扩容数据块并把新地址写回头。返回 eax = 头（不变）
fn void gen_arr_grow(Ctx c){
	var a = c.a
	var l = asm.asm_label(a)
	var d = asm.asm_label(a)

	asm.push_r(a, asm.RBX)
	asm.push_r(a, asm.RSI)
	asm.push_r(a, asm.RDI)

	asm.mov_rr(a, asm.RBX, asm.RAX)
	asm.mov_rm(a, asm.RCX, asm.RBX, ARR_CAP_OFF)
	asm.shl_ri(a, asm.RCX, 1)
	asm.push_r(a, asm.RCX)
	asm.mov_rr(a, asm.RAX, asm.RCX)
	asm.shl_ri(a, asm.RAX, 2)
	rt.rt_emit_alloc(a, c.img, c.rti)
	asm.mov_rr(a, asm.RDI, asm.RAX)

	asm.mov_rm(a, asm.RDX, asm.RBX, ARR_LEN_OFF)
	asm.mov_rm(a, asm.RSI, asm.RBX, ARR_PTR_OFF)
	asm.mov_ri(a, asm.RAX, 0)
	asm.asm_bind(a, l)
	asm.cmp_rr(a, asm.RAX, asm.RDX)
	asm.jcc(a, asm.CC_GE, d, 0)
	asm.push_r(a, asm.RCX)
	asm.mov_rr(a, asm.RCX, asm.RAX)
	asm.shl_ri(a, asm.RCX, 2)
	asm.add_rr(a, asm.RCX, asm.RSI)
	asm.mov_rm(a, asm.RCX, asm.RCX, 0)
	asm.push_r(a, asm.RDX)
	asm.mov_rr(a, asm.RDX, asm.RAX)
	asm.shl_ri(a, asm.RDX, 2)
	asm.add_rr(a, asm.RDX, asm.RDI)
	asm.mov_mr(a, asm.RDX, 0, asm.RCX)
	asm.pop_r(a, asm.RDX)
	asm.pop_r(a, asm.RCX)
	asm.inc_r(a, asm.RAX)
	asm.jmp_rel32(a, l, 0)

	asm.asm_bind(a, d)
	asm.pop_r(a, asm.RCX)
	asm.mov_mr(a, asm.RBX, ARR_PTR_OFF, asm.RDI)
	asm.mov_mr(a, asm.RBX, ARR_CAP_OFF, asm.RCX)
	asm.mov_rr(a, asm.RAX, asm.RBX)

	asm.pop_r(a, asm.RDI)
	asm.pop_r(a, asm.RSI)
	asm.pop_r(a, asm.RBX)
}

'@
$src = $src.Substring(0, $i) + $grow + $src.Substring($j)

# --- 1f. gen_index ---
$oldIdx = @'
	asm.shl_ri(a, asm.RAX, 2)
	asm.add_ri(a, asm.RAX, ARR_DATA_OFF)
	asm.pop_r(a, asm.RCX)
	asm.add_rr(a, asm.RAX, asm.RCX)
	asm.mov_rm(a, asm.RAX, asm.RAX, 0)
}
'@
$newIdx = @'
	asm.pop_r(a, asm.RCX)
	asm.shl_ri(a, asm.RAX, 2)
	asm.mov_rm(a, asm.RCX, asm.RCX, ARR_PTR_OFF)
	asm.add_rr(a, asm.RAX, asm.RCX)
	asm.mov_rm(a, asm.RAX, asm.RAX, 0)
}
'@
if (-not $src.Contains($oldIdx)) { throw "1f: index not found" }
$src = $src.Replace($oldIdx, $newIdx)

# --- 1g. 索引赋值 ---
$oldSet = @'
			asm.shl_ri(a, asm.RAX, 2)
			asm.add_ri(a, asm.RAX, ARR_DATA_OFF)
			asm.pop_r(a, asm.RCX)
			asm.add_rr(a, asm.RAX, asm.RCX)
			asm.pop_r(a, asm.RCX)
			asm.mov_mr(a, asm.RAX, 0, asm.RCX)
'@
$newSet = @'
			asm.shl_ri(a, asm.RAX, 2)
			asm.pop_r(a, asm.RCX)
			asm.mov_rm(a, asm.RCX, asm.RCX, ARR_PTR_OFF)
			asm.add_rr(a, asm.RAX, asm.RCX)
			asm.pop_r(a, asm.RCX)
			asm.mov_mr(a, asm.RAX, 0, asm.RCX)
'@
if (-not $src.Contains($oldSet)) { throw "1g: index assign not found" }
$src = $src.Replace($oldSet, $newSet)

[System.IO.File]::WriteAllText($p, $src)
Write-Host "emit.pg rewritten"

# =====================================================================
# 2) lib/rt.pg
# =====================================================================
$p2 = "lib/rt.pg"
$src2 = [System.IO.File]::ReadAllText($p2).Replace("`r`n", "`n")
[System.IO.File]::WriteAllText($p2, $src2)

$old2 = @'
var RT_ARR_LEN_OFF: int = 0
var RT_ARR_CAP_OFF: int = 4
var RT_ARR_DATA_OFF: int = 8
'@
$new2 = @'
var RT_ARR_LEN_OFF: int = 0
var RT_ARR_CAP_OFF: int = 4
var RT_ARR_PTR_OFF: int = 8
var RT_ARR_HDR_SIZE: int = 12
'@
if (-not $src2.Contains($old2)) { throw "2a: rt constants not found" }
$src2 = $src2.Replace($old2, $new2)

# writeBytes：lea -> 读 ptr
$old2b = "	asm.lea(a, asm.RDX, asm.RBX, RT_ARR_DATA_OFF)"
$new2b = "	asm.mov_rm(a, asm.RDX, asm.RBX, RT_ARR_PTR_OFF)"
if (-not $src2.Contains($old2b)) { throw "2b: writeBytes lea not found" }
$src2 = $src2.Replace($old2b, $new2b)

# sb_push_byte 写入
$old2c = @'
	asm.mov_rm(a, asm.RCX, asm.RBX, RT_ARR_LEN_OFF) // rcx = len
	asm.mov_rr(a, asm.RDI, asm.RBX)
	asm.add_ri(a, asm.RDI, RT_ARR_DATA_OFF)
	asm.add_rr(a, asm.RDI, asm.RCX)
'@
$new2c = @'
	asm.mov_rm(a, asm.RCX, asm.RBX, RT_ARR_LEN_OFF) // rcx = len
	asm.mov_rm(a, asm.RDI, asm.RBX, RT_ARR_PTR_OFF) // rdi = data
	asm.add_rr(a, asm.RDI, asm.RCX)
'@
if (-not $src2.Contains($old2c)) { throw "2c: sb_push not found" }
$src2 = $src2.Replace($old2c, $new2c)

# sb_str
$old2d = @'
	asm.mov_rm(a, asm.RCX, asm.RBX, RT_ARR_LEN_OFF)
	// data[len] = 0
	asm.mov_rr(a, asm.RDX, asm.RBX)
	asm.add_ri(a, asm.RDX, RT_ARR_DATA_OFF)
	asm.add_rr(a, asm.RDX, asm.RCX)
	asm.mov_bai_at(a, asm.RDX, 0)
	// 返回 &data[0]
	asm.mov_rr(a, asm.RAX, asm.RBX)
	asm.add_ri(a, asm.RAX, RT_ARR_DATA_OFF)
'@
$new2d = @'
	asm.mov_rm(a, asm.RCX, asm.RBX, RT_ARR_LEN_OFF)
	asm.mov_rm(a, asm.RDX, asm.RBX, RT_ARR_PTR_OFF)
	asm.add_rr(a, asm.RDX, asm.RCX)
	asm.mov_bai_at(a, asm.RDX, 0)
	asm.mov_rm(a, asm.RAX, asm.RBX, RT_ARR_PTR_OFF)
'@
if (-not $src2.Contains($old2d)) { throw "2d: sb_str not found" }
$src2 = $src2.Replace($old2d, $new2d)

[System.IO.File]::WriteAllText($p2, $src2)
Write-Host "rt.pg rewritten"
