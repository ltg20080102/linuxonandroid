# LinuxOnAndroid

Run a real Linux 7.3.1 ARM64 kernel as a User-Mode Linux process on a rooted
Android 17 phone, using the Android NDK (bionic) host build and a glibc Linux
root filesystem.

## Repository map

| Repository | Purpose |
|---|---|
| `linuxonandroid` | Orchestration, build scripts, Kconfig fragments, rootfs builders, tests, documentation |
| `linux-um-arm64` | Kernel fork/branch based on Linux 7.3.1 (UML + Android/GPU kernel changes) |
| `linux7.3.1-uml-gpu` | GPU host helper, virglrenderer/Venus integration and GPU build/test scripts |
| `linux7.3.1-uml-net` | umnet/passt network components and network test tooling |

## Current status

- Linux 7.3.1 ARM64 UML bionic kernel: built and boot-verified on the phone.
- Armbian XFCE graphical rootfs: built and boot-verified; XFCE GUI display verified
  via the VT=y GUI kernel and host virtual scanout (KMS/EDID, `/dev/fb0`, LightDM,
  Xorg and XFCE).
- Network: `umnet + passt` verified on Alpine and Armbian (DHCP, DNS, IPv4/IPv6).
- GPU kernel configuration: compiled; VT=n headless and VT=y GUI kernels verified
  (VT/UML console coexistence).
- VirGL headless GPU: **verified** — guest sees virtio-gpu `/dev/dri`, draws with
  `GL_RENDERER=virgl (Adreno 840)`.
- Venus: standard `HOST_VISIBLE` path **verified** — guest reports `+host_visible`,
  enumerates `Virtio-GPU Venus (Adreno 840)`, and completes a headless compute/readback
  through the host Venus helper. `vkcube`/WSI has not been retested since display
  support was added; next are input, image/WSI and zero-copy dma-buf.
  See [virtio-uml-host-visible.md](docs/virtio-uml-host-visible.md) and
  [host-gpu-venus.md](docs/host-gpu-venus.md).
- GUI display: **verified** — VT=y GUI kernel + host virtual scanout; KMS/EDID,
  `/dev/fb0`, LightDM autologin Xorg modesetting (GPU glamor on virgl/Adreno 840)
  and XFCE. See [gui-display-bringup.md](docs/gui-display-bringup.md).
- Android app shell: **boot-verified on the phone** — the upstream standalone
  app runs the app-shell kernel with the Venus/host-visible helper and boots
  Armbian XFCE (KMS/display, touch input, LightDM/XFCE). The passt netlink
  fallback was fixed and the APK updated in place with data preserved. Audio,
  clean stop/remount and long-run checks remain. The APK is debug-signed and
  local-only (App code has no top-level LICENSE). See
  [android-shell-integration.md](docs/android-shell-integration.md).
- dma-buf / PRIME: host-side audit and a P0–P4 plan are complete; P0 probes
  were run on the device and the first opt-in **AHB display path** is verified
  on the phone (helper GPU blits the VirGL scanout into an app AHB; app presents
  it with EGL). Still missing: double-buffering/fences, HWC direct scanout,
  Venus scanout and porting the helper patch to `uml-gpu`. See
  [dma-buf-zero-copy-design.md](docs/dma-buf-zero-copy-design.md),
  [p0-dmabuf-probe-results.md](docs/p0-dmabuf-probe-results.md) and
  [ahb-display-path.md](docs/ahb-display-path.md).
- GPU strategy: virtio-gpu + virglrenderer + Venus; Turnip native context is a
  later optimization track.

## Important exclusions

Rootfs images, build outputs, the Android NDK, and local sysroots are not stored
in this repository. They are large local artifacts or release assets with
SHA256 checksums. See `docs/` for build and boot procedures.

## Workspace baseline

After the 2027-01-01 clean-up, the retained rootfs is the Armbian XFCE tree with
its raw image and App-import image under `rootfs/armbian/`; old rootfs
candidates, compile trees, old libraries and test images were removed. Retained
artifacts, hashes and the clean-up list are in
[workspace-baseline.md](docs/workspace-baseline.md).

## Documentation

- [Project baseline](docs/project-baseline.md)
- [Workspace baseline and clean-up](docs/workspace-baseline.md)
- [Build environment](docs/build-environment.md)
- [Boot bring-up](docs/boot-bringup.md)
- [Armbian GUI rootfs](docs/armbian-gui-rootfs.md)
- [Networking](docs/networking-uml.md)
- [VirGL GPU](docs/host-gpu-virgl.md)
- [Venus host helper](docs/host-gpu-venus.md)
- [virtio-uml standard HOST_VISIBLE](docs/virtio-uml-host-visible.md)
- [vkcube / WSI notes](docs/vkcube-wsi.md)
- [GUI display bring-up](docs/gui-display-bringup.md)
- [Android app shell integration](docs/android-shell-integration.md)
- [dma-buf / PRIME zero-copy design](docs/dma-buf-zero-copy-design.md)
- [P0 dma-buf/AHB probe results](docs/p0-dmabuf-probe-results.md)
- [AHB display path](docs/ahb-display-path.md)
- [GPU kernel configuration](docs/gpu-kernel-config.md)
- [GUI rootfs candidates](docs/gui-rootfs-candidates.md)
- [nolibc research](docs/nolibc-research.md)
