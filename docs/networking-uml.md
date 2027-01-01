# Android UML 网络通路（umnet + passt）调研、构建与设备验证

日期：2027-01-01

设备：`2605EPN8EC`，Android 17（SDK 37），`arm64-v8a`，宿主页大小 4096 B。
宿主 Android 内核：`6.12.69-android16-6-g43b5ab7e247d-abogki561813157-4k`。
WSL2 主机：`x86_64`，Linux `6.18.33.2-microsoft-standard-WSL2`。
NDK：r30，clang 21.0.0，target `aarch64-linux-android30`。

UML 内核：`build/bionic-artifacts/linux-bionic`
（Linux `7.3.1-ga047b53f9200`，SMP，static bionic，4 KiB guest page，
`CONFIG_UML_NET_VECTOR=y`、`CONFIG_IPV6=y`、`CONFIG_HOSTFS=y`、`CONFIG_STATIC_LINK=y`）。

结论：主机侧从源码用 NDK r30 重建了 `umnet`、`passt-bionic` 和 MTU launcher；
设备侧在 Alpine 与 Armbian 两个 guest 上验证了 DHCP、默认路由、DNS（A/AAAA）、
ICMP、IPv4 HTTP/HTTPS 和 IPv6 HTTPS，均 PASS，且没有残留进程。
Debian13 临时镜像的 `/um-init` hostfs-session 测试入口在 guest init 执行前返回
`UM_SESSION_ERROR=125`，Debian13 网络本身尚未验证（详见第 6 节）。
Android App（zygote/`untrusted_app`）内的执行权限/SELinux 与 Armbian systemd
网络自动化仍未验证。

本阶段最初按 lead 要求只做主机侧调研与构建、不访问 ADB；ADB 空闲后才进行设备侧
验证。全程未使用 apt/apt-get，未启动 GPU，未修改 `rootfs/armbian` canonical 镜像，
未改手机系统分区。所有设备侧写入仅限于 `/data/local/tmp` 下的测试目录和临时 rootfs。

---

## 1. 交付物与校验和

目录：`build/net-artifacts/`

| 产物 | 大小 (B) | SHA256 | 类型 |
| --- | ---: | --- | --- |
| `umnet_bionic` | 9,038,432 | `0b12338c14b495935ef20c6669d634b32059a8fd4c038e8d61fe072ca0239d03` | ELF64 AArch64，static，for Android 37，with debug_info，not stripped |
| `passt_bionic` | 9,687,496 | `8a80ac143dae1b203cfd49a4b574ec30a1091cec364702031b09ddd7fb00f118` | ELF64 AArch64，static，for Android 37，with debug_info，not stripped |
| `passt-mtu1500_bionic` | 888,896 | `6b35a37c0afd44cc027386cf1d1c1c72a713a2688c8b9426286bada992c17399` | ELF64 AArch64，static，for Android 37，stripped |

- 三个文件的 `PT_INTERP` 均不存在，所有 `LOAD` 的对齐为 `0x4000`（16 KiB），
  Android ABI note 存在。宿主页是 4 KiB；16 KiB 对齐在 4 KiB 页内核上可正常加载，
  设备侧已实测；该对齐也兼容 16 KiB 页设备。
- `file` 输出中的 `for Android 37` 来自 NDK r30 写入的
  `.note.android.ident`；`__ANDROID_API__` 实测仍为 30。项目现有 bionic 内核也带
  同一 Android 37 note，目标手机本身是 API 37；对更低 Android 版本的兼容性未单独验证。
- `umnet_bionic` 与 `passt_bionic` 保留调试信息；launcher 已 strip。
- `build/net-artifacts/SHA256SUMS` 与 `build/net-artifacts/NET-MANIFEST.txt`
  由构建脚本生成。后者记录构建时间、NDK、API、page size、passt 上游 commit、
  patch 路径、各资产 size/sha256/file。
- 构建日志：`build/net-artifacts/build-net-bionic-20270101T073643Z.log`、
  `build/net-artifacts/build-launcher.log`。连续两次从同一源码构建，三个产物
  SHA256 完全一致。

内核（未重建，使用工作区已有产物）：

| 文件 | 大小 (B) | SHA256 | 类型 |
| --- | ---: | --- | --- |
| `build/bionic-artifacts/linux-bionic` | 10,834,960 | `2fd907890acdb05cf2153a7ea2d097b68fa344b4d8c6240aec7b748d98059e9f` | ELF64 AArch64，static bionic，for Android 37，not stripped |

构建脚本与源码：

- `scripts/build-net-umnet.sh`：完整重现构建。
- `scripts/um-net-passt-mtu.c`：MTU launcher 源码（`f727c4b38fa45ce066f718a833e9f7e9ebf5ca178cc3b047ea26bd744afbfe24`）。
- `linux-um-arm64/tools/um-arm64/harness/umnet.c`：
  `f89f160dd5d5d6c63aa37f1ea1083b310cf241f257d5d691b317126e06ee6bb2`。
- `linux-um-arm64/tools/um-arm64/harness/passt-bionic.patch`：
  `a81502398704b791484b802eb39a21d18bd08b9960e5b474984e7150b468c002`。
- passt 上游基线：`7380393df27ec3ae4aacb40b6f9f25f75a11acf5`
  （本地 checkout：`build/network/passt-upstream`，构建时复制到
  `build/network/umnet-build/passt-src` 后应用 patch）。

已发布资产核对（未复用，但从 Release 下载并核对校验和）：

| 资产 | 大小 (B) | SHA256 | 类型 |
| --- | ---: | --- | --- |
| `um-arm64-v0.4.2/umnet` | 2,172,944 | `7683b4f8cba8cd403b889d8073cc47f390c0de699260d7ecb0f40f3479ce5ebb` | aarch64，static，for Android 30，NDK r29 |
| `um-arm64-v0.4.2/passt-bionic` | 2,727,104 | `2839fa00082a44a4a453e0e41b03783682d6862db0e1fb8e4a11aced77ef5e9a` | aarch64，static，for Android 30，NDK r29 |

两者与 Release 的 `SHA256SUMS` 一致（`build/network/release-check/SHA256SUMS`）。
本次没有直接使用这两个资产，原因是要从源码/NDK r30 重建并与项目 commit 对齐；
它们可以作为更小的替代物，MTU launcher 对二者都适用。`SHA256SUMS` 中的
`linux-bionic`、`stub_exe` 本次未下载，未做核对。

---

## 2. 架构：一条帧如何从 guest 到外网

```
guest                UML kernel                    umnet                     passt
vec0  <--frames-->   vector fd  <--SOCK_DGRAM-->   pump  <--SOCK_STREAM-->   tap
                                                   长度前缀加/去              |
                                                                      普通 TCP/UDP/ICMP socket
                                                                             |
                                                                         手机外网
```

### 2.1 UML vector 设备如何启动

- 内核命令行由 `umnet` 追加
  `vec0:transport=fd,fd=N,mac=02:00:00:00:00:01`。
- `arch/um/drivers/vector_kern.c` 的 `__setup("vec", vector_setup)` 在早期解析并
  保存该参数；`late_initcall(vector_init)` 遍历保存的参数，调用
  `vector_eth_configure()`，分配名为 `vec0` 的以太网设备并注册。
- 设备刚注册时是 **DOWN**。guest 执行 `ip link set vec0 up` 时才会进入
  `vector_net_open()`：
  - `uml_vector_user_open()` 按 `transport=fd` 调用 `user_init_fd_fds()`，
    读取 `fd=` 并把同一个继承 fd 同时作为 rx/tx；
  - 为 fd 注册 `um_request_irq()` 的 READ IRQ（以及 TX 时的 WRITE IRQ），
    启动 NAPI，然后开始收发帧。
- `umnet` 在 exec kernel 前对 UML 侧 fd 调用 `fcntl(fd, F_SETFD, 0)` 清除
  `FD_CLOEXEC`，保证 fd 能跨 exec 继承；它把 fd 编号写进上面的 `fd=N`。
- 因此 guest 的启动脚本必须先 `ip link set vec0 up`，再跑 DHCP；只存在 `vec0`
  而不 up 接口时，DHCP 不会发出。
- 本项目在 `arch/um/drivers/Kconfig` 中特意不再让 `UML_NET_VECTOR`
  `select MAY_HAVE_RUNTIME_DEPS`，否则 `CONFIG_STATIC_LINK` 不可用，bionic 静态
  内核就无法带 vector 网络。原因是 `getaddrinfo()` 只在 `gre`/`l2tpv3` 传输里
  出现；`fd` 传输不需要。工作区的 bionic 内核配置确有
  `CONFIG_UML_NET_VECTOR=y` 且 `CONFIG_STATIC_LINK=y`。

### 2.2 umnet 与 passt 的分工

| 组件 | 作用 | 关键点 |
| --- | --- | --- |
| `umnet` | UML vector `fd` 与 passt qemu socket 协议之间的帧格式转换 | UML: `SOCK_DGRAM`，一帧一个数据报；passt: `SOCK_STREAM`，每帧前加 4 字节大端长度；`umnet` 同时 fork/pump、传 fd、追加 `vec0:` 参数、等待 kernel 并清理 |
| `passt` | 用户态 TCP/IP 栈 | 以 `-f` 前台运行，`-F <fd>` 使用 umnet 给的 stream socket，`-t none -u none` 关闭所有入站转发；通过普通 socket 访问外网 |

`umnet` 给 passt 的参数由 `exec_passt()` 组装：

```
passt -f -F <fd> -t none -u none [v4/v6 额外参数] [-m 1500 由 launcher 追加]
```

环境变量 `PASST_ANDROID_NO_ISOLATION=1` 由 umnet 设置。passt 的 prepatched 模式
（`--fd` 是 inherited AF_UNIX SOCK_STREAM）会跳过 `nl_sock_init()`、`setgroups()`、
user namespace、mount/pivot_root 等 Android 上不可用的隔离步骤；它仍然安装自己的
seccomp 过滤器，并拒绝 root/setid 身份和 `--runas`。因此：

- 进程必须运行在普通 uid 下（手机上是 `shell`/2000，App 内是 App uid）。
- 以 root 的 `adb shell` 启动时，必须先 `su shell -c '...'` 或等价地降权；
  直接用 root 运行会被 passt 拒绝：

  ```text
  Prepatched mode requires a non-root, non-setid UID and GID
  ```

- App 不需要 root、CAP_NET_ADMIN、`/dev/net/tun`；也不需要命名空间创建权限。
  App 仍需自己的 `INTERNET` 权限（本次未在 App 内验证）。

### 2.3 IPv4/IPv6 与 FD 传递

- IPv4 helper 永远存在：
  `--addr 10.0.2.15 --mask 24 --gw 10.0.2.2 --dns <DNS>`。
- 加 `--ipv6` 时 umnet 再 fork 第二个、仅 IPv6 的 passt helper，默认
  `--ipv6-addr fd00::2/64 --ipv6-gw fe80::1`。它按 EtherType 分流：
  `0x86dd` 给 IPv6 helper，IPv4 和 ARP 给 IPv4 helper。
- IPv4 helper 退出会结束整个 run；IPv6 helper 退出只降级到 IPv4，umnet 打印
  `umnet: ipv6 helper exited ...`。
- `--ipv6-dns none` 关闭 IPv6 DNS 广告。本次测试让 IPv4 DNS 同时回答 A 和 AAAA；
  guest 有全局 IPv6 地址时可直接连 AAAA。
- IPv6 地址来自 passt 的 RA 或 guest 手工配置。项目 gate 采用手工配置以避免
  SLAAC 的地址不确定：

  ```sh
  sysctl -w net.ipv6.conf.vec0.accept_ra=0
  sysctl -w net.ipv6.conf.vec0.accept_dad=0
  ip -6 addr add fd00::2/64 dev vec0
  ip -6 route add default via fe80::1 dev vec0
  ```

  本次验证也采用这个方式，并等待 3 秒让地址退出 `tentative`。
- guest 设备名是 **`vec0`**，不是 `eth0`。

### 2.4 Android 宿主要求与 DNS

Android 上没有 `/etc/resolv.conf`，`passt` 不能自己发现 DNS；因此 umnet 必须
拿到 `--dns`。未给 `--dns` 时 umnet 的回退值是 `1.1.1.1`，但本机网络测试表明：

- 从 Android 侧直接使用公共 DNS（8.8.8.8、8.8.4.4、223.5.5.5、114.114.114.114）
  时，AAAA 查询被网络返回 `NXDOMAIN`（A 查询正常）。
- Android 当前 Wi-Fi 的活动 DNS 是 `10.6.6.6` / `10.5.5.5`，AAAA 查询正常返回。
- 只把公共 DNS 广告给 Alpine（musl）时，`getaddrinfo("example.com")` 失败，
  `wget` 报 `bad address`；改为活动 DNS 后 A/AAAA 和 HTTP 都成功。
  依据日志：`build/network/boot-net-alpine-8888.log`、
  `build/network/boot-net-dns-servers.log`、`build/network/boot-net-dns-switch.log`。

因此：

- **测试/部署时应把 Android 当前默认网络的活动 IPv4 DNS 传给 umnet。**
- ADB runner 用 `ip route get 1.1.1.1` 找到默认接口，再从
  `dumpsys connectivity` 的 `DnsAddresses` 取第一个 IPv4 地址（测试便利）。
- 真正 App 内应使用 `ConnectivityManager`/`LinkProperties.getDnsServers()`
  （或平台等价 API）取得当前网络 DNS，再通过启动参数传给 umnet。App 集成尚未完成。
- 本机还有一个目标地址问题：`example.com` 的某个 A 记录 `104.20.23.154` 在
  Android 侧 TCP 80 超时，`172.66.147.243` 正常；BusyBox wget 选中前者后会卡住，
  而 `curl` 会尝试其他地址。测试最终用 `neverssl.com` 和 `deb.debian.org`
  验证 DNS + HTTP/HTTPS，避免把宿主目标限制误判为桥接故障。

### 2.5 默认 guest 参数

| 项目 | 默认值 | 对应 umnet 参数 |
| --- | --- | --- |
| IPv4 地址 | `10.0.2.15/24` | `--addr`、`--mask` |
| IPv4 网关 / DNS 目标 | `10.0.2.2` | `--gw` |
| IPv4 DNS 广告 | 活动 Android DNS | `--dns` |
| IPv6 地址 | `fd00::2/64` | `--ipv6-addr` |
| IPv6 网关 | `fe80::1` | `--ipv6-gw` |
| MAC | `02:00:00:00:00:01` | `--mac` |
| IPv6 DNS | 关闭（本次） | `--ipv6-dns none` |

---

## 3. 构建

### 3.1 重现命令

```sh
bash scripts/build-net-umnet.sh
```

脚本行为：

1. 检查 `scripts/um-net-passt-mtu.c`、工作区 umnet 源码和 patch。
2. 如果 `build/network/passt-upstream` 不存在，`git clone` `https://passt.top/passt`；
   否则使用本地 checkout。强制 checkout 到上游基线
   `7380393df27ec3ae4aacb40b6f9f25f75a11acf5`，要求工作树干净。
3. 调用项目自己的 `linux-um-arm64/tools/um-arm64/harness/build-net-bionic.sh`，
   环境为 `NDK=<r30> SRC=<passt checkout> ART=build/net-artifacts
   O=build/network/umnet-build API=30 PAGE=16384`。
   该脚本复制 passt 源码到 `O/passt-src`，应用 `passt-bionic.patch`，用 NDK 编译
   `umnet` 和 `passt`，并检查 `PT_INTERP`、aarch64、static、Android note、
   `LOAD` 16 KiB 对齐。
4. 用 `clang --target=aarch64-linux-android30 -O2 -static
   -Wl,-z,max-page-size=16384` 编译 `scripts/um-net-passt-mtu.c`，并用
   `llvm-strip --strip-all` strip，生成 `passt-mtu1500_bionic`；再做同样的 ELF 检查。
5. 写 `SHA256SUMS` 与 `NET-MANIFEST.txt`。

本次第一次构建和再次构建的产物 SHA256 完全一致，因此可复现。

### 3.2 需要说明的点

- `passt-bionic.patch` 基准是上游 `7380393`，同时包含 passt-android 的
  prepatched-socket 合约与 prepatched IPv6 支持。工作区 patch 对这个基线
  `git apply --check` 通过。
- NDK r30 的 `file` 输出为 Android 37（ABI note 的 32 位描述值是 37），而
  `clang --target=aarch64-linux-android30` 导出的 `__ANDROID_API__` 是 30。
  项目已有的 `linux-bionic` 也是同一 NDK 结果，设备是 API 37。
- 主机侧协议 gate `linux-um-arm64/tools/um-arm64/harness/test-umnet.sh` 通过：

  ```text
  umnet mock integration passed
  ```

  该 gate 用 mock UML/mock passt 验证 `fd=` 参数、passt 参数、双向组帧、
  分段 stream 输入和子进程回收，不依赖手机。

- 本次没有修改 `linux-um-arm64` 内核源码，也没有修改其 `harness/build-net-bionic.sh`
  和 patch（只调用它们）。

---

## 4. 设备侧启动与验证步骤

### 4.1 前提与约束

- root fs 镜像在手机上的临时路径（本次）：
  - `/data/local/tmp/alpine.ext4`
  - `/data/local/tmp/armbian.ext4`
  - `/data/local/tmp/debian13.ext4`
- 本次产物和日志放在 `/data/local/tmp/um-net/`。
- 若 `adb shell` 的 `id -u` 是 0，先用 `su shell -c '...'` 降到 uid 2000；若
  `adb shell` 本来就不是 root（App/普通 Termux），直接运行。
- 需要 guest 能读 rootfs 镜像、执行 `/data/local/tmp/um-net` 下的 helper。
  测试目录设为 777 是为了让 UML process 写 `.uml/`；canonical rootfs 不动。
- guest 必须有 `ip`、DHCP 客户端；glibc Debian/Armbian 还要 `curl` 等。
  本次实际跑通的 Alpine 3.21、Armbian 26.11.11 带所需工具；Debian13 镜像树中也
  含 curl/dhcpcd，但本次没有跑到 probe。
- `vec0` 必须由 guest 先 `ip link set vec0 up`。
- 本次 `TMPDIR=/data/local/tmp/um-net/tmp` 在 f2fs 上，UML 启动时会警告
  `tempdir ... is not on tmpfs`；这是性能提示，不影响本次网络验证。生产上可改用
  tmpfs 路径。

### 4.2 一键设备验证（宿主执行）

```sh
ADB='/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe' \
ANDROID_SERIAL=595c95a1 \
bash scripts/um-net-device-test.sh --rootfs both --dns auto
```

- `--rootfs both` 依次跑 Alpine 与 Armbian；`--rootfs debian13` 单独跑 Debian13。
- 脚本自动：
  1. 检查本地产物，推送 `umnet`、`passt-bionic`、`passt-mtu1500`、`linux-bionic`；
  2. 在设备上对每个文件重新 `sha256sum` 并和本地比较；
  3. 用 `ip route get 1.1.1.1` + `dumpsys connectivity` 取活动 IPv4 DNS；
  4. 把对应 probe 推到 `/data/local/tmp/um-net/session/init.sh`；
  5. 用 `su shell` 启动 umnet，`init=/um-init`、`neoproot_session=...` 让
     `/um-init` 把 session 目录 hostfs 挂到 `/run/neoproot` 并执行 probe；
  6. 拉回 `build/network/device-net-<rootfs>.log`，按 `NET_PROBE_OK=1` 判 PASS；
  7. 检查设备上是否残留 `umnet`/`passt-bionic`/`linux-bionic` 进程。
- 默认参数：`mem=512M`、`ncpus=4`、`seccomp=on`、IPv4+IPv6、
  `--ipv6-dns none`、超时 190 秒。
- 可选：`--no-ipv6`、`--mem`、`--ncpus`、`--timeout`、`--logdir`。

本次运行结果：

```text
umnet_bionic: OK
passt_bionic: OK
passt-mtu1500_bionic: OK
dns=10.6.6.6 ipv6=1 ncpus=4 mem=512M
verdict=alpine PASS
verdict=armbian PASS
```

（完整输出：`build/network/device-test-run.out`。）

### 4.3 手工启动命令

下面的命令展示了脚本实际执行的 umnet 调用。`su shell` 只在 root ADB 下需要；
普通 App 进程不要使用它。

```sh
cd /data/local/tmp/um-net
su shell -c '
  cd /data/local/tmp/um-net &&
  HOME=/data/local/tmp/um-net TMPDIR=/data/local/tmp/um-net/tmp timeout 190 \
  ./umnet --dns 10.6.6.6 --ipv6 --ipv6-dns none \
          --passt ./passt-mtu1500 -- \
  ./linux-bionic mem=512M ncpus=4 seccomp=on panic=-1 \
      con=null con0=null,fd:1 init=/um-init \
      ubd0=/data/local/tmp/armbian.ext4 root=/dev/ubda rw \
      neoproot_session=/data/local/tmp/um-net/session \
      umnet_dns=10.6.6.6 umnet_ipv6=1
'
```

要点：

- `--dns 10.6.6.6` 是测试时的活动 Wi-Fi DNS；部署时换成当前活动 DNS。
- `--passt ./passt-mtu1500` 让 launcher 找同目录的 `passt-bionic`，并追加
  `-m 1500`。没有这个 launcher 时，Armbian 的 dhcpcd 会把 DHCP 下发的
  65520 MTU 写进路由，TCP 传输会停顿（见第 5 节）。
- `--ipv6 --ipv6-dns none` 是可选的；不要 IPv6 时删掉它们和 `umnet_ipv6=1`。
- `umnet_dns`、`umnet_ipv6` 只是测试 probe 读取的元数据，内核作为未知参数转交
  userspace，umnet/passt 不读取它们。正常启动可省略。
- umnet 会把 `vec0:transport=fd,fd=3,mac=02:00:00:00:00:01` 追加到上述内核命令行。
- 正常的 Armbian systemd 启动把 `init=/um-init` 和 session 部分换成
  `init=/lib/systemd/systemd`；`vec0` 会由 NetworkManager/systemd-networkd 管理。
  这条路径尚未验证（见第 6 节）。

### 4.4 guest 内最短验证命令序列

进入 guest（session probe 或 root shell）后：

```sh
ip link set vec0 up

# Alpine：
udhcpc -i vec0 -q -n -t 8 -T 2 -s /usr/share/udhcpc/default.script
# Debian/Armbian：
# dhcpcd -4 -t 25 vec0

ip -4 addr show vec0          # 期望 inet 10.0.2.15/24
ip -4 route                   # 期望 default via 10.0.2.2
cat /etc/resolv.conf          # 期望 nameserver <活动 DNS>

ping -c 2 -W 3 10.0.2.2       # 网关
ping -c 2 -W 3 1.1.1.1        # 外网 ICMP（本机可用）
nslookup example.com          # Alpine
# getent ahostsv4 example.com # glibc
wget -T 20 -q -O - http://neverssl.com/ | head
curl -4 -fsS -o /dev/null -w '%{http_code}\n' https://deb.debian.org/
```

IPv6（仅在 umnet 加 `--ipv6` 时）：

```sh
sysctl -w net.ipv6.conf.vec0.accept_ra=0
sysctl -w net.ipv6.conf.vec0.accept_dad=0
ip -6 addr add fd00::2/64 dev vec0
ip -6 route add default via fe80::1 dev vec0
sleep 3
ip -6 addr show vec0          # 期望 inet6 fd00::2/64
ip -6 route                   # 期望 default via fe80::1
ping -6 -c 2 -W 3 -I vec0 fe80::1
curl -6 -fsS -o /dev/null -w '%{http_code}\n' https://deb.debian.org/
```

说明：`curl -4 https://deb.debian.org/`、`curl -6 ...` 在本次都返回 HTTP 200；
`nslookup` 的 AAAA 需要活动 DNS。若用公共 DNS 代替活动 DNS，AAAA 可能被网络返回
NXDOMAIN，Alpine 的 musl 解析会失败，这不是桥接故障。

### 4.5 `/um-command.sh` 注入方式

- 对于使用本项目 `/um-init` 的测试/构建 rootfs，且不使用 hostfs session 时，
  `/um-init` 会执行镜像内的 `/um-command.sh`。
- 将 `scripts/um-net-guest-probe-alpine.sh`（Alpine）或
  `scripts/um-net-guest-probe-glibc.sh`（Debian/Armbian）安装为镜像的
  `/um-command.sh`，并在内核命令行传 `umnet_dns=<DNS>`（可选 `umnet_ipv6=1`），
  即可让 `/um-init` 自动执行网络验证并关机。probe 退出码用于 `UMARM_BOOT_OK`。
- 这两个 probe 是测试/启动 gate 载荷，不是生产环境的持久网络服务：
  - Alpine probe 会改写 `/etc/resolv.conf`；
  - glibc probe 会写 `/run/systemd/resolve/stub-resolv.conf` 和 dhcpcd 的
    `/var/lib/dhcpcd` lease/DUID；
  - 两个 probe 最后退出，`/um-init` 随后 poweroff，不会进入正常用户态。
- 生产 Armbian/Debian 的集成应通过 systemd-networkd/NetworkManager 配置 `vec0`
  的 DHCP，而不是把 probe 当 init。当前没有验证这条路（第 6 节）。
- 本次设备测试为了不修改 canonical rootfs，使用 hostfs session 而不是替换镜像的
  `/um-command.sh`。

### 4.6 宿主外网不可用时的回退（只记录，未实现）

如果手机没有可用外网、但 WSL 主机有：

- 可以在 WSL 上启动 HTTP/SOCKS 代理或 DNS 代理，用
  `adb reverse tcp:<port> tcp:<port>` 把 WSL 端口暴露到手机的 loopback；
  再让 guest 尝试通过 passt 的网关地址 `10.0.2.2:<port>` 访问该代理。
- 该方案需要确认 passt 对 `10.0.2.2` 的 TCP/UDP 到宿主 loopback 映射语义，并
  处理 HTTPS CONNECT、DNS（尤其是 DoH/DoT）与认证；本次没有实现、没有测试。
- 更简单的临时方案是先把手机接入可用 Wi-Fi；本次验证即使用手机自己的 Wi-Fi
  活动 DNS 与外网。
- 不要在未验证的网络上依赖 umnet 的默认公共 DNS 回退（1.1.1.1）；本机网络
  对公共 DNS 的 AAAA 查询返回 NXDOMAIN，Alpine/musl 会解析失败。

---

## 5. 已验证结果与关键发现

### 5.1 设备侧最终验证矩阵

| 运行 | guest | 参数 | 结果 | 日志 |
| --- | --- | --- | --- | --- |
| 2027-01-01 | Alpine 3.21 | mem=512M，ncpus=4，seccomp=on，IPv4+IPv6，DNS=10.6.6.6 | PASS | `build/network/device-net-alpine.log` |
| 2027-01-01 | Armbian 26.11.11 | 同上 | PASS | `build/network/device-net-armbian.log` |
| 2027-01-01 | Alpine 3.21 | mem=256M，ncpus=1，IPv4+IPv6，DNS=10.6.6.6 | PASS | `build/network/boot-net-alpine-final.log` |
| 2027-01-01 | Armbian 26.11.11 | mem=512M，ncpus=1，IPv4+IPv6，DNS=10.6.6.6 | PASS | `build/network/boot-net-armbian-final.log` |
| 2027-01-01 | Debian13 临时镜像 | mem=512M，ncpus=4，IPv4+IPv6 | FAIL（session，未运行到 probe） | `build/network/device-net-debian13.log` |

两个 4 vCPU runner PASS 日志（`device-net-alpine.log`、
`device-net-armbian.log`）中均能看到：

```text
Userspace mode: SECCOMP
smp: Brought up 1 node, 4 CPUs
Kernel command line: ... vec0:transport=fd,fd=3,mac=02:00:00:00:00:01 ...
```

即 4 vCPU、seccomp 模式、UML 启动以及 vector fd 网络设备均已进入。

Alpine 最终 PASS 的全部检查：

```text
NET_DHCP_OK=1
NET_ROUTE_OK=1
NET_DHCP_DNS_OK=1
NET_PING_GW_OK=1
NET_PING_INET_OK=1
NET_DNS_A_OK=1
NET_HTTP4_OK=1
NET_HTTPS4_OK=1
NET_IPV6_ADDR_OK=1
NET_IPV6_ROUTE_OK=1
NET_IPV6_PING_OK=1
NET_DNS_AAAA_OK=1
NET_HTTP6_OK=1
NET_PROBE_OK=1
```

关键输出：

```text
udhcpc: lease of 10.0.2.15 obtained from 10.0.2.2, lease time 4294967295
    inet 10.0.2.15/24 scope global vec0
default via 10.0.2.2 dev vec0  metric 203
nameserver 10.6.6.6
```

Armbian 最终 PASS 的全部检查：

```text
NET_DHCP_OK=1
NET_ROUTE_OK=1
NET_ROUTE_MTU_OK=1
NET_RESOLVER_OK=1
NET_PING_GW_OK=1
NET_PING_INET_OK=1
NET_DNS_A_OK=1
NET_HTTP4_OK=1
NET_HTTPS4_OK=1
NET_IPV6_ADDR_OK=1
NET_IPV6_ROUTE_OK=1
NET_IPV6_PING_OK=1
NET_DNS_AAAA_OK=1
NET_HTTPS6_OK=1
NET_PROBE_OK=1
```

关键输出：

```text
vec0: leased 10.0.2.15 for infinity
    inet 10.0.2.15/24 brd 10.0.2.255 scope global noprefixroute vec0
default via 10.0.2.2 dev vec0 proto dhcp src 10.0.2.15 metric 1003 mtu 1500
GUEST_ROUTE_MTU=1500
nameserver 10.6.6.6
HTTP4=200 ip=100.20.100.155 size=6365
HTTPS4=200 ip=151.101.90.132 size=1876
HTTPS6=200 ip=2a04:4e42:15::644 size=1876
```

即 DHCP 租约、路由、DNS、IPv4/ICMP、IPv4 HTTP/HTTPS、IPv6 地址/路由/ICMP、
AAAA、IPv6 HTTPS 全部通过。Armbian 的 `NET_ROUTE_MTU_OK=1` 是使用 MTU launcher
的直接结果。

### 5.2 MTU 发现：不修就 TCP 停顿

这是本次最重要的设备侧发现。第一次验证 Armbian 时，HTTP 请求返回 200，但传到
1076/6365 字节后超时；`ip -4 route` 显示：

```text
default via 10.0.2.2 dev vec0 proto dhcp src 10.0.2.15 metric 1003 mtu 65520
10.0.2.0/24 dev vec0 proto dhcp scope link src 10.0.2.15 metric 1003 mtu 65520
3: vec0: ... mtu 1500 ...
```

原因链：

1. `passt` 在 socket 模式下把 DHCP/NDP 的 interface MTU 从“L2 最大帧”推算，
   对 inherited socket link 得到 65520。
2. Armbian 的 `dhcpcd` 会采纳 DHCP option 26（interface MTU），把它写到路由上。
3. `vec0` 的真实 MTU 是 1500；路由 MTU 65520 让 TCP 发送路径与 UML 1500 MTU
   不一致，产生停顿。
4. 手工 `ip route replace default via 10.0.2.2 dev vec0 mtu 1500` 后，
   同一 HTTP 请求立即完整拿到 6365 字节，HTTPS 也 200。

复现日志：

- 未修：`build/network/boot-net-armbian-mtu.log`，
  `HTTP4_BEFORE=200 ... size=1076`，路由 `mtu 65520`。
- 手工修后：同一日志后续 `HTTP4_AFTER=200 ... size=6365`。
- 用 launcher `-m 1500` 启动：`build/network/boot-net-armbian-mtu1500.log`，
  路由 `mtu 1500`，HTTP/HTTPS 完整成功。

处理建议：

- **推荐**：让 umnet 直接向 passt 传 `-m 1500`（或与 vec0 MTU 匹配的值）。
  当前未改项目源码，给出一个独立 launcher：
  `umnet --passt ./passt-mtu1500`。launcher 是静态 bionic，读取
  `/proc/self/exe` 找 sibling `passt-bionic`，追加 `-m 1500`；可用
  `UM_PASST_MTU` 覆盖 MTU，`UM_PASST_BINARY` 覆盖 passt 路径。
- **guest 侧替代**：dhcpcd 配置 `nooption interface_mtu`（或用
  `dhcpcd -O interface_mtu`）；systemd-networkd 的 `[DHCPv4] UseMTU=no`；
  NetworkManager 对应忽略 DHCP MTU 的设置。以上替代方案本次没有在 systemd
  路径验证。
- Alpine 的 udhcpc 默认脚本没有应用该 MTU，因此 Alpine 没暴露问题；但为统一
  和防止其他 glibc 风格 DHCP 客户端中招，仍建议使用 launcher。

### 5.3 DNS 发现

- 公共 DNS 的 AAAA 在 Android 直连查询下返回 NXDOMAIN；活动 DNS 返回正常 AAAA。
- Alpine musl 在只有公共 DNS 时 `getaddrinfo` 失败；活动 DNS 时成功。
- `example.com` 的 `104.20.23.154` 在 Android 侧 TCP 80 超时，另一 A 记录
  `172.66.147.243` 正常；最终用 `neverssl.com` / `deb.debian.org` 验证。
- 结论：必须把活动 Android DNS 传给 umnet；App 应从
  `ConnectivityManager` 取，不应硬编码公共 DNS。当前 ADB runner 只是测试实现。

### 5.4 Debian13 临时镜像失败

用相同的宿主 runner 跑 `/data/local/tmp/debian13.ext4` 时，guest 只走到：

```text
Run /um-init as init process
UM_SESSION_ERROR=125
```

没有执行 probe，因此 Debian13 的 DHCP/DNS/HTTP 未被验证。补充检查：

- 该设备镜像中的 `/um-init` 与工作区候选文件内容一致
  （SHA256 `13de6703bf4f90ff8575e0f08971829675f6bff645af60c234ffd5e302a44382`），
  即不是 `/um-init` 版本缺少 session 支持。
- 同一个 host session 目录、同一个 `/um-init` 与 kernel 在 Alpine/Armbian 上正常；
  所以失败与 Debian13 镜像环境有关。
- Armbian 的 util-linux 是 2.41.3，Debian13 临时镜像的是 2.41.5；怀疑差异落在
  `/um-init` 的 session 分支（先 `mount -t tmpfs tmpfs /run`，再
  `mount none /run/neoproot -t hostfs -o "$session"`）在 Debian13 用户态下的
  hostfs/挂载行为上。**该怀疑尚未验证到具体步骤**；本次也没有得到可用的
  Debian13 交互 shell 来手工复现挂载。
- 处理方向：在 Debian13 临时镜像上直接验证
  `mount -t hostfs -o "$session" none /mnt`；若确认为挂载命令行/新挂载 API
  差异，改用镜像 `/um-command.sh`（不走 session）或重建带网络 gate 的 rootfs；
  重新验证 Debian13 的网络。glibc 网桥能力已由 Armbian 覆盖，但 Debian13 自身
  仍需单独验收。
- 失败日志：`build/network/device-net-debian13.log`、`build/network/device-test-debian13.out`。

### 5.5 其他验证

- `passt_bionic --version` 在手机上可执行，输出
  `passt 2026_10_02.cba3570-15-g7380393-bionic`。
- `umnet` 在手机上可执行并打印 usage。
- `test-umnet.sh` 主机协议 gate 通过（见 3.2）。
- 每次运行后设备上没有残留 `umnet`/`passt-bionic`/`linux-bionic` 进程；
  runner 有残留检查。
- 设备侧测试只写入 `/data/local/tmp/um-net` 临时目录和测试 rootfs 的运行态文件；
  `rootfs/armbian` canonical 镜像未改动，`project-baseline.md`、
  `boot-bringup.md`、Armbian 文档未改动。

---

## 6. 未完成项与风险

1. **Android App 内验证（最高优先）**：本次在 root ADB 下用 `su shell`
   降到 uid 2000 验证，上下文是 `u:r:ksu:s0`，不是普通 App 的 zygote/
   `untrusted_app`。仍未验证：
   - App 从 `nativeLibraryDir` exec 静态 bionic 的 `umnet`/`passt`/launcher；
   - App 的 seccomp filter 是否允许 UML kernel 和 passt 的全部 syscall；
   - passt 自带 seccomp 与 App 外层 seccomp 的叠加；
   - App 的 `INTERNET` 权限、per-UID 网络规则、VPN/Private DNS 的影响；
   - SELinux 对 socketpair/fork/exec/hostfs/ubd 文件访问的具体策略。
   bionic 静态构建解决了 glibc 在 zygote seccomp 下 `rseq`/`set_robust_list`
   被杀的问题，但不能替代 App 内实测。
2. **Armbian systemd 自动网络**：本次通过 `/um-init` + dhcpcd 验证了 Armbian
   用户态网络工具；没有 boot `init=/lib/systemd/systemd` 并验证
   NetworkManager/systemd-networkd 自动给 `vec0` 做 DHCP。生产使用预期走
   systemd 网络；需要验证：
   - `vec0` 被 NM/networkd 自动管理并获得租约；
   - DHCP 提供的 MTU（现在由 launcher 变为 1500）在各网络后端被正确处理；
   - systemd 启动顺序、`/etc/resolv.conf`（systemd-resolved）与 DNS 解析。
3. **Debian13 网络**：临时镜像的 session 入口失败（第 5.4 节）。需要通过
   `/um-command.sh`、systemd 网络或重建 rootfs 另行验证。
4. **App 的 DNS 集成**：没有实现从 Android `ConnectivityManager` 到 umnet
   `--dns` 的传递；ADB runner 的 `dumpsys connectivity` 只是测试脚本。
   如果 App 硬编码公共 DNS，本机网络会触发 AAAA NXDOMAIN 和 Alpine 解析失败。
5. **MTU 修复的位置**：当前用独立 launcher 绕过；长期应在 umnet 里为 socket
   link 明确传 `-m 1500`（或可配置的 guest MTU），并补充 host 协议 gate 对
   该参数的检查。launcher 需要额外 exec 一层，并需要在 App 内验证可执行性。
6. **回退代理**：WSL 代理 + `adb reverse` 仅作为方案记录，没有实现/测试。
7. **IPv6 降级路径**：在支持 IPv6 的 Wi-Fi 上验证了 IPv6；没有在无 IPv6 外网
   的宿主上验证 umnet IPv6 helper 退出后的 IPv4-only 降级（项目已有的
   `--link-only`/降级证据可另行引用）。
8. **性能/长稳**：本次未做吞吐或 soak/故障注入；项目的 `docs/evidence/`
   已有历史记录，本次没有复测。

---

## 7. 复现与验证命令汇总

```sh
# 1) 主机侧构建（NDK r30，无需 apt）
bash scripts/build-net-umnet.sh

# 2) 项目自带的 umnet 协议 gate（主机，mock UML/passt）
cd linux-um-arm64/tools/um-arm64/harness && sh test-umnet.sh

# 3) 设备侧 Alpine + Armbian（自动取活动 DNS，IPv6 默认开）
ADB='/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe' \
ANDROID_SERIAL=595c95a1 \
bash scripts/um-net-device-test.sh --rootfs both --dns auto

# 4) Debian13（当前会因镜像 session 入口失败；见 5.4）
ADB='/mnt/d/bootloaderbreak/极光の粗粮17MAX一键解锁bl/adb.exe' \
ANDROID_SERIAL=595c95a1 \
bash scripts/um-net-device-test.sh --rootfs debian13 --dns auto

# 5) 仅 IPv4
ADB=... ANDROID_SERIAL=... \
bash scripts/um-net-device-test.sh --rootfs both --dns auto --no-ipv6
```

相关日志（相对工作区）：

| 日志 | 内容 |
| --- | --- |
| `build/network/device-test-run.out` | Alpine+Armbian runner 汇总 |
| `build/network/device-net-alpine.log` | Alpine 4 vCPU、IPv6 最终日志 |
| `build/network/device-net-armbian.log` | Armbian 4 vCPU、IPv6 最终日志 |
| `build/network/device-net-debian13.log` | Debian13 session 失败日志 |
| `build/network/device-test-debian13.out` | Debian13 汇总 |
| `build/network/boot-net-armbian-mtu.log` | 65520 MTU 前后对比 |
| `build/network/boot-net-armbian-mtu1500.log` | `-m 1500` 修复验证 |
| `build/network/boot-net-alpine-8888.log` | 公共 DNS AAAA NXDOMAIN 导致 musl 失败 |
| `build/network/boot-net-dns-servers.log` | 多 DNS 服务器 AAAA 对比 |
| `build/network/boot-net-alpine-final.log` | Alpine 手工最终日志 |
| `build/network/boot-net-armbian-final.log` | Armbian 手工最终日志 |
| `build/net-artifacts/build-net-bionic-20270101T073643Z.log` | umnet/passt 编译日志 |
| `build/net-artifacts/build-launcher.log` | launcher 编译日志 |
| `build/net-artifacts/NET-MANIFEST.txt` | 产物体积/哈希/类型清单 |

---

## 8. 代码与文档位置

- 架构与背景：`linux-um-arm64/tools/um-arm64/doc/90-networking.md`。
- 桥接实现：`linux-um-arm64/tools/um-arm64/harness/umnet.c`。
- 构建脚本：`linux-um-arm64/tools/um-arm64/harness/build-net-bionic.sh`。
- passt patch：`linux-um-arm64/tools/um-arm64/harness/passt-bionic.patch`。
- vector 内核实现：`linux-um-arm64/arch/um/drivers/vector_kern.c`、
  `vector_user.c`；Kconfig 静态链接修正：`linux-um-arm64/arch/um/drivers/Kconfig`。
- 测试脚本：
  - `scripts/build-net-umnet.sh`
  - `scripts/um-net-device-test.sh`
  - `scripts/um-net-guest-probe-alpine.sh`
  - `scripts/um-net-guest-probe-glibc.sh`
  - `scripts/um-net-passt-mtu.c`
- 本次未修改 `docs/project-baseline.md`、`docs/boot-bringup.md` 或 Armbian 文档。
