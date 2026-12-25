# QEMU VM Manager（原 Termux QEMU Tool）

一套用 **Bash + dialog/whiptail（可选）** 编写的 QEMU 虚拟机管理器，面向 **Termux、Linux、Windows（Git Bash / MSYS2）**，并尽量兼容 macOS。它不再把路径、固件和安装命令写死为 Termux：从 Android 手机到 Windows 桌面，都可以用同一份脚本来创建、配置、启动和管理虚拟机。

仓库地址：<https://github.com/whoishow/qemu-start>

> 当前版本：**v2.0.0（build 2026122501）**。这是对 v1.4 的完整重写，旧版启动脚本不会被删除，可在“配置方案 → 导入 v1 启动脚本”中迁移。
>
> v2 覆盖了绝大多数常用的 QEMU 系统模拟能力，并保留“额外 QEMU 原始参数”作为逃生口；但 QEMU 每个版本、每种宿主平台都有大量专属选项，**无法承诺穷举“所有 QEMU 功能”**。能力边界见[下文](#qemu-能力边界与原始参数)。

## 主要改进

- **重新布局界面**：主界面只显示 4 行状态摘要和 11 个一级入口；磁盘、UEFI/固件、CPU/内存、网络、显示/音频、高级设备分别进入分区菜单，不再把所有选项堆在一个超长菜单里。`dialog` 缺失时自动退回内置文本菜单。
- **路径与平台真正可移植**：不再要求 `#!/data/data/com.termux/...`；自动识别 Termux、Linux、macOS、Windows/Git Bash；配置、日志、PID、固件 NVRAM 副本都有独立目录。
- **UEFI 可启动**：自动发现 Termux、Linux、macOS、Windows（`C:\Program Files\qemu\share` 等）的 OVMF/AAVMF/edk2 固件；自动为每个方案生成可写的 NVRAM 副本，避免直接使用系统只读模板导致 `Could not open ... 拒绝访问`。
- **修复 v1 关键问题**：v1 的 `dialog ... 2>&1 >/dev/tty` 会错误捕获界面文本而不是选项；v2 用独立的 stdout/UI 通道。后台启动现在有 PID 文件、可优雅停止或强制结束；密码不再写入运行日志。
- **功能覆盖大幅扩展**：多架构、加速器、CPU 拓扑/热插拔、内存气球、磁盘接口/格式、ISO/软盘、VNC/SPICE/本地显示、音频、USB、user/tap/bridge/socket 网络、任意 hostfwd、9p 共享、直接内核启动、磁盘工具箱、快照等。
- **可脚本化**：提供 `--check`、`--list`、`--print-cmd`、`--run`、`--stop` 命令行模式；配置使用白名单键解析，不执行配置文件中的代码。

## 支持平台

| 平台 | 运行方式 | 加速器 | 界面 | 注意 |
|---|---|---|---|---|
| **Termux (Android)** | 原生 Bash + Termux 的 QEMU | TCG | dialog 或内置文本菜单 | 推荐通过 VNC 客户端连接；后台进程可能被 Android 回收，建议 `termux-wake-lock` |
| **Linux** | 原生 Bash | TCG；同架构且有 `/dev/kvm` 权限时自动 KVM | dialog / whiptail / 内置文本菜单 | tap/bridge 需要宿主网络权限和相应工具 |
| **Windows** | Git Bash / MSYS2 Bash + Windows 版 QEMU | TCG；WHPX 需在 Windows 中启用并探测通过 | 内置文本菜单（无需安装 dialog） | `termux-qemu-tool.cmd` 可双击启动；tap/bridge 与 9p 共享通常不可用 |
| **macOS** | Bash 4+ + QEMU（`brew install bash qemu dialog`） | 同架构自动 HVF，否则 TCG | dialog 或内置文本菜单 | 系统自带 Bash 3.2 不支持本脚本，请用 Homebrew 的新版 Bash 运行 |

脚本需要 **Bash 4 或更高版本**，以及 `qemu-img`、所选架构的 `qemu-system-<arch>`。`dialog`/`whiptail` 是可选依赖；两者都没有时使用内置文本菜单。

## 安装

### Termux

```bash
pkg update
pkg install -y dialog qemu-utils qemu-system-x86-64-headless qemu-system-aarch64-headless curl

# 进入你的项目下载目录后：
curl -fsSLO https://raw.githubusercontent.com/whoishow/qemu-start/main/termux-qemu-tool.sh
chmod +x termux-qemu-tool.sh
./termux-qemu-tool.sh
```

- Termux 的 x86_64 包名是 `qemu-system-x86-64-headless`（注意 `x86-64` 中有一个连字符），aarch64 包是 `qemu-system-aarch64-headless`；包名以 [Termux 主仓库包目录](https://mirror.bouwhuis.network/termux/apt/apt/termux-main/pool/main/q/) 为准。
- 只跑 ARM64 客户机时可以不安装 x86_64 模拟器，反之亦然；第一次启动时会给出缺少的组件和安装建议。
- 需要用手机屏幕操作可安装 VNC 客户端（如 bVNC、RealVNC Viewer），连接 `127.0.0.1:5900`（默认 VNC 显示编号 0）。
- 建议运行 `termux-wake-lock`，防止锁屏后 Android 挂起后台 QEMU。

### Linux

Debian / Ubuntu：

```bash
sudo apt update
sudo apt install -y qemu-system-x86 qemu-system-arm qemu-utils dialog curl
```

Fedora / RHEL 系：

```bash
sudo dnf install -y qemu-system-x86 qemu-system-aarch64 qemu-img dialog curl
```

Arch / Manjaro：

```bash
sudo pacman -S --needed qemu-full dialog curl
```

其他发行版请安装同等组件：QEMU system 模拟器（x86_64/aarch64）、`qemu-img`、`dialog`、`curl`。脚本的“工具 → 环境自检”也会给出当前发行版对应的安装命令。

装好后：

```bash
chmod +x termux-qemu-tool.sh
./termux-qemu-tool.sh
```

KVM 需要 `/dev/kvm` 对当前用户可读写，并且客户机架构与宿主架构匹配；否则加速器设为 `auto` 时退回 TCG。tap/bridge 网络还需要 `/dev/net/tun`、相应权限或 `qemu-bridge-helper`。

### Windows（Git Bash / MSYS2）

推荐用 `winget` 安装 QEMU 和 Git for Windows：

```powershell
winget install --id SoftwareFreedomConservancy.QEMU -e
winget install --id Git.Git -e
```

`SoftwareFreedomConservancy.QEMU` 包 ID 可在 [winget-pkgs 清单](https://github.com/microsoft/winget-pkgs/tree/master/manifests/s/SoftwareFreedomConservancy/QEMU) 查看。

然后下载本仓库（或 Release 压缩包），**双击 `termux-qemu-tool.cmd`**，或在 PowerShell / CMD 中运行：

```bat
termux-qemu-tool.cmd
termux-qemu-tool.cmd --check
termux-qemu-tool.cmd --run my-vm --background
```

说明：

- `.cmd` 会优先查找 `GIT_BASH` 环境变量，其次查找 `C:\Program Files\Git\bin\bash.exe` 等 Git for Windows 默认位置。也可直接运行 `"C:\Program Files\Git\bin\bash.exe" termux-qemu-tool.sh`。
- QEMU 安装在 `C:\Program Files\qemu` 时，即使当前终端 `PATH` 没有刷新，脚本也会自动找到 `qemu-system-*.exe`、`qemu-img.exe` 和 `share\edk2-*.fd` 固件；也支持 MSYS2 的 `mingw64`/`ucrt64`/`clang64` 目录。
- 如果 QEMU 安装在其他目录：把它加入 `PATH`，或在“高级 → QEMU 可执行文件”里填写完整路径。
- Windows 版 QEMU 通常不带 `dialog`，所以自动使用内置文本菜单。输入序号或标签即可操作（例如输入 `NEW` 或 `3`）。
- Windows 的 `C:\...` 路径请在提示框中优先使用文件选择器，或写成 `C:/...` 形式。脚本会把 QEMU 参数中的路径转换为 Windows 风格。
- 后台模式在 Windows 下通常需要“强制结束”才能停止 QEMU（管理器会先尝试优雅停止再询问），这是 Windows 控制台进程的行为。

### macOS（可选）

```bash
brew install bash qemu dialog curl
"$(brew --prefix)/bin/bash" ./termux-qemu-tool.sh
```

系统自带的 `/bin/bash` 是 3.2，不支持本脚本。macOS 上同架构客户机在 `auto` 下会使用 HVF；其余情况使用 TCG。

## 快速开始

1. 运行 `./termux-qemu-tool.sh`（Windows 双击 `.cmd`）。
2. 选择 **新建虚拟机向导**：依次输入方案名、架构、磁盘目录、磁盘容量、可选 ISO、内存和 vCPU。向导会创建 qcow2 磁盘、保存方案、导出独立启动脚本，并询问是否立即启动。
3. 向导默认采用 **后台 + VNC**：完成后用 VNC 客户端连接 `127.0.0.1:5900`（显示编号 0 对应 5900，编号 N 对应 5900+N）。
4. 如需在客户机里 SSH，默认转发到宿主 `127.0.0.1:2222` → 客户机 `:22`。具体命令会在启动确认和“运行信息”里显示：
   ```bash
   ssh -p 2222 用户名@127.0.0.1
   ```
5. 返回主菜单后，用 **停止虚拟机** 结束后台进程，或在“工具 → 运行日志”查看 QEMU 输出。

> 默认的 VNC 与 SSH 转发都只绑定 `127.0.0.1`。如果要从局域网访问，请在 VNC 设置中把监听地址改为 `0.0.0.0` 并设置密码，同时注意宿主防火墙。

## 功能地图

### 主菜单

| 入口 | 作用 |
|---|---|
| **RUN** | 启动虚拟机；读取当前方案并按前台/后台方式启动，启动前有参数确认和错误诊断 |
| **STOP** | 停止当前方案的后台虚拟机；先尝试终止，再询问是否强制结束 |
| **NEW** | 新建虚拟机向导（qcow2 + 可选 ISO + 内存/vCPU + 方案保存） |
| **PROFILES** | 切换、保存、另存为、删除方案；导入 v1 启动脚本；重新导出独立 `.sh` 启动脚本 |
| **STORAGE** | 主磁盘、附加磁盘、ISO、软盘、启动顺序、磁盘接口/格式、UEFI 固件与 NVRAM、快照 |
| **HARDWARE** | 架构、主板、CPU 型号、CPU 拓扑、内存、加速器、内存气球、USB、RTC |
| **DISPLAY** | 显卡、显示后端、VNC、SPICE、声卡、音频后端、全屏、OpenGL、键盘布局 |
| **NETWORK** | 网络模式、网卡型号、MAC、DHCP 主机名、DNS、SSH 端口转发、额外 hostfwd、TAP/网桥/Socket 参数 |
| **ADVANCED** | 显示名、QEMU 可执行文件、默认前后台、串口模式、熵源设备、9p 共享、直接内核启动、UUID、原始 QEMU 参数 |
| **TOOLS** | 环境自检、磁盘工具箱、命令预览、运行日志、串口日志、检查更新、关于 |
| **EXIT** | 退出管理器（未保存的方案修改不会自动写入文件，请先在 PROFILES 中保存） |

所有分区菜单的第一级都保留“返回”。在 dialog/whiptail 中可按 `Esc` 取消；内置文本菜单按输入 `q`/`Q` 或 EOF 返回。

### 硬件与加速

- 客户机架构：`x86_64`、`aarch64`、`i386`、`riscv64`、`arm`、`ppc64`；也可输入自定义架构名。切换架构会重置与之相关的默认主板、显卡、网卡、UEFI、加速和内核直启字段。
- 主板：x86 的 `pc`/`q35`，aarch64 的 `virt`（可带 `gic-version=3`/`2`）、`sbsa-ref`，ppc64 的 `pseries`/`powernv`，以及手动输入 `-M` 参数。
- CPU：`auto` / `max` / `host` / `qemu64` / Cortex / Neoverse / 手动特性串。
- CPU 拓扑：vCPU 总数、插槽、每插槽核心、每核线程、最大可热插拔 vCPU（`maxcpus`）。
- 内存、`virtio-balloon` 内存气球。
- 加速器：`auto`、`tcg`、`kvm`、`whpx`、`hvf` 或自定义名称。`auto` 的规则：Termux 用 TCG；Linux 同架构且 `/dev/kvm` 可读写时用 KVM；macOS 同架构用 HVF；Windows 先检查 QEMU 是否编译了 WHPX，再用最小虚拟机探测 WHPX 是否真的可用，可用才选 WHPX，否则 TCG。
- USB：`qemu-xhci` 控制器、`usb-kbd`、`usb-tablet` 可分别开关。
- RTC 基准：`utc`（Linux 客户机常用）或 `localtime`（Windows 客户机常用）；原样传给 x86 的 `-rtc base=...,clock=host`。

### 存储、启动与 UEFI

- **主磁盘**：选择/清除 qcow2、raw 等镜像；未选主磁盘时也允许从 ISO、直接内核或网络启动（`NEW` 向导会创建 qcow2）。
- **新建磁盘**：可选 `qcow2`、`raw`、`vmdk`、`vhdx`、`vdi`；容量支持 `K/M/G/T/P` 后缀。使用临时文件成功后原子替换，创建失败不会破坏同名的旧文件。
- **附加磁盘**：可添加多个镜像，与主盘使用相同的接口/格式设置；从列表移除只改配置。
- **光盘 / 软盘**：x86 `pc`/`q35` 的 ISO 使用 `-cdrom`；非 x86 或 SCSI 模式会自动用 `virtio-scsi-pci` + `scsi-cd` 挂载 ISO。软盘通过 `if=floppy,format=raw,readonly=on` 添加，仅支持 x86 `pc`/`q35`；其他架构会在启动前给出明确错误，切换架构时也会自动清除软盘和不适用的 IDE 接口。
- **启动顺序**：`auto`（有 ISO 时用 `dc`，否则 `c`）或 `a/b/c/d/n` 组合；可打开启动菜单 `menu=on`。
- **磁盘接口/格式**：`virtio`、`scsi`、`ide`；格式 `auto`/`qcow2`/`raw`/`vmdk`/`vhdx`/`vdi`/`qcow`/`qed`。`scsi` 实际生成 `virtio-scsi-pci` 控制器 + `scsi-hd`/`scsi-cd` 设备，不依赖 QEMU 的旧式 `if=scsi` 自动控制器假设；`ide` 仅支持 x86 的 `pc`/`q35` 主板。
- **UEFI**：
  - 模式 `auto`：aarch64 自动启用；x86_64 的 q35 在发现固件时启用，否则回退 Legacy BIOS（`pc` 默认不启用）。
  - 模式 `on`：强制启用；x86 必须是 q35，否则启动前会明确报错。
  - 模式 `off`：关闭并忽略 CODE/VARS。
  - 可自动发现或手动选择 CODE、VARS；可将系统模板复制成可写的独立 VARS。
  - **自动 VARS 复制**：未手动指定 VARS 时，启动会把匹配的变量模板复制到运行目录（如 `~/.local/state/termux-qemu-tool/firmware/<方案>-<架构>.vars.fd`），并在后续启动中保留其中的 UEFI 启动项。这样不会直接写系统只读固件。
- **快照**：对 qcow2 主磁盘查看列表、创建、恢复、删除内部快照（`qemu-img snapshot`）；虚拟机运行时拒绝修改快照。

### 显卡、显示与音频

- 显卡：`auto`、`none`、`std`（映射为 `VGA` 设备）、`cirrus-vga`、`virtio-vga`、`virtio-vga-gl`、`virtio-gpu-pci`、`ramfb`、`bochs-display`、`qxl-vga`、`vmware-svga` 或自定义设备名。
- 显示后端：`vnc`、`none`、`gtk`、`sdl`、`curses`、`cocoa`、`spice`。
- VNC：监听地址（默认 `127.0.0.1`）、显示编号 0–99、最长 8 位密码。VNC 端口 = 5900 + 显示编号。
- SPICE：地址、端口、可选密码。需要 QEMU 编译了 SPICE 支持以及相应客户端。
- 声卡：`none`、`ac97`、`hda`（`intel-hda` + `hda-duplex`）、`virtio-sound-pci` 或自定义；音频后端 `none`/`pa`/`pipewire`/`alsa`/`sdl`/`wasapi`/`coreaudio` 或自定义。
- GTK/SDL/Cocoa 全屏与 OpenGL 开关；`-k` 键盘布局。

### 网络

- 模式：
  - `user`：内置 user-mode NAT，无需 Root；支持 DHCP 主机名、单个 `dns=` 地址、SSH hostfwd 和额外 hostfwd。slirp 只支持一个 `dns=`，它是客户机看到的虚拟 DNS 地址，不是“主/备上游 DNS”列表。
  - `tap`：`-netdev tap,ifname=...,script=no,downscript=no`，接口名可配置。
  - `bridge`：`-netdev bridge,br=...`，网桥名可配置。
  - `socket`：在 `127.0.0.1:<端口>` 监听虚拟网线，适合两个虚拟机点对点互联。
  - `none`：不创建网卡。
- 网卡型号：`virtio-net-pci`、`e1000`、`e1000e`、`rtl8139`、`vmxnet3`、`virtio-net-device` 或自定义；可设置 MAC、DHCP 主机名。
- 端口转发：SSH 默认 `127.0.0.1:2222` → 客户机 `:22`（输入 `0` 关闭）；额外规则写成逗号分隔的 `tcp:绑定地址:宿主端口-:客户机端口` / `udp:...`。例如：
  `tcp:127.0.0.1:8080-:80,udp:127.0.0.1:5353-:53`
- 注意：`tap`/`bridge` 需要宿主权限与设备支持；Windows 上通常只能用 `user`/`socket`/`none`。

### 高级与直通入口

- 9p/virtfs 共享目录（目录、挂载标签、只读、`security_model`）。
- 直接内核启动：`-kernel`、`-initrd`、`-dtb`、`-append`。
- 虚拟机显示名（`-name`）、UUID（`-uuid`）。
- 串口：`auto`（前台 `stdio`、后台写入独立串口文件）、`stdio`、`file`、`none`。
- RNG：`rng-builtin` + `virtio-rng-pci`。
- 前台/后台启动方式；前台在当前终端运行，后台返回管理器并写入 PID 文件。
- **额外 QEMU 原始参数**：以空格分隔追加到命令末尾，不支持引号或转义。未做成菜单的 QEMU 选项可以从这里传入。

### 磁盘工具箱与运行时

- 查看镜像信息（`qemu-img info`）。
- 完整性检查（`qemu-img check`）与只修复泄漏（`-r leaks`）。
- 调整容量（常规调整失败时可按提示允许 `--shrink`，需确认风险）。
- 转换为新的 qcow2 文件（`qemu-img convert -O qcow2`；不修改源镜像，成功后原子替换目标）。
- 独立新建磁盘。
- 日志：每方案独立运行日志与串口日志，启动命令中的 VNC/SPICE 密码在日志与 UI 预览中显示为 `***`。
- 启动更新检查（手动触发；启动管理器时不会自动联网或自动改脚本）。

## 命令行模式

```text
termux-qemu-tool.sh                            启动交互式管理器
termux-qemu-tool.sh --config FILE              使用指定配置进入交互式管理器
termux-qemu-tool.sh --check                    环境自检；核心组件缺失返回 2
termux-qemu-tool.sh --list                     列出已保存的配置方案
termux-qemu-tool.sh --print-cmd [--background] [--config FILE]
                                               打印当前方案的启动命令（不隐藏密码）
termux-qemu-tool.sh --run NAME [--background|--foreground]
                                               启动已保存方案；不指定方式时遵循方案设置
termux-qemu-tool.sh --stop NAME [--force]      停止方案的后台进程
termux-qemu-tool.sh --version | --help
```

示例：

```bash
# 先生成一份方案：直接运行向导并保存，或复制下面这份最小配置手动保存为 my-vm.conf
./termux-qemu-tool.sh --print-cmd --config ./my-vm.conf --background

# 后台启动已保存方案（先确保该方案已保存到配置方案目录）
./termux-qemu-tool.sh --run my-vm --background

# 查看状态/连接信息可再次运行 --run my-vm；它不会重复启动已在运行的方案
./termux-qemu-tool.sh --stop my-vm

# 强制停止
./termux-qemu-tool.sh --stop my-vm --force

# Windows 通过 CMD 启动器
termux-qemu-tool.cmd --check
termux-qemu-tool.cmd --run my-vm --background
```

- `--print-cmd` 使用 Bash `printf %q` 输出可直接复制到 Bash 执行的命令，密码不会隐藏。
- `--run` 前台启动会 `exec` QEMU，适合 systemd 服务、supervisor 或串口调试；后台启动会写日志和 PID 文件。
- `--check` 只做环境报告，不会启动 QEMU，也不会自动安装软件包；脚本不会在未经确认的情况下执行系统包管理器。

## 配置方案、文件与迁移

| 位置 | 内容 |
|---|---|
| `~/.config/termux-qemu-tool/profiles/*.conf`（遵循 `XDG_CONFIG_HOME`） | 配置方案，纯文本 `KEY=value`；使用白名单键读取，不执行配置内容 |
| `~/config/*.sh` | 导出的独立 Bash 启动脚本（可用 `QEMU_MANAGER_SCRIPT_DIR` 覆盖目录） |
| `~/.local/state/termux-qemu-tool/logs/<方案>.log`（遵循 `XDG_STATE_HOME`） | QEMU 运行日志 |
| `~/.local/state/termux-qemu-tool/logs/<方案>.serial.log` | 后台/文件模式串口输出 |
| `~/.local/state/termux-qemu-tool/<方案>.pid` | 后台 QEMU 的 PID 文件（由 QEMU `-pidfile` 写入） |
| `~/.local/state/termux-qemu-tool/firmware/` | 自动复制的 UEFI VARS 副本 |
| `~/.local/state/termux-qemu-tool/env-report.txt` | 最近一次环境自检报告 |

- 保存方案（PROFILES → 保存）同时尝试生成 `~/config/<方案>.sh`；也可以“重新导出独立启动脚本”。
- v2 导出的 `.sh` 在开头保留 `# schema=2` 和完整的 `# KEY=value`、`# EXTRA_DISK_n=...` 元数据，可被“导入 v1 启动脚本”重新导入并恢复全部方案字段（包括附加磁盘、SCSI 接口、SPICE 密码、串口、9p 共享、内核直启、原始参数等）。
- v1 的启动脚本本身不会被修改；导入器只读取开头的 `# KEY=VALUE` 注释（支持旧字段 `UEFI_VARS`、`X86_OVMF_CODE`、`X86_OVMF_VARS`、`DNS_MAIN`、`CUSTOM_ARGS` 以及 `EXTRA_DISKS=(...)` 等），**不会执行脚本正文**。v1 的 `DNS_ALT` 会被忽略，因为 user 网络只能设置单个 `dns=`。
- 导入后请检查固件路径、GPU/网卡型号和 tap/bridge 等字段是否仍适用于当前平台。
- Windows 下 Git Bash 的 `~` 通常是 `C:\Users\<用户名>`；配置和日志位于该目录下。

## 安全说明

- 配置方案中的 VNC/SPICE 密码是明文保存的；脚本在 POSIX 文件系统上尝试将方案权限设为 `600`、导出的启动脚本设为 `700`。Windows 上由用户目录 ACL 限制访问，不保证 POSIX 权限位。请不要把方案文件提交到公开仓库。
- 默认 VNC 仅监听 `127.0.0.1`，SSH hostfwd 默认也只绑定 `127.0.0.1`。改为 `0.0.0.0` 或使用局域网 bridge/tap 时，请自行设置密码和防火墙。
- 日志和界面预览会隐藏 VNC/SPICE 密码；**`--print-cmd` 为方便复制会显示真实密码**，请不要把它的输出贴到公开场合。
- 脚本不会自动以 root 安装软件包；内置安装建议只用于显示。更新功能需手动选择；下载并确认替换前会备份旧脚本（不进行 SHA-256 校验）。
- 自动化测试不会启动真实 QEMU，也不会访问网络；离线测试使用 mock `qemu-img` 和临时目录。

## 跨平台注意事项与常见问题

**QEMU 已安装但提示找不到？**
运行 `--check` 或“工具 → 环境自检”。Windows 会自动检查 `C:\Program Files\qemu` 和 MSYS2 目录；如果仍找不到，在“高级 → QEMU 可执行文件”里填完整路径，或把 QEMU 安装目录加入 `PATH`。

**Windows 上 `auto` 为什么选了 TCG？**
因为脚本会实际探测 WHPX 是否可用。若 `qemu-system-x86_64 -accel whpx ...` 启动失败（例如未开启 Windows Hypervisor Platform），`auto` 自动回退 TCG，以保证能启动。需要 WHPX 时请先在 Windows 功能中启用“Windows 虚拟机监控程序平台”，重启后再选“自动”或手动选 WHPX。

**UEFI 固件缺失或访问被拒绝？**
先确认固件包：Termux 安装 QEMU 包；Debian/Ubuntu 可安装 `ovmf`、`qemu-efi-aarch64`；Windows 的 QEMU 安装包一般已带 `share\edk2-*.fd`。在“存储、启动与快照 → UEFI”里选择手动 CODE/VARS 或“从模板复制独立 VARS”。不要把系统目录中的只读模板直接当作可写 VARS；v2 对自动 VARS 会替你复制到运行目录。

**Android 后台进程消失？**
Termux 可能回收后台进程。运行 `termux-wake-lock`，把 Termux 加入电池优化白名单，并使用后台 + VNC 模式；前台模式保持终端会话打开更可靠。

**Windows 停止虚拟机很慢或提示强制结束？**
Windows 控制台版 QEMU 通常不响应不带 `/F` 的 `taskkill`，管理器会等待后询问是否强制结束；确认后使用 `taskkill /T /F`。这与 Linux 的 `SIGTERM` 行为不同。

**没有 `dialog` 怎么办？**
脚本会自动使用内置文本菜单。需要完整边框界面时：Termux `pkg install dialog`；Debian/Ubuntu `sudo apt install dialog`；macOS `brew install dialog`。Windows 上默认使用内置文本菜单；MSYS2 用户也可以安装 `dialog` 并把它加入 PATH。

**tap/bridge/9p 在 Windows 上不可用？**
这些功能依赖宿主内核/驱动支持。Windows 上请使用 `user` 或 `socket` 网络；9p 共享主要用于 Linux 宿主与 Linux/Windows 客户机。跨平台文件共享可通过普通 SMB/网络文件夹，或在客户机内挂载。

**“显示后端 gtk/sdl 启动失败”？**
`gtk`、`sdl`、`cocoa` 需要图形桌面会话和对应 QEMU 显示模块。服务器/手机/Termux 使用 `vnc` 或 `none`。

**检查更新提示已是最新，但仓库有新版本？**
`version` 文件是 12 位构建号。当前 build 为 `2026122501`；如果未来远程 build 更大，手动检查更新会下载、备份并替换脚本（不做 SHA-256 校验）。也可以直接重新下载脚本或 `git pull` 后运行 `./build.sh`。

## QEMU 能力边界与原始参数

v2 的菜单直接覆盖以下常用能力：

- 架构/机型/CPU/拓扑/内存/加速器/热插拔 vCPU；
- UEFI、传统 BIOS、直接内核启动；
- 主/附加磁盘、ISO、软盘、磁盘格式与接口、启动顺序、qcow2 快照、`qemu-img` 常用工具；
- VNC、SPICE、GTK/SDL/Curses/Cocoa、多种显卡、音频设备/后端、USB 输入、全屏/GL；
- user/tap/bridge/socket 网络、NIC/MAC/hostfwd/DNS、SSH 转发；
- 9p 共享、熵源、内存气球、RTC、UUID/显示名、前后台、串口、原始参数透传。

**没有专门 UI 的项目**（取决于 QEMU 版本与宿主平台）包括但不限于：TPM 模拟（`swtpm`）、VFIO/PCI 直通、IOMMU、SR-IOV、vhost-user、virtiofsd、复杂 `-blockdev`/`-object` 组合、快照/迁移的 QMP 热管理、实时迁移、SMM/Secure Boot 密钥注册、HDA 多编解码器拓扑等。这些可以通过“额外 QEMU 原始参数”追加（例如 `-device ... -chardev ...`），但脚本不会替你安装或配置宿主机上的配套组件。若某架构或 QEMU 版本不包含菜单里选择的设备，QEMU 会在启动时给出明确错误。

原始参数示例：

```text
-device virtio-serial-pci -chardev socket,id=ch0,path=/tmp/hello.sock -device virtserialport,chardev=ch0,name=org.example.hello
```

（Windows 请把 socket 路径换成该平台 QEMU 支持的地址，或改用 TCP chardev。参数以空格分隔，不支持引号/转义。）

## 开发、构建与测试

仓库里的 `termux-qemu-tool.sh` 是**可直接分发的单文件**，由 `src/*.sh` 通过 `build.sh` 合并生成。不要直接编辑单文件后忘记同步源文件。

```bash
# 合并源码、做 bash -n 语法检查、更新 version
bash build.sh

# 离线测试：命令生成、校验、配置读写、固件发现、文本菜单回退、CLI
bash tests/run-tests.sh
```

目录：

```text
termux-qemu-tool.sh      生成的可分发单文件
termux-qemu-tool.cmd     Windows CMD 启动器
build.sh                 合并与语法检查脚本
src/00-header.sh         版本、退出码、配置字段默认值
src/10-platform-ui.sh    平台检测、路径、dialog/whiptail/内置文本界面
src/20-firmware-config.sh 固件发现、方案读写、v1 导入
src/30-builder.sh        参数校验、加速/固件解析、QEMU 命令生成
src/40-vm-runtime.sh     启动/停止/日志/环境自检/更新
src/45-disktools.sh      磁盘创建、磁盘工具箱、快照
src/50-settings-menus.sh 硬件/存储/显示/网络/高级菜单
src/55-profiles-tools.sh 方案、向导、工具与主菜单
src/60-main.sh           CLI 入口
tests/run-tests.sh       离线测试
version                  12 位构建号
jpg/                     v1.4 的历史截图，不再代表 v2 界面
```

当前验证记录（开发机）：

- `bash tests/run-tests.sh`：**229 项断言全部通过**（离线，不启动真实 QEMU）。
- 在 Windows + Git Bash + QEMU 11.1.0 上实际验证：x86_64 `pc` TCG、`q35` + OVMF、aarch64 `virt` + UEFI 的启动命令均可正常初始化；VNC 与 SPICE 的 secret 密码参数可启动；`virtio-scsi-pci` + `scsi-hd`/`scsi-cd`（x86 与 aarch64）、x86 IDE 与 `-cdrom`、aarch64 virtio 磁盘 + SCSI 光驱、q35 自动模式下的手工固件均正常；后台启动、跨进程 PID 识别、重复启动保护、强制停止均已验证。
- Linux/Termux 上未做真实设备启动冒烟时，至少可运行 `bash tests/run-tests.sh` 和 `./termux-qemu-tool.sh --check` 做环境确认；不要把开发机的验证结果理解为所有宿主/固件组合都已实测。

## 许可证

本项目沿用仓库中的 [LICENSE](LICENSE)。
