# Android 独立 App 外壳（standalone app）接入报告

> **工作区清理（2027-01-01）：** `build/armbian-guest/` 预注入镜像和旧内核编译
> 目录已删除；App 主机侧仍保留 `build/app-shell` 源码、最终 APK 和
> `rootfs/armbian` 基准。需要预注入镜像时可用 `make-armbian-image.sh` 重新
> 生成；清单见 [workspace-baseline.md](workspace-baseline.md)。

> 日期：2027-01-01（Asia/Shanghai）
> 初始范围：**仅主机侧（online）**（报告完成时未连接 ADB、未访问手机、未安装 APK）；设备重连后的安装/启动验证见第 12 节。
> 目标：采用上游 `abhishek-raj/uml-android` 的 standalone Android app 作为外壳，把本项目的 Linux 7.3.1 UML 内核、host-visible/Venus helper、Armbian XFCE guest 接进去。
>
> **整合更新（2027-01-01，lead）：** 主仓库已提交本报告与
> `config/um-arm64-app-shell.config`；`uml-gpu` 未改。内核 `um-arm64` main 保持
> `be0c251`，`um-arm64-app-shell`（`fa4240d`）保留为待设备验证分支，主仓库
> submodule 指针仍为 `be0c251` / `9a59beb`。App 源与 APK 额外备份在
> `/home/ltg/linuxonandroid-backups/app-shell/`（git bundle + SHA256SUMS）。
> 报告内“未提交/未合并”描述为报告完成时状态。
>
> **设备验证更新（2027-01-01，lead）：** 已在手机上安装并按更新方式覆盖安装
> （保留数据，未重新解压镜像）；Armbian XFCE 在 App 内启动，LightDM/Xorg、触摸
> 输入、GPU helper（Venus/host-visible）和修复后的网络 helper 均正常。发现旧
> 网络阶段 passt 缺 Android netlink 回退，已用 App 的 `build-passt.sh`（NDK r30）
> 重编，并让 stage 默认使用 App-built passt；App 分支提交 `978061b`，最终 APK
> SHA256 `abe6126c...`。详见第 12 节。

## 1. 实际完成阶段

| 阶段 | 状态 | 说明 |
| --- | --- | --- |
| 工具链 | **完成** | 解压 build-tools 36.1 / platform 36.1 到 `build/app-sdk`；NDK r30、JDK 25、`aapt2`/`d8`/`apksigner` 可用；未用 host apt |
| 内核移植 | **完成（主机侧构建）** | 新分支 `um-arm64-app-shell`，提交 `fa4240d7fab0`，已推送 fork；内核 `7.3.1-gfa4240d7fab0`，bionic 产物已生成 |
| helper 整合 | **完成（复用已有产物）** | 未改 `uml-gpu` 源码；App 内 `Gpu.java` 对 Linux guest 打开 `UML_GPU_VENUS`/`UML_GPU_HOST_VISIBLE`，打包 `virgl_render_server` |
| App APK | **完成（静态检查 + 设备安装）** | 本地分支 `um-arm64-app-shell`；初始提交 `49df02e22c39`，passt/stage 修复提交 `978061b`；最终 APK 已安装/覆盖更新并通过 `aapt2`/`apksigner` 检查 |
| Armbian guest | **设备启动验证** | canonical `armbian.ext4.gz` 已在设备上导入 App 私有存储（SHA256 匹配）并完成 setup；`/uml-init`、LightDM 自动登录和输入配置生效；主机侧预注入 ext4 仍保留供检查 |
| 设备验证 | **启动阶段已通过** | 2027-01-01 在设备上完成安装/更新与启动；结果与剩余项见第 12 节 |

## 2. 来源、分支与工作树

| 项目 | 路径 / 值 |
| --- | --- |
| 主仓库 | `/home/ltg/linuxonandroid`，基线 `main` `e3c6639`；本报告成果由 lead 在后续 main 提交中整合 |
| 内核仓库 | `/home/ltg/linuxonandroid/linux-um-arm64` |
| 内核 fork 分支 | `um-arm64-app-shell`，基于 `um-arm64` `be0c25178`，提交 `fa4240d7fab0c9d8a76ff630c6b54ae1ca42c761`，已 `git push fork um-arm64-app-shell` |
| helper 仓库 | `/home/ltg/linuxonandroid/uml-gpu`，`main` `9a59beb`，本轮**未改源码、未建新分支** |
| 上游参考 checkout | `/home/ltg/linuxonandroid/uml-gpu/build/upstream/uml-android`，仍为 `cdcdfc9ecf186b6cae02a4975e429781590bc15d`，工作树干净 |
| App 本地工作树 | `/home/ltg/linuxonandroid/build/app-shell`（主仓库 `build/` 被忽略） |
| App 本地分支/提交 | `um-arm64-app-shell`，`978061b01054696dc5479bd556a7fcab2f0a04e7`（初始整合 `49df02e` + passt/stage 修复；仅本地，未推送、未创建 GitHub 仓库） |
| App 远端 | 克隆自本地参考 checkout，`origin` 是本地路径；**没有**向 App 上游推送 |
| 主仓库整合（lead） | `config/um-arm64-app-shell.config` 与本文档已提交；submodule 指针未变（`be0c251` / `9a59beb`）；App 分支仅本地并已做 bundle 备份 |

上游 App 仓库没有顶层 LICENSE。本轮把 App 当作**本地研究/开发用**外壳，不建议对外分发 APK；详见第 11 节。

## 3. 工具链与构建

- NDK：`/home/ltg/android/ndk/android-ndk-r30`，clang 21.0.0，aarch64 runtime 在 `.../lib/clang/21/lib/linux/aarch64`。
- JDK：OpenJDK 25.0.5.1。
- SDK：从 `/home/ltg/android/sdk-dl/{build-tools-36.1.zip,platform-36.1.zip}` 解压到
  `build/app-sdk/build-tools/36.1`、`build/app-sdk/platforms/android-36.1`，并建 `platforms/android-36 -> android-36.1` 符号链接。
  构建使用 `ANDROID_HOME=/home/ltg/linuxonandroid/build/app-sdk`、`ANDROID_JAR=.../platforms/android-36.1/android.jar`。
- `aapt2`：Android Asset Packaging Tool 2.20-14042983；`d8`：9.0.3-dev；`apksigner` 来自 build-tools 36.1，签名为 **debug keystore**（`CN=Android Debug`），没有 release key 可覆盖。
- App 的 `toolchain.sh` 已改成自动发现 NDK clang runtime；`build-app.sh` 全部改用 `$runtime`，不再写死 clang 18。
- 没有使用 host apt/apt-get。

## 4. 内核移植

### 4.1 实际移植内容

分支 `um-arm64-app-shell` 的提交 `fa4240d7fab0`（`um: add app shared display, input, audio and desktop drivers`）包含：

| 文件 | 内容 |
| --- | --- |
| `arch/um/drivers/uml_display.c` | App 共享显示/输入/音频设备驱动：`uml_display_fd=`、`uml_input_fd=`、`uml_ready_fd=`、`uml_audio_fd=`；`/dev/uml-display`、`/dev/uml-input`、`/dev/uml-audio` |
| `arch/um/drivers/uml_desktop.c` | `uml_desktop[=gpu]`：把共享输入队列暴露为 evdev touchscreen（`UML touchscreen`）；不带 `=gpu` 时还用 DRM monitor 显示共享帧 |
| `arch/um/drivers/uml_sound.c` | ALSA 声卡 `UML`/`Phone`，通过 App 的音频 pipe 播放 |
| `arch/um/drivers/uml_mailbox.h` | App/内核共享的三帧 mailbox 结构和启动参数声明 |
| `arch/um/drivers/Kconfig`、`Makefile` | `UML_DESKTOP_SOUND`（依赖 `SND=y`，选择 `SND_PCM`）；`uml_display.o` 总是编译；`uml_desktop.o` 跟随 `DRM_GEM_SHMEM_HELPER` |
| `arch/um/os-Linux/mem.c` | `UML_RAM_MEMFD=1` 用 `memfd_create`/`ftruncate64` 代替临时文件；增加 `<linux/memfd.h>` 以取 `MFD_CLOEXEC` |

保留的能力：标准 HOST_VISIBLE、VT/UML stdio console 共存（`be0c25178`）、SMP、4 KiB 页、DRM/virtio-gpu、fbdev emulation、host-visible/UML transport。未改 `virtio_uml.c`。

### 4.2 未移植的 Android 专用部分

**没有**移植 App 内核 fork 的 `userfaultfd`、`BPF_JIT`、`ashmem`/memfd-ashmem shim、`uml-cache-fault`、`uml-clock`、`uml-turnstile`/`mutex.turnstile_spin`、`uml-close-range`、`uml-map-limit`、`uml-pac`、`uml-nested` 等 Android guest 补丁，以及 `uml-bpf.py` 生成的 syscall 兼容改动。

后果：本内核构建的 `CONFIG_USERFAULTFD` 为 n；`CONFIG_BPF_JIT` 未启用；Android 12/16 guest 模式**没有内核支持，本轮未验证，按当前内核不应指望可用**。App 里仍保留 Android release 选项，但界面标注为 “needs Android kernel support”；本轮不要求它们工作。Linux guest（Alpine/Armbian）不需要这些。

另：App 的 `Guest.java` 仍会把 `mutex.turnstile_spin=` 放进内核命令行（上游 Android 内核的 CPU 等待选项），本内核没有该参数，会按普通未知参数忽略；App 的 “CPU waiting” 选项在当前内核上不产生效果。`androidboot.*` 等 Android init 参数在 Linux guest 启动时会被清空。

### 4.3 配置与构建

新增 fragment：`config/um-arm64-app-shell.config`（主仓库，已提交）：

```text
CONFIG_INPUT=y
CONFIG_INPUT_EVDEV=y
CONFIG_SOUND=y
CONFIG_SND=y
CONFIG_SND_PCM=y
CONFIG_UML_DESKTOP_SOUND=y
```

注意：在 7.3.1 中 `SND` 是 `SOUND` 之下的 menuconfig，只写 `SND=y` 会被 Kconfig 丢弃；必须同时 `SOUND=y`。第一次构建因此没有生成声卡，第二次加上后成功。

合并顺序：

```text
config/um-arm64-page4k.config
linux-um-arm64/tools/um-arm64/config/smp.config
config/um-arm64-gpu.config
config/um-arm64-gpu-vt.config
config/um-arm64-app-shell.config
```

构建命令：

```sh
cd /home/ltg/linuxonandroid
export NDK=/home/ltg/android/ndk/android-ndk-r30 API=30 \
       O=$PWD/build/um-arm64-bionic-app ART=$PWD/build/app-kernel-artifacts JOBS=8
export EXTRA_CONFIG="$PWD/config/um-arm64-page4k.config \
  $PWD/linux-um-arm64/tools/um-arm64/config/smp.config \
  $PWD/config/um-arm64-gpu.config $PWD/config/um-arm64-gpu-vt.config \
  $PWD/config/um-arm64-app-shell.config"
export KBUILD_BUILD_TIMESTAMP="Thu Jan  1 00:00:00 UTC 1970"
bash linux-um-arm64/tools/um-arm64/harness/build-bionic.sh
```

最终产物（**未覆盖** `build/gpu-artifacts*` 和 `build/gui-artifacts`）：

| 文件 | 大小 | SHA256 |
| --- | ---: | --- |
| `build/app-kernel-artifacts/linux-bionic` | 12,139,840 B | `acf09ec70fbbde572a970e2432c3ac2d04231a03c56ceefd09b75ebdb7e5982e` |
| `build/app-kernel-artifacts/stub_exe_bionic` | 2,000 B | `e0806b97ed8bc9b9021eca327e07a0082d6d99ec1619ccb93a20c9506b2be1fe` |
| `build/um-arm64-bionic-app/.config` | — | `99b798cb35ca562ecc148ceac6a79065dad7601edc2931aae483468aa724aa6b` |

- 版本字符串：`7.3.1-gfa4240d7fab0`（从干净提交构建，无 `-dirty`）。
- 构建日志：`build/app-kernel-artifacts/build-bionic-20270101T103803Z.log`，0 个 `error:`。
- `nm`/字符串检查：`uml_display: shared framebuffer ready`、`UML touchscreen`、`uml-sound`、`uml_desktop`、`uml_ready_fd=`、`uml_audio_fd=` 均在。
- 主机侧构建时未做设备启动；设备启动验证见第 12 节（Xorg/libinput、LightDM、XFCE
  已验证；ALSA 确认内核声卡注册，实际输出未测）。

## 5. helper、Venus 与 5 参数屏幕

### 5.1 helper 来源与复用

未修改 `uml-gpu` 源码。App 打包的是 `uml-gpu/build/gui/artifacts/` 的既有产物（`main` `9a59beb`，已含 venus/host-visible/virtual-screen 三个 patch）：

| 文件 | SHA256 |
| --- | --- |
| `gpu_device` | `b54f60780b96fff3032278558971acae9b4d2d480d0720d2eb69a9b0b93f410f` |
| `libvirglrenderer.so` | `5489b7c2cc12520a17884c3b4f6af7432777e63f6d513438bbc716d1a4e91ad6` |
| `virgl_render_server` | `ef9d8dcd16b4f22706847e454cfc28a7caa69608a2d7cdfbdee0befc699ceb75` |
| `passt`（App 自建；设备验证时重建） | `2dec13a9c4dd01106ce747b22f0c591147aa60af2cda64171eb372b7da83ada1` |

> 设备验证时发现最初打包的网络阶段 passt（`8a80ac14...`）缺 Android netlink
> 回退，导致 App 停止 guest；已用 App 的 `build-passt.sh` 重建，见第 12 节。
> `uml-gpu` helper 的 gpu_device/libvirglrenderer/render server 产物未变化。

App 工作树内：

- `android/gpu_device.c`、`android/virgl.h` 已应用与 `uml-gpu` 相同的三个 patch，内容与 `uml-gpu/build/gui-patch/new/android/` 逐字节一致（`diff -q` 无差异）。
- 主机侧单独用 NDK r30 重新编译了 App 工作树的 `android/gpu_device.c`（含 5 参数 `SCREEN READY` 路径和 Venus/host-visible 代码）：`compile_rc=0`，产物 SHA256 与 staged `gpu_device` 同为 `b54f6078...`，`cmp` 字节相同。
- `build-virgl.sh` 增加了 `-Dvenus=true -Dvulkan-dload=true` 和 `server/virgl_render_server` 目标，并安装 `virgl_render_server`。
- `stage-uml-artifacts.sh` 把内核、stub、helper、virglrenderer、render server、passt 依次放进 App 的 `build/` 目录，并写 `build/virgl/.prebuilt`；`build-app.sh` 检测到该标记时跳过 `build-virgl.sh`，直接使用 staged 产物。本次 APK 构建走的是这条路径。
- 5 参数 `gpu_device LIBRARY SOCKET SCREEN READY` 路径在 helper 中保留；App 仍以 5 参数启动 Linux guest，Android guest 仍以 3 参数启动。
- `virgl_render_server` 在 APK 里命名为 `libvirgl_render_server.so`（这样会被 PackageManager 解压到 `nativeLibraryDir`）；`Gpu.java` 通过 `RENDER_SERVER_EXEC_PATH=<nativeLibraryDir>/libvirgl_render_server.so` 告诉 helper 位置。

### 5.2 App 的 Gpu 改动

`app/src/Gpu.java`：

```java
static Gpu start(Context context, File dir, int... screen) {
    return start(context, dir, false, screen);
}
static Gpu start(Context context, File dir, boolean linux, int... screen) {
    // ...
    if (linux) {
        environment.add("UML_GPU_VENUS=1");
        environment.add("UML_GPU_HOST_VISIBLE=1");
        environment.add("UML_GPU_HOST_VISIBLE_MB=1024");
        environment.add("RENDER_SERVER_EXEC_PATH=" + libs + "/libvirgl_render_server.so");
    }
}
```

- Linux guest（Alpine/Armbian）：`Gpu.start(..., true, frameFd, signal)`，即 5 参数 + Venus + HOST_VISIBLE。
- Android guest：仍 `Gpu.start(..., false)`，3 参数，不设置 Venus/HS。
- 所以原 VirGL 路径的参数保持不变；只是 helper 现在也带 Venus 能力（未设环境变量时仍按默认 VirGL 行为）。

### 5.3 构建脚本兼容性

`build-app.sh` 移除了本地内核不需要的检查：

- `USERFAULTFD`、`BPF_JIT`（Android 16）
- `mutex.turnstile_spin`
- `Checking close_range`

保留/新增：`uml_ready_fd=`、`CONFIG_DRM_VIRTIO_GPU=y`、`uml_audio_fd=`、`uml_desktop`。

`app/gpu.c`（“Check graphics”）原本调用 3 参数 `virgl_start`，与打了 Venus patch 的 `android/virgl.h` 第 4 个 context-fence 回调不符；已改为 `virgl_start(argv[1], 0, on_fence, NULL)`。这是主机侧编译发现的问题，修复后 APK 构建通过。

## 6. App 改动汇总

提交 `49df02e22c39`（初始整合）与 `978061b`（passt/stage 修复；本地分支 `um-arm64-app-shell`）：

| 文件 | 改动 |
| --- | --- |
| `app/src/Image.java` | 新增 `ARMBIAN` release；导入 canonical `armbian.ext4.gz`（校验 SHA256）、解压、调用 setup guest 的 `armbian` overlay；`linux()`/`armbian()` 判定；Armbian reset 删除 root 后需重新导入 |
| `app/setup.c` | 新增 `armbian[]` 表：`/uml-init`、LightDM autologin、Xorg touch 配置；运行 `armbian` 模式时在 rootfs 建 `display-manager.service -> lightdm.service` 符号链接 |
| `app/src/Guest.java` | `armbian` Image 实例；Linux 启动参数；`Gpu` 传 `linux=true`；`init=/uml-init`、`console=tty0`、`uml_desktop[=gpu]`；shutdown 适配 `/dev/ubda` 或 `/dev/root`；安装 APK 功能对 Linux 隐藏 |
| `app/src/Gpu.java` | Linux 的 Venus/HOST_VISIBLE/render server 环境 |
| `app/src/Settings.java` | Armbian 使用独立的 `settings-armbian`，默认内存 1536 MiB，不支持 Android 的 Compatible 图形模式 |
| `app/src/MainActivity.java` | Armbian 导入文字/路径/无下载按钮；默认选择 ArmBian；Android release 标注需 Android 内核支持；Reset/安装按钮适配 Linux |
| `app/AndroidManifest.xml` | 本地版本 `versionCode=24`、`versionName=0.24-linux` |
| `app/gpu.c` | 修复 `virgl_start` 4 参数调用 |
| `android/gpu_device.c`、`android/virgl.h` | 应用 venus/host-visible/virtual-screen 三个 helper patch |
| `build-app.sh`、`build-virgl.sh`、`toolchain.sh` | stage/prebuilt、Venus+render server、NDK runtime 自动探测、新增 Armbian assets |
| `build-passt.sh` | 用 App 的 NDK r30 重建带 Android netlink 回退的 passt（设备验证时修复） |
| `scripts/armbian-guest/` | `uml-init`、`50-uml-app.conf`、`20-uml-touch.conf` |
| `stage-uml-artifacts.sh`、`make-armbian-image.sh` | staging / 预注入镜像工具；passt 修复后 stage 默认使用 App 的 `build/passt/passt` |
| `README-linuxonandroid.md`、`patches/` | 本地说明和 helper patch 副本 |

App 的新默认系统是 **Armbian XFCE**（fresh install 的 `selected` 默认值改为 4）；已有安装若保存过 Android 选择，仍会保留该偏好。Android release 的选项未删除，但当前内核缺 Android 所需特性，不应作为本轮目标。

## 7. Armbian XFCE guest

### 7.1 镜像来源与校验

- canonical：`rootfs/armbian/armbian.ext4`（8,589,934,592 B，SHA256 `4d1d728d3a05968d2a04e0a7a5a82df5f1d365589e12af10abd70bed2014f9fa`）
- 压缩包：`rootfs/armbian/armbian.ext4.gz`（2,153,363,061 B，SHA256 `397c97c58466c5cbce9adc519ff29cd3c645badd855157b9576d04b7978b2a05`）
- 本轮**没有修改**这两个文件；App 导入的是 canonical 压缩包。Armbian rootfs 的 `/etc/fstab` 仍为 `/dev/ubda`，`/um-init` 仍是原 boot gate。

### 7.2 App 导入流程（设备上）

1. 用户把 `armbian.ext4.gz` 放到 App 外部目录：`Android/data/dev.rajab.umlapp/files/armbian.ext4.gz`。
2. `Image.prepareArmbian()` 校验 SHA256（必须等于 `397c97c5...`），在 App 私有目录解压到 `root.img.part`（约 8 GiB，需要约 8 GiB + 压缩包大小的可用空间）。
3. 调用 `Image.setup(part)`：启动现有 `setup.cpio` 短命 guest，参数 `hostfs=share`、`ubd0=part`、`rdinit=/init`、init 参数 `armbian`。
4. `setup.c` 在 `armbian` 模式下：
   - `/host/uml-armbian-init` → `/root/uml-init` (0755)
   - `/host/uml-armbian-lightdm.conf` → `/root/etc/lightdm/lightdm.conf.d/50-uml-app.conf` (0644)
   - `/host/uml-armbian-touch.conf` → `/root/etc/X11/xorg.conf.d/20-uml-touch.conf` (0644)
   - 建 `/root/etc/systemd/system/display-manager.service -> /lib/systemd/system/lightdm.service`
5. rename 到 `root.img`，删除 App 目录里的压缩包缓存（外部文件不删）。

之后启动参数（Linux guest 共同路径）：

```text
mem=<setting>M ncpus=<setting> umid=android
mutex.turnstile_spin=...
hostfs=<app>/files/armbian/share root=/dev/ubda rootfstype=ext4 rw
printk.devkmsg=on ignore_loglevel init=/uml-init
uml_input_fd=... uml_audio_fd=... uml_display_fd=... uml_ready_fd=...
vec0:transport=fd,fd=...,depth=128,gro=0
ubd0=<app>/files/armbian/root.img
uml_desktop[=gpu] console=tty0
[dialect] virtio_uml.device=<gpu.sock>:16
```

- Armbian 使用 **单盘** `ubd0=root.img`，不再创建 `data.img`（Alpine 也如此）。
- Armbian 的 init 是 `/uml-init`（overlay 写入），不是 canonical 的 `/um-init`。
- `uml_desktop=gpu` 时 monitor 由 virtio-gpu 提供；没有 GPU/Graphics Fast 时 `uml_desktop` 自己提供 DRM monitor（共享帧）。
- Armbian 的 `uml-init` 把 `/mnt/uml-display` 挂成 hostfs 的 `share`（`hostfs=` 默认路径），便于交换测试文件；Android guest 的 `uml-display.sh` 也用同一路径。

### 7.3 `/uml-init` 的行为

`scripts/armbian-guest/uml-init`（APK 打包为 `assets/guest/uml-armbian-init`）：

1. 挂 `/proc`、`/sys`、`/dev`（devtmpfs）、`/dev/pts`；建 `/run`、`/tmp`、`/dev/shm`。
2. 输出 `uml-android: persistent /data mounted`，App 的 `Guest.watch()` 据此允许停止时 sync/remount。
3. 输出 `uml-android: step Starting XFCE`。
4. 后台等待 `pgrep -x xfce4-session`，出现后输出 `uml-android: viewer connected`，App 进入 RUNNING；300 s 后仍未出现则输出 `uml-android: failed: XFCE did not start`。
5. 挂 hostfs 到 `/mnt/uml-display`。
6. `exec /lib/systemd/systemd`，由 systemd 启动 LightDM 和 XFCE。

### 7.4 LightDM / Xorg 配置

- `/etc/lightdm/lightdm.conf.d/50-uml-app.conf`：
  `autologin-user=uml`、`autologin-user-timeout=0`、`autologin-session=xfce`、`user-session=xfce`。
- `display-manager.service` 符号链接使 `graphical.target`（默认 target）启动 LightDM。
- `/etc/X11/xorg.conf.d/20-uml-touch.conf`：`MatchProduct "UML touchscreen"`，`Driver "libinput"`，`Option "Tapping" "on"`。
- 输入设备由内核 `uml_desktop` 的 `UML touchscreen` 提供；App 的触摸事件通过共享输入队列 + `uml_input_fd` 到达该驱动。
- 显示由 virtio-gpu（GPU 模式）或 `uml-desktop` DRM（Fast 模式）提供；KMS/modesetting 已在内核中启用。
- 声音：内核 `uml_sound` 提供 ALSA 卡 `Phone`，通过 `uml_audio_fd` pipe 到 App 的 `Sound.java`（AudioTrack）；Armbian 里 PipeWire 存在。
- 网络：App 启动 passt 并传 `vec0`；Armbian 的 Netplan 把全部设备交给 NetworkManager，默认 DHCP。设备上 passt 已收到 DHCP 请求并保持运行；guest 内 IP/DNS 终值未通过 shell 单独确认（第 12 节）。

### 7.5 主机侧预注入镜像（可选）

`make-armbian-image.sh` 复制 canonical ext4 到 `build/armbian-guest/armbian.ext4`，用 `debugfs` 注入同一组 overlay 文件（含 `display-manager.service` 符号链接），供主机检查或后续独立设备测试；**不**修改 canonical，也不作为 App 的直接导入源（App 导入源是 canonical `.gz`，校验 `397c97c5...`）。

最终预注入镜像：

| 文件 | 大小 | SHA256 |
| --- | ---: | --- |
| `build/armbian-guest/armbian.ext4` | 8,589,934,592 B | `b16c4bb8c28c631936e06148a66646e9fbe628549cfa1a60115ec2566094cf88` |

- `debugfs` 验证：`/uml-init` 0755 root:root、`50-uml-app.conf` 0644、`20-uml-touch.conf` 0644、`display-manager.service` 是 symlink；`/uml-init` 里包含 `mount -t hostfs none /mnt/uml-display`。
- `e2fsck -fn` 通过；canonical 镜像 SHA256 仍为 `4d1d728d...`。
- 预注入镜像只做了主机侧文件系统检查，**未启动**。

## 8. APK 与静态检查

| 项 | 值 |
| --- | --- |
| APK | `/home/ltg/linuxonandroid/build/app-shell/build/app/uml-android.apk` |
| 大小 | 15,194,986 B |
| SHA256 | `abe6126c609fa611f490776ee9be8d8011cd030c36c842683bc8fa1fff8c7b85` |
| 包名/版本 | `dev.rajab.umlapp`，`versionCode=24`，`versionName=0.24-linux` |
| min/target SDK | 29 / 36 |
| 签名 | `CN=Android Debug`，证书 SHA256 `99dfe01a9cfc9c3cc431c9ecfeb40cf69ddf8580428c675af9c868f954292eec`；`apksigner verify` 通过（v1=false、v2=false、v3=true） |
| 构建日志 | `build/app-shell/build/update-passt-build.log`（最终重建，`rc=0`；初始日志 `build/app-apk-build.log`） |
| 构建方式 | `stage-uml-artifacts.sh` → `build-app.sh`（跳过 `build-virgl.sh`，使用 staged helper） |

APK 内嵌二进制与 staging 文件逐一比对一致：

```text
lib/arm64-v8a/libvmlinux.so             acf09ec70fbbde572a970e2432c3ac2d04231a03c56ceefd09b75ebdb7e5982e
lib/arm64-v8a/libuml-gpu-device.so      b54f60780b96fff3032278558971acae9b4d2d480d0720d2eb69a9b0b93f410f
lib/arm64-v8a/libvirglrenderer.so       5489b7c2cc12520a17884c3b4f6af7432777e63f6d513438bbc716d1a4e91ad6
lib/arm64-v8a/libvirgl_render_server.so  ef9d8dcd16b4f22706847e454cfc28a7caa69608a2d7cdfbdee0befc699ceb75
lib/arm64-v8a/libpasst.so               2dec13a9c4dd01106ce747b22f0c591147aa60af2cda64171eb372b7da83ada1
```

APK `assets/` 中确认包含：

- `guest/uml-armbian-init`、`guest/uml-armbian-lightdm.conf`、`guest/uml-armbian-touch.conf`
- `guest/uml-alpine.sh`、`guest/uml-init`、`guest/version`（内容 `bc0f2b69488619fd`）
- `setup.cpio`（`strings` 可见 `armbian` overlay）
- `licenses/`：COPYING-linux、GPL-2.0、Linux-syscall-note、COPYING-virglrenderer、COPYING-libepoxy、GPL-2.0-or-later、BSD-3-Clause 等

检查命令：`aapt2 dump badging`、`unzip -l`、`unzip -p ... | sha256sum`、`apksigner verify --verbose --print-certs`。设备安装/更新与运行见第 12 节。

## 9. 已知风险 / 未完成项

1. **设备验证状态**：启动阶段已验证（安装/更新、setup overlay、Armbian 导入、内核启动、LightDM/Xorg/XFCE、触摸输入、GPU helper、网络 helper；见第 12 节）。仍需验证：停止流程与只读 remount、音频输出、停止/重启循环、长期负载，以及 App 内 `glxinfo`/`vulkaninfo`/Xorg 日志取证（App 不转发键盘）。
2. **Android guest 未支持**：本内核没有 `USERFAULTFD`、`BPF_JIT`、ashmem 等 Android 专用补丁。App 保留 Android 选项仅为了不破坏上游 UI/代码路径；当前不应使用。图标/文字已标注 “needs Android kernel support”。
3. **App 许可不明确**：见第 11 节，暂不对外分发。
4. **setup overlay 已在设备上运行**：host 侧用 `debugfs` 验证过文件；设备上 App 导入后生成了 8 GiB `root.img`，`/uml-init`、LightDM 自动登录和 `display-manager.service` 生效（`viewer connected`、`RUNNING`）。
5. **Xorg 输入**：设备上触摸已能操作 Applications 菜单、Terminal 和 Thunar；`UML touchscreen` 已注册（boot.log）。libinput 精确枚举日志未单独取证；`MatchProduct` 配置仍在。
6. **LightDM 自动登录**：已在设备上验证 LightDM 自动登录并启动 XFCE（boot.log 中 LightDM started、`viewer connected`；UmlGuest `RUNNING`）。
7. **声音**：ALSA 卡 `Phone` 已在设备内核中注册；实际音频输出（PipeWire → App AudioTrack）尚未单独验证。
8. **网络**：最初网络阶段的旧 passt 缺 Android netlink 回退，首次启动时 App 因 helper 退出而停止 guest；改用 App 自建 passt 后 helper 保持运行并收到 DHCP 请求（第 12 节）。guest 内 IP/DNS/ping 终值未通过 shell 单独确认。
9. **render server 的 Android 执行约束**：已在设备上验证 `libvirgl_render_server.so` 从 `nativeLibraryDir` 启动并存活（gpu.log `SLAVE_REQ_CHANNEL_READY=1`）；未再走 Fast 回退。
10. **App 内部分日志**：APK 未设置 `debuggable`，`run-as` 不可用；设备检查需要 root（本机设备为 rooted/KernelSU）或只依赖 `logcat`/UI。
11. **`uml-init` 的 300 s 失败标记**：本次设备启动约 7 秒到达 `viewer connected`；仍保留 300 s 兜底，启动过慢时可能误判。
12. **主机预注入镜像与 App 导入源不同**：App 的 SHA256 校验针对 canonical `.gz`（`397c97c5...`）；预注入 ext4 的 SHA 会因 debugfs 写入时间等原因变化，不能直接当 App 导入源。
13. **构建可重复性**：内核使用固定 `KBUILD_BUILD_TIMESTAMP`，但项目此前已记录内核二进制不保证字节级可重现；APK 构建也依赖工具链版本和 debug keystore。
14. **App 分支留存**：App 分支只存在本地（无远端，未推送），当前提交 `978061b`，已备份为 `/home/ltg/linuxonandroid-backups/app-shell/uml-android-app-shell-978061b.bundle`（APK 同步更新）；如要长期保存需要用户提供私有远端。app-shell 内核分支 `fa4240d` 已推 fork，设备启动已验证，待完整回归后再决定是否并入 `um-arm64` main。

## 10. 设备重连后的 ADB 测试 runbook

> 本节只是 runbook，**初始报告时没有执行**；2027-01-01 设备重连后已执行安装、导入和启动等部分，结果见第 12 节。执行前确认已重新连接设备并为测试机；所有命令会改动设备数据。

### 10.1 前置

- 设备：ARM64、Android 10+、4 KiB 页，已解锁/rooted（KernelSU 或等价），ADB 已授权。
- 主机：已构建 APK；设备 `/data` 至少约 10 GiB 空闲（8 GiB 解压 + 2.1 GiB 压缩包 + 运行余量）。
- 现有 `dev.rajab.umlapp` 若已安装（上游 release 签名）**不能**直接覆盖 debug 签名 APK；需要先备份/卸载。卸载会删除 App 私有目录中的 guest。确认后再做。

```sh
cd /home/ltg/linuxonandroid
APK=build/app-shell/build/app/uml-android.apk
IMG=rootfs/armbian/armbian.ext4.gz
adb devices
adb shell getprop ro.product.cpu.abi
adb shell 'df -h /data'
```

### 10.2 安装 APK

```sh
# 若签名冲突：先备份，再卸载旧包（会删 guest 数据）。
# adb uninstall dev.rajab.umlapp
adb install -r -d "$APK"
adb shell dumpsys package dev.rajab.umlapp | grep -E 'versionName|versionCode|signatures'
```

安装后首次启动一次 App（Android 13+ 会请求通知权限，需允许）：
```sh
adb shell am start -n dev.rajab.umlapp/.MainActivity
```

### 10.3 放入 Armbian 压缩包

```sh
adb shell mkdir -p /sdcard/Android/data/dev.rajab.umlapp/files
adb push "$IMG" /sdcard/Android/data/dev.rajab.umlapp/files/armbian.ext4.gz
adb shell ls -l /sdcard/Android/data/dev.rajab.umlapp/files/armbian.ext4.gz
adb shell sha256sum /sdcard/Android/data/dev.rajab.umlapp/files/armbian.ext4.gz
# 期望 397c97c58466c5cbce9adc519ff29cd3c645badd855157b9576d04b7978b2a05
```

### 10.4 导入并启动

在 App 界面：

1. `System: Armbian XFCE`（fresh install 默认已选中；若之前保存的是 Android，请在 System 里切换）。
2. `Set up Armbian XFCE` → 确认 `Import`。
3. 观察状态：解压 → `setup.cpio` 短命 guest → rename → 启动。首次启动等待 LightDM/Xorg/XFCE。
4. 出现 `Armbian XFCE is running` 后点 `Open Armbian XFCE screen`。

同时抓日志：

```sh
adb logcat -c
adb logcat -s UmlGuest:V
# 期望：
#   Armbian XFCE: using <n> MB and <n> cores, graphics GPU/Fast
#   UmlGuest: RUNNING
# GPU helper 退出则 UmlGuest: GPU helper exited with status ...
```

App 不是 debuggable；若设备已 root，可直接看私有日志（路径可能因 Android 版本略异）：

```sh
adb shell su -c 'ls -l /data/data/dev.rajab.umlapp/files/armbian/'
adb shell su -c 'tail -n 150 /data/data/dev.rajab.umlapp/files/armbian/boot.log'
adb shell su -c 'cat /data/data/dev.rajab.umlapp/files/armbian/gpu.log'
adb shell su -c 'cat /data/data/dev.rajab.umlapp/files/armbian/network.log'
adb shell su -c 'ps -A | grep -E "libvmlinux|libuml-gpu|libvirgl_render_server"'
```

GPU helper 成功标志（`gpu.log`）：`GPU ready`、`Venus enabled, render server .../libvirgl_render_server.so`、`Host-visible region enabled, size ...`。boot.log 中应出现 `uml-display: shared framebuffer ready`、`uml-desktop`，以及内核的 `virtio_gpu`/`drm` 行。

### 10.5 guest 内检查（XFCE 终端或 hostfs）

可在 `/mnt/uml-display`（hostfs 的 `.../files/armbian/share`）交换脚本/日志。先做基本项：

```sh
uname -a                      # 期望 7.3.1-gfa4240d7fab0
cat /proc/cmdline             # init=/uml-init、uml_desktop=gpu 或 uml_desktop、console=tty0
systemctl is-active lightdm
pgrep -a Xorg
pgrep -a xfce4-session
xrandr                        # 期望 Virtual-1 480x800，或 uml-desktop
ls -l /dev/dri /dev/fb0
cat /proc/asound/cards        # 期望 Phone
aplay -l
cat /proc/bus/input/devices | grep -A6 'UML touchscreen'
grep -iE 'UML touchscreen|libinput' /var/log/Xorg.0.log
dmesg | grep -E 'virtio_gpu|features:|scanouts|fb0|uml-display|uml-desktop'
glxinfo -B                     # 期望 virgl (Adreno ...)，GPU 模式
vulkaninfo --summary           # 期望 Virtio-GPU Venus (Adreno ...)，host-visible
xfce4-screenshooter -f -s /mnt/uml-display/guest.png   # 回传截图
```

显示/输入/音频验证：

- **显示**：主机 `adb exec-out screencap -p > host.png`，与客体的 XFCE 画面比对；确认 480×800、面板/图标可见。
- **输入**：在 App 屏幕点击/拖动 XFCE 菜单、窗口和终端；App 底部 Home/Back 会向 guest 发送 `KEY_LEFTMETA`/`KEY_BACK`。重点看 `UML touchscreen` 是否有坐标映射、是否出现点击落点偏移。
- **音频**：`speaker-test -t sine -f 440 -c 2 -l 1`（或 `aplay` 一个 wav）观察手机是否出声；`wpctl status`/`pactl list sinks` 看 PipeWire。
- **GPU**：`glxinfo -B`、`vulkaninfo --summary`；`gpu.log` 同时确认 helper 与 render server；`dmesg` 期望 `+virgl +edid +resource_blob +host_visible`、`number of scanouts: 1`。
- **网络**（可选）：`ip -4 addr show`、`ping -c 2 1.1.1.1`、`resolvectl`/`cat /etc/resolv.conf`。

### 10.6 停止、目录与清理

```sh
# App 界面 Stop；或前台服务（注意 Android 版本对 startForegroundService 的限制）：
# adb shell am start-foreground-service -n dev.rajab.umlapp/.GuestService -a stop
adb shell su -c 'ps -A | grep -E "libvmlinux|libuml-gpu|libvirgl_render_server"'  # 期望无残留
adb shell su -c 'tail -n 50 /data/data/dev.rajab.umlapp/files/armbian/boot.log'
```

期望 App 的停止路径：`mconsole sysrq s` → `sysrq u` → 等 `/proc/1/mounts` 里 root 变 ro（`/dev/ubda` 或 `/dev/root`）→ `mconsole halt`。若没有等到 ro，App 会报 “data could not be saved cleanly”；此时不要直接重复强制杀进程，先查 boot.log 和 `mount` 输出。

Reset/Remove 只动 App 私有目录 `.../files/armbian`；不会碰 `rootfs/armbian/armbian.ext4` 或 `/sdcard` 上的 canonical 压缩包。

### 10.7 回退路径

| 症状 | 回退/排查 |
| --- | --- |
| GPU helper 退出/App 报 GPU 失败 | App `Graphics` 改 `Fast`（无 GPU，`uml_desktop` 自己出 DRM monitor），重启；检查 `gpu.log` 是否 `render server` exec/SELinux 失败 |
| XFCE 未启动，300 s 后失败 | 查 `boot.log`、`/var/log/Xorg.0.log`、`systemctl status lightdm`。必要时先切到 Alpine 模式确认 UML 外壳/输入/显示链路；再回 Armbian |
| 导入失败 | 核对外部文件路径、SHA256、`df -h /data`；对照 `boot.log` 中 setup guest 的 `setup:` 行；确认没有被 Android scoped storage 拦截（`adb shell ls`） |
| 安装失败（签名冲突） | 备份 guest 后 `adb uninstall dev.rajab.umlapp`，再 `adb install`；卸载会丢 App 私有数据 |
| App 被系统杀/启动慢 | 看 `logcat` 是否有 `lowmemorykiller`/进程限制；确认 App 的前台服务和 WakeLock；必要时减少内存设置 |
| Android guest 模式 | 本轮内核不支持，改选 ArmBian/Alpine；不要用 Android 模式排查本轮问题 |

### 10.8 SELinux / untrusted_app 注意

- App 运行在 `untrusted_app` 域，不要求 root；它执行 `nativeLibraryDir` 里的 `libvmlinux.so`、`libuml-gpu-device.so`、`libvirglrenderer.so`、`libvirgl_render_server.so`、`libpasst.so`（都是 `lib*.so` 形式，manifest `extractNativeLibs=true` 保证被解压）。设备上这些进程均已启动；SELinux 只有预期的 netlink 拒绝（passt 已回退继续），render server 未见执行阻断（第 12 节）。
- App 的外部文件目录使用 scoped storage；`adb push` 到 `Android/data/dev.rajab.umlapp/files/` 在测试机上应可用。
- 私有目录日志需要 root（`su`）或只依赖 `logcat`；APK 未设为 debuggable，`run-as` 不可用。
- 不需要为 App 授予 root；root 仅用于测试取证。若 `adb shell` 没有 `su`，改用 App UI + `logcat`，或临时在开发机签名带 `debuggable` 的测试包（不在本轮范围）。
- 停止路径依赖 `sysrq`；内核为 App 构建，guest 具有 root，App 所在 App 进程不会获得额外 Android 权限。

## 11. App 许可风险（单独列出）

- 上游 `abhishek-raj/uml-android` **没有顶层 LICENSE**。README 只说明 kernel/stub（GPL-2.0-only + Linux syscall exception）、Haven patches（GPL-2.0）以及 passt（GPL-2.0-or-later）的许可，**没有给出 App Java/C 代码本身的再分发许可**。
- 本轮对 App 代码做了修改并打包了 APK。APK 内含 kernel（GPL-2.0-only + syscall exception）、virglrenderer（MIT）、libepoxy（MIT）、passt（GPL-2.0-or-later / BSD-3-Clause）以及 App/helper 代码及许可文本。App/helper 的许可状态未澄清。
- **结论**：当前 App 工作树、APK 和预注入镜像只用于本地开发/测试，**不对外发布 APK、不推送 App 分支、不创建公开仓库**。若后续要公开分发，需要先向 App 上游确认 App Java/C 的许可证，或把 App 外壳替换为许可清晰的实现；同时保留并随附现有 GPL/MIT/BSD 许可文本和对应源码。
- 内核改动应继续以 GPL-2.0-only（+ Linux syscall exception）提供；helper 的新增 patch 在 `uml-gpu/patches/README.md` 中注明为 MIT，但 base helper 文件仍延续上游 App 的许可不确定性。

## 12. 设备验证记录（2027-01-01）

> 设备：Android 17 / `byron` / SM8850，KernelSU root；ADB serial `595c95a1`；`/data` 约 241 GiB 可用。
> 结论：**安装、导入、启动与桌面验证通过**；停止/只读 remount、音频和长期负载仍待测。
> 验证结束时 guest 仍在运行（未执行停止流程）。

### 12.1 安装与导入

- 初始 APK（`ebe49158...`）安装成功；设备上原本没有 `dev.rajab.umlapp`，无签名冲突；授予 `POST_NOTIFICATIONS`。
- 将 canonical `armbian.ext4.gz`（2,153,363,061 B，SHA256 `397c97c5...`）推到 `/sdcard/Android/data/dev.rajab.umlapp/files/armbian.ext4.gz`，设备侧 SHA256 一致。
- App 内 `Set up Armbian XFCE → Import`：校验、解压 100%，成功生成 8.0 GiB `/data/data/dev.rajab.umlapp/files/armbian/root.img`、`setup.cpio`、`version`（`bc0f2b69488619fd`）。

### 12.2 首次启动失败与 passt 修复

- 首次 Start 时内核和 GPU helper 已启动，但 App 立即 `STOPPING`；`network.log` 为 `Failed to get netlink socket`，`UmlGuest` 报 `Network helper exited with status 1`。原因是 `stage-uml-artifacts.sh` 使用了网络阶段的旧 `passt`（`8a80ac14...`，缺 Android `untrusted_app` 的 netlink 回退），而 App 的 `build-passt.sh` 对应补丁已能在 netlink 被拒绝时继续。
- 修复：用 NDK r30 执行 App 的 `build-passt.sh`，得到新 passt SHA256 `2dec13a9...`；`stage-uml-artifacts.sh` 改为默认使用 App 的 `build/passt/passt`；重新 stage 并打包 APK。App 提交 `978061b`。
- 新 APK：15,194,986 B，SHA256 `abe6126c...`，同一 debug 证书；`adb install -r` 覆盖更新成功（versionCode 24 / `0.24-linux`），`root.img`、外部镜像和 App 数据全部保留，**没有重新解压镜像**。

### 12.3 启动与运行证据

- `UmlGuest`：`using 1536 MB and 4 cores, graphics GPU` → `persistent /data mounted` → `Starting XFCE` → `RUNNING`（约 8 秒）。
- `boot.log`：`UML touchscreen`、`ALSA device list: #0: The phone's sound, through the UML app`、`Started lightdm.service`、`viewer connected`；`grep -c 'failed:' = 0`。
- `gpu.log`：`Venus enabled, render server .../libvirgl_render_server.so`、`Host-visible region enabled, size 1073741824`、`GPU ready`、`SLAVE_REQ_CHANNEL_READY=1`。
- `network.log`：`netlink unavailable, continuing without interface discovery`、`PASST_RAW_L2 set...`、`DHCP: request ...`；`libpasst.so` 进程持续存活。
- Android 进程：`libpasst.so`、`libuml-gpu-device.so`、`libvirgl_render_server.so`、`libvmlinux.so` 均在运行。
- 画面/输入：手机端 `ScreenActivity` 显示 480×800 guest 画面；截图可见 Armbian XFCE 面板（Applications、时间、`UML desktop user`）。触摸点击打开 Applications 菜单、Terminal Emulator、File Manager/Thunar，并在 Thunar 中导航到 `/`。由此确认触摸输入链路可用。
- 未完成：App 不转发键盘，rootfs 也没有 on-screen keyboard，所以没有在 guest 内执行 `glxinfo`/`vulkaninfo`/`aplay`，也没有独立读取 guest 的 Xorg log；Xorg glamor 的 GPU 证据此前由 `--gui` 阶段在相同 helper/内核路径上验证（[gui-display-bringup.md](gui-display-bringup.md)），本轮 App 内只确认 helper/渲染进程、内核 DRM 与桌面画面。停止/只读 remount、音频输出、停止/重启循环、长期负载未测。

### 12.4 留存文件

- 主机日志/截图：`uml-gpu/build/app-shell-device/`（`boot-running.log`、`gpu-running.log`、`network-running.log`、`host-screen-1.png`、`host-screen-menu2.png`、`host-screen-terminal.png`、`logcat-retry.txt`）。
- App 源码：`build/app-shell`，分支 `um-arm64-app-shell`，提交 `978061b`；备份 `/home/ltg/linuxonandroid-backups/app-shell/`（bundle + APK + SHA256SUMS）。
- 最终 APK：`build/app-shell/build/app/uml-android.apk`，SHA256 `abe6126c...`。

### 12.5 后续：AHB 显示路径验证（2027-01-01）

- 在 App 外壳基础上新增 opt-in AHB 显示路径（`debug.uml.ahb=1`）：helper 导入
  App 的 AHardwareBuffer 并用 `VIRGL_CCMD_BLIT` 把 scanout GPU 拷贝进去，App
  用 EGL 呈现；失败自动回退原 memfd 路径。
- 真机结果：`gpu.log` 出现 `AHB_READY=1`、`AHB_BLIT shown=4 fmt=1`，App 日志
  `presentAhb first frame ok`；AHB 截图与旧 memfd 截图的 guest 区域逐像素一致。
- 第一次黑屏原因是 `eglCreateImageKHR` 使用了当前 context 而非
  `EGL_NO_CONTEXT`（`EGL_BAD_CONTEXT 0x3006`）。
- 新 APK：`build/app-shell/build/app/uml-android.apk`，SHA256
  `5d2430c318bcd892448ac8bf718272b6785af26258336e07e40dddcd2fe00b38`；
  App 本地提交 `84b9d7f`。完整记录见 [ahb-display-path.md](ahb-display-path.md)。
