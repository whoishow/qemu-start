# ---------------------------------------------------------------------------
# 虚拟机运行、启停、日志、环境检查与更新
# ---------------------------------------------------------------------------

command_available() {
    local cmd="$1"
    [[ -n "$cmd" ]] || return 1
    if [[ "$cmd" == */* || "$cmd" == *\\* ]]; then
        [[ -x "$cmd" ]]
    else
        command -v "$cmd" >/dev/null 2>&1
    fi
}

qemu_img_bin() {
    local cand qbin qdir
    if [[ -n "${QEMU_IMG:-}" ]] && command_available "$QEMU_IMG"; then
        printf '%s' "$QEMU_IMG"; return 0
    fi
    if command -v qemu-img >/dev/null 2>&1; then
        command -v qemu-img; return 0
    fi
    qbin=$(resolve_qemu_bin "$TARGET_ARCH")
    if [[ "$qbin" == */* || "$qbin" == *\\* ]]; then
        qdir=$(dirname "$qbin")
        for cand in "$qdir/qemu-img" "$qdir/qemu-img.exe" "$qdir/../bin/qemu-img" "$qdir/../bin/qemu-img.exe"; do
            if [[ -x "$cand" ]]; then printf '%s' "$cand"; return 0; fi
        done
    fi
    return 1
}

vm_pid() {
    local pf pid
    pf=$(pid_file_path)
    [[ -f "$pf" ]] || return 1
    IFS= read -r pid < "$pf" || true
    pid="${pid//$'\r'/}"
    pid="${pid// /}"
    valid_uint "$pid" || return 1
    printf '%s' "$pid"
}

pid_alive() {
    local pid="$1" out
    valid_uint "$pid" || return 1
    if [[ "$OS_KIND" == "windows" ]] && command -v tasklist >/dev/null 2>&1; then
        out=$(MSYS_NO_PATHCONV=1 tasklist /FI "PID eq $pid" /NH 2>/dev/null || true)
        if [[ -n "$out" ]]; then
            [[ "$out" == *"$pid"* ]] && return 0
            return 1
        fi
    fi
    kill -0 "$pid" 2>/dev/null
}

vm_running() {
    local pid
    pid=$(vm_pid 2>/dev/null) || return 1
    pid_alive "$pid"
}

vm_status_label() {
    local pid
    if vm_running; then
        pid=$(vm_pid 2>/dev/null || true)
        printf '运行中 (PID %s)' "${pid:-?}"
    else
        printf '已停止'
    fi
}

display_endpoint_text() {
    case "$DISPLAY_MODE" in
        vnc)
            local suffix=""
            [[ -n "$VNC_PASSWD" ]] && suffix=" (已设密码)"
            printf 'VNC %s:%s%s' "$VNC_LISTEN_ADDR" "$VNC_DISPLAY" "$suffix"
            ;;
        spice)
            local suffix=""
            [[ -n "$SPICE_PASSWD" ]] && suffix=" (已设密码)"
            printf 'SPICE %s:%s%s' "$SPICE_LISTEN_ADDR" "$SPICE_PORT" "$suffix"
            ;;
        none) printf '无窗口' ;;
        *) printf '%s' "$DISPLAY_MODE" ;;
    esac
}

connection_info_text() {
    local out
    out="显示: $(display_endpoint_text)"
    if [[ "$DISPLAY_MODE" == "vnc" ]]; then
        local p=$((5900 + 10#$VNC_DISPLAY))
        out+=$'\n'"VNC 端口: $p（客户端连接 地址:$VNC_DISPLAY）"
    elif [[ "$DISPLAY_MODE" == "spice" ]]; then
        out+=$'\n'"SPICE 端口: $SPICE_PORT"
    fi
    if [[ "$NET_MODE" == "user" && "$SSH_FORWARD_PORT" != "0" ]]; then
        out+=$'\n'"SSH 转发: ssh -p $SSH_FORWARD_PORT 用户@127.0.0.1（主机绑定 $SSH_FORWARD_ADDR）"
    fi
    out+=$'\n'"日志: $(vm_log_path)"
    printf '%s' "$out"
}

_log_start_header() {
    local logfile="$1" mode="$2"
    mkdir -p "$(dirname "$logfile")" 2>/dev/null || true
    {
        printf '\n============================================================\n'
        printf '时间: %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || true)"
        printf '方案: %s  启动方式: %s\n' "$CURRENT_PROFILE" "$mode"
        printf '命令: %s\n' "$(redact_command "${CMD[@]}")"
        printf '============================================================\n'
    } >> "$logfile" 2>/dev/null || true
}

run_foreground_core() {
    local logfile rc
    logfile=$(vm_log_path)
    _log_start_header "$logfile" "foreground"
    _ui_clear
    printf '==============================================================\n'
    printf ' %s v%s - QEMU 前台运行\n' "$APP_NAME" "$APP_VERSION"
    printf ' %s\n' "$(connection_info_text)"
    printf ' 配置方案: %s\n' "$CURRENT_PROFILE"
    printf ' 关闭虚拟机窗口，或在本终端按 Ctrl+C 结束 QEMU。\n'
    printf ' 提示: 串口控制台里输入的文字会发送给虚拟机客户机。\n'
    printf '==============================================================\n'
    "${CMD[@]}" 2> >(tee -a "$logfile" >&2)
    rc=$?
    printf '\nQEMU 已退出（返回码 %s）。\n' "$rc"
    if [[ -t 0 ]]; then
        read -r -n 1 -p "按任意键返回管理器..." _ || true
        printf '\n'
    fi
    return "$rc"
}

# 使用已经 build_cmd background 生成的 CMD 启动后台 QEMU。
# 成功返回 0，BG_STARTED_PID 为进程号。
BG_STARTED_PID=""
launch_background_core() {
    local logfile pidf pid qpid i
    logfile=$(vm_log_path)
    pidf=$(pid_file_path)
    BG_STARTED_PID=""
    rm -f "$pidf" 2>/dev/null || true
    _log_start_header "$logfile" "background"
    if command -v nohup >/dev/null 2>&1; then
        nohup "${CMD[@]}" >> "$logfile" 2>&1 < /dev/null &
    else
        "${CMD[@]}" >> "$logfile" 2>&1 < /dev/null &
    fi
    pid=$!
    disown "$pid" 2>/dev/null || true
    qpid=""
    for ((i = 0; i < 24; i++)); do
        if [[ -s "$pidf" ]]; then
            IFS= read -r qpid < "$pidf" || true
            qpid="${qpid//$'\r'/}"; qpid="${qpid// /}"
            valid_uint "$qpid" || qpid=""
            [[ -n "$qpid" ]] && break
        fi
        if ! kill -0 "$pid" 2>/dev/null; then break; fi
        sleep 0.25 2>/dev/null || true
    done
    if [[ -z "$qpid" ]] && kill -0 "$pid" 2>/dev/null; then
        qpid="$pid"
        printf '%s\n' "$qpid" > "$pidf" 2>/dev/null || true
    fi
    if [[ -z "$qpid" ]] || ! pid_alive "$qpid"; then
        return 1
    fi
    BG_STARTED_PID="$qpid"
    return 0
}

_terminate_pid() {
    local pid="$1" force="$2"
    if [[ "$OS_KIND" == "windows" ]] && command -v taskkill >/dev/null 2>&1; then
        if [[ "$force" == "1" ]]; then
            MSYS_NO_PATHCONV=1 taskkill /PID "$pid" /T /F >/dev/null 2>&1 || true
        else
            MSYS_NO_PATHCONV=1 taskkill /PID "$pid" /T >/dev/null 2>&1 || true
        fi
    else
        if [[ "$force" == "1" ]]; then kill -KILL "$pid" 2>/dev/null || true
        else kill -TERM "$pid" 2>/dev/null || true; fi
    fi
}

_wait_pid_exit() {
    local pid="$1" i
    for ((i = 0; i < 24; i++)); do
        pid_alive "$pid" || return 0
        sleep 0.25 2>/dev/null || true
    done
    return 1
}

stop_vm_core() {
    local pid force="${1:-0}" pidf
    pid=$(vm_pid 2>/dev/null) || return 1
    pidf=$(pid_file_path)
    _terminate_pid "$pid" "$force"
    if _wait_pid_exit "$pid"; then
        rm -f "$pidf" 2>/dev/null || true
        return 0
    fi
    return 1
}

stop_vm_ui() {
    local pid pidf
    pidf=$(pid_file_path)
    if ! vm_running; then
        rm -f "$pidf" 2>/dev/null || true
        ui_msg "停止虚拟机" "当前配置方案 [$CURRENT_PROFILE] 没有正在运行的 QEMU 进程。"
        return 0
    fi
    pid=$(vm_pid 2>/dev/null || true)
    ui_yesno "停止虚拟机" "将向 QEMU 进程 PID $pid 发送终止信号。\n\n请先尽量在客户机内正常关机；强制结束可能丢失未写入的数据。\n\n继续？" || return 1
    if stop_vm_core 0; then
        ui_msg "已停止" "虚拟机已停止。"
        return 0
    fi
    if ui_yesno "强制结束" "进程在等待后仍未退出。\n\n是否强制结束？未保存的数据可能丢失。"; then
        if stop_vm_core 1; then
            ui_msg "已停止" "已强制结束虚拟机进程。"
        else
            ui_msg "停止失败" "无法结束进程 PID $pid。请在任务管理器中手动结束 qemu-system 进程。"
        fi
    fi
    return 0
}

start_vm_ui() {
    local mode qbin preview
    if vm_running; then
        ui_msg "虚拟机已在运行" "配置方案 [$CURRENT_PROFILE] 正在运行。\n$(connection_info_text)"
        return 0
    fi
    qbin=$(resolve_qemu_bin "$TARGET_ARCH")
    if ! command_available "$qbin"; then
        ui_msg "缺少 QEMU" "找不到 $qbin。\n\n$(install_hint)"
        return 1
    fi
    if [[ "$START_BACKGROUND" == "1" ]]; then mode="background"; else mode="foreground"; fi
    if ! build_cmd "$mode"; then
        ui_msg "无法启动：配置有问题" "$BUILD_ERROR"
        return 1
    fi
    if ! command_available "${CMD[0]}"; then
        ui_msg "缺少 QEMU" "找不到 ${CMD[0]}。\n\n$(install_hint)"
        return 1
    fi
    if [[ -z "$HDA" && -z "$CDROM" && -z "$KERNEL" ]]; then
        ui_yesno "没有启动介质" "当前没有主磁盘、ISO 或内核文件，虚拟机可能只会进入固件/网络启动。\n\n仍要启动？" || return 0
    fi
    if [[ "$TARGET_ARCH" == "aarch64" && "$UEFI_ENABLED" == "off" ]]; then
        ui_yesno "ARM64 未启用 UEFI" "aarch64 的 virt 主板通常需要 UEFI 固件或 -kernel 才能启动。\n\n仍要启动？" || return 0
    fi
    preview=$(printf '配置方案: %s\n架构: %s  主板: %s\nCPU: %s  vCPU: %s  内存: %s MiB\n加速器: %s  显卡: %s\n显示: %s\n网络: %s\nUEFI: %s\n启动方式: %s' \
        "$CURRENT_PROFILE" "$TARGET_ARCH" "$MACHINE" "$CPU" "$SMP" "$MEM" "$RESOLVED_ACCEL" "$RESOLVED_GPU" \
        "$(display_endpoint_text)" "$NET_MODE" "$([[ $UEFI_ACTIVE == 1 ]] && printf '启用' || printf '关闭')" "$mode")
    [[ -n "$BUILD_WARNING" ]] && preview+=$'\n\n'"注意: $BUILD_WARNING"
    preview+=$'\n\n'"$(redact_command "${CMD[@]}" | cut -c1-240)"
    if ! ui_yesno "确认启动" "$preview" "yes"; then
        return 0
    fi
    if [[ "$mode" == "background" ]]; then
        if launch_background_core; then
            ui_msg "后台启动成功" "PID: $BG_STARTED_PID\n$(connection_info_text)\n\n$( [[ -n "$BUILD_WARNING" ]] && printf '注意: %s\n' "$BUILD_WARNING" )日志会持续追加到: $(vm_log_path)"
            return 0
        fi
        ui_msg "后台启动失败" "QEMU 未能启动，请检查日志末尾：\n$(vm_log_path)\n\n$(tail -n 8 "$(vm_log_path)" 2>/dev/null || true)"
        return 1
    fi
    run_foreground_core
    return 0
}

start_vm_cli() {
    local mode="$1" logfile
    if vm_running; then
        printf '方案 %s 已在运行（PID %s），不会重复启动。\n' "$CURRENT_PROFILE" "$(vm_pid 2>/dev/null || printf '?')"
        connection_info_text; printf '\n'
        return 0
    fi
    build_cmd "$mode" || { printf '配置错误: %s\n' "$BUILD_ERROR" >&2; return "${BUILD_ERROR_CODE:-$EXIT_INVALID_PARAM}"; }
    if ! command_available "${CMD[0]}"; then
        printf '找不到 QEMU：%s\n%s\n' "${CMD[0]}" "$(install_hint)" >&2
        return "$EXIT_MISS_DEPEND"
    fi
    if [[ -n "$BUILD_WARNING" ]]; then printf '注意: %s\n' "$BUILD_WARNING" >&2; fi
    if [[ "$mode" == "background" ]]; then
        if launch_background_core; then
            printf '已在后台启动：%s（PID %s）\n' "$CURRENT_PROFILE" "$BG_STARTED_PID"
            connection_info_text; printf '\n'
            return 0
        fi
        printf '后台启动失败，日志：%s\n' "$(vm_log_path)" >&2
        tail -n 12 "$(vm_log_path)" 2>/dev/null >&2 || true
        return "$EXIT_QEMU_FAIL"
    fi
    logfile=$(vm_log_path)
    _log_start_header "$logfile" "foreground"
    exec "${CMD[@]}"
}

# ---------------------------------------------------------------------------
# 安装提示、环境自检
# ---------------------------------------------------------------------------

install_hint() {
    local osid="" hint=""
    case "$OS_KIND" in
        termux)
            hint='pkg update && pkg install dialog qemu-utils qemu-system-x86-64-headless qemu-system-aarch64-headless'
            ;;
        linux)
            if [[ -r /etc/os-release ]]; then
                osid=$(. /etc/os-release 2>/dev/null; printf '%s %s' "${ID:-}" "${ID_LIKE:-}")
            fi
            case "$osid" in
                *debian*|*ubuntu*|*linuxmint*|*pop*)
                    hint='sudo apt update && sudo apt install -y qemu-system-x86 qemu-system-arm qemu-utils dialog' ;;
                *fedora*|*rhel*|*centos*)
                    hint='sudo dnf install -y qemu-system-x86 qemu-system-aarch64 qemu-img dialog' ;;
                *arch*|*manjaro*|*endeavouros*)
                    hint='sudo pacman -S --needed qemu-full qemu-img dialog' ;;
                *suse*)
                    hint='sudo zypper install -y qemu-x86 qemu-arm qemu-tools dialog' ;;
                *)
                    hint='请用发行版包管理器安装 QEMU system 模拟器（x86_64/aarch64）、qemu-img；dialog 可选。' ;;
            esac
            ;;
        macos)
            hint='brew install qemu dialog'
            ;;
        windows)
            hint=$'winget install --id SoftwareFreedomConservancy.QEMU -e\nwinget install --id Git.Git -e   # 已安装 Git for Windows 则跳过'
            ;;
        *)
            hint='请安装 QEMU system 模拟器和 qemu-img。'
            ;;
    esac
    printf '%s' "$hint"
}

environment_core_ok() {
    local img
    img=$(qemu_img_bin 2>/dev/null || true)
    [[ -n "$img" ]] || return 1
    command_available "$(resolve_qemu_bin x86_64)" || command_available "$(resolve_qemu_bin aarch64)"
}

generate_env_report() {
    local arch path img fw_x86_n=0 fw_arm_n=0 f
    local -a x86fw=() armfw=()
    discover_firmware
    printf '%s v%s 环境自检\n' "$APP_NAME" "$APP_VERSION"
    printf '%s\n' '--------------------------------------------------------------'
    printf '平台: %s    宿主架构: %s    Shell: %s\n' "$OS_LABEL" "$HOST_ARCH" "$BASH_VERSION"
    printf '界面工具: %s\n\n' "$(ui_tool_name)"
    printf 'QEMU 模拟器:\n'
    for arch in x86_64 aarch64 i386 riscv64 arm ppc64; do
        path=$(resolve_qemu_bin "$arch")
        if command_available "$path"; then printf '  [OK]   qemu-system-%s -> %s\n' "$arch" "$path"
        else printf '  [--]   qemu-system-%s 未找到\n' "$arch"; fi
    done
    img=$(qemu_img_bin 2>/dev/null || true)
    if [[ -n "$img" ]]; then printf '  [OK]   qemu-img -> %s\n' "$img"
    else printf '  [--]   qemu-img 未找到\n'; fi
    printf '\n固件目录 (%s 个):\n' "${#FW_DIRS[@]}"
    for f in "${FW_DIRS[@]}"; do printf '  %s\n' "$f"; done
    while IFS= read -r f; do [[ -n "$f" ]] && x86fw+=("$f"); done < <(_fw_list_role x86_64 code)
    while IFS= read -r f; do [[ -n "$f" ]] && armfw+=("$f"); done < <(_fw_list_role aarch64 code)
    fw_x86_n=${#x86fw[@]}; fw_arm_n=${#armfw[@]}
    printf '\nUEFI 固件:\n'
    printf '  x86_64: 找到 %s 份 CODE\n' "$fw_x86_n"
    for ((arch = 0; arch < ${#x86fw[@]} && arch < 3; arch++)); do printf '    - %s\n' "${x86fw[$arch]}"; done
    printf '  aarch64: 找到 %s 份 CODE\n' "$fw_arm_n"
    for ((arch = 0; arch < ${#armfw[@]} && arch < 3; arch++)); do printf '    - %s\n' "${armfw[$arch]}"; done
    printf '\n当前配置方案: %s\n' "$CURRENT_PROFILE"
    printf '  方案目录: %s\n  运行日志: %s\n' "$PROFILE_DIR" "$(vm_log_path)"
    printf '\n安装/修复建议:\n%s\n' "$(install_hint)"
    if environment_core_ok; then
        printf '\n结论: 核心组件可用。\n'
    else
        printf '\n结论: 缺少 QEMU 运行组件（至少需要 qemu-img 和一个 qemu-system-*）。\n'
    fi
}

env_check_ui() {
    local file
    file="$RUNTIME_DIR/env-report.txt"
    mkdir -p "$RUNTIME_DIR" 2>/dev/null || true
    generate_env_report > "$file" 2>/dev/null || true
    ui_textbox "环境自检" "$file"
}

http_get_to() {
    local url="$1" out="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 8 --max-time 20 "$url" -o "$out" 2>/dev/null
        return $?
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 20 -O "$out" "$url" 2>/dev/null
        return $?
    fi
    return 127
}

check_update_ui() {
    local tmpdir remote_file remote self backup tmp_script
    if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
        ui_msg "检查更新" "需要 curl 或 wget 才能检查更新。"
        return 1
    fi
    tmpdir="$RUNTIME_DIR/update"
    mkdir -p "$tmpdir" 2>/dev/null || true
    remote_file="$tmpdir/version"
    if ! http_get_to "$REMOTE_VERSION_URL" "$remote_file"; then
        ui_msg "检查更新" "无法连接 GitHub，已跳过更新检查。\n\n$REMOTE_VERSION_URL"
        return 1
    fi
    remote=$(tr -d '\r\n ' < "$remote_file" 2>/dev/null || true)
    if [[ ! "$remote" =~ ^[0-9]{12}$ ]]; then
        ui_msg "检查更新" "远程 version 文件格式异常：$remote"
        return 1
    fi
    if (( 10#$remote <= 10#$LOCAL_VERSION )); then
        ui_msg "检查更新" "当前已是最新版本。\n\n本地版本: $APP_VERSION (build $LOCAL_VERSION)\n远程 build: $remote"
        return 0
    fi
    if ! ui_yesno "发现新版本" "本地: $APP_VERSION (build $LOCAL_VERSION)\n远程: build $remote\n\n是否下载并更新？旧脚本会备份为 *.bak.$LOCAL_VERSION。\n更新脚本将是远程官方版本，可能会覆盖本地自定义修改。" "yes"; then
        return 0
    fi
    self="${QEMU_MANAGER_SELF:-$0}"
    backup="$self.bak.$LOCAL_VERSION"
    tmp_script="$tmpdir/termux-qemu-tool.sh"
    if ! cp "$self" "$backup" 2>/dev/null; then
        ui_msg "更新失败" "无法备份旧脚本到：$backup"
        return 1
    fi
    if ! http_get_to "$REMOTE_SCRIPT_URL" "$tmp_script" || [[ ! -s "$tmp_script" ]]; then
        ui_msg "更新失败" "下载新脚本失败或文件为空，已保留旧版本。"
        return 1
    fi
    if ! cat "$tmp_script" > "$self" 2>/dev/null; then
        ui_msg "更新失败" "无法写入脚本：$self\n\n请检查文件权限，或手动替换。备份位于：$backup"
        return 1
    fi
    chmod +x "$self" 2>/dev/null || true
    ui_msg "更新完成" "已更新到 build $remote。\n备份：$backup\n\n重新进入管理器后生效。"
    if ui_yesno "立即重启" "是否立即重新启动管理器？" "yes"; then
        exec bash "$self"
    fi
    return 0
}
