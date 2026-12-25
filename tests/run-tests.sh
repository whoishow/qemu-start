#!/usr/bin/env bash
# 轻量级离线测试：不启动真实 QEMU；重点验证命令生成、配置、固件发现与文本界面回退。
set -u

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$ROOT/termux-qemu-tool.sh"
TEST_ROOT=$(mktemp -d 2>/dev/null || mktemp -d -t qemu-manager-test)
PASS=0
FAIL=0
CLEANUP_DIRS=("$TEST_ROOT")

cleanup() {
    local d
    for d in "${CLEANUP_DIRS[@]}"; do [[ -n "$d" ]] && rm -rf -- "$d" 2>/dev/null || true; done
}
trap cleanup EXIT

pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$1"; }

assert_eq() {
    local expected="$1" actual="$2" name="$3"
    if [[ "$expected" == "$actual" ]]; then pass; else fail "$name (expected [$expected], got [$actual])"; fi
}
assert_contains() {
    local haystack="$1" needle="$2" name="$3"
    if [[ "$haystack" == *"$needle"* ]]; then pass; else fail "$name (missing [$needle])"; fi
}
assert_not_contains() {
    local haystack="$1" needle="$2" name="$3"
    if [[ "$haystack" != *"$needle"* ]]; then pass; else fail "$name (unexpected [$needle])"; fi
}
assert_rc() {
    local expected="$1" actual="$2" name="$3"
    if (( expected == actual )); then pass; else fail "$name (expected rc $expected, got $actual)"; fi
}

# 先把 HOME 指向临时目录，避免 source 时默认路径解析到真实用户目录。
export HOME="$TEST_ROOT/home"
export QEMU_MANAGER_FIXED_LOOKUP="0"
export QEMU_MANAGER_LOOKUP="0"
mkdir -p "$HOME"
# shellcheck source=../termux-qemu-tool.sh
source "$SCRIPT"

# 为测试隔离所有状态目录，不碰用户真实配置。必须在 source 之后设置。
PROFILE_DIR="$TEST_ROOT/profiles"
RUNTIME_DIR="$TEST_ROOT/state"
CONF_DIR="$TEST_ROOT/config"
DEFAULT_VM_ROOT="$TEST_ROOT/vms"
GLOBAL_LOG="$TEST_ROOT/run.log"
STORAGE_ROOT="$TEST_ROOT"
mkdir -p "$PROFILE_DIR" "$RUNTIME_DIR/logs" "$CONF_DIR" "$DEFAULT_VM_ROOT"
unset QEMU_FW_DIR QEMU_BIN QEMU_IMG QEMU_UI_TOOL 2>/dev/null || true
UI_TOOL="none"
NO_CLEAR="1"
detect_platform
CURRENT_PROFILE="default"

cmd_has_exact() {
    local want="$1" a
    for a in "${CMD[@]}"; do [[ "$a" == "$want" ]] && return 0; done
    return 1
}
cmd_arg_after() {
    local key="$1" i
    for ((i = 0; i + 1 < ${#CMD[@]}; i++)); do
        if [[ "${CMD[$i]}" == "$key" ]]; then printf '%s' "${CMD[$((i + 1))]}"; return 0; fi
    done
    return 1
}
assert_has_arg() { if cmd_has_exact "$1"; then pass; else fail "$2 (missing exact arg [$1])"; fi; }
assert_no_arg() { if ! cmd_has_exact "$1"; then pass; else fail "$2 (unexpected exact arg [$1])"; fi; }
assert_arg_after() {
    local key="$1" expected="$2" name="$3" actual
    actual=$(cmd_arg_after "$key" || true)
    assert_eq "$expected" "$actual" "$name"
}
assert_arg_contains() {
    local key="$1" needle="$2" name="$3" actual
    actual=$(cmd_arg_after "$key" || true)
    assert_contains "$actual" "$needle" "$name"
}
reset_scenario() {
    reset_defaults
    CURRENT_PROFILE="default"
    TARGET_ARCH="x86_64"; MACHINE="pc"; CPU="auto"; ACCEL="tcg"; UEFI_ENABLED="off"
    QEMU_BIN=""
}

# ---------------------------------------------------------------------------
printf '== 0. 单文件构建检查 ==\n'
if bash -n "$SCRIPT"; then pass; else fail "bundled script syntax"; fi
if LC_ALL=C grep -q $'\r' "$SCRIPT"; then fail "bundled script contains CR"; else pass; fi
if LC_ALL=C grep -Eq 'REMOTE_SHA256_URL|sha256sum\.txt|sha256_of' "$SCRIPT"; then
    fail "update still contains SHA-256 verification/dead code"
else
    pass
fi
if LC_ALL=C grep -q 'raw.githubusercontent.com/whoishow/qemu-start/main' "$SCRIPT" && ! LC_ALL=C grep -q 'whoishow/termux-qemu-tool' "$SCRIPT"; then
    pass
else
    fail "update/about URLs still reference the old repository name"
fi
BUNDLE_CHECK="$TEST_ROOT/bundle-from-src.sh"
: > "$BUNDLE_CHECK"
bfirst=1
for bf in "$ROOT"/src/[0-9][0-9]-*.sh; do
    if (( bfirst == 0 )); then printf '\n' >> "$BUNDLE_CHECK"; fi
    cat "$bf" >> "$BUNDLE_CHECK"
    bfirst=0
done
if cmp -s "$BUNDLE_CHECK" "$SCRIPT"; then pass; else fail "termux-qemu-tool.sh 与 src/*.sh 不同步，请运行 bash build.sh"; fi

# ---------------------------------------------------------------------------
printf '== 1. 默认命令 / 后台命令 ==\n'
reset_scenario
if build_cmd foreground; then pass; else fail "default build_cmd: $BUILD_ERROR"; fi
assert_arg_after "-M" "pc" "machine arg"
assert_arg_after "-accel" "tcg,thread=multi" "tcg accel arg"
assert_arg_after "-cpu" "max" "auto cpu with tcg"
assert_arg_after "-smp" "cpus=2,sockets=1,cores=2,threads=1" "smp topology arg"
assert_arg_after "-m" "2048" "memory arg"
assert_arg_after "-rtc" "base=utc,clock=host" "rtc arg"
assert_arg_after "-boot" "order=c" "boot order without cdrom"
assert_has_arg "VGA" "default GPU maps std to VGA"
assert_has_arg "user,id=net0,hostname=qemu-vm,dns=223.5.5.5,hostfwd=tcp:127.0.0.1:2222-:22" "user netdev"
assert_not_contains "$(cmd_arg_after -netdev || true)" ",dns=8.8.8.8" "user netdev exposes only one dns= address"
assert_arg_after "-vnc" "127.0.0.1:0" "vnc arg"
assert_arg_after "-serial" "stdio" "foreground serial"
assert_no_arg "-pidfile" "foreground should not add pidfile"
if [[ "$(cmd_arg_after -display)" == "none" ]]; then pass; else fail "vnc display none"; fi

reset_scenario
BOOT_MENU="1"; BOOT_ORDER="auto"; CDROM="$TEST_ROOT/install.iso"; : > "$CDROM"
if build_cmd background; then pass; else fail "background build_cmd: $BUILD_ERROR"; fi
assert_arg_after "-boot" "order=dc,menu=on" "boot order auto with iso and menu"
assert_arg_after "-serial" "file:$(native_path "$(serial_log_path)")" "background serial file"
assert_arg_after "-pidfile" "$(native_path "$(pid_file_path)")" "background pidfile"
assert_not_contains "$(cmd_arg_after -serial || true)" "stdio" "background serial not stdio"
assert_has_arg "-cdrom" "cdrom added"
assert_arg_after "-cdrom" "$(native_path "$CDROM")" "cdrom path uses native path"

# ---------------------------------------------------------------------------
printf '== 2. 网络、VNC 密码隐藏与非法参数 ==\n'
reset_scenario
: > "$TEST_ROOT/a.qcow2"; : > "$TEST_ROOT/b.qcow2"
MODERN_QEMU="$TEST_ROOT/modern-qemu"
cat > "$MODERN_QEMU" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "-vnc" || "$1" == "-spice" ]] && [[ "$2" == "help" ]]; then
    printf 'options:\n  password-secret=<str>\n'
fi
exit 0
EOF
chmod +x "$MODERN_QEMU"
LEGACY_QEMU="$TEST_ROOT/legacy-qemu"
cat > "$LEGACY_QEMU" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "-vnc" || "$1" == "-spice" ]] && [[ "$2" == "help" ]]; then
    printf 'options:\n  password=<bool (on/off)>\n'
fi
exit 0
EOF
chmod +x "$LEGACY_QEMU"
QEMU_BIN="$MODERN_QEMU"
HDA="$TEST_ROOT/a.qcow2"; EXTRA_DISKS=("$TEST_ROOT/b.qcow2")
SSH_FORWARD_PORT="2223"; SSH_FORWARD_ADDR="127.0.0.1"
NET_EXTRA_HOSTFWD="tcp:127.0.0.1:8080-:80,udp::5353-:53"
VNC_PASSWD="pass1234"
if build_cmd foreground; then pass; else fail "network build: $BUILD_ERROR"; fi
assert_arg_after "-netdev" "user,id=net0,hostname=qemu-vm,dns=223.5.5.5,hostfwd=tcp:127.0.0.1:2223-:22,hostfwd=tcp:127.0.0.1:8080-:80,hostfwd=udp::5353-:53" "multiple hostfwd rules"
assert_arg_after "-vnc" "127.0.0.1:0,password-secret=vncsecret0" "modern vnc password-secret arg"
assert_contains "$(printf '%s\n' "${CMD[@]}")" "secret,id=vncsecret0,data=pass1234,format=raw" "modern vnc secret object"
assert_contains "$(printf '%s\n' "${CMD[@]}")" "virtio-net-pci,netdev=net0" "nic netdev binding"
redacted=$(redact_command "${CMD[@]}")
assert_not_contains "$redacted" "pass1234" "redacted command hides vnc password"
assert_contains "$redacted" "data=***" "redacted marker for secret object"
assert_contains "$(printf '%s\n' "${CMD[@]}")" "data=pass1234" "actual command keeps vnc secret for qemu"

# 旧版 QEMU 不识别 password-secret 时回退到旧的 password= 写法
reset_scenario; QEMU_BIN="$LEGACY_QEMU"; VNC_PASSWD="pass1234"
if build_cmd foreground; then pass; else fail "legacy vnc build: $BUILD_ERROR"; fi
assert_arg_after "-vnc" "127.0.0.1:0,password=pass1234" "legacy vnc password arg"
assert_not_contains "$(redact_command "${CMD[@]}")" "pass1234" "legacy vnc password redacted"

# 现代 SPICE 密码同样使用 secret 对象
reset_scenario; QEMU_BIN="$MODERN_QEMU"; DISPLAY_MODE="spice"; SPICE_PASSWD="spicepw"
if build_cmd foreground; then pass; else fail "modern spice build: $BUILD_ERROR"; fi
assert_arg_after "-spice" "port=5930,addr=127.0.0.1,password-secret=spicesecret0" "modern spice password-secret arg"
assert_contains "$(printf '%s\n' "${CMD[@]}")" "secret,id=spicesecret0,data=spicepw,format=raw" "modern spice secret object"
assert_not_contains "$(redact_command "${CMD[@]}")" "spicepw" "spice secret redacted"
assert_contains "$(redact_command "${CMD[@]}")" "id=spicesecret0,data=***" "spice redacted marker"

reset_scenario; SSH_FORWARD_PORT="70000"
if build_cmd foreground; then fail "invalid port should fail"; else pass; fi
assert_contains "$BUILD_ERROR" "SSH 转发端口" "invalid port message"

reset_scenario; SMP="4"; SMP_CORES="2"; SMP_SOCKETS="1"; SMP_THREADS="1"
if build_cmd foreground; then fail "bad topology should fail"; else pass; fi
assert_contains "$BUILD_ERROR" "拓扑不匹配" "bad topology message"

reset_scenario; NET_MAC="not-a-mac"
if build_cmd foreground; then fail "bad mac should fail"; else pass; fi
assert_contains "$BUILD_ERROR" "MAC" "bad mac message"

reset_scenario; NET_DNS_MAIN="999.1.1.1"
if build_cmd foreground; then fail "bad dns should fail"; else pass; fi
assert_contains "$BUILD_ERROR" "DNS" "bad dns message"

reset_scenario; VNC_PASSWD="123456789"
if build_cmd foreground; then fail "long vnc password should fail"; else pass; fi
assert_contains "$BUILD_ERROR" "VNC 密码" "long vnc password message"

reset_scenario; NET_EXTRA_HOSTFWD="http:1234"
if build_cmd foreground; then fail "bad hostfwd should fail"; else pass; fi

reset_scenario; HDA="$TEST_ROOT/does-not-exist.qcow2"
if build_cmd foreground; then fail "missing disk should fail"; else pass; fi
assert_eq "$EXIT_FILE_MISS" "$BUILD_ERROR_CODE" "missing disk error code"

# 带逗号的路径应被转义
reset_scenario; COMMA_DISK="$TEST_ROOT/disk,one.qcow2"; : > "$COMMA_DISK"; HDA="$COMMA_DISK"
if build_cmd foreground; then pass; else fail "comma path build: $BUILD_ERROR"; fi
assert_arg_contains "-drive" "file=$(qemu_escape "$(native_path "$COMMA_DISK")"),if=virtio" "comma escaped in drive path"

# ---------------------------------------------------------------------------
printf '== 2b. 磁盘接口 / 光驱 / 软盘的机器适配 ==\n'
COMBINED_ARGS=""
reset_scenario; DISK_IF="scsi"; HDA="$TEST_ROOT/a.qcow2"; EXTRA_DISKS=("$TEST_ROOT/b.qcow2"); CDROM="$TEST_ROOT/install.iso"
if build_cmd foreground; then pass; else fail "x86 scsi build: $BUILD_ERROR"; fi
COMBINED_ARGS=$(printf '%s\n' "${CMD[@]}")
assert_has_arg "virtio-scsi-pci,id=scsi0" "scsi adds virtio-scsi controller"
assert_has_arg "scsi-hd,drive=hd0,bus=scsi0.0" "scsi first disk device"
assert_has_arg "scsi-hd,drive=hd1,bus=scsi0.0" "scsi second disk device"
assert_has_arg "scsi-cd,drive=cd0,bus=scsi0.0" "scsi cdrom device"
assert_contains "$COMBINED_ARGS" "if=none,id=hd0" "scsi drive uses if=none"
assert_contains "$COMBINED_ARGS" "if=none,id=cd0,media=cdrom,readonly=on" "scsi cdrom drive options"
assert_not_contains "$COMBINED_ARGS" "if=scsi" "never emits unsupported -drive if=scsi"
assert_no_arg "-cdrom" "scsi mode does not use -cdrom shorthand"
assert_eq "1" "$(printf '%s\n' "${CMD[@]}" | grep -c '^virtio-scsi-pci,id=scsi0$' || true)" "only one scsi controller"

reset_scenario; TARGET_ARCH="aarch64"; MACHINE="virt"; UEFI_ENABLED="off"; HDA="$TEST_ROOT/a.qcow2"; CDROM="$TEST_ROOT/install.iso"
if build_cmd foreground; then pass; else fail "aarch64 virtio + cdrom build: $BUILD_ERROR"; fi
COMBINED_ARGS=$(printf '%s\n' "${CMD[@]}")
assert_contains "$COMBINED_ARGS" "virtio-scsi-pci,id=scsi0" "non-x86 cdrom adds scsi controller"
assert_has_arg "scsi-cd,drive=cd0,bus=scsi0.0" "non-x86 cdrom uses scsi-cd"
assert_no_arg "-cdrom" "non-x86 cdrom does not use x86 shorthand"
assert_contains "$(cmd_arg_after -drive || true)" "if=virtio" "non-x86 virtio disk still uses virtio"

reset_scenario; TARGET_ARCH="aarch64"; MACHINE="virt"; UEFI_ENABLED="off"; DISK_IF="scsi"; HDA="$TEST_ROOT/a.qcow2"; CDROM="$TEST_ROOT/install.iso"
if build_cmd foreground; then pass; else fail "aarch64 scsi build: $BUILD_ERROR"; fi
COMBINED_ARGS=$(printf '%s\n' "${CMD[@]}")
assert_contains "$COMBINED_ARGS" "scsi-hd,drive=hd0,bus=scsi0.0" "aarch64 scsi disk"
assert_contains "$COMBINED_ARGS" "scsi-cd,drive=cd0,bus=scsi0.0" "aarch64 scsi cdrom"
assert_eq "1" "$(printf '%s\n' "${CMD[@]}" | grep -c '^virtio-scsi-pci,id=scsi0$' || true)" "aarch64 one scsi controller"

reset_scenario; DISK_IF="ide"; HDA="$TEST_ROOT/a.qcow2"; CDROM="$TEST_ROOT/install.iso"
if build_cmd foreground; then pass; else fail "x86 ide build: $BUILD_ERROR"; fi
assert_contains "$(cmd_arg_after -drive || true)" "if=ide" "x86 ide disk allowed"
assert_arg_after "-cdrom" "$(native_path "$CDROM")" "x86 ide cdrom shorthand"

reset_scenario; TARGET_ARCH="aarch64"; MACHINE="virt"; UEFI_ENABLED="off"; DISK_IF="ide"
if build_cmd foreground; then fail "aarch64 ide should be rejected"; else pass; fi
assert_contains "$BUILD_ERROR" "IDE" "aarch64 ide rejection message"

: > "$TEST_ROOT/floppy.img"
reset_scenario; FLOPPY="$TEST_ROOT/floppy.img"
if build_cmd foreground; then pass; else fail "x86 floppy build: $BUILD_ERROR"; fi
assert_contains "$(printf '%s\n' "${CMD[@]}")" "if=floppy" "x86 floppy drive added"
reset_scenario; TARGET_ARCH="aarch64"; MACHINE="virt"; UEFI_ENABLED="off"; FLOPPY="$TEST_ROOT/floppy.img"
if build_cmd foreground; then fail "aarch64 floppy should be rejected"; else pass; fi
assert_contains "$BUILD_ERROR" "软盘" "aarch64 floppy rejection message"

# ---------------------------------------------------------------------------
printf '== 3. UEFI / 固件发现 / 架构相关命令 ==\n'
FWROOT="$TEST_ROOT/firmware"; mkdir -p "$FWROOT"
: > "$FWROOT/edk2-x86_64-code.fd"; : > "$FWROOT/edk2-i386-vars.fd"
: > "$FWROOT/edk2-aarch64-code.fd"; : > "$FWROOT/edk2-aarch64-vars.fd"
FWROOT_REAL=$(cd "$FWROOT" && pwd -P)
QEMU_FW_DIR="$FWROOT"
reset_scenario; QEMU_FW_DIR="$FWROOT"; UEFI_ENABLED="auto"; MACHINE="q35"
if build_cmd foreground; then pass; else fail "q35 auto uefi should find fake firmware: $BUILD_ERROR"; fi
assert_eq "1" "$UEFI_ACTIVE" "q35 auto activates uefi"
assert_eq "$FWROOT_REAL/edk2-x86_64-code.fd" "$UEFI_CODE_ACTIVE" "x86 code pair"
assert_eq "$RUNTIME_DIR/firmware/default-x86_64.vars.fd" "$UEFI_VARS_ACTIVE" "x86 auto vars uses writable runtime copy"
if cmp -s "$UEFI_VARS_ACTIVE" "$FWROOT_REAL/edk2-i386-vars.fd"; then pass; else fail "x86 vars copy matches template"; fi
pflash_args=()
for parg in "${CMD[@]}"; do [[ "$parg" == if=pflash* ]] && pflash_args+=("$parg"); done
assert_eq "2" "${#pflash_args[@]}" "two pflash drives for code and vars"
assert_contains "${pflash_args[0]:-}" "if=pflash,format=raw,readonly=on,file=" "pflash code arg"
assert_contains "${pflash_args[0]:-}" "edk2-x86_64-code.fd" "pflash code path"
assert_contains "${pflash_args[1]:-}" "if=pflash,format=raw,file=" "pflash writable vars arg"
assert_contains "${pflash_args[1]:-}" "default-x86_64.vars.fd" "pflash vars path uses runtime copy"

# UEFI 模式 auto + 手工固件：即使自动发现失败/不适用，也必须使用手工固件而不是静默回退 BIOS
reset_scenario; QEMU_FW_DIR="$FWROOT"; MACHINE="q35"; UEFI_ENABLED="auto"
FW_CODE="$FWROOT_REAL/edk2-x86_64-code.fd"; FW_VARS="$TEST_ROOT/manual-vars.fd"
cp "$FWROOT_REAL/edk2-i386-vars.fd" "$FW_VARS"
if build_cmd foreground; then pass; else fail "q35 auto + manual firmware build: $BUILD_ERROR"; fi
assert_eq "1" "$UEFI_ACTIVE" "auto mode honors manually specified firmware"
assert_eq "$FW_CODE" "$UEFI_CODE_ACTIVE" "auto mode keeps manual code path"
assert_eq "$FW_VARS" "$UEFI_VARS_ACTIVE" "auto mode keeps manual vars path"
assert_contains "$(printf '%s\n' "${CMD[@]}")" "if=pflash" "auto + manual firmware emits pflash"

reset_scenario; QEMU_FW_DIR="$FWROOT"; TARGET_ARCH="aarch64"; MACHINE="virt"; UEFI_ENABLED="on"; FW_CODE=""; FW_VARS=""
HDA="$TEST_ROOT/a.qcow2"
if build_cmd foreground; then pass; else fail "aarch64 build: $BUILD_ERROR"; fi
assert_eq "qemu-system-aarch64" "${CMD[0]}" "aarch64 binary"
assert_eq "1" "$UEFI_ACTIVE" "aarch64 uefi active"
assert_eq "$FWROOT_REAL/edk2-aarch64-code.fd" "$UEFI_CODE_ACTIVE" "aarch64 code pair"
assert_eq "$RUNTIME_DIR/firmware/default-aarch64.vars.fd" "$UEFI_VARS_ACTIVE" "aarch64 auto vars uses writable runtime copy"
if cmp -s "$UEFI_VARS_ACTIVE" "$FWROOT_REAL/edk2-aarch64-vars.fd"; then pass; else fail "aarch64 vars copy matches template"; fi
assert_arg_after "-device" "virtio-gpu-pci" "aarch64 auto gpu"
assert_arg_after "-M" "virt" "aarch64 machine"
assert_no_arg "-rtc" "no rtc option on aarch64"
assert_no_arg "-boot" "no x86 boot option on aarch64"
assert_has_arg "-device" "usb controller for aarch64 by default"
assert_arg_contains "-smp" "cpus=2" "aarch64 smp"

reset_scenario; TARGET_ARCH="aarch64"; MACHINE="virt"; UEFI_ENABLED="on"; FW_CODE="$TEST_ROOT/missing-code.fd"; FW_VARS=""
if build_cmd foreground; then fail "aarch64 without firmware should fail"; else pass; fi
assert_eq "$EXIT_FILE_MISS" "$BUILD_ERROR_CODE" "missing firmware error code"
assert_contains "$BUILD_ERROR" "UEFI" "missing firmware message"

reset_scenario; QEMU_FW_DIR="$FWROOT"; MACHINE="q35"; UEFI_ENABLED="on"; FW_CODE="$FWROOT_REAL/edk2-x86_64-code.fd"; FW_VARS=""
if build_cmd foreground; then pass; else fail "custom code auto vars: $BUILD_ERROR"; fi
assert_eq "$RUNTIME_DIR/firmware/default-x86_64.vars.fd" "$UEFI_VARS_ACTIVE" "custom code derives vars and copies them"
if cmp -s "$UEFI_VARS_ACTIVE" "$FWROOT_REAL/edk2-i386-vars.fd"; then pass; else fail "custom code vars copy matches derived template"; fi

reset_scenario; MACHINE="pc"; UEFI_ENABLED="on"
if build_cmd foreground; then fail "pc + uefi on should fail"; else pass; fi
assert_contains "$BUILD_ERROR" "q35" "pc uefi error mentions q35"

# Other architectures produce sane defaults (no firmware required)
for arch in riscv64 arm ppc64; do
    reset_scenario; TARGET_ARCH="$arch"; MACHINE="virt"; UEFI_ENABLED="off"; ACCEL="tcg"
    if [[ "$arch" == "ppc64" ]]; then MACHINE="pseries"; fi
    if build_cmd foreground; then pass; else fail "$arch build: $BUILD_ERROR"; fi
    assert_eq "qemu-system-$arch" "${CMD[0]}" "$arch binary"
    assert_eq "1" "$( [[ "$RESOLVED_GPU" == "VGA" || "$RESOLVED_GPU" == "virtio-gpu-pci" ]] && printf 1 || printf 0 )" "$arch auto gpu known"
done

# ---------------------------------------------------------------------------
printf '== 4. 配置方案读写与安全解析 ==\n'
reset_scenario
CURRENT_PROFILE="unit-test"
TARGET_ARCH="aarch64"; MACHINE="virt"; CPU="max"; ACCEL="tcg"
MEM="4096"; SMP="4"; SMP_SOCKETS="2"; SMP_CORES="2"; SMP_THREADS="1"; SMP_MAX="8"
VNC_PASSWD="abc123"; NET_DNS_MAIN="1.1.1.1"; APPEND="console=ttyS0 root=/dev/vda1 rw"
VM_NAME="demo vm"; EXTRA_ARGS="-device virtio-serial-pci -device virtserialport,chardev=ch0"
EXTRA_DISKS=("$TEST_ROOT/a.qcow2" "$TEST_ROOT/b.qcow2")
if save_profile_file "unit-test"; then pass; else fail "save profile"; fi
profile_path=$(profile_file_path "unit-test")
if [[ -f "$profile_path" ]]; then pass; else fail "profile file exists"; fi
reset_defaults
if load_profile_file "$profile_path"; then pass; else fail "load profile"; fi
assert_eq "unit-test" "$CURRENT_PROFILE" "profile name from file"
assert_eq "aarch64" "$TARGET_ARCH" "loaded arch"
assert_eq "4096" "$MEM" "loaded memory"
assert_eq "4" "$SMP" "loaded smp"
assert_eq "2" "$SMP_SOCKETS" "loaded sockets"
assert_eq "8" "$SMP_MAX" "loaded maxcpus"
assert_eq "abc123" "$VNC_PASSWD" "loaded password"
assert_eq "console=ttyS0 root=/dev/vda1 rw" "$APPEND" "value containing = and spaces"
assert_eq "demo vm" "$VM_NAME" "value containing spaces"
assert_eq "-device virtio-serial-pci -device virtserialport,chardev=ch0" "$EXTRA_ARGS" "extra args loaded"
assert_eq "2" "${#EXTRA_DISKS[@]}" "extra disk count"
assert_eq "$TEST_ROOT/a.qcow2 $TEST_ROOT/b.qcow2" "${EXTRA_DISKS[*]}" "extra disk values"

# 配置文件里的未知键/命令绝不能被执行
EVIL_MARK="$TEST_ROOT/evil-created"
cp "$profile_path" "$TEST_ROOT/evil.conf"
printf 'EVIL=$(touch %q)\n' "$EVIL_MARK" >> "$TEST_ROOT/evil.conf"
printf 'EXTRA_DISK_99=%s\n' "$TEST_ROOT/a.qcow2" >> "$TEST_ROOT/evil.conf"
load_profile_file "$TEST_ROOT/evil.conf"
if [[ ! -e "$EVIL_MARK" ]]; then pass; else fail "config file executed code"; fi
assert_eq "aarch64" "$TARGET_ARCH" "unknown config key ignored"
if [[ -f "$(profile_file_path unit-test)" ]]; then pass; else fail "saved profile still exists"; fi
assert_contains "$(list_profile_names)" "unit-test" "profile appears in list"
# 无效名称不允许保存
if save_profile_file "../escape"; then fail "unsafe profile name accepted"; else pass; fi

# ---------------------------------------------------------------------------
printf '== 5. 启动脚本导出与旧配置导入 ==\n'
reset_scenario
if export_launcher_to "$TEST_ROOT/launcher.sh"; then pass; else fail "export launcher: $BUILD_ERROR"; fi
if bash -n "$TEST_ROOT/launcher.sh"; then pass; else fail "launcher syntax"; fi
launcher_text=$(cat "$TEST_ROOT/launcher.sh")
assert_contains "$launcher_text" "#!/usr/bin/env bash" "launcher shebang"
assert_contains "$launcher_text" "# schema=2" "launcher schema metadata"
assert_contains "$launcher_text" "# TARGET_ARCH=x86_64" "launcher metadata for re-import"
assert_contains "$launcher_text" "qemu-system-x86_64" "launcher command"
if [[ -x "$TEST_ROOT/launcher.sh" ]]; then pass; else fail "launcher executable bit"; fi

LEGACY="$CONF_DIR/legacy-demo.sh"
: > "$TEST_ROOT/a.qcow2"
EVIL2="$TEST_ROOT/legacy-evil"
cat > "$LEGACY" <<EOF
#!/data/data/com.termux/files/usr/bin/bash
# TARGET_ARCH=x86_64
# MACHINE=pc
# CPU=qemu64
# SMP=3
# MEM=1536
# GPU=cirrus-vga
# SOUND_DEV=ac97
# HDA=$TEST_ROOT/a.qcow2
# CDROM=$TEST_ROOT/install.iso
# UEFI_VARS=
# X86_OVMF_CODE=
# X86_OVMF_VARS=
# VNC_LISTEN_ADDR=0.0.0.0
# VNC_DISPLAY=2
# VNC_PASSWD=pass1234
# NET_MODE=user
# DNS_MAIN=1.1.1.1
# DNS_ALT=1.0.0.1
# SSH_FORWARD_PORT=2223
# CUSTOM_ARGS='-device virtio-serial-pci'
# EXTRA_DISKS=('$TEST_ROOT/a.qcow2' '$TEST_ROOT/b.qcow2')
touch "$EVIL2"
EOF
if import_legacy_script "$LEGACY"; then pass; else fail "import legacy"; fi
assert_eq "x86_64" "$TARGET_ARCH" "legacy arch"
assert_eq "qemu64" "$CPU" "legacy cpu"
assert_eq "1536" "$MEM" "legacy mem"
assert_eq "3" "$SMP" "legacy smp"
assert_eq "3" "$SMP_CORES" "legacy topology normalized"
assert_eq "$TEST_ROOT/a.qcow2" "$HDA" "legacy hda"
assert_eq "0.0.0.0" "$VNC_LISTEN_ADDR" "legacy vnc addr"
assert_eq "2" "$VNC_DISPLAY" "legacy vnc display"
assert_eq "pass1234" "$VNC_PASSWD" "legacy vnc password"
assert_eq "1.1.1.1" "$NET_DNS_MAIN" "legacy dns mapping"
assert_eq "2223" "$SSH_FORWARD_PORT" "legacy ssh port"
assert_eq "-device virtio-serial-pci" "$EXTRA_ARGS" "legacy custom args"
assert_eq "2" "${#EXTRA_DISKS[@]}" "legacy extra disks imported"
assert_eq "$TEST_ROOT/a.qcow2 $TEST_ROOT/b.qcow2" "${EXTRA_DISKS[*]}" "legacy extra disk paths"
if [[ ! -e "$EVIL2" ]]; then pass; else fail "legacy script body executed"; fi
if build_cmd foreground; then pass; else fail "legacy config builds: $BUILD_ERROR"; fi
assert_has_arg "cirrus-vga" "legacy gpu passthrough"

# v2 导出的 .sh 再导入必须恢复全部配置（含附加磁盘），不能少字段
RT_SHARE="$TEST_ROOT/share"; mkdir -p "$RT_SHARE"
: > "$TEST_ROOT/fwcode.fd"; : > "$TEST_ROOT/fwvars.fd"; : > "$TEST_ROOT/vmlinuz"
: > "$TEST_ROOT/initrd.img"; : > "$TEST_ROOT/board.dtb"
reset_scenario
HDA="$TEST_ROOT/a.qcow2"; EXTRA_DISKS=("$TEST_ROOT/b.qcow2")
CDROM="$TEST_ROOT/install.iso"; DISK_IF="scsi"; DISK_FORMAT="qcow2"
TARGET_ARCH="x86_64"; MACHINE="q35"; CPU="max"; ACCEL="tcg"; UEFI_ENABLED="off"
FW_CODE="$TEST_ROOT/fwcode.fd"; FW_VARS="$TEST_ROOT/fwvars.fd"
BOOT_ORDER="cd"; BOOT_MENU="1"; GPU="virtio-vga"
DISPLAY_MODE="spice"; DISPLAY_FULLSCREEN="1"; DISPLAY_GL="1"
VNC_LISTEN_ADDR="0.0.0.0"; VNC_DISPLAY="5"; VNC_PASSWD="vncpass"
SPICE_LISTEN_ADDR="127.0.0.1"; SPICE_PORT="5931"; SPICE_PASSWD="spicepass"
SOUND_DEV="hda"; AUDIO_DRIVER="none"; KEYBOARD="zh-cn"
NET_MODE="user"; NIC_MODEL="e1000"; NET_MAC="52:54:00:12:34:56"; NET_HOSTNAME="roundtrip"; NET_DNS_MAIN="1.1.1.1"
SSH_FORWARD_ADDR="0.0.0.0"; SSH_FORWARD_PORT="2224"; NET_EXTRA_HOSTFWD="tcp:127.0.0.1:8080-:80,udp:127.0.0.1:5353-:53"
SHARE_DIR="$RT_SHARE"; SHARE_TAG="hostshare"; SHARE_READONLY="1"; SHARE_SECURITY="none"
RNG_ENABLED="1"; BALLOON_ENABLED="1"; USB_ENABLED="1"; USB_TABLET="0"; USB_KBD="1"; RTC_BASE="localtime"
VM_NAME="round trip"; VM_UUID="550e8400-e29b-41d4-a716-446655440000"
KERNEL="$TEST_ROOT/vmlinuz"; INITRD="$TEST_ROOT/initrd.img"; DTB="$TEST_ROOT/board.dtb"; APPEND="console=ttyS0 root=/dev/vda1 rw"
SERIAL_MODE="file"; START_BACKGROUND="1"; EXTRA_ARGS="-device virtio-serial-pci -device virtserialport,chardev=ch0"
MEM="3072"; SMP="4"; SMP_SOCKETS="2"; SMP_CORES="2"; SMP_THREADS="1"; SMP_MAX="8"
if save_profile_file "rt-original"; then pass; else fail "roundtrip original save"; fi
if export_launcher_to "$TEST_ROOT/roundtrip.sh"; then pass; else fail "roundtrip export: $BUILD_ERROR"; fi
reset_defaults
if import_legacy_script "$TEST_ROOT/roundtrip.sh"; then pass; else fail "roundtrip import"; fi
if save_profile_file "rt-imported"; then pass; else fail "roundtrip imported save"; fi
if cmp -s "$(profile_file_path rt-original)" "$(profile_file_path rt-imported)"; then pass
else fail "v2 export -> import round trip lost or changed config: $(diff -u "$(profile_file_path rt-original)" "$(profile_file_path rt-imported)" 2>/dev/null | head -n 8 | tr '\n' ' ')"; fi

# ---------------------------------------------------------------------------
printf '== 6. 文本界面回退与磁盘辅助函数 ==\n'
UI_TOOL="none"; NO_CLEAR="1"
ui_menu "test menu" "pick one" "A" "first" "B" "second" >/dev/null 2>&1 <<< "2"; rc=$?
assert_eq "0" "$rc" "fallback menu accepts index"
assert_eq "B" "$UI_RESULT" "fallback menu result by index"
ui_menu "test menu" "pick one" "A" "first" "B" "second" >/dev/null 2>&1 <<< "q"; rc=$?
assert_eq "1" "$rc" "fallback menu cancel q"
ui_menu "test menu" "pick one" "A" "first" "B" "second" >/dev/null 2>&1 <<< $'X\nA'; rc=$?
assert_eq "A" "$UI_RESULT" "fallback menu accepts tag after invalid input"
ui_input "input" "value" "def" >/dev/null 2>&1 <<< ""; rc=$?
assert_eq "0" "$rc" "fallback input rc"
assert_eq "def" "$UI_RESULT" "fallback input uses default on empty"
ui_input "input" "value" "def" >/dev/null 2>&1 <<< "new value"
assert_eq "new value" "$UI_RESULT" "fallback input accepts value"
converted=$(_ui_text 'line1\nline2')
assert_eq $'line1\nline2' "$converted" "message literal newline conversion"
assert_eq "2" "$(printf '%s\n' "$converted" | wc -l | tr -d ' ')" "message line count"

if valid_size 20G && valid_size 512M && ! valid_size 1.5G && ! valid_size 0G; then pass; else fail "valid_size checks"; fi
if valid_port 1 && valid_port 65535 && ! valid_port 0 && ! valid_port 70000; then pass; else fail "valid_port checks"; fi
if valid_ipv4 192.168.1.1 && ! valid_ipv4 999.1.1.1 && valid_mac 52:54:00:12:34:56 && ! valid_mac 52:54:00:12:34; then pass; else fail "address validators"; fi
if valid_hostfwd_list "tcp:127.0.0.1:8080-:80,udp::5353-:53" && ! valid_hostfwd_list "tcp::8080-:80,bad"; then pass; else fail "hostfwd validator"; fi

MOCKBIN="$TEST_ROOT/bin"; mkdir -p "$MOCKBIN"
cat > "$MOCKBIN/qemu-img" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "create" ]]; then
    printf 'mock-format=%s\nmock-size=%s\n' "$3" "$5" > "$4"
    exit 0
fi
exit 0
EOF
chmod +x "$MOCKBIN/qemu-img"
OLDPATH="$PATH"; PATH="$MOCKBIN:$PATH"
DISK_ERR=""
if create_disk_core "$TEST_ROOT/new-disk.qcow2" "20G" "qcow2"; then pass; else fail "create_disk_core with mock: $DISK_ERR"; fi
assert_contains "$(cat "$TEST_ROOT/new-disk.qcow2" 2>/dev/null || true)" "mock-format=qcow2" "disk create format argument"
assert_contains "$(cat "$TEST_ROOT/new-disk.qcow2" 2>/dev/null || true)" "mock-size=20G" "disk create size argument"
DISK_ERR=""
if create_disk_core "$TEST_ROOT/bad.qcow2" "nonsense" "qcow2"; then fail "bad size accepted by create_disk_core"; else pass; fi
assert_contains "$DISK_ERR" "容量" "bad size error"
assert_eq "0" "$( [[ -e "$TEST_ROOT/bad.qcow2" ]] && printf 1 || printf 0 )" "bad size did not create file"
PATH="$OLDPATH"

# 旧格式脚本出现在 legacy 列表中
assert_contains "$(list_legacy_scripts)" "$LEGACY" "legacy script listing"

# 已有运行中的方案时，命令行重复启动必须被拦截
reset_scenario
SAVED_OS_KIND="$OS_KIND"
OS_KIND="linux"
CURRENT_PROFILE="dup-test"
mkdir -p "$RUNTIME_DIR"
sleep 30 & DUP_SLEEP_PID=$!
printf '%s\n' "$DUP_SLEEP_PID" > "$(pid_file_path)"
dup_out=$(start_vm_cli background 2>&1); dup_rc=$?
kill "$DUP_SLEEP_PID" 2>/dev/null || true
wait "$DUP_SLEEP_PID" 2>/dev/null || true
rm -f "$(pid_file_path)" 2>/dev/null || true
OS_KIND="$SAVED_OS_KIND"
assert_eq "0" "$dup_rc" "duplicate run guard rc"
assert_contains "$dup_out" "已在运行" "duplicate run guard message"
assert_contains "$dup_out" "不会重复启动" "duplicate run guard explanation"

# ---------------------------------------------------------------------------
printf '== 7. CLI 端到端（子进程） ==\n'
CLI_HOME="$TEST_ROOT/cli-home"; mkdir -p "$CLI_HOME"
run_cli() {
    local _out _rc
    _out=$(printf '%s' "${CLI_STDIN:-}" | env HOME="$CLI_HOME" XDG_CONFIG_HOME="$CLI_HOME/.config" XDG_STATE_HOME="$CLI_HOME/.local/state" NO_CLEAR=1 "$BASH" "$SCRIPT" "$@" 2>&1)
    _rc=$?
    CLI_OUT="$_out"; CLI_RC="$_rc"
}
CLI_STDIN=""
run_cli --version
assert_eq "0" "$CLI_RC" "--version rc"
assert_contains "$CLI_OUT" "v2.0.0" "--version output"
run_cli --help
assert_eq "0" "$CLI_RC" "--help rc"
assert_contains "$CLI_OUT" "--print-cmd" "--help output"
assert_contains "$CLI_OUT" "--stop NAME" "--help stop usage"

mkdir -p "$CLI_HOME/.config/termux-qemu-tool/profiles"
printf 'TARGET_ARCH=x86_64\nMACHINE=pc\nACCEL=tcg\nUEFI_ENABLED=off\nMEM=1024\nVNC_DISPLAY=3\n' > "$CLI_HOME/.config/termux-qemu-tool/profiles/demo.conf"
run_cli --list
assert_eq "0" "$CLI_RC" "--list rc"
assert_contains "$CLI_OUT" "demo" "--list output"
run_cli --print-cmd --config "$CLI_HOME/.config/termux-qemu-tool/profiles/demo.conf"
assert_eq "0" "$CLI_RC" "--print-cmd rc"
assert_contains "$CLI_OUT" "qemu-system-x86_64" "--print-cmd qemu binary"
assert_contains "$CLI_OUT" "1024" "--print-cmd memory"
assert_contains "$CLI_OUT" "127.0.0.1:3" "--print-cmd vnc display"
run_cli --print-cmd --config "$CLI_HOME/.config/termux-qemu-tool/profiles/demo.conf" --background
assert_eq "0" "$CLI_RC" "--print-cmd background rc"
assert_contains "$CLI_OUT" "-pidfile" "--print-cmd background pidfile"
assert_not_contains "$CLI_OUT" "stdio" "--print-cmd background no stdio"
run_cli --stop demo
assert_eq "0" "$CLI_RC" "--stop not-running rc"
assert_contains "$CLI_OUT" "没有运行中" "--stop not-running output"
run_cli --config "$CLI_HOME/.config/termux-qemu-tool/profiles/demo.conf" --bogus
assert_eq "2" "$CLI_RC" "unknown option rc"
assert_contains "$CLI_OUT" "未知参数" "unknown option output"

# 无 dialog/whiptail 且非 TTY 时，主菜单自动回退到内置文本菜单并可由 EXIT 正常退出
CLI_STDIN=$'EXIT\n'
run_cli --config "$CLI_HOME/.config/termux-qemu-tool/profiles/demo.conf"
assert_eq "0" "$CLI_RC" "fallback main menu exit rc"
assert_contains "$CLI_OUT" "QEMU 虚拟机管理器" "fallback main menu header"
assert_contains "$CLI_OUT" "退出管理器" "fallback main menu exit option"
assert_contains "$CLI_OUT" "配置: demo" "fallback main menu status profile"
assert_contains "$CLI_OUT" "状态: 已停止" "fallback main menu stopped status"
CLI_STDIN=""

run_cli --check
if [[ "$CLI_RC" == "0" || "$CLI_RC" == "2" ]]; then pass; else fail "--check allowed rc (got $CLI_RC)"; fi
assert_contains "$CLI_OUT" "环境自检" "--check report header"
assert_contains "$CLI_OUT" "安装" "--check install hint"

# ---------------------------------------------------------------------------
printf '\n测试完成：通过 %d，失败 %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then exit 1; fi
exit 0
