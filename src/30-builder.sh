# ---------------------------------------------------------------------------
# 校验、加速器/固件解析与 QEMU 命令生成
# ---------------------------------------------------------------------------

valid_uint() { [[ "$1" =~ ^[0-9]+$ ]]; }
valid_port() { valid_uint "$1" && (( 10#$1 >= 1 && 10#$1 <= 65535 )); }
valid_size() { [[ "$1" =~ ^[0-9]+[KkMmGgTtPp]?$ ]] && (( 10#${1%%[KkMmGgTtPp]} > 0 )); }

valid_ipv4() {
    local ip="$1" o
    [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
    for o in "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}"; do
        (( 10#$o <= 255 )) || return 1
    done
    return 0
}

valid_bind_addr() {
    [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] && [[ ${#1} -le 253 ]]
}

valid_hostname() {
    [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] && [[ ${#1} -le 63 ]]
}

valid_mac() { [[ "$1" =~ ^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$ ]]; }

valid_hostfwd_list() {
    local list="$1" item hp gp
    local -a parts=()
    [[ -n "$list" ]] || return 0
    IFS=',' read -r -a parts <<< "$list"
    for item in "${parts[@]}"; do
        [[ "$item" =~ ^(tcp|udp):([A-Za-z0-9.]*):([0-9]{1,5})-([A-Za-z0-9.]*):([0-9]{1,5})$ ]] || return 1
        hp="${BASH_REMATCH[3]}"; gp="${BASH_REMATCH[5]}"
        valid_port "$hp" || return 1
        valid_port "$gp" || return 1
    done
    return 0
}

is_x86_pc_machine() {
    [[ "$TARGET_ARCH" == "x86_64" || "$TARGET_ARCH" == "i386" ]] && [[ "$MACHINE" == pc* || "$MACHINE" == q35* ]]
}

build_fail() {
    BUILD_ERROR="$1"
    BUILD_ERROR_CODE="${2:-$EXIT_INVALID_PARAM}"
    return 1
}

validate_settings() {
    local n d f
    [[ "$TARGET_ARCH" =~ ^[A-Za-z0-9_]+$ ]] || { build_fail "架构名不合法：$TARGET_ARCH"; return 1; }
    [[ -n "$MACHINE" && ! "$MACHINE" =~ [[:space:]] ]] || { build_fail "主板类型不能为空或包含空格"; return 1; }
    [[ -n "$CPU" && ! "$CPU" =~ [[:space:]] ]] || { build_fail "CPU 型号不能为空或包含空格"; return 1; }
    [[ "$ACCEL" =~ ^[A-Za-z0-9_-]+$ ]] || { build_fail "加速器名不合法：$ACCEL"; return 1; }
    [[ "$RTC_BASE" == "utc" || "$RTC_BASE" == "localtime" ]] || { build_fail "RTC_BASE 只能是 utc 或 localtime"; return 1; }

    for n in "$MEM" "$SMP" "$SMP_SOCKETS" "$SMP_CORES" "$SMP_THREADS" "$SMP_MAX"; do
        valid_uint "$n" || { build_fail "内存/CPU 参数必须是整数：$n"; return 1; }
    done
    (( 10#$MEM >= 16 && 10#$MEM <= 4194304 )) || { build_fail "内存必须在 16–4194304 MiB 之间"; return 1; }
    (( 10#$SMP >= 1 && 10#$SMP <= 255 )) || { build_fail "vCPU 总数必须在 1–255 之间"; return 1; }
    if (( 10#$SMP_CORES > 0 )); then
        (( 10#$SMP_SOCKETS >= 1 && 10#$SMP_THREADS >= 1 )) || { build_fail "插槽数和每核线程数必须 ≥ 1"; return 1; }
        (( 10#$SMP_SOCKETS * 10#$SMP_CORES * 10#$SMP_THREADS == 10#$SMP )) || {
            build_fail "CPU 拓扑不匹配：插槽 ${SMP_SOCKETS} × 核心 ${SMP_CORES} × 线程 ${SMP_THREADS} ≠ ${SMP}"; return 1;
        }
    fi
    if (( 10#$SMP_MAX > 0 )); then
        (( 10#$SMP_MAX >= 10#$SMP && 10#$SMP_MAX <= 255 )) || { build_fail "最大热插拔 vCPU 必须 ≥ 当前 vCPU 且 ≤ 255"; return 1; }
    fi

    for n in BALLOON_ENABLED BOOT_MENU DISPLAY_FULLSCREEN DISPLAY_GL SHARE_READONLY RNG_ENABLED USB_ENABLED USB_TABLET USB_KBD START_BACKGROUND; do
        [[ "${!n}" == "0" || "${!n}" == "1" ]] || { build_fail "$n 只能是 0 或 1"; return 1; }
    done

    case "$DISK_IF" in virtio|ide|scsi) ;; *) build_fail "磁盘接口只支持 virtio / ide / scsi"; return 1 ;; esac
    case "$DISK_FORMAT" in auto|qcow2|raw|vmdk|vhdx|vdi|qcow|qed) ;; *) build_fail "不支持的磁盘格式：$DISK_FORMAT"; return 1 ;; esac
    if [[ "$DISK_IF" == "ide" ]] && ! is_x86_pc_machine; then
        build_fail "IDE 磁盘接口只支持 x86 的 pc/q35 主板（当前：$TARGET_ARCH / $MACHINE）。请改用 virtio 或 scsi。"
        return 1
    fi
    if [[ -n "$FLOPPY" ]] && ! is_x86_pc_machine; then
        build_fail "软盘设备只支持 x86 的 pc/q35 主板（当前：$TARGET_ARCH / $MACHINE）。请清除软盘或切换架构/主板。"
        return 1
    fi
    [[ -z "$BOOT_ORDER" || "$BOOT_ORDER" == "auto" || "$BOOT_ORDER" =~ ^[a-dn]+$ ]] || { build_fail "启动顺序只能由 a/b/c/d/n 组成或为 auto"; return 1; }

    case "$UEFI_ENABLED" in auto|on|off) ;; *) build_fail "UEFI_ENABLED 只能是 auto / on / off"; return 1 ;; esac
    case "$SERIAL_MODE" in auto|stdio|file|none) ;; *) build_fail "串口模式只支持 auto / stdio / file / none"; return 1 ;; esac

    [[ -n "$GPU" && ! "$GPU" =~ [[:space:]] ]] || { build_fail "显卡设备不能为空或包含空格"; return 1; }
    case "$DISPLAY_MODE" in vnc|none|gtk|sdl|curses|cocoa|spice) ;; *) build_fail "不支持的显示后端：$DISPLAY_MODE"; return 1 ;; esac
    valid_bind_addr "$VNC_LISTEN_ADDR" || { build_fail "VNC 监听地址不合法（支持 IPv4 或主机名）"; return 1; }
    valid_uint "$VNC_DISPLAY" && (( 10#$VNC_DISPLAY <= 99 )) || { build_fail "VNC 显示编号必须是 0–99"; return 1; }
    ((${#VNC_PASSWD} <= 8)) && [[ "$VNC_PASSWD" =~ ^[A-Za-z0-9._-]*$ ]] || { build_fail "VNC 密码最长 8 位，只能包含字母、数字和 . _ -"; return 1; }
    valid_bind_addr "$SPICE_LISTEN_ADDR" || { build_fail "SPICE 监听地址不合法"; return 1; }
    valid_port "$SPICE_PORT" || { build_fail "SPICE 端口必须在 1–65535 之间"; return 1; }
    [[ "$SPICE_PASSWD" =~ ^[^,[:space:]]*$ ]] || { build_fail "SPICE 密码不能包含逗号或空白"; return 1; }

    [[ "$SOUND_DEV" =~ ^[A-Za-z0-9_.-]+$ ]] || { build_fail "音频设备名不合法"; return 1; }
    [[ "$AUDIO_DRIVER" =~ ^[A-Za-z0-9_.-]+$ ]] || { build_fail "音频后端名不合法"; return 1; }
    [[ "$KEYBOARD" =~ ^[A-Za-z0-9_.-]+$ ]] || { build_fail "键盘布局名不合法"; return 1; }

    case "$NET_MODE" in user|tap|bridge|socket|none) ;; *) build_fail "网络模式只支持 user / tap / bridge / socket / none"; return 1 ;; esac
    [[ "$NIC_MODEL" =~ ^[A-Za-z0-9_.-]+$ ]] || { build_fail "网卡型号名不合法"; return 1; }
    if [[ -n "$NET_MAC" ]] && ! valid_mac "$NET_MAC"; then
        build_fail "MAC 地址格式错误（示例 52:54:00:12:34:56）"; return 1
    fi
    [[ -z "$NET_HOSTNAME" ]] || valid_hostname "$NET_HOSTNAME" || { build_fail "DHCP 主机名不合法"; return 1; }
    [[ -z "$NET_DNS_MAIN" ]] || valid_ipv4 "$NET_DNS_MAIN" || { build_fail "DNS 地址必须是 IPv4 地址（dns=）"; return 1; }
    valid_bind_addr "$SSH_FORWARD_ADDR" || { build_fail "SSH 转发绑定地址不合法"; return 1; }
    [[ "$SSH_FORWARD_PORT" == "0" ]] || valid_port "$SSH_FORWARD_PORT" || { build_fail "SSH 转发端口必须是 0（关闭）或 1–65535"; return 1; }
    valid_hostfwd_list "$NET_EXTRA_HOSTFWD" || { build_fail "额外 hostfwd 格式错误。示例：tcp:127.0.0.1:8080-:80,udp:127.0.0.1:5353-:53"; return 1; }
    [[ "$TAP_IF" =~ ^[A-Za-z0-9_.-]{1,15}$ ]] || { build_fail "TAP 接口名不合法（1–15 个字符）"; return 1; }
    [[ "$BRIDGE_NAME" =~ ^[A-Za-z0-9_.-]{1,15}$ ]] || { build_fail "网桥名不合法（1–15 个字符）"; return 1; }
    valid_port "$SOCKET_NET_PORT" || { build_fail "Socket 网络端口必须在 1–65535 之间"; return 1; }

    if [[ -n "$SHARE_DIR" ]]; then
        [[ -d "$SHARE_DIR" ]] || { build_fail "共享目录不存在：$SHARE_DIR" "$EXIT_FILE_MISS"; return 1; }
        [[ "$SHARE_TAG" =~ ^[A-Za-z0-9_.-]+$ ]] || { build_fail "9p 共享标签不合法"; return 1; }
        case "$SHARE_SECURITY" in mapped-xattr|mapped-file|passthrough|none) ;; *) build_fail "9p security_model 只支持 mapped-xattr / mapped-file / passthrough / none"; return 1 ;; esac
    fi
    if [[ -n "$VM_UUID" && ! "$VM_UUID" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$ ]]; then
        build_fail "UUID 格式错误。示例：550e8400-e29b-41d4-a716-446655440000"; return 1
    fi
    [[ "$VM_NAME" != *,* && "$VM_NAME" != *$'\n'* ]] || { build_fail "虚拟机显示名不能包含逗号或换行"; return 1; }
    [[ "$QEMU_BIN" != *$'\n'* ]] || { build_fail "QEMU 可执行文件路径不能包含换行"; return 1; }

    if [[ -n "$HDA" && ! -f "$HDA" ]]; then build_fail "主磁盘文件不存在：$HDA" "$EXIT_FILE_MISS"; return 1; fi
    for f in "${EXTRA_DISKS[@]}"; do
        [[ -n "$f" ]] || continue
        [[ -f "$f" ]] || { build_fail "附加磁盘不存在：$f" "$EXIT_FILE_MISS"; return 1; }
    done
    if [[ -n "$CDROM" && ! -f "$CDROM" ]]; then build_fail "ISO 文件不存在：$CDROM" "$EXIT_FILE_MISS"; return 1; fi
    if [[ -n "$FLOPPY" && ! -f "$FLOPPY" ]]; then build_fail "软盘镜像不存在：$FLOPPY" "$EXIT_FILE_MISS"; return 1; fi
    if [[ -n "$KERNEL" && ! -f "$KERNEL" ]]; then build_fail "内核文件不存在：$KERNEL" "$EXIT_FILE_MISS"; return 1; fi
    if [[ -n "$INITRD" && ! -f "$INITRD" ]]; then build_fail "initrd 文件不存在：$INITRD" "$EXIT_FILE_MISS"; return 1; fi
    if [[ -n "$DTB" && ! -f "$DTB" ]]; then build_fail "DTB 文件不存在：$DTB" "$EXIT_FILE_MISS"; return 1; fi
    return 0
}

resolve_accel() {
    local requested="$1" qbin help=""
    if [[ "$requested" != "auto" ]]; then printf '%s' "$requested"; return 0; fi
    case "$OS_KIND" in
        termux) printf 'tcg'; return 0 ;;
        linux)
            if [[ "$TARGET_ARCH" == "$HOST_ARCH" && -r /dev/kvm && -w /dev/kvm ]]; then
                printf 'kvm'
            else
                printf 'tcg'
            fi
            return 0 ;;
        macos)
            if [[ "$TARGET_ARCH" == "$HOST_ARCH" ]]; then printf 'hvf'; else printf 'tcg'; fi
            return 0 ;;
        windows)
            if [[ "$TARGET_ARCH" == "$HOST_ARCH" ]]; then
                qbin=$(resolve_qemu_bin "$TARGET_ARCH")
                if command_available "$qbin"; then
                    if command -v timeout >/dev/null 2>&1; then
                        help=$(timeout 3 "$qbin" -accel help 2>/dev/null || true)
                    else
                        help=$("$qbin" -accel help 2>/dev/null || true)
                    fi
                    if printf '%s\n' "$help" | grep -qw 'whpx' && command -v timeout >/dev/null 2>&1; then
                        # 编译进了 WHPX 不等于 Windows 已启用 Hypervisor Platform；用最小虚拟机探测。
                        # 返回 124 表示 QEMU 成功初始化并一直运行到超时，这时才敢自动选 WHPX。
                        timeout 1 "$qbin" -accel whpx -M pc -display none -nodefaults -S \
                            -serial none -monitor none >/dev/null 2>&1
                        if (( $? == 124 )); then printf 'whpx'; return 0; fi
                    fi
                fi
            fi
            printf 'tcg'; return 0 ;;
    esac
    printf 'tcg'
}

resolve_cpu() {
    local accel="$1"
    if [[ "$CPU" != "auto" ]]; then printf '%s' "$CPU"; return 0; fi
    if [[ "$accel" == "kvm" || "$accel" == "hvf" || "$accel" == "xen" ]]; then
        printf 'host'
    else
        printf 'max'
    fi
}

resolve_gpu() {
    if [[ "$GPU" != "auto" ]]; then printf '%s' "$GPU"; return 0; fi
    case "$TARGET_ARCH" in
        x86_64|i386) printf 'std' ;;
        aarch64|riscv64|arm) printf 'virtio-gpu-pci' ;;
        ppc64) printf 'VGA' ;;
        *) printf 'std' ;;
    esac
}

# 现代 QEMU（约 5.2+）不再接受 -vnc/-spice 的 password=<明文>，而是用 secret 对象。
# 若 QEMU 可执行文件就在手边，查询它的 help 后选择语法；找不到可执行文件时按现代语法生成，
# 这样 profile/命令预览在尚未安装 QEMU 的机器上也保持可移植。
qemu_password_secret_supported() {
    local qbin="$1" domain="$2" help=""
    if [[ "$qbin" == */* || "$qbin" == *\\* ]]; then
        [[ -x "$qbin" ]] || return 0
    elif ! command -v "$qbin" >/dev/null 2>&1; then
        return 0
    fi
    if command -v timeout >/dev/null 2>&1; then
        help=$(timeout 3 "$qbin" "-$domain" help 2>&1 || true)
    else
        help=$("$qbin" "-$domain" help 2>&1 || true)
    fi
    [[ "$help" == *password-secret* ]]
}

# 解析并校验当前固件配置；不弹窗。成功则设置 UEFI_*_ACTIVE。
resolve_uefi() {
    local mode="${UEFI_ENABLED:-auto}" want=0 code="" vars="" vars_copy vars_dir vars_tmp
    UEFI_ACTIVE=0; UEFI_CODE_ACTIVE=""; UEFI_VARS_ACTIVE=""
    case "$mode" in
        off) return 0 ;;
        on) want=1 ;;
        auto)
            if [[ "$TARGET_ARCH" == "aarch64" ]]; then
                want=1
            elif [[ "$TARGET_ARCH" == "x86_64" && "$MACHINE" == q35* ]]; then
                # 手工指定的 FW_CODE/FW_VARS 也算显式要求 UEFI，不能被自动发现失败静默忽略。
                if [[ -n "$FW_CODE" || -n "$FW_VARS" ]]; then
                    want=1
                else
                    discover_firmware
                    if auto_firmware_pair x86_64; then want=1; fi
                fi
            fi
            ;;
        *) build_fail "UEFI_ENABLED 只能是 auto / on / off"; return 1 ;;
    esac
    (( want == 1 )) || return 0

    if [[ "$TARGET_ARCH" != "aarch64" && "$TARGET_ARCH" != "x86_64" ]]; then
        build_fail "架构 $TARGET_ARCH 没有自动 UEFI 固件支持，请把 UEFI 模式设为 off，或使用自定义参数" "$EXIT_INVALID_PARAM"
        return 1
    fi
    if [[ "$mode" == "on" && "$TARGET_ARCH" == "x86_64" && "$MACHINE" != q35* ]]; then
        build_fail "x86 UEFI 需要 q35 主板（当前：$MACHINE）。请切换主板或关闭 UEFI。"
        return 1
    fi

    if [[ -n "$FW_CODE" ]]; then
        [[ -f "$FW_CODE" ]] || { build_fail "UEFI CODE 文件不存在：$FW_CODE" "$EXIT_FILE_MISS"; return 1; }
        code="$FW_CODE"
        if [[ -n "$FW_VARS" ]]; then
            [[ -f "$FW_VARS" ]] || { build_fail "UEFI VARS 文件不存在：$FW_VARS" "$EXIT_FILE_MISS"; return 1; }
            vars="$FW_VARS"
        else
            vars=$(fw_matching_vars "$code" "$TARGET_ARCH" || true)
        fi
    else
        discover_firmware
        auto_firmware_pair "$TARGET_ARCH" || {
            build_fail "未找到 $TARGET_ARCH 的 UEFI 固件。请安装固件包，或在 [存储与启动] > UEFI 中手动选择；也可以把 UEFI 模式设为 off。" "$EXIT_FILE_MISS"
            return 1
        }
        code="$AUTO_FW_CODE"; vars="$AUTO_FW_VARS"
        if [[ -n "$FW_VARS" ]]; then
            [[ -f "$FW_VARS" ]] || { build_fail "UEFI VARS 文件不存在：$FW_VARS" "$EXIT_FILE_MISS"; return 1; }
            vars="$FW_VARS"
        fi
    fi
    [[ -n "$code" && -f "$code" ]] || { build_fail "没有可用的 UEFI CODE 固件" "$EXIT_FILE_MISS"; return 1; }
    if [[ -n "$vars" && ! -f "$vars" ]]; then
        build_fail "UEFI VARS 文件不存在：$vars" "$EXIT_FILE_MISS"; return 1
    fi
    if [[ -n "$vars" ]]; then
        if [[ -n "$FW_VARS" ]]; then
            # 用户明确选择的 VARS 必须可写；只读系统模板请用“从模板复制独立 VARS”。
            if ! ( : >> "$vars" ) 2>/dev/null; then
                build_fail "UEFI VARS 不可写：$vars\n请在 [存储与启动] > UEFI > [从模板复制独立 VARS] 生成可写副本，或重新选择 VARS。" "$EXIT_FILE_CORRUPT"
                return 1
            fi
        else
            # 自动发现的 VARS 通常是系统安装目录里的只读模板，直接交给 QEMU 会因无法写 NVRAM 而失败。
            # 为每个方案/架构创建持久的可写副本，并保留其中的 UEFI 启动项。
            vars_dir="$RUNTIME_DIR/firmware"
            vars_copy="$vars_dir/${CURRENT_PROFILE}-${TARGET_ARCH}.vars.fd"
            mkdir -p "$vars_dir" 2>/dev/null || {
                build_fail "无法创建 UEFI VARS 副本目录：$vars_dir" "$EXIT_FILE_MISS"; return 1
            }
            if [[ ! -s "$vars_copy" ]]; then
                vars_tmp="$vars_copy.new.$$"
                if ! cp -- "$vars" "$vars_tmp" 2>/dev/null || ! mv -f -- "$vars_tmp" "$vars_copy" 2>/dev/null; then
                    rm -f "$vars_tmp" 2>/dev/null || true
                    build_fail "无法创建可写的 UEFI VARS 副本：$vars_copy\n源模板：$vars\n请检查运行目录权限，或用 [从模板复制独立 VARS] 手动指定可写路径。" "$EXIT_FILE_MISS"
                    return 1
                fi
            fi
            vars="$vars_copy"
        fi
    fi
    UEFI_ACTIVE=1
    UEFI_CODE_ACTIVE="$code"
    UEFI_VARS_ACTIVE="$vars"
    return 0
}

# build_cmd [foreground|background]；成功返回 0 并填充 CMD。
build_cmd() {
    local mode="${1:-foreground}" qbin accel cpu gpu smp_opt drive serial serlog opt extra
    local scsi_added=0 disk_seq=0 disk_id
    local netdev nic item
    local -a fwds=() extras=()
    [[ "$mode" == "background" ]] || mode="foreground"
    CMD=(); BUILD_ERROR=""; BUILD_ERROR_CODE=0; BUILD_WARNING=""
    RESOLVED_ACCEL=""; RESOLVED_GPU=""
    UEFI_ACTIVE=0; UEFI_CODE_ACTIVE=""; UEFI_VARS_ACTIVE=""

    validate_settings || return 1

    qbin=$(resolve_qemu_bin "$TARGET_ARCH")
    accel=$(resolve_accel "$ACCEL")
    RESOLVED_ACCEL="$accel"
    cpu=$(resolve_cpu "$accel")

    CMD=("$qbin" -M "$MACHINE")
    if [[ "$accel" == "tcg" ]]; then
        CMD+=(-accel "tcg,thread=multi")
    else
        CMD+=(-accel "$accel")
    fi
    CMD+=(-cpu "$cpu")

    [[ -n "$VM_NAME" ]] && CMD+=(-name "$VM_NAME")
    [[ -n "$VM_UUID" ]] && CMD+=(-uuid "$VM_UUID")
    if (( 10#$SMP_CORES > 0 )); then
        smp_opt="cpus=$SMP,sockets=$SMP_SOCKETS,cores=$SMP_CORES,threads=$SMP_THREADS"
    else
        smp_opt="$SMP"
    fi
    (( 10#$SMP_MAX > 0 )) && smp_opt+=",maxcpus=$SMP_MAX"
    CMD+=(-smp "$smp_opt" -m "$MEM")

    if [[ "$TARGET_ARCH" == "x86_64" || "$TARGET_ARCH" == "i386" ]]; then
        CMD+=(-rtc "base=$RTC_BASE,clock=host")
        local boot_order="$BOOT_ORDER"
        if [[ -z "$boot_order" || "$boot_order" == "auto" ]]; then
            if [[ -n "$CDROM" ]]; then boot_order="dc"; else boot_order="c"; fi
        fi
        opt="order=$boot_order"
        [[ "$BOOT_MENU" == "1" ]] && opt+=",menu=on"
        CMD+=(-boot "$opt")
    fi

    resolve_uefi || return 1
    if (( UEFI_ACTIVE == 1 )); then
        CMD+=(-drive "if=pflash,format=raw,readonly=on,file=$(qemu_drive_path "$UEFI_CODE_ACTIVE")")
        if [[ -n "$UEFI_VARS_ACTIVE" ]]; then
            CMD+=(-drive "if=pflash,format=raw,file=$(qemu_drive_path "$UEFI_VARS_ACTIVE")")
        fi
    fi

    gpu=$(resolve_gpu)
    # UI/旧配置里的 std 是 -vga std 的写法；-device 的设备名是 VGA。
    [[ "$gpu" == "std" ]] && gpu="VGA"
    RESOLVED_GPU="$gpu"
    if [[ -n "$gpu" && "$gpu" != "none" ]]; then CMD+=(-device "$gpu"); fi

    if [[ "$USB_ENABLED" == "1" ]]; then
        CMD+=(-device qemu-xhci)
        [[ "$USB_KBD" == "1" ]] && CMD+=(-device usb-kbd)
        [[ "$USB_TABLET" == "1" ]] && CMD+=(-device usb-tablet)
    fi

    if [[ "$SOUND_DEV" != "none" ]]; then
        CMD+=(-audiodev "$AUDIO_DRIVER,id=snd0")
        case "$SOUND_DEV" in
            ac97) CMD+=(-device "AC97,audiodev=snd0") ;;
            hda) CMD+=(-device intel-hda -device "hda-duplex,audiodev=snd0") ;;
            virtio) CMD+=(-device "virtio-sound-pci,audiodev=snd0") ;;
            *) CMD+=(-device "$SOUND_DEV,audiodev=snd0") ;;
        esac
    fi
    if [[ "$BALLOON_ENABLED" == "1" ]]; then CMD+=(-device virtio-balloon-pci); fi
    if [[ "$RNG_ENABLED" == "1" ]]; then
        CMD+=(-object "rng-builtin,id=rng0" -device "virtio-rng-pci,rng=rng0")
    fi

    # SCSI 不能用 -drive if=scsi（该写法不会自动创建控制器）：改为 virtio-scsi-pci + scsi-hd。
    for extra in "$HDA" "${EXTRA_DISKS[@]}"; do
        [[ -n "$extra" ]] || continue
        if [[ "$DISK_IF" == "scsi" ]]; then
            if (( scsi_added == 0 )); then
                CMD+=(-device "virtio-scsi-pci,id=scsi0")
                scsi_added=1
            fi
            disk_id="hd$disk_seq"; disk_seq=$((disk_seq + 1))
            drive="file=$(qemu_drive_path "$extra"),if=none,id=$disk_id"
            [[ "$DISK_FORMAT" != "auto" ]] && drive+=",format=$DISK_FORMAT"
            CMD+=(-drive "$drive" -device "scsi-hd,drive=$disk_id,bus=scsi0.0")
        else
            drive="file=$(qemu_drive_path "$extra"),if=$DISK_IF"
            [[ "$DISK_FORMAT" != "auto" ]] && drive+=",format=$DISK_FORMAT"
            CMD+=(-drive "$drive")
        fi
    done
    if [[ -n "$CDROM" ]]; then
        if is_x86_pc_machine && [[ "$DISK_IF" != "scsi" ]]; then
            CMD+=(-cdrom "$(native_path "$CDROM")")
        else
            # 非 x86（或 SCSI 模式）没有可用的默认 IDE 光驱；统一通过 virtio-scsi + scsi-cd 挂载。
            if (( scsi_added == 0 )); then
                CMD+=(-device "virtio-scsi-pci,id=scsi0")
                scsi_added=1
            fi
            CMD+=(-drive "file=$(qemu_drive_path "$CDROM"),if=none,id=cd0,media=cdrom,readonly=on" \
                  -device "scsi-cd,drive=cd0,bus=scsi0.0")
        fi
    fi
    if [[ -n "$FLOPPY" ]]; then
        CMD+=(-drive "file=$(qemu_drive_path "$FLOPPY"),if=floppy,format=raw,readonly=on")
    fi

    if [[ "$NET_MODE" != "none" ]]; then
        case "$NET_MODE" in
            user)
                netdev="user,id=net0"
                [[ -n "$NET_HOSTNAME" ]] && netdev+=",hostname=$NET_HOSTNAME"
                [[ -n "$NET_DNS_MAIN" ]] && netdev+=",dns=$NET_DNS_MAIN"
                if [[ "$SSH_FORWARD_PORT" != "0" ]]; then
                    netdev+=",hostfwd=tcp:${SSH_FORWARD_ADDR}:${SSH_FORWARD_PORT}-:22"
                fi
                if [[ -n "$NET_EXTRA_HOSTFWD" ]]; then
                    IFS=',' read -r -a fwds <<< "$NET_EXTRA_HOSTFWD"
                    for item in "${fwds[@]}"; do
                        [[ -n "$item" ]] && netdev+=",hostfwd=$item"
                    done
                fi
                ;;
            tap) netdev="tap,id=net0,ifname=$TAP_IF,script=no,downscript=no" ;;
            bridge) netdev="bridge,id=net0,br=$BRIDGE_NAME" ;;
            socket) netdev="socket,id=net0,listen=127.0.0.1:$SOCKET_NET_PORT" ;;
        esac
        CMD+=(-netdev "$netdev")
        nic="$NIC_MODEL,netdev=net0"
        [[ -n "$NET_MAC" ]] && nic+=",mac=$NET_MAC"
        CMD+=(-device "$nic")
        if [[ "$OS_KIND" == "windows" && ( "$NET_MODE" == "tap" || "$NET_MODE" == "bridge" ) ]]; then
            BUILD_WARNING="Windows 上的 tap/bridge 网络通常不可用；推荐 user 或 socket 模式。"
        fi
    fi

    case "$DISPLAY_MODE" in
        vnc)
            opt="$VNC_LISTEN_ADDR:$VNC_DISPLAY"
            if [[ -n "$VNC_PASSWD" ]]; then
                if qemu_password_secret_supported "$qbin" vnc; then
                    CMD+=(-object "secret,id=vncsecret0,data=$VNC_PASSWD,format=raw")
                    opt+=",password-secret=vncsecret0"
                else
                    opt+=",password=$VNC_PASSWD"
                fi
            fi
            CMD+=(-display none -vnc "$opt")
            ;;
        spice)
            opt="port=$SPICE_PORT,addr=$SPICE_LISTEN_ADDR"
            if [[ -n "$SPICE_PASSWD" ]]; then
                if qemu_password_secret_supported "$qbin" spice; then
                    CMD+=(-object "secret,id=spicesecret0,data=$SPICE_PASSWD,format=raw")
                    opt+=",password-secret=spicesecret0"
                else
                    opt+=",password=$SPICE_PASSWD"
                fi
            fi
            CMD+=(-display none -spice "$opt")
            ;;
        none) CMD+=(-display none) ;;
        gtk|sdl|cocoa)
            opt="$DISPLAY_MODE"
            [[ "$DISPLAY_FULLSCREEN" == "1" ]] && opt+=",full-screen=on"
            [[ "$DISPLAY_GL" == "1" ]] && opt+=",gl=on"
            CMD+=(-display "$opt")
            ;;
        curses) CMD+=(-display curses) ;;
    esac
    [[ -n "$KEYBOARD" ]] && CMD+=(-k "$KEYBOARD")

    serial="$SERIAL_MODE"
    if [[ "$serial" == "auto" ]]; then
        if [[ "$mode" == "background" ]]; then serial="file"; else serial="stdio"; fi
    fi
    if [[ "$mode" == "background" && "$serial" == "stdio" ]]; then
        serial="none"
        BUILD_WARNING="${BUILD_WARNING}${BUILD_WARNING:+ }后台模式不能使用 stdin/stdout 串口，已改用无串口。"
    fi
    mkdir -p "$RUNTIME_DIR/logs" 2>/dev/null || true
    case "$serial" in
        stdio) CMD+=(-serial stdio) ;;
        file)
            serlog=$(serial_log_path)
            CMD+=(-serial "file:$(native_path "$serlog")")
            ;;
        none) CMD+=(-serial none) ;;
    esac

    [[ -n "$KERNEL" ]] && CMD+=(-kernel "$(native_path "$KERNEL")")
    [[ -n "$INITRD" ]] && CMD+=(-initrd "$(native_path "$INITRD")")
    [[ -n "$DTB" ]] && CMD+=(-dtb "$(native_path "$DTB")")
    [[ -n "$APPEND" ]] && CMD+=(-append "$APPEND")

    if [[ -n "$SHARE_DIR" ]]; then
        opt="local,id=fsdev0,path=$(qemu_escape "$(native_path "$SHARE_DIR")"),mount_tag=$SHARE_TAG,security_model=$SHARE_SECURITY"
        [[ "$SHARE_READONLY" == "1" ]] && opt+=",readonly=on"
        CMD+=(-virtfs "$opt")
        if [[ "$OS_KIND" == "windows" ]]; then
            BUILD_WARNING="${BUILD_WARNING}${BUILD_WARNING:+ }9p/virtfs 共享在 Windows 主机上可能不可用。"
        fi
    fi

    if [[ "$mode" == "background" ]]; then
        CMD+=(-pidfile "$(native_path "$(pid_file_path)")")
    fi

    if [[ -n "$EXTRA_ARGS" ]]; then
        read -r -a extras <<< "$EXTRA_ARGS"
        CMD+=("${extras[@]}")
    fi
    return 0
}

# 供日志/界面展示时遮住 VNC/SPICE 密码。
redact_command() {
    local arg out="" sep="" quoted
    for arg in "$@"; do
        if [[ "$arg" =~ ^(secret,id=(vnc|spice)secret0,data=)([^,]*)(.*)$ ]]; then
            arg="${BASH_REMATCH[1]}***${BASH_REMATCH[4]}"
        elif [[ "$arg" =~ ^(.*,password=)([^,]*)(.*)$ ]]; then
            arg="${BASH_REMATCH[1]}***${BASH_REMATCH[3]}"
        fi
        if [[ "$arg" == *[[:space:]]* ]]; then
            quoted=$(printf '%s' "$arg" | sed "s/'/'\\\\''/g")
            out+="${sep}'${quoted}'"
        else
            out+="${sep}${arg}"
        fi
        sep=" "
    done
    printf '%s' "$out"
}
