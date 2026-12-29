# 0023 — 统一 HTTP/HTTPS 客户端（`url.*` / `http.*`）、自动 TLS 协商与跳过证书验证

## 背景与目标

此前发起 HTTP / HTTPS 请求需要手动选择 `net.tls`（TLS 1.3）或 `net.tls12`（TLS 1.2）、自行拼接原始 HTTP 报文与随机缓冲，且仅内置了 `http_get`。本轮新增统一的内置 `http` / `url` 客户端模块，零外部依赖，内置于编译器，用户无需 `-I src` 或显式 `import` 即可直接使用 `url.get(...)` 等简洁写法。

## 关键实现

### 1. 统一 HTTP/1.1 & HTTPS 客户端（`src/net/http.pg`）与门面（`src/net/url.pg`）

- **自动协议与 TLS 版本协商**：
  - 按 URL scheme（`http://` / `https://`）自动选择明文 TCP 或 TLS；自动处理默认端口（80 / 443）与自定义端口。
  - `https://` 优先尝试 TLS 1.3（`net.tls`）；若服务端仅支持 TLS 1.2 或套件/协议不兼容（且非 DNS/TCP 连接错误或证书链校验失败），自动关闭并回退到 TLS 1.2（`net.tls12`），在 `resp.tls_version` 中返回协商结果（`"TLS 1.3"` / `"TLS 1.2"` / `""`）。
- **默认严格证书校验 + 可选跳过验证**：
  - 默认走系统根证书库校验服务端证书链与主机名。
  - 支持全局开关 `url.set_insecure(true)` / `http.set_insecure(true)`，也支持单次请求 `req.insecure = true`（请求结束后自动恢复全局 TLS 配置，不污染其它请求）。
- **完整 HTTP 方法与请求构造**：
  - 便捷方法：`url.get`、`url.post`、`url.post_json`、`url.post_form`、`url.put`、`url.put_json`、`url.patch`、`url.patch_json`、`url.delete`（别名 `url.del`）、`url.head`、`url.options`、`url.request(method, target, body)`（以及同名 `http.*`）。
  - 请求构造器：`url.new_request(method, target)`、`url.add_header`、`url.set_header`、`url.send(req)`，可定制 `body`、`content_type`、`insecure`、`timeout_ms`、`max_redirects`、`max_body`。
  - 自动按正文首字符推断默认 `Content-Type`（`{`/`[` → `application/json`，其余 → `text/plain; charset=utf-8`），支持大小写无关的响应头查询 `url.header(resp, name)` 与 `url.is_ok(resp)`。
- **HTTP/1.1 协议细节**：
  - 正确处理 `HEAD` / `204` / `304` 零正文、`100 Continue` 续传、`Content-Length`、`Transfer-Encoding: chunked`（含 chunk 扩展与 trailer）以及 EOF 帧界。
  - 支持 `301`/`302`/`303`/`307`/`308` 自动重定向与相对 `Location` 解析（`307`/`308` 保留原方法与请求体，`301`/`302` 将 `POST` 转为 `GET`，跨源跳转自动移除 `Authorization`/`Cookie`）。
  - 新增 `url.parse`、`url.resolve`、`url.encode`、`url.decode` 辅助接口。

### 2. 底层网络与后端补齐

- **`src/net/dns.pg`**：`dns.resolve` 优先识别字面 IPv4 与 `localhost`，解决 Linux 无 libc `gethostbyname` 时解析 `localhost` 失败的问题。
- **`src/net/tls.pg` / `src/net/tls12.pg`**：
  - `write_app` 按 16,000 字节自动分片，支持超过 16 KB 的 `POST` / `PUT` 大请求体。
  - `fill_raw` 支持通过 `set_timeout(ms)` 经 `os.poll` 控制读超时。
  - 当目标主机为字面 IPv4（如 `127.0.0.1`）时按 RFC 6066 省略 SNI 扩展。
  - `tls.pg` 暴露 `get_insecure()`、`cert_failed()`、`net_failed()`，使上层精确区分“证书/网络错误”与“TLS 1.3 版本不兼容需回退 TLS 1.2”。
- **跨端一致性修复**：
  - `src/plat/linux/emit_linux.pg` 补齐 `string.indexOf`、`string.contains`、`string.startsWith` 原生代码生成；并将 `ELF_DATA_RVA = 0x200000` 抬升条件扩展到函数数 `> 160`，防止引入完整 HTTPS/TLS/X.509 栈的用户程序在 Linux 下逼近 1 MB `.text` 上限。
  - `src/core/emit.pg` 补齐 Windows 端 `bool.str()` 代码生成，与 Linux 端保持一致。

## 验证

- 新增跨平台测试 [tests/http_t.pg](file:///e:/Project/pureg/tests/http_t.pg)（URL 解析、相对跳转、编解码、chunked、本地回环服务器实测 `GET`/`POST`/`POST_JSON`/`POST_FORM`/`PUT`/`PATCH`/`DELETE`/`HEAD`/`OPTIONS`/自定义头/`chunked`/`204`/`100 Continue`/`302`&`307` 重定向/20 KB 大请求体），并接入 `tools/win/build.ps1`、`tools/linux/build.sh`、`release/ci-windows.ps1`、`release/ci-linux.sh` 与无 `import` 内置源码测试。
- 实测三端（Windows x64 / x86、Linux ELF64）对抗本地自签 TLS 1.3 服务端与仅 TLS 1.2 服务端：默认严格模式拒绝自签证书、单次 `req.insecure = true` 与全局 `url.set_insecure(true)` 自动协商 TLS 1.3 / 回退 TLS 1.2 并通过全方法与 20 KB 分片验证（`https_self: fails=0`）。
- 实测外网 HTTPS：`url.get("https://www.baidu.com/")` 自动回退 TLS 1.2 并通过系统根证书链校验返回 200；`https://www.cloudflare.com/` 自动协商 TLS 1.3。
- 重新生成 `src/core/embed.pg`（Python 与 PowerShell 生成器逐字节一致），更新 [examples/net_http.pg](file:///e:/Project/pureg/examples/net_http.pg) 与 [examples/net_https.pg](file:///e:/Project/pureg/examples/net_https.pg)，三端从 `v0.2.0` 自举到 fixpoint 全部通过。
