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
