# 网络调用怎么用

三个示例，覆盖从域名到 HTTPS 的完整链路：

| 示例 | 内容 | 编译 |
|---|---|---|
| `net_dns.pg` | 域名解析 | `pg -o net_dns.exe examples/net_dns.pg` |
| `net_http.pg` | 明文 HTTP（TCP） | 同上，换文件名 |
| `net_https.pg` | HTTPS（TLS 1.3 + TLS 1.2） | 同上（支持 `--target=x86` / `--target=x64` / `--target=linux`） |

编译器已内置 `src/` 全部源码，编译时无需再传 `-I src`，源码中也可以省略对内置模块（如 `tls`/`tls12`/`dns`/`bytes`）的 `import`。Linux 目标加 `--target=linux`，产物是 ELF。

---

## 一、底层原语（`os` 内建）

### TCP

```
var fd = os.socket()                  // 新建 TCP 套接字，失败返回负数
os.connect(fd, "1.2.3.4", 80)         // 只能传 IP 字面量
os.connectIP(fd, ip, 80)              // ip 可以是运行期的值（DNS 结果），返回 0 表示成功
os.send(fd, "GET / HTTP/1.0\r\n\r\n") // 发送字符串
os.sendBytes(fd, sb, n)               // 发送 sb 的前 n 个字节，返回实际发送字节数
os.poll(fd, 5000)                     // 等可读：>0 就绪 / 0 超时 / <0 出错
os.recv(fd)                           // 收一次，返回字节数（≤0 表示关闭或出错）
os.recvByte(i)                        // 读上一次 recv 缓冲的第 i 字节（0..255）
os.recvbuf()                          // 上一次 recv 缓冲的首地址，可当字符串用
os.close(fd)
```

**注意**：`os.recv` 每次读进一个固定缓冲，下一次 recv 会覆盖它。
要么马上用 `recvByte` 读走，要么自己攒到 `os.sb()` 里。

### UDP / DNS

```
var fd = os.socketU()                             // UDP 套接字
os.sendto(fd, sb, n, ip, 53)                      // 发到 ip:53
```

### 其它

```
os.time()    // Unix 秒
os.rand()    // 随机数（非密码学安全）
os.sb()      // 字节缓冲：push(str) / pushChar(c) / pushInt(n) / set(i,v) / at(i) / len() / str()
```

---

## 二、域名解析

```
import net.dns
import net.bytes

var ip = dns.resolve("www.baidu.com")     // 失败返回 0
os.print(bytes.ip_str(ip))                // "111.45.11.5"
```

`dns.resolve` 内部两条路：

1. `os.getHostByName(host)` —— Windows 走系统解析
2. 自己发 UDP DNS 查询（1.1.1.1 / 8.8.8.8）—— Linux 没有 libc，走这条

IP 是「低字节在前」的 32 位整数，`bytes.parse_ip` / `bytes.ip_str` 互转。

---

## 三、明文 HTTP

```
import net.dns
import net.bytes

var ip = dns.resolve(host)
var fd = os.socket()
os.connectIP(fd, ip, 80)

var req = os.sb()
req.push("GET / HTTP/1.0\r\n")
req.push("Host: " + host + "\r\n")
req.push("Connection: close\r\n\r\n")
os.sendBytes(fd, req, req.len())

os.poll(fd, 5000)
var body = os.sb()
while true {
    var n = os.recv(fd)
    if n <= 0 { break }
    var i = 0
    while i < n {
        body.pushChar(os.recvByte(i))
        i = i + 1
    }
}
os.close(fd)
os.print(body.str())
```

用 `HTTP/1.0` 是因为服务端会回完就关，省得处理 `Transfer-Encoding: chunked`。

---

## 四、HTTPS

两个模块，接口一样：

| 模块 | 版本 | 套件 |
|---|---|---|
| `net.tls` | TLS 1.3 | TLS_AES_128_GCM_SHA256 |
| `net.tls12` | TLS 1.2 | ECDHE_RSA_AES128_GCM_SHA256 |

```
import net.tls
import net.tls12
import net.bytes

// 32 字节「随机」缓冲（真实场景应换成密码学随机源）
var rnd = bytes.new_bytes(32)
var t = os.time()
var i = 0
while i < 32 {
    rnd[i] = (t + i * 31 + os.rand()) & 0xFF
    i = i + 1
}

// TLS 1.3
if tls.connect("www.cloudflare.com", 443, rnd) {
    var resp = tls.http_get("www.cloudflare.com", "/", 2000)
    os.print(resp)
} else {
    os.print(tls.last_error())
}
tls.close()

// TLS 1.2
if tls12.connect("www.baidu.com", 443, rnd) {
    os.print(tls12.http_get("www.baidu.com", "/", 2000))
}
tls12.close()
```

### 该选哪个版本

不同站点支持不同版本：

- 支持 1.3 的站点用 `net.tls`（握手更快、实现更简单）
- 只开 1.2 的站点（例如 `www.baidu.com`）必须用 `net.tls12`

判断方法：用 `net.tls` 连，如果返回的 `last_error()` 是
`服务端 alert: 70`（protocol_version），就说明对方不支持 1.3。

### 接口说明

```
connect(host, port, random32) -> bool     握手
http_get(host, path, maxlen) -> string    在已建立连接上发 GET，返回响应体
last_error() -> string                    失败原因
close()
```

`http_get` 是便捷封装；如果要发别的请求，用底层：

```
tls.write_app(bytes.from_str("POST /x HTTP/1.1\r\n...\r\n\r\nbody"))
var data = tls.read_app()      // 一次一条记录，空数组表示结束
```

---

## 五、限制

- **不做证书链校验，也不验签名**。链路是加密的，但不抗中间人。
- TLS 1.2 只覆盖 ECDHE_RSA + AES128-GCM（不支持 RSA 密钥交换、CBC 套件）。
- TLS 1.3 只支持 AES-128-GCM 一个套件。
- `os.connect` 只接受 IP 字面量；域名要先 `dns.resolve`。
- 密码学与 TLS 模块已同时支持 Windows x86（PE32）、Windows x64（PE32+）与 Linux（ELF64）。
