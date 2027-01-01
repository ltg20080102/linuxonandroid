#!/usr/bin/env bash
# Build a small Alpine ARM64 ext4 rootfs for the first UML boot gate.
#
# This intentionally does not run systemd or a desktop.  um-init mounts the
# basic filesystems, runs /um-command.sh, prints UMARM_BOOT_OK on success, and
# powers the guest off.  A full Debian/Arch GPU rootfs comes after this gate.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
OUT=${1:-"$ROOT/rootfs/alpine"}
VERSION=${ALPINE_VERSION:-3.21.3}
MINOR=${VERSION%.*}
SIZE_MB=${SIZE_MB:-256}
URL="https://dl-cdn.alpinelinux.org/alpine/v${MINOR}/releases/aarch64/alpine-minirootfs-${VERSION}-aarch64.tar.gz"
TAR="$OUT/alpine-minirootfs.tar.gz"
DIR="$OUT/root"
IMG="$OUT/alpine.ext4"
UM_INIT="$ROOT/linux-um-arm64/harness/um-init"

[ -f "$UM_INIT" ] || { echo "missing $UM_INIT" >&2; exit 2; }
if [ -e "$DIR" ] || [ -e "$IMG" ]; then
    echo "refusing to overwrite existing rootfs: $OUT" >&2
    exit 2
fi

mkdir -p "$OUT"
curl -fL --retry 3 -o "$TAR" "$URL"
curl -fL --retry 3 -o "$TAR.sha256" "$URL.sha256"
(cd "$OUT"; printf '%s  alpine-minirootfs.tar.gz\n' \
    "$(awk 'NR == 1 { print $1 }' alpine-minirootfs.tar.gz.sha256)" | sha256sum -c -)

mkdir -p "$DIR"
tar -xzf "$TAR" -C "$DIR"
install -m 755 "$UM_INIT" "$DIR/um-init"
cat > "$DIR/um-command.sh" <<'EOF'
#!/bin/sh
uname -a
cat /proc/version
cat /proc/cmdline
printf 'cpu_count=%s\n' "$(grep -c '^processor' /proc/cpuinfo)"
head -3 /proc/meminfo
EOF

truncate -s "${SIZE_MB}M" "$IMG"
mke2fs -q -t ext4 -d "$DIR" -F "$IMG"
echo "$IMG"
