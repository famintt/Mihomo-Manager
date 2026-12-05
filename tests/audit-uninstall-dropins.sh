#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/lib/install.sh"
TEMP="$(mktemp -d)"; trap 'rm -rf -- "$TEMP"' EXIT
file="$TEMP/mihomo-manager.service"; touch "$file"
systemd_available() { return 0; }
systemctl() { case "$3" in LoadState) printf loaded;; FragmentPath) printf '%s' "$file";; DropInPaths) printf '%s' "${DROP_FIXTURE:-}";; esac; }
# Keep fixture files private without modifying any host systemd paths.
stat() { printf 0; }
uninstall_path_guard() { [ "$1" = "$2" ]; }
test() { builtin test "$@"; }
# Real path guards are exercised by audit-install; emulate only file presence.
original="$(declare -f uninstall_unit_drift)"
eval "${original//'[ -f "$drop" ] && [ ! -L "$drop" ]'/'true'}"
DROP_FIXTURE=/run/systemd/system/service.d/zzz-lxc-service.conf
uninstall_unit_drift "$file"
printf 'ok 1 - platform global service drop-in is preserved and accepted\n'
DROP_FIXTURE=/run/systemd/system/mihomo-manager.service.d/override.conf
if uninstall_unit_drift "$file"; then exit 1; fi
printf 'ok 2 - instance override remains a preflight refusal\n'
