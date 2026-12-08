#!/usr/bin/env bash
# Offline regression checks for Otter retirement and uninstall recovery semantics.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
INSTALL="$ROOT/lib/install.sh"
SERVICE="$ROOT/lib/service.sh"
CLI="$ROOT/lib/cli-add.sh"
SUB="$ROOT/lib/sub.sh"
NETWORK="$ROOT/lib/network.sh"
failed=0
passed=0
pass() { passed=$((passed+1)); printf 'ok %s - %s\n' "$passed" "$1"; }
fail() { failed=$((failed+1)); printf 'not ok - %s\n' "$1" >&2; }

for file in "$ROOT"/lib/*.sh; do
  for symbol in otter_node_running otter_node_ready otter_start_node otter_service_unit otter_existing_unit otter_unit_owned install_restore_otter_activity; do
    if grep -Fq "$symbol" "$file"; then fail "$file still references removed runtime symbol $symbol"; fi
  done
done
[ "$failed" -eq 0 ] && pass 'library has no references to deleted Otter runtime entry points'
for symbol in otter-active.tsv otter-unit-enabled.tsv; do
  if grep -Fq "$symbol" "$INSTALL"; then fail "core transaction still snapshots $symbol"; fi
done
[ "$failed" -eq 0 ] && pass 'core rollback no longer records Otter activity or enabled state'
grep -Fq 'install_core_retire_committed_otter "$txn"' "$INSTALL" && pass 'committed core migration keeps the Otter retirement hook' || fail 'committed core migration lost the Otter retirement hook'
uninstall="$(sed -n '/^uninstall_project() {/,/^}/p' "$INSTALL")"
retire_line="$(printf '%s\n' "$uninstall" | grep -n 'if ! otter_retire_legacy_artifacts' | cut -d: -f1 || true)"
snapshot_line="$(printf '%s\n' "$uninstall" | grep -n 'if ! uninstall_snapshot' | cut -d: -f1 || true)"
if [[ "$retire_line" =~ ^[0-9]+$ && "$snapshot_line" =~ ^[0-9]+$ ]] && (( retire_line < snapshot_line )); then pass 'uninstall retires Otter before creating its rollback snapshot'; else fail 'uninstall snapshot is not ordered after legacy retirement'; fi
restore="$(sed -n '/^uninstall_restore() {/,/^}/p' "$INSTALL")"
for symbol in otter_node_running otter_node_ready otter_start_node install_restore_otter_activity otter-unit-paths otter-units/; do
  if printf '%s' "$restore" | grep -Fq "$symbol"; then fail "uninstall rollback still restores or invokes $symbol"; fi
done
if grep -Fq 'otter-unit-paths' "$INSTALL"; then fail 'uninstall still snapshots or deletes saved Otter unit paths'; else pass 'uninstall has no Otter unit snapshot or restore path'; fi
[ "$failed" -eq 0 ] && pass 'uninstall rollback cannot recreate or restart retired Otter sidecars'
grep -Fq 'verify_data_plane_ready || fail=1' "$CLI" && pass 'doctor retains generic dataplane readiness' || fail 'doctor lost generic readiness'
if grep -Fq 'otter_node_ready' "$CLI"; then fail 'doctor still waits for deleted Otter readiness'; else pass 'doctor does not wait for Otter readiness'; fi
if grep -Fq 'otter_quic' "$SERVICE"; then fail 'dataplane readiness still probes Otter QUIC'; else pass 'dataplane readiness excludes Otter QUIC'; fi
if sed -n '/^tcp_probeable_protocol() {/,/^}/p' "$NETWORK" | grep -Fq otter; then fail 'TCP probe set still accepts retired Otter'; else pass 'TCP probe set excludes retired Otter'; fi
if grep -Fq 'otter=1' "$SUB"; then fail 'subscription still advertises Otter protocol support'; else pass 'subscription omits retired Otter support'; fi
TEMP="$(mktemp -d)"
trap 'rm -rf -- "$TEMP"' EXIT
BASE_DIR="$TEMP"
source "$SERVICE"
NODES_FILE="$TEMP/nodes.json"
printf '{}\n' >"$NODES_FILE"
node_meta_bulk() { printf 'legacy\totter\tnot-a-port\t\n'; }
print_ok() { :; }
print_err() { printf '%s\n' "$*" >&2; }
if verify_data_plane_ready; then pass 'legacy Otter row is skipped by generic dataplane readiness'; else fail 'legacy Otter row blocked generic dataplane readiness'; fi
if [ "$failed" -ne 0 ]; then printf 'FAIL: %s recovery assertions failed (%s passed)\n' "$failed" "$passed" >&2; exit 1; fi
printf 'PASS: %s offline Otter recovery assertions\n' "$passed"
