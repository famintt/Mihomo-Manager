#!/usr/bin/env bash
# Offline tune regression: only private /tmp files and a mocked sysctl are changed.
# shellcheck disable=SC1091,SC2015,SC2030,SC2031,SC2317
set -eEuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$ROOT/lib/resources.sh"
TEST_ROOT="$(mktemp -d /tmp/mm-audit-tune.XXXXXX)"
cleanup() { chmod -R u+rwX "${TEST_ROOT}"; command rm -rf -- "${TEST_ROOT}"; }
trap cleanup EXIT
source "${ROOT}/lib/tune.sh"
PASS=0
BUFFER=33554432
MAIN=99-mihomo-manager-net-tune.conf
EXTRA=98-mihomo-manager-net-tune-extra.conf
WARN_LOG="${TEST_ROOT}/warnings"
RM_LOG="${TEST_ROOT}/removals"
CALL_LOG="${TEST_ROOT}/sysctl-calls"
: >"${WARN_LOG}"; : >"${RM_LOG}"; : >"${CALL_LOG}"
MOCK_FAIL_READ=""; MOCK_FAIL_WRITE=""; MOCK_FAIL_VALUE=""; DENY_RM=""
declare -A MOCK_VALUES=()
ok() { PASS=$((PASS + 1)); printf 'ok %d - %s\n' "${PASS}" "$*"; }
fail() { printf 'not ok - %s\n' "$*" >&2; exit 1; }
reject() { if "$@" >"${TEST_ROOT}/rejected.out" 2>"${TEST_ROOT}/rejected.err"; then fail "unexpected success: $*"; fi; }
assert_eq() { [ "$1" = "$2" ] || fail "$3: expected <$1>, got <$2>"; }
print_ok() { :; }
print_warn() { printf '%s\n' "$*" >>"${WARN_LOG}"; }
manager_env_or_setting() { printf '%s' "${!1:-}"; }
for PROFILE in '1:1:20' '65535:1:20' '65536:4:20' '131071:4:20' '131072:8:50' '262143:8:50' '262144:16:75' '524287:16:75' '524288:32:100'; do
  IFS=: read -r MEM CAP GC <<<"${PROFILE}"
  assert_eq "${CAP}" "$(NET_TUNE_MEM_KB="${MEM}" get_tcp_buffer_cap_mb)" 'socket cap boundary'
  assert_eq "${GC}" "$(NET_TUNE_MEM_KB="${MEM}" GOGC='' go_gc_value)" 'GOGC boundary'
done
ok 'effective-memory boundaries select conservative socket caps and Go GC values'
assert_eq off "$(go_gc=off GOGC=100 go_gc_value)" 'explicit go_gc override'
assert_eq off "$(GOGC=off go_gc_value)" 'explicit GOGC off'
assert_eq 37 "$(GOGC=37 go_gc_value)" 'explicit numeric GOGC'
assert_eq 50 "$(NET_TUNE_MEM_KB=131072 GOGC=invalid go_gc_value)" 'invalid GOGC fallback'
ok 'explicit GC overrides are preserved and invalid environment values fall back safely'
assert_eq 8 "$(effective_memory_kb() { printf invalid; }; NET_TUNE_MEM_KB=invalid get_tcp_buffer_cap_mb)" 'unknown memory fallback'
for MEM in 32768 65536 131072 1048576; do
  for PROTOCOL in tcp udp; do
    read -r LOW PRESSURE HIGH <<<"$(NET_TUNE_MEM_KB="${MEM}" "manager_${PROTOCOL}_mem_pages")"
    if [ "${PROTOCOL}" = tcp ]; then
      [ "${LOW}" -gt 0 ] && [ "${LOW}" -lt "${PRESSURE}" ] && [ "${PRESSURE}" -lt "${HIGH}" ] || fail 'ordered TCP memory thresholds'
    else
      [ "${LOW}" -gt 0 ] && [ "${LOW}" = "${HIGH}" ] && [ "${PRESSURE}" = "${HIGH}" ] || fail 'effective UDP budget threshold'
    fi
    DIVISOR=4; [ "${PROTOCOL}" = tcp ] || DIVISOR=8
    [ "$((HIGH * $(getconf PAGESIZE)))" -le "$((MEM * 1024 / DIVISOR))" ] || fail 'aggregate memory exceeded capacity fraction'
  done
done
assert_eq '1 2 3' "$(NET_TUNE_MEM_KB=1 manager_tcp_mem_pages)" 'minimum page triplet'
assert_eq 1 "$(NET_TUNE_MEM_KB=0008 get_tcp_buffer_cap_mb)" 'decimal memory override with leading zeroes'
ok 'TCP/UDP aggregate budgets scale below 64 MiB without the former fixed floor'
# Defense against accidental real /etc cleanup, including the original B1 path.
rm() {
  local target="${!#}"
  printf '%s\n' "${target}" >>"${RM_LOG}"
  [[ "${target}" == "${TEST_ROOT}/"* ]] || return 91
  [ "${target}" != "${DENY_RM}" ] || return 73
  command rm "$@"
}
# Every sysctl call is intercepted, even when testing as root.
sysctl() {
  local mode="${1:-}" key="${2:-}" value
  printf '%s\n' "$*" >>"${CALL_LOG}"
  case "${mode}" in
  -n)
    [ "${key}" != "${MOCK_FAIL_READ}" ] && [ -n "${MOCK_VALUES[${key}]+set}" ] || return 1
    value="${MOCK_VALUES[${key}]}"
    if [ "${key}" = net.ipv4.tcp_mem ]; then value="${value// /$'\t'}"; fi
    printf '%s\n' "${value}" ;;
  -w)
    value="${key#*=}"; key="${key%%=*}"
    [ -n "${MOCK_VALUES[${key}]+set}" ] || return 1
    if [ "${key}" = "${MOCK_FAIL_WRITE}" ] && { [ -z "${MOCK_FAIL_VALUE}" ] || [ "${value}" = "${MOCK_FAIL_VALUE}" ]; }; then return 1; fi
    MOCK_VALUES["${key}"]="${value}" ;;
  *) fail "unexpected sysctl operation: $*" ;;
  esac
}
net_tune_sysctl_exists() { [ -n "${MOCK_VALUES[$1]+set}" ]; }
net_tune_sysctl_writable() { net_tune_sysctl_exists "$1"; }
owned() { printf '# mihomo-manager net_tune regression\n%s\n' "${2:-old}" >"$1"; }
warned() { [ -s "${WARN_LOG}" ] || fail 'expected a preservation/failure warning'; : >"${WARN_LOG}"; }
SYSCTL_D_DIR="${TEST_ROOT}/sysctl.d"
mkdir -p "${SYSCTL_D_DIR}" "${TEST_ROOT}/other/sysctl.d"
owned "${SYSCTL_D_DIR}/${MAIN}" keep-main
owned "${TEST_ROOT}/other/sysctl.d/${EXTRA}" outside-sentinel
printf '# another administrator\nkeep-me\n' >"${SYSCTL_D_DIR}/${EXTRA}"
BEFORE="$(sha256sum "${SYSCTL_D_DIR}/${EXTRA}")"
reject apply_sysctls_extra
assert_eq "${BEFORE}" "$(sha256sum "${SYSCTL_D_DIR}/${EXTRA}")" 'foreign file bytes'
warned; ok 'foreign same-named ordinary file is preserved and failure propagates'
command rm "${SYSCTL_D_DIR}/${EXTRA}"
owned "${SYSCTL_D_DIR}/${EXTRA}"
apply_sysctls_extra
[ ! -e "${SYSCTL_D_DIR}/${EXTRA}" ] && [ -f "${SYSCTL_D_DIR}/${MAIN}" ] || fail 'owned cleanup scope'
[ -f "${TEST_ROOT}/other/sysctl.d/${EXTRA}" ] || fail 'directory isolation sentinel'
ok 'owned legacy file alone is removed under SYSCTL_D_DIR; sibling sentinel survives'
ln -s "${TEST_ROOT}/other/sysctl.d/${EXTRA}" "${SYSCTL_D_DIR}/${EXTRA}"
reject apply_sysctls_extra
[ -L "${SYSCTL_D_DIR}/${EXTRA}" ] && [ -f "${TEST_ROOT}/other/sysctl.d/${EXTRA}" ] || fail 'symlink/target changed'
warned; ok 'symlink and its project-marked target are preserved'
command rm "${SYSCTL_D_DIR}/${EXTRA}"
ln -s "${TEST_ROOT}/missing-target" "${SYSCTL_D_DIR}/${EXTRA}"
reject apply_sysctls_extra
[ -L "${SYSCTL_D_DIR}/${EXTRA}" ] || fail 'dangling symlink removed'
warned; ok 'dangling symlink is preserved with warning'
command rm "${SYSCTL_D_DIR}/${EXTRA}"
mkfifo "${SYSCTL_D_DIR}/${EXTRA}"
reject apply_sysctls_extra
[ -p "${SYSCTL_D_DIR}/${EXTRA}" ] || fail 'nonregular target removed'
warned; ok 'nonregular file is rejected without opening a FIFO'
command rm "${SYSCTL_D_DIR}/${EXTRA}"
apply_sysctls_extra
[ ! -s "${WARN_LOG}" ] || fail 'missing file should not warn'
SYSCTL_D_DIR="${TEST_ROOT}/missing-directory" apply_sysctls_extra
ok 'missing legacy file and missing configured directory are successful no-ops'
owned "${SYSCTL_D_DIR}/${EXTRA}"
DENY_RM="${SYSCTL_D_DIR}/${EXTRA}"
reject apply_sysctls_extra
[ -f "${DENY_RM}" ] || fail 'failed deletion changed file'
warned; DENY_RM=""; ok 'rm failure is warned and returned to caller'
if [ "${EUID}" -ne 0 ]; then
  chmod 0555 "${SYSCTL_D_DIR}"
  reject apply_sysctls_extra
  [ -f "${SYSCTL_D_DIR}/${EXTRA}" ] || fail 'readonly directory cleanup changed file'
  chmod 0700 "${SYSCTL_D_DIR}"
  warned; ok 'actual readonly directory deletion fails and preserves file'
else
  printf '# skip actual DAC readonly test under root; injected rm failure covered\n'
fi
ln -s "${SYSCTL_D_DIR}" "${TEST_ROOT}/linked-sysctl.d"
if (SYSCTL_D_DIR="${TEST_ROOT}/linked-sysctl.d/"; apply_sysctls_extra); then fail 'symlink directory accepted'; fi
[ -f "${SYSCTL_D_DIR}/${EXTRA}" ] || fail 'symlink directory target changed'
warned; ok 'configured symlink directory including trailing slash is rejected'
(
  id() { printf '0\n'; }
  command_exists() { return 0; }
  net_tune_requested() { return 0; }
  set_setting() { return 0; }
  apply_sysctls() { return 0; }
  export MM_TEST_MODE=0
  DENY_RM="${SYSCTL_D_DIR}/${EXTRA}"
  reject apply_network_tune
)
ok 'legacy deletion failure propagates through apply_network_tune'
printf '# administrator file\n' >"${SYSCTL_D_DIR}/${EXTRA}"
reject remove_net_tune
[ ! -e "${SYSCTL_D_DIR}/${MAIN}" ] && [ -f "${SYSCTL_D_DIR}/${EXTRA}" ] || fail 'aggregate cleanup ownership'
warned; ok 'uninstall uses the same ownership gate and aggregates failures'
if grep -v -F "${TEST_ROOT}/" "${RM_LOG}"; then fail 'cleanup attempted outside isolated tree'; fi
ok 'all deletion attempts remain inside private test tree; real /etc is never touched'
reset_kernel() {
  local key target
  unset NET_TUNE_RUNTIME_SNAPSHOT_DIR
  MOCK_VALUES=(); MOCK_FAIL_READ=""; MOCK_FAIL_WRITE=""; MOCK_FAIL_VALUE=""
  while IFS=$'\t' read -r key target; do MOCK_VALUES["${key}"]="old-${key}"; done < <(net_tune_sysctl_targets "${BUFFER}")
  : >"${CALL_LOG}"
}
new_snapshot() {
  reset_kernel
  SNAP="${TEST_ROOT}/snapshot-$1"
  mkdir -m 700 "${SNAP}"
  net_tune_runtime_snapshot "${SNAP}" "${BUFFER}" || fail "snapshot $1"
}
: >"${CALL_LOG}"
KEYS="$(net_tune_sysctl_keys)"
assert_eq 21 "$(printf '%s\n' "${KEYS}" | wc -l)" 'candidate key count'
[ ! -s "${CALL_LOG}" ] || fail 'key enumeration invoked sysctl'
ok 'candidate key listing is read-only and contains exactly this module key set'
new_snapshot readonly
if grep -q '^-w ' "${CALL_LOG}"; then fail 'snapshot wrote a kernel value'; fi
for NAME in originals.tsv written.keys pending.key restored.keys; do
  assert_eq 600 "$(stat -c %a "${SNAP}/${NAME}")" 'private snapshot material mode'
done
assert_eq "${SNAP}" "${NET_TUNE_RUNTIME_SNAPSHOT_DIR}" 'snapshot activation in caller'
ok 'snapshot only reads existing keys into private 0600 transaction materials'
reset_kernel
unset 'MOCK_VALUES[net.ipv4.tcp_fastopen]'
SNAP="${TEST_ROOT}/snapshot-missing"; mkdir -m700 "${SNAP}"
net_tune_runtime_snapshot "${SNAP}" "${BUFFER}"
if grep -q '^net.ipv4.tcp_fastopen' "${SNAP}/originals.tsv"; then fail 'missing key recorded'; fi
ok 'missing kernel keys are absent from snapshot'
reset_kernel
SNAP="${TEST_ROOT}/snapshot-unreadable"; mkdir -m700 "${SNAP}"
MOCK_FAIL_READ=net.core.rmem_max
reject net_tune_runtime_snapshot "${SNAP}" "${BUFFER}"
[ -z "${NET_TUNE_RUNTIME_SNAPSHOT_DIR:-}" ] || fail 'failed snapshot activated'
ok 'existing unreadable key prevents transaction activation'
reset_kernel
SNAP="${TEST_ROOT}/snapshot-public"; mkdir -m755 "${SNAP}"
reject net_tune_runtime_snapshot "${SNAP}" "${BUFFER}"
ln -s "${TEST_ROOT}/snapshot-readonly" "${TEST_ROOT}/snapshot-link"
reject net_tune_runtime_snapshot "${TEST_ROOT}/snapshot-link" "${BUFFER}"
ok 'snapshot rejects nonprivate and symlink directories'
new_snapshot written-only
net_tune_sysctl_write net.core.rmem_max "${BUFFER}"
MOCK_VALUES[net.core.wmem_max]="${BUFFER}"
net_tune_runtime_restore "${SNAP}"
assert_eq old-net.core.rmem_max "${MOCK_VALUES[net.core.rmem_max]}" 'written key original'
assert_eq "${BUFFER}" "${MOCK_VALUES[net.core.wmem_max]}" 'unwritten key retained despite matching target'
ok 'restore only changes keys recorded as successful module writes'
new_snapshot conflict
net_tune_sysctl_write net.core.rmem_max "${BUFFER}"
net_tune_sysctl_write net.core.wmem_max "${BUFFER}"
MOCK_VALUES[net.core.rmem_max]=external-change
reject net_tune_runtime_restore "${SNAP}"
assert_eq external-change "${MOCK_VALUES[net.core.rmem_max]}" 'conflicting value preserved'
assert_eq old-net.core.wmem_max "${MOCK_VALUES[net.core.wmem_max]}" 'nonconflicting value restored'
[ -f "${SNAP}/originals.tsv" ] && [ -s "${SNAP}/written.keys" ] || fail 'conflict materials discarded'
MOCK_VALUES[net.core.wmem_max]=external-after-restore
MOCK_VALUES[net.core.rmem_max]="${BUFFER}"
net_tune_runtime_restore "${SNAP}"
assert_eq external-after-restore "${MOCK_VALUES[net.core.wmem_max]}" 'receipt protects already restored key'
ok 'conflict returns failure, retains evidence, and partial restore retry respects receipts'
new_snapshot failed-write
MOCK_FAIL_WRITE=net.core.rmem_max
reject net_tune_sysctl_write net.core.rmem_max "${BUFFER}"
[ ! -s "${SNAP}/written.keys" ] || fail 'failed write was recorded as successful'
MOCK_FAIL_WRITE=""; MOCK_VALUES[net.core.rmem_max]="${BUFFER}"
net_tune_runtime_restore "${SNAP}"
assert_eq "${BUFFER}" "${MOCK_VALUES[net.core.rmem_max]}" 'failed/unrecorded key not restored'
ok 'failed write is excluded from recovery even if its later value matches target'
new_snapshot pending
printf 'net.core.rmem_max\n' >"${SNAP}/pending.key"
MOCK_VALUES[net.core.rmem_max]="${BUFFER}"
reject net_tune_runtime_restore "${SNAP}"
assert_eq "${BUFFER}" "${MOCK_VALUES[net.core.rmem_max]}" 'uncertain pending write preserved'
ok 'uncertain interrupted write reports failure without claiming ownership'
new_snapshot restore-failure
net_tune_sysctl_write net.core.rmem_max "${BUFFER}"
MOCK_FAIL_WRITE=net.core.rmem_max; MOCK_FAIL_VALUE=old-net.core.rmem_max
reject net_tune_runtime_restore "${SNAP}"
[ -s "${SNAP}/written.keys" ] && [ ! -s "${SNAP}/restored.keys" ] || fail 'failed restore evidence'
MOCK_FAIL_WRITE=""; net_tune_runtime_restore "${SNAP}"
ok 'restore write failure returns error, preserves material and permits retry'
for KIND in mode link malformed nul missing; do
  new_snapshot "bad-${KIND}"
  net_tune_sysctl_write net.core.rmem_max "${BUFFER}"
  case "${KIND}" in
  mode) chmod 0644 "${SNAP}/written.keys" ;;
  link) command rm "${SNAP}/written.keys"; ln -s "${TEST_ROOT}/warnings" "${SNAP}/written.keys" ;;
  malformed) printf 'kernel.foreign.key\n' >>"${SNAP}/written.keys" ;;
  nul) printf '\0' >>"${SNAP}/originals.tsv" ;;
  missing) command rm "${SNAP}/pending.key" ;;
  esac
  : >"${CALL_LOG}"
  reject net_tune_runtime_restore "${SNAP}"
  if grep -q '^-w ' "${CALL_LOG}"; then fail "bad ${KIND} materials caused writes"; fi
done
ok 'unprotected, linked, malformed, NUL-containing and missing materials fail before restore writes'
new_snapshot full-application
SYSCTL_D_DIR="${TEST_ROOT}/runtime-persist"; mkdir "${SYSCTL_D_DIR}"
owned "${SYSCTL_D_DIR}/${EXTRA}"
apply_sysctls "${BUFFER}"
apply_sysctls_extra
assert_eq 21 "$(wc -l <"${SNAP}/written.keys")" 'full module successful-write ledger'
[ -f "${SYSCTL_D_DIR}/${MAIN}" ] && [ ! -e "${SYSCTL_D_DIR}/${EXTRA}" ] || fail 'application persistence/legacy cleanup'
while IFS=$'\t' read -r KEY TARGET; do
  case "${KEY}" in net.netfilter.nf_conntrack_max) continue ;; esac
  grep -Fxq "${KEY}=${TARGET}" "${SYSCTL_D_DIR}/${MAIN}" || fail "persistence mismatch: ${KEY}"
done < <(net_tune_sysctl_targets "${BUFFER}")
net_tune_runtime_restore "${SNAP}"
assert_eq old-net.ipv4.tcp_mem "${MOCK_VALUES[net.ipv4.tcp_mem]}" 'tab-normalized tcp_mem restored'
ok 'real application helpers journal all base/qdisc/conntrack keys with normalized readback'
new_snapshot persistence-failure
SYSCTL_D_DIR="${TEST_ROOT}/unavailable-persist"
reject apply_sysctls "${BUFFER}"
net_tune_runtime_restore "${SNAP}"
assert_eq old-net.core.rmem_max "${MOCK_VALUES[net.core.rmem_max]}" 'runtime rollback after persistence failure'
ok 'active transaction persistence failure propagates and runtime writes remain recoverable'
(
  id() { printf '0\n'; }
  command_exists() { [ "$1" = sysctl ]; }
  net_tune_requested() { return 0; }
  get_tcp_buffer_cap_mb() { printf '32'; }
  net_tune_candidates() { :; }
  TUNE_SETTING_LOG="${TEST_ROOT}/setting-writes"
  : >"${TUNE_SETTING_LOG}"
  : >"${CALL_LOG}"
  FAIL_PHASE=main
  set_setting() { printf 'setting %s %s\n' "$1" "$2" >>"${CALL_LOG}"; printf 'called\n' >>"${TUNE_SETTING_LOG}"; }
  apply_sysctls() {
    printf 'main\n' >>"${CALL_LOG}"
    case "${FAIL_PHASE}" in main) return 1;; main-INT) return 130;; esac
    return 0
  }
  apply_sysctls_extra() {
    printf 'extra\n' >>"${CALL_LOG}"
    case "${FAIL_PHASE}" in extra) return 1;; extra-TERM) return 143;; esac
    return 0
  }
  export MM_TEST_MODE=0
  status=0
  apply_network_tune || status=$?
  assert_eq 1 "${status}" 'main sysctl soft failure status'
  [ ! -s "${TUNE_SETTING_LOG}" ] || fail 'main sysctl failure persisted a buffer setting'
  assert_eq main "$(cat "${CALL_LOG}")" 'main failure call order'

  : >"${CALL_LOG}"; FAIL_PHASE=extra; status=0
  apply_network_tune || status=$?
  assert_eq 1 "${status}" 'extra sysctl soft failure status'
  [ ! -s "${TUNE_SETTING_LOG}" ] || fail 'extra sysctl failure persisted a buffer setting'
  assert_eq $'main\nextra' "$(cat "${CALL_LOG}")" 'extra failure call order'

  : >"${CALL_LOG}"; FAIL_PHASE='main-INT'; status=0
  apply_network_tune || status=$?
  assert_eq 130 "${status}" 'main phase signal status preserved'
  [ ! -s "${TUNE_SETTING_LOG}" ] || fail 'main signal persisted a buffer setting'

  : >"${CALL_LOG}"; FAIL_PHASE='extra-TERM'; status=0
  apply_network_tune || status=$?
  assert_eq 143 "${status}" 'extra phase signal status preserved'
  [ ! -s "${TUNE_SETTING_LOG}" ] || fail 'extra signal persisted a buffer setting'

  : >"${CALL_LOG}"; FAIL_PHASE=none; status=0
  apply_network_tune || status=$?
  assert_eq 0 "${status}" 'successful tune status'
  assert_eq $'main\nextra\nsetting net_tune_buffer_mb 32' "$(cat "${CALL_LOG}")" 'setting is committed after sysctls'
  [ -s "${TUNE_SETTING_LOG}" ] || fail 'successful tune did not persist the setting'
)
ok 'apply_network_tune defers setting writes and preserves signal-style statuses'
printf '1..%d\n' "${PASS}"
