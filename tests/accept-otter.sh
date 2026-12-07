#!/usr/bin/env bash
# Optional acceptance against a locally supplied verified Otter binary. No download or system service.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
binary="${OTTER_ACCEPT_BINARY:?Set OTTER_ACCEPT_BINARY to the v0.2.7 otter-server executable}"
TEMP="$(mktemp -d)"; pid=''
cleanup() { [ -z "$pid" ] || { kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; }; rm -rf -- "$TEMP"; }
trap cleanup EXIT
BASE_DIR="$TEMP/base"
source "$ROOT/metadata/upstream.env"
source "$ROOT/lib/otter.sh"
print_info() { :; }; print_ok() { :; }; print_warn() { printf '%s\n' "$*" >&2; }; print_err() { printf '%s\n' "$*" >&2; }
[ "$("$binary" --version)" = "otter-server $OTTER_VERSION" ]
case "$(uname -m)" in
  x86_64) expected="$OTTER_STATIC_SHA256_X86_64" ;;
  aarch64) expected="$OTTER_STATIC_SHA256_AARCH64" ;;
  *) printf 'unsupported acceptance architecture\n' >&2; exit 1 ;;
esac
[ "$(sha256sum "$binary" | awk '{print $1}')" = "$expected" ]
printf 'ok 1 - real Otter static binary matches the pinned digest and version\n'
dir="$TEMP/node"; mkdir "$dir"
otter_generate_cert "$dir" www.apple.com
name=$'香港 #1 %\tNode'
otter_write_invitation "$dir" '203.0.113.1:24444' www.apple.com token 1 "$name"
manager_link="$(otter_link_from_invitation "$dir" www.apple.com)"
upstream_link="$("$binary" link --invitation "$dir/invitation.json")"
[ "${manager_link##*#}" = "${upstream_link##*#}" ]
counter=0
for value in "$manager_link" "$upstream_link"; do
  counter=$((counter+1))
  payload="${value#otter://}"; payload="${payload%%#*}"
  while [ $(( ${#payload} % 4 )) -ne 0 ]; do payload+="="; done
  printf '%s' "$payload" | tr '_-' '/+' | base64 -d | jq -S 'if has("enable_quic") then . else . + {enable_quic:true} end' >"$TEMP/decoded-$counter.json"
done
cmp "$TEMP/decoded-1.json" "$TEMP/decoded-2.json"
printf 'ok 2 - real Otter parses the invitation and matches manager link payload and fragment\n'
# A zero port requests an ephemeral listener from the OS; only this child is stopped.
for profile in default high; do
  otter_write_server_toml "$dir" 0 token 1 "$profile"
  "$binary" run --config "$dir/server.toml" >"$TEMP/server-$profile.log" 2>&1 & pid=$!
  sleep 0.2
  kill -0 "$pid" 2>/dev/null || { cat "$TEMP/server-$profile.log" >&2; exit 1; }
  kill "$pid"; wait "$pid" 2>/dev/null || true; pid=''
done
printf 'ok 3 - real Otter starts using generated default and high QUIC profile configs\n'
printf 'PASS: 3 real Otter acceptance assertions\n'
