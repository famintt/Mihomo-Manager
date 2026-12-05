#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/lib/argo.sh"
TEMP="$(mktemp -d)"; trap 'rm -rf -- "$TEMP"' EXIT
printf 0 >"$TEMP/calls"
wait_for_trycloudflare_domain() { printf delayed.trycloudflare.com; }
print_warn() { :; }
sleep() { SECONDS=$((SECONDS + $1)); }
argo_domain_resolvable() {
  local n; n="$(cat "$TEMP/calls")"; n=$((n+1)); printf '%s' "$n" >"$TEMP/calls"
  [ "$n" -ge 3 ]
}
[ "$(wait_for_trycloudflare_domain_verified ignored 30 1)" = delayed.trycloudflare.com ]
[ "$(cat "$TEMP/calls")" = 3 ]
printf 'ok 1 - delayed public DNS succeeds beyond the former two checks\n'
argo_domain_resolvable() { return 1; }
if wait_for_trycloudflare_domain_verified ignored 12 1 >/dev/null; then exit 1; fi
printf 'ok 2 - unpublished domain fails within one shared bounded window\n'
if wait_for_trycloudflare_domain_verified ignored 301 1 >/dev/null; then exit 1; fi
printf 'ok 3 - excessive timeout rejected before probing\n'
