#!/usr/bin/env bash
set -eEuo pipefail
umask 077
ROOT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
unsafe_pid=
cleanup() {
  if [[ "${unsafe_pid:-}" =~ ^[1-9][0-9]*$ ]]; then
    kill "$unsafe_pid" 2>/dev/null || true
    wait "$unsafe_pid" 2>/dev/null || true
  fi
  rm -rf -- "$TEST_ROOT"
}
trap cleanup EXIT
export BASE_DIR="$TEST_ROOT/etc" LIB_DIR="$TEST_ROOT/lib" INSTALL_BIN="$TEST_ROOT/mm"
export LOCK_ROOT="$TEST_ROOT/locks" LOCK_FILE="$TEST_ROOT/locks/audit.lock"
export MM_TEST_MODE=1 HOME="$TEST_ROOT/home" XDG_CONFIG_HOME="$TEST_ROOT/home/.config" MM_TEST_PROC_ROOT="$TEST_ROOT/proc"
export OTTER_SYSTEMD_UNIT_DIR="$TEST_ROOT/systemd"
mkdir -p "$HOME" "$OTTER_SYSTEMD_UNIT_DIR" "$BASE_DIR/otter/bin" "$LIB_DIR" "$MM_TEST_PROC_ROOT"
source "$ROOT_DIR/mm.sh"
init_storage

pass=0 fail=0
assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then pass=$((pass+1)); else printf 'FAIL: %s expected=[%s] actual=[%s]\n' "$label" "$expected" "$actual" >&2; fail=$((fail+1)); fi
}
assert_result() {
  local label="$1" expected="$2" actual; shift 2
  if "$@" >/dev/null 2>&1; then actual=0; else actual=$?; fi
  if [ "$expected" = "$actual" ]; then pass=$((pass+1)); else printf 'FAIL: %s status=%s expected=%s\n' "$label" "$actual" "$expected" >&2; fail=$((fail+1)); fi
}
print_info() { :; }
print_ok() { :; }
print_warn() { :; }
print_err() { :; }
archive_checksums() { (cd "$1" && sha256sum -c SHA256SUMS); }
systemd_available() { return 0; }
openrc_available() { return 1; }
EVENTS="$TEST_ROOT/systemctl.log"
systemctl() {
  printf '%s\n' "$*" >>"$EVENTS"
  case "${1:-}" in
    is-active|is-enabled) return 1 ;;
    show) printf '%s\n' "${MOCK_ACTIVE_STATE:-inactive}"; return 0 ;;
    disable|daemon-reload) return 0 ;;
    *) return 1 ;;
  esac
}
make_unit() {
  local tag="$1" dir="$BASE_DIR/otter/$1" unit
  mkdir -p "$dir"
  unit="$(otter_legacy_unit_name "$tag")"
  cat >"$OTTER_SYSTEMD_UNIT_DIR/$unit" <<UNIT
[Unit]
Description=Otter Proxy Server ($tag)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictSUIDSGID=yes
RestrictNamespaces=yes
LockPersonality=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
ReadWritePaths=$dir
WorkingDirectory=$dir
Environment=LD_PRELOAD=$BASE_DIR/otter/bin/librescompat.so
ExecStart=$BASE_DIR/otter/bin/otter-server run --config $dir/server.toml
Restart=on-failure
RestartSec=3
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
UNIT
  printf '%s' "$OTTER_SYSTEMD_UNIT_DIR/$unit"
}
make_config() {
  local dir="$BASE_DIR/otter/$1"
  mkdir -p "$dir"
  printf 'cert_file = "%s/server.crt"\nkey_file = "%s/server.key"\n' "$dir" "$dir" >"$dir/server.toml"
  : >"$dir/server.crt"; : >"$dir/server.key"; printf 'keep-me\n' >"$dir/operator-note"
}

assert_eq 'legacy prefixed tag maps to old unit name' otter-edge.service "$(otter_legacy_unit_name otter-edge)"
UNIT_FILE="$(make_unit otter-edge)"
make_config otter-edge
assert_result 'historical musl unit is owned' 0 otter_legacy_unit_owned "$UNIT_FILE" otter-edge
cp "$UNIT_FILE" "$TEST_ROOT/unit.good"
printf 'ExecStartPost=/bin/false\n' >>"$UNIT_FILE"
assert_result 'extra unit hook is rejected' 1 otter_legacy_unit_owned "$UNIT_FILE" otter-edge
cp "$TEST_ROOT/unit.good" "$UNIT_FILE"
mkdir "$UNIT_FILE.d"
assert_result 'unit drop-in is rejected' 1 otter_legacy_unit_owned "$UNIT_FILE" otter-edge
rmdir "$UNIT_FILE.d"

# An active unrelated PID in a legacy pid file must never be stopped or adopted.
printf '{"unsafe":{"protocol":"otter","port":24001}}\n' >"$NODES_FILE"
printf '{"unsafe":{"token":"x"}}\n' >"$SECRETS_FILE"
mkdir -p "$BASE_DIR/otter/unsafe"
sleep 60 &
unsafe_pid=$!
printf '%s\n' "$unsafe_pid" >"$BASE_DIR/otter/unsafe/pid"
mkdir -p "$MM_TEST_PROC_ROOT/$unsafe_pid"
ln -s /bin/sleep "$MM_TEST_PROC_ROOT/$unsafe_pid/exe"
printf '%s\0' /bin/sleep 60 >"$MM_TEST_PROC_ROOT/$unsafe_pid/cmdline"
printf '%s (sleep) S' "$unsafe_pid" >"$MM_TEST_PROC_ROOT/$unsafe_pid/stat"
for _ in {1..18}; do printf ' 0' >>"$MM_TEST_PROC_ROOT/$unsafe_pid/stat"; done
printf ' 999000\n' >>"$MM_TEST_PROC_ROOT/$unsafe_pid/stat"
assert_result 'unverified active PID is rejected' 1 otter_legacy_tag_preflight unsafe
if kill -0 "$unsafe_pid" 2>/dev/null; then pass=$((pass+1)); else printf 'FAIL: unrelated test child was stopped\n' >&2; fail=$((fail+1)); fi
kill "$unsafe_pid" 2>/dev/null || true
wait "$unsafe_pid" 2>/dev/null || true
rm -rf -- "${MM_TEST_PROC_ROOT:?}/$unsafe_pid"
unsafe_pid=
rm -rf "$BASE_DIR/otter/unsafe"

# Failed node deletion restores legacy rows and never cleans sidecars.
printf '{"remove":{"protocol":"socks5","name":"Remove","port":24002},"otter-edge":{"protocol":"otter","name":"Legacy","port":24003}}\n' >"$NODES_FILE"
printf '{"remove":{"password":"p"},"otter-edge":{"token":"t"}}\n' >"$SECRETS_FILE"
: >"$EVENTS"
stop_argo_node() { return 0; }
stop_all_argo_nodes() { return 0; }
start_service() { return 0; }
restart_all_argo_nodes() { return 0; }
stop_service() { [ "${MM_PRESERVE_LEGACY_OTTER:-0}" = 1 ]; }
remove_node_certificates() { return 0; }
stack_transaction_available() { return 0; }
acquire_lock() { LOCK_HELD=true; LOCK_OWNER_PID="$BASHPID"; }
# These assignments are consumed by the transaction's indirect lock callback.
# shellcheck disable=SC2034
release_lock() { LOCK_HELD=false; LOCK_OWNER_PID=""; }
invalidate_port_caches() { return 0; }
reload_service() { return 0; }
sanitize_permissions() { return 0; }
# This mock is called by the transaction through a function lookup.
# shellcheck disable=SC2317
render_config() { return 1; }
if delete_nodes_transaction remove; then printf 'FAIL: forced render failure unexpectedly committed\n' >&2; fail=$((fail+1)); else pass=$((pass+1)); fi
assert_eq 'rollback restores selected row' true "$(jq -r 'has("remove")' "$NODES_FILE")"
assert_eq 'rollback restores legacy Otter row' true "$(jq -r 'has("otter-edge")' "$NODES_FILE")"
assert_eq 'rollback keeps legacy unit' true "$([ -f "$UNIT_FILE" ] && printf true || printf false)"
assert_eq 'rollback keeps server config' true "$([ -f "$BASE_DIR/otter/otter-edge/server.toml" ] && printf true || printf false)"
if grep -Fq 'disable --now' "$EVENTS"; then printf 'FAIL: rollback stopped the old unit\n' >&2; fail=$((fail+1)); else pass=$((pass+1)); fi
if compgen -G "$BASE_DIR/backups/*/otter-tags.tsv" >/dev/null; then pass=$((pass+1)); else printf 'FAIL: rollback lost its recovery tag file\n' >&2; fail=$((fail+1)); fi
rm -f -- "$BASE_DIR"/backups/*/otter-tags.tsv

# Successful deletion retires remaining legacy records before render, then cleans after commit.
render_config() {
  jq -e '[.[] | select(.protocol == "otter")] | length == 0' "$NODES_FILE" >/dev/null || return 1
  printf 'rendered\n' >"$CONFIG_FILE"
}
: >"$EVENTS"
: >"$BASE_DIR/otter/bin/otter-server"
if delete_nodes_transaction remove; then pass=$((pass+1)); else printf 'FAIL: valid node deletion failed\n' >&2; fail=$((fail+1)); fi
assert_eq 'selected row deleted' false "$(jq -r 'has("remove")' "$NODES_FILE")"
assert_eq 'legacy row retired before render' false "$(jq -r 'has("otter-edge")' "$NODES_FILE")"
assert_eq 'owned legacy unit removed after commit' false "$([ -f "$UNIT_FILE" ] && printf true || printf false)"
assert_eq 'owned legacy config removed after commit' false "$([ -f "$BASE_DIR/otter/otter-edge/server.toml" ] && printf true || printf false)"
assert_eq 'unrecognized user file preserved' true "$([ -f "$BASE_DIR/otter/otter-edge/operator-note" ] && printf true || printf false)"
OTTER_ARCHIVE="$BASE_DIR/backups/otter-retired/otter-edge"
assert_eq 'committed retirement archive exists' true "$([ -d "$OTTER_ARCHIVE" ] && printf true || printf false)"
assert_eq 'archive directory is private' 700 "$(stat -c %a "$OTTER_ARCHIVE")"
assert_eq 'archive checksum manifest is private' 600 "$(stat -c %a "$OTTER_ARCHIVE/SHA256SUMS")"
assert_result 'archive checksums validate' 0 archive_checksums "$OTTER_ARCHIVE"
assert_eq 'archive completion marker exists' true "$([ -f "$OTTER_ARCHIVE/COMPLETE" ] && printf true || printf false)"
assert_eq 'retired binary removed after archive' false "$([ -e "$BASE_DIR/otter/bin/otter-server" ] && printf true || printf false)"
if compgen -G "$BASE_DIR/backups/*/otter-tags.tsv" >/dev/null; then printf 'FAIL: successful cleanup left private tag file\n' >&2; fail=$((fail+1)); else pass=$((pass+1)); fi

# Core cleanup is invoked only from the committed install branch and is independently retryable.
assert_eq 'core commit invokes post-commit Otter retirement' true "$(grep -Fq 'install_core_retire_committed_otter "$txn"' "$ROOT_DIR/lib/install.sh" && printf true || printf false)"
mkdir -m 0700 "$TEST_ROOT/core-txn"
printf 'core-commit\n' >"$TEST_ROOT/core-txn/otter-tags.tsv"; chmod 0600 "$TEST_ROOT/core-txn/otter-tags.tsv"
UNIT_FILE="$(make_unit core-commit)"; make_config core-commit; mkdir -p "$BASE_DIR/otter/bin"; : >"$BASE_DIR/otter/bin/otter-server"
assert_result 'committed core retirement cleans legacy artifacts' 0 install_core_retire_committed_otter "$TEST_ROOT/core-txn"
assert_eq 'core retirement archives the legacy config' true "$([ -f "$BASE_DIR/backups/otter-retired/core-commit/server.toml" ] && printf true || printf false)"
assert_eq 'core retirement removes old unit after archive' false "$([ -f "$UNIT_FILE" ] && printf true || printf false)"
assert_eq 'core retirement removes old executable after archive' false "$([ -e "$BASE_DIR/otter/bin/otter-server" ] && printf true || printf false)"

# Process-only discovery uses a synthetic proc tree; no live process is signaled.
make_config process-only
mkdir -p "$BASE_DIR/otter/bin"
: >"$BASE_DIR/otter/bin/otter-server"
MM_TEST_PROC_ROOT="$TEST_ROOT/proc"; mkdir -p "$MM_TEST_PROC_ROOT/424242"
export MM_TEST_PROC_ROOT
ln -s "$BASE_DIR/otter/bin/otter-server" "$MM_TEST_PROC_ROOT/424242/exe"
printf '%s\0' "$BASE_DIR/otter/bin/otter-server" run --config "$BASE_DIR/otter/process-only/server.toml" >"$MM_TEST_PROC_ROOT/424242/cmdline"
printf '424242 (otter-server) S' >"$MM_TEST_PROC_ROOT/424242/stat"
for _ in {1..18}; do printf ' 0' >>"$MM_TEST_PROC_ROOT/424242/stat"; done
printf ' 987654\n' >>"$MM_TEST_PROC_ROOT/424242/stat"
mkdir -p "$MM_TEST_PROC_ROOT/434343" "$MM_TEST_PROC_ROOT/454545"
ln -s "$BASE_DIR/otter/bin/otter-server" "$MM_TEST_PROC_ROOT/434343/exe"
printf '%s\0' "$BASE_DIR/otter/bin/otter-server" run --config "$TEST_ROOT/unrelated.conf" >"$MM_TEST_PROC_ROOT/434343/cmdline"
printf '434343 (otter-server) S' >"$MM_TEST_PROC_ROOT/434343/stat"
for _ in {1..18}; do printf ' 0' >>"$MM_TEST_PROC_ROOT/434343/stat"; done
printf ' 987655\n' >>"$MM_TEST_PROC_ROOT/434343/stat"
ln -s /bin/sleep "$MM_TEST_PROC_ROOT/454545/exe"
printf '%s\0' /bin/sleep 60 >"$MM_TEST_PROC_ROOT/454545/cmdline"
printf '454545 (sleep) S' >"$MM_TEST_PROC_ROOT/454545/stat"
for _ in {1..18}; do printf ' 0' >>"$MM_TEST_PROC_ROOT/454545/stat"; done
printf ' 987656\n' >>"$MM_TEST_PROC_ROOT/454545/stat"
proc_record="$(otter_legacy_collect_processes)"
assert_eq 'process-only discovery finds exact Otter argv without PID file and excludes unrelated processes' $'process-only\t424242\t987654' "$proc_record"
birth_count_file="$TEST_ROOT/birth-count"; stop_count_file="$TEST_ROOT/stop-count"
printf '0\n' >"$birth_count_file"; printf '0\n' >"$stop_count_file"
source "$ROOT_DIR/lib/argo.sh"
managed_proc_birth() {
  [ "$1" = 424242 ] || return 1
  local calls
  calls="$(<"$birth_count_file")"; calls=$((calls+1)); printf '%s\n' "$calls" >"$birth_count_file"
  if [ "$calls" -le 4 ]; then printf 987654; else printf 987655; fi
}
managed_pid_stop() {
  local calls
  calls="$(<"$stop_count_file")"; calls=$((calls+1)); printf '%s\n' "$calls" >"$stop_count_file"
}
assert_result 'changed process start time fails closed' 1 otter_stop_legacy_services
assert_eq 'process identity was rechecked before signal' 5 "$(<"$birth_count_file")"
assert_eq 'changed process was not signaled' 0 "$(<"$stop_count_file")"
assert_eq 'process fixture remains after start-time mismatch' true "$([ -e "$MM_TEST_PROC_ROOT/424242/stat" ] && printf true || printf false)"
source "$ROOT_DIR/lib/argo.sh"
managed_pid_stop() { [ "$1" = 424242 ] && [ "$2" = 987654 ] && rm -rf -- "$MM_TEST_PROC_ROOT/424242"; }
assert_result 'verified process-only Otter can be stopped through fixture hook' 0 otter_stop_legacy_services
assert_eq 'fixture proc entry is gone after stop' false "$([ -e "$MM_TEST_PROC_ROOT/424242/stat" ] && printf true || printf false)"
assert_eq 'same Otter binary with unrelated config remains untouched' true "$([ -e "$MM_TEST_PROC_ROOT/434343/stat" ] && printf true || printf false)"
assert_eq 'unrelated executable remains untouched' true "$([ -e "$MM_TEST_PROC_ROOT/454545/stat" ] && printf true || printf false)"
# Duplicate exact owners of the same config are ambiguous; reject before signaling either.
rm -rf -- "$MM_TEST_PROC_ROOT"; mkdir -p "$MM_TEST_PROC_ROOT/424242" "$MM_TEST_PROC_ROOT/464646"
for pid in 424242 464646; do
  if [ "$pid" = 424242 ]; then process_birth=987654; else process_birth=987657; fi
  ln -s "$BASE_DIR/otter/bin/otter-server" "$MM_TEST_PROC_ROOT/$pid/exe"
  printf '%s\0' "$BASE_DIR/otter/bin/otter-server" run --config "$BASE_DIR/otter/process-only/server.toml" >"$MM_TEST_PROC_ROOT/$pid/cmdline"
  printf '%s (otter-server) S' "$pid" >"$MM_TEST_PROC_ROOT/$pid/stat"
  for _ in {1..18}; do printf ' 0' >>"$MM_TEST_PROC_ROOT/$pid/stat"; done
  printf ' %s\n' "$process_birth" >>"$MM_TEST_PROC_ROOT/$pid/stat"
done
assert_result 'duplicate exact no-pidfile processes fail closed' 1 otter_stop_legacy_services
assert_eq 'ambiguous exact process 424242 receives no signal' true "$([ -e "$MM_TEST_PROC_ROOT/424242/stat" ] && printf true || printf false)"
assert_eq 'ambiguous exact process 464646 receives no signal' true "$([ -e "$MM_TEST_PROC_ROOT/464646/stat" ] && printf true || printf false)"
rm -rf -- "$MM_TEST_PROC_ROOT"; mkdir -p "$TEST_ROOT/empty-proc"; MM_TEST_PROC_ROOT="$TEST_ROOT/empty-proc"

# ActiveState must confirm inactivity after disable --now; an active unit is retained.
UNIT_FILE="$(make_unit still-active)"; make_config still-active; MOCK_ACTIVE_STATE=active
assert_result 'unconfirmed active unit blocks retirement' 1 otter_stop_legacy_services
assert_eq 'unit remains when ActiveState is not inactive' true "$([ -f "$UNIT_FILE" ] && printf true || printf false)"
MOCK_ACTIVE_STATE=inactive

# A partial cleanup resumes from its checksum-verified archive; a conflict never deletes sources.
UNIT_FILE="$(make_unit archive-retry)"; make_config archive-retry; : >"$BASE_DIR/otter/bin/otter-server"
retry_archive="$(otter_legacy_archive_prepare archive-retry)"
assert_eq 'retry archive prepared' true "$([ -d "$retry_archive" ] && printf true || printf false)"
rm -f -- "$BASE_DIR/otter/archive-retry/server.crt"
assert_result 'cleanup resumes after interrupted source removal' 0 otter_legacy_archive_cleanup archive-retry "$retry_archive"
assert_eq 'retry cleanup writes completion marker' true "$([ -f "$retry_archive/COMPLETE" ] && printf true || printf false)"
assert_eq 'retry cleanup removes archived binary source' false "$([ -e "$BASE_DIR/otter/bin/otter-server" ] && printf true || printf false)"

UNIT_FILE="$(make_unit archive-conflict)"; make_config archive-conflict; mkdir -p "$BASE_DIR/otter/bin"; : >"$BASE_DIR/otter/bin/otter-server"
conflict_archive="$(otter_legacy_archive_prepare archive-conflict)"
printf tampered >"$conflict_archive/server.toml"
assert_result 'tampered archive is rejected' 1 otter_legacy_archive_prepare archive-conflict
assert_eq 'source unit retained on archive conflict' true "$([ -f "$UNIT_FILE" ] && printf true || printf false)"
assert_eq 'source config retained on archive conflict' true "$([ -f "$BASE_DIR/otter/archive-conflict/server.toml" ] && printf true || printf false)"
assert_eq 'source binary retained on archive conflict' true "$([ -f "$BASE_DIR/otter/bin/otter-server" ] && printf true || printf false)"

# Candidate identity read failures fail closed while the old executable remains live.
PROBE_ROOT="$TEST_ROOT/proc-probes" SIGNAL_MARKER="$TEST_ROOT/unexpected-signal" PROBE_BIRTH_COUNT="$TEST_ROOT/probe-birth-count"
MM_TEST_PROC_ROOT="$PROBE_ROOT"; export MM_TEST_PROC_ROOT
probe_process_fixture() {
  local pid="$1" tag="$2" birth="$3" proc_dir
  rm -rf -- "$BASE_DIR/otter" "$OTTER_SYSTEMD_UNIT_DIR" "$PROBE_ROOT"
  mkdir -p "$BASE_DIR/otter/bin" "$OTTER_SYSTEMD_UNIT_DIR" "$PROBE_ROOT"
  : >"$BASE_DIR/otter/bin/otter-server"
  make_config "$tag"
  proc_dir="$PROBE_ROOT/$pid"
  mkdir -p "$proc_dir"
  ln -s "$BASE_DIR/otter/bin/otter-server" "$proc_dir/exe"
  printf '%s\0' "$BASE_DIR/otter/bin/otter-server" run --config "$BASE_DIR/otter/$tag/server.toml" >"$proc_dir/cmdline"
  printf '%s (otter-server) S' "$pid" >"$proc_dir/stat"
  for _ in {1..18}; do printf ' 0' >>"$proc_dir/stat"; done
  printf ' %s\n' "$birth" >>"$proc_dir/stat"
  rm -f -- "$SIGNAL_MARKER"
}
# shellcheck disable=SC2317
run_probe_case() (
  case "$PROBE_MODE" in
    argv-fail) managed_proc_argv() { return 1; } ;;
    birth-fail) managed_proc_birth() { return 1; } ;;
    identity-fail) otter_legacy_proc_matches() { return 1; } ;;
    second-birth-fail)
      managed_proc_birth() {
        local count
        count="$(<"$PROBE_BIRTH_COUNT")"; count=$((count+1)); printf '%s\n' "$count" >"$PROBE_BIRTH_COUNT"
        if [ "$count" -eq 1 ]; then printf '%s' 991004; else return 1; fi
      }
      ;;
    pre-signal-birth | post-stop-birth)
      managed_proc_birth() {
        local count limit
        count="$(<"$PROBE_BIRTH_COUNT")"; count=$((count+1)); printf '%s\n' "$count" >"$PROBE_BIRTH_COUNT"
        if [ "$PROBE_MODE" = pre-signal-birth ]; then limit=4; else limit=5; fi
        if [ "$count" -le "$limit" ]; then printf '%s' 991011; else return 1; fi
      }
      ;;
    disappeared) managed_proc_argv() { rm -rf -- "${MM_TEST_PROC_ROOT:?}/$1"; return 1; } ;;
    reused)
      otter_legacy_proc_matches() {
        local proc_dir="$MM_TEST_PROC_ROOT/$1"
        rm -f -- "$proc_dir/exe"
        ln -s /bin/sleep "$proc_dir/exe"
        printf '%s\0' /bin/sleep 60 >"$proc_dir/cmdline"
        return 1
      }
      ;;
  esac
  managed_pid_stop() { printf '%s %s\n' "$1" "$2" >>"$SIGNAL_MARKER"; return 0; }
  otter_stop_legacy_services
)
probe_process_fixture 515151 argv-failure 991001
PROBE_MODE='argv-fail'
assert_result 'live exact executable with failed argv read blocks retirement' 1 run_probe_case
assert_eq 'failed argv identity sends no signal' false "$([ -e "$SIGNAL_MARKER" ] && printf true || printf false)"
probe_process_fixture 515152 birth-failure 991002
PROBE_MODE='birth-fail'
assert_result 'live exact executable with failed first birth read blocks retirement' 1 run_probe_case
assert_eq 'failed first birth read sends no signal' false "$([ -e "$SIGNAL_MARKER" ] && printf true || printf false)"
probe_process_fixture 515153 identity-failure 991003
PROBE_MODE='identity-fail'
assert_result 'live exact executable with failed second identity check blocks retirement' 1 run_probe_case
assert_eq 'failed second identity check sends no signal' false "$([ -e "$SIGNAL_MARKER" ] && printf true || printf false)"
probe_process_fixture 515154 second-birth-failure 991004
PROBE_BIRTH_COUNT="$TEST_ROOT/probe-birth-count"; printf '0\n' >"$PROBE_BIRTH_COUNT"
PROBE_MODE='second-birth-fail'
assert_result 'live exact executable with failed second birth read blocks retirement' 1 run_probe_case
assert_eq 'failed second birth read sends no signal' false "$([ -e "$SIGNAL_MARKER" ] && printf true || printf false)"
probe_process_fixture 515155 disappearing-candidate 991005
PROBE_MODE='disappeared'
assert_result 'candidate that disappears during argv read is skipped safely' 0 run_probe_case
assert_eq 'disappeared candidate sends no signal' false "$([ -e "$SIGNAL_MARKER" ] && printf true || printf false)"
probe_process_fixture 515156 reused-candidate 991006
PROBE_MODE='reused'
assert_result 'PID reused by another executable is skipped safely' 0 run_probe_case
assert_eq 'reused PID sends no signal' false "$([ -e "$SIGNAL_MARKER" ] && printf true || printf false)"
probe_process_fixture 515157 unreadable-executable 991007
rm -f -- "$PROBE_ROOT/515157/exe"
PROBE_MODE='normal'
assert_result 'unreadable live Otter executable is ambiguous and blocks retirement' 1 run_probe_case
assert_eq 'unreadable executable candidate sends no signal' false "$([ -e "$SIGNAL_MARKER" ] && printf true || printf false)"

# Linux kernel threads legitimately have no executable link or user cmdline.
probe_process_fixture 515158 kernel-thread 991008
rm -f -- "$PROBE_ROOT/515158/exe"
: >"$PROBE_ROOT/515158/cmdline"
printf '515158 (kworker/0:0) S 0 0 0 0 0 2097152\n' >"$PROBE_ROOT/515158/stat"
assert_result 'confirmed kernel thread without executable or cmdline is ignored' 0 run_probe_case
assert_eq 'kernel thread receives no signal' false "$([ -e "$SIGNAL_MARKER" ] && printf true || printf false)"
probe_process_fixture 515159 unreadable-unrelated-exe 991009
rm -f -- "$PROBE_ROOT/515159/exe"
printf '%s\0' /bin/sleep 60 >"$PROBE_ROOT/515159/cmdline"
assert_result 'unreadable exe with clearly unrelated user argv is ignored' 0 run_probe_case
assert_eq 'unrelated unreadable executable receives no signal' false "$([ -e "$SIGNAL_MARKER" ] && printf true || printf false)"
probe_process_fixture 515160 unreadable-unknown-exe 991010
rm -f -- "$PROBE_ROOT/515160/exe"
: >"$PROBE_ROOT/515160/cmdline"
assert_result 'empty cmdline without a kernel-thread flag stays ambiguous' 1 run_probe_case
assert_eq 'unclassified unreadable executable receives no signal' false "$([ -e "$SIGNAL_MARKER" ] && printf true || printf false)"

probe_process_fixture 515161 pre-signal-birth 991011
printf '0\n' >"$PROBE_BIRTH_COUNT"; PROBE_MODE='pre-signal-birth'
assert_result 'birth read failing after discovery blocks retirement before signal' 1 run_probe_case
assert_eq 'failed pre-signal birth read sends no signal' false "$([ -e "$SIGNAL_MARKER" ] && printf true || printf false)"
probe_process_fixture 515162 post-stop-birth 991011
printf '0\n' >"$PROBE_BIRTH_COUNT"; PROBE_MODE='post-stop-birth'
assert_result 'unreadable birth after stop cannot hide a still-live exact process' 1 run_probe_case
assert_eq 'verified pre-signal identity reached only the marker hook' '515162 991011' "$(cat "$SIGNAL_MARKER")"

if [ "$fail" -ne 0 ]; then printf 'audit-otter: %s passed, %s failed\n' "$pass" "$fail" >&2; exit 1; fi
printf 'audit-otter: %s passed\n' "$pass"
