# PureG 网络与代理示例指南

编译器已内置 `src/` 全部标准库源码（含 `url`、`http`、`tcp`、`dns`、`tls`、`tls12`、`x509`、`bytes` 与并发调度器 `sched`/`co`/`sync`/`chan`），编译以下示例**无需传 `-I src`，源码中也无需显式 `import`**，支持 Windows x64 / x86 与 Linux ELF64 三端：

| 示例 | 内容 | 编译命令 |
|---|---|---|
| `net_https.pg` | 统一 HTTPS/HTTP 演示（自动 TLS 1.3/1.2、GET/POST/PUT/DELETE/HEAD、跳过证书校验、类 `curl` 命令行模式） | `pg -o net_https.exe examples/net_https.pg` |
| `net_http.pg` | 明文 HTTP 与重定向控制示例 | `pg -o net_http.exe examples/net_http.pg` |
| `net_proxy.pg` | 多线程/协程并发代理服务器（同端口支持 **HTTP / HTTPS CONNECT / SOCKS5**，支持 `0.0.0.0`） | `pg -o net_proxy.exe examples/net_proxy.pg` |
| `net_dns.pg` | 域名解析（Windows 系统解析 + Linux 纯 UDP DNS） | `pg -o net_dns.exe examples/net_dns.pg` |

> Linux 目标加 `--target=linux`（产物为 `.elf`），32 位 Windows 目标加 `--target=x86`。

---

## 一、HTTPS / HTTP 请求（`url.*` / `http.*`）

无需指定 TLS 1.3 或 TLS 1.2：`url.*` 按 URL 自动处理 `http://` 与 `https://`，HTTPS 优先协商 **TLS 1.3**，遇到仅支持 TLS 1.2 的站点（如 `www.baidu.com`）自动回退 **TLS 1.2**。默认开启系统根证书链校验（Windows `crypt32.dll` / Linux 系统 CA PEM 束）。

### 1. 常用一行调用

```pureg
var r1 = url.get("https://www.baidu.com/")
var r2 = url.post("https://example.com/api", "{\"lang\":\"pureg\"}")   // 自动识别 JSON Content-Type
var r3 = url.post_form("https://example.com/login", "u=alice&p=123")
var r4 = url.put("https://example.com/api/1", "updated")
var r5 = url.patch("https://example.com/api/1", "{\"v\":2}")
var r6 = url.delete("https://example.com/api/1")
var r7 = url.head("https://www.baidu.com/")
```

响应结构体 `Response` 字段：

- `r.ok`（`bool`）、`r.status`（`int`）、`r.status_text`、`r.proto`
- `r.tls_version`（`"TLS 1.3"` / `"TLS 1.2"` / `""`）
- `r.final_url`、`r.body`（已自动解码 `Transfer-Encoding: chunked`）、`r.raw`、`r.error`
- 响应头大小写无关读取：`url.header(r, "Content-Type")`、`url.is_ok(r)`

### 2. 自定义请求头、超时、重定向与跳过证书验证

```pureg
// 方式 1：单次请求跳过证书校验（不影响全局默认严格模式）
var req = url.new_request("POST", "https://127.0.0.1:8443/api/items")
req.insecure = true
req.body = "{\"name\":\"pureg\"}"
req.content_type = "application/json"
req.timeout_ms = 5000
req.max_redirects = 0
url.add_header(req, "Authorization", "Bearer token")
var resp = url.send(req)

// 方式 2：全局跳过证书校验
url.set_insecure(true)
var r = url.get("https://self-signed.local:8443/ping")
```

### 3. 直接用 `net_https` 命令行测试任意站点

```powershell
# 运行内置演示（自动 TLS 1.2 百度 + 自动 TLS 1.3 Cloudflare + HEAD）
build\pg.exe -o net_https.exe examples/net_https.pg
.\net_https.exe

# 类 curl 模式：-k 跳过证书验证，支持 GET / POST / PUT / PATCH / DELETE / HEAD
.\net_https.exe https://www.baidu.com/
.\net_https.exe -k POST https://127.0.0.1:8443/items "{\"k\":1}"
.\net_https.exe -k PUT https://127.0.0.1:8443/items/1 "new-value"
```

---

## 二、TCP 监听与代理服务器（`tcp.*` + `net_proxy.pg`）

内置 `tcp` 模块封装了服务端/代理所需的全部能力（支持绑定 `0.0.0.0`、超时建连、`TCP_NODELAY`、对端地址查询、半关闭 `shutdown`、零堆分配全双工转发 `relay` / `relay_sched`）：

```pureg
var lfd = tcp.listen("0.0.0.0", 1080)      // 绑定任意网卡；port=0 自动分配临时端口
var port = tcp.port(lfd)
var cfd = tcp.accept_sched(lfd, 1000)      // 协程挂起等待新连接（自动开 TCP_NODELAY）
var peer = tcp.peer_addr(cfd)              // "192.168.1.10:54321"
var ufd = tcp.dial("example.com", 443, 5000)
tcp.relay_sched(cfd, ufd, 60000)           // 零堆分配全双工转发 + 半关闭冲刷 + 自动关闭
```

### 运行内置多协议代理示例

```powershell
# 编译
build\pg.exe --target=x64   -o net_proxy.exe examples/net_proxy.pg
build\pg.exe --target=linux -o net_proxy.elf examples/net_proxy.pg

# 启动（默认 127.0.0.1:1080；传 0.0.0.0 可供局域网/公网接入）
.\net_proxy.exe --listen=0.0.0.0:1080 --workers=4
```

用 `curl` 验证同端口的三种代理协议：

```bash
# HTTP 代理
curl -x http://127.0.0.1:1080 http://www.baidu.com/

# HTTPS CONNECT 透明隧道
curl -x http://127.0.0.1:1080 https://www.baidu.com/

# SOCKS5（含服务端域名解析）
curl --socks5-hostname 127.0.0.1:1080 https://www.baidu.com/
```

---

## 三、底层 `os.*` 网络原语参考

```text
// 建连与监听
os.socket() / os.socketU()                    // TCP / UDP 套接字
os.listen(port)                               // 绑定 127.0.0.1:port（SO_REUSEADDR）
os.listenIP(ip_be, port)                      // 绑定指定 IPv4（0 = 0.0.0.0，backlog 512）
os.localPort(fd)                              // 查询实际监听端口
os.accept(lfd)                                // 阻塞接受连接
os.connect(fd, "1.2.3.4", port)               // 字面 IP 连接
os.connectIP(fd, ip_be, port)                 // 运行期 IP 连接
os.connectTimeout(fd, ip_be, port, ms)        // 非阻塞带超时连接（完成后恢复阻塞）

// 收发与连接控制
os.poll(fd, ms) / os.pollFd(fd, ev, ms)       // 可读/可写/错误事件轮询
os.recv(fd) / os.recvByte(i) / os.recvbuf()   // 读入每线程独立 32KB TCB 缓冲
os.send(fd, str) / os.sendBytes(fd, sb, n)    // 发送数据（Linux 默认带 MSG_NOSIGNAL 防 SIGPIPE）
os.sendRecvBuf(fd, n)                         // 零堆分配：直接把本线程 recvbuf 前 n 字节发完
os.shutdown(fd, how)                          // 半关闭（0=RD, 1=WR, 2=RDWR）
os.setNoDelay(fd, on)                         // TCP_NODELAY（0/1）
os.peerIP(fd) / os.peerPort(fd)               // 获取对端 IPv4 / 端口
os.close(fd)                                  // 关闭套接字
```
