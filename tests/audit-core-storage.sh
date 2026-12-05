#!/usr/bin/env bash
# Real private journals and zero-space injection; no package/service operations.
set -eEuo pipefail
umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP="$(mktemp -d)"; trap 'rm -rf -- "$TEMP"' EXIT
BASE_DIR="$TEMP/base" LIB_DIR="$TEMP/lib"; mkdir -p "$BASE_DIR/backups" "$LIB_DIR"
source "$ROOT/lib/env.sh"
source "$ROOT/lib/install.sh"
N=0
ok() { N=$((N+1)); printf 'ok %s - %s\n' "$N" "$*"; }
fail() { printf 'FAIL %s\n' "$*" >&2; exit 1; }
journal() {
  local path="$BASE_DIR/backups/.core-transaction.$1"
  mkdir -m 700 "$path" "$path/project" "$path/assets" "$path/state"
  printf payload >"$path/state/fixture"
  (cd "$path" && sha256sum state/fixture >CORE-MANIFEST.sha256)
  touch "$path/.ready"
  if [ "$2" != pending ]; then printf '%s\n' "$2" >"$path/status"; fi
  touch -t "$3" "$path/status" 2>/dev/null || true
}
journal old committed 202601010100
journal middle committed 202601020100
journal newest committed 202601030100
journal pending pending 202601040100
rm -f "$BASE_DIR/backups/.core-transaction.pending/status"
journal rolled rolled-back 202601050100
journal corrupt committed 202601060100
printf tampered >"$BASE_DIR/backups/.core-transaction.corrupt/state/fixture"
mkdir "$TEMP/foreign"; printf untouched >"$TEMP/foreign/data"
ln -s "$TEMP/foreign" "$BASE_DIR/backups/.core-transaction.link"
install_core_prune_history
[ ! -e "$BASE_DIR/backups/.core-transaction.old" ] && [ ! -e "$BASE_DIR/backups/.core-transaction.middle" ] && [ -d "$BASE_DIR/backups/.core-transaction.newest" ] || fail 'committed retention not bounded'
ok 'verified committed generations retain exactly the newest one'
for item in pending rolled corrupt link; do [ -e "$BASE_DIR/backups/.core-transaction.$item" ] || fail "lost protected $item"; done
[ "$(cat "$TEMP/foreign/data")" = untouched ] || fail 'followed foreign symlink'
ok 'pending, rolled-back, corrupt and foreign symlink materials are preserved'
journal current committed 202501010100
install_core_prune_history "$BASE_DIR/backups/.core-transaction.current"
[ -d "$BASE_DIR/backups/.core-transaction.current" ] && [ ! -e "$BASE_DIR/backups/.core-transaction.newest" ] || fail 'new commit not preferred'
ok 'explicit current commit remains even under equal or reversed clock timestamps'
journal failed committed 202701010100
_CORE_RECOVERY_FAILED_DIR="$BASE_DIR/backups/.core-transaction.failed"
install_core_prune_history "$BASE_DIR/backups/.core-transaction.current"
[ -d "$_CORE_RECOVERY_FAILED_DIR" ] || fail 'removed marked failed recovery'
_CORE_RECOVERY_FAILED_DIR=""
ok 'explicit failed-recovery path is excluded regardless of its status file'
INSTALL_BIN="$TEMP/mm" MTP_BIN="$TEMP/mtp" WATCHDOG_TARGET="$TEMP/watchdog" UPSTREAM_ENV="$TEMP/upstream"
SYSTEMD_SERVICE_FILE="$TEMP/service" SYSTEMD_WATCHDOG_SERVICE_FILE="$TEMP/watchdog.service" SYSTEMD_WATCHDOG_TIMER_FILE="$TEMP/timer" OPENRC_SERVICE_FILE="$TEMP/openrc"
ensure_dependencies() { :; }
acquire_lock() { LOCK_HELD=true; LOCK_OWNER_PID="$BASHPID"; }
release_lock() { LOCK_HELD=false; }
argo_required() { return 1; }
df() { printf 'Filesystem 1024-blocks Used Available Capacity Mounted\nfixture 100 100 0 100%% /fixture\n'; }
update_stage_record() { touch "$TEMP/unexpected-stage"; }
install_core_snapshot() { touch "$TEMP/unexpected-snapshot"; return 1; }
stop_service() { touch "$TEMP/unexpected-stop"; }
if install_core >"$TEMP/space.out" 2>&1; then fail 'zero-space install succeeded'; fi
grep -Fq '可用 0KiB' "$TEMP/space.out" || fail 'capacity unavailable in error'
[ ! -e "$TEMP/unexpected-stage" ] && [ ! -e "$TEMP/unexpected-snapshot" ] && [ ! -e "$TEMP/unexpected-stop" ] || fail 'space failure proceeded'
[ "$LOCK_HELD" = false ] || fail 'space failure retained lock'
ok 'zero-space install clearly refuses before transaction snapshot/stage or stop and releases lock'
printf 'PASS: %s core storage checks\n' "$N"
