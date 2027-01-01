# GPU/显示内核配置（um-arm64-bionic-gpu）

> **工作区清理（2027-01-01）：** 旧 `build/gpu-artifacts`、
> `build/gpu-artifacts-hostvisible`、`build/gui-artifacts-repro` 和旧 O= 目录
> 已删除；保留 `build/gpu-artifacts-vtoff`、`build/gui-artifacts`、
> `build/app-kernel-artifacts`、当前两个 O= 树
> （`um-arm64-bionic-gui`、`um-arm64-bionic-app`）与工具链。清单见
> [workspace-baseline.md](workspace-baseline.md)。

> **后续更新（2027-01-01）：** GUI 阶段已解决 VT 与 UML stdio console 冲突
> （`um-arm64` `be0c251`：VT 启用时 UML console 使用动态 major 0 / `umltty`，VT 保留
> tty major 4）。GUI/VT=y 内核产物为 `build/gui-artifacts/linux-bionic`
> （SHA256 `3fed5c11...`），LightDM/Xorg/XFCE 已验证；VT=n 基线保持不变。详见
> [gui-display-bringup.md](gui-display-bringup.md)。以下其余内容保留早期阶段记录。

## 当前版本选择（2027-01-01，方案 A）

lead 决策采用方案 A：先做 VT=n 的 GPU 内核作为 headless 开发基线；VT=y 已在后续
GUI 阶段解决 console 冲突并用于 Xorg/LightDM/XFCE。

| 版本 | 合并的 fragment | 产物 | fd:1 console | 当前定位 |
| --- | --- | --- | --- | --- |
| **VT=n（当前基线）** | `config/um-arm64-gpu.config` | `build/gpu-artifacts-vtoff/linux-bionic` | 正常：UML stdio console 注册成功，`tty0` + `mc-1` | headless GPU/DRM/FB/dma-buf 开发基线 |
| **VT=y（GUI）** | 追加 `config/um-arm64-gpu-vt.config` | `build/gui-artifacts/linux-bionic` | 正常：`tty0` + `umltty0..15` | GUI/LightDM/XFCE 内核；旧 `build/gpu-artifacts/linux-bionic`（`fc5f7439...`）保留为历史参考 |
| **App-shell（设备启动已验证）** | 再追加 `config/um-arm64-app-shell.config` | `build/app-kernel-artifacts/linux-bionic` | 正常：`tty0` + `umltty0..15` | App 外壳（共享屏幕/输入/音频）内核；分支 `um-arm64-app-shell` 尚未并入 main |

- VT=n 当前基线保留：`DRM`、`DRM_VIRTIO_GPU`、`DRM_VIRTIO_GPU_KMS`、`FB`、
  `UDMABUF`、`DMABUF_HEAPS`、`DMABUF_HEAPS_SYSTEM`、`VIRTIO_UML`、
  `UML_DMA_EMULATION`、`UML_IOMEM_EMULATION`、`SMP`、4 KiB page、`STATIC_LINK`、
  `UML_NET_VECTOR`。
- VT=y 的 console 冲突已由 `be0c251` 解决：`CONFIG_VT` 启用时 `stdio_console.c` 把
  UML stdio console 改为动态主设备号 0 / `umltty0..15`，VT 保留 tty major 4 和
  `/dev/tty0..63`；fd:1 console 与 `/dev/tty0` 可同时使用。VT=n 路径保持原样。
- GUI 显示已使用 VT=y GUI 内核 + helper 虚拟屏幕验证：KMS/EDID、`/dev/fb0`、
  LightDM 自动登录 Xorg modesetting + XFCE；VT=n 仍作为 headless 基线。
  详见 [gui-display-bringup.md](gui-display-bringup.md)。
- 约束：VT=n 基线产物与旧 VT=y 参考产物未覆盖；canonical rootfs 未修改；boot/设备
  测试只写 `/data/local/tmp`；未使用 host apt。GUI 阶段新增内核 commit `be0c251`
  与 helper `9a59beb`，见 [gui-display-bringup.md](gui-display-bringup.md)。

## 配置 fragment

### 基础 GPU（VT=n，当前默认）

基础文件 `config/um-arm64-gpu.config`（由原合并 fragment 拆分而来；SHA256
`4d6cc838a28f2ce63f615fe6077396cbff2286e1a5775c3257c77ee77b406077`）。
构建时与现有片段叠加，顺序为：

1. `config/um-arm64-page4k.config`
2. `linux-um-arm64/tools/um-arm64/config/smp.config`
3. `config/um-arm64-gpu.config`

片段内容：

- virtio：`VIRTIO_MENU`、`VIRTIO_UML`、`VIRTIO`
- DMA/I/O 内存模拟：`UML_DMA_EMULATION`、`UML_IOMEM_EMULATION`
- DRM/GPU：`DRM`、`DRM_VIRTIO_GPU`、`DRM_VIRTIO_GPU_KMS`
- fbdev：`FB`、`FB_CORE`、`FB_DEVICE`、`DRM_FBDEV_EMULATION`
- dma-buf：`UDMABUF`、`DMABUF_HEAPS`、`DMABUF_HEAPS_SYSTEM`

基线构建时按下列方式合并：

```sh
EXTRA_CONFIG="config/um-arm64-page4k.config \
  linux-um-arm64/tools/um-arm64/config/smp.config \
  config/um-arm64-gpu.config"
```

VT 故意不在基础 fragment 中启用。`MEMFD_CREATE` 由 fs 代码选中（不依赖
`EXPERT`），因此 `UDMABUF` 仍为 y；`FRAMEBUFFER_CONSOLE` 仍因
`depends on FB_CORE && !UML` 无法启用；`UML_PCI_OVER_VIRTIO` 和 `VIRTIO_INPUT`
未启用。

### 可选 VT=y（后续 GUI）

新文件 `config/um-arm64-gpu-vt.config`（SHA256
`9c344f62b37ee3e360368305d074c89115d9b26004c59e4c9a7d293aa6b74f0e`）。
必须在基础 fragment 之后合并：

```sh
EXTRA_CONFIG="config/um-arm64-page4k.config \
  linux-um-arm64/tools/um-arm64/config/smp.config \
  config/um-arm64-gpu.config \
  config/um-arm64-gpu-vt.config"
```

它设置 `CONFIG_EXPERT=y`、`CONFIG_VT=y`、`# CONFIG_VT_CONSOLE is not set`。
GUI 阶段已在 `be0c251` 修复 VT 与 UML stdio console 冲突（VT 启用时 UML console
使用动态 major 0/`umltty`），VT=y 现在用于独立 GUI 内核；VT=n 仍是 headless
基线，构建 headless 内核时不要叠加 VT fragment。

### App-shell 内核（待设备验证）

文件 `config/um-arm64-app-shell.config`，在 GUI/VT=y fragment 之后合并：

```sh
EXTRA_CONFIG="config/um-arm64-page4k.config \
  linux-um-arm64/tools/um-arm64/config/smp.config \
  config/um-arm64-gpu.config \
  config/um-arm64-gpu-vt.config \
  config/um-arm64-app-shell.config"
```

内容：`CONFIG_INPUT=y`、`CONFIG_INPUT_EVDEV=y`、`CONFIG_SOUND=y`、`CONFIG_SND=y`、
`CONFIG_SND_PCM=y`、`CONFIG_UML_DESKTOP_SOUND=y`。在 7.3.1 中必须同时设置
`SOUND=y`，否则 `SND` 会被 Kconfig 丢弃。

- 内核分支：`um-arm64-app-shell`，commit `fa4240d7fab0`（基于 `be0c251`），已推送
  fork；**尚未并入 `um-arm64` main**。设备上已通过 App 启动 Armbian XFCE；待停止/
  只读 remount、音频和完整回归后再决定是否并入 main。
- 产物：`build/app-kernel-artifacts/linux-bionic`（SHA256 `acf09ec7...`），
  `stub_exe_bionic` `e0806b97...`，内核版本 `7.3.1-gfa4240d7fab0`。
- 保留 HOST_VISIBLE、VT/console 共存、SMP、4 KiB 页、DRM/virtio-gpu；未移植
  Android guest 专用的 userfaultfd/BPF_JIT/ashmem 等补丁。
- 构建与用法见 [android-shell-integration.md](android-shell-integration.md)。

### 拆分与等价性

- 保留的 VT=y 参考产物 `build/gpu-artifacts/linux-bionic` 是拆分前用合并后的
  `config/um-arm64-gpu.config`（当时含 `EXPERT`+`VT`；旧 SHA256
  `1a55c4f52b82dfb7a200d5fe5e518055113cc4e00c8ec50b5edee4a4d5211b44`）构建的。
- 拆分后验证：基础 fragment + 可选 VT fragment 重新配置，得到的 `.config`
  与保留的 VT=y `.config` 逐符号比较完全一致（0 处差异）。保留的 VT=y `.config`
  SHA256 为 `f9745768af8dd71736e68344521ecc9ed7488719a0dd8fa08b67f9c917b8067e`。
- 拆分没有改变 VT=n 基线的关键配置值；只移除 `EXPERT`/`VT` 及其派生选项。

## 构建命令

### 当前基线（VT=n）

```sh
cd /home/ltg/linuxonandroid
export NDK=/home/ltg/android/ndk/android-ndk-r30
export API=30
export O=/home/ltg/linuxonandroid/build/um-arm64-bionic-gpu-vtoff
export ART=/home/ltg/linuxonandroid/build/gpu-artifacts-vtoff
export JOBS=3
export EXTRA_CONFIG="/home/ltg/linuxonandroid/config/um-arm64-page4k.config \
  /home/ltg/linuxonandroid/linux-um-arm64/tools/um-arm64/config/smp.config \
  /home/ltg/linuxonandroid/config/um-arm64-gpu.config"
export KBUILD_BUILD_TIMESTAMP="Thu Jan  1 00:00:00 UTC 1970"
bash linux-um-arm64/tools/um-arm64/harness/build-bionic.sh
```

- 输出目录 O：`build/um-arm64-bionic-gpu-vtoff`
- 产物目录 ART：`build/gpu-artifacts-vtoff`
- `JOBS=3`
- 内核源码 HEAD：`a047b53f9200`，内核版本字符串：`7.3.1-ga047b53f9200`
- 构建日志：`build/gpu-artifacts-vtoff/build-bionic-20270101T075519Z.log`
- 构建结果：exit 0，日志 0 个 `error:`。

### VT=y 参考版本（已保留，本次未重建）

保留产物是 `build/gpu-artifacts/linux-bionic`，本次独立构建没有覆盖它。
历史构建命令（拆分前；**不要用现有 ART 重跑，否则会覆盖参考产物**）：

```sh
export O=/home/ltg/linuxonandroid/build/um-arm64-bionic-gpu
export ART=/home/ltg/linuxonandroid/build/gpu-artifacts
export JOBS=3
export EXTRA_CONFIG="config/um-arm64-page4k.config \
  linux-um-arm64/tools/um-arm64/config/smp.config \
  config/um-arm64-gpu.config"   # 当时该文件含 EXPERT + VT + VT_CONSOLE off
```

其构建日志为 `build/gpu-artifacts/build-bionic-20270101T071703Z.log`。
如将来需要重建 VT=y：使用新的独立 O/ART，并在 `EXTRA_CONFIG` 末尾追加
`config/um-arm64-gpu-vt.config`；不要覆盖本参考产物。

## 关键 .config

### VT=n 基线

取自 `build/um-arm64-bionic-gpu-vtoff/.config`（SHA256
`9cb456d017cb2f96583b5d2b692d52ade59665b896f8abdd8133dcce7df74368`）。

| 符号 | 值 | 说明 |
| --- | --- | --- |
| `VIRTIO_MENU` | `y` | virtio 菜单 |
| `VIRTIO_UML` | `y` | UML vhost-user virtio 传输 |
| `VIRTIO` | `y` | 由 `VIRTIO_UML`/`DRM_VIRTIO_GPU` 选中 |
| `UML_DMA_EMULATION` | `y` | 提供 `HAS_DMA` |
| `UML_IOMEM_EMULATION` | `y` | 提供 `HAS_IOMEM`/MMIO 访问器 |
| `HAS_DMA` | `y` | DRM 依赖 |
| `HAS_IOMEM` | `y` | DRM/HDMI/I2C 等依赖 |
| `DRM` | `y` | DRM 核心 |
| `DRM_VIRTIO_GPU` | `y` | virtio-gpu 驱动 |
| `DRM_VIRTIO_GPU_KMS` | `y` | KMS/modesetting |
| `DRM_CLIENT_SELECTION` | `y` | 由 `DRM_VIRTIO_GPU` 选中 |
| `DRM_KMS_HELPER` | `y` | 由 `DRM_VIRTIO_GPU` 选中 |
| `DRM_GEM_SHMEM_HELPER` | `y` | 由 `DRM_VIRTIO_GPU` 选中 |
| `VIRTIO_DMA_SHARED_BUFFER` | `y` | 由 `DRM_VIRTIO_GPU` 选中 |
| `DRM_FBDEV_EMULATION` | `y` | DRM-backed `/dev/fb0`；不依赖 fbcon |
| `FB` | `y` | fbdev 框架 |
| `FB_CORE` | `y` | fbdev core |
| `FB_DEVICE` | `y` | legacy `/dev/fb*` 设备接口 |
| `FRAMEBUFFER_CONSOLE` | 不可用 | Kconfig 依赖 `FB_CORE && !UML` |
| `UDMABUF` | `y` | 用户态 memfd→dma-buf |
| `DMABUF_HEAPS` | `y` | dma-buf heaps 菜单 |
| `DMABUF_HEAPS_SYSTEM` | `y` | system heap |
| `MEMFD_CREATE` | `y` | 由 fs 选中；UDMABUF 依赖 |
| `VT` | 未设置 | 当前基线不启用 VT |
| `VT_CONSOLE` | 未设置 | 当前基线不启用 VT |
| `EXPERT` | `# CONFIG_EXPERT is not set` | 不启用 EXPERT；只有可选 VT fragment 需要 |
| `SMP` | `y` | 保留 |
| `NR_CPUS` | `16` | 保留 |
| `PAGE_SIZE_4KB` | `y` | 保留 |
| `STATIC_LINK` | `y` | 保留 |
| `UML_NET_VECTOR` | `y` | 保留 |
| `MODULES` | `# CONFIG_MODULES is not set` | 全部内建，无模块 |

### 两版差异

| 符号 | VT=n 当前基线 | VT=y 参考版本 |
| --- | --- | --- |
| `EXPERT` | `# CONFIG_EXPERT is not set` | `y` |
| `VT` | 未设置 | `y` |
| `CONSOLE_TRANSLATIONS` | 未设置 | `y` |
| `DUMMY_CONSOLE` | 未设置 | `y`（COLUMNS=80，ROWS=25） |
| `VT_CONSOLE` | 未设置 | `# CONFIG_VT_CONSOLE is not set` |
| `VT_HW_CONSOLE_BINDING` | 未设置 | `# CONFIG_VT_HW_CONSOLE_BINDING is not set` |
| `FRAMEBUFFER_CONSOLE` | 不可用 | 不可用 |

两版其余关键 GPU/dma-buf/SMP/4K/STATIC_LINK/UML_NET_VECTOR 值完全相同。
`.config` 逐行比较共 23 处符号行差异；除上表的功能性差异外，其余是
`EXPERT=n` 后不再写出的默认 n 调试/测试选项（两版均未启用）。完整差异保存在
`build/gpu-artifacts-vtoff/config-diff-vtyes-vs-vtno.diff`。保留的 VT=y `.config`
仍为 `build/um-arm64-bionic-gpu/.config`。

## 产物

### 内核与 stub

| 版本 | 文件 | 大小 | SHA256 | 类型 |
| --- | --- | ---: | --- | --- |
| **VT=n 当前基线** | `build/gpu-artifacts-vtoff/linux-bionic` | 11,779,808 B（约 11.2 MiB） | `851f7d4ff9d54cc2c6fea8766d729dd20c8096f4a6fd5511f12fae5a2e8d70fb` | ELF 64-bit LSB executable, ARM aarch64, statically linked, for Android 37, not stripped（已去 debug） |
| VT=y 参考 | `build/gpu-artifacts/linux-bionic` | 11,915,376 B（约 11.4 MiB） | `fc5f7439002c7ec1efde21567140fb823dbc6044ca09b5e57843a81013745d18` | 同上 |
| stub（两版相同） | `build/gpu-artifacts-vtoff/stub_exe_bionic`、`build/gpu-artifacts/stub_exe_bionic` | 2,000 B | `e0806b97ed8bc9b9021eca327e07a0082d6d99ec1619ccb93a20c9506b2be1fe` | ELF 64-bit LSB executable, ARM aarch64, statically linked, stripped |

VT=n 产物比 VT=y 小 135,568 B，符合去掉 VT/EXPERT 相关代码的预期。

### 构建日志、配置与差异

| 项 | VT=n 当前基线 | VT=y 参考 |
| --- | --- | --- |
| 构建日志 | `build/gpu-artifacts-vtoff/build-bionic-20270101T075519Z.log` | `build/gpu-artifacts/build-bionic-20270101T071703Z.log` |
| 日志大小 / SHA256 | 1,044,339 B / `4f5938efe0319f0744aa7fdc7d46896e7bf86450bce68db2f15ed51239c97fe7` | 1,050,602 B / `c2e458986dfa7997ca9621cf1d51a8a49601c2da30df6b615ba28056abccfcb3` |
| 日志统计 | 0 errors；872 warnings（784 条 null-pointer） | 0 errors；877 warnings（789 条 null-pointer） |
| `.config` | `build/um-arm64-bionic-gpu-vtoff/.config` / `9cb456d017cb2f96583b5d2b692d52ade59665b896f8abdd8133dcce7df74368` | `build/um-arm64-bionic-gpu/.config` / `f9745768af8dd71736e68344521ecc9ed7488719a0dd8fa08b67f9c917b8067e` |
| Fragment | `config/um-arm64-gpu.config` / `4d6cc838a28f2ce63f615fe6077396cbff2286e1a5775c3257c77ee77b406077` | 基础上追加 `config/um-arm64-gpu-vt.config` / `9c344f62b37ee3e360368305d074c89115d9b26004c59e4c9a7d293aa6b74f0e` |

配置差异文件：`build/gpu-artifacts-vtoff/config-diff-vtyes-vs-vtno.diff`。

### 保留产物未改动

| 文件 | 构建前后 SHA256 |
| --- | --- |
| VT=y GPU 内核 `build/gpu-artifacts/linux-bionic` | `fc5f7439002c7ec1efde21567140fb823dbc6044ca09b5e57843a81013745d18`（不变） |
| VT=y GPU stub `build/gpu-artifacts/stub_exe_bionic` | `e0806b97ed8bc9b9021eca327e07a0082d6d99ec1619ccb93a20c9506b2be1fe`（不变） |
| VT=y GPU `.config` `build/um-arm64-bionic-gpu/.config` | `f9745768af8dd71736e68344521ecc9ed7488719a0dd8fa08b67f9c917b8067e`（不变） |
| VT=y GPU 构建日志 | `c2e458986dfa7997ca9621cf1d51a8a49601c2da30df6b615ba28056abccfcb3`（不变） |
| 现有 bionic `build/bionic-artifacts/linux-bionic` | `2fd907890acdb05cf2153a7ea2d097b68fa344b4d8c6240aec7b748d98059e9f`（不变） |
| 现有 bionic `build/bionic-artifacts/stub_exe_bionic` | `e0806b97ed8bc9b9021eca327e07a0082d6d99ec1619ccb93a20c9506b2be1fe`（不变） |
| 现有 bionic `build/um-arm64-bionic/linux` | `60a93f2cd4f43fd8d2783d9698c7d7799e497d3b81ee5b2db6eff40a072217ed`（不变） |
| 现有 bionic `build/um-arm64-bionic/.config` | `c9a55283186125e8c20e2c6cf4dc35781543d4f392b215797d85b26b7065a356`（不变） |
| 本地 canonical `rootfs/armbian/armbian.ext4` | `4d1d728d3a05968d2a04e0a7a5a82df5f1d365589e12af10abd70bed2014f9fa`（未修改） |

内核源码树干净，HEAD 为 `a047b53f9200`，无源码修改。

### 编译内建证据

- VT=n 日志包含 `CC drivers/gpu/drm/virtio/virtgpu_*.o`，并最终出现
  `AR drivers/gpu/drm/virtio/built-in.a`；包含 `CC arch/um/drivers/virtio_uml.o`、
  `CC drivers/dma-buf/udmabuf.o`、`CC drivers/dma-buf/heaps/system_heap.o`。
  **不包含 `drivers/tty/vt/vt.o`**（VT 关闭）。
- VT=y 日志包含相同的 GPU/dma-buf 对象，并额外包含 `drivers/tty/vt/vt.o`。
- VT=n `System.map` 中含 175 个 `virtio_gpu` 符号，包括 `virtio_gpu_probe`、
  `virtio_gpu_driver`、`virtio_gpu_init`、`drm_fbdev_shmem_driver_fbdev_probe`、
  `virtio_uml_probe`、`virtio_uml_driver`。VT=y `System.map` 中同样存在这些符号。
- 两个日志均为 0 errors。二者的 kallsyms 长 Rust 符号 warning（`too long for
  kallsyms`）与旧 bionic/旧 GPU 构建日志相同，是既有 warning，不是本次引入。
  `-Wnull-pointer-arithmetic` warning 由 `UML_IOMEM_EMULATION` 引入，两版都存在。

## 编译记录与依赖取舍

- 两个内核均编译成功，无失败编译/重试。boot/console 回归失败仅发生在 VT=y；
  VT=n 基线的 `/um-init` gate 通过，systemd 探针除既有的 `setvtrgb`（无 VT）
  与 `run-rpc_pipefs`（无 NFS）外没有失败。
- **VT 默认关闭**：基础 fragment 不启用 VT；只有可选 `um-arm64-gpu-vt.config`
  打开 `EXPERT`+`VT`。因此当前基线不需要 `EXPERT`。
- **VT=y 冲突**：`CONFIG_VT` 会占用 tty major 4，导致 UML stdio console 注册
  失败；这是当前默认选择和版本拆分的原因。
- **`MEMFD_CREATE`** 由 fs 选中，所以 `UDMABUF` 在 `EXPERT=n` 时仍可启用；
  `UDMABUF`、`DMABUF_HEAPS`、`DMABUF_HEAPS_SYSTEM` 在 VT=n 基线均为 y。
- **`FRAMEBUFFER_CONSOLE` 无法启用**：依赖 `FB_CORE && !UML`。fbdev core、
  `/dev/fb*` 和 DRM fbdev emulation 仍可工作，只是没有 fbcon；KMS 不依赖 fbcon。
- **`UML_PCI_OVER_VIRTIO` 未启用**：`DRM_VIRTIO_GPU` 的依赖是
  `DRM && VIRTIO_MENU && MMU`；`virtio-gpu` 直接挂在 virtio 总线上，
  后续由 `virtio_uml.device=<socket>:16` 提供 VIRTIO_ID_GPU。
- **`STATIC_LINK` 未被破坏**：两版最终配置均为 `STATIC_LINK=y`，
  `MAY_HAVE_RUNTIME_DEPS` 未启用，`MODULES` 未设置。
- DRM 会选中 `I2C` 并带出 `I2C_HID=y`、`HWMON=y` 等内建项；不影响
  `STATIC_LINK`，也没有外部可加载运行时依赖。`VIRTIO_INPUT` 保持关闭。
- 编译阶段不需要修改内核源码；VT=y 的 console 共存问题若保留 VT 作为未来
  选项，需要另行做源码/启动架构层面的改动。

## Boot/runtime 回归（2027-01-01）

### 环境与约束

- ADB 仅操作 `/data/local/tmp`；使用已验收的 Armbian XFCE rootfs，设备上
  `/data/local/tmp/armbian.ext4` 为 8,589,934,592 B。本地 canonical rootfs 的
  SHA256 仍为 `4d1d728d3a05968d2a04e0a7a5a82df5f1d365589e12af10abd70bed2014f9fa`。
- 未启动 host GPU helper，未运行 VirGL/Venus/Xorg，未使用 apt。
- VT=n 内核推送到 `/data/local/tmp/linux-um-bionic-gpu-vtoff`
  （设备端 SHA256 `851f7d4f...`）；VT=y 参考内核保留为
  `/data/local/tmp/linux-um-bionic-gpu`。
- 设备上的 rootfs 副本按既有方式以 rw 启动；`con=null con0=null,fd:1`
  保持。

### VT=n 基线（当前默认）：console 正常

命令（要求的形式）：

```sh
cd /data/local/tmp && HOME=/data/local/tmp TMPDIR=/tmp timeout 120 \
  ./linux-um-bionic-gpu-vtoff mem=512M ncpus=4 seccomp=on panic=-1 \
  con=null con0=null,fd:1 init=/um-init ubd0=armbian.ext4 \
  root=/dev/ubda rw 2>&1 | cat > boot-armbian-gui-gpu-vtoff.out
```

结果（日志 11,871 B / 290 行）：

- console 正常：`Initialized stdio console driver`、`Console initialized on
  /dev/tty0`、`printk: legacy console [tty0] enabled`；没有 `register_lines`
  失败。
- 4 CPU：`ONLINE_CPUS=4`、`PROC_CPUINFO_PROCESSORS=4`、dmesg
  `smp: Brought up 1 node, 4 CPUs`。`REQUESTED_NCPUS=0` 仍出现，因为 UML 在
  guest 启动前消费 `ncpus=`；4 CPU 的直接证据是前三条。
- gate：`NODE_ABSENT /dev/dri`、`NODE_ABSENT /dev/fb0`、`NODE_PRESENT
  /dev/tty0`、`SYS_CLASS_DRM=present`（`SYS_CLASS_DRM_ENTRIES=1`）；
  `ARMBIAN_GUI_BOOT_OK`、`UM_COMMAND_EXIT=0`、`UMARM_BOOT_OK`、`reboot: Power
  down`。
- 未发现 `Kernel panic`/`BUG:`/`Oops`/`Call Trace`、`MISSING`、`ERROR`、
  `FAILED` 或 `register_lines` 错误。
- gate 的 `GUI_DISPLAY_STATUS=not-verified-kernel-has-no-drm-fb-vt` 是 rootfs
  中硬编码的旧状态；VT=n 下它仍为 VT 缺失状态。

设备节点补充检查通过 rootfs 既有的 `/um-init` hostfs session 完成（不改
rootfs；诊断 init 为 `build/gpu-probe-session/init.sh`）：

```sh
cd /data/local/tmp && HOME=/data/local/tmp TMPDIR=/tmp timeout 120 \
  ./linux-um-bionic-gpu-vtoff mem=512M ncpus=4 seccomp=on panic=-1 \
  con=null con0=null,fd:1 init=/um-init ubd0=armbian.ext4 root=/dev/ubda rw \
  neoproot_session=/data/local/tmp/gpu-probe/session-vtoff
```

| 路径 | 结果 | 证据 |
| --- | --- | --- |
| `/dev/tty0` | 存在，4:0 | UML stdio console，不是 VT |
| `/dev/tty1` | 存在，4:1 | 同上；`/proc/tty/drivers` 为 `UML console /dev/tty 4 0-15 console` |
| `/dev/fb0` | 不存在 | 无 GPU/DRM 设备；`/sys/class/graphics` 为空 |
| `/dev/dri` | 不存在 | 无 host virtio-gpu 设备；`/sys/class/drm` 只有 `version` |
| `/dev/udmabuf` | 存在，10:256 | `/sys/class/misc` 包含 `udmabuf` |
| `/dev/dma_heap/system` | 存在，254:0 | `/proc/devices` 有 `254 dma_heap` |
| `/dev/dma_heap` | 目录存在 | system heap 是其中唯一的实际 heap |
| `/sys/class/tty/tty0/active` | 不存在 | 证明当前没有 VT；tty0/tty1 来自 UML stdio console |

补充：`/proc/consoles` 为 `tty0` + `mc-1`；`/proc/tty/drivers` 显示
`UML console`（4 0-15），不是 VT 的 `unknown /dev/tty 4 1-63 console`；
`/proc/devices` 有 `226 drm`、`29 fb`、`254 dma_heap`。dmesg 无 panic/BUG/Oops，
且 `register_lines` 未失败。session gate 同样输出 `ARMBIAN_GUI_BOOT_OK`，
`gate_rc=0`。

日志：

- 主 boot：`build/boot-armbian-gui-bionic-gpu-vtoff-4cpu-seccomp.log`
  （11,871 B，SHA256 `1a46dc0d76ac2a3e263cc1974234e123feb1f063986357d8687bdf5203c98947`）
- session 诊断：`build/boot-armbian-gui-bionic-gpu-vtoff-session/`
  （`session-vtoff/dmesg.txt`、`gate.out`、`nodes.txt`、`proc-consoles.txt`、
  `proc-tty-drivers.txt` 等；`session-vtoff/gate.rc=0`）
- 可选 systemd multi-user 探针：`build/boot-armbian-gui-bionic-gpu-vtoff-systemd-4cpu-seccomp.log`
  （33,524 B，SHA256 `5514e8461ebbbb72208fe9512fdf3df0098e744b6decc8fb753cdc5326539ab1`）

可选 systemd multi-user 探针（1024M，`init=/lib/systemd/systemd`、
`systemd.unit=um-probe.target`、`armbian.uml_gate=1`）通过：到达
`multi-user.target`，`ONLINE_CPUS=4`、`PROC_CPUINFO_PROCESSORS=4`、
`SMP_BROUGHT_UP=...4 CPUs`、`ARMBIAN_GUI_BOOT_OK`，无 panic；
失败单元只有 `run-rpc_pipefs.mount`（无 NFS）和 `setvtrgb.service`（无 VT），
与旧 bionic 探针相同。日志仍有既有的 rootfs `SYSTEMD_UM_GATE_RC=/bin/bash`
（`%s` 展开问题）和 `SYSTEMD_STATE=starting`（gate 服务自身仍在启动事务中），
不影响 marker 和关机。

### VT=y 参考版本：console 冲突（历史）

VT=y 版本的正常 `/um-init` 启动没有 fd:1 console 输出：`linux-um-bionic-gpu`
只留下 UML host stub 的 427 B，停在 `Userspace mode: SECCOMP`，约 7 秒后返回；
看不到 kernel/gate 输出。证据：

- dmesg 关键行（通过 hostfs session 读取）：

```text
[    0.280000] smp: Brought up 1 node, 4 CPUs
[    0.300000] printk: legacy console [stderr0] disabled
[    0.460000] register_lines : can't register UML console driver
[    0.480000] printk: legacy console [mc-1] enabled
```

- `/proc/consoles` 只剩 `mc-1`；`/proc/tty/drivers` 是 VT 的
  `unknown /dev/tty 4 1-63 console`，没有 UML console；`/sys/class/tty/tty0/active`
  为 `tty1`（VT 已启用）。内核能启动，丢失的是 console 链路。
- 同一镜像换旧 bionic 内核（无 VT）启动成功：4 CPU、`ARMBIAN_GUI_BOOT_OK`；
  `/proc/consoles` 为 `tty0` + `mc-1`，dmesg 有 `Initialized stdio console
  driver` 和 `printk: legacy console [tty0] enabled`。
- VT=y 的 hostfs session 诊断仍能通过 gate（4 CPU、无 panic、
  `ARMBIAN_GUI_BOOT_OK`；VT 节点存在，`/dev/udmabuf` 和
  `/dev/dma_heap/system` 也存在，`/dev/fb0`、`/dev/dri` 缺失）；问题只在
  console 输出。旧 VT=y 的 systemd 探针当时未执行（console 断且 journald
  `Storage=volatile`，输出不可取回）。

日志：`build/boot-armbian-gui-bionic-gpu-4cpu-seccomp.log`（427 B）、
`build/boot-armbian-gui-bionic-gpu-session/`、
`build/boot-armbian-gui-bionic-gpu-stderr-diagnostic.log`（`stderr=1` 诊断同样
无内核输出）。旧 bionic 对照：
`build/boot-armbian-gui-control-bionic-4cpu-seccomp.log` 和
`build/boot-armbian-gui-control-bionic-session/`。

**当前定位（2027-01-01 GUI 阶段后）**：上述 console 冲突已由 `be0c251` 解决；
旧 `build/gpu-artifacts/linux-bionic`（`fc5f7439...`）仅保留为历史参考，
当前 GUI 内核产物是 `build/gui-artifacts/linux-bionic`（`3fed5c11...`）。

> **历史记录（GUI 阶段之前）。** 下列“后续 boot 验证计划”和“未完成项”中的
> GUI/VT 条目已被 [gui-display-bringup.md](gui-display-bringup.md) 与
> [android-shell-integration.md](android-shell-integration.md) 更新：VT 共存、
> LightDM/XFCE、虚拟屏幕/scanout 已验证；App 外壳已在设备上启动验证（见
> android-shell-integration.md 第 12 节）；
> 输入、WSI/vkcube 重测与 dma-buf 零拷贝仍待做。

## 后续 boot 验证计划

1. VT=n 基线的 `/um-init` 4 vCPU gate、可选 systemd multi-user 探针均已完成
   并通过。后续先保持该基线，不再把 VT=y 产物用于当前回归。
2. 在 host GPU helper 可用时，暴露 virtio-gpu 的 vhost-user socket，用
   `virtio_uml.device=<socket>:16` 启动 VT=n 内核；检查 `/dev/dri/card0`、
   `/dev/fb0`、`/sys/class/drm`，并验证 KMS/modesetting、Mesa/virgl/Venus、
   dma-buf、`/dev/udmabuf`、`/dev/dma_heap/system` 的实际功能。
3. **Xorg/LightDM/XFCE/GUI 需要另行解决**：VT=n 没有 VT，不能直接使用依赖 VT
   的路径。可评估不依赖 VT 的 KMS/Wayland 路线（GPU 设备就绪后）；VT=y 可选
   fragment/参考产物保留给未来，但需先解决 UML stdio console 与 VT 的 tty
   major 4 冲突（内核 patch 或替代 console 输出通道）。
4. `VIRTIO_INPUT`/USB HID 输入路径仍待选择；UML 上没有 fbcon，但 KMS 路线不依赖
   fbcon。rootfs 的 `/um-command.sh` 仍硬编码旧 `GUI_DISPLAY_STATUS` 且只检查
   `/dev/dri`、`/dev/fb0`、`/dev/tty0`，后续 rootfs 阶段可补充 `tty1`、
   `udmabuf`、`dma_heap` 检查。

## 未完成项

- host GPU helper 未启动；virtio-gpu 设备、`/dev/dri/card0`、`/dev/fb0`、GPU
  acceleration（VirGL/Venus/Mesa）均未验证；当前 `/dev/dri`、`/dev/fb0` 缺失
  属预期。
- Xorg/LightDM/XFCE/GUI 未验证；VT=n 没有 VT，GUI 需另行解决，后续评估不依赖
  VT 的 KMS/Wayland 路线。
- VT=y 仅为后续参考；其 UML stdio console 与 VT 的 tty major 4 共存问题未解决。
- `VIRTIO_INPUT`/USB HID 输入通路未启用；Xorg/Wayland 输入方案待后续决定。
- 当前基线没有 fbcon（`FRAMEBUFFER_CONSOLE` 受 `!UML` 限制），未做 framebuffer
  console 验证。
- 未修改内核源码；未覆盖现有 bionic/VT=y 参考产物；ADB 仅操作
  `/data/local/tmp`。
