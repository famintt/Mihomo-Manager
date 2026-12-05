# Mihomo Manager

**在线一键命令生成器：<https://mm.1733.dpdns.org>**（即本仓库 `interface/worker.js` 的部署，可自行用 Pages/Workers 托管）—— 填协议端口即可生成下面的环境变量一键安装命令。

面向常用 mihomo 内核的管理脚本：安装核心、添加节点、生成分享链接、自动保活一体化，支持 VLESS-Vision-Reality / VLESS-WS-TLS / AnyTLS / VLESS-Argo / TUIC v5 / Hysteria2 / SOCKS5；并附带独立的 **MTProxy（Go mtg）** 管理脚本。

## v1.5.0 完整改进与实机回归

- cloudflared 默认关闭 TOFU，无可信 latest 摘要时回退固定 pin；显式 `CLOUDFLARED_ALLOW_TOFU=1` 才首次接受。
- Sub-Store 只按目标隔离成功快照移除节点，保留未知来源的同名/同端点行；共享全量覆盖禁用。每机器独立 source、单写者并服务端聚合；旧全局快照不迁移为删除证据。
- cgroup v1/v2 实际路径和可见祖先硬限制统一用于调优与各组件预算；memory.high 单列。Go 预算是软目标，不代表 RSS 上限。
- doctor 只读，不初始化状态；查询错误显示未知，配置检查只用临时缓存。代码与核心更新分别保留阶段记录。
- 网页默认追加并展示计划，复制覆盖动作需确认；秘密输入与预览默认遮蔽，复制内容含真实凭据；机器 ID 的 ASCII 大写统一转小写。
- 实机发现的 Snell/Otter 监听漏检与 Otter 旧 PID 回执问题已修复：按二进制、配置路径与进程出生时间辨认侧车，必需侧车和监听未就绪即失败。
- 为已有直连安装追加 Argo 时，先准备并校验 cloudflared，再开始节点事务；依赖失败不会写入节点。下载重试与镜像共用一次总时间预算，失败保留原目标文件。
- Otter 服务名限定为本项目命名空间，仅凭完整启动路径接管旧服务；回收端口和删除节点均验证进程身份。核心回滚恢复旧单元文件、启用状态及活动侧车。
- 卸载在停止服务前保存完整数据、核心和生命周期快照，最终删除失败也能恢复；共享的 mtp/cloudflared 保留。恢复失败明确返回非零并保留私有材料；临时隧道重启后域名可能变化。
- watchdog 在前置检查失败后停止后续改动，保留锁释放；Otter 侧车修复不自动安装依赖。网页遮蔽同时覆盖私钥的 base64 参数。
- cloudflared 与 mtp 是跨管理器共享依赖：代码/核心失败回滚仅恢复本项目独占资产，保留已成功发布的共享依赖，也不会删除或覆盖兄弟管理器在快照之后发布的共享文件。各项目锁独立，未承诺跨项目版本发布串行化。
- 完整卸载快照保存在持久私有目录 ${MM_UNINSTALL_RECOVERY_ROOT:-/var/lib/mihomo-manager/recovery}（权限700），锁仍位于/run；快照前检查空间，失败前不停止服务。成功卸载或完整回滚后清理快照，仅恢复未完成时保留材料。
- 核心更新仅保留最近一代通过校验的已提交旧代；未提交、恢复失败、校验异常材料不会自动删除。新事务前检查快照、候选和原子发布空间，空间不足在停止服务前明确拒绝。

## v1.4.2 cloudflared 跟随最新版时的解析修复

- `cloudflared_resolve_target` 输出改为以 `|` 分隔三段：`版本|摘要|模式`，避免空摘要被 Bash `read` 折叠。
- 安装与事务式安装两处读取端统一 `IFS='|' read -r version expected mode` 并校验 `mode`。
- 冒烟测试按字段断言，覆盖新版本首次出现（TOFU）场景。

## v1.3.10 菜单合并：安装/更新一步到位

原来的「1. 安装/更新核心组件」只换内核、不换代码，「7. 更新项目文件」只换代码、不重渲染配置。现在合并为「1. 安装/更新（代码+组件+配置）」：先查最新 tag，有新版先更新项目文件，再以新进程执行 `mm core` 完成内核/cloudflared 安装、配置重渲染、单元重建与服务/Argo 重启；已是最新则直接重装组件。`7` 已取消，原 8/9/10 顺延为 7/8/9。新增 CLI `mm core`。

## v1.3.7 cloudflared 固定版本更新到 2026.12.0

`cloudflared` 固定版本从 `2026.8.3` 提升到 `2026.12.0`（四个架构 SHA256 全部重算），并新增 `scripts/update-cloudflared-pin.sh` 支持每月巡检与更新（`--check` 落后返回非零）。另修复 fake-IP DNS（198.18.0.0/15）导致无效 Argo 域名被误判为可解析的问题。

## v1.3.8 审计整改（2026-12-04）

- Otter 下载改为失败关闭（静态构建固定摘要；官方构建需显式 `OTTER_ALLOW_UPSTREAM=1` + `OTTER_UPSTREAM_SHA256`）
- Otter 候选二进制校验后原子替换
- Otter systemd 单元加 `NoNewPrivileges`/`PrivateTmp`/`ProtectSystem=strict`/`ReadWritePaths` 等收紧边界

## 快速安装

```bash
bash <(curl -fsSL https://github.com/famintt/Mihomo-Manager/releases/latest/download/install.sh)
mm          # 打开交互菜单
```

## 环境变量一键安装

端口变量启用对应协议，其余可选；`rep` 清空重建（适合首次/重置），`ins` 保留已有节点追加：

```bash
vlrt=2083 hypt=2082 name='HK' bash <(curl -fsSL https://github.com/famintt/Mihomo-Manager/releases/latest/download/install.sh)
vlrt=2083 hypt=2082 name='HK' mm rep      # 已安装时
```

| 变量 | 说明 | 默认 |
|---|---|---|
| `vlrt` `wspt` `tupt` `anypt` `hypt` `snpt` `otpt` `socks5pt` | 各协议端口，填了即启用 | 不启用 |
| `argo=vlpt` `argo_pt` | 启用 VLESS-Argo；本地端口 | 8001 |
| `agn` `agk` | Argo 固定隧道域名 + Token（临时隧道留空） | 临时隧道 |
| `cdn_host` | CDN 中转连接地址（优选 IP/域名），WS-TLS CDN 使用（Argo 也可回退使用） | `saas.sin.fan` |
| `argo_cdn_host` | **Argo 专属优选域名**，独立于 `cdn_host`（v0.3.3；留空回退 `cdn_host`） | `cdn_host` |
| `argo_cdn_port` | **Argo CDN 转发端口**（如 443/2053/2083/2087/2096/8443），独立于 `cdn_port` | `443` |
| `ws_mode` | WS-TLS 连接方式：`cdn`（经 `cdn_host` 中转）或 `direct` 直连服务器 IP（脚本后端保留，命令行可设）。网页生成器仅在启用 CDN 且填写 `wspt` 时下发 `ws_mode=cdn`；证书方式按表单选择的 `self`/`custom` 输出，`custom` 必须提供证书与私钥 | `direct` |
| `cdn_port` | WS-TLS `cdn` 模式使用的 CDN 转发端口（如 443/8443/2053/2096） | `443` |
| `ws_cdn_cf_host` | ws_cdn 共享 CDN 连接地址（专用前缀，覆盖 `cdn_host`） | `cdn_host` |
| `ws_cdn_cf_pt` | ws_cdn 共享 CDN 转发端口（专用前缀，覆盖 `cdn_port`） | `cdn_port` |
| `ws_cdn_sni` | **必填**：ws_cdn 回源域名 = 客户端 SNI/Host（默认同连接地址，可单独设真实回源域名） | 连接地址 |
| `cert` | 源站证书方式：`self`（自签 99 年，配 Cloudflare SSL=Full）/ `custom`（Cloudflare Origin CA 或有效证书，配 SSL=Full(Strict)） | `self` |
| `cert_b64` `key_b64` | `cert=custom` 时直接粘贴的源站 PEM 证书/私钥内容（base64，界面自动编码；服务器解码后写入托管证书目录，无需先上传文件） | 无 |
| `cert_path` `key_path` | `cert=custom` 时源站证书/私钥文件路径（兼容旧方式：先上传到服务器；`cert_b64`/`key_b64` 优先） | 自签路径 |
| `ws_cdn_vless_cf_host/ws_cdn_vless_cf_pt/ws_cdn_vless_sni` | VLESS 专属覆盖（优先于 `ws_cdn_*` 共享值） | 共享值 |
| `confirm_default_cdn=1` | 确知并接受默认优选域名时消除对应警告 | 未设置 |
| `uuid` | VLESS/TUIC 共用 UUID | 自动生成 |
| `passwd` | AnyTLS/HY2/TUIC 密码 | 自动生成 |
| `name` | 节点名前缀（生成 `HK-Reality` 等） | 内置默认名 |
| `vl_sni` `vx_sni` `ws_host` `tu_sni` `any_sni` `hy_sni` | 各协议 SNI（ws_host 仅供命令行 `ws_mode=direct` 直连用；界面 WS 已仅 CDN，SNI/Host 用 `ws_cdn_sni`） | `pypi.org` |
| `ws_path` | WS 路径 | 随机 |
| `up_mbps` `down_mbps` | HY2 带宽 | 200 |
| `socks5_username` `socks5_password` | SOCKS5 账号 | user / 随机 |
| `net_tune` | 网络内核调优（BBR + fq + 按内存档位的 TCP 缓冲；`0/off/no` 关闭） | 开启 |
| `sub` | `sub=1` 启用订阅生成；配合 `sub_mode=worker` 上报到 sub-worker | 关闭 |
| `sub_mode` | 订阅模式：`worker`（固定 Worker，推荐）或 `temp`（临时隧道，兼容旧用法） | `temp` |
| `sub_api` | Sub-Store API：`official` 或 `cloudflare`（Cloudflare-native） | `official` |
| `sub_token` | Sub-Store Admin Token；仅 substore 模式使用 | 空 |
| `sub_target` | Sub-Store 下载目标：`SingBox` / `ClashMeta` / `JSON` / `auto`（不带 target，按客户端 UA） | `SingBox` |
| `sub_machine` | 独立订阅名 / 机器 slug | 自动 |
| `sub_shared` | `1` 时写入共享订阅 | 关闭 |
| `sub_shared_name` | 共享订阅名，如 `mm-shared` | 空 |
| `sub_collection` | Sub-Store 组合订阅名（仅记录/展示，当前不参与上传） | 空 |
| `sub_domain` | sub-worker 域名，如 `https://sbsub.example.com` | 空 |
| `sub_read_token` | Worker 订阅读取凭据；URL-safe 随机值，至少 22 位 | 空 |
| `sub_report_token` | Worker 设备上报凭据；与读取凭据分离，URL-safe 随机值，至少 22 位 | 空 |
| `server_ip` | 分享链接使用的服务器 IP；默认自动探测 | 自动 |
| `direct_host` | 直连协议链接显示的域名，优先于 server_ip/public_ip | 空 |
| `public_ip_pin` | 固定的公网地址（写入 settings.json）。出网经过代理/WARP 的主机，自动探测到的是出口地址而非入站可达地址，此时必须固定；优先于自动探测与 TTL 缓存，也可用环境变量 MM_PUBLIC_IP 临时覆盖 | 未设置 |
| `reality_private` / `reality_public` | 固定 Reality 密钥对（必须成对提供） | 自动生成 |
| `socks5_wl_flag` / `socks5_ips` | Socks5 源地址白名单（iptables；逗号分隔 IP/CIDR） | 关闭 / 空 |
| `debug_flag` | 调试日志开关（1=debug） | 0 |
| `sub_machine` | Worker 中的机器 slug，默认取 `name` 或主机名并转小写 | 自动 |

## WS-TLS + CDN（CF 证书方案，v1.2.4）

v1.2.4 起 WS-TLS 的 CDN 中转采用 **Cloudflare 证书方案**：源站只有一个 TLS WS inbound（端口 `wspt`），即**统一的回源端口**，不再生成明文 HTTP 回源 inbound、不再依赖 nginx。Cloudflare 边缘 SSL 模式设为 **Full** 或 **Full(Strict)**，以 HTTPS 回源到该 TLS 端口。

- **Full（推荐，默认 `cert=self`）**：源站用内置自签证书（99 年）即可，Cloudflare 边缘→源站全程加密但**不校验**源站证书，无需任何额外文件。
- Web 生成器“源站证书”默认选中 **自签证书**；只有 Full(Strict) 才需要切到“粘贴证书”并同时填 Origin CA 证书/私钥。选自定义证书却缺少任一内容时，生成器会阻止命令生成。
- **Full(Strict)**：Cloudflare 会校验源站证书，需选 `cert=custom`。在 DNS 控制台 SSL/TLS → Origin Server → Create Certificate 生成 **Cloudflare Origin CA 证书**，把证书与私钥全文**直接粘贴**到生成器（自动以 base64 传服务器解码存储），无需先上传文件。

端口关系：客户端连 `cdn_host:cdn_port`（443/2053/2083/2087/2096/8443），SNI/Host 用**必填**的 `ws_cdn_sni`；Cloudflare 收到回源域名后按 SSL 模式把请求以 HTTPS 转发到源站。回源默认目标是 **443**，故建议直接设 `wspt=443`（此时 `wspt` 即统一端口）；若 `wspt` 用其他值，需在 Cloudflare 控制台为该域名添加 **Origin Rule**，把 443 改写为你的 `wspt`。

```bash
# 示例：CDN 中转，Full 模式（自签证书，零额外准备）
wspt=443 cdn_host=你的优选域名 cdn_port=443 ws_cdn_sni=ws.example.com name='HK' bash <(curl -fsSL https://github.com/famintt/Mihomo-Manager/releases/latest/download/install.sh)

# 示例：CDN 中转，Full(Strict)（Cloudflare Origin CA 证书，PEM 内容 base64 后直接传，界面自动处理）
# cert_b64 与 key_b64 用界面生成器粘贴证书/私钥内容即可，无需手写 base64
wspt=443 cdn_host=你的优选域名 ws_cdn_sni=ws.example.com cert=custom cert_b64=... key_b64=... name='HK' bash <(curl -fsSL https://github.com/famintt/Mihomo-Manager/releases/latest/download/install.sh)
```

> 兼容性：v1.2.3 遗留的 `ws_cdn_origin_port`（明文 HTTP 回源 inbound）已废弃，升级后源站自动只保留 TLS inbound；已部署的 Cloudflare SSL 模式请从 **Flexible** 改为 Full/Full(Strict)，否则回源到 80 将无法工作。

## 命令行

```text
mm           交互菜单（安装/添加/查看/删除/重启/状态/更新/卸载/全局设置）
mm rep|ins   环境变量一键安装（自动快照备份；rep 端口非法时直接拒绝，不动现有数据）
mm list      查看节点与分享链接
mm sub [文件] 输出 base64 订阅（不带参数打印到 stdout，带文件参数写入文件）
mm sub url   查看/生成固定订阅链接
mm sub status 查看订阅服务状态
mm delall    删除全部节点（含证书，自动快照）
mm restore   从最近一次快照恢复节点
mm update [vX.Y.Z] 更新管理器；省略版本时从 Git 标签发现发布版本
mm un        卸载
```

更新可显式指定版本，例如 `mm update v1.3.4`；无人值守时也可设置 `MM_UPDATE_VERSION=v1.3.4`。指定版本不会查询标签，但仍执行版本、完整文件清单、SHA256、归档路径与语法校验。管理器更新不改变 `metadata/upstream.env` 之外的上游版本。

分享链接默认使用 IPv4；菜单「9. 全局设置」可切换 `v4 / v6 / auto`（仅双栈机器需要调整）。

## Otter 节点（自研协议侧车）

otter（https://github.com/virgo699/otter-proxy）是自研协议：sing-box / mihomo / xray 都不能作为客户端连接它。因此管理器把它做成**独立侧车进程**托管，而不是写进入站配置：

- 每个 otter 节点一个目录：`${BASE_DIR}/otter/<tag>/`，含 `server.toml`（DER 证书 + 私钥 + token）、`invitation.json`、`link.txt`；
- 证书必须是终端实体证书（`CA:FALSE` + `serverAuth`），上游用 rustls 校验，用普通自签会报 `CaUsedAsEndEntity`；
- 服务端二进制首次使用时从上游 Release 下载并校验 `SHA256SUMS`，装在 `${BASE_DIR}/otter/bin/otter-server`；
- 链接形如 `otter://<base64url(JSON)>#<server_name>`，**只能由 otter-client 导入**，不会出现在 Clash / sing-box / v2rayN 订阅里；
- 生命周期跟随管理器：`start`/`stop`/`restart` 会同步侧车，删除节点或卸载管理器会停掉并清理侧车与 unit。

```bash
# 端口下一行紧跟 Hysteria2，指定 SNI 与 QUIC
otpt=24444 ot_sni=www.apple.com ot_quic=1 name='HK' bash xm.sh rep
```

- `otpt`：otter 端口（必填）；
- `ot_sni`：证书 CN/SAN 与链接里的 `server_name`，默认 `www.apple.com`；
- `ot_quic`：`1` 同时监听 QUIC（UDP，与 TCP 同端口），`0` 只开 TCP；
- `ot_advertise`：链接里对外公布的地址，默认取 `direct_host` / `server_ip` / 公网 IP 加端口。

管理器只负责生成链接；客户端需要自行下载 otter-client 并用该链接导入：

```bash
otter-client run --link 'otter://...#www.apple.com' --socks-listen 127.0.0.1:1080
```

## 订阅设置（v1.3.0）

推荐使用固定 Worker 订阅：管理器生成全部节点链接的 base64，上报到 [sub-worker](https://github.com/famintt/sub-worker)，客户端使用固定域名；服务器重启后订阅 URL 不变。

管理器以 `sub/links.txt` 明文节点列表作为唯一变化判断源；该文件内容未变化时不会重复上报，`<token>.txt` 只是派生的 base64 上传缓存。

```bash
sub=1 \
sub_mode=worker \
sub_domain='https://sbsub.example.com' \
sub_read_token='<独立随机读取凭据>' \
sub_report_token='<独立随机上报凭据>' \
sub_machine='hk1' \
bash <(curl -fsSL https://github.com/famintt/Mihomo-Manager/releases/latest/download/install.sh) rep
```

- `sub_domain` 必须是 HTTPS Worker 自定义域名或 `*.workers.dev` origin，可带端口和一个末尾 `/`，不得带路径、查询、片段或用户信息；
- 使用独立的 `sub_read_token`（仅客户端订阅读取）和 `sub_report_token`（仅设备上报），两者均为 URL-safe 字符且至少 22 位，必须是不同的随机值（建议分别生成至少 128 位随机数）；管理员凭据绝不可填入这里；
- `sub_machine` 可选，必须匹配 `[a-z0-9][a-z0-9_-]{0,63}`，默认由服务端从 `name` 或主机名生成小写 slug；
- 旧版共用 `TOKEN` 的 Worker 部署与本版本不兼容；切换前需在 Worker 配置独立读取/上报凭据，并轮换旧共享凭据；
- 安装完成后会输出：

```text
https://sbsub.example.com/sub/<machine>/<READ_TOKEN>
```

- 也支持全量合并地址：`https://sbsub.example.com/sub/<READ_TOKEN>`（不带 `/all`）；
- 相关命令：`mm sub url`、`mm sub status`、`mm sub stop`；
- Worker 不可达时不会影响 mihomo 节点安装，只打印订阅上报失败警告。

Worker 默认 Base64 订阅按通用 URI 协议转换，因此不会包含 Snell 的 Surge 行，Otter 也需要对应格式支持。`mm sub status` 会同时列出 `?format=links` 全量原始节点链接，以及 `?format=clash&otter=1&snell=all` 的 OTTO / Clash 链接。原始链接完整保留并不代表所有客户端都能导入全部协议；请确认客户端支持 Snell v5 与 Otter。上报会校验 Worker 的 JSON 成功标志和去空白 payload SHA256 回执；若 Worker 返回 `manual:true`，说明自动内容已保存但手工覆盖优先，命令会明确提示需在 Worker 管理端核对，不会清除手工设置。

兼容旧的临时隧道模式：不设置 `sub_mode=worker` 时，`sub=1` 仍会在 `127.0.0.1:18080` 启动静态订阅服务并通过第二个临时 cloudflared 暴露；该域名重启会变化，仅适合测试。

### Sub-Store 直报

管理器可把 `sub/links.txt` 明文节点链接直接写入 Sub-Store 的 local 订阅，代替临时隧道或固定 Worker：

```bash
sub=1 \
sub_mode=substore \
sub_domain='https://substore.example.com' \
sub_token='<Sub-Store Admin Token，可选>' \
sub_api='cloudflare' \
sub_machine='my-node' \
sub_shared=1 \
sub_shared_name='mm-shared' \
sub_target='SingBox' \
bash <(curl -fsSL https://github.com/famintt/Mihomo-Manager/releases/latest/download/install.sh) rep
```

- `sub_domain` 填 Sub-Store 后端根地址，不要带 `/api` 或 `/download`；
- `sub_api=official` 使用官方 `/api/sub/:name`（官方生产器名区分大小写，`SingBox` 归一成 `sing-box`，`ClashMeta` → `mihomo`）；`sub_api=cloudflare` 使用 Cloudflare-native `/api/sources/:name`，下载链接由 `/api/link/source/:name` 生成；
- `sub_target=auto` 时下载链接省略 `?target=`，官方后端按客户端 UA 返回对应格式；
- `sub_token` 可选，填写后作为 `Authorization: Bearer` 发送；
- `sub_shared=1` 时所有机器写入同一个共享订阅，名称由 `sub_shared_name` 指定；否则每台机器写自己的 `sub_machine`；
- 写入前会读取并合并他机行，只替换本机同端点旧行；写入后连续 GET 三次校验，失败不会记录成功状态；
- 相关命令：`mm sub url`、`mm sub status`、`mm sub stop`。

## MTProxy（Go mtg，独立脚本）

与 `mm.sh` **完全分离**的 MTProxy 管理器（工作目录 `/opt/mtproxy`，systemd 服务 `mtp`，二进制 `mtg-go` 来自 jyucoeng/singbox-tools 官方 Go 构建镜像）。单用户模式，端口由你指定，伪装域名 / 通信密钥 / 监听模式（默认 v4）由服务器自动随机生成：

```bash
# 首次安装（配合网页生成器，端口即 mtpt；伪装域、密钥、模式全部随机）
mtpt=20086 bash <(curl -fsSL https://github.com/famintt/Mihomo-Manager/releases/latest/download/install.sh)

# 已安装时直接管理
mtpt=20086 mtp            # 安装/更新（改端口自动重装）
mtp info                  # 查看已安装服务连接信息（tg://proxy 链接）
mtp restart               # 重启 MTProxy 服务
mtp un                    # 全量卸载并清理（服务/二进制/配置/日志）
```

| 变量 | 说明 | 默认 |
|---|---|---|
| `mtpt` | 监听端口（必填） | 无 |
| `mtp_domain` | 伪装域名 | 内置列表随机（apple/microsoft/amazon/bing/mozilla） |
| `mtp_secret` | 通信密钥（32 位 hex） | 随机生成 |
| `mtp_ip_mode` | 监听模式 `v4` / `v6` / `dual` | `v4` |

MTProxy 与 mihomo 互不依赖：卸载其中一方不影响另一方；`mm un` 只卸载 mihomo 相关，MTProxy 需单独 `mtp un`。

## 项目结构

```text
mm.sh / mtp.sh / install.sh / lib/*.sh / metadata/upstream.env
scripts/watchdog.sh          保活（systemd timer 或 cron，每分钟）
scripts/build-release-bundle.sh
interface/                   网页命令生成器（Pages / Workers 部署）
tests/smoke.sh               冒烟测试
```

## 说明

- 稳健性：`rep`/`ins`/`delall` 前自动快照到 `backups/`（保留 10 份，目录含唯一后缀，且一并备份自签证书/私钥），`mm restore` 一键回滚；`rep` 在"清空已有节点后"至"提交前"任一环节失败都会自动恢复到安装前状态；watchdog 每轮自动对账清理孤儿记录；Argo 临时域名经公共 DNS（DoH，A/AAAA 任一可解析即通过）发布确认后才写入节点；Argo Token 经环境变量传递，不出现在进程命令行
- 进程识别：service/watchdog 的存活判断与清理全部做 PID→预期二进制的身份校验（`/proc` 可用时），PID 被复用不会导致漏重启或误杀；临时 Argo 隧道日志每次启动截断，避免旧进程残留域名被误解析
- 交付韧性：mihomo 固定版本 + SHA256（官方 → 本仓库镜像多源回退）；cloudflared 固定版本并按架构校验 SHA256，禁止动态查询 latest/API 或运行期降级。运行期模块下载每个源默认共用 300 秒总预算（含重试和 curl→wget 回退，强制终止另有最多 5 秒宽限），curl 连续 30 秒低于 1024 字节/秒会中止；可用 `MM_DOWNLOAD_TIMEOUT`（1–86400 秒）、`MM_DOWNLOAD_LOW_SPEED_TIME`（1–3600 秒）、`MM_DOWNLOAD_LOW_SPEED_LIMIT`（1–999999999 字节/秒）覆盖。预算参数必须为不带前导零的正整数，依赖 `timeout`。
- 低内存：mihomo/cloudflared 按物理内存与 cgroup 上限自动设置 `GOMEMLIMIT` 软上限（防 OOM）；cloudflared 默认 `http2` 模式压内存尖峰；低于 200MB 内存自动提示资源约束
- 保活：systemd 环境用 service + timer；OpenRC/无 systemd 用 cron + pidfile，cloudflared 异常退出约 1 分钟内自动拉起
- WS-TLS CDN 证书方案（v1.2.4）：CDN 中转统一单端口（`wspt`=回源端口），Cloudflare SSL 用 Full/Full(Strict) 以 HTTPS 回源；`cert=self` 自签即可支持 Full，`cert=custom` 供 Full(Strict) 用 Cloudflare Origin CA 证书；已废弃 `ws_cdn_origin_port` 明文回源。
- WS-TLS CDN 证书粘贴式导入（v1.2.5）：`cert=custom` 时界面直接把 PEM 证书/私钥内容粘贴进命令（`cert_b64`/`key_b64`），服务器解码写入托管目录自动加载，无需先上传文件；`cert_path`/`key_path` 文件路径方式保留兼容。
- 网络内核调优（统一标准，默认启用）：`BBR + fq`，**不测速、不推断带宽/地区**；TCP 缓冲按物理内存选择：`<256MB` 用 16MB，`>=256MB` 用 32MB；`tcp_mem` 按 `max=min(RAM/4,128MB)`（下限 16MB）、`low=max/4`、`pressure=max/2` 推导；收发默认 256KB，并补齐 `somaxconn/netdev_max_backlog/tcp_fastopen/tcp_mtu_probing/tcp_tw_reuse/ip_local_port_range/tcp_slow_start_after_idle=0`；不设 `tcp_notsent_lowat`（低核机器会压吞吐）。参数持久化到 `/etc/sysctl.d/99-mihomo-manager-net-tune.conf`，管理菜单 **8. BBR+FQ+统一网络调优** 可随时重应用/查看；主菜单 **10. 卸载** 会要求确认。
- 安全：`set -eEuo pipefail`、`umask 077`；管理数据和 PID 文件保持私有，配置与证书仅向专用 Mihomo 账号提供必要只读权限；该账号只能写专用 data 目录。分享链接 authority 对 IPv6 正确加方括号；`build_share_link` 局部变量隔离。
- CI：Bash 语法、发布入口 ShellCheck、离线发布攻击样例、可复现 bundle 构建、版本/摘要与 `worker.js` 一致性门禁；完整专项和真实核心验收见 [审计整改与验收记录](docs/AUDIT-REMEDIATION.md)；本轮 B1/B2 修复及恢复边界见 [SBM 升级记录](docs/AUDIT-UPGRADE-20261203.md)。
- 上游版本见 `metadata/upstream.env`

## cloudflared 版本策略（默认跟随最新版）

`cloudflared` 是 Argo 节点的隧道客户端。默认**跟随官方最新版**，同时始终校验摘要：

- `CLOUDFLARED_CHANNEL=latest`（默认）：安装前用 `git ls-remote` 解析官方最新 tag
  - 与内置固定版相同 → 使用 `metadata/upstream.env` 里的固定摘要
  - 是已知新版本 → 使用本地 pin 缓存 `/usr/local/etc/mihomo-manager/cloudflared-pin.env` 中记录的摘要
  - 首次见到的新版本 → 下载后计算 SHA256、写入缓存并告警，之后该版本再安装就强制校验
  - 无法解析最新版（无 git / 网络不通）→ 回退内置固定版本，安装不中断
- `CLOUDFLARED_CHANNEL=pin`：严格固定 `CLOUDFLARED_VERSION`，完全不联网查询

官方 Release 不提供校验文件（`checksums.txt` 返回 404），摘要只能由我们首次下载时计算并记住。因此 `latest` 模式的**首次**安装存在一个 TOFU 窗口；要求可复现、零窗口时用 `pin`。

### 月度检查要求

**每月至少检查一次**（建议每月 1 日，或每次发版前）：

```bash
bash scripts/update-cloudflared-pin.sh --check   # 落后返回 1
bash scripts/update-cloudflared-pin.sh           # 解析官方最新 tag 并更新版本与四个摘要
bash tests/smoke.sh                              # 必须通过
```

脚本通过 `git ls-remote` 解析版本（不调用 GitHub REST/GraphQL），资产走 `releases/download` 直链，下载后本地计算 SHA256 写回 `metadata/upstream.env`。内置固定版本是 `latest` 模式解析失败时的兜底，也是 `pin` 模式的目标版本，所以它仍要保持每月更新。

## 发布流程

1. 更新代码与 `VERSION`
2. 在 Linux 上运行 `bash scripts/build-release-bundle.sh --refresh`，再运行 `bash scripts/check-version.sh --tag "$(cat VERSION)"`（使用本次声明的 tag）。
3. 将 `dist/` 中四个文件一起发布：bundle、`checksums.txt`、`install.sh` 和 `install.sh.sha256`。

### 可选：二进制镜像源

在仓库创建 `upgrade-mirror` Release 并上传 `metadata/upstream.env` 中列出的 mihomo 压缩包与 cloudflared 二进制（文件名保持一致），弱网机器在官方源不可达时自动回退到该镜像；所有镜像文件仍执行相同 SHA256 校验。不上传镜像不影响正常功能。

## 注意事项

- `mm rep` 会清空全部节点；`TUIC` 自签模式链接默认带跳过校验参数
- Argo 临时隧道域名会变化，用 `mm list` 获取最新地址
