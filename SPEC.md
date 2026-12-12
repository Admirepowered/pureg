# PureG 语言规范 v1.0

PureG 是一门静态类型、C 风格语法的小型系统语言。设计目标是能由约束明确的 C 引导编译器编译，并能编译自身。

---

## 1. 词法

| 类别 | 形式 |
|---|---|
| 标识符 | `[A-Za-z_][A-Za-z0-9_]*` |
| 整数 | 十进制或 `0x` 十六进制；语义按目标位宽回绕 |
| 浮点 | `[0-9]+\.[0-9]+` / `[0-9]+[eE][+-]?[0-9]+` |
| 字符串 | `"..."`，支持 `\" \\ \n \t \r \0` |
| 注释 | `//` 行注释、`/* */` 块注释 |
| 关键字 | `import public fn let var if else while break continue return true false void int float string bool struct` |
| 运算符 | `+ - * / % = == != < <= > >= && || ! . , ( ) { } [ ] [:] ++ -- += -= & | ^ << >> >>>` |

`[:]` 是数组类型后缀，例如 `int[:]`。

---

## 2. 类型与目标位宽

```text
int       目标机器字宽的有符号整数
float     64 位双精度（原生后端当前按整数路径截断）
string    NUL 结尾的不可变字节串
bool      布尔
void      无返回值
T[:]      动态数组，T 为元素类型
sb        字节缓冲，支持二进制数据
```

x64 PE32+ 与 ELF64 的 `int` 为 64 位；x86 PE32 的 `int` 为 32 位并截断低位。
网络和密码学库要求 64 位目标。数组是引用类型，结构体和整数按值语义由后端实现。

---

## 3. 模块、内建模块与可见性

一个文件就是一个模块，文件名去掉 `.pg` 即模块名。模块内的顶层 `fn` 需 `public` 才能被其它模块 `import` 后使用。点号表示目录层级，例如 `import arch.asm`。

内建 `os` API 包括：

```text
print / printInt / printChar / write / eprint
readFile / writeFile / exists / run / argc / arg / exit / now / time / rand
sb / socket / connect / send / recv / recvbuf / close
recvByte / getHostByName / connectIP / sendBytes / poll
socketU / sendto
```

`os.print` 在 C 运行时带换行；原生后端保留历史上的不换行行为。`os.write` 不换行。

---

## 4. 声明、语句与表达式

```text
let x = 1
var y = 1
var z: int = 0
var a: int[:] = []

if cond { ... } else { ... }
while cond { ... }
break
continue
return expr
```

表达式优先级从低到高：`||`、`&&`、比较、`+ -`、`* / %`、位运算与移位、一元运算、调用/字段/下标。
`>>` 是算术右移，`>>>` 是逻辑右移。数组下标为 `a[i]`。

字节缓冲方法：`b.push(x)`、`b.pushChar(x)`、`b.len()`、`b.at(i)`、`b.set(i, x)`、`b.str()`、`b.clear()`。
`b.at` 越界返回 0，`b.set` 越界忽略；字节值写入低 8 位。

---

## 5. 编译器项目结构与密码学库

```text
src/boot/pg0.c       C 引导编译器
src/core/pgc.pg      PureG 前端与 C 后端
src/core/emit.pg     Windows 原生后端
src/arch/             指令、PE、ELF 编码器
src/plat/win/         Windows 运行时
src/plat/linux/       Linux ELF 运行时
src/net/               bytes、SHA-256/384/512、HMAC-SHA256/TLS PRF、AES-128-GCM
runtime/pg_runtime.h  C 运行时
```

`src/net/bytes.pg` 提供字节数组、大小端读写、切片、拼接、比较和 hex 工具。
SHA-2 遵循 FIPS 180-4；HMAC 遵循 FIPS 198-1；TLS PRF 使用 RFC 5246 的 P_SHA256；
AES-128 遵循 FIPS 197；GCM 遵循 NIST SP 800-38D。上述密码学模块当前要求 x64/ELF64 或 PE32+ 目标。

---

## 6. 自举验收

Phase A 的 `pg2.c` 与 `pg3.c` 必须字节一致；原生 x86、x64、Linux 三端分别达到 fixpoint，且与对应 C 引导链输出一致。网络冒烟与密码学向量测试见 `tests/netprim.pg`、`tests/net_hash.pg`、`tests/net_aes.pg`。
