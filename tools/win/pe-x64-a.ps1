# pe.pg 支持 PE32+（x64）
#
# PE32 与 PE32+ 的差异：
#   Machine            0x014C(i386) vs 0x8664(AMD64)
#   Characteristics    去掉 32BIT_MACHINE
#   Magic              0x010B vs 0x020B
#   BaseOfData         存在 vs 不存在
#   ImageBase          4 字节 vs 8 字节
#   SizeOfStack/Heap   Reserve 4 vs 8 字节，Commit 4 vs 8 字节
#   SizeOfOptionalHeader 0xE0 vs 0xF0
#   IAT 目录项大小     n*4 vs n*8

$ErrorActionPreference = "Stop"
$f = "E:\Project\pureg\src\pe.pg"
$t = [System.IO.File]::ReadAllText($f).Replace("`r`n", "`n")

# 1) PeImage 加 mode 字段
$t = $t.Replace(
@'
struct PeImage {
	public int[:] text        // 代码 + 只读数据的完整 .text 内容
	public int[:] data        // .data 初始内容
	public int entry_rva
	public int text_rva
	public int data_rva
	public int idata_rva
	public ImportFnList imports
	public string dll
}
'@,
@'
struct PeImage {
	public int[:] text        // 代码 + 只读数据的完整 .text 内容
	public int[:] data        // .data 初始内容
	public int entry_rva
	public int text_rva
	public int data_rva
	public int idata_rva
	public ImportFnList imports
	public string dll
	public int mode           // asm.MODE32 / asm.MODE64
}

fn int pe_imgbase(int mode){
	if mode == 64 { return 0x140000000 }
	return IMAGE_BASE
}

fn bool pe_is64(PeImage p){
	return p.mode == 64
}
'@
)

# 2) pe_new 接受 mode（保留旧的单参数版）
$t = $t.Replace(
@'
fn PeImage pe_new(){
	var p = PeImage.new()
	p.entry_rva = TEXT_RVA
	p.dll = "kernel32.dll"
	// .data 必须预留出运行时槽区的空间。
	// 之前这里留空，导致 .data 虚拟大小为 0，所有 rt_slot 写入
	// （RT_STDOUT / RT_NUMBUF / RT_SCRATCH ...）都越界落到节外内存。
	// DATA_RESERVE 由 lib/rt.pg 的 RT_DATA_SIZE 决定，这里取 256 与之对齐。
	var i = 0
	while i < 256 {
		p.data.push(0)
		i = i + 1
	}
	return p
}
'@,
@'
fn PeImage pe_new(){
	return pe_new_mode(32)
}

fn PeImage pe_new_mode(int mode){
	var p = PeImage.new()
	p.entry_rva = TEXT_RVA
	p.dll = "kernel32.dll"
	// .data 必须预留出运行时槽区的空间。
	// 之前这里留空，导致 .data 虚拟大小为 0，所有 rt_slot 写入
	// （RT_STDOUT / RT_NUMBUF / RT_SCRATCH ...）都越界落到节外内存。
	var i = 0
	while i < 256 {
		p.data.push(0)
		i = i + 1
	}
	p.mode = mode
	return p
}
'@
)

# 3) pe_iat_addr 用目标模式的 ImageBase
$t = $t.Replace(
@'
fn int pe_iat_addr(PeImage p, int id){
	var L = idata_layout(p)
	return IMAGE_BASE + IDATA_RVA + L.iat_off + id * 4
}
'@,
@'
fn int pe_iat_addr(PeImage p, int id){
	var L = idata_layout(p)
	if pe_is64(p) {
		return pe_imgbase(64) + IDATA_RVA + L.iat_off + id * 8
	}
	return IMAGE_BASE + IDATA_RVA + L.iat_off + id * 4
}

// IAT/INT 每项宽度：x64 是 8 字节
fn int pe_ptr_size(PeImage p){
	if pe_is64(p) { return 8 }
	return 4
}
'@
)

[System.IO.File]::WriteAllText($f, $t)
Write-Host "pe.pg: mode plumbing done"
