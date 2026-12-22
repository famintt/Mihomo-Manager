# Mihomo Manager v1.5.9

本次更新基于 `v1.5.8` 的提交 `eab9a0a`。修复实机测试暴露的 Alpine / gcompat 环境进程识别问题。

## 主要变化

- `pid_matches_binary`：gcompat（ELF 加载器 `/lib/ld-musl-*.so.1` 等）下 mihomo 的 `/proc/<pid>/exe` 指向加载器，旧逻辑恒判不匹配，`kill_pid_file` 因而拒绝终止。现在当 exe 为 `ld-linux*.so*` / `ld-musl*.so*` 时，回退读取 `/proc/<pid>/cmdline`，任一 argv 元素精确等于目标程序路径即认定匹配。
- 版本号：`v1.5.9`。

## 升级与校验

发布时上传 `install.sh`、`install.sh.sha256`、`checksums.txt` 和 `mihomo-manager-v1.5.9.tar.gz`。升级前备份配置、证书与节点；常规安装会重启服务并刷新临时 Argo 域名。现有 YAML 中的 DNS 和端口参数需要重新生成配置才会更新。需要回退时使用原版本配套的安装器与包，并检查 `mm status`、`mm doctor` 和订阅状态。无需用 `rep` 重建已有节点。

| 文件 | SHA-256 |
| --- | --- |
| `mihomo-manager-v1.5.9.tar.gz` | `6c1db51f3e3263028eda80b666b9e5eb6b63fc7020160280363f3fffc131da8b` |
| `install.sh` | `240af11aa5e70b85ecedce8826f060663f6a5c2cbb37b0b30eec08a599c1cb83` |
| `install.sh.sha256` | `7277945d2bf7a24d5546344e5826a770a29171f9b3addc21e7422d6d9545ae02` |
| `checksums.txt` | `771bdfbb8f08b437882c6f3f5357142e24a2bd15ddd325cac6d70b5a2a23e290` |

## 本地验证

- WSL Debian 13：全部脚本 `bash -n` 通过；`shellcheck -x -S error` 通过（退出码 0）；`bash scripts/check-version.sh --tag v1.5.9` 通过。
- `tests/smoke.sh` 366 项通过 / 0 项失败（新增 ELF 加载器 exe 回退识别回归）。
- `tests/audit-cli.sh`（18 项）通过。
