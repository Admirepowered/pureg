# 修复运行时片段的栈不平衡（幂等）。
#
# 问题：函数入口压了 RBX/RSI/RDI 三个「保存寄存器」，但末尾只 pop 了 RBX。
# 后果：调用返回后栈被抬升 8 字节，调用方从栈取暂存值（如 arr.push 的数组句柄）
# 就读到错误位置 —— 表现为「两个数组的 len 串了」。
#
# 幂等：已修的函数末尾是 pop RDI / pop RSI / pop RBX，不会再匹配。

$ErrorActionPreference = "Stop"
$f = "E:\Project\pureg\lib\rt.pg"
$t = [System.IO.File]::ReadAllText($f).Replace("`r`n", "`n")

$targets = @(
    "rt_emit_print_int",
    "rt_emit_print_int_err",
    "rt_emit_trim",
    "rt_emit_sb_push_str",
    "rt_emit_str_to_int",
    "rt_emit_itoa"
)

$fixed = @()
$skipped = @()

foreach ($name in $targets) {
    $i = $t.IndexOf("fn void $name(")
    if ($i -lt 0) { $skipped += "$name(missing)"; continue }

    $seg = $t.Substring($i)
    $lines = $seg.Split("`n")
    $n = 0
    foreach ($ln in $lines) { $n++; if ($ln -eq "}") { break } }
    $body = ($lines[0..($n - 1)]) -join "`n"

    # 已修好的形态
    if ($body.Contains("`tasm.pop_r(a, asm.RDI)`n`tasm.pop_r(a, asm.RSI)`n`tasm.pop_r(a, asm.RBX)`n}")) {
        $skipped += "$name(already ok)"
        continue
    }
    if (-not $body.Contains("`tasm.pop_r(a, asm.RBX)`n}")) {
        $skipped += "$name(no match)"
        continue
    }

    $newBody = $body.Replace(
        "`tasm.pop_r(a, asm.RBX)`n}",
        "`tasm.pop_r(a, asm.RDI)`n`tasm.pop_r(a, asm.RSI)`n`tasm.pop_r(a, asm.RBX)`n}"
    )
    $t = $t.Substring(0, $i) + $newBody + $t.Substring($i + $body.Length)
    $fixed += $name
}

[System.IO.File]::WriteAllText($f, $t)
if ($fixed.Count -gt 0) { Write-Host "FIXED: $($fixed -join ', ')" }
if ($skipped.Count -gt 0) { Write-Host "SKIP : $($skipped -join ', ')" }
