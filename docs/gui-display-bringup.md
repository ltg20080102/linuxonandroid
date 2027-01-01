# GUI 显示阶段（display/scanout → KMS → LightDM/XFCE）报告

> **工作区清理（2027-01-01）：** 旧 GUI 测试帧目录（`device-test-gui-1..6`）
> 和旧 repro/headless 产物已删除；最终证据 `device-test-gui-final` 与当前
> 内核/helper 基准仍保留，见 [workspace-baseline.md](workspace-baseline.md)。

> 日期：2027-01-01（Asia/Shanghai）
> 范围：host helper 的虚拟屏幕/scanout/EDID、guest KMS 与 `/dev/fb0`、VT 与 UML
> stdio console 共存、LightDM 自动登录 Xorg modesetting + XFCE、真实帧证据。
> 设备：Android 17 ARM64 root（KernelSU），ADB serial `595c95a1`。
> 状态：**`--gui` RESULT=PASS（74 PASS / 0 FAIL）**；原有 host-visible compute 与
> GLES/VirGL 回归均 PASS。输入、WSI/vkcube、dma-buf 零拷贝等仍为未完成项。
>
> **整合更新（2027-01-01）：** lead 已审核并整合：内核 `um-arm64` 已快进到
> `be0c25178`，helper `uml-gpu` `main` 已快进到 `9a59beb`，主仓库 submodule 与文档
> 已更新。报告中的分支名与未合并状态为报告完成时的阶段记录。

## 1. 结论摘要

| 项目 | 结果 |
| --- | --- |
| 内核 VT 共存 | **已实现并验证**：`CONFIG_VT=y` 时 UML stdio console 改用动态主设备号 0 + `umltty0..15`，VT 保留 tty major 4 和 `/dev/tty0..63`；fd:1 console 仍输出，`/dev/tty0..7` 为 4:0..4:7 |
| KMS / EDID / fb0 | **已验证**：`[drm] features: +virgl +edid +resource_blob +host_visible`、`number of scanouts: 1`、`fb0: virtio_gpudrmfb frame buffer device`；`card0-Virtual-1 status=connected enabled=enabled modes=480x800` |
| Xorg | **已验证**：LightDM 启动 `/usr/bin/X -core -logfile /tmp/lightdm-log/Xorg-ldm.log :0 -seat seat0 -auth ... -nolisten tcp vt7 -novtswitch`；日志有 `using VT number 7`、`modeset(0): using drv /dev/dri/card0`、`Output Virtual-1 connected`、`using initial mode 480x800` |
| LightDM | **已验证**：`lightdm-autologin` 以用户 `uml` 启动 XFCE；`LIGHTDM_OK=1`、`LIGHTDM_XFCE_READY=1` |
| XFCE | **已验证**：`xfce4-session`、`xfwm4`、`xfce4-panel`、`xfdesktop`、`xfce4-notifyd` 均在运行 |
| 帧证据 | host helper 的 PPM 环（最终 15 帧，最佳 2470 色）+ `screen.png`；guest `xfce4-screenshooter` 截图与 host scanout 帧仅 9451/384000（2.5%）像素不同 |
| host-visible 回归 | **PASS**（50 PASS / 0 FAIL）：新 helper + 基线 VT=n 内核 `ca79fbd1...`；Venus compute、GLES、console、4 CPU、无 panic、unbind、无残留均通过 |
| GLES/VirGL 回归 | **PASS**（24 PASS / 0 FAIL）：新 helper 默认 headless 模式（无 Venus） |
| 输入 / WSI / dma-buf 零拷贝 / Android app | 未完成，见第 10 节 |

## 2. 分支、提交与产物

### 2.1 内核

- 仓库：`/home/ltg/linuxonandroid/linux-um-arm64`
- 分支：`um-arm64-gui-display`（基于 `um-arm64` HEAD `1c113f745`，即 host-visible 基线）
- 提交：`be0c251786bca9067b06f3e0e7edf2bd86eb49a4` — `um: stdio console: coexist with CONFIG_VT`
- 已推送到 fork `git@github.com:ltg20080102/linux-um-arm64.git` 的 `um-arm64-gui-display`；未改动/未推送 Raymer 上游。
- 工作树干净；无未提交改动。

产物（新目录，未覆盖 `build/gpu-artifacts*`）：

| 文件 | 大小 | SHA256 |
| --- | ---: | --- |
| `build/gui-artifacts/linux-bionic` | 11,915,872 B | `3fed5c11aa355ae5046a7fc96976ef4ae1ca1f6f829fff7f4733bfd67af768be` |
| `build/gui-artifacts/stub_exe_bionic` | 2,000 B | `e0806b97ed8bc9b9021eca327e07a0082d6d99ec1619ccb93a20c9506b2be1fe` |

- 内核版本字符串：`7.3.1-gbe0c251786bc`（由干净提交构建，无 `-dirty`）。
- `.config`：`build/um-arm64-bionic-gui/.config`，SHA256
  `f9745768af8dd71736e68344521ecc9ed7488719a0dd8fa08b67f9c917b8067e`。
  该哈希与保留的 VT=y 参考 `build/um-arm64-bionic-gpu/.config` **完全一致**；
  即本轮没有引入新的配置符号，只是把现有 `config/um-arm64-gpu-vt.config`
  fragment 与 page4k + smp + gpu 片段组合后用已修复的内核重新构建。
- 构建日志：`build/gui-artifacts/build-bionic-20270101T100926Z.log`（0 个 `error:`）。
- 配置 fragment 顺序：
  `config/um-arm64-page4k.config` → `tools/um-arm64/config/smp.config` →
  `config/um-arm64-gpu.config` → `config/um-arm64-gpu-vt.config`。
- 关键配置：`CONFIG_EXPERT=y`、`CONFIG_VT=y`、`# CONFIG_VT_CONSOLE is not set`、
  `CONFIG_DRM_VIRTIO_GPU_KMS=y`、`CONFIG_DRM_FBDEV_EMULATION=y`、`CONFIG_DEVTMPFS=y`；
  `FRAMEBUFFER_CONSOLE` 因 `depends on FB_CORE && !UML` 仍不可用（无 fbcon）。
- 可重复性：另外从**全新 `O=`/`ART=`**（`build/um-arm64-bionic-gui-repro` /
  `build/gui-artifacts-repro`）用同一配置、同一时间戳重建了内核：产物大小
  （11,915,872 B）、版本字符串和 `.config` 均相同，但二进制 SHA256 不同
  （`f95d776c154ab75dbbccd23c672c67ea51fab45373c3389462981decd95d88af`，
  与最终测试产物恰有 22 字节不同）。因此**内核构建不是字节级可重复**；
  最终设备验证使用的是上表中的 `3fed5c11...`。stub 两次构建哈希相同。
  可重复性构建日志：
  `build/gui-artifacts-repro/build-bionic-20270101T101401Z.log`（0 个 `error:`）。

### 2.2 host helper（`uml-gpu`）

- 仓库：`/home/ltg/linuxonandroid/uml-gpu`
- 分支：`gui-display`（基于 `main` HEAD `2684a73`）
- 提交：`9a59bebe8211ce3642830a0393d3e005ef0c8f24` — `Add virtual scanout and KMS/Xorg/LightDM guest test`
- 已推送到 origin `git@github.com:ltg20080102/linux7.3.1-uml-gpu.git` 的 `gui-display`；
  未改动 `main`，未 force push。工作树干净。
- 新 patch：`patches/uml-android-virtual-screen.patch`，SHA256
  `fd12bed784c7a6a187c2b45b1acf5000ec080728bbbecbd4236d3196fa4b1fba`。
  `scripts/build-android.sh` 按 venus → host-visible → virtual-screen 顺序应用；
  `scripts/versions.env`、`scripts/fetch-deps.sh`、`patches/README.md`、manifest 均已更新。
- 从 pinned upstream（`abhishek-raj/uml-android@cdcdfc9...`、virglrenderer
  `ca50e008...`）用 `SKIP_FETCH=1 WORK=build/gui` 连续构建两次，`gpu_device`
  哈希两次一致；`libvirglrenderer.so` 与 `virgl_render_server` 与 host-visible
  构建字节一致。

产物 `build/gui/artifacts/`（未提交）：

| 文件 | 大小 | SHA256 |
| --- | ---: | --- |
| `gpu_device` | 36,568 B | `b54f60780b96fff3032278558971acae9b4d2d480d0720d2eb69a9b0b93f410f` |
| `libvirglrenderer.so` | 4,050,208 B | `5489b7c2cc12520a17884c3b4f6af7432777e63f6d513438bbc716d1a4e91ad6` |
| `virgl_render_server` | 2,429,624 B | `ef9d8dcd16b4f22706847e454cfc28a7caa69608a2d7cdfbdee0befc699ceb75` |
| `gles_probe` | 72,360 B | `fece52513f8adf621f3c432e3119a10d187226858182603cd1b44e5fc73356e0` |
| `vk_probe` | 71,144 B | `a9fcbc08fd29580f6348eb04792a08eca0cfbe802a293c2074fe7c466836b7e6` |
| `vk_compute_probe` | 73,304 B | `e9f327530b2abd6c7fc23121b048130e6535bea7da863e7148657ce204edf028` |

`build/gui/artifacts/MANIFEST.txt` 记录了 pinned commit、NDK、编译参数、四个 patch
的 SHA256、`UML_GPU_VIRTUAL_SCREEN` / `UML_GPU_SCREEN_DUMP` 运行变量和三个 helper
哈希；`SHA256SUMS.run2` 是第二次构建的校验和。

## 3. 内核：VT 与 UML stdio console 共存设计

### 3.1 冲突原因

`CONFIG_VT=y` 时 `tty_init()`（device_initcall 阶段）调用 `vty_init()`，用
`TTY_MAJOR`（4）注册 VT 的 `console_driver`（minor 1..63，即 `/dev/tty1..63`），
并单独注册 `/dev/tty0`（4:0）。UML stdio console 的 `stdio_init()` 是
`late_initcall`，其 `register_lines()` 也用 major 4、minor 0..15 注册
`tty` tty_driver；字符设备区域已被 VT 占用，`tty_register_driver()` 失败，
打印 `register_lines : can't register UML console driver`。又因
`VT_CONSOLE=n` 没有 VT printk console，fd:1 的 UML console 丢失，最终只剩
`mc-1`。

### 3.2 实现（`arch/um/drivers/stdio_console.c`）

提交 `be0c25178` 中新增（`git show be0c25178`）：

```c
#ifdef CONFIG_VT
#define UML_CONSOLE_MAJOR 0               /* tty_register_driver 动态分配 */
#define UML_CONSOLE_DEVICE_NAME "umltty"
#else
#define UML_CONSOLE_MAJOR TTY_MAJOR
#define UML_CONSOLE_DEVICE_NAME "tty"
#endif
```

并用于 `driver.major` / `driver.device_name`。要点：

- `CONFIG_VT=y` 时，UML console 走 `major=0` 的动态分配，设备名为
  `umltty0..15`；VT 继续拥有 `/dev/tty0..63`。
- console 结构体的 `.name` 仍是 `tty`，所以内核命令行 `console=tty0`、
  `printk: legacy console [tty0] enabled` 和
  `Console initialized on /dev/tty0` 的输出保持不变（最后一条消息来自
  `chan_kern.c` 的 console 名，不是 tty 设备节点名；GUI 内核中实际
  `/dev/tty0` 属于 VT，UML console 节点是 `/dev/umltty0`）。
- `CONFIG_VT=n` 时宏展开回 `TTY_MAJOR` / `"tty"`，即 VT=n 基线（包括
  host-visible 内核）的设备号、名称与行为完全不变，`/dev/tty0` 仍是 UML console。
- `ssl` 串口行（`ttyS*`，major 4 minor 64..127）不在 VT 的 0..63 范围，未改动。
- 这是 console 驱动设备号的调整，不是 guest Mesa shim、guest-vram 或
  UDMABUF 绕行；host-visible 路径不变。

### 3.3 验证

最终 `--gui` 启动日志（`uml-gpu/build/device-test-gui-final/boot-gpu.out`）：

```text
Initialized stdio console driver
Console initialized on /dev/tty0
printk: legacy console [tty0] enabled
printk: legacy console [mc-1] enabled
smp: Brought up 1 node, 4 CPUs
EXT4-fs (ubda): mounted filesystem ... ro with ordered data mode
```

guest 内 `/dev/tty0..7` 均为 `crw------- 1 root root 4, 0..7`；fd:1 的
`/um-init` 输出与 `UMARM_BOOT_OK` 正常（说明 fd:1 stdout console 未丢失）。
VT=n 基线内核 `build/gpu-artifacts-hostvisible/linux-bionic` 的 console
检查在回归中仍 PASS。

## 4. 显示链路：helper 虚拟屏幕 + KMS/EDID/fb0/scanout

### 4.1 helper 虚拟屏幕（`patches/uml-android-virtual-screen.patch`）

upstream `gpu_device.c` 本已支持 5 参数 `gpu_device LIBRARY SOCKET SCREEN_FD
READY_FD`，但 ADB-only 测试没有 Android app 提供共享屏幕，3 参数模式
`screen=NULL`，于是 `num_scanouts=0`、无 EDID、KMS disabled。新 patch 增加两个
opt-in 环境变量，**默认 3 参数 headless 行为不变**：

- `UML_GPU_VIRTUAL_SCREEN=1`（3 参数模式）：helper 用
  `syscall(__NR_memfd_create)` 创建并 `mmap` 一块 `UML_VIDEO_SIZE`
  （4096 头 + 3×480×800×4 帧）的 mailbox 作为 `screen`，并创建 frame eventfd；
  `GET_CONFIG.num_scanouts=1`，`GET_EDID` / `SET_SCANOUT` / `RESOURCE_FLUSH`
  生效。`show()` 仍把当前 scanout 资源 `transfer_read_iov` 到 mailbox 帧，
  事件 fd 行为与 5 参数模式一致。
- `UML_GPU_SCREEN_DUMP=<path>`：`show()` 每次把内容变化后的帧写成 P6 PPM
  到 `<path>.<slot>`（32 槽环，`slot = 已变帧数 % 32`）；同内容帧跳过。
  5 参数屏幕模式也可使用该变量。
- 5 参数 Android 共享屏幕路径保持原样：仍用 upstream 的方式 mmap 调用方传入的
  `SCREEN_FD`，并复用同一套 `show()`/KMS/EDID/SET_SCANOUT 代码。
- 与 host-visible/Venus 无冲突：`UML_GPU_VENUS=1`、
  `UML_GPU_HOST_VISIBLE=1`、`UML_GPU_VIRTUAL_SCREEN=1` 同时启用即为本轮最终
  测试配置。helper 的 `-Werror` 构建通过。

### 4.2 guest 看到的 KMS / fbdev

最终日志（`device-test-gui-final`）：

```text
[drm] features: +virgl +edid +resource_blob +host_visible
[drm] features: +context_init -blob_alignment
[drm] number of scanouts: 1
[drm] Initialized virtio_gpu 0.1.0 for virtio-uml.0 on minor 0
virtio-uml virtio-uml.0: [drm] fb0: virtio_gpudrmfb frame buffer device
```

`/sys/class/drm/card0-Virtual-1`：

```text
status=connected enabled=enabled modes=480x800
```

`/dev/fb0` 存在，`/dev/dri/card0`、`/dev/dri/renderD128` 存在。fbdev emulation
在 KMS connector 为 enabled 时创建了 `virtio_gpudrmfb`；没有 fbcon
（`FRAMEBUFFER_CONSOLE` 在 UML 上不可用），Xorg 直接走 modesetting/DRM。
`GET_DISPLAY_INFO` 的 `pmodes[0]` 和 EDID 由 helper 的 480×800 固定时序提供。

## 5. LightDM 自动登录 XFCE 的修复

### 5.1 根因

首次 LightDM 尝试中，LightDM 日志显示：

```text
Seat seat0: Using VT 7
Launching process 204: /usr/bin/X :0 -seat seat0 -auth /tmp/lightdm-run/root/:0 -nolisten tcp vt7 -novtswitch
Process 204 exited with return value 1
```

`/tmp/lightdm-log/x-0.log`（LightDM 的 X stdout/stderr 日志）给出真正原因：

```text
Fatal server error:
(EE) Cannot open log file "/var/log/Xorg.0.log"
```

测试 rootfs 以 `ro` 挂载。LightDM 的默认 `xserver-command` 是 `X -core`
（来自 rootfs 的 `lightdm.conf.d/02_ubuntu.conf`），**没有传 `-logfile`**，
所以 Xorg 尝试打开默认的 `/var/log/Xorg.0.log`，失败后直接退出。因此问题不在
VT/DRM/seat/D-Bus，而在只读 rootfs 的 `/var/log`。手动测试里 Xorg 一直带
`-logfile /tmp/Xorg.log`，不依赖 `/var/log`，所以 gui-1/2 在未挂 tmpfs 时也能
启动。最终脚本同时做两件事：把 `/var/log` 挂成 tmpfs，并给 LightDM 的
`xserver-command` 显式加 `-logfile /tmp/lightdm-log/Xorg-ldm.log`；
`/var/log` 与 rootfs 镜像内容均未持久修改。

### 5.2 最终会话脚本（只写 `/tmp` 与 tmpfs）

`uml-gpu/scripts/device/session-init.sh` 在 `uml_gpu_gui=1` 时：

1. 挂载 `tmpfs` 到 `/var/log`（`VAR_LOG_FSTYPE=tmpfs`），让任何 Xorg 都能写默认日志。
2. 启动系统 D-Bus（`dbus-daemon --system --fork`，`SYSTEM_DBUS_READY=1`）。
3. 写 `/tmp/lightdm.conf`（同时复制到 session 目录便于回传）：

   ```ini
   [LightDM]
   run-directory=/tmp/lightdm-run
   log-directory=/tmp/lightdm-log
   cache-directory=/tmp/lightdm-cache
   user-authority-in-system-dir=true
   sessions-directory=/usr/share/xsessions
   [Seat:*]
   type=local
   user-session=xfce
   autologin-user=uml
   autologin-user-timeout=0
   autologin-session=xfce
   session-wrapper=/tmp/lightdm-session
   xserver-command=X -core -logfile /tmp/lightdm-log/Xorg-ldm.log
   ```

4. `/tmp/lightdm-session` wrapper 把 `HOME=/tmp/home-uml`、`XDG_RUNTIME_DIR=/tmp/run-uml`、
   `XDG_CACHE_HOME`、`XDG_CONFIG_HOME`、`XDG_DATA_HOME` 指向 tmpfs，然后 `exec
   /usr/sbin/lightdm-session "$@"`；rootfs 只读，`/home/uml` 不可写。
5. `/usr/sbin/lightdm --config=/tmp/lightdm.conf --debug`，等待
   `xfce4-session` 与 `xfce4-panel` 进程出现；随后运行 xrandr / xwininfo /
   xlsclients / xprop 探针，并以 `uml` 用户运行
   `xfce4-screenshooter -f -s /tmp/xfce-shot.png`。
6. 先杀 session，再杀 LightDM/Xorg；最后 unbind virtio-gpu 并退出。

`--gui` 的检查要求 `LIGHTDM_OK=1`。手动 `Xorg :0 -novtswitch -sharevts -ac` +
`startxfce4` 仅作为诊断回退保留（`LIGHTDM_OK=0` 时会运行它以便收集证据），
但 runner 会判 LightDM 相关项 FAIL，不会以手动路径判定 PASS。

### 5.3 最终 LightDM/Xorg 证据

- LightDM 日志（`device-test-gui-final/lightdm.log`）：

  ```text
  Seat seat0: Using VT 7
  Launching process 206: /usr/bin/X -core -logfile /tmp/lightdm-log/Xorg-ldm.log :0 -seat seat0 -auth /tmp/lightdm-run/root/:0 -nolisten tcp vt7 -novtswitch
  Session pid=256: Started with service 'lightdm-autologin', username 'uml'
  ```

- Xorg 日志（`device-test-gui-final/Xorg-ldm.log`）：

  ```text
  (++) using VT number 7
  (II) modeset(0): using drv /dev/dri/card0
  (II) modeset(0): Output Virtual-1 connected
  (II) modeset(0): Output Virtual-1 using initial mode 480x800 +0+0
  ```

- guest 内 `xrandr --current`：

  ```text
  Screen 0: minimum 320 x 200, current 480 x 800, maximum 8192 x 8192
  Virtual-1 connected 480x800+0+0
     480x800       60.00*+
  ```

- 进程（session.log）：`lightdm`、`Xorg`、`xfce4-session`、`xfwm4`、
  `xfce4-panel`、`xfdesktop`、`xfce4-notifyd`、`dbus-daemon` 均在运行；
  `XORG_STOPPED=1`。

- 已知无害告警：没有 systemd/logind/ConsoleKit/AccountsService，LightDM 报
  `Failed to get list of logind seats` 后回退到默认 seat；`org.freedesktop.Accounts`
  查询失败；`/var/lib/lightdm/data` 不存在；Xorg 报没有可选 fbdev 模块。
  这些都不影响最终 XFCE 会话。`xfdesktop` 报默认壁纸
  `/usr/share/xfce4/backdrops/xubuntu-wallpaper.png` 不存在，因此桌面背景为黑色；
  顶栏、桌面图标、底部 dock 和 XFCE PolicyKit Agent 窗口仍正常显示。

## 6. 设备验证与证据

### 6.1 最终 `--gui` 命令

```sh
cd /home/ltg/linuxonandroid/uml-gpu
ART="$PWD/build/gui/artifacts" \
ADB="/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe" \
  ./scripts/run-device-virgl-test.sh --gui \
  --kernel "$PWD/../build/gui-artifacts/linux-bionic" \
  --dir /data/local/tmp/uml-gpu-gui \
  --logdir "$PWD/build/device-test-gui-final" --timeout 330
```

结果：**`RESULT=PASS`，74 PASS / 0 FAIL**（完整输出见
`uml-gpu/build/device-test-gui-final-run.log`；设备侧日志在
`uml-gpu/build/device-test-gui-final/`）。

`--gui` 隐含 `--host-visible --virtual-screen`；其启动参数包括：

```text
mem=512M ncpus=4 seccomp=on panic=-1 con=null con0=null,fd:1 console=tty0
init=/um-init ubd0=/data/local/tmp/armbian.ext4 root=/dev/ubda ro
neoproot_session=/data/local/tmp/uml-gpu-gui/session
virtio_uml.device=/data/local/tmp/uml-gpu-gui/virgl-test/gpu.sock:16
uml_gpu_venus=1 uml_gpu_gui=1
```

host 侧 helper 以如下环境启动（由 `run-gpu.sh` 设置）：

```sh
UML_GPU_VENUS=1 UML_GPU_HOST_VISIBLE=1 UML_GPU_HOST_VISIBLE_MB=1024 \
UML_GPU_VIRTUAL_SCREEN=1 UML_GPU_SCREEN_DUMP=/data/local/tmp/uml-gpu-gui/screen.ppm \
RENDER_SERVER_EXEC_PATH=/data/local/tmp/uml-gpu-gui/virgl-test/virgl_render_server \
setsid ./virgl-test/gpu_device ./virgl-test/libvirglrenderer.so ./virgl-test/gpu.sock
```

helper 日志确认 `Virtual screen enabled: 480x800 mailbox`、
`Screen dump enabled: ...`、`SCREEN_DUMP_FRAMES=15`。

### 6.2 帧证据

- 原始帧：`device-test-gui-final/screen.ppm.00` … `.14`（P6，480×800，内容变化的帧）。
- 最佳帧：`screen.ppm.11`，2470 色（`screen-frames.txt`：`frame_count=15 best=screen.ppm.11 colors=2470`）。
- PNG：`device-test-gui-final/screen.png`（24,541 B，SHA256
  `ca5e4f918d1dc1e8483297d168a27d110ffb9803ade9f2f157dcd50e0d69ec6e`）。
- guest X 截图：`device-test-gui-final/xfce-shot.png`（25,750 B，SHA256
  `7ea568e598a5e11cc778f4ee352c7737ee3c3f815a2c55e86ed5b9e3623e4dcc`）。
- 对比：`screen-compare.txt`

  ```text
  guest_screenshot=xfce-shot.png scanout_frame=screen.ppm.11
  pixels_differing_gt48=9451 of 384000 (2.5%)
  ```

  即 host helper 从 virtio-gpu scanout 资源读出的帧与 guest X server 自己
  渲染并 `XGetImage` 的截图在 97.5% 像素上一致（差异来自截图时刻不同、
  时钟/光标/弹窗等）。
- 肉眼可见内容（480×800）：XFCE 顶部 panel（Applications 菜单、工作区、
  时钟 `2027-01-01 10:11`、`UML desktop user`）、左侧桌面图标
  Home / File System / Trash、底部 dock、XFCE PolicyKit Agent 窗口。
- PPM→PNG 与最佳帧选择、对比脚本内嵌在
  `uml-gpu/scripts/run-device-virgl-test.sh` 的 `python3 - "$LOGDIR"` 段中，
  使用 host 上已有的 Pillow；`screen-frames.txt` / `screen-compare.txt`
  是其输出。若主机没有 PIL，PPM 原始帧仍保留。

### 6.3 本轮失败与修正记录

| 现象 | 根因 | 修复 |
| --- | --- | --- |
| gui-1 最终 PPM 全黑（1 色） | `show()` 覆盖写最新帧；杀掉 XFCE 后最后一帧是 Xorg 清屏黑色 | helper 改为 32 槽 PPM 环并跳过未变化帧，host 选最多颜色帧 |
| gui-3 `Xorg.log` 缺 Output/模式 | 日志在 X socket 出现时复制，Xorg 后续输出未采集 | session 在 XFCE 就绪后再复制；LightDM 路径单独拉 `Xorg-ldm.log` 和 `lightdm-x0.log` |
| gui-3/4 LightDM X 立即退出 | Xorg 无法打开只读 `/var/log/Xorg.0.log` | `/var/log` 挂 tmpfs；`xserver-command` 显式 `-logfile /tmp/lightdm-log/Xorg-ldm.log` |
| gui-4 `xwininfo` 等正常但 runner FAIL | 检查项写了 LightDM 日志中不存在的 `Starting X server`，且把回退路径日志当 LightDM 日志 | 改用 `Launching X Server`，LightDM 路径读 `Xorg-ldm.log`，仅 `LIGHTDM_OK=0` 时才检查手动回退日志 |
| gui-5 `screen-compare.txt` 缺失、PNG 无法打开 | `pull_file` 对所有文件 `tr -d '\r'`，破坏二进制的 0x0d 字节 | 新增 `pull_bin()` 用于 PPM/PNG；最终截图完整 |
| gui-6 前 ring 文件跨轮残留 | 清理只删 `screen.ppm` 未删 `screen.ppm.*` | runner 开跑前用通配符清理 ring |
| ADB 一次瞬时掉线（gui-2） | 设备 USB/adb 瞬时断开；设备侧脚本继续跑完 | 重跑；最终运行无掉线；结束后确认无残留 |

## 7. 回归

均使用最终 helper（`build/gui/artifacts/`）和**原基线 VT=n host-visible 内核**
`build/gpu-artifacts-hostvisible/linux-bionic`（SHA256
`ca79fbd1b68bda01c54a3cc42ee73b973db872b8be61939d84d5f8d8250b5d93`）：

| 测试 | 目录 | 结果 |
| --- | --- | --- |
| `--host-visible`（Venus + compute + GLES + console + 4 CPU + unbind + 残留） | `uml-gpu/build/device-test-gui-regression-hostvisible/` | **PASS，50 PASS / 0 FAIL** |
| 默认 headless（GLES/VirGL，无 Venus） | `uml-gpu/build/device-test-gui-regression-gles/` | **PASS，24 PASS / 0 FAIL** |

命令分别为：

```sh
ART="$PWD/build/gui/artifacts" ADB="..." \
  ./scripts/run-device-virgl-test.sh --host-visible \
  --kernel "$PWD/../build/gpu-artifacts-hostvisible/linux-bionic" \
  --dir /data/local/tmp/uml-gpu-gui-reg \
  --logdir "$PWD/build/device-test-gui-regression-hostvisible"

ART="$PWD/build/gui/artifacts" ADB="..." \
  ./scripts/run-device-virgl-test.sh \
  --kernel "$PWD/../build/gpu-artifacts-hostvisible/linux-bionic" \
  --dir /data/local/tmp/uml-gpu-gui-reg-gles \
  --logdir "$PWD/build/device-test-gui-regression-gles"
```

最终 `--gui` 运行本身也在同一 boot 中重跑了 host-visible compute 与 GLES 检查
（74 项 PASS 中包含 `VK_COMPUTE_OK=1`、`VK_COMPUTE_MISMATCHES=0`、`GLES_PROBE_OK=1`、
`GL_RENDERER=virgl (Adreno (TM) 840)`、center/corner 像素）。

## 8. 复现命令

### 8.1 内核

```sh
cd /home/ltg/linuxonandroid
export NDK=/home/ltg/android/ndk/android-ndk-r30 API=30 \
  O=/home/ltg/linuxonandroid/build/um-arm64-bionic-gui \
  ART=/home/ltg/linuxonandroid/build/gui-artifacts \
  JOBS=4 \
  EXTRA_CONFIG="/home/ltg/linuxonandroid/config/um-arm64-page4k.config \
    /home/ltg/linuxonandroid/linux-um-arm64/tools/um-arm64/config/smp.config \
    /home/ltg/linuxonandroid/config/um-arm64-gpu.config \
    /home/ltg/linuxonandroid/config/um-arm64-gpu-vt.config" \
  KBUILD_BUILD_TIMESTAMP="Thu Jan  1 00:00:00 UTC 1970"
bash linux-um-arm64/tools/um-arm64/harness/build-bionic.sh
```

（该命令用独立 `O=`/`ART=`，不覆盖 `build/gpu-artifacts*`；`build/gui-artifacts-repro/`
是全新 O 的可重复性构建，其二进制与最终测试产物有 22 字节差异，见第 2.1 节。）
源码树在提交 `be0c25178` 后构建；修改源码会改变内核版本字符串。

### 8.2 helper

```sh
cd /home/ltg/linuxonandroid/uml-gpu
WORK="$PWD/build/gui" SKIP_FETCH=1 JOBS=4 ./scripts/build-android.sh
```

（`SKIP_FETCH=1` 要求 `build/gui/{upstream,tools,downloads}` 已从 pinned 源准备好；
没有它们时去掉 `SKIP_FETCH=1` 让 `fetch-deps.sh` 重新拉取。）

### 8.3 设备

见第 6.1 节最终 `--gui` 命令；回归见第 7 节。运行前后设备侧目录为
`/data/local/tmp/uml-gpu-gui*`，rootfs 为测试副本
`/data/local/tmp/armbian.ext4`（只读挂载），canonical
`rootfs/armbian/armbian.ext4` 未修改。

## 9. 约束遵守说明

- 未使用 host `apt`/`apt-get`；helper/内核构建均用既有 NDK/Meson/本地工具。
- 未修改 canonical rootfs 或设备系统分区；ADB 只写 `/data/local/tmp`；
  测试 rootfs 只读挂载，会话写入全部在 `/tmp`、`/run` 与 `/var/log` tmpfs。
- 新内核使用独立 `O=build/um-arm64-bionic-gui` 与
  `ART=build/gui-artifacts`；VT=y 参考 `build/gpu-artifacts/`、VT=n
  `build/gpu-artifacts-vtoff/`、host-visible `build/gpu-artifacts-hostvisible/`
  均未覆盖；helper 新构建在 `build/gui/artifacts`，未覆盖
  `build/host-visible/artifacts`。
- 内核改动只推到 fork 的 `um-arm64-gui-display`，未改 `um-arm64` 基线分支、
  未推 Raymer；helper 推到 origin 的 `gui-display`，未改 `main`；均未 force push。
- 设备测试结束后检查：`gpu_device`、`virgl_render_server`、`linux-bionic`、
  `Xorg`、`lightdm`、`xfce*` 均无残留进程；各轮 runner 末尾
  `HELPER_STILL_RUNNING=0`、`RENDER_SERVER_LEFTOVER=0`、无残留 GPU 进程。

## 10. 未完成项与限制

1. **输入**：`VIRTIO_INPUT` 未启用，helper 无输入路径；X 会话没有键盘/指针设备。
   本阶段按计划只验证显示。
2. **WSI / vkcube**：`vkcube --wsi display` 需要可呈现的 WSI，本轮未重测；
   host 仍缺 `VK_EXT_image_drm_format_modifier`（Vulkan 报告
   `VK_DEVICE_0_EXT_VK_EXT_image_drm_format_modifier=0`）；scanout 已可用但
   image/dma-buf 呈现路径未验证。
3. **dma-buf 零拷贝/PRIME**：未实现/未验证。scanout 帧是 helper 通过
   `transfer_read_iov` 读到 mailbox 的，存在一次读回；还不是 guest 直接
   dma-buf 扫描输出。
4. **Android app 路径**：5 参数共享屏幕代码保留且与虚拟屏幕共用同一
   `show()`，但未在 Android app/SELinux 环境下测试；AHardwareBuffer/memfd
   创建屏幕、app 权限、
   `VIRTIO_GPU_F_BLOB_ALIGNMENT` 仍未解决。
5. **通用 vhost-user hostmem**：`SHMEM_MAP/UNMAP` 仍走 UML 专用 slave-request
   通道；通用 upstream vhost-user-gpu hostmem 兼容未做。
6. **fbcon**：`FRAMEBUFFER_CONSOLE` 在 UML 上不可用（Kconfig `depends on
   FB_CORE && !UML`），GUI 内核的 VT 控制台只有 dummy console；KMS/fb0 由
   Xorg 使用，tty1 上的文本 console 没有图形输出。
7. **只读 rootfs 的 Xorg 日志**：LightDM/Xorg 需要可写 `/var/log`；会话用
   tmpfs + `-logfile` 解决。若换用其他 init/userland，需要保留这个处理。
8. **无 systemd/logind/ConsoleKit**：LightDM 以无 logind 模式工作，有
   `Failed to get list of logind seats`、AccountsService、`/var/lib/lightdm/data`
   等告警；会话管理/多用户切换未验证。
9. **关机 workaround**：7.3.1 的 virtio-gpu double-unplug 仍在，测试会话在
   poweroff 前 unbind virtio0；未修内核 bug。
10. **壁纸缺失**：xfdesktop 报 `/usr/share/xfce4/backdrops/xubuntu-wallpaper.png`
    不存在，桌面背景为黑色；可在 rootfs 后续补齐壁纸（本阶段不改 rootfs）。
11. **输入/窗口应用**：画面中的 XFCE PolicyKit Agent 窗口是会话自带的
    notification；没有主动打开终端窗口，也未验证应用运行时交互。

## 11. 关键路径速查

| 内容 | 路径 |
| --- | --- |
| 内核源码/分支 | `linux-um-arm64` @ `um-arm64-gui-display` / `be0c25178` |
| 内核产物 | `build/gui-artifacts/linux-bionic`（`3fed5c11...`） |
| 内核 `.config` | `build/um-arm64-bionic-gui/.config`（`f9745768...`） |
| helper 源码 | `uml-gpu` @ `gui-display` / `9a59bebe...` |
| helper patch | `uml-gpu/patches/uml-android-virtual-screen.patch`（`fd12bed7...`） |
| helper 产物 | `uml-gpu/build/gui/artifacts/gpu_device`（`b54f6078...`） |
| 最终 GUI 日志 | `uml-gpu/build/device-test-gui-final/` |
| 最佳帧 | `device-test-gui-final/screen.ppm.11`、`screen.png`、`xfce-shot.png` |
| LightDM/Xorg 日志 | `device-test-gui-final/{lightdm.log,lightdm-x0.log,Xorg-ldm.log}` |
| host-visible 回归 | `uml-gpu/build/device-test-gui-regression-hostvisible/` |
| GLES 回归 | `uml-gpu/build/device-test-gui-regression-gles/` |
| 测试最终输出 | `uml-gpu/build/device-test-gui-final-run.log` |
