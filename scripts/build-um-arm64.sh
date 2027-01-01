#!/usr/bin/env bash
# Build the ARM64 User-Mode Linux kernel on an x86_64 WSL host.
#
# Toolchain, empirically on Ubuntu 26.04 / WSL2:
#   - apt clang/lld 21.1.8, flex, bison, bc, libelf-dev, libssl-dev,
#     libncurses-dev, cpio, zstd
#   - an aarch64 glibc sysroot (libc6-dev-arm64-cross, libc6-arm64-cross,
#     linux-libc-dev-arm64-cross, libgcc-14-dev-arm64-cross,
#     libgcc-s1-arm64-cross)
#
# The sysroot in this workspace was extracted from apt-downloaded .deb files
# into build/sysroot, so the build does not require sudo. If those cross
# packages are installed system-wide, this wrapper/sysroot is unnecessary.
#
# This produces a STATIC glibc binary that runs from adb shell (root). It is
# not an Android-app (bionic) binary; that needs Android NDK r29.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TREE=${TREE:-"$ROOT/linux-um-arm64"}
O=${O:-"$ROOT/build/um-arm64"}
SYSROOT=${UM_SYSROOT:-"$ROOT/build/sysroot"}
JOBS=${JOBS:-4}
SHIM="$ROOT/toolchain/bin"

[ -f "$TREE/Makefile" ] || { echo "kernel tree not found: $TREE" >&2; exit 2; }
[ -x "$SHIM/clang" ] || { echo "clang wrapper not found: $SHIM/clang" >&2; exit 2; }
[ -f "$SYSROOT/usr/aarch64-linux-gnu/include/stdio.h" ] || {
    echo "aarch64 glibc sysroot not found: $SYSROOT" >&2
    exit 2
}
for c in /usr/bin/clang /usr/bin/ld.lld /usr/bin/llvm-ar /usr/bin/llvm-nm; do
    [ -x "$c" ] || { echo "missing tool: $c" >&2; exit 2; }
done

export UM_SYSROOT="$SYSROOT"
export PATH="$SHIM:$PATH"

MAKE_ARGS=(
    -C "$TREE"
    O="$O"
    ARCH=um
    SUBARCH=arm64
    LLVM=1
    HOSTCC=/usr/bin/clang
    HOSTCXX=/usr/bin/clang++
    -j"$JOBS"
)

mkdir -p "$O"

if [ ! -f "$O/.config" ] || [ "${CONFIGURE:-0}" = 1 ]; then
    echo "== configure baseline =="
    make "${MAKE_ARGS[@]}" arm64_defconfig
    "$TREE/scripts/config" --file "$O/.config" \
        -e STATIC_LINK \
        -d UML_NET_VECTOR \
        -e PAGE_SIZE_4KB \
        -d PAGE_SIZE_16KB \
        -e SMP \
        --set-val NR_CPUS 16 \
        -e DEBUG_INFO_NONE \
        -d DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT \
        -d DEBUG_INFO
    make "${MAKE_ARGS[@]}" olddefconfig
fi

# Optional additional Kconfig fragments, e.g.
#   EXTRA_CONFIG="config/gpu.config" scripts/build-um-arm64.sh
if [ -n "${EXTRA_CONFIG:-}" ]; then
    for frag in $EXTRA_CONFIG; do
        [ -f "$frag" ] || { echo "no such config fragment: $frag" >&2; exit 2; }
        "$TREE/scripts/kconfig/merge_config.sh" -m -O "$O" "$O/.config" "$frag" >/dev/null
    done
    make "${MAKE_ARGS[@]}" olddefconfig
fi

echo "== build =="
make "${MAKE_ARGS[@]}" 2>&1 | tee "$O/build.log"
