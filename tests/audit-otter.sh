#!/usr/bin/env bash
# Real isolated Linux processes; no system services or downloads are used.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP="$(mktemp -d)"
BASE_DIR="$TEMP/base"
source "$ROOT/lib/argo.sh"
source "$ROOT/lib/otter.sh"
systemd_available() { return 1; }
command_exists() { command -v "$1" >/dev/null 2>&1; }
print_err() { printf '%s\n' "$*" >&2; }
print_warn() { printf '%s\n' "$*" >&2; }
# Lifecycle fixtures intentionally use a pause-only executable rather than a downloaded release.
otter_binary_ready() { [ -x "$(otter_server_bin)" ]; }
node_value() { case "$2" in port) printf 24444;; otter_quic) printf 0;; esac; }
cleanup() {
  local file pid birth
  for file in "$TEMP"/*.identity; do
    [ -f "$file" ] || continue
    read -r pid birth <"$file" || continue
    managed_pid_stop "$pid" "$birth" || true
  done
  rm -rf -- "$TEMP"
}
trap cleanup EXIT
mkdir -p "$(otter_bin_dir)" "$(otter_node_dir alpha)" "$(otter_node_dir beta)" "$TEMP/units"
printf '#include <unistd.h>\nint main(void) { for (;;) pause(); }\n' >"$TEMP/fixture.c"
cc -O2 -o "$(otter_server_bin)" "$TEMP/fixture.c"
touch "$(otter_node_file alpha server.toml)" "$(otter_node_file beta server.toml)" "$(otter_server_bin).static"
managed_spawn "$TEMP/alpha.identity" "$TEMP/alpha.log" "$(otter_server_bin)" run --config "$(otter_node_file alpha server.toml)"
managed_spawn "$TEMP/beta.identity" "$TEMP/beta.log" "$(otter_server_bin)" run --config "$(otter_node_file beta server.toml)"
managed_wait_exec "$TEMP/alpha.identity" otter_proc_matches alpha
managed_wait_exec "$TEMP/beta.identity" otter_proc_matches beta
read -r owned owned_birth <"$TEMP/alpha.identity"
read -r foreign foreign_birth <"$TEMP/beta.identity"
printf '%s 1\n' "$BASHPID" >"$(otter_node_file alpha pid)"
[ "$(otter_node_identity alpha)" = "$owned $owned_birth" ]
! otter_proc_matches "$foreign" alpha
printf 'ok 1 - old shell PID migrates only to the exact binary and node config\n'
managed_pid_stop "$owned" "$((owned_birth+1))"
[ "$(managed_proc_birth "$owned")" = "$owned_birth" ]
printf 'ok 2 - a stale PID birth cannot stop a live process\n'
SS_MODE=foreign
ss() {
  local observed="$foreign" birth="$foreign_birth"
  if [ "$SS_MODE" = own ]; then observed="$owned"; birth="$owned_birth"; fi
  if [ "$(managed_proc_birth "$observed")" = "$birth" ]; then
    printf 'LISTEN 0 128 0.0.0.0:24444 0.0.0.0:* users:(("otter-server",pid=%s,fd=4))\n' "$observed"
  fi
  return 0
}
if otter_reclaim_port 24444 alpha; then printf 'foreign port reclaimed\n' >&2; exit 1; fi
[ "$(managed_proc_birth "$foreign")" = "$foreign_birth" ]
[ "$(managed_proc_birth "$owned")" = "$owned_birth" ]
printf 'ok 3 - another node using the same executable survives port reclaim\n'
SS_MODE=own
otter_reclaim_port 24444 alpha
! managed_proc_birth "$owned" >/dev/null 2>&1
[ "$(managed_proc_birth "$foreign")" = "$foreign_birth" ]
printf 'ok 4 - only the exact node is stopped; unrelated Otter remains alive\n'
otter_service_unit() { printf '%s/%s.service\n' "$TEMP/units" "$(otter_unit_name "$1")"; }
[ "$(otter_unit_name alpha)" = mihomo-manager-otter-alpha ]
printf 'ExecStart=/foreign/otter-server run --config /foreign/server.toml\n' >"$TEMP/units/otter-alpha.service"
if otter_existing_unit alpha >/dev/null; then printf 'foreign legacy unit adopted\n' >&2; exit 1; fi
printf 'ExecStart=/foreign/bin\n' >"$(otter_service_unit alpha)"
systemd_available() { return 0; }
if otter_start_node alpha; then printf 'foreign namespaced unit replaced\n' >&2; exit 1; fi
grep -Fxq 'ExecStart=/foreign/bin' "$(otter_service_unit alpha)"
printf 'ok 5 - namespaced units reject collisions and leave foreign legacy units untouched\n'
systemctl() { printf '%s\n' "$*" >>"$TEMP/systemctl-unexpected"; return 1; }
otter_remove_node ordinary-socks
[ ! -e "$TEMP/systemctl-unexpected" ]
[ -f "$TEMP/units/otter-alpha.service" ]
printf 'ok 6 - removal without Otter resources never mutates system services\n'
(
  iter_node_tags() { printf 'alpha\nbeta\n'; }
  node_value() { printf otter; }
  otter_remove_node() { [ "$1" != alpha ]; }
  if otter_remove_all; then printf 'failed cleanup was ignored\n' >&2; exit 1; fi
  [ -d "$(otter_root_dir)" ]
  iter_node_tags() { return 7; }
  if otter_remove_all; then printf 'failed enumeration was ignored\n' >&2; exit 1; fi
)
printf 'ok 7 - failed cleanup or inventory preserves remaining recovery resources\n'
systemd_available() { return 1; }
# Current nodes omit beta; deleted executables/configs still carry exact ownership.
iter_node_tags() { printf ''; }
rm -f "$(otter_node_file beta server.toml)" "$(otter_server_bin)"
[ "$(otter_proc_owned_tag "$foreign")" = beta ]
otter_stop_all
! managed_proc_birth "$foreign" >/dev/null 2>&1
printf 'ok 8 - bulk stop reclaims an orphaned exact instance with deleted binary and config\n'
printf 'PASS: 8 isolated Otter lifecycle assertions\n'
