#!/usr/bin/env bash
# v1.5.6: OpenRC 状态码映射、Debian/Ubuntu cron 服务选择、watchdog 损坏状态自愈。
# shellcheck disable=SC1091,SC2016,SC2030,SC2031,SC2034,SC2317
set -eEuo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_ROOT="$(mktemp -d /tmp/mm-audit-v156.XXXXXXXX)"
export BASE_DIR="$TEST_ROOT/etc" LIB_DIR="$TEST_ROOT/lib" MM_TEST_MODE=1
export INSTALL_BIN="$TEST_ROOT/bin/mm"
export LOCK_ROOT="$TEST_ROOT/locks" LOCK_FILE="$TEST_ROOT/locks/shared.lock"
export PUBLIC_IP_CACHE=8.8.8.8
source "$ROOT_DIR/mm.sh"
cleanup() { release_lock; rm -rf -- "$TEST_ROOT"; }
trap cleanup EXIT

passed=0
failed=0
pass() { passed=$((passed + 1)); }
fail() { failed=$((failed + 1)); printf 'FAIL: %s\n' "$1" >&2; }
eq() {
  local desc="$1" expected="$2" got="$3"
  if [ "$expected" = "$got" ]; then pass; else fail "$desc (expected [$expected], got [$got])"; fi
}

init_storage
mkdir -p "$TEST_ROOT/init.d" "$TEST_ROOT/bin" "$BASE_DIR/data"

# OpenRC rc-service 状态码语义：0 运行中、3/16 已停止、4 停止中、8 启动中、32/64 崩溃异常、1 且缺脚本为未安装。
state_case() {
  local code="$1" exists="$2"
  local unit="$TEST_ROOT/init.d/mihomo-manager"
  if [ "$exists" = 1 ]; then : >"$unit"; else rm -f -- "$unit"; fi
  (
    systemd_available() { return 1; }
    openrc_available() { return 0; }
    OPENRC_SERVICE_FILE="$unit"
    rc-service() { return "$code"; }
    service_state
  )
}

eq 'OpenRC running' '运行中' "$(state_case 0 1)"
eq 'OpenRC stopped' '已停止' "$(state_case 3 1)"
eq 'OpenRC inactive' '已停止' "$(state_case 16 1)"
eq 'OpenRC stopping' '停止中' "$(state_case 4 1)"
eq 'OpenRC starting' '启动中' "$(state_case 8 1)"
eq 'OpenRC crashed' '异常（服务崩溃，状态码 32）' "$(state_case 32 1)"
eq 'OpenRC unsupervised' '异常（服务崩溃，状态码 64）' "$(state_case 64 1)"
eq 'OpenRC missing script' '未安装（缺少 OpenRC 服务脚本）' "$(state_case 1 0)"
eq 'OpenRC rc-service failure with script' '未知（服务查询失败，状态码 1）' "$(state_case 1 1)"
eq 'OpenRC unknown code' '未知（服务查询失败，状态码 17）' "$(state_case 17 1)"

# Debian/Ubuntu OpenRC 的 cron 服务脚本叫 cron，Alpine 叫 crond。
cron_dir="$TEST_ROOT/openrc-cron"
mkdir -p "$cron_dir"
if MM_OPENRC_INIT_DIR="$cron_dir" openrc_cron_service_name >/dev/null; then fail "empty init dir should not resolve cron service"; else pass; fi
chmod 755 "$cron_dir"
: >"$cron_dir/cron"
chmod 755 "$cron_dir/cron"
eq 'Debian/Ubuntu cron service name' 'cron' "$(MM_OPENRC_INIT_DIR="$cron_dir" openrc_cron_service_name)"
: >"$cron_dir/crond"
chmod 755 "$cron_dir/crond"
eq 'Alpine crond preferred' 'crond' "$(MM_OPENRC_INIT_DIR="$cron_dir" openrc_cron_service_name)"

events="$TEST_ROOT/events"
(
  systemd_available() { return 1; }
  openrc_available() { return 0; }
  command_exists() { [ "$1" = rc-service ]; }
  MM_OPENRC_INIT_DIR="$cron_dir"
  rc-update() { printf 'rc-update %s\n' "$*" >>"$events"; }
  rc-service() { printf 'rc-service %s\n' "$*" >>"$events"; }
  create_cron_watchdog() { printf 'create-cron\n' >>"$events"; }
  ensure_watchdog_enabled
)
eq 'ensure_watchdog_enabled starts OpenRC cron daemon' \
  $'rc-update add crond default\nrc-service crond start\ncreate-cron' "$(<"$events")"

empty_dir="$TEST_ROOT/openrc-no-cron"
mkdir -p "$empty_dir"
: >"$events"
(
  systemd_available() { return 1; }
  openrc_available() { return 0; }
  command_exists() { [ "$1" = rc-service ]; }
  MM_OPENRC_INIT_DIR="$empty_dir"
  rc-update() { printf 'rc-update %s\n' "$*" >>"$events"; }
  rc-service() { printf 'rc-service %s\n' "$*" >>"$events"; }
  create_cron_watchdog() { printf 'create-cron\n' >>"$events"; }
  ensure_watchdog_enabled
)
eq 'ensure_watchdog_enabled tolerates host without cron init script' 'create-cron' "$(<"$events")"

: >"$events"
(
  systemd_available() { return 0; }
  systemctl() { printf 'systemctl %s\n' "$*" >>"$events"; }
  create_cron_watchdog() { printf 'create-cron\n' >>"$events"; }
  ensure_watchdog_enabled
)
eq 'systemd watchdog timer still enabled' 'systemctl enable --now mihomo-manager-watchdog.timer' "$(<"$events")"

MIHOMO_BIN="$TEST_ROOT/bin/mihomo"
printf '#!/usr/bin/env bash\nexit 0\n' >"$MIHOMO_BIN"
chmod 700 "$MIHOMO_BIN"

# watchdog：OpenRC 服务脚本丢失但节点数据仍在时，重建服务脚本并重新渲染配置，然后重启。
: >"$events"
printf '{"n1":{"protocol":"snell","name":"n1","port":23456,"psk":"x"}}\n' >"$NODES_FILE"
rm -f -- "$CONFIG_FILE" "$TEST_ROOT/init.d/mihomo-manager"
(
  source "$ROOT_DIR/scripts/watchdog.sh"
  systemd_available() { return 1; }
  openrc_available() { return 0; }
  OPENRC_SERVICE_FILE="$TEST_ROOT/init.d/mihomo-manager"
  create_openrc_units() { : >"$OPENRC_SERVICE_FILE"; printf 'create-unit\n' >>"$events"; }
  render_config() { printf 'listeners: []\n' >"$CONFIG_FILE"; printf 'render\n' >>"$events"; }
  restart_singbox() { printf 'restart\n' >>"$events"; }
  singbox_healthy() { return 1; }
  probe_fail_escalate() { printf 'escalate\n' >>"$events"; }
  ensure_singbox
)
eq 'watchdog rebuilds missing OpenRC unit and config then restarts' \
  $'create-unit\nrender\nrestart' "$(<"$events")"
if grep -q '^listeners:' "$CONFIG_FILE"; then pass; else fail "watchdog should regenerate config"; fi

# watchdog：配置被截断为 {} 或缺少 listeners，但节点仍存在 -> 重新渲染配置并重启，不等待探测失败计数。
: >"$events"
printf '{}\n' >"$CONFIG_FILE"
: >"$TEST_ROOT/init.d/mihomo-manager"
printf '2\n' >"$RUNTIME_DIR/probe_fail_count"
(
  source "$ROOT_DIR/scripts/watchdog.sh"
  systemd_available() { return 1; }
  openrc_available() { return 0; }
  OPENRC_SERVICE_FILE="$TEST_ROOT/init.d/mihomo-manager"
  render_config() { printf 'listeners: []\n' >"$CONFIG_FILE"; printf 'render\n' >>"$events"; }
  singbox_healthy() { return 0; }
  restart_singbox() { printf 'restart\n' >>"$events"; }
  probe_fail_escalate() { printf 'escalate\n' >>"$events"; }
  ensure_singbox
)
eq 'watchdog re-renders truncated config and restarts without probing' $'render\nrestart' "$(<"$events")"
if [ ! -e "$RUNTIME_DIR/probe_fail_count" ]; then pass; else fail "healthy watchdog should clear probe_fail_count"; fi

# watchdog：没有节点数据时不贸然渲染空配置；仍保持原有的核心/配置缺失早退语义。
: >"$events"
printf '{}\n' >"$NODES_FILE"
rm -f -- "$CONFIG_FILE"
(
  source "$ROOT_DIR/scripts/watchdog.sh"
  systemd_available() { return 1; }
  openrc_available() { return 0; }
  OPENRC_SERVICE_FILE="$TEST_ROOT/init.d/mihomo-manager"
  render_config() { printf 'render\n' >>"$events"; }
  restart_singbox() { printf 'restart\n' >>"$events"; }
  ensure_singbox
)
eq 'watchdog skips config rebuild without nodes' '' "$(<"$events")"

# OpenRC 状态 32/64 表示崩溃，不必等满 3 次探测失败才重启。
: >"$events"
printf 'listeners: []\n' >"$CONFIG_FILE"
: >"$TEST_ROOT/init.d/mihomo-manager"
printf '2\n' >"$RUNTIME_DIR/probe_fail_count"
(
  source "$ROOT_DIR/scripts/watchdog.sh"
  systemd_available() { return 1; }
  openrc_available() { return 0; }
  OPENRC_SERVICE_FILE="$TEST_ROOT/init.d/mihomo-manager"
  rc-service() { return 32; }
  restart_singbox() { printf 'restart\n' >>"$events"; }
  probe_fail_escalate() { printf 'escalate\n' >>"$events"; }
  ensure_singbox
)
eq 'OpenRC crashed status restarts immediately without waiting probe limit' 'restart' "$(<"$events")"
if [ ! -e "$RUNTIME_DIR/probe_fail_count" ]; then pass; else fail "crash restart should clear probe_fail_count"; fi

# 重建服务脚本失败要上报并阻止后续重启。
: >"$events"
printf '{"n1":{"protocol":"snell","name":"n1","port":23456,"psk":"x"}}\n' >"$NODES_FILE"
rm -f -- "$TEST_ROOT/init.d/mihomo-manager"
if (
  source "$ROOT_DIR/scripts/watchdog.sh"
  systemd_available() { return 1; }
  openrc_available() { return 0; }
  OPENRC_SERVICE_FILE="$TEST_ROOT/init.d/mihomo-manager"
  create_openrc_units() { printf 'create-unit\n' >>"$events"; return 1; }
  render_config() { printf 'render\n' >>"$events"; }
  restart_singbox() { printf 'restart\n' >>"$events"; }
  ensure_singbox
); then fail "ensure_singbox should propagate unit rebuild failure"; else pass; fi
eq 'unit rebuild failure stops before render/restart' 'create-unit' "$(<"$events")"

printf 'v1.5.6 audit: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" = 0 ]
