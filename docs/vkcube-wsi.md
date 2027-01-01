# vkcube / WSI 试验记录（2027-01-01）

> **后续更新（2027-01-01）：** GUI 显示阶段已通过 VT=y 内核 + helper 虚拟屏幕验证
> LightDM/XFCE（见 [gui-display-bringup.md](gui-display-bringup.md)）；`vkcube`/WSI
> 本轮未重测。以下结论针对当时的 headless helper。

## 结论

Armbian rootfs 自带 `vkcube`（`vulkan-tools 1.4.341.0+dfsg1-1`，`/usr/bin/vkcube`），
但在当前 **headless host helper** 下无法完成呈现，因此 `vkcube` 测试暂时阻塞在
**显示/scanout** 能力，而不是 Venus、host-visible 或 GPU 初始化。

- `vkcube` 没有 `--headless` 参数；只支持 `--wsi xcb|xlib|wayland|display`。
- 当前 host helper 是 3 参数 headless 模式：`num_scanouts=0`、guest `[drm] KMS disabled`，
  所以 `--wsi display` 找不到任何 display。
- rootfs 没有 Xvfb / weston / sway / cage / xwayland；只有 `Xorg` / `vulkan-tools`。
- 通过 hostfs 临时注入 Ubuntu `xvfb` 后，`Xvfb :99` 可以启动，但 `vkcube --wsi xcb` 失败：
  Mesa 报 `No DRI3 support detected - required for presentation`，随后
  `demo_select_physical_device: Assertion 'demo->gpu_number >= 0' failed`。
  Xvfb 没有 DRI3，也没有与 virtio-gpu DRM render node 匹配的 GPU。
- Wayland WSI 需要带 `linux-dmabuf` 且与 guest virtio-gpu 同一 DRM 设备的 compositor；
  rootfs 无 Wayland compositor；纯 `wl_shm` 软件 compositor 也不会使用 Venus 的
  dma-buf 呈现路径。本次未安装/启动 Wayland compositor。
- 因此 **下一步是 GUI 显示阶段**：先实现 host helper 的 display/scanout/EDID（虚拟屏幕或
  Android 共享屏幕），让 guest 启用 KMS/fb0，再解决 VT 共存或 KMS/Wayland 路线并启动 XFCE。

## 设备实测证据

- 成功的内核/helper/Venus 基线仍全部 PASS（50 项 GPU 检查 + GLES 回归）；`vkcube` 是唯一失败项。
- `--vkcube --wsi display`（`uml-gpu/build/device-test-vkcube/`）：
  - `VKCUBE_RC=1`、stdout `Cannot find any display!`
  - guest `[drm] KMS disabled`，`DRM_CARD0_NODE=1`、`DRM_RENDERD128_NODE=1`
  - Mesa 已到达 `Virtio-GPU Venus (Adreno (TM) 840)` 并输出
    `supports multi-plane wsi format modifiers: no`
- `--vkcube --vkcube-wsi xcb --xvfb Xvfb`（`uml-gpu/build/device-test-vkcube-xvfb/`）：
  - `XVFB_READY=1`，`VKCUBE_RC=134`
  - Mesa：`No DRI3 support detected - required for presentation`
  - `vkcube: ./cube/cube.c:4324: demo_select_physical_device: Assertion 'demo->gpu_number >= 0' failed.`
- 这两次运行其余 50 项检查（console、4 CPU、无 panic、Venus compute、GLES、关机 unbind、
  无残留 helper）均 PASS；测试目录为 `/data/local/tmp/uml-gpu-vkcube*`，rootfs 只读，
  canonical rootfs 未修改。

## 新增的可选测试入口（`uml-gpu`）

`scripts/run-device-virgl-test.sh` 增加（均为 opt-in，不改变原有 `--host-visible` 行为）：

- `--vkcube`：运行 rootfs 自带 `/usr/bin/vkcube`，默认 `--wsi display`。
- `--vkcube-wsi WSI`：指定 `display|wayland|xcb|xlib`。
- `--xvfb BIN`：把本机 `Xvfb` 二进制推入 guest hostfs session 目录；仅在 `xcb/xlib` 时
  由 guest session 在 `:99` 启动（`Xvfb` 依赖 rootfs 已有的 `xserver-xorg-core` 模块/库）。
- `scripts/device/session-init.sh` 在 `uml_gpu_vkcube=<wsi>` 时记录 `vkcube --help`、
  运行 10 帧并输出 `VKCUBE_RC` / `vkcube.out` / `vkcube.err`。

`Xvfb` 来源：Ubuntu `resolute` `xvfb_21.1.22-1ubuntu1.3_arm64.deb`
（SHA256 `ceffa10172c315bdb7a5bd6ef2991c9352b6cf3fcdb5fc3afa019de46a153e18`），
解包到 `build/vkcube-pkgs/xvfb-root/`，只作为临时测试输入，未进 Git、未写入 rootfs。

## 复现命令

```sh
cd /home/ltg/linuxonandroid/uml-gpu
# display WSI
ART="$PWD/build/host-visible/artifacts" \
ADB="/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe" \
  ./scripts/run-device-virgl-test.sh --host-visible --vkcube \
  --kernel "$PWD/../build/gpu-artifacts-hostvisible/linux-bionic" \
  --dir /data/local/tmp/uml-gpu-vkcube \
  --logdir "$PWD/build/device-test-vkcube"

# Xvfb + XCB WSI
ART="$PWD/build/host-visible/artifacts" \
ADB="/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe" \
  ./scripts/run-device-virgl-test.sh --host-visible --vkcube --vkcube-wsi xcb \
  --xvfb "$PWD/../build/vkcube-pkgs/xvfb-root/usr/bin/Xvfb" \
  --kernel "$PWD/../build/gpu-artifacts-hostvisible/linux-bionic" \
  --dir /data/local/tmp/uml-gpu-vkcube-xvfb \
  --logdir "$PWD/build/device-test-vkcube-xvfb"
```

## 未完成 / 后续

- display/scanout/EDID 与 KMS/fb0（下一阶段）。
- VT 共存或 KMS/Wayland 无 VT 路线、Xorg/LightDM/XFCE 实际启动。
- image/WSI 与 dma-buf 零拷贝；host 缺 `VK_EXT_image_drm_format_modifier`。
- 输入、Android app/SELinux、Android 5 参数共享屏幕模式。
