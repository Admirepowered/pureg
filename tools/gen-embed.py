#!/usr/bin/env python3
# =====================================================================
# tools/gen-embed.py — 把 main.pg 与 src/ 下的全部源码打包进 src/core/embed.pg
#
# 用法：python3 tools/gen-embed.py
#
# 规则：
#   - 收集 main.pg 与 src/**/*.pg、src/**/*.pgs（排除 src/core/embed.pg 自身）
#   - 统一按 POSIX 相对路径字典序排列、行尾规范为 LF，保证跨平台输出逐字节一致
#   - .pg 文件剥离字符串外的 // 行注释与行尾空白（保留空行以保持精确行号），再做 LZ77 压缩
#     —— 减小体积以保证旧版 v0.1.8 Linux 引导编译器在 1MB .text 与 240KB readFile 限制内仍可自举
#   - 逐文件使用纯可打印 ASCII 的 LZ77 无损压缩（转义符 '~'，90 字符表）
#   - 同时支持 tools/win/gen-embed.ps1，二者产出 SHA256 完全相同
# =====================================================================
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT_PATH = os.path.join(ROOT, 'src', 'core', 'embed.pg')

# 90 个安全可打印 ASCII：35('#')..125('}') 去掉 92('\')，不含 '"'、'\'、'~'、控制符
ALPH = [c for c in range(35, 126) if c != 92]
BASE = len(ALPH)  # 90


def dec90(c):
    return c - 35 if c < 92 else c - 36


def compress_lz(raw_bytes):
    s = raw_bytes.replace(b'\r\n', b'\n')
    n = len(s)
    out = bytearray()
    ht = {}
    i = 0
    while i < n:
        best_gain = 0
        best_kind = 0  # 1=短匹配(3B), 2=长匹配(4B)
        best_len = 0
        best_dist = 0
        if i + 4 <= n and (s[i] & 0xC0) != 0x80:
            key = s[i:i + 4]
            cands = ht.get(key)
            if cands:
                start_idx = len(cands) - 64
                if start_idx < 0:
                    start_idx = 0
                for idx in range(len(cands) - 1, start_idx - 1, -1):
                    pos = cands[idx]
                    dist = i - pos
                    if dist > BASE * BASE:
                        break
                    ml = 4
                    lim = n - i
                    if lim > 64:
                        lim = 64
                    while ml < lim and s[pos + ml] == s[i + ml]:
                        ml += 1
                    if dist <= BASE:
                        ml_s = ml if ml <= 33 else 33
                        while ml_s >= 4 and (i + ml_s) < n and (s[i + ml_s] & 0xC0) == 0x80:
                            ml_s -= 1
                        if ml_s >= 4:
                            gain = ml_s - 3
                            if gain > best_gain:
                                best_gain = gain
                                best_kind = 1
                                best_len = ml_s
                                best_dist = dist
                    if ml >= 5:
                        ml_l = ml
                        while ml_l >= 5 and (i + ml_l) < n and (s[i + ml_l] & 0xC0) == 0x80:
                            ml_l -= 1
                        if ml_l >= 5:
                            gain = ml_l - 4
                            if gain > best_gain:
                                best_gain = gain
                                best_kind = 2
                                best_len = ml_l
                                best_dist = dist
        if best_gain > 0:
            if best_kind == 1:
                out.append(126)
                out.append(ALPH[best_len - 4])
                out.append(ALPH[best_dist - 1])
            else:
                out.append(126)
                out.append(ALPH[30 + best_len - 5])
                d = best_dist - 1
                out.append(ALPH[d // BASE])
                out.append(ALPH[d % BASE])
            for k in range(best_len):
                if i + k + 4 <= n:
                    k2 = s[i + k:i + k + 4]
                    lst = ht.get(k2)
                    if lst is None:
                        ht[k2] = [i + k]
                    else:
                        lst.append(i + k)
            i += best_len
        else:
            b = s[i]
            if i + 4 <= n:
                k2 = s[i:i + 4]
                lst = ht.get(k2)
                if lst is None:
                    ht[k2] = [i]
                else:
                    lst.append(i)
            if b == 126:
                out.append(126)
                out.append(126)
            else:
                out.append(b)
            i += 1
    return bytes(out)


def decompress_lz(comp):
    out = bytearray()
    i = 0
    n = len(comp)
    while i < n:
        c = comp[i]
        if c == 126:
            c1 = comp[i + 1]
            if c1 == 126:
                out.append(126)
                i += 2
            else:
                v = dec90(c1)
                if v < 30:
                    ml = v + 4
                    dist = dec90(comp[i + 2]) + 1
                    i += 3
                else:
                    ml = v - 25
                    dist = dec90(comp[i + 2]) * 90 + dec90(comp[i + 3]) + 1
                    i += 4
                start = len(out) - dist
                for k in range(ml):
                    out.append(out[start + k])
        else:
            out.append(c)
            i += 1
    return bytes(out)


def pg_escape(data_bytes):
    text = data_bytes.decode('utf-8')
    text = text.replace('\\', '\\\\')
    text = text.replace('"', '\\"')
    text = text.replace('\r', '')
    text = text.replace('\n', '\\n')
    text = text.replace('\t', '\\t')
    return text


def split_utf8_chunks(data_bytes, max_len=3500):
    chunks = []
    n = len(data_bytes)
    pos = 0
    while pos < n:
        end = pos + max_len
        if end >= n:
            end = n
        else:
            while end > pos and (data_bytes[end] & 0xC0) == 0x80:
                end -= 1
        chunks.append(pg_escape(data_bytes[pos:end]))
        pos = end
    return chunks


def collect_files():
    rels = []
    main_pg = os.path.join(ROOT, 'main.pg')
    if os.path.isfile(main_pg):
        rels.append('main.pg')
    src_root = os.path.join(ROOT, 'src')
    for dirpath, dirnames, filenames in os.walk(src_root):
        dirnames.sort()
        filenames.sort()
        for fn in filenames:
            if not (fn.endswith('.pg') or fn.endswith('.pgs')):
                continue
            full = os.path.join(dirpath, fn)
            rel = os.path.relpath(full, ROOT).replace('\\', '/')
            if rel == 'src/core/embed.pg':
                continue
            rels.append(rel)
    rels.sort()
    return rels


def strip_pg_comments(raw_bytes):
    text = raw_bytes.decode('utf-8')
    out = []
    for line in text.split('\n'):
        in_s = False
        esc = False
        cut = len(line)
        i = 0
        n = len(line)
        while i < n:
            ch = line[i]
            if in_s:
                if esc:
                    esc = False
                elif ch == '\\':
                    esc = True
                elif ch == '"':
                    in_s = False
            else:
                if ch == '"':
                    in_s = True
                elif ch == '/' and i + 1 < n and line[i + 1] == '/':
                    cut = i
                    break
            i += 1
        out.append(line[:cut].rstrip(' \t'))
    return '\n'.join(out).encode('utf-8')


def main():
    rels = collect_files()
    entries = []
    tot_raw = 0
    tot_cmp = 0
    for rel in rels:
        full = os.path.join(ROOT, rel)
        raw = open(full, 'rb').read().replace(b'\r\n', b'\n')
        if rel.endswith('.pg'):
            raw = strip_pg_comments(raw)
        comp = compress_lz(raw)
        if decompress_lz(comp) != raw:
            sys.stderr.write('gen-embed: roundtrip failed for %s\n' % rel)
            sys.exit(1)
        tot_raw += len(raw)
        tot_cmp += len(comp)
        entries.append((rel, split_utf8_chunks(comp, 3500)))

    # 裸模块名 -> src/ 下相对模块路径（去 .pg），仅映射 src/**/*.pg
    mod_map = []
    for rel, _ in entries:
        if rel.startswith('src/') and rel.endswith('.pg'):
            imp = rel[4:-3]  # e.g. net/tls
            base = imp.split('/')[-1]
            mod_map.append((base, imp))

    stub_src = (
        'public fn int file_count(){ return 0 }\n'
        'public fn string file_path(int idx){ return "" }\n'
        'public fn bool has_path(string rel){ return false }\n'
        'public fn string get_by_path(string rel){ return "" }\n'
        'public fn string mod_path(string name){ return "" }\n'
        'public fn string resolve_path(string name){ return "" }\n'
    )

    lines = []
    lines.append('// ===================================================================')
    lines.append('// core/embed.pg —— 内置的编译器与标准库源码（构建时自动生成，勿手改）')
    lines.append('//')
    lines.append('// 生成：python3 tools/gen-embed.py 或 pwsh tools/win/gen-embed.ps1')
    lines.append('// 收录 main.pg 与 src/ 下全部既有源码（LZ77 无损压缩，按需解压）。')
    lines.append('// ===================================================================')
    lines.append('')
    lines.append('fn int dec90(int c){')
    lines.append('\tif c < 92 { return c - 35 }')
    lines.append('\treturn c - 36')
    lines.append('}')
    lines.append('')
    lines.append('fn string unpack(string comp){')
    lines.append('\tvar out = os.sb()')
    lines.append('\tvar i = 0')
    lines.append('\tvar n = comp.len()')
    lines.append('\twhile i < n {')
    lines.append('\t\tvar c = comp.at(i)')
    lines.append('\t\tif c == 126 {')
    lines.append('\t\t\tvar c1 = comp.at(i + 1)')
    lines.append('\t\t\tif c1 == 126 {')
    lines.append('\t\t\t\tout.pushChar(126)')
    lines.append('\t\t\t\ti = i + 2')
    lines.append('\t\t\t} else {')
    lines.append('\t\t\t\tvar v = dec90(c1)')
    lines.append('\t\t\t\tvar ml = 0')
    lines.append('\t\t\t\tvar dist = 0')
    lines.append('\t\t\t\tif v < 30 {')
    lines.append('\t\t\t\t\tml = v + 4')
    lines.append('\t\t\t\t\tdist = dec90(comp.at(i + 2)) + 1')
    lines.append('\t\t\t\t\ti = i + 3')
    lines.append('\t\t\t\t} else {')
    lines.append('\t\t\t\t\tml = v - 25')
    lines.append('\t\t\t\t\tdist = dec90(comp.at(i + 2)) * 90 + dec90(comp.at(i + 3)) + 1')
    lines.append('\t\t\t\t\ti = i + 4')
    lines.append('\t\t\t\t}')
    lines.append('\t\t\t\tvar start = out.len() - dist')
    lines.append('\t\t\t\tvar k = 0')
    lines.append('\t\t\t\twhile k < ml {')
    lines.append('\t\t\t\t\tout.pushChar(out.at(start + k))')
    lines.append('\t\t\t\t\tk = k + 1')
    lines.append('\t\t\t\t}')
    lines.append('\t\t\t}')
    lines.append('\t\t} else {')
    lines.append('\t\t\tout.pushChar(c)')
    lines.append('\t\t\ti = i + 1')
    lines.append('\t\t}')
    lines.append('\t}')
    lines.append('\tout.pushChar(0)')
    lines.append('\treturn out.str()')
    lines.append('}')
    lines.append('')

    for idx, (rel, chunks) in enumerate(entries):
        if len(chunks) == 1:
            lines.append('fn string raw_%d(){ return "%s" }' % (idx, chunks[0]))
        else:
            lines.append('fn string raw_%d(){' % idx)
            lines.append('\tvar s = os.sb()')
            for ch in chunks:
                lines.append('\ts.push("%s")' % ch)
            lines.append('\ts.pushChar(0)')
            lines.append('\treturn s.str()')
            lines.append('}')

    lines.append('')
    lines.append('fn string get_raw(int idx){')
    for idx in range(len(entries)):
        lines.append('\tif idx == %d { return raw_%d() }' % (idx, idx))
    lines.append('\treturn ""')
    lines.append('}')
    lines.append('')
    lines.append('public fn int file_count(){ return %d }' % len(entries))
    lines.append('')
    lines.append('public fn string file_path(int idx){')
    for idx, (rel, _) in enumerate(entries):
        lines.append('\tif idx == %d { return "%s" }' % (idx, rel))
    lines.append('\treturn ""')
    lines.append('}')
    lines.append('')
    lines.append('public fn bool has_path(string rel){')
    lines.append('\tif rel.eq("src/core/embed.pg") { return true }')
    lines.append('\tvar i = 0')
    lines.append('\tvar n = file_count()')
    lines.append('\twhile i < n {')
    lines.append('\t\tif file_path(i).eq(rel) { return true }')
    lines.append('\t\ti = i + 1')
    lines.append('\t}')
    lines.append('\treturn false')
    lines.append('}')
    lines.append('')
    lines.append('public fn string get_by_path(string rel){')
    lines.append('\tif rel.eq("src/core/embed.pg") {')
    lines.append('\t\treturn "%s"' % pg_escape(stub_src.encode('utf-8')))
    lines.append('\t}')
    lines.append('\tvar i = 0')
    lines.append('\tvar n = file_count()')
    lines.append('\twhile i < n {')
    lines.append('\t\tif file_path(i).eq(rel) { return unpack(get_raw(i)) }')
    lines.append('\t\ti = i + 1')
    lines.append('\t}')
    lines.append('\treturn ""')
    lines.append('}')
    lines.append('')
    lines.append('public fn string mod_path(string name){')
    for base, imp in mod_map:
        lines.append('\tif name.eq("%s") { return "%s" }' % (base, imp))
    lines.append('\treturn ""')
    lines.append('}')
    lines.append('')
    lines.append('fn string norm_name(string name){')
    lines.append('\tvar sb = os.sb()')
    lines.append('\tvar i = 0')
    lines.append('\twhile i < name.len() {')
    lines.append('\t\tvar c = name.at(i)')
    lines.append('\t\tif c == 46 { sb.pushChar(47) } else { sb.pushChar(c) }')
    lines.append('\t\ti = i + 1')
    lines.append('\t}')
    lines.append('\tsb.pushChar(0)')
    lines.append('\treturn sb.str()')
    lines.append('}')
    lines.append('')
    lines.append('public fn string resolve_path(string name){')
    lines.append('\tvar nm = norm_name(name)')
    lines.append('\tif nm.eq("embed") || nm.eq("core/embed") || nm.eq("src/core/embed") { return "src/core/embed.pg" }')
    lines.append('\tvar c1 = "src/" + nm + ".pg"')
    lines.append('\tif has_path(c1) { return c1 }')
    lines.append('\tvar c2 = nm + ".pg"')
    lines.append('\tif has_path(c2) { return c2 }')
    lines.append('\tvar mp = mod_path(nm)')
    lines.append('\tif mp.len() > 0 { return "src/" + mp + ".pg" }')
    lines.append('\treturn ""')
    lines.append('}')
    lines.append('')

    content = '\n'.join(lines)
    with open(OUT_PATH, 'w', encoding='utf-8', newline='\n') as f:
        f.write(content)
    print('embed.pg written: %d files, %d -> %d bytes (%.1f%%)' % (
        len(entries), tot_raw, tot_cmp, tot_cmp * 100.0 / tot_raw))


if __name__ == '__main__':
    main()
