#!/usr/bin/env bash
set -eEuo pipefail

umask 077

menu_add_node() {
  echo
  echo "1. VLESS + Reality"
  echo "2. VLESS + WS + TLS"
  echo "3. AnyTLS"
  echo "4. VLESS + Argo"
  echo "5. TUIC v5"
  echo "6. Hysteria2"
  echo "7. SOCKS5"
  echo "8. VLESS + XUDP + Reality"
  echo "0. 返回"
  echo
  read -r -p "请选择: " choice || return 0
  case "${choice}" in
  1) add_vless_reality ;;
  2) add_vless_ws_tls ;;
  3) add_anytls ;;
  4) add_vless_argo ;;
  5) add_tuic_v5 ;;
  6) add_hy2 ;;
  7) add_socks5 ;;
  8) add_vless_xudp ;;
  0) return 0 ;;
  *) print_warn "无效的选择。" ;;
  esac
}

print_header() {
  local state count cc
  clear 2>/dev/null || true
  echo "=============================================="
  echo "${PROJECT_NAME} ${SCRIPT_VERSION}"
  if [ -f "${NODES_FILE:-}" ]; then
    state="$(service_state 2>/dev/null || printf '未知')"
    count="$(jq 'length' "${NODES_FILE}" 2>/dev/null || printf '0')"
    cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || printf '-')"
    echo "状态: ${state} | 节点: ${count} | 拥塞: ${cc}"
  fi
  echo "=============================================="
  echo
}

ipver_display() {
  case "$(get_setting "ip_version" "4")" in
  6 | v6) printf 'v6' ;;
  auto) printf 'auto（v4 优先）' ;;
  *) printf 'v4（默认）' ;;
  esac
}

settings_menu() {
  local choice value
  while true; do
    print_header
    echo "全局设置"
    echo
    echo "1. 分享链接默认 IP 版本   当前：$(ipver_display)"
    echo "0. 返回"
    echo
    read -r -p "请选择: " choice || return 0
    case "${choice}" in
    1)
      read -r -p "IP 版本 (4/v6/auto) [4]: " value || continue
      value="$(normalize_input "${value:-4}")"
      case "${value,,}" in
      4 | v4) set_setting "ip_version" "4" ;;
      6 | v6) set_setting "ip_version" "6" ;;
      auto) set_setting "ip_version" "auto" ;;
      *) print_warn "无效的值：${value}（可选 4 / v6 / auto）" ;;
      esac
      ;;
    0) return 0 ;;
    *)
      print_warn "无效的选择。"
      sleep 1
      ;;
    esac
  done
}

pause_menu() {
  read -r -p "按回车继续..." _ || true
}

net_tune_display_values() {
  local buf cap mem
  buf="$(get_setting "net_tune_buffer_mb")"
  cap="$(get_tcp_buffer_cap_mb)"
  mem="$(manager_tcp_mem_pages)"
  printf '当前：TCP 缓冲 %s MB（内存档位 %s MB） | tcp_mem %s\n' \
    "$(hl_num "${buf:-未算}")" "$(hl_num "${cap}")" "$(hl_num "${mem}")"
}

net_tune_apply_manual() {
  local buffer_mb cap buffer_bytes
  cap="$(get_tcp_buffer_cap_mb)" || return 1
  buffer_mb="${cap}"
  set_setting "net_tune_buffer_mb" "${buffer_mb}" || return $?
  buffer_bytes=$((buffer_mb * 1024 * 1024))
  if [ "$(id -u 2>/dev/null || echo 1)" = "0" ] && command_exists sysctl; then
    apply_sysctls "${buffer_bytes}" || return $?
    apply_sysctls_extra || return $?
  fi
  print_ok "已应用统一网络调优：TCP 缓冲 ${COLOR_NUM_HL}${buffer_mb}${COLOR_RESET}MB（按物理内存自动选择）。"
}

net_tune_menu() {
  local choice
  while true; do
    print_header
    echo "BBR+FQ+统一网络调优"
    echo
    net_tune_display_values
    echo
    echo "1. 重新应用统一网络调优"
    echo "2. 查看当前生效 sysctl 网络参数"
    echo "0. 返回"
    echo
    read -r -p "请选择: " choice || return 0
    case "${choice}" in
    1)
      acquire_lock || { print_err "无法取得配置锁。"; pause_menu; continue; }
      if net_tune_apply_manual; then
        release_lock
      else
        local rc=$?
        release_lock || true
        print_err "网络调优设置未能应用。"
        pause_menu
        return "$rc"
      fi
      pause_menu
      ;;
    2)
      echo
      echo "------------------ net.core ------------------"
      sysctl net.core.rmem_max net.core.wmem_max net.core.rmem_default net.core.wmem_default net.core.default_qdisc net.core.netdev_max_backlog net.core.somaxconn 2>/dev/null || echo "(无)"
      echo "------------------ net.ipv4 ------------------"
      sysctl net.ipv4.tcp_congestion_control net.ipv4.tcp_rmem net.ipv4.tcp_wmem net.ipv4.tcp_mem \
        net.ipv4.tcp_limit_output_bytes net.ipv4.tcp_slow_start_after_idle net.ipv4.tcp_fastopen \
        net.ipv4.tcp_mtu_probing net.ipv4.tcp_tw_reuse net.ipv4.ip_local_port_range 2>/dev/null || echo "(无)"
      echo
      pause_menu
      ;;
    0) return 0 ;;
    *)
      print_warn "无效的选择。"
      sleep 1
      ;;
    esac
  done
}

main_menu() {
  local choice=""
  init_storage
  while true; do
    print_header
    echo "1. 安装/更新（代码+组件+配置）"
    echo "2. 添加节点"
    echo "3. 查看节点"
    echo "4. 删除节点"
    echo "5. 重启服务"
    echo "6. 查看状态"
    echo "7. BBR+FQ+统一网络调优"
    echo "8. 全局设置"
    echo "9. 卸载"
    echo "0. 退出  （快捷键：q 退出，? 帮助）"
    echo
    choice=""
    if ! read -r -p "请选择: " choice; then
      echo
      return 0
    fi
    case "${choice}" in
    1)
      update_all
      pause_menu
      ;;
    2)
      menu_add_node
      pause_menu
      ;;
    3)
      list_nodes
      pause_menu
      ;;
    4)
      delete_node
      pause_menu
      ;;
    5)
      restart_stack
      pause_menu
      ;;
    6)
      show_status
      pause_menu
      ;;
    7)
      net_tune_menu
      ;;
    8)
      settings_menu
      ;;
    9)
      if uninstall_project; then
        exit 0
      fi
      pause_menu
      ;;
    0 | q | Q) exit 0 ;;
    '?')
      print_cli_usage
      pause_menu
      ;;
    *)
      print_warn "无效的选择。"
      sleep 1
      ;;
    esac
  done
}

print_cli_usage() {
  cat <<EOF
用法: mm [命令]

命令:
  (无参数)   打开交互式主菜单
  rep        覆盖式一键安装：备份后清空已有节点，按环境变量重建并启动
  core       仅安装/更新内核与 cloudflared 并重渲染配置（不更新管理器代码）
  ins        追加式一键安装：备份后保留已有节点，按环境变量追加节点并启动
  list       查看节点与分享链接
  add         按参数添加单个节点（mm add --help）
  sni         检测并推荐 Reality SNI
  status      查看服务/节点状态
  doctor      配置与服务健康检查
  fw          防火墙查看/放行/关闭
  sub [文件] 输出 base64 订阅内容（不带文件参数打印到 stdout，带则写入文件）
  sub url    查看/生成固定订阅链接
  sub status 查看订阅状态
  delall     删除全部节点（含证书）并重启服务
  restore    从最近一次状态备份恢复节点
  update [版本] 更新管理器；可指定 vX.Y.Z 或 MM_UPDATE_VERSION
  un         卸载本项目

环境变量一键安装示例（配合网页命令生成器使用）:
  vlrt=2083 hypt=2082 name='HK' bash mm.sh rep
  支持的环境变量见 README「环境变量一键安装」章节。

MTProxy（Go mtg）为独立脚本，不依赖本命令：
  mtpt=端口 bash <(curl -fsSL https://github.com/famintt/Mihomo-Manager/releases/latest/download/install.sh)
  或已安装时直接: mtpt=端口 mtp
EOF
}

prompt_with_default() {
  local prompt="$1"
  local default="$2"
  local value=""
  read -r -p "${prompt} [${default}]: " value || return 1
  value="$(normalize_input "${value:-$default}")"
  printf '%s' "${value:-$default}"
}

prompt_nonempty() {
  local prompt="$1"
  local value=""
  while [ -z "$value" ]; do
    read -r -p "${prompt}: " value || return 1
    value="$(normalize_input "$value")"
  done
  printf '%s' "$value"
}

prompt_optional_value() {
  local prompt="$1"
  local value=""
  read -r -p "${prompt}: " value || return 1
  normalize_input "$value"
}

confirm_yes() {
  local prompt="$1"
  local answer=""
  read -r -p "${prompt} [y/N]: " answer || return 1
  answer="$(normalize_input "$answer")"
  [[ "$answer" =~ ^([Yy]|[Yy][Ee][Ss]|是)$ ]]
}

prompt_choice() {
  local prompt="$1"
  local default="$2"
  local value=""
  read -r -p "${prompt} [${default}]: " value || return 1
  value="$(normalize_input "${value:-$default}")"
  printf '%s' "${value,,}"
}

prompt_positive_integer() {
  local prompt="$1"
  local default="$2"
  local value
  while true; do
    value="$(prompt_with_default "${prompt}" "${default}")"
    if [[ "$value" =~ ^[0-9]+$ ]] && [ "$value" -gt 0 ]; then
      printf '%s' "$value"
      return 0
    fi
    print_warn "${prompt} 必须是大于 0 的整数。"
  done
}

prompt_safe_domain() {
  local prompt="$1"
  local default="$2"
  local value
  while true; do
    value="$(prompt_with_default "${prompt}" "${default}")"
    if is_safe_domain "${value}"; then
      printf '%s' "${value}"
      return 0
    fi
    print_warn "域名格式无效：${value}（仅允许字母数字与 . _ : -）"
  done
}

prompt_cdn_domain() {
  local value
  while true; do
    value="$(prompt_safe_domain "连接地址（优选 IP/域名）" "${DEFAULT_CDN_DOMAIN}")"
    if [ "${value}" != "${DEFAULT_CDN_DOMAIN}" ]; then
      printf '%s' "${value}"
      return 0
    fi
    print_warn "内置优选域名 ${DEFAULT_CDN_DOMAIN} 仅在该域名已接入本机前置 CDN 时可用；没有自备域名请填优选 IP 或你自己的域名。"
    if confirm_yes "确认仍使用 ${DEFAULT_CDN_DOMAIN}？"; then
      printf '%s' "${value}"
      return 0
    fi
  done
}

prompt_port() {
  local default="$1"
  local port
  while true; do
    port="$(prompt_with_default "端口" "$default")"
    if ! [[ "$port" =~ ^[0-9]+$ ]] || [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
      print_warn "端口无效：${port}"
      continue
    fi
    if ! port_available "$port"; then
      local owner=""
      if declare -F port_owner_name >/dev/null 2>&1; then
        owner="$(port_owner_name "$port" 2>/dev/null || true)"
      fi
      if [ -n "${owner}" ]; then
        print_warn "端口 ${port} 已被占用（进程：${owner}）。"
      else
        print_warn "端口 ${port} 已被占用。"
      fi
      continue
    fi
    printf '%s' "$port"
    return 0
  done
}
