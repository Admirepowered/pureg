# 在 emit.build 里插入 asm_finish 前后的池完整性校验，定位损坏是 fixup 引起还是别处。
$ErrorActionPreference = "Stop"
$f = "E:\Project\pureg\lib\emit.pg"
$t = [System.IO.File]::ReadAllText($f)

$old = "`tasm.asm_finish(a)`n`timg.text = a.buf"
$probe = @'
	var vb = 0
	var vj = 0
	while vj < c.pool.len() {
		if a.buf[vj] != c.pool[vj] { vb = vb + 1 }
		vj = vj + 1
	}
	os.eprint("PRE bad=" + vb.str() + " fx=" + a.fixups.items.len().str())
	asm.asm_finish(a)
	var va = 0
	vj = 0
	while vj < c.pool.len() {
		if a.buf[vj] != c.pool[vj] { va = va + 1 }
		vj = vj + 1
	}
	os.eprint("POST bad=" + va.str())
	img.text = a.buf
'@
$new = $probe.Replace("`r`n", "`n")

if (-not $t.Contains($old)) { Write-Host "NO MATCH"; exit 1 }
$t = $t.Replace($old, $new)
[System.IO.File]::WriteAllText($f, $t)
Write-Host "patched"
