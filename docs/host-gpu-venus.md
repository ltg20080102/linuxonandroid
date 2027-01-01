# 主机 Venus/Vulkan helper 阶段报告

> 日期：2027-01-01（Asia/Shanghai）
> 范围：在现有 headless host helper 上增加 Venus/Vulkan host 支持并验证 guest Vulkan 路径；
> 不启动 GUI/Xorg/LightDM/XFCE；不改 `linux-um-arm64` 内核源码；不改 canonical rootfs；
> 不使用 host apt。
>
> **结论：host 侧 Venus helper 已实现、构建并已提交；guest Vulkan 被 UML 内核缺少 host-visible/GUEST_VRAM 内存路径阻塞。**
> 按 lead 的硬前提测试，当前 UML physmem 不是 sealed memfd，`UDMABUF_CREATE` 实测返回
> `EBADFD`，因此没有开始 guest Mesa shim / host import 实验。
>
> **后续决策（2027-01-01）：** 用户选择实现标准 `HOST_VISIBLE` 路径，不再采用本文
> 第 5、7 节设想的 sealed-memfd physmem + guest-vram/GUEST blob + LD_PRELOAD shim
> 绕行。sealed-memfd 分支仅作为本地实验记录保留（未推送、未集成）。host 侧 Venus
> 实现和实测证据仍然有效。
>
> **后续实现（2027-01-01）：** 标准 `HOST_VISIBLE` 路径已由独立子代理实现并验证：
> `uml-gpu` 的 `host-visible` 已并入 `main`（`d728cdab`），内核 `um-arm64` 已并入
> `1c113f74`；guest `+host_visible`，`Virtio-GPU Venus (Adreno 840)` 与 headless compute
> 通过。详见 [virtio-uml-host-visible.md](virtio-uml-host-visible.md)。本文保留为阶段记录。

## 1. 结论摘要

| 项目 | 结果 |
| --- | --- |
| uml-gpu 代码 | commit `61ea5571bb849cf7f1d63e861730278af8d69940`，已推送 `main`（不 force push） |
| host helper Venus | **已实现**：venus 模式、render server、VIRTIO_GPU blob/UUID/context-init、per-context fence、Venus capset 4 |
| host 构建 | virglrenderer 1.3.0，`-Dvenus=true -Dvulkan-dload=true`；额外构建 `virgl_render_server` |
| host 启动 | Venus 模式下 helper 输出 `Venus enabled, render server ...` + `GPU ready`；UML 退出后 render server 清理 |
| guest kernel 能力 | `[drm] features: +virgl -edid +resource_blob -host_visible`；`+context_init -blob_alignment`；capset 0..2 = id 1/2/4 |
| guest Vulkan | **blocked**：`vkCreateInstance=0`，`vkEnumeratePhysicalDevices=-3`，`MESA-VIRTIO: one of required kernel params (4 or 9) is missing`，无设备 |
| host Vulkan | Adreno 840 / Vulkan 1.4.295；有 dma_buf、AHB、queue_family_foreign；缺 image_drm_format_modifier、external_memory_host |
| UDMABUF | 正对照（sealed memfd）成功；实际 UML physmem fd 失败：`UDMABUF_CREATE/LIST` 均 `errno=77 EBADFD` |
| GLES 回归 | 同一最终 helper 的 GLES 模式重新 `RESULT=PASS` |
| guest 4 CPU / console / 关机 | 正常，`UMARM_BOOT_OK`，无 panic（guest 关机前 unbind workaround） |
| ADB | 已确认无残留 `gpu_device`/`virgl_render_server`/`linux-bionic` 进程，ADB 已交回 |
| Venus guest / display / input | 未完成；见第 6、7 节 |

## 2. 代码、构建与产物

### 2.1 仓库和来源

- 仓库：`/home/ltg/linuxonandroid/uml-gpu`
- 当前 commit：`61ea5571bb849cf7f1d63e861730278af8d69940`
  （<https://github.com/ltg20080102/linux7.3.1-uml-gpu/commit/61ea5571bb849cf7f1d63e861730278af8d69940>）；
  上一阶段为 `dfa8fc4`。
- 上游 helper：`abhishek-raj/uml-android` @
  `cdcdfc9ecf186b6cae02a4975e429781590bc15d`，仍按固定 commit fetch，未复制整仓。
- 本地 helper 补丁：`patches/uml-android-venus.patch`，SHA256
  `a6b948fb8eb7d097460d008ef570e4f0269d0c0b9f09741de54c2e119dd89fbb`。
  它修改 `android/gpu_device.c` 和 `android/virgl.h`，向构建时复制出的 clean upstream 文件应用；
  upstream checkout 本身保持原样。许可证说明见 `uml-gpu/THIRD_PARTY_LICENSES.md`：
  upstream 仓库无顶层 LICENSE，helper 文件无显式 SPDX；新代码按仓库 MIT，基础文件状态需 upstream 确认。
- virglrenderer 1.3.0 @ `ca50e008863837e094747a69974dde3ae148aeaa`（MIT），使用 upstream
  Android EGL patch（SHA256 `e48a5d2e...`）+ Venus + Vulkan-dload。Venus render server 同样来自
  virglrenderer。

### 2.2 host helper 已实现的 Venus 能力

helper 的 `UML_GPU_VENUS=1` 模式启用：

- `VIRGL_RENDERER_VENUS | VIRGL_RENDERER_RENDER_SERVER | VIRGL_RENDERER_THREAD_SYNC |
  VIRGL_RENDERER_ASYNC_FENCE_CB`；
- 协商 `VIRTIO_GPU_F_RESOURCE_UUID`、`VIRTIO_GPU_F_RESOURCE_BLOB`、
  `VIRTIO_GPU_F_CONTEXT_INIT`（**不** advertise `VIRTIO_GPU_F_BLOB_ALIGNMENT`）；
- capset 列表 VIRGL(1)、VIRGL2(2)、VENUS(4)；
- blob create（GUEST / HOST3D / HOST3D_GUEST 的 helper 侧参数与 iov）、map/unmap、resource UUID、
  `context_init` 上下文创建（`virgl_renderer_context_create_with_flags`）；
- `VIRTIO_GPU_FLAG_INFO_RING_IDX` 命令使用 per-context timeline fence
  （`virgl_renderer_context_create_fence` + `write_context_fence` 回调），其余使用 legacy ctx0 fence；
  fence 回调可来自渲染线程，helper 通过 eventfd + 互斥事件队列转交主循环完成；
- render server 路径推导（`RENDER_SERVER_EXEC_PATH`，缺省取 library 同目录的 `virgl_render_server`）、
  退出时 `virgl_renderer_cleanup` 和 render server 清理；
- `UML_GPU_UDMABUF_TEST=1` 诊断：把 vhost-user `SET_MEM_TABLE` 收到的 guest memory fd 传给
  `UDMABUF_CREATE` 和 `UDMABUF_CREATE_LIST`，打印结果。

尚未实现（guest-vram 绕行路线已按用户决策停止）：helper 侧把 guest blob 变成 dmabuf 并调用
`virgl_renderer_resource_import_blob(blob_mem=GUEST_VRAM, fd_type=DMABUF)`。这不是本轮已编译
产物的一部分。

### 2.3 构建命令和 flags

```sh
cd /home/ltg/linuxonandroid/uml-gpu
./scripts/build-android.sh
./scripts/build-gles-probe.sh
./scripts/build-vk-probe.sh
./scripts/build-host-vulkan-probe.sh
./scripts/build-udmabuf-probe.sh
```

`build-android.sh` 的主要配置：

```text
-Dplatforms=egl -Dvenus=true -Dvulkan-dload=true
-Dbuildtype=release -Dcheck-gl-errors=false
-Dc_link_args=-Wl,-z,max-page-size=16384
```

使用 NDK r30（clang 21.0.0，API 29）；Meson 1.13.1 用固定 wheel + `PYTHONPATH`；无 host
apt/pip/venv。`libvirglrenderer.so` 运行时通过 `dlopen("libvulkan.so.1")`/`libvulkan.so` 加载 Vulkan。

### 2.4 产物

| 产物 | 大小 | SHA256 |
| --- | ---: | --- |
| `gpu_device` | 30,360 B | `511485b659e72d76793a9f9524bdf4bc4c95f104f3e18467834f595d43130a3a` |
| `libvirglrenderer.so` | 4,050,208 B | `5489b7c2cc12520a17884c3b4f6af7432777e63f6d513438bbc716d1a4e91ad6` |
| `virgl_render_server` | 2,429,624 B | `ef9d8dcd16b4f22706847e454cfc28a7caa69608a2d7cdfbdee0befc699ceb75` |
| `gles_probe` | 72,360 B | `fece52513f8adf621f3c432e3119a10d187226858182603cd1b44e5fc73356e0` |
| `vk_probe` | 71,144 B | `a9fcbc08fd29580f6348eb04792a08eca0cfbe802a293c2074fe7c466836b7e6` |
| `udmabuf_probe` | 8,384 B | `3ca6ca47c14b0679768a0e6702958055f735657121d522ec6ef7c2f2ff8d6936` |
| `host_vulkan_probe` | 11,728 B | `bc6a6bd82ac3a8e7e460b074fbb7b9aebc8fa103cc32a1a52930278309fe5f4f` |

全部位于 `uml-gpu/build/artifacts/`，未提交进 Git。构建 manifest：
`uml-gpu/build/artifacts/MANIFEST.txt`（包含两枚 patch 哈希、NDK、VirGL/Venus 构建参数）。
二进制未提交进 Git。

## 3. 设备启动与 guest Vulkan 实测

### 3.1 启动方式

host helper 先启动、等待 socket，再启动 UML；内核参数仍是 VT=n 基线：

```sh
UML_GPU_VENUS=1 RENDER_SERVER_EXEC_PATH=./virgl-test/virgl_render_server \
  setsid ./virgl-test/gpu_device ./virgl-test/libvirglrenderer.so \
  ./virgl-test/gpu.sock > virgl-test/helper.log 2>&1 </dev/null &
# 等 ./virgl-test/gpu.sock 出现
./linux-bionic mem=512M ncpus=4 seccomp=on panic=-1 \
  con=null con0=null,fd:1 console=tty0 init=/um-init \
  ubd0=/data/local/tmp/armbian.ext4 root=/dev/ubda ro \
  neoproot_session=/data/local/tmp/uml-gpu/session uml_gpu_venus=1 \
  virtio_uml.device=/data/local/tmp/uml-gpu/virgl-test/gpu.sock:16
```

官方验证脚本（`uml-gpu/scripts/run-device-virgl-test.sh`）新增 `--venus` 和
`--udmabuf-test`；最终命令：

```sh
cd /home/ltg/linuxonandroid/uml-gpu
ADB="/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe" \
  ./scripts/run-device-virgl-test.sh --venus --udmabuf-test \
  --logdir "$PWD/build/device-test-venus"
```

脚本在 guest 报告缺少 host-visible 参数时返回 `RESULT=BLOCKED`（exit 2）；若后续出现
guest Vulkan device 则按 PASS 路径检查。根设备镜像只读，canonical rootfs 未被推送或修改。

### 3.2 成功/阻塞证据

内核/设备：

```text
Registering device virtio-uml.0 id=16 at /data/local/tmp/uml-gpu/virgl-test/gpu.sock
[drm] features: +virgl -edid +resource_blob -host_visible
[drm] features: +context_init -blob_alignment
[drm] KMS disabled
[drm] number of cap sets: 3
[drm] cap set 0: id 1, max-version 1, max-size 308
[drm] cap set 1: id 2, max-version 2, max-size 1408
[drm] cap set 2: id 4, max-version 0, max-size 160
[drm] Initialized virtio_gpu 0.1.0 for virtio-uml.0 on minor 0
Initialized stdio console driver
Console initialized on /dev/tty0
smp: Brought up 1 node, 4 CPUs
UMARM_BOOT_OK
```

host helper：

```text
Venus enabled, render server /data/local/tmp/uml-gpu/virgl-test/virgl_render_server
GPU ready
UDMABUF_TEST_BEGIN=1
UDMABUF_FD_0_PATH=/data/local/tmp/#919964 (deleted)
UDMABUF_FD_0_CREATE=-1 errno=77 (File descriptor in bad state)
UDMABUF_FD_0_CREATE_LIST=-1 errno=77 (File descriptor in bad state)
UDMABUF_TEST_END=1
```

guest Vulkan（`vk_probe` / `vulkaninfo --summary`）：

```text
VK_CREATE_INSTANCE=0
VK_ENUMERATE_PHYSICAL_DEVICES=-3
VK_PHYSICAL_DEVICE_COUNT=0
MESA-VIRTIO: debug: using DRM device /dev/dri/renderD128
MESA-VIRTIO: debug: one of required kernel params (4 or 9) is missing
[Vulkan Loader] ERROR: setup_loader_term_phys_devs: Failed to detect any valid GPUs
ERROR at ./vulkaninfo/./vulkaninfo.h:249: vkEnumeratePhysicalDevices failed with ERROR_INITIALIZATION_FAILED
```

同一 Venus 构建下 GLES 回归仍为 PASS（`GL_RENDERER=virgl (Adreno (TM) 840)`，
`GLES_PROBE_OK=1`，中心红/角蓝），因此 GLES 路径未被 Venus 改动破坏。

### 3.3 日志路径

- 最终 Venus 官方测试：`uml-gpu/build/device-test-venus/`
  - `boot-gpu.out`、`session.log`、`vk_probe.out`、`vk_probe.err`、
    `vulkaninfo.out`、`vulkaninfo.err`、`helper.log`、`runner.log`、`inputs.txt`
- 最终 GLES 回归：`uml-gpu/build/device-test/`
- 上一阶段 VirGL 日志：`uml-gpu/build/device-test-virgl-dfa8fc4/`
- host Adreno Vulkan 扩展：`uml-gpu/build/venus-evidence/host-vulkan-extensions.log`
- UDMABUF 正对照/参数：`uml-gpu/build/venus-evidence/udmabuf-positive.log`、
  `uml-gpu/build/venus-evidence/udmabuf-parameters.log`
- 设备交接时进程检查：`uml-gpu/build/venus-evidence/device-handoff-check.txt`

## 4. Host Vulkan 扩展实测

`host_vulkan_probe` 在当前设备（Adreno 840，Vulkan 1.4.295）输出：

| 扩展 | 状态 |
| --- | --- |
| `VK_EXT_external_memory_dma_buf` | **有** |
| `VK_EXT_queue_family_foreign` | **有** |
| `VK_ANDROID_external_memory_android_hardware_buffer` | **有**（Appine 路线可用） |
| `VK_KHR_external_memory_fd` / `external_semaphore_fd` / `external_fence_fd` | **有** |
| `VK_KHR_timeline_semaphore` | 有 |
| `VK_EXT_image_drm_format_modifier` | **缺** |
| `VK_EXT_external_memory_host` | **缺** |

External buffer 属性：OPAQUE_FD features `0x7`；DMA_BUF features `0x6`，
`exportFrom=0x200`，`compatible=0x200`；AHARDWAREBUFFER features `0x6`。
本机 dma_buf 本体是有的；`VK_EXT_image_drm_format_modifier` 的缺失不应作为当前
`vkCreateInstance/vkEnumeratePhysicalDevices` 失败的原因。

## 5. UDMABUF 硬前提

> 本节是可行性测试记录；sealed-memfd + guest-vram 绕行路线已被用户否决，未进入实现。

- host `/dev/udmabuf` 存在：`crw-rw-rw-` 10:258；host kernel 6.12.69；root 可访问。
- host 参数：`size_limit_mb=64`、`list_limit=1024`；shell `ulimit -l=64`。
- **正对照成功**：用 sealed memfd（`F_SEAL_SHRINK`、没有 `F_SEAL_WRITE`）测试：

  ```text
  UDMABUF_DEVICE_OPEN=3
  UDMABUF_MEMFD=4
  UDMABUF_CREATE=5 errno=0
  UDMABUF_CREATE_LIST=5 errno=0
  ```

- **实际 UML physmem 失败**：helper 从 vhost-user `SET_MEM_TABLE` 收到的 fd 为
  `/data/local/tmp/#919964 (deleted)`，`UDMABUF_CREATE` 和 `UDMABUF_CREATE_LIST` 均为
  `-1, errno=77 (EBADFD)`。
- 原因：`arch/um/os-Linux/mem.c` 的 `create_tmp_file()` 走
  `make_tempfile("/vm_file-XXXXXX")`，得到 tmpfs 文件，不是带 seal 的 memfd；Linux 6.12
  的 UDMABUF 要求 memfd 且有 `F_SEAL_SHRINK`（不能有 `F_SEAL_WRITE`）。
- **实验内核（已停止、未集成）**：`gpu-kernel-config` 在 `linux-um-arm64` 的本地分支
  `um-arm64-physmem-memfd` 做了 commit `2847594284389ac5b21a26b2eafb58b39fbc7b3f`：
  `memfd_create(MFD_CLOEXEC | MFD_ALLOW_SEALING)` + `ftruncate64()` +
  `F_ADD_SEALS(F_SEAL_SHRINK)`（不加 `F_SEAL_WRITE`），保留 exec-close，失败回退 tmpfs。
  该分支未推送、未完成内核构建；按用户后续决策，此绕行不再采用。
- 若走该绕行路线，host helper 还需要：把 guest blob memory entries 映射到 UML memfd 的
  offset/size，用 `UDMABUF_CREATE_LIST` 创建 dmabuf，再调用
  `virgl_renderer_resource_import_blob(blob_mem=GUEST_VRAM, fd_type=DMABUF)`；该路径未实现，
  且绕行已停止。
- 风险：`size_limit_mb=64` 对较大的 Venus blob 可能触发限制；实现时需检查并按需拆分或提升
  host 参数；同时检查 `ulimit -l` 对 pin 的影响。

## 6. AHB / host Turnip 评估

- lead 提供的 Appine PR #33（<https://github.com/mthli/appine/pull/33>）针对的是 host 没有
  dma_buf、只有 AHB 的设备；其 AHB-over-dma-buf 方案还包括自定义 Rust DRM 内核（可映射的
  host-visible blob、guest dma-buf/PRIME）和 host decoder/service。本机 host **已有**
  `VK_EXT_external_memory_dma_buf`，所以内存分配的 dma-buf 缺口不存在；仍缺
  `VK_EXT_image_drm_format_modifier`，会影响 image/dma-buf scanout 路径，但不是当前 init
  失败原因。
- 当前 guest Venus 初始化被 UML 内核的 host-visible 缺失卡住；host AHB 模拟或 host Turnip 都
  不能补上这个内核能力，因此它们不能单独让这台设备的 guest Vulkan 跑起来。
- host Turnip 方向：Mesa Turnip 可提供 `VK_EXT_image_drm_format_modifier` 等扩展（guest
  rootfs 的 `libvulkan_freedreno.so` 中包含这些扩展字符串），但需要为 Android bionic 单独
  构建/集成 host Turnip ICD，且仍不解决 UML 缺少 host-visible 的问题。本轮未实现
  host Turnip，也未重编 Mesa。
- 结论：用户选择实现标准 `HOST_VISIBLE` 路径；sealed memfd/guest shim 绕行已停止。
  host Turnip/AHB 暂不作为当前主线，以后按 image/dma-buf 需求再评估。

## 7. 后续方向（2027-01-01 更新；现已实现）

> 该方向已由 `virtio-uml-hostvisible` 子代理实现，见
> [virtio-uml-host-visible.md](virtio-uml-host-visible.md)。

用户决定实现标准 `VIRTIO_GPU_F_HOST_VISIBLE` 路径，不采用 guest Mesa shim / guest-vram 绕行。
下一步由独立子代理负责：

1. 在 virtio-uml transport 上提供 host-visible 共享内存区（`get_shm_region` 与 host helper
   的共享内存/fd 协商），让 guest `virtio_gpu` 设置 `has_host_visible`。
2. 验证 guest DRM 对 host-visible blob 的映射（`virtio_gpu_vram_mmap` / `io_remap_pfn_range`
   在 UML 上的语义），必要时补 guest DRM/UML 支持。
3. host helper 提供 host-visible 共享内存区并处理 `RESOURCE_MAP_BLOB` /
   `RESOURCE_UNMAP_BLOB`；评估 `VIRGL_RENDERER_USE_EXTERNAL_BLOB`、`map_fixed` 和
   render server 的配合。
4. 不使用 guest Mesa shim；验收为 guest Mesa 看到 `VIRTGPU_PARAM_HOST_VISIBLE=1`，随后
   `vkCreateInstance` / `vkEnumeratePhysicalDevices` / `vkCreateDevice`、draw/compute、
   4 CPU、console、无 panic、关机前 unbind、无残留 helper。
5. 若 image/dma-buf 路径明确因缺 `VK_EXT_image_drm_format_modifier` 失败，再单独评估
   host Turnip 或 AHB；不把它归因为 init/buffer 失败原因。

本轮未实现上述标准路径；按用户决策，原先的 sealed memfd / guest shim / UDMABUF 绕行停止。

## 8. 约束核对、ADB 状态与未完成项

- 未修改 `linux-um-arm64` 内核源码，未覆盖 VT=n/VT=y 内核产物；未构建/修改 canonical rootfs。
- 未重编 Mesa；未启动 Xorg/LightDM/XFCE；未使用 host apt/apt-get。
- `uml-gpu` 已提交并推送：`61ea5571bb849cf7f1d63e861730278af8d69940`；未 force push；
  二进制和 rootfs 未提交。
- ADB 操作仅用于 `/data/local/tmp/uml-gpu` 下的测试副本工作区；最终设备检查无
  `gpu_device` / `virgl_render_server` / `linux-bionic` 残留，ADB 已交回 lead。
- 未完成：virtio-uml 标准 host-visible 共享内存区、host helper 的 host-visible blob 映射、
  guest DRM 映射、guest Venus device/实际 draw/compute、host Turnip/AHB 集成、显示/输入。
  sealed-memfd 物理内存实验分支未集成；guest Mesa shim 与 guest-vram 绕行已停止。
