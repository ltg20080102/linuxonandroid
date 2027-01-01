# LinuxOnAndroid 项目基线

> **工作区基准（2027-01-01 清理后）：** 只保留 Armbian rootfs 文件树与镜像
> （含 App 导入 gz）以及当前内核/helper/App 基准产物；旧候选 rootfs、编译树
> 和测试镜像已清理。保留路径、哈希和历史路径说明见
> [workspace-baseline.md](workspace-baseline.md)。

> 日期：2027-01-01（Asia/Shanghai）  
> 状态：工作基线，随验证结果更新  
> 目标：在已 root 的 ARM64 Android 手机上，用 UML（User-Mode Linux）运行 Linux guest，并实现 GPU 3D 加速与 dma-buf 高性能通路。

## 1. 结论摘要

| 项目 | 当前决定 |
|---|---|
| Guest 内核基线 | `Raymer8639/linux-um-arm64` 的 `um-arm64` 分支，Linux **7.3.1** |
| Guest 架构 | `ARCH=um SUBARCH=arm64`，仅 ARM64 用户态 |
| 内核版本策略 | 主线用 7.3.1；7.2-rc4 只作为已验证 GPU/SMP 参考和回退，不是主目标 |
| 构建状态 | 7.3.1 已用 apt clang 21 + 本地 aarch64 glibc sysroot 编译通过；静态 glibc 冒烟程序已在手机 adb shell 执行 |
| Android NDK | `/home/ltg/android/ndk/android-ndk-r30`（r30）；bionic 4 KiB + SMP 内核已编译并在手机 4 vCPU 启动 |
| 启动状态 | 7.3.1 + Alpine 最小 rootfs 已启动，输出 `UMARM_BOOT_OK`；SMP 需显式 `seccomp=on`，`ncpus=2/4` 已验证 |
| 图形 rootfs | Armbian 26.11.11 XFCE（Ubuntu 26.04）文件树 + 8 GiB ext4 已就绪；`/um-init` 4 vCPU bionic gate 输出 `ARMBIAN_GUI_BOOT_OK`；GUI 显示已验证（VT=y GUI 内核 + 虚拟屏幕；KMS/EDID、`/dev/fb0`、LightDM 自动登录 Xorg + XFCE） |
| 3D 图形主线 | **virtio-gpu + virglrenderer + Venus**（Vulkan） |
| OpenGL 路线 | 优先 **Zink over Venus**；VirGL 只用于首版 GLES 快速验证/兼容回退 |
| gfxstream | **不采用** |
| Turnip | 保留为第二阶段 native context 性能路线，不作为第一版 |
| VirGL GLES | **headless 已验证**：guest `/dev/dri/card0`/`renderD128`，`GL_RENDERER=virgl (Adreno 840)`，绘制/像素回读通过；详见 [host-gpu-virgl.md](host-gpu-virgl.md) |
| Venus / HOST_VISIBLE | **标准路径已实现并验证**：`um-arm64` 含 host-visible transport，`uml-gpu` helper 含 host-visible/Venus；guest `Virtio-GPU Venus (Adreno 840)`，headless compute/读回通过；详见 [virtio-uml-host-visible.md](virtio-uml-host-visible.md) |
| GUI 显示 | **已实现并验证**：VT=y 内核 `be0c251` 解决 VT/UML stdio console 共存；helper `9a59beb` 虚拟屏幕/scanout/EDID；KMS + `/dev/fb0`；LightDM 自动登录 Xorg modesetting + XFCE；host-visible compute 与 GLES 回归 PASS；详见 [gui-display-bringup.md](gui-display-bringup.md) |
| Android App 外壳 | **已在设备上安装并启动验证**：上游 `abhishek-raj/uml-android` standalone app；debug 签名 APK 已在手机安装/覆盖更新（保留 8 GiB `root.img`，未重新导入）；App 内 Armbian XFCE、LightDM/Xorg、触摸输入、GPU helper（Venus/host-visible）与修复后的网络 helper 均正常；停止/只读 remount、音频、长期负载待测；内核分支 `um-arm64-app-shell`（`fa4240d`）仍未并入 main；详见 [android-shell-integration.md](android-shell-integration.md) |
| 高性能共享内存 | Host root daemon 通过 `AHardwareBuffer` / dma-buf 导入 EGL/Vulkan，再经 virtio-gpu 共享；目标零拷贝 scanout |
| 当前阻塞 | **Android App 外壳的停止/只读 remount、音频、长期负载与完整回归**、WSI/vkcube 重测、image/WSI 与 dma-buf 零拷贝（host 缺 `VK_EXT_image_drm_format_modifier`）、`VIRTIO_INPUT`/USB HID 输入选择、通用 vhost-user hostmem、关机 double-unplug 修复；headless Venus、XFCE 显示与 App 内启动已通 |

## 2. 项目目标与约束

- Guest 使用 Linux，不是 Android guest。
- Host 是 ARM64 Android 手机，已解锁 bootloader，具备 root。
- 开发环境是 WSL2；ADB 使用 Windows 侧的 `adb.exe`。
- 内核版本优先 7.x；优先选择稳定、可复现、便于持续升级的基线。
- 3D 图形需要覆盖 Vulkan 与 OpenGL/GLES，不能只做 2D 显示。
- 性能优化重点：
  - 多 vCPU/SMP；
  - 避免 guest 与 host 之间的 CPU 帧回读；
  - 使用 `AHardwareBuffer`、dma-buf、EGLImage/Vulkan external memory 和 fence 同步；
  - 保持 host GPU 使用 Adreno 原生驱动。
- root 权限用于访问宿主 GPU/节点和运行 host GPU helper；root 本身不等于高性能，真正降低开销的是 dma-buf 零拷贝与 direct scanout。

## 3. 设备基线

以下数据于 2027-01-01 通过 Windows `adb.exe` 实测。

| 项目 | 实测值 |
|---|---|
| ADB serial | `595c95a1` |
| 设备 | Xiaomi，型号 `2605EPN8EC`，代号 `byron` |
| Android | Android 17，SDK 37 |
| Build ID | `CP2A.260605.016` |
| Build fingerprint | `Xiaomi/byron/byron:17/CP2A.260605.016/OS4.0.5.0.XAFCNXM:user/release-keys` |
| SoC | Qualcomm `SM8850`，platform `canoe`，`ro.boot.hardware=qcom` |
| CPU | 8 核 ARM64，`cpu_possible=0-7`，支持 SVE/SME |
| ABI | 仅 `arm64-v8a`，无 32 位 ABI |
| GPU | Adreno 840（`Adreno840v2`） |
| Host GLES | Qualcomm Adreno 840，OpenGL ES 3.2，驱动 `V@0842.44.1` |
| Host Vulkan | Adreno Vulkan，`dumpsys gpu` 报告 API 1.4 |
| RAM | 16 GB 标称；`MemTotal` 约 15.4 GB |
| 屏幕 | 1200×2608，density 480 |
| Host 内核 | `6.12.69-android16-6-g43b5ab7e247d-abogki561813157-4k` |
| Host 页大小 | **4096 字节（4 KiB）** |
| Bootloader | 已解锁：`verifiedbootstate=orange`、`flash.locked=0`、`vbmeta.device_state=unlocked` |
| Root | KernelSU；`su` 可用；ADB shell/root 上下文 `u:r:ksu:s0` |
| SELinux | `Enforcing` |
| 容器/内核接口 | binderfs、overlay、fuse 均存在 |

### 3.1 GPU、dma-buf 与显示节点

```text
/dev/kgsl-3d0                        -> Adreno KGSL GPU 设备
/dev/dri/card0                       -> msm_drm（显示控制器）
/dev/dri/renderD128                  -> msm_drm（显示控制器；不是 Adreno 计算节点）
/dev/dma_heap/system                 -> DMA-BUF system heap
/dev/dma_heap/qcom,system            -> Qualcomm system heap
/dev/dma_heap/qcom,display           -> 显示 heap
/dev/dma_heap/qcom,secure-pixel      -> 安全显示 heap
/dev/dma_heap/qcom,secure-non-pixel
/dev/dma_heap/qcom,qseecom
/dev/dma_heap/qcom,qseecom-ta
/dev/dma_heap/qcom,sp-hlos
```

关键结论：

- 本机 Adreno GPU 的主通路是 **KGSL + Android EGL/GLES/Vulkan**，不是普通 Linux 上的 `/dev/dri/renderD128`。
- `/dev/dri/renderD128` 属于 `msm_drm` 显示驱动；不能用它推断 Adreno GPU 设备节点。
- EGL 扩展中存在 `EGL_ANDROID_get_native_client_buffer`、`EGL_ANDROID_image_native_buffer`，GLES 扩展中存在 `GL_EXT_memory_object_fd`，具备走 `AHardwareBuffer -> EGLImage` 路线的基础。
- `AHardwareBuffer` 在 Android 上是 GPU/显示 buffer 的标准入口；在 root 环境中可进一步访问底层 KGSL 和 `dma_heap`。具体零拷贝路径仍需验证。

### 3.2 需要额外验证的 Host 能力

Venus 在 Android host 上要求 host Vulkan 至少提供：

- `VK_EXT_external_memory_dma_buf`
- `VK_EXT_image_drm_format_modifier`
- `VK_EXT_queue_family_foreign`

同时还需要 host Vulkan 1.1+。Adreno 840 驱动版本较新，但不能仅凭驱动版本假定扩展一定存在；需要在 host 上运行 Vulkan 探测程序确认。

## 4. 开发环境

| 项目 | 当前值 |
|---|---|
| DSH 工作目录 | `/home/ltg/linuxonandroid` |
| WSL | Ubuntu，WSL2，`x86_64`，内核 `6.18.33.2-microsoft-standard-WSL2` |
| WSL 资源 | 18 个逻辑 CPU、约 7.5 GiB RAM、根分区约 931 GiB 可用 |
| ADB | Windows `adb.exe`，Android Debug Bridge 1.0.41 / 35.0.0 |
| ADB 路径 | `/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe` |
| 目标构建 | 在 x86_64 WSL 上交叉编译 ARM64 产物，经 ADB 推到手机 |

编译建议：WSL 内存约 7.5 GiB，首次内核构建建议先用 `-j4` 左右，确认不会 OOM 后再提高并行度。

### 4.1 工具链与构建状态

- 源码：`Raymer8639/linux-um-arm64`，`um-arm64` 分支，commit `a047b53f92007c87426135625df9f90fb13ec650`（`um-arm64-v0.4.2`）。
- 编译器：clang/LLD 21.1.8；构建配置：4 KiB 页、SMP、静态 glibc、无调试信息。
- 当前产物：`build/um-arm64/linux`，约 9.6 MB。
- Android NDK：`/home/ltg/android/ndk/android-ndk-r30`（r30，clang 21.0.0）；bionic 产物为 `build/bionic-artifacts/linux-bionic`，已在手机 `seccomp=on ncpus=4` 下启动。
- 主机 libc 路线：glibc 需要 aarch64 sysroot；bionic 需要 Android NDK（本机 r30 已验证）。后续不再使用 apt。
- 完整命令、失败排查、配置说明见 [build-environment.md](build-environment.md)。
- 最小 rootfs 和启动验证记录见 [boot-bringup.md](boot-bringup.md)。
- Armbian XFCE 图形 rootfs、UML 适配与验证见 [armbian-gui-rootfs.md](armbian-gui-rootfs.md)。
- nolibc 调研结论见 [nolibc-research.md](nolibc-research.md)。

## 5. 内核分支决策

### 5.1 选定分支

- 仓库：[Raymer8639/linux-um-arm64](https://github.com/Raymer8639/linux-um-arm64)
- 分支：`um-arm64`
- 版本：Linux **7.3.1**
- 状态：主线采用

### 5.2 分支关系

| 仓库/分支 | 内核版本 | 说明 |
|---|---|---|
| Raymer `um-arm64` | **7.3.1** | 当前主线；7.3.1 已合并到该分支 |
| Raymer `upgrade/kernel-v7.3.1` | 7.3.1 | 升级工作分支，不是最终主线 |
| Raymer `next` | 7.2-rc4 | 旧上游基线 |
| Raymer `opt/smp-docker-cgroup` | 7.2-rc4 | SMP/Docker 配置实验分支 |
| abhishek `um-arm64` | 7.2.0-rc4 | GPU/SMP 已验证的参考实现 |

### 5.3 为什么主线选 7.3.1

1. **新且稳定**：7.2.0-rc4 是候选版本；7.3.1 是稳定版本，符合“内核版本新、约 7.x”的目标。
2. **升级代价小**：Raymer 的 7.2-rc4 到 7.3.1 主要是 merge stable，`arch/um` 改动范围小。
3. **GPU 内核前提已具备**：7.3.1 中存在 `VIRTIO_UML`、`UML_DMA_EMULATION`、`UML_IOMEM_EMULATION`、`UML_PCI_OVER_VIRTIO`、`DRM_VIRTIO_GPU`，以及 `UDMABUF`、`DMABUF_HEAPS` 选项。
4. **Host GPU 桥与内核版本解耦**：abhishek 的 `gpu_device.c + virglrenderer` 使用标准 virtio-gpu 协议，不依赖 7.2 专有内核改动，计划迁移到 7.3.1。

### 5.4 7.2-rc4 的角色

7.2-rc4 不是主目标，但保留两个用途：

- **参考实现**：abhishek 项目在 7.2-rc4 上已经跑通 virtio-gpu + virglrenderer，App 侧实测 1～4 个 vCPU。
- **回退方案**：如果 7.3.1 的 GPU 迁移受阻，可以先落地 abhishek 的 7.2-rc4 完整栈，再做内核升级。

### 5.5 7.3.1 的 SMP 状态

- Raymer 7.3.1 树内有 SMP 相关代码，但 0.4.0 官方 release 只发布了 UP 内核；v0.3.0 曾发布 `linux-bionic-smp` 资产。
- 本项目已自行启用 `CONFIG_SMP`（`NR_CPUS=16`）并完成启动验证：`seccomp=on ncpus=2` 和 `ncpus=4` 均为多 vCPU 启动成功。
- **默认 userspace 模式是 ptrace，而 ptrace 模式不支持 SMP**；要使用多核必须显式加 `seccomp=on`。
- 因此 SMP 已不再是 7.3.1 的回退理由；7.2-rc4 回退只作为 GPU 移植受阻时的备选。

## 6. 3D 图形栈决策

### 6.1 决策

| 方案 | 状态 | 理由 |
|---|---|---|
| **Venus**（virtio-gpu Vulkan） | **主线** | Linux guest 的 Vulkan API 转发；Mesa 当前重点方向；host 使用 Adreno 原生 Vulkan；与 dma-buf/scanout 结合 |
| **Zink over Venus** | **目标 OpenGL 路线** | guest 内把 OpenGL 转成 Vulkan，经 Venus 到 host，避免 VirGL 的 host GLES 能力上限 |
| **VirGL / vrend** | **首版 GLES 验证、兼容回退** | 现有 abhishek 主机桥已验证；适合先证明 UML + virtio-gpu 通路 |
| **Turnip native context** | 第二阶段性能路径 | guest 运行原生 Adreno Vulkan 驱动；性能潜力高，但需要 DRM native context/vDRM 和 host KGSL 桥接 |
| **gfxstream** | **不采用** | Mesa 27.0 已移除其 Vulkan guest 驱动，Linux guest 方向已转向 Venus |

### 6.2 为什么不是 gfxstream

Mesa 27.0（2026-12-25）移除了 gfxstream 的 Vulkan guest 驱动，明确转向 Venus。对新的 Linux guest 而言，继续投入 gfxstream 是不划算的路线。gfxstream 更适合维护旧 Android 模拟器栈。

来源：

- [Mesa 27.0 drops GFXSTREAM](https://www.phoronix.com/news/Mesa-27.0-Drops-GFXSTREAM)
- [Mesa Venus 文档](https://docs.mesa3d.org/drivers/venus.html)

### 6.3 为什么 Turnip 不放在第一版

Turnip 是 Adreno 原生 Vulkan UMD，不是 virtio 传输层：

- Guest 若直接运行 Turnip，需要访问 Adreno GPU；UML guest 没有物理 GPU 设备。
- 可行方案是 DRM native context/vDRM：guest 运行 Turnip，host 的 virglrenderer 把低层 GPU ioctl 转发到宿主 KMD。
- 现有 Cuttlefish/Mesa CI 的 native context 示例转发到 host 的 Qualcomm `msm` 驱动。
- 本机 Android host 的 GPU KMD 是 **KGSL**，`/dev/dri` 是 `msm_drm` 显示，不是 GPU 计算节点；需要额外的 KGSL bridge（类似 `drm2kgsl` 方向）和 UML vhost-user-gpu 的 native context 支持。
- Turnip 已在 Mesa 26 增加 Adreno 840 支持，但社区构建仍把 A8xx 视为实验性平台。

结论：Turnip 作为第二阶段的性能优化方向保留；在 Venus 基线验证后，若 CPU 开销仍不能满足目标，再评估 native context + KGSL 桥。

来源：

- [Collabora: Turnip、Venus 与 DRM native context](https://www.collabora.com/news-and-blog/news-and-events/mesa-on-android-how-we-brought-turnip,-skiavk,-and-cuttlefish-to-ci.html)
- [Mesa Turnip Adreno 840 支持 MR !38450](https://gitlab.freedesktop.org/mesa/mesa/-/merge_requests/38450)

### 6.4 Host 与 Guest 的软件责任

目标架构：

```text
Linux guest 应用
  ├─ Vulkan ──> Mesa virtio 驱动（Venus）──┐
  └─ OpenGL ──> Mesa Zink ──> Venus ──────┤
                                          ▼
                              guest virtio-gpu 内核驱动
                                          │ vhost-user
                                          ▼
                              Host GPU helper（root）
                                          │
                              virglrenderer
                                          │
                              Adreno Vulkan / Android EGL
```

Host 侧：

- `virglrenderer` 需要启用 Venus（例如 `-Dvenus=true`）。
- host GPU helper 需要处理 Venus 所需的 virtio-gpu 特性、context 和 blob 资源。
- 我们在 abhishek `gpu_device.c` 上扩展了 Venus、render server、blob/context-init/fence 和 host-visible blob fd 交付；详见 [host-gpu-venus.md](host-gpu-venus.md) 与 [virtio-uml-host-visible.md](virtio-uml-host-visible.md)。
- Host 需要具备 Android 上的 Venus Vulkan 扩展条件，使用 Adreno 原生 Vulkan。

Guest 侧：

- 内核启用 `DRM_VIRTIO_GPU`、`VIRTIO_UML`、`UML_DMA_EMULATION`、`UML_IOMEM_EMULATION`。
- Mesa 需要提供 `virtio`/Venus ICD（当前 Armbian 26.11.11 自带 Mesa 27 已包含）；OpenGL 路线使用 `zink`。
- 典型的 Mesa 构建目标是 `-Dvulkan-drivers=virtio -Dgallium-drivers=zink,virgl`；具体选项以所使用 Mesa 版本的构建系统为准。

### 6.5 分阶段图形验证

1. **P0**：使用现有 VirGL 路径，先完成 virtio-gpu 与 guest 用户态的 GLES 冒烟测试。
2. **P1**：host 启用 Venus，guest 使用 Mesa virtio/Venus ICD；headless Venus compute 已通过，`vkcube`/OpenGL 验证待跑。
3. **P2**：guest 启用 Zink，运行 OpenGL 测试；随后接入 `AHardwareBuffer`/dma-buf direct scanout。
4. **P3**：评估 Turnip native context/vDRM + KGSL 桥，比较性能后再决定是否替换 Venus。

## 7. Root 与 dma-buf 路线

### 7.1 目标

当前 abhishek 方案可以跑通 OpenGL ES，但存在：

- Vulkan 仍走 CPU；
- 每帧从 GPU 回读；
- 分辨率提高后回读成本会明显增加。

目标路径：

```text
Host root daemon
  └─ AHardwareBuffer / gralloc（或 dma_heap）
       └─ dmabuf fd
            ├─ EGLImage / Vulkan external memory
            └─ virglrenderer resource
                 └─ guest virtio-gpu resource
                      └─ guest scanout / application buffers
```

### 7.2 关键实现点

- Host 通过 Android 图形栈分配 `AHardwareBuffer`，用 `AHardwareBuffer_getNativeHandle` 等接口取得 dmabuf/fence 信息。
- 将 dmabuf 导入 EGLImage 或 Vulkan external memory，并交给 virglrenderer 使用。
- Guest 侧通过 virtio-gpu blob/resource 与 dma-buf/PRIME 访问资源。
- 使用 fence/sync_file 同步 guest GPU、host GPU 和 Android SurfaceFlinger/显示，避免 CPU 回读。
- Guest 内核可启用 `CONFIG_UDMABUF`、`CONFIG_DMABUF_HEAPS` 等选项，但注意：
  - `UDMABUF` 不是 GPU 加速本身；
  - 真正的零拷贝依赖 host bridge、驱动和 buffer 共享协议的支持。

### 7.3 Root 的实际作用

- 允许 host helper 打开 `/dev/kgsl-3d0`、相关 GPU/显示设备以及 `dma_heap` 节点。
- 避免普通应用沙箱对 vendor 节点和文件描述符传递的限制。
- 允许 host helper 以稳定身份运行、接收和转发 dmabuf fd。
- **注意**：root 不是性能来源；即使 uid=0，如果仍然走 CPU 回读，性能不会提升。

### 7.4 当前 host bridge 与 guest 内核的缺口

- host-visible 标准路径已实现并验证：`virtio-uml` 提供 `get_shm_region`，host helper
  通过 slave-request 通道交付 blob fd；guest 使用既有 UML TLB sync 映射。详见
  [virtio-uml-host-visible.md](virtio-uml-host-visible.md)。
- guest `virtio_gpu` 打印 `+host_visible`，`VIRTGPU_PARAM_HOST_VISIBLE=1`，Mesa 27/Venus
  在 Adreno 840 上完成 `vkCreateDevice` 与 compute 读回。
- GUI 显示已通过 VT=y 内核（`be0c251`）和 helper 虚拟屏幕（`9a59beb`）验证：KMS/EDID、
  `/dev/fb0`、LightDM 自动登录 Xorg modesetting + XFCE；详见
  [gui-display-bringup.md](gui-display-bringup.md)。
- 剩余缺口：输入（`VIRTIO_INPUT` 未启用）、WSI/vkcube 重测、image/WSI 与 dma-buf
  零拷贝（host 缺 `VK_EXT_image_drm_format_modifier`）、Android app 5 参数屏幕/SELinux、
  通用 upstream vhost-user hostmem 后端；内核模块加载仍未支持（GPU/DRM built-in）。
- 不能假设“打开 `/dev/dri/renderD128` 就拿到 Adreno GPU”；本机 GPU 路径是 KGSL + Android EGL/Vulkan。

## 8. 风险与待验证项

1. **Host Vulkan Venus 扩展**：已实测 Adreno 840 有 `VK_EXT_external_memory_dma_buf`、`VK_EXT_queue_family_foreign`、`VK_ANDROID_external_memory_android_hardware_buffer` 等；缺 `VK_EXT_image_drm_format_modifier`、`VK_EXT_external_memory_host`。`dma_buf` 本体可用，image modifier 的缺失可能影响 image/scanout。
2. **SMP + GPU 联合负载**：2/4 vCPU 已单独启动验证；多核和 GPU host bridge 同时工作时的稳定性尚未验证。
3. **Adreno 840 / Android 17 兼容性**：host helper 已在本机完成 GLES 与 headless Venus compute 验证；完整图形/WSI 仍待验证。
4. **Host bridge 功能缺口**：host helper 已支持 Venus/blob/context-init/fence/host-visible fd/虚拟 scanout；剩余 dma-buf direct scanout、image/WSI、input 等协议。
5. **零拷贝 scanout**：从 `AHardwareBuffer` 到 guest scanout 的路径需要 host/guest 协议配合，不能只靠内核选项完成。
6. **SELinux 与 root helper**：SELinux 为 Enforcing，root helper 访问 vendor GPU/文件描述符传递需做实际验证。
7. **内核版本更新**：7.3.1 是当前选定基线；若需要 7.3.x 后续稳定补丁，可在 GPU/SMP 基线稳定后继续合并。
8. **Turnip native context**：仅为后续性能路线，当前不投入主线实现。
9. **Android App 外壳剩余项**：设备上已安装并启动 Armbian XFCE（LightDM/Xorg、触摸输入、GPU helper、网络 helper 通过）；仍需验证停止流程与只读 remount、音频输出、停止/重启循环和长期负载。App 只转发触摸与 Home/Recents/Back/Wake，没有硬件键盘或屏幕键盘；通用 `VIRTIO_INPUT`/USB HID 仍未启用。

## 9. 下一步工作清单

- [x] 拉取 Raymer 7.3.1 `um-arm64`。
- [x] 构建 7.3.1、验证 ARM64 UML 启动（Alpine 最小 rootfs）。
- [x] 制作最小 Alpine rootfs，输出 `UMARM_BOOT_OK`。
- [x] 使用 NDK r30 构建 bionic 版本，并在 adb shell 下以 4 vCPU 启动。
- [ ] 验证 bionic 内核在普通 Android App 进程内运行。
- [x] 整理 GLES/Venus 所需 Kconfig 片段（`config/um-arm64-gpu.config`）。
- [x] 验证 7.3.1 SMP/多 vCPU：2/4 vCPU（`seccomp=on`）启动通过。
- [x] 构建 Armbian 26.11.11 XFCE 图形 rootfs（文件树 + 8 GiB ext4 + gzip），完成所有权校验与 `/um-init` 4 vCPU 启动 gate。
- [x] 为 GPU 内核补 DRM/FB/virtio-gpu（VT=n 基线，保证 console）。
- [x] 解决 GUI 显示所需的 VT 或 KMS/Wayland，启用 LightDM 并实际启动/验证 XFCE（VT=y 内核 `be0c251` + 虚拟屏幕 helper `9a59beb`；`--gui` 74 PASS）。
- [x] 集成上游 standalone app 外壳（仅主机侧）：移植 `uml_display`/`uml_desktop`/`uml_sound`/`UML_RAM_MEMFD` 到 `um-arm64-app-shell`（`fa4240d`），复用 Venus/host-visible helper，打包 Armbian guest overlay 与 APK（`0.24-linux`）。
- [x] 在设备上安装/覆盖更新 App 外壳并启动 Armbian XFCE：4 CPU、1536 MB、GPU helper（Venus/host-visible）、LightDM/Xorg/XFCE、触摸输入；修复 App 旧 passt 的 netlink 失败（新 APK `abe6126c...`，更新安装保留镜像）。
- [x] 移植 abhishek GPU host bridge（`android/gpu_device.c`）到 7.3.1；headless VirGL GLES 已验证。
- [x] 使用自研 GLES 探针验证 GLES（未跑 glmark2）。
- [x] 在 host 验证 Venus Vulkan 扩展；构建 host virglrenderer Venus 后端并提交 host helper（Venus 模式）。
- [x] 实现 virtio-uml 标准 `HOST_VISIBLE`（host-visible 共享内存区、guest TLB/DRM 映射、host helper blob fd 交付）；headless Venus compute 已验证。
- [x] 使用 Armbian 自带 Mesa 27 的 Venus ICD，通过标准 `HOST_VISIBLE` 完成 `vkCreateDevice` 与 compute 读回。
- [ ] 使用 `vkcube`/Zink 运行非 compute 的 Vulkan/OpenGL 测试（`vkcube` 已在 rootfs；GUI 显示已通但 vkcube/WSI 本轮未重测；见 [vkcube-wsi.md](vkcube-wsi.md) 与 [gui-display-bringup.md](gui-display-bringup.md)）。
- [ ] 启用 guest 输入（`VIRTIO_INPUT` 或 USB HID），验证 Xorg/XFCE 键盘鼠标。
- [ ] 验证 App 外壳剩余项：停止流程与只读 remount、音频输出、停止/重启循环、长期负载，以及 App 内 `glxinfo`/`vulkaninfo` 证据（App 无键盘转发；见 [android-shell-integration.md](android-shell-integration.md) 第 12 节）。
- [ ] 实现 `AHardwareBuffer`/dma-buf 导入与 fence 同步（主机侧审计与 P0–P4 方案见 [dma-buf-zero-copy-design.md](dma-buf-zero-copy-design.md)）。
- [ ] 实现 direct scanout，移除逐帧回读（同上）。
- [ ] 记录性能数据；如达到瓶颈，再启动 Turnip native context 评估。

## 10. 备选与回退

- 如果 7.3.1 的 GPU 迁移阻塞：
  - 第一阶段改用 abhishek 7.2-rc4 完整栈；
  - 以 7.2 方案验证 GPU 数据通路，再把 host bridge 迁移回 7.3.1。
- 如果 host Venus 扩展不满足：
  - 先保留 VirGL/GLES 路径；
  - 再评估 host 侧 Turnip 或其他 Vulkan 后端方案，不直接把 Turnip 装进 guest 作为替代。
- 如果性能仍不满足：
  - 评估 Turnip native context + host KGSL bridge。

## 11. 参考

- [Raymer8639/linux-um-arm64](https://github.com/Raymer8639/linux-um-arm64)
- [abhishek-raj/linux-um-arm64](https://github.com/abhishek-raj/linux-um-arm64)
- [abhishek-raj/uml-android](https://github.com/abhishek-raj/uml-android)
- [abhishek GPU host bridge](https://github.com/abhishek-raj/uml-android/blob/main/android/gpu_device.c)
- [Mesa Venus 文档](https://docs.mesa3d.org/drivers/venus.html)
- [Mesa 27.0 移除 GFXSTREAM](https://www.phoronix.com/news/Mesa-27.0-Drops-GFXSTREAM)
- [Collabora: Mesa on Android / Turnip / Venus / DRM native context](https://www.collabora.com/news-and-blog/news-and-events/mesa-on-android-how-we-brought-turnip,-skiavk,-and-cuttlefish-to-ci.html)
- [Mesa Turnip Adreno 840 支持 MR !38450](https://gitlab.freedesktop.org/mesa/mesa/-/merge_requests/38450)
- [Kernarium：Linux/UML + Virtio-GPU/Virgl + Venus 架构参考](https://github.com/imxieyi/kernarium)

## 附录 A：ADB 信息采集

使用的 ADB：

```sh
ADB="/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe"
```

设备信息采集命令：

```sh
"$ADB" devices -l
"$ADB" shell 'getprop ro.product.model'
"$ADB" shell 'getprop ro.product.device'
"$ADB" shell 'getprop ro.build.version.release'
"$ADB" shell 'getprop ro.build.version.sdk'
"$ADB" shell 'getprop ro.product.cpu.abi'
"$ADB" shell 'getprop ro.product.cpu.abilist'
"$ADB" shell 'getprop ro.soc.manufacturer'
"$ADB" shell 'getprop ro.soc.model'
"$ADB" shell 'getprop ro.hardware.egl'
"$ADB" shell 'getprop ro.hardware.vulkan'
"$ADB" shell 'getprop ro.boot.verifiedbootstate'
"$ADB" shell 'uname -a'
"$ADB" shell 'getconf PAGE_SIZE'
"$ADB" shell 'getconf _NPROCESSORS_ONLN'
"$ADB" shell 'su -c id'
"$ADB" shell 'su -c getenforce'
"$ADB" shell 'su -c "ls -lZ /dev/kgsl-3d0 /dev/dri /dev/dma_heap"'
```

关键原始输出：

```text
ro.product.manufacturer=Xiaomi
ro.product.model=2605EPN8EC
ro.product.device=byron
ro.build.version.release=17
ro.build.version.sdk=37
ro.product.cpu.abi=arm64-v8a
ro.product.cpu.abilist=arm64-v8a
ro.soc.manufacturer=QTI
ro.soc.model=SM8850
ro.hardware.egl=adreno
ro.hardware.vulkan=adreno
ro.boot.verifiedbootstate=orange
ro.boot.flash.locked=0
ro.boot.vbmeta.device_state=unlocked
Linux localhost 6.12.69-android16-6-g43b5ab7e247d-abogki561813157-4k ... aarch64
4096
8
uid=0(root) ... context=u:r:ksu:s0
Enforcing
```

## 附录 B：术语

- **UML**：User-Mode Linux，把 Linux guest 内核作为 host 的普通进程运行。
- **Virtio-GPU**：guest 内核中的虚拟 GPU 驱动和 host 之间的标准设备接口。
- **VirGL**：通过 virtio-gpu 转发 OpenGL/GLES 的虚拟化路径。
- **Venus**：通过 virtio-gpu 转发 Vulkan 的虚拟化路径。
- **Zink**：Mesa 的 OpenGL-on-Vulkan 驱动，可把 OpenGL 应用转为 Vulkan 命令。
- **gfxstream**：Android 模拟器体系的图形 API 转发栈；Mesa 27.0 已移除其 Vulkan guest 驱动。
- **Turnip**：Mesa 的 Adreno 原生 Vulkan 用户态驱动。
- **DRM native context / vDRM**：guest 原生用户态驱动运行，host 转发底层 GPU ioctl 的虚拟化模式。
- **AHardwareBuffer**：Android 的 GPU/显示硬件 buffer 抽象，可携带 dmabuf/fence。
- **dma-buf**：Linux/Android 跨设备、跨进程共享内存的机制。
