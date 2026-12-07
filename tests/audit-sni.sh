#!/usr/bin/env bash
# TLS probe fixtures: failed handshakes must not win with a zero timer.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/lib/cli-add.sh"
sni_candidates() { printf '%s\n' failed.invalid slow.invalid fast.invalid zero.invalid; }
curl() {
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
printf 'PASS: 2 SNI selection assertions\n'
