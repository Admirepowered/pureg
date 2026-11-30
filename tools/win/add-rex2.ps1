# 把寄存器类指令改造成 x64 兼容：
#   1) x64 下需要 REX.W（64 位操作数）
#   2) inc/dec 的 0x40+r / 0x48+r 单字节形式在 x64 下会与 REX 前缀冲突，
#      必须改成 FF /0 和 FF /1
#   3) mov r64, imm 需要 imm64（B8+r 后跟 8 字节）
# x86 模式（mode=32、寄存器 < 8）产出的字节与改造前完全相同。

$ErrorActionPreference = "Stop"
$f = "E:\Project\pureg\src\asm.pg"
$t = [System.IO.File]::ReadAllText($f).Replace("`r`n", "`n")

$repl = @(
    @(
@'
fn void mov_rr(Asm a, int dst, int src){
	if dst == src { return }
	b8(a, 0x89)
	b8(a, 0xC0 + (src << 3) + dst)
}
'@,
@'
fn void mov_rr(Asm a, int dst, int src){
	if dst == src { return }
	rex_w(a, src, dst)
	b8(a, 0x89)
	b8(a, 0xC0 + ((src & 7) << 3) + (dst & 7))
}
'@),
    # mov r, imm：x64 下 B8+r 后面跟 imm64
    @(
@'
fn void mov_ri(Asm a, int reg, int imm){
	b8(a, 0xB8 + reg)
	b32(a, imm)
}
'@,
@'
fn void mov_ri(Asm a, int reg, int imm){
	if is64(a) {
		rex(a, 1, 0, reg)
		b8(a, 0xB8 + (reg & 7))
		// imm64：低 32 位是值，高 32 位按符号扩展
		b32(a, imm)
		if imm < 0 { b32(a, 0xFFFFFFFF) } else { b32(a, 0) }
		return
	}
	b8(a, 0xB8 + reg)
	b32(a, imm)
}
'@),
    @(
@'
fn void alu_rr(Asm a, int opbase, int dst, int src){
	b8(a, opbase + 1)          // 0x01 add, 0x29 sub, 0x39 cmp, ...
	b8(a, 0xC0 + (src << 3) + dst)
}
'@,
@'
fn void alu_rr(Asm a, int opbase, int dst, int src){
	rex_w(a, src, dst)
	b8(a, opbase + 1)          // 0x01 add, 0x29 sub, 0x39 cmp, ...
	b8(a, 0xC0 + ((src & 7) << 3) + (dst & 7))
}
'@),
    @(
@'
fn void add_ri(Asm a, int reg, int imm){
	if imm >= -128 && imm <= 127 {
		b8(a, 0x83)
		b8(a, 0xC0 + reg)
		b8(a, imm)
		return
	}
	b8(a, 0x81)
	b8(a, 0xC0 + reg)
	b32(a, imm)
}
'@,
@'
fn void add_ri(Asm a, int reg, int imm){
	rex_w(a, 0, reg)
	if imm >= -128 && imm <= 127 {
		b8(a, 0x83)
		b8(a, 0xC0 + (reg & 7))
		b8(a, imm)
		return
	}
	b8(a, 0x81)
	b8(a, 0xC0 + (reg & 7))
	b32(a, imm)
}
'@),
    @(
@'
fn void cmp_ri(Asm a, int reg, int imm){
	if imm >= -128 && imm <= 127 {
		b8(a, 0x83)
		b8(a, 0xF8 + reg)
		b8(a, imm)
		return
	}
	b8(a, 0x81)
	b8(a, 0xF8 + reg)
	b32(a, imm)
}
'@,
@'
fn void cmp_ri(Asm a, int reg, int imm){
	rex_w(a, 0, reg)
	if imm >= -128 && imm <= 127 {
		b8(a, 0x83)
		b8(a, 0xF8 + (reg & 7))
		b8(a, imm)
		return
	}
	b8(a, 0x81)
	b8(a, 0xF8 + (reg & 7))
	b32(a, imm)
}
'@),
    # push/pop：x64 下 r8-r15 需要 REX.B，且 push/pop 在 64 位下天然是 8 字节
    @(
@'
fn void push_r(Asm a, int r){
	b8(a, 0x50 + r)
}
'@,
@'
fn void push_r(Asm a, int r){
	if r >= 8 { rex(a, 0, 0, r) }
	b8(a, 0x50 + (r & 7))
}
'@),
    @(
@'
fn void pop_r(Asm a, int r){
	b8(a, 0x58 + r)
}
'@,
@'
fn void pop_r(Asm a, int r){
	if r >= 8 { rex(a, 0, 0, r) }
	b8(a, 0x58 + (r & 7))
}
'@),
    # inc/dec：0x40+r / 0x48+r 在 x64 下是 REX 前缀，必须用 FF /0、FF /1
    @(
@'
fn void inc_r(Asm a, int r){
	b8(a, 0x40 + r)
}
'@,
@'
fn void inc_r(Asm a, int r){
	rex_w(a, 0, r)
	b8(a, 0xFF)
	b8(a, 0xC0 + (r & 7))
}
'@),
    @(
@'
fn void dec_r(Asm a, int r){
	b8(a, 0x48 + r)
}
'@,
@'
fn void dec_r(Asm a, int r){
	rex_w(a, 0, r)
	b8(a, 0xFF)
	b8(a, 0xC8 + (r & 7))
}
'@),
    @(
@'
fn void neg_r(Asm a, int r){
	b8(a, 0xF7)
	b8(a, 0xD8 + r)
}
'@,
@'
fn void neg_r(Asm a, int r){
	rex_w(a, 0, r)
	b8(a, 0xF7)
	b8(a, 0xD8 + (r & 7))
}
'@),
    @(
@'
fn void not_r(Asm a, int r){
	b8(a, 0xF7)
	b8(a, 0xD0 + r)
}
'@,
@'
fn void not_r(Asm a, int r){
	rex_w(a, 0, r)
	b8(a, 0xF7)
	b8(a, 0xD0 + (r & 7))
}
'@),
    @(
@'
fn void imul_rr(Asm a, int dst, int src){
	b8(a, 0x0F)
	b8(a, 0xAF)
	b8(a, 0xC0 + (dst << 3) + src)
}
'@,
@'
fn void imul_rr(Asm a, int dst, int src){
	rex_w(a, dst, src)
	b8(a, 0x0F)
	b8(a, 0xAF)
	b8(a, 0xC0 + ((dst & 7) << 3) + (src & 7))
}
'@),
    @(
@'
fn void shl_ri(Asm a, int reg, int n){
	b8(a, 0xC1)
	b8(a, 0xE0 + reg)
	b8(a, n)
}
'@,
@'
fn void shl_ri(Asm a, int reg, int n){
	rex_w(a, 0, reg)
	b8(a, 0xC1)
	b8(a, 0xE0 + (reg & 7))
	b8(a, n)
}
'@)
)

$n = 0
foreach ($pair in $repl) {
    if ($t.Contains($pair[0])) { $t = $t.Replace($pair[0], $pair[1]); $n++ }
    else { Write-Host "  MISS: $($pair[0].Split("`n")[0])" }
}
[System.IO.File]::WriteAllText($f, $t)
Write-Host "patched $n / $($repl.Count)"
