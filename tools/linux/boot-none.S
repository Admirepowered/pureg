// tools/linux/boot-none.S —— none 目标的引导代码源文件
//
// 32 位入口 -> 长模式 -> 初始化 COM1 -> 取入口指针 -> 跳转
//
// 汇编并生成内嵌字节表：
//   as boot-none.S -o /tmp/stub.o
//   ld -Ttext=0x101000 /tmp/stub.o -o /tmp/stub.elf
//   objcopy -O binary -j .text /tmp/stub.elf /tmp/stub.bin
//   python3 tools/linux/gen-boot.py /tmp src/plat/none/boot.pg
//     （gen-boot.py 读 <目录>/stub.bin，写出 boot.pg）
//
// 入口地址从 0x400000 处读 8 字节：程序段最前面是字符串池，
// 真正的入口在池之后，不能硬编码 0x401000。'
.section .text
.code32
.globl _start
_start:
    cli
    cld
    mov $0x300000, %esp
    // 清零页表 0x110000..0x114000
    mov $0x110000, %edi
    xor %eax, %eax
    mov $0x1000, %ecx
    rep stosl
    // PML4[0] = PDPT | P|RW
    movl $0x111003, 0x110000
    // PDPT[0] = PD | P|RW
    movl $0x112003, 0x111000
    // PD: 512 个 2MB 页，恒等映射前 1GB
    mov $0x112000, %edi
    mov $0, %eax
    mov $512, %ecx
1:
    mov %eax, %edx
    or $0x83, %edx
    mov %edx, (%edi)
    movl $0, 4(%edi)
    add $0x200000, %eax
    add $8, %edi
    dec %ecx
    jnz 1b
    // GDT @0x113000：null / 64 位代码 0x08 / 64 位数据 0x10
    movl $0, 0x113000
    movl $0, 0x113004
    movl $0x0000FFFF, 0x113008
    movl $0x00AF9A00, 0x11300C
    movl $0x0000FFFF, 0x113010
    movl $0x00CF9200, 0x113014
    movw $0x17, 0x113800
    movl $0x113000, 0x113802
    lgdt 0x113800
    mov %cr4, %eax
    or $0x20, %eax
    mov %eax, %cr4
    mov $0xC0000080, %ecx
    rdmsr
    or $0x100, %eax
    wrmsr
    mov $0x110000, %eax
    mov %eax, %cr3
    mov %cr0, %eax
    or $0x80000001, %eax
    mov %eax, %cr0
    ljmp $0x08, $long_mode

.code64
long_mode:
    mov $0x10, %ax
    mov %ax, %ds
    mov %ax, %es
    mov %ax, %ss
    mov %ax, %fs
    mov %ax, %gs
    mov $0x300000, %esp
    // COM1 初始化：115200 8N1
    mov $0x3F9, %dx
    xor %al, %al
    out %al, %dx
    mov $0x3FB, %dx
    mov $0x80, %al
    out %al, %dx
    mov $0x3F8, %dx
    mov $0x01, %al
    out %al, %dx
    mov $0x3F9, %dx
    xor %al, %al
    out %al, %dx
    mov $0x3FB, %dx
    mov $0x03, %al
    out %al, %dx
    mov $0x3FA, %dx
    mov $0xC7, %al
    out %al, %dx
    mov $0x3FC, %dx
    mov $0x0B, %al
    out %al, %dx
    // 入口地址由 ELF 程序段头 8 字节给出（0x400000），
    // 因为代码最前面是字符串池，真正的入口在池后面
    mov $0x400000, %rax
    mov (%rax), %rax
    jmp *%rax
