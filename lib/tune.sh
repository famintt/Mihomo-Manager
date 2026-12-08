#!/usr/bin/env bash
set -eEuo pipefail

umask 077

go_gc_requested() {
  [ "$(manager_env_or_setting "go_gc")" = "off" ] && return 0
  return 1
}

manager_tune_memory_kb() {
  local mem_kb="${NET_TUNE_MEM_KB:-}"
  if ! [[ "${mem_kb}" =~ ^[0-9]{1,15}$ ]] || [[ "${mem_kb}" =~ ^0+$ ]]; then
    mem_kb="$(effective_memory_kb 2>/dev/null)" || mem_kb=''
  fi
  if [[ "${mem_kb}" =~ ^[0-9]{1,15}$ ]]; then
    mem_kb="$((10#${mem_kb}))"
  else
    mem_kb=0
  fi
  [ "${mem_kb}" -gt 0 ] || mem_kb=131072
  printf '%s' "${mem_kb}"
}

# Lower GOGC trades CPU for less heap growth; GOMEMLIMIT remains a soft limit.
go_gc_value() {
  local mem_kb
  if go_gc_requested; then printf off; return 0; fi
  if [ "${GOGC:-}" = off ] || [[ "${GOGC:-}" =~ ^[0-9]+$ ]]; then printf '%s' "${GOGC}"; return 0; fi
  mem_kb="$(manager_tune_memory_kb)" || return 1
  if ((mem_kb < 131072)); then printf 20
  elif ((mem_kb < 262144)); then printf 50
  elif ((mem_kb < 524288)); then printf 75
  else printf 100; fi
}

net_tune_requested() {
  case "$(manager_env_or_setting "net_tune")" in
  0 | off | no) return 1 ;;
  *) return 0 ;;
  esac
}

get_tcp_buffer_cap_mb() {
  local mem_kb
  mem_kb="$(manager_tune_memory_kb)" || return 1
  if ((mem_kb < 65536)); then
    printf '%s' 1
  elif ((mem_kb < 131072)); then
    printf '%s' 4
  elif ((mem_kb < 262144)); then
    printf '%s' 8
  elif ((mem_kb < 524288)); then
    printf '%s' 16
  else
    printf '%s' 32
  fi
}

# 兼容旧调用签名：统一标准不再按带宽/地区分档，只看内存。
calculate_net_tune_buffer_mb() {
  printf '%s' "$(get_tcp_buffer_cap_mb)"
}

manager_socket_mem_pages() {
  local divisor="$1" cap_mb="$2" mem_kb page_size pages max_pages cap_pages low pressure
  mem_kb="$(manager_tune_memory_kb)" || return 1
  page_size="$(getconf PAGESIZE 2>/dev/null || printf '4096')"
  [[ "${page_size}" =~ ^[0-9]+$ ]] && [ "${page_size}" -gt 0 ] || page_size=4096
  pages=$((mem_kb * 1024 / page_size))
  max_pages=$((pages / divisor))
  cap_pages=$((cap_mb * 1024 * 1024 / page_size))
  [ "${max_pages}" -gt "${cap_pages}" ] && max_pages="${cap_pages}"
  # Three pages is the smallest representable strictly increasing triplet.
  [ "${max_pages}" -ge 3 ] || max_pages=3
  low=$((max_pages / 4))
  pressure=$((max_pages / 2))
  [ "${low}" -lt 1 ] && low=1
  [ "${pressure}" -le "${low}" ] && pressure=$((low + 1))
  printf '%s %s %s' "${low}" "${pressure}" "${max_pages}"
}

manager_tcp_mem_pages() { manager_socket_mem_pages 4 128; }
manager_udp_mem_pages() {
  local thresholds high
  thresholds="$(manager_socket_mem_pages 8 64)" || return 1
  high="${thresholds##* }"
  # UDP accounting uses the first threshold; the other fields retain TCP format.
  printf '%s %s %s' "${high}" "${high}" "${high}"
}

manager_socket_default_bytes() {
  local cap_mb
  cap_mb="$(get_tcp_buffer_cap_mb)" || return 1
  case "${cap_mb}" in 1) printf 65536 ;; 4) printf 131072 ;; *) printf 262144 ;; esac
}

manager_tcp_output_bytes() {
  local cap_mb
  cap_mb="$(get_tcp_buffer_cap_mb)" || return 1
  printf '%s' "$((cap_mb * 1024 * 1024 / 8))"
}

manager_conntrack_max() {
  local cap_mb
  cap_mb="$(get_tcp_buffer_cap_mb)" || return 1
  case "${cap_mb}" in 1) printf 16384 ;; 4) printf 32768 ;; 8) printf 65536 ;; 16) printf 131072 ;; *) printf 196608 ;; esac
}

# Only these two manager files are ours. A name alone is not ownership proof;
# retain symlinks, non-regular files and same-named files without our header.
net_tune_owned_file() {
  local file="$1" first
  [ -f "${file}" ] && [ ! -L "${file}" ] || return 1
  IFS= read -r first <"${file}" || return 1
  case "${first}" in '# mihomo-manager net_tune'* ) return 0 ;; *) return 1 ;; esac
}

net_tune_write_config() (
  local name="$1" dir="${SYSCTL_D_DIR:-/etc/sysctl.d}" target tmp
  case "${name}" in 99-mihomo-manager-net-tune.conf | 98-mihomo-manager-net-tune-extra.conf) ;; *) return 1 ;; esac
  [ -d "${dir}" ] && [ ! -L "${dir}" ] && [ -w "${dir}" ] || return 1
  target="${dir}/${name}"
  if [ -e "${target}" ] || [ -L "${target}" ]; then net_tune_owned_file "${target}" || return 1; fi
  tmp="$(mktemp "${dir}/.${name}.XXXXXX" 2>/dev/null)" || return 1
  trap 'rm -f -- "${tmp}"' EXIT
  cat >"${tmp}" && chmod 0644 "${tmp}" && mv -f -- "${tmp}" "${target}"
)

net_tune_remove_config() {
  local name="$1" dir="${SYSCTL_D_DIR:-/etc/sysctl.d}" file
  case "${name}" in 99-mihomo-manager-net-tune.conf | 98-mihomo-manager-net-tune-extra.conf) ;; *) return 1 ;; esac
  while [[ "${dir}" != / && "${dir}" == */ ]]; do dir="${dir%/}"; done
  [ -e "${dir}" ] || [ -L "${dir}" ] || return 0
  if [ ! -d "${dir}" ] || [ -L "${dir}" ]; then
    print_warn "保留调优文件：目录不是普通非链接目录：${dir}"
    return 1
  fi
  file="${dir}/${name}"
  [ -e "${file}" ] || [ -L "${file}" ] || return 0
  if ! net_tune_owned_file "${file}"; then
    print_warn "保留未经确认归本项目所有的调优文件：${file}"
    return 1
  fi
  if ! rm -f -- "${file}"; then
    print_warn "删除项目调优文件失败，已保留：${file}"
    return 1
  fi
}

remove_net_tune() {
  local name status=0
  for name in 99-mihomo-manager-net-tune.conf 98-mihomo-manager-net-tune-extra.conf; do
    net_tune_remove_config "${name}" || status=1
  done
  return "${status}"
}

# Candidate targets only: no sysctl read or write occurs in these two helpers.
net_tune_sysctl_targets() {
  local buffer_bytes="$1" tcp_mem udp_mem ct_max default_bytes output_bytes
  local NET_TUNE_MEM_KB="${NET_TUNE_MEM_KB:-}"
  [[ "${buffer_bytes}" =~ ^[1-9][0-9]{0,7}$ ]] && ((buffer_bytes <= 67108864)) || return 1
  NET_TUNE_MEM_KB="$(manager_tune_memory_kb)" || return 1
  tcp_mem="$(manager_tcp_mem_pages)" || return 1
  udp_mem="$(manager_udp_mem_pages)" || return 1
  ct_max="$(manager_conntrack_max)" || return 1
  default_bytes="$(manager_socket_default_bytes)" || return 1
  output_bytes="$(manager_tcp_output_bytes)" || return 1
  printf '%s\t%s\n' \
    net.core.rmem_max "${buffer_bytes}" net.core.wmem_max "${buffer_bytes}" \
    net.core.rmem_default "${default_bytes}" net.core.wmem_default "${default_bytes}" net.ipv4.tcp_congestion_control bbr \
    net.ipv4.tcp_rmem "4096 ${default_bytes} ${buffer_bytes}" net.ipv4.tcp_wmem "4096 ${default_bytes} ${buffer_bytes}" \
    net.ipv4.tcp_mem "${tcp_mem}" net.ipv4.udp_mem "${udp_mem}" \
    net.ipv4.udp_rmem_min 4096 net.ipv4.tcp_limit_output_bytes "${output_bytes}" \
    net.ipv4.tcp_slow_start_after_idle 0 net.core.netdev_max_backlog 8192 net.core.somaxconn 4096 \
    net.ipv4.tcp_max_syn_backlog 8192 net.ipv4.tcp_fastopen 3 net.ipv4.tcp_mtu_probing 1 \
    net.ipv4.tcp_tw_reuse 1 net.ipv4.ip_local_port_range '10000 65535' net.core.default_qdisc fq \
    net.netfilter.nf_conntrack_max "${ct_max}"
}

net_tune_sysctl_keys() {
  local targets key value
  targets="$(net_tune_sysctl_targets 1)" || return 1
  while IFS=$'\t' read -r key value; do printf '%s\n' "${key}"; done <<<"${targets}"
}

net_tune_sysctl_exists() { [ -e "/proc/sys/${1//./\/}" ]; }
net_tune_sysctl_writable() { [ -w "/proc/sys/${1//./\/}" ]; }
net_tune_normalize_value() {
  local value="$1"
  local -a words=()
  [[ "${value}" != *$'\n'* && "${value}" != *$'\r'* ]] || return 1
  IFS=$' \t' read -r -a words <<<"${value}"
  [ "${#words[@]}" -gt 0 ] || return 1
  printf -v value '%s ' "${words[@]}"
  printf '%s' "${value% }"
}
net_tune_runtime_private_dir() {
  [ -d "$1" ] && [ ! -L "$1" ] && [ -O "$1" ] && [ "$(stat -c %a -- "$1")" = 700 ]
}

# Call directly in the transaction shell, with a new private 0700 directory.
# Only readable existing keys are saved; no kernel value is changed here.
net_tune_runtime_snapshot() {
  local dir="$1" buffer_bytes="$2" name targets key target before
  [ -z "${NET_TUNE_RUNTIME_SNAPSHOT_DIR:-}" ] || return 1
  net_tune_runtime_private_dir "${dir}" || return 1
  targets="$(net_tune_sysctl_targets "${buffer_bytes}")" || return 1
  for name in originals.tsv written.keys pending.key restored.keys; do
    [ ! -e "${dir}/${name}" ] && [ ! -L "${dir}/${name}" ] || return 1
  done
  (umask 077; set -o noclobber
    for name in originals.tsv written.keys pending.key restored.keys; do : >"${dir}/${name}" || exit 1; done
  ) || return 1
  while IFS=$'\t' read -r key target; do
    if before="$(sysctl -n "${key}" 2>/dev/null)"; then
      before="$(net_tune_normalize_value "${before}")" || return 1
      printf '%s\t%s\t%s\n' "${key}" "${target}" "${before}" >>"${dir}/originals.tsv" || return 1
    elif net_tune_sysctl_exists "${key}"; then
      print_warn "无法读取待调优运行值，保留快照材料：${key}（${dir}）"
      return 1
    fi
  done <<<"${targets}"
  NET_TUNE_RUNTIME_SNAPSHOT_DIR="${dir}"
}

# Internal: fills the caller's local associative arrays via Bash dynamic scope.
# Files remain data: no source/eval; reject unprotected files and unknown keys.
net_tune_runtime_load() {
  local dir="$1" name line key target before extra allowed
  local -a pending_lines=()
  net_tune_runtime_private_dir "${dir}" || return 1
  for name in originals.tsv written.keys pending.key restored.keys; do
    [ -f "${dir}/${name}" ] && [ ! -L "${dir}/${name}" ] && [ -O "${dir}/${name}" ] &&
      [ "$(stat -c '%a:%h' -- "${dir}/${name}")" = 600:1 ] || return 1
    if IFS= read -r -d '' extra <"${dir}/${name}"; then return 1; fi
  done
  allowed=$'\n'"$(net_tune_sysctl_keys)"$'\n' || return 1
  while IFS= read -r line || [ -n "${line}" ]; do
    IFS=$'\t' read -r key target before extra <<<"${line}"
    [ -z "${extra}" ] || return 1
    [[ "${key}" =~ ^[a-z0-9_.]+$ && "${allowed}" == *$'\n'"${key}"$'\n'* ]] || return 1
    [ "${line}" = "${key}"$'\t'"${target}"$'\t'"${before}" ] || return 1
    [ -n "${target}" ] && [ "${target}" = "$(net_tune_normalize_value "${target}")" ] || return 1
    [ -n "${before}" ] && [ "${before}" = "$(net_tune_normalize_value "${before}")" ] || return 1
    [ -z "${_nt_before[${key}]+set}" ] || return 1
    _nt_before["${key}"]="${before}"; _nt_target["${key}"]="${target}"
  done <"${dir}/originals.tsv"
  for name in written restored; do
    while IFS= read -r key || [ -n "${key}" ]; do
      [[ "${key}" =~ ^[a-z0-9_.]+$ && "${allowed}" == *$'\n'"${key}"$'\n'* ]] || return 1
      [ -n "${_nt_before[${key}]+set}" ] || return 1
      if [ "${name}" = written ]; then
        [ -z "${_nt_written[${key}]+set}" ] || return 1
        _nt_written["${key}"]=1
      else
        [ -n "${_nt_written[${key}]+set}" ] && [ -z "${_nt_restored[${key}]+set}" ] || return 1
        _nt_restored["${key}"]=1
      fi
    done <"${dir}/${name}.keys"
  done
  mapfile -t pending_lines <"${dir}/pending.key" || return 1
  [ "${#pending_lines[@]}" -le 1 ] || return 1
  _nt_pending="${pending_lines[0]:-}"
  if [ "${#pending_lines[@]}" = 1 ]; then
    [[ "${_nt_pending}" =~ ^[a-z0-9_.]+$ && "${allowed}" == *$'\n'"${_nt_pending}"$'\n'* ]] || return 1
    [ -n "${_nt_before[${_nt_pending}]+set}" ] || return 1
  fi
}

net_tune_sysctl_write() {
  local key="$1" target="$2" dir="${NET_TUNE_RUNTIME_SNAPSHOT_DIR:-}" current expected _nt_pending=""
  local -A _nt_before=() _nt_target=() _nt_written=() _nt_restored=()
  if [ -z "${dir}" ]; then sysctl -w "${key}=${target}"; return "$?"; fi
  [[ "${key}" =~ ^[a-z0-9_.]+$ ]] || return 1
  net_tune_runtime_load "${dir}" || return 1
  [ -z "${_nt_pending}" ] && [ -z "${_nt_restored[${key}]+set}" ] || return 1
  [ -n "${_nt_before[${key}]+set}" ] && [ "${_nt_target[${key}]}" = "${target}" ] || return 1
  current="$(sysctl -n "${key}" 2>/dev/null)" && current="$(net_tune_normalize_value "${current}")" || return 1
  expected="${_nt_before[${key}]}"
  [ -z "${_nt_written[${key}]+set}" ] || expected="${target}"
  [ "${current}" = "${expected}" ] || return 1
  printf '%s\n' "${key}" >"${dir}/pending.key" || return 1
  if sysctl -w "${key}=${target}"; then
    if [ -z "${_nt_written[${key}]+set}" ]; then printf '%s\n' "${key}" >>"${dir}/written.keys" || return 1; fi
    : >"${dir}/pending.key" || return 1
  else
    : >"${dir}/pending.key" || return 1
    return 1
  fi
}

# Per-key receipts permit retries after partial recovery; all materials remain.
net_tune_runtime_restore() {
  local dir="$1" key current status=0 _nt_pending=""
  local -A _nt_before=() _nt_target=() _nt_written=() _nt_restored=()
  if ! net_tune_runtime_load "${dir}"; then
    print_warn "网络运行值恢复材料无效，已保留：${dir}"
    return 1
  fi
  if [ -n "${_nt_pending}" ] && [ -z "${_nt_written[${_nt_pending}]+set}" ]; then
    print_warn "网络运行值写入结果不确定，已保留：${_nt_pending}（${dir}）"
    status=1
  fi
  for key in "${!_nt_written[@]}"; do
    [ -z "${_nt_restored[${key}]+set}" ] || continue
    if ! current="$(sysctl -n "${key}" 2>/dev/null)" || ! current="$(net_tune_normalize_value "${current}")" ||
      [ "${current}" != "${_nt_target[${key}]}" ]; then
      print_warn "网络运行值冲突，保留当前值和恢复材料：${key}（${dir}）"
      status=1; continue
    fi
    if sysctl -w "${key}=${_nt_before[${key}]}" >/dev/null 2>&1 &&
      current="$(sysctl -n "${key}" 2>/dev/null)" && current="$(net_tune_normalize_value "${current}")" &&
      [ "${current}" = "${_nt_before[${key}]}" ] && printf '%s\n' "${key}" >>"${dir}/restored.keys"; then
      :
    else
      print_warn "网络运行值恢复失败，已保留材料：${key}（${dir}）"
      status=1
    fi
  done
  return "${status}"
}

apply_sysctls() {
  local buffer_bytes="$1" k v ok=true err="" tcp_mem udp_mem output_bytes
  local NET_TUNE_MEM_KB="${NET_TUNE_MEM_KB:-}"
  [[ "${buffer_bytes}" =~ ^[1-9][0-9]{0,7}$ ]] && ((buffer_bytes <= 67108864)) || return 1
  NET_TUNE_MEM_KB="$(manager_tune_memory_kb)" || return 1
  tcp_mem="$(manager_tcp_mem_pages)" || return 1
  udp_mem="$(manager_udp_mem_pages)" || return 1
  output_bytes="$(manager_tcp_output_bytes)" || return 1
  local pairs
  pairs="$(net_tune_sysctl_targets "${buffer_bytes}")" || return 1
  while IFS=$'\t' read -r k v; do
    case "${k}" in net.core.default_qdisc | net.netfilter.nf_conntrack_max) continue ;; esac
    if ! net_tune_sysctl_write "${k}" "${v}" >/dev/null 2>&1; then
      # 键不存在（精简内核）：无害，跳过；键存在但写入被拒：记失败
      if [ -n "$(sysctl -n "${k}" 2>/dev/null)" ]; then
        ok=false
        err="${err}${k} "
      fi
    fi
  done <<<"${pairs}"

  # default_qdisc 在部分容器/精简内核中不存在，存在时才写入并校验。
  if net_tune_sysctl_exists net.core.default_qdisc; then
    if ! net_tune_sysctl_write net.core.default_qdisc fq >/dev/null 2>&1; then
      ok=false
      err="${err}default_qdisc "
    fi
  fi

  # 核心项写后回读校验（这些键所有常规内核均存在）
  [ "$(sysctl -n net.core.rmem_max 2>/dev/null)" = "${buffer_bytes}" ] || {
    ok=false
    err="${err}rmem_max "
  }
  [ "$(sysctl -n net.core.wmem_max 2>/dev/null)" = "${buffer_bytes}" ] || {
    ok=false
    err="${err}wmem_max "
  }
  if net_tune_sysctl_exists net.core.default_qdisc; then
    [ "$(sysctl -n net.core.default_qdisc 2>/dev/null)" = "fq" ] || {
      ok=false
      err="${err}default_qdisc "
    }
  fi
  [ "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)" = "bbr" ] || {
    ok=false
    err="${err}tcp_congestion_control "
  }
  [ "$(sysctl -n net.ipv4.tcp_limit_output_bytes 2>/dev/null)" = "${output_bytes}" ] || {
    ok=false
    err="${err}tcp_limit_output_bytes "
  }
  # Optional kernel memory controls are checked only when present.
  for k in net.ipv4.tcp_mem net.ipv4.udp_mem net.ipv4.udp_rmem_min; do
    net_tune_sysctl_exists "${k}" || continue
    case "${k}" in net.ipv4.tcp_mem) v="${tcp_mem}" ;; net.ipv4.udp_mem) v="${udp_mem}" ;; *) v=4096 ;; esac
    [ "$(net_tune_normalize_value "$(sysctl -n "${k}" 2>/dev/null)")" = "${v}" ] || { ok=false; err="${err}${k} "; }
  done

  local persisted=false
  if [ "${ok}" = true ] && {
    printf '# mihomo-manager net_tune: adaptive TCP/UDP memory and connection parameters\n'
    while IFS=$'\t' read -r k v; do
      case "${k}" in net.netfilter.nf_conntrack_max) continue ;; esac
      printf '%s=%s\n' "${k}" "${v}"
    done <<<"${pairs}"
  } | net_tune_write_config 99-mihomo-manager-net-tune.conf
  then
    persisted=true
  fi

  if [ "${ok}" = "true" ]; then
    print_ok "已应用网络调优：BBR + fq + TCP/UDP 单套接字上限 $((buffer_bytes / 1024 / 1024))MB（tcp_mem=${tcp_mem}、udp_mem=${udp_mem}、limit_output=$((output_bytes / 1024))KB）。"
    if [ "${persisted}" = true ]; then print_ok "已持久化网络调优。"; else print_warn "持久化目录不可写/不存在或文件归属未确认；仅对当前运行生效。"; fi
  else
    print_warn "net_tune：sysctl 写入/回读校验失败（${err}），可能容器或精简内核限制不可调。"
    return 1
  fi
  [ "${persisted}" = true ] || [ -z "${NET_TUNE_RUNTIME_SNAPSHOT_DIR:-}" ]
}

# 2.2/2.3/2.4/2.5：连接生命周期/并发/路径调优（默认值即最适，可整组由 net_tune=off 关闭）。
# 与核心缓冲项同套容错语义：键不存在（精简内核）跳过，存在但写失败才报 warn。
apply_sysctls_extra() {
  local ct_max status=0
  # 连接/路径参数已并入 apply_sysctls 的统一 99- 文件；这里只处理 conntrack。
  if net_tune_sysctl_writable net.netfilter.nf_conntrack_max; then
    ct_max="$(manager_conntrack_max)" || return 1
    if net_tune_sysctl_write net.netfilter.nf_conntrack_max "${ct_max}" >/dev/null 2>&1; then
      print_ok "已应用 conntrack 上限：${ct_max}。"
    else
      print_warn "conntrack 上限写入失败，已跳过。"
      status=1
    fi
  fi
  net_tune_remove_config 98-mihomo-manager-net-tune-extra.conf || status=1
  return "${status}"
}

apply_network_tune() {
  net_tune_requested || return 0
  [ "$(id -u 2>/dev/null || echo 1)" = 0 ] || return 0
  command_exists sysctl || return 0
  [ "${MM_TEST_MODE:-0}" != 1 ] || return 0
  local buffer_mb buffer_bytes cap_mb
  local NET_TUNE_MEM_KB="${NET_TUNE_MEM_KB:-}"
  NET_TUNE_MEM_KB="$(manager_tune_memory_kb)" || return 1
  # Select socket limits using effective memory, including cgroup hard limits.
  cap_mb="$(get_tcp_buffer_cap_mb)" || return 1
  buffer_mb="${cap_mb}"
  buffer_bytes=$((buffer_mb * 1024 * 1024))
  if apply_sysctls "${buffer_bytes}"; then :; else
    status=$?
    [ "$status" -ge 128 ] || status=1
    return "$status"
  fi
  if apply_sysctls_extra; then :; else
    status=$?
    [ "$status" -ge 128 ] || status=1
    return "$status"
  fi
  # Commit the durable choice only after both sysctl phases succeed.
  if set_setting net_tune_buffer_mb "${buffer_mb}"; then :; else
    status=$?
    [ "$status" -ge 128 ] || status=1
    return "$status"
  fi
}
