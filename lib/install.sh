#!/usr/bin/env bash
set -eEuo pipefail

umask 077

detect_arch() {
  case "$(uname -m)" in
  x86_64 | amd64) printf 'amd64' ;;
  aarch64 | arm64) printf 'arm64' ;;
  armv7l | armv7) printf 'armv7' ;;
  armv6l | armv6) printf 'armv6' ;;
  *) return 1 ;;
  esac
}

pkg_install() {
  if command_exists apt-get; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y || apt-get update --fix-missing -y || true
    apt-get install -y "$@" || apt-get install -y --fix-missing "$@"
  elif command_exists dnf; then
    dnf install -y "$@"
  elif command_exists yum; then
    yum install -y "$@"
  elif command_exists apk; then
    apk update >/dev/null 2>&1 || true
    apk add --no-cache "$@"
  elif command_exists pacman; then
    pacman -Sy --noconfirm "$@"
  elif command_exists zypper; then
    zypper --non-interactive install "$@"
  else
    fatal "暂不支持当前包管理器，请手动安装以下依赖：$*"
  fi
}

required_commands() {
  printf '%s\n' curl tar gzip jq openssl awk sed grep find head mktemp install nohup tr hostname kill rm mv chmod cat cp stat readlink sort wc cmp sha256sum timeout
  if systemd_available; then
    printf '%s\n' systemctl getent setpriv chown
  elif openrc_available; then
    printf '%s\n' rc-service rc-update
  fi
}

deps_present() {
  local cmd
  while IFS= read -r cmd; do
    command_exists "${cmd}" || return 1
  done < <(required_commands)
  command_exists ss || command_exists netstat || return 1
  return 0
}

ensure_dependencies() {
  # 依赖齐全时跳过包管理器（避免每次菜单操作都全量刷新软件源索引）
  if ! deps_present; then
    local packages=()
    if command_exists apt-get; then
      packages=(ca-certificates curl tar gzip git jq openssl procps iproute2 util-linux findutils grep sed gawk coreutils)
    elif command_exists dnf || command_exists yum; then
      packages=(ca-certificates curl tar gzip git jq openssl procps-ng iproute util-linux findutils grep sed gawk coreutils)
    elif command_exists apk; then
      packages=(ca-certificates curl tar gzip git jq openssl procps iproute2 util-linux findutils grep sed gawk coreutils gcompat)
    elif command_exists pacman; then
      packages=(ca-certificates curl tar gzip git jq openssl procps-ng iproute2 util-linux findutils grep sed gawk coreutils)
    elif command_exists zypper; then
      packages=(ca-certificates curl tar gzip git jq openssl procps iproute2 util-linux findutils grep sed gawk coreutils)
    fi

    pkg_install "${packages[@]}" || print_warn "依赖安装未完全成功（软件源异常？），继续校验必需命令。"
    command_exists git || print_warn "未安装 git：仅影响 mm update 的 tag 探测，其余功能正常（可用 MM_UPDATE_VERSION=vX.Y.Z 指定版本）。"
  fi
  verify_runtime_prereqs
}

verify_runtime_prereqs() {
  local missing=() cmd
  while IFS= read -r cmd; do
    command_exists "${cmd}" || missing+=("${cmd}")
  done < <(required_commands)

  if ! command_exists ss && ! command_exists netstat; then
    missing+=("ss/netstat")
  fi

  if [ "${#missing[@]}" -gt 0 ]; then
    fatal "缺少必要命令：${missing[*]}"
  fi
}

ensure_binary_runs() {
  local binary="$1"
  local label="$2"
  shift 2

  if timeout 20 "$binary" "$@" >/dev/null 2>&1; then return 0; fi
  print_err "${label} 候选在当前系统无法运行。"
  return 1
}

sync_project_assets_from_source() {
  [ -n "${SOURCE_ROOT:-}" ] || return 0
  local candidate path mode paths digest
  paths="$(candidate_payload_paths "$SOURCE_ROOT" | LC_ALL=C sort)" || return 1
  [ -n "$paths" ] || return 1
  candidate="$(mktemp -d)" || return 1
  chmod 0755 "$candidate" || { rm -rf -- "$candidate"; return 1; }
  for path in lib metadata scripts; do install -d -m 0755 "$candidate/$path" || { rm -rf -- "$candidate"; return 1; }; done
  while IFS= read -r path; do
    if [ ! -f "$SOURCE_ROOT/$path" ] || [ -L "$SOURCE_ROOT/$path" ]; then rm -rf -- "$candidate"; return 1; fi
    case "$path" in mm.sh | mtp.sh | scripts/watchdog.sh) mode=0755 ;; *) mode=0644 ;; esac
    install -m "$mode" "$SOURCE_ROOT/$path" "$candidate/$path" || { rm -rf -- "$candidate"; return 1; }
  done <<<"$paths"
  if ! (while IFS= read -r path; do
    digest="$(sha256_file "$candidate/$path")" || exit 1
    [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || exit 1
    printf '%s  %s\n' "$digest" "$path"
  done <<<"$paths") >"$candidate/MANIFEST.sha256"; then rm -rf -- "$candidate"; return 1; fi
  chmod 0644 "$candidate/MANIFEST.sha256" || { rm -rf -- "$candidate"; return 1; }
  if [ -n "${_CORE_TRANSACTION_DIR:-}" ] && [ "${_CORE_TRANSACTION_OWNER:-}" = "${BASHPID}" ]; then
    # The outer core transaction owns snapshots, process state and rollback.
    if ! validate_project_candidate "$candidate" "v$SCRIPT_VERSION" ||
      ! install_publish_candidate "$candidate" "$_CORE_TRANSACTION_DIR/project"; then rm -rf -- "$candidate"; return 1; fi
  elif ! install_project_candidate "$candidate" "v$SCRIPT_VERSION"; then rm -rf -- "$candidate"; return 1; fi
  rm -rf -- "$candidate"
}

candidate_payload_paths() {
  local root="$1" modules_line module
  local -a modules=()
  [ "$(grep -Ec '^MM_MODULES=\([a-z0-9 -]+\)$' "$root/lib/env.sh")" = 1 ] || return 1
  modules_line="$(grep -m1 '^MM_MODULES=(' "$root/lib/env.sh")"
  modules_line="${modules_line#MM_MODULES=(}"
  modules_line="${modules_line%)}"
  read -r -a modules <<<"$modules_line"
  [ "${#modules[@]}" -gt 0 ] && [ "${modules[0]}" = env ] || return 1
  [ "$(printf '%s\n' "${modules[@]}" | LC_ALL=C sort -u | wc -l | tr -d ' ')" = "${#modules[@]}" ] || return 1
  printf '%s\n' VERSION README.md mm.sh mtp.sh metadata/upstream.env scripts/watchdog.sh
  for module in "${modules[@]}"; do
    [[ "$module" =~ ^[a-z][a-z0-9-]*$ ]] || return 1
    printf 'lib/%s.sh\n' "$module"
  done
}

validate_project_candidate() {
  local root="$1" tag="$2" version path expected actual mode digest special links
  [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { print_err "发布 tag 格式无效。"; return 1; }
  [ -d "$root" ] && [ ! -L "$root" ] || return 1
  for path in VERSION README.md mm.sh mtp.sh lib/env.sh metadata/upstream.env scripts/watchdog.sh MANIFEST.sha256; do
    if [ ! -f "$root/$path" ] || [ -L "$root/$path" ]; then print_err "候选缺少普通文件：$path"; return 1; fi
  done
  grep -Fxq 'REPO_OWNER="famintt"' "$root/mm.sh" || { print_err "候选仓库 owner 不是 famintt。"; return 1; }
  version="${tag#v}"
  if [ "$(cat "$root/VERSION")" != "$tag" ] || [ "$(wc -c <"$root/VERSION" | tr -d ' ')" != "$((${#tag}+1))" ]; then print_err "VERSION 与发布 tag 不一致。"; return 1; fi
  for path in mm.sh mtp.sh; do
    if [ "$(grep -c '^SCRIPT_VERSION=' "$root/$path")" != 1 ] || ! grep -Fxq "SCRIPT_VERSION=\"$version\"" "$root/$path"; then print_err "$path 版本声明与 tag 不一致。"; return 1; fi
  done
  expected="$(candidate_payload_paths "$root" | LC_ALL=C sort)" || return 1
  [ -n "$expected" ] || return 1
  actual="$(find "$root" -mindepth 1 -type f ! -path "$root/MANIFEST.sha256" -print | sed "s|^${root}/||" | LC_ALL=C sort)" || return 1
  [ "$actual" = "$expected" ] || { print_err "候选文件清单不完整或包含多余文件。"; return 1; }
  actual="$(find "$root" -mindepth 1 -type d -print | sed "s|^${root}/||" | LC_ALL=C sort)" || return 1
  [ "$actual" = $'lib\nmetadata\nscripts' ] || return 1
  special="$(find "$root" ! -type f ! -type d -print -quit)" || return 1
  [ -z "$special" ] || return 1
  links="$(find "$root" -type f -links +1 -print -quit)" || return 1
  [ -z "$links" ] || return 1
  [ "$(stat -c '%a' "$root")" = 755 ] || return 1
  while IFS= read -r path; do
    case "$path" in mm.sh | mtp.sh | scripts/watchdog.sh) mode=755 ;; *) mode=644 ;; esac
    [ "$(stat -c '%a' "$root/$path")" = "$mode" ] || { print_err "候选文件权限异常：$path"; return 1; }
    case "$path" in *.sh) bash -n "$root/$path" || return 1 ;; esac
    if [ "$path" = metadata/upstream.env ]; then bash -n "$root/$path" || return 1; fi
  done <<<"$expected"
  for path in lib metadata scripts; do [ "$(stat -c '%a' "$root/$path")" = 755 ] || return 1; done
  [ "$(stat -c '%a' "$root/MANIFEST.sha256")" = 644 ] || return 1
  actual="$(while IFS= read -r path; do
    digest="$(sha256_file "$root/$path")" || exit 1
    [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || exit 1
    printf '%s  %s\n' "$digest" "$path"
  done <<<"$expected")" || return 1
  if [ "$(cat "$root/MANIFEST.sha256")" != "$actual" ] || [ "$(wc -c <"$root/MANIFEST.sha256" | tr -d ' ')" != "$((${#actual}+1))" ]; then print_err "候选 MANIFEST.sha256 摘要或格式不匹配。"; return 1; fi
}
install_snapshot_paths() {
  local txn="$1" path i=0
  mkdir -p "$txn/files" || return 1
  : >"$txn/paths"
  for path in "$LIB_DIR" "$INSTALL_BIN" "${MTP_BIN:-/usr/local/bin/mtp}" "$WATCHDOG_TARGET" "$UPSTREAM_ENV" "$SYSTEMD_SERVICE_FILE" "$SYSTEMD_WATCHDOG_SERVICE_FILE" "$SYSTEMD_WATCHDOG_TIMER_FILE" "$OPENRC_SERVICE_FILE"; do
    [ -n "$path" ] && [ ! -L "$path" ] || return 1
    printf '%s\n' "$path" >>"$txn/paths" || return 1
    if [ -e "$path" ]; then cp -a -- "$path" "$txn/files/$i" || return 1; touch "$txn/present.$i" || return 1; fi
    i=$((i+1))
  done
  if command_exists crontab && crontab -l >"$txn/crontab" 2>/dev/null; then touch "$txn/had-crontab"; fi
}

install_shared_asset() {
  # These names are shared by SBM/XM/MM, whose manager locks are independent.
  # A snapshot is recovery evidence, never proof that the current inode is ours.
  case "$1" in "$CLOUDFLARED_BIN"|"${MTP_BIN:-/usr/local/bin/mtp}") return 0 ;; *) return 1 ;; esac
}

install_restore_paths() {
  local txn="$1" path i=0 failed=0
  while IFS= read -r path; do
    if install_shared_asset "$path"; then i=$((i+1)); continue; fi
    rm -rf -- "$path" || failed=1
    if [ -f "$txn/present.$i" ]; then
      mkdir -p "$(dirname "$path")" && cp -a -- "$txn/files/$i" "$path" || failed=1
    fi
    i=$((i+1))
  done <"$txn/paths"
  if systemd_available; then systemctl daemon-reload >/dev/null 2>&1 || failed=1; fi
  if command_exists crontab; then
    if [ -f "$txn/had-crontab" ]; then crontab "$txn/crontab" || failed=1; else crontab -r >/dev/null 2>&1 || true; fi
  fi
  [ "$failed" = 0 ]
}

install_atomic_file() {
  local source="$1" target="$2" mode="$3" tmp parent
  [ -f "$source" ] && [ ! -L "$source" ] || return 1
  [ ! -L "$target" ] && { [ ! -e "$target" ] || [ -f "$target" ]; } || return 1
  parent="$(dirname "$target")"
  [ ! -L "$parent" ] || return 1
  mkdir -p "$parent" || return 1
  tmp="$(mktemp "${target}.mm-new.XXXXXX")" || return 1
  if [ -n "${_CORE_TRANSACTION_DIR:-}" ] && [ "${_CORE_TRANSACTION_OWNER:-}" = "${BASHPID}" ]; then
    printf '%s\n' "$tmp" >>"$_CORE_TRANSACTION_DIR/temporary-paths" || { rm -f -- "$tmp"; return 1; }
  fi
  if ! install -m "$mode" "$source" "$tmp" || ! mv -fT -- "$tmp" "$target"; then rm -f -- "$tmp"; return 1; fi
}

install_publish_candidate() {
  local root="$1" txn="$2" stage="${LIB_DIR}.mm-stage.${2##*/}" old="${LIB_DIR}.mm-old.${2##*/}" file
  [ ! -e "$stage" ] && [ ! -e "$old" ] || return 1
  install -d -m 0755 "$stage" || return 1
  printf '%s\n' "$stage" "$old" >"$txn/staging-paths" || return 1
  for file in "$root"/lib/*.sh; do install -m 0644 "$file" "$stage/${file##*/}" || return 1; done
  install -m 0644 "$root/metadata/upstream.env" "$stage/upstream.env" || return 1
  install -m 0644 "$root/MANIFEST.sha256" "$stage/MANIFEST.sha256" || return 1
  install -m 0644 "$root/VERSION" "$stage/VERSION" || return 1
  if [ -d "$LIB_DIR" ]; then mv -- "$LIB_DIR" "$old" || return 1; fi
  mv -- "$stage" "$LIB_DIR" || return 1
  install_atomic_file "$root/metadata/upstream.env" "$UPSTREAM_ENV" 0644 || return 1
  install_atomic_file "$root/scripts/watchdog.sh" "$WATCHDOG_TARGET" 0755 || return 1
  install_atomic_file "$root/mtp.sh" "${MTP_BIN:-/usr/local/bin/mtp}" 0755 || return 1
  install_atomic_file "$root/mm.sh" "$INSTALL_BIN" 0755 || return 1
}

install_stop_watchdog() {
  local tmp
  if systemd_available; then
    if systemctl is-active --quiet "$WATCHDOG_TIMER_NAME"; then systemctl stop "$WATCHDOG_TIMER_NAME" || return 1; fi
    if systemctl is-active --quiet "$WATCHDOG_SERVICE_NAME"; then systemctl stop "$WATCHDOG_SERVICE_NAME" || return 1; fi
  fi
  if command_exists crontab; then
    tmp="$(mktemp)" || return 1
    (crontab -l 2>/dev/null | grep -Fv "$WATCHDOG_TARGET" | grep -Fv 'no crontab for' || true) >"$tmp"
    crontab "$tmp" || { rm -f -- "$tmp"; return 1; }
    rm -f -- "$tmp"
  fi
}

install_load_modules() {
  local root="$1" file module modules_line
  local -a modules=()
  modules_line="$(grep -m1 '^MM_MODULES=(' "$root/env.sh")" || return 1
  modules_line="${modules_line#MM_MODULES=(}"
  modules_line="${modules_line%)}"
  read -r -a modules <<<"$modules_line"
  for module in "${modules[@]}"; do
    file="$root/$module.sh"
    [ -f "$file" ] || return 1
    # shellcheck source=/dev/null
    . "$file" || return 1
  done
  # shellcheck source=/dev/null
  . "$UPSTREAM_ENV"
}

install_project_candidate() {
  [ "$#" = 2 ] || { print_err "install_project_candidate 需要候选目录和 tag。"; return 2; }
  local candidate="$1" tag="$2" root txn state_snapshot="" stack=0 acquired=false failure=0 recovery_failed=0
  local service_active=false service_enabled=false
  local old_source="${SOURCE_ROOT:-}" old_version="${SCRIPT_VERSION:-}"
  [ -z "${_AUTO_ROLLBACK_DIR:-}" ] || { print_err "存在未提交状态事务，拒绝安装升级。"; return 1; }
  root="$(cd -P -- "$candidate" 2>/dev/null && pwd)" || return 1
  validate_project_candidate "$root" "$tag" || return 1
  if [ "${LOCK_HELD:-false}" != true ] || [ "${LOCK_OWNER_PID:-}" != "${BASHPID}" ]; then acquire_lock || return 1; acquired=true; fi
  txn="$(mktemp -d "${LOCK_ROOT}/.install.XXXXXX")" || { [ "$acquired" != true ] || release_lock; return 1; }
  if ! install_snapshot_paths "$txn"; then rm -rf -- "$txn"; [ "$acquired" != true ] || release_lock; return 1; fi
  if [ -e "$CONFIG_FILE" ] || [ -e "$SYSTEMD_SERVICE_FILE" ] || [ -e "$OPENRC_SERVICE_FILE" ]; then
    stack=1
    state_snapshot="$(backup_state)" || { print_err "无法创建升级状态快照，升级已取消。"; rm -rf -- "$txn"; [ "$acquired" != true ] || release_lock; return 1; }
    [ -d "$state_snapshot" ] || { rm -rf -- "$txn"; [ "$acquired" != true ] || release_lock; return 1; }
  fi
  if [ "$stack" = 1 ]; then
    if systemd_available; then
      if systemctl is-active --quiet "$SERVICE_NAME"; then service_active=true; fi
      if systemctl is-enabled --quiet "$SERVICE_NAME"; then service_enabled=true; fi
    elif openrc_available; then if rc-service "$SERVICE_NAME" status >/dev/null 2>&1; then service_active=true; fi
    elif declare -F service_state >/dev/null 2>&1 && [ "$(service_state)" = 运行中 ]; then service_active=true
    fi
    install_stop_watchdog || failure=1
    if [ "$failure" = 0 ]; then MM_PRESERVE_LEGACY_OTTER=1 stop_service || failure=1; fi
    if [ "$failure" = 0 ] && declare -F stop_all_argo_nodes >/dev/null 2>&1; then stop_all_argo_nodes || failure=1; fi
    # Candidate sub_migrate verifies/stops legacy subscription processes with its new identity rules.
  fi
  if [ "$failure" = 0 ]; then install_publish_candidate "$root" "$txn" || failure=1; fi
  if [ "$failure" = 0 ] && [ "$stack" = 1 ]; then
    SOURCE_ROOT=""
    SCRIPT_VERSION="${tag#v}"
    install_load_modules "$LIB_DIR" || failure=1
    if [ "$failure" = 0 ]; then
      if ! declare -F sub_migrate >/dev/null 2>&1 || ! sub_migrate; then print_err "订阅迁移失败，停止发布。"; failure=1; fi
    fi
    if [ "$failure" = 0 ]; then
      # shellcheck disable=SC2034
      MM_DEFER_WATCHDOG_ENABLE=1
      if systemd_available; then create_systemd_units || failure=1
      elif openrc_available; then create_openrc_units || failure=1
      fi
      if [ "$failure" = 0 ]; then start_service || failure=1; fi
      unset MM_DEFER_WATCHDOG_ENABLE
    fi
    if [ "$failure" = 0 ] && declare -F restart_all_argo_nodes >/dev/null 2>&1; then restart_all_argo_nodes || failure=1; fi
    if [ "$failure" = 0 ] && declare -F ensure_sub >/dev/null 2>&1; then ensure_sub || failure=1; fi
    if [ "$failure" = 0 ]; then sanitize_permissions || failure=1; fi
    if [ "$failure" = 0 ]; then
      if declare -F ensure_watchdog_enabled >/dev/null 2>&1; then ensure_watchdog_enabled || failure=1
      elif systemd_available; then systemctl enable --now "$WATCHDOG_TIMER_NAME" >/dev/null 2>&1 || failure=1
      else create_cron_watchdog || failure=1
      fi
    fi
  fi
  if [ "$failure" != 0 ]; then
    print_err "候选版本安装/启动失败，正在恢复完整旧版本。"
    if [ "$stack" = 1 ]; then
      install_stop_watchdog || recovery_failed=1
      MM_PRESERVE_LEGACY_OTTER=1 stop_service || recovery_failed=1
      if declare -F stop_all_argo_nodes >/dev/null 2>&1; then stop_all_argo_nodes || recovery_failed=1; fi
      if declare -F sub_stop >/dev/null 2>&1; then sub_stop || recovery_failed=1; fi
    fi
    if ! install_restore_paths "$txn"; then print_err "旧版本文件/服务单元恢复不完整。"; recovery_failed=1; fi
    SOURCE_ROOT="$old_source"
    SCRIPT_VERSION="$old_version"
    if [ -f "$LIB_DIR/env.sh" ]; then install_load_modules "$LIB_DIR" || recovery_failed=1; fi
    if [ -n "$state_snapshot" ]; then restore_state_backup "$state_snapshot" || recovery_failed=1; fi
    if [ "$stack" = 1 ] && [ "$recovery_failed" = 0 ]; then
      # A rollback never restarts the old public subscription ingress or watchdog.
      # shellcheck disable=SC2034
      MM_DEFER_WATCHDOG_ENABLE=1
      if [ "$service_active" = true ]; then start_service || recovery_failed=1; fi
      unset MM_DEFER_WATCHDOG_ENABLE
      if systemd_available; then
        if [ "$service_enabled" = true ]; then systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || recovery_failed=1; else systemctl disable "$SERVICE_NAME" >/dev/null 2>&1 || recovery_failed=1; fi
        systemctl disable --now "$WATCHDOG_TIMER_NAME" >/dev/null 2>&1 || recovery_failed=1
      fi
    fi
    if [ "$recovery_failed" = 0 ]; then
      install_cleanup_staging "$txn" || recovery_failed=1
    fi
    if [ "$recovery_failed" = 0 ]; then rm -rf -- "$txn"; else print_err "回滚未完整完成，保留恢复资料：$txn"; fi
    [ "$acquired" != true ] || release_lock
    return 1
  fi
  install_cleanup_staging "$txn" || { print_warn "版本已发布，保留暂存资料：$txn"; [ "$acquired" != true ] || release_lock; return 1; }
  rm -rf -- "$txn"
  [ "$acquired" != true ] || release_lock
  print_ok "候选版本 $tag 已完成原子发布。"
}

install_cleanup_staging() {
  local txn="$1" path
  [ ! -f "$txn/staging-paths" ] || while IFS= read -r path; do
    case "$path" in "${LIB_DIR}.mm-stage."* | "${LIB_DIR}.mm-old."*) rm -rf -- "$path" || return 1 ;; *) return 1 ;; esac
  done <"$txn/staging-paths"
}
validate_release_archive() {
  local bundle="$1" tag="$2" root="mihomo-manager-$2" entries_text listing_text entry line kind mode
  local -a entries=() listings=()
  local -A seen=()
  [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  tar -tzf "$bundle" >/dev/null 2>&1 || return 1
  entries_text="$(tar -tzf "$bundle")" || return 1
  listing_text="$(tar -tvzf "$bundle")" || return 1
  mapfile -t entries <<<"$entries_text"
  mapfile -t listings <<<"$listing_text"
  [ "${#entries[@]}" -gt 0 ] && [ "${#entries[@]}" = "${#listings[@]}" ] || return 1
  for i in "${!entries[@]}"; do
    entry="${entries[$i]}"; line="${listings[$i]}"
    [[ "$entry" == "$root/"* ]] || { print_err "归档包含根目录外路径。"; return 1; }
    [[ "$entry" != *"/../"* && "$entry" != *"//"* && "$entry" != /* && "$entry" != *$'\r'* ]] || return 1
    [ -z "${seen[$entry]+x}" ] || { print_err "归档包含重复路径：$entry"; return 1; }
    seen[$entry]=1
    kind="${line:0:1}"; mode="${line:0:10}"
    case "$entry" in
      "$root/" | "$root/lib/" | "$root/metadata/" | "$root/scripts/") [ "$kind" = d ] && [ "$mode" = drwxr-xr-x ] || return 1 ;;
      "$root/VERSION" | "$root/README.md" | "$root/MANIFEST.sha256" | "$root/metadata/upstream.env" | "$root/lib/"[a-z0-9-]*.sh) [ "$kind" = - ] && [ "$mode" = -rw-r--r-- ] || return 1 ;;
      "$root/mm.sh" | "$root/mtp.sh" | "$root/scripts/watchdog.sh") [ "$kind" = - ] && [ "$mode" = -rwxr-xr-x ] || return 1 ;;
      *) print_err "归档含未授权路径：$entry"; return 1 ;;
    esac
  done
  [ -n "${seen[$root/]+x}" ] && [ -n "${seen[$root/lib/]+x}" ] && [ -n "${seen[$root/metadata/]+x}" ] && [ -n "${seen[$root/scripts/]+x}" ]
}
install_release_bundle() {
  local tag="$1" bundle_name bundle_url checksums_url tmpdir bundle_file checksums_file expected actual root_dir result
  [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fatal "发布 tag 格式无效。"
  bundle_name="mihomo-manager-${tag}.tar.gz"
  tmpdir="$(mktemp -d)" || return 1
  bundle_file="${tmpdir}/${bundle_name}"; checksums_file="${tmpdir}/checksums.txt"
  bundle_url="https://github.com/${REPO_OWNER}/${REPO_NAME}/releases/download/${tag}/${bundle_name}"
  checksums_url="https://github.com/${REPO_OWNER}/${REPO_NAME}/releases/download/${tag}/checksums.txt"
  if ! download_file "${checksums_url}" "${checksums_file}"; then rm -rf -- "$tmpdir"; fatal "下载 checksums.txt 失败。"; fi
  if ! download_file "${bundle_url}" "${bundle_file}"; then rm -rf -- "$tmpdir"; fatal "下载 ${bundle_name} 失败。"; fi
  if [ "$(wc -l <"$checksums_file" | tr -d ' ')" != 1 ]; then rm -rf -- "$tmpdir"; fatal "checksums.txt 必须只有 bundle 一行。"; fi
  expected="$(sed -nE "s/^([0-9a-f]{64})  ${bundle_name}$/\\1/p" "$checksums_file")" || { rm -rf -- "$tmpdir"; return 1; }
  if [[ ! "$expected" =~ ^[0-9a-f]{64}$ ]]; then rm -rf -- "$tmpdir"; fatal "checksums.txt 格式或 bundle 名称不匹配。"; fi
  actual="$(sha256_file "$bundle_file")" || { rm -rf -- "$tmpdir"; return 1; }
  if [ "$actual" != "$expected" ]; then rm -rf -- "$tmpdir"; fatal "发布包 SHA256 校验失败。"; fi
  if ! gzip -t "$bundle_file"; then rm -rf -- "$tmpdir"; fatal "发布包 gzip 校验失败。"; fi
  if ! validate_release_archive "$bundle_file" "$tag"; then rm -rf -- "$tmpdir"; fatal "发布包归档头校验失败。"; fi
  if ! tar -xzf "$bundle_file" --same-permissions -C "$tmpdir"; then rm -rf -- "$tmpdir"; fatal "发布包解压失败。"; fi
  root_dir="${tmpdir}/mihomo-manager-${tag}"
  if [ ! -d "$root_dir" ] || [ -L "$root_dir" ]; then rm -rf -- "$tmpdir"; fatal "发布包根目录异常。"; fi
  if ! validate_project_candidate "$root_dir" "$tag"; then rm -rf -- "$tmpdir"; fatal "发布包候选校验失败。"; fi
  result=0
  if install_project_candidate "$root_dir" "$tag"; then result=0; else result=$?; fi
  rm -rf -- "$tmpdir"
  return "$result"
}
# Candidates are verified before any live binary is replaced. These helpers
# return errors; the owning transaction (including fatal/signal EXIT) rolls back.
prepare_mihomo_candidate() {
  local dir="$1" arch asset expected version output actual safe
  local -a urls=()
  arch="$(detect_arch)" || { print_err "不支持当前 CPU 架构。"; return 1; }
  asset="${MIHOMO_ASSET[$arch]:-}"; expected="${MIHOMO_SHA256[$arch]:-}"
  version="${MIHOMO_VERSION#v}"
  [[ "$MIHOMO_VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] &&
    [ "${MIHOMO_VERSION_PLAIN:-$version}" = "$version" ] &&
    [[ "$asset" =~ ^[A-Za-z0-9._-]+$ && "$expected" =~ ^[0-9a-f]{64}$ ]] || {
    print_err 'Mihomo 固定版本、资产或 SHA256 元数据无效。'; return 1;
  }
  mkdir -p "$dir" || return 1
  urls+=("https://github.com/MetaCubeX/mihomo/releases/download/${MIHOMO_VERSION}/$asset")
  [ -z "${MIHOMO_MIRROR_BASE:-}" ] || urls+=("$MIHOMO_MIRROR_BASE/$asset")
  download_file_multi "$dir/mihomo.gz" "${urls[@]}" &&
    verify_sha256 "$dir/mihomo.gz" "$expected" && gzip -t "$dir/mihomo.gz" &&
    gzip -dc "$dir/mihomo.gz" >"$dir/mihomo" && [ -s "$dir/mihomo" ] &&
    chmod 0755 "$dir/mihomo" || { print_err 'Mihomo 候选下载、摘要或解压验证失败。'; return 1; }
  ensure_binary_runs "$dir/mihomo" Mihomo -v || return 1
  output="$(timeout 20 "$dir/mihomo" -v 2>/dev/null)" || return 1
  actual="$(sed -nE 's/^Mihomo Meta v?([0-9]+\.[0-9]+\.[0-9]+)([[:space:]].*)?$/\1/p' <<<"$output")" || return 1
  [ "$actual" = "$version" ] || { print_err "Mihomo 候选运行版本不等于固定版本 $version。"; return 1; }
  if [ -e "$CONFIG_FILE" ] || [ -L "$CONFIG_FILE" ]; then
    [ -f "$CONFIG_FILE" ] && [ ! -L "$CONFIG_FILE" ] || return 1
    safe="$(mihomo_safe_paths)" || return 1
    mkdir -p "$dir/check-data" || return 1
    SAFE_PATHS="$safe" timeout 30 "$dir/mihomo" -d "$dir/check-data" -t -f "$CONFIG_FILE" >/dev/null 2>&1 || {
      print_err 'Mihomo 候选无法通过已有配置 -t，保留原二进制。'; return 1;
    }
  fi
}

prepare_cloudflared_candidate() {
  local dir="$1" arch asset expected version output actual mode digest resolved
  local -a urls=()
  arch="$(detect_arch)" || { print_err '不支持当前 CPU 架构。'; return 1; }
  asset="${CLOUDFLARED_ASSET[$arch]:-}"
  [ -n "$asset" ] || { print_err '未配置当前架构的 cloudflared 资产。'; return 1; }
  resolved="$(cloudflared_resolve_target "$arch" "$asset")" || return 1
  [[ "$resolved" != *$'\n'* && "$resolved" =~ ^[^|]+\|[^|]*\|[^|]+$ ]] || {
    print_err 'cloudflared 解析结果字段数量无效。'; return 1;
  }
  IFS='|' read -r version expected mode <<<"$resolved"
  [ -n "$mode" ] || { print_err "cloudflared 通道解析缺少模式字段（内部错误）。"; return 1; }
  [[ "$version" =~ ^[0-9]{4}\.[0-9]+\.[0-9]+$ && "$asset" =~ ^[A-Za-z0-9._-]+$ ]] || {
    print_err 'cloudflared 版本或资产名无效。'; return 1;
  }
  case "$mode" in
    tofu)
      [ "${CLOUDFLARED_ALLOW_TOFU:-0}" = 1 ] || { print_err 'cloudflared 新版本尚无可信摘要，且 CLOUDFLARED_ALLOW_TOFU=0。'; return 1; }
      ;;
    pin|latest|sha256)
      [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || {
        print_err 'cloudflared 缺少可信 SHA256 摘要，拒绝安装。'; return 1;
      }
      ;;
    *)
      print_err "cloudflared 未知校验模式：${mode}。"; return 1
      ;;
  esac
  mkdir -p "$dir" || return 1
  urls+=("https://github.com/cloudflare/cloudflared/releases/download/$version/$asset")
  [ -z "${CLOUDFLARED_MIRROR_BASE:-}" ] || urls+=("$CLOUDFLARED_MIRROR_BASE/$asset")
  download_file_multi "$dir/cloudflared" "${urls[@]}" || {
    print_err 'cloudflared 候选下载失败。'; return 1;
  }
  if [ "$mode" = tofu ]; then
    digest="$(sha256_file "$dir/cloudflared" 2>/dev/null || true)"
    [[ "$digest" =~ ^[a-fA-F0-9]{64}$ ]] || { print_err '无法计算 cloudflared 摘要。'; return 1; }
  else
    verify_sha256 "$dir/cloudflared" "$expected" || {
      print_err 'cloudflared 候选摘要验证失败。'; return 1;
    }
  fi
  chmod 0755 "$dir/cloudflared" || return 1
  ensure_binary_runs "$dir/cloudflared" cloudflared version || return 1
  output="$(timeout 20 "$dir/cloudflared" version 2>/dev/null)" || return 1
  actual="$(sed -nE 's/^cloudflared version ([0-9]{4}\.[0-9]+\.[0-9]+)([[:space:]].*)?$/\1/p' <<<"$output")" || return 1
  [ "$actual" = "$version" ] || { print_err "cloudflared 候选运行版本 $actual 与目标版本 $version 不一致。"; return 1; }
  if [ "$mode" = tofu ]; then
    cloudflared_record_digest "$version" "$arch" "${digest,,}" || {
      print_err '无法写入 cloudflared 摘要缓存。'; return 1;
    }
    print_warn "已记录 cloudflared ${version}（${arch}）的 SHA256：${digest,,}"
  fi
}

# Dependency preparation commits before node state changes. Existing tunnels keep
# their old executable inode when the verified candidate is atomically published.
ensure_cloudflared_ready() {
  local dir result=0
  ensure_dependencies || return 1
  dir="$(mktemp -d)" || return 1
  if ! prepare_cloudflared_candidate "$dir" ||
    ! install_atomic_file "$dir/cloudflared" "$CLOUDFLARED_BIN" 0755; then result=1; fi
  rm -rf -- "$dir" || result=1
  return "$result"
}


install_mihomo_core() {
  local dir result=0
  dir="$(mktemp -d)" || return 1
  prepare_mihomo_candidate "$dir" && install_atomic_file "$dir/mihomo" "$MIHOMO_BIN" 0755 || result=1
  rm -rf -- "$dir" || result=1
  return "$result"
}

# 输出以 | 分隔的三段：<version>|<digest|空>|<pin|latest|tofu>。
# 必须用非空白分隔符：TAB 属于 IFS 空白，连续两个 TAB 会像空格一样被折叠，空摘要仍会被吞掉。
# 网络失败、无缓存摘要时都给出确定的回退路径，绝不裸装未校验二进制。
cloudflared_resolve_target() {
  local arch="$1" asset="$2" version expected latest cached channel allow
  channel="${CLOUDFLARED_CHANNEL:-pin}"
  allow="${CLOUDFLARED_ALLOW_TOFU:-0}"
  case "$channel" in pin|latest) ;; *) print_err 'cloudflared 通道必须为 pin 或 latest。'; return 1 ;; esac
  case "$allow" in 0|1) ;; *) print_err 'CLOUDFLARED_ALLOW_TOFU 必须为 0 或 1。'; return 1 ;; esac
  version="${CLOUDFLARED_VERSION:-${CLOUDFLARED_FALLBACK_VERSION:-}}"
  expected="${CLOUDFLARED_SHA256_OVERRIDE:-${CLOUDFLARED_SHA256[$arch]:-}}"
  [[ "$version" =~ ^[0-9]{4}\.[0-9]+\.[0-9]+$ && "$expected" =~ ^[0-9a-f]{64}$ &&
     "$asset" =~ ^[A-Za-z0-9._-]+$ ]] || { print_err 'cloudflared 固定版本元数据无效。'; return 1; }
  if [ "$channel" = pin ]; then printf '%s|%s|pin\n' "$version" "$expected"; return 0; fi
  latest="$(cloudflared_latest_tag 2>/dev/null || true)"
  if [[ ! "$latest" =~ ^[0-9]{4}\.[0-9]+\.[0-9]+$ ]] || [ "$latest" = "$version" ]; then
    printf '%s|%s|pin\n' "$version" "$expected"; return 0
  fi
  # 缓存代表本机先前接受过的字节，不能称为发布者签名/独立可信来源。
  cached="$(cloudflared_cached_digest "$latest" "$arch" 2>/dev/null || true)"
  if [ -n "$cached" ]; then
    [[ "$cached" =~ ^[0-9a-f]{64}$ ]] || { print_err 'cloudflared 缓存摘要无效。'; return 1; }
    printf '%s|%s|latest\n' "$latest" "$cached"; return 0
  fi
  if [ "$allow" = 1 ]; then
    print_warn '显式启用 TOFU：首次执行前没有独立可信摘要。'
    printf '%s||tofu\n' "$latest"; return 0
  fi
  print_warn "cloudflared ${latest} 无已接受摘要；回退固定版本 ${version}。"
  printf '%s|%s|pin\n' "$version" "$expected"
}


install_core_value() {
  awk -F '\t' -v key="$2" '$1 == key {print $2; found++} END {if (found != 1) exit 1}' "$1/runtime.tsv"
}

install_core_unit_enabled() {
  local state
  state="$(systemctl is-enabled "$1" 2>/dev/null)" || true
  case "$state" in enabled | enabled-runtime | disabled | static | indirect | not-found | generated | transient) printf '%s' "$state" ;;
    *) if systemctl is-enabled --quiet "$1"; then printf enabled; else printf disabled; fi ;;
  esac
}

otter_legacy_tag_valid() { [[ $1 =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]]; }

otter_legacy_unit_name() {
  otter_legacy_tag_valid "$1" || return 1
  printf 'otter-%s.service\n' "${1#otter-}"
}

otter_legacy_unit_owned() {
  local file="$1" tag="$2" unit dir i j
  local -a expected=() actual=()
  otter_legacy_tag_valid "$tag" || return 1
  unit="$(otter_legacy_unit_name "$tag")" || return 1
  [ "${file##*/}" = "$unit" ] && [ -f "$file" ] && [ ! -L "$file" ] || return 1
  [ ! -e "$file.d" ] && [ ! -L "$file.d" ] || return 1
  dir="$BASE_DIR/otter/$tag"
  expected=(
    '[Unit]'
    "Description=Otter Proxy Server ($tag)"
    'After=network-online.target'
    'Wants=network-online.target'
    ''
    '[Service]'
    'Type=simple'
    'NoNewPrivileges=yes'
    'PrivateTmp=yes'
    'ProtectSystem=strict'
    'ProtectHome=yes'
    'ProtectKernelTunables=yes'
    'ProtectKernelModules=yes'
    'ProtectControlGroups=yes'
    'RestrictSUIDSGID=yes'
    'RestrictNamespaces=yes'
    'LockPersonality=yes'
    'RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX'
    "ReadWritePaths=$dir"
    "WorkingDirectory=$dir"
    "ExecStart=$BASE_DIR/otter/bin/otter-server run --config $dir/server.toml"
    'Restart=on-failure'
    'RestartSec=3'
    'LimitNOFILE=65536'
    ''
    '[Install]'
    'WantedBy=multi-user.target'
  )
  mapfile -t actual <"$file" || return 1
  [ "${#actual[@]}" = "${#expected[@]}" ] || [ "${#actual[@]}" = "$(( ${#expected[@]} + 1 ))" ] || return 1
  j=0
  for i in "${!expected[@]}"; do
    if [ "$i" = 20 ] && [ "${#actual[@]}" = "$(( ${#expected[@]} + 1 ))" ]; then
      [ "${actual[$j]}" = "Environment=LD_PRELOAD=$BASE_DIR/otter/bin/librescompat.so" ] || return 1
      j=$((j + 1))
    fi
    [ "${actual[$j]}" = "${expected[$i]}" ] || return 1
    j=$((j + 1))
  done
  [ "$j" = "${#actual[@]}" ]
}

otter_legacy_config_owned() {
  local tag="$1" dir="$BASE_DIR/otter/$1" config="$BASE_DIR/otter/$1/server.toml"
  otter_legacy_tag_valid "$tag" && [ -d "$dir" ] && [ ! -L "$dir" ] && [ -f "$config" ] && [ ! -L "$config" ] || return 1
  [ "$(grep -Fxc -- "cert_file = \"$dir/server.crt\"" "$config" 2>/dev/null)" = 1 ] &&
    [ "$(grep -Fxc -- "key_file = \"$dir/server.key\"" "$config" 2>/dev/null)" = 1 ]
}

otter_legacy_proc_matches() {
  local pid="$1" tag="$2" bin="$BASE_DIR/otter/bin/otter-server" dir="$BASE_DIR/otter/$2"
  [ ! -L "$bin" ] || return 1
  managed_proc_exe "$pid" "$bin" && managed_proc_argv "$pid" || return 1
  [ "${#proc_argv[@]}" = 4 ] && [ "${proc_argv[0]}" = "$bin" ] && [ "${proc_argv[1]}" = run ] &&
    [ "${proc_argv[2]}" = --config ] && [ "${proc_argv[3]}" = "$dir/server.toml" ]
}

otter_legacy_proc_candidate_state() {
  local pid="$1" stage="${2:-unknown}" bin="$BASE_DIR/otter/bin/otter-server" proc_root proc_dir actual canonical stat rest state flags arg
  local -a fields=() proc_argv=()
  [[ "$pid" =~ ^[1-9][0-9]{0,9}$ ]] || return 1
  proc_root="$(managed_proc_root)" || return 2
  proc_dir="$proc_root/$pid"
  [ -d "$proc_dir" ] || return 1
  if actual="$(readlink "$proc_dir/exe" 2>/dev/null)"; then
    actual="${actual% (deleted)}"
    canonical="$(readlink -f -- "$bin" 2>/dev/null)" || canonical="$bin"
    [ "$actual" = "$canonical" ] || [ "$actual" = "$bin" ] || return 1
    return 0
  fi
  [ -d "$proc_dir" ] || return 1
  if IFS= read -r stat 2>/dev/null <"$proc_dir/stat"; then
    rest="${stat##*) }"
    read -r -a fields <<<"$rest"
    state="${fields[0]:-}"; flags="${fields[6]:-}"
    case "$state" in Z | X | x) return 1 ;; esac
    # PF_KTHREAD (Linux stat field 9) proves this is not a user process.
    if [[ "$flags" =~ ^[0-9]{1,10}$ ]] && (( (10#$flags & 2097152) != 0 )); then return 1; fi
  fi
  [ -d "$proc_dir" ] || return 1
  if [ "$stage" = executable ] && managed_proc_argv "$pid" && [ -n "${proc_argv[0]:-}" ]; then
    # Before identifying an Otter candidate, readable unrelated argv can rule it out.
    # Never use this shortcut after the old executable/config has been observed.
    for arg in "${proc_argv[@]}"; do
      case "$arg" in "$bin" | */otter-server | "$BASE_DIR"/otter/*/server.toml) return 2 ;; esac
    done
    return 1
  fi
  return 2
}

otter_legacy_proc_identity_failure() {
  local pid="$1" tag="${2:-unknown}" stage="$3" state
  if otter_legacy_proc_candidate_state "$pid" "$stage"; then state=0; else state=$?; fi
  [ "$state" = 1 ] && return 0
  print_err "旧 Otter 进程身份在 ${stage} 阶段无法确认稳定，拒绝回收：${tag}/${pid}"
  return 1
}

otter_legacy_collect_processes() {
  local proc_root bin entry pid tag config birth current
  local -a proc_argv=()
  local -A seen_tags=()
  bin="$BASE_DIR/otter/bin/otter-server"
  [ ! -L "$bin" ] || return 0
  proc_root="$(managed_proc_root)" || return 1
  [ -d "$proc_root" ] || return 0
  for entry in "$proc_root"/[0-9]*; do
    [ -d "$entry" ] || continue
    pid="${entry##*/}"
    [[ "$pid" =~ ^[1-9][0-9]{0,9}$ ]] || continue
    if ! managed_proc_exe "$pid" "$bin"; then
      if otter_legacy_proc_identity_failure "$pid" unknown executable; then continue; else return 1; fi
    fi
    if ! managed_proc_argv "$pid"; then
      if otter_legacy_proc_identity_failure "$pid" unknown argv; then continue; else return 1; fi
    fi
    if [ "${#proc_argv[@]}" != 4 ]; then continue; fi
    if [ "${proc_argv[0]}" != "$bin" ] || [ "${proc_argv[1]}" != run ] || [ "${proc_argv[2]}" != --config ]; then continue; fi
    config="${proc_argv[3]}"
    case "$config" in "$BASE_DIR"/otter/*/server.toml) ;; *) continue ;; esac
    tag="${config%/server.toml}"; tag="${tag##*/}"
    if ! otter_legacy_tag_valid "$tag"; then continue; fi
    if [ "$config" != "$BASE_DIR/otter/$tag/server.toml" ]; then continue; fi
    if ! birth="$(managed_proc_birth "$pid" 2>/dev/null)"; then
      if otter_legacy_proc_identity_failure "$pid" "$tag" birth-time-read; then continue; else return 1; fi
    fi
    if ! otter_legacy_proc_matches "$pid" "$tag"; then
      if otter_legacy_proc_identity_failure "$pid" "$tag" identity-recheck; then continue; else return 1; fi
    fi
    if ! current="$(managed_proc_birth "$pid" 2>/dev/null)"; then
      if otter_legacy_proc_identity_failure "$pid" "$tag" second-birth-read; then continue; else return 1; fi
    fi
    if [ "$birth" != "$current" ]; then
      if otter_legacy_proc_identity_failure "$pid" "$tag" birth-time-change; then continue; else return 1; fi
    fi
    if [ -n "${seen_tags[$tag]:-}" ]; then print_err "同一配置发现多个完全匹配的 Otter 进程，拒绝自动回收：$tag"; return 1; fi
    seen_tags["$tag"]="$pid"
    printf '%s\t%s\t%s\n' "$tag" "$pid" "$birth"
  done
}

otter_legacy_tag_preflight() {
  local tag="$1" unit_dir="${OTTER_SYSTEMD_UNIT_DIR:-/etc/systemd/system}" unit_file pidfile pid identity
  otter_legacy_tag_valid "$tag" || return 1
  unit_file="$unit_dir/$(otter_legacy_unit_name "$tag")" || return 1
  if [ -e "$unit_file" ] || [ -L "$unit_file" ]; then
    otter_legacy_unit_owned "$unit_file" "$tag" && systemd_available || { print_err "拒绝处理无法确认归属的 Otter 单元：$unit_file"; return 1; }
  fi
  pidfile="$BASE_DIR/otter/$tag/pid"
  if [ -e "$pidfile" ] || [ -L "$pidfile" ]; then
    [ -f "$pidfile" ] && [ ! -L "$pidfile" ] || return 1
    identity="$(managed_pid_read "$pidfile" otter_legacy_proc_matches "$tag" 2>/dev/null)" && return 0
    read -r pid _ <"$pidfile" || return 0
    if [[ "$pid" =~ ^[1-9][0-9]{0,9}$ ]] && managed_proc_birth "$pid" >/dev/null 2>&1; then
      print_err "Otter PID 文件指向无法验证归属的活动进程：$pidfile"; return 1
    fi
  fi
}

retire_legacy_otter_records() {
  local tags tag protocol retired=""
  validate_storage_tables || return 1
  tags="$(iter_node_tags)" || return 1
  while IFS= read -r tag; do
    [ -n "$tag" ] || continue
    protocol="$(node_value "$tag" protocol)" || return 1
    [ "$protocol" = otter ] || continue
    otter_legacy_tag_preflight "$tag" && delete_node_records "$tag" || return 1
    retired+="$tag"$'\n'
  done <<<"$tags"
  if [ -n "$retired" ]; then
    invalidate_port_caches || return 1
    print_warn "检测到旧 Otter 节点：已在可回滚事务中从节点表退役，提交后清理侧车。"
    printf '%s' "$retired"
  fi
}

otter_legacy_collect_tags() {
  local unit_dir="${OTTER_SYSTEMD_UNIT_DIR:-/etc/systemd/system}" file tag root dir proc_records proc_tag proc_pid proc_birth archive_root archive
  local -A found=()
  for file in "$unit_dir"/otter-*.service; do
    [ -f "$file" ] && [ ! -L "$file" ] || continue
    tag="$(sed -nE 's/^Description=Otter Proxy Server \(([A-Za-z0-9_][A-Za-z0-9_.-]{0,127})\)$/\1/p' "$file" | head -n 1)"
    [ -n "$tag" ] && otter_legacy_unit_owned "$file" "$tag" && found["$tag"]=1
  done
  root="$BASE_DIR/otter"
  if [ -d "$root" ] && [ ! -L "$root" ]; then
    for dir in "$root"/*; do
      [ -d "$dir" ] && [ ! -L "$dir" ] || continue
      tag="${dir##*/}"; [ "$tag" = bin ] && continue
      otter_legacy_tag_valid "$tag" || continue
      if [ -e "$dir/pid" ] || [ -L "$dir/pid" ] || otter_legacy_config_owned "$tag"; then found["$tag"]=1; fi
    done
  fi
  proc_records="$(otter_legacy_collect_processes)" || return 1
  while IFS=$'\t' read -r proc_tag proc_pid proc_birth; do
    [ -z "$proc_tag" ] || found["$proc_tag"]=1
  done <<<"$proc_records"
  archive_root="$BASE_DIR/backups/otter-retired"
  if [ -d "$archive_root" ] && [ ! -L "$archive_root" ]; then
    for archive in "$archive_root"/*; do
      [ -d "$archive" ] && [ ! -L "$archive" ] || continue
      tag="${archive##*/}"
      otter_legacy_tag_valid "$tag" && [ ! -e "$archive/COMPLETE" ] && found["$tag"]=1
    done
  fi
  for tag in "${!found[@]}"; do printf '%s\n' "$tag"; done
}

otter_stop_legacy_services() {
  [ "${MM_PRESERVE_LEGACY_OTTER:-0}" = 1 ] && return 0
  local tags tag unit_dir="${OTTER_SYSTEMD_UNIT_DIR:-/etc/systemd/system}" unit unit_file pidfile identity pid birth state active enabled
  local processes proc_tag proc_pid proc_birth current
  tags="$(otter_legacy_collect_tags)" || return 1
  processes="$(otter_legacy_collect_processes)" || return 1
  while IFS= read -r tag; do
    [ -n "$tag" ] || continue
    otter_legacy_tag_preflight "$tag" || return 1
    unit="$(otter_legacy_unit_name "$tag")" || return 1; unit_file="$unit_dir/$unit"
    if [ -e "$unit_file" ] || [ -L "$unit_file" ]; then
      active=false; enabled=false
      systemctl is-active --quiet "$unit" && active=true
      systemctl is-enabled --quiet "$unit" && enabled=true
      if [ "$active" = true ] || [ "$enabled" = true ]; then systemctl disable --now "$unit" >/dev/null 2>&1 || return 1; fi
      state="$(systemctl show --property=ActiveState --value "$unit")" || return 1
      [ "$state" = inactive ] || { print_err "旧 Otter 单元未确认停止，保留其文件：$unit"; return 1; }
    fi
    pidfile="$BASE_DIR/otter/$tag/pid"
    if [ -e "$pidfile" ] || [ -L "$pidfile" ]; then
      if identity="$(managed_pid_read "$pidfile" otter_legacy_proc_matches "$tag" 2>/dev/null)"; then
        read -r pid birth <<<"$identity"
        current="$(managed_proc_birth "$pid" 2>/dev/null)" || return 1
        [ "$current" = "$birth" ] && otter_legacy_proc_matches "$pid" "$tag" || return 1
        managed_pid_stop "$pid" "$birth" || return 1
      fi
    fi
    while IFS=$'\t' read -r proc_tag proc_pid proc_birth; do
      [ "$proc_tag" = "$tag" ] || continue
      if ! current="$(managed_proc_birth "$proc_pid" 2>/dev/null)"; then
        if otter_legacy_proc_identity_failure "$proc_pid" "$tag" pre-signal-birth; then continue; else return 1; fi
      fi
      [ "$current" = "$proc_birth" ] && otter_legacy_proc_matches "$proc_pid" "$tag" || return 1
      managed_pid_stop "$proc_pid" "$proc_birth" || return 1
      otter_legacy_proc_identity_failure "$proc_pid" "$tag" after-stop || return 1
    done <<<"$processes"
  done <<<"$tags"
}

otter_legacy_archive_root() {
  local root="$BASE_DIR/backups/otter-retired"
  [ ! -L "$BASE_DIR" ] && [ ! -L "$BASE_DIR/backups" ] && [ ! -L "$root" ] || return 1
  mkdir -p "$BASE_DIR/backups" "$root" && chmod 0700 "$root" || return 1
  [ -d "$root" ] && [ ! -L "$root" ] && [ -O "$root" ] && [ "$(stat -c %a -- "$root")" = 700 ] || return 1
  printf '%s' "$root"
}

otter_legacy_archive_source() {
  local tag="$1" name="$2" unit_dir="${OTTER_SYSTEMD_UNIT_DIR:-/etc/systemd/system}" unit
  case "$name" in
    unit.service) unit="$(otter_legacy_unit_name "$tag")" || return 1; printf '%s/%s\n' "$unit_dir" "$unit" ;;
    server.toml|server.crt|server.key|pid) printf '%s/otter/%s/%s\n' "$BASE_DIR" "$tag" "$name" ;;
    otter-server|librescompat.so) printf '%s/otter/bin/%s\n' "$BASE_DIR" "$name" ;;
    *) return 1 ;;
  esac
}

otter_legacy_archive_candidates() {
  local tag="$1" unit_dir="${OTTER_SYSTEMD_UNIT_DIR:-/etc/systemd/system}" unit unit_file dir path name
  unit="$(otter_legacy_unit_name "$tag")" || return 1
  unit_file="$unit_dir/$unit"
  if [ -e "$unit_file" ] || [ -L "$unit_file" ]; then
    otter_legacy_unit_owned "$unit_file" "$tag" || return 1
    printf 'unit.service\n'
  fi
  dir="$BASE_DIR/otter/$tag"
  if [ -d "$dir" ] && [ ! -L "$dir" ] && otter_legacy_config_owned "$tag"; then
    for name in server.toml server.crt server.key pid; do
      path="$dir/$name"
      if [ -e "$path" ] || [ -L "$path" ]; then
        [ -f "$path" ] && [ ! -L "$path" ] || return 1
        printf '%s\n' "$name"
      fi
    done
  fi
  for name in otter-server librescompat.so; do
    path="$BASE_DIR/otter/bin/$name"
    if [ -e "$path" ] || [ -L "$path" ]; then
      [ -f "$path" ] && [ ! -L "$path" ] || continue
      printf '%s\n' "$name"
    fi
  done
}

otter_legacy_archive_copy_file() {
  local source="$1" name="$2" stage="$3" target
  target="$stage/$name"
  [ -f "$source" ] && [ ! -L "$source" ] || return 1
  cp -- "$source" "$target" && chmod 0600 "$target" || return 1
  [ -f "$target" ] && [ ! -L "$target" ] && [ -O "$target" ] && [ "$(stat -c '%a:%h' -- "$target")" = 600:1 ]
}

otter_legacy_archive_verify() {
  local target="$1" hash name path expected actual complete_count=0
  local -a names=()
  [ -d "$target" ] && [ ! -L "$target" ] && [ -O "$target" ] && [ "$(stat -c %a -- "$target")" = 700 ] || return 1
  [ -f "$target/SHA256SUMS" ] && [ ! -L "$target/SHA256SUMS" ] && [ -O "$target/SHA256SUMS" ] && [ "$(stat -c '%a:%h' -- "$target/SHA256SUMS")" = 600:1 ] || return 1
  while read -r hash name; do
    [[ "$hash" =~ ^[0-9a-f]{64}$ ]] || return 1
    case "$name" in unit.service|server.toml|server.crt|server.key|pid|otter-server|librescompat.so) ;; *) return 1 ;; esac
    path="$target/$name"
    [ -f "$path" ] && [ ! -L "$path" ] && [ -O "$path" ] && [ "$(stat -c '%a:%h' -- "$path")" = 600:1 ] || return 1
    names+=("$name")
  done <"$target/SHA256SUMS"
  [ "${#names[@]}" -gt 0 ] || return 1
  (cd "$target" && sha256sum -c SHA256SUMS >/dev/null 2>&1) || return 1
  if [ -e "$target/COMPLETE" ] || [ -L "$target/COMPLETE" ]; then
    [ -f "$target/COMPLETE" ] && [ ! -L "$target/COMPLETE" ] && [ -O "$target/COMPLETE" ] && [ "$(stat -c '%a:%h' -- "$target/COMPLETE")" = 600:1 ] || return 1
    complete_count=1
  fi
  expected=$(( ${#names[@]} + 1 + complete_count ))
  actual="$(find "$target" -type f -print | wc -l)"
  [ "$actual" -eq "$expected" ] || return 1
  [ -z "$(find "$target" -mindepth 1 -type d -print -quit)" ]
}

otter_legacy_archive_hash_matches() {
  local source="$1" archived="$2" source_hash archive_hash
  [ -f "$source" ] && [ ! -L "$source" ] && [ -f "$archived" ] && [ ! -L "$archived" ] || return 1
  source_hash="$(sha256sum -- "$source")" && archive_hash="$(sha256sum -- "$archived")" || return 1
  source_hash="${source_hash%% *}"; archive_hash="${archive_hash%% *}"
  [ "$source_hash" = "$archive_hash" ]
}

otter_legacy_archive_prepare() {
  local tag="$1" root target stage candidates name source
  local -a names=()
  root="$(otter_legacy_archive_root)" || return 1
  target="$root/$tag"
  candidates="$(otter_legacy_archive_candidates "$tag")" || return 1
  if [ -e "$target" ] || [ -L "$target" ]; then
    otter_legacy_archive_verify "$target" || { print_err "旧 Otter 归档冲突或校验失败，保留源文件：$target"; return 1; }
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      source="$(otter_legacy_archive_source "$tag" "$name")" || return 1
      otter_legacy_archive_hash_matches "$source" "$target/$name" || { print_err "旧 Otter 源文件与归档不一致，保留源文件：$source"; return 1; }
    done <<<"$candidates"
    printf '%s' "$target"
    return 0
  fi
  while IFS= read -r name; do [ -z "$name" ] || names+=("$name"); done <<<"$candidates"
  [ "${#names[@]}" -gt 0 ] || { printf ''; return 0; }
  stage="$(mktemp -d "$root/.$tag.XXXXXX")" || return 1
  chmod 0700 "$stage" || { rm -rf -- "$stage"; return 1; }
  for name in "${names[@]}"; do
    source="$(otter_legacy_archive_source "$tag" "$name")" || { rm -rf -- "$stage"; return 1; }
    otter_legacy_archive_copy_file "$source" "$name" "$stage" || { rm -rf -- "$stage"; return 1; }
  done
  (cd "$stage" && for name in "${names[@]}"; do sha256sum -- "$name" || exit 1; done) >"$stage/SHA256SUMS" || { rm -rf -- "$stage"; return 1; }
  chmod 0600 "$stage/SHA256SUMS" || { rm -rf -- "$stage"; return 1; }
  otter_legacy_archive_verify "$stage" || { rm -rf -- "$stage"; return 1; }
  mv -- "$stage" "$target" || { rm -rf -- "$stage"; return 1; }
  otter_legacy_archive_verify "$target" || return 1
  printf '%s' "$target"
}

otter_legacy_archive_cleanup() {
  local tag="$1" target="$2" hash name source unit unit_file changed=0 temp complete candidates
  [ -n "$target" ] || return 0
  otter_legacy_archive_verify "$target" || return 1
  candidates="$(otter_legacy_archive_candidates "$tag")" || return 1
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    [ -f "$target/$name" ] && otter_legacy_archive_hash_matches "$(otter_legacy_archive_source "$tag" "$name")" "$target/$name" || { print_err "旧 Otter 归档缺少当前源文件，保留：$name"; return 1; }
  done <<<"$candidates"
  while read -r hash name; do
    source="$(otter_legacy_archive_source "$tag" "$name")" || return 1
    if [ -e "$source" ] || [ -L "$source" ]; then
      otter_legacy_archive_hash_matches "$source" "$target/$name" || { print_err "旧 Otter 源文件与归档不一致，保留：$source"; return 1; }
    fi
  done <"$target/SHA256SUMS"
  unit="$(otter_legacy_unit_name "$tag")" || return 1
  unit_file="${OTTER_SYSTEMD_UNIT_DIR:-/etc/systemd/system}/$unit"
  while read -r hash name; do
    source="$(otter_legacy_archive_source "$tag" "$name")" || return 1
    if [ -e "$source" ] || [ -L "$source" ]; then
      [ -f "$source" ] && [ ! -L "$source" ] || return 1
      rm -f -- "$source" || return 1
      [ "$source" = "$unit_file" ] && changed=1
    fi
  done <"$target/SHA256SUMS"
  rmdir -- "$BASE_DIR/otter/$tag" 2>/dev/null || true
  rmdir -- "$BASE_DIR/otter/bin" 2>/dev/null || true
  rmdir -- "$BASE_DIR/otter" 2>/dev/null || true
  complete="$target/COMPLETE"
  if [ ! -e "$complete" ]; then
    temp="$(mktemp "$target/.COMPLETE.XXXXXX")" || return 1
    chmod 0600 "$temp" && mv -- "$temp" "$complete" || { rm -f -- "$temp"; return 1; }
  fi
  [ "$changed" = 1 ] && OTTER_LEGACY_UNIT_CHANGED=1
  return 0
}

otter_retire_legacy_artifacts() {
  local tag tags tag_file="${1:-}" archive failed=0
  local -A found=() archives=()
  OTTER_LEGACY_UNIT_CHANGED=0
  if [ -n "$tag_file" ]; then
    [ -f "$tag_file" ] && [ ! -L "$tag_file" ] || return 1
    while IFS= read -r tag; do [ -z "$tag" ] || { otter_legacy_tag_valid "$tag" || return 1; found["$tag"]=1; }; done <"$tag_file"
  fi
  tags="$(otter_legacy_collect_tags)" || return 1
  while IFS= read -r tag; do [ -z "$tag" ] || found["$tag"]=1; done <<<"$tags"
  for tag in "${!found[@]}"; do otter_legacy_tag_preflight "$tag" || return 1; done
  otter_stop_legacy_services || return 1
  for tag in "${!found[@]}"; do
    archive="$(otter_legacy_archive_prepare "$tag")" || { failed=1; continue; }
    archives["$tag"]="$archive"
  done
  [ "$failed" = 0 ] || return 1
  for tag in "${!found[@]}"; do
    otter_legacy_archive_cleanup "$tag" "${archives[$tag]:-}" || failed=1
  done
  if [ "$OTTER_LEGACY_UNIT_CHANGED" = 1 ]; then systemctl daemon-reload >/dev/null 2>&1 || failed=1; fi
  return "$failed"
}

install_core_snapshot_runtime() {
  local txn="$1" existing=false active=false backend=direct unit key tags identity port enabled
  [ ! -e "$MIHOMO_BIN" ] && [ ! -e "$CONFIG_FILE" ] && [ ! -e "$SYSTEMD_SERVICE_FILE" ] &&
    [ ! -e "$OPENRC_SERVICE_FILE" ] || existing=true
  if systemd_available; then backend=systemd
  elif openrc_available; then backend=openrc; fi
  printf 'existing\t%s\nbackend\t%s\n' "$existing" "$backend" >"$txn/runtime.tsv" || return 1
  if [ "$backend" = systemd ]; then
    for key in service watchdog-service watchdog-timer; do
      case "$key" in service) unit="$SERVICE_NAME" ;; watchdog-service) unit="$WATCHDOG_SERVICE_NAME" ;; watchdog-timer) unit="$WATCHDOG_TIMER_NAME" ;; esac
      active=false
      if systemctl is-active --quiet "$unit"; then active=true; fi
      enabled="$(install_core_unit_enabled "$unit")" || return 1
      printf '%s-active\t%s\n%s-enabled\t%s\n' "$key" "$active" "$key" "$enabled" >>"$txn/runtime.tsv" || return 1
    done
  else
    if [ "$backend" = openrc ]; then
      if rc-service "$SERVICE_NAME" status >/dev/null 2>&1; then active=true; fi
    elif [ "$(service_state)" = 运行中 ]; then active=true; fi
    printf 'service-active\t%s\n' "$active" >>"$txn/runtime.tsv" || return 1
    if [ "$backend" = openrc ]; then
      for key in service cron; do
        if [ "$key" = service ]; then unit="$SERVICE_NAME"; else unit="$(openrc_cron_service_name || printf 'crond')"; fi
        enabled=false; active=false
        if rc-update show default 2>/dev/null | awk -v unit="$unit" '$1 == unit {found=1} END {exit !found}'; then enabled=true; fi
        if rc-service "$unit" status >/dev/null 2>&1; then active=true; fi
        printf '%s-openrc-enabled\t%s\n%s-openrc-active\t%s\n' "$key" "$enabled" "$key" "$active" >>"$txn/runtime.tsv" || return 1
      done
    fi
  fi
  : >"$txn/argo-active.tsv" || return 1

  if [ -f "$NODES_FILE" ]; then
    tags="$(iter_node_tags)" || return 1
    while IFS= read -r tag; do
      [ -n "$tag" ] || continue
      [ "$(node_value "$tag" protocol)" = vless-argo ] || continue
      if argo_node_running "$tag"; then
        identity="$(managed_pid_read "$RUNTIME_DIR/$tag.pid" argo_proc_matches "$LOG_DIR/$tag.cloudflared.log" "" "")" || return 1
        printf '%s\t%s\n' "$tag" "$identity" >>"$txn/argo-active.tsv" || return 1
      fi
    done <<<"$tags"
  fi
  : >"$txn/sub-http.identity"; : >"$txn/sub-tunnel.identity"
  if declare -F sub_http_pid_file >/dev/null 2>&1; then
    port="$(sub_local_port)" || return 1
    if identity="$(managed_pid_read "$(sub_http_pid_file)" sub_http_matches "$port" 2>/dev/null)"; then printf '%s\n' "$identity" >"$txn/sub-http.identity" || return 1; fi
    if identity="$(managed_pid_read "$(sub_tunnel_pid_file)" sub_tunnel_matches 2>/dev/null)"; then printf '%s\n' "$identity" >"$txn/sub-tunnel.identity" || return 1; fi
  fi
}

install_core_snapshot_assets() {
  local txn="$1" path i=0
  local -a paths=("$MIHOMO_BIN" "$CLOUDFLARED_BIN" "${SYSCTL_D_DIR:-/etc/sysctl.d}/99-mihomo-manager-net-tune.conf" "${SYSCTL_D_DIR:-/etc/sysctl.d}/98-mihomo-manager-net-tune-extra.conf")
  mkdir -p "$txn/assets" || return 1
  : >"$txn/asset-paths" || return 1
  for path in "${paths[@]}"; do
    [ ! -L "$path" ] && { [ ! -e "$path" ] || [ -f "$path" ]; } || { print_err "拒绝覆盖非普通文件或链接：$path"; return 1; }
    # A tune filename is never ownership proof. Fail before publishing anything.
    if { [ "$i" = 2 ] || [ "$i" = 3 ]; } && [ -e "$path" ]; then net_tune_owned_file "$path" || { print_err "调优文件不是项目资产：$path"; return 1; }; fi
    printf '%s\n' "$path" >>"$txn/asset-paths" || return 1
    if [ -e "$path" ]; then cp -a -- "$path" "$txn/assets/$i" && touch "$txn/assets/present.$i" || return 1; fi
    i=$((i+1))
  done
}

# Raw-state images stay private; record live ownership/modes separately so that
# an unprivileged old service can read the restored configuration/certificates.
install_core_snapshot_metadata() {
  local txn="$1" key root path relative kind owner group mode
  : >"$txn/state-metadata.tsv" || return 1
  for key in base runtime logs nodes secrets config settings certs; do
    case "$key" in base) root="$BASE_DIR" ;; runtime) root="$RUNTIME_DIR" ;; logs) root="$LOG_DIR" ;; nodes) root="$NODES_FILE" ;; secrets) root="$SECRETS_FILE" ;; config) root="$CONFIG_FILE" ;; settings) root="$SETTING_FILE" ;; certs) root="$CERT_DIR" ;; esac
    [ ! -L "$root" ] || return 1
    [ -e "$root" ] || continue
    while IFS= read -r -d '' path; do
      [ ! -L "$path" ] || return 1
      if [ -d "$path" ]; then kind=d; elif [ -f "$path" ]; then kind=f; else return 1; fi
      relative=.; [ "$path" = "$root" ] || relative="${path#"$root"/}"
      case "$relative" in *$'\t'* | *$'\n'*) return 1 ;; esac
      owner="$(stat -c '%u' "$path")" && group="$(stat -c '%g' "$path")" && mode="$(stat -c '%a' "$path")" || return 1
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$key" "$relative" "$owner" "$group" "$mode" "$kind" >>"$txn/state-metadata.tsv" || return 1
    done < <(if [ "$key" = certs ]; then find "$root" -print0; else printf '%s\0' "$root"; fi)
  done
}

install_core_restore_metadata() {
  local txn="$1" key relative owner group mode kind extra path
  while IFS=$'\t' read -r key relative owner group mode kind extra; do
    [[ "$owner" =~ ^[0-9]+$ && "$group" =~ ^[0-9]+$ && "$mode" =~ ^[0-7]{3,4}$ ]] && [ -z "$extra" ] || return 1
    case "$key" in base) path="$BASE_DIR" ;; runtime) path="$RUNTIME_DIR" ;; logs) path="$LOG_DIR" ;; nodes) path="$NODES_FILE" ;; secrets) path="$SECRETS_FILE" ;; config) path="$CONFIG_FILE" ;; settings) path="$SETTING_FILE" ;; certs) path="$CERT_DIR" ;; *) return 1 ;; esac
    if [ "$relative" != . ]; then
      [ "$key" = certs ] || return 1
      case "$relative" in '' | /* | */../* | ../* | */.. | */./* | ./* | */.) return 1 ;; esac
      path="$path/$relative"
    fi
    [ ! -L "$path" ] && { { [ "$kind" = d ] && [ -d "$path" ]; } || { [ "$kind" = f ] && [ -f "$path" ]; }; } || return 1
    if [ "$(stat -c '%u:%g' "$path")" != "$owner:$group" ]; then chown "$owner:$group" -- "$path" || return 1; fi
    chmod "$mode" -- "$path" || return 1
  done <"$txn/state-metadata.tsv"
}

install_core_snapshot() {
  local txn="$1" state buffer_mb
  mkdir -p "$txn/project" || return 1
  install_snapshot_paths "$txn/project" && install_core_snapshot_assets "$txn" && install_core_snapshot_runtime "$txn" &&
    install_core_snapshot_metadata "$txn" || return 1
  state="$(quarantine_state)" || return 1
  mv -- "$state" "$txn/state" || return 1
  if net_tune_requested && command_exists sysctl; then
    buffer_mb="$(get_tcp_buffer_cap_mb)" || return 1
    [[ "$buffer_mb" =~ ^[0-9]+$ ]] || return 1
    mkdir -m 0700 "$txn/sysctl" && net_tune_runtime_snapshot "$txn/sysctl" "$((buffer_mb * 1024 * 1024))" || return 1
  fi
  (cd "$txn" && find . -type f ! -path './sysctl/*' ! -name CORE-MANIFEST.sha256 -exec sha256sum {} + >CORE-MANIFEST.sha256) || return 1
  install_core_verify_snapshot "$txn" && touch "$txn/.ready"
}

install_core_verify_snapshot() {
  local txn="$1" links
  [ -d "$txn" ] && [ ! -L "$txn" ] && [ "$(stat -c '%u' "$txn")" = "$EUID" ] &&
    [ "$(stat -c '%a' "$txn")" = 700 ] && [ -f "$txn/CORE-MANIFEST.sha256" ] && [ ! -L "$txn/CORE-MANIFEST.sha256" ] || return 1
  links="$(find "$txn/project" "$txn/assets" "$txn/state" -type l -print -quit)" || return 1
  [ -z "$links" ] && (cd "$txn" && sha256sum -c CORE-MANIFEST.sha256 >/dev/null) || return 1
}

install_core_restore_assets() {
  local txn="$1" path i=0 tmp failed=0
  while IFS= read -r path; do
    # Validated shared dependencies commit independently of the core. Do not
    # erase a sibling's later publish or overwrite it with an old snapshot.
    if install_shared_asset "$path"; then i=$((i+1)); continue; fi
    if [ -L "$path" ] || { [ -e "$path" ] && [ ! -f "$path" ]; }; then failed=1; i=$((i+1)); continue; fi
    if [ -f "$txn/assets/present.$i" ]; then
      mkdir -p "$(dirname "$path")" || { failed=1; i=$((i+1)); continue; }
      tmp="$(mktemp "${path}.mm-restore.XXXXXX")" || { failed=1; i=$((i+1)); continue; }
      if ! cp -a -- "$txn/assets/$i" "$tmp" || ! mv -fT -- "$tmp" "$path"; then rm -f -- "$tmp"; failed=1; fi
    else rm -f -- "$path" || failed=1; fi
    i=$((i+1))
  done <"$txn/asset-paths"
  return "$failed"
}

install_core_restore_tune_assets() {
  local txn="$1" path i=0 tmp failed=0 expected_main="${SYSCTL_D_DIR:-/etc/sysctl.d}/99-mihomo-manager-net-tune.conf" expected_extra="${SYSCTL_D_DIR:-/etc/sysctl.d}/98-mihomo-manager-net-tune-extra.conf"
  [ -f "$txn/asset-paths" ] && [ ! -L "$txn/asset-paths" ] || return 1
  while IFS= read -r path; do
    if [ "$i" -ge 2 ]; then
      if { [ "$i" = 2 ] && [ "$path" != "$expected_main" ]; } || { [ "$i" = 3 ] && [ "$path" != "$expected_extra" ]; } || [ "$i" -gt 3 ]; then
        failed=1
      elif [ -L "$path" ] || { [ -e "$path" ] && [ ! -f "$path" ]; }; then
        failed=1
      elif [ -f "$txn/assets/present.$i" ]; then
        tmp="$(mktemp "${path}.mm-tune-restore.XXXXXX")" || { failed=1; i=$((i+1)); continue; }
        if ! cp -a -- "$txn/assets/$i" "$tmp" || ! mv -fT -- "$tmp" "$path"; then rm -f -- "$tmp"; failed=1; fi
      else
        rm -f -- "$path" || failed=1
      fi
    fi
    i=$((i+1))
  done <"$txn/asset-paths"
  [ "$i" = 4 ] || failed=1
  return "$failed"
}

# Existing Argo/subscription processes keep their old executable inode while the
# file is atomically replaced. Restarting quick tunnels would change their URL.
install_core_verify_dependents() {
  local txn="$1" tag expected identity port
  while IFS="$(printf '\t')" read -r tag expected; do
    [ -n "$tag" ] || continue
    identity="$(managed_pid_read "$RUNTIME_DIR/$tag.pid" argo_proc_matches "$LOG_DIR/$tag.cloudflared.log" "" "")" || return 1
    [ "$identity" = "$expected" ] || return 1
  done <"$txn/argo-active.tsv"
  if [ -s "$txn/sub-http.identity" ]; then
    port="$(sub_local_port)" || return 1
    identity="$(managed_pid_read "$(sub_http_pid_file)" sub_http_matches "$port")" || return 1
    [ "$identity" = "$(cat "$txn/sub-http.identity")" ] || return 1
  fi
  if [ -s "$txn/sub-tunnel.identity" ]; then
    identity="$(managed_pid_read "$(sub_tunnel_pid_file)" sub_tunnel_matches)" || return 1
    [ "$identity" = "$(cat "$txn/sub-tunnel.identity")" ] || return 1
  fi
}

install_core_stop_new_dependents() {
  local txn="$1" file tag failed=0
  [ -f "$txn/.dependents-started" ] || return 0
  [ ! -L "$RUNTIME_DIR" ] || return 1
  for file in "$RUNTIME_DIR"/*.pid; do
    [ -f "$file" ] && [ ! -L "$file" ] || continue
    tag="${file##*/}"; tag="${tag%.pid}"
    [[ "$tag" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]] || continue
    if awk -F '\t' -v tag="$tag" '$1 == tag {found=1} END {exit !found}' "$txn/argo-active.tsv"; then continue; fi
    stop_argo_node "$tag" || failed=1
  done
  return "$failed"
}

install_core_restore_unit() {
  local unit="$1" active="$2" enabled="$3"
  # Absent old units must remain absent; stopping the new instance happened first.
  [ "$enabled" != not-found ] || { [ "$active" = false ]; return; }
  case "$enabled" in
    enabled) systemctl enable "$unit" >/dev/null 2>&1 || return 1 ;;
    enabled-runtime) systemctl disable "$unit" >/dev/null 2>&1 && systemctl enable --runtime "$unit" >/dev/null 2>&1 || return 1 ;;
    disabled | static | indirect | generated | transient) systemctl disable "$unit" >/dev/null 2>&1 || return 1 ;;
    *) return 1 ;;
  esac
  if [ "$active" = true ]; then systemctl start "$unit" >/dev/null 2>&1
  else systemctl stop "$unit" >/dev/null 2>&1; fi
}

install_core_restore_runtime() {
  local txn="$1" rollback="${2:-false}" verify="${3:-true}" backend active key unit enabled
  backend="$(install_core_value "$txn" backend)" || return 1
  active="$(install_core_value "$txn" service-active)" || return 1
  if [ "$backend" = systemd ]; then
    # Use the restored unit directly: start_service would regenerate old bytes.
    systemctl daemon-reload >/dev/null 2>&1 || return 1
    for key in service watchdog-service watchdog-timer; do
      case "$key" in service) unit="$SERVICE_NAME" ;; watchdog-service) unit="$WATCHDOG_SERVICE_NAME" ;; watchdog-timer) unit="$WATCHDOG_TIMER_NAME" ;; esac
      install_core_restore_unit "$unit" "$(install_core_value "$txn" "$key-active")" "$(install_core_value "$txn" "$key-enabled")" || return 1
    done
  elif [ "$backend" = openrc ]; then
    for key in service cron; do
      if [ "$key" = service ]; then unit="$SERVICE_NAME"; else unit="$(openrc_cron_service_name || printf 'crond')"; fi
      enabled="$(install_core_value "$txn" "$key-openrc-enabled")" || return 1
      if [ "$enabled" = true ]; then rc-update add "$unit" default >/dev/null 2>&1 || return 1
      else rc-update del "$unit" default >/dev/null 2>&1 || return 1; fi
      if [ "$(install_core_value "$txn" "$key-openrc-active")" = true ]; then rc-service "$unit" start >/dev/null 2>&1 || return 1
      elif [ "$key" = service ] && [ ! -f "$OPENRC_SERVICE_FILE" ]; then :
      elif [ "$key" = cron ] && ! openrc_cron_service_name >/dev/null; then :
      else rc-service "$unit" stop >/dev/null 2>&1 || return 1; fi
    done
  elif [ "$rollback" = true ] && [ "$active" = true ]; then start_service || return 1
  fi
  if command_exists crontab; then
    if [ -f "$txn/project/had-crontab" ]; then crontab "$txn/project/crontab" || return 1
    elif crontab -l >/dev/null 2>&1; then crontab -r || return 1; fi
  fi
  [ "$verify" = false ] || install_core_verify_dependents "$txn"
}


install_core_cleanup() {
  local txn="$1" path
  install_cleanup_staging "$txn/project" || return 1
  if [ -f "$txn/temporary-paths" ]; then
    while IFS= read -r path; do
      case "$path" in "$MIHOMO_BIN".mm-new.* | "$CLOUDFLARED_BIN".mm-new.* | "$INSTALL_BIN".mm-new.* | "${MTP_BIN:-/usr/local/bin/mtp}".mm-new.* | "$WATCHDOG_TARGET".mm-new.* | "$UPSTREAM_ENV".mm-new.*) [ ! -L "$path" ] && rm -f -- "$path" || return 1 ;; *) return 1 ;; esac
    done <"$txn/temporary-paths"
  fi
  rm -rf -- "$txn/candidates"
}

install_core_rollback() {
  local txn="${_CORE_TRANSACTION_DIR:-}" failed=0 old_defer="${MM_DEFER_WATCHDOG_ENABLE-}" int_trap term_trap
  [ -n "$txn" ] && [ "${_CORE_TRANSACTION_OWNER:-}" = "$BASHPID" ] || return 0
  int_trap="$(trap -p INT)"; term_trap="$(trap -p TERM)"
  trap '' INT TERM
  _CORE_TRANSACTION_DIR=""; _CORE_TRANSACTION_OWNER=""
  unset NET_TUNE_RUNTIME_SNAPSHOT_DIR
  export MM_DEFER_WATCHDOG_ENABLE=1
  if [ -f "$txn/.ready" ]; then
    print_warn "核心事务未提交，恢复旧资产和启停状态：$txn"
    install_stop_watchdog || failed=1
    install_core_stop_new_dependents "$txn" || failed=1
    if [ -f "$txn/.service-touched" ]; then MM_PRESERVE_LEGACY_OTTER=1 stop_service || failed=1; fi
    if [ "$failed" = 0 ] && install_core_verify_snapshot "$txn"; then
      # Restore all old bytes even if a kernel runtime value cannot be restored.
      local sysctl_failed=0
      if [ -d "$txn/sysctl" ]; then net_tune_runtime_restore "$txn/sysctl" || sysctl_failed=1; fi
      install_restore_paths "$txn/project" || failed=1
      install_core_restore_assets "$txn" || failed=1
      restore_raw_state "$txn/state" || failed=1
      install_core_restore_metadata "$txn" || failed=1
      [ "$sysctl_failed" = 0 ] || failed=1
      if [ "$failed" = 0 ]; then install_core_restore_runtime "$txn" true || failed=1; fi

    else failed=1; fi
  fi
  if [ "$failed" = 0 ]; then install_core_cleanup "$txn" || failed=1; fi
  if [ "$failed" = 0 ]; then
    printf '%s\n' rolled-back >"$txn/status" || failed=1
  fi
  if [ -n "$old_defer" ]; then export MM_DEFER_WATCHDOG_ENABLE="$old_defer"; else unset MM_DEFER_WATCHDOG_ENABLE; fi
  if [ -n "$int_trap" ]; then eval "$int_trap"; else trap - INT; fi
  if [ -n "$term_trap" ]; then eval "$term_trap"; else trap - TERM; fi
  if [ "$failed" != 0 ]; then
    _CORE_RECOVERY_FAILED_DIR="$txn"
    print_err "核心恢复未完整完成，拒绝报告成功；私有恢复材料保留：$txn"
    return 1
  fi
}

install_core_apply() {
  local txn="$1" existing active tune_status=0
  existing="$(install_core_value "$txn" existing)" || return 1
  active="$(install_core_value "$txn" service-active)" || return 1
  init_storage && prepare_mihomo_candidate "$txn/candidates" || return 1
  if argo_required; then prepare_cloudflared_candidate "$txn/candidates" || return 1; fi
  install_stop_watchdog || return 1
  if [ "$active" = true ]; then touch "$txn/.service-touched" && MM_PRESERVE_LEGACY_OTTER=1 stop_service || return 1; fi
  sync_project_assets_from_source || return 1
  install_atomic_file "$txn/candidates/mihomo" "$MIHOMO_BIN" 0755 || return 1
  if [ -f "$txn/candidates/cloudflared" ]; then install_atomic_file "$txn/candidates/cloudflared" "$CLOUDFLARED_BIN" 0755 || return 1; fi
  local retired_otter_tags
  retired_otter_tags="$(retire_legacy_otter_records)" || return 1
  printf '%s' "$retired_otter_tags" >"$txn/otter-tags.tsv" || return 1
  ensure_low_memory_guard && render_config || return 1
  # 容器/精简内核可能禁止写 sysctl：回滚部分调优后告警，不阻断核心安装。
  if apply_network_tune; then :; else tune_status=$?; fi
  if [ "$tune_status" -ge 128 ]; then return "$tune_status"; fi
  if [ "$tune_status" != 0 ]; then
    print_warn "网络调优未应用（容器只读 sysctl 或精简内核），已跳过，不影响节点运行。"
    if [ -d "$txn/sysctl" ]; then net_tune_runtime_restore "$txn/sysctl" || print_warn "网络运行值恢复失败，保留恢复材料：$txn/sysctl"; fi
    install_core_restore_tune_assets "$txn" || print_warn "网络调优文件恢复失败，保留核心恢复材料：$txn"
  fi
  if systemd_available; then create_systemd_units || return 1
  elif openrc_available; then create_openrc_units || return 1; fi
  if [ "$existing" = false ] || [ "$active" = true ]; then
    touch "$txn/.service-touched" && start_service || return 1
  fi
  if [ "$existing" = false ]; then touch "$txn/.dependents-started" && restart_all_argo_nodes || return 1; fi
  sanitize_permissions || return 1
  if [ "$existing" = false ]; then ensure_watchdog_enabled || return 1
  else install_core_restore_runtime "$txn" || return 1; fi
  install_core_verify_dependents "$txn" && install_core_cleanup "$txn"
}

update_stage_record() (
  local component="$1" stage="$2" target="${3:-v${SCRIPT_VERSION}}" error="${4:-}" file tmp input
  case "$component:$stage" in code:preparing|code:complete|code:failed|core:preparing|core:complete|core:failed) ;; *) return 1 ;; esac
  [ -d "$BASE_DIR" ] && [ ! -L "$BASE_DIR" ] || return 1
  file="$BASE_DIR/update-state.json"
  [ ! -L "$file" ] || return 1
  tmp="$(mktemp "$BASE_DIR/.update-state.XXXXXX")" || return 1
  trap 'rm -f -- "$tmp"' EXIT
  input=/dev/null
  if [ -e "$file" ]; then [ -f "$file" ] && [ -r "$file" ] || return 1; input="$file"; fi
  jq -s --arg c "$component" --arg s "$stage" --arg t "$target" --arg e "$error" --arg at "$(date -u +%FT%TZ)" '(.[0] // {}) | .[$c+"_stage"]=$s | .[$c+"_target"]=$t | .error=$e | .updated_at=$at' "$input" >"$tmp" && chmod 0600 "$tmp" && mv -f -- "$tmp" "$file"
)

# Reclaim only verified committed generations. In-flight, rolled-back, corrupt
# and failed-recovery journals are never automatic garbage collection targets.
install_core_prune_history() {
  local keep="${1:-}" root="$BASE_DIR/backups" path j i
  local -a committed=()
  [ -d "$root" ] && [ ! -L "$BASE_DIR" ] && [ ! -L "$root" ] && [ "$(stat -c %u "$root")" = "$EUID" ] || return 1
  for path in "$root"/.core-transaction.*; do
    [ -d "$path" ] && [ ! -L "$path" ] && [ "$(stat -c '%u:%a' "$path")" = "$EUID:700" ] || continue
    [ "$path" != "${_CORE_TRANSACTION_DIR:-}" ] && [ "$path" != "${_CORE_RECOVERY_FAILED_DIR:-}" ] || continue
    [ -f "$path/status" ] && [ ! -L "$path/status" ] && [ "$(cat "$path/status")" = committed ] || continue
    [ -f "$path/.ready" ] && [ ! -L "$path/.ready" ] || continue
    if ! install_core_verify_snapshot "$path"; then print_warn "已提交旧代校验失败，保留恢复材料：$path"; continue; fi
    j=${#committed[@]}
    while [ "$j" -gt 0 ]; do
      [ "$path" = "$keep" ] || { [ "${committed[$((j-1))]}" != "$keep" ] && [ "$path/status" -nt "${committed[$((j-1))]}/status" ]; } || break
      committed[j]="${committed[$((j-1))]}"; j=$((j-1))
    done
    committed[j]="$path"
  done
  for ((i=1; i<${#committed[@]}; i++)); do
    rm -rf -- "${committed[$i]}" || return 1
    print_info "已清理更早的已提交核心旧代：${committed[$i]}"
  done
  return 0
}

install_core_space_check() {
  local root="$BASE_DIR/backups" path size total=0 available required core=32768 tunnel=65536
  # Snapshot sources only: never count backups recursively into the next backup.
  for path in "$LIB_DIR" "$INSTALL_BIN" "${MTP_BIN:-/usr/local/bin/mtp}" "$WATCHDOG_TARGET" "$UPSTREAM_ENV" "$SYSTEMD_SERVICE_FILE" "$SYSTEMD_WATCHDOG_SERVICE_FILE" "$SYSTEMD_WATCHDOG_TIMER_FILE" "$OPENRC_SERVICE_FILE" "$MIHOMO_BIN" "$CLOUDFLARED_BIN" "$NODES_FILE" "$SECRETS_FILE" "$CONFIG_FILE" "$SETTING_FILE" "$CERT_DIR"; do
    [ -e "$path" ] || continue
    size="$(du -sk "$path")" || return 1; size="${size%%[[:space:]]*}"
    [[ "$size" =~ ^[0-9]+$ ]] || return 1
    total=$((total + size))
    if [ "$path" = "$MIHOMO_BIN" ] && [ "$size" -gt "$core" ]; then core="$size"; fi
    if [ "$path" = "$CLOUDFLARED_BIN" ] && [ "$size" -gt "$tunnel" ]; then tunnel="$size"; fi
  done
  # gzip + executable candidate + same-directory atomic publication; cloudflared
  # is uncompressed. Floors cover first install without an existing executable.
  total=$((total + core * 3))
  if argo_required; then total=$((total + tunnel * 2)); fi
  available="$(df -Pk "$root" | awk 'NR == 2 {print $4}')" || return 1
  [[ "$available" =~ ^[0-9]+$ ]] || { print_err "无法读取核心更新可用空间：$root"; return 1; }
  required=$((total + total / 10 + 16384))
  if [ "$available" -lt "$required" ]; then
    print_err "核心更新空间不足：$root 估算需要至少 ${required}KiB，可用 ${available}KiB；尚未停止服务。未完成恢复材料不会自动删除。"
    return 1
  fi
  return 0
}

install_core_retire_committed_otter() {
  local txn="${1:-}" tag_file
  [ -n "$txn" ] && [ -d "$txn" ] && [ ! -L "$txn" ] || return 1
  tag_file="$txn/otter-tags.tsv"
  [ -f "$tag_file" ] && [ ! -L "$tag_file" ] || return 1
  otter_retire_legacy_artifacts "$tag_file"
}

install_core() {
  local acquired=false txn="" failed=0 failure_status=1 old_defer="${MM_DEFER_WATCHDOG_ENABLE-}"
  [ -z "${_AUTO_ROLLBACK_DIR:-}${_CORE_TRANSACTION_DIR:-}${_CORE_RECOVERY_FAILED_DIR:-}" ] || { print_err '存在未提交或未完整恢复的事务，拒绝安装。'; return 1; }
  ensure_dependencies || return 1
  if [ "${LOCK_HELD:-false}" != true ] || [ "${LOCK_OWNER_PID:-}" != "$BASHPID" ]; then acquire_lock || return 1; acquired=true; fi
  if [ -L "$BASE_DIR" ] || [ -L "$BASE_DIR/backups" ]; then [ "$acquired" != true ] || release_lock; return 1; fi
  mkdir -p "$BASE_DIR/backups" || { [ "$acquired" != true ] || release_lock; return 1; }
  if ! install_core_prune_history || ! install_core_space_check; then [ "$acquired" != true ] || release_lock; return 1; fi
  update_stage_record core preparing || { [ "$acquired" != true ] || release_lock; return 1; }
  txn="$(mktemp -d "$BASE_DIR/backups/.core-transaction.XXXXXX")" || { [ "$acquired" != true ] || release_lock; return 1; }
  chmod 0700 "$txn" || { [ "$acquired" != true ] || release_lock; return 1; }
  _CORE_TRANSACTION_DIR="$txn"; _CORE_TRANSACTION_OWNER="$BASHPID"
  export MM_DEFER_WATCHDOG_ENABLE=1
  if install_core_snapshot "$txn" && install_core_apply "$txn" && printf '%s\n' committed >"$txn/status"; then
    _CORE_TRANSACTION_DIR=""; _CORE_TRANSACTION_OWNER=""
    unset NET_TUNE_RUNTIME_SNAPSHOT_DIR
    print_info "核心旧代恢复材料已保留：$txn"
    update_stage_record core complete || failed=1
    if ! install_core_retire_committed_otter "$txn"; then
      print_warn "核心更新已提交，但旧 Otter 侧车回收失败；恢复材料保留，可重试 mm core。"
      failed=1
    fi
    install_core_prune_history "$txn" || { print_warn "已完成核心更新，但已提交历史回收失败；保留材料。"; failed=1; }
  else
    failure_status=$?
    failed=1
    install_core_rollback || failed=1
    update_stage_record core failed "v${SCRIPT_VERSION}" "核心安装失败；检查保留的事务目录" || true
  fi
  if [ -n "$old_defer" ]; then export MM_DEFER_WATCHDOG_ENABLE="$old_defer"; else unset MM_DEFER_WATCHDOG_ENABLE; fi
  [ "$acquired" != true ] || release_lock
  [ "$failed" = 0 ] && return 0
  [ "$failure_status" -lt 128 ] || return "$failure_status"
  return 1
}

latest_release_tag() {
  local remote="https://github.com/${REPO_OWNER}/${REPO_NAME}.git"
  command_exists git || return 1
  git ls-remote --tags --refs "$remote" 'refs/tags/v[0-9]*' 2>/dev/null |
    awk '$2 ~ /^refs\/tags\/v[0-9]+\.[0-9]+\.[0-9]+$/ {sub("refs/tags/", "", $2); print $2}' |
    LC_ALL=C sort -Vu | tail -n 1
}

update_script() {
  local latest_tag="${1:-${MM_UPDATE_VERSION:-}}"
  if [ -z "$latest_tag" ]; then latest_tag="$(latest_release_tag)" || fatal "无法通过 Git tags 获取版本。"; fi
  [[ "$latest_tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fatal "没有找到有效的语义版本 tag。"
  update_stage_record code preparing "$latest_tag" || fatal "无法记录代码更新阶段。"
  if ! install_release_bundle "$latest_tag"; then
    update_stage_record code failed "$latest_tag" "代码更新失败；旧版本已回滚或保留" || true
    fatal "升级失败；旧版本已回滚或保留。"
  fi
  update_stage_record code complete "$latest_tag" || fatal "项目已更新，但无法保存完成记录。"
  print_ok "项目文件已更新到 ${latest_tag}"
}

# 菜单 1：先更新项目文件（有新版本时），再用新代码安装/更新组件并重渲染配置。
# install_core 只会按“当前进程内存里的代码”渲染配置，因此代码更新后必须换进程执行。
update_all() {
  local latest="" cli=""
  cli="$(command -v mm 2>/dev/null || true)"
  [ -n "$cli" ] || cli="/usr/local/bin/mm"
  latest="$(latest_release_tag 2>/dev/null || true)"
  if [ -n "$latest" ] && [ "$latest" != "v${SCRIPT_VERSION}" ]; then
    print_info "发现项目新版本 ${latest}（当前 v${SCRIPT_VERSION}），先更新项目文件…"
    # 子 shell 隔离：update_script 内部 fatal 会直接退出，不应带走菜单。
    if ( MM_UPDATE_VERSION="$latest" update_script ); then
      print_ok "项目文件已更新到 ${latest}，重新载入后继续安装组件…"
      if ! MANAGER_CHAIN_UPDATE=1 "$cli" core; then
        print_err "组件安装未完成；代码已是 ${latest}，请重新执行 mm 后选择 1 继续。"
        return 1
      fi
      exec "$cli"
    fi
    print_warn "项目文件更新失败，改用当前版本继续安装组件。"
  fi
  install_core
}

install_restore_systemd_unit_state() {
  local unit="$1" was_active="$2" was_enabled="$3"
  if [ "$was_active" = true ]; then systemctl start "$unit" >/dev/null 2>&1 || return 1
  else systemctl stop "$unit" >/dev/null 2>&1 || return 1
  fi
  if [ "$was_enabled" = true ]; then systemctl enable "$unit" >/dev/null 2>&1 || return 1
  else systemctl disable "$unit" >/dev/null 2>&1 || return 1
  fi
}

# ---- 卸载前置校验 ---------------------------------------------------------
# 删除前把每个待删路径钉死到字面量预期值，并排除符号链接、非 root 属主、
# 可写祖先与挂载点。路径被改写、单元被顶替时拒绝卸载，而不是照删。
uninstall_path_guard() {
  local path="$1" expected="$2" owner="${3:-root}" part="" component mode
  [ "$path" = "$expected" ] || return 1
  case "$path" in /*) ;; *) return 1 ;; esac
  [ "$path" != / ] || return 1
  local -a components=()
  IFS=/ read -r -a components <<<"$path"
  for component in "${components[@]}"; do
    [ -n "$component" ] || continue
    case "$component" in .|..) return 1 ;; esac
    part="$part/$component"
    [ ! -L "$part" ] || return 1
    [ -e "$part" ] || continue
    [ "$owner" != root ] || [ "$(stat -c %u "$part" 2>/dev/null)" = 0 ] || return 1
    mode="$(stat -c %a "$part" 2>/dev/null)" || return 1
    [[ "$mode" =~ ^[0-7]{3,4}$ ]] || return 1
    # 组/其他可写会让别人替换目标；粘滞位目录（/tmp）不算。
    if (( (8#$mode & 8#022) != 0 )); then
      (( (8#$mode & 8#1000) != 0 )) || return 1
    fi
  done
  return 0
}

# 目标本身或它的子路径是挂载点时拒绝：rm -rf 会把挂载卷内容清空。
uninstall_no_mounts() {
  local path="$1" mount rest
  [ -n "$path" ] || return 1
  [ -r /proc/self/mountinfo ] || return 0
  while read -r _ _ _ _ mount rest; do
    case "$mount" in "$path"|"$path"/*) return 1 ;; esac
  done </proc/self/mountinfo
  return 0
}

# 单元文件存在时必须是 systemd 真正加载的那一份。平台全局 service.d
# 配置保持不动；实例专有 drop-in 仍视为漂移，拒绝删除。
uninstall_unit_drift() {
  local file="$1" name state frag drops drop
  [ -e "$file" ] || return 0
  systemd_available || return 1
  name="${file##*/}"
  state="$(systemctl show -p LoadState --value "$name" 2>/dev/null)" || return 1
  [ "$state" = loaded ] || return 1
  frag="$(systemctl show -p FragmentPath --value "$name" 2>/dev/null)" || return 1
  [ "$frag" = "$file" ] || return 1
  drops="$(systemctl show -p DropInPaths --value "$name" 2>/dev/null)" || return 1
  for drop in $drops; do
    case "$drop" in /run/systemd/system/service.d/*.conf|/etc/systemd/system/service.d/*.conf|/usr/lib/systemd/system/service.d/*.conf) ;; *) return 1 ;; esac
    [ -f "$drop" ] && [ ! -L "$drop" ] && [ "$(stat -c %u "$drop")" = 0 ] || return 1
    uninstall_path_guard "$drop" "$drop" root || return 1
  done
  return 0
}

uninstall_preflight() {
  local entry name expected owner
  [ "$(id -u 2>/dev/null)" = 0 ] || return 1
  for name in stat id grep rm; do command -v "$name" >/dev/null 2>&1 || return 1; done
  [ "$SERVICE_NAME" = 'mihomo-manager' ] || return 1
  [ "$WATCHDOG_SERVICE_NAME" = 'mihomo-manager-watchdog' ] || return 1
  [ "$WATCHDOG_TIMER_NAME" = 'mihomo-manager-watchdog.timer' ] || return 1
  while IFS='|' read -r name expected owner; do
    [ -n "$name" ] || continue
    uninstall_path_guard "${!name}" "$expected" "${owner:-root}" || return 1
  done <<'SBM_UNINSTALL_TABLE'
BASE_DIR|/usr/local/etc/mihomo-manager|root
LIB_DIR|/usr/local/lib/mihomo-manager|root
INSTALL_BIN|/usr/local/bin/mm|root
MIHOMO_BIN|/usr/local/bin/mihomo|root
SYSTEMD_SERVICE_FILE|/etc/systemd/system/mihomo-manager.service|root
SYSTEMD_WATCHDOG_SERVICE_FILE|/etc/systemd/system/mihomo-manager-watchdog.service|root
SYSTEMD_WATCHDOG_TIMER_FILE|/etc/systemd/system/mihomo-manager-watchdog.timer|root
OPENRC_SERVICE_FILE|/etc/init.d/mihomo-manager|root
SBM_UNINSTALL_TABLE
  [ -d "$BASE_DIR" ] || return 1
  [ -d "$LIB_DIR" ] || return 1
  for entry in /usr/local/etc/mihomo-manager /usr/local/lib/mihomo-manager; do
    uninstall_no_mounts "$entry" || return 1
  done
  for name in SYSTEMD_SERVICE_FILE SYSTEMD_WATCHDOG_SERVICE_FILE SYSTEMD_WATCHDOG_TIMER_FILE; do
    uninstall_unit_drift "${!name}" || return 1
  done
  return 0
}

uninstall_recovery_root_prepare() {
  local root="${MM_UNINSTALL_RECOVERY_ROOT:-/var/lib/mihomo-manager/recovery}" owner=fixture fs
  root="${root%/}"
  [ "$EUID" != 0 ] || owner=root
  case "$root/" in "$BASE_DIR/"*|"$LIB_DIR/"*) print_err '卸载恢复目录必须位于项目删除范围之外。'; return 1 ;; esac
  uninstall_path_guard "$root" "$root" "$owner" || { print_err "卸载恢复目录路径不安全：$root"; return 1; }
  [ ! -e "$root" ] || [ -d "$root" ] || return 1
  if [ -e "$root" ]; then [ "$(stat -c %u "$root")" = "$EUID" ] || return 1; fi
  install -d -m 0700 "$root" || return 1
  uninstall_path_guard "$root" "$root" "$owner" && [ "$(stat -c '%u:%a' "$root")" = "$EUID:700" ] || return 1
  fs="$(stat -f -c %T "$root")" || return 1
  case "$fs" in tmpfs|ramfs) print_err "卸载恢复目录不能位于易失内存文件系统：$root ($fs)"; return 1 ;; esac
  printf '%s\n' "$root"
}

uninstall_space_check() {
  local root="$1" path size total=0 available required
  # Include duplicate project/full copies; reserve 10% plus 16MiB for metadata.
  for path in "$BASE_DIR" "$MIHOMO_BIN" "$LIB_DIR" "$INSTALL_BIN" "${MTP_BIN:-/usr/local/bin/mtp}" "$WATCHDOG_TARGET" "$UPSTREAM_ENV" "$SYSTEMD_SERVICE_FILE" "$SYSTEMD_WATCHDOG_SERVICE_FILE" "$SYSTEMD_WATCHDOG_TIMER_FILE" "$OPENRC_SERVICE_FILE"; do
    [ -e "$path" ] || continue
    size="$(du -sk "$path")" || return 1; size="${size%%[[:space:]]*}"
    [[ "$size" =~ ^[0-9]+$ ]] || return 1
    total=$((total + size))
  done
  available="$(df -Pk "$root" | awk 'NR == 2 {print $4}')" || return 1
  [[ "$available" =~ ^[0-9]+$ ]] || { print_err "无法读取卸载恢复目录可用空间：$root"; return 1; }
  required=$((total + total / 10 + 16384))
  if [ "$available" -lt "$required" ]; then
    print_err "卸载快照空间不足：$root 需要至少 ${required}KiB，可用 ${available}KiB；尚未停止服务。"
    return 1
  fi
}

uninstall_snapshot_cleanup() {
  local txn="$1" root="${MM_UNINSTALL_RECOVERY_ROOT:-/var/lib/mihomo-manager/recovery}"
  root="${root%/}"
  case "$txn" in "$root"/.uninstall.*) ;; *) return 1 ;; esac
  [ -d "$txn" ] && [ ! -L "$txn" ] && [ "$(stat -c %u "$txn")" = "$EUID" ] || return 1
  rm -rf -- "$txn"
}

# Full recovery data lives on persistent storage outside BASE_DIR. The manager
# lock stays in /run; putting copies there can exhaust a small tmpfs or lose them.
uninstall_snapshot() {
  local txn="$1" path i=0 special
  mkdir -m 0700 "$txn/project" "$txn/full" || return 1
  install_snapshot_paths "$txn/project" && install_core_snapshot_runtime "$txn" || return 1
  : >"$txn/full-paths"
  for path in "$BASE_DIR" "$MIHOMO_BIN"; do
    [ ! -L "$path" ] || return 1
    printf '%s\n' "$path" >>"$txn/full-paths" || return 1
    if [ -e "$path" ]; then
      special="$(find "$path" ! -type d ! -type f -print -quit)" || return 1
      [ -z "$special" ] || { print_err "卸载快照拒绝链接或特殊文件：$path"; return 1; }
      cp -a -- "$path" "$txn/full/$i" && touch "$txn/full/present.$i" || return 1
    fi
    i=$((i+1))
  done
  (cd "$txn" && find . -type f ! -name UNINSTALL-MANIFEST.sha256 -exec sha256sum {} + >UNINSTALL-MANIFEST.sha256) || return 1
  (cd "$txn" && sha256sum -c UNINSTALL-MANIFEST.sha256 >/dev/null) && touch "$txn/.ready"
}

uninstall_restore() {
  local txn="$1" path i=0 ignored failed=0
  [ -f "$txn/.ready" ] && [ ! -L "$txn" ] &&
    (cd "$txn" && sha256sum -c UNINSTALL-MANIFEST.sha256 >/dev/null) || return 1
  # Restore the full data tree and binary before project files and activity.
  while IFS= read -r path; do
    [ ! -L "$path" ] || { failed=1; i=$((i+1)); continue; }
    rm -rf -- "$path" || { failed=1; i=$((i+1)); continue; }
    if [ -f "$txn/full/present.$i" ]; then mkdir -p "$(dirname "$path")" && cp -a -- "$txn/full/$i" "$path" || failed=1; fi
    i=$((i+1))
  done <"$txn/full-paths"
  install_restore_paths "$txn/project" || failed=1
  [ "$failed" = 0 ] || return 1
  # Do not compare old PID identities: a deliberately stopped process gets a new PID.
  install_core_restore_runtime "$txn" true false || failed=1
  while IFS=$'\t' read -r tag ignored; do
    [ -n "$tag" ] || continue
    argo_node_running "$tag" || start_argo_node "$tag" || failed=1
  done <"$txn/argo-active.tsv"

  if [ -s "$txn/sub-http.identity" ]; then sub_http_start || failed=1; fi
  if [ -s "$txn/sub-tunnel.identity" ]; then sub_tunnel_start || failed=1; fi
  # The restored whitelist must be applied even when the main unit starts directly.
  if [ "$(install_core_value "$txn" service-active)" = true ]; then socks5_whitelist_apply || failed=1; fi
  return "$failed"
}

uninstall_project() {
  local acquired=false failed=0 txn="" path recovery_root
  [ -z "${_AUTO_ROLLBACK_DIR:-}${_CORE_TRANSACTION_DIR:-}${_CORE_RECOVERY_FAILED_DIR:-}" ] || {
    print_err "存在未提交或未完整恢复的事务，拒绝卸载。"; return 1;
  }
  if ! confirm_yes "这将卸载 ${PROJECT_NAME}，是否继续？"; then print_info "已取消卸载。"; return 1; fi
  uninstall_preflight || { print_err "卸载前置校验未通过，已拒绝删除。"; return 1; }
  if [ "${LOCK_HELD:-false}" != true ] || [ "${LOCK_OWNER_PID:-}" != "$BASHPID" ]; then acquire_lock || return 1; acquired=true; fi
  # Close the check/acquire gap before any snapshot or stop operation.
  if ! uninstall_preflight; then [ "$acquired" != true ] || release_lock; return 1; fi
  recovery_root="$(uninstall_recovery_root_prepare)" && uninstall_space_check "$recovery_root" || { [ "$acquired" != true ] || release_lock; return 1; }
  if ! otter_retire_legacy_artifacts || ! retire_legacy_otter_records >/dev/null; then
    print_err "旧 Otter 退役未完成，拒绝创建卸载快照。"
    [ "$acquired" != true ] || release_lock; return 1
  fi
  txn="$(mktemp -d "$recovery_root/.uninstall.XXXXXX")" || { [ "$acquired" != true ] || release_lock; return 1; }
  chmod 0700 "$txn" || { [ "$acquired" != true ] || release_lock; return 1; }
  if ! uninstall_snapshot "$txn"; then
    print_err "完整卸载快照失败；尚未停止服务，安装保留。恢复目录：$recovery_root"
    df -Pk "$recovery_root" >&2 || true
    uninstall_snapshot_cleanup "$txn" || print_warn "不完整快照清理失败，保留：$txn"
    [ "$acquired" != true ] || release_lock; return 1
  fi
  # Keep a guard in the owning process; common EXIT/INT/TERM traps invoke rollback.
  _UNINSTALL_TRANSACTION_DIR="$txn"; _UNINSTALL_TRANSACTION_OWNER="$BASHPID"
  install_stop_watchdog || failed=1
  stop_all_argo_nodes || failed=1
  stop_service || failed=1
  sub_stop || failed=1
  socks5_whitelist_cleanup || failed=1
  if [ "$failed" = 0 ]; then
    if systemd_available; then
      systemctl disable --now "$WATCHDOG_TIMER_NAME" >/dev/null 2>&1 || failed=1
      systemctl disable --now "$WATCHDOG_SERVICE_NAME" >/dev/null 2>&1 || failed=1
      systemctl disable "$SERVICE_NAME" >/dev/null 2>&1 || failed=1
      if [ "$failed" = 0 ]; then
        rm -f -- "$SYSTEMD_SERVICE_FILE" "$SYSTEMD_WATCHDOG_SERVICE_FILE" "$SYSTEMD_WATCHDOG_TIMER_FILE" || failed=1
      fi
    elif openrc_available; then
      if [ -f "$OPENRC_SERVICE_FILE" ]; then rc-update del "$SERVICE_NAME" default >/dev/null 2>&1 || failed=1; fi
      if [ "$failed" = 0 ]; then rm -f -- "$OPENRC_SERVICE_FILE" || failed=1; fi
    fi
    if systemd_available; then systemctl daemon-reload >/dev/null 2>&1 || failed=1; fi
  fi
  if [ "$failed" = 0 ]; then
    # Independent MTProxy and shared cloudflared files are not in this delete set.
    rm -rf -- "$BASE_DIR" "$LIB_DIR" || failed=1
    rm -f -- "$INSTALL_BIN" "$MIHOMO_BIN" || failed=1
    for path in "$BASE_DIR" "$LIB_DIR" "$INSTALL_BIN" "$MIHOMO_BIN"; do [ ! -e "$path" ] && [ ! -L "$path" ] || failed=1; done
  fi
  if [ "$failed" != 0 ]; then
    uninstall_rollback || true
    [ "$acquired" != true ] || release_lock; return 1
  fi
  if ! printf '%s\n' committed >"$txn/status"; then uninstall_rollback || true; [ "$acquired" != true ] || release_lock; return 1; fi
  _UNINSTALL_TRANSACTION_DIR=""; _UNINSTALL_TRANSACTION_OWNER=""
  if declare -F remove_net_tune >/dev/null 2>&1; then remove_net_tune || print_warn "保留无法确认归属的 sysctl 文件。"; fi
  uninstall_snapshot_cleanup "$txn" || print_warn "卸载已完成；私有恢复快照仍保留：$txn"
  [ "$acquired" != true ] || release_lock
  print_ok "项目已卸载；保留独立 MTProxy 和可能共用的 cloudflared。"
}

uninstall_rollback() {
  local txn="${_UNINSTALL_TRANSACTION_DIR:-}" int_trap term_trap failed=0
  [ -n "$txn" ] && [ "${_UNINSTALL_TRANSACTION_OWNER:-}" = "$BASHPID" ] || return 0
  int_trap="$(trap -p INT)"; term_trap="$(trap -p TERM)"; trap '' INT TERM
  _UNINSTALL_TRANSACTION_DIR=""; _UNINSTALL_TRANSACTION_OWNER=""
  uninstall_restore "$txn" || failed=1
  if [ "$failed" = 0 ]; then
    printf '%s\n' rolled-back >"$txn/status" || failed=1
  fi
  if [ "$failed" = 0 ]; then
    print_warn "卸载失败；已恢复安装文件及受管理组件。旧 Otter 侧车不会在回滚中自动重启。临时隧道重启后域名可能改变。"
    uninstall_snapshot_cleanup "$txn" || print_warn "已完成回滚，快照清理失败，保留：$txn"
  else
    _CORE_RECOVERY_FAILED_DIR="$txn"
    print_err "卸载恢复未完成，拒绝报告成功；私有恢复资料保留：$txn"
  fi
  if [ -n "$int_trap" ]; then eval "$int_trap"; else trap - INT; fi
  if [ -n "$term_trap" ]; then eval "$term_trap"; else trap - TERM; fi
  return "$failed"
}
