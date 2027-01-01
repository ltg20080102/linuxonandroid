# UML nolibc 调研结论

> 日期：2027-01-01  
> 问题：UML 主内核能否开启 nolibc？是当前 7.3.1 版本不够新，还是 UML 不支持？

## 1. 结论

**不是“7.3.1 版本不够新”，而是当前上游没有实现/合入 UML host-side nolibc 支持。**

- 7.3.1、7.4、linux-next 以及 UML maintainer 树里都没有 `CONFIG_NOLIBC` / `UML_NOLIBC`。
- 有一个 **2025 年 Benjamin Berg 的 “Start porting UML to nolibc” 系列**，但：
  - 仍处于 **Changes Requested**；
  - 没有 v4 或合并记录；
  - 只是基础设施和两个 host 文件的局部试点，主 `linux` 二进制仍链接 libc。
- 因此目前不存在“打开某个配置项即可用 nolibc 编译 UML”的选项；升级到 7.4 或 linux-next 也不会出现。
- 架构上并非被禁止，但要把主二进制真正变成 libc-free，需要补 nolibc 的信号、线程/TLS、setjmp/longjmp 等运行库能力，工程量远大于一次版本升级。

## 2. 版本事实

截至 2027-01-01：

| 项目 | 版本 |
|---|---|
| linux mainline | 7.4 |
| 稳定线 | 7.3.11 |
| linux-next | next-20261229 |
| 本项目当前源码 | 7.3.1（Raymer 的 `um-arm64` 分支） |

本地 7.3.1 树：

```text
arch/um/Kconfig       没有 NOLIBC 选项
arch/um/Makefile      没有 nolibc 接入
```

上游 7.4 和 linux-next 的 `arch/um/Kconfig` / `arch/um/Makefile` 同样没有 NOLIBC 接入。

本地树中确实存在：

```text
tools/include/nolibc/
tools/include/nolibc/crt.h      NOLIBC_NO_RUNTIME
tools/include/nolibc/sys/ptrace.h
tools/include/nolibc/sys/uio.h
```

但这是 nolibc 运行库本身的准备，不等于 UML 主机侧已经接入。

## 3. 未合入的 UML nolibc 系列

- 作者：Benjamin Berg
- 时间：2025-09，v3 为 12 个 patch
- 标题：`[PATCH 0/9] Start porting UML to nolibc`（v1）；后续有 v2/v3
- 状态：**Changes Requested**，没有后续合并
- v3 实际只做了：
  - tools/nolibc 和编译器头文件的部分修正；
  - 让 UML 使用 `tools/include`；
  - 把 `--showconfig`、ptrace FP 寄存器访问等少量文件切到 nolibc；
  - 主二进制仍然链接 libc，没有“全量切换”补丁。

相关的 nolibc 信号支持也尚未合入：`tools/include/nolibc/signal.h` 仍只有 `raise()`，没有 `sigaction()`、`sigaltstack()`、`sigsetjmp()`。

## 4. 为什么 UML 主程序不能直接 nolibc

UML 主二进制是一个用户态程序，不只是“读内核配置的启动器”。它需要：

- `sigaction` / `sigaltstack` / `SA_SIGINFO` / signal restorer；
- `setjmp` / `longjmp` 在 host 栈之间切换；
- `__thread` TLS、每 vCPU 一个 pthread、`pthread_sigmask` / `pthread_sigqueue`；
- `malloc` / 地址空间管理；
- 部分路径的 `getaddrinfo`、NSS、动态加载能力。

本地源码可以验证：

- `arch/um/os-Linux/signal.c` 使用 `__thread` 保存信号状态；
- `arch/um/os-Linux/skas/process.c` 使用 `__thread` + `setjmp`/`longjmp`；
- `arch/um/os-Linux/helper.c` 和 `smp.c` 使用 `pthread_create`、`pthread_sigmask`、`pthread_sigqueue`。

这些能力在 nolibc 中目前不具备或不完整；尤其是线程/TLS 支持，维护者已明确表示不是短期目标。

`stub_exe` 的情况不同：它是 `arch/um/kernel/skas/stub_exe.c` 生成的极小静态 ET_EXEC，使用 `-nostdlib -static`，只负责每个 guest mm 的用户态 stub；它不需要 pthread/stdio/NSS。所以“stub_exe 可以无 libc”不能推导出“UML 主二进制可以无 libc”。

## 5. 当前可用路线

| 路线 | 状态 |
|---|---|
| Android NDK 静态 bionic | **已在本机验证成功**；NDK r30，4 KiB/SMP bionic 内核可启动 |
| aarch64 静态 glibc sysroot | 可用；需要 `CONFIG_STATIC_LINK=y` 和完整 glibc 交叉 sysroot |
| musl | 理论可行，但本 fork 没有支持/验证；不作为交付路线 |
| nolibc | 不可用；上游未合入完整实现 |

## 6. 对本项目的建议

1. **不要在当前 7.3.1 上继续寻找或尝试开启 nolibc。** 没有这样的配置，升级内核版本也不能立刻解决。
2. Android App/root 手机目标：优先使用 **Android NDK bionic**；当前 NDK r30 已实测构建成功并能启动 4 vCPU UML。
3. 如果保留 glibc 开发路线：继续完成你自己的 aarch64 glibc sysroot；构建会通过 `UM_SYSROOT=...` 使用它。
4. 除非未来明确把“libc-free UML”作为独立 R&D 项目，否则不建议投入 sigaction/TLS/pthread 的全量下游移植。

## 7. 证据链接

- [kernel.org 当前版本](https://www.kernel.org/)
- [UML nolibc v3 系列](https://lore.kernel.org/all/20250924142059.527768-1-benjamin@sipsolutions.net/)
- [Patchwork v3 状态：Changes Requested](https://patchwork.ozlabs.org/project/linux-um/patch/20250924142059.527768-9-benjamin@sipsolutions.net/)
- [nolibc NOLIBC_NO_RUNTIME commit](https://git.kernel.org/torvalds/c/3d66c4e14fbf)
- [Linux 7.4 arch/um/Kconfig](https://raw.githubusercontent.com/torvalds/linux/v7.4/arch/um/Kconfig)
- [nolibc signal handling 系列](https://lists.linaro.org/archives/list/linux-kselftest-mirror@lists.linaro.org/thread/A57WNZ2T3V3Z6LINTUEMN3Z4ECYCD626/)
