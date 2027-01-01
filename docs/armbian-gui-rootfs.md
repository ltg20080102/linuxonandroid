# Armbian XFCE 图形 rootfs（UML 适配）

> **工作区清理（2027-01-01）：** `rootfs/candidates/` 与 `rootfs/armbian/work/`
> 已删除；保留的基准是 `rootfs/armbian/root/`、`armbian.ext4`、
> `armbian.ext4.gz` 和 `root.manifest`。完整重建 rootfs 前需重新下载官方
> Armbian 镜像并恢复 `rootfs/candidates/` 源路径；清单见
> [workspace-baseline.md](workspace-baseline.md)。

> 日期：2027-01-01（Asia/Shanghai）  
> 目标：把已选定的 Armbian 26.11.11 XFCE（Banana Pi M5，Ubuntu 26.04 base）改造成可由本项目的 bionic ARM64 UML 内核启动的正式图形 rootfs。  
> 状态：**文件树与 8 GiB ext4 镜像已生成，`/um-init` 4 vCPU 启动 gate 通过；图形环境已安装，但尚未看到图形界面**。当前 7.3.1 UML 内核没有 `CONFIG_DRM`/`CONFIG_FB`/`CONFIG_VT`，本阶段不做 GPU 移植。

## 1. 结论摘要

| 项目 | 状态 |
|---|---|
| 候选来源 | Armbian 26.11.11 XFCE，Banana Pi M5，Ubuntu 26.04（resolute） |
| 可编辑文件树 | `rootfs/armbian/root`，从官方 root 分区提取，保留 uid/gid/mode/特殊权限 |
| 运行镜像 | `rootfs/armbian/armbian.ext4`，8192 MiB ext4；`armbian.ext4.gz` 为推送压缩包 |
| 所有权 | 源 manifest 136,952 个路径；镜像内 130,214 个路径逐项校验通过 |
| 启动 gate | bionic 7.3.1、4 KiB、`seccomp=on ncpus=4`、`init=/um-init`；输出 `ARMBIAN_GUI_BOOT_OK` 且 4 CPU |
| XFCE/LightDM/Mesa/Vulkan | 用户态组件存在（见第 5 节），**未在 UML 中启动 Xorg/LightDM** |
| GUI 显示 | **未验证**。内核无 DRM/FB/VT，无 `/dev/dri`、`/dev/fb0`、`/dev/tty0` |
| systemd | 可选探针通过：systemd 到达 `multi-user.target` 并运行 gate，输出 `ARMBIAN_GUI_BOOT_OK`；仅有 `run-rpc_pipefs.mount`（无 NFS）与 `setvtrgb.service`（无 VT）两个预期失败单元，未发现 first-run/board 阻塞 |
| SSH | 默认禁用（`ssh.service`/`ssh.socket`/`sshd` 系列被 mask）；本轮不使用网络 |
| 登录 | root / `1234`；普通用户 `uml` / `uml`（sudo 组）；tty1 root 自动登录仍保留（Amlogic Armbian 默认） |
| 现有产物 | Alpine、Debian 13 rootfs、内核与候选下载均保留，未修改 |

关键区分：

- **“图形环境已安装”**：XFCE 4.20.1、LightDM 1.32、slick-greeter、Xorg modesetting、Mesa 27 和 `libvulkan_virtio`/Zink ICD 都在 rootfs 中。
- **“已看到图形界面”**：**没有**。当前内核没有 DRM/FB/VT，Xorg 无法创建显示设备；本阶段没有启动 LightDM，也没有 Xvfb/Xorg dummy/fbdev 驱动。

## 2. 来源与校验

| 项目 | 值 |
|---|---|
| 官方镜像 | `Armbian_26.11.11_Bananapim5_resolute_current_7.3.11_xfce_desktop.img.xz` |
| 官方目录 | <https://dl.armbian.com/bananapim5/archive/> |
| 压缩包大小 | 1,323,052,512 B |
| 压缩包 SHA256 | `bd2f6eb2c41bac8df10601974842529516cbc32f99a60b09f927253896bcfbf1` |
| 官方 `.sha` | 与本地 SHA256 一致 |
| 官方 `.asc` 签名 | Good signature；签名者密钥指纹 `DF00 FAF1 C577 104B 50BF 1D00 93D6 889F 9F0E 78D5`（Igor Pecovnik）；未做 web-of-trust 认证 |
| root 分区文件 | `rootfs/candidates/work/armbian/root.part`，6,720 MiB，单 MBR ext4 |
| ext4 UUID / label | `8b8063da-f971-41e1-b273-dd4e5290807b` / `armbi_root` |
| 发行版 | `/etc/os-release`: `Armbian 26.11.11 resolute`，`VERSION_ID="26.04"`，Ubuntu 26.04 (Resolute Raccoon) |
| /etc/debian_version | `forky/sid`（Ubuntu 26.04 的基础标记） |

候选镜像的来源、GPG 与官方校验记录见 [gui-rootfs-candidates.md](gui-rootfs-candidates.md) 第 3.2 节。本轮没有重新下载或解压 `.img.xz`；构建脚本每次都会校验 `.xz` 的 SHA256，并检查 `root.part` 的 ext4 UUID/label 与 `/etc/os-release`。若 `root.part` 不存在，脚本会按 MBR 单一分区的偏移（跳过 4 MiB，读取 6720 MiB）从 `.xz` 重新提取。

## 3. 文件树、所有权与镜像

### 3.1 从 root.part 提取

调试文件系统（debugfs）提取 root.part：

```sh
debugfs -R "rdump / $PWD/rootfs/armbian/root" \
  rootfs/candidates/work/armbian/root.part
```

提取结果：文件树约 6.4 GiB，`find` 计数 136,951 个条目，保留符号链接和普通权限位。未使用 loop mount，未改动候选源分区。

### 3.2 为什么宿主上的文件树 uid 是 1000

`debugfs rdump` 以普通用户运行，不能 `chown`，并且会丢掉 setuid/setgid/sticky 位。因此：

- 宿主文件树里所有路径都显示为构建用户 `ltg`（uid/gid 1000:1000），部分文件（例如 `passwd`、`su`）暂时丢失 setuid；
- 本脚本用共享的 ext4 manifest 工具从 `root.part` 记录每个路径的 `mode/uid/gid` 到 `rootfs/armbian/root.manifest`（136,952 条，其中 30 个路径带 setuid/setgid/sticky，27 个不同的属主）；
- 每次构建在 `fakeroot` 下执行 `scripts/debian13-apply-manifest.py`，恢复源路径的属主和特殊权限，并把新增文件默认设为 `root:root`；`/home/uml` 用单独生成的覆盖清单恢复为 `1000:1000`；
- 随后 `mke2fs -d` 写入镜像，镜像内 inode 的 uid/gid/mode 与预期清单逐项比对。

因此宿主上文件树显示 `1000:1000` 是**提取工具的必然现象**，不是镜像里的实际属主。镜像内 `root` 路径已经恢复为 `root:root`。

### 3.3 抽查结果（镜像内）

以下数据来自构建脚本对 `work/image.manifest` 的抽查；完整 130,214 个路径的 mode/uid/gid 已逐项校验通过。

| 路径 | 权限 | uid:gid | 说明 |
|---|---|---|---|
| `/etc` | 0755 | 0:0 | 目录 |
| `/bin` | 0777 | 0:0 | 符号链接 → `usr/bin` |
| `/usr/bin/bash` | 0755 | 0:0 | `/bin/bash` 实际解析到这里 |
| `/usr/bin/startxfce4` | 0755 | 0:0 | XFCE 启动器 |
| `/etc/shadow` | 0640 | 0:42 | `shadow` 组 gid 42 |
| `/usr/bin/sudo` | 0777 | 0:0 | 符号链接 → `/etc/alternatives/sudo`，最终是 `/usr/bin/sudo.ws` |
| `/usr/bin/sudo.ws` | 4755 | 0:0 | setuid root 的 sudo 实现 |
| `/um-init` | 0755 | 0:0 | UML 启动 gate |
| `/home/uml` | 0755 | 1000:1000 | 普通用户家目录 |
| `/home/uml/.bashrc` | 0644 | 1000:1000 | 从 `/etc/skel` 复制 |

源 manifest 中 30 个带特殊权限位的路径包括 `chfn`、`chsh`、`fusermount3`、`gpasswd`、`mount`、`ntfs-3g`、`passwd`、`pkexec`、`su`、`sudo.ws`、`umount`、`dbus-daemon-launch-helper`、`ssh-keysign`、`mount.nfs` 等。清单不记录 xattr/ACL；抽查 `/usr/bin/ping`、`/usr/bin/passwd` 的 `ea_list` 为空。后续若依赖文件 capabilities，应单独验证或恢复。

### 3.4 构建校验证据

- 源 `root.part` 与最终 `armbian.ext4` 都执行了 `e2fsck -fn`，均返回成功（构建脚本对失败会直接退出）。最终 image 的 e2fsck 摘要为 `armbi_root: 130224/524288 files (0.1% non-contiguous), 1428868/2097152 blocks`，无错误。
- `gzip -t rootfs/armbian/armbian.ext4.gz` 通过；`gzip -dc armbian.ext4.gz | sha256sum` 与 `armbian.ext4` 的 SHA256 相同，确认 gz 内容就是已验证的 image。
- `sha256sum -c rootfs/armbian/SHA256SUMS` 三项均为 `OK`。
- 构建日志 `rootfs/armbian/work/build.log` 记录：`metadata verified for all 130214 paths (mode, uid, gid, including special bits)`；镜像 manifest 统计为 130,214 个条目、30 个特殊权限路径、28 个不同属主。
- 构建脚本还核对了 `/um-init`、`/um-command.sh`、`/etc/fstab`、`/etc/fstab.armbian-orig`、`/etc/hostname`、`/etc/hosts`、systemd 探针 unit/target 的内容与文件树一致，并确认 `uml:x:1000:1000:` 用户行和 XFCE/LightDM/Mesa/Vulkan 必需文件存在。
- 用 `debugfs` 直接检查镜像：`/etc/systemd/system/armbian-firstrun.service` 与 `/etc/systemd/system/ssh.socket` 都是指向 `/dev/null` 的符号链接；`/etc/profile.d/armbian-check-first-login.sh` 不存在；`/etc/systemd/system/display-manager.service` 不存在；`/etc/fstab` 使用 `/dev/ubda`；`/etc/hostname` 为 `armbian-uml`。

## 4. UML 适配清理

所有清理都在 `scripts/armbian-prepare-tree.py` 中实现，每次构建重复执行，可幂等重跑。清理后的镜像保留 XFCE、LightDM、Xorg、Mesa、Vulkan 和基本用户态。

### 4.1 fstab

Armbian 原始 fstab 用 `UUID=8b8063da-...` 挂载根，并有一行 `tmpfs /tmp`；没有 `/boot/firmware`、`/boot` 或 `PARTUUID`。实际安装到镜像的是：

```text
/dev/ubda  /    ext4  rw,errors=remount-ro  0 1
tmpfs      /tmp tmpfs defaults,nosuid,nodev  0 0
```

原始内容保存在 `/etc/fstab.armbian-orig`。`root=/dev/ubda rw` 启动时不再依赖源 UUID 或分区表。

### 4.2 移除的 BSP / 内核 / 首次运行内容

| 内容 | 处理 | 说明 |
|---|---|---|
| `/boot/*`（vmlinuz、initrd、uInitrd、dtb、System.map、config、`armbianEnv.txt`、`boot.cmd`、`boot.scr`、`boot.bmp`、`.next`） | 删除内容，保留空 `/boot` | 约 118 MiB；UML 使用外部传入的内核，不使用板卡内核/initrd/DTB |
| `/usr/lib/modules/7.3.11-current-meson64` | 删除 | 约 260 MiB；板卡 7.3.11 模块不能用于 7.3.1 UML 内核 |
| `/usr/lib/firmware` | 删除 | 约 565 MiB；`KEEP_FIRMWARE=1` 可保留。GPU 阶段如需要 Wi-Fi/蓝牙固件，应重新安装或恢复 |
| `/usr/lib/linux-u-boot-current-bananapim5` | 删除 | 约 2.1 MiB |
| `/root/.not_logged_in_yet`、`/root/.defer_rootfs_resize` | 删除 | 消除 first-run 与首次扩容标记 |
| `/etc/profile.d/armbian-check-first-login.sh` | 删除 | 登录时不会再触发 Armbian first-login 向导 |
| `/etc/default/armbian-firstrun` 中 `OPENSSHD_REGENERATE_HOST_KEYS` | 改为 `false` | 即使以后解除 mask，也不会自动重生成 SSH host key |

清理后文件树约 5.4 GiB。源码中其他 Armbian 辅助脚本（如 `/usr/lib/armbian/*`）保留；被禁用的是服务/登录入口，不是整个工具目录。

### 4.3 被 mask 的服务

以下 16 个 Armbian unit 在 `/etc/systemd/system` 下用 `→ /dev/null` mask，并删除它们在各 `.wants` 目录中的启用链接：

```text
armbian-boot-preset.service
armbian-console-loglevel.service
armbian-desktop-switch.service
armbian-desktop-translations.service
armbian-disable-autologin.service
armbian-disable-autologin.timer
armbian-firstrun.service
armbian-firstrun-gui.service
armbian-hardware-monitor.service
armbian-hardware-optimize.service
armbian-kernel-switch.service
armbian-led-state.service
armbian-luks-rekey.service
armbian-ramlog.service
armbian-resize-filesystem.service
armbian-zram-config.service
```

这避免了首次启动向导、首次扩容、板卡 LED/硬件优化、zram/ramlog（需要板卡模块）等与 UML 无关的流程。系统仍保留 systemd 与通用桌面服务；没有使用 apt/apt-get，也没有删除 dpkg 数据库中的包记录。

### 4.4 hostname / hosts

- `/etc/hostname` = `armbian-uml`
- `/etc/hosts` 包含 `127.0.1.1 armbian-uml`，并保留 IPv6 标准项。

### 4.5 账号与登录方案

| 账号 | 密码 | uid:gid | shell | 说明 |
|---|---|---|---|---|
| `root` | `1234` | 0:0 | `/bin/bash` | Armbian 源镜像已有；yescrypt hash 未改动 |
| `uml` | `uml` | 1000:1000 | `/bin/bash` | 本脚本离线创建；SHA-512 crypt，固定 salt；加入 `adm,dialout,cdrom,floppy,sudo,audio,video,plugdev,users,render,bluetooth,netdev,input` |

- `/home/uml` 从 `/etc/skel` 创建，属主 1000:1000；已创建 `/etc/subuid`、`/etc/subgid` 的 `uml:100000:65536`。
- LightDM 已安装，配置为 `user-session=xfce`、`greeter-session=slick-greeter`、`allow-guest=false`。上游没有 `display-manager.service` 链接，本脚本**没有**在本阶段启用它，以免在无 DRM/VT 的内核上造成启动失败/重启循环。GPU/显示阶段启用：
  ```sh
  ln -sf /usr/lib/systemd/system/lightdm.service \
    /etc/systemd/system/display-manager.service
  ```
- 上游 `getty@tty1` 的 root 自动登录 override 仍然存在；由于当前内核没有 VT，这条路径现在无法实际进入。下载镜像中的 first-login 向导入口已移除。**若镜像会脱离本开发环境使用，应在启用 tty1/LightDM 前移除该自动登录并更换默认密码。**
- SSH 默认禁用：`ssh.service`、`ssh.socket`、`sshd.service`、`sshd@.service`、`sshd-keygen.service` 全部 mask，并删除启用链接。`/etc/ssh/sshd_config` 仍保留上游的 `PermitRootLogin yes`，host key 也还在；以后重新启用 SSH 时应先改密码/禁用 root 密码登录。`KEEP_SSH=1` 可在重建时保留上游 SSH 启用状态。
- 当前网络未配置、没有为 UML 附加网卡，因此 SSH 仅在后续网络阶段才有实际意义。

登录路径小结：root/1234 与 uml/uml 都已离线可用；`/usr/bin/startxfce4` 与会话文件存在；显示登录需要先补内核 DRM/VT 并启用 LightDM（或安装 Xvfb/Xorg dummy 做无头验证）。

## 5. 图形环境内容（已安装，未显示）

### 5.1 XFCE

| 项目 | 版本/路径 |
|---|---|
| xfce4 | 4.20.1 |
| xfce4-session | 4.20.4-1 |
| xfwm4 | 4.20.0 |
| xfce4-panel | 4.20.7 |
| 启动器 | `/usr/bin/startxfce4`、`/usr/bin/xfce4-session`、`/usr/bin/xfwm4`、`/usr/bin/xfce4-panel` |
| 会话文件 | `/usr/share/xsessions/xfce.desktop`（X11）、`/usr/share/wayland-sessions/xfce-wayland.desktop` |
| 终端 | `/usr/bin/xfce4-terminal`（可选探测，存在） |

### 5.2 LightDM / Xorg / Wayland

| 项目 | 版本/路径 |
|---|---|
| LightDM | 1.32.0-6ubuntu4，`/usr/sbin/lightdm`；unit `/usr/lib/systemd/system/lightdm.service` |
| greeter | slick-greeter 2.2.5-1，`/usr/sbin/slick-greeter` |
| Xorg | xserver-xorg-core `2:21.1.22-1ubuntu1.3`，`/usr/lib/xorg/Xorg` |
| 驱动 | `modesetting_drv.so`；没有 `dummy_drv.so`、`fbdev_drv.so` |
| Wayland 会话 | XFCE Wayland 会话文件存在；`Xwayland` 二进制**不存在** |
| 无头显示 | `Xvfb` **不存在** |

### 5.3 Mesa / Vulkan

| 项目 | 版本/路径 |
|---|---|
| Mesa（mesa-vulkan-drivers、libgl1-mesa-dri） | `27.0.0~git202610251245.e737139f66-2+armbian2~resolute` |
| Vulkan ICD | `/usr/share/vulkan/icd.d/virtio_icd.json`、`lvp_icd.json`；库 `/usr/lib/aarch64-linux-gnu/libvulkan_virtio.so`、`libvulkan_lvp.so` |
| Mesa DRI | `virtio_gpu_dri.so`（→ `libdril_dri.so`）、`zink_dri.so`（→ `libdril_dri.so`）、`swrast_dri.so` |
| 其他 ICD | asahi、broadcom、freedreno、gfxstream、intel、nouveau、panfrost、powervr、radeon 等（均随 Armbian 包存在） |
| Vulkan 工具 | vulkan-tools 1.4.341.0+dfsg1-1；`/usr/bin/vulkaninfo`、`/usr/bin/vkcube` |
| GL/EGL/GBM | `libGL.so.1`、`libEGL.so.1`、`libGLESv2.so.2`、`libgbm.so.1`、`libvulkan.so.1` |

这些是**用户态文件存在性**的证据，不是功能验证。当前内核没有 `/sys/class/drm`、`/dev/dri`、`/dev/fb0`、`/dev/tty0`，因此没有运行 Xorg/LightDM/XFCE，也没有用 `vulkaninfo` 初始化 `virtio` ICD（初始化需要后面的 DRM/virtio-gpu）。

## 6. 构建脚本与可复现性

脚本：`scripts/make-rootfs-armbian.sh`

```sh
cd /home/ltg/linuxonandroid
./scripts/make-rootfs-armbian.sh
```

默认会：

1. 校验官方 `.xz` 的 SHA256；
2. 若 `root.part` 不存在则从 `.xz` 提取（4 MiB 偏移、6720 MiB）；
3. `e2fsck -fn` 并检查 UUID/label/os-release；
4. 提取文件树（若树不存在）；生成/加载 `root.manifest`；
5. 安装 `/um-init`、`/um-command.sh`、systemd 探针 unit/target；
6. 执行 `armbian-prepare-tree.py`（BSP 清理、服务 mask、账号、fstab、hostname）；
7. 合并源 manifest 与 `/home/uml` 的本地所有权覆盖；
8. `fakeroot` 下恢复全部 mode/uid/gid，`mke2fs -d` 生成 8192 MiB ext4；
9. 生成镜像 manifest 并逐路径比较；
10. 检查 fstab/账号/启动 gate 内容，抽查 `/etc`、`/bin`、`sudo`、`shadow`、`/um-init` 等元数据；
11. `gzip -9` 生成 `armbian.ext4.gz`，写 `SHA256SUMS`。

常用环境变量：

| 变量 | 作用 |
|---|---|
| `SIZE_MIB` | 最终镜像大小，默认 8192 MiB |
| `EXTRACT_TREE=1` | 强制重新提取文件树（会覆盖树中手工修改） |
| `REFRESH_BOOT_GATE=1` | 覆盖树中的 `/um-init`、`/um-command.sh` 和 systemd 探针文件 |
| `SKIP_COMPRESS=1` | 跳过 gzip |
| `KEEP_SSH=1` | 不 mask SSH unit |
| `KEEP_FIRMWARE=1` | 保留 `/usr/lib/firmware` |

构建复用两个通用 ext4 manifest 工具：`scripts/debian13-image-manifest.py` 和 `scripts/debian13-apply-manifest.py`。它们只操作 ext4 / ownership manifest，不依赖 Debian 专属逻辑；Debian 13 的构建脚本仍使用同一套工具。`/home/uml` 的本地覆盖清单由 prepare 脚本每次生成到 `rootfs/armbian/work/extra-owners.manifest`。

产物：

```text
rootfs/armbian/root/                 可编辑文件树
rootfs/armbian/root.manifest         来自官方 root.part 的 mode/uid/gid 清单
rootfs/armbian/armbian.ext4          8192 MiB ext4 运行镜像
rootfs/armbian/armbian.ext4.gz       gzip -9 压缩包
rootfs/armbian/SHA256SUMS            image/gz/root.manifest 的 SHA256
rootfs/armbian/work/build.log        本次完整重建日志
```

### 6.1 本次构建校验和

| 文件 | 大小 | SHA256 |
|---|---|---|
| `armbian.ext4` | 8,589,934,592 B | `4d1d728d3a05968d2a04e0a7a5a82df5f1d365589e12af10abd70bed2014f9fa` |
| `armbian.ext4.gz` | 2,153,363,061 B | `397c97c58466c5cbce9adc519ff29cd3c645badd855157b9576d04b7978b2a05` |
| `root.manifest` | 8,223,175 B | `0f84b0d77e9bad1acf5af597c0bb9c3ab09de2168ce54d2c05850c44faae45b8` |

最终文件系统：8192 MiB total，5581 MiB used，2610 MiB free。`rootfs/armbian/SHA256SUMS` 包含上述三个文件的校验和。

## 7. 启动验证

### 7.1 推送与解压

内核：`build/bionic-artifacts/linux-bionic`（Linux 7.3.1，bionic，NDK r30，4 KiB guest page，SMP，`UML_NET_VECTOR=y`）。

```sh
ADB="/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe"

"$ADB" push build/bionic-artifacts/linux-bionic /data/local/tmp/linux-um-bionic
"$ADB" push rootfs/armbian/armbian.ext4.gz /data/local/tmp/armbian.ext4.gz
"$ADB" shell 'cd /data/local/tmp && chmod 755 linux-um-bionic && \
  gzip -dc armbian.ext4.gz > armbian.ext4'
```

本次实测为避免等待压缩，直接推送了未压缩的 `rootfs/armbian/armbian.ext4`（8 GiB）到 `/data/local/tmp/armbian.ext4`，内容与 gz 解压后相同。上面的 gz 推送/解压流程是推荐的可复现传输方式；构建完成后已对 gz 做完整性与 SHA256 校验（见 `rootfs/armbian/SHA256SUMS`）。

### 7.2 必需的 `/um-init` gate（4 vCPU + SECCOMP）

```sh
"$ADB" shell 'cd /data/local/tmp && \
  HOME=/data/local/tmp TMPDIR=/tmp timeout 120 ./linux-um-bionic \
  mem=512M ncpus=4 seccomp=on panic=-1 con=null con0=null,fd:1 \
  init=/um-init ubd0=armbian.ext4 root=/dev/ubda rw \
  2>&1 | cat > boot-armbian-gui.out'
```

日志拉回：

```sh
"$ADB" exec-out cat /data/local/tmp/boot-armbian-gui.out \
  > build/boot-armbian-gui-bionic-4cpu-seccomp.log
tr -d '\r' < build/boot-armbian-gui-bionic-4cpu-seccomp.log \
  > /tmp/armbian-boot.log
mv /tmp/armbian-boot.log build/boot-armbian-gui-bionic-4cpu-seccomp.log
```

结果日志：`build/boot-armbian-gui-bionic-4cpu-seccomp.log`。关键摘录：

```text
Linux version 7.3.1-ga047b53f9200 (um@arm64) ... #2 SMP ...
Userspace mode: SECCOMP
smp: Brought up 1 node, 4 CPUs
ONLINE_CPUS=4
PROC_CPUINFO_PROCESSORS=4
SMP_BROUGHT_UP=[    0.240000] smp: Brought up 1 node, 4 CPUs
GUI_DISPLAY_STATUS=not-verified-kernel-has-no-drm-fb-vt
ARMBIAN_GUI_BOOT_OK
UM_COMMAND_EXIT=0
UMARM_BOOT_OK
reboot: Power down
```

> UML 在 guest 启动前消费 `mem=`、`ncpus=`、`seccomp=on` 等自身参数，所以 guest 的 `/proc/cmdline` 不含 `ncpus=4`，gate 的 `REQUESTED_NCPUS` 为 0。4 vCPU 的直接证据是内核的 `smp: Brought up 1 node, 4 CPUs`、`ONLINE_CPUS=4` 和 `PROC_CPUINFO_PROCESSORS=4`。日志中内核命令行形如：
>
> ```text
> Kernel command line: panic=-1 con=null con0=null,fd:1 init=/um-init ubd0=armbian.ext4 root=/dev/ubda rw console=tty0
> ```

gate 的账号/登录部分输出为：`ACCOUNT root uid=0 gid=0 home=/root shell=/bin/bash`、`ACCOUNT uml uid=1000 gid=1000 home=/home/uml shell=/bin/bash`、`root_password_usable=yes`、`uml_password_usable=yes`、`HOME /home/uml owner=1000:1000 mode=755`、`UML_GROUPS=uml adm dialout cdrom floppy sudo audio video plugdev users input render netdev bluetooth`；其中 SSH 状态为 `SSH_ENABLED=no`、`SSH_UNITS_MASKED=yes`。

### 7.3 可选 systemd 探针

在 `/um-init` gate 通过后，用同一镜像尝试 systemd 启动。探针 target 只会在内核命令行带 `armbian.uml_gate=1` 时运行 gate 并关机，不会进入正常桌面启动：

```sh
"$ADB" shell 'cd /data/local/tmp && \
  HOME=/data/local/tmp TMPDIR=/tmp timeout 120 ./linux-um-bionic \
  mem=1024M ncpus=4 seccomp=on panic=-1 con=null con0=null,fd:1 \
  init=/lib/systemd/systemd systemd.unit=um-probe.target \
  systemd.log_target=console armbian.uml_gate=1 \
  ubd0=armbian.ext4 root=/dev/ubda rw \
  2>&1 | cat > boot-armbian-gui-systemd.out'
```

日志：`build/boot-armbian-gui-bionic-systemd-4cpu-seccomp.log`。结果：systemd 到达 `multi-user.target`，随后 `um-probe.target` 运行 gate；4 CPU 行和 `ARMBIAN_GUI_BOOT_OK` 均出现，随后正常 `Powering off` / `reboot: Power down`。本次启动只报告了两个与硬件能力相关的失败单元：

```text
FAILED_UNIT run-rpc_pipefs.mount loaded failed failed RPC Pipe File System
FAILED_UNIT setvtrgb.service     loaded failed failed Set console scheme
```

`run-rpc_pipefs.mount` 来自 NFS 客户端，`setvtrgb.service` 需要 VT；当前 UML 无 NFS/无 VT，因此它们失败但不阻塞，未发现 Armbian first-run 或板卡 BSP 阻塞。gate 运行时 `systemctl is-system-running` 仍报 `starting`（gate 服务自身仍在启动事务中）；可选包装脚本的 `SYSTEMD_UM_GATE_RC` 打印还受 systemd `%s` 展开影响（见第 8 节第 10 条），不影响 gate 与关机。

说明：`/um-init` 和 systemd 探针都只做用户态存在性/账号/fstab/CPU 检查，不启动 Xorg、LightDM 或 XFCE；`ARMBIAN_GUI_BOOT_OK` 不代表图形界面已出现。

## 8. 当前失败与未完成项

1. **GUI 显示未验证**：当前内核没有 `CONFIG_DRM`/`CONFIG_FB`/`CONFIG_VT`。`/sys/class/drm`、`/dev/dri`、`/dev/fb0`、`/dev/tty0` 均不存在；Xorg modesetting 无法创建显示设备。
2. **LightDM 未启用**：`display-manager.service` 上游不存在，本轮未创建该链接；启用步骤见 4.5。没有在 UML 中验证 LightDM/XFCE 启动。
3. **无头显示工具缺少**：没有 Xvfb、Xorg dummy、Xorg fbdev、Xwayland。不能在本阶段通过 Xvfb 看一眼 XFCE；也没有运行 `vulkaninfo`/`vkcube`。
4. **网络/SSH 未验证**：启动命令没有附加网卡，NetworkManager 等网络服务未验证；SSH 被 mask。`PermitRootLogin yes` 和 host key 仍保留在 `/etc/ssh`。
5. **登录安全**：root/uml 使用弱默认密码；tty1 的 root 自动登录 override 仍存在；这些是开发镜像状态，不应暴露到不可信网络。
6. **BSP 包元数据仍在**：`dpkg` 状态仍列出 `linux-image-current-meson64`、`armbian-firmware` 等包，但文件已删除。未来 apt 操作可能需要 reinstall；本轮遵守约束没有使用 apt。
7. **xattr/ACL 不在 manifest**：ownership manifest 只覆盖 mode/uid/gid；抽查的 `ping`/`passwd` 无扩展属性。若后续依赖 file capabilities，需要另行验证。
8. **通用桌面服务保留**：NetworkManager、cups、bluetooth、ModemManager、chrony 等未 mask；在无硬件的 UML 下可能报错或增加启动时间，但不影响 `/um-init` gate。systemd 探针结果见 7.3。
9. **GUI 加速未验证**：Mesa/Vulkan `virtio`/Zink/llvmpipe 文件存在不等于 Venus/Zink 可用；需要 virtio-gpu 内核支持和 host bridge。
10. **systemd 探针的 RC 行**：可选 gate 包装脚本中的 `printf "...%s..."` 被 systemd 当作 unit specifier 展开，日志出现 `SYSTEMD_UM_GATE_RC=/bin/bash`；`ARMBIAN_GUI_BOOT_OK`、4 CPU 与关机均正常，只有这一行状态显示不对。修复只需把 unit 里的 `%s` 改为 `%%s` 后重建；本轮没有为这个可选日志问题再重建镜像。

## 9. GPU / 显示 / 网络阶段需要补的内容

- **内核**：给 7.3.1 UML 内核增加 `CONFIG_DRM`、`CONFIG_DRM_VIRTIO_GPU`、`VIRTIO_UML`、`UML_PCI_OVER_VIRTIO` 等显示/GPU 选项；如需本地 console，补 `CONFIG_VT`/`CONFIG_FB`（或使用独立的 umfb/headless 方案）。当前 bionic 内核配置没有这些。
- **显示通路**：接入 virtio-gpu/host bridge；启用 LightDM（4.5 的链接）；在 GPU 就绪前可考虑给 rootfs 增加 Xvfb 或 Xorg dummy 做无头截图/回归，但这些包当前未安装。
- **Vulkan/OpenGL**：在 DRM 就绪后运行 `vulkaninfo`、`vkcube`，验证 `virtio_icd.json`/Zink；再按项目路线验证 Venus、VirGL、dma-buf。注意当前 Mesa 27 是 Armbian git 版本。
- **网络/SSH**：给 UML 加 virtio-net/`UML_NET_VECTOR` 对应设备，配置 NetworkManager/netplan；之后才考虑 SSH/VNC。重新启用 SSH 前先移除 tty1 root 自动登录、改默认密码、关掉 `PermitRootLogin yes`。
- **构建工具**：镜像当前剩余约 2,610 MiB（2.5 GiB）；GPU 阶段若需要 gcc/clang、meson/ninja、git、内核头文件、Mesa 测试工具，需评估空间并按需增大 `SIZE_MIB`。本轮未使用 apt/包管理器。
- **固件**：已移除 565 MiB `/usr/lib/firmware`；若后续需要 Wi-Fi/蓝牙，应恢复 `/usr/lib/firmware`（`KEEP_FIRMWARE=1` 重建或恢复包文件）。
- **登录策略**：把 root/tty1 自动登录改为普通用户登录，配置 LightDM 自动登录或密码登录，确认普通用户 `uml` 在 XFCE 中的权限。

## 10. 相关文件

- 构建脚本：[make-rootfs-armbian.sh](../scripts/make-rootfs-armbian.sh)
- 清理脚本：[armbian-prepare-tree.py](../scripts/armbian-prepare-tree.py)
- 启动 gate：[armbian-um-command.sh](../scripts/armbian-um-command.sh)
- systemd 探针：[armbian-um-boot-gate.service](../scripts/armbian-um-boot-gate.service)、[armbian-um-probe.target](../scripts/armbian-um-probe.target)
- 镜像与文件树：`rootfs/armbian/`
- 候选调研：[gui-rootfs-candidates.md](gui-rootfs-candidates.md)
- 启动 bring-up 历史：[boot-bringup.md](boot-bringup.md)
