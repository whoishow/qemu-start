# ---------------------------------------------------------------------------
# 配置方案、新建向导、工具与主菜单
# ---------------------------------------------------------------------------

load_profile_ui() {
    local -a names=() items=()
    local i f sel
    while IFS= read -r f; do [[ -n "$f" ]] && names+=("$f"); done < <(list_profile_names)
    if (( ${#names[@]} == 0 )); then
        ui_msg "切换配置方案" "还没有已保存的配置方案。\n\n可以使用 [另存为] 保存当前配置，或通过 [新建虚拟机向导] 创建一个。"
        return 1
    fi
    for ((i = 0; i < ${#names[@]}; i++)); do
        local mark=""
        [[ "${names[$i]}" == "$CURRENT_PROFILE" ]] && mark=" *当前*"
        items+=("P$i" "${names[$i]}${mark}  ·  $(profile_meta "${names[$i]}")")
    done
    items+=("BACK" "返回")
    if ! ui_menu "切换配置方案" "当前内存中的修改如果没有保存，切换后会丢失。" "${items[@]}"; then return 1; fi
    sel="$UI_RESULT"
    [[ "$sel" == "BACK" ]] && return 1
    i="${sel#P}"
    if load_named_profile "${names[$i]}"; then
        ui_msg "已加载方案" "当前配置方案: $CURRENT_PROFILE\n架构: $TARGET_ARCH / $MACHINE  内存: $MEM MiB  vCPU: $SMP\n显示: $(display_endpoint_text)"
    else
        ui_msg "加载失败" "无法读取配置方案：${names[$i]}"
    fi
}

save_profile_ui() {
    local as_new="${1:-0}" default_name name launcher_path launcher_note
    default_name="$CURRENT_PROFILE"
    (( as_new == 1 )) && default_name="${CURRENT_PROFILE}-copy"
    ui_input "保存配置方案" "输入方案名称（字母、数字、点、下划线、连字符，最长 64 个字符）。\n方案保存在: $PROFILE_DIR" "$default_name" || return 1
    name="$UI_RESULT"
    if ! valid_profile_name "$name"; then
        ui_msg "名称无效" "方案名称必须由字母或数字开头，只能包含字母、数字和 . _ -，最长 64 个字符。"
        return 1
    fi
    if [[ "$name" != "$CURRENT_PROFILE" || "$as_new" == "1" ]] && profile_exists "$name"; then
        if ! ui_yesno "方案已存在" "配置方案 [$name] 已存在。\n\n覆盖它？" ; then return 1; fi
    fi
    CURRENT_PROFILE="$name"
    if ! save_profile_file "$name"; then
        ui_msg "保存失败" "无法写入配置方案：$(profile_file_path "$name")\n\n请检查目录权限。"
        return 1
    fi
    launcher_path="$CONF_DIR/$name.sh"
    if export_launcher_to "$launcher_path"; then
        launcher_note="已同时生成独立启动脚本：$launcher_path"
    else
        launcher_note="配置已保存，但独立启动脚本未生成：$BUILD_ERROR"
    fi
    ui_msg "保存成功" "配置方案已保存：$name\n$launcher_note"
}

delete_profile_ui() {
    local -a names=() items=()
    local i f sel name
    while IFS= read -r f; do [[ -n "$f" ]] && names+=("$f"); done < <(list_profile_names)
    if (( ${#names[@]} == 0 )); then ui_msg "删除配置方案" "没有可删除的配置方案。"; return 1; fi
    for ((i = 0; i < ${#names[@]}; i++)); do items+=("P$i" "${names[$i]}  ·  $(profile_meta "${names[$i]}")"); done
    items+=("BACK" "返回")
    if ! ui_menu "删除配置方案" "只会删除方案配置文件，不会删除磁盘、ISO 或已导出的 .sh 脚本。" "${items[@]}"; then return 1; fi
    sel="$UI_RESULT"; [[ "$sel" == BACK ]] && return 1
    i="${sel#P}"; name="${names[$i]}"
    if [[ "$name" == "$CURRENT_PROFILE" ]]; then
        ui_msg "无法删除当前方案" "不能删除正在使用的方案 [$name]。\n请先切换到另一个方案，再删除它。"
        return 1
    fi
    if ! ui_yesno "确认删除" "确定删除配置方案 [$name]？\n\n文件：$(profile_file_path "$name")\n此操作不可撤销。"; then return 1; fi
    if rm -f -- "$(profile_file_path "$name")" 2>/dev/null; then ui_msg "已删除" "配置方案 [$name] 已删除。\n导出的启动脚本（如果存在）没有被删除。"; else ui_msg "删除失败" "无法删除：$(profile_file_path "$name")"; fi
}

import_legacy_ui() {
    local -a files=() items=()
    local i f sel base default_name name
    while IFS= read -r f; do [[ -n "$f" ]] && files+=("$f"); done < <(list_legacy_scripts)
    if (( ${#files[@]} == 0 )); then
        ui_msg "导入旧版启动脚本" "在 $CONF_DIR 中没有找到 .sh 启动脚本。"
        return 1
    fi
    for ((i = 0; i < ${#files[@]}; i++)); do items+=("S$i" "$(basename "${files[$i]}")"); done
    items+=("BACK" "返回")
    if ! ui_menu "导入旧版启动脚本" "读取 v1 启动脚本开头的 # KEY=VALUE 注释并转换为配置方案，不会执行脚本。" "${items[@]}"; then return 1; fi
    sel="$UI_RESULT"; [[ "$sel" == BACK ]] && return 1
    i="${sel#S}"; f="${files[$i]}"
    base=$(basename "$f" .sh)
    base="${base//[^A-Za-z0-9._-]/_}"
    default_name="legacy-${base}"
    default_name="${default_name:0:64}"
    ui_input "导入为配置方案" "来源: $f\n输入新方案名称：" "$default_name" || return 1
    name="$UI_RESULT"
    if ! valid_profile_name "$name"; then ui_msg "名称无效" "方案名称不合法。"; return 1; fi
    if profile_exists "$name"; then ui_yesno "方案已存在" "配置方案 [$name] 已存在，覆盖？" || return 1; fi
    if ! import_legacy_script "$f"; then ui_msg "导入失败" "无法读取脚本：$f"; return 1; fi
    CURRENT_PROFILE="$name"
    if save_profile_file "$name"; then
        ui_msg "导入完成" "已导入为配置方案：$name\n架构: $TARGET_ARCH / $MACHINE  主盘: $(short_name "$HDA" 30)\n\n请检查固件路径、显示和网络设置。若旧版本字段不受支持，可继续手动调整。"
    else
        ui_msg "导入失败" "无法保存配置方案：$(profile_file_path "$name")"
    fi
}

export_launcher_ui() {
    local path="$CONF_DIR/$CURRENT_PROFILE.sh"
    if export_launcher_to "$path"; then
        ui_msg "导出启动脚本" "已生成独立启动脚本：\n$path\n\n无需管理器即可用 bash 运行。脚本使用前台启动命令并包含当前配置参数。"
    else
        ui_msg "导出失败" "无法生成启动脚本：$BUILD_ERROR"
    fi
}

profiles_menu() {
    local sel count=0 f
    while true; do
        count=0
        for f in "$PROFILE_DIR"/*.conf; do [[ -f "$f" ]] && count=$((count + 1)); done
        if ! ui_menu "配置方案管理" "当前方案: $CURRENT_PROFILE\n已保存方案: $count 个  |  方案目录: $PROFILE_DIR" \
            "LOAD" "切换 / 加载配置方案" \
            "SAVE" "保存当前配置方案（并导出 .sh 启动脚本）" \
            "SAVEAS" "另存为新方案" \
            "DELETE" "删除配置方案" \
            "IMPORT" "导入 v1 启动脚本为方案" \
            "EXPORT" "重新导出独立启动脚本" \
            "BACK" "返回主菜单"; then
            break
        fi
        sel="$UI_RESULT"
        case "$sel" in
            LOAD) load_profile_ui ;;
            SAVE) save_profile_ui 0 ;;
            SAVEAS) save_profile_ui 1 ;;
            DELETE) delete_profile_ui ;;
            IMPORT) import_legacy_ui ;;
            EXPORT) export_launcher_ui ;;
            BACK) break ;;
        esac
    done
}

new_vm_wizard() {
    local name w_arch w_disk_dir w_disk w_size w_iso w_mem w_cpus launcher_note
    require_qemu_img_ui || return 1
    ui_input "新建虚拟机向导 (1/6)" "为虚拟机配置方案命名（也是之后保存的文件名）。\n建议使用字母、数字和连字符。" "vm-$(date +%Y%m%d-%H%M%S 2>/dev/null || printf now)" || return 1
    name="$UI_RESULT"
    if ! valid_profile_name "$name"; then ui_msg "名称无效" "名称必须由字母或数字开头，只包含字母、数字和 . _ -，最长 64 个字符。"; return 1; fi
    if profile_exists "$name"; then ui_yesno "方案已存在" "配置方案 [$name] 已存在。\n\n继续完成向导会覆盖它。确定继续？" || return 1; fi

    if ! ui_radiolist "新建虚拟机向导 (2/6)" "选择客户机架构。通常 Windows/Linux x86 镜像选 x86_64；Termux ARM64 原生镜像选 aarch64。" \
        x86_64 "x86_64 / AMD64（推荐给大多数 Windows/Linux 镜像）" ON \
        aarch64 "aarch64 / ARM64（Termux 原生、UEFI virt）" OFF \
        i386 "i386（32 位 x86）" OFF \
        riscv64 "riscv64" OFF \
        arm "arm（32 位）" OFF \
        ppc64 "ppc64" OFF; then return 1; fi
    w_arch="$UI_RESULT"

    ui_input "新建虚拟机向导 (3/6)" "选择存放虚拟磁盘的目录（会自动创建）。" "$DEFAULT_VM_ROOT/$name" || return 1
    w_disk_dir="$UI_RESULT"
    [[ -n "$w_disk_dir" ]] || { ui_msg "向导" "目录不能为空。"; return 1; }
    if ! mkdir -p "$w_disk_dir" 2>/dev/null; then ui_msg "向导" "无法创建目录：$w_disk_dir"; return 1; fi
    w_disk="$w_disk_dir/disk.qcow2"
    if [[ -e "$w_disk" ]]; then
        if ! ui_yesno "磁盘已存在" "磁盘文件已存在：\n$w_disk\n\n是否复用它（保留其中原有数据）？\n选“否”则取消向导，不会删除文件。"; then return 1; fi
    else
        ui_input "新建虚拟机向导 (4/6)" "输入新 qcow2 磁盘的最大容量（稀疏分配，不会立即占满）。" "20G" || return 1
        w_size="$UI_RESULT"
        if ! create_disk_core "$w_disk" "$w_size" qcow2; then ui_msg "创建磁盘失败" "$DISK_ERR"; return 1; fi
    fi

    w_iso=""
    if ui_yesno "新建虚拟机向导 (5/6)" "是否选择一个 ISO 安装镜像？\n（可以稍后在 [存储与启动] 中再添加）"; then
        if ui_pick_file "选择安装 ISO" "$w_disk_dir"; then w_iso="$UI_RESULT"; fi
    fi

    ui_input "新建虚拟机向导 (6/6)" "输入内存大小（MiB）。" "2048" || return 1
    w_mem="$UI_RESULT"
    if ! valid_uint "$w_mem" || (( 10#$w_mem < 16 || 10#$w_mem > 4194304 )); then ui_msg "内存无效" "请输入 16–4194304 之间的整数（MiB）。"; return 1; fi
    ui_input "新建虚拟机向导 (6/6)" "输入 vCPU 总数（1–255）。" "2" || return 1
    w_cpus="$UI_RESULT"
    if ! valid_uint "$w_cpus" || (( 10#$w_cpus < 1 || 10#$w_cpus > 255 )); then ui_msg "vCPU 无效" "请输入 1–255 之间的整数。"; return 1; fi

    reset_defaults
    CURRENT_PROFILE="$name"
    apply_arch_defaults "$w_arch"
    HDA="$w_disk"; CDROM="$w_iso"; MEM="$((10#$w_mem))"
    SMP="$((10#$w_cpus))"; SMP_SOCKETS="1"; SMP_THREADS="1"; SMP_CORES="$((10#$w_cpus))"; SMP_MAX="0"
    START_BACKGROUND="1"
    if ! save_profile_file "$name"; then
        ui_msg "向导" "无法保存配置方案：$(profile_file_path "$name")"
        return 1
    fi
    if export_launcher_to "$CONF_DIR/$name.sh"; then launcher_note="已导出启动脚本：$CONF_DIR/$name.sh"; else launcher_note="启动脚本未生成：$BUILD_ERROR"; fi
    if ui_yesno "虚拟机向导完成" "配置方案: $name\n架构: $TARGET_ARCH / $MACHINE\n主盘: $HDA\nISO: ${CDROM:-无}\n内存: $MEM MiB  |  vCPU: $SMP\n默认启动方式: 后台（VNC）\n\n$launcher_note\n\n现在启动虚拟机？" "yes"; then
        start_vm_ui
    fi
}

view_log_file() {
    local file="$1" title="$2"
    if [[ ! -f "$file" ]]; then ui_msg "$title" "还没有日志文件：\n$file\n\n启动一次虚拟机后再查看。"; return 1; fi
    ui_textbox "$title" "$file"
}

preview_command_ui() {
    local file="$RUNTIME_DIR/command-preview.txt" fg bg warning
    file="$RUNTIME_DIR/command-preview.txt"
    mkdir -p "$RUNTIME_DIR" 2>/dev/null || true
    if ! build_cmd foreground; then ui_msg "命令预览" "$BUILD_ERROR"; return 1; fi
    fg=$(redact_command "${CMD[@]}"); warning="$BUILD_WARNING"
    if ! build_cmd background; then ui_msg "命令预览" "$BUILD_ERROR"; return 1; fi
    bg=$(redact_command "${CMD[@]}")
    {
        printf '前台启动命令（密码已隐藏）:\n%s\n\n' "$fg"
        printf '后台启动命令（密码已隐藏；含串口文件和 pidfile 参数）:\n%s\n\n' "$bg"
        [[ -n "$warning" ]] && printf '注意: %s\n\n' "$warning"
        printf '说明:\n- 这是只读预览，实际启动前还会再次校验 QEMU 可执行文件和固件。\n- 以上密码已替换为 ***；日志中同样会隐藏密码。\n'
    } > "$file" 2>/dev/null || true
    ui_textbox "启动命令预览（密码已隐藏）" "$file"
}

about_ui() {
    ui_msg "关于 $APP_NAME" "$APP_NAME v$APP_VERSION (build $LOCAL_VERSION)\n\n跨平台 QEMU 图形化虚拟机管理器\n支持 Termux、Linux、macOS 与 Windows (Git Bash)\n\n界面: $(ui_tool_name)  |  平台: $OS_LABEL / $HOST_ARCH\n\n项目主页:\nhttps://github.com/whoishow/qemu-start\n\n提示:\n- 管理器覆盖常用 QEMU 工作流；未做专门 UI 的少数高级选项可通过 [高级] → [额外 QEMU 原始参数] 传入。\n- “所有 QEMU 功能”无法穷尽 QEMU 每个版本和编译选项；可移植启动参数见 README。\n- 请定期备份磁盘和配置方案。"
}

tools_menu() {
    local sel
    while true; do
        if ! ui_menu "工具与环境" "日志: $(vm_log_path)\n配置目录: $PROFILE_DIR\n启动脚本目录: $CONF_DIR" \
            "ENV" "环境自检与安装建议" \
            "DISKTOOLS" "磁盘工具箱（信息/检查/修复/扩容/转换）" \
            "CMD" "预览当前前台与后台启动命令（密码隐藏）" \
            "LOG" "查看运行日志" \
            "SERIAL" "查看串口日志" \
            "UPDATE" "检查 GitHub 更新" \
            "ABOUT" "关于工具" \
            "BACK" "返回主菜单"; then
            break
        fi
        sel="$UI_RESULT"
        case "$sel" in
            ENV) env_check_ui ;;
            DISKTOOLS) disk_tools_menu ;;
            CMD) preview_command_ui ;;
            LOG) view_log_file "$(vm_log_path)" "运行日志 · $CURRENT_PROFILE" ;;
            SERIAL) view_log_file "$(serial_log_path)" "串口日志 · $CURRENT_PROFILE" ;;
            UPDATE) check_update_ui ;;
            ABOUT) about_ui ;;
            BACK) break ;;
        esac
    done
}

main_status_text() {
    local disk cd launch
    disk=$(short_name "$HDA" 24)
    cd=$(short_name "$CDROM" 24)
    [[ "$START_BACKGROUND" == "1" ]] && launch="后台" || launch="前台"
    printf '配置: %s  |  状态: %s\n' "$CURRENT_PROFILE" "$(vm_status_label)"
    printf '架构: %s / %s  |  CPU: %s × %s  |  内存: %s MiB  |  加速: %s\n' "$TARGET_ARCH" "$MACHINE" "$CPU" "$SMP" "$MEM" "$ACCEL"
    printf '磁盘: %s  |  ISO: %s  |  网络: %s  |  启动: %s\n' "$disk" "$cd" "$NET_MODE" "$launch"
    printf '显示: %s  |  UEFI: %s  |  修改后请在 [配置方案] 保存\n' "$(display_endpoint_text)" "$UEFI_ENABLED"
}

main_menu() {
    local sel run_label
    while true; do
        if vm_running; then run_label="▶ 启动虚拟机（当前运行中，可查看连接信息）"; else run_label="▶ 启动虚拟机（当前默认: $([[ $START_BACKGROUND == 1 ]] && printf '后台' || printf '前台')）"; fi
        if ! ui_menu "QEMU 虚拟机管理器  ·  $CURRENT_PROFILE" "$(main_status_text)" \
            "RUN" "$run_label" \
            "STOP" "■ 停止虚拟机" \
            "NEW" "＋ 新建虚拟机向导 (qcow2 + ISO + 内存/CPU)" \
            "PROFILES" "配置方案：保存 / 切换 / 导入旧脚本 / 导出" \
            "STORAGE" "存储、启动与快照：磁盘 / ISO / UEFI / 快照" \
            "HARDWARE" "处理器、内存与加速：架构 / 主板 / CPU / 内存" \
            "DISPLAY" "显卡、显示与音频：VNC / SPICE / 显卡 / 声卡" \
            "NETWORK" "网络与端口转发：user / tap / bridge / socket" \
            "ADVANCED" "高级：9p 共享 / 串口 / 内核直启 / 原始参数" \
            "TOOLS" "工具：环境自检 / 磁盘工具箱 / 日志 / 更新" \
            "EXIT" "退出管理器"; then
            break
        fi
        sel="$UI_RESULT"
        case "$sel" in
            RUN) start_vm_ui ;;
            STOP) stop_vm_ui ;;
            NEW) new_vm_wizard ;;
            PROFILES) profiles_menu ;;
            STORAGE) storage_menu ;;
            HARDWARE) hardware_menu ;;
            DISPLAY) display_menu ;;
            NETWORK) network_setting_menu ;;
            ADVANCED) advanced_menu ;;
            TOOLS) tools_menu ;;
            EXIT) break ;;
        esac
    done
    _ui_clear
    return 0
}
