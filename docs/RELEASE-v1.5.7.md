# Mihomo Manager v1.5.7

本次更新基于 `v1.5.6` 的提交 `3b175aa`。把“最新 Release tag 发现”统一为一处共享实现：`curl`、`wget`、`git` 三个工具任意一个可用即可工作；同时去掉管理器对 `git` 的依赖（安装依赖清单不再安装 git，也不再提示“未安装 git”）。管理器自身版本与 cloudflared 最新版本走同一套逻辑，全程不调用 GitHub REST/GraphQL API。

## 主要变化

- 新增共享 helper `github_latest_release_tag <owner> <repo> <tag-regex>`（位于 `lib/io.sh`），依次尝试三种只读公开方式，任一成功即返回：
  1. `curl -w '%{url_effective}'` 跟随 `https://github.com/<owner>/<repo>/releases/latest` 的公开重定向，解析 `/releases/tag/<tag>`；
  2. `wget -S --spider` 读取响应头中的 `Location:`，再解析 `/releases/tag/<tag>`；
  3. `git ls-remote --tags --refs` 读取标签并按版本排序取最新。
- `latest_release_tag` 与 `cloudflared_latest_tag` 改为调用该 helper；`update_script` 的失败文案由“无法通过 Git tags 获取版本。”改为“无法获取最新版本号。”。行为与 singbox-manager、xray-manager 一致。
- `ensure_dependencies` 的五套包管理器清单均移除 `git`，并删除“未安装 git：仅影响 mm update 的 tag 探测…”警告；未安装 git 的机器不再被尝试安装 git，菜单 1 仍可正常发现并更新版本。
- 版本号：`v1.5.7`。

## 升级与校验

发布时上传 `install.sh`、`install.sh.sha256`、`checksums.txt` 和 `mihomo-manager-v1.5.7.tar.gz`。升级前备份配置与证书；常规安装可能重启服务并刷新临时 Argo 域名。现有 YAML 中的 DNS 和窗口参数需重新生成配置才会更新。需要回退时使用原版本配套的安装器和包，检查 `mm status`、`mm doctor` 和订阅状态。无需用 `rep` 重建已有节点。

| 文件 | SHA-256 |
| --- | --- |
| `mihomo-manager-v1.5.7.tar.gz` | `d1b2fd04ebee22e4b671c602e18ab1dcc906489ab3802e53932beab3d7382a0b` |
| `install.sh` | `49a074a2b70ce026e93cc0aa8abe8e385451256b926bd36a4441d3e24d4ea7a8` |
| `install.sh.sha256` | `aac02c825840f1b1a54bbc0c8d8bc21622a3a5853234b5f87d78abe0587292cf` |
| `checksums.txt` | `bf9414053b18959f1f4bdb757e7a02520880b52e299ada77451efac5a15c38f7` |

## 本地验证

- WSL Debian 13：全部脚本 `bash -n` 通过；`shellcheck -x -S error` 通过（退出码 0）；`bash scripts/check-version.sh --tag v1.5.7` 通过。
- `tests/smoke.sh` 361 项通过 / 0 项失败（新增 5 条：curl 重定向、wget 回退、git 回退、cloudflared wget 回退、cloudflared git 回退）。
- `tests/audit-cli.sh`（18 项）、`tests/audit-download.sh`（13 项断言）、`tests/audit-dependencies.sh`（2 项）、`tests/audit-release.sh`（48 项断言）、`tests/audit-interface.py`（28 项）均通过。
