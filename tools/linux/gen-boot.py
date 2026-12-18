#!/usr/bin/env python3
# 生成 src/plat/none/boot.pg（内嵌引导代码字节）
# 用法：
#   python3 tools/linux/gen-boot.py <含 stub.bin 的目录> <输出 boot.pg 路径>
# stub.bin 由 tools/linux/boot-none.S 汇编得到，见该文件头部说明。
import sys, os

base = sys.argv[1]
out_path = sys.argv[2]
data = open(base + '/stub.bin', 'rb').read()

lines = []
lines.append('// ===================================================================')
lines.append('// plat/none/boot.pg —— none 目标的引导代码（32 位 -> 长模式）')
lines.append('//')
lines.append('// 这段机器码由 .tmp/bare/stub.S 经 as/ld 汇编得到，固定加载到')
lines.append('// 0x101000，32 位保护模式入口：')
lines.append('//   1. 清零页表区 (0x110000..0x114000)')
lines.append('//   2. 建 PTE：PML4 -> PDPT -> 512 个 2MB 页，恒等映射前 1GB')
lines.append('//   3. 写 GDT（64 位代码段 0x08 / 数据段 0x10），lgdt')
lines.append('//   4. 置 CR4.PAE、EFER.LME、CR3、CR0.PG|PE')
lines.append('//   5. far jump 到 64 位代码，设段寄存器与栈 (0x300000)')
lines.append('//   6. 初始化 COM1（115200 8N1）')
lines.append('//   7. 跳到 0x401000（PureG 生成的程序入口）')
lines.append('//')
lines.append('// 生成方式见 tools/linux/gen-boot.py（等价于下面的字节表）。')
lines.append('// ===================================================================')
lines.append('')
lines.append('public fn int[:] boot_code(){')
lines.append('\tvar b: int[:] = []')
for c in data:
    lines.append('\tb.push(0x%02X)' % c)
lines.append('\treturn b')
lines.append('}')
lines.append('')
lines.append('var BOOT_VADDR: int = 0x101000')
lines.append('var BOOT_ENTRY: int = 0x101000')
lines.append('')

open(out_path, 'w', encoding='utf-8').write('\n'.join(lines))
print('boot.pg written: %d bytes of code, %d lines' % (len(data), len(lines)))
