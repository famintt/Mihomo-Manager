# Mihomo Manager v1.5.8

本次更新基于 `v1.5.7` 的提交 `31afc7e`。把 Reality TLS SNI 的默认值、候选列表与界面提示改为冷门大学/地区机构域名（参考 onebox 的 SNI 候选），替换原来的公共 CDN/开发者站（如 pypi.org、deb.debian.org、crates.io 等）。只读公开探测与版本发现逻辑不变，全程不调用 GitHub REST/GraphQL API。

## 主要变化

- `sni_candidates()` 候选由 9 个改为 onebox 教育网（edu）类 12 个：`www.sinet.ad.jp、www.osaka-u.ac.jp、www.kyushu-u.ac.jp、www.nus.edu.sg、www.hku.hk、www.hkust.edu.hk、www.polyu.edu.hk、www.cmu.edu、www.waikato.ac.nz、www.ncku.edu.tw、www.ncu.edu.tw、www.ethz.ch`。
- 默认 SNI（`DEFAULT_REALITY_SERVER`、`DEFAULT_TLS_SERVER`）由 `pypi.org` 改为 `www.waikato.ac.nz`；`--sni auto` 自动检测失败时回退到 `$DEFAULT_TLS_SERVER`（本次起与 singbox-manager / xray-manager 一致），提示文案改为「自动检测失败，建议使用 ${DEFAULT_TLS_SERVER}」。
- `interface/index.html`：SNI 候选列表（`SNI_LIST`）同步为上述 12 个域名；提示改为「Reality 留空自动检测；其他协议 www.waikato.ac.nz」；占位提示改为「留空默认 www.waikato.ac.nz；输入 auto 自动检测」。
- 版本号：`v1.5.8`。

## 升级与校验

发布时上传 `install.sh`、`install.sh.sha256`、`checksums.txt` 和 `mihomo-manager-v1.5.8.tar.gz`。升级前备份配置与证书；常规安装可能重启服务并刷新临时 Argo 域名。现有 YAML 中的 DNS 和窗口参数需重新生成配置才会更新。需要回退时使用原版本配套的安装器和包，检查 `mm status`、`mm doctor` 和订阅状态。无需用 `rep` 重建已有节点。

| 文件 | SHA-256 |
| --- | --- |
| `mihomo-manager-v1.5.8.tar.gz` | `df106d1314d95833314375f090f61812828d1bcb329e7133461152ea676f7098` |
| `install.sh` | `2991cc73af0940b4bfba319f7f925520db166218c5f4eb1c195bbc9781e3a4c4` |
| `install.sh.sha256` | `ae264cff5111935225200d6f45d2ee548b171905ab8e799e3b71aba154c00962` |
| `checksums.txt` | `f4b5e1b5098b97b6791c87ddbad6ceb665d40649daea7adaf2b105084397ec4c` |

## 本地验证

- WSL Debian 13：全部脚本 `bash -n` 通过；`shellcheck -x -S error` 通过（退出码 0）；`bash scripts/check-version.sh --tag v1.5.8` 通过。
- `tests/smoke.sh` 364 项通过 / 0 项失败（新增 3 条：`sni_candidates` 含大学域名且不含 pypi.org、默认 SNI 常量、interface 列表同步；首轮曾出现 1 次 A2 并行探活计时断言抖动，连续重跑 3 次均 364/0）。
- `tests/audit-cli.sh`（18 项）、`tests/audit-download.sh`（13 项断言）、`tests/audit-sni.sh`、`tests/audit-release.sh`（48 项断言）、`tests/audit-interface.py`（28 项）均通过。
