# P0 dma-buf / PRIME / AHB 真机探针结果

> 日期：2027-01-01（Asia/Shanghai）
> 范围：host EGL/Vulkan/AHB/dma-buf 运行时能力、guest DRM/PRIME/syncobj、真实
> Xorg 下的 Vulkan `vkcube --wsi xcb`。不修改内核、App、helper 生产路径或默认
> runner 行为。
> 说明：本文只使用本轮实际设备运行和当前仍保留的基线产物；所有原始日志路径见
> 第 8 节。
>
> **后续更新（2027-01-01，lead）：** 本报告第 2.5/7.3 节把“App 进程分配
> AHB → helper 接收并导入”列为待验证；该链路已在随后的 AHB 显示路径中于
> `untrusted_app` 的 App→helper 进程对之间验证通过（`AHB_READY=1`、
> `AHB_BLIT shown=4 fmt=1`、`presentAhb first frame ok`），详见
> [ahb-display-path.md](ahb-display-path.md)。第 8 节的“未提交”状态也已由
> `uml-gpu` 提交 `d5ef3d9` 与主仓库提交 `6beb7fc` 取代。

## 0. 结论摘要

1. **Host EGL 没有 dma-buf image 通路，但 AHB 通路完整可用。** Adreno 840 的
   Android EGL 1.5 没有 `EGL_EXT_image_dma_buf_import`、
   `EGL_EXT_image_dma_buf_import_modifiers`、`EGL_MESA_image_dma_buf_export`；
   但 `EGL_ANDROID_get_native_client_buffer`、`EGL_ANDROID_image_native_buffer`、
   `EGL_ANDROID_native_fence_sync` 都有。AHB 通过 EGLImage 导入 GL、清除/读回、
   以及 `AHardwareBuffer_lock` 均成功。
2. **Host Vulkan 的 dma-buf 能力是“buffer 可以、image 不行”。** `VkBuffer` 用
   `VK_EXT_external_memory_dma_buf` + `VK_KHR_external_memory_fd` 导出/导入并
   完成 GPU fill/copy 读回；`VkImage` 在 `VK_EXT_image_drm_format_modifier` 缺失
   的情况下，RGBA8/BGRA8 的 OPTIMAL/LINEAR 格式查询都返回
   `VK_ERROR_FORMAT_NOT_SUPPORTED`（-11），没有可导出的 image。
3. **Host Vulkan AHB 导入是完整可用的。** AHB 导入 VkImage、AHB 导入 VkBuffer
   都完成了创建、绑定、GPU clear/fill、GPU 读回和 CPU lock 读回。这为
   “App 分配 AHB、helper 作为 GPU 渲染目标”的 P2 过渡提供了直接证据。
4. **AHB 跨进程传递在当前 NDK 有公开 API，且在 root shell 实测通过。**
   NDK r30 公开头文件提供 `AHardwareBuffer_sendHandleToUnixSocket` /
   `AHardwareBuffer_recvHandleFromUnixSocket`；没有公开的
   `AHardwareBuffer_getNativeHandle`。fork + socketpair 测试成功。但该测试是
   root/KSU 域，不是 `untrusted_app`；App→helper 的 AHB 传递仍需在 App 上下文
   验证。
5. **Guest PRIME 的 guest 侧导出/导入成立，但不能直接等同于 host 可呈现。**
   dumb GEM、virtgpu 3D resource、以及 guest 侧创建的 host3d blob GEM 都能
   `PRIME_HANDLE_TO_FD` 导出、`DMA_BUF_IOCTL_SYNC`、`PRIME_FD_TO_HANDLE` 导入；
   dumb 缓冲还做了内容共享读回（mismatches=0，双向写入可见）。但导出的 dma-buf
   是 guest virtio-gpu 的 GEM/shmem 对象；host helper 没有消费它的路径。
6. **真实 Xorg 下的 `vkcube --wsi xcb` 已经能完成，不再是 DRI3/Xvfb 问题，但
   画面是黑的。** 以 uml 用户运行时，Xorg 日志确认 DRI3/Present 都已初始化；
   在使用 udev 等价权限（`/dev/dri` 节点 `root:video`/`root:render` 0660）后，
   `vkcube` rc=0，Venus 走 `prime_blit=1`，但 host helper 报
   `vrend_renderer_pipe_resource_set_type: no EGL/GBM support`，Xorg 的 vrend
   context 报 `PIPE_RESOURCE_SET_TYPE` 错误，随后 82 次
   `Guest command 207 failed: 1205`（SUBMIT_3D）。窗口已创建但客户区为黑色。
   真正的阻塞点是 host EGL/GBM 无法导入客户端 dma-buf，不是 DRI3 或 modifier
   协商。
7. **现有 `--gui` 回归保持通过。** 启用新选项的两次运行都是 81 PASS / 0 FAIL；
   其中原 74 项检查完全保留并全部通过，新增 7 项只在 opt-in 选项下出现。
8. **建议 P2 先走 host AHB GPU blit 过渡，不要押注 EGL dma-buf。** 直接
   guest→AHB 目前缺 host 侧 image dma-buf 导入（EGL 和 Vulkan 都缺），而
   host-visible Venus 输出到 AHB 的桥也尚未实现。先把 App AHB 作为 helper 的
   Vulkan/EGL 渲染目标、GPU blit 当前 scanout，能立即移除 CPU 回读和 CPU 帧
   拷贝；协议从一开始按 guest 直接渲染设计。未来 guest 直接渲染需要
   host→guest dma-buf/AHB 注入接口和 host AHB-aware 后端。

## 1. 环境、基线与命令

### 1.1 基线与设备

| 项 | 值 |
| --- | --- |
| 设备 | `2605EPN8EC`，Android 17（SDK 37），ARM64，KernelSU root |
| ADB | `/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe`，serial `595c95a1` |
| rootfs | `/data/local/tmp/armbian.ext4`，从 `rootfs/armbian/armbian.ext4` 推送；设备侧 SHA256 校验为 `4d1d728d3a05968d2a04e0a7a5a82df5f1d365589e12af10abd70bed2014f9fa` |
| GUI 内核 | `build/gui-artifacts/linux-bionic`，SHA256 `3fed5c11aa355ae5046a7fc96976ef4ae1ca1f6f829fff7f4733bfd67af768be`，`7.3.1-gbe0c251786bc` |
| helper | `uml-gpu/build/gui/artifacts/`：`gpu_device` `b54f6078...`、`libvirglrenderer.so` `5489b7c2...`、`virgl_render_server` `ef9d8dcd...` |
| 保留的基线目录 | 未覆盖 `build/gui/artifacts/`、`build/device-test-gui-final/`、`build/app-shell-device/` |
| App/内核 | 未修改、未重装、未启动 App；未修改 `build/app-shell`、内核或 APK |

### 1.2 构建与运行命令

Host 探针（NDK r30，`aarch64-linux-android29`，链接 `-lEGL -lGLESv2 -lvulkan -landroid`）：

```sh
cd /home/ltg/linuxonandroid/uml-gpu
./scripts/build-host-caps-probe.sh
# 产物：build/p0-host-probe/caps_probe
ADB='/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe'
"$ADB" -s 595c95a1 shell 'mkdir -p /data/local/tmp/p0-host-probe'
"$ADB" -s 595c95a1 push build/p0-host-probe/caps_probe /data/local/tmp/p0-host-probe/caps_probe
"$ADB" -s 595c95a1 shell 'cd /data/local/tmp/p0-host-probe && ./caps_probe' \
  > build/p0-host-probe/run/caps_probe.stdout \
  2> build/p0-host-probe/run/caps_probe.stderr
```

Guest 探针（交叉编译，无新 guest 包，使用 kernel UAPI 头）：

```sh
cd /home/ltg/linuxonandroid/uml-gpu
./scripts/build-prime-probe.sh
# 产物：build/p0-probes/prime_probe
```

合并运行（GUI + PRIME + 真实 Xorg vkcube）：

```sh
cd /home/ltg/linuxonandroid/uml-gpu
ART="$PWD/build/gui/artifacts" \
ADB='/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe' \
  ./scripts/run-device-virgl-test.sh --gui --prime-probe --gui-vkcube \
  --serial 595c95a1 \
  --kernel "$PWD/../build/gui-artifacts/linux-bionic" \
  --dir /data/local/tmp/p0-uml-gpu2 \
  --logdir "$PWD/build/device-test-p0-run2" --timeout 420
```

仅 PRIME + host-visible Venus（用于最终 PRIME/syncobj 矩阵）：

```sh
ART="$PWD/build/gui/artifacts" \
ADB='/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe' \
  ./scripts/run-device-virgl-test.sh --prime-probe --host-visible \
  --serial 595c95a1 \
  --kernel "$PWD/../build/gui-artifacts/linux-bionic" \
  --dir /data/local/tmp/p0-prime \
  --logdir "$PWD/build/device-test-p0-prime" --timeout 180
```

原有 GUI 基线命令没有改变；上面的 `--prime-probe` 和 `--gui-vkcube` 都是新增
opt-in 选项，默认关闭。

### 1.3 新增 opt-in 行为

- `--prime-probe`：推送并运行 `prime_probe`。默认二进制为
  `build/p0-probes/prime_probe`；可用 `--prime-probe-bin PATH` 覆盖。新增
  guest 内核参数 `uml_gpu_prime_probe=1`，新检查只在启用时生效。
- `--gui-vkcube` / `--gui-vkcube-wsi WSI`：在真实 LightDM/Xorg/XFCE 会话中、以
  `uml` 用户运行 `vkcube --wsi <WSI> --c 10 --suppress_popups`，设置
  `VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json`。默认 WSI 为
  `xcb`，隐含 `--gui`。新增 guest 内核参数 `uml_gpu_gui_vkcube=<wsi>`。
  新检查只验证“尝试已执行并记录 rc”，不要求 rc=0，也不混入旧 `--vkcube` 判据。
- 为了在 `--gui` 的 `/um-init`（无 udev）测试会话中让 `uml` 用户能打开
  `/dev/dri/renderD128`，新选项会记录权限并用 **test-only** 的
  `chgrp video/chmod 660 card0`、`chgrp render/chmod 660 renderD128` 模拟
  Armbian udev 规则；rootfs 本身只读、不改变。原 `--gui` 不启用该步骤。

## 2. Host 侧实测

Host 探针在 root shell（`u:r:ksu:s0`）运行，UID=0。最终二进制 SHA256：
`cd2e4c3287f2900012dbb661c117c6cdd0afa767ab75e1fc08c28216698cab02`。
完整 stdout 见 `uml-gpu/build/p0-host-probe/run/caps_probe.stdout`，stderr 为空。

### 2.1 EGL / GLES

| 项 | 实测 |
| --- | --- |
| EGL | `EGL_VERSION=1.5 Android META-EGL`，vendor `Android` |
| GLES context | 成功创建 ES 3.2 context（`OpenGL ES 3.2 V@0842.44.1`，Adreno 840） |
| `EGL_EXT_image_dma_buf_import` | **0** |
| `EGL_EXT_image_dma_buf_import_modifiers` | **0** |
| `EGL_MESA_image_dma_buf_export` | **0**（`eglGetProcAddress` 两个 MESA 导出函数均为 NULL） |
| `EGL_ANDROID_image_native_buffer` | **1** |
| `EGL_ANDROID_get_native_client_buffer` | **1**（运行时非 NULL） |
| `EGL_ANDROID_native_fence_sync` | **1**；运行时 `eglCreateSyncKHR` + `eglDupNativeFenceFDANDROID` 成功（fd=8） |
| `EGL_KHR_gl_texture_2D_image` | **1**（但无 MESA 导出，所以没有走 EGL→dma-buf 导出） |
| `GL_EXT_memory_object` / `GL_EXT_memory_object_fd` | **1 / 1**（只记录存在性，未做运行时导入） |
| `GL_EXT_semaphore` / `GL_EXT_semaphore_fd` | **0 / 0** |

结论：Adreno EGL 只能通过 AHB/Android native buffer 桥接，不能通过 EGL dma-buf
image 桥接。`EGL_ANDROID_native_fence_sync` 可用，后续跨进程 fence 应优先使用
native fence/`sync_file`。

### 2.2 AHB 分配与 EGL 导入

`AHardwareBuffer_allocate` / `AHardwareBuffer_isSupported` 对以下组合全部成功：

| AHB label | format | usage | EGLImage 导入 | GL FBO / clear 读回 |
| --- | --- | --- | --- | --- |
| `gpu_only` | RGBA8 | `GPU_FRAMEBUFFER \| GPU_SAMPLED_IMAGE` | 成功 | FBO complete，`0x40,0x80,0xbf,0xff` |
| `gpu_overlay` | RGBA8 | 上述 + `COMPOSER_OVERLAY` | 成功 | 同上 |
| `gpu_cpu` | RGBA8 | 上述 + `CPU_READ_OFTEN \| CPU_WRITE_OFTEN` | 成功 | 同上；`AHardwareBuffer_lock` 读回一致 |
| `cpu_only` | RGBA8 | `CPU_READ_OFTEN \| CPU_WRITE_OFTEN` | 成功 | 仍能被 GL 读写（驱动特定行为，不要依赖） |

- `eglGetNativeClientBufferANDROID` + `eglCreateImageKHR(EGL_NATIVE_BUFFER_ANDROID)`
  在四个组合都成功，`glEGLImageTargetTexture2DOES` 无 GL 错误。
- `gpu_cpu` 的 `AHardwareBuffer_lock` 读回像素与 GL clear 一致。
- `AHardwareBuffer_describe` 显示 `stride=64`、`usage=0x...`；格式化输出见原始日志。

### 2.3 AHB 跨进程

NDK r30 公开头文件提供：

- `AHardwareBuffer_sendHandleToUnixSocket`（API 26+）
- `AHardwareBuffer_recvHandleFromUnixSocket`（API 26+）
- 没有公开的 `AHardwareBuffer_getNativeHandle`（整个 NDK r30 sysroot 头文件中未找到）。

运行时测试（AHB 4096 B BLOB，父进程锁定写 `0xa5a5c3c3`，socketpair + fork，子进程
用 `recvHandleFromUnixSocket` 接收）：

```text
AHB_XPROC_PARENT_SEND rc=0 errno=0(ok)
AHB_XPROC_CHILD_RECV rc=0 width=4096 height=1 layers=1 format=0x21 usage=0x33 stride=4096 lock_rc=0 value=0xa5a5c3c3
AHB_XPROC_CHILD_STATUS exited=1 exit_code=0 signaled=0 signal=0
```

结论：公开 NDK API 已覆盖 App→helper 的 AHB 传递，不需要 `getNativeHandle`。
**限制**：这是 root/KSU 域；尚未在 `untrusted_app` 的 App/helper 进程对之间验证
SELinux/SCM_RIGHTS 行为。

### 2.4 Vulkan

设备：`Adreno (TM) 840`，Vulkan 1.4.295（loader 1.4.0），190 个 device extensions。

| 扩展 | 状态 |
| --- | --- |
| `VK_KHR_external_memory` / `_fd` | 有 |
| `VK_EXT_external_memory_dma_buf` | 有 |
| `VK_KHR_external_semaphore` / `_fd` | 有 |
| `VK_KHR_external_fence` / `_fd` | 有 |
| `VK_ANDROID_external_memory_android_hardware_buffer` | 有 |
| `VK_KHR_timeline_semaphore` | 有（feature `timelineSemaphore=1`） |
| `VK_EXT_image_drm_format_modifier` | **缺** |
| `VK_EXT_external_memory_host` | 缺 |
| `VK_EXT_queue_family_foreign` | 有 |

External buffer 能力（`TRANSFER_SRC|TRANSFER_DST`）：

| handle type | features | exportFrom | compatible |
| --- | --- | --- | --- |
| `OPAQUE_FD` | `0x7` | `0x1` | `0x1` |
| `DMA_BUF` | `0x6` | `0x200` | `0x200` |
| `AHARDWAREBUFFER` | `0x6` | `0x400` | `0x400` |

#### 2.4.1 VkBuffer dma-buf（通过）

- 创建 exportable `VkBuffer`（21684 B memory requirement / fd fstat 24576 B），
  `vkGetMemoryFdKHR` 成功；
- 用 `VkImportMemoryFdInfoKHR` 导入为第二个 `VkBuffer`，`vkCmdFillBuffer`
  0xff804020，再 `vkCmdCopyBuffer` 到 host-visible staging；
- 读回结果 `0xff804020`，与写入一致；首像素 `0x20,0x40,0x80,0xff`。

#### 2.4.2 VkImage dma-buf（失败点）

- `VK_EXT_image_drm_format_modifier=0`；
- `vkGetPhysicalDeviceImageFormatProperties2` 查询
  `VK_FORMAT_R8G8B8A8_UNORM`/`VK_FORMAT_B8G8R8A8_UNORM`，tiling OPTIMAL 和
  LINEAR，`DMA_BUF` handle type：全部返回 **`-11`（VK_ERROR_FORMAT_NOT_SUPPORTED）**，
  `externalMemoryFeatures=0`；
- 因此没有可导出的 VkImage，VkImage dma-buf 路径直接不可用。
- 这是 host 侧不能直接导入 guest PRIME dma-buf image 的核心原因之一。

#### 2.4.3 AHB → VkImage（通过）

- AHB RGBA8 64×64，usage `GPU_FRAMEBUFFER|GPU_SAMPLED_IMAGE|CPU_READ|CPU_WRITE`；
- `vkGetAndroidHardwareBufferPropertiesANDROID`：
  `allocationSize=16384`、`memoryTypeBits=0x12`、`format=37`、
  `externalFormat=0x1c`、`formatFeatures=0x800ffd83`；
- `vkCreateImage`（AHB handle type、VK_IMAGE_TILING_OPTIMAL）成功；memory
  requirements `dedicated=1/1`；`vkAllocateMemory` + `vkBindImageMemory` 成功；
- GPU 端 `vkCmdClearColorImage` 清除到 `(0.25,0.5,0.75,1)`，`vkCmdCopyImageToBuffer`
  读回 `0x40,0x80,0xbf,0xff`；
- `AHardwareBuffer_lock` CPU 读回也为 `0x40,0x80,0xbf,0xff`。

#### 2.4.4 AHB → VkBuffer（通过）

- AHB BLOB 4096 B，usage `GPU_DATA_BUFFER|CPU_READ_OFTEN|CPU_WRITE_OFTEN`；
- `vkGetAndroidHardwareBufferPropertiesANDROID`：`allocationSize=4096`、
  `memoryTypeBits=0x12`；
- 创建 external buffer（AHB handle type）、导入内存、绑定均成功；
- GPU `vkCmdFillBuffer(0xdeadbeef)` 后复制到 staging 读回 `0xdeadbeef`；
- `AHardwareBuffer_lock` CPU 读回首字节 `0xef,0xbe,0xad,0xde`（小端）。

#### 2.4.5 External semaphore / fence / timeline

| 能力 | 结果 |
| --- | --- |
| Semaphore `OPAQUE_FD` | features `0x0`；运行时导出返回 `VK_ERROR_INVALID_EXTERNAL_HANDLE`（`-1000072003`） |
| Semaphore `SYNC_FD` | features `0x3`；运行时 signal → export → import → wait 全部成功 |
| Fence `OPAQUE_FD` | features `0x0`；运行时导出返回 `VK_ERROR_INVALID_EXTERNAL_HANDLE` |
| Fence `SYNC_FD` | features `0x3`；运行时 signal → export → import → wait 全部成功 |
| Timeline external semaphore | `OPAQUE_FD` 和 `SYNC_FD` 的 external properties 都为 `0x0`；没有外部 timeline semaphore 能力 |

结论：跨进程同步应使用 `SYNC_FD`/`sync_file`（或 Android native fence）；不要
设计为基于 OPAQUE_FD/外部 timeline semaphore 的协议。Vulkan timeline
semaphore 本身可用（feature=1），但不能通过 external fd 共享。

### 2.5 Host 侧失败点与 App 上下文限制

**明确失败点：**

- EGL：`EGL_EXT_image_dma_buf_import=0`、`EGL_EXT_image_dma_buf_import_modifiers=0`、
  `EGL_MESA_image_dma_buf_export=0`；
- Vulkan image：`VK_EXT_image_drm_format_modifier=0`，dma-buf image 查询 `-11`；
- Vulkan semaphore/fence：`OPAQUE_FD` 不可用（`-1000072003`），只有 `SYNC_FD`；
- External timeline semaphore：capability 为 0。

**App 上下文限制：**

- 本探针运行在 root shell（KSU 域），不是 `untrusted_app`；驱动能力已测，但不等于
  App 进程权限/SELinux 下一定相同。
- 现有 App 的 Check graphics 诊断（`build/app-shell/app/gpu.c`，由
  `Check.graphics` 通过 `Native.spawn` 启动 `libuml-gpu.so` 子进程）已经在
  untrusted_app 子进程里覆盖了：
  - `AHardwareBuffer_allocate`（`CPU_READ_OFTEN`、`GPU_FRAMEBUFFER|GPU_SAMPLED_IMAGE`、
    `COMPOSER_OVERLAY`）；
  - `eglGetNativeClientBufferANDROID` + `eglCreateImageKHR(EGL_NATIVE_BUFFER_ANDROID)`；
  - `virgl.resource_import_eglimage`，把 AHB 变成 vrend 资源；
  - 通过 `AHardwareBuffer_lock` 做 CPU 读回校验。
- 但 Check graphics 的 AHB 是在 **check 子进程内部分配**的，不是 Java App 进程
  分配后传给 helper；它也没有覆盖：
  - App 进程分配 AHB → helper 进程接收（跨进程句柄传递）；
  - App/helper 的 Vulkan AHB 导入（`VK_ANDROID_external_memory_android_hardware_buffer`）；
  - 用 AHB 作为显示/呈现目标时的 fence、队列生命周期和 Surface 集成。
- 因此矩阵应分为：
  - **驱动能力已测**：Host EGL/AHB/Vulkan 根 shell 实测（本文第 2 节）；
  - **App 上下文已有部分覆盖**：App 自带 Check graphics 的 AHB+EGL+VirGL；
  - **仍待 App 上下文验证**：App→helper 的 AHB SCM_RIGHTS 传递、helper Vulkan
    AHB 导入、显示呈现链路。

## 3. Guest PRIME/DRM 实测

最终 guest 探针二进制 SHA256：
`1fcc14ea3ce852e1fa0942ca5c8f70146053872f243ebcb633e5be702572f275`。
在 7.3.1-gbe0c251786bc guest、root shell 下运行，rootfs 只读。完整输出见
`uml-gpu/build/device-test-p0-prime/prime_probe.out`。

### 3.1 矩阵

| 测试 | 结果 |
| --- | --- |
| 打开 `/dev/dri/card0` / `renderD128` | 都成功（fd=3/4） |
| `DRM_CAP_DUMB_BUFFER` / `PRIME` | `0x1` / `0x3`（import + export） |
| `DRM_CAP_SYNCOBJ` / `SYNCOBJ_TIMELINE` | `0x1` / `0x1` |
| `VIRTGPU_PARAM_3D_FEATURES` | 1 |
| `VIRTGPU_PARAM_RESOURCE_BLOB` | 1 |
| `VIRTGPU_PARAM_HOST_VISIBLE` | 1 |
| `VIRTGPU_PARAM_CROSS_DEVICE` | 1 |
| `VIRTGPU_PARAM_CONTEXT_INIT` | 1 |
| `VIRTGPU_PARAM_SUPPORTED_CAPSET_IDs` | `0x16`（capset 1、2、4） |
| `VIRTGPU_PARAM_BLOB_ALIGNMENT` | `-ENOENT`（kernel 报 `-blob_alignment`） |
| Capsets | id 1/2/4 可查询；id 3/5/6/7 返回 `EINVAL` |
| Dumb GEM | 创建 64×64 RGBA（pitch=256，size=16384）成功；mmap 可读写 |
| Dumb PRIME export | 成功，fd fstat size=16384，`exp_name: virtio_gpu`，`DMA_BUF_IOCTL_SYNC` START/END 成功 |
| Dumb PRIME import | 成功；同设备导入返回已有 handle（DRM prime handle cache，`same_as_exported=1`） |
| Dumb 内容验证 | 4096 words 读回 mismatches=0；通过导入映射写 `0xCAFEBABE`，原映射读回一致 |
| virtgpu 3D resource | `RESOURCE_CREATE` 成功（res_handle=16，size=4096）；PRIME export/import 成功（同 handle） |
| host3d blob（HOST3D） | guest `CREATE_BLOB` rc=0、`RESOURCE_INFO` size=4096、PRIME export/import 成功；`VIRTGPU_MAP` 成功，但 guest `mmap` 失败 `EINVAL` |
| host3d blob（HOST3D+CROSS_DEVICE） | guest 侧同上；`mmap` 也 `EINVAL` |
| host3d blob（HOST3D_GUEST+MAPPABLE） | guest 侧 PRIME 成功；`mmap` 成功，首 4 字节为 0 |
| syncobj 二元 | create、handle→fd、fd→handle、signal、wait 全部成功 |
| syncobj sync_file | signaled syncobj 导出 sync_file、创建目标 syncobj、`IMPORT_SYNC_FILE`、wait 全部成功 |
| syncobj timeline | 创建、`TIMELINE_SIGNAL point=1`、`TIMELINE_WAIT` 成功 |
| renderD128 GETPARAM 3D_FEATURES | 1 |

### 3.2 Host3D blob 与 helper 侧真实响应

Guest `DRM_IOCTL_VIRTGPU_RESOURCE_CREATE_BLOB` 的 rc=0 **不能证明 host helper 创建了
blob**。同一 run 的 helper 日志（`build/device-test-p0-prime/helper.log`）显示：

```text
Guest command 10c failed: 1200
Guest command 10c failed: 1200
Guest command 10b failed: 1203
Guest command 10c failed: 1200
```

- `0x10c` = `VIRTIO_GPU_CMD_RESOURCE_CREATE_BLOB`，`0x1200` =
  `VIRTIO_GPU_RESP_ERR_UNSPEC`；
- `0x10b` = `VIRTIO_GPU_CMD_RESOURCE_ASSIGN_UUID`，`0x1203` =
  `VIRTIO_GPU_RESP_ERR_INVALID_RESOURCE_ID`。

这三次 CREATE_BLOB 失败对应 prime_probe 的三个 HOST3D blob 尝试（guest 侧隐式创建
的是 VirGL context，不是 Venus context；host `virgl_renderer_resource_create_blob`
需要支持 blob 的 context）。因此：

- guest 侧的 3D blob GEM 和 PRIME 导出/导入成立；
- 但 host 侧没有对应的 blob 对象；这些 blob 的 guest PRIME 结果不代表 host 上存在
  可用的 host3d/Venus 资源；
- 同一 run 的 `vk_compute_probe`（Venus host-visible 路径）是成功的：
  `VK_COMPUTE_DEVICE_NAME=Virtio-GPU Venus (Adreno (TM) 840)`、
  `VK_COMPUTE_MISMATCHES=0`、`VK_COMPUTE_OK=1`，helper 日志有 9 条
  `HOST_VISIBLE_MAP`。也就是说，**host-visible Venus blob 需要 Venus context，
  已经被现有 compute 路径验证；prime_probe 用隐式 VirGL context 创建的 HOST3D
  blob 不是这条路径。**

### 3.3 边界结论

- Guest PRIME export 得到的 fd 是 guest virtio-gpu GEM 的 dma-buf（fdinfo 中
  `exp_name: virtio_gpu`，由 guest shmem 支撑）。它可以在同一 guest 内
  import/mmap/读写，但本轮没有任何 host 侧消费者导入它。
- Host helper 目前没有“把 guest PRIME dma-buf 直接变成 Android 可呈现对象”的
  路径；host EGL 无 dma-buf import/export，host Vulkan 的 image dma-buf 也不可用。
- 因此 **guest PRIME export/import 是 P1 的 guest 侧前提能力，但不是 P0 的 host
  呈现答案**。host 呈现必须依赖 AHB（或未来新增的 host AHB/dma-buf 注入接口）。
- 未来若要让 guest 直接渲染到 AHB/dma-buf，需要：
  - host→guest 的 dma-buf/AHB 注入（guest 侧 PRIME 只解决“能导入任意 dma-buf”，
    但当前没有把 host 的 AHB/dma-buf 送进 guest 的通道）；
  - host 侧 AHB-aware 后端（目前 host 只能通过 EGL native buffer 或 Vulkan AHB
    导入 AHB）；
  - 以及显式的 fence/sync_file 生命周期协议。

### 3.4 Guest Vulkan（Venus）扩展与未测项

同一 run 的 guest `vk_probe.out`（`build/device-test-p0-prime/vk_probe.out`）显示：

| Guest Venus 扩展 | 状态 |
| --- | --- |
| `VK_EXT_external_memory_dma_buf` | 1 |
| `VK_KHR_external_memory_fd` | 1 |
| `VK_EXT_image_drm_format_modifier` | **0** |
| `VK_ANDROID_external_memory_android_hardware_buffer` | **0** |
| `VK_KHR_external_semaphore_fd` / `_fence_fd` | 1 / 1 |
| `VK_KHR_timeline_semaphore` | 1 |

- Guest Vulkan 在扩展层面可以走 dma-buf external memory（无 modifier、无 AHB），
  但本轮 **没有**在 `vk_probe.c` 里做 `VK_EXT_external_memory_dma_buf` 的运行时
  fd 导出/导入；这是 P1 的未测项。本轮 guest 侧 fd 证据只来自 DRM PRIME。
- Guest Venus 不暴露 `VK_EXT_image_drm_format_modifier` 和
  `VK_ANDROID_external_memory_android_hardware_buffer`；因此“guest Vulkan 直接
  渲染到 App AHB”没有现成 API 路径，guest 侧只能接受 dma-buf（且要宿主提供）。
- 这与 host 侧结论一致：host Vulkan 不能导入 dma-buf image、host EGL 不能导入
  dma-buf，guest 也没有 AHB 导入扩展。两端之间的 dma-buf/AHB 桥需要新设计。

## 4. 真实 Xorg 下的 vkcube WSI

### 4.1 仅以 uml 用户运行（测试会话无 udev）

第一次 `--gui --prime-probe --gui-vkcube` 运行（`build/device-test-p0/`）中：

- Xorg 日志确认 **DRI3 和 Present 都已初始化**，glamor 使用
  `virgl (Adreno (TM) 840)`，初始模式 480x800；
- `/dev/dri/card0`、`/dev/dri/renderD128` 由 `/um-init` 环境创建为
  `root:root 0600`，`uml` 用户（uid 1000）打不开；
- vkcube rc=134，stderr：

```text
MESA-VIRTIO: debug: failed to open /dev/dri/renderD128
[Vulkan Loader] ERROR:          setup_loader_term_phys_devs:  Failed to detect any valid GPUs in the current config
vkcube: ./cube/cube.c:4249: demo_select_physical_device: Assertion `!err' failed.
Aborted
```

因此这次失败发生在 **Vulkan 设备初始化前的 render node 权限**，不是 DRI3，
也不是 modifier。测试会话没有 udev；Armbian rootfs 的 udev 规则本来会把
`card0` 设为 `video` 组、`renderD128` 设为 `render` 组 0660，且 `uml` 用户已在
`video`/`render` 组中。

### 4.2 使用 udev 等价权限后（test-only）

第二次运行（`build/device-test-p0-run2/`）在新选项下用 test-only 方式把节点权限
设为 `root:video 660` / `root:render 660`（只影响 guest 运行时 `/dev`，不改 rootfs），
然后以 `uml` 用户在同一 `DISPLAY=:0`、同一 `user_env` 下运行：

```text
timeout 30 /usr/bin/vkcube --wsi xcb --c 10 --suppress_popups
```

结果：

- **rc=0**；
- stderr 关键行：

```text
MESA-VIRTIO: debug: using DRM device /dev/dri/renderD128
MESA-VIRTIO: debug: virtgpu backend initialized
MESA-VIRTIO: debug: supports multi-plane wsi format modifiers: no
Selected GPU 0: Virtio-GPU Venus (Adreno (TM) 840), type: IntegratedGpu
MESA-VIRTIO: debug: vn_wsi_create_image: legacy_scanout=0, prime_blit=1
MESA-VIRTIO: debug: vn_wsi_create_image: legacy_scanout=0, prime_blit=1
MESA-VIRTIO: debug: vn_wsi_create_image: legacy_scanout=0, prime_blit=1
```

- Xorg 日志仍是 DRI3/Present 已初始化；
- 注：记录下来的 Run 2 日志中 `GUI_VKCUBE_DRM_ACCESS_AFTER=denied` 是该次预检
  `runuser -u uml -- test -r` 的假阴性；同一 run 的 vkcube stderr 明确
  `using DRM device /dev/dri/renderD128` 且 rc=0，最终节点为
  `crw-rw---- root render`，实际打开成功。提交的 session-init 已把预检改成
  真实 `open`（`exec 3<>/dev/dri/renderD128`），避免后续运行再出现该误导。
- 但 host helper 日志出现：

```text
virgl: vrend_renderer_pipe_resource_set_type: no EGL/GBM support
virgl: context 2 failed to dispatch PIPE_RESOURCE_SET_TYPE: 22
virgl: vrend_decode_ctx_submit_cmd: context error reported 2 "Xorg" Illegal command buffer 655409
Guest command 207 failed: 1205        (共 82 次)
```

- `vkcube` 的 X11 窗口已创建（扫描帧可见标题 “Vkcube X11”），但客户区为黑色。
  证据图：`uml-gpu/build/device-test-p0-run2/screen.png`（该帧来自 helper
  scanout ring；`xfce-shot.png` 是在 vkcube 之前截的）。

### 4.3 结论

- **DRI3 和 modifier 不再是 `vkcube --wsi xcb` 的阻塞点**：DRI3/Present 已初始化，
  vkcube 能创建 WSI image 并正常退出，Venus 选择 `prime_blit=1`（不依赖
  multi-plane WSI modifier）。
- **真实阻塞点是 host 侧 Xorg/glamor 无法导入客户端 dma-buf**：
  - vrend 构建没有 `ENABLE_GBM`，`PIPE_RESOURCE_SET_TYPE` 直接返回
    `no EGL/GBM support`；
  - host EGL 也没有 `EGL_EXT_image_dma_buf_import`/
    `EGL_MESA_image_dma_buf_export`（第 2 节实测）；
  - 因此 Xorg 的 vrend context 报错，后续 SUBMIT_3D 失败，窗口内容为黑色。
- 这说明当前“Xorg/GLES/VirGL 桌面”可以工作（`--gui` 回归通过），但**guest
  Vulkan 的 X11 WSI 画面无法通过 Xorg/glamor 呈现**。host Turnip 不直接解决这个
  问题；这是一个 host EGL/GBM dma-buf 导入缺失的问题。
- 注意：`--gui-vkcube` 的新检查只要求“尝试已执行并记录 rc”，不要求 rc=0；所以
  runner 的 PASS 不能解读为“画面正确”。本报告以 helper 错误和黑色窗口为证。

## 5. 现有 `--gui` 回归

| 运行 | 结果 | 原始日志 |
| --- | --- | --- |
| Run 1：`--gui --prime-probe --gui-vkcube`（无 udev 权限修复） | **81 PASS / 0 FAIL**（原 74 项 + 4 PRIME + 3 vkcube 项） | `uml-gpu/build/device-test-p0-run.log`、`uml-gpu/build/device-test-p0/` |
| Run 2：同上 + udev 等价权限 | **81 PASS / 0 FAIL**（原 74 项 + 4 PRIME + 3 vkcube 项） | `uml-gpu/build/device-test-p0-run2.log`、`uml-gpu/build/device-test-p0-run2/` |
| Run 3：`--prime-probe --host-visible` | **54 PASS / 0 FAIL**（原非 GUI 检查 + 4 PRIME 项） | `uml-gpu/build/device-test-p0-prime-run.log`、`uml-gpu/build/device-test-p0-prime/` |

原 `--gui` 74 项在两次运行中都保留并通过；新增检查只在 opt-in 选项下出现。
Run 2 的 Xorg/glamor 错误由新增的真实 Xorg vkcube 测试触发；不运行 vkcube 的
Run 1 的 helper 日志中没有这些错误（只有 prime_probe 的 blob/create 错误），
因此这是新增诊断路径的问题，不是原 `--gui` 路径的回归破坏。

## 6. 清理与设备状态

- 已删除设备侧本次测试文件：`/data/local/tmp/armbian.ext4` 及
  `/data/local/tmp/p0-host-probe`、`p0-uml-gpu`、`p0-uml-gpu2`、`p0-prime`。
- 清理后 `/data` 可用约 **245 GiB**（回到基线，测试前 pushed rootfs 后曾为
  237 GiB）。
- 清理后设备无可执行残留：`gpu_device`、`virgl_render_server`、`linux-bionic`、
  Xorg、XFCE、LightDM、vkcube 均无进程。
- App 私有镜像与外部导入镜像未触碰：
  - `/data/data/dev.rajab.umlapp/files/armbian/root.img`：
    size 8589934592，mtime `2027-01-01 19:08:52 +0800`，
    SHA256 `8629d056460ce29d8a20fb1d9681573eeb93a07f6f838d1983b62fadeff5efa6`；
  - `/sdcard/Android/data/dev.rajab.umlapp/files/armbian.ext4.gz`：
    size 2153363061，mtime `2027-01-01 15:10:25 +0800`，
    SHA256 `397c97c58466c5cbce9adc519ff29cd3c645badd855157b9576d04b7978b2a05`
    （与 `docs/workspace-baseline.md` 的基准哈希一致）。
  两者 mtime 都早于本轮探针会话；本轮只写 `/data/local/tmp` 下自己的临时目录。
- 证据：`uml-gpu/build/device-test-p0/device-cleanup-check.txt`、
  `uml-gpu/build/device-test-p0/app-images-check.txt`。
- host 端无后台进程；ADB 会话结束。

## 7. 建议的下一步

### 7.1 P2：先做 host AHB GPU blit（推荐）

依据 P0 证据，**首选 P2 过渡是 App 持有 AHB + helper GPU blit**，而不是 EGL
dma-buf：

1. App 按最终协议分配 AHB（`GPU_FRAMEBUFFER | GPU_SAMPLED_IMAGE`，按 HWC 需求加
   `COMPOSER_OVERLAY`），持有队列生命周期；
2. App 通过 `AHardwareBuffer_sendHandleToUnixSocket`（已验证公开 API）或继承 fd
   把 AHB 交给 helper；helper 用 `recvHandleFromUnixSocket` 接收；
3. helper 用已验证的路径把 AHB 变成本进程的渲染目标：
   - 近期（与当前 vrend/GLES helper 最接近）：`eglGetNativeClientBufferANDROID` +
     `eglCreateImageKHR` + `virgl.resource_import_eglimage`（Check graphics 已用此
     路径；本报告确认了 host EGL/AHB 能力）；或
   - 面向未来 Venus/native context：Vulkan `VK_ANDROID_external_memory_android_hardware_buffer`
     导入 VkImage（本报告已验证创建/绑定/GPU clear/CPU 读回）；
4. helper 用 GPU blit/copy 把当前 scanout（或 Venus 输出）写入 AHB；用
   `SYNC_FD`/Android native fence 通知 App（host Vulkan `SYNC_FD` 和 EGL native
   fence 都已实测可用）；
5. App 通过 AHB 队列呈现（SurfaceFlinger 合成或 HWC direct scanout，前者作为
   基线，后者作为 P3 优化）。

这一阶段仍保留一次 GPU blit，但能移除当前 `transfer_read_iov` 的 GPU→CPU 回读
和 App 的 CPU 帧拷贝。关键是 buffer 所有权、fd 传递、fence、尺寸/格式/队列回收
必须按“未来 guest 直接渲染”的协议设计。

### 7.2 直接 guest→AHB 还缺什么

当前 P0 证据不支持直接 guest→AHB：

- host EGL 不能导入 dma-buf image（第 2.1 节）；
- host Vulkan 不能导出/导入 image dma-buf（缺少
  `VK_EXT_image_drm_format_modifier`，查询 `-11`，第 2.4.2 节）；
- guest PRIME export 的只是 guest shmem dma-buf，host 没有消费者（第 3 节）；
- 真实 Xorg 下，连 Venus 的 prime_blit dma-buf 都无法被 Xorg/glamor 导入
  （第 4 节）。

要走向直接 guest 渲染，需要补其中之一（建议按成本/收益排序）：

1. **host-visible Venus 输出 → host AHB GPU blit**：利用已验证的 Venus host-visible
   路径把当前帧从 host-visible 窗口 blit 到 AHB；这是 P2 的自然扩展，仍不是
   “guest 直接渲染 AHB”，但为后续协议建立 AHB 队列和 fence 语义。
2. **host→guest AHB/dma-buf 注入 + host AHB-aware backend**：让 guest 能直接把
   App 的 AHB/dma-buf 当渲染目标；需要 guest virtio-gpu UAPI、host helper 和
   fence 生命周期一起设计。这是最终形态。
3. **host Turnip/native context**：只有在 P0/P1 证明 Adreno AHB/dma-buf 路径受限，
   且 native context 确实需要它时才推进；Turnip 本身不解决 App/helper 的 AHB
   呈现桥。

### 7.3 需要补充的证据

- **App 上下文 AHB 传递**：在 `untrusted_app` 的 App→helper 进程对之间用
  `AHardwareBuffer_sendHandleToUnixSocket`/`recv` 传递 AHB，并在 helper 中导入
  Vulkan/EGL 后做一次 GPU clear 读回。这是当前架构最关键、也最少被验证的环节。
- **Vulkan AHB import in App/helper**：在 App 的 `untrusted_app` 上下文验证
  `VK_ANDROID_external_memory_android_hardware_buffer`（当前只有 root shell 证据）。
- **真实 App guest 的 `/dev/dri` 权限**：本轮 `--gui` 测试会话使用 `/um-init`
  无 udev，因此需要 test-only 权限；真实 App（`/uml-init` + systemd/udev）应确认
  `uml` 用户可直接打开 renderD128，否则普通用户的 Vulkan 应用会失败。
- **Xorg/Vulkan WSI**：若要保留 Xorg 桌面下的 Vulkan 应用，需要解决
  host EGL/GBM dma-buf 导入（或为 Vulkan 应用提供 AHB 呈现路径）；当前 vrend
  没有 GBM 支持，Adreno EGL 也没有 dma-buf 扩展。host Turnip 不是直接解。
- **Venus-context HOST3D blob + PRIME**：如果要把 host-visible blob 作为 guest→host
  的直接通道，需在 Venus context 下创建 blob 并测试其 dma-buf 是否可被 host 使用；
  本轮 prime_probe 的 HOST3D blob 使用隐式 VirGL context，host 侧 `CREATE_BLOB`
  失败，不能代表 Venus blob 路径。
- **Guest Vulkan dma-buf 运行时**：在 guest 内用
  `VK_EXT_external_memory_dma_buf` + `VK_KHR_external_memory_fd` 做一次真实的
  VkBuffer/VkImage fd 导出/导入与 fence 测试；本轮只测了 DRM PRIME。
- **Guest Vulkan AHB 路径**：当前 guest Venus 没有
  `VK_ANDROID_external_memory_android_hardware_buffer`；如果最终要走 guest 直接
  渲染 AHB，需要新的 guest/host 接口，而不是依赖现有 Vulkan 扩展。
- **P1 kernel/helper 设计**：fence（`SYNC_FD`/native fence）、buffer 回收、尺寸/格式
  协商和 guest→host 的 dma-buf/AHB 注入。

## 8. 变更文件与日志

### 8.1 新增 / 修改的工作树文件（已提交）

> 提交状态更新：上述 `uml-gpu` 探针/runner 改动已提交并推送为
> `uml-gpu` `d5ef3d9`；本报告与主仓库文档已提交为 `6beb7fc`；App 侧 AHB
> 改动为本地提交 `84b9d7f`（无远端）。

新增：

- `uml-gpu/host/caps_probe.c` — host EGL/Vulkan/AHB/dma-buf 运行时探针
- `uml-gpu/scripts/build-host-caps-probe.sh` — NDK r30 构建脚本
- `uml-gpu/guest/prime_probe.c` — guest DRM/PRIME/syncobj 探针
- `uml-gpu/scripts/build-prime-probe.sh` — 交叉编译脚本
- `docs/p0-dmabuf-probe-results.md` — 本报告

修改（仅 opt-in 代码路径）：

- `uml-gpu/scripts/run-device-virgl-test.sh`：新增 `--prime-probe`、
  `--prime-probe-bin`、`--gui-vkcube`、`--gui-vkcube-wsi`；新检查只在启用时执行
- `uml-gpu/scripts/device/run-gpu.sh`：传递 `uml_gpu_prime_probe`、
  `uml_gpu_gui_vkcube`、chmod prime_probe
- `uml-gpu/scripts/device/session-init.sh`：运行 prime_probe；在 XFCE ready 后、
  会话关闭前运行真实 Xorg vkcube（带权限记录和 test-only udev 等价修复）

未修改：`linux-um-arm64`、`build/app-shell`、APK、helper 生产代码、rootfs、
`build/gui-artifacts/`、`uml-gpu/build/gui/artifacts/`、
`build/device-test-gui-final/`、`build/app-shell-device/`。

### 8.2 原始日志与二进制

Host：

- 源码：`uml-gpu/host/caps_probe.c`
- 构建：`uml-gpu/scripts/build-host-caps-probe.sh`
- 二进制：`uml-gpu/build/p0-host-probe/caps_probe`（SHA256 `cd2e4c...`）
- 构建日志：`uml-gpu/build/p0-host-probe/build.log`
- stdout：`uml-gpu/build/p0-host-probe/run/caps_probe.stdout`
- stderr：`uml-gpu/build/p0-host-probe/run/caps_probe.stderr`（空）

Guest：

- 源码：`uml-gpu/guest/prime_probe.c`
- 构建：`uml-gpu/scripts/build-prime-probe.sh`
- 二进制：`uml-gpu/build/p0-probes/prime_probe`（SHA256 `1fcc14...`）
- 构建日志：`uml-gpu/build/p0-probes/build.log`

设备运行：

- Run 1（as-is GUI + prime + vkcube，权限失败）：
  `uml-gpu/build/device-test-p0-run.log`、`uml-gpu/build/device-test-p0/`
  （含 `session.log`、`helper.log`、`prime_probe.out`、`gui-vkcube.err`、
  `Xorg-ldm.log`、`screen.png` 等）
- Run 2（udev 等价权限，vkcube rc=0 但黑屏）：
  `uml-gpu/build/device-test-p0-run2.log`、`uml-gpu/build/device-test-p0-run2/`
- Run 3（最终 PRIME/syncobj + host-visible Venus）：
  `uml-gpu/build/device-test-p0-prime-run.log`、
  `uml-gpu/build/device-test-p0-prime/`
- App 镜像哈希证据：`uml-gpu/build/device-test-p0/app-images-check.txt`
- 设备清理证据：`uml-gpu/build/device-test-p0/device-cleanup-check.txt`
