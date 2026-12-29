# 0024 — 代理级 TCP 原语、`net.tcp` 模块、多协议代理示例与 HTTPS 演示整理

## 背景与目标

补齐 PureG 编写多并发 TCP 服务端与代理软件所需的底层原语和高级模块，解决长期运行与真实网络环境下的关键短板，并整理完善 `examples/` 下的 HTTPS 与代理示例：

1. **三端代理级 TCP 原语（Windows x64/x86、Linux ELF64，裸机降级返回错误）**：
   - Linux `lrt_emit_send` 启用 `MSG_NOSIGNAL (0x4000)`，彻底防止对端断连触发 `SIGPIPE` 杀进程。
   - `os.listenIP(ip_be, port)`：支持绑定 `0.0.0.0`（`ip_be = 0`）或指定 IPv4（`SO_REUSEADDR`，backlog 升级至 512）；`os.listen(port)` 保留绑定 `127.0.0.1` 的向后兼容行为。
   - `os.shutdown(fd, how)`：TCP 半关闭（`0=RD, 1=WR, 2=RDWR`），支持全双工转发优雅冲刷剩余数据。
   - `os.setNoDelay(fd, on)`：开关 `TCP_NODELAY`，消除小包交互延迟。
   - `os.peerIP(fd)` / `os.peerPort(fd)`：`getpeername` 获取对端 IPv4 与端口，供访问日志与安全策略使用。
   - `os.connectTimeout(fd, ip_be, port, timeout_ms)`：非阻塞建连 + `poll` + `SO_ERROR` 检查，完成后自动恢复阻塞模式；并同步接入 `http.pg` / `tls.pg` / `tls12.pg`。
   - `os.sendRecvBuf(fd, n)`：零堆分配直接从当前线程 TCB `recvbuf` 完整发送 `n` 字节（内部处理部分写与 Linux `-EINTR` 重试），使大流量代理中继零内存增长。
2. **修复 Windows x64 `sb.clear()` 堆破坏 Bug**：
   - `src/core/emit.pg` 中 `sb.clear()` 误用 8 字节 `mov_mr` 写 `ARR_LEN_OFF`（offset 0），在 x64 下把相邻的 `cap`（offset 4）一并清零，导致下一次 `pushChar` 扩容分配 0 字节触发 `0xC0000374 STATUS_HEAP_CORRUPTION`。改为 `mov_mr32` 后三端完全一致。
3. **内置高级 `src/net/tcp.pg` 模块**：
   - 提供 `tcp.listen`（支持 `"0.0.0.0"`）、`tcp.port`、`tcp.accept` / `tcp.accept_sched`、`tcp.dial` / `tcp.dial_ip`、`tcp.peer_ip` / `tcp.peer_port` / `tcp.peer_addr`、`tcp.send_all` / `tcp.send_sb`、`tcp.shutdown_write` / `tcp.shutdown_read`、`tcp.pump` / `tcp.relay`（OS 线程零堆分配转发）与 `tcp.pump_sched` / `tcp.relay_sched`（`conc.sched` 协程零堆分配转发）。
4. **示例整理与新增**：
   - 新增 [examples/net_proxy.pg](file:///e:/Project/pureg/examples/net_proxy.pg)：同端口自动识别 **SOCKS5（IPv4 & 域名）/ HTTPS CONNECT / 明文 HTTP** 的多 worker 协程代理服务器（`--listen=0.0.0.0:1080 --workers=4`）。
   - 完善 [examples/net_https.pg](file:///e:/Project/pureg/examples/net_https.pg)：涵盖自动 TLS 1.3/1.2、严格证书校验、单次/全局跳过校验、`HEAD`/`POST`/`PUT`/`PATCH`/`DELETE` 与类 `curl` 命令行模式（`./net_https [-k] [METHOD] <URL> [BODY]`）。
   - 全面重写 [examples/NET.md](file:///e:/Project/pureg/examples/NET.md) 与更新 [examples/net_dns.pg](file:///e:/Project/pureg/examples/net_dns.pg) 说明。

## 验证

- 新增跨平台测试 [tests/tcp_proxy_t.pg](file:///e:/Project/pureg/tests/tcp_proxy_t.pg)（`0.0.0.0` 监听、`peer_addr`、`connectTimeout`、半关闭冲刷、`MSG_NOSIGNAL` 抗断连、64 KB `sendRecvBuf` 零分配中继、8 路并发代理隧道穿越 SOCKS5 / HTTP CONNECT / HTTP 转发），Windows x64 / x86 与 Linux ELF64 全部 `fails=0`。
- 实测编译运行 `examples/net_proxy.pg` 并通过真实 `curl` 验证 HTTP 代理、HTTPS CONNECT 隧道与 `--socks5-hostname`；实测 `examples/net_https.pg` 演示与命令行模式。
- 已将 `tcp_proxy_t` 与无 `import` `tcp.listen` 验证接入 `tools/win/build.ps1`、`tools/linux/build.sh`、`release/ci-windows.ps1`、`release/ci-linux.sh`，三端从 `v0.2.0` 自举到 fixpoint 全部通过。
