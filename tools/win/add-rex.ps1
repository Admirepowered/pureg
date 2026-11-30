# 给 asm.pg 里用 modrm_mem 的指令补上 REX 前缀。
#
# 分工：REX 由指令自己发（它知道操作数宽度），modrm_mem 只发 modrm/SIB/disp。
# x86 模式下 rex()/rex_w() 在寄存器 < 8 时不产生任何字节，
# 所以 32 位产出的机器码与改造前逐字节相同。

$ErrorActionPreference = "Stop"
$f = "E:\Project\pureg\src\asm.pg"
$t = [System.IO.File]::ReadAllText($f).Replace("`r`n", "`n")

$repl = @(
    # 32/64 位通用数据搬运：x64 用 64 位操作数（REX.W）
    @(
@'
fn void mov_rm(Asm a, int dst, int base, int disp){
	b8(a, 0x8B)
	modrm_mem(a, dst, base, disp)
}
'@,
@'
fn void mov_rm(Asm a, int dst, int base, int disp){
	rex_w(a, dst, base)
	b8(a, 0x8B)
	modrm_mem(a, dst, base, disp)
}
'@),
    @(
@'
fn void mov_mr(Asm a, int base, int disp, int src){
	b8(a, 0x89)
	modrm_mem(a, src, base, disp)
}
'@,
@'
fn void mov_mr(Asm a, int base, int disp, int src){
	rex_w(a, src, base)
	b8(a, 0x89)
	modrm_mem(a, src, base, disp)
}
'@),
    # 单字节存储：只用 REX 扩展寄存器，不用 REX.W（字节操作没有 W 概念）
    @(
@'
fn void mov_br(Asm a, int base, int disp, int src){
	b8(a, 0x88)
	modrm_mem(a, src, base, disp)
}
'@,
@'
fn void mov_br(Asm a, int base, int disp, int src){
	rex(a, 0, src, base)
	b8(a, 0x88)
	modrm_mem(a, src, base, disp)
}
'@),
    @(
@'
fn void mov_bmi(Asm a, int base, int disp, int imm){
	b8(a, 0xC6)
	modrm_mem(a, 0, base, disp)
	b8(a, imm)
}
'@,
@'
fn void mov_bmi(Asm a, int base, int disp, int imm){
	rex(a, 0, 0, base)
	b8(a, 0xC6)
	modrm_mem(a, 0, base, disp)
	b8(a, imm)
}
'@),
    # lea：x64 下要 REX.W 才是 64 位地址运算
    @(
@'
fn void lea(Asm a, int dst, int base, int disp){
	b8(a, 0x8D)
	modrm_mem(a, dst, base, disp)
}
'@,
@'
fn void lea(Asm a, int dst, int base, int disp){
	rex_w(a, dst, base)
	b8(a, 0x8D)
	modrm_mem(a, dst, base, disp)
}
'@),
    # movzx：零扩展到 32 位就够（x64 下自动零扩展到 64 位），只需扩展寄存器
    @(
@'
fn void movzx_mem(Asm a, int dst, int base){
	b8(a, 0x0F)
	b8(a, 0xB6)
	b8(a, (dst << 3) + base)
}
'@,
@'
fn void movzx_mem(Asm a, int dst, int base){
	rex(a, 0, dst, base)
	b8(a, 0x0F)
	b8(a, 0xB6)
	b8(a, ((dst & 7) << 3) + (base & 7))
}
'@),
    @(
@'
fn void movzx_r_mem(Asm a, int dst, int base){
	b8(a, 0x0F)
	b8(a, 0xB6)
	b8(a, 0x00 + (dst << 3) + base)
}
'@,
@'
fn void movzx_r_mem(Asm a, int dst, int base){
	rex(a, 0, dst, base)
	b8(a, 0x0F)
	b8(a, 0xB6)
	b8(a, ((dst & 7) << 3) + (base & 7))
}
'@)
)

$n = 0
foreach ($pair in $repl) {
    if ($t.Contains($pair[0])) {
        $t = $t.Replace($pair[0], $pair[1])
        $n++
    } else {
        Write-Host "  MISS: $($pair[0].Split("`n")[0])"
    }
}
[System.IO.File]::WriteAllText($f, $t)
Write-Host "patched $n / $($repl.Count)"
