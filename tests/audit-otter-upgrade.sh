#!/usr/bin/env bash
# Local binary/config fixtures only: no service manager or external downloads.
# shellcheck disable=SC2034
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP="$(mktemp -d)"; trap 'rm -rf -- "$TEMP"' EXIT
BASE_DIR="$TEMP/base"
source "$ROOT/metadata/upstream.env"
source "$ROOT/lib/otter.sh"
source "$ROOT/lib/settings.sh"
SETTING_FILE="$TEMP/settings.json"
print_info() { :; }; print_ok() { :; }
print_warn() { printf '%s\n' "$*" >&2; }; print_err() { printf '%s\n' "$*" >&2; }
N=0
ok() { N=$((N+1)); printf 'ok %d - %s\n' "$N" "$*"; }
fail() { printf 'not ok - %s\n' "$*" >&2; exit 1; }
digest() { sha256sum "$1" | awk '{print $1}'; }
fixture_binary() {
  printf '#!/usr/bin/env bash\nif [ "${1:-}" = --version ]; then printf "otter-server %s\\n"; exit 0; fi\nexit 1\n' "$2" >"$1"
  chmod 0755 "$1"
}
fixture_binary "$TEMP/new" 0.2.7
fixture_binary "$TEMP/old" 0.2.6
printf '#!/usr/bin/env bash\nexit 126\n' >"$TEMP/broken"; chmod 0755 "$TEMP/broken"
[ "$OTTER_VERSION" = 0.2.7 ] && [[ "$OTTER_RELEASE_BASE" == */v0.2.7 ]] && [[ "$OTTER_STATIC_BASE" == */otter-static-0.2.7 ]] || fail 'version URLs are not locked'
uname() { printf 'x86_64\n'; }
[ "$(otter_static_sha256)" = 712a48b5850cb649c266beba29062f896e2a11589ce635db81ebe65afee4e2dd ] || fail 'x86_64 static pin'
[ "$(otter_upstream_sha256)" = cde6e8c8ca49e40fe47c357482007398eb79231dd393e3ba814cc94821790617 ] || fail 'x86_64 upstream pin'
uname() { printf 'aarch64\n'; }
[ "$(otter_static_sha256)" = 5e2450b01505574ba14b6ff5f64c3080c2118d1351cd14561a8eb35b64d152ef ] || fail 'aarch64 static pin'
[ "$(otter_upstream_sha256)" = cb6b0c8bfa0e750e809e303631aa01a7957864e4235954802eaf23bf3bd9b9ed ] || fail 'aarch64 upstream pin'
uname() { printf 'x86_64\n'; }
ok 'v0.2.7 upstream and static URLs have verified pins for both architectures'
mkdir -p "$(otter_bin_dir)" "$TEMP/archive/otter-proxy-linux-x86_64"
cp "$TEMP/new" "$TEMP/archive/otter-proxy-linux-x86_64/otter-server"
tar -czf "$TEMP/upstream.tar.gz" -C "$TEMP/archive" otter-proxy-linux-x86_64
OTTER_STATIC_SHA256_X86_64="$(digest "$TEMP/new")"
OTTER_UPSTREAM_SHA256_X86_64="$(digest "$TEMP/upstream.tar.gz")"
STATIC_SOURCE="$TEMP/new"; STATIC_MODE=ok; UPSTREAM_MODE=ok
curl() {
  local output='' url="${!#}"
  printf '%s\n' "$url" >>"$TEMP/requests"
  while [ "$#" -gt 0 ]; do if [ "$1" = -o ]; then output="$2"; break; fi; shift; done
  case "$url" in
    *musl) [ "$STATIC_MODE" = ok ] || return 22; cp "$STATIC_SOURCE" "$output" ;;
    *.tar.gz) [ "$UPSTREAM_MODE" = ok ] || return 22; cp "$TEMP/upstream.tar.gz" "$output" ;;
    *) return 92 ;;
  esac
}
bin="$(otter_server_bin)"
cp "$TEMP/new" "$bin"; : >"${bin}.static"
otter_binary_ready || fail 'valid static executable rejected'
rm "${bin}.static"
otter_binary_ready && otter_binary_is_static || fail 'static detection trusted only the marker'
: >"${bin}.static"
cp "$TEMP/old" "$bin"
! otter_binary_ready || fail 'old executable accepted'
otter_install_binary
cmp "$bin" "$TEMP/new" && otter_binary_ready || fail 'old executable was not upgraded'
ok 'existing old static binary upgrades to the pinned version and new static binary is reusable'
printf '\n# tampered\n' >>"$bin"
! otter_binary_ready || fail 'version-shaped tampered binary accepted'
STATIC_MODE=fail
before="$(digest "$bin")"
if otter_install_binary 2>"$TEMP/expected.err"; then fail 'unavailable static source succeeded'; fi
[ "$(digest "$bin")" = "$before" ] || fail 'failed download replaced old executable'
! grep -q '\.tar\.gz$' "$TEMP/requests" || fail 'default failure fell back upstream'
ok 'readiness rejects modified executables and default static failure preserves the installed binary'
STATIC_MODE=ok; STATIC_SOURCE="$TEMP/old"
if otter_install_binary 2>"$TEMP/expected.err"; then fail 'static checksum mismatch succeeded'; fi
[ "$(digest "$bin")" = "$before" ] || fail 'bad static hash replaced executable'
OTTER_STATIC_SHA256_X86_64="$(digest "$TEMP/old")"
if otter_install_binary 2>"$TEMP/expected.err"; then fail 'wrong version static binary succeeded'; fi
[ "$(digest "$bin")" = "$before" ] || fail 'bad static version replaced executable'
STATIC_SOURCE="$TEMP/broken"; OTTER_STATIC_SHA256_X86_64="$(digest "$TEMP/broken")"
if otter_install_binary 2>"$TEMP/expected.err"; then fail 'non-runnable candidate succeeded'; fi
[ "$(digest "$bin")" = "$before" ] || fail 'broken candidate replaced executable'
ok 'static hash, version and execution failures preserve the existing binary'
STATIC_MODE=fail; OTTER_ALLOW_UPSTREAM=1
OTTER_UPSTREAM_SHA256="$(printf '%064d' 0)"
if otter_install_binary 2>"$TEMP/expected.err"; then fail 'bad upstream hash succeeded'; fi
[ "$(digest "$bin")" = "$before" ] || fail 'bad upstream hash replaced executable'
unset OTTER_UPSTREAM_SHA256
otter_install_binary 2>"$TEMP/expected.err"
cmp "$bin" "$TEMP/new" && [ -f "${bin}.verified" ] && [ ! -e "${bin}.static" ] && otter_binary_ready || fail 'verified upstream installation failed'
printf '\n# tampered\n' >>"$bin"
! otter_binary_ready || fail 'tampered upstream executable accepted'
cp "$TEMP/new" "$bin"; rm "${bin}.verified"
! otter_binary_ready || fail 'upstream executable without verification receipt accepted'
ok 'opted-in pinned upstream fallback records and checks the installed executable digest'
if find "$(otter_bin_dir)" -name '.otter-server.*' | grep -q .; then fail 'candidate staging files leaked'; fi
ok 'candidate files are cleaned after successful and failed installation'
cp "$TEMP/old" "$bin"
printf 'original static marker\n' >"${bin}.static"
printf 'original upstream receipt\n' >"${bin}.verified"
before="$(digest "$bin")"
for flavor in 1 0; do
  (
    mv() { if [ "${!#}" = "$bin" ]; then return 19; fi; command mv "$@"; }
    if otter_install_candidate "$TEMP/new" "$flavor" "$OTTER_UPSTREAM_SHA256_X86_64"; then fail 'failed binary rename succeeded'; fi
  )
  [ "$(digest "$bin")" = "$before" ] || fail 'failed rename replaced current binary'
  [ "$(cat "${bin}.static")" = 'original static marker' ] && [ "$(cat "${bin}.verified")" = 'original upstream receipt' ] || fail 'failed rename did not restore metadata'
done
if find "$(otter_bin_dir)" -name '.otter-server.*' | grep -q .; then fail 'failed rename leaked staging files'; fi
ok 'a failed final rename preserves binary bytes and restores static/upstream verification metadata'
(
  source "$ROOT/lib/argo.sh"
  cat >"$TEMP/live.c" <<'C'
#include <stdio.h>
#include <string.h>
#include <unistd.h>
int main(int argc, char **argv) {
  if (argc == 2 && !strcmp(argv[1], "--version")) { puts("otter-server 0.2.6"); return 0; }
  for (;;) pause();
}
C
  cc -O2 -o "$TEMP/live-old" "$TEMP/live.c"
  cp "$TEMP/live-old" "$bin"
  mkdir -p "$(otter_node_dir live)"
  : >"$(otter_node_file live server.toml)"
  "$bin" run --config "$(otter_node_file live server.toml)" & live=$!
  trap 'kill "$live" 2>/dev/null || true; wait "$live" 2>/dev/null || true' EXIT
  for _ in {1..50}; do otter_proc_matches "$live" live && break; sleep .02; done
  otter_proc_matches "$live" live || fail 'running fixture identity not established'
  OTTER_STATIC_SHA256_X86_64="$(digest "$TEMP/new")"
  STATIC_MODE=ok; STATIC_SOURCE="$TEMP/new"
  node_value() { printf 24444; }
  otter_node_running() { otter_proc_matches "$live" "$1"; }
  otter_node_ready() { otter_node_running "$1"; }
  otter_start_node live
  kill -0 "$live" && otter_proc_matches "$live" live && otter_binary_ready || fail 'atomic live upgrade interrupted the old service'
  [[ "$(readlink "/proc/$live/exe")" == *' (deleted)' ]] || fail 'old process did not retain its original executable'
  otter_start_node live
)
ok 'manual sync upgrades a running 0.2.6 binary atomically without stopping or losing ownership of its process'
MEMORY_KB=131072
effective_memory_kb() { printf '%s\n' "$MEMORY_KB"; }
for memory in 131072 262144 524287 invalid; do MEMORY_KB="$memory"; [ "$(otter_resolve_quic_profile)" = default ] || fail 'small/unknown capacity selected high'; done
for memory in 524288 1048576; do MEMORY_KB="$memory"; [ "$(otter_resolve_quic_profile)" = high ] || fail 'large capacity did not select high'; done
ot_quic_window=default; MEMORY_KB=1048576; [ "$(otter_resolve_quic_profile)" = default ] || fail 'explicit default ignored'
ot_quic_window=high; MEMORY_KB=131072; [ "$(otter_resolve_quic_profile)" = high ] || fail 'explicit high ignored'
ot_quic_window=invalid; if otter_resolve_quic_profile 2>"$TEMP/expected.err"; then fail 'invalid profile accepted'; fi
unset ot_quic_window
ok 'memory-aware QUIC selection uses the 512 MiB boundary and respects validated overrides'
dir="$TEMP/node"; mkdir "$dir"; printf '\060\003\002\001\000' >"$dir/server.crt"
otter_write_server_toml "$dir" 24444 token 1 high
grep -Fxq 'quic_stream_receive_window_bytes = 16777216' "$dir/server.toml" && grep -Fxq 'quic_receive_window_bytes = 67108864' "$dir/server.toml" && grep -Fxq 'quic_send_window_bytes = 33554432' "$dir/server.toml" || fail 'high windows mismatch'
otter_write_server_toml "$dir" 24444 token 0 default
grep -Fxq 'quic_stream_receive_window_bytes = 8388608' "$dir/server.toml" && grep -Fxq 'quic_receive_window_bytes = 33554432' "$dir/server.toml" && grep -Fxq 'quic_send_window_bytes = 16777216' "$dir/server.toml" && grep -Fxq 'enable_quic = false' "$dir/server.toml" || fail 'default windows mismatch'
before="$(digest "$dir/server.toml")"
if otter_write_server_toml "$dir" 24444 token 1 bogus 2>"$TEMP/expected.err"; then fail 'invalid profile config succeeded'; fi
[ "$(digest "$dir/server.toml")" = "$before" ] || fail 'invalid profile replaced config'
ok 'TOML writes all v0.2.7 windows explicitly and preserves the old config on invalid profile'
name=$'  香港 #1 %\tNode  '
otter_write_invitation "$dir" '203.0.113.1:24444' www.apple.com token 1 "$name"
[ "$(jq -r .name "$dir/invitation.json")" = $'香港 #1 %\tNode' ] || fail 'custom name not serialized'
link="$(otter_link_from_invitation "$dir" www.apple.com)"
[[ "$link" == *'#香港%20%231%20%25%09Node' ]] || fail 'fragment escaping does not match upstream'
payload="${link#otter://}"; payload="${payload%%#*}"
[[ "$payload" != *[=+/]* ]] || fail 'payload is not unpadded base64url'
while [ $(( ${#payload} % 4 )) -ne 0 ]; do payload+="="; done
decoded="$(printf '%s' "$payload" | tr '_-' '/+' | base64 -d)"
[ "$(jq -r .name <<<"$decoded")" = $'香港 #1 %\tNode' ] || fail 'custom name did not survive payload decode'
ok 'custom display names survive invitation and base64url links with upstream fragment escaping'
before="$(digest "$dir/invitation.json")"
if otter_write_invitation "$dir" '203.0.113.1:24444' www.apple.com token 1 $' \t ' 2>"$TEMP/expected.err"; then fail 'whitespace-only explicit name accepted'; fi
[ "$(digest "$dir/invitation.json")" = "$before" ] || fail 'invalid name replaced invitation'
otter_write_invitation "$dir" '203.0.113.1:24444' www.apple.com token 0
jq -e 'has("name") | not' "$dir/invitation.json" >/dev/null || fail 'legacy invitation gained name'
[[ "$(otter_link_from_invitation "$dir" www.apple.com)" == *'#www.apple.com' ]] || fail 'legacy fragment fallback failed'
ok 'whitespace-only names reject safely and legacy invitations retain the SNI fallback'
[[ "$(otter_link_fragment $'A\u3000B\u00A0C#%')" = 'A%E3%80%80B%C2%A0C%23%25' ]] || fail 'Unicode whitespace fragment escaping failed'
[ "$(otter_normalize_node_name $'\u3000香港\u00A0')" = 香港 ] || fail 'Unicode name trim failed'
ok 'Unicode whitespace names use upstream trimming and UTF-8 percent escaping'
source "$ROOT/lib/node-auto.sh"
generate_tag() { printf 'otter-test\n'; }
otter_reclaim_port() { return 0; }
otter_generate_cert() { printf '\060\003\002\001\000' >"$1/server.crt"; : >"$1/server.key"; }
auto_save_node() { printf '%s\n' "$2" >"$TEMP/node.json"; printf '%s\n' "$3" >"$TEMP/secret.json"; }
ENV_NAME='香港 #1 %'; ot_advertise='203.0.113.1:24444'; ot_quic_window=default
auto_add_otter 24444
[ "$(jq -r .name "$TEMP/node.json")" = '香港 #1 %-Otter' ] && [ "$(jq -r .otter_quic_window "$TEMP/node.json")" = default ] || fail 'node metadata lost name/profile'
[ "$(jq -r .name "$(otter_node_file otter-test invitation.json)")" = '香港 #1 %-Otter' ] || fail 'auto add failed to pass display name to invitation'
[[ "$(cat "$(otter_node_file otter-test link.txt)")" == *'#香港%20%231%20%25-Otter' ]] || fail 'auto add failed to use display-name fragment'
grep -Fxq 'quic_stream_receive_window_bytes = 8388608' "$(otter_node_file otter-test server.toml)" || fail 'auto add ignored profile'
ok 'automatic Otter node creation carries the display name and selected profile into sidecar artifacts'
printf 'PASS: %s isolated Otter upgrade assertions\n' "$N"
