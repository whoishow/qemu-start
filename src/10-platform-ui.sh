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
