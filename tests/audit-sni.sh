#!/usr/bin/env bash
# TLS probe fixtures: failed handshakes must not win with a zero timer.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/lib/cli-add.sh"
sni_candidates() { printf '%s\n' failed.invalid slow.invalid fast.invalid zero.invalid; }
curl() {
  [[ " $* " == *' --head '* ]] || return 2
  case "${!#}" in
    *failed.invalid) printf 0.000000; return 60 ;;
    *slow.invalid) printf 0.800000 ;;
    *fast.invalid) printf 0.040000 ;;
    *zero.invalid) printf 0.000000 ;;
    *) return 92 ;;
  esac
}
[ "$(detect_sni_best)" = fast.invalid ]
printf 'ok 1 - fastest successful TLS handshake wins over failed and zero-time probes\n'
curl() { printf 0.000000; return 28; }
if detect_sni_best; then echo 'all-failed SNI probes unexpectedly succeeded' >&2; exit 1; fi
printf 'ok 2 - all failed handshakes trigger the existing explicit fallback\n'
source "$ROOT/lib/node-auto.sh"
source "$ROOT/lib/settings.sh"
source "$ROOT/lib/fmt.sh"
trace="$(mktemp)"
trap 'rm -f -- "$trace"' EXIT
print_info() { :; }
print_warn() { :; }
detect_sni_best() { printf x >>"$trace"; printf fastest.example; }
DEFAULT_REALITY_SERVER=reality.example DEFAULT_TLS_SERVER=tls.example
tu_sni=auto any_sni=auto hy_sni=auto vl_sni=''
auto_resolve_sni $'snell 11111\nvless-argo 22222'
[ ! -s "$trace" ]
auto_resolve_sni $'vless-reality 11111\nanytls 22222\ntuic-v5 33333\nhy2 44444'
[ "$(<"$trace")" = x ]
[ "$ENV_VL_SNI" = fastest.example ] && [ "$ENV_TU_SNI" = "$ENV_VL_SNI" ] && [ "$ENV_ANY_SNI" = "$ENV_HY_SNI" ] && [ "$ENV_HY_SNI" = "$ENV_VL_SNI" ] || exit 1
cert=custom auto_resolve_sni 'anytls 22222'
[ "$ENV_ANY_SNI" = tls.example ] && [ "$(<"$trace")" = x ] || exit 1
detect_sni_best() { printf x >>"$trace"; return 1; }
auto_resolve_sni $'vless-reality 11111\ntuic-v5 33333'
[ "$(<"$trace")" = xx ] && [ "$ENV_VL_SNI" = reality.example ] && [ "$ENV_TU_SNI" = tls.example ] || exit 1
[ "$(resolve_short_ids 1234567890abcdef,1234567890abcdef12,ab)" = 1234567890abcdef,ab ]
printf 'PASS: SNI selection, per-plan reuse, custom certificates, failure fallback and short IDs\n'
