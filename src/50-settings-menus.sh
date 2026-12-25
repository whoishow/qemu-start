# ---------------------------------------------------------------------------
# 设置界面：硬件、存储/固件、显示、网络、高级
# ---------------------------------------------------------------------------

short_name() {
    local b="$1" max="${2:-24}"
    if [[ -z "$b" ]]; then printf '未选择'; return; fi
    b="${b##*/}"; b="${b##*\\}"
    if (( ${#b} > max )); then printf '%s…' "${b:0:$((max - 1))}"; else printf '%s' "$b"; fi
}

choose_bool_setting() {
    local var="$1" title="$2" prompt="$3" on_text="$4" off_text="$5" on_state="OFF" off_state="OFF"
    if [[ "${!var}" == "1" ]]; then on_state="ON"; else off_state="ON"; fi
    ui_radiolist "$title" "$prompt" "1" "$on_text" "$on_state" "0" "$off_text" "$off_state" || return 1
    printf -v "$var" '%s' "$UI_RESULT"
    return 0
}

# ---------------------------------------------------------------------------
# 架构与硬件
# ---------------------------------------------------------------------------

apply_arch_defaults() {
    local arch="$1"
    TARGET_ARCH="$arch"
    CPU="auto"; ACCEL="auto"; GPU="auto"
    UEFI_ENABLED="auto"; FW_CODE=""; FW_VARS=""
    BOOT_ORDER="auto"; BOOT_MENU="0"
    SOUND_DEV="none"; AUDIO_DRIVER="none"
    RNG_ENABLED="0"; BALLOON_ENABLED="0"
    RTC_BASE="utc"; QEMU_BIN=""
    KERNEL=""; INITRD=""; APPEND=""; DTB=""
    case "$arch" in
        x86_64|i386)
            MACHINE="pc"; NIC_MODEL="virtio-net-pci"; USB_ENABLED="1"; USB_KBD="1"; USB_TABLET="1" ;;
        aarch64)
            MACHINE="virt"; NIC_MODEL="virtio-net-pci"; USB_ENABLED="1"; USB_KBD="1"; USB_TABLET="1" ;;
        riscv64|arm)
            MACHINE="virt"; NIC_MODEL="virtio-net-pci"; USB_ENABLED="1"; USB_KBD="1"; USB_TABLET="1" ;;
        ppc64)
            MACHINE="pseries"; NIC_MODEL="virtio-net-pci"; USB_ENABLED="1"; USB_KBD="1"; USB_TABLET="1" ;;
        *)
            MACHINE="virt"; NIC_MODEL="virtio-net-pci"; USB_ENABLED="0"; USB_KBD="0"; USB_TABLET="0" ;;
    esac
    if ! is_x86_pc_machine; then
        [[ "$DISK_IF" == "ide" ]] && DISK_IF="virtio"
        FLOPPY=""
    fi
}

choose_arch_ui() {
    local sel old="$TARGET_ARCH" known=0 value
    local -a items=(
        x86_64 "x86_64 / AMD64（PC、Windows/Linux 常用）" OFF
        aarch64 "aarch64 / ARM64（Termux 原生、UEFI virt）" OFF
        i386 "i386（32 位 x86）" OFF
        riscv64 "riscv64（virt）" OFF
        arm "arm（32 位 virt）" OFF
        ppc64 "ppc64（pseries）" OFF
    )
    for ((i = 1; i < ${#items[@]}; i += 3)); do
        if [[ "${items[$i]}" == "$old" ]]; then items[$((i + 1))]="ON"; known=1; fi
    done
    if (( known == 0 )); then items+=("CURRENT" "保留当前自定义架构：$old" "ON"); fi
    items+=("CUSTOM" "自定义架构名（高级，手动配置主板/设备）" "OFF")
    if ! ui_radiolist "选择客户机架构" "切换架构会重置与架构相关的硬件参数（主板、CPU、显卡、网卡、UEFI、加速、内核）。\n主磁盘、ISO 和内存/CPU 数量保持不变。" "${items[@]}"; then return 1; fi
    sel="$UI_RESULT"
    case "$sel" in
        CURRENT) return 0 ;;
        CUSTOM)
            ui_input "自定义架构" "输入 qemu-system-<架构> 的后缀，例如 mips64el、loongarch64。" "$old" || return 1
            value="$UI_RESULT"
            [[ "$value" =~ ^[A-Za-z0-9_]+$ ]] || { ui_msg "自定义架构" "架构名只能包含字母、数字、下划线。"; return 1; }
            sel="$value"
            ;;
    esac
    if [[ "$sel" == "$old" ]]; then return 0; fi
    apply_arch_defaults "$sel"
    if [[ "$sel" != "x86_64" && "$sel" != "aarch64" && "$sel" != "i386" && "$sel" != "riscv64" && "$sel" != "arm" && "$sel" != "ppc64" ]]; then
        ui_msg "架构已切换" "已切换到自定义架构 $sel。\n请继续在 [主板] 中指定 machine，并检查显卡、网卡、USB、加速器是否适用于该架构。UEFI 将保持关闭（模式 off 才能跳过固件检查）。"
    else
        ui_msg "架构已切换" "已切换到 $sel；已自动设置主板 $MACHINE、显卡 auto、网卡 $NIC_MODEL。\n磁盘和资源数量未改变。"
    fi
}

choose_machine_ui() {
    local -a tags=() descs=() vals=() items=()
    local i sel value state custom_value
    case "$TARGET_ARCH" in
        x86_64|i386)
            tags=(pc q35); vals=(pc q35); descs=("i440fx / Legacy BIOS（兼容性优先）" "q35 / 现代芯片组（UEFI 需要它）") ;;
        aarch64)
            tags=(virt virt3 virt2 sbsa); vals=(virt "virt,gic-version=3" "virt,gic-version=2" "sbsa-ref")
            descs=("virt（推荐，自动 GIC）" "virt + GICv3" "virt + GICv2" "sbsa-ref（服务器参考板，固件另配）") ;;
        ppc64)
            tags=(pseries powernv); vals=(pseries powernv); descs=("pseries（推荐）" "powernv（裸机模拟）") ;;
        riscv64|arm)
            tags=(virt); vals=(virt); descs=("virt（推荐）") ;;
        *)
            tags=(virt); vals=(virt); descs=("virt（请确认适用于当前架构）") ;;
    esac
    for ((i = 0; i < ${#tags[@]}; i++)); do
        state="OFF"; [[ "${vals[$i]}" == "$MACHINE" ]] && state="ON"
        items+=("${tags[$i]}" "${descs[$i]}" "$state")
    done
    local known=0
    for value in "${vals[@]}"; do [[ "$value" == "$MACHINE" ]] && known=1; done
    (( known == 0 )) && items+=("CURRENT" "保留当前自定义主板：$MACHINE" "ON")
    items+=("CUSTOM" "手动输入 -M 参数（高级）" "OFF")
    if ! ui_radiolist "选择主板 (machine)" "架构: $TARGET_ARCH\n当前: $MACHINE" "${items[@]}"; then return 1; fi
    sel="$UI_RESULT"
    case "$sel" in
        CURRENT) return 0 ;;
        CUSTOM)
            ui_input "自定义 machine" "输入 -M 参数，例如 pc-i440fx-8.2 或 virt,gic-version=3。" "$MACHINE" || return 1
            custom_value="$UI_RESULT"
            [[ -n "$custom_value" && ! "$custom_value" =~ [[:space:]] ]] || { ui_msg "主板" "machine 不能为空或包含空格。"; return 1; }
            MACHINE="$custom_value"
            ;;
        *)
            for ((i = 0; i < ${#tags[@]}; i++)); do
                if [[ "${tags[$i]}" == "$sel" ]]; then MACHINE="${vals[$i]}"; break; fi
            done
            ;;
    esac
    if [[ ( "$TARGET_ARCH" == "x86_64" || "$TARGET_ARCH" == "i386" ) && "$UEFI_ENABLED" == "on" && "$MACHINE" != q35* ]]; then
        ui_msg "提示" "当前 UEFI 模式为 on，但主板不是 q35。\n请在 [UEFI 固件] 中关闭 UEFI，或改选 q35 主板；否则启动前会报错。"
    fi
}

choose_accel_ui() {
    local sel cur="$ACCEL" known=0
    local -a items=(
        auto "自动（Linux KVM / macOS HVF；Windows 探测 WHPX 是否真正可用，否则 TCG）" OFF
        tcg "TCG 纯软件模拟（兼容性最好）" OFF
        kvm "KVM（Linux，需要 /dev/kvm 和匹配架构）" OFF
        whpx "WHPX（Windows Hypervisor Platform）" OFF
        hvf "HVF（macOS Hypervisor.framework）" OFF
    )
    for ((i = 1; i < ${#items[@]}; i += 3)); do
        if [[ "${items[$i]}" == "$cur" ]]; then items[$((i + 1))]="ON"; known=1; fi
    done
    (( known == 0 )) && items+=("CURRENT" "保留当前：$cur" "ON")
    items+=("CUSTOM" "其他加速器名（如 xen、hax）" "OFF")
    if ! ui_radiolist "加速器" "宿主: $OS_LABEL / $HOST_ARCH\n当前: $ACCEL\n不匹配的组合会在启动时由 QEMU 报错；跨架构通常只能用 TCG。" "${items[@]}"; then return 1; fi
    sel="$UI_RESULT"
    case "$sel" in
        CURRENT) return 0 ;;
        CUSTOM) ui_input "自定义加速器" "输入 QEMU -accel 名称。" "$cur" || return 1; sel="$UI_RESULT" ;;
    esac
    [[ "$sel" =~ ^[A-Za-z0-9_-]+$ ]] || { ui_msg "加速器" "名称不合法。"; return 1; }
    ACCEL="$sel"
}

choose_cpu_ui() {
    local sel cur="$CPU" known=0
    local -a items=(
        auto "auto（KVM/HVF 用 host，其余用 max）" OFF
        max "max（TCG 下暴露全部模拟特性）" OFF
        host "host（透传宿主 CPU，仅 KVM/HVF 等）" OFF
        qemu64 "qemu64（x86 通用基线）" OFF
        cortex-a76 "cortex-a76（ARM64）" OFF
        cortex-a72 "cortex-a72（ARM64）" OFF
        neoverse-n1 "neoverse-n1（ARM64 服务器）" OFF
    )
    for ((i = 1; i < ${#items[@]}; i += 3)); do
        if [[ "${items[$i]}" == "$cur" ]]; then items[$((i + 1))]="ON"; known=1; fi
    done
    (( known == 0 )) && items+=("CURRENT" "保留当前：$cur" "ON")
    items+=("CUSTOM" "自定义 CPU 型号 / 特性串" "OFF")
    if ! ui_radiolist "虚拟 CPU 型号" "当前架构: $TARGET_ARCH，加速器设置: $ACCEL\nCPU 型号必须与架构和加速器匹配。" "${items[@]}"; then return 1; fi
    sel="$UI_RESULT"
    case "$sel" in
        CURRENT) return 0 ;;
        CUSTOM) ui_input "自定义 CPU" "输入 -cpu 参数，例如 max,pmu=off 或 host,+vmx。" "$cur" || return 1; sel="$UI_RESULT" ;;
    esac
    [[ -n "$sel" && ! "$sel" =~ [[:space:]] ]] || { ui_msg "CPU" "CPU 型号不能为空或包含空格。"; return 1; }
    CPU="$sel"
}

choose_topology_ui() {
    local cpus sockets cores threads maxcpus denom
    ui_input "CPU 拓扑 (1/5)" "vCPU 总数（1–255）。当前: $SMP" "$SMP" || return 1
    cpus="$UI_RESULT"
    valid_uint "$cpus" && (( 10#$cpus >= 1 && 10#$cpus <= 255 )) || { ui_msg "拓扑无效" "vCPU 总数必须是 1–255。"; return 1; }
    ui_input "CPU 拓扑 (2/5)" "插槽数 (sockets)，通常为 1。" "$SMP_SOCKETS" || return 1
    sockets="$UI_RESULT"
    valid_uint "$sockets" && (( 10#$sockets >= 1 && 10#$sockets <= 255 )) || { ui_msg "拓扑无效" "插槽数必须 ≥ 1。"; return 1; }
    ui_input "CPU 拓扑 (3/5)" "每核线程数 (threads)，通常为 1；SMT 可选 2。" "$SMP_THREADS" || return 1
    threads="$UI_RESULT"
    valid_uint "$threads" && (( 10#$threads >= 1 && 10#$threads <= 255 )) || { ui_msg "拓扑无效" "每核线程数必须 ≥ 1。"; return 1; }
    ui_input "CPU 拓扑 (4/5)" "每插槽核心数 (cores)。输入 0 表示自动：总数 ÷ 插槽 ÷ 线程。" "$SMP_CORES" || return 1
    cores="$UI_RESULT"
    valid_uint "$cores" || { ui_msg "拓扑无效" "核心数必须是整数。"; return 1; }
    if (( 10#$cores == 0 )); then
        denom=$((10#$sockets * 10#$threads))
        if (( 10#$cpus % denom != 0 )); then
            ui_msg "拓扑无效" "vCPU 总数 ${cpus} 不能被 插槽 ${sockets} × 线程 ${threads} 整除。\n请调整参数，或直接填写每插槽核心数。"
            return 1
        fi
        cores=$((10#$cpus / denom))
    fi
    ui_input "CPU 拓扑 (5/5)" "最大热插拔 vCPU 数。输入 0 关闭；非零时必须 ≥ vCPU 总数。" "$SMP_MAX" || return 1
    maxcpus="$UI_RESULT"
    valid_uint "$maxcpus" || { ui_msg "拓扑无效" "最大 vCPU 必须是整数。"; return 1; }
    if (( 10#$cores < 1 || 10#$sockets * 10#$cores * 10#$threads != 10#$cpus )); then
        ui_msg "拓扑无效" "插槽 ${sockets} × 核心 ${cores} × 线程 ${threads} ≠ vCPU ${cpus}。"
        return 1
    fi
    if (( 10#$maxcpus > 0 && (10#$maxcpus < 10#$cpus || 10#$maxcpus > 255) )); then
        ui_msg "拓扑无效" "最大 vCPU 必须为 0 或介于 vCPU 总数与 255 之间。"; return 1
    fi
    SMP="$cpus"; SMP_SOCKETS="$sockets"; SMP_CORES="$cores"; SMP_THREADS="$threads"; SMP_MAX="$maxcpus"
    ui_msg "拓扑已更新" "vCPU: $SMP\n插槽: $SMP_SOCKETS  每插槽核心: $SMP_CORES  每核线程: $SMP_THREADS\n最大热插拔: $([[ "$SMP_MAX" == "0" ]] && printf '关闭' || printf '%s' "$SMP_MAX")"
}

choose_memory_ui() {
    ui_input "分配内存" "输入内存大小（MiB，16–4194304）。\n建议给宿主系统和 Termux 留足内存。" "$MEM" || return 1
    if ! valid_uint "$UI_RESULT" || (( 10#$UI_RESULT < 16 || 10#$UI_RESULT > 4194304 )); then
        ui_msg "内存无效" "请输入 16–4194304 之间的整数（MiB）。"
        return 1
    fi
    MEM="$((10#$UI_RESULT))"
}

choose_rtc_ui() {
    local state_utc="OFF" state_local="OFF"
    [[ "$RTC_BASE" == "utc" ]] && state_utc="ON" || state_local="ON"
    if ui_radiolist "RTC 时钟基准" "仅对 x86 客户机生效。\n- utc: Linux 常用\n- localtime: Windows 客户机常用" "utc" "UTC（推荐 Linux）" "$state_utc" "localtime" "本地时间（推荐 Windows 客户机）" "$state_local"; then
        RTC_BASE="$UI_RESULT"
    else
        return 1
    fi
}

hardware_menu() {
    local sel
    while true; do
        if ! ui_menu "硬件与加速" "架构: $TARGET_ARCH  |  主板: $MACHINE  |  CPU: $CPU\nvCPU: $SMP (插槽 $SMP_SOCKETS / 核心 $SMP_CORES / 线程 $SMP_THREADS)  |  内存: $MEM MiB\n加速器: $ACCEL  |  内存气球: $([[ $BALLOON_ENABLED == 1 ]] && printf 开 || printf 关)  |  USB: $([[ $USB_ENABLED == 1 ]] && printf 开 || printf 关)  |  RTC: $RTC_BASE" \
            "ARCH" "客户机架构" \
            "MACHINE" "主板类型" \
            "CPU" "CPU 型号" \
            "TOPO" "CPU 拓扑 / 热插拔 vCPU / 线程 / 插槽" \
            "MEM" "分配内存 (RAM)" \
            "ACCEL" "硬件加速器（auto/TCG/KVM/WHPX/HVF）" \
            "BALLOON" "内存气球设备（virtio-balloon）" \
            "USB" "USB 控制器与键鼠输入设备" \
            "RTC" "RTC 时钟基准（UTC / 本地时间）" \
            "BACK" "返回主菜单"; then
            break
        fi
        sel="$UI_RESULT"
        case "$sel" in
            ARCH) choose_arch_ui ;;
            MACHINE) choose_machine_ui ;;
            CPU) choose_cpu_ui ;;
            TOPO) choose_topology_ui ;;
            MEM) choose_memory_ui ;;
            ACCEL) choose_accel_ui ;;
            BALLOON) choose_bool_setting BALLOON_ENABLED "内存气球" "virtio-balloon 允许客户机与 QEMU 协调回收内存，部分客户机需要安装驱动。\n是否启用？" "启用 virtio-balloon-pci" "关闭" || true ;;
            USB)
                if choose_bool_setting USB_ENABLED "USB 设备" "关闭后不添加 qemu-xhci 控制器和任何 USB 输入设备。\n是否启用 USB？" "启用 qemu-xhci 控制器" "关闭 USB" ; then
                    if [[ "$USB_ENABLED" == "1" ]]; then
                        choose_bool_setting USB_KBD "USB 键盘" "是否添加 usb-kbd 键盘设备？" "添加 usb-kbd" "不添加" || true
                        choose_bool_setting USB_TABLET "USB 数位板" "usb-tablet 提供鼠标绝对坐标（VNC/图形界面推荐）。\n是否添加？" "添加 usb-tablet" "不添加" || true
                    fi
                fi
                ;;
            RTC) choose_rtc_ui ;;
            BACK) break ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# 存储、启动与 UEFI
# ---------------------------------------------------------------------------

_choose_optional_file_ui() {
    local var="$1" title="$2" desc="$3" sel
    while true; do
        if ! ui_menu "$title" "当前: ${!var:-未选择}\n$desc" \
            "SELECT" "选择文件..." \
            "CLEAR" "清除（不使用）" \
            "BACK" "返回"; then
            return 1
        fi
        sel="$UI_RESULT"
        case "$sel" in
            SELECT)
                ui_pick_file "$title" || continue
                printf -v "$var" '%s' "$UI_RESULT"
                return 0
                ;;
            CLEAR) printf -v "$var" ''; return 0 ;;
            BACK) return 1 ;;
        esac
    done
}

choose_disk_if_ui() {
    local cur="$DISK_IF" sel state
    local -a tags=(virtio scsi) descs=("virtio（推荐，客户机需驱动）" "SCSI（virtio-scsi-pci + scsi-hd/scsi-cd）") items=()
    if is_x86_pc_machine; then
        tags=(virtio ide scsi); descs=("virtio（推荐，客户机需驱动）" "IDE（仅 x86 pc/q35，兼容旧系统）" "SCSI（virtio-scsi-pci + scsi-hd/scsi-cd）")
    fi
    [[ "$cur" == "ide" ]] && ! is_x86_pc_machine && cur="virtio"
    for ((i = 0; i < ${#tags[@]}; i++)); do
        state="OFF"; [[ "${tags[$i]}" == "$cur" ]] && state="ON"
        items+=("${tags[$i]}" "${descs[$i]}" "$state")
    done
    if ui_radiolist "磁盘接口" "适用于主磁盘与全部附加磁盘。\nvirtio 性能最佳；IDE 仅 x86 的 pc/q35 可用；SCSI 会自动添加 virtio-scsi-pci 控制器（scsi-hd / scsi-cd）。" "${items[@]}"; then
        DISK_IF="$UI_RESULT"
    fi
}

choose_disk_format_ui() {
    local sel cur="$DISK_FORMAT" i value state
    local -a tags=(auto qcow2 raw vmdk vhdx vdi) descs=("自动探测（推荐）" "qcow2" "raw（原始镜像）" "VMDK（VMware）" "VHDX（Hyper-V）" "VDI（VirtualBox）") items=()
    for ((i = 0; i < ${#tags[@]}; i++)); do
        state="OFF"; [[ "${tags[$i]}" == "$cur" ]] && state="ON"
        items+=("${tags[$i]}" "${descs[$i]}" "$state")
    done
    if ui_radiolist "磁盘格式" "显式指定主磁盘和附加磁盘的 format 参数；auto 让 QEMU 根据格式探测。\n请确保与实际镜像格式一致。" "${items[@]}"; then
        DISK_FORMAT="$UI_RESULT"
    fi
}

choose_boot_ui() {
    ui_input "启动顺序" "输入 QEMU -boot order 字符串：\n  a=软盘 b=硬盘 c=光驱 d=网络 n=网络启动；auto=有 ISO 时 dc，否则 c。\n示例：c、cd、dc、cn。仅 x86 客户机生效。" "$BOOT_ORDER" || return 1
    local order="$UI_RESULT"
    if [[ ! "$order" =~ ^(auto|[a-dn]+)$ ]]; then
        ui_msg "启动顺序" "只允许 auto 或由 a/b/c/d/n 组成的字符串。"
        return 1
    fi
    BOOT_ORDER="$order"
    choose_bool_setting BOOT_MENU "启动菜单" "在启动时显示固件/QEMU 启动设备选择菜单（-boot menu=on）？" "显示启动菜单" "不显示" || true
}

firmware_summary_text() {
    local code="自动检测" vars="自动匹配"
    [[ -n "$FW_CODE" ]] && code="$(short_name "$FW_CODE" 34)"
    [[ -n "$FW_VARS" ]] && vars="$(short_name "$FW_VARS" 34)"
    printf 'UEFI 模式: %s\nCODE: %s\nVARS: %s' "$UEFI_ENABLED" "$code" "$vars"
}

choose_uefi_mode_ui() {
    local sel state_auto="OFF" state_on="OFF" state_off="OFF"
    case "$UEFI_ENABLED" in auto) state_auto="ON" ;; on) state_on="ON" ;; off) state_off="ON" ;; esac
    if ui_radiolist "UEFI 模式" "auto: aarch64 固定启用；x86_64 的 q35 在找到固件时启用，否则回退 Legacy BIOS。\non: 强制启用（x86 需要 q35）。\noff: 关闭 UEFI，忽略 CODE/VARS。" \
        auto "auto（自动）" "$state_auto" on "on（强制启用）" "$state_on" off "off（关闭）" "$state_off"; then
        UEFI_ENABLED="$UI_RESULT"
        if [[ "$UEFI_ENABLED" == "on" && "$TARGET_ARCH" == "x86_64" && "$MACHINE" != q35* ]]; then
            ui_msg "UEFI 提示" "当前主板是 $MACHINE，x86 UEFI 需要 q35。\n请到 [主板] 改为 q35，否则启动前会报错。"
        fi
    fi
}

_pick_fw_file_ui() {
    local role="$1" var="$2" title arch="$TARGET_ARCH" f sel idx
    local -a files=() items=()
    if [[ "$role" == "code" ]]; then title="选择 UEFI CODE 固件"; else title="选择 UEFI VARS 固件"; fi
    while IFS= read -r f; do [[ -n "$f" ]] && files+=("$f"); done < <(_fw_list_role "$arch" "$role")
    items+=("AUTO" "自动检测 / 清除手动指定")
    for ((idx = 0; idx < ${#files[@]}; idx++)); do items+=("F$idx" "${files[$idx]}"); done
    items+=("CUSTOM" "手动输入固件路径")
    if ! ui_menu "$title" "架构: $arch\n当前手动值: ${!var:-自动}\n发现 ${#files[@]} 份匹配的 $role 固件。" "${items[@]}"; then return 1; fi
    sel="$UI_RESULT"
    case "$sel" in
        AUTO) printf -v "$var" ''; ui_msg "$title" "已设为自动检测。" ;;
        CUSTOM)
            ui_input "$title" "输入固件的完整路径。" "${!var:-}"
            (( $? == 0 )) || return 1
            if [[ -z "$UI_RESULT" ]]; then
                printf -v "$var" ''
                return 0
            fi
            if [[ ! -f "$UI_RESULT" ]]; then ui_msg "固件" "文件不存在：$UI_RESULT"; return 1; fi
            printf -v "$var" '%s' "$UI_RESULT"
            ;;
        F*)
            idx="${sel#F}"
            printf -v "$var" '%s' "${files[$idx]}"
            ;;
    esac
    if [[ "$var" == "FW_CODE" && -z "$FW_VARS" ]]; then
        ui_msg "固件 CODE 已选择" "VARS 未指定，启动时会尝试按文件名自动匹配；\n如果没有合适的 VARS，也可以在这里选 [从模板复制独立 VARS]。"
    fi
    return 0
}

create_vars_file_ui() {
    local arch="$TARGET_ARCH" template="" f dest default_dest tmp sel i
    local -a files=() items=() vals=()
    discover_firmware
    if auto_firmware_pair "$arch" && [[ -n "$AUTO_FW_VARS" ]]; then
        template="$AUTO_FW_VARS"
    else
        while IFS= read -r f; do [[ -n "$f" ]] && files+=("$f"); done < <(_fw_list_role "$arch" "vars")
        if (( ${#files[@]} > 0 )); then
            # 优先使用同目录、同系列模板；否则让用户选择。
            for ((i = 0; i < ${#files[@]}; i++)); do items+=("T$i" "${files[$i]}"); done
            items+=("AUTO" "使用第一份模板")
            if ! ui_menu "选择 VARS 模板" "未找到成对固件，请选择用于复制的 VARS 模板。" "${items[@]}"; then return 1; fi
            sel="$UI_RESULT"
            if [[ "$sel" == AUTO ]]; then template="${files[0]}"
            else template="${files[${sel#T}]}"; fi
        fi
    fi
    if [[ -z "$template" || ! -f "$template" ]]; then
        ui_msg "创建 VARS" "未找到可用的 VARS 模板文件，请先安装 UEFI 固件包。\n\n$(install_hint)"
        return 1
    fi
    default_dest="$DEFAULT_VM_ROOT/${CURRENT_PROFILE}.vars.fd"
    if [[ -n "$HDA" && "$HDA" == *.qcow2 ]]; then default_dest="${HDA%.qcow2}.vars.fd"; fi
    ui_input "创建独立 VARS" "将从模板复制一份独立 NVRAM 变量文件，用于保存启动项等 UEFI 设置。\n模板: $template\n输入目标路径：" "$default_dest" || return 1
    dest="$UI_RESULT"
    [[ -n "$dest" ]] || return 1
    if [[ "$dest" == "$template" ]]; then ui_msg "创建 VARS" "目标不能与模板相同。"; return 1; fi
    if [[ -e "$dest" ]] && ! ui_yesno "文件已存在" "目标已存在：\n$dest\n\n覆盖这份 VARS 会清除其中的 UEFI 变量。继续？"; then return 1; fi
    mkdir -p "$(dirname "$dest")" 2>/dev/null || { ui_msg "创建 VARS" "无法创建目录：$(dirname "$dest")"; return 1; }
    tmp="$dest.new.$$"
    if cp -- "$template" "$tmp" 2>/dev/null && mv -f -- "$tmp" "$dest" 2>/dev/null; then
        FW_VARS="$dest"
        UEFI_ENABLED="auto"
        ui_msg "创建成功" "已创建独立 VARS 并设为当前变量文件：\n$dest\n来源模板: $template"
    else
        rm -f "$tmp" 2>/dev/null || true
        ui_msg "创建失败" "无法复制模板到：$dest"
        return 1
    fi
}

firmware_menu() {
    local sel
    while true; do
        if ! ui_menu "UEFI 固件与 NVRAM" "$(firmware_summary_text)" \
            "MODE" "UEFI 模式：auto / on / off" \
            "CODE" "选择 UEFI CODE 固件（或恢复自动检测）" \
            "VARS" "选择 UEFI VARS 变量文件（或恢复自动匹配）" \
            "CREATE" "从模板复制独立 VARS（持久化 UEFI 设置）" \
            "RESET" "全部恢复自动检测" \
            "BACK" "返回"; then
            break
        fi
        sel="$UI_RESULT"
        case "$sel" in
            MODE) choose_uefi_mode_ui ;;
            CODE) _pick_fw_file_ui code FW_CODE ;;
            VARS) _pick_fw_file_ui vars FW_VARS ;;
            CREATE) create_vars_file_ui ;;
            RESET) UEFI_ENABLED="auto"; FW_CODE=""; FW_VARS=""; ui_msg "UEFI 固件" "已恢复为自动检测。" ;;
            BACK) break ;;
        esac
    done
}

storage_menu() {
    local sel
    while true; do
        if ! ui_menu "存储、启动与快照" "主盘: $(short_name "$HDA" 30)  |  ISO: $(short_name "$CDROM" 24)\n接口: $DISK_IF  |  格式: $DISK_FORMAT  |  启动: $BOOT_ORDER  |  UEFI: $UEFI_ENABLED\n附加磁盘: ${#EXTRA_DISKS[@]} 个  |  VARS: $(short_name "$FW_VARS" 24)  |  软盘: $(short_name "$FLOPPY" 20)" \
            "HDA" "选择 / 清除主磁盘" \
            "NEWDISK" "新建虚拟磁盘并设为主盘" \
            "EXTRA" "附加磁盘 (${#EXTRA_DISKS[@]} 个)" \
            "CDROM" "选择 / 清除安装 ISO" \
            "FLOPPY" "选择 / 清除软盘镜像" \
            "BOOT" "启动顺序与启动菜单" \
            "DISKIF" "磁盘接口 (virtio / ide / scsi)" \
            "FORMAT" "磁盘格式（auto/qcow2/raw/...）" \
            "UEFI" "UEFI 固件、VARS 与模式" \
            "SNAP" "qcow2 快照管理" \
            "BACK" "返回主菜单"; then
            break
        fi
        sel="$UI_RESULT"
        case "$sel" in
            HDA) _choose_optional_file_ui HDA "主磁盘" "选择 qcow2/raw 等镜像作为主磁盘。未选择时仍可用 ISO 或内核直接启动。" ;;
            NEWDISK) create_disk_interactive 1 ;;
            EXTRA) _extra_disk_menu ;;
            CDROM) _choose_optional_file_ui CDROM "安装 ISO" "选择光盘镜像；可留空。x86 pc/q35 使用 -cdrom，其他架构或 SCSI 模式自动改用 virtio-scsi 的 scsi-cd。" ;;
            FLOPPY) _choose_optional_file_ui FLOPPY "软盘镜像" "仅 x86 pc/q35 支持：以只读方式通过 if=floppy 挂载。" ;;
            BOOT) choose_boot_ui ;;
            DISKIF) choose_disk_if_ui ;;
            FORMAT) choose_disk_format_ui ;;
            UEFI) firmware_menu ;;
            SNAP) snapshot_menu ;;
            BACK) break ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# 显示、显卡、音频
# ---------------------------------------------------------------------------

choose_gpu_ui() {
    local sel cur="$GPU" known=0 state
    local -a tags=(auto none std cirrus-vga virtio-vga virtio-vga-gl virtio-gpu-pci ramfb bochs-display qxl-vga vmware-svga)
    local -a descs=("自动（按架构选择稳妥设备）" "不添加显卡" "std（通用 VGA，兼容性高）" "cirrus-vga（旧系统）" "virtio-vga" "virtio-vga-gl（需要 OpenGL/GL 显示）" "virtio-gpu-pci（无传统 VGA）" "ramfb（简单帧缓冲）" "bochs-display" "qxl-vga（SPICE 常用）" "vmware-svga") items=()
    for ((i = 0; i < ${#tags[@]}; i++)); do
        state="OFF"; [[ "${tags[$i]}" == "$cur" ]] && { state="ON"; known=1; }
        items+=("${tags[$i]}" "${descs[$i]}" "$state")
    done
    (( known == 0 )) && items+=("CURRENT" "保留当前自定义设备：$cur" "ON")
    items+=("CUSTOM" "手动输入 -device 设备名" "OFF")
    if ! ui_radiolist "虚拟显卡" "auto 在 x86 上通常为 std；ARM/RISC-V 为 virtio-gpu-pci。\n部分设备需要对应的客户机驱动或 QEMU 编译选项。" "${items[@]}"; then return 1; fi
    sel="$UI_RESULT"
    case "$sel" in
        CURRENT) return 0 ;;
        CUSTOM)
            ui_input "自定义显卡" "输入 -device 的设备名（可带逗号属性），不要含空格。" "$cur" || return 1
            [[ -n "$UI_RESULT" && ! "$UI_RESULT" =~ [[:space:]] ]] || { ui_msg "显卡" "设备名不能为空或包含空格。"; return 1; }
            GPU="$UI_RESULT"
            ;;
        *) GPU="$sel" ;;
    esac
}

choose_display_mode_ui() {
    local cur="$DISPLAY_MODE" i state
    local -a tags=(vnc none gtk sdl curses cocoa spice)
    local -a descs=("VNC 远程显示（无本地窗口，手机/服务器推荐）" "无图形显示（串口/网络）" "GTK 本地窗口" "SDL 本地窗口" "终端 curses 界面" "Cocoa 原生窗口（仅 macOS）" "SPICE 远程显示（需要 QEMU 编译 SPICE）") items=()
    for ((i = 0; i < ${#tags[@]}; i++)); do state="OFF"; [[ "${tags[$i]}" == "$cur" ]] && state="ON"; items+=("${tags[$i]}" "${descs[$i]}" "$state"); done
    if ui_radiolist "显示后端" "远程/无桌面环境推荐 VNC；本地桌面可选 GTK/SDL；SPICE 需要额外的客户端与 QEMU 支持。\n当前: $cur" "${items[@]}"; then
        DISPLAY_MODE="$UI_RESULT"
        if [[ "$DISPLAY_MODE" == "spice" ]]; then
            ui_msg "SPICE 提示" "已选择 SPICE。请确认 QEMU 编译了 SPICE 支持，并已安装远程客户端。\nSPICE 设置可在 [SPICE 设置] 中调整。"
        fi
    fi
}

vnc_setting_menu() {
    local sel pw
    while true; do
        if ! ui_menu "VNC 设置" "监听: $VNC_LISTEN_ADDR\n显示编号: :$VNC_DISPLAY  →  端口 $((5900 + 10#$VNC_DISPLAY))\n密码: $([[ -n "$VNC_PASSWD" ]] && printf '已设置' || printf '无')" \
            "ADDR" "监听地址（127.0.0.1 / 0.0.0.0 / 主机名）" \
            "DISP" "显示编号 0–99（VNC 端口 = 5900 + 编号）" \
            "PASS" "设置或清除 VNC 密码（最多 8 位）" \
            "BACK" "返回"; then
            break
        fi
        sel="$UI_RESULT"
        case "$sel" in
            ADDR)
                ui_input "VNC 监听地址" "127.0.0.1 仅本机可连（推荐）；0.0.0.0 允许局域网连接，请配合密码。\n支持 IPv4 或主机名。" "$VNC_LISTEN_ADDR" || continue
                if valid_bind_addr "$UI_RESULT"; then VNC_LISTEN_ADDR="$UI_RESULT"; else ui_msg "地址无效" "请输入合法的 IPv4 或主机名。"; fi
                ;;
            DISP)
                ui_input "VNC 显示编号" "输入 0–99；对应端口 5900–5999。" "$VNC_DISPLAY" || continue
                if valid_uint "$UI_RESULT" && (( 10#$UI_RESULT <= 99 )); then VNC_DISPLAY="$((10#$UI_RESULT))"; else ui_msg "编号无效" "请输入 0–99 的整数。"; fi
                ;;
            PASS)
                ui_password "VNC 密码" "输入新密码（最多 8 位，字母/数字/._-）。\n留空表示清除密码；取消则保持原密码不变。"
                (( $? == 0 )) || continue
                pw="$UI_RESULT"
                if ((${#pw} > 8)) || [[ "$pw" =~ [^A-Za-z0-9._-] ]]; then
                    ui_msg "密码无效" "VNC 密码最长 8 位，只能包含字母、数字和 . _ -。"
                else
                    VNC_PASSWD="$pw"
                    ui_msg "VNC 密码" "$([[ -n "$VNC_PASSWD" ]] && printf '密码已设置。' || printf '密码已清除。')\n密码会保存在配置方案文件中（权限 600），请妥善保管。"
                fi
                ;;
            BACK) break ;;
        esac
    done
}

spice_setting_menu() {
    local sel pw
    while true; do
        if ! ui_menu "SPICE 设置" "监听: $SPICE_LISTEN_ADDR:$SPICE_PORT\n密码: $([[ -n "$SPICE_PASSWD" ]] && printf '已设置' || printf '无')" \
            "ADDR" "监听地址（127.0.0.1 / 0.0.0.0 / 主机名）" \
            "PORT" "SPICE 端口（1–65535，默认 5930）" \
            "PASS" "设置或清除 SPICE 密码" \
            "BACK" "返回"; then
            break
        fi
        sel="$UI_RESULT"
        case "$sel" in
            ADDR)
                ui_input "SPICE 监听地址" "输入 IPv4 或主机名。" "$SPICE_LISTEN_ADDR" || continue
                if valid_bind_addr "$UI_RESULT"; then SPICE_LISTEN_ADDR="$UI_RESULT"; else ui_msg "地址无效" "请输入合法的 IPv4 或主机名。"; fi
                ;;
            PORT)
                ui_input "SPICE 端口" "输入 1–65535。" "$SPICE_PORT" || continue
                if valid_port "$UI_RESULT"; then SPICE_PORT="$((10#$UI_RESULT))"; else ui_msg "端口无效" "端口必须在 1–65535 之间。"; fi
                ;;
            PASS)
                ui_password "SPICE 密码" "输入新密码（不能包含逗号或空白）。\n留空表示清除密码；取消则保持原密码不变。"
                (( $? == 0 )) || continue
                pw="$UI_RESULT"
                if [[ "$pw" == *,* || "$pw" =~ [[:space:]] ]]; then ui_msg "密码无效" "密码不能包含逗号或空白。"
                else SPICE_PASSWD="$pw"; ui_msg "SPICE 密码" "$([[ -n "$SPICE_PASSWD" ]] && printf '密码已设置。' || printf '密码已清除。')"
                fi
                ;;
            BACK) break ;;
        esac
    done
}

choose_sound_ui() {
    local sel cur="$SOUND_DEV" known=0 i state
    local -a tags=(none ac97 hda virtio) descs=("静音（不添加声卡）" "AC97（旧系统兼容）" "Intel HDA（intel-hda + hda-duplex）" "virtio-sound-pci（较新的 virtio 声卡）") items=()
    for ((i = 0; i < ${#tags[@]}; i++)); do state="OFF"; [[ "${tags[$i]}" == "$cur" ]] && { state="ON"; known=1; }; items+=("${tags[$i]}" "${descs[$i]}" "$state"); done
    (( known == 0 )) && items+=("CURRENT" "保留当前：$cur" "ON")
    items+=("CUSTOM" "手动输入声卡设备名" "OFF")
    if ! ui_radiolist "声卡设备" "当前: $SOUND_DEV\n需要音频后端支持；Termux/无音频桌面的环境建议 none。" "${items[@]}"; then return 1; fi
    sel="$UI_RESULT"
    case "$sel" in CURRENT) return 0 ;; CUSTOM)
        ui_input "自定义声卡" "输入 -device 设备名（不要含空格）。" "$cur" || return 1
        [[ "$UI_RESULT" =~ ^[A-Za-z0-9_.-]+$ ]] || { ui_msg "声卡" "设备名不合法。"; return 1; }; SOUND_DEV="$UI_RESULT" ;;
        *) SOUND_DEV="$sel" ;;
    esac
}

choose_audio_driver_ui() {
    local sel cur="$AUDIO_DRIVER" known=0 i state
    local -a tags=(none pa pipewire alsa sdl wasapi coreaudio) descs=("none（不连接音频后端）" "PulseAudio (pa)" "PipeWire" "ALSA" "SDL" "WASAPI（Windows）" "CoreAudio（macOS）") items=()
    for ((i = 0; i < ${#tags[@]}; i++)); do state="OFF"; [[ "${tags[$i]}" == "$cur" ]] && { state="ON"; known=1; }; items+=("${tags[$i]}" "${descs[$i]}" "$state"); done
    (( known == 0 )) && items+=("CURRENT" "保留当前：$cur" "ON")
    items+=("CUSTOM" "自定义后端名" "OFF")
    if ! ui_radiolist "音频后端 (audiodev)" "选择与操作系统/环境匹配的后端。\n仅当声卡设备不是 none 时才会使用。" "${items[@]}"; then return 1; fi
    sel="$UI_RESULT"
    case "$sel" in CURRENT) return 0 ;; CUSTOM)
        ui_input "自定义音频后端" "输入 QEMU -audiodev 驱动名。" "$cur" || return 1
        [[ "$UI_RESULT" =~ ^[A-Za-z0-9_.-]+$ ]] || { ui_msg "音频后端" "名称不合法。"; return 1; }; AUDIO_DRIVER="$UI_RESULT" ;;
        *) AUDIO_DRIVER="$sel" ;;
    esac
}

choose_keyboard_ui() {
    local sel cur="$KEYBOARD" known=0 i state
    local -a tags=(en-us en-gb de fr es zh-cn) descs=("English (US)" "English (UK)" "Deutsch" "Français" "Español" "中文（zh-cn）") items=()
    for ((i = 0; i < ${#tags[@]}; i++)); do state="OFF"; [[ "${tags[$i]}" == "$cur" ]] && { state="ON"; known=1; }; items+=("${tags[$i]}" "${descs[$i]}" "$state"); done
    (( known == 0 )) && items+=("CURRENT" "保留当前：$cur" "ON")
    items+=("CUSTOM" "自定义键盘布局" "OFF")
    if ! ui_radiolist "虚拟键盘布局" "对应 QEMU -k 参数；不是客户机内部键盘布局。" "${items[@]}"; then return 1; fi
    sel="$UI_RESULT"
    case "$sel" in CURRENT) return 0 ;; CUSTOM)
        ui_input "自定义键盘布局" "输入 QEMU keymap 名称，例如 en-us。" "$cur" || return 1
        [[ "$UI_RESULT" =~ ^[A-Za-z0-9_.-]+$ ]] || { ui_msg "键盘" "布局名不合法。"; return 1; }; KEYBOARD="$UI_RESULT" ;;
        *) KEYBOARD="$sel" ;;
    esac
}

display_menu() {
    local sel
    while true; do
        if ! ui_menu "显卡、显示与音频" "显示后端: $DISPLAY_MODE  |  $(display_endpoint_text)\n显卡: $GPU  |  音频: $SOUND_DEV / $AUDIO_DRIVER  |  键盘: $KEYBOARD\n全屏: $([[ $DISPLAY_FULLSCREEN == 1 ]] && printf 开 || printf 关)  |  OpenGL: $([[ $DISPLAY_GL == 1 ]] && printf 开 || printf 关)" \
            "GPU" "虚拟显卡设备" \
            "MODE" "显示后端（VNC / none / GTK / SDL / SPICE）" \
            "VNC" "VNC 监听地址、显示编号与密码" \
            "SPICE" "SPICE 地址、端口与密码" \
            "SOUND" "声卡设备" \
            "AUDIODRV" "音频后端 (audiodev)" \
            "FULL" "GTK/SDL/Cocoa 全屏" \
            "GL" "为 GTK/SDL 启用 OpenGL" \
            "KEYBOARD" "虚拟键盘布局" \
            "BACK" "返回主菜单"; then
            break
        fi
        sel="$UI_RESULT"
        case "$sel" in
            GPU) choose_gpu_ui ;;
            MODE) choose_display_mode_ui ;;
            VNC) vnc_setting_menu ;;
            SPICE) spice_setting_menu ;;
            SOUND) choose_sound_ui ;;
            AUDIODRV) choose_audio_driver_ui ;;
            FULL) choose_bool_setting DISPLAY_FULLSCREEN "全屏显示" "仅对 GTK/SDL/Cocoa 本地窗口生效。" "全屏启动" "窗口模式" || true ;;
            GL) choose_bool_setting DISPLAY_GL "OpenGL 显示" "为 GTK/SDL 添加 gl=on；通常还需 virtio-vga-gl 等显卡。\nQEMU 未编译 OpenGL 时会启动失败。" "启用 gl=on" "关闭" || true ;;
            KEYBOARD) choose_keyboard_ui ;;
            BACK) break ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# 网络
# ---------------------------------------------------------------------------

choose_net_mode_ui() {
    local cur="$NET_MODE" i state
    local -a tags=(user tap bridge socket none) descs=("User NAT（无需 Root，内置 DHCP/端口转发）" "TAP 网卡（Linux 需权限；Windows 通常不可用）" "Linux bridge（需要 qemu-bridge-helper/权限）" "Socket 虚拟网线（监听本机端口，适合多机互联）" "不创建网卡") items=()
    for ((i = 0; i < ${#tags[@]}; i++)); do state="OFF"; [[ "${tags[$i]}" == "$cur" ]] && state="ON"; items+=("${tags[$i]}" "${descs[$i]}" "$state"); done
    if ui_radiolist "网络模式" "当前: $cur\n非 Root 的 Termux/Windows 推荐 user；tap/bridge 需要宿主网络权限。切换后请检查端口和接口名。" "${items[@]}"; then
        NET_MODE="$UI_RESULT"
        if [[ ( "$NET_MODE" == "tap" || "$NET_MODE" == "bridge" ) && "$OS_KIND" == "windows" ]]; then ui_msg "网络提示" "Windows 上 tap/bridge 网络通常不可用，建议 user 或 socket。"; fi
    fi
}

choose_nic_model_ui() {
    local sel cur="$NIC_MODEL" known=0 i state
    local -a tags=(virtio-net-pci e1000 e1000e rtl8139 vmxnet3 virtio-net-device) descs=("virtio-net-pci（推荐，需客户机驱动）" "e1000（Intel 千兆，兼容旧系统）" "e1000e" "rtl8139" "vmxnet3（VMware 驱动）" "virtio-net-device（非 PCI）") items=()
    for ((i = 0; i < ${#tags[@]}; i++)); do state="OFF"; [[ "${tags[$i]}" == "$cur" ]] && { state="ON"; known=1; }; items+=("${tags[$i]}" "${descs[$i]}" "$state"); done
    (( known == 0 )) && items+=("CURRENT" "保留当前：$cur" "ON")
    items+=("CUSTOM" "自定义网卡设备名" "OFF")
    if ! ui_radiolist "网卡型号" "当前: $NIC_MODEL\n大多数架构的 virt 主板支持 PCI 网卡；非 PCI 的 virtio-net-device 需要手动调整总线/机器。" "${items[@]}"; then return 1; fi
    sel="$UI_RESULT"
    case "$sel" in CURRENT) return 0 ;; CUSTOM)
        ui_input "自定义网卡" "输入 -device 设备名，不要包含逗号或空格。" "$cur" || return 1
        [[ "$UI_RESULT" =~ ^[A-Za-z0-9_.-]+$ ]] || { ui_msg "网卡" "设备名不合法。"; return 1; }; NIC_MODEL="$UI_RESULT" ;;
        *) NIC_MODEL="$sel" ;;
    esac
}

choose_mac_ui() {
    ui_input "网卡 MAC 地址" "输入 6 组十六进制，例如 52:54:00:12:34:56。\n留空表示由 QEMU 使用默认/自动 MAC。" "$NET_MAC" || return 1
    if [[ -z "$UI_RESULT" ]] || valid_mac "$UI_RESULT"; then NET_MAC="$UI_RESULT"; else ui_msg "MAC 无效" "MAC 地址格式应为 52:54:00:12:34:56。"; fi
}

choose_hostname_ui() {
    ui_input "DHCP 主机名" "user 模式网络会把该主机名发送给 DHCP 服务器。\n留空表示不设置；仅允许字母、数字、点和连字符。" "$NET_HOSTNAME" || return 1
    if [[ -z "$UI_RESULT" ]] || valid_hostname "$UI_RESULT"; then NET_HOSTNAME="$UI_RESULT"; else ui_msg "主机名无效" "请输入合法主机名（最长 63 字符）。"; fi
}

choose_dns_ui() {
    ui_input "客户机 DNS 地址" "输入一个 IPv4 地址，作为 QEMU user 网络的 dns= 参数（客户机看到的虚拟 DNS 地址）；留空表示不显式添加。\n注意：slirp 只支持一个 dns=，上游 DNS 由宿主网络决定。" "$NET_DNS_MAIN" || return 1
    if [[ -z "$UI_RESULT" ]] || valid_ipv4 "$UI_RESULT"; then NET_DNS_MAIN="$UI_RESULT"; else ui_msg "DNS 无效" "请输入 IPv4 地址，例如 223.5.5.5。"; fi
}

choose_ssh_forward_ui() {
    local addr port
    ui_input "SSH 转发 (1/2)" "选择主机上的绑定地址。127.0.0.1 仅本机可连（推荐）；0.0.0.0 允许局域网访问。" "$SSH_FORWARD_ADDR" || return 1
    addr="$UI_RESULT"
    valid_bind_addr "$addr" || { ui_msg "SSH 转发" "绑定地址不合法。"; return 1; }
    ui_input "SSH 转发 (2/2)" "主机端口（1–65535）；输入 0 关闭 SSH 转发。\n映射到客户机 22 端口。" "$SSH_FORWARD_PORT" || return 1
    port="$UI_RESULT"
    if [[ "$port" == "0" ]] || valid_port "$port"; then
        SSH_FORWARD_ADDR="$addr"; SSH_FORWARD_PORT="$((10#$port))"
    else
        ui_msg "SSH 转发" "端口必须是 0 或 1–65535。"
    fi
}

choose_extra_hostfwd_ui() {
    ui_input "额外端口转发" "输入一个或多个 hostfwd 规则，用逗号分隔（不要带 hostfwd= 前缀）。\n示例: tcp:127.0.0.1:8080-:80,udp:127.0.0.1:5353-:53\n留空表示清除。" "$NET_EXTRA_HOSTFWD" || return 1
    if valid_hostfwd_list "$UI_RESULT"; then NET_EXTRA_HOSTFWD="$UI_RESULT"; else ui_msg "转发规则无效" "格式示例：tcp:127.0.0.1:8080-:80,udp:127.0.0.1:5353-:53"; fi
}

choose_tap_if_ui() {
    ui_input "TAP 接口名" "Linux 上已存在或可创建的 tap 接口（1–15 字符），例如 tap0。" "$TAP_IF" || return 1
    if [[ "$UI_RESULT" =~ ^[A-Za-z0-9_.-]{1,15}$ ]]; then TAP_IF="$UI_RESULT"; else ui_msg "TAP 接口" "接口名不合法（1–15 个字母、数字或 _ . -）。"; fi
}

choose_bridge_ui() {
    ui_input "网桥名" "Linux bridge 网桥接口名（1–15 字符），例如 br0。" "$BRIDGE_NAME" || return 1
    if [[ "$UI_RESULT" =~ ^[A-Za-z0-9_.-]{1,15}$ ]]; then BRIDGE_NAME="$UI_RESULT"; else ui_msg "网桥" "网桥名不合法（1–15 个字母、数字或 _ . -）。"; fi
}

choose_socket_port_ui() {
    ui_input "Socket 网络监听端口" "socket 模式在 127.0.0.1 上监听此端口（1–65535）。" "$SOCKET_NET_PORT" || return 1
    if valid_port "$UI_RESULT"; then SOCKET_NET_PORT="$((10#$UI_RESULT))"; else ui_msg "端口无效" "端口必须在 1–65535 之间。"; fi
}

network_setting_menu() {
    local sel count=0 item
    while true; do
        count=0
        if [[ -n "$NET_EXTRA_HOSTFWD" ]]; then IFS=',' read -r -a _fwds_count <<< "$NET_EXTRA_HOSTFWD"; count=${#_fwds_count[@]}; fi
        if ! ui_menu "网络与端口转发" "模式: $NET_MODE  |  网卡: $NIC_MODEL  |  MAC: ${NET_MAC:-自动}\nuser 模式: 主机名 ${NET_HOSTNAME:-未设}  |  DNS ${NET_DNS_MAIN:-自动}\nSSH: ${SSH_FORWARD_ADDR}:${SSH_FORWARD_PORT}→客户机:22  |  额外转发 $count 条\nTAP: $TAP_IF  |  网桥: $BRIDGE_NAME  |  Socket 端口: $SOCKET_NET_PORT" \
            "MODE" "网络模式（user / tap / bridge / socket / none）" \
            "NIC" "网卡型号" \
            "MAC" "MAC 地址（留空=自动）" \
            "HOSTNAME" "DHCP 主机名" \
            "DNS" "客户机 DNS 地址（单个 IPv4，dns=）" \
            "SSH" "SSH 主机端口转发（0=关闭）" \
            "EXTRA" "额外 hostfwd 端口转发规则" \
            "TAP" "TAP 接口名" \
            "BRIDGE" "Linux 网桥名" \
            "SOCKET" "Socket 网络监听端口" \
            "BACK" "返回主菜单"; then
            break
        fi
        sel="$UI_RESULT"
        case "$sel" in
            MODE) choose_net_mode_ui ;;
            NIC) choose_nic_model_ui ;;
            MAC) choose_mac_ui ;;
            HOSTNAME) choose_hostname_ui ;;
            DNS) choose_dns_ui ;;
            SSH) choose_ssh_forward_ui ;;
            EXTRA) choose_extra_hostfwd_ui ;;
            TAP) choose_tap_if_ui ;;
            BRIDGE) choose_bridge_ui ;;
            SOCKET) choose_socket_port_ui ;;
            BACK) break ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# 高级
# ---------------------------------------------------------------------------

choose_vm_name_ui() {
    ui_input "虚拟机显示名" "用于 QEMU -name 和窗口标题；可留空（不添加 -name）。\n不能包含逗号或换行。" "$VM_NAME" || return 1
    [[ "$UI_RESULT" != *,* ]] || { ui_msg "显示名" "不能包含逗号。"; return 1; }
    VM_NAME="$UI_RESULT"
}

choose_uuid_ui() {
    ui_input "虚拟机 UUID" "输入标准 UUID；留空表示不添加 -uuid。\n示例: 550e8400-e29b-41d4-a716-446655440000" "$VM_UUID" || return 1
    if [[ -z "$UI_RESULT" ]] || [[ "$UI_RESULT" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$ ]]; then
        VM_UUID="$UI_RESULT"
    else
        ui_msg "UUID 无效" "请输入 8-4-4-4-12 位十六进制 UUID。"
    fi
}

choose_qemu_bin_ui() {
    local cur="${QEMU_BIN:-自动 (qemu-system-$TARGET_ARCH)}"
    ui_input "QEMU 可执行文件" "留空=按当前架构自动使用 qemu-system-$TARGET_ARCH。\n也可以输入命令名或完整路径（例如 Windows 上的 qemu-system-x86_64.exe 完整路径）。\n当前值: $cur" "$QEMU_BIN" || return 1
    QEMU_BIN="$UI_RESULT"
    if [[ -n "$QEMU_BIN" ]] && ! command_available "$QEMU_BIN"; then
        ui_msg "QEMU 路径提示" "已保存该值，但当前找不到这个可执行文件：\n$QEMU_BIN\n\n启动前请确认路径有效，或改回自动。"
    fi
}

choose_serial_mode_ui() {
    local sel cur="$SERIAL_MODE" i state
    local -a tags=(auto stdio file none) descs=("auto（前台用 stdio；后台用文件）" "stdio（当前终端串口，仅前台）" "file（写入 $RUNTIME_DIR/logs/<方案>.serial.log）" "none（禁用串口设备）") items=()
    for ((i = 0; i < ${#tags[@]}; i++)); do state="OFF"; [[ "${tags[$i]}" == "$cur" ]] && state="ON"; items+=("${tags[$i]}" "${descs[$i]}" "$state"); done
    if ui_radiolist "串口模式" "后台启动时 stdio 会被自动改为 none。\n当前: $cur" "${items[@]}"; then SERIAL_MODE="$UI_RESULT"; fi
}

choose_start_mode_ui() {
    local bg="OFF" fg="OFF"
    [[ "$START_BACKGROUND" == "1" ]] && bg="ON" || fg="ON"
    if ui_radiolist "默认启动方式" "前台: 在当前终端运行，串口 stdio 可见，Ctrl+C 结束 QEMU。\n后台: 立即返回管理器，VNC/网络继续运行，可手动停止。\n\n当前: $([[ $START_BACKGROUND == 1 ]] && printf '后台' || printf '前台')" \
        "1" "后台运行（推荐 VNC）" "$bg" "0" "前台运行（串口/调试）" "$fg"; then
        START_BACKGROUND="$UI_RESULT"
    fi
}

edit_extra_args_ui() {
    ui_input "额外 QEMU 参数" "输入追加到命令末尾的参数，以空格分隔；不支持引号/转义。\n示例: -device virtio-serial-pci -device virtserialport,chardev=ch0,name=org.example -chardev socket,id=ch0,path=/tmp/example.sock\n留空表示清除。\n当前: $EXTRA_ARGS" "$EXTRA_ARGS" || return 1
    EXTRA_ARGS="$UI_RESULT"
}

share_setting_menu() {
    local sel pw
    while true; do
        if ! ui_menu "9p 共享目录 (virtfs)" "目录: ${SHARE_DIR:-未设置}\n标签: $SHARE_TAG  |  只读: $([[ $SHARE_READONLY == 1 ]] && printf 是 || printf 否)  |  安全模型: $SHARE_SECURITY\n\nWindows 主机通常不支持 9p/virtfs；Linux 客户机可 mount -t 9p -o trans=virtio $SHARE_TAG /mnt/share" \
            "DIR" "设置共享目录" \
            "TAG" "9p 挂载标签 (mount_tag)" \
            "RO" "只读挂载" \
            "SEC" "security_model（mapped-xattr 等）" \
            "CLEAR" "清除共享目录设置" \
            "BACK" "返回"; then
            break
        fi
        sel="$UI_RESULT"
        case "$sel" in
            DIR)
                ui_input "共享目录" "输入宿主目录的完整路径（必须已存在）；留空表示清除共享。" "$SHARE_DIR" || continue
                if [[ -z "$UI_RESULT" ]]; then SHARE_DIR=""
                elif [[ -d "$UI_RESULT" ]]; then SHARE_DIR="$UI_RESULT"
                else ui_msg "共享目录" "目录不存在：$UI_RESULT"; fi
                ;;
            TAG)
                ui_input "9p 共享标签" "客户机挂载时使用的标签，仅允许字母、数字、点、下划线和连字符。" "$SHARE_TAG" || continue
                if [[ "$UI_RESULT" =~ ^[A-Za-z0-9_.-]+$ ]]; then SHARE_TAG="$UI_RESULT"; else ui_msg "共享标签" "标签不合法。"; fi
                ;;
            RO) choose_bool_setting SHARE_READONLY "9p 共享只读" "是否以只读方式导出共享目录？" "只读" "读写" || true ;;
            SEC)
                if ui_radiolist "9p security_model" "mapped-xattr 需要宿主文件系统支持扩展属性；none 不限制客户机 uid/gid 映射。\n仅在需要时修改。" \
                    mapped-xattr "mapped-xattr（推荐）" "$([[ $SHARE_SECURITY == mapped-xattr ]] && printf ON || printf OFF)" \
                    mapped-file "mapped-file" "$([[ $SHARE_SECURITY == mapped-file ]] && printf ON || printf OFF)" \
                    passthrough "passthrough" "$([[ $SHARE_SECURITY == passthrough ]] && printf ON || printf OFF)" \
                    none "none" "$([[ $SHARE_SECURITY == none ]] && printf ON || printf OFF)"; then
                    SHARE_SECURITY="$UI_RESULT"
                fi
                ;;
            CLEAR) SHARE_DIR=""; SHARE_TAG="share"; SHARE_READONLY="0"; SHARE_SECURITY="mapped-xattr" ;;
            BACK) break ;;
        esac
    done
}

_append_menu_ui() {
    ui_input "内核命令行 (append)" "输入传给客户机内核的 -append 字符串；留空表示清除。\n示例: console=ttyS0 root=/dev/vda1 rw" "$APPEND" || return 1
    APPEND="$UI_RESULT"
}

direct_kernel_menu() {
    local sel
    while true; do
        if ! ui_menu "直接内核启动 (direct kernel boot)" "内核: $(short_name "$KERNEL" 30)  |  initrd: $(short_name "$INITRD" 24)\nDTB: $(short_name "$DTB" 24)\nAPPEND: ${APPEND:-（空）}" \
            "KERNEL" "选择 / 清除 Linux 内核镜像" \
            "INITRD" "选择 / 清除 initrd / initramfs" \
            "DTB" "选择 / 清除设备树 blob (ARM/RISC-V)" \
            "APPEND" "编辑内核命令行 append" \
            "BACK" "返回"; then
            break
        fi
        sel="$UI_RESULT"
        case "$sel" in
            KERNEL) _choose_optional_file_ui KERNEL "内核镜像" "直接内核启动（-kernel）使用的内核文件；清除后不添加 -kernel。" ;;
            INITRD) _choose_optional_file_ui INITRD "initrd 镜像" "直接内核启动（-initrd）使用的 initramfs/initrd 文件。" ;;
            DTB) _choose_optional_file_ui DTB "设备树 DTB" "部分 ARM/RISC-V 机器需要设备树 blob（-dtb）。" ;;
            APPEND) _append_menu_ui ;;
            BACK) break ;;
        esac
    done
}

advanced_menu() {
    local sel rng_state="关"
    while true; do
        [[ "$RNG_ENABLED" == "1" ]] && rng_state="开"
        if ! ui_menu "高级设备、启动与原始参数" "默认启动: $([[ $START_BACKGROUND == 1 ]] && printf '后台' || printf '前台')  |  串口: $SERIAL_MODE  |  RNG: $rng_state\n9p 共享: ${SHARE_DIR:-未设置}  |  直接内核: $([[ -n $KERNEL || -n $INITRD || -n $DTB ]] && printf '已配置' || printf '未配置')\nUUID: ${VM_UUID:-未设置}  |  QEMU: ${QEMU_BIN:-自动}  |  显示名: ${VM_NAME:-未设置}" \
            "NAME" "虚拟机显示名 (-name)" \
            "QBIN" "QEMU 可执行文件覆盖" \
            "START" "默认启动方式（前台 / 后台）" \
            "SERIAL" "串口输出模式" \
            "RNG" "虚拟随机数设备 (virtio-rng)" \
            "SHARE" "9p 共享目录 (virtfs)" \
            "KERNEL" "直接内核启动（kernel/initrd/dtb/append）" \
            "UUID" "SMBIOS 虚拟机 UUID (-uuid)" \
            "ARGS" "额外 QEMU 原始参数（覆盖其余高级功能）" \
            "BACK" "返回主菜单"; then
            break
        fi
        sel="$UI_RESULT"
        case "$sel" in
            NAME) choose_vm_name_ui ;;
            QBIN) choose_qemu_bin_ui ;;
            START) choose_start_mode_ui ;;
            SERIAL) choose_serial_mode_ui ;;
            RNG) choose_bool_setting RNG_ENABLED "虚拟随机数设备" "添加 rng-builtin 对象与 virtio-rng-pci 设备，为客户机提供熵源。" "启用 virtio-rng-pci" "关闭" || true ;;
            SHARE) share_setting_menu ;;
            KERNEL) direct_kernel_menu ;;
            UUID) choose_uuid_ui ;;
            ARGS) edit_extra_args_ui ;;
            BACK) break ;;
        esac
    done
}
