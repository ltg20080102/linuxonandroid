# 构建环境与工具链记录

> **工作区清理（2027-01-01）：** 旧 `build/um-arm64-bionic/` 与
> `build/bionic-artifacts/` 已删除；当前内核构建树/产物见
> [workspace-baseline.md](workspace-baseline.md)。

> 日期：2027-01-01  
> 目标：在 x86_64 WSL 上交叉编译 Linux 7.3.1 ARM64 UML 内核

## 1. 当前结果

| 项目 | 结果 |
|---|---|
| 内核仓库 | `Raymer8639/linux-um-arm64` |
| 分支 | `um-arm64` |
| 源码 commit | `a047b53f92007c87426135625df9f90fb13ec650`（`um-arm64-v0.4.2`） |
| 内核版本 | 7.3.1 |
| 编译器 | Ubuntu clang 21.1.8 |
| 链接器 | LLD 21.1.8 |
| Android NDK | `/home/ltg/android/ndk/android-ndk-r30`（r30，clang 21.0.0） |
| Host OS | Ubuntu 26.04.1 LTS，WSL2 |
| 构建结果 | `build/um-arm64/linux`，ARM64，静态链接，约 9.6 MB |
| 内核 SHA256 | `eb1a590b4a2c8c2ab916115204587acf06c95b8db1ca0254899e9e1481c76a74` |
| bionic 构建 | `build/bionic-artifacts/linux-bionic`，4 KiB page、SMP，已启动验证 |
| bionic SHA256 | `2fd907890acdb05cf2153a7ea2d097b68fa344b4d8c6240aec7b748d98059e9f` |

当前 `.config` 的关键值：

```text
CONFIG_STATIC_LINK=y
CONFIG_PAGE_SIZE_4KB=y
CONFIG_SMP=y
CONFIG_NR_CPUS=16
CONFIG_DEBUG_INFO_NONE=y
# CONFIG_UML_NET_VECTOR is not set
```

说明：

- **4 KiB guest page**：匹配手机宿主 4096 字节页。
- **SMP**：内核支持最多 16 个 CPU 槽位；实际设备数由 `ncpus=` 控制。
- **STATIC_LINK**：内核和 stub 链接为静态 glibc，可直接从 `adb shell` 执行。
- **UML_NET_VECTOR 关闭**：当前静态 glibc 构建路径中它涉及 NSS/dlopen；GPU 阶段不依赖网络。后续需要网络时，可改走 NDK/bionic 构建或重新评估这个组合。
- **DEBUG_INFO_NONE**：首轮工具链验证不生成 DWARF；当前不需要 `pahole`/BTF。

## 2. apt 是否足够

> 后续要求：**不再使用 apt**。当前 Android bionic 构建使用已安装的 NDK r30；
> glibc 构建使用用户自行安装的 sysroot。以下 apt 内容仅保留为早期 bootstrap 记录。

结论分两种情况：

### 2.1 内核 + adb shell 静态 glibc：需要 aarch64 sysroot

早期 bootstrap 中，apt 可以完成内核交叉编译，但**当前系统还缺少 aarch64 glibc sysroot/headers**。这也是第一次构建失败的原因：

```text
/usr/include/stdio.h:28: fatal error: 'bits/libc-header-start.h' file not found
```

需要的逻辑包：

```text
libc6-dev-arm64-cross
libc6-arm64-cross
linux-libc-dev-arm64-cross
libgcc-14-dev-arm64-cross
libgcc-s1-arm64-cross
```

当前 WSL 的 `sudo` 被 `no_new_privs` 禁止，无法直接系统安装。因此本工作区用 **apt 下载 .deb + 本地解包** 的方式构建了 sysroot：

```sh
mkdir -p build/aptcache build/sysroot
cd build/aptcache
apt-get download \
  libc6-dev-arm64-cross libc6-arm64-cross linux-libc-dev-arm64-cross \
  libgcc-14-dev-arm64-cross libgcc-s1-arm64-cross
cd ..
for d in aptcache/*.deb; do dpkg-deb -x "$d" sysroot; done
```

生成：

```text
build/sysroot/usr/aarch64-linux-gnu/include/
build/sysroot/usr/aarch64-linux-gnu/lib/
build/sysroot/usr/lib/gcc-cross/aarch64-linux-gnu/14/
```

如果 WSL 具备可用的 root/sudo，也可以直接安装交叉工具链，例如：

```sh
sudo apt-get update
sudo apt-get install -y gcc-aarch64-linux-gnu
```

系统级安装后，clang 可能直接找到交叉 sysroot；当前工作区不依赖这个前提，继续使用本地 sysroot 也可以复现。

### 2.2 Android App 的 bionic 版本：需要 NDK，apt 不够

Android App 进程使用 bionic，且 zygote 安装的 seccomp filter 会杀掉 glibc 启动所做的部分调用。要生成 App 内可执行的版本，需要：

- **Android NDK**（本机实测 r30；仓库文档原本写 r29）
- API 30
- 静态 bionic 链接

本机 NDK：

```text
/home/ltg/android/ndk/android-ndk-r30
NDK r30 (30.0.16248370)
clang 21.0.0
```

已用 NDK r30 构建 4 KiB + SMP 的 bionic 内核，并在手机上以
`seccomp=on ncpus=4` 启动成功，输出 `UMARM_BOOT_OK`。

当前已具备：

- `build/bionic-artifacts/linux-bionic`
- `build/bionic-artifacts/stub_exe_bionic`
- `build/bionic-artifacts/build-bionic-*.log`

注意：adb shell/root 下已验证通过；还没有在普通 Android App 的 zygote/seccomp 环境中运行。

### 2.3 关于 NOLIBC 与外部 sysroot

**当前不支持 UML 主内核 nolibc 构建。**

- 7.3.1、7.4、linux-next 都没有 `CONFIG_NOLIBC` / `UML_NOLIBC` 之类的 ARCH=um 选项；升级版本不会立即出现该选项。
- 上游有一个 2025 年 Benjamin Berg 的 UML-nolibc 系列，但仍是 **Changes Requested**，未合入，且只切换了少量 host 文件。
- 生成的 `linux` 本体是普通用户态 ELF，需要信号、线程、内存分配和 `printf` 等 libc 能力，不能按 `-nostdlib` 的 freestanding 方式直接构建。
- 只有内核嵌入的 `stub_exe` 是真正的无 libc 代码：它用 `-nostdlib -static` 构建，自己实现 syscall 入口。
- 当前受支持的主机 libc 路线是：
  - glibc：静态或动态，需要一个 aarch64 glibc sysroot；
  - bionic：静态，需要 Android NDK（本机 r30 已验证）。
- 现有上游工具链没有经过验证的 musl / nolibc UML 主机构建路线。

完整调研证据见 [nolibc-research.md](nolibc-research.md)。

**外部 sysroot 的用法：**

```
UM_SYSROOT=/path/to/aarch64-sysroot \
JOBS=4 ./scripts/build-um-arm64.sh
```

包装器要求该 sysroot 是 glibc 交叉 sysroot（包含
`usr/aarch64-linux-gnu/include`、`usr/aarch64-linux-gnu/lib` 和
`usr/lib/gcc-cross/aarch64-linux-gnu/14` 等布局）。如果安装的是 Android NDK，
则不是这个 glibc sysroot，应改走 NDK/bionic 构建路径。

> 当前工作区的 `build/sysroot` 是早期用 apt 下载包得到的临时 bootstrap。
> 后续按用户要求不再使用 apt；用户安装好正式 sysroot 后，以 `UM_SYSROOT` 指向该目录。

## 3. 工具链配置

### 3.1 编译器

- 系统 clang：`/usr/bin/clang`，21.1.8
- 系统 lld：`/usr/bin/ld.lld`，21.1.8
- 目标 triple：`aarch64-linux-gnu`，由内核 `LLVM=1` 自动设置
- 宿主工具：使用真实 `/usr/bin/clang`、`/usr/bin/clang++`，避免交叉 sysroot 污染 host program

### 3.2 clang 包装器

内核使用 `LLVM=1` 时会固定调用 `clang`。为了不改内核树，创建了：

```text
toolchain/bin/clang
toolchain/bin/clang++
```

包装器的作用：

- 仅当参数包含 `--target=aarch64-linux-gnu` 时，追加本地 sysroot。
- 仅对链接步骤追加 `-fuse-ld=lld`；纯编译步骤不追加，避免 `-Werror=unused-command-line-argument`。
- host 程序（例如 `mk_elfconfig`）不加 ARM64 sysroot，继续使用宿主 headers。

因此 host 工具必须通过 `HOSTCC=/usr/bin/clang`、`HOSTCXX=/usr/bin/clang++` 指定真实编译器。

### 3.3 NDK / bionic

```sh
cd /home/ltg/linuxonandroid/linux-um-arm64

NDK=/home/ltg/android/ndk/android-ndk-r30 \
API=30 JOBS=4 \
O=/home/ltg/linuxonandroid/build/um-arm64-bionic \
ART=/home/ltg/linuxonandroid/build/bionic-artifacts \
EXTRA_CONFIG="/home/ltg/linuxonandroid/config/um-arm64-page4k.config $PWD/tools/um-arm64/config/smp.config" \
bash tools/um-arm64/harness/build-bionic.sh
```

说明：

- 必须用 `bash` 运行；仓库里的 `build-bionic.sh` 没有可执行位。
- 传入 `page4k.config` 和 `smp.config` 后，bionic 构建得到 4 KiB page、`CONFIG_SMP=y`、`CONFIG_NR_CPUS=16`。
- NDK 版本 r30 比仓库文档要求的 r29 新；当前产物可启动。
- 构建日志会出现一条非致命警告：

  ```text
  Symbol _RNv...addr2line... too long for kallsyms (583 >= 512).
  Please increase KSYM_NAME_LEN both in kernel and kallsyms.c
  ```

  内核仍然构建成功并启动；如果后续需要干净的 kallsyms，可提高 `KSYM_NAME_LEN`。

## 4. 复现构建

### 4.1 一键脚本

```sh
cd /home/ltg/linuxonandroid
JOBS=4 ./scripts/build-um-arm64.sh
```

重新生成 baseline 配置并构建：

```sh
CONFIGURE=1 JOBS=4 ./scripts/build-um-arm64.sh
```

后续附加 GPU 等 Kconfig fragment：

```sh
EXTRA_CONFIG="config/gpu.config" JOBS=4 ./scripts/build-um-arm64.sh
```

### 4.2 手工命令

以下命令等价于脚本的核心步骤：

```sh
cd /home/ltg/linuxonandroid

export UM_SYSROOT="$PWD/build/sysroot"
export PATH="$PWD/toolchain/bin:$PATH"

make -C linux-um-arm64 O="$PWD/build/um-arm64" \
  ARCH=um SUBARCH=arm64 LLVM=1 \
  HOSTCC=/usr/bin/clang HOSTCXX=/usr/bin/clang++ -j4
```

首次配置使用：

```sh
make -C linux-um-arm64 O="$PWD/build/um-arm64" \
  ARCH=um SUBARCH=arm64 LLVM=1 arm64_defconfig

linux-um-arm64/scripts/config --file build/um-arm64/.config \
  -e STATIC_LINK -d UML_NET_VECTOR \
  -e PAGE_SIZE_4KB -d PAGE_SIZE_16KB \
  -e SMP --set-val NR_CPUS 16 \
  -e DEBUG_INFO_NONE -d DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT -d DEBUG_INFO

make -C linux-um-arm64 O="$PWD/build/um-arm64" \
  ARCH=um SUBARCH=arm64 LLVM=1 olddefconfig
```

## 5. 设备冒烟验证

为了确认静态 ARM64 ELF 能在手机上执行，构建了一个最小的静态 glibc hello 程序：

```sh
cat > build/hello.c <<'EOF'
#include <stdio.h>
int main(void) { puts("hi"); return 0; }
EOF
PATH="$PWD/toolchain/bin:$PATH" \
  clang --target=aarch64-linux-gnu -static -O2 build/hello.c -o build/hello-arm64
```

通过 Windows ADB 推送并执行：

```sh
ADB="/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe"
"$ADB" push '\\wsl.localhost\Ubuntu\home\ltg\linuxonandroid\build\hello-arm64' /data/local/tmp/hello
"$ADB" shell 'chmod 755 /data/local/tmp/hello; /data/local/tmp/hello'
```

实测输出：

```text
hi
```

这只验证静态 ARM64 ELF 能在本机 adb shell/root 下运行。完整 UML 启动见
[boot-bringup.md](boot-bringup.md)；NDK bionic 内核也已完成 adb shell/root 下 4 vCPU 启动验证。Android App 内的 bionic 执行尚未验证。测试文件随后已从设备的 `/data/local/tmp` 移除。

## 6. 当前未完成 / 下一步

- [ ] 加入 `virtio-gpu`/`UML_DMA_EMULATION`/`DRM_VIRTIO_GPU` 的 GPU Kconfig fragment，并重新构建。
- [x] 构建并启动最小 Linux guest，验证 7.3.1 UML 实际运行。
- [x] 确认 SMP：`seccomp=on ncpus=2/4` 已验证为 2/4 vCPU。
- [x] 使用已安装 NDK r30 构建 bionic 版本。
- [x] 验证 bionic 内核在手机 adb shell 下 4 vCPU 启动。
- [ ] 验证 bionic 内核在普通 Android App 进程内运行。
- [ ] 启动 GPU host bridge 移植和 Venus 验证。

## 7. 产物路径

| 路径 | 内容 |
|---|---|
| `linux-um-arm64/` | 7.3.1 源码树（commit `a047b53`） |
| `build/um-arm64/linux` | 静态 ARM64 UML 内核 |
| `build/um-arm64/.config` | 当前 kernel config |
| `build/um-arm64-bionic/` | bionic 构建目录（`O=`） |
| `build/bionic-artifacts/linux-bionic` | 4 KiB + SMP 的静态 bionic UML 内核 |
| `build/bionic-artifacts/stub_exe_bionic` | 对应 bionic stub |
| `build/sysroot/` | 本地 aarch64 glibc/libgcc sysroot |
| `build/aptcache/` | 下载的交叉 apt 包 |
| `toolchain/bin/` | clang/clang++ 目标包装器 |
| `scripts/build-um-arm64.sh` | 构建脚本 |
| `config/um-arm64-page4k.config` | 4 KiB guest page 配置片段 |
| `docs/nolibc-research.md` | nolibc 可行性调研结论 |
