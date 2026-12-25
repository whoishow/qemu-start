# ---------------------------------------------------------------------------
# 命令行入口
# ---------------------------------------------------------------------------

usage_text() {
    cat <<'EOF'
QEMU VM Manager - 跨平台 QEMU 图形化虚拟机管理器

用法:
  termux-qemu-tool.sh                         启动交互式管理器
  termux-qemu-tool.sh --config FILE            使用指定配置进入交互式管理器
  termux-qemu-tool.sh --check                  环境自检（非交互）；缺少核心组件返回 2
  termux-qemu-tool.sh --list                   列出已保存的配置方案
  termux-qemu-tool.sh --print-cmd [--background]
                                               打印当前方案的启动命令（不隐藏密码）
  termux-qemu-tool.sh --print-cmd --config FILE
  termux-qemu-tool.sh --run NAME [--background|--foreground]
                                               启动已保存的方案；不指定方式则遵循方案设置
  termux-qemu-tool.sh --stop NAME [--force]    停止方案 NAME 的后台进程
  termux-qemu-tool.sh --version                显示版本
  termux-qemu-tool.sh --help                   显示本帮助

界面:
  默认优先使用 dialog，其次 whiptail；都没有时自动使用内置文本菜单。
  Windows 可通过同目录的 termux-qemu-tool.cmd（Git Bash）启动。

示例:
  ./termux-qemu-tool.sh --print-cmd --config ./my-vm.conf --background
  ./termux-qemu-tool.sh --run my-vm --background
  ./termux-qemu-tool.sh --stop my-vm

说明:
  - 配置方案保存在 ~/.config/termux-qemu-tool/profiles/<名称>.conf。
  - 独立启动脚本导出到 ~/config/<名称>.sh。
  - 密码会写入权限为 600 的配置方案；日志和命令预览会隐藏密码。
  - 未做成菜单的少数 QEMU 版本专属高级能力可用“额外 QEMU 原始参数”。
EOF
}

main() {
    local action="ui" config_file="" run_name="" stop_name="" force_mode="" force_stop=0 rc
    if (( BASH_VERSINFO[0] < 4 )); then
        printf '错误: %s 需要 Bash 4 或更高版本（当前 %s）。\n' "$APP_NAME" "$BASH_VERSION" >&2
        printf 'macOS 可使用 Homebrew 安装新版 bash 后运行：brew install bash\n' >&2
        return 1
    fi
    while (( $# > 0 )); do
        case "$1" in
            -h|--help) usage_text; return 0 ;;
            -V|--version) printf '%s v%s (build %s)\n' "$APP_NAME" "$APP_VERSION" "$LOCAL_VERSION"; return 0 ;;
            --check) action="check" ;;
            --print-cmd) action="print" ;;
            --list) action="list" ;;
            --run)
                [[ $# -ge 2 ]] || { printf '错误: --run 需要一个方案名称\n' >&2; return 2; }
                action="run"; run_name="$2"; shift ;;
            --stop)
                [[ $# -ge 2 ]] || { printf '错误: --stop 需要一个方案名称\n' >&2; return 2; }
                action="stop"; stop_name="$2"; shift ;;
            --config)
                [[ $# -ge 2 ]] || { printf '错误: --config 需要一个配置文件路径\n' >&2; return 2; }
                config_file="$2"; shift ;;
            --background) force_mode="background" ;;
            --foreground) force_mode="foreground" ;;
            --force) force_stop=1 ;;
            *)
                printf '错误: 未知参数 %s\n\n' "$1" >&2
                usage_text >&2
                return 2
                ;;
        esac
        shift
    done

    detect_platform
    init_paths

    if [[ -n "$run_name" && -n "$config_file" ]]; then
        printf '错误: --run 与 --config 不能同时使用\n' >&2
        return 2
    fi

    if [[ "$action" == "list" ]]; then
        list_profile_names
        return 0
    fi

    if [[ "$action" == "check" ]]; then
        ui_detect_tool
        generate_env_report
        if environment_core_ok; then return 0; else return "$EXIT_MISS_DEPEND"; fi
    fi

    if [[ -n "$run_name" || -n "$stop_name" ]]; then
        local target="${run_name:-$stop_name}"
        if ! load_named_profile "$target"; then
            printf '错误: 配置方案不存在或名称不合法：%s\n' "$target" >&2
            return 2
        fi
    elif [[ -n "$config_file" ]]; then
        if [[ ! -f "$config_file" ]]; then
            printf '错误: 找不到配置文件：%s\n' "$config_file" >&2
            return 2
        fi
        if ! load_profile_file "$config_file"; then
            printf '错误: 无法读取配置文件：%s\n' "$config_file" >&2
            return 2
        fi
    else
        if ! load_named_profile "$CURRENT_PROFILE"; then
            reset_defaults
            CURRENT_PROFILE="default"
        fi
    fi

    case "$action" in
        print)
            local pmode="${force_mode:-foreground}"
            if ! build_cmd "$pmode"; then
                printf '配置错误: %s\n' "$BUILD_ERROR" >&2
                return "${BUILD_ERROR_CODE:-$EXIT_INVALID_PARAM}"
            fi
            printf '%q ' "${CMD[@]}"
            printf '\n'
            return 0
            ;;
        run)
            local rmode="$force_mode"
            if [[ -z "$rmode" ]]; then
                if [[ "$START_BACKGROUND" == "1" ]]; then rmode="background"; else rmode="foreground"; fi
            fi
            start_vm_cli "$rmode"
            return $?
            ;;
        stop)
            local spid
            if ! vm_running; then
                rm -f "$(pid_file_path)" 2>/dev/null || true
                printf '方案 %s 当前没有运行中的 QEMU 进程。\n' "$CURRENT_PROFILE"
                return 0
            fi
            spid=$(vm_pid 2>/dev/null || true)
            if stop_vm_core "$force_stop"; then
                printf '已停止方案 %s（PID %s）。\n' "$CURRENT_PROFILE" "$spid"
                return 0
            fi
            printf '无法停止方案 %s（PID %s）。可尝试 --force 或手动结束 qemu-system 进程。\n' "$CURRENT_PROFILE" "$spid" >&2
            return "$EXIT_QEMU_FAIL"
            ;;
        ui)
            ui_detect_tool
            main_menu
            return 0
            ;;
    esac
    return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
    exit $?
fi
