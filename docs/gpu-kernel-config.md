# GPU/显示内核配置（um-arm64-bionic-gpu）

## 范围与结论

本文记录 GPU/显示内核配置的构建，以及 2027-01-01 的 boot/runtime 回归结果。
构建目标是在不覆盖当前 bionic 产物的前提下，为 bionic UML 内核增加
virtio-gpu/DRM/FB/VT/dma-buf 支持，并保留 4 KiB page、SMP、STATIC_LINK、
UML_NET_VECTOR。boot 回归未启动 host GPU helper，未运行 VirGL/Venus/Xorg。

结论：

- 独立 GPU 内核编译成功（exit 0，日志 0 个 error）。
- `linux-um-arm64` 源码未修改；HEAD 仍为 `a047b53f9200`，工作树干净。
- 现有 `build/bionic-artifacts/linux-bionic`、`build/bionic-artifacts/stub_exe_bionic`、
  `build/um-arm64-bionic/linux`、`build/um-arm64-bionic/.config` 的 SHA256 在构建前后一致。
- 2027-01-01 boot 回归：内核能启动（4 CPU、无 panic、gate 通过），但 `CONFIG_VT`
  与 UML stdio console 的 tty major 4 冲突，正常 fd:1 console 输出丢失；当前产物
  不能按现有 `/um-init` 启动方式作为替代内核使用。详见“Boot/runtime 回归结果”。
- boot 回归中 ADB 只操作 `/data/local/tmp`；未启动 host GPU helper，未运行
  VirGL/Venus/Xorg。

## 配置 fragment

新文件：`config/um-arm64-gpu.config`。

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
- VT：为解除 UML 上 `VT` 的 `EXPERT` 门控而设置 `EXPERT`，并显式关闭 `VT_CONSOLE`

> 注意：fragment 中关于 `VT_CONSOLE` 的注释只考虑了 console 注册竞争；随后的
> boot 回归证明即使关闭 `VT_CONSOLE`，`CONFIG_VT` 仍会占用 tty major 4，导致
> UML stdio console 在 late_initcall 注册失败。fragment 文件本身未改，以保持与
> 已构建 `.config` 的来源一致；冲突详情见“Boot/runtime 回归结果”。

`UML_PCI_OVER_VIRTIO` 未启用；`virtio-gpu` 直接挂在 virtio 总线上，不需要
PCI 模拟。`VIRTIO_INPUT` 未启用，输入通路留待后续决定。

## 构建命令

在 `/home/ltg/linuxonandroid` 下执行：

```sh
export NDK=/home/ltg/android/ndk/android-ndk-r30
export API=30
export O=/home/ltg/linuxonandroid/build/um-arm64-bionic-gpu
export ART=/home/ltg/linuxonandroid/build/gpu-artifacts
export JOBS=3
export EXTRA_CONFIG="/home/ltg/linuxonandroid/config/um-arm64-page4k.config \
  /home/ltg/linuxonandroid/linux-um-arm64/tools/um-arm64/config/smp.config \
  /home/ltg/linuxonandroid/config/um-arm64-gpu.config"
export KBUILD_BUILD_TIMESTAMP="Thu Jan  1 00:00:00 UTC 1970"
bash linux-um-arm64/tools/um-arm64/harness/build-bionic.sh
```

- 输出目录 `O`：`build/um-arm64-bionic-gpu`
- 产物目录 `ART`：`build/gpu-artifacts`
- `JOBS=3`
- 内核源码 HEAD：`a047b53f9200`，内核版本字符串：`7.3.1-ga047b53f9200`
- 构建日志：`build/gpu-artifacts/build-bionic-20270101T071703Z.log`

## 关键 .config

以下均取自 `build/um-arm64-bionic-gpu/.config`。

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
| `FRAMEBUFFER_CONSOLE` | 不可用 | Kconfig 依赖 `FB_CORE && !UML`，UML 上无法启用 |
| `VT` | `y` | 需要 `EXPERT=y` 才能在 UML 上选择 |
| `VT_CONSOLE` | 未设置 | 保持 UML stdio console 作为内核 console |
| `DUMMY_CONSOLE` | `y` | 由 `VT` 自动选中；只是 VT 的 consw 后端 |
| `UDMABUF` | `y` | 用户态 memfd→dma-buf |
| `DMABUF_HEAPS` | `y` | dma-buf heaps 菜单 |
| `DMABUF_HEAPS_SYSTEM` | `y` | system heap |
| `EXPERT` | `y` | 解除 `VT`/`VT_CONSOLE` 在 UML 上的隐藏 |
| `SMP` | `y` | 保留 |
| `NR_CPUS` | `16` | 保留 |
| `PAGE_SIZE_4KB` | `y` | 保留 |
| `STATIC_LINK` | `y` | 保留 |
| `UML_NET_VECTOR` | `y` | 保留 |
| `MODULES` | 未设置 | 全部内建，无模块 |

## 产物

| 文件 | 大小 | SHA256 | 类型 |
| --- | ---: | --- | --- |
| `build/gpu-artifacts/linux-bionic` | 11,915,376 B（约 11.4 MiB） | `fc5f7439002c7ec1efde21567140fb823dbc6044ca09b5e57843a81013745d18` | ELF 64-bit LSB executable, ARM aarch64, statically linked, for Android 37, not stripped（已去 debug） |
| `build/gpu-artifacts/stub_exe_bionic` | 2,000 B | `e0806b97ed8bc9b9021eca327e07a0082d6d99ec1619ccb93a20c9506b2be1fe` | ELF 64-bit LSB executable, ARM aarch64, statically linked, stripped |

说明：

- 产物名沿用 `build-bionic.sh` 的固定输出名 `linux-bionic`；目录
  `build/gpu-artifacts/` 独立，未覆盖 `build/bionic-artifacts/linux-bionic`。
- `file` 对内核产物的描述与现有 bionic 内核一致（均为 `for Android 37`）。
- `stub_exe_bionic` 的 SHA256 与现有 bionic stub 完全一致，可直接沿用现有 stub。
- 中间产物 `build/um-arm64-bionic-gpu/linux` 为未 strip 的版本（120,318,592 B，
  含 debug info），不是交给设备使用的产物。
- 构建日志：`build/gpu-artifacts/build-bionic-20270101T071703Z.log`
  （1,050,602 B，SHA256 `c2e458986dfa7997ca9621cf1d51a8a49601c2da30df6b615ba28056abccfcb3`）。
- fragment SHA256：`1a55c4f52b82dfb7a200d5fe5e518055113cc4e00c8ec50b5edee4a4d5211b44`。
- 最终 `.config` SHA256：`f9745768af8dd71736e68344521ecc9ed7488719a0dd8fa08b67f9c917b8067e`。

### 现有 bionic 产物未改动

| 文件 | 构建前 SHA256 | 构建后 SHA256 |
| --- | --- | --- |
| `build/bionic-artifacts/linux-bionic` | `2fd907890acdb05cf2153a7ea2d097b68fa344b4d8c6240aec7b748d98059e9f` | 同左 |
| `build/bionic-artifacts/stub_exe_bionic` | `e0806b97ed8bc9b9021eca327e07a0082d6d99ec1619ccb93a20c9506b2be1fe` | 同左 |
| `build/um-arm64-bionic/linux` | `60a93f2cd4f43fd8d2783d9698c7d7799e497d3b81ee5b2db6eff40a072217ed` | 同左 |
| `build/um-arm64-bionic/.config` | `c9a55283186125e8c20e2c6cf4dc35781543d4f392b215797d85b26b7065a356` | 同左 |

### 编译内建证据

- 日志包含 `CC drivers/gpu/drm/virtio/virtgpu_*.o`，并最终出现
  `AR drivers/gpu/drm/virtio/built-in.a`。
- 日志包含 `CC arch/um/drivers/virtio_uml.o`、`CC drivers/tty/vt/vt.o`、
  `CC drivers/dma-buf/udmabuf.o`、`CC drivers/dma-buf/heaps/system_heap.o`。
- `build/um-arm64-bionic-gpu/System.map` 中存在：
  `virtio_gpu_probe`、`virtio_gpu_driver`、`virtio_gpu_init`、
  `drm_fbdev_shmem_driver_fbdev_probe`、`virtio_uml_probe`、`virtio_uml_driver`。
  `System.map` 中含 `virtio_gpu` 的符号共 175 个。

## 失败记录与依赖取舍

### 失败尝试

无失败构建、无重试。第一次完整构建即 exit 0，日志中有 877 条编译 warning、
0 条 `error:`。其中 789 条是启用 `UML_IOMEM_EMULATION` 后
`asm-generic/io.h` 产生的 `-Wnull-pointer-arithmetic` warning（例如
`PCI_IOBASE + port`），现有 bionic 构建中没有这些 warning；它们不导致编译失败，
本阶段也未为此修改源码。

### 关键取舍

- **`VT` 必须配合 `EXPERT`**：`drivers/tty/Kconfig` 把 `VT` 写成
  `bool "Virtual terminal" if EXPERT`，且 `default y if !UML`。UML 上不设置
  `EXPERT` 时 `VT` 在 `olddefconfig` 后仍会保持关闭，因此 fragment 显式启用
  `EXPERT`。
- **`VT_CONSOLE` 关闭的动机与局限**：UML 会在 `um_arch.c` 中给 guest 命令行追加
  `console=tty0`。原计划关闭 `VT_CONSOLE` 以避免名为 `tty` 的 VT kernel console
  在 `console_initcall` 抢走 console。但 2027-01-01 boot 回归证明这还不够：
  `CONFIG_VT` 仍在 `fs_initcall` 的 `tty_init`/`vty_init` 中注册 tty major 4
  （`/dev/tty0` + `tty1..63`），导致 UML stdio console 在 `late_initcall` 的
  `register_lines` 注册失败（dmesg: `register_lines : can't register UML console
  driver`），fd:1 console 丢失。该问题详见下一节。
- **`FRAMEBUFFER_CONSOLE` 无法启用**：Kconfig 明确依赖 `FB_CORE && !UML`。
  fbdev core、`/dev/fb*` 和 DRM fbdev emulation 仍可工作，只是没有 fbcon。
  后续 Xorg 走 DRM KMS，不依赖 fbcon。
- **`UML_PCI_OVER_VIRTIO` 未启用**：`DRM_VIRTIO_GPU` 的依赖是
  `DRM && VIRTIO_MENU && MMU`，加上 `VIRTIO_UML` 即可在 virtio 总线上枚举 GPU，
  不需要 PCI 模拟；后续由 `virtio_uml.device=<socket>:16` 提供 VIRTIO_ID_GPU。
- **`STATIC_LINK` 未被破坏**：最终配置中 `STATIC_LINK=y`，`MAY_HAVE_RUNTIME_DEPS`
  未启用，`MODULES` 未设置；已链接出静态 ARM64 ELF。
- **附带自动选中的符号**：DRM 选中 `I2C` 等依赖，按 Kconfig 默认值带出了
  `I2C_HID=y`、`HWMON=y`、`MOUSE_PS2_SYNAPTICS_SMBUS=y` 以及
  `BCMA_POSSIBLE`/`NET_VENDOR_*` 等菜单门控。它们都是内建代码，不涉及外部
  运行时依赖，也不影响 `STATIC_LINK`（`MODULES` 仍为 n）；`VIRTIO_INPUT` 保持关闭。

编译阶段不需要修改内核源码。但 boot 回归发现：若选择保留 `VT`，需要内核源码或
启动架构层面的改动来解决与 UML stdio console 的冲突（见下文）。

## Boot/runtime 回归结果（2027-01-01）

**环境与约束**：ADB 空闲后，使用已验收的 Armbian XFCE rootfs（设备上
`/data/local/tmp/armbian.ext4`，8,589,934,592 B）。GPU 内核推送到
`/data/local/tmp/linux-um-bionic-gpu`（设备端 SHA256 与产物一致）。未启动
host GPU helper，未运行 VirGL/Venus/Xorg，未使用 apt；ADB 仅操作
`/data/local/tmp`。本地 canonical `rootfs/armbian/armbian.ext4` 未修改；设备上的
rootfs 副本按既有方式以 rw 启动。

### 1. 按现有方式启动：console 回归失败

命令：

```sh
cd /data/local/tmp && HOME=/data/local/tmp TMPDIR=/tmp timeout 120 \
  ./linux-um-bionic-gpu mem=512M ncpus=4 seccomp=on panic=-1 \
  con=null con0=null,fd:1 init=/um-init ubd0=armbian.ext4 \
  root=/dev/ubda rw 2>&1 | cat > boot-armbian-gui-gpu-bionic.out
```

结果：输出仅 427 B / 12 行，停在 UML host stub 的 `Userspace mode: SECCOMP`，
没有任何内核或 guest 输出；约 7 秒后进程返回（不是 120 秒超时）。因此 fd:1 上
看不到 `ARMBIAN_GUI_BOOT_OK`、`smp: Brought up`、`NODE_` 等 marker/状态。
输出保存为 `build/boot-armbian-gui-bionic-gpu-4cpu-seccomp.log`。

### 2. 根因：CONFIG_VT 与 UML stdio console 的 tty major 冲突

- `CONFIG_VT=y` 时，`tty_init`（fs_initcall）调用 `vty_init` 注册 tty major 4：
  `/dev/tty0`（4:0）与 `tty1..63`（4:1..63）。
- UML stdio console 的 `stdio_init` 在 late_initcall 才调用 `register_lines`，
  同样申请 major 4（minor 0..15），注册失败并打印
  `register_lines : can't register UML console driver`。
- 由于 `VT_CONSOLE=n`，VT 不注册名为 `tty` 的 kernel console；UML stdio console
  又注册失败，因此没有可供 `console=tty0` 使用的 console。
- 从 hostfs session 读取到的 dmesg 关键行：

```text
[    0.280000] smp: Brought up 1 node, 4 CPUs
[    0.300000] printk: legacy console [stderr0] disabled
[    0.460000] register_lines : can't register UML console driver
[    0.480000] printk: legacy console [mc-1] enabled
```

此时 `/proc/consoles` 只剩 `mc-1`；`/proc/tty/drivers` 显示 VT 的
`unknown /dev/tty 4 1-63 console`，没有 UML console；`/sys/class/tty/tty0/active`
为 `tty1`（VT 已启用）。所以内核本身启动成功，丢失的是 console 输出链路。

对照：同一镜像用旧 bionic 内核（无 VT）启动成功（4 CPU、`ARMBIAN_GUI_BOOT_OK`）；
旧内核 `/proc/consoles` 为 `tty0` + `mc-1`，dmesg 有
`Initialized stdio console driver`、`printk: legacy console [tty0] enabled`。
对照日志：`build/boot-armbian-gui-control-bionic-4cpu-seccomp.log` 和
`build/boot-armbian-gui-control-bionic-session/`。

### 3. 内核本身可启动：hostfs session 诊断

console 虽断，`/um-init` 仍能挂载 proc/sys/dev 并运行；利用 rootfs 既有的
neoproot hostfs session（不改 rootfs）运行诊断 init，把结果写到
`/run/neoproot`（hostfs → Android `/data/local/tmp/gpu-probe/session`）：

```sh
cd /data/local/tmp && HOME=/data/local/tmp TMPDIR=/tmp timeout 120 \
  ./linux-um-bionic-gpu mem=512M ncpus=4 seccomp=on panic=-1 \
  con=null con0=null,fd:1 init=/um-init ubd0=armbian.ext4 root=/dev/ubda rw \
  neoproot_session=/data/local/tmp/gpu-probe/session
```

结果：

- CPU：`nproc=4`、`/proc/cpuinfo` 4 个 processor、online `0-3`；dmesg
  `smp: Brought up 1 node, 4 CPUs`。
- gate：`gate_rc=0`，输出 `ARMBIAN_GUI_BOOT_OK`；dmesg 无
  `Kernel panic`/`BUG:`/`Oops`/`Call Trace`。该 rootfs 没有名为 `READY` 的 marker，
  通过 marker 是 `ARMBIAN_GUI_BOOT_OK`（`/um-init` 的 `UMARM_BOOT_OK` 只写到已
  丢失的 console，未在 fd:1 捕获）。
- 设备节点：

| 路径 | 结果 | 说明 |
| --- | --- | --- |
| `/dev/tty0` | 存在，4:0 | VT |
| `/dev/tty1` | 存在，4:1 | VT；`/sys/class/tty/tty0/active=tty1` |
| `/dev/fb0` | 不存在 | 无 GPU/DRM 设备，预期 |
| `/dev/dri` | 不存在 | 无 host virtio-gpu 设备，预期 |
| `/dev/udmabuf` | 存在，10:256 | 新配置生效 |
| `/dev/dma_heap/system` | 存在，254:0 | 新配置生效 |
| `/sys/class/drm` | 只有 `version` | DRM 类存在但无 card |
| `/sys/class/tty/tty0/active` | `tty1` | VT 已激活 |

`/proc/devices` 显示 `226 drm`、`29 fb`、`254 dma_heap`；`/sys/class/misc` 包含
`udmabuf`，`/sys/class/graphics` 为空。旧内核 session 对照中
`/dev/udmabuf` 与 `/dev/dma_heap` 不存在（旧配置未启用），与新内核结果一致。

诊断文件：`build/boot-armbian-gui-bionic-gpu-session/`（`session/dmesg.txt`、
`session/gate.out`、`session/nodes.txt`、`session/proc-consoles.txt` 等）；
诊断 init 为 `build/gpu-probe-session/init.sh`；主 boot 的 427 B 控制台捕获为
`build/boot-armbian-gui-bionic-gpu-session/boot-console.out`。`stderr=1` 诊断启动
同样没有内核输出（`build/boot-armbian-gui-bionic-gpu-stderr-diagnostic.log`）。

### 4. systemd multi-user 探针

未执行。console 已断，无法观察 systemd/gate 输出；rootfs 的
`/etc/systemd/journald.conf` 为 `Storage=volatile`，journal 不持久化，无法在关机后
取回。待 console 方案确定后再补做；本阶段不修改 rootfs 来绕过该限制。

### 5. 结论与决策点

当前 `build/gpu-artifacts/linux-bionic` 的 VT 配置与现有 fd:1 console 不兼容：
内核与 gate 逻辑可运行，但 console 回归失败，不能作为现有 `/um-init` 启动方式的
替代内核直接使用。需要 lead 决定：

1. **立即恢复可启动的 headless GPU 内核**：用 `CONFIG_VT=n` 重建（保留
   DRM/FB/dma-buf/udmabuf），恢复 `con0=...fd:1` console；代价是暂时失去 Xorg
   所需的 VT。
2. **保留 VT、解决共存**：修改内核源码或引入替代 console 输出通道，使 VT 与
   UML stdio console 可共存（例如让 UML console 使用不同 tty major，或让 gate
   走 hostfs/mconsole 输出）。这属于内核源码或启动架构改动，本阶段未擅自进行。

本阶段未修改 fragment 配置、未重建内核、未修改 canonical rootfs、未 patch 源码。
rootfs 的 `/um-command.sh` 仍硬编码
`GUI_DISPLAY_STATUS=not-verified-kernel-has-no-drm-fb-vt` 且只检查 `/dev/dri`、
`/dev/fb0`、`/dev/tty0`；`/dev/tty1`、`/dev/udmabuf`、`/dev/dma_heap/system` 由
本次 session 诊断补充验证，未改 rootfs。

## 后续 boot 验证计划（console 方案解决后）

1. 按上节决策解决 console 冲突，并重跑不带 GPU 的 4 vCPU gate：确认 fd:1
   日志恢复、`ARMBIAN_GUI_BOOT_OK`、4 CPU、无 panic。
2. 启动 host GPU helper，暴露标准 virtio-gpu 的 vhost-user socket（VIRTIO_ID_GPU
   为 16），再用 `virtio_uml.device=<socket>:16` 启动新内核。示例（仅计划）：

   ```sh
   ./linux-um-bionic-gpu mem=1024M ncpus=4 seccomp=on panic=-1 \
     con=null con0=null,fd:1 init=/um-init ubd0=armbian.ext4 root=/dev/ubda rw \
     virtio_uml.device=/data/local/tmp/gpu.sock:16
   ```

3. 再验证 systemd multi-user、Mesa/virgl/Venus、Xorg/LightDM。console 解决前，
   `/dev/dri`、`/dev/fb0` 缺失属预期，不应为此改源码。

## 未完成项

- console 回归未解决：VT 与 UML stdio console 冲突，当前 GPU 内核不能用于现有
  fd:1 gate 流程；需要 lead 选择 VT=n 重建或源码/通道方案。
- systemd multi-user 探针未执行（console 断、journal volatile）。
- host GPU helper 未接入/运行；VirGL/Venus/Mesa/Xorg 未验证。
- `VIRTIO_INPUT` 未启用，Xorg 输入留待后续；UML 上无 fbcon。
