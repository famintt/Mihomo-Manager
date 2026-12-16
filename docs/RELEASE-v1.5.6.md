# Mihomo Manager v1.5.6

本次更新继续使用 Mihomo `v1.19.34`，修复 OpenRC 服务状态识别、Debian/Ubuntu 的 watchdog cron 启用，以及服务单元或配置缺失时的看门狗自愈。

## 主要变化

- 按 OpenRC 的实际退出码语义识别服务状态：`0` 运行中，`3`/`16` 已停止，`4` 停止中，`8` 启动中，`32`/`64` 异常。缺少 `/etc/init.d/mihomo-manager` 且 `rc-service` 返回 `1` 时显示"未安装（缺少 OpenRC 服务脚本）"，不再笼统显示"未知（服务查询失败，状态码 1）"。
- OpenRC 没有 systemd 的自动重启语义：看门狗检测到 `rc-service status` 返回 `32`/`64`（进程崩溃）时立即重启 mihomo 并清零探测失败计数，不再等待 3 次探测失败（约 3 分钟）。
- `mm doctor` 区分未安装、异常、未知和未运行状态，便于直接判断是服务脚本缺失还是进程异常，而不只依赖 "服务未运行"。
- OpenRC 的 cron 服务名改为探测 `/etc/init.d/crond`（Alpine）和 `/etc/init.d/cron`（Debian/Ubuntu）。此前仅识别 `crond`，Debian/Ubuntu 的 watchdog cron 从未被启用或启动。安装事务的服务快照/回滚同步使用探测到的名称。
- 看门狗自愈：节点表非空但配置文件缺失或缺少 `listeners:` 时重新渲染配置并重启以加载新配置；服务单元文件缺失时重建 systemd 或 OpenRC 单元并重启 mihomo；失败时保留原有手动修复路径。这样"只剩 watchdog.sh、没有配置或服务脚本"的损坏安装也能自动恢复。
- 吞吐参数复核：在同一台机器的隔离容器内，以 20 ms + 20 ms 单向延迟测试 TUIC 的 `cwnd`（32/128/256/512）和 `bbr-profile`（standard/aggressive）。64 MiB 下载实测为 134.4、119.4、128.5、140.8、133.3、128.4 MB/s，小文件传输波动较大，未出现稳定收益，因此保留默认 `cwnd` 与 `bbr-profile`，不为单次测试结果提高内存和排队开销。

## 本地验证

在 Debian 13（WSL）执行全部 `tests/audit-*.sh`、Python 审计脚本和 `tests/smoke.sh`；在 `mgr-1215:debian`、`mgr-1215:alpine`、`famintt-test-ubuntu:final` 三个隔离容器中重复多轮，覆盖 OpenRC/Debian/Ubuntu/Alpine 路径。

新增 `tests/audit-v156.sh`（25 项），覆盖 OpenRC 全部状态码、未安装识别、cron 服务名探测、watchdog 启用、崩溃立即重启，以及缺少服务单元、缺少配置、空配置、`listeners:` 缺失、无节点时不误渲染等场景。`tests/smoke.sh` 通过 356 项、失败 0 项；`shellcheck -S error` 在全部脚本上无错误。

## 升级与回退

发布时上传 `install.sh`、`install.sh.sha256`、`checksums.txt` 和 `mihomo-manager-v1.5.6.tar.gz`。升级前备份配置与证书；常规安装可能重启服务并刷新临时 Argo 域名。现有 YAML 中的 DNS 和窗口参数需重新生成配置才会更新。需要回退时使用原版本配套的安装器和包，检查 `mm status`、`mm doctor` 和订阅状态。无需用 `rep` 重建已有节点。
