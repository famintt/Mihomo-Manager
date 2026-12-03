#!/usr/bin/env bash
set -eEuo pipefail

umask 077

download_file() {
  local url="$1" out="$2"
  local budget="${MM_DOWNLOAD_TIMEOUT:-300}" low_time="${MM_DOWNLOAD_LOW_SPEED_TIME:-30}"
  local low_limit="${MM_DOWNLOAD_LOW_SPEED_LIMIT:-1024}" started="$SECONDS" remaining status
  # One source has one wall-clock budget, including retries and curl -> wget fallback.
  if ! [[ "$budget" =~ ^[1-9][0-9]{0,4}$ ]] || [ "$budget" -gt 86400 ] ||
     ! [[ "$low_time" =~ ^[1-9][0-9]{0,3}$ ]] || [ "$low_time" -gt 3600 ] ||
     ! [[ "$low_limit" =~ ^[1-9][0-9]{0,8}$ ]]; then
    print_err "下载时限/低速阈值必须为范围内的正整数。"
    return 1
  fi
  if ! command_exists timeout; then
    print_err "缺少 timeout（coreutils），无法保证下载总时限。"
    return 1
  fi
  if command_exists curl; then
    if timeout -k 5 "$budget" curl -fsSL --retry 3 --retry-max-time "$budget" \
      --connect-timeout 10 --max-time "$budget" --speed-time "$low_time" \
      --speed-limit "$low_limit" "$url" -o "$out"; then return 0
    else status=$?; fi
    print_warn "curl 下载失败（退出码 $status），检查剩余预算后尝试 wget。"
  fi
  remaining=$((budget - (SECONDS - started)))
  if [ "$remaining" -le 0 ]; then
    print_err "下载超过总时限 ${budget}s。"
    return 1
  fi
  if command_exists wget; then
    if timeout -k 5 "$remaining" wget -qO "$out" --tries=3 --timeout=30 "$url"; then return 0
    else status=$?; fi
    print_err "wget 下载失败或超时（退出码 $status）。"
  else
    print_err "没有可用的下载工具（需要 curl 或 wget）。"
  fi
  return 1
}

download_file_multi() {
  local out="$1"
  shift
  local url
  for url in "$@"; do
    [ -n "${url}" ] || continue
    if download_file "${url}" "${out}"; then
      return 0
    fi
  done
  return 1
}

sha256_file() {
  local target="$1"
  if command_exists sha256sum; then
    sha256sum "$target" | awk '{print $1}'
  elif command_exists shasum; then
    shasum -a 256 "$target" | awk '{print $1}'
  else
    openssl dgst -sha256 "$target" | awk '{print $2}'
  fi
}

verify_sha256() {
  local target="$1"
  local expected="$2"
  local actual
  [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || { print_err "SHA256 预期值格式无效：${target}"; return 1; }
  actual="$(sha256_file "$target")" || return 1
  if [ "$actual" != "$expected" ]; then
    print_err "SHA256 校验失败：${target}，预期 ${expected}，实际 ${actual}"
    return 1
  fi
}

url_encode() {
  jq -nr --arg s "$1" '$s|@uri'
}

url_encode_many() {
  jq -nr --args '$ARGS.positional[] | @uri' -- "$@"
}

generate_uuid() {
  if [ -r /proc/sys/kernel/random/uuid ]; then
    cat /proc/sys/kernel/random/uuid
  elif command_exists uuidgen; then
    uuidgen | tr '[:upper:]' '[:lower:]'
  else
    local hex variant
    hex="$(openssl rand -hex 16)" || return 1
    [[ "$hex" =~ ^[0-9a-fA-F]{32}$ ]] || return 1
    variant="$(printf '%x' "$(((0x${hex:16:1} & 0x3) | 0x8))")"
    printf '%s-%s-%s-%s-%s\n' \
      "${hex:0:8}" \
      "${hex:8:4}" \
      "4${hex:13:3}" \
      "${variant}${hex:17:3}" \
      "${hex:20:12}"
  fi
}

generate_hex() {
  local bytes="${1:-8}"
  openssl rand -hex "$bytes"
}

random_ws_path() {
  local hex
  hex="$(generate_hex 4)" || return 1
  [[ "$hex" =~ ^[0-9a-fA-F]{8}$ ]] || return 1
  printf '/%s' "$hex"
}

generate_tag() {
  local prefix="$1" stamp hex
  stamp="$(date +%s)" || return 1
  hex="$(generate_hex 4)" || return 1
  [[ "$hex" =~ ^[0-9a-fA-F]{8}$ ]] || return 1
  printf '%s-%s-%s' "$prefix" "$stamp" "$hex"
}
