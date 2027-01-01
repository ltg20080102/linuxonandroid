# 主机 VirGL/GLES GPU helper 验证报告

> **工作区清理（2027-01-01）：** 旧 `uml-gpu/build/build/` 编译目录已删除；
> 当前 helper 基准产物在 `uml-gpu/build/gui/artifacts/`，见
> [workspace-baseline.md](workspace-baseline.md)。

> 日期：2027-01-01（Asia/Shanghai）  
> 范围：只做 VirGL/GLES host GPU helper；未做 Venus、Turnip、Xorg/LightDM/XFCE、
> 显示或输入；未修改 `linux-um-arm64` 源码，也未覆盖现有 VT=n / VT=y 内核。
>
> **后续更新（2027-01-01）：** 同一仓库的 helper 已在 VirGL 阶段之后增加 Venus
> host 支持（`patches/uml-android-venus.patch`，virglrenderer 以
> `-Dvenus=true -Dvulkan-dload=true` 构建并附带 render server）。当前产物哈希、
> host Adreno Vulkan 扩展实测和 guest Venus 的内核阻塞见
> [host-gpu-venus.md](host-gpu-venus.md) 与 `uml-gpu/README.md`。本文保留
> VirGL/GLES 阶段记录；GLES 路径已在 Venus 构建下再次回归通过。

## 1. 结论摘要

**通过。** host helper 在手机 Adreno 840 上以 headless（无屏幕）模式启动，UML
通过 `virtio_uml.device=<socket>:16` 连上它；guest 出现
`/dev/dri/card0` 和 `/dev/dri/renderD128`，GLES 测试的 `GL_RENDERER` 明确为
`virgl (Adreno (TM) 840)`，绘制结果和像素回读都通过。

| 项目 | 结果 |
| --- | --- |
| 代码仓库 | `/home/ltg/linuxonandroid/uml-gpu`，`main`，commit `dfa8fc4142dd7e27645c9b3273ec63c4ead6f6b8`（已推送） |
| helper 源码 | `abhishek-raj/uml-android` @ `cdcdfc9ecf186b6cae02a4975e429781590bc15d`，未修改源码，按固定 commit fetch |
| 构建 | NDK r30（clang 21.0.0，API 29），virglrenderer 1.3.0（`-Dplatforms=egl`，Venus 关闭） |
| helper 启动 | `GPU ready`，headless 3 参数模式；root 与 uid 2000 均验证过启动 |
| UML 设备 | `Registering device virtio-uml.0 id=16`；`[drm] Initialized virtio_gpu ...`；`+virgl` |
| guest DRM | `/dev/dri/card0`、`/dev/dri/renderD128` 存在；无 `/dev/fb0`，`KMS disabled` |
| guest GLES | `GL_RENDERER=virgl (Adreno (TM) 840)`；`GLES_PROBE_OK=1`；中心红、角蓝 |
| console / CPU | `Initialized stdio console driver`、`Console initialized on /dev/tty0`；4 CPU；无 panic |
| 关机 | **有内核 double-unplug 缺陷**；通过 guest 关机前 unbind virtio-gpu 绕过，最终日志无 panic |
| Venus / 显示 / 输入 | 未实现、未运行、未验证 |

设备侧测试使用 `/data/local/tmp/armbian.ext4` 测试副本，以 `root=/dev/ubda ro`
只读挂载；host 的 canonical `rootfs/armbian/armbian.ext4` 未修改、未推送。

## 2. 来源、许可证与依赖

### 2.1 上游 helper

- 仓库：<https://github.com/abhishek-raj/uml-android>
- 固定 commit：`cdcdfc9ecf186b6cae02a4975e429781590bc15d`
- 使用文件：`android/gpu_device.c`、`android/virgl.h`、`android/uml_mailbox.h`、
  `android/virgl.patch`（通过 build 脚本 fetch 并校验 SHA256）
- 许可证状态：仓库**没有顶层 LICENSE 文件**。README 只说明 kernel/stub 为
  GPL-2.0-only（Linux syscall exception），Haven 的 passt 补丁为 GPL-2.0；
  `android/uml_mailbox.h` 有 `SPDX-License-Identifier: GPL-2.0-only`。本轮使用的
  `gpu_device.c`、`virgl.h`、`android/virgl.patch` 等 helper 文件没有显式 SPDX 头。
  helper 源码没有复制进 `uml-gpu` 仓库；仓库只保留带出处和 SHA256 的
  `patches/virglrenderer-android-egl.patch`。重新分发编译后的 helper 前，建议先向
  upstream 作者确认许可证。详见 `uml-gpu/THIRD_PARTY_LICENSES.md`。

### 2.2 构建依赖

| 组件 | 固定版本 | 许可证 / 用途 |
| --- | --- | --- |
| virglrenderer | 1.3.0，commit `ca50e008863837e094747a69974dde3ae148aeaa` | MIT；EGL 平台，Venus/Vulkan 关闭 |
| libepoxy | 1.5.10 | MIT；静态子项目，Android 上避免 GBM |
| Meson | 1.13.1（wheel，SHA256 固定） | Apache-2.0；仅构建工具，用 `PYTHONPATH` 运行，不使用 pip/venv |
| Android NDK | r30，clang 21.0.0 | Android NDK license；仅构建工具 |
| host GPU | Adreno 840 / Android 17 | 运行时提供 EGL/GLES |

### 2.3 本轮新增的工具

`uml-gpu` 仓库中新增：

- `scripts/fetch-deps.sh`：按固定 commit/哈希 fetch upstream、libepoxy、Meson；
- `scripts/build-android.sh`：构建 `libvirglrenderer.so` + `gpu_device`；
- `scripts/build-gles-probe.sh` 与 `guest/gles_probe.c`：guest 最小 EGL/GLES 测试；
- `scripts/device/run-gpu.sh`：设备侧启动顺序和 UML 参数；
- `scripts/device/session-init.sh`：通过 rootfs 既有 hostfs session 做 guest 探测；
- `scripts/run-device-virgl-test.sh`：ADB 推送、启动、拉日志和验收；
- `README.md`、`THIRD_PARTY_LICENSES.md`、`LICENSE`、`patches/README.md`。

## 3. helper 接口与运行条件

上游 helper 的用法：

```text
gpu_device LIBRARY SOCKET [SCREEN READY]
```

- `LIBRARY`：`libvirglrenderer.so` 路径。
- `SOCKET`：vhost-user Unix socket 路径。
- `SCREEN READY`：Android 共享屏幕帧内存 fd 与 frame eventfd；仅 upstream App
  的 5 参数屏幕模式使用。**本轮只验证 3 参数 headless 模式**。
- headless 模式不暴露 scanout/EDID；guest 看到 `[drm] KMS disabled`，没有
  `/dev/fb0`。
- 初始化使用 Android 默认 EGL display + surfaceless + GLES，无 GBM；运行期
  `dlopen` `libvirglrenderer.so`，由 Android 平台提供 EGL/GLES 和 GPU 驱动。
- 启动成功打印 `GPU ready`，只接受一个 UML 连接，UML 断开后退出；错误打印
  `FAIL: ...`。
- helper 本身没有 root 专用 API。完整测试以 root 运行；另外以
  `su shell`（uid 2000，KernelSU 上下文）验证了启动。本机 `/dev/kgsl-3d0` 和
  host GPU DRM 节点可访问；socket 所在目录必须可写。
- Android App/zygote 的 SELinux 域本轮未验证（upstream App 路径存在，但没有在
  本轮设备上运行）。

### 3.1 启动顺序和 UML 参数

顺序：**先启动 helper，等 `socket` 出现，再启动 UML**。UML 在 virtio 初始化时
连接 socket。

```text
virtio_uml.device=/data/local/tmp/uml-gpu/virgl-test/gpu.sock:16
```

格式为 `virtio_uml.device=<socket>:<virtio_id>[:<platform_id>]`；`16` 是
`VIRTIO_ID_GPU`。实际启动命令（VT=n 内核，4 CPU，512 MiB）：

```sh
cd /data/local/tmp/uml-gpu
setsid ./virgl-test/gpu_device ./virgl-test/libvirglrenderer.so \
    ./virgl-test/gpu.sock > virgl-test/helper.log 2>&1 </dev/null &
# 等 ./virgl-test/gpu.sock 出现
./linux-bionic mem=512M ncpus=4 seccomp=on panic=-1 \
    con=null con0=null,fd:1 console=tty0 init=/um-init \
    ubd0=/data/local/tmp/armbian.ext4 root=/dev/ubda ro \
    neoproot_session=/data/local/tmp/uml-gpu/session \
    virtio_uml.device=/data/local/tmp/uml-gpu/virgl-test/gpu.sock:16
```

`neoproot_session` 是 rootfs 里 `/um-init` 已有的 hostfs session 机制：它把 host
目录挂到 `/run/neoproot` 并运行其中的 `init.sh`，因此不需要修改 rootfs。

## 4. 构建与产物

```sh
cd /home/ltg/linuxonandroid/uml-gpu
./scripts/build-android.sh
./scripts/build-gles-probe.sh
```

构建脚本会：

1. fetch `abhishek-raj/uml-android`、virglrenderer、libepoxy、Meson 并校验 SHA256；
2. 将 `patches/virglrenderer-android-egl.patch` 以 `-p1` 应用一次；
3. 用 NDK r30 clang 以 `-Dplatforms=egl -Dbuildtype=release
   -Dcheck-gl-errors=false -Dc_link_args=-Wl,-z,max-page-size=16384` 构建
   virglrenderer；
4. 编译未修改的 `android/gpu_device.c`；
5. 生成 manifest 与 SHA256SUMS。

产物（在 `uml-gpu/build/artifacts/`，build 目录不进 Git）：

| 产物 | 大小 | SHA256 |
| --- | ---: | --- |
| `gpu_device` | 25,000 B | `5481a3c917bbbae7eeee1cdd663c2df7f291db058c91a64ad4e762d0a09e7eee` |
| `libvirglrenderer.so` | 1,716,456 B | `aed04cfb37881e597c21195e7a4bce77136e80ba290c0b9f939d8dda062f92fa` |
| `gles_probe`（测试用） | 72,360 B | `fece52513f8adf621f3c432e3119a10d187226858182603cd1b44e5fc73356e0` |

两次独立构建得到相同的 helper 哈希。`libvirglrenderer.so` 的 ELF 级依赖只有
`libm.so`、`libdl.so`、`libc.so`；EGL/GLES 由运行时 Android 平台提供。
`gpu_device` 是 Android bionic 动态可执行文件（`/system/bin/linker64`）。
完整构建记录在 `uml-gpu/build/artifacts/MANIFEST.txt`，构建日志在
`uml-gpu/build/build/`。

约束遵守：未使用 host apt/apt-get；没有用 pip/venv（Meson 用固定 wheel 解包后
`PYTHONPATH` 运行）；没有把二进制提交进 Git。

## 5. 设备侧验证

### 5.1 复现命令

```sh
cd /home/ltg/linuxonandroid/uml-gpu
ADB="/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe" \
    ./scripts/run-device-virgl-test.sh
```

脚本只通过 ADB 操作，推送 helper、库、VT=n GPU 内核、guest probe 和脚本到
`/data/local/tmp/uml-gpu`；根设备镜像 `/data/local/tmp/armbian.ext4` 以只读方式
启动，不推送也不修改 rootfs。最终一次运行 `RESULT=PASS`（23 项检查全部通过）。

### 5.2 关键输出

内核/console：

```text
Registering device virtio-uml.0 id=16 at /data/local/tmp/uml-gpu/virgl-test/gpu.sock
[drm] features: +virgl -edid -resource_blob -host_visible
[drm] features: -context_init -blob_alignment
[drm] KMS disabled
[drm] number of cap sets: 2
[drm] Initialized virtio_gpu 0.1.0 for virtio-uml.0 on minor 0
Initialized stdio console driver
Console initialized on /dev/tty0
smp: Brought up 1 node, 4 CPUs
UM_COMMAND_EXIT=0
UMARM_BOOT_OK
reboot: Power down
```

guest 设备与 GLES：

```text
GUEST_CPUS=4
CPUINFO_PROCESSORS=4
GUEST_ONLINE_CPUS=0-3
DRM_CARD0_NODE=1
DRM_RENDERD128_NODE=1
VIRTIO_GPU_BOUND=1
GL_VENDOR=Mesa
GL_RENDERER=virgl (Adreno (TM) 840)
GL_RENDERER_IS_VIRGL=1
GL_VERSION=OpenGL ES 3.2 Mesa 27.0.0~git202610251245.e737139f66-2+armbian2~resolute
GL_ERROR=0x0000
PIXEL_CENTER_RGBA=255,0,0,255
PIXEL_CORNER_RGBA=0,0,255,255
GLES_PROBE_OK=1
GUEST_VIRGL_PROBE_OK=1
```

测试程序 `gles_probe.c` 在 64x64 pbuffer 上清屏为蓝色、绘制红色三角形，再分别
读取中心和角像素；中心红、角蓝证明不是只看 `glGetString`，而是实际走了
virtio-gpu → virglrenderer → Adreno GLES 渲染并回读。

### 5.3 日志路径

- 最终成功（无 panic）：`uml-gpu/build/device-test/`
  - `runner.log`、`boot-gpu.out`、`session.log`、`gles.out`、`helper.log`
  - `inputs.txt`（内核/产物 SHA256）、`artifacts-MANIFEST.txt`
- 无 workaround 的 panic 复现：`uml-gpu/build/device-test-keep-bound/`
- 本轮 host 端 23 项检查输出：`uml-gpu/build/final-default-checks.txt`
  （`RESULT=PASS`；保存自 `run-device-virgl-test.sh` 的 stdout）
- helper 以 uid 2000 启动的证据：`uml-gpu/build/uid2000-helper-start.log`
- build manifest：`uml-gpu/build/artifacts/MANIFEST.txt`
- 设备端：`/data/local/tmp/uml-gpu/`（helper、库、内核、session、`boot-gpu.out`）

### 5.4 失败尝试与根因

1. **初期 `ubd0` 路径写错**：把 rootfs 指到了
   `/data/local/tmp/uml-gpu/armbian.ext4`，导致 VFS panic。改为
   `/data/local/tmp/armbian.ext4` 后正常启动。这是测试脚本错误，不是 GPU 问题。
2. **guest `/tmp` 只读**：`/um-init` 只把 `/run` 挂成 tmpfs，而 rootfs 以 `ro`
   启动，最初复制 probe 到 `/tmp` 失败（rc=127）。session 脚本挂载 tmpfs
   `/tmp` 和 `/dev/shm` 后通过。
3. **像素测试几何错误**：第一版三角形覆盖了角像素，导致把
   `PIXEL_CORNER_RGBA` 误判为红；改成中心小三角形后中心红、角蓝。是测试程序
   断言错误，不是渲染失败。
4. **关机 panic（真实内核问题）**：不做 workaround 时，guest 已完成
   `UMARM_BOOT_OK` 并在 `Powering off` 后 panic：

   ```text
   Kernel panic - not syncing: Kernel mode fault at addr 0x108, ip 0x6032e384
   pc : drm_client_sysrq_unregister+0x34/0xdc
   ...
   virtio_gpu_remove+0x20/0x58
   virtio_uml_remove+0x10/0x18
   ```

   根因：`virtio_gpu_shutdown()`（`device_shutdown` 阶段）和
   `virtio_gpu_remove()`（UML 清理 platform driver 时）各调用一次
   `drm_dev_unplug()`。第二次 `drm_dev_unregister()` 进入
   `drm_client_sysrq_unregister()` 时，DRM client list 已被第一次删除并写成
   `LIST_POISON`（0x100）；在 `CONFIG_MAGIC_SYSRQ=y` 下触发 fault。
   这是 7.3.1 内核/virtio-gpu 在 UML 关机路径上的 double-unplug 问题，不是
   host helper 的问题。

   **本轮 workaround**：`session-init.sh` 在关机前把 `virtio0` 从
   `virtio_gpu` unbind，使 `device_shutdown` 不再有 shutdown 回调，只剩一次
   DRM unregister。随后关机日志干净、无 panic。该 workaround 不改内核源码或
   内核产物，只在 guest 测试 session 中生效。`--keep-bound` 参数可复现上述
   panic；内核侧修复建议见 `uml-gpu/README.md`。

## 6. 未完成项与后续

- **Venus / Vulkan**：未构建、未启动、未测试；本轮 virglrenderer 明确
  `-Dplatforms=egl` 且 Venus 关闭。`[drm] features` 为
  `+virgl -resource_blob -host_visible`，没有 Venus blob/context 能力。
- **显示 / scanout**：只用 headless 3 参数模式；`KMS disabled`，guest 无
  `/dev/fb0`、`/sys/class/graphics` 为空。upstream 的 5 参数共享屏幕模式、
  Android app 显示、Xorg/LightDM/XFCE 均未验证；本轮没有启动任何 GUI。
- **输入**：未实现、未测试。
- **dma-buf / UDMABUF**：guest 中 `/dev/udmabuf`、`/dev/dma_heap/system` 存在，
  但未做 dma-buf/zero-copy 测试。
- **Android App 上下文**：只验证了 ADB root 与 uid 2000 shell 启动；zygote /
  untrusted_app SELinux 域未验证。
- **内核关机修复**：double-unplug 问题未修改内核（按本轮约束）；建议后续在
  `virtio_gpu_remove()` / `virtio_gpu_shutdown()` 中做幂等处理，或调整 UML
  teardown 顺序。仅关闭 `CONFIG_MAGIC_SYSRQ` 可避开当前崩溃，但不解决 double
  unplug 本身。

## 7. 约束核对

- 未修改 `linux-um-arm64` 源码；未覆盖当前 VT=n / VT=y 内核产物。
- host canonical `rootfs/armbian/armbian.ext4` 未修改；设备上 armbian 测试副本
  只读启动，未写回；ADB 仅操作 `/data/local/tmp/uml-gpu` 及该测试镜像。
- 未使用 host apt/apt-get；未启动 Venus、Xorg、LightDM、XFCE。
- 未修改主仓库 `docs/project-baseline.md`。
- `uml-gpu` 仓库已提交并推送到 `main`：commit
  `dfa8fc4142dd7e27645c9b3273ec63c4ead6f6b8`；未 force push；未提交大二进制。
- 本报告为新增文件；`project-baseline.md` 的整合留给 lead。

## 8. 主要文件入口

- helper 构建和运行说明：`uml-gpu/README.md`
- 许可证与 upstream 来源：`uml-gpu/THIRD_PARTY_LICENSES.md`
- 构建产物清单：`uml-gpu/build/artifacts/MANIFEST.txt`
- 最终测试日志：`uml-gpu/build/device-test/`
- 内核关机 panic 复现日志：`uml-gpu/build/device-test-keep-bound/`
- 代码提交：<https://github.com/ltg20080102/linux7.3.1-uml-gpu/commit/dfa8fc4142dd7e27645c9b3273ec63c4ead6f6b8>
