# Mihomo Manager

## 项目介绍

面向 Linux 服务器的 Mihomo 节点管理工具，提供核心安装与更新、节点配置和分享、订阅管理、服务管理及快照恢复；另提供独立的 MTProxy 命令。

支持 VLESS + Vision + Reality、VLESS + WebSocket + TLS、AnyTLS、TUIC v5、Hysteria2、Snell v5/v6、SOCKS5、Argo 隧道和 Otter 侧车。

[在线命令生成器](https://mm.1733.dpdns.org/) · [版本下载](https://github.com/famintt/Mihomo-Manager/releases)

## 用法介绍

### 安装

以 root 用户执行，系统需有 Bash 4.0 或更新版本。

```bash
bash <(curl -fsSL https://github.com/famintt/Mihomo-Manager/releases/latest/download/install.sh)
mm
```

也可使用 wget：

```bash
bash <(wget -qO- https://github.com/famintt/Mihomo-Manager/releases/latest/download/install.sh)
```

`mm` 打开交互菜单。也可在在线生成器中选择协议和参数，再复制命令到服务器执行。

### 配置节点

安装时创建节点：

```bash
vlrt=2083 hypt=11443 name='HK' bash <(curl -fsSL https://github.com/famintt/Mihomo-Manager/releases/latest/download/install.sh) ins
```

已安装时，`ins` 保留并追加节点，`rep` 按本次参数替换现有节点：

```bash
tupt=10443 name='HK' mm ins
```

填写对应的端口变量即可启用协议，端口范围为 1–65535，需避开已占用端口。TUIC、Hysteria2 和启用 QUIC 的 Otter 需开放 UDP；NAT 主机还需配置端口映射。

| 参数 | 协议/用途 |
|---|---|
| `vlrt` | VLESS + Vision + Reality |
| `wspt` | VLESS + WebSocket + TLS |
| `anypt` | AnyTLS |
| `tupt` | TUIC v5 |
| `hypt` | Hysteria2 |
| `snpt`、`sn_version` | Snell，默认 v5；可设为 `5` 或 `6` |
| `socks5pt` | SOCKS5 |
| `otpt` | Otter 独立侧车 |
| `argo=vlpt`、`argo_pt` | 启用 VLESS + Argo；本地端口默认 8001 |

常用设置：`name` 指定节点名前缀；`uuid`、`passwd` 指定凭据；`vl_sni`、`any_sni`、`tu_sni`、`hy_sni`、`ot_sni` 设置对应 SNI；`server_ip`、`direct_host` 指定分享链接地址。Reality 固定密钥使用 `reality_private` 与 `reality_public`，需同时提供。

`mm list` 查看节点和分享链接。Snell、Otter 需使用支持对应协议的客户端。

### WebSocket CDN

WebSocket 节点默认直连。设置 `ws_mode=cdn` 启用 CDN：`cdn_host`、`cdn_port` 指定客户端连接地址，`ws_cdn_sni` 指定回源域名和 SNI/Host；`wspt` 是服务器监听端口。`cert=self` 使用自签证书，`cert=custom` 可配合有效源站证书。

### Argo

```bash
argo=vlpt argo_pt=18080 name='HK' mm ins
```

设置 `agn` 和 `agk` 可使用固定隧道；两者都留空时使用临时隧道。最终连接信息见 `mm list`。

### Otter

```bash
otpt=24444 ot_sni=www.apple.com ot_quic=1 name='HK' mm ins
mm list
```

使用专用客户端导入生成的 `otter://` 链接。`ot_quic=0` 仅启用 TCP；需要指定对外地址时设置 `ot_advertise`。

Otter 固定使用 v0.2.7，并校验二进制摘要。节点显示名称会写入邀请文件和链接；旧邀请未含名称时使用 SNI。`ot_quic_window=default|high` 可选择 QUIC 窗口，默认按有效内存自动选择：低于 512 MiB 为 8/32/16 MiB，达到 512 MiB 为 16/64/32 MiB，依次对应流接收、连接接收和发送窗口。

### 订阅

订阅模式为 `temp`、`worker` 和 `substore`。临时订阅可在创建节点时设置 `sub=1 sub_mode=temp`。固定 Worker 订阅需先配置 Worker，再提供 HTTPS 根地址、机器名，以及彼此不同的读取和上报凭据：

```bash
vlrt=2083 name='HK' sub=1 sub_mode=worker \
  sub_domain='https://sbsub.example.com' sub_machine='hk1' \
  sub_read_token='<读取凭据>' sub_report_token='<上报凭据>' mm ins
```

读取和上报凭据均需至少 22 位 URL-safe 随机值。Sub-Store 模式可用 `sub_api=official` 或 `sub_api=cloudflare`。

```bash
mm sub url       # 查看或生成订阅地址
mm sub status    # 查看订阅状态
mm sub start     # 启动入口或提交订阅
mm sub stop      # 停止本地订阅入口
mm sub           # 输出 Base64 订阅
```

### 日常管理

```bash
mm list                 # 查看节点与分享链接
mm add --protocol reality --port 24483 --name HK
mm status               # 查看运行状态
mm doctor               # 只读诊断
mm logs                 # 查看核心日志；加 -f 持续查看
mm core                 # 安装或更新核心组件
mm update [vX.Y.Z]      # 更新管理器
mm restore              # 从本地快照恢复
mm delall               # 删除全部节点
mm un                   # 卸载节点管理器
```

服务重启、全局设置和完整安装/更新可从 `mm` 菜单执行。建议每月至少检查一次项目更新。

### MTProxy

MTProxy 使用独立的 `mtp` 命令，与节点管理器分别安装和卸载：

```bash
mtpt=20086 bash <(curl -fsSL https://github.com/famintt/Mihomo-Manager/releases/latest/download/install.sh)
mtp info
mtp restart
mtp un
```

可选设置：`mtp_domain` 指定伪装域名，`mtp_secret` 指定 32 位十六进制密钥，`mtp_ip_mode=v4|v6|dual` 指定监听模式。已安装时用 `mtpt=20086 mtp` 安装或更新。
