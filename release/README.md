# PureG v0.1

PureG 是一个用 PureG 自己写成的编译器：前端、类型检查、后端（PE32 / PE32+ / ELF64）
全部在 `main.pg` 与其模块里，不依赖 gcc、llvm 或任何外部工具链来产出可执行文件。

v0.1 是第一个自举闭环版本：三个平台的编译器都能**从源码重新编译出自己**，
且产物与发布二进制逐字节一致。

## 下载

二进制不放在仓库里，从 **GitHub Releases** 下载：

<https://github.com/Admirepowered/pureg/releases/tag/v0.1>

| 平台 | 文件 | 大小 |
|---|---|---|
| Windows x86 (PE32) | `pureg-x86.exe` | 239104 字节 |
| Windows x64 (PE32+) | `pureg-x64.exe` | 425984 字节 |
| Linux x86-64 (ELF64) | `pureg-linux.elf` | 1058024 字节 |

下载后放到仓库根目录（或在下面的命令里改用绝对路径），把 Linux 产物加可执行位：

```bash
chmod +x pureg-linux.elf
```

Windows 二进制为原生 PE，除系统 `kernel32` / `ws2_32` 外无额外 DLL 依赖。
Linux 二进制为静态 ELF，无动态链接依赖。

## 用法

```
pureg [options] [source]

  source              省略时在当前目录查找 main.pg；也可传目录
  -o NAME             输出文件名
  -I DIR              追加 import 搜索目录
  --target=x86|32     目标为 x86-32 PE32
  --target=x64|64     目标为 x64 PE32+
  -h                  显示帮助
```

Linux 版入口是 `main_linux.pg`，产出 ELF64：

```
pureg-linux <source> [-o out.elf]
```

## 自举验证

三个发布二进制都用「构建自身」的方式验证过。

### 一键脚本

```bash
# Linux
./release/bootstrap.sh

# Windows
pwsh release/bootstrap.ps1
```

脚本会从源码编译两代产物并比对 SHA256。

### 手动命令

```bash
# Windows x86
pureg-x86.exe --target=x86 -I src -o gen1.exe main.pg
gen1.exe      --target=x86 -I src -o gen2.exe main.pg
# gen1.exe 与 gen2.exe 的 SHA256 相同，且与 pureg-x86.exe 相同

# Windows x64
pureg-x64.exe --target=x64 -I src -o gen1.exe main.pg
gen1.exe      --target=x64 -I src -o gen2.exe main.pg

# Linux x64
./pureg-linux.elf -o gen1.elf main_linux.pg
./gen1.elf        -o gen2.elf main_linux.pg
```

实测结果（`release == gen1 == gen2`）：

| 平台 | 尺寸 | SHA256 |
|---|---|---|
| Windows x86 | 239104 | `46A9AD2F8EFE1791906A0ADBF2BDC1DC9F2DD7DEB24746DC9A0FB7EFF3C0DA16` |
| Windows x64 | 425984 | `FEC478498A1066C9CD4E42F4C9D65F52CA133FC082AEE23B0990FE2EABFECAC6` |
| Linux x64 | 1058024 | `45C2E3AA5716AE470047D216C32BED3EDDEC0BC57A55C1235D6E8C2171D2AB7B` |

## 交叉编译

编译器可在一种位数下产出另一种位数的目标。四种组合均能收敛到 fixpoint：

| 编译器 | 目标 | gen1 | gen2 | gen3 | fixpoint |
|---|---|---|---|---|---|
| x86 | x86 | 239104 | 239104 | 239104 | OK |
| x86 | x64 | 404480 | 425984 | 425984 | OK |
| x64 | x86 | 261632 | 239104 | 239104 | OK |
| x64 | x64 | 425984 | 425984 | 425984 | OK |

注：跨位数生成的第一代产物尺寸会与原生构建略有差异（如 x64 编译器产出的
x86 产物首代为 261632 而非 239104），但从第二代起收敛到与原生完全相同的字节。

## 网络

两套后端都实现了不加密 HTTP 所需的 socket 原语：

- Windows：`ws2_32.dll` 的 `WSAStartup` / `socket` / `connect` / `send` / `recv` / `closesocket`
- Linux：`socket` / `connect` / `sendto` / `recvfrom` / `close` 系统调用

实测访问 `http://baidu.com`：

```
HTTP/1.0 301 Moved Permanently
Location: https://www.baidu.com/
Content-Length: 57
Content-Type: text/html; charset=utf-8

<a href="https://www.baidu.com/">Moved Permanently</a>.
```

复现：

```bash
# Windows
pureg-x64.exe --target=x64 -I src -o http.exe tests/whttp.pg
./http.exe

# Linux
./pureg-linux.elf -o http.elf tests/h4.pg
chmod +x http.elf && ./http.elf
```

## 已知限制

- **Linux 后端的语言覆盖度低于 Windows 后端**。Linux 后端支持自举所需的全部构造
  （函数、结构体、数组、字符串、控制流、模块系统），但尚缺 `float`、
  `string.upper` / `string.startsWith` / `float.int`、`os.write` 等；
  因此 `examples/main.pg` 目前只能用 Windows 后端编译。
- 两个后端的整数为 32 位，指针宽度由目标决定。
- Windows 后端采用固定节布局（`.data` 0x1000 / `.idata` 0x4000 / `.text` 0x5000），
  运行期单次 mmap 512MB 的 bump 分配器（不回收）。
- Linux 后端 `.data` 固定在 RVA 0x100000。

## 源码结构

```
main.pg                       Windows 入口（PE32 / PE32+）
main_linux.pg                 Linux 入口（ELF64）
src/core/pgc.pg               词法 / 语法 / 类型检查
src/core/emit.pg              Windows 代码生成
src/arch/asm.pg               x86 / x64 指令编码
src/arch/pe.pg                PE 生成
src/arch/elf.pg               ELF 生成
src/arch/codegen.pg           跨后端共享的代码生成工具
src/plat/win/rt.pg            Windows 运行时（kernel32 + ws2_32）
src/plat/linux/lrt.pg         Linux 运行时（系统调用）
src/plat/linux/emit_linux.pg  Linux 代码生成
examples/                     示例
tests/                        测试用例
release/                      发布说明与自举脚本
```

## 从 C bootstrap 重建（可选）

仓库保留了最初的 C 版 bootstrap（`src/boot/pg0.c`），用于在没有任何 PureG
二进制、也无法下载 Release 时从零重建：

```bash
gcc -O2 -std=c99 -I runtime src/boot/pg0.c -o pgc0.exe
pgc0.exe -o gen1.c main.pg
gcc -O2 -std=c99 -I runtime gen1.c -o pureg-x86.exe
```

之后即可用 `pureg-x86.exe` 产出的原生二进制接替 C 版，后续全部走自举。
