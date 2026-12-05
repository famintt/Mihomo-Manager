#!/usr/bin/env bash
# Bounded runtime downloads: local command fixtures only, no external network.
# shellcheck disable=SC1091,SC2317
set -eEuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT
source "$ROOT/lib/io.sh"
N=0
ok() { N=$((N + 1)); printf 'ok %d - %s\n' "$N" "$*"; }
fail() { printf 'not ok - %s\n' "$*" >&2; exit 1; }
print_err() { printf '%s\n' "$*" >&2; }
print_warn() { printf '%s\n' "$*" >&2; }
command_exists() { command -v "$1" >/dev/null 2>&1; }
MODE=success
timeout() {
  [ "$1" = -k ] && [ "$2" = 2 ] || return 91
  printf '%s\n' "$3" >>"$TMP/budgets"
  shift 3
  "$@"
}
curl() {
  printf '%s\n' curl >>"$TMP/calls"
  printf '%s\n' "$@" >"$TMP/curl.args"
  case "$MODE" in
    mirrors) case "$*" in *first.invalid*) SECONDS=$((SECONDS + 2)); return 22 ;; esac ;;
    fallback) SECONDS=$((SECONDS + 2)); return 22 ;;
    exhausted) SECONDS=$((SECONDS + 6)); return 28 ;;
  esac
  while [ "$#" -gt 0 ]; do
    if [ "$1" = -o ]; then printf 'verified fixture\n' >"$2"; return 0; fi
    shift
  done
  return 92
}
wget() {
  printf '%s\n' wget >>"$TMP/calls"
  [ "$1" = -qO ] || return 93
  if [ "$MODE" = mirrors ] && [[ "$*" = *first.invalid* ]]; then SECONDS=$((SECONDS + 1)); return 1; fi
  printf 'fallback fixture\n' >"$2"
}
reset_logs() { : >"$TMP/calls"; : >"$TMP/budgets"; }
reset_logs
MM_DOWNLOAD_TIMEOUT=5 MM_DOWNLOAD_LOW_SPEED_TIME=2 MM_DOWNLOAD_LOW_SPEED_LIMIT=128 download_file https://fixture.invalid/a "$TMP/out"
[ "$(<"$TMP/calls")" = curl ] && [ "$(<"$TMP/out")" = 'verified fixture' ] || fail 'curl success/fallback'
for flag in --retry-max-time --max-time --speed-time --speed-limit; do grep -qx -- "$flag" "$TMP/curl.args" || fail "missing curl budget flag: $flag"; done
ok 'curl receives total and low-speed budgets without unnecessary fallback'
reset_logs
MODE=fallback
(MM_DOWNLOAD_TIMEOUT=5 download_file https://fixture.invalid/b "$TMP/out")
[ "$(<"$TMP/calls")" = $'curl\nwget' ] || fail 'curl failure did not fall back once'
mapfile -t budgets <"$TMP/budgets"
[ "${#budgets[@]}" = 2 ] && [ "${budgets[0]}" = 5 ] && ((budgets[1] >= 1 && budgets[1] <= 3)) || fail 'wget budget was reset'
ok 'curl retries and wget fallback share a single source budget'
reset_logs
MODE=exhausted
if (MM_DOWNLOAD_TIMEOUT=5 download_file https://fixture.invalid/c "$TMP/out") 2>"$TMP/expected.err"; then fail 'exhausted budget succeeded'; fi
[ "$(<"$TMP/calls")" = curl ] || fail 'exhausted source still started wget'
ok 'exhausted source cannot begin another download attempt'
[ "$(<"$TMP/out")" = 'fallback fixture' ] || fail 'failed download replaced the previous output'
reset_logs
MODE=mirrors
(MM_DOWNLOAD_TIMEOUT=5 download_file_multi "$TMP/out" https://first.invalid/a https://second.invalid/b)
mapfile -t budgets <"$TMP/budgets"
[ "${#budgets[@]}" = 3 ] && [ "${budgets[0]}" = 5 ] && [ "${budgets[1]}" -le 3 ] && [ "${budgets[2]}" -le 2 ] || fail 'mirror reset the operation deadline'
ok 'mirrors and tools share one deadline and failed operations preserve old output'
MODE=success
for variable in MM_DOWNLOAD_TIMEOUT MM_DOWNLOAD_LOW_SPEED_TIME MM_DOWNLOAD_LOW_SPEED_LIMIT; do
  for invalid in 0 -1 01 nope '1;touch injected'; do
    reset_logs
    if (export "$variable=$invalid"; download_file https://fixture.invalid/d "$TMP/out") 2>"$TMP/expected.err"; then fail "accepted $variable=$invalid"; fi
    [ ! -s "$TMP/calls" ] || fail 'invalid budget invoked downloader'
  done
done
for setting in MM_DOWNLOAD_TIMEOUT=86401 MM_DOWNLOAD_LOW_SPEED_TIME=3601 MM_DOWNLOAD_LOW_SPEED_LIMIT=1000000000; do
  if (export "${setting?}"; download_file https://fixture.invalid/e "$TMP/out") 2>"$TMP/expected.err"; then fail "accepted $setting"; fi
done
ok 'malformed, injected and excessive budgets reject before execution'
reset_logs
if (command_exists() { [ "$1" != timeout ] && command -v "$1" >/dev/null 2>&1; }; download_file https://fixture.invalid/f "$TMP/out") 2>"$TMP/expected.err"; then fail 'missing timeout accepted'; fi
[ ! -s "$TMP/calls" ] || fail 'missing timeout ran downloader'
ok 'missing deadline tool fails closed before any request'
if (command_exists() { case "$1" in curl|wget) return 1 ;; *) command -v "$1" >/dev/null 2>&1 ;; esac; }; download_file https://fixture.invalid/f "$TMP/out") 2>"$TMP/expected.err"; then fail 'missing downloaders accepted'; fi
ok 'missing downloaders return failure to the caller'
reset_logs
(command_exists() { [ "$1" != curl ] && command -v "$1" >/dev/null 2>&1; }; MM_DOWNLOAD_TIMEOUT=5 download_file https://fixture.invalid/g "$TMP/out")
[ "$(<"$TMP/calls")" = wget ] || fail 'wget-only fallback'
ok 'wget-only systems retain the wall-clock wrapper'
# Real timeout processes against sleeping fake executables; loopback/network not needed.
mkdir "$TMP/bin"
for downloader in curl wget; do
  printf '#!/usr/bin/env bash\nprintf started >>"$MM_IO_CALLS"\nsleep 10\n' >"$TMP/bin/$downloader"
  chmod 0755 "$TMP/bin/$downloader"
done
for downloader in curl wget; do
  reset_logs
  (
    unset -f timeout curl wget
    export PATH="$TMP/bin:$PATH" MM_IO_CALLS="$TMP/calls"
    if [ "$downloader" = wget ]; then command_exists() { [ "$1" != curl ] && command -v "$1" >/dev/null 2>&1; }; fi
    started=$SECONDS
    if MM_DOWNLOAD_TIMEOUT=1 download_file https://fixture.invalid/h "$TMP/out" 2>"$TMP/expected.err"; then fail 'slow downloader succeeded'; fi
    ((SECONDS - started <= 4)) || fail 'wall-clock deadline was not enforced'
  )
  [ "$(<"$TMP/calls")" = started ] || fail 'deadline triggered a second attempt'
  ok "real timeout terminates slow $downloader within its single budget"
done
printf 'checksum payload\n' >"$TMP/payload"
digest="$(sha256sum "$TMP/payload" | awk '{print $1}')"
verify_sha256 "$TMP/payload" "$digest" || fail 'valid checksum rejected'
ok 'valid SHA256 succeeds'
if verify_sha256 "$TMP/payload" "$(printf '%064d' 0)" 2>"$TMP/expected.err"; then fail 'bad checksum accepted'; fi
printf caller-alive >"$TMP/continued"
[ -s "$TMP/continued" ] || fail 'checksum failure exited caller'
ok 'hash mismatch returns failure without exiting transaction owner'
if verify_sha256 "$TMP/payload" malformed 2>"$TMP/expected.err"; then fail 'malformed checksum accepted'; fi
if verify_sha256 "$TMP/absent" "$digest" 2>"$TMP/expected.err"; then fail 'unreadable checksum input accepted'; fi
ok 'malformed digest and missing input fail closed'
printf 'PASS: %s download audit assertions (local fixtures only)\n' "$N"
