#!/usr/bin/env bash
# termux-qemu-tool.sh
# 由 build.sh 从 src/*.sh 生成；请修改 src/ 中的源文件后重新构建。
# 跨平台 QEMU 图形化虚拟机管理器：Termux / Linux / macOS / Windows(Git Bash)

APP_NAME="QEMU VM Manager"
APP_VERSION="2.0.0"
LOCAL_VERSION="2026122501"
REMOTE_BASE_URL="${QEMU_MANAGER_REMOTE_BASE:-https://raw.githubusercontent.com/whoishow/qemu-start/main}"
REMOTE_VERSION_URL="$REMOTE_BASE_URL/version"
REMOTE_SCRIPT_URL="$REMOTE_BASE_URL/termux-qemu-tool.sh"

# 兼容 v1 的退出码
EXIT_OK=0
EXIT_USER_CANCEL=1
EXIT_MISS_DEPEND=2
EXIT_FILE_MISS=3
EXIT_FILE_CORRUPT=4
EXIT_QEMU_FAIL=5
EXIT_INVALID_PARAM=6

# 运行期全局状态（不会写入配置文件）
OS_KIND="linux"
OS_LABEL="Linux"
HOST_ARCH="x86_64"
UI_TOOL="none"
UI_RESULT=""
BACKTITLE="$APP_NAME v$APP_VERSION"
CMD=()
BUILD_ERROR=""
BUILD_ERROR_CODE=0
BUILD_WARNING=""
RESOLVED_ACCEL=""
RESOLVED_GPU=""
UEFI_ACTIVE=0
UEFI_CODE_ACTIVE=""
UEFI_VARS_ACTIVE=""
FW_DIRS=()
AUTO_FW_CODE=""
AUTO_FW_VARS=""
NO_CLEAR="${NO_CLEAR:-0}"

# 所有会被写入配置方案的字段。顺序即配置文件顺序。
CONFIG_KEYS=(
    TARGET_ARCH MACHINE CPU
    SMP SMP_SOCKETS SMP_CORES SMP_THREADS SMP_MAX
    MEM BALLOON_ENABLED ACCEL
    UEFI_ENABLED FW_CODE FW_VARS
    HDA DISK_IF DISK_FORMAT CDROM FLOPPY
    BOOT_ORDER BOOT_MENU
    GPU DISPLAY_MODE DISPLAY_FULLSCREEN DISPLAY_GL
    VNC_LISTEN_ADDR VNC_DISPLAY VNC_PASSWD
    SPICE_LISTEN_ADDR SPICE_PORT SPICE_PASSWD
    SOUND_DEV AUDIO_DRIVER KEYBOARD
    NET_MODE NIC_MODEL NET_MAC NET_HOSTNAME
    NET_DNS_MAIN
    SSH_FORWARD_ADDR SSH_FORWARD_PORT NET_EXTRA_HOSTFWD
    TAP_IF BRIDGE_NAME SOCKET_NET_PORT
    SHARE_DIR SHARE_TAG SHARE_READONLY SHARE_SECURITY
    RNG_ENABLED USB_ENABLED USB_TABLET USB_KBD
    RTC_BASE VM_NAME VM_UUID
    KERNEL INITRD APPEND DTB
    QEMU_BIN SERIAL_MODE START_BACKGROUND EXTRA_ARGS
)

reset_defaults() {
    TARGET_ARCH="x86_64"
    MACHINE="pc"
    CPU="auto"
    SMP="2"
    SMP_SOCKETS="1"
    SMP_CORES="2"
    SMP_THREADS="1"
    SMP_MAX="0"
    MEM="2048"
    BALLOON_ENABLED="0"
    ACCEL="auto"

    UEFI_ENABLED="auto"
    FW_CODE=""
    FW_VARS=""

    HDA=""
    EXTRA_DISKS=()
    DISK_IF="virtio"
    DISK_FORMAT="auto"
    CDROM=""
    FLOPPY=""
    BOOT_ORDER="auto"
    BOOT_MENU="0"

    GPU="auto"
    DISPLAY_MODE="vnc"
    DISPLAY_FULLSCREEN="0"
    DISPLAY_GL="0"
    VNC_LISTEN_ADDR="127.0.0.1"
    VNC_DISPLAY="0"
    VNC_PASSWD=""
    SPICE_LISTEN_ADDR="127.0.0.1"
    SPICE_PORT="5930"
    SPICE_PASSWD=""

    SOUND_DEV="none"
    AUDIO_DRIVER="none"
    KEYBOARD="en-us"

    NET_MODE="user"
    NIC_MODEL="virtio-net-pci"
    NET_MAC=""
    NET_HOSTNAME="qemu-vm"
    NET_DNS_MAIN="223.5.5.5"
    SSH_FORWARD_ADDR="127.0.0.1"
    SSH_FORWARD_PORT="2222"
    NET_EXTRA_HOSTFWD=""
    TAP_IF="tap0"
    BRIDGE_NAME="br0"
    SOCKET_NET_PORT="1234"

    SHARE_DIR=""
    SHARE_TAG="share"
    SHARE_READONLY="0"
    SHARE_SECURITY="mapped-xattr"

    RNG_ENABLED="0"
    USB_ENABLED="1"
    USB_TABLET="1"
    USB_KBD="1"
    RTC_BASE="utc"

    VM_NAME=""
    VM_UUID=""
    KERNEL=""
    INITRD=""
    APPEND=""
    DTB=""
    QEMU_BIN=""
    SERIAL_MODE="auto"
    START_BACKGROUND="0"
    EXTRA_ARGS=""
}

# 这些路径在 detect_platform / init_paths 中最终确定；先给出安全默认值。
HOME="${HOME:-.}"
CONF_DIR="$HOME/config"
PROFILE_DIR="$HOME/.config/termux-qemu-tool/profiles"
RUNTIME_DIR="$HOME/.local/state/termux-qemu-tool"
GLOBAL_LOG="$HOME/qemu-run.log"
DEFAULT_VM_ROOT="$HOME/qemu"
STORAGE_ROOT="$HOME"

CURRENT_PROFILE="default"
reset_defaults

# ---------------------------------------------------------------------------
# 平台、路径与界面抽象
# ---------------------------------------------------------------------------

detect_platform() {
    local uname_s uname_m
    uname_s=$(uname -s 2>/dev/null || printf 'Linux')
    uname_m=$(uname -m 2>/dev/null || printf 'x86_64')
    case "$uname_s" in
        Linux*)
            if [[ -n "${TERMUX_VERSION:-}" || "${PREFIX:-}" == *com.termux* ]]; then
                OS_KIND="termux"; OS_LABEL="Termux"
            else
                OS_KIND="linux"; OS_LABEL="Linux"
            fi
            ;;
        Darwin*) OS_KIND="macos"; OS_LABEL="macOS" ;;
        MINGW*|MSYS*|CYGWIN*) OS_KIND="windows"; OS_LABEL="Windows / Git Bash" ;;
        *) OS_KIND="linux"; OS_LABEL="$uname_s" ;;
    esac
    case "$uname_m" in
        x86_64|amd64|AMD64) HOST_ARCH="x86_64" ;;
        aarch64|arm64|ARM64) HOST_ARCH="aarch64" ;;
        i386|i486|i586|i686) HOST_ARCH="i386" ;;
        armv7*|armv8l) HOST_ARCH="arm" ;;
        riscv64) HOST_ARCH="riscv64" ;;
        ppc64le|ppc64) HOST_ARCH="ppc64" ;;
        *) HOST_ARCH="$uname_m" ;;
    esac
}

init_paths() {
    local xdg_config xdg_state
    xdg_config="${XDG_CONFIG_HOME:-$HOME/.config}"
    xdg_state="${XDG_STATE_HOME:-$HOME/.local/state}"
    CONF_DIR="${QEMU_MANAGER_SCRIPT_DIR:-$HOME/config}"
    PROFILE_DIR="$xdg_config/termux-qemu-tool/profiles"
    RUNTIME_DIR="$xdg_state/termux-qemu-tool"
    GLOBAL_LOG="${QEMU_MANAGER_LOG:-$HOME/qemu-run.log}"
    DEFAULT_VM_ROOT="${QEMU_VM_ROOT:-$HOME/qemu}"
    if [[ "$OS_KIND" == "termux" && -d /storage/emulated/0 ]]; then
        STORAGE_ROOT="/storage/emulated/0"
    else
        STORAGE_ROOT="$HOME"
    fi
    BACKTITLE="$APP_NAME v$APP_VERSION [$OS_LABEL]"
    mkdir -p "$PROFILE_DIR" "$RUNTIME_DIR/logs" "$CONF_DIR" 2>/dev/null || true
}

native_path() {
    if [[ "$OS_KIND" == "windows" ]] && command -v cygpath >/dev/null 2>&1; then
        cygpath -m -- "$1"
    else
        printf '%s' "$1"
    fi
}

# QEMU 的 key=value 参数使用逗号分隔，值里的逗号需要写成两个逗号。
qemu_escape() {
    local s="$1"
    s="${s//,/,,}"
    printf '%s' "$s"
}

qemu_drive_path() {
    qemu_escape "$(native_path "$1")"
}

file_exists() { [[ -n "$1" && -f "$1" ]]; }

# Windows 安装包通常把 QEMU 放到 Program Files，即使当前会话的 PATH 尚未刷新。
fixed_qemu_bin() {
    local arch="$1" cand
    [[ "${QEMU_MANAGER_FIXED_LOOKUP:-1}" == "0" ]] && return 1
    if [[ "$OS_KIND" == "windows" ]]; then
        for cand in \
            "/c/Program Files/qemu/qemu-system-$arch.exe" \
            "/c/Program Files (x86)/qemu/qemu-system-$arch.exe" \
            "/c/msys64/mingw64/bin/qemu-system-$arch.exe" \
            "/c/msys64/ucrt64/bin/qemu-system-$arch.exe" \
            "/c/msys64/clang64/bin/qemu-system-$arch.exe"; do
            if [[ -x "$cand" ]]; then printf '%s' "$cand"; return 0; fi
        done
    fi
    return 1
}

# 生成命令时使用的 QEMU 可执行文件：用户覆盖 > PATH > Windows 常见安装位置 > 默认命令名。
resolve_qemu_bin() {
    local arch="$1" cand
    if [[ -n "$QEMU_BIN" ]]; then printf '%s' "$QEMU_BIN"; return 0; fi
    if [[ "${QEMU_MANAGER_LOOKUP:-1}" != "0" ]] && command -v "qemu-system-$arch" >/dev/null 2>&1; then
        command -v "qemu-system-$arch"
        return 0
    fi
    if cand=$(fixed_qemu_bin "$arch" 2>/dev/null); then printf '%s' "$cand"; return 0; fi
    printf 'qemu-system-%s' "$arch"
}

pid_file_path() { printf '%s/%s.pid' "$RUNTIME_DIR" "$CURRENT_PROFILE"; }
vm_log_path() { printf '%s/logs/%s.log' "$RUNTIME_DIR" "$CURRENT_PROFILE"; }
serial_log_path() { printf '%s/logs/%s.serial.log' "$RUNTIME_DIR" "$CURRENT_PROFILE"; }

ui_tool_name() {
    case "$UI_TOOL" in
        dialog) printf 'dialog' ;;
        whiptail) printf 'whiptail' ;;
        *) printf '内置文本界面' ;;
    esac
}

ui_detect_tool() {
    if [[ -n "${QEMU_UI_TOOL:-}" ]]; then
        UI_TOOL="$QEMU_UI_TOOL"
    elif [[ ! -t 0 || ! -t 1 || "${TERM:-dumb}" == "dumb" ]]; then
        UI_TOOL="none"
    elif command -v dialog >/dev/null 2>&1; then
        UI_TOOL="dialog"
    elif command -v whiptail >/dev/null 2>&1; then
        UI_TOOL="whiptail"
    else
        UI_TOOL="none"
    fi
    case "$UI_TOOL" in
        dialog|whiptail|none) ;;
        *) UI_TOOL="none" ;;
    esac
}

term_rows() {
    local r=""
    r=$(tput lines 2>/dev/null || true)
    [[ "$r" =~ ^[0-9]+$ ]] || r="${LINES:-24}"
    [[ "$r" =~ ^[0-9]+$ ]] && (( r >= 8 )) || r=24
    printf '%s' "$r"
}

term_cols() {
    local c=""
    c=$(tput cols 2>/dev/null || true)
    [[ "$c" =~ ^[0-9]+$ ]] || c="${COLUMNS:-80}"
    [[ "$c" =~ ^[0-9]+$ ]] && (( c >= 20 )) || c=80
    printf '%s' "$c"
}

_ui_prompt_lines() {
    local s="$1" count=1
    while [[ "$s" == *$'\n'* ]]; do
        s="${s#*$'\n'}"
        count=$((count + 1))
    done
    printf '%s' "$count"
}

_ui_clear() {
    if [[ "$NO_CLEAR" != "1" && -t 1 ]]; then
        clear 2>/dev/null || true
    fi
}

_ui_header() {
    printf '\n========== %s ==========\n\n' "$1"
}

# 源代码/提示中的字面量 \n 转为真正换行；Windows 路径请优先用 / 或文件选择器。
_ui_text() {
    local s="$1"
    s="${s//\\n/$'\n'}"
    printf '%s' "$s"
}

ui_msg() {
    local title="$1" message
    message=$(_ui_text "$2")
    if [[ "$UI_TOOL" == "dialog" || "$UI_TOOL" == "whiptail" ]]; then
        local rows cols h w pl
        rows=$(term_rows); cols=$(term_cols)
        pl=$(_ui_prompt_lines "$message")
        h=$((pl + 7)); (( h > rows - 2 )) && h=$((rows - 2)); (( h < 8 )) && h=8
        w=$((cols - 4)); (( w > 86 )) && w=86; (( w < 40 )) && w=40
        "$UI_TOOL" --clear --backtitle "$BACKTITLE" --title "$title" \
            --output-fd 1 --msgbox "$message" "$h" "$w" >/dev/null 2>&1 || true
    else
        _ui_clear
        _ui_header "$title"
        printf '%s\n\n' "$message"
        if [[ -t 0 ]]; then
            read -r -p "按 Enter 继续..." _ || true
        fi
    fi
    return 0
}

# ui_yesno 标题 内容 [yes]；默认 No。返回 0=是，1=否/取消。
ui_yesno() {
    local title="$1" message default_yes="${3:-no}"
    message=$(_ui_text "$2")
    if [[ "$UI_TOOL" == "dialog" || "$UI_TOOL" == "whiptail" ]]; then
        local rows cols h w pl
        rows=$(term_rows); cols=$(term_cols)
        pl=$(_ui_prompt_lines "$message")
        h=$((pl + 7)); (( h > rows - 2 )) && h=$((rows - 2)); (( h < 8 )) && h=8
        w=$((cols - 4)); (( w > 86 )) && w=86; (( w < 40 )) && w=40
        local -a extra=()
        [[ "$default_yes" == "yes" ]] || extra=(--defaultno)
        "$UI_TOOL" --clear --backtitle "$BACKTITLE" --title "$title" \
            --output-fd 1 "${extra[@]}" --yesno "$message" "$h" "$w" >/dev/null 2>&1
        return $?
    fi
    local hint="[y/N]" answer=""
    [[ "$default_yes" == "yes" ]] && hint="[Y/n]"
    _ui_clear
    _ui_header "$title"
    printf '%s\n\n' "$message"
    if ! IFS= read -r -p "确认 $hint: " answer; then
        return 1
    fi
    case "$answer" in
        y|Y|yes|YES|Yes) return 0 ;;
        n|N|no|NO|No) return 1 ;;
        "") [[ "$default_yes" == "yes" ]] && return 0 || return 1 ;;
        *) return 1 ;;
    esac
}

# ui_input 标题 提示 [默认值]；结果在 UI_RESULT。取消返回 1。
ui_input() {
    local title="$1" prompt default="${3:-}"
    prompt=$(_ui_text "$2")
    if [[ "$UI_TOOL" == "dialog" || "$UI_TOOL" == "whiptail" ]]; then
        local rows cols h w pl out rc
        rows=$(term_rows); cols=$(term_cols)
        pl=$(_ui_prompt_lines "$prompt")
        h=$((pl + 7)); (( h > rows - 2 )) && h=$((rows - 2)); (( h < 8 )) && h=8
        w=$((cols - 4)); (( w > 86 )) && w=86; (( w < 42 )) && w=42
        out=$("$UI_TOOL" --clear --backtitle "$BACKTITLE" --title "$title" \
            --output-fd 1 --inputbox "$prompt" "$h" "$w" "$default")
        rc=$?
        UI_RESULT="${out%$'\r'}"
        [[ $rc -eq 0 ]] || return 1
        return 0
    fi
    local answer=""
    _ui_clear
    _ui_header "$title"
    printf '%s\n' "$prompt"
    if [[ -t 0 ]]; then
        printf '当前值: %s\n' "${default:-（空）}"
        IFS= read -r -e -i "$default" -p "> " answer || return 1
    else
        IFS= read -r -p "> " answer || return 1
        [[ -z "$answer" ]] && answer="$default"
    fi
    UI_RESULT="$answer"
    return 0
}

# ui_password 标题 提示；结果在 UI_RESULT。取消返回 1。
ui_password() {
    local title="$1" prompt
    prompt=$(_ui_text "$2")
    if [[ "$UI_TOOL" == "dialog" || "$UI_TOOL" == "whiptail" ]]; then
        local rows cols h w out rc
        rows=$(term_rows); cols=$(term_cols)
        h=10; (( h > rows - 2 )) && h=$((rows - 2))
        w=$((cols - 4)); (( w > 78 )) && w=78; (( w < 42 )) && w=42
        out=$("$UI_TOOL" --clear --backtitle "$BACKTITLE" --title "$title" \
            --output-fd 1 --passwordbox "$prompt" "$h" "$w")
        rc=$?
        UI_RESULT="${out%$'\r'}"
        [[ $rc -eq 0 ]] || return 1
        return 0
    fi
    local answer=""
    _ui_clear
    _ui_header "$title"
    printf '%s\n' "$prompt"
    IFS= read -r -s -p "> " answer || { printf '\n'; return 1; }
    printf '\n'
    UI_RESULT="$answer"
    return 0
}

# ui_menu 标题 提示 标签 描述 [标签 描述 ...]；结果在 UI_RESULT。取消/退出返回 1。
ui_menu() {
    local title="$1" prompt
    prompt=$(_ui_text "$2")
    shift 2
    local -a items=("$@")
    local n=$(($# / 2))
    (( n > 0 )) || return 1
    local rows cols tool
    rows=$(term_rows); cols=$(term_cols)
    tool="$UI_TOOL"
    if (( rows < 16 || cols < 50 )); then tool="none"; fi

    if [[ "$tool" == "dialog" || "$tool" == "whiptail" ]]; then
        local pl h w lh out rc
        pl=$(_ui_prompt_lines "$prompt")
        h=$((pl + n + 7)); (( h > rows - 2 )) && h=$((rows - 2)); (( h < 10 )) && h=10
        w=$((cols - 4)); (( w > 96 )) && w=96; (( w < 44 )) && w=44
        lh=$((h - pl - 7)); (( lh > n )) && lh=$n; (( lh < 3 )) && lh=3; (( lh > n )) && lh=$n
        out=$("$tool" --clear --backtitle "$BACKTITLE" --title "$title" \
            --output-fd 1 --menu "$prompt" "$h" "$w" "$lh" "${items[@]}")
        rc=$?
        UI_RESULT="${out%$'\r'}"
        (( rc == 0 )) || return 1
        return 0
    fi

    local answer="" i tag desc idx chosen
    while true; do
        _ui_clear
        _ui_header "$title"
        printf '%s\n\n' "$prompt"
        for ((i = 0; i < n; i++)); do
            tag="${items[$((i * 2))]}"
            desc="${items[$((i * 2 + 1))]}"
            printf '  %2d) [%-10s] %s\n' "$((i + 1))" "$tag" "$desc"
        done
        printf '\n输入序号或标签（q 取消）: '
        if ! IFS= read -r answer; then
            return 1
        fi
        [[ "$answer" == "q" || "$answer" == "Q" ]] && return 1
        [[ -z "$answer" ]] && continue
        chosen=""
        for ((i = 0; i < n; i++)); do
            tag="${items[$((i * 2))]}"
            if [[ "$answer" == "$tag" || "$answer" == "$((i + 1))" ]]; then
                chosen="$tag"; break
            fi
        done
        if [[ -n "$chosen" ]]; then
            UI_RESULT="$chosen"
            return 0
        fi
        printf '\n无效选择：%s\n' "$answer"
        sleep 0.4 2>/dev/null || true
    done
}

# ui_radiolist 标题 提示 标签 描述 ON/OFF [标签 描述 ON/OFF ...]；结果在 UI_RESULT。
ui_radiolist() {
    local title="$1" prompt
    prompt=$(_ui_text "$2")
    shift 2
    local -a raw=("$@") items=() dialog_items=()
    local n=$(($# / 3)) i tag desc state
    (( n > 0 )) || return 1
    for ((i = 0; i < n; i++)); do
        tag="${raw[$((i * 3))]}"
        desc="${raw[$((i * 3 + 1))]}"
        state="${raw[$((i * 3 + 2))]}"
        dialog_items+=("$tag" "$desc" "$state")
        if [[ "$state" == "ON" ]]; then
            items+=("$tag" "● $desc")
        else
            items+=("$tag" "○ $desc")
        fi
    done
    local rows cols
    rows=$(term_rows); cols=$(term_cols)
    if [[ "$UI_TOOL" == "dialog" || "$UI_TOOL" == "whiptail" ]] && (( rows >= 16 && cols >= 50 )); then
        local pl h w lh out rc
        pl=$(_ui_prompt_lines "$prompt")
        h=$((pl + n + 7)); (( h > rows - 2 )) && h=$((rows - 2)); (( h < 10 )) && h=10
        w=$((cols - 4)); (( w > 86 )) && w=86; (( w < 44 )) && w=44
        lh=$((h - pl - 7)); (( lh > n )) && lh=$n; (( lh < 2 )) && lh=2; (( lh > n )) && lh=$n
        out=$("$UI_TOOL" --clear --backtitle "$BACKTITLE" --title "$title" \
            --output-fd 1 --radiolist "$prompt" "$h" "$w" "$lh" "${dialog_items[@]}")
        rc=$?
        UI_RESULT="${out%$'\r'}"
        (( rc == 0 )) || return 1
        return 0
    fi
    local saved_tool="$UI_TOOL"
    UI_TOOL="none"
    ui_menu "$title" "$prompt" "${items[@]}"
    local rc=$?
    UI_TOOL="$saved_tool"
    return $rc
}

# ui_textbox 标题 文件路径
ui_textbox() {
    local title="$1" file="$2"
    if [[ ! -f "$file" ]]; then
        ui_msg "$title" "找不到内容文件：$file"
        return 1
    fi
    if [[ "$UI_TOOL" == "dialog" || "$UI_TOOL" == "whiptail" ]]; then
        local rows cols h w
        rows=$(term_rows); cols=$(term_cols)
        h=$((rows - 2)); (( h > 24 )) && h=24; (( h < 10 )) && h=10
        w=$((cols - 4)); (( w > 96 )) && w=96; (( w < 44 )) && w=44
        "$UI_TOOL" --clear --backtitle "$BACKTITLE" --title "$title" \
            --output-fd 1 --textbox "$file" "$h" "$w" >/dev/null 2>&1 || true
    else
        _ui_clear
        _ui_header "$title"
        printf '（显示最后 300 行）\n\n'
        tail -n 300 "$file" 2>/dev/null || true
        printf '\n'
        if [[ -t 0 ]]; then
            read -r -p "按 Enter 返回..." _ || true
        fi
    fi
    return 0
}

fallback_fselect() {
    local title="$1" start="$2"
    local dir="$start"
    [[ -d "$dir" ]] || dir=$(dirname "$dir" 2>/dev/null || printf '%s' "$HOME")
    [[ -d "$dir" ]] || dir="$HOME"
    local -a dirs files items=()
    local p name i answer choice saved_tool
    while true; do
        dirs=(); files=(); items=()
        for p in "$dir"/*; do
            [[ -e "$p" ]] || continue
            if [[ -d "$p" ]]; then dirs+=("$p"); else files+=("$p"); fi
        done
        [[ "$dir" != "/" ]] && items+=("U" ".. 上级目录")
        items+=("M" "手动输入完整路径")
        for ((i = 0; i < ${#dirs[@]}; i++)); do
            items+=("D$i" "[目录] $(basename "${dirs[$i]}")")
        done
        for ((i = 0; i < ${#files[@]}; i++)); do
            items+=("F$i" "[文件] $(basename "${files[$i]}")")
        done
        items+=("C" "取消")
        saved_tool="$UI_TOOL"; UI_TOOL="none"
        ui_menu "$title" "当前目录：$dir" "${items[@]}"
        local rc=$?
        UI_TOOL="$saved_tool"
        (( rc == 0 )) || return 1
        choice="$UI_RESULT"
        case "$choice" in
            C) return 1 ;;
            U) dir=$(dirname "$dir") ;;
            M)
                ui_input "输入路径" "请输入文件的完整路径；如果输入的是目录则打开该目录。" ""
                (( $? == 0 )) || continue
                answer="$UI_RESULT"
                if [[ -d "$answer" ]]; then dir="$answer"
                elif [[ -f "$answer" ]]; then UI_RESULT="$answer"; return 0
                else ui_msg "路径无效" "找不到：$answer"; fi
                ;;
            D*)
                i="${choice#D}"; dir="${dirs[$i]}"
                ;;
            F*)
                i="${choice#F}"; UI_RESULT="${files[$i]}"; return 0
                ;;
        esac
    done
}

# ui_fselect 标题 起始目录；结果在 UI_RESULT。
ui_fselect() {
    local title="$1" start="$2"
    [[ -d "$start" ]] || start="$HOME"
    if [[ "$UI_TOOL" == "dialog" || "$UI_TOOL" == "whiptail" ]]; then
        local rows cols h w out rc
        rows=$(term_rows); cols=$(term_cols)
        h=$((rows - 4)); (( h > 21 )) && h=21; (( h < 11 )) && h=11
        w=$((cols - 4)); (( w > 80 )) && w=80; (( w < 44 )) && w=44
        out=$("$UI_TOOL" --clear --backtitle "$BACKTITLE" --title "$title" \
            --output-fd 1 --fselect "$start/" "$h" "$w")
        rc=$?
        out="${out%$'\r'}"
        if (( rc != 0 )) || [[ -z "$out" ]]; then return 1; fi
        UI_RESULT="$out"
        return 0
    fi
    fallback_fselect "$title" "$start"
}

select_start_dir() {
    local hint="${1:-}"
    if [[ -n "$hint" && -d "$hint" ]]; then printf '%s' "$hint"; return; fi
    if [[ -n "$HDA" && -d "$(dirname "$HDA")" ]]; then printf '%s' "$(dirname "$HDA")"; return; fi
    if [[ -n "$CDROM" && -d "$(dirname "$CDROM")" ]]; then printf '%s' "$(dirname "$CDROM")"; return; fi
    if [[ -d "$DEFAULT_VM_ROOT" ]]; then printf '%s' "$DEFAULT_VM_ROOT"; return; fi
    printf '%s' "$STORAGE_ROOT"
}

ui_pick_file() {
    local title="$1" start="${2:-$(select_start_dir)}" picked
    [[ -d "$start" ]] || start="$STORAGE_ROOT"
    while true; do
        ui_fselect "$title" "$start" || return 1
        picked="$UI_RESULT"
        if [[ -d "$picked" ]]; then start="$picked"; continue; fi
        UI_RESULT="$picked"
        return 0
    done
}

# ---------------------------------------------------------------------------
# UEFI 固件发现与配置方案持久化
# ---------------------------------------------------------------------------

_fw_dir_known() {
    local d="$1" x
    for x in "${FW_DIRS[@]}"; do
        [[ "$x" == "$d" ]] && return 0
    done
    return 1
}

fw_add_dir() {
    local d="$1" real
    [[ -n "$d" && -d "$d" ]] || return 0
    real=$(cd "$d" 2>/dev/null && pwd -P) || return 0
    _fw_dir_known "$real" && return 0
    FW_DIRS+=("$real")
}

_fw_add_bin_share() {
    local q="$1" qpath bd cand
    [[ -n "$q" ]] || return 0
    if [[ "$q" == */* || "$q" == *\\* ]]; then
        qpath="$q"
    else
        qpath=$(command -v "$q" 2>/dev/null) || return 0
    fi
    [[ -n "$qpath" ]] || return 0
    bd=$(dirname "$qpath")
    for cand in \
        "$bd/../share/qemu" "$bd/../share" "$bd/share/qemu" "$bd/share" \
        "$bd/../Resources/qemu" "$bd/../Resources" "$bd/qemu"; do
        fw_add_dir "$cand"
    done
}

discover_firmware() {
    FW_DIRS=()
    local d
    [[ -n "${QEMU_FW_DIR:-}" ]] && fw_add_dir "$QEMU_FW_DIR"

    if [[ "$OS_KIND" == "termux" ]]; then
        fw_add_dir "${PREFIX:-}/share/qemu"
    fi
    for d in \
        /usr/share/qemu /usr/local/share/qemu /usr/share/OVMF /usr/share/AAVMF \
        /usr/share/edk2 /usr/share/edk2/x64 /usr/share/edk2/aarch64 /usr/share/edk2/ovmf \
        /usr/share/qemu-efi-aarch64 /usr/share/qemu-efi /usr/local/share/OVMF \
        /opt/homebrew/share/qemu /usr/local/opt/qemu/share/qemu \
        /c/Program\ Files/qemu/share/qemu /c/Program\ Files/qemu/share \
        /c/Program\ Files/qemu /c/Program\ Files\ \(x86\)/qemu/share/qemu \
        /c/msys64/mingw64/share/qemu /c/msys64/ucrt64/share/qemu \
        /c/msys64/clang64/share/qemu /c/msys64/mingw64/share \
        "$HOME/.local/share/qemu" "$HOME/.local/share/edk2"; do
        fw_add_dir "$d"
    done

    _fw_add_bin_share "$QEMU_BIN"
    _fw_add_bin_share "qemu-system-$TARGET_ARCH"
    _fw_add_bin_share "qemu-system-x86_64"
    _fw_add_bin_share "qemu-system-aarch64"
    local fixedbin
    fixedbin=$(fixed_qemu_bin "$TARGET_ARCH" 2>/dev/null || true)
    [[ -n "$fixedbin" ]] && _fw_add_bin_share "$fixedbin"
}

fw_find_in_dirs() {
    local name="$1" d
    for d in "${FW_DIRS[@]}"; do
        if [[ -f "$d/$name" ]]; then printf '%s' "$d/$name"; return 0; fi
    done
    return 1
}

_fw_list_role() {
    local arch="$1" role="$2" dir pat
    local -a pats=() args=()
    case "${arch}:${role}" in
        x86_64:code)
            pats=('*x86*code*.fd' 'OVMF_CODE*.fd' 'ovmf*code*.fd' '*x64*code*.fd') ;;
        x86_64:vars)
            pats=('*x86*vars*.fd' 'edk2-i386-vars.fd' 'OVMF_VARS*.fd' 'ovmf*vars*.fd' '*x64*vars*.fd') ;;
        aarch64:code)
            pats=('*aarch64*code*.fd' 'AAVMF_CODE*.fd' 'QEMU_EFI.fd' '*arm*code*.fd' '*aa64*code*.fd') ;;
        aarch64:vars)
            pats=('*aarch64*vars*.fd' 'AAVMF_VARS*.fd' '*arm*vars*.fd' '*aa64*vars*.fd') ;;
        *) return 0 ;;
    esac
    for pat in "${pats[@]}"; do
        if (( ${#args[@]} > 0 )); then args+=(-o); fi
        args+=(-iname "$pat")
    done
    discover_firmware
    for dir in "${FW_DIRS[@]}"; do
        while IFS= read -r pat; do
            [[ -f "$pat" ]] && printf '%s\n' "$pat"
        done < <(find "$dir" -maxdepth 1 -type f \( "${args[@]}" \) 2>/dev/null)
    done | LC_ALL=C sort -u
}

# 根据 CODE 文件名猜测同目录 VARS 文件；找不到时回退到该架构的第一份 VARS。
fw_matching_vars() {
    local code="$1" arch="$2" dir base cand
    dir=$(dirname "$code"); base=$(basename "$code")
    cand="${base/CODE/VARS}"; if [[ "$cand" != "$base" && -f "$dir/$cand" ]]; then printf '%s' "$dir/$cand"; return 0; fi
    cand="${base/code/vars}"; if [[ "$cand" != "$base" && -f "$dir/$cand" ]]; then printf '%s' "$dir/$cand"; return 0; fi
    cand=$(printf '%s' "$base" | sed 's/code/vars/g; s/CODE/VARS/g')
    if [[ "$cand" != "$base" && -f "$dir/$cand" ]]; then printf '%s' "$dir/$cand"; return 0; fi
    # x86 的 edk2 变量模板名称是 edk2-i386-vars.fd。
    if [[ "$arch" == "x86_64" && -f "$dir/edk2-i386-vars.fd" ]]; then
        printf '%s' "$dir/edk2-i386-vars.fd"; return 0
    fi
    # 优先同目录的变量模板，避免把不同固件包/不同尺寸的 CODE 和 VARS 配在一起。
    while IFS= read -r cand; do
        if [[ -n "$cand" && "$(dirname "$cand")" == "$dir" ]]; then printf '%s' "$cand"; return 0; fi
    done < <(_fw_list_role "$arch" vars)
    while IFS= read -r cand; do
        [[ -n "$cand" ]] && { printf '%s' "$cand"; return 0; }
    done < <(_fw_list_role "$arch" vars)
    return 1
}

# 自动选择一组匹配的 CODE/VARS，结果存放在 AUTO_FW_CODE / AUTO_FW_VARS。
auto_firmware_pair() {
    local arch="$1" pair code_name vars_name code vars
    AUTO_FW_CODE=""; AUTO_FW_VARS=""
    local -a pairs=()
    case "$arch" in
        x86_64)
            pairs=(
                'edk2-x86_64-code.fd|edk2-x86_64-vars.fd'
                'edk2-x86_64-code.fd|edk2-i386-vars.fd'
                'OVMF_CODE_4M.fd|OVMF_VARS_4M.fd'
                'OVMF_CODE.fd|OVMF_VARS.fd'
                'ovmf-x86_64-code.fd|ovmf-x86_64-vars.fd'
            ) ;;
        aarch64)
            pairs=(
                'edk2-aarch64-code.fd|edk2-aarch64-vars.fd'
                'AAVMF_CODE.fd|AAVMF_VARS.fd'
                'QEMU_EFI.fd|'
            ) ;;
        *) return 1 ;;
    esac
    discover_firmware
    for pair in "${pairs[@]}"; do
        code_name="${pair%%|*}"
        vars_name="${pair#*|}"
        code=$(fw_find_in_dirs "$code_name") || continue
        vars=""
        if [[ -n "$vars_name" ]]; then
            vars=$(fw_find_in_dirs "$vars_name" || true)
            # 这一对不匹配时继续尝试下一对（例如再用 edk2-i386-vars.fd 配对）。
            if [[ -z "$vars" ]]; then continue; fi
        else
            vars=$(fw_matching_vars "$code" "$arch" || true)
        fi
        AUTO_FW_CODE="$code"; AUTO_FW_VARS="$vars"
        return 0
    done
    while IFS= read -r code; do
        [[ -n "$code" ]] || continue
        vars=$(fw_matching_vars "$code" "$arch" || true)
        AUTO_FW_CODE="$code"; AUTO_FW_VARS="$vars"
        return 0
    done < <(_fw_list_role "$arch" code)
    return 1
}

# ---------------------------------------------------------------------------
# 配置方案
# ---------------------------------------------------------------------------

valid_profile_name() {
    [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]]
}

profile_file_path() { printf '%s/%s.conf' "$PROFILE_DIR" "$1"; }
profile_exists() { [[ -f "$(profile_file_path "$1")" ]]; }

list_profile_names() {
    local f
    for f in "$PROFILE_DIR"/*.conf; do
        [[ -f "$f" ]] || continue
        f=$(basename "$f" .conf)
        printf '%s\n' "$f"
    done
}

# 保存当前内存中的配置到 PROFILE_DIR/<name>.conf；不生成启动脚本、不弹窗。
save_profile_file() {
    local name="${1:-$CURRENT_PROFILE}" file tmp key i
    valid_profile_name "$name" || return 1
    mkdir -p "$PROFILE_DIR" || return 1
    file="$(profile_file_path "$name")"
    tmp="$file.tmp.$$"
    {
        printf '# QEMU VM Manager %s 配置方案；由程序生成，请用管理器修改。\n' "$APP_VERSION"
        printf '# schema=2\n'
        for key in "${CONFIG_KEYS[@]}"; do
            printf '%s=%s\n' "$key" "${!key}"
        done
        for ((i = 0; i < ${#EXTRA_DISKS[@]}; i++)); do
            printf 'EXTRA_DISK_%d=%s\n' "$i" "${EXTRA_DISKS[$i]}"
        done
    } > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
    chmod 600 "$tmp" 2>/dev/null || true
    mv -f -- "$tmp" "$file" 2>/dev/null || { rm -f "$tmp"; return 1; }
    return 0
}

# 从配置文件读入；使用白名单键，不执行配置文件内容。
load_profile_file() {
    local file="$1" line key val allowed k idx
    [[ -f "$file" ]] || return 1
    reset_defaults
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        [[ "$line" == *=* ]] || continue
        key="${line%%=*}"; val="${line#*=}"
        key="${key%$'\r'}"; val="${val%$'\r'}"
        allowed=0
        for k in "${CONFIG_KEYS[@]}"; do
            if [[ "$k" == "$key" ]]; then allowed=1; break; fi
        done
        if (( allowed == 1 )); then
            printf -v "$key" '%s' "$val"
        elif [[ "$key" =~ ^EXTRA_DISK_([0-9]+)$ ]]; then
            idx="${BASH_REMATCH[1]}"
            while (( ${#EXTRA_DISKS[@]} <= idx )); do EXTRA_DISKS+=(""); done
            EXTRA_DISKS[$idx]="$val"
        fi
    done < "$file"
    # 去除空槽位，保持顺序
    local -a clean=()
    for val in "${EXTRA_DISKS[@]}"; do [[ -n "$val" ]] && clean+=("$val"); done
    EXTRA_DISKS=("${clean[@]}")
    CURRENT_PROFILE=$(basename "$file" .conf)
    return 0
}

load_named_profile() {
    local name="$1" file
    valid_profile_name "$name" || return 1
    file=$(profile_file_path "$name")
    [[ -f "$file" ]] || return 1
    load_profile_file "$file" || return 1
    CURRENT_PROFILE="$name"
    return 0
}

profile_meta() {
    local file="$1" line key val arch="" mem="" smp="" display="" net=""
    file=$(profile_file_path "$file")
    while IFS= read -r line || [[ -n "$line" ]]; do
        key="${line%%=*}"; val="${line#*=}"; val="${val%$'\r'}"
        case "$key" in
            TARGET_ARCH) arch="$val" ;;
            MEM) mem="$val" ;;
            SMP) smp="$val" ;;
            DISPLAY_MODE) display="$val" ;;
            NET_MODE) net="$val" ;;
        esac
    done < "$file" 2>/dev/null
    printf '%s · %s MiB · %s vCPU · %s · %s' "${arch:-?}" "${mem:-?}" "${smp:-?}" "${display:-?}" "${net:-?}"
}

# 生成 ${CONF_DIR}/<profile>.sh 独立启动脚本；返回 1 时 BUILD_ERROR 有原因。
export_launcher_to() {
    local path="$1" key qcmd
    build_cmd foreground || return 1
    mkdir -p "$(dirname "$path")" || { BUILD_ERROR="无法创建目录：$(dirname "$path")"; return 1; }
    qcmd=$(printf '%q ' "${CMD[@]}")
    {
        printf '#!/usr/bin/env bash\n'
        printf '# Generated by %s v%s. Re-run from the manager to update.\n' "$APP_NAME" "$APP_VERSION"
        printf '# schema=2\n'
        for key in "${CONFIG_KEYS[@]}"; do
            printf '# %s=%s\n' "$key" "${!key}"
        done
        local i
        for ((i = 0; i < ${#EXTRA_DISKS[@]}; i++)); do
            printf '# EXTRA_DISK_%d=%s\n' "$i" "${EXTRA_DISKS[$i]}"
        done
        printf '\n# 启动命令（无需管理器即可执行）\n'
        printf '%s\n' "$qcmd"
    } > "$path" 2>/dev/null || { BUILD_ERROR="无法写入启动脚本：$path"; return 1; }
    chmod 700 "$path" 2>/dev/null || true
    return 0
}

# 解析 v1 的 # EXTRA_DISKS=('a' 'b') 注释。只接受单引号或双引号包裹的路径，
# 不使用 eval；极少数包含单引号的路径在 @Q 输出中会变成 $'...'，此处不保证支持。
_parse_legacy_extra_disks() {
    local rest="$1" parsed=0
    while [[ "$rest" =~ ^[[:space:]]*\'([^\']*)\' ]]; do
        EXTRA_DISKS+=("${BASH_REMATCH[1]}")
        rest="${rest:${#BASH_REMATCH[0]}}"
        parsed=1
    done
    while [[ "$rest" =~ ^[[:space:]]*\"([^\"]*)\" ]]; do
        EXTRA_DISKS+=("${BASH_REMATCH[1]}")
        rest="${rest:${#BASH_REMATCH[0]}}"
        parsed=1
    done
    return 0
}

# 导入 v1 或 v2 启动脚本注释中的配置。仅读取白名单键，不执行脚本。
import_legacy_script() {
    local file="$1" line key val old_uvars="" old_xcode="" old_xvars="" old_extras=""
    local is_v2=0 k allowed
    [[ -f "$file" ]] || return 1
    reset_defaults
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        if [[ "$line" == "# schema=2" || "$line" == "#schema=2" ]]; then is_v2=1; continue; fi
        if [[ "$line" =~ ^#[[:space:]]+EXTRA_DISKS=\((.*)\)[[:space:]]*$ ]]; then
            old_extras="${BASH_REMATCH[1]}"
            continue
        fi
        [[ "$line" =~ ^#[[:space:]]+([A-Z_][A-Z0-9_]*)=(.*)$ ]] || continue
        key="${BASH_REMATCH[1]}"; val="${BASH_REMATCH[2]}"
        if (( is_v2 == 0 )); then
            # 去掉 v1 注释中的一层引号；v2 的值是原样写入的，不能去引号。
            if [[ ${#val} -ge 2 && ( ( "${val:0:1}" == "'" && "${val: -1}" == "'" ) || ( "${val:0:1}" == '"' && "${val: -1}" == '"' ) ) ]]; then
                val="${val:1:${#val}-2}"
            fi
        fi

        allowed=0
        for k in "${CONFIG_KEYS[@]}"; do
            if [[ "$k" == "$key" ]]; then allowed=1; break; fi
        done
        if (( allowed == 1 )); then
            printf -v "$key" '%s' "$val"
            continue
        fi
        if [[ "$key" =~ ^EXTRA_DISK_[0-9]+$ ]]; then
            EXTRA_DISKS+=("$val")
            continue
        fi
        case "$key" in
            DNS_MAIN) NET_DNS_MAIN="$val" ;;
            CUSTOM_ARGS) EXTRA_ARGS="$val" ;;
            UEFI_VARS) old_uvars="$val" ;;
            X86_OVMF_CODE) old_xcode="$val" ;;
            X86_OVMF_VARS) old_xvars="$val" ;;
        esac
    done < "$file"
    if (( is_v2 == 0 )); then
        [[ -n "$old_extras" ]] && _parse_legacy_extra_disks "$old_extras"
        # v1 的旧字段别名；仅当没有对应的新字段时生效。
        if [[ "$TARGET_ARCH" == "aarch64" && -n "$old_uvars" ]]; then FW_VARS="$old_uvars"; fi
        if [[ "$TARGET_ARCH" == "x86_64" ]]; then
            [[ -n "$old_xcode" ]] && FW_CODE="$old_xcode"
            [[ -n "$old_xvars" ]] && FW_VARS="$old_xvars"
        fi
        # v1 没有拓扑字段；按总核数初始化，避免把旧值套进新的拓扑校验。
        if [[ "$SMP" =~ ^[0-9]+$ ]]; then
            SMP_CORES="$SMP"; SMP_SOCKETS="1"; SMP_THREADS="1"; SMP_MAX="0"
        fi
    fi
    return 0
}

list_legacy_scripts() {
    local f
    for f in "$CONF_DIR"/*.sh; do
        [[ -f "$f" ]] || continue
        printf '%s\n' "$f"
    done
}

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
