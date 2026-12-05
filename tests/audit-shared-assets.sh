#!/usr/bin/env bash
# Deterministic sibling-publish interleavings using actual recovery helpers.
# Only temporary regular files are touched; no global shared lock is assumed.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP="$(mktemp -d)"; trap 'rm -rf -- "$TEMP"' EXIT
source "$ROOT/lib/install.sh"
CLOUDFLARED_BIN="$TEMP/cloudflared"; MTP_BIN="$TEMP/mtp"
systemd_available() { return 1; }
command_exists() { return 1; }
count=0
for helper in install_restore_paths install_core_restore_assets; do
  for present in absent present; do
    txn="$TEMP/$helper-$present"; mkdir -p "$txn/files" "$txn/assets"
    printf '%s\n' "$CLOUDFLARED_BIN" "$MTP_BIN" >"$txn/paths"
    cp "$txn/paths" "$txn/asset-paths"
    if [ "$present" = present ]; then
      for i in 0 1; do
        printf 'old-snapshot\n' >"$txn/files/$i"; cp "$txn/files/$i" "$txn/assets/$i"
        touch "$txn/present.$i" "$txn/assets/present.$i"
      done
    fi
    # Another manager wins publication after our snapshot. Recovery must never
    # delete it for old absence or overwrite it with the old generation.
    printf 'sibling-cloudflared-new\n' >"$CLOUDFLARED_BIN"
    printf 'sibling-mtp-new\n' >"$MTP_BIN"
    "$helper" "$txn"
    [ "$(cat "$CLOUDFLARED_BIN")" = sibling-cloudflared-new ]
    [ "$(cat "$MTP_BIN")" = sibling-mtp-new ]
    count=$((count+1))
    printf 'ok %s - %s keeps sibling cloudflared and mtp after %s snapshot\n' "$count" "$helper" "$present"
  done
done
printf 'PASS: %s shared-asset recovery interleavings\n' "$count"
