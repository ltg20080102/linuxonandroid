# virtio-uml 标准 HOST_VISIBLE 路径实现报告

> **工作区清理（2027-01-01）：** 旧 host-visible 产物/构建目录
> （`build/gpu-artifacts-hostvisible`、`uml-gpu/build/host-visible` 等）已删除；
> 当前保留的基准见 [workspace-baseline.md](workspace-baseline.md)。

> 日期：2027-01-01（Asia/Shanghai）
> 范围：实现标准 `VIRTIO_GPU_F_HOST_VISIBLE` 路径（不是 guest Mesa shim、不是
> guest-vram、不是 UDMABUF/LD_PRELOAD 绕行），让未修改的 guest Mesa 27 在 UML
> 上看到 `VIRTGPU_PARAM_HOST_VISIBLE=1`，并实际经 host Adreno 840 跑通 headless
> Venus 设备创建、compute 和读回。
>
> 本轮不启动 GUI/Xorg/LightDM/XFCE，不改 canonical rootfs，不使用 host apt，
> 不修改主仓库提交；不覆盖既有 VT=n/VT=y 内核、rootfs 或 baseline 构建产物。
>
> **整合更新（2027-01-01）：** lead 已审核并完成整合：内核 `um-arm64` 已快进到
> `1c113f74`（原特性分支 `um-arm64-host-visible`），helper `uml-gpu` `main` 已快进到
> `d728cdab`（原 `host-visible`），主仓库 submodule 与文档同步更新。本文中“主仓库未提交”、
> “main 仍为 61ea557”、“等待 lead 整合”等均是报告撰写时的阶段状态。

## 0. 结论摘要

**达到的阶段：headless Venus compute 已跑通。** guest 侧出现
`[drm] features: +virgl -edid +resource_blob +host_visible`，`VIRTGPU_PARAM_HOST_VISIBLE=1`，
创建 `Virtio-GPU Venus (Adreno (TM) 840)` 设备，`vkCreateDevice`/compute
pipeline/queue submit/fence 全部成功，compute 读回 `MISMATCHES=0`。同一 boot 的
GLES/VirGL probe 也通过。未修改 guest Mesa，未加载任何 LD_PRELOAD，未改
`drivers/gpu/drm/virtio/*`。

| 项目 | 结果 |
| --- | --- |
| 内核整合 | `um-arm64` 已快进到 `1c113f7451ac1606581ef57b818a239a7124f6e5`（原 `um-arm64-host-visible`），已推送 `fork`；Raymer 上游未推送 |
| 内核基线 | 整合前 `um-arm64` @ `a047b53f9200`；VT=n 内核产物 `851f7d4f...` 未覆盖 |
| helper 整合 | `uml-gpu` `main` 已快进到 `d728cdab516cd4f8a06aff4cd843380c42a4420d`（原 `host-visible`），已推送 `origin`（ltg 仓库） |
| 内核产物 | `build/gpu-artifacts-hostvisible/linux-bionic`，11,779,928 B，SHA256 `ca79fbd1b68bda01c54a3cc42ee73b973db872b8be61939d84d5f8d8250b5d93` |
| 内核构建日志 | `build/gpu-artifacts-hostvisible/build-bionic-20270101T091332Z.log` |
| helper 产物 | `uml-gpu/build/host-visible/artifacts/`；gpu_device SHA256 `b22d39150dfe80ba0f4bbbda9efedae0298fc5925410a85d6649ef9858d7c294`；libvirglrenderer/render server 与 baseline 字节相同 |
| helper 构建日志/manifest | `uml-gpu/build/host-visible/build-android.log`、`.../artifacts/MANIFEST.txt` |
| host-visible transport | **已实现并验证**：`VHOST_USER_GET_SHMEM_CONFIG` 查询、`virtio_config_ops.get_shm_region`、设备物理窗口、slave-request fd 注册 |
| blob mmap | **已验证**：helper 通过 `SLAVE_SHMEM_MAP` + `SCM_RIGHTS` 把 dma-buf/shm fd 交给 guest；guest 使用既有 UML TLB sync 直接映射进用户进程 |
| Venus device | **已验证**：`Virtio-GPU Venus (Adreno (TM) 840)`，device/driver API 1.4.295，Mesa 27.0.0，driver `venus` |
| draw/compute | **compute 已验证**：4096 元素 `output = input*3+7`，`VK_COMPUTE_MISMATCHES=0`，`VK_COMPUTE_SAMPLE_OUTPUT=16` |
| GLES/VirGL 回归 | **PASS**（同一 host-visible boot；另用新内核/新 helper 非 Venus 模式独立 PASS） |
| 4 CPU/console/panic/关机 | 正常；`UNBIND_VIRTIO_GPU=1` workaround 仍在使用，无 panic，无残留 helper/render server |
| 显示/输入/VT 共存 | 未实现、未验证；见第 6 节特性缺口审计 |
| 未完成 | dma-buf/image import/export、WSI、display/scanout/EDID、KMS/VT 共存、input、Android app/权限；详见第 6、7 节 |

没有使用 guest Mesa shim、guest-vram、UDMABUF 或 LD_PRELOAD；guest Mesa 与
virtio-gpu DRM 驱动源码未作任何修改。sealed-memfd 旧分支 `um-arm64-physmem-memfd`
仍只在本地（未推送、未集成），本方案不依赖它。

## 1. 背景与关键约束

- 标准路径在 guest 的入口是 `drivers/gpu/drm/virtio/virtgpu_kms.c` 的
  `virtio_get_shm_region(..., VIRTIO_GPU_SHM_ID_HOST_VISIBLE)`；只有 transport 返回
  有效 region，guest 才设置 `has_host_visible`、初始化 `host_visible_mm`，Mesa 才会
  看到 `VIRTGPU_PARAM_HOST_VISIBLE=1`。基线 `virtio-uml` 没有
  `get_shm_region`，因此一直报告 `-host_visible`。
- UML 不是 KVM/QEMU：guest 用户进程本身是 host 进程，guest “物理内存”由 UML
  physmem 文件映射承载；UML 的用户页表不是硬件页表，而是 guest PTE 通过
  `um_tlb_sync()` 翻译成 host 侧 `mmap()`。`arch/um/drivers/virtio_uml.c` 也没有
  PCI BAR，所以不能直接照搬 QEMU 的 `hostmem + MAP_FIXED`。
- guest 侧 `virtio_gpu_vram_mmap()` 使用 `io_remap_pfn_range()` 把 host-visible
  物理窗口写进 guest PTE。这个 PTE 不需要某块常驻 RAM：UML 在返回用户态时调用
  `phys_mapping(phys)`，把 guest 物理页翻译成 host fd+offset，然后在用户进程里
  `mmap()` 该 fd。这个既有机制正好可以承载 host GPU 的 dma-buf/shm 页。
- host helper 已有 Venus/render server/blob/context-init/per-context fence 路径
  （`uml-gpu` main `61ea557`）；缺少的是 host-visible region 和 blob
  map/unmap 的 fd 交付。host Adreno 840 有 dma-buf 导出能力，因此不需要 host
  turnip 或 AHB 模拟就能做本轮的 headless compute。

## 2. 设计

### 2.1 总体数据流

1. **Region 发现**：guest transport 在协议 feature 协商后发送
   `VHOST_USER_GET_SHMEM_CONFIG`（request 44，协议 feature
   `VHOST_USER_PROTOCOL_F_SHMEM`=20）。helper 返回
   `nregions=2, memory_sizes[0]=0, memory_sizes[1]=hostmem_size`，即
   shmid 1（`VIRTIO_GPU_SHM_ID_HOST_VISIBLE`）的大小。
2. **Guest 窗口**：`virtio_uml` 缓存大小并实现 `get_shm_region`。UML 没有
   PCI BAR，所以由 transport 选 guest 物理窗口：
   `ALIGN(physmem_size, 1 GiB) + 1 GiB + shmid * 4 GiB`。该窗口不在 physmem 中，
   访问前必须由 backend 通过 fd 映射填充。
3. **Blob 创建/映射**：helper 在 `RESOURCE_CREATE_BLOB` 记录 resource id 与
   size。`RESOURCE_MAP_BLOB` 时，helper 调
   `virgl_renderer_resource_export_blob()` 取得 blob 的 fd（`DMABUF` 或
   `SHM`），以 `SLAVE_SHMEM_MAP`（payload 为 vhost-user 的 `VhostUserMMap`
   布局）通过既有 slave-request socket pair 发送 fd（`SCM_RIGHTS`）。guest
   transport 用 `phys_mapping_add()` 登记 `[window + shm_offset, +len) -> fd /
   fd_offset`。helper 等 guest ack 后才完成 `RESOURCE_MAP_BLOB`。
4. **用户态映射**：guest 用户在 DRM mmap 上得到 host-visible blob，
   `virtio_gpu_vram_mmap()` 写入 special PFN PTE。下一次 `um_tlb_sync()` 调用
   `phys_mapping()`，取到登记好的 blob fd，并在 guest 用户进程里 `mmap(fd,
   offset)`。因此 host GPU 的 dma-buf/shm 页直接出现在 guest 进程中。
5. **Unmap/清理**：`RESOURCE_UNMAP_BLOB` 与 `RESOURCE_UNREF` 触发
   `SLAVE_SHMEM_UNMAP`，guest 删除登记并关闭 fd；设备释放时
   `phys_mapping_remove_owner()` 兜底清理该 transport 的所有映射。helper 退出时
   清理自己的 blob 表，render server 由 helper 生命周期收尾。

### 2.2 Guest 侧改动（内核）

只修改 `arch/um`：

- `arch/um/drivers/vhost_user.h`
  - 新增 `VHOST_USER_PROTOCOL_F_SHMEM=20`、`VHOST_USER_GET_SHMEM_CONFIG=44`、
    `VHOST_USER_SLAVE_SHMEM_MAP/UNMAP=5/6`、`struct vhost_user_mmap`、
    `struct vhost_user_shmem_config`、map 标志。
  - `VHOST_USER_SUPPORTED_PROTOCOL_F` 增加 SHMEM 位。
- `arch/um/drivers/virtio_uml.c`
  - 协议协商后查询 `GET_SHMEM_CONFIG`，保存 shmid 0..3 的大小。
  - `virtio_uml_config_ops.get_shm_region` 返回 shmid 1 的 guest 物理窗口。
  - slave-request 接收改用 `os_rcv_fd_msg()`（socketpair 的 `SCM_RIGHTS`），
    对收到的 fd 设置 close-on-exec；新增 SHMEM_MAP/UNMAP 处理；错误消息回复
    非零状态。
  - 设备释放时 `phys_mapping_remove_owner()`；新增 region/window 校验。
- `arch/um/include/shared/mem.h`、`arch/um/kernel/physmem.c`
  - 新增全局 fd-backed guest 物理区间表：`phys_mapping_add()`、
    `phys_mapping_remove()`、`phys_mapping_remove_owner()`。
  - `phys_mapping()` 在 physmem 之前检查该表；表用 spinlock 保护，条目用
    `GFP_ATOMIC` 分配（在 UML IRQ 上下文添加）。
  - 区间必须页对齐、不覆盖 physmem、不重叠；owner 为 virtio-uml 设备。

**未修改** `drivers/gpu/drm/virtio/*`、`include/uapi/linux/virtio_gpu.h` 和 guest
Mesa。`virtio_gpu_vram_mmap()` 的标准 `io_remap_pfn_range()` 路径原样工作。

### 2.3 Host helper 侧改动

新增 `patches/uml-android-host-visible.patch`（在 Venus patch 之后应用）。
`UML_GPU_HOST_VISIBLE=1` 必须与 `UML_GPU_VENUS=1` 同时使用；启用后：

- `GET_PROTOCOL_FEATURES` 增加 `SLAVE_REQ`(5) 和 `SHMEM`(20)；保存
  `SET_PROTOCOL_FEATURES` 的协商结果。
- 处理 `SET_SLAVE_REQ_FD`，把 guest 给的 socketpair 端保存为 `slave_fd`。
- `GET_SHMEM_CONFIG` 返回完整 `VhostUserShMemConfig`（`nregions=2`，
  `sizes[1]=UML_GPU_HOST_VISIBLE_MB<<20`，默认 1024 MiB）。
- `RESOURCE_CREATE_BLOB` 记录 resource size；`RESOURCE_MAP_BLOB` 在
  host-visible 模式下导出 fd、检查 `offset+size <= hostmem_size`，发送
  `SLAVE_SHMEM_MAP`（`NEED_REPLY`），等 guest ack 后才返回 map 结果。
- `RESOURCE_UNMAP_BLOB`/`RESOURCE_UNREF` 发送 `SLAVE_SHMEM_UNMAP`。
- 只接受 `DMABUF`/`SHM` fd；其他类型打印
  `HOST_VISIBLE_BLOB_FD_UNSUPPORTED=1` 并返回错误。
- host-visible 模式下在 `virgl_renderer_init()` flags 中增加
  `VIRGL_RENDERER_USE_EXTERNAL_BLOB`。在 virglrenderer 1.3.0 该 flag 只影响
  vrend，Venus 本来就通过 fd 导出 blob；加上它是为了遵守 multi-process blob
  的建议。

`virgl.h` 的符号表增加 `resource_export_blob`。默认（不设
`UML_GPU_HOST_VISIBLE`）时 helper 行为与 `61ea557` 相同，不广告 SLAVE_REQ/SHMEM。

### 2.4 为什么不用 QEMU 的 hostmem + MAP_FIXED

QEMU 本地 `virtio-gpu-gl` 的 hostmem 方案让 VMM/Renderer 共享同一个
`MemoryRegion`，再由 `virgl_renderer_resource_map_fixed()` 在*同一个* host
地址上 `MAP_FIXED` 覆盖；KVM memory slot 或同一个 BAR 映射会让 guest 看到覆盖后
的页。UML 的 guest 用户进程是独立 host 进程，guest VMA 由 UML stub 在用户进程中
单独 `mmap()` 建立；helper 进程里的 `MAP_FIXED` 不会改变 guest VMA。UML 的等价
做法是把 blob fd 交给前端，让 UML 在 guest 用户进程里 `mmap()` 它，这正是
vhost-user SHMEM_MAP “fd-backed subregion” 的语义。helper 仍然通过
`virgl_renderer_resource_export_blob()` 取得 blob 存储，没有把 guest 内存当
hostmem，也没有使用 `MAP_FIXED`。

### 2.5 与 upstream vhost-user 的关系

- `VHOST_USER_GET_SHMEM_CONFIG`（44）、`VHOST_USER_PROTOCOL_F_SHMEM`（20）、
  `VhostUserMMap` 的字段布局与 vhost-user SHMEM 提案一致。
- 该提案把 `SHMEM_MAP`/`SHMEM_UNMAP` 作为 **backend request** 放在主
  vhost-user socket。virtio-uml 主 socket 是同步请求/响应模型（发送请求时持
  `sock_lock`，只读取自己的响应），而它已有独立的、带中断的 slave-request
  socket pair（本来用于 `VRING_CALL`/`CONFIG_CHANGE` 等后端到前端消息）。
  本轮把这两个消息放到该通道，使用 slave request id 5/6；两个端点都是本仓库的
  UML-aware helper 和 transport，因此不会和现有消息冲突。
- 只有本 helper 在 host-visible 模式下广告 `PROTOCOL_F_SHMEM`；通用 upstream
  vhost-user-gpu hostmem backend 若在主 socket 发送 SHMEM_MAP，当前 transport
  还不能接收。这一点列为未完成/后续兼容性工作，不声称本轮实现了通用
  vhost-user-gpu 兼容。

### 2.6 顺序、错误与清理

- map 顺序由同步 ack 保证：helper 发送 SHMEM_MAP，guest transport 在 IRQ 中
  登记 fd 后回复；helper 收到成功才返回 `RESOURCE_MAP_BLOB`。guest 驱动只有在
  `map_state=OK` 后才返回给 mmap 调用者。
- helper 每次 ack 等待 5 s；超时/拒绝会打印
  `SLAVE_REPLY_TIMEOUT`/`SHMEM_REQUEST_REJECTED` 并使 map 失败。本轮未观察到
  超时。
- guest 的 `phys_mapping_add()` 失败（重叠、越界、非页对齐）时关闭 fd 并回复
  失败；helper 打印 `HOST_VISIBLE_MAP_GUEST_FAILED=1`。
- guest 关闭 fd 前设置 close-on-exec；设备释放清理 owner 的全部映射。
- 只处理一个 GPU 的 shmid 1；窗口地址/大小由 transport 固定分配，不依赖 host
  提供地址。region 窗口与 hostmem 的实际物理地址无关。

## 3. 代码、分支与提交

| 仓库 | 分支 | commit | 说明 |
| --- | --- | --- | --- |
| `linux-um-arm64` | `um-arm64-host-visible` | `1c113f7451ac1606581ef57b818a239a7124f6e5` | `um: virtio-uml: add virtio-gpu host-visible shared memory` |
| `uml-gpu` | `host-visible` | `d728cdab516cd4f8a06aff4cd843380c42a4420d` | 功能 `5530f722...`（`Add host-visible Venus path and guest compute probe`），随后 `d728cdab` 仅修正 README 的 syncobj 说明 |

- 内核分支从 `a047b53f9200` 创建，已推送到 fork
  <https://github.com/ltg20080102/linux-um-arm64/commit/1c113f7451ac1606581ef57b818a239a7124f6e5>。
  `origin`（Raymer 上游）未推送，未 force push。
- helper 分支从 `61ea557` 创建，已推送到
  <https://github.com/ltg20080102/linux7.3.1-uml-gpu/commit/d728cdab516cd4f8a06aff4cd843380c42a4420d>（功能 commit
  `5530f722ab619f642c1ec8297ac3a6cceb765f2a`，其后 `d728cdab` 只修正 README 的
  syncobj 说明）。未 force push。
- 主仓库 `linuxonandroid` 未提交；两个 submodule 的 worktree 因分支切换显示
  modified，留给 lead 整合。主仓库 HEAD 仍是 `c37e3d3`。
- helper 新增文件：
  - `patches/uml-android-host-visible.patch`（SHA256
    `f359765656fb7b9dfe72965563be5c48621cbf962c06b7125b2d3c8bdcc8440c`）
  - `guest/vk_compute_probe.c`、`guest/compute_simple.comp`、
    `guest/vk_compute_probe.spv.inc`
  - `scripts/build-vk-compute-probe.sh`
  - 修改 `scripts/build-android.sh`、`scripts/fetch-deps.sh`、
    `scripts/versions.env`、`scripts/device/run-gpu.sh`、
    `scripts/device/session-init.sh`、`scripts/run-device-virgl-test.sh`、
    `README.md`、`patches/README.md`
- 既有 `build/artifacts/` 和 `build/gpu-artifacts-vtoff/` 没有被覆盖；新产物在
  `build/host-visible/artifacts/` 和 `build/gpu-artifacts-hostvisible/`。新增
  probe 曾短暂落到 `build/artifacts/`，已移除；baseline 目录恢复为原内容。

## 4. 构建

### 4.1 内核

```sh
cd /home/ltg/linuxonandroid
export NDK=/home/ltg/android/ndk/android-ndk-r30
export API=30
export O=/home/ltg/linuxonandroid/build/um-arm64-bionic-gpu-hostvisible
export ART=/home/ltg/linuxonandroid/build/gpu-artifacts-hostvisible
export JOBS=3
export EXTRA_CONFIG="/home/ltg/linuxonandroid/config/um-arm64-page4k.config \
  /home/ltg/linuxonandroid/linux-um-arm64/tools/um-arm64/config/smp.config \
  /home/ltg/linuxonandroid/config/um-arm64-gpu.config"
export KBUILD_BUILD_TIMESTAMP="Thu Jan  1 00:00:00 UTC 1970"
bash linux-um-arm64/tools/um-arm64/harness/build-bionic.sh
```

最终产物 `build/gpu-artifacts-hostvisible/linux-bionic`：
SHA256 `ca79fbd1b68bda01c54a3cc42ee73b973db872b8be61939d84d5f8d8250b5d93`；
构建日志 `build/gpu-artifacts-hostvisible/build-bionic-20270101T091332Z.log`；
`stub_exe_bionic` 仍为 `e0806b97...`。内核配置与 VT=n 基线相同（4 KiB、SMP、
DRM/virtio-gpu/KMS、UML_DMA_EMULATION、UML_IOMEM_EMULATION、UDMABUF、
DMABUF_HEAPS、VT=n、UML_NET_VECTOR）。

### 4.2 host helper 与 probe

```sh
cd /home/ltg/linuxonandroid/uml-gpu
mkdir -p build/host-visible
cp -a build/upstream build/host-visible/
cp -a build/tools build/host-visible/
cp -a build/downloads build/host-visible/
SKIP_FETCH=1 WORK="$PWD/build/host-visible" JOBS=4 ./scripts/build-android.sh
OUT="$PWD/build/host-visible/artifacts" ./scripts/build-gles-probe.sh
OUT="$PWD/build/host-visible/artifacts" ./scripts/build-vk-probe.sh
OUT="$PWD/build/host-visible/artifacts" ./scripts/build-vk-compute-probe.sh
```

- `build-android.sh` 现在依次应用
  `virglrenderer-android-egl.patch`、`uml-android-venus.patch`、
  `uml-android-host-visible.patch`，并生成含第三个 patch hash 的 manifest。
- 产物（`uml-gpu/build/host-visible/artifacts/`）：

| 产物 | 大小 | SHA256 |
| --- | ---: | --- |
| `gpu_device` | 34,328 B | `b22d39150dfe80ba0f4bbbda9efedae0298fc5925410a85d6649ef9858d7c294` |
| `libvirglrenderer.so` | 4,050,208 B | `5489b7c2cc12520a17884c3b4f6af7432777e63f6d513438bbc716d1a4e91ad6` |
| `virgl_render_server` | 2,429,624 B | `ef9d8dcd16b4f22706847e454cfc28a7caa69608a2d7cdfbdee0befc699ceb75` |
| `gles_probe` | 72,360 B | `fece52513f8adf621f3c432e3119a10d187226858182603cd1b44e5fc73356e0` |
| `vk_probe` | 71,144 B | `a9fcbc08fd29580f6348eb04792a08eca0cfbe802a293c2074fe7c466836b7e6` |
| `vk_compute_probe` | 73,304 B | `e9f327530b2abd6c7fc23121b048130e6535bea7da863e7148657ce204edf028` |

`libvirglrenderer.so` 和 `virgl_render_server` 与 baseline 字节相同，说明无需改
virglrenderer；helper 变化全部在本仓库补丁中。构建日志
`uml-gpu/build/host-visible/build-android.log`，manifest
`uml-gpu/build/host-visible/artifacts/MANIFEST.txt`。

## 5. 设备测试与证据

### 5.1 命令

```sh
cd /home/ltg/linuxonandroid/uml-gpu
ART="$PWD/build/host-visible/artifacts" \
ADB="/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe" \
  ./scripts/run-device-virgl-test.sh --host-visible \
  --kernel ../build/gpu-artifacts-hostvisible/linux-bionic \
  --dir /data/local/tmp/uml-gpu-hv \
  --logdir "$PWD/build/device-test-hostvisible"
```

`--host-visible` 隐含 `--venus`，推送 `vk_compute_probe`，以
`UML_GPU_HOST_VISIBLE=1` 启动 helper。最终结果：**`RESULT=PASS`，50 项 PASS，0 项
FAIL**；runner 输出 `uml-gpu/build/host-visible-final.log`，设备日志在
`uml-gpu/build/device-test-hostvisible/`。

### 5.2 关键证据

内核/transport：

```text
[drm] Host memory window: 0x180000000 +0x40000000
[drm] features: +virgl -edid +resource_blob +host_visible
[drm] features: +context_init -blob_alignment
[drm] KMS disabled
[drm] number of cap sets: 3
[drm] cap set 2: id 4, max-version 0, max-size 160
[drm] Initialized virtio_gpu 0.1.0 for virtio-uml.0 on minor 0
Initialized stdio console driver
Console initialized on /dev/tty0
smp: Brought up 1 node, 4 CPUs
UMARM_BOOT_OK
```

helper：

```text
Venus enabled, render server /data/local/tmp/uml-gpu-hv/virgl-test/virgl_render_server
Host-visible region enabled, size 1073741824
GPU ready
SLAVE_REQ_CHANNEL_READY=1
HOST_VISIBLE_MAP=1 resource=5 offset=0 size=135168 fd_type=3
HOST_VISIBLE_MAP=1 resource=6 offset=135168 size=1048576 fd_type=3
...
HOST_VISIBLE_MAP=1 resource=11 offset=1183744 size=16384 fd_type=1
HOST_VISIBLE_MAP=1 resource=12 offset=1200128 size=16384 fd_type=1
HOST_VISIBLE_MAP=1 resource=13 offset=1216512 size=8388608 fd_type=3
...
HOST_VISIBLE_UNMAP=1 resource=11 ...
HOST_VISIBLE_UNMAP=1 resource=13 ...
```

`fd_type=3` 是 `SHM`，`fd_type=1` 是 `DMABUF`；本轮两种路径都被实际使用。
`resource=11/12` 的两个 16 KiB 资源是 compute probe 的 host-visible buffers，
`resource=13` 是 8 MiB Venus 资源。所有 map 都有对应 unmap，未出现
`HOST_VISIBLE_*_FAILED`/`SLAVE_REPLY_*`。

guest DRM/Vulkan：

```text
VK_COMPUTE_PARAM_3D_FEATURES=1
VK_COMPUTE_PARAM_RESOURCE_BLOB=1
VK_COMPUTE_PARAM_HOST_VISIBLE=1
VK_COMPUTE_PARAM_CONTEXT_INIT=1
VK_COMPUTE_PARAM_BLOB_ALIGNMENT_RET=-1
VK_COMPUTE_PARAM_BLOB_ALIGNMENT_ERRNO=2        # ENOENT, blob alignment 未广告
VK_COMPUTE_PHYSICAL_DEVICE_COUNT=1
VK_COMPUTE_DEVICE_NAME=Virtio-GPU Venus (Adreno (TM) 840)
VK_COMPUTE_DEVICE_API=1.4.295
VK_COMPUTE_HOST_MEMORY_TYPE=4
VK_COMPUTE_HOST_MEMORY_FLAGS=0x7
VK_COMPUTE_INPUT_MEMORY_TYPE=6
VK_COMPUTE_OUTPUT_MEMORY_TYPE=6
VK_COMPUTE_MEMORY_COHERENT=1
VK_COMPUTE_CREATE_DEVICE=0
VK_COMPUTE_CREATE_PIPELINE=0
VK_COMPUTE_QUEUE_SUBMIT=0
VK_COMPUTE_WAIT_FENCE=0
VK_COMPUTE_FENCE=0
VK_COMPUTE_SAMPLE_INPUT=3
VK_COMPUTE_SAMPLE_OUTPUT=16
VK_COMPUTE_MISMATCHES=0
VK_COMPUTE_OK=1
```

`vk_probe` 的输出也显示同一 Venus device（API 1.4.295，`VK_DEVICE_0_EXT_*` 见第
6 节），`VK_CREATE_INSTANCE=0`、`VK_ENUMERATE_PHYSICAL_DEVICES=0`。`vk_compute_probe`
的两个 host-visible buffer 通过 `vkMapMemory` 映射；host-visible mmap 路径实际
经过 shared region + slave fd + UML TLB sync。compute shader 为
`out[i]=in[i]*3+7`（4096 元素，`local_size_x=64`）。

### 5.3 同一 boot 的 GLES 与独立 GLES 回归

- host-visible 运行中同一 boot 的 `gles_probe` 通过：`GL_RENDERER=virgl (Adreno
  (TM) 840)`、`GLES_PROBE_OK=1`、中心红/角蓝。
- 另一次非 Venus（`UML_GPU_HOST_VISIBLE` 未设置）、使用新内核和新 helper 的
  GLES 运行也通过：

```sh
ART="$PWD/build/host-visible/artifacts" \
  ./scripts/run-device-virgl-test.sh \
  --kernel ../build/gpu-artifacts-hostvisible/linux-bionic \
  --dir /data/local/tmp/uml-gpu-hv-gles \
  --logdir "$PWD/build/device-test-hostvisible-gles"
# RESULT=PASS
```

日志：`uml-gpu/build/host-visible-gles-final.log`、
`uml-gpu/build/device-test-hostvisible-gles/`。

### 5.4 4 CPU / console / 关机与残留

- `smp: Brought up 1 node, 4 CPUs`；`Initialized stdio console driver`；
  `Console initialized on /dev/tty0`；无 panic/BUG/Oops。
- 7.3.1 的 virtio-gpu double-unplug 仍需 guest 关机前 unbind；
  `UNBIND_VIRTIO_GPU=1`，日志干净。
- `HELPER_STILL_RUNNING=0`、`RENDER_SERVER_LEFTOVER=0`；测试结束后设备
  `ps -A` 无 `gpu_device`/`virgl_render_server`/`linux-bionic` 残留。ADB 已空闲。

### 5.5 失败与修正

1. **第一次 runner 运行用了旧目录**：`run-gpu.sh` 默认
   `DIR=/data/local/tmp/uml-gpu`，runner 的 `--dir` 只改了推送目标而没有传
   `UMLGPU_DIR`，所以启动的是旧 helper/旧内核，日志显示 `-host_visible`。已在
   runner 调用中传 `UMLGPU_DIR`，之后的运行使用新 kernel/helper。
   **该次运行还覆盖了旧设备目录 `/data/local/tmp/uml-gpu` 的运行时日志**
   （`boot-gpu.out`、`helper.log`、`session/*`）。这些文件是上一阶段的产物，
   主机 `uml-gpu/build/device-test-venus/` 有完整 baseline 副本；已从该副本
   恢复 `boot-gpu.out`、`helper.log`、`session.log`、`dmesg*.txt`、`gles.out`、
   `vk_probe.out/err`、`vulkaninfo.out/err`，并核对 SHA256 与主机副本一致。
   旧目录的 `init.sh`、helper/render server/kernel 二进制未被覆盖；`init-features`、
   `status` 等运行期小文件保留（内容非本轮证据）。后续测试全部使用独立目录
   `/data/local/tmp/uml-gpu-hv`、`/data/local/tmp/uml-gpu-hv-gles`。
2. **runner 检查误报**：`VK_COMPUTE_DEVICE_NAME=.*Venus` 用固定字符串匹配失败，
   改为 `grep -E`；功能本身已成功（`VK_COMPUTE_OK=1`）。另把
   `VK_COMPUTE_CREATE_DEVICE/PIPELINE/QUEUE_SUBMIT/WAIT_FENCE` 显式打印并检查。
3. **两次内核小修后重建**：为收到的 blob fd 设置 close-on-exec；在
   `get_shm_region` 使用上报的 region 数量。每次都重建并重新跑 host-visible 与
   GLES，最终产物和日志对应最终 commit/内核 SHA。
4. 没有发现 host-visible 路径本身的失败；旧 sealed-memfd/guest-vram 方案和
   UDMABUF 诊断未在本轮使用。

## 6. 特性缺口审计

本节按 lead 要求区分 headless Venus 必需项、完整 GUI 栈和 host 驱动缺口，并
记录本轮实现中新发现的缺口。结论：**headless Venus 的最小集合已满足并验证；
完整图形/GUI 栈和若干 image/zero-copy 能力仍缺失或未验证。**

### 6.1 Headless Venus 必需项

| 能力 | 状态 | 证据/说明 |
| --- | --- | --- |
| host-visible transport / region | **已具备、已验证** | `GET_SHMEM_CONFIG` + `get_shm_region`；boot 打印 `Host memory window`、`+host_visible`；`VIRTGPU_PARAM_HOST_VISIBLE=1` |
| host-visible blob mmap | **已实现、已验证** | helper 交 `DMABUF`/`SHM` fd，guest 经 `phys_mapping`+TLB sync 映射；compute probe 实际读写 |
| blob create/map/unmap | **已具备、已验证** | `RESOURCE_CREATE_BLOB` 记账；`RESOURCE_MAP_BLOB`/`UNMAP_BLOB` 走 SHMEM ack；helper 日志 map/unmap 成对 |
| context init | **已具备、已验证（间接）** | `VIRTIO_GPU_F_CONTEXT_INIT` 协商；`VK_COMPUTE_PARAM_CONTEXT_INIT=1`；`vkCreateDevice` 成功 |
| resource UUID | **已具备、未单独验证** | 特性协商存在；本轮 compute 不使用跨设备 UUID |
| per-context fences / ring idx | **已具备、已验证** | 既有 Venus helper 路径；`vkWaitForFences`/`VK_COMPUTE_WAIT_FENCE=0`；helper 无 fence 错误 |
| Vulkan timeline semaphores | **可用（native DRM timeline syncobj 支持）** | guest `VK_KHR_timeline_semaphore=1`；virtio-gpu 报告 `DRIVER_SYNCOBJ_TIMELINE`；本轮 compute 显式验证的是 fence/`vkWaitForFences`，未单独验证 timeline semaphore 路径 |
| blob alignment | **不需要（未广告）** | `VIRTIO_GPU_F_BLOB_ALIGNMENT` 不广告；`VIRTGPU_PARAM_BLOB_ALIGNMENT` 返回 `-ENOENT`（errno 2）；Mesa 使用 alignment 1，compute 通过 |
| dma-buf import/export（Vulkan 外部内存） | **部分验证** | host/guest 都报告 `VK_EXT_external_memory_dma_buf`；host-visible 路径实际使用 host dma-buf（两个 16 KiB 资源）；guest Vulkan 导/导入和 PRIME/`virtgpu_vram_map_dma_buf` 路径**未测试** |
| image / drm format modifier | **缺失/未验证** | host 和 guest Venus 都不报告 `VK_EXT_image_drm_format_modifier`；Mesa 日志 `supports multi-plane wsi format modifiers: no`；不影响 compute，影响 image/scanout/zero-copy |
| external memory host（guest-vram/udmabuf） | **不需要（未使用）** | host Vulkan probe 缺 `VK_EXT_external_memory_host`；guest `vk_probe` 未列该项，按 Venus 转发 host 能力的语义推断 guest 也不暴露；本方案 host 侧自行分配 blob，不需要 guest 指针导入；guest-vram 路线已按用户决策放弃 |
| AHB（`VK_ANDROID_external_memory_android_hardware_buffer`） | **host 有，guest Venus 未暴露** | `vk_probe`：guest 为 0；headless compute 不需要，Android app/AHB 互操作未实现 |
| render server / 多进程 blob | **已具备、已验证** | Venus render server 启动；blob fd 经 proxy 转交；`VIRGL_RENDERER_USE_EXTERNAL_BLOB` 在 host-visible 模式启用 |
| 多 context / 多 ring / 多设备 | **未充分验证** | 本轮一个 context、一个队列；helper 支持 per-context ring idx fence；仅一个 virtio-uml GPU host-visible 窗口 |
| WSI / swapchain | **未测试** | 依赖 image/modifier/display；见下 |

对 headless Venus 的最小验收（instance、物理设备、device、pipeline、queue
submit、fence、compute 读回）已经满足。上表中 dma-buf guest export/import、
image/WSI 和显式 timeline semaphore 路径是“未验证/未实现”，不应被 compute PASS 掩盖。

### 6.2 完整图形 / GUI 栈

| 能力 | 状态 | 证据/影响 |
| --- | --- | --- |
| display / scanout / EDID | **未实现** | helper 只用 3 参数 headless 模式；`num_scanouts=0`，`[drm] KMS disabled`；无 `/dev/fb0`；5 参数 screen 模式未验证 |
| KMS / VT / fb0 | **未实现/未解决** | 内核配置 `DRM_VIRTIO_GPU_KMS=y` 但因 `num_scanouts=0` 关闭 KMS；当前 VT=n 基线；VT=y 参考内核此前已观察到丢失 console（见 `docs/gpu-kernel-config.md`）；VT 共存未做；无 fb0 |
| 输入 | **未实现** | helper/guest 无 input 路径 |
| dma-buf 零拷贝 / PRIME | **未验证** | guest `DMA_BUF`/`DMABUF_HEAPS` 配置存在；本轮未做 PRIME、guest dma-buf 导出/导入、`dma_map_resource` 的验证 |
| WSI / compositor / Wayland/X11 | **未验证** | 未启动 Xorg/Wayland/compositor；host/guest 缺 image modifier，显示路径无法声称可用 |
| Android app / 权限 / SELinux | **未验证** | helper 以 root（以及之前 GLES 阶段的 uid 2000）启动；zygote/untrusted_app SELinux 域未验证；只验证 3 参数 headless，Android 5 参数屏幕模式未验证 |
| display/EDID 与 hostmem 集成 | **未实现** | host-visible region 与 scanout/display 没有集成；本轮只验证 compute/内存路径 |
| 4 CPU / console / read-only rootfs | **已验证** | 本轮 boot 与 shutdown 检查通过 |

### 6.3 Host 侧驱动缺口及影响

- **`VK_EXT_image_drm_format_modifier` 缺失**（host Adreno 840 Vulkan 1.4.295）：
  - guest Venus 不暴露该扩展（`vk_probe` 为 0）；Mesa 日志明确
    `supports multi-plane wsi format modifiers: no`。
  - 影响：image/dma-buf 的 modifier 协商、scanout/display、WSI、跨设备 image
    零拷贝。**不是**本轮 init/buffer/compute 失败的原因；host-visible compute
    在此缺口下已通过。
- **`VK_EXT_external_memory_host` 缺失**：host Vulkan probe 缺；guest
  `vk_probe` 未列该项，按 Venus 转发 host 能力的语义推断 guest 也不暴露（未单独
  实测）。本方案不依赖它（blob 由 host Vulkan 分配，guest 映射 host
  dma-buf/shm）。它影响的是 guest 指针直接导入、guest-vram/UDMABUF 路线；该路线
  已放弃。
- **AHB**：host 有 `VK_ANDROID_external_memory_android_hardware_buffer`，但 guest
  Venus 不暴露（`vk_probe` 为 0）。Android AHardwareBuffer/App 互操作未实现；
  不是 headless compute 的必需项。Appine 的 AHB-over-dma-buf 方案针对无 dma-buf
  host，本机已有 dma-buf，不需要引入。
- **dma-buf 本体**：host-visible blob 的实际导出成功（两个 16 KiB buffer 为
  `fd_type=1` DMABUF），不存在“没有 dma-buf”的缺口。
- host Turnip 可在未来补 image modifier，但需要单独 bionic 构建；本轮未构建，
  也不作为当前路径的前提。

### 6.4 本轮实现中新发现的其他缺口/限制

- host-visible 窗口**不是常驻 RAM**：guest 用户态访问通过 UML stub mmap 正常；
  guest 内核对窗口的直接 map/`ioremap`/`kmap` 没有提供。依赖内核直接访问
  host-visible 内存的路径（例如某些 scanout/fb 或 dma-buf kernel 操作）会受限。
- transport 只支持 shmid 0..3（当前仅使用 1），只支持一个 host-visible GPU 窗口；
  窗口地址由 transport 选取，不来自 host。
- 只接受 `DMABUF`/`SHM` fd；`OPAQUE` fd 会被拒绝。Adreno 840 在本次路径中给出
  了可用的 DMABUF/SHM；若其他设备/内存类型只给 OPAQUE，host-visible mmap 会失败。
- 同步 ack（5 s 超时）让 helper 在 `RESOURCE_MAP_BLOB` 期间等待 guest IRQ；
  本轮未遇到 stall，但 guest 若无法及时服务 slave request，helper 命令处理会
  阻塞。这是未来可改成异步/批处理的地方。
- guest PTE 的 cache hint（`map_info`）不改变 host 对 dma-buf/shm 的映射属性；
  本轮 guest 选中的 host-visible 内存是 coherent 的（`VK_COMPUTE_MEMORY_COHERENT=1`），
  非 coherent host memory 的显式 flush/invalidate 行为未验证。
- `SHMEM_MAP`/`UNMAP` 使用 slave-request 通道（id 5/6），是 UML 专用适配；通用
  upstream vhost-user-gpu hostmem backend 若在主 socket 发送这些消息，当前
  transport 还不能处理。
- `VIRTIO_GPU_F_BLOB_ALIGNMENT` 不广告，`VIRTGPU_PARAM_BLOB_ALIGNMENT` 返回
  `-ENOENT`；Mesa fallback 1 正常工作。
- guest virtio-gpu 支持 `DRIVER_SYNCOBJ`/`DRIVER_SYNCOBJ_TIMELINE`；本轮只显式验证了
  fence/`vkWaitForFences`，没有单独的 timeline semaphore 用例。
- guest 驱动 `virtgpu_ioctl_getparam(VIRTGPU_PARAM_CROSS_DEVICE)` 仍因
  `has_resource_assign_uuid` 返回 1（既有行为）；跨设备 blob 共享并未验证，不
  应据此声称支持多 virtio 设备共享。
- `virtio_gpu_vram_map_dma_buf()`（dma-buf PRIME 导出）使用的
  `dma_map_resource()` 在本轮的 host-visible 计算路径中没有被触发/验证；这属于
  image/PRIME/零拷贝的待验证项。
- 7.3.1 关机 double-unplug 问题未修复，继续用 guest unbind workaround；见
  `docs/host-gpu-virgl.md`。
- 旧的 sealed-memfd、UDMABUF、guest LD_PRELOAD shim、guest-vram 路线均未使用，
  也未集成；它们不能作为本报告的已完成项。

## 7. 未完成项与后续建议

1. **lead 整合（已完成）**：内核 `um-arm64` 已快进到 `1c113f74`，helper `uml-gpu` `main`
   已快进到 `d728cdab`；主仓库 submodule 与文档已更新。GLES 与 host-visible Venus
   验收在本报告中已给出。
2. **dma-buf / image / WSI**：在 guest 测试项中增加 `vkCreateBuffer` 外部
   memory、PRIME 导出/导入、`virtio_gpu_vram_map_dma_buf()` 和 image
   modifier/AHB 路径；评估 host Turnip 或 AHB-over-dma-buf 是否需要引入。当前
   host 缺 `VK_EXT_image_drm_format_modifier`，不要把它误报为 init 问题。
3. **完整 GUI**：实现/验证 scanout、EDID、display 集成、KMS/VT 共存、fb0、输入、
   compositor/WSI、Android app 权限/SELinux。当前 VT=n 仍是 headless 基线。
4. **协议上游化**：若要让标准 vhost-user-gpu hostmem backend 也工作，需在
   virtio-uml 主 socket 上支持 backend request（或在 upstream 讨论 UML 的
   slave-channel 适配）；同时考虑把 SHMEM_MAP/UNMAP 与标准 feature 的兼容性写清。
5. **性能/鲁棒性**：把同步 ack 改为异步或批量；为大量 blob 的 `phys_mapping`
   查找做优化（当前线性表按页查询）；考虑 `get_shm_region` 的多 GPU/多 region
   扩展和窗口地址分配策略。
6. **可选特性**：补充 timeline semaphore 的显式验证、在明确需要时再广告 blob
   alignment；把 `VIRGL_RENDERER_USE_EXTERNAL_BLOB` 对 vrend/Venus 的影响记录在
   上游构建说明中。
7. 旧 `um-arm64-physmem-memfd` 实验分支仍只在本地；按用户决策不再走
   guest-vram/UDMABUF 路线。

## 8. 约束核对与交接

- 未改 canonical rootfs；未使用 host apt；未启动 GUI/Xorg/LightDM/XFCE。
- 未改 guest Mesa；未加载 LD_PRELOAD shim；未使用 guest-vram/UDMABUF 绕行。
- 未修改 `drivers/gpu/drm/virtio/*`；VT=n 配置和既有 VT=n/VT=y 内核产物未覆盖。
- 未修改主仓库提交；两个 submodule 分支/commit 已分别推送 fork/origin（非
  force push），Raymer 上游未推送。
- 设备写入仅 `/data/local/tmp`；新测试使用独立目录
  `/data/local/tmp/uml-gpu-hv`、`/data/local/tmp/uml-gpu-hv-gles`；测试用
  `/data/local/tmp/armbian.ext4` 只读；canonical `rootfs/armbian/armbian.ext4`
  未修改。第一次 runner 配置错误曾覆盖旧 `/data/local/tmp/uml-gpu` 的运行时日志，
  已用主机 baseline 副本恢复并核对哈希（见 5.5）。
- 测试结束后设备无 `gpu_device`/`virgl_render_server`/`linux-bionic` 残留；
  ADB 空闲，已交回 lead。
- 本文件已由 lead 整合；uml-gpu 的 README/patches 说明已在 `host-visible` 分支提交并
  随 `main` 合并。

## 9. 主要路径

- 设计/协议：本文件第 2 节；`uml-gpu/README.md` 的 “Host-visible Venus” 节；
  `uml-gpu/patches/README.md` 的 `uml-android-host-visible.patch` 节。
- 内核改动：`linux-um-arm64` 分支 `um-arm64-host-visible`，commit
  `1c113f7451ac1606581ef57b818a239a7124f6e5`。
- helper 改动：`uml-gpu` 分支 `host-visible`，HEAD
  `d728cdab516cd4f8a06aff4cd843380c42a4420d`（功能 commit
  `5530f722ab619f642c1ec8297ac3a6cceb765f2a`）。
- 内核产物/日志：
  `build/gpu-artifacts-hostvisible/linux-bionic`、
  `build/gpu-artifacts-hostvisible/build-bionic-20270101T091332Z.log`。
- helper 产物/日志：`uml-gpu/build/host-visible/artifacts/`、
  `uml-gpu/build/host-visible/build-android.log`、
  `uml-gpu/build/host-visible/artifacts/MANIFEST.txt`。
- host-visible 设备日志：`uml-gpu/build/device-test-hostvisible/`、
  `uml-gpu/build/host-visible-final.log`。
- GLES 回归日志：`uml-gpu/build/device-test-hostvisible-gles/`、
  `uml-gpu/build/host-visible-gles-final.log`。
- 上一阶段文档：`docs/host-gpu-venus.md`（历史阻塞证据）、
  `docs/host-gpu-virgl.md`、`docs/gpu-kernel-config.md`。
