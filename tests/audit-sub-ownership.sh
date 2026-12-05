#!/usr/bin/env bash
# Exercise conservative ownership using real merge and snapshot helpers.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP="$(mktemp -d)"; trap 'rm -rf -- "$TEMP"' EXIT
source "$ROOT/lib/sub-report.sh"
command_exists() { command -v "$1" >/dev/null 2>&1; }
printf 'vless://foreign@foreign.example:443?type=ws#HK\n' >"$TEMP/remote"
printf 'vless://local@local.example:443?type=ws#HK\n' >"$TEMP/local"
: >"$TEMP/previous"
sub_merge_lines "$TEMP/remote" "$TEMP/local" "$TEMP/previous" >"$TEMP/merged"
[ "$(wc -l <"$TEMP/merged")" = 2 ]
grep -Fxq 'vless://foreign@foreign.example:443?type=ws#HK' "$TEMP/merged"
printf 'ok 1 - identical names do not prove ownership of a foreign line\n'
printf 'vless://foreign@203.0.113.8:443?type=ws#Other\n' >"$TEMP/remote"
printf 'vless://local@203.0.113.8:443?type=ws#Local\n' >"$TEMP/local"
sub_merge_lines "$TEMP/remote" "$TEMP/local" "$TEMP/previous" >"$TEMP/merged"
[ "$(wc -l <"$TEMP/merged")" = 2 ]
printf 'ok 2 - an identical endpoint with different credentials remains foreign\n'
BASE=https://first.invalid; API=official
substore_base() { printf '%s' "$BASE"; }
substore_api() { printf '%s' "$API"; }
sub_report_dir() { printf '%s' "$TEMP"; }
one="$(substore_last_uploaded_file alpha)"
BASE=https://second.invalid; two="$(substore_last_uploaded_file alpha)"
API=native; three="$(substore_last_uploaded_file alpha)"
four="$(substore_last_uploaded_file beta)"
[ "$(printf '%s\n' "$one" "$two" "$three" "$four" | sort -u | wc -l)" = 4 ]
BASE=https://first.invalid; API=official
[ "$(substore_last_uploaded_file alpha)" = "$one" ]
printf 'ok 3 - base, API and source name partition snapshots deterministically\n'
printf 'PASS: 3 subscription ownership assertions\n'
