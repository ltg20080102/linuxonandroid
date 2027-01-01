# dma-buf / PRIME / 零拷贝主机侧接口审计与方案设计

> 日期：2027-01-01（Asia/Shanghai）
> 范围：dma-buf、PRIME、HOST_VISIBLE、host GPU helper、虚拟屏幕/5 参数共享屏幕与 Android App 的只读审计和分阶段方案。
> 方式：只读审计；未连接 ADB、未操作设备、未构建、未修改内核/helper/App 源码。
> 说明：部分旧 rootfs 候选、旧内核 `O=` 目录和旧 helper 测试构建已清理；保留清单见 `docs/workspace-baseline.md`。本文只以**源码、`docs/` 中的既有验证记录和仍保留的当前基线产物**为依据；早期日志路径仅作为历史出处，不作为本方案继续成立的前提。当前基线产物：
> - 内核：`build/app-kernel-artifacts/linux-bionic`（App shell 分支）、`build/gui-artifacts/linux-bionic`（GUI 分支）
> - helper：`uml-gpu/build/gui/artifacts/`（`gpu_device`、`libvirglrenderer.so`、`virgl_render_server` 等）
> - App：`build/app-shell/` 源码与 `build/app-shell/build/app/uml-android.apk`
> - 网络：`build/net-artifacts/`（不在本文范围）

## 0. 结论摘要

1. **当前 GUI 不是零拷贝。** 当前 LightDM/Xorg/XFCE 显示链走 Xorg modesetting + glamor on VirGL/GLES：guest 渲染发生在 host Adreno 上，但 helper 的 `show()` 用 `virgl_renderer_transfer_read_iov()` 把 scanout 资源从 host GPU 读回 host CPU，随后 CPU 拷贝到共享 mailbox；App 再 CPU `memcpy` 到 `ANativeWindow` 的 Surface buffer。当前至少有 **一次 GPU→CPU 回读 + 两次 CPU 帧拷贝**（SurfaceFlinger 的宿主合成另计）。
2. **HOST_VISIBLE 已经可用，但它和当前 scanout 是两条独立通路。** HOST_VISIBLE（shmid 1，guest 物理窗口，1 GiB 默认）只服务 Venus/Vulkan 的 host 分配内存，经 helper 导出 blob fd、guest 经 UML TLB 映射；当前 helper 的 `show()` 不读该窗口，也不通过它显示。桌面显示使用独立的 memfd mailbox（含 3 帧）。
3. **最大阻塞不是单个 Vulkan 扩展，而是“guest scanout 资源 / Venus 输出到 Android 可呈现对象”的 host 侧桥接缺失。** 具体表现为：
   - 当前 Android EGL 构建下，vrend（VirGL/GLES）资源没有可用的 dma-buf 导出路径；helper 的 `virgl_renderer_resource_export_blob` 主要服务 Venus/blob 资源。
   - 当前 helper 的 scanout 代码（`transfer_read_iov(ctx_id=0)`）只覆盖 vrend pipe 资源；Venus 资源没有接入现有 scanout/CPU 读回通路，也没有 WSI/直接呈现通路。
   - host 缺 `VK_EXT_image_drm_format_modifier`，guest Venus 因此也不暴露该扩展；标准 dma-buf image/WSI 的 modifier 协商不可用。它**不是**已经解决的 headless Venus 初始化问题的原因。
   - AHardwareBuffer 在 App 进程可用，host Vulkan 也有 AHB 扩展，但当前没有任何把 AHB 作为 guest 渲染目标或把 scanout 资源导入 AHB 的代码。
4. **不能把“host 有 dma-buf / AHB”直接等同于“guest 输出可以零拷贝上屏”。** 当前缺的是：guest 资源可被 host 导出或复制为 Android buffer，以及 helper→App 的 fd/fence/Surface 生命周期交接。
5. **建议先做 P0 探针，再做 P1。** 在动任何内核或 App 之前，先用独立探针确定：host EGL/Vulkan 是否支持 dma-buf image/AHB 导入；能否用 buffer-only 外部内存；guest PRIME export 和真实 Xorg 下的 Vulkan WSI 是否可用。该切片不改当前 `um-arm64-app-shell` 内核、不改正在运行的 App，也不依赖已删除的旧日志。

---

## 1. 现状数据路径

### 1.1 参与者

```text
Android App 进程（untrusted_app_34，未 root）
  ├─ ScreenActivity / SurfaceView
  ├─ App 的 native present（ANativeWindow_lock/memcpy/unlockAndPost）
  └─ 子进程 GPU helper（5 参数：libuml-gpu-device.so SOCKET SCREEN READY）
        └─ libvirglrenderer.so + libvirgl_render_server.so
              ├─ vrend：host Android EGL/GLES → Adreno
              └─ Venus：host Adreno Vulkan（经 render server）
Guest（App shell 内核 7.3.1-gfa4240d7fab0）
  ├─ Xorg modesetting + glamor（VirGL/GLES）
  ├─ 可选 guests 的 Vulkan/Venus 应用
  └─ uml_display / uml_desktop（App 共享输入、Fast 模式显示、音频）
```

App 以 5 参数启动 helper，并把 screen memfd、ready eventfd 同时交给 helper 与 guest 内核；`uml_desktop=gpu` 时桌面 monitor 由 virtio-gpu 提供。源码依据：`build/app-shell/app/src/Guest.java`（`frameFd` 创建、`Gpu.start`、`uml_display_fd`/`uml_ready_fd`/`uml_desktop[=gpu]`）、`build/app-shell/app/src/Gpu.java`（`UML_GPU_VENUS=1`、`UML_GPU_HOST_VISIBLE=1`、5 参数）；运行结果见 `docs/android-shell-integration.md` 第 12.3 节。

### 1.2 VirGL/GLES 路径（当前实际桌面显示链）

```text
guest Xorg/glamor 或 GLES 应用
  │  Mesa virgl 驱动；DRM renderD128/card0
  ▼
guest virtio-gpu（virtio-uml）
  │  SUBMIT_3D / RESOURCE_CREATE / TRANSFER / SET_SCANOUT / RESOURCE_FLUSH
  │  virtqueue → vhost-user socket
  ▼
host helper gpu_device.c
  │  virglrenderer vrend
  ▼
host Android EGL/GLES → Adreno 840
  │  当前 scanout 资源是 host 侧 GL 资源
  ▼
show()  ← 在 RESOURCE_FLUSH/SET_SCANOUT 时触发
  │  virgl_renderer_transfer_read_iov(shown, ctx_id=0, ...)
  │  GPU → CPU 回读：GPU→CPU
  ▼
static uint32_t picture[480*800]
  │  CPU 拷贝/通道交换到 mailbox frame
  │  GPU→CPU 之后：CPU
  ▼
App shared mailbox memfd（4096 + 3×480×800×4 字节）
  │  atomic middle/front/back；eventfd_write(ready)
  ▼
App Native.present
  │  ANativeWindow_lock → CPU memcpy 到 Surface buffer → unlockAndPost
  │  CPU
  ▼
Android SurfaceFlinger（宿主侧合成/显示）
```

步骤与责任：

1. **guest 渲染（host GPU）**：Xorg glamor 的 GL 调用经 Mesa VirGL guest 驱动提交；guest 内核只做命令、资源与 fencing 转发。
2. **virtio-gpu 资源/命令**：scanout 资源由 guest 创建，helper 在 host 侧用 vrend 建对应 GL 资源。KMS/EDID 为 helper 虚拟屏幕提供的 480×800；`docs/gui-display-bringup.md` 记录 Xorg 使用 `card0`、EDID/连接器生效。
3. **host GPU 渲染**：指令在 helper 进程的 Android EGL 上下文中由 Adreno 执行。
4. **GPU→CPU 回读（关键非零拷贝点）**：`show()` 调用 `virgl.transfer_read_iov(shown, 0, ...)`（`build/app-shell/android/gpu_device.c:729-762`，核心读回在 `:741`）。该路径需要 vrend 的 `pipe_resource`；`ctx_id=0`。
5. **CPU 帧准备**：读回后 CPU 按 `virgl_format` 做 BGRA/RGBA 交换、补 alpha，并写入 mailbox 的 back slot；随后用原子操作换 slot 并写 eventfd（`:746-755`）。
6. **App 呈现**：`Native.present` 锁 `ANativeWindow`、按行 `memcpy` 整个 480×800 RGBA 帧到 Surface buffer、unlock/post（`build/app-shell/app/native.c:304-327`）。这一步是纯 CPU；SurfaceFlinger 可能再做宿主 GPU 合成。
7. **同步**：guest 侧的 GPU 提交由 virtio-gpu fence / DRM syncobj 管理；helper 的 vrend fence 回调完成 guest fence。`show()` 本身是 helper 命令处理中的同步 readback；App 侧用 mailbox 三缓冲和 eventfd 协调，没有 Android fence/sync_file 进入 Surface buffer。`RESOURCE_FLUSH` 并不把“host GPU 完成”表示为 Android 侧 fence。

因此：**当前屏幕上屏是“host GPU 渲染 → host CPU 回读/拷贝 → App CPU 拷贝 → SurfaceFlinger”**，不是 host GPU 直接写 Surface/AHB 的路径。

### 1.3 Venus/Vulkan 路径（已通 headless compute，未接显示）

```text
guest Vulkan 应用（vk_probe/vk_compute_probe）
  │  Mesa Venus（virtio-gpu Vulkan）
  ▼
guest virtio-gpu：context_init（Venus capset 4）、HOST3D/GUEST blobs、UUID
  │  命令/上下文/资源/fence
  ▼
host helper gpu_device.c ──(render server)──► virglrenderer Venus ──► host Adreno Vulkan
  │
  ├─ 普通 host3d blob：host Vulkan 分配 → 导出 dma-buf/SHM fd
  │    └─ RESOURCE_MAP_BLOB → SLAVE_SHMEM_MAP → guest phys window
  │         → UML phys_mapping → guest 用户 VMA（TLB sync）
  │
  └─ HOST_VISIBLE blob：同上，guest 用户态可 mmap；host 侧与 guest 侧访问同一 host GPU 内存
```

已实现/已验证：

- `VIRTIO_GPU_F_HOST_VISIBLE` transport、`get_shm_region`、blob map/unmap、helper 的 fd 交付（`docs/virtio-uml-host-visible.md`；`uml-gpu/patches/uml-android-host-visible.patch`）。
- Venus capset、context init、render server、per-context fence、`vkCreateDevice`、compute、读回（`docs/virtio-uml-host-visible.md`、`docs/host-gpu-venus.md`；`docs/android-shell-integration.md` 第 12 节确认 App 内 helper 以 Venus + host-visible 启动）。
- helper 的 `show()` 目前**没有接入 Venus 资源**：它用 `ctx_id=0` 的 `transfer_read_iov`，需要 vrend 的 `pipe_resource`；virglrenderer 1.3.0 的 Venus context 没有提供供该路径使用的 `transfer_3d`/pipe transfer 兼容路径（本次只读源码审计，未做 Venus 专用扫描的运行时验证）。因此不能把“Venus compute 通过”推断为“Venus 渲染结果能走现有 scanout”。
- 真实 Xorg 下 `vkcube`/WSI 尚未重测。`docs/vkcube-wsi.md` 的失败记录来自**没有 DRI3 的 Xvfb + headless helper**；当前 GUI 内核已经有 KMS、Xorg 也已经初始化 DRI3，但 `docs/gui-display-bringup.md` 第 10.2 节明确说 WSI 未重测，且 host 仍缺 `VK_EXT_image_drm_format_modifier`。所以“WSI 永远不可用”和“WSI 现在已经可用”都没有证据。

**Venus 与显示的关系：** HOST_VISIBLE 解决的是 Venus 的内存/映射（guest 可以把 host GPU 内存映射到自己的地址空间），不是 scanout。Venus 输出若要上屏，仍需要一个把 host Vulkan image/buffer 变成 Android 可呈现对象（AHB/EGLImage/Surface）的路径；当前没有这条路径。

### 1.4 5 参数共享屏幕、虚拟屏幕与 App Surface

- **5 参数屏幕（当前 App GPU 模式）**：`gpu_device LIBRARY SOCKET SCREEN READY`。`SCREEN` 是 App 用 `Native.memfd()` 创建的 `UML_VIDEO_SIZE = 4096 + 3 × 480 × 800 × 4` 字节文件，`READY` 是 eventfd（`build/app-shell/app/src/Guest.java`；`build/app-shell/app/native.c` 的 `memfd`/`frameSignal`）。helper 和 guest 内核都继承这两个 fd。
- **格式**：mailbox 头前 64 字节放 `middle/front/back` 与 input 队列；每帧 480×800×4；生产者和消费者只交换 middle slot；`UML_DIRTY` 位表示未消费的新帧。
- **当前 GPU 模式的生产者**：helper 的 `show()`。guest 的 `uml_desktop=gpu` 不注册自己的 DRM monitor（只注册输入）；`uml_display_publish()` 虽存在，但当前 GPU 桌面显示并不走它。
- **App 消费者**：`ScreenActivity` 的 `SurfaceView`（固定 480×800，App 侧按屏幕比例缩放）；`Guest.render()` 等 eventfd 后调用 `Native.present()`，逐帧 CPU 拷贝到 Surface buffer（`build/app-shell/app/src/ScreenActivity.java`、`app/src/Guest.java`、`app/native.c`）。
- **虚拟屏幕（3 参数 + `UML_GPU_VIRTUAL_SCREEN=1`）**：helper 自己 `memfd_create` 一个同尺寸 mailbox 并创建 eventfd；用于 ADB-only 的 GUI 验证。它与 5 参数模式共用同一套 `show()`，`docs/gui-display-bringup.md` 第 4.1 节。
- **Fast 模式**：无 GPU 时 `uml_desktop` 用 guest 内核的 DRM monitor，经 `drm_fb_xrgb8888_to_abgr8888` 在 guest CPU 上把帧写入同一 mailbox；此时生产者是 guest 内核，不是 helper。**同一 mailbox 只能有一个生产者**；未来增加零拷贝显示时必须明确互斥，避免 helper 与 `uml_display` 同时写。
- **AHB 不在当前屏幕链路中**：App 的 `app/gpu.c` 确有 `AHardwareBuffer_allocate` + EGLImage + `virgl.resource_import_eglimage` + `AHardwareBuffer_lock` 的 **“Check graphics” 诊断代码**（`build/app-shell/app/gpu.c`），但该诊断不是 guest 显示路径；它甚至以 CPU lock 读回验证。当前 helper/App 的 5 参数屏幕使用 memfd，不使用 AHB，也不使用 Binder。
- **Binder/fd 传递现状**：App 的 helper 是子进程，通过 `Native.spawn` 继承 fd（`screen`/`signal` 等）和 Unix socket，不是 Binder 服务。`ParcelFileDescriptor` 只用于日志/音频等已有路径；GPU/显示没有 AIDL 或 Binder fd 传递。因此以后若保持这个架构，helper→App 的 dma-buf fd 可以用继承的 socketpair/SCM_RIGHTS，不必然需要 Binder；若改成独立 root daemon，才需要 Binder + SELinux 策略。

### 1.5 HOST_VISIBLE、scanout 与同步的关系

**内存关系：**

- HOST_VISIBLE 区域是 virtio-uml transport 的 guest 物理窗口（`ALIGN(physmem_size,1GiB)+1GiB` 起，shmid 1）；guest 用户态通过 `RESOURCE_MAP_BLOB` 拿到的 fd 在 UML TLB sync 时 `mmap`。区域本身不是 guest 常驻 RAM，guest 内核不能直接 `kmap`/`ioremap`；它主要服务用户态映射（`docs/virtio-uml-host-visible.md` 第 2.1、6.4 节；`linux-um-arm64/arch/um/drivers/virtio_uml.c`）。
- 当前 scanout mailbox 是一个独立 memfd，由 App/helper 创建；其内容由 helper 的 CPU 回读/拷贝填充。它不属于 HOST_VISIBLE，也不经过 `RESOURCE_MAP_BLOB`。
- 当前 GUI 中 Xorg/glamor 的 scanout 资源是 vrend 资源；Venus 资源只参与 Vulkan compute/内存实验。两者共用同一个 host GPU 进程，但资源、同步与内存类型不同。

**同步关系：**

| 边界 | 机制 | 当前状态 |
| --- | --- | --- |
| guest GPU 提交 → guest fence | virtio-gpu fence；guest DRM syncobj / timeline；helper 的 fence callback | 已验证 fence/compute；显式 timeline semaphore 用例未单独验证 |
| host GPU 完成 → helper CPU 回读 | helper 同步调用 `transfer_read_iov` | GPU→CPU 已发生；没有独立的 Android fence |
| helper → App 帧 | mailbox 三缓冲 + atomic slot + eventfd | 工作正常；不是 dma-buf/sync_file fence |
| guest KMS → helper scanout | `SET_SCANOUT` / `RESOURCE_FLUSH` | 已验证（VirGL 路径）；Venus 路径未接 |
| helper → App 的 dma-buf/fence | 无 | 未实现；host/guest 的 external fence/semaphore 能力尚未接到显示 |
| App Surface buffer | `ANativeWindow_lock/unlockAndPost` | CPU 写入；没有 Android fence |

---

## 2. 能力盘点表

状态说明：**已验证** = 有设备验证记录；**代码存在/未验证** = 源码中有实现但未做目标路径测试；**缺失/未实现** = 代码或构建中不存在；**仅诊断** = 只在诊断程序里出现。

### 2.1 Guest 内核（7.3.1，`um-arm64` / `um-arm64-app-shell`）

| 能力 | 状态 | 证据 |
| --- | --- | --- |
| virtio-gpu DRM、KMS、fbdev emulation | 已验证 | `config/um-arm64-gpu.config`（`DRM_VIRTIO_GPU=y`、`DRM_VIRTIO_GPU_KMS=y`、`DRM_FBDEV_EMULATION=y`）；`docs/gui-display-bringup.md` 第 1、4.2 节；App shell 基线 `build/app-kernel-artifacts/linux-bionic` |
| PRIME export（GEM → dma-buf） | 代码存在/未验证 | `drivers/gpu/drm/virtio/virtgpu_prime.c:106` `virtgpu_gem_prime_export`；`virtgpu_dmabuf_ops`；`virtgpu_vram.c:80` `virtio_gpu_vram_map_dma_buf`；driver `DRIVER_GEM`、`.gem_prime_import`（`virtgpu_drv.c:334-347`）。尚未做 PRIME/zero-copy 测试（`docs/virtio-uml-host-visible.md` 第 6.4 节、`docs/gui-display-bringup.md` 第 10.3 节） |
| PRIME import（dma-buf → GEM） | 代码存在/未验证，且有语义限制 | `virtio_gpu_prime.c:331` `virtgpu_gem_prime_import`。当 `has_resource_blob && !has_virgl_3d` 时才走 virtio-gpu blob 专用导入（`:352` 的分支）；当前 VirGL/Venus 的 `has_virgl_3d=true`，走 `drm_gem_prime_import()` 通用路径，并不自动得到 host-visible/blob host 资源。不能据此假设“guest 可 import 任意 dma-buf 并零拷贝渲染” |
| DRM syncobj / timeline | 已验证（fence 路径） | `virtgpu_drv.c:335` `DRIVER_SYNCOBJ | DRIVER_SYNCOBJ_TIMELINE`；guest `vk_probe` 报告 `VK_KHR_timeline_semaphore=1`；explicit timeline semaphore 用例未单独验证（`docs/virtio-uml-host-visible.md` 第 6.4 节） |
| `udmabuf`、`dma_heap/system` | 已验证节点/配置；未接 host GPU | `config/um-arm64-gpu.config`：`UDMABUF=y`、`DMABUF_HEAPS=y`、`DMABUF_HEAPS_SYSTEM=y`；`docs/gui-display-bringup.md` 记录 guest `/dev/udmabuf`、`/dev/dma_heap/system` 存在。UML physmem 不是 sealed memfd，UDMABUF 绕行路线已按用户决策放弃（`docs/host-gpu-venus.md` 第 5 节） |
| HOST_VISIBLE transport/blob mmap | 已验证 | `arch/um/drivers/virtio_uml.c`、`vhost_user.h`、`include/shared/mem.h`、`kernel/physmem.c`；`docs/virtio-uml-host-visible.md` 第 3 节；`VIRTGPU_PARAM_HOST_VISIBLE=1` |
| resource blob / context_init / Venus capset | 已验证 | 同上；`docs/gui-display-bringup.md`；`docs/android-shell-integration.md` 第 12 节 |
| resource UUID / 跨设备 blob | 特性协商存在；未单独验证 | `docs/virtio-uml-host-visible.md` 第 6.1 节；compute 不用 UUID，跨设备共享未验证 |
| blob alignment | 缺失（不广告）；compute 可工作 | `VIRTGPU_PARAM_BLOB_ALIGNMENT` 返回 `-ENOENT`；Mesa 回退 alignment 1（`docs/virtio-uml-host-visible.md` 第 6.1、6.4 节） |
| host-visible 窗口内核直接访问 | 未提供 | 窗口不是 RAM；只有 guest 用户态经 UML TLB 映射；内核直接 `kmap`/`ioremap` 路径未提供（`docs/virtio-uml-host-visible.md` 第 6.4 节） |
| 显示/KMS 消费者 | 已验证（VirGL GLES） | `docs/gui-display-bringup.md` 第 4、6 节；Xorg 使用 `card0`，fb0 为 `virtio_gpudrmfb`。Venus 资源作为 scanout 资源未验证 |

### 2.2 Helper / virglrenderer / Venus

| 能力 | 状态 | 证据 |
| --- | --- | --- |
| Venus、render server、blob、context-init、per-context fence | 已验证 | `uml-gpu/patches/uml-android-venus.patch`；`docs/host-gpu-venus.md`；`docs/virtio-uml-host-visible.md`；helper `build/gui/artifacts/MANIFEST.txt` 记录 `venus=true`、`vulkan-dload=true`、render server |
| host-visible blob 导出（DMABUF/SHM）并交给 guest | 已验证 | `uml-gpu/patches/uml-android-host-visible.patch`；`build/app-shell/android/gpu_device.c:586-640`；`docs/virtio-uml-host-visible.md` 第 5.2 节（16 KiB 资源用 `fd_type=1` DMABUF，多个 Venus 资源用 `fd_type=3` SHM） |
| scanout：show() 的 CPU 回读 | 已验证 | `build/app-shell/android/gpu_device.c:729-762`；`docs/gui-display-bringup.md` 第 10.3 节明确写出“scanout 帧是 helper 通过 transfer_read_iov 读到 mailbox 的” |
| scanout：vrend 资源 dma-buf 导出 | 当前构建不可用（代码审计） | Android 构建 flags 为 `-Dplatforms=egl`（`uml-gpu/build/gui/artifacts/MANIFEST.txt`），virglrenderer 的 `ENABLE_GBM`/`ENABLE_GBM_ALLOCATION` 未启用；`vrend_pipe_resource_export_fd` 只有在 `ENABLE_GBM_ALLOCATION` 下才返回 DMABUF，`vrend_winsys_get_fd_for_texture()` 在未启用 GBM 时返回 `-1`。该结论来自固定版本 virglrenderer 1.3.0（`ca50e008...`）源码审计，不是设备运行失败日志 |
| scanout：Venus 资源 | 未实现 | `show()` 用 `ctx_id=0` 的 `transfer_read_iov`，依赖 vrend pipe resource；Venus context 未提供该回调。Venus compute 通过不等于 Venus scanout 可用；需专门设计与设备验证 |
| dma-buf 导入 host（guest dma-buf → virglrenderer resource） | API 存在；helper 未使用 | `virgl_renderer_resource_import_blob()` 在 virglrenderer 1.3.0 中存在（helper 的 `virgl.h` 目前只绑定 export_blob）；没有从 guest 接收 dma-buf fd 的 virtio 协议路径。UDMABUF/guest-vram 路线已放弃 |
| AHB/EGL/Surface 呈现 | 未实现 | app 的 AHB 代码只在诊断程序；helper 没有 AHB/Surface/EGLImage 输出路径；host 侧 Android EGL 的 AHB 导入能力需实测 |
| Windows/Android WSI | 未实现 | helper 只做 scanout→mailbox；host Vulkan 有 `VK_KHR_swapchain`/`VK_KHR_android_surface`，但 helper 不使用；guest `vkcube` 未重测 |
| fence/sync 导出到 Android | 未实现 | helper scanout 无 Android fence；`virglrenderer` 有 fence callback，但显示 mailbox 只通过 eventfd 通知 |
| 3 参数 / 5 参数屏幕 | 已验证（5 参数 App、3 参数 ADB） | `docs/android-shell-integration.md` 第 5.1、12 节；`docs/gui-display-bringup.md` 第 4.1 节。5 参数与虚拟屏幕共用同一 `show()` |
| 多 process/多 GPU/多 region | 未充分验证 | 仅一个 GPU 的 shmid 1；同步 ack 回调 5 秒；见 `docs/virtio-uml-host-visible.md` 第 6.4、7 节 |

### 2.3 Host Adreno 840 / Vulkan / EGL

| 能力 | 状态 | 证据 |
| --- | --- | --- |
| Vulkan 1.4.295、Adreno 840 | 已验证 | `docs/host-gpu-venus.md` 第 4 节；`docs/virtio-uml-host-visible.md` 第 6.3 节；`docs/project-baseline.md` 第 3 节 |
| `VK_EXT_external_memory_dma_buf` | **有** | `docs/host-gpu-venus.md` 第 4 节；DMA_BUF features `0x6`、`exportFrom=0x200`、`compatible=0x200` |
| `VK_EXT_queue_family_foreign` | **有** | 同上 |
| `VK_ANDROID_external_memory_android_hardware_buffer` | **有** | host Vulkan 有 AHB；`docs/host-gpu-venus.md` 第 4 节；features `0x6` |
| `VK_KHR_external_memory_fd` / external semaphore/fence fd / timeline semaphore | **有** | `docs/host-gpu-venus.md` 第 4 节；`docs/virtio-uml-host-visible.md` 第 6.3 节 |
| `VK_EXT_image_drm_format_modifier` | **缺** | 同上；guest Venus 也不暴露（guest `vk_probe` 报告 0）；Mesa 日志 `supports multi-plane wsi format modifiers: no` |
| `VK_EXT_external_memory_host` | **缺** | 同上；当前 host-visible 方案不使用它 |
| 4 KiB host 页、dma-buf 本体 | **有** | `docs/project-baseline.md` 第 3 节；host-visible compute 已实际使用 dma-buf 和 SHM |
| Host EGL dma-buf import/export、AHB import | **未测** | app 的 AHB 诊断使用 `eglGetNativeClientBufferANDROID`，但没有设备验证记录；helper 使用 EGL（无 GBM），host EGL 扩展列表未采集。需 P0 探针 |
| `udmabuf` host | 正对照成功；UML physmem 失败 | `docs/host-gpu-venus.md` 第 5 节；sealed memfd 前提未集成，路线已停止；`size_limit_mb=64` 对较大 buffer 也是限制 |

### 2.4 App / Android

| 能力 | 状态 | 证据 |
| --- | --- | --- |
| 5 参数共享屏幕 + Venus/host-visible helper | 已验证（当前 App） | `docs/android-shell-integration.md` 第 12 节；`build/app-shell/app/src/Gpu.java`、`Guest.java` |
| App 屏幕消费 Surface | 已验证（CPU 路径） | `docs/android-shell-integration.md` 第 12.3 节；`ScreenActivity.java`；`native.c:304-327` |
| AHardwareBuffer/EGL 基础 API | 仅诊断程序 | `build/app-shell/app/gpu.c:87-166` 的 “Check graphics” 代码；不是 guest scanout，且没有 AHB 设备验证记录 |
| Surface/AHB 直接呈现 | **未实现** | 当前是 memfd → `ANativeWindow_lock` memcpy；没有 AHB/SurfaceControl buffer 队列或 EGL window surface 输出 |
| Binder fd 传递 | **未使用** | 当前 helper 为 App 子进程，fd 由 fork/exec 继承（`Native.spawn`）；GPU/显示没有 Binder 服务。`ParcelFileDescriptor` 仅用于日志/音频等 |
| SELinux untrusted_app | 已验证可运行 helper；直接 vendor 节点访问未测 | `docs/android-shell-integration.md` 第 10.8、12 节；App/helper 运行在 App 的 `untrusted_app` 域，不需要 root。未验证 untrusted_app 打开 `/dev/dma_heap`、`/dev/kgsl` 等直接节点；不应假设可行。root helper/独立 daemon 需要额外策略 |
| App 内核分支 `um-arm64-app-shell` | 已验证启动（fa4240d），未并入 main | `docs/android-shell-integration.md` 第 2、12 节；当前 App 使用该分支；GUI/主内核为 `be0c251` |
| App shell 内核的 `uml_display`/`uml_desktop`/`uml_sound`/`UML_RAM_MEMFD` | 已验证（App 内） | 同上；`git show um-arm64-app-shell:arch/um/drivers/uml_display.c`；Fast 模式与 GPU 模式都由同一 mailbox 协议连接 |
| 3 参数模式 | 已验证（ADB/Android guest） | `docs/gui-display-bringup.md` 第 4.1 节；`docs/android-shell-integration.md` 第 5.1 节 |
| 帧尺寸/格式 | 固定 480×800 RGBA/BGRA | `uml_mailbox.h`：`UML_WIDTH=480`、`UML_HEIGHT=800`；helper `show()` 固定 `UML_WIDTH*4` stride；没有多格式/多分辨率 scanout 路径 |

---

## 3. 缺口与硬阻塞

### 3.1 主要缺口（按阻塞优先级）

**B1. guest scanout 资源 → Android 可呈现对象的桥接缺失（最高优先级）。**

当前 host 有两条可能的“出屏”路线，但都缺一段：

1. **GLES/vrend 路线**：Xorg glamor 画面在 vrend GL 资源里。要直接导出为 dma-buf，Android EGL 构建目前没有 vrend 导出路径（`ENABLE_GBM` 未启用）；要导入 AHB，需要先有 AHB 或把 vrend 资源复制到 AHB。当前唯一可用的是 `transfer_read_iov` CPU 回读。
2. **Venus 路线**：helper 有 Venus blob/dma-buf 导出能力，但当前显示代码不能扫 Venus 资源；而且即使能得到 dma-buf，Android 侧还需要 App 的 EGL/AHB 导入与呈现、fence 和 Surface 生命周期管理。host 缺 image modifier，标准 image/WSI 的 modifier 协商不可用。

**B2. `VK_EXT_image_drm_format_modifier` 缺失。**

影响：

- 无法通过标准 Vulkan 接口查询/创建带 DRM modifier 的 dma-buf image；无法做多平面 WSI modifier 协商。guest Venus 不暴露该扩展，guest WSI 也不能依赖它。
- 对当前已通的 VirGL/GLES scanout 和 host-visible compute **不是**失败原因；它们不依赖该扩展。
- 是否会退化为线性/单平面路径，取决于 Adreno 驱动和 Mesa 的 fallback；当前无设备验证。不能仅凭“host 有 `VK_EXT_external_memory_dma_buf`”就声称 image/scanout 零拷贝可行。
- 由于 host 缺该扩展，guest Venus 的 image/WSI 需要 host Turnip 或 AHB/线性绕行才可能补齐；这两条都未集成。

**B3. `VK_EXT_external_memory_host` 缺失。**

影响的是 guest 指针/物理地址直接导入 host Vulkan（guest-vram、UDMABUF、guest-host 指针共享）。当前 host-visible 方案由 host GPU 分配，再由 helper 导出 fd 给 guest；因此**不需要**该扩展，已知 host-visible compute 可用。它不应被归因于当前的 GUI/WSI 失败，也不应成为恢复 sealed-memfd/UDMABUF 路线的理由。

**B4. Guest dma-buf PRIME import 的语义限制。**

`virtgpu_gem_prime_import()` 在 `has_virgl_3d` 时走通用 `drm_gem_prime_import()`；它不是“把一个 host 分配的 dma-buf 变成 guest Venus 可渲染的 host-visible blob”。因此：
- guest 内部的 PRIME 导入可能可用，但不会自动获得 host 资源；
- 要实现“App 分配 AHB → guest Venus 直接渲染”，需要额外的 host→guest dma-buf 注入协议和 guest external-memory 支持；当前没有。
- PRIME export（guest → dma-buf）有代码路径，但未测试；即使可用，也需要 host 侧导出/呈现桥。

**B5. Helper→App 的呈现与同步协议缺失。**

当前 helper 和 App 之间只有 memfd + eventfd；没有 dma-buf fd 通道，没有 sync_file/dma-fence，也没有 Android Surface/AHB 生命周期。若改成 dma-buf 直通，必须定义：
- fd 如何从 helper 传给 App（继承 socketpair + SCM_RIGHTS，或 Binder 服务）；
- 帧何时可读/可显示（host GPU fence 何时完成）；
- buffer 归还（App 消费完如何通知 helper/guest）；
- Surface 重建/尺寸变化时如何回收 buffer；
- 失败时如何不泄漏 fd 且不破坏 guest。

**B6. AHB/Surface 集成未实现。**

host Vulkan 有 AHB 扩展，App 也可用 AHB（NDK API），但：
- 当前 App 屏幕是 memfd，不是 AHB；
- 当前 helper 没有 AHB 输出/导入路径；
- 没有 `AHardwareBuffer` 从 App 传给 helper 的现有通道；
- 没有证明 AHB 的 format/usage 适合 HWC direct scanout；
- untrusted_app 直接访问 `/dev/dma_heap`、gralloc 节点未验证，不应假设 root helper 方案可以直接落地。

**B7. Venus 输出没有显示路径。**

当前 GUI 用 VirGL/GLES，不依赖 Venus；但项目目标是 Zink over Venus/完整图形。如果未来桌面渲染改成 Venus，现有 `show()` 不可用，必须新建：
- host 侧把 Venus 输出导入 AHB/Android Surface，或
- guest Vulkan WSI 经 guest compositor 输出（需要 WSI+modifier+guest KMS 路径），或
- 把 Venus 结果转成 vrend 可扫描的资源（会引入额外 GPU 拷贝/同步）。
该需求是独立工作项，不能混在“只修 VirGL scanout”里。

**B8. 其他限制。**

- 固定 480×800、单格式：无多分辨率/DPI/旋转零拷贝；App 目前用 SurfaceView 缩放。
- 单个 HOST_VISIBLE region（shmid 1）、单个 GPU；同步 ack 5 秒；OPAQUE fd 被拒。
- guest 内核不能直接 map host-visible 窗口（影响某些内核直接消费 dma-buf 的路径）。
- 7.3.1 virtio-gpu 关机 double-unplug 仍用 unbind workaround；不能把与显示无关的回归混入本工作。
- 当前 App 未 root；将 helper 切到独立 root daemon 会引入 SELinux/权限/升级复杂度，且不是零拷贝的前提（Android EGL/Vulkan API 已经能在 untrusted_app 子进程运行）。

### 3.2 `VK_EXT_image_drm_format_modifier` / image vs buffer 的精确影响

| 需求 | 是否必需 `VK_EXT_image_drm_format_modifier` | 说明 |
| --- | --- | --- |
| Vulkan buffer 外部内存（`VkBuffer` + `VK_EXT_external_memory_dma_buf`/fd） | 不需要 | 仅内存对象；可用于 buffer-only 共享/compute 数据，不直接产生可显示 image |
| Vulkan image 导出/导入 dma-buf（含 WSI） | 标准路径需要；是否可用线性 fallback 取决于驱动 | 缺该扩展就不能查询/声明 modifier；不能假设线性 image 可用。guest 也不暴露该扩展 |
| 当前 VirGL/GLES KMS scanout | 不需要 | helper 用 GL 资源 + `transfer_read_iov`；这不是 Vulkan image 导出 |
| Android AHB 作为 host GPU 渲染目标 | 不一定需要 Vulkan modifier，Host Vulkan 可直接用 AHB external memory | host 有 `VK_ANDROID_external_memory_android_hardware_buffer`；但需要 helper 能创建/导入 AHB 并接入 guest 资源或由 host GPU 拷贝到 AHB。未实现，host EGL/AHB 需探针 |
| 从 guest 直接渲染进 App 的 AHB | 需要 host→guest dma-buf/AHB 注入 | 仅 host 有 AHB 扩展不够；guest Venus 不暴露 AHB，guest PRIME import 也不是这个语义 |
| Android HWC direct scanout | 通常还需要 AHB 格式/modifier 与 HWC 能力匹配 | AHB 可能由 HWC 直接送显示，也可能只经 GPU 合成；不能先验声称一定 direct scanout |

**结论：** 缺 `VK_EXT_image_drm_format_modifier` 阻碍的是标准 Vulkan image/WSI 的 dma-buf 路径，不阻碍 host-visible compute、VkBuffer 外部内存或当前 VirGL scanout。**即使补上该扩展，仍需 B1/B5/B6 的呈现与同步桥。** 不能把“换 host Turnip”当作解决全部问题的方案。

### 3.3 可考虑的绕行路线（均需验证，不预先声称可行）

| 路线 | 能绕开什么 | 不能解决什么 | 现状/证据 |
| --- | --- | --- | --- |
| 线性/单平面 dma-buf | 可能绕开 modifier 协商 | 需驱动/EGL 支持；HWC/AHB 仍可能不接受 | 未测；host EGL 能力未知；需 P0 的线性 image/EGL 探针 |
| host 侧 GPU 拷贝到 AHB | 绕过 guest AHB/guest modifier 问题 | 多一次 GPU 拷贝；仍需 helper 访问源资源并拿到/创建 AHB；AHB 生命周期与 fence 未做 | host Vulkan AHB 扩展存在；无实现、无设备验证；不能算 direct scanout |
| host 侧 dma-buf 导出 + App EGL 导入 + GPU blit | 可能避免 CPU 回读 | 需要 vrend/Venus 导出路径；EGL import/format/modifier；仍是 GPU blit 而非 HWC direct | vrend 导出当前构建不可用；Venus 导出存在但显示未接；host EGL 未测 |
| guest Vulkan WSI（X11 DRI3 / Wayland） | 让 guest 应用按标准 WSI 呈现 | 需要 guest compositor/KMS、modifier/WSI 支持、host 侧 scanout；不是 Android App 直通 | Xorg 已有 DRI3（`docs/gui-display-bringup.md` 第 1 节），但 WSI 未重测；host 缺 modifier |
| host Turnip 作为 Venus host Vulkan ICD | 可能补 image modifier | 需要 Android bionic Turnip 构建；本机 GPU KMD 是 KGSL，`/dev/dri` 是显示控制器；Turnip 不能自动解决 KGSL 与显示桥 | `docs/host-gpu-venus.md` 第 6 节；未构建、未验证 |
| Appine AHB-over-dma-buf | 针对没有 dma-buf 的 host；自定义 DRM kernel | 本机已有 dma-buf；其 guest/custom kernel 不是本项目基线 | `docs/host-gpu-venus.md` 第 6 节；不作为当前路线 |
| sealed-memfd + UDMABUF + guest-vram | 旧 guest-vram 支持方式 | 需要改 UML physmem 为 sealed memfd；host 缺 external_memory_host；按用户决策已放弃 | `docs/host-gpu-venus.md` 第 5、6 节；未集成 |
| 继续用 CPU mailbox | 无需新接口 | 不能满足零拷贝/低 CPU 目标 | 当前基线；作为回退保留 |

### 3.4 不能做的事

- 不能把“host 有 AHB”当成“guest 能渲染进 AHB”；guest Venus 不暴露 AHB，host→guest 注入协议不存在。
- 不能把 `VK_EXT_external_memory_dma_buf` 当成“image scanout 可用”；std 标准 image/WSI 还需要 modifier/格式/布局协商。
- 不能在当前 Android EGL 无 GBM 构建下假设 vrend dma-buf 导出可用；代码路径明确返回无效 fd。
- 不能从“headless Venus compute PASS”推断“Venus scanout/WSI PASS”；两者路径不同。
- 不能在没有设备探针的情况下声称线性 dma-buf 可用，或声称 host EGL/AHB 互操作已经可用。

---

## 4. 分阶段计划

总体原则：

- 默认路径不变（App 现有 5 参数 memfd 屏幕、ADB 3 参数 headless/虚拟屏幕）直到新路径通过完整回归。
- 任何新功能都用环境变量/命令行开关显式启用；保留旧路径回退。
- 不改正在运行设备的 App 数据；P0/P1 的设备测试使用独立目录、独立 rootfs 副本；操作设备前由 lead 确认用户已保存工作。
- **分支约束**：App 当前使用 `um-arm64-app-shell`（`fa4240d`），它是基于 `be0c251` 的 App 外壳分支，含 `uml_display`/`uml_desktop`/`uml_sound`/`UML_RAM_MEMFD`；不要为了本工作重写/覆盖它。内核工作优先从 `um-arm64` 的 `be0c251` 建新特性分支；若 P1/P2 需要 App shell 行为，再单独把 `fa4240d` 的 App 驱动合并到测试分支，保持 App shell 分支可用。host-visible 的 UAPI/transport 语义已经被当前 helper/App 使用，不要破坏兼容性。

### P0 — 能力审计与探针（先做）

**目标**

1. 测清 host 侧真实能力，而不是从驱动版本/扩展字符串推断：
   - Android EGL：`EGL_EXT_image_dma_buf_import`、`EGL_EXT_image_dma_buf_import_modifiers`、`EGL_MESA_image_dma_buf_export`、`EGL_ANDROID_image_native_buffer`、`EGL_ANDROID_get_native_client_buffer`、`EGL_ANDROID_native_fence_sync` 是否 runtime 可用；
   - host Vulkan：`VK_EXT_external_memory_dma_buf` 下的 **VkBuffer** 和 **VkImage** 导出/导入；图像是否能以线性/单平面创建和导出；`VkImage` 的 format/modifier 返回什么；
   - AHB：`AHardwareBuffer_allocate` + `eglGetNativeClientBufferANDROID`/`eglCreateImageKHR` 与 `VK_ANDROID_external_memory_android_hardware_buffer` 的导入、导出、fence 能力；AHB 的 format/usage、stride、是否可被 GL/Vulkan 渲染；
   - host EGL 导出 vrend 的 GL texture 到 dma-buf 是否可行（即使当前构建没启用 GBM，先确认驱动能力，再决定是否改构建/补代码）。
2. 测清 guest 侧：
   - 真实 Xorg（现已有 DRI3）下的 `vkcube --wsi xcb`；确认之前失败是 Xvfb 无 DRI3 还是 guest WSI 本身问题；
   - guest Vulkan `VK_EXT_external_memory_dma_buf` 实际 `vkGetMemoryFdKHR`/导入可用性；
   - guest virtio-gpu PRIME export（host3d blob/普通 GEM）和 import；DRM syncobj/timeline fence；
   - 记录当前 CPU 回读/拷贝路径的基线（帧时间、CPU 占用、帧率），作为后续对比。
3. 形成“image vs buffer、AHB vs EGL、是否需要 host Turnip”的决策证据。

**要新增/使用的具体文件**

- 新增独立探针（建议，不影响现有源）：
  - `uml-gpu/host/host_caps_probe.c`（或等价文件）及构建脚本，输出 EGL/Vulkan/AHB/format/modifier 结果；不要改 `android/gpu_device.c`；
  - `uml-gpu/guest/prime_probe.c`（或 DRM/Vulkan 小测试）及运行脚本；不修改现有 `gles_probe`/`vk_probe` 的默认行为；
  - 可选：扩展 `host/vulkan_probe.c` 只输出更多只读信息（若 lead 允许新增诊断输出）。
- 复用当前基线：`build/gui-artifacts/linux-bionic`、`uml-gpu/build/gui/artifacts/`、`build/app-kernel-artifacts/linux-bionic`、`build/app-shell`；不重建/不覆盖。
- 真实 Xorg WSI 测试使用保留的 `rootfs/armbian/armbian.ext4` 中的 `/usr/bin/vkcube`；不修改 canonical rootfs，不重新生成预注入镜像。

**接口/协议**

- 只读查询和独立测试程序；不改 virtio-gpu UAPI；不改 App/helper 运行参数；不引入 AHB/vendor 节点依赖到生产路径。

**最小测试与验收标准**

- host 探针打印完整的能力/失败原因，并至少完成：
  - VkBuffer DMA_BUF 导出/导入的一个成功或明确错误；
  - VkImage（线性或 driver 支持的方式）导出尝试及结果；
  - AHB 分配到 EGL/Vulkan 导入、GPU 渲染、CPU 读回（验证）的至少一条路径；
  - EGL 扩展 runtime 列表。
- guest 探针证明 PRIME export 是否可用、`vkcube --wsi xcb` 是否通过/具体失败点；不得有 panic、不得破坏当前 GUI/Console。
- 现有 headless Venus compute、GLES、GUI、App 5 参数路径继续 PASS（可由 lead 安排回归）。
- 输出一份结果表（成功/失败/需设备验证），lead 据此决定 P1/P2 主路线。

**回退**

- 探针全部是新文件/独立二进制，不改变生产路径；失败只删除/禁用探针；设备上只写独立测试目录。没有内核/App UAPI 变更。

**离线 vs 设备**

- 离线：写探针、读 Mesa/virglrenderer/Adreno 文档、分析扩展和代码路径、构建；
- 设备：必须运行，因 host EGL/Vulkan/AHB 是 vendor 运行时行为，无法从仓库推断。

**与当前状态冲突**

- 设备在线；本审计未操作设备。P0 设备运行应等 lead 确认用户空闲后另起测试 guest，不能安装 APK 或改 rootfs；不要依赖旧日志目录。

### P1 — Guest dma-buf PRIME export/import

**目标**

- 让 guest 在现有 virtio-gpu 上证明可导出 dma-buf（VIRGL/Venus 资源、blob）并在 guest 内重新导入、用作 GPU/CPU 资源；验证 fence/syncobj 语义。
- 明确 guest 侧 PRIME import 的真实语义与限制，形成“哪些资源可导出、哪些可导入、哪些必须走 host 侧”的结论。
- 不要求本阶段把 guest dma-buf fd 交给 host；当前 virtio-gpu 没有该协议，先验证能导出即可。若要做 host→guest 注入，单列设计/实验，不混入本阶段验收。

**要动的具体源码/配置**

- 首选只加测试：`uml-gpu/guest/prime_probe.c` 或 DRM/Vulkan 测试；不修改内核。
- 如测试暴露 PRIME/export 缺陷，候选修改：
  - `linux-um-arm64/drivers/gpu/drm/virtio/virtgpu_prime.c`（export/import、UUID、blob 路径）；
  - `linux-um-arm64/drivers/gpu/drm/virtio/virtgpu_vram.c`（`virtio_gpu_vram_map_dma_buf`/`dma_map_resource`、映射缓存属性）；
  - 若需要 host-visible blob 的额外标志或导入，`virtgpu_object.c`/`virtgpu_ioctl.c`；
  - 若设备端 fence 有问题，检查 `virtgpu_drv.c` 的 syncobj 与 `virtgpu_submit.c`。
- 不修改 App `build/app-shell`；不改 `uml_display`/`uml_desktop`；不修改 `VIRTIO_GPU_F_HOST_VISIBLE` 既有含义。

**接口/协议**

- DRM `PRIME_HANDLE_TO_FD` / `PRIME_FD_TO_HANDLE`；virtio-gpu blob create/map/unmap；`VIRTGPU_BLOB_FLAG_USE_MAPPABLE`、可选 `USE_CROSS_DEVICE`；
- DRM syncobj/timeline；guest Vulkan `VK_EXT_external_memory_dma_buf` 的 fd export/import（若可用）；
- 不新增 UAPI，除非 P0 证明必须。新增 UAPI 需单独评审和兼容方案。

**最小测试与验收**

- 在 guest 上创建至少一个 Venus/host3d blob 和普通 GEM，导出 dma-buf、mmap/重新导入、读写检查；验证资源不丢失、无内存泄漏；有 fence 时等待/超时行为正确；
- 验证 `virtgpu_gem_prime_import` 当前路径：打印是否得到 host 资源/是否能被 Venus 使用，确认真实限制（不靠猜）；
- 回归：headless Venus compute、GLES probe、GUI 74 项（如当前基线仍可用）、4 CPU、console、关机 unbind、无残留；
- 验收：形成明确的“可导出/可导入/不可导入”矩阵；若需要内核修复，修复后完成上述回归；不得破坏 App 5 参数与 Fast 模式。
- 若 PRIME 测试导致 GPU/驱动不稳定，停止并回退到探针阶段结论，不把赌注押在这一层。

**回退**

- 测试程序独立；内核修改放在独立分支，默认不改动 App shell；任何失败保留原 `be0c251`/`fa4240d` 内核与 helper。设备测试用独立目录/只读 rootfs副本。

**离线 vs 设备**

- 离线：编写/编译测试、内核分支准备、代码审查；
- 设备：PRIME、fence、GPU 同步必须实机。

**注意**

- `virtgpu_gem_prime_import()` 的 `has_virgl_3d` 分支不是 host-visible 资源导入；不要因为 guest 内 import 成功就声称“App 的 AHB 可被 guest 直接用”。
- 不要把 UDMABUF/guest-vram 重新引入；用户已选择标准 HOST_VISIBLE 路线。

### P2 — Host 导入/导出 + fence/sync

**目标**

- 在 host helper 侧建立可用的“资源 → Android 可呈现 buffer”通路，并建立 helper→App 的 fd + fence 协议。第一版可以只做 GPU-only 呈现（不做 HWC direct scanout），把 CPU 回读从路径中移除。
- 候选输出方案按 P0 结果选择：
  - **方案 A（dma-buf + App EGL）**：helper 将 scanout 资源导出为 dma-buf（Venus blob 已有 API；VirGL/vrend 需补导出路径或改变渲染目标），通过继承的 Unix socketpair/SCM_RIGHTS 给 App；App 用 EGL dma-buf import 为 EGLImage，GPU blit 到 `SurfaceView` 的 EGLSurface，`eglSwapBuffers` 呈现。需要 format/modifier/stride/offset 元数据和 fence；如果 host 只能导出 buffer 而不能导出 image，不强行走该方案。
  - **方案 B（AHB sink）**：helper 或其宿主 App 分配/导入 AHB，host GPU 把 scanout 内容拷贝到 AHB；App 用 AHB/SurfaceControl 呈现。适用于无法拿到可扫描 dma-buf 的情况，但多一次 GPU 拷贝；需要明确 AHB 归属和 fd/handle 传递方式。
  - **方案 C（Venus/Vulkan 原生）**：仅在 P0 证明 host 能提供可呈现的 Venus output 且 guest WSI 可用时推进；否则不作为第一版。
- 同步：为 dma-buf 导出/导入提供真实的 fence（sync_file/dma_fence 或 host Vulkan external semaphore/fence），App 在消费前等待；禁止只靠 eventfd 表示 GPU 完成。

**要动的具体源码/配置**

- helper：
  - `uml-gpu/patches/uml-android-dmabuf-display.patch`（新 patch）；
  - `android/gpu_device.c`（scanout 输出分支、fd 传递、fence 回调、资源导出）；
  - `android/virgl.h`（按需加入 `resource_export_blob`、`get_fd_for_texture`、export fence；若走 Venus 还需导出资源/图像接口）；
  - 若必须补 vrend dma-buf 导出，修改 virglrenderer 构建/源码选项（不能只是打开 `ENABLE_GBM` 而没有 GBM；需要 EGL 路径的显式支持或 AHB 方案）；记录在 helper 补丁与 MANIFEST。
- App：
  - `build/app-shell/app/native.c`、`app/src/Native.java`（接收 dma-buf fd、导入 EGL、GPU blit、fence 等待）；
  - `app/src/Gpu.java` / `app/src/Guest.java`（新 helper 参数/环境开关、socketpair/SCM_RIGHTS 通道、兼容旧 5 参数）；
  - `app/src/ScreenActivity.java`（EGLSurface/Surface 生命周期、重建、尺寸变化）；
  - 若 helper 独立进程/Binder：新增 AIDL 和 Service，但这会带来 SELinux/权限设计，作为备选而非默认。
- 内核：默认不需要新改动；如果 dma-buf export/import 或 sync 必须新 UAPI，单独分支评审。不得改变已经工作的 `uml_display` mailbox 协议。

**接口/协议（建议）**

- 新增 helper 环境变量 `UML_GPU_DMABUF_DISPLAY=1`（或等价开关）；默认关闭。
- helper 与 App 通过父子进程继承的 socketpair 交换：
  - App → helper：surface/format/尺寸确认、buffer 归还；
  - helper → App：`SCM_RIGHTS` 的 dma-buf fd + 格式/stride/modifier + sync_file fd（或对应 fence）；
  - 版本化的小型控制消息；不依赖 root 或 Binder 即可先验证。
- 如果最终需要 AHB：明确由 App 分配 AHB 还是 helper 分配；如果 App 分配，如何取得 dma-buf fd（NDK 公开 API 能力需要验证）；如果 helper 分配，如何将 AHB 传递/呈现给 App。不要假设 `AHardwareBuffer_getNativeHandle` 在目标 SDK/设备一定可用。

**最小测试与验收**

- host-only 单元测试：用测试资源导出/导入，校验像素、格式、stride、modifier；验证 fence 后消费、归还、超时；
- guest + helper：在 Xorg/glamor 下显示桌面；验证 (a) 无 `transfer_read_iov` 回读（通过日志/代码路径确认），(b) 画面正确，(c) 无 GPU/fence 错误，(d) App 帧生命周期稳定；
- 性能基线对比：CPU 占用、帧时间、GPU 使用；若方案 B 多一次 GPU 拷贝，单独记录成本；
- 回归：headless Venus compute、GLES、App 5 参数旧路径、Fast 模式、console/4 CPU、无残留；
- 验收：至少一条 host 侧 GPU-only 呈现路径稳定工作；旧路径可切换/回退；无 CPU 帧拷贝（若方案 B 还存在 CPU 控制路径但不拷贝像素）。
- 若 P0 显示 EGL/AHB/vendor 能力不满足，**停止并调整架构**，不要用 CPU 拷贝伪装成零拷贝。

**回退**

- 环境变量默认关闭；旧 helper/旧 APK 仍可用；App 保留 `memfd → ANativeWindow` 路径；新路径失败时自动/手动回退。
- 内核不改默认 UAPI；如果不幸需要改，必须保留旧行为并可切换。

**离线 vs 设备**

- 离线：helper/App 代码、EGL/Vulkan 单元测试、构建、静态检查；
- 设备：Adreno EGL/Vulkan 外部内存、AHB 导入、fence 和 Surface 生命周期必须实机。

**与当前 App shell 内核冲突**

- 本阶段主要是 host/App 工作，不应改 `um-arm64-app-shell` 的显示/输入驱动。若新增内核 UAPI，需先与 `fa4240d` 的 `uml_display`/`uml_desktop` 分离；不能破坏 `uml_display_fd`/`uml_ready_fd`。
- 当前 App 屏幕 5 参数路径已经工作；新路径应在旁路实现，避免影响正在使用的 App。

### P3 — 零拷贝 scanout / WSI

**目标**

- 把 P2 的 GPU-only 路径升级为真正的低开销呈现：
  - 优先尝试 AHB/HWC 可接受的 buffer（如果 AHB 在 P0/P2 被证明可用）；
  - 评估 guest Vulkan WSI（X11 DRI3 或 Wayland）能否在 guest 内完成呈现并由 host 直接显示，还是必须在 host 侧合成；
  - 移除 helper 的 `transfer_read_iov`、mailbox CPU 拷贝和 App CPU memcpy（至少对显式启用的新路径）。
- 明确“zero-copy”的验收口径：是“无 guest→host CPU 拷贝”还是“无任何 GPU 合成 pass”还是“HWC direct scanout”；三者不同，不能混称。

**要动的具体源码/配置**

- helper：scanout 输出、Venus/VirGL 资源导出/导入、WSI/显示后端、fence；可能涉及 virglrenderer 的显示/WSI 或 Venus 资源导出 API；如采用 host Turnip，新增独立 host Vulkan ICD 构建与加载，不替换默认 Adreno Vulkan。
- App：AHB/SurfaceControl 或 EGL/Wayland 呈现；buffer 生命周期；HWC 使用；可能需要在 Android manifest/SELinux/权限层面调整（若引入 root daemon）。
- guest：若走 guest WSI，评估 Xorg DRI3/Wayland compositor、Mesa Venus WSI、guest KMS/PRIME 支持；如需内核修改，按功能分支处理。
- 在未确认 host image modifier/AHB 之前，**不要**把“改 guest Mesa 或换 host Turnip”作为唯一方案；先拿 P0/P2 结果。

**接口/协议**

- 需要明确：
  - guest 渲染目标与 host 显示 buffer 是同一个内存对象还是 GPU 拷贝；
  - 若同一个对象，如何把 host 分配的 AHB/dma-buf 交给 guest（新增 virtio-gpu 资源导入协议、UUID 或 host-visible 扩展现有协议）；
  - 若 GPU 拷贝，在哪个进程/上下文中完成，fence 如何跨进程；
  - Direct HWC 的 AHB format/usage/modifier 要求；
  - WSI 的 surface/swapchain 同步（acquire/release）。

**最小测试与验收**

- 1) `vkcube --wsi xcb` 在真实 Xorg 下通过（如失败，记录失败原因和 Mesa/Vulkan WSI 支持状态）；2) XFCE 桌面画面、输入、多窗口、窗口移动/缩放正常；3) 新路径下无 CPU 回读；4) 帧同步无 tearing 明显问题；5) SurfaceFlinger/HWC 使用情况有证据（dumpsys/日志/性能）；6) 回归全部旧路径。
- 验收必须区分：
  - GPU blit 到 AHB/Surface（无 CPU 拷贝，但多 GPU pass）；
  - 直接 dma-buf scanout（无 guest CPU 拷贝，可能仍经 GPU 合成）；
  - HWC direct scanout（需 AHB 使用和格式满足条件）。
- 若只有 GPU blit 方案，明确它不满足“direct scanout”，但仍可作为性能阶段目标。

**回退**

- P2 的 GPU-only 路径作为回退；P0/P1 的探针保留；最后回退到当前 5 参数 CPU 路径。

**离线 vs 设备**

- 离线：host/guest WSI、显示协议和代码；设备：Xorg/DRI3、Android SurfaceFlinger/HWC、AHB/modifier/fence 全部依赖设备，不能只靠源码推断。

**与当前状态冲突**

- 不能修改正在运行的 App/内核；不能在当前 `um-arm64-app-shell` 上直接叠加破坏 mailbox 的 UAPI；P3 新协议需在独立内核/App 分支验证后，再决定是否并入 app-shell/main。
- 当前 App 没有键盘转发/App 内取证受限；P3 的 WSI 测试应先用 ADB/独立 guest，而不是依赖 App UI。

### P4 — App/AHardwareBuffer 集成

**目标**

- 让最终 App 路径使用 AHB（或经过验证的 dma-buf 方案）完成呈现，同时保留 3 参数 headless/5 参数 memfd 和 Fast 模式。
- 处理 Android 生命周期、权限、SELinux 和用户可见的稳定性。

**要动的具体源码/配置**

- App：
  - `app/src/ScreenActivity.java`：Surface/AHB buffer 队列或 EGLSurface；
  - `app/src/Native.java`、`app/native.c`：AHB 分配/导入/呈现、fence 等待、buffer 管理；
  - `app/src/Gpu.java`、`Guest.java`：helper 输出模式开关、fd 传递、与 `uml_display`/`uml_desktop` 的互斥；
  - 若需要独立 helper 服务：AndroidManifest/Service、Binder/AIDL、SELinux 策略；这属于较大架构变更，应单独决策。
- helper：AHB/EGL 输出、可选 dma-buf fd 传递；不要破坏 3 参数/5 参数兼容。
- 内核：若 host→guest 注入 buffer，需新的 virtio-gpu 资源/UAPI 方案；否则内核不改。
- 配置：不直接打开 `/dev/dma_heap` 或 vendor gralloc 节点作为默认；优先使用 Android 公共 API（AHB NDK、EGL、Surface）。如必须 root/vendor 节点，先做 SELinux 与权限评审。

**接口/协议**

- AHardwareBuffer 分配/使用标志（`GPU_FRAMEBUFFER`/`GPU_SAMPLED_IMAGE`/`COMPOSER_OVERLAY` 等）必须与显示/合成需求匹配；
- 如果 helper 与 App 分离，使用 Binder/AIDL 传递 AHB/ fd；当前 5 参数是继承 fd，没有 Binder。两种模式都要考虑版本兼容；
- 帧回收使用 Android 的 buffer release/fence；不能用单 mailbox 的 `middle/front/back` 代替 AHB buffer 队列（除非证明单 buffer 方案满足延迟/撕裂/回收）。
- 明确 `AHardwareBuffer` 在 480×800/后续分辨率下的 format、stride、usage、rotation。

**最小测试与验收**

- App 在真实 untrusted_app 环境运行；检查 logcat/SELinux denial；
- SurfaceView 重建、切后台/回前台、停止/重启循环、内存/泄漏、热插拔/分辨率变化；
- 与 Fast 模式、旧 5 参数 memfd 模式切换；触摸/音频/网络不回归；
- 验收：P2/P3 选择的路径在 App 内稳定工作；有明确回退；不要求 root 除非 lead 明确接受安全成本；
- 若引入 root daemon/Binder，补充权限模型、SELinux 规则、升级/签名风险测试。

**回退**

- 保留旧 5 参数 memfd 和 Fast 模式；新增模式通过设置/环境变量开关；APK 覆盖安装保留数据；不要破坏现有 root.img。

**离线 vs 设备**

- 离线：App 代码、JNI、AHB API 适配、打包；设备：vendor AHB/SurfaceFlinger/SELinux/生命周期，必须真机。

### 阶段依赖与决策点

```text
P0  ──(host EGL/Vulkan/AHB/linear image 结果)──┐
 │                                            ├─► P2 方案 A/B/C 选择
 ├─(guest PRIME export/import, WSI)───────────┘
 │
 ├─► P1（guest 可导出/可导入边界）
 │
 └─► P2（host 呈现 + fence） ──► P3（direct/WSI 或 GPU blit） ──► P4（App/AHB/SELinux）
```

- 如果 P0 证明 vrend 无法导出、Venus 输出不能直接呈现，P2 的合理第一版就是 **host GPU 拷贝到 AHB**，但必须明确它仍是 GPU 拷贝，不是 direct scanout。
- 如果 P0 证明 host EGL dma-buf/AHB import 不可用，P2 的方案 A 应停止；不要继续为“dma-buf 直通”补内核协议。
- 如果 P0 证明 guest WSI 在真实 Xorg 下失败于 modifier，且 host Turnip 无法在 KGSL 上工作，则应把重点放在 host 侧 AHB/GPU 输出，而不是 guest WSI。
- 如果 lead 要求严格 HWC direct scanout，P0/P2 必须额外验证 AHB usage/format/HWC；仅“GPU blit 到 Surface”不能作为验收。

---

## 5. 建议 lead 立刻做的最小可验证切片

### 切片 1（优先）：host 外部内存 / EGL / AHB 能力探针

- **做什么**：新增独立 host 探针，打印 Android EGL 扩展和 runtime 行为；尝试 VkBuffer 的 DMA_BUF export/import、VkImage（线性或其他可用 tiling）的 DMA_BUF 导出、AHB 的 EGL/Vulkan 导入和渲染/读回、EGL GL texture dma-buf 导出能力。不触碰 helper 生产路径。
- **为什么先做**：
  - 这是决定 P2 走“dma-buf + EGL”“AHB GPU copy”还是“必须 Turnip”的唯一关键未知量；
  - 可以在不动内核/App、不影响当前设备的条件下设计，只需一次短时独立运行；
  - 可以快速验证“缺 image modifier”的实际杀伤范围，避免凭空假设线性路径可行；
  - 如果 host EGL/AHB 这一层不成立，后面任何 guest PRIME/UAPI 工作都可能白做。
- **边界**：不改 `linux-um-arm64`、不改 App、不改 helper 的默认行为；探针二进制和日志独立保存；设备运行需等 lead 安排，不干扰正在使用的 guest。

### 切片 2：guest PRIME 导出 + 真实 Xorg WSI 探针

- **做什么**：用现有 `build/gui-artifacts/linux-bionic` + `uml-gpu/build/gui/artifacts/` 基线，在不修改内核/App 的情况下：
  - 在现有 Xorg（已初始化 DRI3）下运行 `vkcube --wsi xcb`，记录是否仍报 `No DRI3`/WSI modifier 错误；
  - 用独立 guest 探针测试 host3d blob/普通 GEM 的 PRIME export、guest 内 import、syncobj/fence；
  - 顺带记录当前 CPU mailbox 路径的帧时间/CPU 作为基线。
- **为什么紧接**：
  - `docs/vkcube-wsi.md` 的旧失败条件（Xvfb 无 DRI3）已不适用于当前 GUI；不重测就会继续把“显示路径未通”误判为“WSI 永久不可用”；
  - guest 能否导出 dma-buf 是后续所有 host 呈现方案的前置条件；
  - 该切片同样不改 `um-arm64-app-shell` 内核，不影响当前 App。
- **边界**：不启动新的 App 安装、不改 rootfs；使用已有 GUI 基线；若设备只能由用户使用中的 App 占用，则等待 lead 协调后再跑。

> 不建议现在做的：host Turnip/guest Mesa 重建、UDMABUF/guest-vram 复活、Binder/root daemon、修改 `um-arm64-app-shell` 或 App 屏幕协议。这些都应以 P0/P1 结论为前提。

---

## 6. 参考资料、证据清单与假设

### 6.1 事实（有文档/源码依据）

| 事实 | 依据 |
| --- | --- |
| 当前 GUI 显示是 helper 用 `transfer_read_iov` 回读 scanout 后写 mailbox，不是 dma-buf 直通 | `docs/gui-display-bringup.md` 第 10.3 节；`build/app-shell/android/gpu_device.c:729-762` |
| App 屏幕是 memfd 三缓冲 + eventfd；App 用 `ANativeWindow_lock` CPU 拷贝到 Surface | `build/app-shell/app/src/Guest.java`；`build/app-shell/app/src/ScreenActivity.java`；`build/app-shell/app/native.c:304-327`；`docs/android-shell-integration.md` 第 12.3 节 |
| HOST_VISIBLE transport/blob 映射已实现并通过 headless Venus compute | `docs/virtio-uml-host-visible.md` 第 3、5 节；`uml-gpu/patches/uml-android-host-visible.patch` |
| host Vulkan 扩展实况：有 dma-buf/AHB/foreign/queue/fence/timeline；缺 image modifier 与 external memory host | `docs/host-gpu-venus.md` 第 4 节；`docs/virtio-uml-host-visible.md` 第 6.3 节；`docs/project-baseline.md` 第 8 节 |
| guest Venus 不暴露 image modifier/AHB；guest `VK_EXT_external_memory_dma_buf` 与 queue_family_foreign 存在 | `docs/virtio-uml-host-visible.md` 第 6.3 节；`docs/host-gpu-venus.md` 第 4 节；`docs/android-shell-integration.md` 第 12 节相关证据记录 |
| 5 参数 App 路径已在设备验证；3 参数用于 headless/Android guest | `docs/android-shell-integration.md` 第 5.1、12 节 |
| 真实 Xorg 已使用 DRI3/glamor；但 WSI 未重测 | `docs/gui-display-bringup.md` 第 1、10.2 节；`docs/vkcube-wsi.md` 第 7 节 |
| App shell 内核分支 `um-arm64-app-shell`（fa4240d）仍独立于 main | `docs/android-shell-integration.md` 第 2、9 节；`docs/project-baseline.md` |
| App 运行在 untrusted_app；helper 子进程运行在 App 域；当前不要求 root | `docs/android-shell-integration.md` 第 10.8、12 节 |
| App 的 AHB 代码仅用于 Check graphics 诊断 | `build/app-shell/app/gpu.c:87-166`；`build/app-shell/app/src/MainActivity.java` 的 Check graphics 入口 |
| host helper 为 Android EGL（无 GBM）构建 | `uml-gpu/build/gui/artifacts/MANIFEST.txt`：`virglrenderer_platforms=egl`；`uml-gpu/patches/virglrenderer-android-egl.patch` |
| guest 内核含 PRIME/UAPI/同步代码路径 | `linux-um-arm64/drivers/gpu/drm/virtio/virtgpu_prime.c`、`virtgpu_vram.c`、`virtgpu_drv.c`；`config/um-arm64-gpu.config` |
| `VIRTIO_GPU_F_HOST_VISIBLE` 的 guest 窗口不是常驻 RAM，用户态映射依赖 UML TLB/phys_mapping | `docs/virtio-uml-host-visible.md` 第 2.1、6.4 节；`arch/um/drivers/virtio_uml.c`、`kernel/physmem.c` |
| UML physmem 不是 sealed memfd，UDMABUF 绕行已停止 | `docs/host-gpu-venus.md` 第 5、7 节 |

### 6.2 本次审计新增的代码级发现（尚需设备/运行验证的标为假设）

1. **（代码级）当前 Android EGL 构建下，vrend 资源没有 dma-buf 导出路径**：`ENABLE_GBM`/`ENABLE_GBM_ALLOCATION` 未启用时，vrend 导出函数返回无效；这是基于 virglrenderer 1.3.0（pinned `ca50e008...`）源码与构建 flags 的静态结论，不是 adb 运行失败日志。
2. **（代码级）当前 helper 的 `show()` 不适用于 Venus 资源**：`ctx_id=0` 的 transfer path 依赖 vrend pipe resource；Venus context 没有该回调。未对 Venus scanout 做设备测试。
3. **（代码级）`virtgpu_gem_prime_import()` 的 `has_virgl_3d` 分支走通用导入**：不会自动获得 host-visible/blob host 资源；这限制了“guest 直接 import host dma-buf/AHB”的可行性。未做 guest PRIME 设备测试。
4. **（源码级）App 5 参数屏幕没有 AHB/Binder/SurfaceControl**：当前全部是 memfd + 继承 fd + ANativeWindow CPU 拷贝；无 GPU fence 到 Surface。已由源码确认。
5. **（源码级）host 缺 image modifier，guest Venus 也缺**：来自既有 host/guest probe 记录；需要重新确认 P0 时状态是否仍相同（驱动未变则可引用，但建议重测）。

### 6.3 假设 / 未验证项（不得当作已完成能力）

| 假设/未知 | 需要的验证 |
| --- | --- |
| host Vulkan 可在没有 `VK_EXT_image_drm_format_modifier` 时导出某种线性 VkImage dma-buf | P0 host 探针：VkImage tiling/format/feature、vkGetMemoryFdKHR、STRIDE/offset/modifier/lseek |
| host Android EGL 支持 runtime `EGL_MESA_image_dma_buf_export` / AHB import | P0 host EGL probe；不要用扩展字符串代替 runtime 查询 |
| AHB 可作为 host Vulkan/GL 渲染目标（`GPU_FRAMEBUFFER`/`COMPOSER_OVERLAY`） | P0/P2：分配、EGL/Vulkan 导入、GPU 渲染、CPU/GPU 验证、HWC/合成行为 |
| guest PRIME export/import（host3d blob、普通 GEM）可用 | P1 guest probe；含 fence、timeout、无泄漏 |
| 真实 Xorg 下 `vkcube --wsi xcb` 可用 | P0 guest probe；记录 Mesa/Wayland/Xorg 日志 |
| guest PRIME import 可用于其他 host 资源 | P1：验证当前 generic import 路径；不要假设 |
| App 可在不 root 的情况下将 AHB 传给 helper | P4：NDK/API 可行性、fd/handle 传递；否则需 Binder/root daemon 与 SELinux 评审 |
| untrusted_app 可直接访问 `/dev/dma_heap` 或 vendor gralloc 节点 | 未测试；默认假设不可行，优先公共 AHB/EGL API |
| host helper 能在 App 子进程中用 Android EGL/Vulkan 渲染并导出 dma-buf | 现有 helper 能在 untrusted_app 启动；导出/AHB 能力需 P0 |
| 直接 HWC scanout 可接受 guest 生成的格式/modifier | P3：AHB usage/format、HWC/合成行为 |
| host Turnip 可在本机 KGSL/Android 环境提供可用 Vulkan | 未构建、未验证；不可作为当前依赖 |
| 当前 CPU 回读/拷贝开销是主要瓶颈 | 没有完整性能基线；P0/P1 应记录，避免无数据优化 |

### 6.4 参考资料

**主仓库文档（保留）**

- `docs/workspace-baseline.md`：清理后的保留清单与权威路径。
- `docs/gui-display-bringup.md`：GUI 显示阶段（KMS/EDID、Xorg modesetting + glamor on virgl、LightDM/XFCE、帧证据、未完成项）。
- `docs/virtio-uml-host-visible.md`：HOST_VISIBLE 设计、blob 映射、Venus compute、特性缺口审计（尤其第 6.2、6.3、6.4 节）。
- `docs/host-gpu-venus.md`：Venus helper、host Vulkan 扩充实测、UDMABUF/guest-vram 结论、AHB/Turnip 评估（尤其第 4、5、6 节）。
- `docs/host-gpu-virgl.md`：VirGL/GLES 初始基线、3 参数 headless、关机 double-unplug。
- `docs/android-shell-integration.md`：App 外壳、5 参数屏幕、`um-arm64-app-shell`、SELinux、设备验证第 12 节。
- `docs/vkcube-wsi.md`：旧 Xvfb/WSI 失败记录与后续未完成项（需 P0 重测）。
- `docs/gpu-kernel-config.md`：GPU/display/UDMABUF/dma_heap/KMS 配置与构建；内核基线与分支。
- `docs/project-baseline.md`：设备基线、GPU/dma-buf 决策、风险与待验证项。

**当前基线产物（保留）**

- 内核：`build/app-kernel-artifacts/linux-bionic`（App shell，`7.3.1-gfa4240d7fab0`）、`build/gui-artifacts/linux-bionic`（GUI 分支，`7.3.1-gbe0c251786bc`）。
- helper：`uml-gpu/build/gui/artifacts/`（`gpu_device`、`libvirglrenderer.so`、`virgl_render_server`、probe、`MANIFEST.txt`）。
- App：`build/app-shell/`（源码、`build/app-shell/build/app/uml-android.apk`）。
- 相关配置/补丁：`config/um-arm64-gpu.config`、`config/um-arm64-gpu-vt.config`、`config/um-arm64-app-shell.config`；`uml-gpu/patches/uml-android-{venus,host-visible,virtual-screen}.patch`、`patches/virglrenderer-android-egl.patch`。

**内核源码（`linux-um-arm64`）**

- `drivers/gpu/drm/virtio/virtgpu_prime.c`（export/import、dma-buf ops、generic import 分支）；
- `drivers/gpu/drm/virtio/virtgpu_vram.c`（host-visible VRAM、mmap、`virtio_gpu_vram_map_dma_buf`、`dma_map_resource`）；
- `drivers/gpu/drm/virtio/virtgpu_drv.c`（DRIVER_SYNCOBJ*、PRIME ops）、`virtgpu_ioctl.c`（getparam、blob ioctl）、`virtgpu_object.c`（GEM/blob create）；
- `arch/um/drivers/virtio_uml.c`、`arch/um/drivers/vhost_user.h`、`arch/um/include/shared/mem.h`、`arch/um/kernel/physmem.c`（HOST_VISIBLE transport）；
- App shell 分支（`um-arm64-app-shell`）：`arch/um/drivers/uml_display.c`、`uml_desktop.c`、`uml_mailbox.h`。

**Helper/上游（固定版本）**

- helper 上游 `abhishek-raj/uml-android` @ `cdcdfc9ecf186b6cae02a4975e429781590bc15d`；
- virglrenderer 1.3.0 @ `ca50e008863837e094747a69974dde3ae148aeaa`；相关路径：`src/virglrenderer.c`、`src/virgl_resource.c`、`src/vrend/vrend_renderer.c`、`src/vrend/vrend_winsys.c`、`src/venus/vkr_device_memory.c`、`src/venus/vkr_context.c`（以 pinned 源为准，不依赖旧构建目录的存留）。

**App 源码（`build/app-shell`，本地工作树）**

- `app/src/ScreenActivity.java`、`app/src/Guest.java`、`app/src/Gpu.java`、`app/src/Native.java`；
- `app/native.c`、`app/gpu.c`、`app/setup.c`；
- `android/gpu_device.c`、`android/virgl.h`、`android/uml_mailbox.h`、`app/AndroidManifest.xml`。

**历史证据说明**

- 部分旧构建和旧测试日志已按 `docs/workspace-baseline.md` 清理；最终 GUI/App 证据和部分小型历史证据仍保留，但本文不依赖它们继续存在。文中已验证结论以 `docs/` 中已经记录的结果为准；其中 host Vulkan 扩展、App 运行和 Xorg DRI3/glamor 等事实在对应 docs 中有明确记录。若需重跑，应使用当前基线产物重新采集。
- 旧 `docs/vkcube-wsi.md` 的失败条件与当前 GUI 不同（旧环境无 DRI3）；本方案不把它当作当前 WSI 结论。

### 6.5 需要 lead 决策的取舍（已在第 7 节作出选择）

1. **目标口径**：接受“GPU 拷贝到 AHB/EGL，消除 CPU 回读”作为阶段性成果，还是必须做到 HWC direct scanout？两者代价差异很大；前者可能不必补 guest AHB 注入协议。
2. **host 后端**：继续使用 Adreno 专有 Vulkan（缺 image modifier，但 AHB 可用），还是为 `VK_EXT_image_drm_format_modifier` 投入 host Turnip 构建/适配？Turnip 还需评估 KGSL 与 Adreno 在 Android 上的运行条件，且仍不解决显示桥。
3. **App 架构**：保持当前 untrusted_app 子进程 helper + fd 继承，还是引入独立 root daemon + Binder？前者与现有 App 一致、SELinux 成本低；后者可提供跨 App/系统级服务，但涉及权限、SELinux、签名和生命周期设计。
4. **内核/App 分支策略**：先在 `um-arm64` 主线做 P1/P2 所需内核能力，再把 `um-arm64-app-shell` 合并/适配；还是直接在 app-shell 分支上迭代？必须避免破坏当前已验证的 App 启动与 5 参数屏幕。
5. **显示目标**：短期是否继续以 VirGL/GLES 为 GUI 主线（当前已验证），把 Venus 仅用于 compute/未来 WSI，还是要求尽快切换到 Zink/Venus GUI？后者需要 B7 的 Venus 显示路径，不应与当前 scanout 修复混在一起。
6. **设备测试窗口**：设备在线，是否正在使用由 lead 确认；P0 探针需要短暂占用/独立 boot。lead 需要安排用户空闲窗口，并确认不触碰当前 App 数据和 rootfs。

---

## 7. Lead 决策（2027-01-01）

用户要求选择“更彻底、并为后续 Turnip/native context 留路”的方案。本阶段选择：

**以 Android AHB/dma-buf 作为唯一长期呈现目标，按“未来由 guest 直接渲染”设计
呈现协议，分阶段实现。**

### 7.1 具体选择

1. **最终形态**：App 持有 AHB（或等价的 Android buffer queue），helper 与 guest
   （包括未来的 Turnip/native context）直接在同一 dma-buf/AHB 上渲染；帧同步使用
   Android native fence / `sync_file`；App 通过 AHB 队列呈现。最终路径没有
   GPU→CPU 回读，也没有 CPU 帧拷贝。AHB 由 App 分配/持有，导出 dma-buf 后交给
   helper/guest 借用，并负责区分“渲染中”和“可呈现”状态。
2. **过渡步骤**：允许 P2 先做 host GPU blit/拷贝到 AHB，先把 CPU 回读和 CPU 帧
   拷贝从当前路径移除；但 buffer 所有权、fd 传递、fence、尺寸/格式协商、队列
   回收从一开始就按最终直接渲染协议设计。以后把生产者从“helper blit”替换为
   “guest 直接渲染”时，不更换 App 的呈现协议。
3. **HWC direct scanout**：作为 P3 的优化/验收加分项，不作为 P2 的硬前提。它依赖
   HWC、图层、格式/usage、窗口是否全屏等设备条件；我们的目标是不经 CPU 回读、
   可由 HWC 直接扫描或交由 SurfaceFlinger 合成，两种情况都接受。
4. **host 后端**：近期继续使用 Adreno 专有 Vulkan/EGL，P0 先实测 Adreno 的
   AHB/dma-buf import/export；不把 host Turnip 作为近期前置。但协议只使用标准
   AHB/dma-buf/external memory/fence，不依赖 Adreno 私有格式或私有接口，确保
   未来 Turnip 可以作为可替换 backend；若 P0 证明 AHB 路线受限或 native
   context 明确需要 Turnip，再评估推进 Turnip，而不是现在预先重建。
5. **App/helper 架构**：保持 untrusted_app 子进程 helper + 继承 fd
   （socketpair/`SCM_RIGHTS`）；默认不引入 root daemon/Binder。App 负责 AHB 与
   Surface 生命周期，helper 只借用 buffer；这为未来 guest native context 直接
   渲染保留了 host→guest dma-buf 注入接口的位置。
6. **GUI / Venus**：短期内 Xorg/XFCE 继续使用已验证的 VirGL/GLES；Venus 保持
   compute 和未来 WSI/native context 路线，不因为转向 AHB 呈现而删改现有
   host-visible/Venus 工作。呈现协议不绑定 vrend、Venus 或 Turnip 中任何一个。
7. **分支策略**：P0/P1 探针不改内核/App 默认路径。内核侧工作（guest PRIME、
   host→guest dma-buf 导入、fence）在基于 `um-arm64` main 的独立特性分支验证，
   之后再与 `um-arm64-app-shell` 对齐；保持当前 App 的启动、5 参数屏幕、Fast
   模式、输入/音频/网络接口不回归。

### 7.2 直接顺序

1. **P0（优先）**：host EGL/Vulkan/AHB/dma-buf 能力探针，确认 Adreno 上用 AHB 作为
   渲染目标和呈现目标的 runtime 能力；同时做 guest PRIME 与真实 Xorg 下
   `vkcube --wsi xcb` 探针（见第 5 节切片 1/2）。不修改生产路径。
2. **P1**：guest PRIME export/import 与 fence 语义，确定哪些资源可以直接交给 host。
3. **P2**：按 P0/P1 结果实现 AHB 呈现协议和 fence，先允许 GPU blit 作为过渡；
   若 P0/P1 证明 guest 可以直接渲染进 App 的 AHB/dma-buf，则直接走
   guest→AHB 的直接渲染路径。
4. **P3/P4**：HWC direct scanout 验证，以及 App 内 AHB 队列、SELinux/Surface
   生命周期和旧路径回退的最终集成。

### 7.3 不选择的路线

- **只做 GPU 拷贝到 AHB**：可以作为 P2 过渡，但不作为终点，因为它仍多一次 GPU
  拷贝，也不为 guest native context 直接渲染留出路径。
- **把 HWC direct scanout 当硬前提**：Android 合成/HWC 是设备与图层相关的优化，
  不是可移植 API 契约；若把它作为前提，可能阻塞 AHB 呈现协议本身的落地。
- **先做 host Turnip**：Turnip 不解决“guest 输出如何到 Android 可呈现对象”的
  桥，且本机未经构建/验证；它只作为 AHB 能力受限时的后置选项。
- **引入 root daemon/Binder**：当前 untrusted_app 子进程 helper + 继承 fd 已能
  运行 GPU/显示/输入/音频；AHB 呈现不需要 root。若未来系统级共享需要，再单独
  评估 SELinux/权限模型。

该决策不改变现有 App/内核/helper 的生产路径；实际改动仍需等 P0 设备探针结果后
再进入分支和提交。

---

## 8. P0 结果与 P2 首版状态（2027-01-01 更新）

- P0 真机探针已完成，结果与原始日志索引见
  [p0-dmabuf-probe-results.md](p0-dmabuf-probe-results.md)。
  关键结论：EGL 无 dma-buf import/export 但 AHB 通路完整；Vulkan 的 VkBuffer
  dma-buf 可用、VkImage dma-buf 被 image modifier 缺失阻塞；AHB 导入
  EGL/Vulkan 与跨进程传递均可用；真实 Xorg 下 `vkcube --wsi xcb` 已不再是 DRI3
  问题，但画面黑屏，host helper 缺 EGL/GBM dma-buf 导入。
- 按第 7 节决策，P2 首版已实现并真机验证：**App 分配 AHB → helper 用
  `virgl_renderer_resource_import_eglimage` 导入 → `VIRGL_CCMD_BLIT` 将 VirGL
  scanout GPU 拷贝到 AHB → App EGL 呈现**。当前为 opt-in
  `debug.uml.ahb=1`，默认仍是原 memfd 路径；失败自动回退。详见
  [ahb-display-path.md](ahb-display-path.md)。
- 仍未完成：AHB 双/三缓冲与 fence/release 协议、App EGL 呈现改成 HWC direct
  scanout、Venus scanout、AHB helper patch 移植回 `uml-gpu`、性能对比数据。
