# =====================================================================
# tools/win/gen-embed.ps1 — 把 main.pg 与 src/ 下的全部源码打包进 src/core/embed.pg
#
# 无 Python 依赖的原生 PowerShell 实现，与 tools/gen-embed.py 使用完全一致的
# 排序、LF 规范化与 LZ77 算法，产出逐字节相同的 src/core/embed.pg。
# 若系统有 python3/python，优先调用 tools/gen-embed.py（更快），否则直接用本脚本。
# =====================================================================
param(
    [switch]$ForcePurePs
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path))
$PyScript = Join-Path $Root 'tools\gen-embed.py'

if (-not $ForcePurePs) {
    $py = Get-Command python3 -ErrorAction SilentlyContinue
    if (-not $py) { $py = Get-Command python -ErrorAction SilentlyContinue }
    if ($py) {
        & $py.Source $PyScript
        if ($LASTEXITCODE -eq 0) { exit 0 }
    }
}

$OutPath = Join-Path $Root 'src\core\embed.pg'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# 90 个安全可打印 ASCII：35..125 去掉 92('\')
$Alph = New-Object byte[] 90
$ai = 0
for ($c = 35; $c -lt 126; $c++) {
    if ($c -ne 92) { $Alph[$ai] = [byte]$c; $ai++ }
}
$Base = 90

function Compress-Lz([byte[]]$raw) {
    # 规范化 \r\n -> \n
    $ms = New-Object System.IO.MemoryStream($raw.Length)
    for ($p = 0; $p -lt $raw.Length; $p++) {
        if ($raw[$p] -eq 13 -and ($p + 1) -lt $raw.Length -and $raw[$p + 1] -eq 10) { continue }
        $ms.WriteByte($raw[$p])
    }
    $s = $ms.ToArray()
    $n = $s.Length
    $out = New-Object System.IO.MemoryStream($n)
    $ht = New-Object 'System.Collections.Generic.Dictionary[int, System.Collections.Generic.List[int]]'

    $i = 0
    while ($i -lt $n) {
        $bestGain = 0
        $bestKind = 0
        $bestLen = 0
        $bestDist = 0
        if ($i + 4 -le $n -and (($s[$i] -band 0xC0) -ne 0x80)) {
            $key = ([int]$s[$i]) -bor (([int]$s[$i+1]) -shl 8) -bor (([int]$s[$i+2]) -shl 16) -bor (([int]$s[$i+3]) -shl 24)
            $cands = $null
            if ($ht.TryGetValue($key, [ref]$cands)) {
                $startIdx = $cands.Count - 64
                if ($startIdx -lt 0) { $startIdx = 0 }
                for ($idx = $cands.Count - 1; $idx -ge $startIdx; $idx--) {
                    $pos = $cands[$idx]
                    $dist = $i - $pos
                    if ($dist -gt ($Base * $Base)) { break }
                    $ml = 4
                    $lim = $n - $i
                    if ($lim -gt 64) { $lim = 64 }
                    while ($ml -lt $lim -and $s[$pos + $ml] -eq $s[$i + $ml]) { $ml++ }
                    if ($dist -le $Base) {
                        $mlS = if ($ml -le 33) { $ml } else { 33 }
                        while ($mlS -ge 4 -and ($i + $mlS) -lt $n -and (($s[$i + $mlS] -band 0xC0) -eq 0x80)) { $mlS-- }
                        if ($mlS -ge 4) {
                            $gain = $mlS - 3
                            if ($gain -gt $bestGain) {
                                $bestGain = $gain; $bestKind = 1; $bestLen = $mlS; $bestDist = $dist
                            }
                        }
                    }
                    if ($ml -ge 5) {
                        $mlL = $ml
                        while ($mlL -ge 5 -and ($i + $mlL) -lt $n -and (($s[$i + $mlL] -band 0xC0) -eq 0x80)) { $mlL-- }
                        if ($mlL -ge 5) {
                            $gain = $mlL - 4
                            if ($gain -gt $bestGain) {
                                $bestGain = $gain; $bestKind = 2; $bestLen = $mlL; $bestDist = $dist
                            }
                        }
                    }
                }
            }
        }
        if ($bestGain -gt 0) {
            if ($bestKind -eq 1) {
                $out.WriteByte(126)
                $out.WriteByte($Alph[$bestLen - 4])
                $out.WriteByte($Alph[$bestDist - 1])
            } else {
                $out.WriteByte(126)
                $out.WriteByte($Alph[30 + $bestLen - 5])
                $d = $bestDist - 1
                $out.WriteByte($Alph[[int][Math]::Floor($d / $Base)])
                $out.WriteByte($Alph[$d % $Base])
            }
            for ($k = 0; $k -lt $bestLen; $k++) {
                $p2 = $i + $k
                if ($p2 + 4 -le $n) {
                    $k2 = ([int]$s[$p2]) -bor (([int]$s[$p2+1]) -shl 8) -bor (([int]$s[$p2+2]) -shl 16) -bor (([int]$s[$p2+3]) -shl 24)
                    $lst = $null
                    if (-not $ht.TryGetValue($k2, [ref]$lst)) {
                        $lst = New-Object 'System.Collections.Generic.List[int]'
                        $ht[$k2] = $lst
                    }
                    $lst.Add($p2)
                }
            }
            $i += $bestLen
        } else {
            $b = $s[$i]
            if ($i + 4 -le $n) {
                $k2 = ([int]$s[$i]) -bor (([int]$s[$i+1]) -shl 8) -bor (([int]$s[$i+2]) -shl 16) -bor (([int]$s[$i+3]) -shl 24)
                $lst = $null
                if (-not $ht.TryGetValue($k2, [ref]$lst)) {
                    $lst = New-Object 'System.Collections.Generic.List[int]'
                    $ht[$k2] = $lst
                }
                $lst.Add($i)
            }
            if ($b -eq 126) { $out.WriteByte(126); $out.WriteByte(126) }
            else { $out.WriteByte($b) }
            $i++
        }
    }
    return $out.ToArray()
}

function Escape-Pg([byte[]]$bytes) {
    $t = $Utf8NoBom.GetString($bytes)
    $t = $t.Replace('\', '\\').Replace('"', '\"').Replace("`r", '').Replace("`n", '\n').Replace("`t", '\t')
    return $t
}

function Split-Utf8Chunks([byte[]]$bytes, [int]$maxLen = 3500) {
    $chunks = New-Object 'System.Collections.Generic.List[string]'
    $n = $bytes.Length
    $pos = 0
    while ($pos -lt $n) {
        $end = $pos + $maxLen
        if ($end -ge $n) {
            $end = $n
        } else {
            while ($end -gt $pos -and (($bytes[$end] -band 0xC0) -eq 0x80)) { $end-- }
        }
        $slice = New-Object byte[] ($end - $pos)
        [Array]::Copy($bytes, $pos, $slice, 0, $end - $pos)
        $chunks.Add((Escape-Pg $slice))
        $pos = $end
    }
    return ,$chunks
}

$rels = New-Object 'System.Collections.Generic.List[string]'
if (Test-Path (Join-Path $Root 'main.pg')) { $rels.Add('main.pg') }
$srcDir = Join-Path $Root 'src'
Get-ChildItem -Path $srcDir -Recurse -File | ForEach-Object {
    if ($_.Extension -eq '.pg' -or $_.Extension -eq '.pgs') {
        $rel = $_.FullName.Substring($Root.Length + 1).Replace('\', '/')
        if ($rel -ne 'src/core/embed.pg') { $rels.Add($rel) }
    }
}
$rels.Sort([System.StringComparer]::Ordinal)
$sorted = $rels

function Strip-PgComments([byte[]]$raw) {
    $text = $Utf8NoBom.GetString($raw).Replace("`r`n", "`n")
    $lines = $text.Split("`n")
    $out = New-Object string[] $lines.Length
    for ($li = 0; $li -lt $lines.Length; $li++) {
        $line = $lines[$li]
        $inS = $false
        $esc = $false
        $n = $line.Length
        $cut = $n
        for ($i = 0; $i -lt $n; $i++) {
            $ch = $line[$i]
            if ($inS) {
                if ($esc) { $esc = $false }
                elseif ($ch -eq '\') { $esc = $true }
                elseif ($ch -eq '"') { $inS = $false }
            } else {
                if ($ch -eq '"') { $inS = $true }
                elseif ($ch -eq '/' -and ($i + 1) -lt $n -and $line[$i + 1] -eq '/') {
                    $cut = $i
                    break
                }
            }
        }
        $out[$li] = $line.Substring(0, $cut).TrimEnd(' ', "`t")
    }
    return $Utf8NoBom.GetBytes([string]::Join("`n", $out))
}

$entries = @()
$totRaw = 0
$totCmp = 0
foreach ($rel in $sorted) {
    $full = Join-Path $Root ($rel.Replace('/', '\'))
    $raw = [System.IO.File]::ReadAllBytes($full)
    if ($rel.EndsWith('.pg')) {
        $raw = Strip-PgComments $raw
    }
    $comp = Compress-Lz $raw
    $totRaw += $raw.Length
    $totCmp += $comp.Length
    $entries += [pscustomobject]@{ Rel = $rel; Chunks = (Split-Utf8Chunks $comp 3500) }
}

$modMap = @()
foreach ($e in $entries) {
    if ($e.Rel.StartsWith('src/') -and $e.Rel.EndsWith('.pg')) {
        $imp = $e.Rel.Substring(4, $e.Rel.Length - 7)
        $base = ($imp -split '/')[-1]
        $modMap += [pscustomobject]@{ Base = $base; Imp = $imp }
    }
}

$stubSrc = "public fn int file_count(){ return 0 }`n" +
           "public fn string file_path(int idx){ return `"`" }`n" +
           "public fn bool has_path(string rel){ return false }`n" +
           "public fn string get_by_path(string rel){ return `"`" }`n" +
           "public fn string mod_path(string name){ return `"`" }`n" +
           "public fn string resolve_path(string name){ return `"`" }`n"

$sb = New-Object System.Text.StringBuilder
$add = { param([string]$ln) [void]$sb.Append($ln).Append("`n") }

& $add '// ==================================================================='
& $add '// core/embed.pg —— 内置的编译器与标准库源码（构建时自动生成，勿手改）'
& $add '//'
& $add '// 生成：python3 tools/gen-embed.py 或 pwsh tools/win/gen-embed.ps1'
& $add '// 收录 main.pg 与 src/ 下全部既有源码（LZ77 无损压缩，按需解压）。'
& $add '// ==================================================================='
& $add ''
& $add 'fn int dec90(int c){'
& $add "`tif c < 92 { return c - 35 }"
& $add "`treturn c - 36"
& $add '}'
& $add ''
& $add 'fn string unpack(string comp){'
& $add "`tvar out = os.sb()"
& $add "`tvar i = 0"
& $add "`tvar n = comp.len()"
& $add "`twhile i < n {"
& $add "`t`tvar c = comp.at(i)"
& $add "`t`tif c == 126 {"
& $add "`t`t`tvar c1 = comp.at(i + 1)"
& $add "`t`t`tif c1 == 126 {"
& $add "`t`t`t`tout.pushChar(126)"
& $add "`t`t`t`ti = i + 2"
& $add "`t`t`t} else {"
& $add "`t`t`t`tvar v = dec90(c1)"
& $add "`t`t`t`tvar ml = 0"
& $add "`t`t`t`tvar dist = 0"
& $add "`t`t`t`tif v < 30 {"
& $add "`t`t`t`t`tml = v + 4"
& $add "`t`t`t`t`tdist = dec90(comp.at(i + 2)) + 1"
& $add "`t`t`t`t`ti = i + 3"
& $add "`t`t`t`t} else {"
& $add "`t`t`t`t`tml = v - 25"
& $add "`t`t`t`t`tdist = dec90(comp.at(i + 2)) * 90 + dec90(comp.at(i + 3)) + 1"
& $add "`t`t`t`t`ti = i + 4"
& $add "`t`t`t`t}"
& $add "`t`t`t`tvar start = out.len() - dist"
& $add "`t`t`t`tvar k = 0"
& $add "`t`t`t`twhile k < ml {"
& $add "`t`t`t`t`tout.pushChar(out.at(start + k))"
& $add "`t`t`t`t`tk = k + 1"
& $add "`t`t`t`t}"
& $add "`t`t`t}"
& $add "`t`t} else {"
& $add "`t`t`tout.pushChar(c)"
& $add "`t`t`ti = i + 1"
& $add "`t`t}"
& $add "`t}"
& $add "`tout.pushChar(0)"
& $add "`treturn out.str()"
& $add '}'
& $add ''

for ($idx = 0; $idx -lt $entries.Count; $idx++) {
    $chunks = $entries[$idx].Chunks
    if ($chunks.Count -eq 1) {
        & $add ("fn string raw_$idx(){ return `"$($chunks[0])`" }")
    } else {
        & $add ("fn string raw_$idx(){")
        & $add "`tvar s = os.sb()"
        foreach ($ch in $chunks) {
            & $add ("`ts.push(`"$ch`")")
        }
        & $add "`ts.pushChar(0)"
        & $add "`treturn s.str()"
        & $add "}"
    }
}

& $add ''
& $add 'fn string get_raw(int idx){'
for ($idx = 0; $idx -lt $entries.Count; $idx++) {
    & $add ("`tif idx == $idx { return raw_$idx() }")
}
& $add "`treturn `"`""
& $add '}'
& $add ''
& $add ("public fn int file_count(){ return $($entries.Count) }")
& $add ''
& $add 'public fn string file_path(int idx){'
for ($idx = 0; $idx -lt $entries.Count; $idx++) {
    & $add ("`tif idx == $idx { return `"$($entries[$idx].Rel)`" }")
}
& $add "`treturn `"`""
& $add '}'
& $add ''
& $add 'public fn bool has_path(string rel){'
& $add "`tif rel.eq(`"src/core/embed.pg`") { return true }"
& $add "`tvar i = 0"
& $add "`tvar n = file_count()"
& $add "`twhile i < n {"
& $add "`t`tif file_path(i).eq(rel) { return true }"
& $add "`t`ti = i + 1"
& $add "`t}"
& $add "`treturn false"
& $add '}'
& $add ''
& $add 'public fn string get_by_path(string rel){'
& $add "`tif rel.eq(`"src/core/embed.pg`") {"
& $add ("`t`treturn `"$(Escape-Pg ($Utf8NoBom.GetBytes($stubSrc)))`"")
& $add "`t}"
& $add "`tvar i = 0"
& $add "`tvar n = file_count()"
& $add "`twhile i < n {"
& $add "`t`tif file_path(i).eq(rel) { return unpack(get_raw(i)) }"
& $add "`t`ti = i + 1"
& $add "`t}"
& $add "`treturn `"`""
& $add '}'
& $add ''
& $add 'public fn string mod_path(string name){'
foreach ($m in $modMap) {
    & $add ("`tif name.eq(`"$($m.Base)`") { return `"$($m.Imp)`" }")
}
& $add "`treturn `"`""
& $add '}'
& $add ''
& $add 'fn string norm_name(string name){'
& $add "`tvar sb = os.sb()"
& $add "`tvar i = 0"
& $add "`twhile i < name.len() {"
& $add "`t`tvar c = name.at(i)"
& $add "`t`tif c == 46 { sb.pushChar(47) } else { sb.pushChar(c) }"
& $add "`t`ti = i + 1"
& $add "`t}"
& $add "`tsb.pushChar(0)"
& $add "`treturn sb.str()"
& $add '}'
& $add ''
& $add 'public fn string resolve_path(string name){'
& $add "`tvar nm = norm_name(name)"
& $add "`tif nm.eq(`"embed`") || nm.eq(`"core/embed`") || nm.eq(`"src/core/embed`") { return `"src/core/embed.pg`" }"
& $add "`tvar c1 = `"src/`" + nm + `".pg`""
& $add "`tif has_path(c1) { return c1 }"
& $add "`tvar c2 = nm + `".pg`""
& $add "`tif has_path(c2) { return c2 }"
& $add "`tvar mp = mod_path(nm)"
& $add "`tif mp.len() > 0 { return `"src/`" + mp + `".pg`" }"
& $add "`treturn `"`""
& $add '}'

[System.IO.File]::WriteAllText($OutPath, $sb.ToString(), $Utf8NoBom)
Write-Host ("embed.pg written (ps1): {0} files, {1} -> {2} bytes" -f $entries.Count, $totRaw, $totCmp)
