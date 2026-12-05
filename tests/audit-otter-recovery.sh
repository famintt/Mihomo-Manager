#!/usr/bin/env bash
# Isolated unit-file recovery: no service manager or network is contacted.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP="$(mktemp -d)"; trap 'rm -rf -- "$TEMP"' EXIT
BASE_DIR="$TEMP/base"; NODES_FILE="$BASE_DIR/nodes.json"
MIHOMO_BIN="$TEMP/mihomo"; CLOUDFLARED_BIN="$TEMP/cloudflared"; SYSCTL_D_DIR="$TEMP/sysctl"
source "$ROOT/lib/install.sh"
source "$ROOT/lib/otter.sh"
mkdir -p "$BASE_DIR" "$TEMP/units" "$TEMP/txn"
printf '{}\n' >"$NODES_FILE"
iter_node_tags() { printf 'alpha\n'; }
node_value() { printf otter; }
systemd_available() { return 0; }
print_err() { printf '%s\n' "$*" >&2; }
otter_service_unit() { printf '%s/%s.service\n' "$TEMP/units" "$(otter_unit_name "$1")"; }
legacy="$TEMP/units/otter-alpha.service"
printf 'Description=Otter Proxy Server (alpha)\nWorkingDirectory=%s\nExecStart=%s run --config %s/server.toml\n' "$(otter_node_dir alpha)" "$(otter_server_bin)" "$(otter_node_dir alpha)" >"$legacy"
cp "$legacy" "$TEMP/expected"
systemctl() {
  printf '%s\n' "$*" >>"$TEMP/events"
  if [ "$1" = is-enabled ]; then printf 'disabled\n'; return 1; fi
  return 0
}
install_core_snapshot_assets "$TEMP/txn"
printf 'alpha\n' >"$TEMP/txn/otter-active.tsv"
mv "$legacy" "$(otter_service_unit alpha)"
printf '# regenerated\n' >>"$(otter_service_unit alpha)"
install_core_restore_assets "$TEMP/txn"
cmp "$legacy" "$TEMP/expected"
[ ! -e "$(otter_service_unit alpha)" ]
printf 'ok 1 - rollback restores the original generic unit bytes and new-name absence\n'
otter_start_node() { printf 'unexpected regeneration\n' >&2; return 1; }
otter_node_ready() { return 0; }
install_restore_otter_activity "$TEMP/txn"
grep -Fxq 'disable otter-alpha.service' "$TEMP/events"
grep -Fxq 'start otter-alpha.service' "$TEMP/events"
cmp "$legacy" "$TEMP/expected"
printf 'ok 2 - recovered original unit starts without migration and retains disabled state\n'
rm "$NODES_FILE"
iter_node_tags() { printf 'unexpected enumeration\n' >&2; return 9; }
mkdir "$TEMP/empty"
install_core_snapshot_assets "$TEMP/empty"
printf 'ok 3 - first installation snapshots absent storage without enumerating nodes\n'
printf 'PASS: 3 isolated Otter recovery assertions\n'
