#!/usr/bin/env bash
# shellcheck disable=SC2016
set -eEuo pipefail

# 函数级冒烟测试：source mm.sh（MM_TEST_MODE=1 阻止入口执行），
# 在临时目录中验证纯逻辑函数，不安装二进制、不触碰 systemd。
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${TESTS_DIR}/.." && pwd)"

PASS=0
FAIL=0

assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [ "${expected}" = "${actual}" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n  expected: [%s]\n  actual:   [%s]\n' "${desc}" "${expected}" "${actual}" >&2
  fi
}

assert_eval_true() {
  if eval "$2" >/dev/null 2>&1; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL (应为真): %s\n' "$1" >&2
  fi
}

assert_eval_false() {
  if eval "$2" >/dev/null 2>&1; then
    FAIL=$((FAIL + 1))
    printf 'FAIL (应为假): %s\n' "$1" >&2
  else
    PASS=$((PASS + 1))
  fi
}

# Windows (Git Bash/MSYS) 下使用 C:/ 风格路径作为沙箱，避免 native 二进制
# (openssl/jq) 与 MSYS 路径转换互相破坏；Linux 仍用 mktemp。
case "$(uname -s)" in
MINGW* | MSYS* | CYGWIN*)
  base_tmp="${LOCALAPPDATA:-${TEMP:-C:/Temp}}"
  TEST_ROOT="$(cygpath -m "${base_tmp}")/mm-smoke-$$"
  mkdir -p "${TEST_ROOT}"
  ;;
*)
  TEST_ROOT="$(mktemp -d)"
  ;;
esac
export BASE_DIR="${TEST_ROOT}/etc"
export LIB_DIR="${TEST_ROOT}/lib"
export INSTALL_BIN="${TEST_ROOT}/mm"
export PUBLIC_IP_CACHE="8.8.8.8"
export MM_TEST_MODE=1
export LOCK_ROOT="${TEST_ROOT}/locks" LOCK_FILE="${TEST_ROOT}/locks/smoke.lock"
# MSYS 下禁用参数路径转换：沙箱路径已是 C:/ 风格无需转换，
# 同时防止 -subj "/CN=..." 被误转换（Linux 上这些变量无效果）
case "$(uname -s)" in
MINGW* | MSYS* | CYGWIN*) export MSYS2_ARG_CONV_EXCL="*" MSYS_NO_PATHCONV=1 ;;
esac

# shellcheck source=../mm.sh
source "${ROOT_DIR}/mm.sh"

# Validate every renderer call with the production argument contract.
STUB_BIN="${TEST_ROOT}/bin"
mkdir -p "${STUB_BIN}"
cat >"${STUB_BIN}/mihomo" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
-v) echo "Mihomo Meta v1.19.34 linux amd64 with go1.26.11" ;;
-d)
  [ -n "${2:-}" ] && [ "${2:0:1}" = / ] || exit 2
  shift 2
  if [ "${1:-}" = -t ]; then
    [ "${2:-}" = -f ] && [ -f "${3:-}" ] && [ "$#" -eq 3 ] || exit 2
    printf '%s\n' "$*" >>"${MM_MIHOMO_VALIDATION_LOG}"
    exit 0
  fi
  [ "${1:-}" = -f ] && [ -f "${2:-}" ] && [ "$#" -eq 2 ] || exit 2
  sleep 300
  ;;
-t)
  # No validation without the same explicit data directory as production start.
  exit 2 ;;
run) exit 2 ;;
generate)
  shift
  if [ "${1:-}" = "reality-keypair" ]; then
    printf 'PrivateKey: %s\n' "$(openssl rand -base64 32 | tr -d '\n')"
    printf 'PublicKey: %s\n' "$(openssl rand -base64 32 | tr -d '\n')"
    exit 0
  fi
  if [ "${1:-}" = "uuid" ]; then
    cat /proc/sys/kernel/random/uuid 2>/dev/null || openssl rand -hex 16
    exit 0
  fi
  exit 1
  ;;
*) exit 2 ;;
esac
EOF
chmod 0755 "${STUB_BIN}/mihomo"
export MIHOMO_BIN="${STUB_BIN}/mihomo"
export MM_MIHOMO_VALIDATION_LOG="${TEST_ROOT}/mihomo-validation.log" MM_MIHOMO_START_LOG="${TEST_ROOT}/service-starts.log"
: >"${MM_MIHOMO_VALIDATION_LOG}"
: >"${MM_MIHOMO_START_LOG}"

# --- v1.2.5：订阅上报变化检测 / WS 自签 ---
mm_version="$(tr -d '\r\n' < "${ROOT_DIR}/VERSION")"
bootstrap_version="$(sed -n 's/^PROJECT_VERSION="\([^"]*\)"$/\1/p' "${ROOT_DIR}/install.sh")"
assert_eval_true "VERSION 使用合法版本号" '[[ "${mm_version}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]'
assert_eq "bootstrap PROJECT_VERSION 与 VERSION 一致" "${mm_version}" "${bootstrap_version}"
assert_eval_true "UI WS 证书默认自签" 'grep -q '\''id="ws_cert_mode"'\'' "${ROOT_DIR}/interface/index.html" && grep -q '\''value="self" selected'\'' "${ROOT_DIR}/interface/index.html"'
assert_eval_true "UI WS 自定义证书默认隐藏" 'grep -q '\''id="ws-custom-cert" style="display:none"'\'' "${ROOT_DIR}/interface/index.html"'
assert_eval_true "UI WS 端口标明源站回源" 'grep -q "源站回源端口（TLS）" "${ROOT_DIR}/interface/index.html"'

# --- 模块分组索引（对应 docs/ARCHITECTURE.md 的 lib/*.sh 分层） ---
# env       : 前置检查/陷阱（隐含：mm.sh 加载即验证）；normalize_input 依赖的变量
# fmt       : normalize_input / env_var / IP 工具 / IPv6 authority 编码
# io        : 下载校验（本环境不联网，经 jq/openssl 边缘用例间接覆盖）
# storage   : 存储初始化 / JSON 读写 / 备份恢复 / 崩溃对账 / wipe / 日志轮转 / PID 文件 / 文件锁
# settings  : 全局设置读写
# network   : 端口占用快照 / 端口探活
# cert      : 自签证书与回退 / 指纹
# render    : node_meta 批量字段 / Reality / WS-TLS / AnyTLS / HY2 渲染（单 outbound 校验）
# links     : 分享链接 / 参数编码 / url 编码
# node-add  : add_* 交互入库（经由 node_bundle 事务）
# node-spec : 环境变量规格收集（auto_collect_specs 等）
# node-auto : auto_add_* 记录字段 / 环境变量自动安装
# node-cmd  : CLI 用法输出 / list / sub / 清理
# argo      : vless_argo 链接与临时域名（网络依赖场景显式跳过）
# tune      : GOGC / 智能 buffer 档位 / net_tune 开关
# speedtest : 测速下载地址解析（不实际下载）
# service   : PID→二进制身份校验 / GOMEMLIMIT 计算 / 进程托管断言（按环境跳过）
# install   : 端到端安装编排（MIHOMO/CLOUDFLARED 二进制 stub）
# menu/cli  : main 命令分发（MM_TEST_MODE 下不直接执行，由各命令函数覆盖）
# -------------------------------------------------------------------------

# --- normalize_input ---
assert_eq "normalize_input 去首尾空白" "hello" "$(normalize_input "  hello  ")"
assert_eq "normalize_input 删除控制字符" "abcd" "$(normalize_input "$(printf 'ab\tc\rd')")"

# --- env_var（纯 bash 实现，语义对齐 normalize_input） ---
assert_eq "env_var 修剪首尾空白" "hi" "$(
  ENV_TEST_X="  hi  "
  env_var ENV_TEST_X
)"
# shellcheck disable=SC2034 # 供 env_var 读取的环境变量，仅存在于子 shell 内
assert_eq "env_var 剔除控制字符/CR" "abcd" "$(
  ENV_TEST_X="$(printf 'ab\tc\rd')"
  env_var ENV_TEST_X
)"
assert_eq "env_var 未设置返回空" "" "$(
  unset ENV_TEST_X
  env_var ENV_TEST_X
)"

# --- 端口与环境变量解析 ---
assert_eval_true "env_port 合法端口" 'vlrt=2083; [ "$(env_port vlrt)" = "2083" ]'
assert_eval_false "env_port 非法端口" 'vlrt=abc; env_port vlrt'
assert_eval_false "env_port 端口越界" 'vlrt=70000; env_port vlrt'
assert_eval_false "env_port 未设置" 'unset vlrt; env_port vlrt'
assert_eval_true "auto_has_node_env 有 vlrt" 'vlrt=2083; auto_has_node_env'
assert_eval_true "auto_has_node_env 有 argo" 'argo=vlpt; auto_has_node_env'
assert_eval_false "auto_has_node_env 全空" 'unset vlrt wspt tupt anypt hypt snpt socks5pt argo; auto_has_node_env'
assert_eval_true "auto_argo_requested vlpt" 'argo=vlpt; auto_argo_requested'
assert_eval_false "auto_argo_requested trpt" 'argo=trpt; auto_argo_requested'
assert_eval_false "auto_argo_requested 未设置" 'unset argo; auto_argo_requested'
assert_eval_true "auto_positive_or_default 合法" 'up_mbps=500; [ "$(auto_positive_or_default up_mbps 200)" = "500" ]'
assert_eval_true "auto_positive_or_default 非法回退" 'up_mbps=abc; [ "$(auto_positive_or_default up_mbps 200)" = "200" ]'

# --- IP 工具 ---
assert_eval_true "is_ip_address IPv4" 'is_ip_address 1.2.3.4'
assert_eval_true "is_ip_address IPv6" 'is_ip_address 2001:db8::1'
assert_eval_false "is_ip_address 域名" 'is_ip_address example.com'
assert_eval_false "is_ip_address 越界八位组" 'is_ip_address 1.2.3.999'
assert_eval_false "is_ip_address 多重 ::" 'is_ip_address ::::'
assert_eval_true "is_private_ip 10段" 'is_private_ip 10.0.0.1'
assert_eval_true "is_private_ip 172.16段" 'is_private_ip 172.16.0.1'
assert_eval_false "is_private_ip 172.32段" 'is_private_ip 172.32.0.1'
assert_eval_false "is_private_ip 公网" 'is_private_ip 8.8.8.8'
assert_eq "wrap_host IPv6 加括号" "[::1]" "$(wrap_host "::1")"
assert_eq "wrap_host IPv4 原样" "1.2.3.4" "$(wrap_host "1.2.3.4")"
assert_eq "get_public_ip 使用缓存" "8.8.8.8" "$(get_public_ip)"

# --- 存储初始化与 JSON 读写 ---
init_storage
mkdir -p "$(mihomo_data_dir)"
assert_eval_true "init_storage 建立目录" '[ -d "${CERT_DIR}" ] && [ -d "${RUNTIME_DIR}" ]'
assert_eq "nodes.json 权限 600" "600" "$(stat -c %a "${NODES_FILE}")"

json_set_record "${NODES_FILE}" "n1" '{"protocol":"vless-reality","name":"VLESS-Reality","port":443,"public_key":"pbk_test","short_id":"abcd"}'
json_set_record "${SECRETS_FILE}" "n1" '{"uuid":"uuid-1111","private_key":"priv_test"}'
assert_eq "node_value 读取协议" "vless-reality" "$(node_value n1 protocol)"
assert_eq "secret_value 读取 uuid" "uuid-1111" "$(secret_value n1 uuid)"
json_set_field "${NODES_FILE}" "n1" "endpoint_domain" "demo.example.com"
assert_eq "json_set_field 写入字段" "demo.example.com" "$(node_value n1 endpoint_domain)"

# --- node_meta 单次 jq 批量字段（性能优化：nodes+secrets 合并取 25 字段） ---
node_meta_array n1
assert_eq "node_meta 协议" "vless-reality" "${NODE_META[0]}"
assert_eq "node_meta 端口" "443" "${NODE_META[2]}"
assert_eq "node_meta uuid" "uuid-1111" "${NODE_META[3]}"
assert_eq "node_meta private_key" "priv_test" "${NODE_META[5]}"
assert_eq "node_meta public_key" "pbk_test" "${NODE_META[6]}"
assert_eq "node_meta short_id" "abcd" "${NODE_META[7]}"
assert_eq "node_meta 缺失字段保持空值" "" "${NODE_META[8]}"
assert_eq "node_meta 恰好 25 字段" "25" "${#NODE_META[@]}"

# --- 端口占用快照（性能优化：每端口不再重复 jq/ss） ---
assert_eval_true "metadata_has_port 命中节点端口" 'metadata_has_port 443'
assert_eval_false "metadata_has_port 未占用端口" 'metadata_has_port 55337'
assert_eval_false "port_available 已占用端口为假" 'port_available 443'
assert_eval_true "port_available 未占用端口为真" 'port_available 55337'
json_set_record "${NODES_FILE}" "nport" '{"protocol":"socks5","name":"Port","port":55337}'
assert_eval_true "写记录后快照即时刷新检出端口" 'metadata_has_port 55337'
assert_eval_false "写记录后 port_available 拒绝该端口" 'port_available 55337'
json_delete_record "${NODES_FILE}" "nport"
assert_eval_false "删记录后快照即时释放端口" 'metadata_has_port 55337'
assert_eval_true "删记录后 port_available 放行" 'port_available 55337'

# Reality listener 渲染直接消费 node_meta 的 uuid/private_key/short_id
tmpcfg="$(mktemp "${TEST_ROOT}/cfg.XXXXXX")"
render_inbound_for_tag n1 >"${tmpcfg}" 2>/dev/null
assert_eval_true "Reality listener 用 node_meta 的 uuid/private_key" 'grep -qE "uuid: .uuid-1111." "${tmpcfg}" && grep -qE "private-key: .priv_test." "${tmpcfg}" && grep -qE "reality-config:" "${tmpcfg}"'
assert_eval_true "Reality listener 端口与类型" 'grep -qE "^    port: 443$" "${tmpcfg}" && grep -qE "type: vless$" "${tmpcfg}"'
assert_eval_true "Reality short-id 写入" 'grep -qE "short-id:" "${tmpcfg}" && grep -qE "abcd" "${tmpcfg}"'
rm -f "${tmpcfg}"

# 3.1：multi short_id——逗号分隔渲染为 short-id 数组，非法项被过滤
json_set_record "${NODES_FILE}" "nmulti" '{"protocol":"vless-reality","name":"Multi","port":443,"public_key":"pbk_x","short_id":"ab01,cd02,ef03"}'
json_set_record "${SECRETS_FILE}" "nmulti" '{"uuid":"u-1","private_key":"pk_x"}'
tmpcfg="$(mktemp "${TEST_ROOT}/cfg.XXXXXX")"
render_inbound_for_tag nmulti >"${tmpcfg}" 2>/dev/null
assert_eval_true "multi short_id 渲染为数组" 'grep -qE "ab01" "${tmpcfg}" && grep -qE "cd02" "${tmpcfg}" && grep -qE "ef03" "${tmpcfg}"'
rm -f "${tmpcfg}"
assert_eval_true "resolve_short_ids 过滤非法项(保持大小写规范)" '[ "$(resolve_short_ids "AB01,xyz,cd0,EF02")" = "ab01,ef02" ]'
assert_eval_false "resolve_short_ids 全非法返回失败" 'resolve_short_ids "zz,123,x0"'
assert_eval_false "resolve_short_ids 空返回失败" 'resolve_short_ids ""'
json_delete_record "${NODES_FILE}" "nmulti"
json_delete_record "${SECRETS_FILE}" "nmulti"

# 9.5：多源探测响应归一化（裸 IP / 文本 / JSON 字段）
assert_eq "extract_public_ip 裸 IP 直通" "1.2.3.4" "$(extract_public_ip "  1.2.3.4  ")"
assert_eq "extract_public_ip 文本含 IP" "8.8.4.4" "$(extract_public_ip "当前 IP：8.8.4.4 来自于：公网")"
assert_eq "extract_public_ip JSON data 字段" "1.1.1.1" "$(extract_public_ip '{"ip":"1.1.1.1","detail":"x"}')"
assert_eval_false "extract_public_ip 拒绝保留地址" 'extract_public_ip "203.0.113.9"'
assert_eval_false "extract_public_ip 无 IP 返回失败" 'extract_public_ip "no ip here"'

# 1.2：clash_api 开关/端口/secret 持久化
assert_eval_true "clash_api 默认开启" 'clash_api_enabled'
assert_eval_false "clash_api=0 关闭" 'clash_api=0 clash_api_enabled'
assert_eval_false "clash_api=off 关闭" 'clash_api=off clash_api_enabled'
assert_eq "clash_api_port 默认 19990" "19990" "$(clash_api_port)"
assert_eq "clash_api_port 非法回退默认" "19990" "$(clash_api_port=abc clash_api_port)"
assert_eval_true "clash_api_secret 生成并持久化" '
  s1="$(ensure_clash_api_secret)"
  s2="$(ensure_clash_api_secret)"
  [ -n "$s1" ] && [ "$s1" = "$s2" ] && [ "$(get_setting clash_api_secret)" = "$s1" ] && [ "${#s1}" -ge 16 ]'
# 1.2：clash_api 关闭时 render_config 不产 external-controller，开启时含之
assert_eval_true "clash_api e2e: off 态 config 无 external-controller" 'clash_api=off render_config; ! grep -qE "^external-controller:" "${CONFIG_FILE}"'
assert_eval_true "clash_api e2e: 默认态 config 含 external-controller + secret" 'clash_api="" render_config; grep -qE "^external-controller: .127.0.0.1:" "${CONFIG_FILE}" && grep -qE "^secret:" "${CONFIG_FILE}"'

# --- 分享链接 ---
assert_eval_true "Reality 链接含 reality 参数" 'build_share_link n1 | grep -q "security=reality"'
assert_eval_true "Reality 链接含缓存公网 IP" 'build_share_link n1 | grep -q "8.8.8.8:443"'

json_set_record "${NODES_FILE}" "n2" '{"protocol":"hy2","name":"Hysteria2","port":11443,"tls_server":"www.bing.com","certificate_mode":"self-signed"}'
json_set_record "${SECRETS_FILE}" "n2" '{"password":"pw123"}'
assert_eval_true "hy2 自签无指纹时回退 insecure=1" 'build_share_link n2 | grep -q "insecure=1"'

# 9.3：node_meta_bulk —— 批量输出各节点 tag/protocol/port/argo_mode（TSV）
# 5.2：UDP 探活协议识别与节点计数（纯函数；ss/netstat 存在时测端口绑定回退语义）
assert_eval_true "node_meta_bulk 覆盖 n1/n2" 'c="$(node_meta_bulk)"; printf %s "$c" | grep -q "n1.vless-reality.443." && printf %s "$c" | grep -q "n2.hy2.11443."'
# F-09：node_meta_bulk 输出 4 列(key/protocol/port/argo_mode)，消费端 read 必须用占位列
# 吸收多余字段，否则尾列拼接进 protocol/mode/port——token 节点会被当临时隧道重启
json_set_record "${NODES_FILE}" "n_argo" '{"protocol":"vless-argo","name":"Argo","port":54433,"argo_mode":"token","endpoint_domain":"ex.example.com"}'
json_set_record "${SECRETS_FILE}" "n_argo" '{"uuid":"u","argo_token":"tok123"}'
assert_eval_true "node_meta_bulk 4列: argo_mode=token 可达" 'node_meta_bulk | grep -q $'"'"'n_argo\tvless-argo\t54433\ttoken'"'"''
assert_eval_true "restart_all_argo_nodes 解析 protocol=vless-argo(占位列吸收尾列)" '
  hit=""
  while IFS=$'"'"'\t'"'"' read -r tag protocol _port _argo; do [ "${protocol}" = "vless-argo" ] && hit="${tag}"; done < <(node_meta_bulk)
  [ "${hit}" = "n_argo" ]'
assert_eval_true "watchdog 4列解析 mode=token(port 不污染 mode)" '
  got=""
  while IFS=$'"'"'\t'"'"' read -r tag protocol _port mode; do [ "${tag}" = "n_argo" ] && got="${mode}"; done < <(node_meta_bulk)
  [ "${got}" = "token" ]'
assert_eval_true "verify_data_plane_ready 解析 port=54433(argo_mode 不污染 port)" '
  got=""
  while IFS=$'"'"'\t'"'"' read -r tag protocol port _argo; do [ "${tag}" = "n_argo" ] && got="${port}"; done < <(node_meta_bulk)
  [ "${got}" = "54433" ]'
json_delete_record "${NODES_FILE}" "n_argo"
json_delete_record "${SECRETS_FILE}" "n_argo"
assert_eval_true "udp_probeable_protocol hy2 识别" 'udp_probeable_protocol hy2'
assert_eval_true "udp_probeable_protocol tuic-v5 识别" 'udp_probeable_protocol tuic-v5'
assert_eval_false "udp_probeable_protocol 非UDP 拒绝" 'udp_probeable_protocol vless-reality'
assert_eval_true "udp_node_count 含 n2(hy2)" '[ "$(udp_node_count)" -ge 1 ]'
if command_exists ss || command_exists netstat; then
  assert_eval_false "udp_port_binding_alive 未占用端口为假" 'udp_port_binding_alive 55338'
else
  printf '[提示] 无 ss/netstat：跳过 udp_port_binding_alive 端口级断言\n' >&2
fi

json_set_record "${NODES_FILE}" "n2b" '{"protocol":"hy2","name":"Hysteria2-Pin","port":11444,"tls_server":"www.bing.com","certificate_mode":"self-signed","certificate_path":"cert"}'
json_set_record "${SECRETS_FILE}" "n2b" '{"password":"pw123"}'
# 为 n2b 生成真实自签证书供指纹提取
pin_pair="$(ensure_tls_material tag_pin www.bing.com)"
jq --arg p "${pin_pair%|*}" '.n2b.certificate_path = $p' "${NODES_FILE}" >"${NODES_FILE}.tmp" && mv "${NODES_FILE}.tmp" "${NODES_FILE}"
assert_eval_true "hy2 自签有证书时输出 pinSHA256" 'build_share_link n2b | grep -q "pinSHA256=[0-9a-f]\{64\}"'
assert_eval_false "hy2 pin 链接不再含 insecure" 'build_share_link n2b | grep -q "insecure=1"'
assert_eval_true "cert_fingerprint 输出 64 位 hex" 'fp="$(cert_fingerprint "${pin_pair%|*}")"; [[ "${fp}" =~ ^[0-9a-f]{64}$ ]]'

json_set_record "${NODES_FILE}" "n3" '{"protocol":"socks5","name":"SOCKS5","port":1080,"username":"user"}'
json_set_record "${SECRETS_FILE}" "n3" '{"password":"pw456"}'
assert_eval_true "socks5 链接含用户名密码" 'build_share_link n3 | grep -q "user:pw456@"'

# --- 链接参数编码与域名校验（审查 F-09） ---
assert_eq "批量 URI 编码保留以横杠开头的字段" $'a%26b.com\n%2Fp\n--arg-test' "$(url_encode_many 'a&b.com' /p --arg-test)"
assert_eq "jq 1.5 逐项 URI 编码回退" $'a%26b.com\n%2Fp\n--arg-test' "$(
  _jq_real="$(type -P jq)"
  jq() {
    if [[ "$1" == "--version" ]]; then
      printf '%s\n' 'jq-1.5'
    else
      "$_jq_real" "$@"
    fi
  }
  url_encode_many 'a&b.com' /p --arg-test
)"
json_set_record "${NODES_FILE}" "n9" '{"protocol":"vless-ws-tls","name":"EN&X","port":443,"preferred_domain":"cdn.example.com","host_domain":"a&b.com","ws_path":"/p","certificate_mode":"custom"}'
json_set_record "${SECRETS_FILE}" "n9" '{"uuid":"u9"}'
assert_eval_true "特殊字符 host 被编码" 'build_share_link n9 | grep -q "sni=a%26b.com"'
assert_eval_true "特殊字符 name 被编码" 'build_share_link n9 | grep -q "EN%26X"'
json_set_record "${NODES_FILE}" "nargo" '{"protocol":"vless-argo","name":"A","port":8001,"preferred_domain":"saas.sin.fan","ws_path":"/w","endpoint_domain":""}'
json_set_record "${SECRETS_FILE}" "nargo" '{"uuid":"ua"}'
assert_eq "空 endpoint 不生成失效链接" "" "$(build_share_link nargo)"
assert_eval_true "is_safe_domain 合法域名" 'is_safe_domain cdn.example.com'
assert_eval_true "is_safe_domain IPv6" 'is_safe_domain 2001:db8::1'
assert_eval_false "is_safe_domain 含空格" 'is_safe_domain "a b.com"'
assert_eval_false "is_safe_domain 含 &" 'is_safe_domain "a&b.com"'
assert_eval_false "is_safe_domain 空值" 'is_safe_domain ""'

# --- IPv6 authority 生成（审查 F-05）：必须先 wrap_host 加括号、再编码 query 字段 ---
json_set_record "${NODES_FILE}" "n6ws" '{"protocol":"vless-ws-tls","name":"IPv6WS","port":443,"preferred_domain":"2001:db8::1","host_domain":"t.example.com","ws_path":"/p","certificate_mode":"custom","ws_mode":"cdn"}'
json_set_record "${SECRETS_FILE}" "n6ws" '{"uuid":"u6ws"}'
assert_eval_true "IPv6 WS(CDN) authority 加括号（不被 url_encode）" 'build_share_link n6ws | grep -q "@\[2001:db8::1\]:443"'
assert_eval_false "IPv6 WS(CDN) authority 不做 %5B 编码" 'build_share_link n6ws | grep -q "%5B2001"'
json_set_record "${NODES_FILE}" "n6a" '{"protocol":"vless-argo","name":"A6","port":443,"preferred_domain":"2001:db8::99","ws_path":"/w","endpoint_domain":"demo.trycloudflare.com"}'
json_set_record "${SECRETS_FILE}" "n6a" '{"uuid":"u6a"}'
assert_eval_true "IPv6 Argo authority 加括号" 'build_share_link n6a | grep -q "@\[2001:db8::99\]:443"'
json_set_record "${NODES_FILE}" "n6d" '{"protocol":"vless-ws-tls","name":"Domain","port":443,"preferred_domain":"cdn.example.com","host_domain":"h.example.com","ws_path":"/p","certificate_mode":"custom","ws_mode":"cdn"}'
json_set_record "${SECRETS_FILE}" "n6d" '{"uuid":"u6d"}'
assert_eval_true "域名 WS(CDN) authority 不受影响" 'build_share_link n6d | grep -q "@cdn.example.com:443"'
# WS-TLS 直连与 CDN 中转双模式（v0.2.22）：
json_set_record "${NODES_FILE}" "nws-direct" '{"protocol":"vless-ws-tls","name":"WS-Direct","port":20835,"host_domain":"ws.example.com","ws_path":"/p","certificate_mode":"self-signed","ws_mode":"direct"}'
json_set_record "${SECRETS_FILE}" "nws-direct" '{"uuid":"uwsd"}'
assert_eval_true "WS 直连 authority 用服务器 IP" 'build_share_link nws-direct | grep -q "@8.8.8.8:20835"'
assert_eval_true "WS 直连 sni/host 用 WS Host 域名" 'build_share_link nws-direct | grep -q "sni=ws.example.com&type=ws&host=ws.example.com"'
assert_eval_true "WS 直连自签无证书时回退 allowInsecure=1" 'build_share_link nws-direct | grep -q "allowInsecure=1"'
assert_eval_true "WS 直连 allowInsecure 在 query 段（位于 # 之前）" 'build_share_link nws-direct | grep -q "&allowInsecure=1#WS-Direct$"'
assert_eval_true "WS 直连链接 fragment 唯一（仅 1 个 #）" 'l="$(build_share_link nws-direct)"; [ -n "${l#*#}" ] && [[ "${l#*#}" != *"#"* ]]'
json_set_record "${NODES_FILE}" "nws-pin" '{"protocol":"vless-ws-tls","name":"WS-Pin","port":20835,"host_domain":"ws.example.com","ws_path":"/p","certificate_mode":"self-signed","ws_mode":"direct"}'
json_set_record "${SECRETS_FILE}" "nws-pin" '{"uuid":"uwsp"}'
ws_pin_pair="$(ensure_tls_material tag_wspin ws.example.com)"
json_set_field "${NODES_FILE}" "nws-pin" "certificate_path" "${ws_pin_pair%|*}"
assert_eval_true "WS 自签有证书时输出 pcs=pinnedPeerCertSha256" 'build_share_link nws-pin | grep -q "pcs=[0-9a-f]\{64\}"'
assert_eval_true "WS pcs 在 query 段且 fragment 唯一" 'build_share_link nws-pin | grep -q "&pcs=[0-9a-f]\{64\}#WS-Pin$"'
assert_eval_false "WS pcs 链接不再含 allowInsecure" 'build_share_link nws-pin | grep -q "allowInsecure=1"'
json_set_record "${NODES_FILE}" "nws-cdn" '{"protocol":"vless-ws-tls","name":"WS-CDN","port":20835,"preferred_domain":"cdn.example.com","host_domain":"ws.example.com","ws_path":"/p","certificate_mode":"custom","ws_mode":"cdn","cdn_port":8443}'
json_set_record "${SECRETS_FILE}" "nws-cdn" '{"uuid":"uwsc"}'
assert_eval_true "WS CDN authority 用优选域名+CDN 端口" 'build_share_link nws-cdn | grep -q "@cdn.example.com:8443"'
assert_eval_true "WS CDN sni/host 用优选域名" 'build_share_link nws-cdn | grep -q "sni=cdn.example.com&type=ws&host=cdn.example.com"'
# WS CDN + 自签证书：不得输出 pcs（CDN 模式下客户端面对前置 CDN 的公开证书，固定源站自签指纹必然失败）
json_set_record "${NODES_FILE}" "nws-cdn-pin" '{"protocol":"vless-ws-tls","name":"WS-CDN-Pin","port":20835,"preferred_domain":"cdn.example.com","host_domain":"ws.example.com","ws_path":"/p","certificate_mode":"self-signed","ws_mode":"cdn","cdn_port":8443}'
json_set_record "${SECRETS_FILE}" "nws-cdn-pin" '{"uuid":"uwscp"}'
ws_cdn_pin_pair="$(ensure_tls_material tag_wscdnpin ws.example.com)"
json_set_field "${NODES_FILE}" "nws-cdn-pin" "certificate_path" "${ws_cdn_pin_pair%|*}"
assert_eval_false "WS CDN 自签证书不输出 pcs" 'build_share_link nws-cdn-pin | grep -q "pcs="'
assert_eval_false "WS CDN 自签证书不输出 allowInsecure" 'build_share_link nws-cdn-pin | grep -q "allowInsecure"'
# AnyTLS 链接格式（v0.2.22）：insecure=1 + type=tcp&headerType=none
json_set_record "${NODES_FILE}" "nanytls" '{"protocol":"anytls","name":"AnyTLS","port":20834,"tls_server":"dl.google.com","certificate_mode":"self-signed"}'
json_set_record "${SECRETS_FILE}" "nanytls" '{"password":"pwany"}'
assert_eval_true "AnyTLS 自签链接含 insecure=1" 'build_share_link nanytls | grep -q "insecure=1"'
assert_eval_true "AnyTLS 链接含 type=tcp&headerType=none" 'build_share_link nanytls | grep -q "type=tcp&headerType=none"'
assert_eval_false "AnyTLS 自签链接不再含 allowInsecure" 'build_share_link nanytls | grep -q "allowInsecure"'
json_set_record "${NODES_FILE}" "nanytls-custom" '{"protocol":"anytls","name":"AnyTLS-C","port":20834,"tls_server":"trust.example.com","certificate_mode":"custom"}'
json_set_record "${SECRETS_FILE}" "nanytls-custom" '{"password":"pwanyb"}'
assert_eval_false "AnyTLS 受信证书链接不含 insecure" 'build_share_link nanytls-custom | grep -q "insecure"'
assert_eval_true "AnyTLS 受信证书链接保留 type=tcp" 'build_share_link nanytls-custom | grep -q "type=tcp&headerType=none"'
assert_eval_true "anytls 自签 ext 不泄漏到全局" 'unset ext; build_share_link nanytls >/dev/null; [ -z "${ext:-}" ]'

# --- fp 局部变量隔离（Bug #5）：hy2 自签时 fp 不得泄漏到全局 ---
assert_eval_true "hy2 fp 不泄漏到全局" 'unset fp; build_share_link n2b >/dev/null; [ -z "${fp:-}" ]'

# --- PID 文件严格校验（审查 F-03） ---
printf 'abc\n' >"${RUNTIME_DIR}/bad.pid"
assert_eval_false "非数字 PID 被拒绝" 'read_pid_file "${RUNTIME_DIR}/bad.pid"'
printf ' 42 \n' >"${RUNTIME_DIR}/ws.pid"
assert_eq "PID 去除空白" "42" "$(read_pid_file "${RUNTIME_DIR}/ws.pid")"
rm -f "${RUNTIME_DIR}/bad.pid" "${RUNTIME_DIR}/ws.pid"

# --- PID→二进制身份校验（审查 F-01）：错误二进制不得判为存活的服务实例 ---
assert_eval_false "pid_matches_binary_or_alive 拒绝身份不符进程" 'pid_matches_binary_or_alive $$ /nonexistent/mm-other-binary'
# 回归：in-place 升级后旧进程 /proc/PID/exe 带 " (deleted)" 后缀仍应判定为"我们的实例"
# （否则 kill_pid_file 会跳过终止，导致旧进程残留与新实例并存）。
# Native executable avoids renamed BusyBox/coreutils multicall dispatch.
if [ -d /proc ] && _pb_cc="$(command -v cc)"; then
  _pb="${TEST_ROOT}/.pidbin"
  cat >"${TEST_ROOT}/pidbin.c" <<'C'
#include <unistd.h>
int main(void) { sleep(30); return 0; }
C
  "$_pb_cc" -Wall -Wextra -Werror -O2 -o "$_pb" "${TEST_ROOT}/pidbin.c"
  "$_pb" &
  _pb_pid=$!
  _pb_ready=0
  for _pb_attempt in {1..50}; do
    if [ "$(readlink "/proc/${_pb_pid}/exe" 2>/dev/null || true)" = "$_pb" ]; then _pb_ready=1; break; fi
    sleep 0.02
  done
  rm -f "$_pb"
  if [ "$_pb_ready" = 1 ] && [[ "$(readlink "/proc/${_pb_pid}/exe" 2>/dev/null || true)" == *" (deleted)"* ]]; then
    assert_eval_true "native deleted exe identity" 'pid_matches_binary "$_pb_pid" "$_pb"'
    assert_eval_true "native deleted exe identity or alive" 'pid_matches_binary_or_alive "$_pb_pid" "$_pb"'
  else
    FAIL=$((FAIL + 2))
    printf 'FAIL: native deleted executable not observable (2 assertions)\n' >&2
  fi
  kill "$_pb_pid" 2>/dev/null || true
  wait "$_pb_pid" 2>/dev/null || true
else
  printf 'SKIP2: deleted-executable assertions require cc and Linux /proc\n'
fi

# Alpine gcompat/ELF loader：/proc/PID/exe 指向加载器时需按 argv 认出真实二进制。
if command -v sleep >/dev/null 2>&1; then
  _sleep_bin="$(command -v sleep)"
  for _cand in /lib/ld-musl-*.so.1 /lib/ld-linux-*.so* /lib64/ld-linux-*.so* /usr/lib/*-linux-gnu/ld-linux-*.so*; do
    [ -x "${_cand}" ] || continue
    "${_cand}" "${_sleep_bin}" 20 &
    _ld_pid=$!
    sleep 0.3
    if kill -0 "${_ld_pid}" 2>/dev/null && [[ "$(readlink "/proc/${_ld_pid}/exe" 2>/dev/null || true)" == *ld-*.so* ]]; then
      assert_eval_true "pid_matches_binary 识别 ELF 加载器启动的程序" 'pid_matches_binary "'"${_ld_pid}"'" "'"${_sleep_bin}"'"'
      assert_eval_false "pid_matches_binary 加载器场景仍拒绝无关程序" 'pid_matches_binary "'"${_ld_pid}"'" "/nonexistent/other-binary"'
      kill "${_ld_pid}" 2>/dev/null || true
      break
    fi
    kill "${_ld_pid}" 2>/dev/null || true
    wait "${_ld_pid}" 2>/dev/null || true
  done
fi

# --- 自签证书与回退逻辑 ---
assert_eval_true "ensure_tls_material 生成证书" 'pair="$(ensure_tls_material tag_tls www.bing.com)"; [ -f "${pair%|*}" ] && [ -f "${pair#*|}" ]'
# 9.4：优先 ECDSA P-256；OpenSSL 不支持 EC 的环境回退 RSA-2048
if openssl ecparam -name prime256v1 -check >/dev/null 2>&1; then
  assert_eval_true "自签证书优先 ECDSA P-256" 'openssl x509 -in "${CERT_DIR}/tag_tls.crt" -noout -text 2>/dev/null | grep -q "prime256v1"'
else
  assert_eval_true "无 EC 支持时回退 RSA-2048" 'openssl x509 -in "${CERT_DIR}/tag_tls.crt" -noout -text 2>/dev/null | grep -qE "rsaEncryption|RSA Public Key"'
fi
assert_eval_true "自签证书含 SAN(DNS)" 'openssl x509 -in "${CERT_DIR}/tag_tls.crt" -noout -ext subjectAltName 2>/dev/null | grep -q "www.bing.com"'
# 9.2：证书指纹进程级缓存（同证书重复计算幂等）
assert_eval_true "cert_fingerprint 输出 64 位 hex" 'fp="$(cert_fingerprint "${CERT_DIR}/tag_tls.crt")"; [[ "${fp}" =~ ^[0-9a-f]{64}$ ]]'
assert_eval_true "cert_fingerprint 缓存命中幂等" '
  out="$(
    cert_fingerprint "${CERT_DIR}/tag_tls.crt" >/dev/null
    cert_fingerprint "${CERT_DIR}/tag_tls.crt" >/dev/null
    printf "%s" "${#CERT_FP_CACHE[@]}"
  )"
  [ "${out}" -ge 1 ]'
assert_eval_true "auto_cert_bundle 默认自签" 'auto_cert_bundle t_auto www.bing.com | grep -q "^self-signed|"'
assert_eval_false "auto_cert_bundle custom 缺路径拒绝" '( unset cert_path key_path; cert=custom; auto_cert_bundle t_c www.bing.com )'
# 回归：cert_path/key_path 环境变量不再被局部变量遮蔽
cpair="$(ensure_tls_material certsrc www.bing.com)"
export cert=custom
export cert_path="${cpair%|*}"
export key_path="${cpair#*|}"
assert_eval_true "custom 证书经环境变量正确导入" 'auto_cert_bundle ctest2 www.bing.com | grep -q "^custom|"'
unset cert cert_path key_path
# v1.2.5：cert_b64/key_b64 直接粘贴 PEM 内容（base64）导入
# shellcheck disable=SC2034 # 结果在下方 assert_eval_true 的 eval 字符串内消费
b64pair="$(ensure_tls_material certb64 www.bing.com)"
assert_eval_true "cert_b64/key_b64 内容导入为 custom" 'export cert=custom cert_b64="$(base64 -w0 <"${b64pair%|*}")" key_b64="$(base64 -w0 <"${b64pair#*|}")"; auto_cert_bundle ctest3 www.bing.com | grep -q "^custom|"'
unset cert cert_b64 key_b64
assert_eval_false "cert_b64 缺 key_b64 拒绝" '( export cert=custom cert_b64="QUJD"; unset key_b64; auto_cert_bundle t_b64miss www.bing.com )'
unset cert cert_b64

# --- 状态备份与恢复（含证书，审查 F-02/F-09） ---
wipe_records
json_set_record "${NODES_FILE}" "bk" '{"protocol":"socks5","name":"BK","port":1234,"username":"u"}'
json_set_record "${SECRETS_FILE}" "bk" '{"password":"p"}'
mkdir -p "${CERT_DIR}" && printf 'CERT' >"${CERT_DIR}/bk.crt" && printf 'KEY' >"${CERT_DIR}/bk.key"
# shellcheck disable=SC2034 # 结果在下方 assert_eval_true 的 eval 字符串内消费
bkp_dir="$(backup_state)"
assert_eval_true "备份目录名唯一（进程+随机后缀, 审查 F-09）" '[[ "${bkp_dir}" =~ [0-9]{8}-[0-9]{6}-[0-9]+-[A-Za-z0-9]+$ ]]'
assert_eval_true "备份含证书文件（审查 F-02）" '[ -f "${bkp_dir}/certs/bk.crt" ] && [ -f "${bkp_dir}/certs/bk.key" ]'
wipe_records
assert_eq "清空后节点为 0" "0" "$(jq length "${NODES_FILE}")"
restore_latest_backup
assert_eq "备份恢复节点" "1" "$(jq length "${NODES_FILE}")"
assert_eval_true "恢复过程一并还原证书（审查 F-02）" '[ -f "${CERT_DIR}/bk.crt" ] && [ -f "${CERT_DIR}/bk.key" ]'
rm -f "${CERT_DIR}/bk.crt" "${CERT_DIR}/bk.key"

# --- 崩溃对账 ---
wipe_records
json_set_record "${NODES_FILE}" "pair1" '{"protocol":"hy2"}'
json_set_record "${SECRETS_FILE}" "pair1" '{"password":"y"}'
json_set_record "${NODES_FILE}" "orphan1" '{"protocol":"socks5"}'
json_set_record "${SECRETS_FILE}" "orphan2" '{"password":"x"}'
reconcile_state
assert_eq "对账后孤儿节点已清除" "1" "$(jq length "${NODES_FILE}")"
assert_eq "对账后孤儿密钥已清除" "1" "$(jq length "${SECRETS_FILE}")"

# --- 全局设置 ---
assert_eq "get_setting 默认 ip_version" "4" "$(get_setting ip_version 4)"
set_setting "ip_version" "6"
assert_eq "set_setting 回读" "6" "$(get_setting ip_version 4)"
set_setting "ip_version" "auto"
assert_eq "set_setting auto" "auto" "$(get_setting ip_version 4)"
assert_eq "settings.json 权限 600" "600" "$(stat -c %a "${SETTING_FILE}")"

# --- wipe_records ---
wipe_records
assert_eq "wipe_records 清空 nodes" "0" "$(jq length "${NODES_FILE}")"
assert_eq "wipe_records 清空 secrets" "0" "$(jq length "${SECRETS_FILE}")"

# --- 日志轮转 ---
big_file="${TEST_ROOT}/big.log"
head -c 1048576 /dev/zero >>"${big_file}"
LOG_ROTATE_SIZE_MB=1 rotate_log_file "${big_file}"
assert_eval_true "rotate_log_file 产生轮转文件" '[ -f "${big_file}.1" ]'

# --- v0.2.17：GOMEMLIMIT 计算 / DoH 域名确认 / 多源下载 ---
assert_eval_true "compute_go_mem_limit_mb 输出正整数" 'v="$(compute_go_mem_limit_mb)"; [[ "${v}" =~ ^[0-9]+$ ]] && [ "${v}" -gt 0 ]'
assert_eval_true "compute_go_mem_limit_mb 不接受超容量地板" 'v="$(MM_GOMEM_FLOOR_MB=9999 compute_go_mem_limit_mb)"; [ "$v" -gt 0 ] && [ "$v" -lt 9999 ]'
assert_eval_true "go_mem_limit_value 带 MiB 后缀" 'v="$(go_mem_limit_value)"; [ -z "${v}" ] || [[ "${v}" =~ ^[0-9]+MiB$ ]]'
assert_eval_true "argo_domain_resolvable 公网域名可解析" 'argo_domain_resolvable cloudflare.com'
# 拒绝性断言仅在 DoH 可达环境执行：双源均不可达时函数按设计 fail-open 放行
if curl -fsS --max-time 5 -H 'accept: application/dns-json' "https://1.1.1.1/dns-query?name=cloudflare.com.&type=A" >/dev/null 2>&1; then
  assert_eval_false "argo_domain_resolvable 无效域名拒绝" 'argo_domain_resolvable "nonexistent-mm-test.invalid"'
else
  PASS=$((PASS + 1))
  printf 'SKIP (DoH 不可达，fail-open 路径): argo_domain_resolvable 无效域名拒绝
' >&2
fi
assert_eval_false "download_file_multi 全部源失败返回非零" 'download_file_multi "${TEST_ROOT}/dl.out" "https://mm.invalid/nonexist-a" "https://mm.invalid/nonexist-b"'

# --- CLI 用法输出 ---
assert_eval_true "print_cli_usage 可执行" 'print_cli_usage | grep -q "用法"'

# --- auto_add_vless_ws_tls 记录 ws_mode/cdn_port/cdn_sni（v0.2.22 / v0.3.0） ---
ENV_NAME=Sm ENV_UUID=22222222-3333-4444-5555-666666666666 ENV_CDN_HOST=cdn.example.com ENV_WS_HOST=ws.example.com ENV_WS_MODE=cdn ENV_CDN_PORT=8443 auto_add_vless_ws_tls 20837
assert_eval_true "ws_mode=cdn 与 cdn_port 写入节点记录" 'jq -e "to_entries[] | select(.value.protocol == \"vless-ws-tls\" and .value.port == 20837 and .value.ws_mode == \"cdn\" and .value.cdn_port == 8443)" "${NODES_FILE}" >/dev/null'
assert_eval_true "cdn_sni 未显式设置时默认同连接地址" 'jq -e "to_entries[] | select(.value.port == 20837 and .value.cdn_sni == \"cdn.example.com\")" "${NODES_FILE}" >/dev/null'
# v0.3.0：ws_cdn 专用前缀优先于共享与旧名
ENV_NAME=Sm2 ENV_WS_CDN_VLESS_CF_HOST=per-proto.example.com ENV_WS_CDN_VLESS_CF_PT=2096 ENV_WS_CDN_SNI=shared-sni.example.com ENV_WS_MODE=cdn auto_add_vless_ws_tls 20838
assert_eval_true "ws_cdn_vless_* 覆盖共享/旧名值" 'jq -e "to_entries[] | select(.value.port == 20838 and .value.preferred_domain == \"per-proto.example.com\" and .value.cdn_port == 2096 and .value.cdn_sni == \"shared-sni.example.com\")" "${NODES_FILE}" >/dev/null'

# --- v0.3.3：Argo 独立优选域名/端口（argo_cdn_host/argo_cdn_port 独立于 WS-CDN） ---
ENV_NAME=Ar1 ENV_ARGO_CDN_HOST=argo.example.com ENV_ARGO_CDN_PORT=2053 auto_add_vless_argo 8002
assert_eval_true "argo_cdn_host/argo_cdn_port 写入节点记录" 'jq -e "to_entries[] | select(.value.protocol == \"vless-argo\" and .value.port == 8002 and .value.preferred_domain == \"argo.example.com\" and .value.cdn_port == 2053)" "${NODES_FILE}" >/dev/null'
ENV_ARGO_CDN_HOST="" ENV_CDN_HOST="fallback.example.com" auto_add_vless_argo 8003
assert_eval_true "argo_cdn 未设置时回退 cdn_host" 'jq -e "to_entries[] | select(.value.port == 8003 and .value.preferred_domain == \"fallback.example.com\" and .value.cdn_port == 443)" "${NODES_FILE}" >/dev/null'
json_set_record "${NODES_FILE}" "nargo-cdn" '{"protocol":"vless-argo","name":"ArgoCDN","port":8001,"preferred_domain":"argo.example.com","cdn_port":2053,"ws_path":"/w","endpoint_domain":"demo.trycloudflare.com"}'
json_set_record "${SECRETS_FILE}" "nargo-cdn" '{"uuid":"uac"}'
assert_eval_true "Argo 链接使用 argo_cdn_port" 'build_share_link nargo-cdn | grep -q "@argo.example.com:2053"'
assert_eval_false "Argo 链接不再硬编码 443" 'build_share_link nargo-cdn | grep -q "443?encryption"'

# TLS renderer fixtures use one real managed certificate/key pair.
_smoke_pair="$(ensure_tls_material fixture www.bing.com)"
SMOKE_TLS_CERT="${_smoke_pair%%|*}"
SMOKE_TLS_KEY="${_smoke_pair#*|}"
# --- v0.3.0：CDN 模式 cdn_sni 编号或回退连接地址链接生成（审查 ws_cdn 设计） ---
json_set_record "${NODES_FILE}" "nws-cdn2" '{"protocol":"vless-ws-tls","name":"WS-CDN2","port":20835,"preferred_domain":"cdn.example.com","host_domain":"ws.example.com","ws_path":"/p","certificate_mode":"custom","ws_mode":"cdn","cdn_port":8443,"cdn_sni":"origin.example.com"}'
json_set_field "${NODES_FILE}" "nws-cdn2" certificate_path "${SMOKE_TLS_CERT}"
json_set_field "${NODES_FILE}" "nws-cdn2" key_path "${SMOKE_TLS_KEY}"
json_set_record "${SECRETS_FILE}" "nws-cdn2" '{"uuid":"uwsc2"}'
assert_eval_true "WS CDN 连接地址用优选域名、SNI/Host 用 cdn_sni" 'build_share_link nws-cdn2 | grep -q "@cdn.example.com:8443?encryption=none&security=tls&sni=origin.example.com&type=ws&host=origin.example.com"'
json_set_record "${NODES_FILE}" "nws-cdn0" '{"protocol":"vless-ws-tls","name":"WS-CDN0","port":20835,"preferred_domain":"cdn.example.com","host_domain":"ws.example.com","ws_path":"/p","certificate_mode":"custom","ws_mode":"cdn","cdn_port":8443}'
json_set_field "${NODES_FILE}" "nws-cdn0" certificate_path "${SMOKE_TLS_CERT}"
json_set_field "${NODES_FILE}" "nws-cdn0" key_path "${SMOKE_TLS_KEY}"
json_set_record "${SECRETS_FILE}" "nws-cdn0" '{"uuid":"uwsc0"}'
assert_eval_true "WS CDN 无 cdn_sni 时回退连接地址" 'build_share_link nws-cdn0 | grep -q "sni=cdn.example.com&type=ws&host=cdn.example.com"'

# --- v1.1.0：性能/稳定性（TCP Fast Open / HY2 不限速 / GOGC / 退避 / 探活） ---
json_set_record "${NODES_FILE}" "nhyu" '{"protocol":"hy2","name":"HY2-UNLIM","port":11445,"tls_server":"www.bing.com","certificate_mode":"self-signed"}'
json_set_field "${NODES_FILE}" "nhyu" certificate_path "${SMOKE_TLS_CERT}"
json_set_field "${NODES_FILE}" "nhyu" key_path "${SMOKE_TLS_KEY}"
json_set_record "${SECRETS_FILE}" "nhyu" '{"password":"pw"}'
json_set_record "${NODES_FILE}" "nws-tune" '{"protocol":"vless-ws-tls","name":"WS-Tune","port":20840,"preferred_domain":"cdn.example.com","host_domain":"ws.example.com","ws_path":"/e","certificate_mode":"custom","certificate_path":"cert"}'
json_set_field "${NODES_FILE}" "nws-tune" certificate_path "${SMOKE_TLS_CERT}"
json_set_field "${NODES_FILE}" "nws-tune" key_path "${SMOKE_TLS_KEY}"
json_set_record "${SECRETS_FILE}" "nws-tune" '{"uuid":"ut"}'

# mihomo：渲染单 listener 直接校验（写 stdout，不依赖 CONFIG_FILE）
tmpcfg="$(mktemp "${TEST_ROOT}/cfg.XXXXXX")"
render_inbound_for_tag nws-tune >"${tmpcfg}" 2>/dev/null
assert_eval_true "WS-TLS listener type/ws-path/证书" 'grep -qE "type: vless$" "${tmpcfg}" && grep -qE "ws-path: .*/e" "${tmpcfg}" && grep -qE "certificate: .*fixture.crt." "${tmpcfg}"'
rm -f "${tmpcfg}"

# P1：HY2 无 up/down 字段 -> 渲染时回退默认 200 Mbps
tmpcfg="$(mktemp "${TEST_ROOT}/cfg.XXXXXX")"
render_inbound_for_tag nhyu >"${tmpcfg}" 2>/dev/null
assert_eval_true "HY2 未设置带宽时写默认 200 Mbps" 'grep -qE "up: .?200 Mbps" "${tmpcfg}" && grep -qE "down: .?200 Mbps" "${tmpcfg}"'
rm -f "${tmpcfg}"

# P1：填写带宽时仍正确写入
json_set_record "${NODES_FILE}" "nhyu" '{"protocol":"hy2","name":"HY2-UNLIM","port":11445,"tls_server":"www.bing.com","certificate_mode":"self-signed","up_mbps":400,"down_mbps":800}'
json_set_field "${NODES_FILE}" "nhyu" certificate_path "${SMOKE_TLS_CERT}"
json_set_field "${NODES_FILE}" "nhyu" key_path "${SMOKE_TLS_KEY}"
tmpcfg="$(mktemp "${TEST_ROOT}/cfg.XXXXXX")"
render_inbound_for_tag nhyu >"${tmpcfg}" 2>/dev/null
assert_eval_true "HY2 限速时写 400/800 Mbps" 'grep -qE "up: .?400 Mbps" "${tmpcfg}" && grep -qE "down: .?800 Mbps" "${tmpcfg}"'
rm -f "${tmpcfg}"

# --- B1：TUIC 使用 bbr 拥塞控制 + alpn h3，users 为 uuid:password map ---
json_set_record "${NODES_FILE}" "ntic" '{"protocol":"tuic-v5","name":"TUIC-ZRTT","port":10111,"tls_server":"www.bing.com","certificate_mode":"self-signed"}'
json_set_field "${NODES_FILE}" "ntic" certificate_path "${SMOKE_TLS_CERT}"
json_set_field "${NODES_FILE}" "ntic" key_path "${SMOKE_TLS_KEY}"
json_set_record "${SECRETS_FILE}" "ntic" '{"uuid":"uz","password":"pz"}'
tmpcfg="$(mktemp "${TEST_ROOT}/cfg.XXXXXX")"
render_inbound_for_tag ntic >"${tmpcfg}" 2>/dev/null
assert_eval_true "B1 TUIC 使用 bbr 拥塞控制" 'grep -qE "congestion-controller: bbr" "${tmpcfg}"'
assert_eval_true "B1 TUIC alpn 含 h3" 'grep -qE "h3" "${tmpcfg}"'
assert_eval_true "B1 TUIC users 为 uuid:password map" 'grep -qE "uz.*: .*pz" "${tmpcfg}"'
rm -f "${tmpcfg}"

# --- B3：全局 keep-alive（general 块，非 per-listener） ---
tmpcfg="$(mktemp "${TEST_ROOT}/cfg.XXXXXX")"
render_config >"${tmpcfg}" 2>/dev/null || true
assert_eval_true "B3 general 块含有效 keep-alive-idle" 'grep -qE "^keep-alive-idle: 120$" "${CONFIG_FILE}"'
assert_eval_true "B3 general 块含 keep-alive-interval" 'grep -qE "^keep-alive-interval: 30$" "${CONFIG_FILE}"'
rm -f "${tmpcfg}"

# --- B4/4.2：DNS 块（默认开启双源加密 DNS；dns_servers=off/none 整体关闭；
#   strategy 跟随 ip_version；非法 scheme 不渲染；h3:// 归一为 https/dns-query） ---
# 注意：env 赋值一律用“前缀+命令”形式，避免 eval 在顶层残留变量污染后续 render_config
tmpcfg="$(mktemp "${TEST_ROOT}/cfg.XXXXXX")"
assert_eval_true "B4 dns_servers 空 => 默认双源加密 DNS" '( render_dns_object ) >"${tmpcfg}"; grep -qE "^dns:" "${tmpcfg}" && grep -qF "https://1.1.1.1/dns-query" "${tmpcfg}" && grep -qF "https://dns.google/dns-query" "${tmpcfg}" && grep -qE "strategy: prefer_ipv4" "${tmpcfg}"'
assert_eval_true "B4 双源显式渲染 dns 块(含 bootstrap)" '( dns_servers="https://1.1.1.1/dns-query,https://dns.google/resolve" render_dns_object ) >"${tmpcfg}"; grep -qE "default-nameserver:" "${tmpcfg}" && grep -qE "strategy: prefer_ipv4" "${tmpcfg}"'
assert_eval_true "B4 ip_version=6 => strategy prefer_ipv6" '( ip_version=6 render_dns_object ) >"${tmpcfg}"; grep -qE "strategy: prefer_ipv6" "${tmpcfg}"'
assert_eval_true "B4 h3:// 归一为 https/dns-query + prefer-h3" '( dns_servers="h3://dns.google" render_dns_object ) >"${tmpcfg}"; grep -qE "https://dns.google/dns-query" "${tmpcfg}" && grep -qE "prefer-h3: true" "${tmpcfg}"'
assert_eval_false "B4 dns_servers=off 整体关闭" '( dns_servers=off render_dns_object )'
assert_eval_false "B4 dns_servers=none 整体关闭" '( dns_servers=none render_dns_object )'
assert_eval_false "B4 非法 scheme 不渲染" '( dns_servers="http://plain" render_dns_object )'
assert_eval_false "B4 混入非法源整体不渲染" '( dns_servers="https://1.1.1.1/dns-query,ftp://bad" render_dns_object )'
rm -f "${tmpcfg}"

# --- A2：并行端口探活（桩函数：存活端口=11111 置于最后；死端口 sleep 超时后失败） ---
assert_eval_true "A2 并行探活：存活端口在最后仍快速返回真（串行≈2s/并行≈1s）" '
  ( probe_tcp_port() { [ "$2" = "11111" ] && return 0; sleep "${3:-2}"; return 1; }
    node_meta_bulk() { printf "pa\tvless-reality\t22222\npb\tvless-reality\t22223\npc\tvless-reality\t11111\n"; }
    MM_PROBE_TIMEOUT_S=1
    SECONDS=0
    if any_node_port_alive; then rc=0; else rc=1; fi
    printf "rc=%s wall=%s" "$rc" "$SECONDS" ) | grep -qxE "rc=0 wall=[01]"
'
assert_eval_false "A2 并行探活：全部死端口快速失败" '
  ( probe_tcp_port() { sleep "${3:-2}"; return 1; }
    node_meta_bulk() { printf "pa\tvless-reality\t22222\npb\tvless-reality\t22223\n"; }
    MM_PROBE_TIMEOUT_S=1
    if any_node_port_alive; then exit 0; else exit 1; fi )
'
assert_eval_true "A2 串行回退：存活端口返回真" '
  ( probe_tcp_port() { [ "$2" = "11111" ] && return 0; sleep "${3:-2}"; return 1; }
    node_meta_bulk() { printf "pa\tvless-reality\t22222\npb\tvless-reality\t11111\n"; }
    MM_PROBE_PARALLEL=0
    if any_node_port_alive; then exit 0; else exit 1; fi )
'

# v1.2.4：CDN 模式采用 CF 证书方案（Full/Full-Strict 回源）——源站仅渲染 TLS WS inbound（wspt 统一单端口），
# 旧 ws_cdn_origin_port（明文 HTTP 回源）已废弃：即使节点记录里残留该字段也忽略，不再追加明文 inbound。
json_set_record "${NODES_FILE}" "nws-cdnextra" '{"protocol":"vless-ws-tls","name":"WS-CDNX","port":20844,"preferred_domain":"cdn.example.com","host_domain":"ws.example.com","ws_path":"/x","certificate_mode":"custom","ws_mode":"cdn","cdn_port":443,"ws_cdn_origin_port":80}'
json_set_field "${NODES_FILE}" "nws-cdnextra" certificate_path "${SMOKE_TLS_CERT}"
json_set_field "${NODES_FILE}" "nws-cdnextra" key_path "${SMOKE_TLS_KEY}"
json_set_record "${SECRETS_FILE}" "nws-cdnextra" '{"uuid":"ux"}'
tmpcfg="$(mktemp "${TEST_ROOT}/cfg.XXXXXX")"
render_inbound_for_tag nws-cdnextra >"${tmpcfg}" 2>/dev/null
assert_eq "CDN 模式(CF证书)只渲染 1 条 TLS listener" "1" "$(grep -cE '^  - type:' "${tmpcfg}")"
assert_eval_true "CDN TLS listener 带证书且监听 wspt" 'grep -qE "^    port: 20844$" "${tmpcfg}" && grep -qE "ws-path: .*/x" "${tmpcfg}" && grep -qE "certificate:" "${tmpcfg}" && grep -qE "uuid: .ux." "${tmpcfg}"'
rm -f "${tmpcfg}"

# v1.2.4：CDN 仅 TLS inbound 时不产生端口冲突问题（单端口即 wspt 本身）
json_set_record "${NODES_FILE}" "nws-cdnconflict" '{"protocol":"vless-ws-tls","name":"WS-CDC","port":20845,"preferred_domain":"cdn.example.com","host_domain":"ws.example.com","ws_path":"/c","certificate_mode":"custom","ws_mode":"cdn","cdn_port":443,"ws_cdn_origin_port":20845}'
json_set_field "${NODES_FILE}" "nws-cdnconflict" certificate_path "${SMOKE_TLS_CERT}"
json_set_field "${NODES_FILE}" "nws-cdnconflict" key_path "${SMOKE_TLS_KEY}"
json_set_record "${SECRETS_FILE}" "nws-cdnconflict" '{"uuid":"uc"}'
tmpcfg="$(mktemp "${TEST_ROOT}/cfg.XXXXXX")"
render_inbound_for_tag nws-cdnconflict >"${tmpcfg}" 2>/dev/null
assert_eq "CDN 模式忽略残留 ws_cdn_origin_port 仍只 1 条 listener" "1" "$(grep -cE '^  - type:' "${tmpcfg}")"
rm -f "${tmpcfg}"

# v1.2.4：direct 模式不渲染 CDN 相关端口（回归，防直连被误加端口）
json_set_record "${NODES_FILE}" "nws-direct2" '{"protocol":"vless-ws-tls","name":"WS-DIR","port":20846,"preferred_domain":"cdn.example.com","host_domain":"ws.example.com","ws_path":"/d","certificate_mode":"custom","tcp_fast_open":true}'
json_set_field "${NODES_FILE}" "nws-direct2" certificate_path "${SMOKE_TLS_CERT}"
json_set_field "${NODES_FILE}" "nws-direct2" key_path "${SMOKE_TLS_KEY}"
json_set_record "${SECRETS_FILE}" "nws-direct2" '{"uuid":"ud"}'
tmpcfg="$(mktemp "${TEST_ROOT}/cfg.XXXXXX")"
render_inbound_for_tag nws-direct2 >"${tmpcfg}" 2>/dev/null
assert_eq "direct 模式只渲染 1 条 listener" "1" "$(grep -cE '^  - type:' "${tmpcfg}")"
rm -f "${tmpcfg}"

# v1.2.4：auto_add_vless_ws_tls 持久化 cdn_sni/CDN 端口，不再写 ws_cdn_origin_port
ENV_NAME=SmX ENV_UUID=33333333-4444-5555-6666-777777777777 ENV_WS_MODE=cdn ENV_CDN_HOST=cdn.example.com ENV_WS_CDN_ORIGIN_PORT=8088 auto_add_vless_ws_tls 20847
assert_eval_true "节点记录含 cdn_sni=cdn.example.com" 'jq -e "to_entries[] | select(.value.port == 20847 and .value.ws_mode == \"cdn\" and .value.cdn_sni == \"cdn.example.com\")" "${NODES_FILE}" >/dev/null'
assert_eval_false "节点记录不再含 ws_cdn_origin_port" 'jq -e "to_entries[] | select(.value.port == 20847) | .value.ws_cdn_origin_port" "${NODES_FILE}" >/dev/null'
assert_eq "退避 delay 第1次" "1" "$(argo_backoff_delay 1)"
assert_eq "退避 delay 第2次" "2" "$(argo_backoff_delay 2)"
assert_eq "退避 delay 第3次" "4" "$(argo_backoff_delay 3)"
assert_eq "退避 delay 上限30min" "1800" "$(argo_backoff_delay 20)"
assert_eq "restart_count 初始 0" "0" "$(read_restart_count ntest)"
assert_eval_true "bump_restart_count 自增" '( bump_restart_count ntest; [ "$(read_restart_count ntest)" = "1" ] )'
assert_eval_true "reset_restart_count 清零" '( reset_restart_count ntest; [ "$(read_restart_count ntest)" = "0" ] )'
rm -f "${RUNTIME_DIR}/ntest.restart_count"

# S1：端口探活纯探测函数（本机未监听某高端口 -> 失败）
assert_eval_false "probe_tcp_port 未监听端口失败" 'probe_tcp_port 127.0.0.1 65123 1'

# P2：TCP 可探活协议分类（hy2/tuic 纯 UDP 排除，避免 watchdog 误判假死）
assert_eval_true "P2 tcp_probeable_protocol reality" 'tcp_probeable_protocol vless-reality'
assert_eval_true "P2 tcp_probeable_protocol argo" 'tcp_probeable_protocol vless-argo'
assert_eval_false "P2 tcp_probeable_protocol hy2" 'tcp_probeable_protocol hy2'
assert_eval_false "P2 tcp_probeable_protocol tuic" 'tcp_probeable_protocol tuic'
assert_eval_false "P2 tcp_probeable_protocol 未知" 'tcp_probeable_protocol unknown'

# P3：就绪自检核心 await_tcp_ports（python3 起真实监听；缺失则跳过）
if command_exists python3; then
  python3 - "$TEST_ROOT/p3-ports" <<'PY' &
import socket, time, sys
socks = []
for index in range(3):
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    if index < 2:
        s.listen(128)
    socks.append(s)
with open(sys.argv[1], "w") as ready:
    ready.write(" ".join(str(s.getsockname()[1]) for s in socks) + "\n")
time.sleep(45)
PY
  _lp=$!
  for _lp_attempt in {1..200}; do
    [ -s "$TEST_ROOT/p3-ports" ] && break
    kill -0 "$_lp" 2>/dev/null || break
    sleep 0.05
  done
  if [ ! -s "$TEST_ROOT/p3-ports" ]; then
    kill "$_lp" 2>/dev/null || true
    wait "$_lp" 2>/dev/null || true
    printf 'FAIL: P3 loopback fixture did not become ready\n' >&2
    exit 1
  fi
  read -r _lp_first _lp_second _lp_closed <"$TEST_ROOT/p3-ports"
  assert_eval_true "P3 await_tcp_ports 监听中返回 0" 'await_tcp_ports 127.0.0.1 "$_lp_first $_lp_second" 2'
  assert_eval_false "P3 await_tcp_ports 未监听端口返回 1" 'await_tcp_ports 127.0.0.1 "$_lp_closed" 1'
  assert_eval_true "P3 await_tcp_ports 空端口列表返回 0" 'await_tcp_ports 127.0.0.1 "" 1'
  kill "$_lp" 2>/dev/null || true
  wait "$_lp" 2>/dev/null || true
else
  printf '[提示] 无 python3，跳过 P3 监听探活断言\n' >&2
fi

# P5：GOGC 开关 / 内存上限解析 / 网络调优开关 / 智能 buffer 档位
assert_eval_false "go_gc 默认保留垃圾回收" 'go_gc_requested'
assert_eval_true "go_gc=off 启用" '( go_gc=off; go_gc_requested )'
assert_eval_true "net_tune 默认启用" 'net_tune_requested'
assert_eval_false "net_tune=0 关闭" '( net_tune=0; net_tune_requested )'
assert_eval_true "net_tune=1 启用" '( net_tune=1; net_tune_requested )'
assert_eval_true "TCP buffer 内存档位为 1/4/8/16/32" 'case $(get_tcp_buffer_cap_mb) in 1|4|8|16|32) true;; *) false;; esac'
assert_eq "128MB 内存档位 8MB" "8" "$(NET_TUNE_MEM_KB=131072 get_tcp_buffer_cap_mb)"
assert_eq "256MB 内存档位 16MB" "16" "$(NET_TUNE_MEM_KB=262144 get_tcp_buffer_cap_mb)"
assert_eq "calculate 忽略带宽参数" "32" "$(NET_TUNE_MEM_KB=524288 calculate_net_tune_buffer_mb 100 asia)"
assert_eval_true "tcp_mem 128MB 安全公式" 'set -- $(NET_TUNE_MEM_KB=131072 manager_tcp_mem_pages); [ "$1" -eq 2048 ] && [ "$2" -eq 4096 ] && [ "$3" -eq 8192 ]'
assert_eval_true "tcp_mem 1GB 封顶 128MB" 'set -- $(NET_TUNE_MEM_KB=1048576 manager_tcp_mem_pages); [ "$3" -eq 32768 ]'
assert_eval_true "tune 不写 tcp_notsent_lowat" '! grep -q "tcp_notsent_lowat" "$BASE_DIR/lib/tune.sh"'
mkdir -p "${TEST_ROOT}/speedtest"
cat >"${TEST_ROOT}/speedtest/speedtest" <<'EOF'
#!/usr/bin/env bash
# v1.5.6：支持 -j/--format=json 的版本输出结构化 JSON，否则回退人类文本
case " $* " in
*" --format=json "*)
  printf '%s\n' '{"type":"result","ping":{"jitter":1.5,"latency":12.34,"low":11,"high":13},"download":{"bandwidth":812340000,"bytes":101542500,"elapsed":1000},"upload":{"bandwidth":37597500,"bytes":37597500,"elapsed":1000}}'
  ;;
*)
  printf '%s\n' "   Speedtest by Ookla 1.2.0"
  printf '%s\n' "Download:   812.34 Mbit/s"
  printf '%s\n' "Upload:   300.78 Mbit/s"
  printf '%s\n' "Latency:    12.34 ms"
  ;;
esac
EOF
cat >"${TEST_ROOT}/speedtest/speedtest-text" <<'EOF'
#!/usr/bin/env bash
# 老版本/无 JSON 输出：忽略 --output-type 参数，仅输出人类文本（验证文本回退解析）
printf '%s\n' "   Speedtest by Ookla 1.1.0"
printf '%s\n' "Download:   512.10 Mbit/s"
printf '%s\n' "Upload:   200.50 Mbit/s"
printf '%s\n' "Latency:    21.34 ms"
EOF
(
  cd "${TEST_ROOT}/speedtest"
  chmod +x speedtest speedtest-text
)
# 9.1：JSON 输出优先解析（bandwidth bytes/s × 8 ÷ 1e6 = Mbps；latency ms 取整）
assert_eq "Ookla 测速输出解析 Upload" "300" "$(run_speedtest "${TEST_ROOT}/speedtest/speedtest")"
assert_eq "Ookla 测速输出解析 带宽+延迟" "300 12" "$(run_speedtest_metrics "${TEST_ROOT}/speedtest/speedtest")"
# 9.1：同一次成功调用的文本输出可解析；失败调用不可触发第二次测速
assert_eq "Ookla 无JSON 回退文本 Upload" "200" "$(run_speedtest "${TEST_ROOT}/speedtest/speedtest-text")"
assert_eq "Ookla 无JSON 回退文本 带宽+延迟" "200 21" "$(run_speedtest_metrics "${TEST_ROOT}/speedtest/speedtest-text")"
assert_eval_true "Ookla 官方 speedtest 识别" 'ls -la "${TEST_ROOT}/speedtest/speedtest" >/dev/null'

# v1.2.3：net_tune 交互确认在非交互环境原样返回（保在线脚本可无人值守）
assert_eq "确认环节 非交互原样返回" "300 12" "$(NET_TUNE_SKIP_CONFIRM=1 net_tune_confirm_measurement 300 12 asia)"
assert_eq "确认环节 stdin非TTY 原样返回" "500 20" "$(net_tune_confirm_measurement 500 20 asia </dev/null)"
assert_eq "延迟推断档位 <150ms→asia" "asia" "$(infer_net_tune_region 80)"
assert_eq "延迟推断档位 >=150ms→overseas" "overseas" "$(infer_net_tune_region 200)"
assert_eq "延迟推断档位 空→asia" "asia" "$(infer_net_tune_region "")"

# --- 端到端前置：清空状态 ---
wipe_records
assert_eq "端到端前置清空" "0" "$(jq length "${NODES_FILE}")"

# ---------------------------------------------------------------------------
# 一键安装（auto_install）端到端模拟：stub mihomo 二进制，覆盖 6 种协议
# ---------------------------------------------------------------------------
# Strict Mihomo fixture is created before the first render above.

wipe_records
# Host service managers and firewall state are exercised in audit-service.sh.
# This suite checks node orchestration with a deterministic lifecycle boundary.
ensure_singbox_ready() { init_storage; }
# Keep this smoke test hermetic: service lifecycle is mocked and manager detection is forced off.
systemd_available() { return 1; }
openrc_available() { return 1; }
start_service() {
  mihomo_validate "${CONFIG_FILE}" >/dev/null || return
  printf 'started\n' >>"${MM_MIHOMO_START_LOG}"
}
stop_service() { return 0; }
stop_all_argo_nodes() { return 0; }

export vlrt=20831 wspt=20835 anypt=20834 tupt=20833 hypt=20832 socks5pt=20836
export name=HK uuid=11111111-2222-3333-4444-555555555555 passwd=testpw
export cdn_host=cdn.example.com ws_host=ws.example.com ws_path=/wspath
export vl_sni=www.apple.com tu_sni=tu.example.com any_sni=any.example.com hy_sni=hy.example.com
export up_mbps=100 down_mbps=300 socks5_username=u1 socks5_password=p1
export NET_TUNE_SKIP_SPEEDTEST=1 NET_TUNE_SKIP_CONFIRM=1

assert_eval_true "一键安装 6 协议成功" '( auto_install ins )'
assert_eq "一键安装写入 6 个节点" "6" "$(jq length "${NODES_FILE}")"
assert_eq "config 生成 6 个 listener" "6" "$(grep -cE '^  - type:' "${CONFIG_FILE}")"
assert_eq "P2 一键安装 6 节点中 TCP 可探活数" "4" "$(tcp_probeable_node_count)"
assert_eval_true "Reality listener 正确" 'grep -qE "reality-config:" "${CONFIG_FILE}" && grep -qE "private-key:" "${CONFIG_FILE}"'
assert_eval_true "TUIC listener 正确" 'grep -qE "type: tuic" "${CONFIG_FILE}"'
assert_eval_true "HY2 listener 带宽生效" 'grep -qE "up: .?100 Mbps" "${CONFIG_FILE}"'
assert_eval_true "WS listener 路径生效" 'grep -qE "ws-path: .*/wspath" "${CONFIG_FILE}"'
assert_eval_true "SOCKS5 listener 用户生效" 'grep -qE "username: .u1." "${CONFIG_FILE}"'
assert_eval_true "vless 使用指定 uuid" 'grep -qE "uuid: .11111111-2222-3333-4444-555555555555." "${CONFIG_FILE}"'
assert_eq "config 日志级别默认 warning" "warning" "$(grep -oE '^log-level: .*' "${CONFIG_FILE}" | awk '{print $2}')"
# mihomo general 块：mode / clash_api 可观测面 / keep-alive
assert_eval_true "mode 为 direct" 'grep -qE "^mode: direct$" "${CONFIG_FILE}"'
assert_eval_true "clash_api 可观测面默认开启(127.0.0.1)" 'grep -qE "^external-controller: .127.0.0.1:" "${CONFIG_FILE}"'
assert_eval_true "general 块含有效 keep-alive-idle" 'grep -qE "^keep-alive-idle: 120$" "${CONFIG_FILE}"'
assert_eval_true "HY2 限速 100/300 写入" 'grep -qE "up: .?100 Mbps" "${CONFIG_FILE}" && grep -qE "down: .?300 Mbps" "${CONFIG_FILE}"'
assert_eval_true "TUIC 使用 bbr" 'grep -qE "congestion-controller: bbr" "${CONFIG_FILE}"'
assert_eval_true "socks listener users 为 list" 'grep -qE "type: socks" "${CONFIG_FILE}" && grep -qE "username: .u1." "${CONFIG_FILE}" && grep -qE "password: .p1." "${CONFIG_FILE}"'
# The fixture validates config but deliberately does not spawn a daemon or write a PID.
assert_eval_true "mihomo stub 已验证生成的配置" 'grep -Fq -- "-t -f ${CONFIG_FILE}" "${MM_MIHOMO_VALIDATION_LOG}"'

# P1: exercise the production reload branch with lifecycle boundaries mocked.
rm -f "${PID_FILE}"
assert_eval_false "P1 无实例时 running_singbox_pid 为空" 'running_singbox_pid'
_before_starts="$(wc -l < "${MM_MIHOMO_START_LOG}")"
assert_eval_true "P1 未运行时 reload_service 回退完整启动" 'reload_service'
_after_starts="$(wc -l < "${MM_MIHOMO_START_LOG}")"
assert_eq "P1 reload_service 调用一次完整启动" "$(( _before_starts + 1 ))" "${_after_starts}"

# S4：mihomo check 失败时拒写配置（fail-closed，保留旧配置）
cp "${CONFIG_FILE}" "${TEST_ROOT}/config.before"
assert_eval_false "check 失败 render_config 拒写" '( MIHOMO_BIN="/bin/false"; render_config )'
assert_eval_true "check 失败保留旧配置" 'cmp -s "${CONFIG_FILE}" "${TEST_ROOT}/config.before"'

# B4/4.2：DNS 块 e2e（默认 config 含双源加密 DNS；显式 dns_servers 渲染；off 关闭后还原）
assert_eval_true "默认 config 含双源加密 DNS 块" 'grep -qE "^dns:" "${CONFIG_FILE}" && grep -qE "https://1.1.1.1/dns-query" "${CONFIG_FILE}"'
assert_eval_true "DNS 显式单源渲染 dns 块" 'dns_servers="https://1.1.1.1/dns-query" render_config; grep -qE "strategy: prefer_ipv4" "${CONFIG_FILE}"'
dns_servers="" render_config
assert_eval_true "DNS 关闭(off)后无 dns 块" 'dns_servers=off render_config; ! grep -qE "^dns:" "${CONFIG_FILE}"'
dns_servers="" render_config

# mm sub：base64 订阅输出（6 节点）
assert_eval_true "sub 输出非空 base64" 'c="$(sub_command)"; [ "${#c}" -gt 100 ] && [[ "${c}" =~ ^[A-Za-z0-9+/=]+$ ]]'
assert_eval_true "sub 解码后包含节点链接" 'c="$(sub_command)"; printf %s "${c}" | base64 -d | grep -q "vless://"'
assert_eval_true "sub links.txt 主文件可生成" 'sub_build_file'
assert_eval_true "sub links.txt 是明文主文件" '[ -s "$(sub_links_file)" ] && grep -q "^vless://" "$(sub_links_file)"'
assert_eval_true "sub base64 内容与 links.txt 一致" 'c="$(sub_command)"; printf %s "${c}" | base64 -d | cmp -s - "$(sub_links_file)"'
assert_eq "sub_mode 默认 temp" "temp" "$(unset -v sub_mode; sub_mode)"
assert_eq "sub_mode worker" "worker" "$(sub_mode=worker; sub_mode)"
assert_eq "sub_worker_base 补 https" "https://sub.example.com" "$(sub_domain=sub.example.com; sub_worker_base)"
# shellcheck disable=SC2034 # sourced helper reads the fixture through Bash dynamic scope
assert_eq "sub_worker_base 去尾斜杠" "https://sub.example.com" "$(sub_domain=https://sub.example.com/; sub_worker_base)"
# shellcheck disable=SC2034 # sourced helper reads the fixture through Bash dynamic scope
assert_eq "sub_machine 合法 slug" "my-node" "$(sub_machine=my-node; sub_machine)"
assert_eval_false "sub_machine 拒绝非法 slug" 'sub_machine="My Node!" sub_machine'

# Sub-Store 直报（Cloudflare Native / 官方 Sub-Store 共用）
# shellcheck disable=SC2034 # sourced helper reads the fixture through Bash dynamic scope
assert_eq "sub_mode substore" "substore" "$(sub_mode=substore; sub_mode)"
assert_eq "substore_api 默认 official" "official" "$(unset -v sub_api; substore_api)"
assert_eq "substore_target 默认 SingBox" "SingBox" "$(unset -v sub_target; substore_target)"
assert_eq "official target 默认 sing-box" "sing-box" "$(unset -v sub_target; substore_official_target)"
assert_eq "official target SingBox 归一" "sing-box" "$(sub_target=SingBox; substore_official_target)"
assert_eq "official target ClashMeta 归一" "mihomo" "$(sub_target=ClashMeta; substore_official_target)"
assert_eq "official target auto 为空" "" "$(sub_target=auto; substore_official_target)"
assert_eval_true "substore_links_file 复用 links.txt" '[ "$(substore_links_file)" = "$(sub_links_file)" ]'
assert_eval_true "sub_report_dir 是 links.txt 所在目录" '[ "$(sub_report_dir)" = "${BASE_DIR}/sub-private" ]'
assert_eval_true "sub_merge_lines 保留他机并替换本机" '(
  r="$(mktemp)"; l="$(mktemp)"; o="$(mktemp)";
  printf "vless://11111111-1111-1111-1111-111111111111@1.1.1.1:443?security=reality&sni=a.com#other-Reality\n" >"$r";
  printf "vless://11111111-1111-1111-1111-111111111111@2.2.2.2:443?security=reality&sni=a.com#demo-Reality\n" >"$l";
  sub_merge_lines "$r" "$l" "$o" >"$o.out" && [ "$(wc -l <"$o.out")" -eq 2 ] && grep -q "other-Reality" "$o.out" && grep -q "demo-Reality" "$o.out";
  rc=$?; rm -f "$r" "$l" "$o" "$o.out"; exit $rc)'
assert_eval_true "sub_remote_content 接受官方 envelope" '(
  f="$(mktemp)"; printf "%s" "{\"status\":\"success\",\"data\":{\"source\":\"local\",\"name\":\"x\",\"type\":\"local\",\"content\":\"vless://a\\n\"}}" >"$f";
  sub_remote_content "$f" x >/dev/null; rc=$?; rm -f "$f"; exit $rc)'
assert_eval_true "UI 有 Sub-Store 选项" 'grep -q "value=\"substore\"" "${ROOT_DIR}/interface/index.html"'
assert_eval_true "UI 有 Sub-Store API 选择" 'grep -q "id=\"sub-api\"" "${ROOT_DIR}/interface/index.html"'
assert_eval_true "worker.js 包含 substore" 'grep -q "substore" "${ROOT_DIR}/interface/worker.js"'

# 重复 ins：端口已被现有节点占用，全部跳过 → added=0 退出码 1（子 shell 中运行以捕获 exit）
assert_eval_false "重复 ins 端口冲突时拒绝" '( auto_install ins )'

# rep：清空后按新端口重建（先 unset 其余协议端口）
unset wspt anypt tupt socks5pt
export vlrt=21831 hypt=21832
assert_eval_true "rep 重建成功" '( auto_install rep )'
assert_eq "rep 后只剩新节点" "2" "$(jq length "${NODES_FILE}")"
assert_eq "rep 后 config 为 2 个 listener" "2" "$(grep -cE '^  - type:' "${CONFIG_FILE}")"
assert_eq "P2 rep 后 TCP 可探活数（hy2 排除）" "1" "$(tcp_probeable_node_count)"

# P0 回归：rep 输入非法端口时先失败且不清空已有节点（预校验先于清空）
vlrt=99999
assert_eval_false "rep 非法端口预校验失败" '( auto_install rep )'
assert_eq "rep 预校验失败不清空节点" "2" "$(jq length "${NODES_FILE}")"
unset vlrt
vlrt=21831

# P0 回归：delall 清理证书与私钥文件
assert_eval_true "证书文件存在（hy2 自签）" '[ "$(find "${CERT_DIR}" -type f | wc -l)" -gt 0 ]'
assert_eval_true "delete_all_nodes 成功" '( delete_all_nodes )'
assert_eq "delall 后无残留证书" "0" "$(find "${CERT_DIR}" -type f | wc -l)"
assert_eq "P2 空节点后探活态为不适用(2)" "2" "$(singbox_probe_status 2>/dev/null && printf '0' || printf '%s' "$?")"

# 清理 stub 进程
kill_pid_file "${PID_FILE}" "${MIHOMO_BIN}" || true

# --- MTProxy 独立脚本（mtp.sh）纯函数验证 ---
# shellcheck source=../mtp.sh
export MTP_TEST_MODE=1
source "${ROOT_DIR}/mtp.sh"

# MTProxy 纯函数验证（generate_secret/random_domain/valid_port/mtp_tg_secret）不读写 /opt/mtproxy，
# 无需沙箱覆盖 MTP_WORKDIR。

assert_eval_true "generate_secret 输出 32 位 hex" 's="$(generate_secret)"; [[ "$s" =~ ^[0-9a-f]{32}$ ]]'
assert_eval_true "random_domain 命中内置列表" 'd="$(random_domain)"; printf "%s\n" "${MTP_FAKE_DOMAINS[@]}" | grep -qx "$d"'
assert_eq "valid_port 边界 65535" "0" "$(
  valid_port 65535
  echo $?
)"
assert_eval_false "valid_port 0 非法" 'valid_port 0'
assert_eval_false "valid_port 非数字非法" 'valid_port 12a'
assert_eq "env_port 合法透传" "20086" "$(env_port 20086)"
assert_eval_false "env_port 非法拒绝" 'env_port 0x1F'

# tg:// secret 编码（黄金样例：密钥 16 字节全零 + 域名 apple.com，参照上游算法）
# secret = 00000000000000000000000000000000, domain = apple.com
# FULL 原始字节 = ee + 16x00 + "apple.com"，base64 url-safe 无 padding
assert_eq "mtp_tg_secret 全零密钥 apple.com" "7gAAAAAAAAAAAAAAAAAAAABhcHBsZS5jb20" "$(mtp_tg_secret "00000000000000000000000000000000" "apple.com")"

# mtp_run_args：IP_MODE 决定监听地址（v4/v6/dual），安装与无服务管理器重启共用
assert_eq "mtp_run_args v4 模式" "simple-run -n 1.1.1.1 -t 30s -a 1mb -c 65535 -i only-ipv4 0.0.0.0:20086 ee000000000000000000000000000000006170706c652e636f6d" "$(mtp_run_args 20086 ee000000000000000000000000000000006170706c652e636f6d v4)"
assert_eq "mtp_run_args v6 模式" "simple-run -n 1.1.1.1 -t 30s -a 1mb -c 65535 -i only-ipv6 [::]:20086 ee000000000000000000000000000000006170706c652e636f6d" "$(mtp_run_args 20086 ee000000000000000000000000000000006170706c652e636f6d v6)"
assert_eq "mtp_run_args dual 模式" "simple-run -n 1.1.1.1 -t 30s -a 1mb -c 65535 -i prefer-ipv6 [::]:20086 ee000000000000000000000000000000006170706c652e636f6d" "$(mtp_run_args 20086 ee000000000000000000000000000000006170706c652e636f6d dual)"
assert_eval_true "mtp_run_args 空模式回退 v4" 'mtp_run_args 20086 ee000000000000000000000000000000006170706c652e636f6d | grep -q "only-ipv4 0.0.0.0:20086"'

# 生成的 tg 链接可解码回原文：0xee + secret(16字节) + domain ascii
assert_eval_true "mtp_tg_secret 可解码回原文" 's="$(mtp_tg_secret "cafebabecafebabecafebabecafebabe" "www.apple.com")"; p="$(printf %s "$s" | sed "s/-/+/g;s/_/\//g")"; while [ $(( ${#p} % 4 )) -ne 0 ]; do p="$p="; done; h="$(printf %s "$p" | base64 -d 2>/dev/null | od -A n -t x1 | tr -d " \n")"; [[ "$h" == "eecafebabecafebabecafebabecafebabe7777772e6170706c652e636f6d" ]]'

# 节点显示名：机器名原样保留，协议名固定大小写，不强制大写机器名。
assert_eq "命名：小写机器名+Reality" "hk-yt-Reality" "$(ENV_NAME=hk-yt node_display_name Reality)"
assert_eq "命名：大小写机器名+AnyTLS" "HK-YT-AnyTLS" "$(ENV_NAME=HK-YT node_display_name AnyTLS)"
assert_eq "命名：TUIC" "TUIC" "$(ENV_NAME='' node_display_name TUIC)"

rm -rf "${TEST_ROOT}"

echo
# --- 卸载前置校验 -----------------------------------------------------------
assert_eval_true "uninstall_path_guard 接受字面量匹配路径" \
  'uninstall_path_guard /usr/local/etc/mihomo-manager /usr/local/etc/mihomo-manager'
assert_eval_false "uninstall_path_guard 拒绝路径漂移" \
  'uninstall_path_guard /usr/local/etc/mihomo-manager-x /usr/local/etc/mihomo-manager'
assert_eval_false "uninstall_path_guard 拒绝 .. 组件" \
  'uninstall_path_guard /usr/local/../etc /usr/local/../etc'
assert_eval_false "uninstall_path_guard 拒绝根目录" \
  'uninstall_path_guard / /'
assert_eval_false "uninstall_no_mounts 拒绝挂载点" \
  'uninstall_no_mounts /proc'
assert_eval_true "uninstall_no_mounts 接受普通目录" \
  'uninstall_no_mounts /usr/local/etc/mihomo-manager'
assert_eval_false "uninstall_preflight 拒绝被改写的 BASE_DIR" \
  'BASE_DIR=/tmp/mihomo-manager-drift uninstall_preflight'
# --- 核心版本与可选依赖（1.3.4 修复：旧内核永不过期 / git 硬依赖） ---
if declare -F core_version_matches_pin >/dev/null 2>&1; then
  assert_eq "核心固定版本校验函数存在" "ok" "ok"
else
  assert_eq "核心固定版本校验函数存在" "ok" "missing"
fi
if grep -q 'ensure_core_before_nodes\|! core_version_matches_pin' "${ROOT_DIR}/lib/node-auto.sh"; then
  assert_eq "节点事务前检查内核版本" "ok" "ok"
else
  assert_eq "节点事务前检查内核版本" "ok" "missing"
fi
if awk '/! core_version_matches_pin/{c=NR} /_AUTO_ROLLBACK_DIR=/ {r=NR} END{exit !(c && r && c < r)}' "${ROOT_DIR}/lib/node-auto.sh"; then
  assert_eq "内核检查位于事务之前" "ok" "ok"
else
  assert_eq "内核检查位于事务之前" "ok" "bad"
fi
if sed -n '/^required_commands()/,/^}/p' "${ROOT_DIR}/lib/install.sh" | grep -q '\bgit\b'; then
  assert_eq "git 不是必需依赖" "ok" "hard-dep"
else
  assert_eq "git 不是必需依赖" "ok" "ok"
fi

# --- v1.5.7 版本发现：curl / wget / git 任一可用 ---
assert_eval_true "latest_release_tag 跟随 releases/latest 网页重定向" 'out="$(command_exists() { return 0; }; curl() { printf "%s" "https://github.com/famintt/Mihomo-Manager/releases/tag/v9.9.9"; }; latest_release_tag 2>/dev/null)" && [ "$out" = "v9.9.9" ]'
assert_eval_true "latest_release_tag 在无 curl 时回退 wget" 'out="$(command_exists() { [ "$1" = curl ] && return 1; return 0; }; wget() { printf "  Location: https://github.com/famintt/Mihomo-Manager/releases/tag/v9.9.8\n"; }; latest_release_tag 2>/dev/null)" && [ "$out" = "v9.9.8" ]'
assert_eval_true "latest_release_tag 在无 curl/wget 时回退 git" 'out="$(command_exists() { case "$1" in curl|wget) return 1 ;; esac; return 0; }; git() { printf "abc\trefs/tags/v9.9.7\n"; }; latest_release_tag 2>/dev/null)" && [ "$out" = "v9.9.7" ]'
assert_eval_true "cloudflared_latest_tag 在无 curl 时回退 wget" 'out="$(command_exists() { [ "$1" = curl ] && return 1; return 0; }; wget() { printf "  Location: https://github.com/cloudflare/cloudflared/releases/tag/2099.2.2\n"; }; cloudflared_latest_tag 2>/dev/null)" && [ "$out" = "2099.2.2" ]'
assert_eval_true "cloudflared_latest_tag 在无 curl/wget 时回退 git" 'out="$(command_exists() { case "$1" in curl|wget) return 1 ;; esac; return 0; }; git() { printf "abc\trefs/tags/2099.2.1\n"; }; cloudflared_latest_tag 2>/dev/null)" && [ "$out" = "2099.2.1" ]'

# --- cloudflared 固定版本与月度更新机制 ---
assert_eval_true "cloudflared pin 为 2026.12.0" 'grep -qE "^CLOUDFLARED_VERSION=.*2026\\.12\\.0" "${ROOT_DIR}/metadata/upstream.env"'
assert_eq "cloudflared 固定四架构摘要" "4" "$(sed -n '/declare -A CLOUDFLARED_SHA256=(/,/^)/p' "${ROOT_DIR}/metadata/upstream.env" | grep -cE '\[(amd64|arm64|armv7|armv6)\]="[0-9a-f]{64}"')"
assert_eval_true "月度更新脚本可执行" '[ -x "${ROOT_DIR}/scripts/update-cloudflared-pin.sh" ]'
assert_eval_true "月度更新脚本不调用 GitHub API" '! grep -qE "api\\.github\\.com" "${ROOT_DIR}/scripts/update-cloudflared-pin.sh"'

# --- cloudflared 跟随最新版通道 ---
assert_eval_true "事务式安装走通道解析" 'sed -n "/^prepare_cloudflared_candidate()/,/^}/p" "${ROOT_DIR}/lib/install.sh" | grep cloudflared_resolve_target >/dev/null'
assert_eval_true "cloudflared 默认通道为 latest" 'grep -qE "^CLOUDFLARED_CHANNEL=.*latest" "${ROOT_DIR}/metadata/upstream.env"'
assert_eval_true "cloudflared 通道解析器存在" 'declare -F cloudflared_resolve_target >/dev/null'
assert_eval_true "cloudflared pin 缓存可写可读" 'cloudflared_record_digest 2099.1.1 amd64 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa && cloudflared_cached_digest 2099.1.1 amd64 | grep -q "^aa"'
assert_eval_true "latest 通道命中缓存摘要" 'out="$(cloudflared_latest_tag() { printf 2099.1.1; }; CLOUDFLARED_CHANNEL=latest; cloudflared_resolve_target amd64 cloudflared-linux-amd64 2>/dev/null)"; a="${out%%|*}"; r="${out#*|}"; b="${r%%|*}"; c="${r#*|}"; [ "$a" = 2099.1.1 ] && [ "$b" = aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ] && [ "$c" = latest ]'
assert_eval_true "latest 新版本显式 opt-in 才走 TOFU" 'out="$(cloudflared_latest_tag() { printf 2099.2.2; }; CLOUDFLARED_ALLOW_TOFU=1 CLOUDFLARED_CHANNEL=latest cloudflared_resolve_target amd64 cloudflared-linux-amd64 2>/dev/null)"; a="${out%%|*}"; r="${out#*|}"; b="${r%%|*}"; c="${r#*|}"; [ "$a" = 2099.2.2 ] && [ -z "$b" ] && [ "$c" = tofu ]'
assert_eval_true "latest 新版本默认回退到固定版本" 'out="$(cloudflared_latest_tag() { printf 2099.2.2; }; CLOUDFLARED_ALLOW_TOFU=0 CLOUDFLARED_CHANNEL=latest cloudflared_resolve_target amd64 cloudflared-linux-amd64 2>/dev/null)"; a="${out%%|*}"; r="${out#*|}"; b="${r%%|*}"; c="${r#*|}"; [ "$a" = "$CLOUDFLARED_VERSION" ] && [ "$b" = "${CLOUDFLARED_SHA256[amd64]:-}" ] && [ "$c" = pin ]'
assert_eval_true "pin 通道不查询最新版" 'out="$(cloudflared_latest_tag() { return 1; }; CLOUDFLARED_CHANNEL=pin; cloudflared_resolve_target amd64 cloudflared-linux-amd64 2>/dev/null)"; a="${out%%|*}"; r="${out#*|}"; b="${r%%|*}"; c="${r#*|}"; [ "$c" = pin ]'
assert_eval_false "README 不引入月度更新要求" 'grep -q "每月至少检查一次" "${ROOT_DIR}/README.md"'
assert_eval_true "fake-IP 地址被识别为非真实解析" 'argo_addr_is_fake_ip 198.18.1.12'
assert_eval_false "真实地址不误判为 fake-IP" 'argo_addr_is_fake_ip 1.1.1.1'


# --- 菜单 1 与 7 合并（v1.3.11）---
assert_eval_true "菜单合并为安装/更新（代码+组件+配置）" 'grep -q "1. 安装/更新（代码+组件+配置）" "${ROOT_DIR}/lib/menu.sh"'
assert_eval_false "菜单不再有独立的更新项目文件" 'grep -q "更新项目文件" "${ROOT_DIR}/lib/menu.sh"'
assert_eval_true "update_all 子 shell 隔离 update_script" 'awk "/^update_all\(\)/,/^}/" "${ROOT_DIR}/lib/install.sh" | grep -q "( MM_UPDATE_VERSION"'
assert_eval_true "CLI 提供 core 动作" 'grep -q "^  core)" "${ROOT_DIR}/lib/cli.sh"'
assert_eval_true "update_all 用新代码执行 core" 'awk "/^update_all\(\)/,/^}/" "${ROOT_DIR}/lib/install.sh" | grep -q "MANAGER_CHAIN_UPDATE=1"'

# --- v1.3.11：移除 VLESS+XUDP+Reality、命令生成器加下载器回退 ---
assert_eval_false "UI 不再提供 VLESS+XUDP" 'grep -q "vxpt" "${ROOT_DIR}/interface/index.html"'
assert_eval_false "CLI 不再支持 xudp" 'grep -qi "xudp" "${ROOT_DIR}/lib/cli-add.sh"'
assert_eval_false "一键安装不接受 vxpt" 'grep -q "vxpt" "${ROOT_DIR}/lib/node-auto.sh"'
assert_eval_true "命令生成器带 curl/wget 回退" 'grep -qF "2>/dev/null || wget -qO- " "${ROOT_DIR}/interface/index.html"'

# --- v1.3.12：Alpine 最小系统兼容（自动补 GNU tar、不依赖 GNU find -printf）---
assert_eval_false "安装器不依赖 GNU find -printf" 'grep -q -- "-printf" "${ROOT_DIR}/install.sh" "${ROOT_DIR}/lib/install.sh"'
assert_eval_true "安装器在 Alpine 自动补装运行依赖" 'grep -q "apk add --no-cache bash curl ca-certificates gzip tar" "${ROOT_DIR}/install.sh"'
assert_eval_true "安装器检测到非 GNU tar 时自动安装" 'grep -q "补齐 Alpine 运行依赖" "${ROOT_DIR}/install.sh"'

# --- v1.3.13：Alpine 诊断 ---
assert_eval_true "状态表校验给出可诊断原因" 'grep -q "状态表不存在，停止操作" "${ROOT_DIR}/lib/storage.sh"'
assert_eval_true "缺少 jq 时给出明确提示" 'grep -q "缺少 jq，无法校验状态表" "${ROOT_DIR}/lib/storage.sh"'
assert_eval_true "安装器 bootstrap 安装 jq" 'grep -q "coreutils findutils grep sed gawk jq" "${ROOT_DIR}/install.sh"'


assert_eval_true "TOFU 默认关闭（无摘要时回退固定版本）" 'grep -q "CLOUDFLARED_ALLOW_TOFU:-0" "${ROOT_DIR}/lib/install.sh"'
assert_eval_true "TOFU 摘要写盘失败即拒绝安装" 'awk "/^prepare_cloudflared_candidate\(\)/,/^}/" "${ROOT_DIR}/lib/install.sh" | grep -q "无法写入 cloudflared 摘要缓存"'
assert_eval_true "候选版本探测有超时" 'awk "/^prepare_cloudflared_candidate\(\)/,/^}/" "${ROOT_DIR}/lib/install.sh" | grep "timeout 20" >/dev/null'
# --- v1.5.8 SNI 候选与默认值改为冷门大学域名 ---
assert_eval_true "SNI 候选使用大学域名" 'sni_candidates | grep -qx "www.waikato.ac.nz" && sni_candidates | grep -qx "www.hku.hk" && ! sni_candidates | grep -qx "pypi.org"'
assert_eval_true "默认 SNI 改为大学域名" 'grep -q "DEFAULT_REALITY_SERVER=\"www.waikato.ac.nz\"" "${ROOT_DIR}/mm.sh" && grep -q "DEFAULT_TLS_SERVER=\"www.waikato.ac.nz\"" "${ROOT_DIR}/mm.sh"'
assert_eval_true "interface 下拉列表同步大学域名" 'grep -q "www.ethz.ch" "${ROOT_DIR}/interface/index.html" && ! grep -q "pypi.org" "${ROOT_DIR}/interface/index.html"'
echo "冒烟测试结果：通过 ${PASS}，失败 ${FAIL}"
if [ "${FAIL}" -gt 0 ]; then
  exit 1
fi
