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
- Armbian XFCE graphical rootfs: built and boot-verified; GUI display is pending
  the display/scanout and VT/KMS work.
- Network: `umnet + passt` verified on Alpine and Armbian (DHCP, DNS, IPv4/IPv6).
- GPU kernel configuration: compiled; VT=n boot baseline verified.
- VirGL headless GPU: **verified** — guest sees virtio-gpu `/dev/dri`, draws with
  `GL_RENDERER=virgl (Adreno 840)`.
- Venus: standard `HOST_VISIBLE` path **verified** — guest reports `+host_visible`,
  enumerates `Virtio-GPU Venus (Adreno 840)`, and completes a headless compute/readback
  through the host Venus helper. `vkcube` is available in the rootfs but needs a
  display/scanout WSI path; that is the next GUI stage, followed by image/WSI and
  zero-copy dma-buf.
  See [virtio-uml-host-visible.md](docs/virtio-uml-host-visible.md) and
  [host-gpu-venus.md](docs/host-gpu-venus.md).
- GPU strategy: virtio-gpu + virglrenderer + Venus; Turnip native context is a
  later optimization track.

## Important exclusions

Rootfs images, build outputs, the Android NDK, and local sysroots are not stored
in this repository. They are large local artifacts or release assets with
SHA256 checksums. See `docs/` for build and boot procedures.

## Documentation

- [Project baseline](docs/project-baseline.md)
- [Build environment](docs/build-environment.md)
- [Boot bring-up](docs/boot-bringup.md)
- [Armbian GUI rootfs](docs/armbian-gui-rootfs.md)
- [Networking](docs/networking-uml.md)
- [VirGL GPU](docs/host-gpu-virgl.md)
- [Venus host helper](docs/host-gpu-venus.md)
- [virtio-uml standard HOST_VISIBLE](docs/virtio-uml-host-visible.md)
- [vkcube / WSI notes](docs/vkcube-wsi.md)
- [GPU kernel configuration](docs/gpu-kernel-config.md)
- [GUI rootfs candidates](docs/gui-rootfs-candidates.md)
- [nolibc research](docs/nolibc-research.md)
