#!/usr/bin/env bash
# Build the Debian 13 ARM64 UML rootfs (file tree + ext4 image).
#
# Dual-track layout:
#   rootfs/debian13/root         editable rootfs tree (the source of truth)
#   rootfs/debian13/root.manifest  per-path mode/uid/gid recorded from the
#                                official cloud image
#   rootfs/debian13/debian13.ext4  what UML boots (built from the tree with
#                                mke2fs -d, not from an un-packaged hostfs tree)
#   rootfs/debian13/debian13.ext4.gz  pushed to the phone
#
# Why this shape: the Debian 13 generic arm64 tarball contains a complete GPT
# disk image (disk.raw), not a directory tree.  We verify it, extract its ext4
# root partition, then extract the *file tree* with debugfs.  An unprivileged
# debugfs rdump cannot preserve inode owners and drops setuid/setgid/sticky
# bits, so the original metadata is recorded in root.manifest and re-applied
# under fakeroot immediately before mke2fs -d.
#
# The tree is never regenerated on a normal run: edit it and rerun to rebuild
# the image.  Only a missing tree or EXTRACT_TREE=1 causes re-extraction.
# Added/changed tree files are packaged as root:root unless their path is in
# root.manifest (edit the manifest to give an existing path another owner).
# Files deleted from the tree stay deleted.  A fresh extraction is checked
# against the manifest for completeness before any edit steps run.
#
# No apt/apt-get is used.  linux-um-arm64 is read only.
#
# Usage:  ./scripts/make-rootfs-debian13.sh
# Env:    SIZE_MIB=6144            final image size in MiB
#         EXTRACT_TREE=1           re-extract the editable tree (DESTRUCTIVE)
#         REFRESH_BOOT_GATE=1      overwrite /um-init and /um-command.sh in tree
#         DISABLE_SSH=0            keep the upstream sshd units (default disables)
#         SKIP_COMPRESS=1          skip debian13.ext4.gz
set -euo pipefail

export PATH="/usr/sbin:/sbin:$PATH"

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

DIST=rootfs/debian13
WORK=$DIST/work
TARBALL=$DIST/debian-13-generic-arm64.tar.xz
SUMS=$DIST/SHA512SUMS
DISK=$WORK/disk.raw
PART=$WORK/root.part
TREE=$DIST/root
MANIFEST=$DIST/root.manifest
IMAGE=$DIST/debian13.ext4
IMAGE_GZ=$IMAGE.gz
SIZE_MIB=${SIZE_MIB:-6144}

# Keep the source filesystem UUID and label for traceability.  The UML root
# device comes from the kernel cmdline (/dev/ubda), not from /etc/fstab.
UUID=a399b5ae-7c42-46ea-b60a-f73dbc36f1d5
LABEL=debian13-root

UM_INIT=linux-um-arm64/harness/um-init
UM_CMD=scripts/debian13-um-command.sh
FSTAB=scripts/debian13-fstab
MANIFEST_TOOL=scripts/debian13-image-manifest.py
APPLY_TOOL=scripts/debian13-apply-manifest.py
SSH_DISABLE_TOOL=scripts/debian13-disable-ssh.sh

# GPT layout of the tarball's disk.raw (512-byte sectors):
#   partition 1: start 262144 (128 MiB), sectors 6027264 (2943 MiB), ext4
#   partition 15: EFI system partition (not used by UML)
PART_START_MIB=128
PART_SIZE_MIB=2943
PART_BYTES=$((PART_SIZE_MIB * 1024 * 1024))
DISK_BYTES=3221225472

say() { printf '[make-rootfs-debian13] %s\n' "$*"; }
die() { printf '[make-rootfs-debian13] ERROR: %s\n' "$*" >&2; exit 1; }

for tool in tar xz dd sha512sum sha256sum truncate cp stat awk sed grep gzip \
            e2fsck mke2fs debugfs dumpe2fs python3 fakeroot install find \
            readlink basename; do
    command -v "$tool" >/dev/null 2>&1 || die "required tool not found: $tool"
done

for f in "$TARBALL" "$SUMS" "$UM_INIT" "$UM_CMD" "$FSTAB" \
         "$MANIFEST_TOOL" "$APPLY_TOOL" "$SSH_DISABLE_TOOL"; do
    [ -f "$f" ] || die "required input not found: $f"
done
[ -x "$UM_INIT" ] || die "not executable: $UM_INIT"

mkdir -p "$WORK"

# ---------------------------------------------------------------- source check
say "verifying upstream SHA512 of $(basename "$TARBALL")"
want=$(awk '$2 == "debian-13-generic-arm64.tar.xz" { print $1 }' "$SUMS")
[ -n "$want" ] || die "no tarball entry in $SUMS"
got=$(sha512sum "$TARBALL" | awk '{ print $1 }')
[ "$want" = "$got" ] || die "tarball SHA512 mismatch: want $want got $got"

if [ ! -f "$DISK" ]; then
    say "extracting disk.raw from tarball"
    tar -xJf "$TARBALL" -C "$WORK" disk.raw
fi
[ "$(stat -c %s "$DISK")" -eq "$DISK_BYTES" ] || die "unexpected disk.raw size"

say "verifying disk.raw against the official .raw SHA512"
want_raw=$(awk '$2 == "debian-13-generic-arm64.raw" { print $1 }' "$SUMS")
[ -n "$want_raw" ] || die "no .raw entry in $SUMS"
got_raw=$(sha512sum "$DISK" | awk '{ print $1 }')
[ "$want_raw" = "$got_raw" ] || die "disk.raw SHA512 mismatch: want $want_raw got $got_raw"

# ------------------------------------------------------------- root partition
if [ ! -f "$PART" ] || [ "$(stat -c %s "$PART")" -ne "$PART_BYTES" ]; then
    say "extracting ext4 root partition (offset ${PART_START_MIB} MiB, size ${PART_SIZE_MIB} MiB)"
    rm -f -- "$PART"
    dd if="$DISK" of="$PART" bs=1M skip="$PART_START_MIB" count="$PART_SIZE_MIB" status=none
fi
[ "$(stat -c %s "$PART")" -eq "$PART_BYTES" ] || die "unexpected root.part size"
e2fsck -fn "$PART" >/dev/null || die "extracted root partition is not a clean ext4 filesystem"
debian_version=$(debugfs -R "cat /etc/debian_version" "$PART" 2>/dev/null | tr -d '\r\n')
case "$debian_version" in
    13.*) ;;
    *) die "expected Debian 13, found /etc/debian_version='$debian_version'" ;;
esac
say "source Debian version: $debian_version"

# ---------------------------------------------------------- editable root tree
tree_has_content() {
    [ -d "$TREE" ] && [ -n "$(find "$TREE" -mindepth 1 -print -quit 2>/dev/null)" ]
}

extracted=0
extract_tree() {
    if [ -d "$TREE" ]; then
        resolved=$(readlink -f -- "$TREE")
        [ "$resolved" = "$ROOT/$DIST/root" ] ||
            die "refusing to remove unexpected tree path: $resolved"
        rm -rf -- "$TREE"
    fi
    mkdir -p "$TREE"
    say "extracting editable rootfs tree to $TREE"
    # rdump cannot chown as this user; those diagnostics are expected and are
    # repaired by the manifest.  Any other diagnostic is fatal.
    debugfs -R "rdump / $TREE" "$PART" >/dev/null 2>"$WORK/rdump.stderr" ||
        die "debugfs rdump failed"
    if grep -v -E '^(debugfs |rdump: Invalid argument while changing ownership)' \
            "$WORK/rdump.stderr" | grep -q .; then
        grep -v -E '^(debugfs |rdump: Invalid argument while changing ownership)' \
            "$WORK/rdump.stderr" | head -20 >&2
        die "unexpected diagnostics while extracting the tree"
    fi
    [ -x "$TREE/bin/bash" ] || die "tree extraction incomplete: /bin/bash missing"
    [ -f "$TREE/etc/os-release" ] || die "tree extraction incomplete: /etc/os-release missing"
    extracted=1
}

if [ "${EXTRACT_TREE:-0}" = 1 ]; then
    say "EXTRACT_TREE=1: re-extracting the editable tree"
    extract_tree
elif ! tree_has_content; then
    extract_tree
fi

# ---------------------------------------------------------- ownership manifest
if [ ! -s "$MANIFEST" ]; then
    say "generating ownership manifest from the official partition"
    python3 "$MANIFEST_TOOL" "$PART" "$MANIFEST"
fi

# A fresh extraction must contain every path in the manifest.  Later builds
# deliberately allow deletions because the tree is the editable source.
if [ "$extracted" = 1 ]; then
    say "checking fresh extraction against the manifest"
    python3 - "$ROOT/$MANIFEST" "$ROOT/$TREE" <<'PY'
import os
import sys

manifest_path, tree = sys.argv[1], sys.argv[2]
missing = []
count = 0
with open(manifest_path, encoding="utf-8", errors="surrogateescape") as handle:
    for line in handle:
        if not line.strip() or line.startswith("#"):
            continue
        rel = line.rstrip("\n").split("\t", 3)[3]
        count += 1
        path = tree if rel == "." else os.path.join(tree, rel)
        if not os.path.lexists(path):
            missing.append(rel)
if missing:
    print(
        "tree extraction incomplete: %d of %d manifest paths missing"
        % (len(missing), count),
        file=sys.stderr,
    )
    print("first missing: %s" % missing[:10], file=sys.stderr)
    sys.exit(1)
print("tree extraction complete: all %d manifest paths present" % count)
PY
fi

# ------------------------------------------------------- UML boot gate in tree
if [ ! -e "$TREE/um-init" ] || [ "${REFRESH_BOOT_GATE:-0}" = 1 ]; then
    install -m 0755 "$UM_INIT" "$TREE/um-init"
    say "installed /um-init in tree"
fi
if [ ! -e "$TREE/um-command.sh" ] || [ "${REFRESH_BOOT_GATE:-0}" = 1 ]; then
    install -m 0755 "$UM_CMD" "$TREE/um-command.sh"
    say "installed /um-command.sh in tree"
fi
# The cloud fstab refers to PARTUUIDs that do not exist for a standalone ubd0
# image.  Replace it once, keeping the original; later edits are left alone.
if [ ! -e "$TREE/etc/fstab.cloud-orig" ] &&
   grep -q '^PARTUUID=' "$TREE/etc/fstab" 2>/dev/null; then
    cp -p "$TREE/etc/fstab" "$TREE/etc/fstab.cloud-orig"
    cp "$FSTAB" "$TREE/etc/fstab"
    chmod 0644 "$TREE/etc/fstab" "$TREE/etc/fstab.cloud-orig"
    say "installed UML /etc/fstab (original kept as /etc/fstab.cloud-orig)"
fi

# The cloud image enables ssh.service without host keys, so systemd would fail
# and restart it.  Disable sshd by default so the systemd probe is clean.
if [ "${DISABLE_SSH:-1}" = 1 ]; then
    say "disabling sshd units in the tree (DISABLE_SSH=0 keeps upstream units)"
    bash "$ROOT/$SSH_DISABLE_TOOL"
fi

# ------------------------------------------------------ tree -> ext4 via mke2fs
say "applying ownership manifest under fakeroot"

fakeroot_script=$WORK/fakeroot-build.sh
cat > "$fakeroot_script" <<EOF
set -euo pipefail
python3 "$ROOT/$APPLY_TOOL" "$ROOT/$TREE" "$ROOT/$MANIFEST" \\
        "$ROOT/$WORK/tree.expected.manifest" --allow-missing
mke2fs -q -t ext4 -b 4096 -L "$LABEL" -U "$UUID" -E root_owner=0:0 \\
        -d "$ROOT/$TREE" "$ROOT/$IMAGE"
EOF

say "building ${SIZE_MIB} MiB ext4 image with mke2fs -d"
rm -f -- "$IMAGE" "$IMAGE_GZ"
truncate -s "${SIZE_MIB}M" "$IMAGE"
fakeroot -- bash "$fakeroot_script"
e2fsck -fn "$IMAGE" >/dev/null || die "mke2fs produced a filesystem that fails e2fsck"

# ------------------------------------------------------------- image validation
say "generating manifest from the built image"
python3 "$MANIFEST_TOOL" "$IMAGE" "$WORK/image.manifest"

say "comparing image metadata with the current tree for every path"
python3 - "$ROOT/$WORK/tree.expected.manifest" "$ROOT/$WORK/image.manifest" <<'PY'
import sys


def load(path):
    entries = {}
    with open(path, encoding="utf-8", errors="surrogateescape") as handle:
        for line in handle:
            if not line.strip() or line.startswith("#"):
                continue
            mode, uid, gid, rel = line.rstrip("\n").split("\t", 3)
            entries[rel] = (mode, uid, gid)
    return entries


expected = load(sys.argv[1])
image = load(sys.argv[2])
only_tree = sorted(set(expected) - set(image))
only_image = sorted(set(image) - set(expected))
changed = sorted(
    rel for rel in set(expected) & set(image) if expected[rel] != image[rel]
)
if only_tree:
    print("missing from image: %d: %s" % (len(only_tree), only_tree[:10]), file=sys.stderr)
if only_image:
    print("extra in image: %d: %s" % (len(only_image), only_image[:10]), file=sys.stderr)
if changed:
    for rel in changed[:10]:
        print("changed %s: tree %s image %s" % (rel, expected[rel], image[rel]), file=sys.stderr)
    print("changed metadata paths: %d" % len(changed), file=sys.stderr)
if only_tree or only_image or changed:
    sys.exit(1)
print(
    "metadata verified for all %d paths (mode, uid, gid, including special bits)"
    % len(expected)
)
PY

say "verifying boot gate contents in the image"
for rel in um-init um-command.sh etc/fstab etc/fstab.cloud-orig; do
    guest_sha=$(debugfs -R "cat /$rel" "$IMAGE" 2>/dev/null | sha256sum | awk '{ print $1 }')
    host_sha=$(sha256sum "$TREE/$rel" | awk '{ print $1 }')
    [ "$guest_sha" = "$host_sha" ] || die "image content differs from tree: /$rel"
done
say "boot gate and fstab contents match the tree"

# --------------------------------------------------------------- compress/report
block_size=$(dumpe2fs -h "$IMAGE" 2>/dev/null | awk -F: '/^Block size:/ { gsub(/ /, "", $2); print $2 }')
block_count=$(dumpe2fs -h "$IMAGE" 2>/dev/null | awk -F: '/^Block count:/ { gsub(/ /, "", $2); print $2 }')
free_blocks=$(dumpe2fs -h "$IMAGE" 2>/dev/null | awk -F: '/^Free blocks:/ { gsub(/ /, "", $2); print $2 }')
image_uuid=$(dumpe2fs -h "$IMAGE" 2>/dev/null | awk -F: '/^Filesystem UUID:/ { gsub(/ /, "", $2); print $2 }')
used_mib=$(( (block_count - free_blocks) * block_size / 1024 / 1024 ))
total_mib=$(( block_count * block_size / 1024 / 1024 ))
free_mib=$(( free_blocks * block_size / 1024 / 1024 ))
entries=$(grep -vc '^#' "$WORK/tree.expected.manifest")

if [ "${SKIP_COMPRESS:-0}" = "1" ]; then
    say "SKIP_COMPRESS=1: leaving image uncompressed"
else
    say "compressing with gzip -9 (this takes a while)"
    gzip -9 -c "$IMAGE" > "$IMAGE_GZ.tmp"
    mv "$IMAGE_GZ.tmp" "$IMAGE_GZ"
fi

say "writing SHA256SUMS"
(
    cd "$DIST"
    files=(debian-13-generic-arm64.tar.xz debian13.ext4 root.manifest)
    # IMAGE_GZ is relative to the repository root, not to $DIST after the cd.
    if [ -f debian13.ext4.gz ]; then
        files+=(debian13.ext4.gz)
    fi
    sha256sum "${files[@]}" > SHA256SUMS
)

say "done"
printf '\n'
printf 'debian_version   : %s\n' "$debian_version"
printf 'filesystem UUID  : %s\n' "$image_uuid"
printf 'filesystem       : %s MiB total, %s MiB used, %s MiB free\n' "$total_mib" "$used_mib" "$free_mib"
printf 'tree entries     : %s\n' "$entries"
printf 'image            : %s (%s bytes)\n' "$IMAGE" "$(stat -c %s "$IMAGE")"
if [ -f "$IMAGE_GZ" ]; then
    printf 'compressed       : %s (%s bytes)\n' "$IMAGE_GZ" "$(stat -c %s "$IMAGE_GZ")"
fi
printf 'sha256 manifest  : %s\n' "$DIST/SHA256SUMS"
printf 'editable tree    : %s\n' "$TREE"
printf 'ownership source : %s\n' "$MANIFEST"
printf 'boot gate        : /um-init runs /um-command.sh; marker=DEBIAN13_BOOT_OK\n'
