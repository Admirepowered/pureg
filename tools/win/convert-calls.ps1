# 把 rt.pg 里剩余的 `push 参数... + call_ea` 序列改成 win_call。
#
# x86: push 从右往左，stdcall 被调方清栈 —— 与原来逐字节等价
# x64: 前 4 个进 RCX/RDX/R8/R9，其余进 shadow space 后的栈位

$ErrorActionPreference = "Stop"
$f = "E:\Project\pureg\src\plat\win\rt.pg"
$t = [System.IO.File]::ReadAllText($f).Replace("`r`n", "`n")

# 每个替换：把 "push_i/push_r ... call_ea(X)" 整段换成 win_arg_* + win_call
$map = @(
    # write_file 5 参数: (h, buf, len, &written, 0)
    @(
@'
	asm.push_i(a, 0)
	asm.push_imm32(a, rt_slot(RT_TMP3))
	asm.push_r(a, asm.RDX)
	asm.push_r(a, asm.RCX)
	asm.push_ea(a, rt_slot(RT_TMP1))
	asm.call_ea(a, pe.pe_iat_addr(p, r.write_file))
'@,
@'
	asm.win_arg_r(a, asm.RCX)
	asm.win_arg_r(a, asm.RDX)
	asm.win_arg_i(a, 0)
	asm.win_call(a, pe.pe_iat_addr(p, r.write_file), 5)
'@),
    # get_file_attributes 1 参数
    @(
@'
	asm.push_r(a, asm.RCX)
	asm.call_ea(a, pe.pe_iat_addr(p, r.get_file_attributes))
'@,
@'
	asm.win_arg_r(a, asm.RCX)
	asm.win_call(a, pe.pe_iat_addr(p, r.get_file_attributes), 1)
'@),
    # get_file_size 1 参数
    @(
@'
	asm.push_r(a, asm.RCX)
	asm.call_ea(a, pe.pe_iat_addr(p, r.get_file_size))
'@,
@'
	asm.win_arg_r(a, asm.RCX)
	asm.win_call(a, pe.pe_iat_addr(p, r.get_file_size), 1)
'@),
    # close_handle 1 参数
    @(
@'
	asm.push_ea(a, rt_slot(RT_TMP1))
	asm.call_ea(a, pe.pe_iat_addr(p, r.close_handle))
'@,
@'
	asm.mov_r_ea(a, asm.RCX, rt_slot(RT_TMP1))
	asm.win_arg_r(a, asm.RCX)
	asm.win_call(a, pe.pe_iat_addr(p, r.close_handle), 1)
'@)
)

$n = 0
foreach ($p in $map) {
    while ($t.Contains($p[0])) {
        $t = $t.Replace($p[0], $p[1])
        $n++
    }
}
[System.IO.File]::WriteAllText($f, $t)
Write-Host "converted $n call site(s)"
