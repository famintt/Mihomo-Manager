#!/usr/bin/env bash
# Reproduce adding Argo to an installed direct-only core without cloudflared.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP="$(mktemp -d)"
trap 'rm -rf -- "$TEMP"' EXIT
BASE_DIR="$TEMP/base" LIB_DIR="$TEMP/lib" MM_TEST_MODE=1
source "$ROOT/mm.sh"
MIHOMO_BIN="$TEMP/core"; touch "$MIHOMO_BIN"; chmod 700 "$MIHOMO_BIN"
CLOUDFLARED_BIN="$TEMP/absent-cloudflared"
argo=vlpt argo_pt=35501 sub=0
print_info() { :; }; print_warn() { :; }; print_err() { :; }
acquire_lock() { printf lock >>"$TEMP/events"; }
init_storage() { :; }
core_version_matches_pin() { return 0; }
auto_install_abort() { printf abort >>"$TEMP/events"; }
MODE=fail
ensure_cloudflared_ready() {
  printf dependency >>"$TEMP/events"
  [ "$MODE" = success ]
}
backup_state() { printf snapshot >>"$TEMP/events"; touch "$TEMP/node-mutation-boundary"; return 1; }
if auto_install ins; then printf 'missing dependency unexpectedly passed\n' >&2; exit 1; fi
[ ! -e "$TEMP/node-mutation-boundary" ]
[ "$(cat "$TEMP/events")" = lockdependencyabort ]
printf 'ok 1 - installed core cannot skip Argo dependency; failure precedes node transaction\n'
MODE=success; : >"$TEMP/events"
if auto_install ins; then printf 'fixture snapshot unexpectedly passed\n' >&2; exit 1; fi
[ -e "$TEMP/node-mutation-boundary" ]
[ "$(cat "$TEMP/events")" = lockdependencysnapshotabort ]
printf 'ok 2 - verified dependency is prepared before taking the node transaction snapshot\n'
printf 'PASS: 2 Argo dependency ordering assertions\n'
