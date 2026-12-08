#!/usr/bin/env bash
# Offline fault injection: all service/sysctl/download effects stay below TEMP.
# shellcheck disable=SC2034,SC2317
set -eEuo pipefail
umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SELF="${ROOT}/tests/audit-core.sh"

case_paths() {
  CASE="$1"; BASE_DIR="$CASE/base"; LIB_DIR="$CASE/lib"
  INSTALL_BIN="$CASE/bin/mm"; MTP_BIN="$CASE/bin/mtp"; MIHOMO_BIN="$CASE/bin/mihomo"; CLOUDFLARED_BIN="$CASE/bin/cloudflared"
  WATCHDOG_TARGET="$BASE_DIR/watchdog.sh"; UPSTREAM_ENV="$LIB_DIR/upstream.env"
  RUNTIME_DIR="$BASE_DIR/runtime"; LOG_DIR="$BASE_DIR/logs"; CERT_DIR="$BASE_DIR/certs"
  NODES_FILE="$BASE_DIR/nodes.json"; SECRETS_FILE="$BASE_DIR/secrets.json"; CONFIG_FILE="$BASE_DIR/config.yaml"; SETTING_FILE="$BASE_DIR/settings.json"
  LOCK_ROOT="$CASE/locks"; LOCK_FILE="$LOCK_ROOT/manager.lock"; PID_FILE="$RUNTIME_DIR/mihomo.pid"; SYSCTL_D_DIR="$CASE/sysctl.d"
  SYSTEMD_SERVICE_FILE="$CASE/units/main.service"; SYSTEMD_WATCHDOG_SERVICE_FILE="$CASE/units/watchdog.service"; SYSTEMD_WATCHDOG_TIMER_FILE="$CASE/units/watchdog.timer"; OPENRC_SERVICE_FILE="$CASE/units/openrc"
  SERVICE_NAME=mihomo-manager; WATCHDOG_SERVICE_NAME=mihomo-manager-watchdog; WATCHDOG_TIMER_NAME=mihomo-manager-watchdog.timer
  EVENTS="$CASE/events"; SOURCE_ROOT="$CASE/source"; CRONTAB_FILE="$CASE/crontab"
  ASSETS=("$LIB_DIR" "$INSTALL_BIN" "$MTP_BIN" "$MIHOMO_BIN" "$CLOUDFLARED_BIN" "$WATCHDOG_TARGET" "$SYSTEMD_SERVICE_FILE" "$SYSTEMD_WATCHDOG_SERVICE_FILE" "$SYSTEMD_WATCHDOG_TIMER_FILE" "$OPENRC_SERVICE_FILE" "$NODES_FILE" "$SECRETS_FILE" "$CONFIG_FILE" "$SETTING_FILE" "$CERT_DIR" "$SYSCTL_D_DIR" "$RUNTIME_DIR/alpha.pid" "$RUNTIME_DIR/beta.pid" "$RUNTIME_DIR/sub-http.pid" "$RUNTIME_DIR/sub-tunnel.pid")
  export EVENTS
}

fingerprint() {
  local path item
  for path in "$BASE_DIR" "$RUNTIME_DIR" "$LOG_DIR"; do
    [ ! -d "$path" ] || printf 'DIRMODE\t%s\t%s\n' "${path#"$CASE"/}" "$(stat -c '%u:%g:%a' "$path")"
  done
  for path in "${ASSETS[@]}"; do
    # Shared dependencies commit independently; assert their exact publication
    # state separately instead of pretending the manager owns their old inode.
    if [ "$path" = "$MTP_BIN" ] || [ "$path" = "$CLOUDFLARED_BIN" ]; then continue; fi
    if [ -L "$path" ]; then printf 'LINK\t%s\t%s\n' "$path" "$(readlink "$path")"
    elif [ -d "$path" ]; then
      while IFS= read -r -d '' item; do
        printf 'MODE\t%s\t%s\n' "${item#"$CASE"/}" "$(stat -c '%u:%g:%a:%F' "$item")"
        if [ -f "$item" ]; then sha256sum "$item"; fi
      done < <(find "$path" -print0 | sort -z)
    elif [ -f "$path" ]; then printf 'MODE\t%s\t%s\n' "${path#"$CASE"/}" "$(stat -c '%u:%g:%a:%F' "$path")"; sha256sum "$path"
    else printf 'ABSENT\t%s\n' "${path#"$CASE"/}"; fi
  done
}
runtime_image() {
  local file
  for file in "$CASE"/services/* "$CRONTAB_FILE" "$CASE/sysctl.values"; do
    printf '%s\t' "${file#"$CASE"/}"
    if [ -f "$file" ]; then cat "$file"; else printf ABSENT; fi
    printf '\n'
  done
}
cleanup_processes() {
  local file="$1/processes" pid birth actual
  [ -f "$file" ] || return 0
  while read -r pid birth; do
      [ -r "/proc/$pid/stat" ] || continue
      actual="$(awk '{print $22}' "/proc/$pid/stat" 2>/dev/null)" || continue
      [ "$actual" != "$birth" ] || kill "$pid" 2>/dev/null || true
  done <"$file"
}

if [ "${1:-}" = --worker ]; then
  case_paths "$2"; FAIL_KIND="$3"; PROFILE="$4"; export FAIL_KIND
  chmod 755 "$CASE" "$(dirname "$CASE")"
  mkdir -p "$CASE/bin" "$CASE/units" "$CASE/services" "$CASE/proc" "$SYSCTL_D_DIR" "$BASE_DIR" "$RUNTIME_DIR" "$LOG_DIR" "$SOURCE_ROOT/lib" "$SOURCE_ROOT/metadata" "$SOURCE_ROOT/scripts"
  # shellcheck source=../lib/env.sh
  source "$ROOT/lib/env.sh"
  # shellcheck source=../lib/io.sh
  source "$ROOT/lib/io.sh"
  # shellcheck source=../lib/storage.sh
  source "$ROOT/lib/storage.sh"
  MM_TEST_MODE=1; MM_TEST_PROC_ROOT="$CASE/proc"; export MM_TEST_MODE MM_TEST_PROC_ROOT
  # shellcheck source=../lib/argo.sh
  source "$ROOT/lib/argo.sh"
  # shellcheck source=../lib/install.sh
  source "$ROOT/lib/install.sh"
  SCRIPT_VERSION=2.0.0; REPO_OWNER=famintt; REPO_NAME=Mihomo-Manager; PROJECT_NAME=fixture
  print_info() { printf 'INFO %s\n' "$*" >>"$EVENTS"; }
  print_ok() { printf 'OK %s\n' "$*" >>"$EVENTS"; }
  print_warn() { printf 'WARN %s\n' "$*" >>"$EVENTS"; }
  print_err() { printf 'ERROR %s\n' "$*" >>"$EVENTS"; }
  command_exists() { case "$1" in crontab | sysctl) return 0;; *) command -v "$1" >/dev/null 2>&1;; esac; }
  ensure_dependencies() { return 0; }
  systemd_available() { return 0; }
  openrc_available() { return 1; }
  detect_arch() { printf amd64; }
  mihomo_safe_paths() { printf '%s' "$BASE_DIR"; }
  argo_required() { return 0; }
  iter_node_tags() { printf 'alpha\nbeta\n'; }
  node_value() { printf vless-argo; }
  sub_local_port() { printf 20001; }
  sub_http_pid_file() { printf '%s/sub-http.pid' "$RUNTIME_DIR"; }
  sub_tunnel_pid_file() { printf '%s/sub-tunnel.pid' "$RUNTIME_DIR"; }
  managed_pid_read() {
    local pid birth now
    [ -f "$1" ] || return 1
    read -r pid birth <"$1" || return 1
    [[ "$pid" =~ ^[0-9]+$ && "$birth" =~ ^[0-9]+$ ]] && [ -r "/proc/$pid/stat" ] || return 1
    now="$(awk '{print $22}' "/proc/$pid/stat")" || return 1
    [ "$now" = "$birth" ] && kill -0 "$pid" 2>/dev/null || return 1
    printf '%s\t%s' "$pid" "$birth"
  }
  argo_node_running() { managed_pid_read "$RUNTIME_DIR/$1.pid" >/dev/null; }
  spawn_owned() {
    local pid birth
    sleep 300 & pid=$!
    birth="$(awk '{print $22}' "/proc/$pid/stat")"
    printf '%s %s\n' "$pid" "$birth" >"$RUNTIME_DIR/$1.pid"
    printf '%s %s\n' "$pid" "$birth" >>"$CASE/processes"
  }
  stop_argo_node() {
    local identity pid
    printf 'stop-argo %s\n' "$1" >>"$EVENTS"
    if identity="$(managed_pid_read "$RUNTIME_DIR/$1.pid")"; then pid="${identity%%$'\t'*}"; kill "$pid" 2>/dev/null || return 1; fi
    rm -f -- "$RUNTIME_DIR/$1.pid"
  }
  stop_all_argo_nodes() { printf 'UNEXPECTED stop-all-argo\n' >>"$EVENTS"; return 1; }
  sub_stop() { printf 'UNEXPECTED sub-stop\n' >>"$EVENTS"; return 1; }
  sub_migrate() { printf 'UNEXPECTED sub-migrate\n' >>"$EVENTS"; return 1; }
  restart_all_argo_nodes() { printf 'restart-argo\n' >>"$EVENTS"; spawn_owned alpha; }
  service_state() { if [ "$(cat "$CASE/services/$SERVICE_NAME.active")" = true ]; then printf 运行中; else printf 已停止; fi; }
  systemctl() {
    local op="$1" unit="${*: -1}" state
    printf 'systemctl %s\n' "$*" >>"$EVENTS"
    case "$op" in
      is-active) [ "$(cat "$CASE/services/$unit.active")" = true ];;
      is-enabled)
        state="$(cat "$CASE/services/$unit.enabled")"
        [ "${2:-}" = --quiet ] || printf '%s\n' "$state"
        [ "$state" = enabled ] || [ "$state" = enabled-runtime ];;
      start)
        if [ "$FAIL_KIND" = recover-start ] && [ -f "$CASE/start-failed" ] && [ "$unit" = "$SERVICE_NAME" ]; then return 1; fi
        printf true >"$CASE/services/$unit.active";;
      stop) printf false >"$CASE/services/$unit.active";;
      enable) if [ "${2:-}" = --runtime ]; then state=enabled-runtime; else state=enabled; fi; printf '%s' "$state" >"$CASE/services/$unit.enabled";;
      disable) printf disabled >"$CASE/services/$unit.enabled";;
      daemon-reload) return 0;;
      *) printf 'UNEXPECTED systemctl %s\n' "$*" >>"$EVENTS"; return 1;;
    esac
  }
  crontab() { case "${1:-}" in -l) [ -f "$CRONTAB_FILE" ] && cat "$CRONTAB_FILE";; -r) rm -f "$CRONTAB_FILE";; *) cp -- "$1" "$CRONTAB_FILE";; esac; }
  stop_service() { printf 'stop-main\n' >>"$EVENTS"; systemctl stop "$SERVICE_NAME"; }
  start_service() {
    printf 'start-main\n' >>"$EVENTS"
    systemctl start "$SERVICE_NAME" || return 1
    case "$FAIL_KIND" in start | recover-sysctl | recover-start | rollback-INT | rollback-TERM) touch "$CASE/start-failed"; return 1;; esac
  }
  create_systemd_units() {
    printf new-main >"$SYSTEMD_SERVICE_FILE"; printf new-watchdog >"$SYSTEMD_WATCHDOG_SERVICE_FILE"; printf new-timer >"$SYSTEMD_WATCHDOG_TIMER_FILE"
    systemctl enable "$SERVICE_NAME"
  }
  ensure_watchdog_enabled() { systemctl enable "$WATCHDOG_TIMER_NAME" && systemctl start "$WATCHDOG_TIMER_NAME"; }
  ensure_low_memory_guard() { return 0; }
  render_config() {
    printf 'render\n' >>"$EVENTS"
    printf 'new-config\n' >"$CONFIG_FILE"; printf '{"new":{}}\n' >"$NODES_FILE"; printf '{"new-secret":{}}\n' >"$SECRETS_FILE"; printf '{"updated":true}\n' >"$SETTING_FILE"
    printf 'new-cert\n' >"$CERT_DIR/new.pem"
    case "$FAIL_KIND" in fatal) fatal injected-fatal;; INT | TERM) kill -s "$FAIL_KIND" "$BASHPID"; return 99;; config-render) return 1;; esac
  }
  # Core uses the tune module's public transaction seam. No real sysctl is run.
  net_tune_requested() { return 0; }
  get_tcp_buffer_cap_mb() { printf 16; }
  net_tune_owned_file() { [ -f "$1" ] && [ ! -L "$1" ] && grep -Fxq '# Managed by Mihomo-Manager' "$1"; }
  net_tune_runtime_snapshot() {
    [ -d "$1" ] && [ ! -L "$1" ] && [ "$(stat -c '%a:%u' "$1")" = "700:$EUID" ] || return 1
    cp "$CASE/sysctl.values" "$1/originals.tsv" || return 1
    : >"$1/written.keys"; : >"$1/restored.keys"
    NET_TUNE_RUNTIME_SNAPSHOT_DIR="$1"
  }
  net_tune_runtime_restore() {
    printf 'restore-sysctl\n' >>"$EVENTS"
    [ "$FAIL_KIND" != recover-sysctl ] || return 1
    case "$FAIL_KIND" in rollback-INT | rollback-TERM) kill -s "${FAIL_KIND#rollback-}" "$BASHPID"; printf 'recovery-signal-ignored\n' >>"$EVENTS";; esac
    cp "$1/originals.tsv" "$CASE/sysctl.values"
  }
  apply_network_tune() {
    printf 'tune\n' >>"$EVENTS"
    printf 'net.core.rmem_max\t16777216\nnet.core.wmem_max\t16777216\n' >"$CASE/sysctl.values"
    printf 'net.core.rmem_max\nnet.core.wmem_max\n' >"$NET_TUNE_RUNTIME_SNAPSHOT_DIR/written.keys"
    printf '# Managed by Mihomo-Manager\nnew=1\n' >"$SYSCTL_D_DIR/99-mihomo-manager-net-tune.conf"
    rm -f -- "$SYSCTL_D_DIR/98-mihomo-manager-net-tune-extra.conf"
    case "$FAIL_KIND" in tune) return 1;; tune-INT) return 130;; tune-TERM) return 143;; esac
    return 0
  }
  eval "$(declare -f sanitize_permissions | sed '1s/sanitize_permissions/actual_sanitize_permissions/')"
  sanitize_permissions() { actual_sanitize_permissions || return 1; [ "$FAIL_KIND" != after-argo ]; }
  mv() {
    local target="${*: -1}" source="${*: -2:1}" shared_publish=""
    if [[ "$source" = *.mm-new.* ]] && { [ "$target" = "$MTP_BIN" ] || [ "$target" = "$CLOUDFLARED_BIN" ]; }; then shared_publish="$target"; fi
    if [[ "$source" = *.mm-new.* ]] && { [ "$target" = "$MIHOMO_BIN" ] || [ "$target" = "$CLOUDFLARED_BIN" ]; }; then
      [ "$(dirname "$source")" = "$(dirname "$target")" ] || { printf 'UNEXPECTED cross-filesystem-rename\n' >>"$EVENTS"; return 1; }
      printf 'atomic %s\n' "$target" >>"$EVENTS"
      if { [ "$FAIL_KIND" = publish-mihomo ] && [ "$target" = "$MIHOMO_BIN" ]; } || { [ "$FAIL_KIND" = publish-cloudflared ] && [ "$target" = "$CLOUDFLARED_BIN" ]; }; then return 1; fi
    fi
    command mv "$@" || return 1
    if [ -n "$shared_publish" ]; then printf 'shared-published %s\n' "$shared_publish" >>"$EVENTS"; fi
  }
  download_file_multi() {
    local out="$1" name
    name="${out##*/}"
    printf 'download %s\n' "$name" >>"$EVENTS"
    if { [ "$FAIL_KIND" = download-mihomo ] && [ "$name" = mihomo.gz ]; } || { [ "$FAIL_KIND" = download-cloudflared ] && [ "$name" = cloudflared ]; }; then return 1; fi
    cp -- "$CASE/downloads/$name" "$out" || return 1
    if { [ "$FAIL_KIND" = digest-mihomo ] && [ "$name" = mihomo.gz ]; } || { [ "$FAIL_KIND" = digest-cloudflared ] && [ "$name" = cloudflared ]; }; then printf tamper >>"$out"; fi
    if [ "$FAIL_KIND" = child-owner ] && [ "$name" = mihomo.gz ]; then
      if ( setup_common_traps; fatal child-fatal ); then return 1; fi
      [ -n "$_CORE_TRANSACTION_DIR" ] && [ "$_CORE_TRANSACTION_OWNER" = "$BASHPID" ] && [ ! -f "$_CORE_TRANSACTION_DIR/status" ] || return 1
      printf 'child-has-no-authority\n' >>"$EVENTS"
    fi
  }
  mkdir -p "$CASE/downloads"
  cat >"$CASE/downloads/mihomo" <<'MIHOMO'
#!/usr/bin/env bash
set -eu
printf 'candidate-mihomo %s %s\n' "$0" "$*" >>"$EVENTS"
if [ "${1:-}" = -v ]; then
  [ "$FAIL_KIND" != run-mihomo ] || exit 7
  if [ "$FAIL_KIND" = version-mihomo ]; then printf 'Mihomo Meta v9.0.0 linux amd64\n'; else printf 'Mihomo Meta v2.0.0 linux amd64\n'; fi
else
  [ "$FAIL_KIND" != config-existing ] || exit 8
  [ -n "${SAFE_PATHS:-}" ]
fi
MIHOMO
  cat >"$CASE/downloads/cloudflared" <<'CLOUDFLARED'
#!/usr/bin/env bash
set -eu
printf 'candidate-cloudflared %s %s\n' "$0" "$*" >>"$EVENTS"
[ "$FAIL_KIND" != run-cloudflared ] || exit 7
if [ "$FAIL_KIND" = version-cloudflared ]; then printf 'cloudflared version 2099.1.1 fixture\n'; else printf 'cloudflared version 2026.1.1 fixture\n'; fi
CLOUDFLARED
  gzip -c "$CASE/downloads/mihomo" >"$CASE/downloads/mihomo.gz"
  [ "$FAIL_KIND" != gzip ] || printf invalid-gzip >"$CASE/downloads/mihomo.gz"
  MIHOMO_VERSION=v2.0.0; MIHOMO_VERSION_PLAIN=2.0.0; CLOUDFLARED_VERSION=2026.1.1
  declare -A MIHOMO_ASSET=([amd64]=mihomo.gz) MIHOMO_SHA256=([amd64]="$(sha256_file "$CASE/downloads/mihomo.gz")")
  declare -A CLOUDFLARED_ASSET=([amd64]=cloudflared) CLOUDFLARED_SHA256=([amd64]="$(sha256_file "$CASE/downloads/cloudflared")")
  printf 'v2.0.0\n' >"$SOURCE_ROOT/VERSION"; printf 'fixture readme\n' >"$SOURCE_ROOT/README.md"
  printf '#!/usr/bin/env bash\nSCRIPT_VERSION="2.0.0"\nREPO_OWNER="famintt"\n' >"$SOURCE_ROOT/mm.sh"
  printf '#!/usr/bin/env bash\nSCRIPT_VERSION="2.0.0"\n' >"$SOURCE_ROOT/mtp.sh"
  printf '#!/usr/bin/env bash\n: new-watchdog\n' >"$SOURCE_ROOT/scripts/watchdog.sh"
  printf '#!/usr/bin/env bash\nMM_MODULES=(env)\n: new-library\n' >"$SOURCE_ROOT/lib/env.sh"
  printf 'REPO_OWNER="famintt"\n' >"$SOURCE_ROOT/metadata/upstream.env"
  printf 'net.core.rmem_max\t212992\nnet.core.wmem_max\t212992\n' >"$CASE/sysctl.values"
  printf 'backup-job\n*/5 * * * * %s\n' "$WATCHDOG_TARGET" >"$CRONTAB_FILE"
  for unit in "$SERVICE_NAME" "$WATCHDOG_SERVICE_NAME" "$WATCHDOG_TIMER_NAME"; do printf false >"$CASE/services/$unit.active"; printf disabled >"$CASE/services/$unit.enabled"; done
  if [ "$PROFILE" != first ]; then
    mkdir -p "$LIB_DIR" "$CERT_DIR"; chmod 700 "$LIB_DIR" "$CERT_DIR"
    printf 'old-lib\n' >"$LIB_DIR/env.sh"; printf old-version >"$LIB_DIR/VERSION"; printf old-upstream >"$UPSTREAM_ENV"
    for path in "$INSTALL_BIN" "$MTP_BIN" "$MIHOMO_BIN" "$CLOUDFLARED_BIN" "$WATCHDOG_TARGET"; do printf 'old-%s\n' "${path##*/}" >"$path"; chmod 755 "$path"; done
    for path in "$SYSTEMD_SERVICE_FILE" "$SYSTEMD_WATCHDOG_SERVICE_FILE" "$SYSTEMD_WATCHDOG_TIMER_FILE" "$OPENRC_SERVICE_FILE"; do printf 'old-unit-%s\n' "${path##*/}" >"$path"; chmod 644 "$path"; done
    printf '{"alpha":{"protocol":"vless-argo"},"beta":{"protocol":"vless-argo"}}\n' >"$NODES_FILE"
    printf '{"alpha":{"uuid":"old-secret"}}\n' >"$SECRETS_FILE"
    printf 'old-config\n' >"$CONFIG_FILE"; printf '{"old":true}\n' >"$SETTING_FILE"; printf old-cert >"$CERT_DIR/old.pem"
    chmod 640 "$NODES_FILE" "$SECRETS_FILE" "$CONFIG_FILE" "$SETTING_FILE" "$CERT_DIR/old.pem"
    chmod 750 "$BASE_DIR" "$RUNTIME_DIR" "$LOG_DIR" "$CERT_DIR"
    if [ "$EUID" = 0 ]; then chown 0:65534 "$BASE_DIR" "$RUNTIME_DIR" "$LOG_DIR" "$CERT_DIR" "$NODES_FILE" "$SECRETS_FILE" "$CONFIG_FILE" "$SETTING_FILE" "$CERT_DIR/old.pem"; fi
    printf '# Managed by Mihomo-Manager\nold=1\n' >"$SYSCTL_D_DIR/99-mihomo-manager-net-tune.conf"
    printf '# Managed by Mihomo-Manager\nlegacy=1\n' >"$SYSCTL_D_DIR/98-mihomo-manager-net-tune-extra.conf"
    chmod 644 "$SYSCTL_D_DIR"/*.conf
    printf enabled-runtime >"$CASE/services/$SERVICE_NAME.enabled"
    printf enabled >"$CASE/services/$WATCHDOG_TIMER_NAME.enabled"; printf true >"$CASE/services/$WATCHDOG_TIMER_NAME.active"
    if [ "$PROFILE" = active ]; then
      printf true >"$CASE/services/$SERVICE_NAME.active"
      spawn_owned alpha; spawn_owned sub-http; spawn_owned sub-tunnel
    fi
  fi
  if [ "$FAIL_KIND" = foreign-tune ]; then printf 'administrator-owned\n' >"$SYSCTL_D_DIR/99-mihomo-manager-net-tune.conf"; fi
  if [ "$FAIL_KIND" = symlink-tune ]; then mv "$SYSCTL_D_DIR/99-mihomo-manager-net-tune.conf" "$CASE/foreign.conf"; ln -s "$CASE/foreign.conf" "$SYSCTL_D_DIR/99-mihomo-manager-net-tune.conf"; fi
  mkdir "$CASE/shared-before"
  for path in "$MTP_BIN" "$CLOUDFLARED_BIN"; do [ ! -f "$path" ] || cp -p -- "$path" "$CASE/shared-before/${path##*/}"; done
  fingerprint >"$CASE/before.assets"; runtime_image >"$CASE/before.runtime"
  setup_common_traps
  if install_core; then result=0; else result=$?; fi
  printf '%s\n' "$result" >"$CASE/result"
  if [ -n "${_CORE_RECOVERY_FAILED_DIR:-}" ]; then
    printf '%s\n' "$_CORE_RECOVERY_FAILED_DIR" >"$CASE/recovery-failed"
    if install_core; then printf 'UNEXPECTED allowed-after-failed-recovery\n' >>"$EVENTS"; exit 92; fi
  fi
  exit "$result"
fi

TEMP="$(mktemp -d)"
cleanup() { local dir; for dir in "$TEMP"/*; do [ ! -d "$dir" ] || cleanup_processes "$dir"; done; rm -rf -- "$TEMP"; }
trap cleanup EXIT
COUNT=0
fail_test() { printf 'FAIL %s\n' "$*" >&2; [ ! -f "${CASE:-}/output" ] || cat "$CASE/output" >&2; [ ! -f "${EVENTS:-}" ] || tail -n 40 "$EVENTS" >&2; exit 1; }
ok() { COUNT=$((COUNT+1)); printf 'ok %s - %s\n' "$COUNT" "$*"; }
run_case() {
  local kind="$1" profile="${2:-active}" status=0 txn expected
  case_paths "$TEMP/$kind-$profile"; mkdir -p "$CASE"
  bash "$SELF" --worker "$CASE" "$kind" "$profile" >"$CASE/output" 2>&1 || status=$?
  fingerprint >"$CASE/after.assets"; runtime_image >"$CASE/after.runtime"
  for path in "$MTP_BIN" "$CLOUDFLARED_BIN"; do
    if grep -Fxq "shared-published $path" "$EVENTS"; then
      case "$path" in "$MTP_BIN") expected="$CASE/source/mtp.sh" ;; *) expected="$CASE/downloads/cloudflared" ;; esac
      cmp -s "$path" "$expected" || fail_test "$kind: verified shared publication was deleted or reverted"
    elif [ -f "$CASE/shared-before/${path##*/}" ]; then
      cmp -s "$path" "$CASE/shared-before/${path##*/}" || fail_test "$kind: untouched shared dependency changed"
    else [ ! -e "$path" ] || fail_test "$kind: unverified shared dependency appeared"; fi
  done
  if grep -Fq UNEXPECTED "$EVENTS"; then fail_test "$kind: unsafe or unrelated operation"; fi
  txn="$(find "$BASE_DIR/backups" -maxdepth 1 -type d -name '.core-transaction.*' -print -quit)"
  [ -n "$txn" ] && [ "$(stat -c '%a:%u' "$txn")" = "700:$EUID" ] || fail_test "$kind: no private recovery generation"
  case "$kind" in
    success | child-owner | tune)
      [ "$status" = 0 ] && [ "$(cat "$txn/status")" = committed ] || fail_test "$kind: update did not commit"
      [ -f "$txn/assets/present.0" ] || [ "$profile" = first ] || fail_test "$kind: old binary lost"
      [ -f "$txn/state/MANIFEST.sha256" ] && [ -f "$txn/CORE-MANIFEST.sha256" ] || fail_test "$kind: state recovery materials lost"
      grep -Fq 'Mihomo Meta' "$MIHOMO_BIN" && grep -Fq 'cloudflared version' "$CLOUDFLARED_BIN" || fail_test "$kind: candidate bytes absent"
      [ "$(grep -c '^atomic ' "$EVENTS")" = 2 ] || fail_test "$kind: expected two same-directory binary publications"
      if [ "$profile" = first ]; then
        [ "$(cat "$CASE/services/$SERVICE_NAME.active")" = true ] && [ "$(cat "$CASE/services/$WATCHDOG_TIMER_NAME.active")" = true ] || fail_test 'first install did not retain startup semantics'
      else
        diff -u <(sed '/^sysctl.values[[:space:]]/,$d' "$CASE/before.runtime") <(sed '/^sysctl.values[[:space:]]/,$d' "$CASE/after.runtime") || fail_test "$kind: prior service enable/active or cron state changed"
        if [ "$profile" = stopped ] && grep -q '^start-main$' "$EVENTS"; then fail_test 'stopped installation was started'; fi
        if grep -Eq '^(stop-argo|restart-argo)' "$EVENTS"; then fail_test "$kind: existing dependent process restarted"; fi
      fi
      [ "$kind" != child-owner ] || grep -Fq child-has-no-authority "$EVENTS" || fail_test 'child exited with transaction authority'
      if [ "$kind" = tune ]; then
        [ "$(cat "$CASE/sysctl.values")" = $'net.core.rmem_max\t212992\nnet.core.wmem_max\t212992' ] || fail_test 'soft tune failure did not restore runtime sysctl values'
        diff -u <(grep 'sysctl.d/9[89]-mihomo-manager-net-tune' "$CASE/before.assets") <(grep 'sysctl.d/9[89]-mihomo-manager-net-tune' "$CASE/after.assets") || fail_test 'soft tune failure did not restore both tuning files'
        grep -Fq '网络调优未应用' "$EVENTS" || fail_test 'soft tune failure warning missing'
      fi
      ok "$kind/$profile: verified candidates, atomic publish, retained recovery and prior lifecycle";;
    recover-sysctl | recover-start)
      [ "$status" != 0 ] && [ -s "$CASE/recovery-failed" ] && [ ! -f "$txn/status" ] || fail_test "$kind: incomplete restore reported success"
      [ -f "$txn/assets/0" ] && [ -f "$txn/state/MANIFEST.sha256" ] && [ -f "$txn/sysctl/originals.tsv" ] || fail_test "$kind: recovery evidence discarded"
      diff -u "$CASE/before.assets" "$CASE/after.assets" || fail_test "$kind: old asset bytes not restored"
      [ "$(cat "$CASE/services/$SERVICE_NAME.active")" = false ] || fail_test "$kind: failed recovery started unsafe main service"
      ok "$kind: old assets recovered, service stopped, private materials retained and retry refused";;
    *)
      expected=1; case "$kind" in INT | tune-INT) expected=130;; TERM | tune-TERM) expected=143;; esac
      [ "$status" = "$expected" ] || fail_test "$kind: expected status $expected got $status"
      diff -u "$CASE/before.assets" "$CASE/after.assets" || fail_test "$kind: old assets changed"
      diff -u "$CASE/before.runtime" "$CASE/after.runtime" || fail_test "$kind: prior lifecycle/sysctl changed"
      if [ "$profile" != first ] && [ "$EUID" = 0 ]; then
        setpriv --reuid=65534 --regid=65534 --clear-groups test -r "$CONFIG_FILE" &&
          setpriv --reuid=65534 --regid=65534 --clear-groups test -r "$CERT_DIR/old.pem" || fail_test "$kind: old unprivileged service cannot read restored assets"
      fi
      case "$kind" in rollback-INT | rollback-TERM) grep -Fq recovery-signal-ignored "$EVENTS" || fail_test 'recovery was interrupted by a signal';; esac
      [ "$(cat "$txn/status")" = rolled-back ] || fail_test "$kind: rollback completion missing"
      if [[ "$kind" = download-* || "$kind" = digest-* || "$kind" = run-* || "$kind" = version-* || "$kind" = config-existing || "$kind" = gzip ]]; then
        if grep -q '^atomic ' "$EVENTS"; then fail_test "$kind: binary publication preceded validation"; fi
      fi
      if [ "$profile" = active ] && grep -Eq '^(stop-argo|restart-argo)' "$EVENTS"; then fail_test "$kind: prior dependent process changed"; fi
      ok "$kind/$profile: exclusive assets/lifecycle restored; verified shared publications retained";;
  esac
  cleanup_processes "$CASE"
}
for failure in download-mihomo download-cloudflared digest-mihomo digest-cloudflared gzip run-mihomo run-cloudflared version-mihomo version-cloudflared config-existing publish-mihomo publish-cloudflared config-render tune tune-INT tune-TERM start fatal INT TERM rollback-INT rollback-TERM foreign-tune symlink-tune; do run_case "$failure"; done
run_case after-argo first
run_case config-render stopped
run_case recover-sysctl
run_case recover-start
run_case success active
run_case success stopped
run_case success first
run_case child-owner active
printf 'core transaction audit: %s checks passed\n' "$COUNT"
