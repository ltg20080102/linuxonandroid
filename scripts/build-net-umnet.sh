#!/usr/bin/env bash
# Reproduce the Android ARM64 bionic network helpers from source.
#
#   umnet_bionic           tools/um-arm64/harness/umnet.c
#   passt_bionic           passt upstream 7380393 + passt-bionic.patch
#   passt-mtu1500_bionic   scripts/um-net-passt-mtu.c (adds -m 1500 to passt)
#
# Uses the project's own harness/build-net-bionic.sh for the first two; that
# script applies the tracked patch, checks PT_INTERP/Android-note/LOAD
# alignment and writes its compiler log into the output directory.  Nothing in
# linux-um-arm64 is modified.  No apt, no root, no GPU.
#
# The passt checkout must be at the pinned upstream commit and clean.  If it is
# missing, this script clones https://passt.top/passt.  Set SRC=/path/to/passt
# to use an already-fetched checkout.
set -euo pipefail

BASE=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PIN=7380393df27ec3ae4aacb40b6f9f25f75a11acf5
NDK=${NDK:-/home/ltg/android/ndk/android-ndk-r30}
API=${API:-30}
PAGE=${PAGE:-16384}
SRC=${SRC:-$BASE/build/network/passt-upstream}
ART=${ART:-$BASE/build/net-artifacts}
O=${O:-$BASE/build/network/umnet-build}
TOOL=$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin
HARNESS=$BASE/linux-um-arm64/tools/um-arm64/harness/build-net-bionic.sh

die() { echo "build-net-umnet: $*" >&2; exit 1; }

for f in "$HARNESS" "$BASE/scripts/um-net-passt-mtu.c" \
    "$BASE/linux-um-arm64/tools/um-arm64/harness/umnet.c" \
    "$BASE/linux-um-arm64/tools/um-arm64/harness/passt-bionic.patch"; do
    [ -f "$f" ] || die "missing $f"
done
[ -x "$TOOL/clang" ] || die "no NDK r30 compiler at $TOOL (set NDK=)"
command -v git >/dev/null || die "git is required"
command -v file >/dev/null || die "file is required"

if [ ! -d "$SRC/.git" ]; then
    if [ -d "$SRC" ]; then
        die "$SRC exists but is not a git checkout; set SRC= to an upstream checkout"
    fi
    mkdir -p "$(dirname "$SRC")"
    echo "== cloning passt upstream =="
    git clone --filter=blob:none https://passt.top/passt "$SRC"
fi

if [ "$(git -C "$SRC" rev-parse HEAD)" != "$PIN" ]; then
    echo "== checking out passt upstream $PIN =="
    git -C "$SRC" checkout -q "$PIN"
fi
if [ -n "$(git -C "$SRC" status --porcelain)" ]; then
    die "$SRC is not clean; the build must start from the pinned upstream tree"
fi
if ! git -C "$SRC" apply --check \
    "$BASE/linux-um-arm64/tools/um-arm64/harness/passt-bionic.patch"; then
    die "passt-bionic.patch does not apply to $SRC at $PIN"
fi

mkdir -p "$ART" "$O"

echo "== building umnet + passt (project harness) =="
NDK="$NDK" SRC="$SRC" ART="$ART" O="$O" API="$API" PAGE="$PAGE" \
    "$HARNESS"

echo "== building passt-mtu1500 launcher =="
LAUNCHER_LOG=$ART/build-launcher.log
{
    echo "### launcher build $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "### ndk=$NDK api=$API page=$PAGE"
} >"$LAUNCHER_LOG"
"$TOOL/clang" --target="aarch64-linux-android$API" -O2 -Wall -Wextra \
    -static -Wl,-z,max-page-size="$PAGE" \
    -o "$ART/passt-mtu1500_bionic" \
    "$BASE/scripts/um-net-passt-mtu.c" 2>&1 | tee -a "$LAUNCHER_LOG"
"$TOOL/llvm-strip" --strip-all "$ART/passt-mtu1500_bionic"

# The harness already validates umnet/passt; apply the same contract to the
# launcher so a future NDK cannot silently ship a dynamic or misaligned file.
if "$TOOL/llvm-readelf" -l "$ART/passt-mtu1500_bionic" | grep -q INTERP; then
    die "passt-mtu1500_bionic has PT_INTERP"
fi
case "$(file -b "$ART/passt-mtu1500_bionic")" in
*"ARM aarch64"*) ;;
*) die "passt-mtu1500_bionic is not aarch64: $(file -b "$ART/passt-mtu1500_bionic")" ;;
esac
if ! "$TOOL/llvm-readelf" -n "$ART/passt-mtu1500_bionic" 2>/dev/null | grep -qi android; then
    die "passt-mtu1500_bionic has no Android ABI note"
fi
for align in $("$TOOL/llvm-readelf" -l "$ART/passt-mtu1500_bionic" |
    awk '$1 == "LOAD" { print $NF }'); do
    if [ "$((align))" -lt "$PAGE" ]; then
        die "passt-mtu1500_bionic LOAD aligned $align < $PAGE"
    fi
done

( cd "$ART" && sha256sum umnet_bionic passt_bionic passt-mtu1500_bionic \
    >SHA256SUMS )

{
    echo "format=1"
    echo "built=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "ndk=$NDK"
    echo "android-api=$API"
    echo "max-page-size=$PAGE"
    echo "host-kernel=$(uname -sr)"
    echo "passt-upstream=$PIN"
    echo "passt-patch=$BASE/linux-um-arm64/tools/um-arm64/harness/passt-bionic.patch"
    echo "passt-version=$(git -C "$SRC" describe --tags --always HEAD 2>/dev/null || echo unknown)-bionic"

    for f in umnet_bionic passt_bionic passt-mtu1500_bionic; do
        echo "asset.$f.file=$(file -b "$ART/$f")"
        echo "asset.$f.size=$(stat -c %s "$ART/$f")"
        echo "asset.$f.sha256=$(sha256sum "$ART/$f" | awk '{print $1}')"
    done
} >"$ART/NET-MANIFEST.txt"

echo "== artifacts =="
cat "$ART/SHA256SUMS"
echo "manifest=$ART/NET-MANIFEST.txt"
echo "build-net-umnet: ok"
