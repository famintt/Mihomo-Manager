#!/usr/bin/env bash
set -eEuo pipefail

umask 077

# 命令分发：由 mm.sh 在全部模块加载后调用 main "$@"
main() {
  local action="${1:-}"
  case "${action}" in
  "")
    require_root
    # 菜单内任何非零返回（如 stdin EOF）都以干净状态退出，不触发 ERR trap
    main_menu || exit 0
    ;;
  rep | ins)
    require_root
    auto_install "${action}"
    ;;
  core)
    require_root
    install_core
    ;;
  list)
    require_root
    init_storage
    echo
    print_node_list
    echo
    ;;
  add)
    require_root
    cli_add "${@:2}"
    ;;
  sni)
    require_root
    cli_sni
    ;;
  status)
    require_root
    cli_status "${@:2}"
    ;;
  doctor)
    require_root
    cli_doctor || exit 1
    ;;
  fw)
    require_root
    cli_fw "${@:2}"
    ;;
  logs)
    require_root
    init_storage
    case "${2:-}" in
      --prev)
        if [ -s "${BASE_DIR}/logs/mihomo.log.prev" ]; then
          tail -n "${3:-100}" "${BASE_DIR}/logs/mihomo.log.prev"
        else
          print_warn "历史崩溃日志不存在：${BASE_DIR}/logs/mihomo.log.prev"
        fi
        ;;
      -f|--follow)
        if [ -f "${BASE_DIR}/logs/mihomo.log" ]; then
          tail -n "${3:-100}" -f "${BASE_DIR}/logs/mihomo.log"
        else
          print_warn "日志不存在：${BASE_DIR}/logs/mihomo.log"
        fi
        ;;
      *)
        if [ -s "${BASE_DIR}/logs/mihomo.log" ]; then
          tail -n "${2:-100}" "${BASE_DIR}/logs/mihomo.log"
        else
          print_warn "日志不存在：${BASE_DIR}/logs/mihomo.log"
        fi
        ;;
    esac
    ;;
  log_stop)
    require_root
    init_storage
    if [ "${2:-}" = "--prev" ]; then
      if [ -s "${BASE_DIR}/logs/stop_reason.prev.log" ]; then
        cat "${BASE_DIR}/logs/stop_reason.prev.log"
      else
        print_warn "没有上一次停止原因日志。"
      fi
    elif [ -s "${BASE_DIR}/logs/stop_reason.log" ]; then
      cat "${BASE_DIR}/logs/stop_reason.log"
    else
      print_warn "没有停止原因日志。"
    fi
    ;;
  sub)
    require_root
    case "${2:-}" in
    url | link) sub_url ;;
    start) sub_start ;;
    stop) sub_stop ;;
    status) sub_status ;;
    *) sub_command "${2:-}" ;;
    esac
    ;;
  delall)
    require_root
    delete_all_nodes
    ;;
  restore)
    require_root
    restore_stack
    ;;
  update)
    require_root
    [ "$#" -le 2 ] || { print_err "用法: mm update [vX.Y.Z]"; return 1; }
    update_script "${2:-}"
    ;;
  un)
    require_root
    if uninstall_project; then
      exit 0
    fi
    exit 1
    ;;
  -h | --help | help)
    print_cli_usage
    ;;
  *)
    print_warn "未知命令：${action}"
    print_cli_usage
    exit 1
    ;;
  esac
}
