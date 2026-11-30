# x64 不支持 mov r,[绝对地址]（只有 RIP 相对），
# 所以绝对寻址类指令在 x64 下改成两步：
#   1) mov r11, imm64      把绝对地址装进临时寄存器
#   2) mov dst, [r11]      再用寄存器间接寻址
# r11 在 Win64 调用约定里是 caller-saved 且从不用于传参，安全。
#
# x86 模式下仍走原来的单条指令，产出的字节与改造前完全相同。

$ErrorActionPreference = "Stop"
$f = "E:\Project\pureg\src\asm.pg"
$t = [System.IO.File]::ReadAllText($f).Replace("`r`n", "`n")

$repl = @(
    # mov dst, [addr]
    @(
@'
fn void mov_r_ea(Asm a, int dst, int addr){
	b8(a, 0x8B)
	b8(a, 0x05 + (dst << 3))
	b32(a, addr)
}
'@,
@'
fn void mov_r_ea(Asm a, int dst, int addr){
	if is64(a) {
		// x64：先把绝对地址装进 r11，再寄存器间接读
		rex(a, 1, 0, SCRATCH64)
		b8(a, 0xB8 + (SCRATCH64 & 7))
		b32(a, addr)
		b32(a, 0)
		rex_w(a, dst, SCRATCH64)
		b8(a, 0x8B)
		modrm_mem(a, dst, SCRATCH64, 0)
		return
	}
	b8(a, 0x8B)
	b8(a, 0x05 + (dst << 3))
	b32(a, addr)
}
'@),
    # mov [addr], src
    @(
@'
fn void mov_ea_r(Asm a, int addr, int src){
	b8(a, 0x89)
	b8(a, 0x05 + (src << 3))
	b32(a, addr)
}
'@,
@'
fn void mov_ea_r(Asm a, int addr, int src){
	if is64(a) {
		rex(a, 1, 0, SCRATCH64)
		b8(a, 0xB8 + (SCRATCH64 & 7))
		b32(a, addr)
		b32(a, 0)
		rex_w(a, src, SCRATCH64)
		b8(a, 0x89)
		modrm_mem(a, src, SCRATCH64, 0)
		return
	}
	b8(a, 0x89)
	b8(a, 0x05 + (src << 3))
	b32(a, addr)
}
'@),
    # lea dst, [addr]
    @(
@'
fn void lea_ea(Asm a, int dst, int addr){
	b8(a, 0x8D)
	b8(a, 0x05 + (dst << 3))
	b32(a, addr)
}
'@,
@'
fn void lea_ea(Asm a, int dst, int addr){
	if is64(a) {
		// lea r64, [imm64] 不存在；直接 mov r64, imm64
		rex(a, 1, 0, dst)
		b8(a, 0xB8 + (dst & 7))
		b32(a, addr)
		b32(a, 0)
		return
	}
	b8(a, 0x8D)
	b8(a, 0x05 + (dst << 3))
	b32(a, addr)
}
'@),
    # call [addr] —— 调用 IAT 项
    @(
@'
fn void call_ea(Asm a, int addr){
	b8(a, 0xFF)
	b8(a, 0x15)
	b32(a, addr)
}
'@,
@'
fn void call_ea(Asm a, int addr){
	if is64(a) {
		rex(a, 1, 0, SCRATCH64)
		b8(a, 0xB8 + (SCRATCH64 & 7))
		b32(a, addr)
		b32(a, 0)
		rex(a, 0, SCRATCH64, 0)
		b8(a, 0xFF)
		b8(a, 0xD0 + (SCRATCH64 & 7))
		return
	}
	b8(a, 0xFF)
	b8(a, 0x15)
	b32(a, addr)
}
'@),
    # push [addr]
    @(
@'
fn void push_ea(Asm a, int addr){
	b8(a, 0xFF)
	b8(a, 0x35)
	b32(a, addr)
}
'@,
@'
fn void push_ea(Asm a, int addr){
	if is64(a) {
		rex(a, 1, 0, SCRATCH64)
		b8(a, 0xB8 + (SCRATCH64 & 7))
		b32(a, addr)
		b32(a, 0)
		rex_w(a, 0, SCRATCH64)
		b8(a, 0x8B)
		modrm_mem(a, SCRATCH64, SCRATCH64, 0)
		push_r(a, SCRATCH64)
		return
	}
	b8(a, 0xFF)
	b8(a, 0x35)
	b32(a, addr)
}
'@),
    @(
@'
fn void mov_ra(Asm a, int dst, int disp){
	b8(a, 0x8B)
	b8(a, 0x05 + (dst << 3))
	b32(a, disp)
}
'@,
@'
fn void mov_ra(Asm a, int dst, int disp){
	mov_r_ea(a, dst, disp)
}
'@),
    @(
@'
fn void mov_ma(Asm a, int disp, int src){
	b8(a, 0x89)
	b8(a, 0x05 + (src << 3))
	b32(a, disp)
}
'@,
@'
fn void mov_ma(Asm a, int disp, int src){
	mov_ea_r(a, disp, src)
}
'@),
    # mov byte [addr], imm
    @(
@'
fn void mov_bai(Asm a, int addr, int imm){
	b8(a, 0xC6)
	b8(a, 0x05)
	b32(a, addr)
	b8(a, imm)
}
'@,
@'
fn void mov_bai(Asm a, int addr, int imm){
	if is64(a) {
		rex(a, 1, 0, SCRATCH64)
		b8(a, 0xB8 + (SCRATCH64 & 7))
		b32(a, addr)
		b32(a, 0)
		rex(a, 0, 0, SCRATCH64)
		b8(a, 0xC6)
		modrm_mem(a, 0, SCRATCH64, 0)
		b8(a, imm)
		return
	}
	b8(a, 0xC6)
	b8(a, 0x05)
	b32(a, addr)
	b8(a, imm)
}
'@)
)

$n = 0
foreach ($pair in $repl) {
    if ($t.Contains($pair[0])) { $t = $t.Replace($pair[0], $pair[1]); $n++ }
    else { Write-Host "  MISS: $($pair[0].Split("`n")[0])" }
}

# 加 SCRATCH64 定义
$t = $t.Replace(
    "var MODE32: int = 32`nvar MODE64: int = 64",
    "var MODE32: int = 32`nvar MODE64: int = 64`n`n// x64 绝对寻址的临时寄存器：Win64 下 caller-saved，不用于传参`nvar SCRATCH64: int = 11"
)

[System.IO.File]::WriteAllText($f, $t)
Write-Host "patched $n / $($repl.Count)"
