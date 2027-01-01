# 启动验证：Alpine 最小 rootfs

> **工作区清理（2027-01-01）：** `rootfs/alpine/` 和旧 bionic 构建产物已删除；
> 当前 rootfs 基准为 Armbian，见 [workspace-baseline.md](workspace-baseline.md)。

> 日期：2027-01-01  
> 目标：先证明 7.3.1 ARM64 UML 能实际引导到 Linux 用户态，再进入桌面/GPU rootfs
>
> 2027-01-01 更新：Armbian 26.11.11 XFCE 图形 rootfs 也已用同一 bionic 内核完成 `/um-init` 4 vCPU 启动 gate（`ARMBIAN_GUI_BOOT_OK`）；GUI 显示未验证。详见 [armbian-gui-rootfs.md](armbian-gui-rootfs.md)。

## 1. 结论

启动通过。当前结果：

| 启动配置 | userspace 模式 | vCPU | 结果 |
|---|---|---|---|
| `init=/um-init`，不指定 seccomp | ptrace | 1 | `UMARM_BOOT_OK` |
| 加 `ncpus=2`，不指定 seccomp | ptrace | 1（回退） | `UMARM_BOOT_OK`，但 SMP 未启用 |
| 加 `ncpus=2 seccomp=on` | SECCOMP | 2 | `UMARM_BOOT_OK` |
| 加 `ncpus=4 seccomp=on` | SECCOMP | 4 | `UMARM_BOOT_OK` |
| NDK r30 bionic 内核，`ncpus=4 seccomp=on` | SECCOMP | 4 | `UMARM_BOOT_OK` |

关键结论：

- 7.3.1 内核能够从 UBD ext4 rootfs 启动，并执行 `/um-init`。
- `um-init` 成功挂载 `/proc`、`/sys`、`devtmpfs`、`devpts`，执行 `/um-command.sh`。
- 当前默认 userspace 模式是 **ptrace**；使用 `seccomp=on` 才进入 SECCOMP 模式。
- **ptrace 模式不支持 SMP**；需要 2 个或更多 vCPU 时必须显式加 `seccomp=on`。
- **2 vCPU 和 4 vCPU + SECCOMP 均启动成功**，日志中分别为 `cpu_count=2` / `cpu_count=4`。
- 用 Android NDK r30 构建的 **bionic 内核**也已用 4 KiB + SMP 配置启动成功，同样输出 `cpu_count=4` 和 `UMARM_BOOT_OK`。

## 2. 为什么先用 Alpine

第一版目标只是“启动成功”，不是最终桌面环境。Alpine 3.21.3 minirootfs：

- 下载约 3.7 MB，解包后很小；
- 自带 BusyBox、`/bin/sh`、`poweroff`；
- 可直接用 `mke2fs -d` 生成 ext4，不需要 loop mount 或 root；
- 适合先验证 UBD、ext4、proc/sys/dev 和 init 执行链。

最终要跑 3D/OpenGL/Vulkan 时，再换成 glibc 发行版（建议 Debian 13 或 Arch Linux ARM）并加入 Mesa/Vulkan；Alpine 只作为启动 gate。

## 3. rootfs 构建

脚本：

```sh
cd /home/ltg/linuxonandroid
./scripts/make-rootfs-alpine.sh
```

产物：

```text
rootfs/alpine/alpine.ext4       256 MiB ext4
rootfs/alpine/alpine.ext4.gz    ~4 MiB
rootfs/alpine/root/             解包后的 Alpine rootfs
```

镜像内额外放入：

- `/um-init`：来自 `linux-um-arm64/harness/um-init`
- `/um-command.sh`：打印内核、cmdline、CPU 数和内存信息

`um-init` 执行成功后输出：

```text
UM_COMMAND_EXIT=0
UMARM_BOOT_OK
```

## 4. 启动命令

### 4.1 推送和解压

内核路径：`build/um-arm64/linux`  
rootfs 路径：`rootfs/alpine/alpine.ext4.gz`

```sh
ADB="/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe"

"$ADB" push '\\wsl.localhost\Ubuntu\home\ltg\linuxonandroid\build\um-arm64\linux' /data/local/tmp/linux-um
"$ADB" push '\\wsl.localhost\Ubuntu\home\ltg\linuxonandroid\rootfs\alpine\alpine.ext4.gz' /data/local/tmp/alpine.ext4.gz

"$ADB" shell 'cd /data/local/tmp && chmod 755 linux-um && \
  gzip -dc alpine.ext4.gz > alpine.ext4'
```

### 4.2 单核启动（最小 gate）

```sh
"$ADB" shell 'cd /data/local/tmp && \
  HOME=/data/local/tmp TMPDIR=/tmp timeout 120 ./linux-um \
  mem=512M panic=-1 con=null con0=null,fd:1 \
  init=/um-init ubd0=alpine.ext4 root=/dev/ubda rw \
  2>&1 | cat > boot.out'
```

### 4.3 2 vCPU + SECCOMP（SMP 启动）

```sh
"$ADB" shell 'cd /data/local/tmp && \
  HOME=/data/local/tmp TMPDIR=/tmp timeout 120 ./linux-um \
  mem=512M ncpus=2 seccomp=on panic=-1 con=null con0=null,fd:1 \
  init=/um-init ubd0=alpine.ext4 root=/dev/ubda rw \
  2>&1 | cat > boot-smp-seccomp.out'
```

说明：

- `HOME` 必须设置；否则 UML 会尝试在 Android 只读位置创建 `//.uml`。
- `TMPDIR=/tmp` 让 guest RAM 落在 Android 的 tmpfs，而不是 `/data/local/tmp` 的 flash。
- `con=null con0=null,fd:1` 使用无输入的 Console，输出经管道写入设备文件。
- `panic=-1` 防止 guest panic 后自动重启造成误判。
- `init=/um-init` 是测试 init，不是 systemd。

### 4.4 拉回日志

```sh
"$ADB" exec-out cat /data/local/tmp/boot-smp-seccomp.out \
  > build/boot-alpine-smp-seccomp.log
tr -d '\r' < build/boot-alpine-smp-seccomp.log > /tmp/boot.log
mv /tmp/boot.log build/boot-alpine-smp-seccomp.log
```

## 5. 启动结果

### 5.1 单核

日志：[boot-alpine.log](../build/boot-alpine.log)

```text
Linux version 7.3.1-ga047b53f9200 ...
Userspace mode: ptrace
EXT4-fs (ubda): mounted filesystem ... r/w
VFS: Mounted root (ext4 filesystem) on device 98:0.
Run /um-init as init process
cpu_count=1
UM_COMMAND_EXIT=0
UMARM_BOOT_OK
reboot: Power down
```

### 5.2 2 vCPU + SECCOMP

日志：[boot-alpine-smp-seccomp.log](../build/boot-alpine-smp-seccomp.log)

```text
smp: Brought up 1 node, 2 CPUs
Userspace mode: SECCOMP
cpu_count=2
UM_COMMAND_EXIT=0
UMARM_BOOT_OK
reboot: Power down
```

### 5.3 2 vCPU 但未加 seccomp

日志会显示：

```text
SMP is not supported with ptrace userspace; running on 1 CPU instead of the 2 requested
Userspace mode: ptrace
cpu_count=1
```

这仍然能启动，但不能算 SMP 验证，也不能作为性能基线。

### 5.4 4 vCPU + SECCOMP

日志：[boot-alpine-4cpu-seccomp.log](../build/boot-alpine-4cpu-seccomp.log)

```text
smp: Brought up 1 node, 4 CPUs
Userspace mode: SECCOMP
cpu_count=4
UMARM_BOOT_OK
```

### 5.5 NDK r30 bionic 内核（4 vCPU）

日志：[boot-bionic-4cpu-seccomp.log](../build/boot-bionic-4cpu-seccomp.log)

```text
Linux version 7.3.1-ga047b53f9200 (um@arm64) ... Android clang 21.0.0
smp: Brought up 1 node, 4 CPUs
Userspace mode: SECCOMP
cpu_count=4
UM_COMMAND_EXIT=0
UMARM_BOOT_OK
reboot: Power down
```

这说明 NDK r30 的 bionic 静态内核不仅能编译，也能在手机 adb shell/root 下启动。尚未验证普通 App 进程（zygote/seccomp）内的执行。

启动命令与 4.3 相同，只需把 `./linux-um` 换成 `./linux-um-bionic`。

## 6. 当前观察

- 启动日志中有一条 non-fatal 的：

  ```text
  epollctl add err fd 12, Operation not permitted
  ```

  它未阻止 rootfs 挂载、init 执行和 marker 输出；后续可以专项检查它对应哪一个 console/fd。
- 首次启动 rootfs 为 rw，第二次启动日志出现 `EXT4-fs (ubda): recovery complete`，属于正常未干净卸载后的 journal recovery；不影响启动。
- 目前还没有 systemd、网络、图形库、显示服务器；这些属于后续 rootfs。

## 7. 下一步

1. 选定正式 rootfs：Debian 13 arm64（glibc、Mesa/Vulkan 生态完整）或 Arch Linux ARM（滚动 Mesa）。
2. 放入基本工具、`/proc`/`/sys` 挂载、网络（后续可切回 bionic/NDK 以启用网络）和显示入口。
3. 重新制作 rootfs，跑 `init=/um-init` 启动 gate。
4. 接入显示（umfb 或后续 virtio-gpu/固定显示服务）。
5. 再开始 GPU：Venus、Vulkan、dma-buf。

当前使用的启动参数建议固定为：

```text
ncpus=4 seccomp=on
```

实际可用核数受宿主与 `NR_CPUS=16` 限制；2 vCPU 和 4 vCPU 均已验证。

> 第 1 项（选定正式 rootfs）已由 Armbian XFCE 完成，见第 8 节；后续重点转为显示/GPU 通路。

## 8. Armbian XFCE 图形 rootfs

- 产物：`rootfs/armbian/root`（可编辑文件树）、`rootfs/armbian/armbian.ext4`（8 GiB）、`rootfs/armbian/armbian.ext4.gz`；构建脚本 `scripts/make-rootfs-armbian.sh`。
- 启动配置与 4.3 节相同，换用 bionic 内核与该 rootfs：`seccomp=on ncpus=4`、`init=/um-init`、`ubd0=armbian.ext4`、`root=/dev/ubda rw`、`mem=512M`。
- 结果：`smp: Brought up 1 node, 4 CPUs`、`ONLINE_CPUS=4`、`ARMBIAN_GUI_BOOT_OK`、`UMARM_BOOT_OK`；无 panic。日志：[boot-armbian-gui-bionic-4cpu-seccomp.log](../build/boot-armbian-gui-bionic-4cpu-seccomp.log)。
- systemd 可选探针也到达 `multi-user.target` 并输出 `ARMBIAN_GUI_BOOT_OK`；只有无 NFS/无 VT 的预期失败单元。日志：[boot-armbian-gui-bionic-systemd-4cpu-seccomp.log](../build/boot-armbian-gui-bionic-systemd-4cpu-seccomp.log)。
- 仍未验证图形界面：当前内核没有 `CONFIG_DRM`/`CONFIG_FB`/`CONFIG_VT`；用户态 XFCE/LightDM/Mesa/Vulkan virtio 组件存在，显示通路留到 GPU 阶段。
