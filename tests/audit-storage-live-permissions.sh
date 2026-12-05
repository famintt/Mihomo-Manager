#!/usr/bin/env bash
set -euo pipefail
if [ "$(id -u)" != 0 ] || ! command -v setpriv >/dev/null; then
  echo 'SKIP: live storage DAC regression requires root and util-linux setpriv'; exit 0
fi
test_user=nobody
test_group="$(id -gn "$test_user")"
test_uid="$(id -u "$test_user")"; test_gid="$(id -g "$test_user")"
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
chmod 0755 "$scratch"
export BASE_DIR="$scratch/base" LIB_DIR="$scratch/lib" CERT_DIR="$scratch/base/certs"
export LOG_DIR="$scratch/base/logs" RUNTIME_DIR="$scratch/base/run"
export NODES_FILE="$scratch/base/nodes.json" SECRETS_FILE="$scratch/base/secrets.json"
export CONFIG_FILE="$scratch/base/config.yaml" SETTING_FILE="$scratch/base/settings.json"
export MIHOMO_SERVICE_USER="$test_user" MIHOMO_SERVICE_GROUP="$test_group"
export MIHOMO_DATA_DIR="$scratch/base/data" MM_TEST_MODE=1
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/mm.sh"
unset MM_TEST_MODE
# Use an existing unprivileged account; never mutate the host account database.
service_ensure_identity() { return 0; }
init_storage
printf 'fixture-cert\n' >"$CERT_DIR/test.crt"
sanitize_permissions
setpriv --reuid="$test_uid" --regid="$test_gid" --clear-groups -- sh -c '
  root=$1
  n=0
  while [ "$n" -lt 3000 ]; do
    cat "$root/config.yaml" "$root/certs/test.crt" >/dev/null || exit 1
    [ ! -r "$root/nodes.json" ] && [ ! -r "$root/secrets.json" ] && [ ! -r "$root/settings.json" ] || exit 2
    n=$((n + 1))
  done
' sh "$BASE_DIR" &
reader=$!
for round in $(seq 1 30); do init_storage; sanitize_permissions; done
wait "$reader"
echo 'ok 1 - concurrent unprivileged core reads retain config and certificate access throughout storage refresh'
for file in "$NODES_FILE" "$SECRETS_FILE" "$SETTING_FILE"; do [ "$(stat -c %a "$file")" = 600 ]; done
echo 'ok 2 - node metadata, credentials and settings remain root private'
