# AHB 显示路径（P2 首版）实现与验证记录

> 日期：2027-01-01（Asia/Shanghai）
> 目标：按 [dma-buf-zero-copy-design.md](dma-buf-zero-copy-design.md) 第 7 节
> 的决策，先以 AHB 作为 Android 呈现目标，移除当前 GPU→CPU 回读和 App CPU
> 帧拷贝。P0 探针结果见 [p0-dmabuf-probe-results.md](p0-dmabuf-probe-results.md)。

## 1. 结论

**AHB 显示路径已在真机跑通**：helper 将 guest 的 VirGL scanout 资源 GPU blit
到 App 的 AHardwareBuffer，App 用 EGL 把 AHB 画到 SurfaceView。当前为 opt-in
（`debug.uml.ahb=1`），默认仍走原 memfd 路径；AHB 初始化失败时 App 会自动回退。

## 2. 实现

### 2.1 helper（`build/app-shell/android/gpu_device.c`）

- 新增 `UML_GPU_AHB_SOCKET` 环境变量：App 通过继承的 `SOCK_STREAM` socketpair
  把 fd 传给 helper；helper 在 `GPU ready` 之后、接受 UML 连接之前调用
  `AHardwareBuffer_recvHandleFromUnixSocket`。
- 用 `eglGetNativeClientBufferANDROID` + `eglCreateImageKHR(EGL_NO_CONTEXT,
  EGL_NATIVE_BUFFER_ANDROID, ...)` 创建 EGLImage，再调用
  `virgl_renderer_resource_import_eglimage` 导入为 vrend 资源
  （handle `0x7f000002`，format `VIRGL_FORMAT_R8G8B8A8_UNORM`），创建 helper 专用
  VirGL 上下文 `0x7f000001` 并 attach。
- `show()` 在 AHB 可用时构造一条 `VIRGL_CCMD_BLIT` 命令（源为 guest scanout
  resource，目标为 AHB resource，`PIPE_MASK_RGBA`），提交到 helper 上下文；
  用 `context_create_fence` + `virgl.poll()` 等待完成，然后写现有 `ready`
  eventfd 通知 App。原 CPU `transfer_read_iov` 路径保留为回退。
- 初始化结果通过 socket 回一个状态字节；失败时 helper 继续走原 memfd 路径。

### 2.2 App（`build/app-shell`）

- `app/native.c`：新增 `ahbCreate`（480×800 RGBA8，
  `GPU_FRAMEBUFFER|GPU_SAMPLED_IMAGE|COMPOSER_OVERLAY`）、`ahbDestroy`、
  `streamPair`、`ahbSend`（`AHardwareBuffer_sendHandleToUnixSocket` + 读状态字节）
  和 `presentAhb`（EGL window surface + GLES2 全屏纹理 quad，把 AHB 画到
  SurfaceView 并 `eglSwapBuffers`）。
- `app/src/Gpu.java`：新增 `startAhb`，把 AHB socket fd 作为额外 keep fd 传给
  helper，并设置 `UML_GPU_AHB_SOCKET`。
- `app/src/Guest.java`：当 `debug.uml.ahb=1` 且为 Linux guest + GPU 模式时创建
  AHB 和 stream socket，启动 helper 后发送 AHB handle；`render()` 在 AHB 模式下
  调用 `presentAhb`，否则仍调用原 `present`。
- `build-app.sh` 给 `libumlapp.so` 链接 `-lEGL -lGLESv3 -llog`；
  `build-virgl.sh` 给 helper 链接 `-lEGL -landroid`。

## 3. 真机验证（2027-01-01）

- 设备：Android 17 / byron / SM8850，KernelSU root，Adreno 840。
- 开启：`adb shell setprop debug.uml.ahb 1`；覆盖安装 debug APK（保留
  `root.img` 与外部镜像）；启动 Armbian XFCE。
- `gpu.log`：
  ```text
  AHB_WAIT=1
  AHB_RECV width=480 height=800 format=0x1 usage=0xb00 stride=768
  AHB_READY=1 resource=2130706434 ctx=2130706433
  AHB_BLIT shown=4 fmt=1 width=480 height=800
  ```
- `UmlAhb` logcat：`presentAhb first frame ok`。
- 截图：`uml-gpu/build/app-shell-device-ahb/ahb-screen-3.png`（268K，1116 种
  颜色）；与上一轮 memfd 路径截图 `uml-gpu/build/app-shell-device/host-screen-1.png`
  比较，guest 区域采样 101250 点中仅 99 点有差异、大差异 0 点（0.0%），方向与
  颜色一致。
- 第一次尝试黑屏，原因是 `eglCreateImageKHR` 传了当前 EGL context，返回
  `EGL_BAD_CONTEXT (0x3006)`；改为 `EGL_NO_CONTEXT` 后通过。
- 验证后已停止 guest，设备无 `libvmlinux`/GPU helper/passt 残留。

## 4. 产物与提交

| 项 | 值 |
| --- | --- |
| App 本地提交 | `build/app-shell` 分支 `um-arm64-app-shell` `84b9d7f`（未推送；备份 `/home/ltg/linuxonandroid-backups/app-shell/`） |
| APK | `build/app-shell/build/app/uml-android.apk`，SHA256 `5d2430c318bcd892448ac8bf718272b6785af26258336e07e40dddcd2fe00b38` |
| helper | SHA256 `1bf36ded798ce5513ca8b394c2208061e536815c1dbccc7e39d2439e94698a8d` |
| `libumlapp.so` | SHA256 `a5a3ebc36100f954c422b7d5ef19c01fd4177954d4090bbf1150c981e4985064` |
| 证据目录 | `uml-gpu/build/app-shell-device-ahb/`（`ahb-screen-3.png`、`gpu.log`、`logcat-ahb.txt`） |

## 5. 当前限制与下一步

- **单 AHB、无 Android fence 归还**：helper 每帧直接覆盖同一 AHB，App 消费期间
  可能被下一帧覆盖；还没有 App→helper 的 buffer release/fence 协议，也没有
  Surface 的 native fence 等待。下一步做双/三缓冲 + `SYNC_FD`/native fence。
- **App 呈现仍是 GPU blit 到 SurfaceView**：`presentAhb` 用 EGL 把 AHB 画到
  SurfaceView 的 buffer，再由 SurfaceFlinger 合成；还不是 HWC direct scanout。
- **只覆盖 VirGL/vrend scanout**：helper 的 `show()` AHB 分支要求 `shown` 是
  vrend 纹理；Venus scanout 尚未接入。
- **尚未移植到 `uml-gpu` patch/staging**：AHB helper 代码目前只在 App 工作树
  `build/app-shell/android/gpu_device.c`；`uml-gpu` 的 `patches/` 和
  `build/gui/artifacts/gpu_device` 仍是旧基线，`stage-uml-artifacts.sh` 会覆盖
  App 树里的 AHB helper。下一步把 AHB 整理成 `uml-gpu` patch 并更新 staging。
- **性能数据未采集**：目前只验证了画面正确，还没有对比 CPU 回读与 AHB 路径的
  帧时间/CPU 占用；需要补测（可复用 App 的 Check graphics 或加计时日志）。
- AHB `stride` 在设备上报告为 768（`desc.stride`），EGL 导入正常；后续若直接
  使用 CPU lock/AHB 布局需再核对。
