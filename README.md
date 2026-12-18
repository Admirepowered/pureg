# PureG

一个小型、静态类型、能编译自己的系统语言。C 引导链负责确定性自举，原生后端直接生成 Windows PE32/PE32+ 或 Linux ELF64，不依赖 gcc/ld 生成目标程序。

网络与密码学库目前限定 64 位目标；x86 PE32 保留语言/编译器兼容回归。

## 目标与目录

- `src/boot/pg0.c`：C 引导编译器
- `src/core/pgc.pg`：PureG 前端与 C 后端
- `src/core/emit.pg`：Windows 原生后端
- `src/arch/`：x86/x64 编码、PE/ELF 打包
- `src/plat/win/`、`src/plat/linux/`：无 libc 运行时与网络原语
- `src/net/`：bytes、SHA-256/384/512、HMAC/TLS PRF、AES-128-GCM
- `runtime/pg_runtime.h`：Phase A C 运行时
- `tests/`：语言、后端、网络和密码学自检

## 两条编译链

### Phase A：C 引导链

```text
src/boot/pg0.c -> pg1.c -> pg1 -> pg2.c -> pg2 -> pg3.c
                                                pg2.c == pg3.c
```

### Phase B：原生后端

```text
main.pg --target=x86   -> PE32
main.pg --target=x64   -> PE32+
main.pg --target=linux -> ELF64
main.pg --target=none  -> 裸机 ELF64（QEMU PVH 引导，串口输出）
```

## 快速开始

```powershell
pwsh build.ps1 -Test
build\pg.exe --target=x64 -o out.exe examples/main.pg
```

```bash
./tools/linux/build.sh --test
build/pg --target=linux -o out.elf examples/main.pg
./tools/linux/test-none.sh build/pg   # 裸机目标：编译 + QEMU 启动验证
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

x64/ELF64 保留完整 64 位 `int`；x86 目标按 32 位机器整数截断。完整语法见 [SPEC.md](SPEC.md)。

## 自举验收

```bash
bash build/w/all.sh
```

该脚本验证三端 fixpoint、C 引导链字节一致，以及 `i64`、`lpi`、`feat`、`sb`、SHA、AES/GCM/HMAC 回归。网络冒烟测试 `tests/netprim.pg` 需要联网，在 Windows x64 上验证 DNS/TCP/poll/send/recv/rand/time。

## 当前状态与限制

- ✅ x64 PE32+、x86 PE32、Linux ELF64 三端自举与 C 链一致
- ✅ 网络运行时基础原语
- ✅ SHA-256/384/512、HMAC-SHA256/TLS PRF、AES-128-GCM
- 🚧 P-256、RSA/X.509、证书链和 TLS 1.2/HTTPS 仍在实现
- 🚧 crypto/TLS 只支持 64 位目标
- 🚧 float 仍按整数路径处理
