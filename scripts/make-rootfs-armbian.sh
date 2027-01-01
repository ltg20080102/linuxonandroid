#!/usr/bin/env bash
# Build the Armbian 26.11.11 XFCE (Ubuntu 26.04) ARM64 UML rootfs.
#
# Dual-track layout:
#   rootfs/armbian/root             editable rootfs tree (source of truth)
#   rootfs/armbian/root.manifest    per-path mode/uid/gid recorded from the
#                                   official root partition
#   rootfs/armbian/armbian.ext4     what UML boots, built from the tree with
#                                   mke2fs -d under fakeroot
#   rootfs/armbian/armbian.ext4.gz  pushed to the phone
#   rootfs/armbian/SHA256SUMS       hashes of the built artifacts
#
# The Armbian image is a single MBR ext4 root partition.  This script verifies
# the official .xz against its .sha, can extract the partition from the .xz
# (EXTRACT_PART=1 is implied when root.part is missing), checks the source ext4,
# extracts the file tree with debugfs, records ownership/mode in root.manifest,
# applies repeatable UML cleanups (scripts/armbian-prepare-tree.py), restores
# metadata under fakeroot, and builds an 8 GiB ext4 image.
#
# Why the manifest: an unprivileged debugfs rdump cannot restore inode owners
# and drops setuid/setgid/sticky bits.  root.manifest records them, the shared
# apply tool restores them through fakeroot, and the finished image is compared
# against the expected metadata for every path.
#
# No apt/apt-get is used.  linux-um-arm64 and all existing Alpine/Debian 13
# rootfs trees, images and candidate downloads are left untouched.
#
# Usage:  ./scripts/make-rootfs-armbian.sh
# Env:    SIZE_MIB=8192            final image size in MiB
#         EXTRACT_TREE=1           re-extract the editable tree (DESTRUCTIVE)
#         REFRESH_BOOT_GATE=1      overwrite /um-init, /um-command.sh and the
#                                  systemd probe unit in the tree
#         SKIP_COMPRESS=1          skip armbian.ext4.gz
#         KEEP_SSH=1               do not mask ssh.service/ssh.socket/sshd
#         KEEP_FIRMWARE=1          keep /usr/lib/firmware (default removes it)
set -euo pipefail

export PATH="/usr/sbin:/sbin:$PATH"

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

DIST=rootfs/armbian
WORK=$DIST/work
TREE=$DIST/root
MANIFEST=$DIST/root.manifest
IMAGE=$DIST/armbian.ext4
IMAGE_GZ=$IMAGE.gz
SIZE_MIB=${SIZE_MIB:-8192}

# NOTE (2027-01-01 cleanup): rootfs/candidates was removed. The baseline
# rootfs/armbian/root, manifest and images remain usable; to rebuild from the
# official image again, restore the official .xz/.sha in candidates/downloads
# and let this script recreate work/armbian/root.part.
SRC_XZ=rootfs/candidates/downloads/Armbian_26.11.11_Bananapim5_resolute_current_7.3.11_xfce_desktop.img.xz
SRC_SHA=$SRC_XZ.sha
PART=rootfs/candidates/work/armbian/root.part
PART_START_MIB=4
PART_SIZE_MIB=6720
PART_BYTES=$((PART_SIZE_MIB * 1024 * 1024))

# Keep the source filesystem UUID and label for traceability.  The UML root
# device comes from the kernel cmdline (/dev/ubda), not from /etc/fstab.
UUID=8b8063da-f971-41e1-b273-dd4e5290807b
LABEL=armbi_root

UM_INIT=linux-um-arm64/harness/um-init
UM_CMD=scripts/armbian-um-command.sh
FSTAB=scripts/armbian-fstab
MANIFEST_TOOL=scripts/debian13-image-manifest.py
APPLY_TOOL=scripts/debian13-apply-manifest.py
PREPARE_TOOL=scripts/armbian-prepare-tree.py
GATE_UNIT=scripts/armbian-um-boot-gate.service
GATE_TARGET=scripts/armbian-um-probe.target

say() { printf '[make-rootfs-armbian] %s\n' "$*"; }
die() { printf '[make-rootfs-armbian] ERROR: %s\n' "$*" >&2; exit 1; }

for tool in awk sed grep find readlink basename stat dd xz sha256sum gzip \
            truncate cp mv rm mkdir install python3 fakeroot \
            e2fsck mke2fs debugfs dumpe2fs; do
    command -v "$tool" >/dev/null 2>&1 || die "required tool not found: $tool"
done

for f in "$SRC_XZ" "$SRC_SHA" "$UM_INIT" "$UM_CMD" "$FSTAB" \
         "$MANIFEST_TOOL" "$APPLY_TOOL" "$PREPARE_TOOL" \
         "$GATE_UNIT" "$GATE_TARGET"; do
    [ -f "$f" ] || die "required input not found: $f"
done
[ -x "$UM_INIT" ] || die "not executable: $UM_INIT"

mkdir -p "$WORK"

# ---------------------------------------------------------------- source check
say "verifying official SHA256 of $(basename "$SRC_XZ")"
want=$(awk 'NR == 1 { print $1 }' "$SRC_SHA")
[ -n "$want" ] || die "no SHA256 entry in $SRC_SHA"
got=$(sha256sum "$SRC_XZ" | awk '{ print $1 }')
[ "$want" = "$got" ] || die "source SHA256 mismatch: want $want got $got"
say "source SHA256 matches: $got"

# ------------------------------------------------------------- root partition
if [ ! -f "$PART" ]; then
    say "extracting ext4 root partition from the official image (offset ${PART_START_MIB} MiB, size ${PART_SIZE_MIB} MiB)"
    rm -f -- "$PART.tmp"
    xz -dc "$SRC_XZ" |
        dd of="$PART.tmp" bs=1M skip="$PART_START_MIB" count="$PART_SIZE_MIB" status=none
    mv -- "$PART.tmp" "$PART"
fi
[ "$(stat -c %s "$PART")" -eq "$PART_BYTES" ] ||
    die "unexpected root.part size: $(stat -c %s "$PART") bytes"
e2fsck -fn "$PART" >/dev/null || die "source root partition is not a clean ext4 filesystem"

fs_uuid=$(dumpe2fs -h "$PART" 2>/dev/null | awk -F: '/^Filesystem UUID:/ { gsub(/ /, "", $2); print $2 }')
fs_label=$(dumpe2fs -h "$PART" 2>/dev/null | awk -F: '/^Filesystem volume name:/ { gsub(/ /, "", $2); print $2 }')
[ "$fs_uuid" = "$UUID" ] || die "source filesystem UUID mismatch: want $UUID got $fs_uuid"
[ "$fs_label" = "$LABEL" ] || die "source filesystem label mismatch: want $LABEL got $fs_label"
osrel=$(debugfs -R 'cat /etc/os-release' "$PART" 2>/dev/null)
case "$osrel" in
    *'Armbian 26.11.11'*) ;;
    *) die "source is not Armbian 26.11.11" ;;
esac
case "$osrel" in
    *'VERSION_ID="26.04"'*) ;;
    *) die "source is not Ubuntu 26.04 (resolute)" ;;
esac
say "source ext4 verified: UUID=$fs_uuid label=$fs_label, Armbian 26.11.11 / Ubuntu 26.04"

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
    # rdump cannot chown as this user and drops setuid/setgid/sticky bits; both
    # are repaired through root.manifest.  Any other diagnostic is fatal.
    debugfs -R "rdump / $ROOT/$TREE" "$PART" >/dev/null 2>"$WORK/rdump.stderr" ||
        die "debugfs rdump failed"
    unexpected=$(grep -v -E '^(debugfs |.*while changing ownership)' \
        "$WORK/rdump.stderr" || true)
    if [ -n "$unexpected" ]; then
        printf '%s\n' "$unexpected" | head -20 >&2
        die "unexpected diagnostics while extracting the tree"
    fi
    [ -x "$TREE/bin/bash" ] || die "tree extraction incomplete: /bin/bash missing"
    [ -f "$TREE/etc/os-release" ] || die "tree extraction incomplete: /etc/os-release missing"
    [ -x "$TREE/usr/bin/startxfce4" ] ||
        die "tree extraction incomplete: XFCE start launcher missing"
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
    say "generating ownership manifest from the official root partition"
    python3 "$MANIFEST_TOOL" "$PART" "$MANIFEST"
fi
# The manifest helper is shared with the Debian 13 build.  Its output header is
# purely informative; label this one for the Armbian source.
sed -i '1s/^# Debian 13 arm64 rootfs ownership manifest$/# Armbian 26.11.11 XFCE (Ubuntu 26.04) rootfs ownership manifest/' "$MANIFEST"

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
if [ ! -e "$TREE/etc/systemd/system/um-boot-gate.service" ] ||
   [ "${REFRESH_BOOT_GATE:-0}" = 1 ]; then
    install -m 0644 "$GATE_UNIT" "$TREE/etc/systemd/system/um-boot-gate.service"
    install -m 0644 "$GATE_TARGET" "$TREE/etc/systemd/system/um-probe.target"
    say "installed optional systemd probe target/unit in tree"
fi
mkdir -p "$TREE/etc/systemd/system/um-probe.target.wants"
ln -sfn /etc/systemd/system/um-boot-gate.service \
    "$TREE/etc/systemd/system/um-probe.target.wants/um-boot-gate.service"

# ------------------------------------------------- repeatable UML cleanups
say "applying repeatable UML cleanups (scripts/armbian-prepare-tree.py)"
prep_args=()
if [ "${KEEP_SSH:-0}" = 1 ]; then
    prep_args+=(--keep-ssh)
fi
if [ "${KEEP_FIRMWARE:-0}" = 1 ]; then
    prep_args+=(--keep-firmware)
fi
python3 "$PREPARE_TOOL" "$TREE" "$WORK/extra-owners.manifest" "${prep_args[@]}"

# Fail early if a required fstab property was lost.
grep -Eq '^/dev/ubda[[:space:]]+/[[:space:]]' "$TREE/etc/fstab" ||
    die "prepared tree fstab does not mount /dev/ubda on /"
if grep -Eq '^[^#].*(PARTUUID=|/boot/firmware)' "$TREE/etc/fstab"; then
    die "prepared tree fstab still references PARTUUID or /boot/firmware"
fi
[ -f "$TREE/etc/fstab.armbian-orig" ] ||
    die "original Armbian fstab was not preserved"
grep -q '^uml:x:1000:1000:' "$TREE/etc/passwd" ||
    die "normal user uml was not created"
[ -x "$TREE/um-command.sh" ] && [ -x "$TREE/um-init" ] ||
    die "UML boot gate scripts are not executable"

# --------------------------------------------------- combined ownership input
say "merging source manifest with local ownership overrides"
python3 - "$ROOT/$MANIFEST" "$ROOT/$WORK/extra-owners.manifest" \
    "$ROOT/$WORK/effective.manifest" <<'PY'
import sys


def load(path):
    entries = {}
    with open(path, encoding="utf-8", errors="surrogateescape") as handle:
        for line in handle:
            if not line.strip() or line.startswith("#"):
                continue
            mode, uid, gid, rel = line.rstrip("\n").split("\t", 3)
            entries[rel] = (int(mode, 8) & 0o7777, int(uid), int(gid))
    return entries


root_manifest, extra_manifest, output = sys.argv[1:4]
entries = load(root_manifest)
override_count = 0
for rel, value in load(extra_manifest).items():
    if entries.get(rel) != value:
        override_count += 1
    entries[rel] = value

with open(output, "w", encoding="utf-8", errors="surrogateescape") as handle:
    handle.write("# effective ownership manifest for the Armbian UML image\n")
    handle.write("# source root.manifest plus generated /home/uml overrides\n")
    handle.write("# format: mode<TAB>uid<TAB>gid<TAB>path\n")
    for rel in sorted(entries):
        mode, uid, gid = entries[rel]
        handle.write("%04o\t%d\t%d\t%s\n" % (mode, uid, gid, rel))
print("effective manifest: %d paths, %d overridden by local files"
      % (len(entries), override_count))
PY

# ------------------------------------------------------ tree -> ext4 via mke2fs
fakeroot_script=$WORK/fakeroot-build.sh
cat > "$fakeroot_script" <<EOF
set -euo pipefail
python3 "$ROOT/$APPLY_TOOL" "$ROOT/$TREE" "$ROOT/$WORK/effective.manifest" \\
        "$ROOT/$WORK/tree.expected.manifest" --allow-missing
mke2fs -q -t ext4 -b 4096 -L "$LABEL" -U "$UUID" -E root_owner=0:0 \\
        -d "$ROOT/$TREE" "$ROOT/$IMAGE"
EOF

say "building ${SIZE_MIB} MiB ext4 image with mke2fs -d under fakeroot"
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
        print("changed %s: tree %s image %s" % (rel, expected[rel], image[rel]),
              file=sys.stderr)
    print("changed metadata paths: %d" % len(changed), file=sys.stderr)
if only_tree or only_image or changed:
    sys.exit(1)
print(
    "metadata verified for all %d paths (mode, uid, gid, including special bits)"
    % len(expected)
)
PY

say "verifying boot gate, fstab, accounts and graphical components in the image"
for rel in um-init um-command.sh etc/fstab etc/fstab.armbian-orig etc/hostname \
           etc/hosts etc/systemd/system/um-boot-gate.service \
           etc/systemd/system/um-probe.target; do
    guest_sha=$(debugfs -R "cat /$rel" "$IMAGE" 2>/dev/null | sha256sum | awk '{ print $1 }')
    host_sha=$(sha256sum "$TREE/$rel" | awk '{ print $1 }')
    [ "$guest_sha" = "$host_sha" ] || die "image content differs from tree: /$rel"
done
[ "$(debugfs -R 'cat /etc/hostname' "$IMAGE" 2>/dev/null | tr -d '\r\n')" = "armbian-uml" ] ||
    die "image hostname was not set to armbian-uml"
guest_passwd=$(debugfs -R 'cat /etc/passwd' "$IMAGE" 2>/dev/null)
case "$guest_passwd" in
    *'uml:x:1000:1000:'*) ;;
    *) die "image does not contain the uml normal user" ;;
esac
if debugfs -R 'cat /etc/fstab' "$IMAGE" 2>/dev/null |
    grep -Eq '^[^#].*(PARTUUID=|/boot/firmware)'; then
    die "image fstab references PARTUUID or /boot/firmware"
fi
for rel in usr/bin/startxfce4 usr/sbin/lightdm \
           usr/lib/aarch64-linux-gnu/libvulkan_virtio.so \
           usr/share/vulkan/icd.d/virtio_icd.json \
           usr/lib/aarch64-linux-gnu/dri/zink_dri.so \
           usr/share/xsessions/xfce.desktop usr/bin/xfce4-session; do
    debugfs -R "stat /$rel" "$IMAGE" >/dev/null 2>&1 ||
        die "required graphical component missing from image: /$rel"
done
say "boot gate and fstab/account content match the tree; XFCE/LightDM/Mesa/Vulkan files exist"

say "spot-checking uid/gid/mode metadata in the built image"
for rel in etc bin usr/bin/bash usr/bin/startxfce4 etc/shadow etc/passwd \
           etc/group etc/fstab usr/bin/sudo usr/bin/sudo.ws um-init \
           home/uml home/uml/.bashrc; do
    row=$(awk -F'\t' -v p="$rel" '$4 == p { print; exit }' "$WORK/image.manifest")
    [ -n "$row" ] || die "spot-check path missing from image manifest: /$rel"
    printf 'METADATA %-28s %s\n' "/$rel" "$row"
done

# --------------------------------------------------------------- compress/report
block_size=$(dumpe2fs -h "$IMAGE" 2>/dev/null | awk -F: '/^Block size:/ { gsub(/ /, "", $2); print $2 }')
block_count=$(dumpe2fs -h "$IMAGE" 2>/dev/null | awk -F: '/^Block count:/ { gsub(/ /, "", $2); print $2 }')
free_blocks=$(dumpe2fs -h "$IMAGE" 2>/dev/null | awk -F: '/^Free blocks:/ { gsub(/ /, "", $2); print $2 }')
image_uuid=$(dumpe2fs -h "$IMAGE" 2>/dev/null | awk -F: '/^Filesystem UUID:/ { gsub(/ /, "", $2); print $2 }')
used_mib=$(( (block_count - free_blocks) * block_size / 1024 / 1024 ))
total_mib=$(( block_count * block_size / 1024 / 1024 ))
free_mib=$(( free_blocks * block_size / 1024 / 1024 ))
entries=$(grep -vc '^#' "$WORK/tree.expected.manifest")
source_entries=$(grep -vc '^#' "$MANIFEST")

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
    files=(armbian.ext4 armbian.ext4.gz root.manifest)
    present=()
    for f in "${files[@]}"; do
        [ -f "$f" ] && present+=("$f")
    done
    sha256sum "${present[@]}" > SHA256SUMS
)

say "done"
printf '\n'
printf 'source           : Armbian 26.11.11 XFCE (Banana Pi M5), Ubuntu 26.04\n'
printf 'source archive   : %s\n' "$SRC_XZ"
printf 'source sha256    : %s\n' "$got"
printf 'editable tree    : %s (%s manifest paths, %s entries)\n' "$TREE" "$source_entries" "$entries"
printf 'filesystem UUID  : %s\n' "$image_uuid"
printf 'filesystem       : %s MiB total, %s MiB used, %s MiB free\n' "$total_mib" "$used_mib" "$free_mib"
printf 'image            : %s (%s bytes)\n' "$IMAGE" "$(stat -c %s "$IMAGE")"
if [ -f "$IMAGE_GZ" ]; then
    printf 'compressed       : %s (%s bytes)\n' "$IMAGE_GZ" "$(stat -c %s "$IMAGE_GZ")"
fi
printf 'sha256 manifest  : %s\n' "$DIST/SHA256SUMS"
printf 'sha256 image     : %s\n' "$(sha256sum "$IMAGE" | awk '{ print $1 }')"
if [ -f "$IMAGE_GZ" ]; then
    printf 'sha256 gz        : %s\n' "$(sha256sum "$IMAGE_GZ" | awk '{ print $1 }')"
fi
printf 'ownership source : %s\n' "$MANIFEST"
printf 'boot gate        : /um-init runs /um-command.sh; marker=ARMBIAN_GUI_BOOT_OK\n'
printf 'systemd probe    : init=/lib/systemd/systemd systemd.unit=um-probe.target armbian.uml_gate=1\n'
if [ "${KEEP_SSH:-0}" = 1 ]; then
    printf 'ssh              : kept enabled (KEEP_SSH=1)\n'
else
    printf 'ssh              : units masked (root password login is not exposed)\n'
fi
