# ---------------------------------------------------------------------------
# 虚拟磁盘与 qcow2 快照工具
# ---------------------------------------------------------------------------

require_qemu_img_ui() {
    if qemu_img_bin >/dev/null 2>&1; then return 0; fi
    ui_msg "缺少 qemu-img" "找不到 qemu-img，无法管理磁盘镜像。\n\n$(install_hint)"
    return 1
}

# 直接调用 qemu-img 创建磁盘；结果放入 DISK_ERR。
DISK_ERR=""
create_disk_core() {
    local path="$1" size="$2" format="$3" qimg tmp out rc
    DISK_ERR=""
    valid_size "$size" || { DISK_ERR="容量格式错误（示例：20G）"; return 1; }
    case "$format" in qcow2|raw|vmdk|vhdx|vdi|qcow|qed) ;; *) DISK_ERR="不支持的格式：$format"; return 1 ;; esac
    qimg=$(qemu_img_bin 2>/dev/null) || { DISK_ERR="找不到 qemu-img"; return 1; }
    mkdir -p "$(dirname "$path")" 2>/dev/null || { DISK_ERR="无法创建目录：$(dirname "$path")"; return 1; }
    tmp="$path.new.$$"
    rm -f "$tmp" 2>/dev/null || true
    out=$("$qimg" create -f "$format" "$tmp" "$size" 2>&1)
    rc=$?
    if (( rc != 0 )); then
        rm -f "$tmp" 2>/dev/null || true
        DISK_ERR="$out"
        return 1
    fi
    if ! mv -f -- "$tmp" "$path" 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null || true
        DISK_ERR="无法写入目标文件：$path"
        return 1
    fi
    return 0
}

# create_disk_interactive [1=设为主盘 | 0=仅创建]
create_disk_interactive() {
    local set_main="${1:-1}" path size format msg
    local default_path="$DEFAULT_VM_ROOT/${CURRENT_PROFILE}-data.qcow2"
    (( set_main == 0 )) && default_path="$DEFAULT_VM_ROOT/${CURRENT_PROFILE}-extra-$(date +%s 2>/dev/null || printf x).qcow2"
    require_qemu_img_ui || return 1
    ui_input "新建虚拟磁盘" "输入新磁盘文件的完整路径（建议放在 \$HOME/qemu 等本地目录）。" "$default_path" || return 1
    path="$UI_RESULT"
    [[ -n "$path" ]] || { ui_msg "新建磁盘" "路径不能为空。"; return 1; }
    if [[ -d "$path" ]]; then ui_msg "新建磁盘" "不能把目录当作磁盘文件：$path"; return 1; fi
    if [[ -e "$path" ]]; then
        ui_yesno "目标已存在" "文件已存在：\n$path\n\n继续会在创建成功后替换它，原有数据会丢失。确定覆盖？" || return 1
    fi
    ui_input "磁盘容量" "输入容量，例如 10G、20G、512M。只支持整数加 K/M/G/T/P 单位。" "20G" || return 1
    size="$UI_RESULT"
    if ! valid_size "$size"; then ui_msg "容量无效" "容量格式错误：$size\n示例：20G"; return 1; fi
    if ! ui_radiolist "磁盘格式" "qcow2 支持快照与精简置备；raw 性能最直接；其余格式用于兼容其他虚拟化平台。" \
        qcow2 "qcow2（推荐，支持快照）" ON \
        raw "raw（原始镜像）" OFF \
        vmdk "VMDK（VMware）" OFF \
        vhdx "VHDX（Hyper-V）" OFF \
        vdi "VDI（VirtualBox）" OFF; then
        return 1
    fi
    format="$UI_RESULT"
    if create_disk_core "$path" "$size" "$format"; then
        if (( set_main == 1 )); then
            HDA="$path"
            msg="已创建并设为主磁盘：\n$path\n格式: $format  容量上限: $size"
        else
            msg="已创建磁盘：\n$path\n格式: $format  容量上限: $size"
        fi
        ui_msg "创建成功" "$msg"
        return 0
    fi
    ui_msg "创建失败" "$DISK_ERR"
    return 1
}

snapshot_menu() {
    local qimg sel sn out rc file
    require_qemu_img_ui || return 1
    if [[ -z "$HDA" || ! -f "$HDA" ]]; then
        ui_msg "快照管理" "请先在 [存储与启动] 中选择一个 qcow2 主磁盘。"
        return 1
    fi
    if [[ "$HDA" != *.qcow2 && "$HDA" != *.QCOW2 ]]; then
        ui_msg "快照管理" "内部快照只支持 qcow2 格式的磁盘。\n\n当前主盘：$HDA"
        return 1
    fi
    qimg=$(qemu_img_bin 2>/dev/null) || return 1
    while true; do
        if ! ui_menu "快照管理 · $(basename "$HDA")" "内部快照保存在 qcow2 文件内。\n创建、恢复或删除快照前请先停止虚拟机。" \
            "LIST" "查看快照列表" \
            "CREATE" "创建快照" \
            "APPLY" "恢复到快照（覆盖当前磁盘状态）" \
            "DEL" "删除快照" \
            "BACK" "返回"; then
            break
        fi
        sel="$UI_RESULT"
        case "$sel" in
            BACK) break ;;
            LIST)
                out=$("$qimg" snapshot -l "$HDA" 2>&1); rc=$?
                file="$RUNTIME_DIR/snapshots.txt"
                printf '%s\n' "$out" > "$file" 2>/dev/null || true
                if (( rc != 0 )); then ui_msg "读取快照失败" "$out"; else ui_textbox "快照列表" "$file"; fi
                ;;
            CREATE|APPLY|DEL)
                if vm_running; then ui_msg "虚拟机正在运行" "请先停止虚拟机，再执行快照操作，以免损坏磁盘。"; continue; fi
                case "$sel" in
                    CREATE) ui_input "创建快照" "输入快照名称（不能为空，避免使用逗号）。" "snap_$(date +%s 2>/dev/null || printf now)" || continue ;;
                    APPLY) ui_input "恢复快照" "输入要恢复的快照名称。当前磁盘状态会被快照内容覆盖。" "" || continue ;;
                    DEL) ui_input "删除快照" "输入要删除的快照名称。" "" || continue ;;
                esac
                sn="$UI_RESULT"
                [[ -n "$sn" ]] || continue
                [[ "$sn" == *,* ]] && { ui_msg "快照名称" "快照名称不能包含逗号。"; continue; }
                case "$sel" in
                    CREATE)
                        if out=$("$qimg" snapshot -c "$sn" "$HDA" 2>&1); then ui_msg "创建成功" "快照已创建：$sn"
                        else ui_msg "创建失败" "$out"; fi ;;
                    APPLY)
                        if ! ui_yesno "确认恢复" "恢复快照 [$sn] 会覆盖当前磁盘状态。\n\n建议先创建当前状态的新快照。继续？"; then continue; fi
                        if out=$("$qimg" snapshot -a "$sn" "$HDA" 2>&1); then ui_msg "恢复成功" "已恢复快照：$sn"
                        else ui_msg "恢复失败" "$out"; fi ;;
                    DEL)
                        if ! ui_yesno "确认删除" "确定删除快照 [$sn]？该操作不可撤销。"; then continue; fi
                        if out=$("$qimg" snapshot -d "$sn" "$HDA" 2>&1); then ui_msg "删除成功" "已删除快照：$sn"
                        else ui_msg "删除失败" "$out"; fi ;;
                esac
                ;;
        esac
    done
}

_extra_disk_menu() {
    local -a items=()
    local i sel fp
    while true; do
        items=()
        for ((i = 0; i < ${#EXTRA_DISKS[@]}; i++)); do
            items+=("D$i" "$(basename "${EXTRA_DISKS[$i]}")")
        done
        items+=("ADD" "添加附加磁盘" "CLEAR" "清空全部附加磁盘" "BACK" "返回")
        if ! ui_menu "附加磁盘 (${#EXTRA_DISKS[@]})" "附加磁盘使用与主盘相同的接口/格式设置：$DISK_IF / $DISK_FORMAT\n点击磁盘可将其移除。" "${items[@]}"; then break; fi
        sel="$UI_RESULT"
        case "$sel" in
            BACK) break ;;
            ADD)
                ui_pick_file "选择附加磁盘镜像" || continue
                fp="$UI_RESULT"
                [[ "$fp" == "$HDA" ]] && { ui_msg "附加磁盘" "主磁盘不能重复作为附加磁盘。"; continue; }
                local dup=0 d
                for d in "${EXTRA_DISKS[@]}"; do [[ "$d" == "$fp" ]] && dup=1; done
                (( dup == 1 )) && { ui_msg "附加磁盘" "该磁盘已在列表中。"; continue; }
                EXTRA_DISKS+=("$fp")
                ;;
            CLEAR)
                if (( ${#EXTRA_DISKS[@]} == 0 )); then ui_msg "附加磁盘" "列表已经是空的。"; continue; fi
                if ui_yesno "清空附加磁盘" "从配置中移除全部 ${#EXTRA_DISKS[@]} 个附加磁盘？\n磁盘文件本身不会被删除。"; then EXTRA_DISKS=(); fi
                ;;
            D*)
                i="${sel#D}"
                if ui_yesno "移除附加磁盘" "从配置中移除 [$(basename "${EXTRA_DISKS[$i]}")]？\n磁盘文件本身不会被删除。"; then
                    unset "EXTRA_DISKS[$i]"
                    EXTRA_DISKS=("${EXTRA_DISKS[@]}")
                fi
                ;;
        esac
    done
}

disk_tools_menu() {
    local sel target out rc file qimg path size newpath tmp
    require_qemu_img_ui || return 1
    target="$HDA"
    qimg=$(qemu_img_bin 2>/dev/null) || return 1
    while true; do
        if ! ui_menu "磁盘工具箱" "目标磁盘: ${target:-未选择（操作时选择）}" \
            "INFO" "查看镜像信息" \
            "CHECK" "检查镜像完整性" \
            "REPAIR" "修复泄漏（qemu-img check -r leaks）" \
            "RESIZE" "调整磁盘容量" \
            "CONVERT" "转换为 qcow2（复制/压缩整理）" \
            "CREATE" "新建独立磁盘（不设为主盘）" \
            "BACK" "返回"; then
            break
        fi
        sel="$UI_RESULT"
        [[ "$sel" == "BACK" ]] && break
        if [[ "$sel" == "CREATE" ]]; then create_disk_interactive 0; continue; fi
        if [[ -z "$target" || ! -f "$target" ]]; then
            if [[ -n "$target" ]]; then ui_msg "磁盘工具箱" "目标文件不存在：$target"; target=""; fi
            ui_pick_file "选择要操作的磁盘镜像" || continue
            target="$UI_RESULT"
        fi
        case "$sel" in
            INFO)
                out=$("$qimg" info "$target" 2>&1); file="$RUNTIME_DIR/disk-info.txt"
                printf '%s\n' "$out" > "$file" 2>/dev/null || true
                ui_textbox "镜像信息 · $(basename "$target")" "$file"
                ;;
            CHECK)
                out=$("$qimg" check "$target" 2>&1); rc=$?
                file="$RUNTIME_DIR/disk-check.txt"
                printf '%s\n' "$out" > "$file" 2>/dev/null || true
                ui_textbox "检查结果（退出码 $rc）" "$file"
                ;;
            REPAIR)
                if vm_running; then ui_msg "虚拟机正在运行" "请先停止虚拟机，再修复磁盘。"; continue; fi
                if ! ui_yesno "修复磁盘泄漏" "将对 $target 执行只修复泄漏的检查：\nqemu-img check -r leaks\n\n建议先备份镜像。继续？"; then continue; fi
                out=$("$qimg" check -r leaks "$target" 2>&1); rc=$?
                file="$RUNTIME_DIR/disk-repair.txt"
                printf '%s\n' "$out" > "$file" 2>/dev/null || true
                ui_textbox "修复结果（退出码 $rc）" "$file"
                ;;
            RESIZE)
                if vm_running; then ui_msg "虚拟机正在运行" "请先停止虚拟机，再调整容量。"; continue; fi
                ui_input "调整磁盘容量" "当前文件：$target\n输入新容量（例如 40G）。缩小容量可能导致数据丢失。" "" || continue
                size="$UI_RESULT"
                if ! valid_size "$size"; then ui_msg "容量无效" "容量格式错误：$size"; continue; fi
                out=$("$qimg" resize "$target" "$size" 2>&1); rc=$?
                if (( rc == 0 )); then ui_msg "调整成功" "磁盘新容量：$size"
                else
                    if ui_yesno "调整失败" "常规调整失败：\n$out\n\n是否允许收缩（--shrink）后重试？\n收缩可能丢失数据，请确认已备份。" ; then
                        out=$("$qimg" resize --shrink "$target" "$size" 2>&1); rc=$?
                        if (( rc == 0 )); then ui_msg "调整成功" "磁盘新容量：$size"
                        else ui_msg "调整失败" "$out"; fi
                    fi
                fi
                ;;
            CONVERT)
                if vm_running; then ui_msg "虚拟机正在运行" "请先停止虚拟机，再转换磁盘。"; continue; fi
                newpath="${target%.*}-converted.qcow2"
                ui_input "转换磁盘" "把镜像复制为新的 qcow2 文件（不改动源文件）。\n输入输出路径。" "$newpath" || continue
                newpath="$UI_RESULT"
                [[ -n "$newpath" ]] || continue
                [[ "$newpath" == "$target" ]] && { ui_msg "转换磁盘" "输出路径不能与源文件相同。"; continue; }
                if [[ -e "$newpath" ]]; then
                    ui_yesno "输出文件已存在" "输出文件已存在，成功后会被替换：\n$newpath\n\n继续？" || continue
                fi
                mkdir -p "$(dirname "$newpath")" 2>/dev/null || true
                tmp="$newpath.new.$$"
                out=$("$qimg" convert -O qcow2 "$target" "$tmp" 2>&1); rc=$?
                if (( rc == 0 )) && mv -f -- "$tmp" "$newpath"; then
                    ui_msg "转换成功" "已生成 qcow2 镜像：\n$newpath"
                else
                    rm -f "$tmp" 2>/dev/null || true
                    ui_msg "转换失败" "$out"
                fi
                ;;
        esac
    done
}
