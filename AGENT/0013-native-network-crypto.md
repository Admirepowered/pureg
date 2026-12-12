# 0013 — Native targets, network runtime, and crypto base

**状态**：已完成基础网络/密码学层；P-256/RSA/X.509/TLS/HTTPS 仍待后续轮次。

## 背景

本轮从 64 位字面量支持继续推进到可用于 TLS 的网络和密码学基础：Windows
PE32/PE32+ 与 Linux ELF64 后端都补齐了网络原语；`src/net/` 提供字节工具、
SHA-256/384/512、HMAC-SHA256/TLS PRF、AES-128 和 GCM。

## 主要改动

- 字面量保留原始文本，支持 64 位值和 `>>>`；x64 移位、字段/数组读写和 C
  运行时 `long long` 对齐；C 引导链与三端自托管 fixpoint 保持字节一致。
- PE 动态布局：`.data` 扩大时自动移动 `.idata/.text`，代码生成统一使用最终 RVA。
- Linux SysV 后端支持第 7 个及之后的栈参数；固定函数帧扩大到 64KB，以覆盖网络/密码学
  大表达式；入口全局初始化同步当前模块名。
- `sb` 修复：扩容后保留字节值，Windows `push(string)` 参数顺序/x86 栈槽修正；新增
  `sb.at` / `sb.set` 和二进制安全缓冲测试。
- 网络运行时：DNS、动态 TCP connect、sendBytes、poll、recvByte、rand、time；
  Windows 使用 ws2_32/bcrypt/kernel32，Linux 使用直接 syscall，并保留 UDP 原语供自带 DNS。
- 新增 `src/net/bytes.pg`、`sha256.pg`、`sha512.pg`、`hmac.pg`、`aes.pg`、`gcm.pg`。
  这些模块按设计只支持 64 位目标；x86 回归 runner 明确跳过 crypto 测试。

## 暴露的设计约束

- 原生后端的 `&&`/`||` 不短路，涉及指针/下标的条件必须拆成嵌套 `if`。
- `os.print` 在原生后端仍是不换行的历史行为；本轮只补上此前静默的 `os.write`。
- `os.write`/字符串拼接/全局初始化/多于六个 SysV 参数都曾有未覆盖路径；后续新增原语
  必须配最小端到端测试，而不能只测 C 后端。
- 网络/密码学库要求 x64 整数；x86 只保留语言/编译器回归，不承诺 TLS。

## 验证

`bash build/w/all.sh` 已通过：

- x64 fixpoint `2c184e49690f`，x86 fixpoint `3a544b488282`，Linux fixpoint `f80336840135`；
- Phase A `pg2.c == pg3.c`，C-chain 与三端自托管输出均 `SAME`；
- `i64`、`lpi`、`feat`、`sb` 三端通过；
- SHA 与 AES/GCM/HMAC 测试在 Windows x64/Linux 通过，x86 按 x64-only 约束跳过；
- 网络冒烟测试已在 Windows x64 验证 DNS、TCP、poll、send/recv、rand/time 和 sb 字节读写。

## 后续

下一轮继续 P-256/RSA 验签，然后加入 DER/X.509、证书链/主机名校验、TLS 1.2
ECDHE_RSA_AES128_GCM_SHA256、Linux 自带 DNS 和 HTTPS HTTP 层。

## AGENT.md 更新点

同步更新目标矩阵、目录树、动态 PE 布局、x86/x64/Linux ABI、网络/crypto 限制，
并把旧的 Phase-B-only 技术债标为历史记录。
