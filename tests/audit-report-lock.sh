#!/usr/bin/env bash
# Isolated flock and directory-lock concurrency; no network or services.
# shellcheck disable=SC1091,SC2034
set -eEuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP="$(mktemp -d)"
trap 'rm -rf -- "$TEMP"' EXIT
source "$ROOT/lib/storage.sh"
source "$ROOT/lib/sub-report.sh"
sub_report_dir() { printf '%s' "$TEMP"; }
print_err() { :; }
command_exists() { command -v "$1" >/dev/null 2>&1; }
SUB_REPORT_LOCK_TIMEOUT=0
sub_report_lock_acquire
sub_report_lock_acquire
( sub_report_lock_release )
if flock -n "$(sub_report_lock_file)" true; then echo 'child released parent flock' >&2; exit 1; fi
if ( sub_report_lock_acquire ); then echo 'child bypassed parent flock' >&2; exit 1; fi
sub_report_lock_release
flock -n "$(sub_report_lock_file)" true
echo 'ok 1 - inherited flock cannot bypass or unlock parent ownership'
command_exists() { [ "$1" != flock ] && command -v "$1" >/dev/null 2>&1; }
sub_report_lock_acquire
touch -d '2 hours ago' "$(sub_report_lock_dir)"
( sub_report_lock_release )
[ -f "$(sub_report_lock_dir)/owner" ]
if ( sub_report_lock_acquire ); then echo 'live old directory lock stolen' >&2; exit 1; fi
[ -f "$(sub_report_lock_dir)/owner" ]
sub_report_lock_release
echo 'ok 2 - long requests keep directory lock regardless of age; child cannot release it'
mkdir "$(sub_report_lock_dir)"
printf '999999999 stale-birth\n' >"$(sub_report_lock_dir)/owner"
sub_report_lock_acquire
read -r lock_owner _ <"$(sub_report_lock_dir)/owner"
[ "$lock_owner" = "$BASHPID" ]
sub_report_lock_release
echo 'ok 3 - dead owner is reaped safely and replaced with current identity'
SUB_REPORT_LOCK_TIMEOUT=bad
if sub_report_lock_acquire; then echo 'invalid timeout accepted' >&2; exit 1; fi
echo 'ok 4 - malformed timeout is rejected'
