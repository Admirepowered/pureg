# pe_build 头部按目标位数分支（PE32 / PE32+）

$ErrorActionPreference = "Stop"
$f = "E:\Project\pureg\src\pe.pg"
$t = [System.IO.File]::ReadAllText($f).Replace("`r`n", "`n")

# --- COFF 头：Machine / Characteristics ---
$t = $t.Replace(
@'
	pw(w, 0x014C)                    // Machine: i386
	pw(w, 3)                         // NumberOfSections
	pd(w, 0)                         // TimeDateStamp=0 => 确定性输出
	pd(w, 0)                         // PointerToSymbolTable
	pd(w, 0)                         // NumberOfSymbols
	pw(w, 0xE0)                      // SizeOfOptionalHeader
	// RELOCS_STRIPPED 必须置位：我们没有重定位表，
	// 不置位的话加载器会认为镜像需要重定位，从而拒绝/跳过处理
	pw(w, 0x0103)                    // EXECUTABLE_IMAGE|32BIT_MACHINE|RELOCS_STRIPPED
'@,
@'
	if is64img {
		pw(w, 0x8664)                // Machine: AMD64
	} else {
		pw(w, 0x014C)                // Machine: i386
	}
	pw(w, 3)                         // NumberOfSections
	pd(w, 0)                         // TimeDateStamp=0 => 确定性输出
	pd(w, 0)                         // PointerToSymbolTable
	pd(w, 0)                         // NumberOfSymbols
	if is64img {
		pw(w, 0xF0)                  // SizeOfOptionalHeader (PE32+)
	} else {
		pw(w, 0xE0)                  // SizeOfOptionalHeader (PE32)
	}
	// RELOCS_STRIPPED 必须置位：我们没有重定位表，
	// 不置位的话加载器会认为镜像需要重定位，从而拒绝/跳过处理
	if is64img {
		pw(w, 0x0022)                // EXECUTABLE_IMAGE|LARGE_ADDRESS_AWARE
	} else {
		pw(w, 0x0103)                // EXECUTABLE_IMAGE|32BIT_MACHINE|RELOCS_STRIPPED
	}
'@)

# --- 可选头：Magic / SizeOfCode 之前的差异 ---
$t = $t.Replace(
@'
	pw(w, 0x010B)                    // PE32
	pb(w, 1)
	pb(w, 0)
	pd(w, text_raw)                  // SizeOfCode
	pd(w, data_raw + idata_raw)      // SizeOfInitializedData
	pd(w, 0)                         // SizeOfUninitializedData
	pd(w, p.entry_rva)               // AddressOfEntryPoint
	pd(w, text_rva)                  // BaseOfCode
	pd(w, data_rva)                  // BaseOfData
	pd(w, IMAGE_BASE)
	pd(w, SEC_ALIGN)
	pd(w, FILE_ALIGN)
'@,
@'
	if is64img {
		pw(w, 0x020B)                // PE32+
	} else {
		pw(w, 0x010B)                // PE32
	}
	pb(w, 1)
	pb(w, 0)
	pd(w, text_raw)                  // SizeOfCode
	pd(w, data_raw + idata_raw)      // SizeOfInitializedData
	pd(w, 0)                         // SizeOfUninitializedData
	pd(w, p.entry_rva)               // AddressOfEntryPoint
	pd(w, text_rva)                  // BaseOfCode
	if !is64img {
		pd(w, data_rva)              // BaseOfData 只有 PE32 有
	}
	if is64img {
		pd(w, pe_imgbase(64))
		pd(w, 0)                     // ImageBase 高 32 位
	} else {
		pd(w, IMAGE_BASE)
	}
	pd(w, SEC_ALIGN)
	pd(w, FILE_ALIGN)
'@)

# --- 栈/堆大小：PE32+ 用 8 字节 ---
$t = $t.Replace(
@'
	pd(w, 0x100000)                  // StackReserve
	pd(w, 0x100000)                  // StackCommit：深度递归，4KB 不够
	pd(w, 0x100000)                  // HeapReserve
	pd(w, 0x1000)                    // HeapCommit
'@,
@'
	if is64img {
		pd(w, 0x100000)              // StackReserve 低
		pd(w, 0)                     // StackReserve 高
		pd(w, 0x100000)              // StackCommit 低
		pd(w, 0)                     // StackCommit 高
		pd(w, 0x100000)              // HeapReserve 低
		pd(w, 0)                     // HeapReserve 高
		pd(w, 0x1000)                // HeapCommit 低
		pd(w, 0)                     // HeapCommit 高
	} else {
		pd(w, 0x100000)              // StackReserve
		pd(w, 0x100000)              // StackCommit
		pd(w, 0x100000)              // HeapReserve
		pd(w, 0x1000)                // HeapCommit
	}
'@)

# --- IAT 目录项大小 ---
$t = $t.Replace(
@'
	pd(w, idata_rva + L.iat_off)
	pd(w, (n + 1) * 4)
'@,
@'
	pd(w, idata_rva + L.iat_off)
	if is64img {
		pd(w, (n + 1) * 8)
	} else {
		pd(w, (n + 1) * 4)
	}
'@)

[System.IO.File]::WriteAllText($f, $t)
Write-Host "pe_build header branched"
