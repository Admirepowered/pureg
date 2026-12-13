# 0014 — 纯 PureG 的 DNS / X25519 / TLS 1.3 / HTTPS

**状态**：DNS、X25519、TLS 1.3（AES-128-GCM-SHA256）、HTTPS GET 全部可用。
百度不支持 TLS 1.3，需另做 TLS 1.2 才能访问。

## 背景

0013 完成了 SHA-256/512、HMAC、AES、GCM 和网络原语。本轮在其上补齐
访问 HTTPS 所需的全部剩余组件，全部纯 PureG 实现，不调用任何外部库。

## 新增模块

| 文件 | 行数 | 内容 |
|---|---|---|
| `src/net/dns.pg` | 218 | DNS A 记录解析（UDP 自查询 + 系统解析回退） |
| `src/net/x25519.pg` | 434 | Curve25519 ECDH |
| `src/net/hkdf.pg` | 106 | HKDF-SHA256 + TLS 1.3 的 Expand-Label / Derive-Secret |
| `src/net/tls.pg` | ~600 | TLS 1.3 记录层、密钥调度、握手、应用数据 |
| `tools/win/dev.ps1` | 151 | 用已有二进制自举到 fixpoint 的开发脚本 |

## DNS

两个来源，按顺序尝试：

1. `os.getHostByName` —— Windows 走 `ws2_32!gethostbyname`
2. 自己发 UDP 查询 —— Linux 没有 libc，走这条路；用 `socketU` + `sendto`
   向 1.1.1.1 / 8.8.8.8 发查询并解析应答

字节序与 `bytes.parse_ip` / `ip_str` 一致（低字节在前）。实测两者对
`www.baidu.com` 都返回 `84618607`，且 `connectIP(fd, ip, 443)` 能建连。

## X25519

10 个 26 位 limb（共 260 位）表示，Montgomery ladder，平方-乘模逆。

关键实现点：

- **折回系数是 608 不是 19**。260 位表示的 limb 权重到 `2^260`，
  而 `2^260 = 2^255 * 2^5 ≡ 19 * 32 = 608 (mod p)`。
- `reduce20` 必须先对 20 个 limb 做进位传播再折回。`acc[i]` 累加最多
  10 个 26x26 乘积，量级 `2^55`，直接乘 608 会溢出 64 位。
- p 的 limb9 只有 21 位（`0x1FFFFF`），`freeze` 要把 limb9 超出 21 位
  的部分按 `2^255 ≡ 19` 折回。
- `f_sub` 借位时原值代表 `a-b+2^260`，应减去 608（不是加 p）。
- 指数 `p-2` 按小端字节存，与 `bitpos >> 3` 的索引一致。
- 标量要 clamp（`k[0] &= 248`，`k[31] = (k[31] & 127) | 64`），
  u 坐标要清最高位。

验证：RFC 7748 §5.2 两个向量、§6.1 的 Alice/Bob 公钥与双向共享密钥，
共 6 项全通过。

## TLS 1.3

只支持 `TLS_AES_128_GCM_SHA256`（0x1301），因为 AES-GCM 在 0013 已就绪。

记录层：
- `TLSCiphertext = type(1)=23 | 0x0303 | length(2) | 密文`
- 内层明文 = `content | content_type`
- `nonce = iv XOR seq`（seq 放末 8 字节，大端）
- AAD = 记录头 5 字节

密钥调度按 RFC 8446 §7.1，用 `hkdf.pg` 的 Expand-Label / Derive-Secret。

### 踩过的坑

1. **ClientHello / ServerHello 必须走明文记录**。最初用加密记录发
   ClientHello，此时密钥还没派生，直接崩。
2. **必须跳过 ChangeCipherSpec**。TLS 1.3 服务端在 ServerHello 后发
   一个明文 `type=20` 记录（中间盒兼容），拿它去解密会失败。
3. **一个记录可能装多条握手消息**。最初每条记录只取第一条就丢弃剩余，
   导致后续等不到数据、服务端超时断开。改成握手消息队列逐条消费。
4. **应用密钥的 transcript 只到「服务端 Finished」**。RFC 8446 §7.1 规定
   `c/s ap traffic` 的 context 仅到 server Finished；若在追加客户端
   Finished 之后再派生，密钥全错、解密失败。
5. **空数组字面量赋给全局变量会生成 NULL**（`X = []`），后续 `push`
   直接段错误。要用 `bytes.new_bytes(0)`。

## 验证

- `tests/hkdf_t.pg`：对照 RFC 5869 Test Case 1，PRK 与 OKM 全对
- HKDF-Expand-Label 对照 RFC 8448 的 `derived` / `key` / `iv` 三组值，全对
- `tests/x25519_t.pg`：RFC 7748 全部向量，fails=0
- `tests/https_t.pg`：对 `www.cloudflare.com` 完成完整握手并取回
  `HTTP/1.1 200 OK` 及完整响应头
- 三端 fixpoint：x86 `353792`、x64 `622592`，均 `gen1 == gen2`

## 已知限制

- **不做证书链校验、不做 CertificateVerify 验签**。链路是加密的，
  但不具备抗中间人能力。
- 只支持 `TLS_AES_128_GCM_SHA256` 一个套件。
- **`www.baidu.com` 不支持 TLS 1.3**。用 Python 的 ssl 强制 TLS 1.3
  连接同样得到 `TLSV1_ALERT_PROTOCOL_VERSION`（desc=70），与本客户端的
  结果一致；Python 默认协商结果是 TLSv1.2 + ECDHE-RSA-AES128-GCM-SHA256。
  要访问百度需要另做 TLS 1.2。

## 后续

- TLS 1.2（ECDHE_RSA_AES128_GCM_SHA256）以支持百度等仅 1.2 的站点
- X.509 证书链与主机名校验
- TLS 1.3 的 session ticket / 0-RTT
