# PureG

一个小型、静态类型、能编译自己的系统语言。**纯自举**：用上一版 Release 的二进制
引导源码反复自举到 fixpoint，不经过任何 C 引导链；原生后端直接生成
Windows PE32/PE32+、Linux ELF64 和裸机 ELF64，不依赖 gcc/ld 生成目标程序。

网络与密码学库目前限定 64 位目标；x86 PE32 保留语言/编译器兼容回归。

## 目标与目录

- `src/core/pgc.pg`：PureG 前端（词法/语法/类型检查）
- `src/core/emit.pg`：Windows 原生后端
- `src/plat/linux/emit_linux.pg`：Linux / 裸机（none）原生后端
- `src/arch/pasm.pg`：文本汇编器（`.pgs` 汇编源）
- `src/arch/`：x86/x64 编码、PE/ELF 打包
- `src/plat/win/`、`src/plat/linux/`、`src/plat/none/`：无 libc 运行时与网络原语
- `src/net/`：bytes、SHA-256/384/512、HMAC/TLS PRF、AES-128-GCM
- `tests/`：语言、后端、网络和密码学自检
- `src/plat/none/boot-none.pgs`：裸机引导的 `.pgs` 汇编源

## 编译链

只有一条链：自身引导。引导编译器来自已有产物或 GitHub Release，
反复自举直到连续两代哈希相同（fixpoint）。

```text
引导二进制 --target=linux  main.pg  ->  gen1  ->  gen2  ->  ... 直到 genN == genN+1
```

目标（一次编译可产任意端）：

```text
main.pg --target=x86   -> PE32
main.pg --target=x64   -> PE32+
main.pg --target=linux -> ELF64
main.pg --target=none  -> 裸机 ELF64（QEMU PVH 引导，串口输出）
.pgs                     -> 扁平机器码（纯 PureG 文本汇编器 pasm 汇编）
```

`.pgs` 汇编文件示例：`src/plat/none/boot-none.pgs`（裸机引导代码就是它汇编出来的）。

## 快速开始

```powershell
pwsh build.ps1 -Test        # 自动取引导二进制（已有 build/pg-x64.exe 或从 Release 下载）
build\pg.exe --target=x64 -o out.exe examples/main.pg
```

```bash
./tools/linux/build.sh --test
build/pg-linux.elf --target=linux -o out.elf examples/main.pg
./tools/linux/test-none.sh build/pg-linux.elf   # 裸机目标：编译 + QEMU 启动验证
# .pgs 汇编：
build/pg-linux.elf src/plat/none/boot-none.pgs --base=0x101000 -o boot.bin
```

目标程序的运行时由后端直接发射；Windows 网络使用 Winsock/Bcrypt/kernel32，Linux 使用直接 syscall。

## 语言与内建 API

支持 `int`、`float`、`string`、`bool`、`void`、动态数组 `T[:]` 和字节缓冲 `sb`；支持结构体、模块、循环、数组和字符串方法。位移包括算术右移 `>>` 与逻辑右移 `>>>`。

常用内建：

```text
os.print / printInt / write / eprint
os.readFile / writeFile / exists / run / argc / arg / exit
os.sb / recvByte / getHostByName / connectIP / sendBytes / poll
os.socket / connect / send / recv / recvbuf / close / rand / time
os.socketU / sendto
```

`sb.at(i)`、`sb.set(i, byte)` 可读写单个字节。`src/net/bytes.pg` 的多字节编码使用大端序。

### 内联汇编

`.pg` 里可以嵌 `asm { ... }`，内容是 `.pgs` 汇编语法，编译到该语句时由
`arch/pasm.pg` 现场汇编并插入机器码：

```pureg
fn void main(){
    asm {
        mov eax, 0x1234
        nop
    }
}
```

x64/ELF64 保留完整 64 位 `int`；x86 目标按 32 位机器整数截断。完整语法见 [SPEC.md](SPEC.md)。

## 自举验收

CI（`release/ci-linux.sh` / `release/ci-windows.ps1`）与
`tools/linux/build.sh --test` / `tools/win/build.ps1 -Test` 都验证：
三端自举到 fixpoint，以及 `i64`、`lpi`、`sb`、x25519/HKDF/P-256 等回归。
`tools/linux/test-none.sh` 用 QEMU 跑裸机目标。

## 当前状态与限制

- ✅ x64 PE32+、x86 PE32、Linux ELF64 三端自举到 fixpoint
- ✅ 裸机目标 `--target=none`（PVH ELF64，QEMU 可跑）
- ✅ `.pgs` 文本汇编器（`arch/pasm.pg`）
- ✅ 网络运行时基础原语
- ✅ SHA-256/384/512、HMAC-SHA256/TLS PRF、AES-128-GCM
- 🚧 P-256、RSA/X.509、证书链和 TLS 1.2/HTTPS 仍在实现
- 🚧 crypto/TLS 只支持 64 位目标
- 🚧 float 仍按整数路径处理
