#!/usr/bin/env python3
# 把 src/plat/none/boot-none.pgs 的内容嵌入成 PureG 字符串模块 src/plat/none/bootsrc.pg
#
# 用法：python3 tools/linux/gen-bootsrc.py
import sys

SRC = 'src/plat/none/boot-none.pgs'
DST = 'src/plat/none/bootsrc.pg'

text = open(SRC, encoding='utf-8').read()
# PureG 字符串字面量转义
out = text.replace('\\', '\\\\').replace('"', '\\"').replace('\r', '')
out = out.replace('\n', '\\n')

lines = []
lines.append('// ===================================================================')
lines.append('// plat/none/bootsrc.pg —— 内嵌的引导代码源码（自动生成，勿手改）')
lines.append('//')
lines.append('// 来源：src/plat/none/boot-none.pgs（.pgs 汇编源）')
lines.append('// 生成：python3 tools/linux/gen-bootsrc.py')
lines.append('// 由 arch/pasm.pg 在编译 --target=none 时汇编成机器码。')
lines.append('// ===================================================================')
lines.append('')
lines.append('var BOOT_VADDR: int = 0x101000')
lines.append('var BOOT_ENTRY: int = 0x101000')
lines.append('')
lines.append('public fn string boot_asm(){')
lines.append('\treturn "' + out + '"')
lines.append('}')
lines.append('')

open(DST, 'w', encoding='utf-8', newline='\n').write('\n'.join(lines))
print('bootsrc.pg written (%d bytes source)' % len(text))
