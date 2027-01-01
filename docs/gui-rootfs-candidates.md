# ARM64 Linux 图形 rootfs 候选调研

> **工作区清理（2027-01-01）：** `rootfs/debian13/` 与
> `rootfs/candidates/` 已删除；本文保留为历史调研，当前基准见
> [workspace-baseline.md](workspace-baseline.md)。

> 日期：2027-01-01（Asia/Shanghai）  
> 范围：只做调研、下载与镜像内容检查。未连接 ADB/手机，未启动 GPU，未使用 apt/apt-get，未修改内核、现有 rootfs 或现有配置。  
> 重要：本文所有“可启动/可显示”均指镜像内容与理论路径，**尚未在 UML 中启动验证**。
>
> 2027-01-01 更新：Armbian XFCE 候选已被选为正式图形 rootfs，完成文件树/8 GiB ext4、UML 清理与 `/um-init` 4 vCPU 启动 gate（`ARMBIAN_GUI_BOOT_OK`）；GUI 显示仍未验证。详见 [armbian-gui-rootfs.md](armbian-gui-rootfs.md)。

## 1. 结论摘要

- 没找到一份官方、通用、可直接用的“aarch64 桌面 rootfs tarball”。
  - Debian 官方 arm64 没有桌面 Live 镜像，只有 netinst/DVD 安装镜像。
  - Arch Linux ARM 官方只有基础 rootfs，没有预装桌面。
  - Manjaro ARM 的通用 rootfs 只有约 211 MB 的基础系统，桌面在板卡镜像里。
  - Ubuntu、Armbian、Raspberry Pi OS 的图形用户态都在 ISO/磁盘镜像中，需要提取。
- 实际下载、校验并解出 rootfs 的两份：
  - **Raspberry Pi OS 2026-12-31 Desktop**：Debian 13.8，1.16 GB，桌面为 Raspberry Pi Desktop（labwc/Wayland + openbox/X11），Mesa 26.2.8。
  - **Armbian 26.11.11 XFCE（Banana Pi M5）**：Ubuntu 26.04 base，1.32 GB，XFCE 4.20.1，Mesa 27.0.0~git。
- 两份都**预装了 Mesa + Vulkan 的 `virtio` ICD 和 Zink 驱动**，对后续 Venus/Zink 有利；但两份都包含自己的 arm64 内核/设备支持，这些与目标 7.3.1 UML 内核不匹配，应丢弃。
- 本机当前 glibc UML 构建的 `.config` 没有 `CONFIG_DRM`、`CONFIG_FB`、`CONFIG_VT`，且 `CONFIG_UML_NET_VECTOR` 为关闭；bionic 构建才有 `UML_NET_VECTOR=y`。因此：
  - 现在还不能靠 DRM/framebuffer 直接显示桌面；
  - VNC/Selkies 类方案还需要先补 UML 网络；
  - 没有任何候选能在当前状态下“启动即看到 GUI”，需要后续补显示/网络通路。
- **最快得到可看的无 GPU GUI**：Raspberry Pi OS（已有 headless Wayland 后端、wayvnc、grim、Xwayland；结构上最接近）。  
  **最标准的 XFCE 桌面 + 较新的 Mesa/Venus 用户态**：Armbian XFCE。  
  **只想尽快验证 XFCE/VNC**：LinuxServer webtop（但它是 s6 容器 rootfs，不是完整发行版，且同样依赖网络）。

## 2. 候选清单

### 2.1 有图形环境的候选

| 候选 | 版本/日期 | 架构/格式/下载大小 | 桌面与显示 | Mesa/Vulkan | init / 首次登录 | 设备内核依赖与 rootfs 提取 |
|---|---|---|---|---|---|---|
| **Armbian UEFI arm64 XFCE** | 26.11.11；2026-12-30 | arm64；ISO；4,797,163,520 B（4.80 GB） | XFCE（ISO 文件名）；其余**未下载核验** | 未下载核验；应与同版 Armbian 26.11.11/resolute 栈接近 | 未下载核验；预期 systemd + Armbian first-run | UEFI/通用；ISO 根分区提取未在本报告验证 |
| **Armbian XFCE（Banana Pi M5）** | 26.11.11；2026-12-30 | arm64；raw `.img.xz`；1,323,052,512 B | XFCE 4.20.1；X11 默认，另有 XFCE Wayland 会话文件 | Mesa 27.0.0~git；`lvp`/`virtio` Vulkan；vulkan-tools | systemd 259.9；root/1234（已核对 hash），无普通用户；first-run wizard | 板卡 BSP 镜像；**单分区 ext4**，已提取；物理板卡不需要，但需丢弃其内核/固件/BSP |
| **Raspberry Pi OS Desktop 64-bit** | 2026-12-31；Debian 13.8 Trixie | arm64；raw `.img.xz`；1,162,956,884 B | Raspberry Pi Desktop（LXDE-Pi：labwc/Wayland，openbox/X11）；LightDM | Mesa 26.2.8；`libvulkan_virtio`/`lvp`/broadcom；Zink | systemd；root、pi 均锁定；先进入 `rpi-first-boot-wizard`/piwiz | 树莓派内核/固件；2 个 MBR 分区，root 已提取；rootfs 可脱离树莓派内核使用，但需清理 BSP/服务 |
| **Ubuntu Desktop 26.04.1（预装 arm64+raspi）** | 26.04.1 LTS；镜像 2026-08-27 | arm64；磁盘 `.img.xz`；3,078,337,648 B | GNOME 50.1；GDM3；Wayland（manifest 中没有 Xorg server） | Mesa 26.0.8；Vulkan 驱动；Xwayland | systemd；cloud-init + `gnome-initial-setup` 首次向导 | 树莓派内核 `linux-image-raspi 7.0.0-1017`；未完整下载（未完成文件已删除）；磁盘含多分区 |
| **Ubuntu Desktop 26.04.1（通用 arm64 ISO）** | 26.04.1 LTS；ISO 2026-08-26 | arm64；ISO；4,154,798,080 B | Ubuntu Desktop GNOME（casper live/installer） | Mesa 26.0.8；Vulkan | systemd；安装器/首次设置 | 通用 arm64 ISO；需从 casper squashfs 提取；未下载验证 |
| **LinuxServer webtop（ubuntu-xfce）** | tag 版本 `6f8b65f1-ls20`；2026-12-29 | arm64；OCI 镜像；层合计 852,562,996 B | XFCE Ubuntu；Selkies Web UI（3000/3001，TLS）；官方 README 标注 XFCE 支持 Wayland | 未下载验证；需要软件渲染时依赖 Mesa/llvmpipe | 非 systemd；`/init` 为 s6-overlay；无桌面登录，默认无 basic auth | 无设备内核/固件依赖；可用 OCI 导出，但不是标准发行版 rootfs |
| **Kali ARM64** | 2026.4；RPi 镜像 2026-12-24 | arm64；RPi `.img.xz` 3,240,144,108 B；另有 arm64 安装 ISO 3,782,553,600 B | XFCE（Kali 默认；未下载核对）；X11 | 未核对 | systemd；默认账号未核对 | 树莓派/特定板卡；没有发现通用 ARM64 桌面 rootfs |
| **Manjaro ARM（RPi4）** | 2026-10-12 | arm64；`.img.xz`；XFCE 镜像 1,195,655,012 B | XFCE（未下载核对） | 未核对 | systemd；默认账号未核对 | 树莓派 4；通用 rootfs 只有 211,568,965 B 的 minimal（2026-11-02） |
| **Fedora Workstation 45** | 45；2026 年末 | aarch64；Live ISO；2,987,100,160 B | GNOME；Wayland | 未核对 | systemd；SELinux | 通用 aarch64 Live ISO；需从 squashfs 提取；未下载 |

### 2.2 不满足“现成通用 GUI”的方向

| 候选 | 结果 |
|---|---|
| **Mobian** | Debian 13 的 PinePhone/设备镜像（Phosh、Plasma Mobile；sunxi Phosh 约 1.01 GB，2025-10-13）。移动 UI、设备内核/固件绑定，不是通用桌面 rootfs。 |
| **postmarketOS / 当前官方镜像站 Nura** | 当前 `images.postmarketos.org` 返回 Nura 官方镜像；最新目录 `v26.12`、`v26.06`、`edge`；按设备组织，只有 `generic-x86_64`，没有通用 aarch64 桌面镜像。 |
| **Debian 13.8** | `current-live/` 只有 `amd64/` 和 `source/`；arm64 只有 netinst/DVD 安装镜像。现有 `debian-13-generic-arm64` 也没有任何桌面。 |
| **Arch Linux ARM** | 官方 `ArchLinuxARM-aarch64-latest.tar.gz` 829,367,415 B（2026-08-05），基础系统，无桌面。 |

## 3. 实际镜像检查结果

### 3.1 Raspberry Pi OS 2026-12-31（已下载、解压、提取 rootfs）

- 官方镜像：<https://downloads.raspberrypi.com/raspios_arm64/images/raspios_arm64-2026-12-31/2026-12-31-raspios-trixie-arm64.img.xz>
- 官方包清单：同目录 `2026-12-31-raspios-trixie-arm64.info`；官方校验文件只有 `.sha256`，目录中没有 GPG 文件。
- 校验：本地 SHA256 `8c2aaa0605c06a768205b1eeadc91fdad6482561fa5f6476623f8509b9cef0b2`，与官方 `.sha256` 一致。
- 体积：压缩 1,162,956,884 B；`xz -l` 解压后 5,552.0 MiB；MBR 两个分区：
  - p1：FAT32，512 MiB（从 8 MiB 开始）；
  - p2：ext4，5,032 MiB，起始 520 MiB。  
  已提取 p2 到 `work/rpi/root.part`，`e2fsck -fn` 通过。
- rootfs 身份：`/etc/os-release` 指向 `/usr/lib/os-release`，内容 `Debian GNU/Linux 13 (trixie)`、13.8；ext4 UUID `e4307d2d-9292-4c45-9b7c-42badf346c29`，卷标 `rootfs`，4 KiB block；使用约 4.12 GiB。
- 桌面/显示：
  - 已安装 `labwc 0.20.2`、`wf-panel-pi`、`openbox`、`lightdm`、`pi-greeter`、`xwayland`、`wayvnc`、`realvnc-vnc-server`、`grim`；
  - 会话文件：`labwc.desktop`、`rpd-labwc.desktop`、`openbox.desktop`、`rpd-x.desktop`；
  - `lightdm.conf`：默认 `greeter-session=pi-greeter-labwc`、`user-session=rpd-labwc`，**自动登录 `rpi-first-boot-wizard`**；不是默认登录到普通用户。
  - 镜像没有 XFCE，也没有 Xvfb、Xorg dummy 驱动。有 Xorg + fbdev 驱动，但当前内核没有 `/dev/fb0`/DRM。
  - **headless 证据**：`libwlroots-0.20.so` 与 `labwc` 二进制中检出 `wlr_headless_backend_create`、`WLR_BACKENDS`、`WLR_HEADLESS_OUTPUTS`、`WLR_RENDERER=pixman` 等字符串；可考虑 `WLR_BACKENDS=headless WLR_RENDERER=pixman`，但未实测。
- 图形栈：`mesa-vulkan-drivers`、`libgl1-mesa-dri`、`libegl-mesa0` 均为 `26.2.8-1~bpo13+0~rpt1`；存在：
  - `/usr/lib/aarch64-linux-gnu/dri/{swrast,zink,virtio_gpu,v3d,vc4}_dri.so`；
  - `/usr/lib/aarch64-linux-gnu/libvulkan_{lvp,virtio,broadcom}.so`；
  - `/usr/share/vulkan/icd.d/{lvp,virtio,broadcom}_icd.json`，其中 `lvp_icd.json`/`virtio_icd.json` 声明 API 1.4.354。
- 登录与首次设置：
  - `/etc/shadow` 中 root、pi、`rpi-first-boot-wizard` 均为锁定状态；
  - `userconfig.service` 会读取启动 FAT 分区的 `userconf.txt`；桌面通过 `piwiz` 首启向导创建用户；
  - 没有已存在的可用普通账号。对只拿 rootfs 的 UML 场景，需要在离线阶段创建用户/禁用向导，不能依赖原 FAT 分区；
  - **SSH 未启用**（没有 `ssh.service` 符号链接；`sshswitch.service` 只在启动分区带标志时启用）；但 `cloud-init` 已安装并启用。
- 与 UML/7.3.1 的潜在问题：
  - rootfs 的 `/etc/fstab` 使用 `PARTUUID=94fb5ac7-02 /` 且要求 `/boot/firmware`；单独提取的 `root.part` 没有该 PARTUUID 分区表，必须改 fstab 并删除启动分区挂载；
  - 自带 `linux-image-rpi-v8/2712 6.18.65`、initrd、树莓派固件、`raspi-config`/`eeprom` 等服务；这些应在 UML 基础镜像中删除或禁用；
  - 自带内核模块与目标 7.3.1 不匹配；
  - systemd 启动、labwc/wayvnc、Wayland headless 都**未在 UML 实机验证**。

### 3.2 Armbian 26.11.11 XFCE（Banana Pi M5；已下载、解压、提取 rootfs）

- 官方镜像：<https://dl.armbian.com/bananapim5/archive/Armbian_26.11.11_Bananapim5_resolute_current_7.3.11_xfce_desktop.img.xz>
- 官方校验：`.sha` 给出 `bd2f6eb2c41bac8df10601974842529516cbc32f99a60b09f927253896bcfbf1`；本地实际一致，`xz -t` 通过。
- 官方签名：`.asc` 的签名者密钥指纹 `DF00 FAF1 C577 104B 50BF  1D00 93D6 889F 9F0E 78D5`（uid `Igor Pecovnik <igor@armbian.com>`），GPG `GOODSIG`；该密钥从 keyserver 获取，未做 web-of-trust 认证。此前因断点续传损坏的副本已按清理要求删除。
- 体积：压缩 1,323,052,512 B；解压后 6,724.0 MiB；MBR **只有一个 Linux 分区**（起始 4 MiB，6,720 MiB）。已提取为 `work/armbian/root.part`，`e2fsck -fn` 通过。
- rootfs 身份：`/etc/os-release` 为 `Armbian 26.11.11 resolute`，Ubuntu 26.04（Resolute Raccoon）；`/etc/debian_version` 显示 `forky/sid`；ext4 UUID `8b8063da-f971-41e1-b273-dd4e5290807b`，卷标 `armbi_root`，4 KiB block；使用约 5,490 MiB。
- 桌面/显示：
  - `xfce4 4.20.1`、`xfce4-panel 4.20.7`、`xfce4-session 4.20.4`、`xfwm4 4.20.0`、`lightdm 1.32.0`、`slick-greeter 2.2.5`；
  - 会话文件：`xfce.desktop`（`startxfce4`，X11）和 `xfce-wayland.desktop`（`startxfce4 --wayland`）；
  - **没有** Xvfb、fbdev、dummy、Xwayland；已确认有 modesetting，但未发现 fbdev/dummy 驱动；
  - `/etc/systemd/system/display-manager.service` **不存在**；`armbian-firstrun-gui`/`armbian-firstlogin` 的 unit 注释说明首次设置完成后才启动 display manager；
  - LightDM 本身已安装，默认 greeter 为 slick-greeter。
- 图形栈：`mesa-vulkan-drivers`、`libgl1-mesa-dri` 为 `27.0.0~git202610251245.e737139f66-2+armbian2~resolute`；`vulkan-tools 1.4.341`；存在 `zink_dri.so`、`swrast_dri.so`、`virtio_gpu_dri.so`、`libvulkan_lvp.so`、`libvulkan_virtio.so` 及 `lvp_icd.json`/`virtio_icd.json`。对 Venus/Zink 路线最有利，但这是较新的 git 版本。
- 登录与首次设置：
  - `/etc/passwd` 中没有普通桌面用户；`root` 是唯一有密码 hash 的登录账号，hash 经本机 libcrypt 验证与 `1234` 匹配；没有 `armbian` 用户。
  - 首次启动进入 Armbian first-run wizard（桌面镜像优先图形化，另有文本模式；kernel cmdline `armbian.firstrun=graphical|text`）；`/root/.not_logged_in_yet` 存在；`/root/provisioning.sh` 不存在；
  - **SSH 已启用**：`ssh.socket` 在 `multi-user.target.wants`；`/etc/ssh/sshd_config` 为 `PermitRootLogin yes`。入 UML 前必须禁用，或至少改 root 密码/禁用 root 登录；
  - `armbian-firstrun-gui` 的 unit 说明 presets、无屏幕或 `/root/provisioning.sh` 可以影响/跳过向导，但本报告未实际验证该 headless 预置路径。
- 与 UML/7.3.1 的潜在问题：
  - 镜像带 `linux-image-current-meson64 26.11.11`（7.3.11）、`armbian-firmware`、BSP、`/boot` 下 vmlinuz/initrd/dtb；这些不应复用；
  - `/etc/fstab` 仅 root UUID + `tmpfs /tmp`，比 RPi 容易处理；如果重新制作 ext4，需要更新 UUID；
  - 默认没有 DRM/fb，且没有 Xvfb/fbdev/dummy，**当前 XFCE X11 路径在 UML 下不能直接启动**；需要加显示服务器包（如 Xvfb/Xorg dummy）或等 virtio-gpu/umfb；
  - systemd、display manager、first-run wizard 均未在 UML 实机验证。

### 3.3 Ubuntu 26.04.1 LTS：官方校验/包清单核验（未完整下载）

- 镜像：<https://cdimage.ubuntu.com/releases/26.04.1/release/ubuntu-26.04.1-preinstalled-desktop-arm64+raspi.img.xz>，3,078,337,648 B，Last-Modified 2026-08-27。
- 官方 `SHA256SUMS.gpg` 已用 Ubuntu CD Image Automatic Signing Key (2012)（`8439 38DF 228D 22F7 B374 2BC0 D94A A3F0 EFE2 1092`）验证为 Good signature；对应映像的清单 SHA256 为 `8216f54cc1df2fcf7de37530a7edccdd200abd7dcfbc5d4f0407df7513544d6a`。镜像本身未下载完整，因此未对镜像字节做 hash 验证。
- 官方 `.manifest`（1,459 行）显示：`gnome-shell 50.1`、`gdm3 50.1`、`gnome-initial-setup 50.0`、`cloud-init 26.1`、`mesa-vulkan-drivers/libgl1-mesa-dri 26.0.8`、`linux-image-raspi 7.0.0-1017`、`snapd`；**没有 `xserver-xorg`/`xserver-xorg-core`，没有 `openssh-server`，也没有 `xvfb`**。只有 `xwayland`。这对“无 GPU/headless 启动 GNOME”不利。
- 官方 Raspberry Pi 说明：预装桌面镜像首次启动走“first-time setup wizard”，cloud-init seed 位于第一个 FAT 分区；预装服务器镜像默认 `ubuntu/ubuntu` 并要求首次改密。桌面镜像不能按服务器账号预期使用。
- 此前 827 MiB 的未完成下载已按清理要求删除；如后续需要 Ubuntu 磁盘镜像，必须重新完整下载。

### 3.4 LinuxServer webtop（arm64 OCI；仅核验 registry 清单）

- 仓库/说明：<https://github.com/linuxserver/docker-webtop>；标签 `ubuntu-xfce`；Quay 上 arm64 manifest digest `sha256:21f3cb9114efaeaff530acdc82ffd15071f1608ace8bfcb0da9271f3a780530c`，层压缩总大小 852,562,996 B；镜像创建标签 `6f8b65f1-ls20`（2026-12-29）。
- 配置：`Entrypoint=/init`（s6-overlay），**不走 systemd**；暴露 3000/3001；`HOME=/config`；`SELKIES_ENABLE_BASIC_AUTH=false`；README 宣称 Ubuntu XFCE，带 Selkies Web 访问和 Wayland 支持。Docker Hub registry 在本机网络超时，改用 Quay 核验 arm64 manifest；未下载层数据。
- 优点：无设备内核/固件依赖；面向无 GPU 的 CPU 渲染/编码；无需创建用户/首启向导。
- 限制：这是容器 rootfs，不是完整发行版；需要先导出 OCI 层；默认 GUI 访问依赖网络/浏览器，不能直接在当前无网络的 UML 中看到；`/init` 为 s6，不是 systemd；没有做镜像内容下载核验，Mesa/Vulkan 是否齐全未知。

### 3.5 其他核验

- 当前 UML 配置：`build/um-arm64/.config` 中 `CONFIG_CGROUPS=y`、`CONFIG_DEVTMPFS=y`、`CONFIG_TMPFS=y`、`CONFIG_SYSFS=y`、`CONFIG_PROC_FS=y`；但没有 `CONFIG_DRM`/`CONFIG_FB`/`CONFIG_VT`/`CONFIG_UML_NET_VECTOR`。`build/um-arm64-bionic/.config` 只有 `CONFIG_UML_NET_VECTOR=y`。因此 systemd 本身未必不能在 UML 启动，但“显示/网络”确实是当前两个缺口；systemd 也尚未验证。
- Armbian 官网宣传“SD/QEMU/Hyper-V/rootfs tarball”格式，但当前 `uefi-arm64/archive` 只有 ISO/qcow2，XFCE 桌面没有根分区 tarball；个别板卡档案里存在 `.rootfs.img.xz`，但找到的是 `minimal`，不是 GUI。

## 4. 与现有 Debian 13 minimal rootfs 的取舍

现有基线：`rootfs/debian13/root` 约 790 MB，`debian13.ext4` 814 MB（`debian13.ext4.gz` 320 MB），无桌面、无 Mesa、无 gcc/clang、SSH 已停用，使用 `/um-init` 启动探针。两份图形候选都没有 `/um-init`/`/um-command.sh`，若要沿用当前探针需重新注入；否则要改为验证 systemd。

| 维度 | 现有 Debian 13 minimal | Armbian XFCE（BPI M5） | Raspberry Pi OS Desktop |
|---|---|---|---|
| 发行版基础 | Debian 13.8，glibc | Ubuntu 26.04 + Armbian | Debian 13.8 + RPi 仓库/backports |
| 图形环境 | 无 | XFCE 4.20.1，X11（另有 XFCE Wayland 会话） | Raspberry Pi Desktop（labwc/Wayland + openbox/X11） |
| 显示栈 | 无 | Xorg/LightDM；无 Xvfb、fbdev、dummy；无 Xwayland | labwc/LightDM；有 Xwayland、wayvnc、grim；无 Xvfb/dummy |
| Mesa/Vulkan | 无 | Mesa 27.0.0~git + Vulkan + `virtio` ICD + Zink | Mesa 26.2.8 + Vulkan + `virtio` ICD + Zink |
| rootfs 形态 | 已重建 6 GiB ext4；tree 可编辑 | 单 MBR ext4 分区，已提取；UUID fstab | 双分区 MBR；root 已提取；PARTUUID fstab + 启动分区 |
| 体积/传输 | 320 MB gz / 814 MB ext4 | 1.32 GB 下载 / ~5.36 GiB 已用 | 1.16 GB 下载 / ~4.12 GiB 已用 |
| 首次设置 | 当前用 um-init 探针，无 getty 账号流程 | root/1234；无普通用户；first-run wizard；SSH 默认开 root 登录 | 无可用账号；first-run wizard；SSH 默认关；cloud-init 安装 |
| 上 UML 的最小改动 | 已验证启动 | 需 systemd/首启处理；XFCE 需显示服务器 | 需 systemd/用户处理；需 fstab/启动分区清理；Wayland headless 路线最完整 |
| 后续 Venus/dma-buf | 需装 Mesa/Vulkan | 用户态最有利；需加 DRM/virtio-gpu 内核支持 | 用户态完整；Wayland/X11 都有；需加 DRM/virtio-gpu 内核支持 |

结论：

- **最小改动得到标准 XFCE 根分区**：Armbian 单分区、fstab 简单；但 `display-manager.service` 未启用、first-run wizard、root/1234+SSH 默认开，必须处理。
- **最快证明“无 GPU 也能起图形环境”**：Raspberry Pi OS 的 Wayland headless 结构与 VNC 工具更齐；但首次登录/用户仍需离线配置，且必须先解决显示通路（VNC 需要网络，或截屏到可读取位置）。
- **Mesa/Venus 便利性**：两者都有 `virtio` Vulkan ICD；Armbian 的 Mesa 27.0.0~git 更新、XFCE/X11 更常规，适合后续 virtio-gpu + Venus + Zink 的验证；RPi OS 是较新的稳定 26.2.8，且同时有 Wayland/X11。无论选哪个，当前 UML 内核都缺 DRM/virtio-gpu，需要单独的内核配置和模块。
- **体积/传输**：RPi OS 最小；Armbian 略大；Ubuntu 预装桌面 3.08 GB；Armbian UEFI ISO 4.80 GB。清理不可用副本和两份无压缩全盘镜像后，当前候选目录（压缩源、root 分区和校验文件）约 14 GB。

## 5. 推荐

### 首选 A（最终桌面路线：标准 XFCE + 未来 Venus）

**Armbian 26.11.11 XFCE**，已核验的立即下载对象为 Banana Pi M5 镜像；若要求完全不依赖板卡 BSP，则改用官方 `Uefi-arm64 XFCE` ISO（26.11.11，4.80 GB，未在本报告下载核验）。

- 理由：XFCE/X11 桌面成熟；Mesa 27.0.0~git 已带 Vulkan、`virtio` ICD、Zink；单 root 分区、fstab 只有 UUID/tmpfs；可直接沿用当前 Debian 的 ext4 提取/重建流程。
- 代价：没有 Xvfb/dummy/fbdev，当前无 DRM UML 上不能直接启动 Xorg；需加显示服务器或等 virtio-gpu；first-run wizard 和 root/1234+SSH 默认设置要处理；Mesa 27 是 Armbian git 版，需回归验证。
- 与现有 Debian minimal 相比：rootfs 从 0.8 GB 增到约 6.6 GB 分区/5.36 GiB 已用，下载约 1.32 GB；多出 XFCE/LightDM/Mesa/Vulkan，少了对板卡内核的依赖（用通用内核即可进入用户态）。

### 首选 B（最快无 GPU GUI：小体积 + headless Wayland）

**Raspberry Pi OS 2026-12-31 Desktop 64-bit**。

- 理由：下载最小（1.16 GB），Debian 13.8 与现有基线同系；labwc/wlroots 明确包含 headless backend，已有 wayvnc、grim、Xwayland、Mesa 26.2.8 和 Vulkan；用户/首次设置完全可离线预置（userconf/创建用户）。
- 代价：树莓派特定内核/固件、BSP 服务、两个分区和 PARTUUID fstab；桌面不是 XFCE；在把 `WLR_BACKENDS=headless` 等路径接到 UML 并解决网络/截屏之前，仍不能直接看到画面。
- 与现有 Debian minimal 相比：体积约 1.16 GB 下载 / 4.12 GiB 已用；跨系统差异比 Armbian 更小（Debian 13.8），但需要比 Armbian 多处理一个启动分区和更多树莓派服务。

### 不作为首选的解释

- **Ubuntu 26.04.1 LTS**：官方 LTS、GNOME 50.1 和 Mesa 26.0.8 都成熟；但 3.08 GB 预装桌面镜像、首启向导、manifest 里没有 Xorg server / openssh-server、GNOME Wayland headless 较难，且当前 UML 无 DRM/网络。适合作为“要 Ubuntu 官方 LTS / GNOME”时的第三选择。
- **LinuxServer webtop**：如果当前唯一目标是尽快看到 XFCE，且接受 OCI/s6、浏览器/VNC、先解决网络，它是最短的无 GPU 路径；但它不是完整发行版 rootfs，默认不提供 systemd/传统登录，且尚未做镜像内容下载核验。
- **Manjaro ARM / Kali / Fedora / Mobian / Nura**：或只有板卡/移动设备镜像，或安装/提取成本更高、GNOME/安全模型更重，或缺少通用 aarch64 桌面 rootfs，排后。

## 6. 后续步骤（均未执行）

1. 在 A/B 中选定一个；建议先用 RPi OS 验证“无 GPU 的 Wayland headless + 截图/VNC”，再决定是否换 Armbian XFCE。
2. 从 root 分区生成新的、足够大的 ext4（RPi/Armbian 当前分别使用约 4.1/5.4 GiB），修正 fstab：
   - RPi：删除 `PARTUUID=...-01 /boot/firmware`，把 `PARTUUID=...-02 /` 改为新 UUID/设备；
   - Armbian：把 root `UUID=...` 改为新镜像 UUID。
3. 处理首次设置，目标是可控、无 SSH：
   - RPi：离线创建普通用户并禁用 `rpi-first-boot-wizard` autologin/piwiz；或继续使用 `userconf.txt` 方案但需保留 FAT 启动分区语义；
   - Armbian：设置 root 密码/创建普通用户，关闭 `armbian-firstrun`/预置 provisioning，启用 LightDM，禁用 `ssh.socket` 并移除 `PermitRootLogin yes`。
4. 在 UML 中验证 systemd（或保留 `/um-init` 并编写等价启动脚本，但桌面/登录集成会不同）。注意当前 glibc 配置无 `CONFIG_VT`；若使用首启文本向导/getty，需要提前验证控制台与 tty 行为。
5. 加显示通路：最低成本是给 Armbian 加 Xvfb/Xorg dummy 包，或给 RPi 使用 `WLR_BACKENDS=headless` + VNC；长期按项目路线加 virtio-gpu/umfb。
6. 在 guest 7.3.1 内核中加入 DRM/virtio-gpu（及后续 Venus）支持；不要把候选镜像自带的 6.18.65/7.3.11 模块直接当 7.3.1 模块使用。之后验证 `virtio_icd.json`/Zink/Venus 和 dma-buf 路径。
7. 删除/禁用候选中的设备 BSP、树莓派固件/内核、cloud-init（按需要）、首次向导以及不必要的软件包；再做 UML 启动验证。

## 7. 本地产物与校验

所有路径均在 `/home/ltg/linuxonandroid/rootfs/candidates/`。

| 文件 | 大小 | 状态/校验 |
|---|---|---|
| `downloads/2026-12-31-raspios-trixie-arm64.img.xz` | 1,162,956,884 B | **已校验**：SHA256 `8c2aaa0605c06a768205b1eeadc91fdad6482561fa5f6476623f8509b9cef0b2` |
| `work/rpi/root.part` | 5,032 MiB | ext4；`e2fsck` 通过；**未 rdump 文件树**；未做 UML 启动 |
| `downloads/Armbian_26.11.11_Bananapim5_resolute_current_7.3.11_xfce_desktop.img.xz` | 1,323,052,512 B | **SHA256 + GPG 通过**；SHA256 `bd2f6eb2c41bac8df10601974842529516cbc32f99a60b09f927253896bcfbf1` |
| `work/armbian/root.part` | 6,720 MiB | ext4；`e2fsck` 通过；已 rdump 文件树并构建 `rootfs/armbian`（见 [armbian-gui-rootfs.md](armbian-gui-rootfs.md)）；候选源保留 |
| `downloads/ubuntu-SHA256SUMS` / `.gpg` | — | GPG 验证通过；仅作为清单/签名核验 |

已删除（确定为不可用）：Armbian 26.11.11 XFCE 的损坏断点续传副本、Ubuntu 26.04.1 预装桌面的 827 MiB 未完成下载。另已删除两份无压缩全盘镜像（可由对应的 `.img.xz` 重新解压）；其余压缩源、root 分区、校验和文件均保留。

## 8. 主要来源

- Armbian 板卡镜像/校验/签名：<https://dl.armbian.com/bananapim5/archive/>、<https://dl.armbian.com/uefi-arm64/archive/>
- Armbian 说明与默认凭据：<https://docs.armbian.com/>（root/1234，首次登录强改；本报告另用镜像 hash 交叉核对）
- Raspberry Pi OS 镜像与包清单：<https://downloads.raspberrypi.com/raspios_arm64/images/raspios_arm64-2026-12-31/>
- Ubuntu 26.04.1 镜像目录/清单：<https://cdimage.ubuntu.com/releases/26.04.1/release/>
- Ubuntu Pi 安装/首次启动说明：<https://ubuntu.com/hardware/docs/boards/how-to/ubuntu_supported/raspberry-pi/>；无头 cloud-init 说明：<https://ubuntu.com/hardware/docs/boards/how-to/special_hardware/headless-usage/>
- LinuxServer webtop：<https://github.com/linuxserver/docker-webtop>；Quay 镜像：<https://quay.io/repository/linuxserver.io/webtop?tab=tags>
- Kali ARM：<https://www.kali.org/get-kali/#kali-arm>；<https://cdimage.kali.org/kali-2026.4/>
- Manjaro ARM：<https://github.com/manjaro-arm/rpi4-images/releases>；<https://github.com/manjaro-arm/rootfs/releases>
- Mobian：<https://images.mobian.org/sunxi/>
- postmarketOS/Nura 官方镜像：<https://images.postmarketos.org/>（当前显示为 Nura；v26.12 目录）
- Fedora Workstation 45：<https://download.fedoraproject.org/pub/fedora/linux/releases/45/Workstation/aarch64/iso/>
- Debian 当前 Live 目录（无 arm64）：<https://cdimage.debian.org/debian-cd/current-live/>
- Arch Linux ARM 基础 rootfs：<http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz>
- 本地内核配置：`build/um-arm64/.config`、`build/um-arm64-bionic/.config`
