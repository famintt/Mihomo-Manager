#!/usr/bin/env bash
set -eEuo pipefail
umask 077
ROOT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
cleanup() { rm -rf -- "$TEST_ROOT"; }
trap cleanup EXIT
export BASE_DIR="$TEST_ROOT/etc" LIB_DIR="$TEST_ROOT/lib" INSTALL_BIN="$TEST_ROOT/mm"
export LOCK_ROOT="$TEST_ROOT/locks" LOCK_FILE="$TEST_ROOT/locks/audit.lock"
export MM_TEST_MODE=1 HOME="$TEST_ROOT/home" XDG_CONFIG_HOME="$TEST_ROOT/home/.config"
export MIHOMO_DATA_DIR="$TEST_ROOT/etc/data" MIHOMO_BIN="${MIHOMO_BIN:-}"
export clash_api=0 dns_servers=off ip_version=auto
mkdir -p "$HOME" "$MIHOMO_DATA_DIR"
if [ -z "$MIHOMO_BIN" ]; then
  mkdir -p "$TEST_ROOT/bin"
  cat >"$TEST_ROOT/bin/mihomo" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = -d ] && [ "${2:-}" = "$MIHOMO_DATA_DIR" ] || exit 11
shift 2
[ "${1:-}" = -t ] && [ "${2:-}" = -f ] && [ -f "${3:-}" ] && [ "$#" -eq 3 ] || exit 12
STUB
  chmod 700 "$TEST_ROOT/bin/mihomo"
  export MIHOMO_BIN="$TEST_ROOT/bin/mihomo"
fi
# shellcheck source=../mm.sh
source "$ROOT_DIR/mm.sh"
init_storage

pass=0
fail=0
assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then pass=$((pass+1)); else printf 'FAIL: %s\n expected=[%s]\n actual=[%s]\n' "$label" "$expected" "$actual" >&2; fail=$((fail+1)); fi
}
assert_result() {
  local label="$1" expected="$2"; shift 2
  if "$@" >/dev/null 2>&1; then actual=0; else actual=$?; fi
  if [ "$expected" = "$actual" ]; then pass=$((pass+1)); else printf 'FAIL: %s (status=%s expected=%s)\n' "$label" "$actual" "$expected" >&2; fail=$((fail+1)); fi
}

# API collision checks must recognize the manager's own process in both service modes.
api_port="$(
  PID_FILE="$TEST_ROOT/mihomo.pid"
  printf '123 456\n' >"$PID_FILE"
  systemd_available() { return 1; }
  managed_pid_read() { cat "$1"; }
  manager_env_or_setting() { printf '19990'; }
  ss() { case "$*" in *:19990*) printf 'LISTEN 0 128 127.0.0.1:19990 0.0.0.0:* users:((mihomo,pid=123,fd=4))\n' ;; esac; }
  clash_api_port
)"
assert_eq 'structured non-systemd PID file does not move API port' 19990 "$api_port"
api_port="$(
  systemd_available() { return 0; }
  systemctl() { printf '123\n'; }
  manager_env_or_setting() { printf '19990'; }
  ss() { case "$*" in *:19990*) printf 'LISTEN 0 128 127.0.0.1:19990 0.0.0.0:* users:((mihomo,pid=123,fd=4))\n' ;; esac; }
  clash_api_port
)"
assert_eq 'systemd MainPID does not move API port' 19990 "$api_port"
api_fetch="$(
  PID_FILE="$TEST_ROOT/mihomo.pid"
  printf '123 456\n' >"$PID_FILE"
  systemd_available() { return 1; }
  managed_pid_read() { cat "$1"; }
  manager_env_or_setting() { printf '19990'; }
  get_setting() { printf 'fixture-secret'; }
  command_exists() { [ "$1" = curl ]; }
  curl() { local url="${!#}"; cat >/dev/null; printf '%s' "$url"; }
  ss() { case "$*" in *:19990*) printf 'LISTEN 0 128 127.0.0.1:19990 0.0.0.0:* users:((other,pid=999,fd=4))\n' ;; esac; }
  set_setting() { : >"$TEST_ROOT/api-status-mutated-settings"; }
  clash_api_fetch /connections
)"
assert_eq 'status query uses configured port without persisting collision changes' 'http://127.0.0.1:19990/connections' "$api_fetch"
assert_eq 'status query leaves settings untouched' absent "$( [ -e "$TEST_ROOT/api-status-mutated-settings" ] && printf present || printf absent )"
api_port="$(
  PID_FILE="$TEST_ROOT/mihomo.pid"
  printf '123 456\n' >"$PID_FILE"
  systemd_available() { return 1; }
  managed_pid_read() { cat "$1"; }
  manager_env_or_setting() { printf '19990'; }
  metadata_has_port() { return 1; }
  set_setting() { printf '%s %s\n' "$1" "$2" >>"$TEST_ROOT/api-port-changes"; }
  ss() { case "$*" in *:19990*) printf 'LISTEN 0 128 127.0.0.1:19990 0.0.0.0:* users:((other,pid=999,fd=4))\n' ;; esac; }
  clash_api_port
)"
assert_eq 'external listener still selects next free API port during render' 19991 "$api_port"
assert_eq 'selected API port is persisted' 'clash_api_port 19991' "$(<"$TEST_ROOT/api-port-changes")"

# An empty socket table is a normal negative result, not an inherited ERR event.
err_trap_log="$TEST_ROOT/err-trap.log"
original_err_trap="$(trap -p ERR)"
trap 'printf "ERR\n" >>"$err_trap_log"' ERR
ss() { return 0; }
assert_result 'empty listener scan returns no owner' 1 clash_api_port_held_by_other 19991
eval "$original_err_trap"
unset -f ss
assert_eq 'empty listener scan emits no ERR trap' false "$([ -s "$err_trap_log" ] && printf true || printf false)"

# YAML JSON scalar escaping retains controls, Unicode line separators, and parsed value.
special=$'tab\tline\nreturn\rslash\\backslash'
special+="'single' and \"double\" quote"
special+=$'\b\a'
special+=$'\u2028\u2029\u0085'
quoted="$(yaml_quote "$special")"
assert_eq 'yaml_quote round trip' "$special" "$(printf '%s' "$quoted" | jq -Rr 'fromjson')"
for scalar in '' 'simple: %s' '"' '\' '中文' "$special"; do
  assert_eq 'scalar quoting equivalence' "$(yaml_quote "$scalar")" "$(yaml_emit '%s' "$scalar")"
done
[[ "$quoted" == *'\u2028'* && "$quoted" == *'\u0085'* ]] && pass=$((pass+1)) || { printf 'FAIL: yaml_quote escapes line separators\n' >&2; fail=$((fail+1)); }

# Metadata is NUL-delimited but field contents retain tabs/newlines/CR/backslashes and empty indexes.
meta_name=$'MiXeD\tname\ncontinued\r\\tail'
meta_password=$'p\nass\tword'
jq -n --arg name "$meta_name" '{fixture:{protocol:"socks5",name:$name,port:1080,username:""}}' >"$NODES_FILE"
jq -n --arg password "$meta_password" '{fixture:{password:$password}}' >"$SECRETS_FILE"
if node_meta_array fixture; then
  assert_eq 'metadata multiline name' "$meta_name" "${NODE_META[1]}"
  assert_eq 'metadata multiline password' "$meta_password" "${NODE_META[4]}"
  assert_eq 'metadata empty slots stable' '' "${NODE_META[5]}${NODE_META[6]}${NODE_META[7]}"
  assert_eq 'metadata count' 25 "${#NODE_META[@]}"
else printf 'FAIL: valid metadata rejected\n' >&2; fail=$((fail+1)); fi
jq -n '{fixture:{protocol:"socks5",name:[],port:1080}}' >"$NODES_FILE"
assert_result 'metadata rejects structured values' 1 node_meta_array fixture
jq -n '{fixture:{protocol:"socks5",name:"\u0000",port:1080}}' >"$NODES_FILE"
assert_result 'metadata rejects embedded NUL' 1 node_meta_array fixture

# DNS comma splitting does not glob; malformed final item fails before producing config.
mkdir -p "$TEST_ROOT/dns-glob/udp:"
touch "$TEST_ROOT/dns-glob/udp:/a.example"
(cd "$TEST_ROOT/dns-glob" && dns_servers='udp://*' && dns_out="$(render_dns_object)" && [[ "$dns_out" == *'"udp://*"'* ]]) && pass=$((pass+1)) || { printf 'FAIL: DNS glob remains literal\n' >&2; fail=$((fail+1)); }
dns_servers='https://valid.example/dns-query,'
assert_result 'DNS rejects trailing empty item' 2 render_dns_object
ip_version=6 dns_servers=''
dns_out="$(render_dns_object)"
[[ "$dns_out" == *'https://[2606:4700:4700::1111]/dns-query'* && "$dns_out" == *'strategy: prefer_ipv6'* ]] && pass=$((pass+1)) || { printf 'FAIL: IPv6 DNS defaults\n' >&2; fail=$((fail+1)); }

assert_eq 'explicit zero rate canonicalized' 0 "$(normalize_hy2_mbps 000)"
assert_eq 'missing legacy rate defaults to 200' 200 "$(normalize_hy2_mbps '')"
assert_result 'reject too large rate' 1 normalize_hy2_mbps 1000000000
assert_result 'reject negative rate' 1 normalize_hy2_mbps -1

# Renderer validates with explicit -d and preserves config when DNS invalid.
printf 'previous-config\n' >"$CONFIG_FILE"
dns_servers=invalid
assert_result 'invalid DNS stops rendering' 1 render_config
assert_eq 'invalid DNS preserves config' previous-config "$(<"$CONFIG_FILE")"

# A valid HY2 listener proves zero/mixed directions and CERT_DIR confinement.
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 \
  -keyout "$CERT_DIR/fixture.key" -out "$CERT_DIR/fixture.crt" -subj /CN=example.com >/dev/null 2>&1
cert="$CERT_DIR/fixture.crt" key="$CERT_DIR/fixture.key"
jq -n --arg cert "$cert" --arg key "$key" '{hy:{protocol:"hy2",name:"Audit HY2",port:24443,tls_server:"example.com",up_mbps:0,down_mbps:0,certificate_path:$cert,key_path:$key}}' >"$NODES_FILE"
jq -n '{hy:{password:"safe"}}' >"$SECRETS_FILE"
dns_servers=off
assert_result 'HY2 zero-rate render' 0 render_config
for line in 'keep-alive-idle: 120' 'tcp-concurrent: true' 'inbound-tfo: true' 'find-process-mode: off'; do
  assert_result "server transport setting $line" 0 grep -Fxq "$line" "$CONFIG_FILE"
done
assert_result 'obsolete keepalive key is absent' 1 grep -q '^tcp-keep-alive-idle:' "$CONFIG_FILE"
for memory in 32768 131072 204799 204800 262143 262144 524288; do
  case "$memory" in
    32768) window=1048576; connection=4194304 ;;
    131072|204799) window=4194304; connection=16777216 ;;
    204800|262143) window=8388608; connection=16777216 ;;
    262144) window=8388608; connection=33554432 ;;
    *) window=16777216; connection=67108864 ;;
  esac
  hy2="$(NET_TUNE_MEM_KB=$memory render_inbound_for_tag hy)"
  assert_result "HY2 stream ceiling at $memory KiB" 0 grep -Fxq "    max-stream-receive-window: $window" <<<"$hy2"
  assert_result "HY2 connection ceiling at $memory KiB" 0 grep -Fxq "    max-connection-receive-window: $connection" <<<"$hy2"
  assert_result "HY2 initial stream at $memory KiB" 0 grep -Fxq "    initial-stream-receive-window: $((connection / 16))" <<<"$hy2"
done
for memory in 131072 524288; do
  dns="$(NET_TUNE_MEM_KB=$memory dns_servers=https://1.1.1.1/dns-query render_dns_object)"
  [ "$memory" = 131072 ] && cache=1024 || cache=4096
  assert_result "bounded DNS LRU at $memory KiB" 0 grep -Fxq "  cache-max-size: $cache" <<<"$dns"
done
hy2="$(render_inbound_for_tag hy)"
[[ "$hy2" == *'ignore-client-bandwidth: true'* && "$hy2" != *$'    up:'* && "$hy2" != *$'    down:'* ]] && pass=$((pass+1)) || { printf 'FAIL: both-zero HY2 semantics\n' >&2; fail=$((fail+1)); }
jq -n --arg cert "$cert" --arg key "$key" '{hy:{protocol:"hy2",name:"Audit HY2",port:24443,tls_server:"example.com",up_mbps:0,down_mbps:100,certificate_path:$cert,key_path:$key}}' >"$NODES_FILE"
hy2="$(render_inbound_for_tag hy)"
[[ "$hy2" != *'ignore-client-bandwidth: true'* && "$hy2" != *$'    up:'* && "$hy2" == *'down: "100 Mbps"'* ]] && pass=$((pass+1)) || { printf 'FAIL: mixed-zero HY2 semantics\n' >&2; fail=$((fail+1)); }
# Outside and symlinked paths are rejected before YAML emission.
if _render_certificate_path "$TEST_ROOT/outside.crt"; then printf 'FAIL: outside cert path accepted\n' >&2; fail=$((fail+1)); else pass=$((pass+1)); fi
ln -s "$cert" "$CERT_DIR/linked.crt"
if _render_certificate_path "$CERT_DIR/linked.crt"; then printf 'FAIL: symlink cert path accepted\n' >&2; fail=$((fail+1)); else pass=$((pass+1)); fi
rm "$CERT_DIR/linked.crt"

# Legacy external custom certificates migrate to managed CERT_DIR and update both JSON paths.
cp "$cert" "$TEST_ROOT/legacy.crt"
cp "$key" "$TEST_ROOT/legacy.key"
jq -n --arg cert "$TEST_ROOT/legacy.crt" --arg key "$TEST_ROOT/legacy.key" '{legacy:{protocol:"hy2",name:"Legacy",port:24444,certificate_mode:"custom",certificate_path:$cert,key_path:$key}}' >"$NODES_FILE"
jq -n '{legacy:{password:"legacy-pass"}}' >"$SECRETS_FILE"
assert_result 'legacy custom certificate migration' 0 migrate_custom_certificates
legacy_cert="$(node_value legacy certificate_path)"
legacy_key="$(node_value legacy key_path)"
[[ "$legacy_cert" == "$CERT_DIR/legacy.custom.crt" && "$legacy_key" == "$CERT_DIR/legacy.custom.key" && -f "$legacy_cert" && -f "$legacy_key" ]] && pass=$((pass+1)) || { printf 'FAIL: migrated custom certificate paths\n' >&2; fail=$((fail+1)); }

# A stale transaction cannot replace a marker; prompt failures must not release caller locks.
_AUTO_ROLLBACK_DIR="$BASE_DIR/backups/sentinel"
_AUTO_ROLLBACK_OWNER="$BASHPID"
acquire_lock
assert_result 'begin refuses active transaction' 1 _begin_node_add 24444 second
assert_eq 'begin refusal preserves marker' "$BASE_DIR/backups/sentinel" "$_AUTO_ROLLBACK_DIR"
_AUTO_ROLLBACK_DIR=''; _AUTO_ROLLBACK_OWNER=''
assert_result 'pre-transaction abort leaves lock alone' 0 _abort_node_add
assert_eq 'pre-transaction abort retains lock' true "$LOCK_HELD"
release_lock
_AUTO_ROLLBACK_DIR=''; _AUTO_ROLLBACK_OWNER=''

# Force an interactive SOCKS add to fail after writes; rollback must restore all state bytes and cert tree.
mkdir -p "$CERT_DIR"
printf 'old-cert-material\n' >"$CERT_DIR/keep.crt"
printf 'prior-config\n' >"$CONFIG_FILE"
state_digest() {
  (cd "$BASE_DIR" && sha256sum nodes.json secrets.json config.yaml settings.json && find certs -type f -print0 | sort -z | xargs -0 -r sha256sum) | sha256sum | cut -d' ' -f1
}
before="$(state_digest)"
ensure_singbox_ready() { return 0; }
generate_tag() { printf 'audit-rollback'; }
prompt_port() { printf '24444'; }
prompt_with_default() { case "$1" in *用户名*) printf 'u';; *SNI*) printf 'example.com';; *) printf 'rollback-node';; esac; }
prompt_optional_value() { printf 'secret'; }
prompt_choice() { printf 'self-signed'; }
port_available() { return 0; }
render_config() { return 1; }
stop_service() { return 0; }
start_service() { return 0; }
if add_socks5; then printf 'FAIL: forced interactive add unexpectedly succeeded\n' >&2; fail=$((fail+1)); fi
after="$(state_digest)"
assert_eq 'interactive add failure restores exact files and certs' "$before" "$after"
assert_eq 'interactive rollback clears marker' '' "${_AUTO_ROLLBACK_DIR:-}"
assert_eq 'interactive rollback releases lock' false "${LOCK_HELD:-false}"

# Force AnyTLS to generate TLS material, then fail render; certificate and tables must revert exactly.
before="$(state_digest)"
if add_anytls; then printf 'FAIL: forced AnyTLS failure unexpectedly succeeded\n' >&2; fail=$((fail+1)); fi
after="$(state_digest)"
assert_eq 'AnyTLS failure removes generated certificate and restores state' "$before" "$after"
assert_eq 'AnyTLS rollback clears marker' '' "${_AUTO_ROLLBACK_DIR:-}"
assert_eq 'AnyTLS rollback releases lock' false "${LOCK_HELD:-false}"

# API throughput arithmetic accepts fractional startTime, clamps future values, and omits malformed rates.
clash_api_enabled() { return 0; }
clash_api_fetch() { printf '%s' "$AUDIT_CONNECTIONS"; }
date() { [ "${1:-}" = +%s ] && printf '%s' "$AUDIT_NOW"; }
AUDIT_NOW=1010
AUDIT_CONNECTIONS='{"connections":[{}],"downloadTotal":125000000,"uploadTotal":250000000,"startTime":"1000.75"}'
assert_eq 'fractional API startTime' '1 连接 | 下行 100 Mbps | 上行 200 Mbps' "$(clash_api_conn_summary)"
AUDIT_CONNECTIONS='{"connections":[{}],"downloadTotal":125000000,"uploadTotal":250000000,"startTime":"2000.25"}'
assert_eq 'future API startTime clamps elapsed to zero' '1 连接 | 下行 0 Mbps | 上行 0 Mbps' "$(clash_api_conn_summary)"
AUDIT_CONNECTIONS='{"connections":[{}],"downloadTotal":125000000,"uploadTotal":250000000,"startTime":"invalid"}'
assert_eq 'invalid API startTime omits rates' '1 连接' "$(clash_api_conn_summary)"

if [ "$fail" -ne 0 ]; then printf 'audit-render: %s passed, %s failed\n' "$pass" "$fail" >&2; exit 1; fi
printf 'audit-render: %s passed\n' "$pass"
