#!/usr/bin/env bash
# 运行期共享全局（LOCK_*/PUBLIC_IP_CACHE/HAS_PUBLIC_IPV4/CLOUDFLARED_LATEST_CACHE/NODE_META 等）
# 由 lib/*.sh 各模块消费，跨文件引用 shellcheck 不可见，文件级豁免 SC2034。
# shellcheck disable=SC2034
set -eEuo pipefail

umask 077

PROJECT_NAME="${PROJECT_NAME:-Mihomo Manager}"
RESOURCE_MANAGER="${RESOURCE_MANAGER:-mihomo}"
SCRIPT_VERSION="${SCRIPT_VERSION:-0.1.0}"
BASE_DIR="${BASE_DIR:-/usr/local/etc/mihomo-manager}"
LIB_DIR="${LIB_DIR:-/usr/local/lib/mihomo-manager}"
CONFIG_FILE="${CONFIG_FILE:-${BASE_DIR}/config.yaml}"
NODES_FILE="${NODES_FILE:-${BASE_DIR}/nodes.json}"
SECRETS_FILE="${SECRETS_FILE:-${BASE_DIR}/secrets.json}"
SETTING_FILE="${SETTING_FILE:-${BASE_DIR}/settings.json}"
CERT_DIR="${CERT_DIR:-${BASE_DIR}/certs}"
LOG_DIR="${LOG_DIR:-${BASE_DIR}/logs}"
RUNTIME_DIR="${RUNTIME_DIR:-${BASE_DIR}/runtime}"
LOCK_ROOT="${LOCK_ROOT:-/run/lock/mihomo-manager}"
# Keep the inode outside BASE_DIR: uninstall must retain the same lock until exit.
if [ -z "${LOCK_FILE:-}" ]; then
  _lock_key="$(printf '%s' "${BASE_DIR}" | cksum)"
  LOCK_FILE="${LOCK_ROOT}/${_lock_key%% *}.lock"
  unset _lock_key
fi
LOCK_TIMEOUT="${LOCK_TIMEOUT:-30}"
LOG_ROTATE_SIZE_MB="${LOG_ROTATE_SIZE_MB:-50}"
LOG_ROTATE_BACKUPS="${LOG_ROTATE_BACKUPS:-3}"

MIHOMO_BIN="${MIHOMO_BIN:-/usr/local/bin/mihomo}"
CLOUDFLARED_BIN="${CLOUDFLARED_BIN:-/usr/local/bin/cloudflared}"
SERVICE_NAME="${SERVICE_NAME:-mihomo-manager}"
DEFAULT_CDN_DOMAIN="${DEFAULT_CDN_DOMAIN:-saas.sin.fan}"

COLOR_GREEN="\033[1;32m"
COLOR_YELLOW="\033[1;33m"
COLOR_RED="\033[1;31m"
COLOR_BLUE="\033[1;34m"
COLOR_RESET="\033[0m"
COLOR_NUM_HL="\033[1;92m"

# Reloading modules during an upgrade must retain the same open lock and owner.
LOCK_HELD="${LOCK_HELD:-false}"
LOCK_FD="${LOCK_FD:-}"
LOCK_OWNER_PID="${LOCK_OWNER_PID:-}"
_AUTO_ROLLBACK_DIR="${_AUTO_ROLLBACK_DIR:-}"
_AUTO_ROLLBACK_OWNER="${_AUTO_ROLLBACK_OWNER:-}"
_CORE_TRANSACTION_DIR="${_CORE_TRANSACTION_DIR:-}"
_CORE_TRANSACTION_OWNER="${_CORE_TRANSACTION_OWNER:-}"
_CORE_RECOVERY_FAILED_DIR="${_CORE_RECOVERY_FAILED_DIR:-}"
LOCK_DIR_FALLBACK="${LOCK_FILE}.d"
PUBLIC_IP_CACHE="${PUBLIC_IP_CACHE:-}"
HAS_PUBLIC_IPV4=""
CLOUDFLARED_LATEST_CACHE=""
CLOUDFLARED_VERSION_CACHE=""
NODE_META=()
# 9.2：证书指纹进程级缓存（key 为"证书路径|mtime"），须在 env.sh（源文件最外层）声明，
# 否则会被 mm_load_all 的函数作用域吞掉变为局部变量。
declare -A CERT_FP_CACHE=()
_METADATA_PORTS=""
_SYSTEM_PORTS=""

# 模块统一加载：source 顺序即依赖顺序，mm.sh / watchdog.sh / 安装校验共用。
# 开发态优先读 SOURCE_ROOT（源码目录），否则读安装态 LIB_DIR。
MM_MODULES=(env io fmt resources storage settings network cert render links node-add node-spec node-auto node-cmd argo tune speedtest service sub sub-report install menu cli-add cli)

mm_module_path() {
  local m="$1"
  if [ -n "${SOURCE_ROOT:-}" ] && [ -f "${SOURCE_ROOT}/lib/${m}.sh" ]; then
    printf '%s' "${SOURCE_ROOT}/lib/${m}.sh"
  elif [ -f "${LIB_DIR}/${m}.sh" ]; then
    printf '%s' "${LIB_DIR}/${m}.sh"
  fi
}

mm_load_all() {
  local m f
  for m in "${MM_MODULES[@]}"; do
    f="$(mm_module_path "$m")" || return 1
    if [ -z "${f}" ]; then
      echo "未找到 lib/${m}.sh。" >&2
      return 1
    fi
    # shellcheck source=/dev/null
    . "${f}" || return 1
  done
}

require_bash4() {
  if [ -z "${BASH_VERSION:-}" ] || [ "${BASH_VERSINFO[0]:-0}" -lt 4 ]; then
    echo "需要 bash 4.0 及以上版本（当前：${BASH_VERSION:-未知}）。" >&2
    exit 1
  fi
}

hl_num() {
  local v="${1:-}"
  case "${v}" in
  '' | *[!0-9.]*) printf '%s' "${v}" ;;
  *) printf '%b%s%b' "${COLOR_NUM_HL}" "${v}" "${COLOR_RESET}" ;;
  esac
}

print_ok() {
  echo -e "${COLOR_GREEN}[成功]${COLOR_RESET} $*"
}

print_warn() {
  echo -e "${COLOR_YELLOW}[警告]${COLOR_RESET} $*" >&2
}

print_err() {
  echo -e "${COLOR_RED}[错误]${COLOR_RESET} $*" >&2
}

print_info() {
  echo -e "${COLOR_BLUE}[信息]${COLOR_RESET} $*"
}

fatal() {
  print_err "$*"
  exit 1
}

command_exists() {
  command -v "$1" >/dev/null 2>&1
}

require_root() {
  if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    fatal "请使用 root 用户运行。"
  fi
}

setup_common_traps() {
  trap 'handle_common_exit "$?"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'handle_common_error "${BASH_SOURCE[1]:-${BASH_SOURCE[0]}}" "${BASH_LINENO[0]:-0}" "$?"' ERR
}

rollback_pending_transaction() {
  local snapshot="${_AUTO_ROLLBACK_DIR:-}"
  [ -n "$snapshot" ] || return 0
  [ "${_AUTO_ROLLBACK_OWNER:-}" = "${BASHPID}" ] || return 0
  _AUTO_ROLLBACK_DIR=""
  _AUTO_ROLLBACK_OWNER=""
  print_warn "事务尚未提交，正在恢复指定快照：$snapshot"
  if declare -F stop_all_argo_nodes >/dev/null 2>&1; then
    if ! stop_all_argo_nodes; then
      print_err "无法停止待回退的 Argo，保留快照：$snapshot"
      return 1
    fi
  fi
  if ! MM_PRESERVE_LEGACY_OTTER=1 stop_service; then
    print_err "无法停止待回退的服务，保留快照：$snapshot"
    return 1
  fi
  if [ -f "$snapshot/.raw-state-v1" ] && [ ! -L "$snapshot/.raw-state-v1" ]; then
    if ! restore_raw_state "$snapshot"; then
      print_err "原始状态恢复失败，服务保持停止，保留隔离快照：$snapshot"
      return 1
    fi
    if [ ! -f "$snapshot/.restart-safe" ] || [ -L "$snapshot/.restart-safe" ]; then
      print_warn "操作前状态不完整或无效；已恢复原始字节，服务与 Argo 保持停止。"
      return 0
    fi
  elif ! restore_state_backup "$snapshot"; then
    print_err "状态恢复失败，保留快照以便人工恢复：$snapshot"
    return 1
  fi
  # Restore the known config bytes, not a fresh render of possibly partial state.
  if ! start_service; then
    print_err "状态已恢复，但原服务未能启动。"
    return 1
  fi
  if declare -F restart_all_argo_nodes >/dev/null 2>&1; then
    restart_all_argo_nodes || { print_err "状态已恢复，但原 Argo 隧道未能全部启动。"; return 1; }
  fi
}

handle_common_exit() {
  local exit_code="$1"
  trap - EXIT ERR
  # Recovery owns the process now; a second signal must not interrupt restoration.
  trap '' INT TERM
  if [ -n "${_UNINSTALL_TRANSACTION_DIR:-}" ] && [ "${_UNINSTALL_TRANSACTION_OWNER:-}" = "${BASHPID}" ]; then
    if ! declare -F uninstall_rollback >/dev/null 2>&1 || ! uninstall_rollback; then exit_code=1; fi
  fi
  if [ -n "${_CORE_TRANSACTION_DIR:-}" ] && [ "${_CORE_TRANSACTION_OWNER:-}" = "${BASHPID}" ]; then
    if ! declare -F install_core_rollback >/dev/null 2>&1 || ! install_core_rollback; then exit_code=1; fi
  fi
  if ! rollback_pending_transaction; then
    exit_code=1
  fi
  if declare -F release_lock >/dev/null 2>&1; then
    release_lock
  fi
  exit "$exit_code"
}

handle_common_error() {
  local source_file="$1" line_no="$2" exit_code="$3"
  print_err "命令执行失败：${source_file}:${line_no}"
  # EXIT owns rollback/release; ERR may run in inherited subshells.
  exit "$exit_code"
}
