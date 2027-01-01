# 工作区基准与清理记录（2027-01-01）

> 目的：在进入 dma-buf 下一阶段前，清理旧编译、旧库、旧测试 rootfs 和不再
> 使用的镜像，只保留一套可继续开发和启动的基准。
> 工作区清理后主要占用：`rootfs/` 13 GiB、`build/` 2.3 GiB、`linux-um-arm64/`
> 2.1 GiB、`uml-gpu/` 140 MiB；WSL 文件系统使用从约 73 GiB 降到约 41 GiB。
> 本文是清理后路径的权威说明，历史报告里的旧路径可能已删除。

## 1. 保留的 rootfs 基准

| 项 | 路径 | 大小 | SHA256 / 说明 |
| --- | --- | ---: | --- |
| 可编辑文件树 | `rootfs/armbian/root/` | 5.4 GiB | Armbian 26.11.11 XFCE（Ubuntu 26.04），后续 rootfs 基准 |
| UML 启动镜像 | `rootfs/armbian/armbian.ext4` | 8 GiB sparse（5.4 GiB 占用） | `4d1d728d3a05968d2a04e0a7a5a82df5f1d365589e12af10abd70bed2014f9fa` |
| App 导入镜像 | `rootfs/armbian/armbian.ext4.gz` | 2.1 GiB | `397c97c58466c5cbce9adc519ff29cd3c645badd855157b9576d04b7978b2a05` |
| 元数据清单 | `rootfs/armbian/root.manifest` | 7.9 MiB | `0f84b0d77e9bad1acf5af597c0bb9c3ab09de2168ce54d2c05850c44faae45b8` |
| 哈希清单 | `rootfs/armbian/SHA256SUMS` | — | 以上三项 |

为什么同时保留 `.ext4` 和 `.gz`：`.ext4` 是 UML 直接启动/测试的原始镜像；
`.gz` 是 `dev.rajab.umlapp` 的 `Set up` 导入源，App 里固定校验这个 SHA256，
只保留 raw 镜像无法直接恢复重装流程。两者是同一基准的两种格式，不是两套
rootfs。

## 2. 保留的代码与构建基准

| 项 | 路径 / 值 |
| --- | --- |
| 主仓库 | `linuxonandroid` main（当前包含本次清理文档提交） |
| 内核 | `linux-um-arm64` main `be0c251`；App shell 分支 `fa4240d` |
| helper | `uml-gpu` main `9a59beb` |
| App 源码 | `build/app-shell`，本地分支 `um-arm64-app-shell` `978061b`；备份 `/home/ltg/linuxonandroid-backups/app-shell/` |
| App 最终 APK | `build/app-shell/build/app/uml-android.apk`，SHA256 `5d2430c318bcd892448ac8bf718272b6785af26258336e07e40dddcd2fe00b38`（含 opt-in AHB 路径） |
| main GUI 内核 | `build/gui-artifacts/linux-bionic`，SHA256 `3fed5c11aa355ae5046a7fc96976ef4ae1ca1f6f829fff7f4733bfd67af768be` |
| App shell 内核 | `build/app-kernel-artifacts/linux-bionic`，SHA256 `acf09ec70fbbde572a970e2432c3ac2d04231a03c56ceefd09b75ebdb7e5982e` |
| App stub | `build/app-kernel-artifacts/stub_exe_bionic`，SHA256 `e0806b97ed8bc9b9021eca327e07a0082d6d99ec1619ccb93a20c9506b2be1fe` |
| VT=n headless 内核 | `build/gpu-artifacts-vtoff/linux-bionic`，SHA256 `851f7d4ff9d54cc2c6fea8766d729dd20c8096f4a6fd5511f12fae5a2e8d70fb` |
| 网络基线 | `build/net-artifacts/`（`umnet_bionic`、`passt_bionic`、`passt-mtu1500_bionic`） |
| helper 最终产物 | `uml-gpu/build/gui/artifacts/`：gpu_device `b54f6078...`、libvirglrenderer `5489b7c2...`、render server `ef9d8dcd...` |
| helper host-visible 基线 | `uml-gpu/build/artifacts/` |
| 当前 O= 构建树 | `build/um-arm64-bionic-gui/`、`build/um-arm64-bionic-app/`（供增量重建和 App staging 使用） |
| 工具链 | NDK r30 `/home/ltg/android/ndk/android-ndk-r30`、`build/app-sdk/`、`build/sysroot/` |
| 参考源码 | `build/upstream/`、`uml-gpu/build/upstream/` |
| 设备验证证据 | `uml-gpu/build/device-test-gui-final/`（`--gui` 74 PASS）、`uml-gpu/build/app-shell-device/`（App 安装/启动日志与截图） |

`uml-gpu/build/` 下较小的历史证据目录（host-visible、Venus、vkcube、GUI 回归、
patch/probe 目录和日志）仍保留；旧的大体积测试帧目录已删除。

## 3. 已删除内容

### 3.1 Rootfs 与镜像

- `rootfs/candidates/`（14 GiB：RPi/Armbian 候选下载与提取工作区）
- `rootfs/debian13/`（6.2 GiB：旧 Debian 13 候选 rootfs）
- `rootfs/alpine/`（约 41 MiB：早期最小启动 rootfs）
- `rootfs/armbian/work/`（38 MiB：rootfs 构建中间产物）
- `build/armbian-guest/`（5.3 GiB：主机侧预注入 ext4；需要时可用
  `build/app-shell/make-armbian-image.sh` 重新生成）
- 设备 `/data/local/tmp` 中本项目旧内容（约 15 GiB）：`armbian.ext4`、
  `debian13.ext4`/`.gz`、`alpine.ext4`/`.gz`、`uml-gpu*` 测试目录、
  `um-net`、`linux-um-bionic-gpu`、`.uml`。
  设备上的 App 私有 `root.img`（8.0 GiB）和
  `/sdcard/Android/data/dev.rajab.umlapp/files/armbian.ext4.gz`（2.0 GiB）
  保留；其他项目在 `/data/local/tmp` 的文件（`droidvm*`、`disk-*.img`、
  `linux` 等）未动。

### 3.2 内核 / helper / 测试编译产物

- 旧内核 O= 目录：`build/um-arm64`、`build/um-arm64-bionic`、
  `build/um-arm64-bionic-gpu`、`build/um-arm64-bionic-gpu-vtoff`、
  `build/um-arm64-bionic-gpu-hostvisible`、`build/um-arm64-bionic-gui-repro`、
  `build/um-arm64-bionic-gpu-vtoff-memfd`
- 旧内核产物：`build/bionic-artifacts`、`build/gpu-artifacts`、
  `build/gpu-artifacts-hostvisible`、`build/gui-artifacts-repro`
- 旧测试/构建杂项：`build/aptcache`、`build/vkcube-pkgs`、`build/testsrc`、
  `build/hello-arm64`、`build/physmem-memfd-hostcheck`、`build/gpu-virgl-test`、
  `build/network/probe-fabiand-passt`、`build/network/probe-kvinwang-passt`、
  `build/network/passt-mtu1500.debug`
- 旧 helper stage 构建/测试帧：`uml-gpu/build/host-visible`、
  `uml-gpu/build/build`、`uml-gpu/build/venus-test`、
  `uml-gpu/build/device-test-gui-1` 到 `device-test-gui-6`

清理没有改动内核/helper/App 源码或 submodule 指针；主仓库只增加了本文、文档
清理说明和一条脚本注记。

## 4. 与脚本 / 文档的关系

- `scripts/make-rootfs-armbian.sh` 仍要求
  `rootfs/candidates/downloads/Armbian_26.11.11_Bananapim5_resolute_current_7.3.11_xfce_desktop.img.xz`
  及其 `.sha`，并会按需重建 `rootfs/candidates/work/armbian/root.part`。
  这些候选源已删除；若要从上游完整重建 rootfs，需要先重新下载官方镜像并
  恢复这些路径。现有的 `rootfs/armbian/root` + `root.manifest` + 两个镜像
  可直接使用和继续修改。
- `scripts/make-rootfs-debian13.sh` 和 `scripts/make-rootfs-alpine.sh` 对应的
  目标目录已删除；相关文档是历史记录。
- 历史报告中的旧路径（例如 `docs/armbian-gui-rootfs.md`、
  `docs/virtio-uml-host-visible.md`、`docs/build-environment.md`、
  `docs/gui-display-bringup.md`、`docs/android-shell-integration.md`
  中的部分产物）可能已不存在；以本文和 `README.md` 的链接为准。
- 当前保留的 `build/gui-artifacts`、`build/app-kernel-artifacts`、
  `build/gpu-artifacts-vtoff`、`build/net-artifacts` 与
  `uml-gpu/build/gui/artifacts` 可继续用于对比、回归或下一次构建。

## 5. 设备侧状态

- App 已安装并更新到 `0.24-linux`（最终 APK `abe6126c...`），`root.img` 与
  外部导入镜像完好；本轮清理不触碰 App 数据。
- 验证结束后 guest 已停止；当前设备无 `libvmlinux` / GPU helper / passt 残留
  进程。清理后 `/data` 可用约 245 GiB。
- 后续 dma-buf / App 验证前仍需按
  [android-shell-integration.md](android-shell-integration.md) 重新启动 guest。

## 6. 快速校验

```sh
cd /home/ltg/linuxonandroid
(cd rootfs/armbian && sha256sum -c SHA256SUMS)
sha256sum \
  build/gui-artifacts/linux-bionic \
  build/app-kernel-artifacts/linux-bionic \
  build/app-shell/build/app/uml-android.apk \
  uml-gpu/build/gui/artifacts/gpu_device
```
