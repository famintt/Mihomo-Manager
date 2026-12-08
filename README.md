# Mihomo Manager (mm)

面向 Linux 服务器的 mihomo 管理工具，用于安装/更新核心、配置 VLESS Reality、WS-TLS、AnyTLS、TUIC、Hysteria2、Argo 和 SOCKS5 节点，并管理分享链接、服务和订阅。另提供独立的 MTProxy 管理脚本。

## 用法

### 安装

```bash
bash <(curl -fsSL https://github.com/famintt/Mihomo-Manager/releases/latest/download/install.sh)
mm
```

无 curl 时可使用 wget：

```bash
bash <(wget -qO- https://github.com/famintt/Mihomo-Manager/releases/latest/download/install.sh)
```

### 添加节点

安装时以端口变量启用协议；后续 ins 追加，rep 清空并重建：

```bash
vlrt=2083 hypt=2082 name='HK' bash <(curl -fsSL https://github.com/famintt/Mihomo-Manager/releases/latest/download/install.sh)
vlrt=2083 hypt=2082 name='HK' mm ins
vlrt=2083 hypt=2082 name='HK' mm rep
```

端口变量：vlrt（VLESS Reality）、wspt（WS-TLS）、tupt（TUIC）、anypt（AnyTLS）、hypt（Hysteria2）、snpt（Snell）、socks5pt（SOCKS5）。Argo 使用 argo=vlpt 和可选 argo_pt；name 设置节点名前缀。

### 常用命令

```bash
mm                 # 交互菜单
mm list            # 查看节点和分享链接
mm status          # 查看服务状态
mm sub             # 输出订阅
mm delall          # 删除全部节点
mm restore         # 恢复最近一次备份
mm update [vX.Y.Z] # 更新管理器
mm un              # 卸载
```

MTProxy 使用独立的 mtp 命令管理。
