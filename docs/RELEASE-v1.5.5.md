# Mihomo Manager v1.5.5

本次更新保留 Mihomo `v1.19.34`，改进节点安装、健康检查、配置渲染和 Hysteria2 上传性能。

## 主要变化

- 修复只设置 `snpt` 时安装程序没有进入节点安装流程的问题。Reality 短 ID 保留 2 至 16 个十六进制字符，长度必须为偶数。
- 自动选择 SNI 时使用 HEAD，按需探测。在停止旧服务之前完成，同一批节点共享一次探测结果，失败时分别回退。单独安装 Snell、Argo 或 SOCKS5 不再触发 Reality 探测。
- 默认 IPv4 Google DoH 改用支持 DNS 二进制报文的 `/dns-query`。保留显式指定的 DNS 地址。
- 看门狗每次 TCP 检查只读取一次节点清单，每批最多同时检查 16 个端口并回收子进程。保留串行选项和纯 UDP 处理。配置生成对常见 ASCII 字段直接加引号，保留特殊字符的完整转义。
- 有效内存为 200 MiB 至不足 256 MiB 时，HY2 单流接收窗口上限由 4 MiB 调到 8 MiB。初始值仍为 1 MiB，每连接上限仍为 16 MiB。更小主机、其他内存档、用户带宽设置均保持原状。

## 本地验证

在 Debian 13、Ubuntu 24.04 和 Alpine 3.25 的隔离容器中执行回归。真实内核覆盖 5 个内存档位和 9 个 TCP、UDP 监听，含双栈 SOCKS 握手。安装事务和服务故障测试使用临时状态。

Debian 容器的 32 节点对照中，每个版本测量 6 次。入站渲染耗时中位数约从 703 ms 降至 197 ms。使用固定成功探针、串行探活时，节点检查耗时中位数从 131 ms 降至 7 ms。此项计时只反映管理开销。

在同一台机器的独立容器内运行两端 Mihomo，仅对 QUIC 加入单向 40 ms 延迟。两种窗口交替各上传 4 次 64 MiB 数据，逐次核对 SHA-256。上传速率中位数为 216.8 和 279.9 Mbps，服务端峰值常驻内存中位数为 62.0 和 66.7 MiB。初始窗口、连接上限和其他参数保持相同。实际公网表现取决于往返延迟、丢包和限速策略。

## 升级与回退

发布时上传 `install.sh`、`install.sh.sha256`、`checksums.txt` 和 `mihomo-manager-v1.5.5.tar.gz`。从可信渠道核对安装器摘要后，可在同一目录离线加载本次管理器包。内核和其他依赖需要已经安装或可下载。Alpine 请先安装 Bash 和 GNU tar。

```bash
sha256sum -c checksums.txt
test "$(sha256sum install.sh | cut -d' ' -f1)" = "$(cat install.sh.sha256)" || exit 1
bash install.sh --verify-bundle ./mihomo-manager-v1.5.5.tar.gz || exit 1
MM_LOCAL_BUNDLE="$PWD/mihomo-manager-v1.5.5.tar.gz" bash install.sh status
```

升级前备份配置与证书。常规安装可能重启服务并刷新临时 Argo 域名。现有 YAML 中的 DNS 和窗口参数需重新生成配置才会更新。需要回退时使用原版本配套的安装器和包，检查 `mm status` 和订阅状态。无需用 `rep` 重建已有节点。
