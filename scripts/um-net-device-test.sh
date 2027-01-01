#!/usr/bin/env bash
# Host-side runner for the UML network bridge on an Android phone.
#
# It uses only ADB: it pushes the already-built helpers and the existing
# /data/local/tmp rootfs images, starts UML through umnet + the MTU launcher,
# and pulls the guest console log back.  It never touches the workspace's
# canonical rootfs/armbian (or any other) image and does not use apt.
#
# Requirements on the device:
#   /data/local/tmp/alpine.ext4     Alpine rootfs (used with the Alpine probe)
#   /data/local/tmp/armbian.ext4    Armbian rootfs (glibc probe)
#   /data/local/tmp/debian13.ext4   optional Debian 13 rootfs (glibc probe)
#   /data/local/tmp/um-net          created here; binaries are pushed into it
#
# passt's prepatched mode refuses root/setid credentials, so when adb shell is
# root (the KernelSU phone) the helper is run with "su shell" (uid 2000).  The
# rootfs images and session directory must be readable by that uid; the test
# directory is chmod 777 because umnet also writes its .uml directory there.
#
# Usage:
#   ADB=/path/to/adb ANDROID_SERIAL=595c95a1 \
#       scripts/um-net-device-test.sh --rootfs both --dns auto
#
# Options:
#   --rootfs alpine|armbian|debian13|both   (default: both = alpine + armbian)
#   --dns auto|ADDR                          (default auto: active Wi-Fi/Ethernet DNS)
#   --no-ipv6                                (default: IPv6 helper + checks enabled)
#   --ncpus N  --mem SIZE  --timeout SECONDS
#   --logdir DIR                              (default build/network)
#
# The script writes logs to build/network/device-net-<rootfs>.log and prints
# one PASS/FAIL line per tested rootfs from the guest's NET_PROBE_OK marker.
set -euo pipefail

BASE=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ADB=${ADB:-adb}
ANDROID_SERIAL=${ANDROID_SERIAL:-}
NET_DIR=${NET_DIR:-/data/local/tmp/um-net}
ROOTFS=both
DNS=auto
IPV6=1
NCPUS=4
MEM=512M
UML_TIMEOUT=190
LOGDIR=$BASE/build/network

ART=$BASE/build/net-artifacts
KERNEL=$BASE/build/bionic-artifacts/linux-bionic
PROBE_ALPINE=$BASE/scripts/um-net-guest-probe-alpine.sh
PROBE_GLIBC=$BASE/scripts/um-net-guest-probe-glibc.sh

die() { echo "um-net-device-test: $*" >&2; exit 1; }

usage() {
    sed -n '2,/^set -euo/p' "$0" | sed 's/^# \{0,1\}//; /^set -euo/d'
}

adb() {
    if [ -n "$ANDROID_SERIAL" ]; then
        "$ADB" -s "$ANDROID_SERIAL" "$@"
    else
        "$ADB" "$@"
    fi
}

while [ $# -gt 0 ]; do
    case "$1" in
    --rootfs) ROOTFS=${2:?}; shift 2 ;;
    --dns) DNS=${2:?}; shift 2 ;;
    --no-ipv6) IPV6=0; shift ;;
    --ipv6) IPV6=1; shift ;;
    --ncpus) NCPUS=${2:?}; shift 2 ;;
    --mem) MEM=${2:?}; shift 2 ;;
    --timeout) UML_TIMEOUT=${2:?}; shift 2 ;;
    --logdir) LOGDIR=${2:?}; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (try --help)" ;;
    esac
done

case "$ROOTFS" in
alpine|armbian|debian13|both) ;;
*) die "--rootfs must be alpine, armbian, debian13 or both" ;;
esac

for f in "$ART/umnet_bionic" "$ART/passt_bionic" \
    "$ART/passt-mtu1500_bionic" "$KERNEL" \
    "$PROBE_ALPINE" "$PROBE_GLIBC"; do
    [ -f "$f" ] || die "missing host file: $f"
done

command -v "$ADB" >/dev/null 2>&1 || die "ADB not runnable: $ADB (set ADB=)"
adb get-state >/dev/null 2>&1 || die "no adb device (set ANDROID_SERIAL=...)"
mkdir -p "$LOGDIR"

if [ -f "$ART/SHA256SUMS" ]; then
    (cd "$ART" && sha256sum -c SHA256SUMS) || die "net artifacts do not match SHA256SUMS"
fi

# Active IPv4 DNS of the default network, from Android's own state.  Android
# has no /etc/resolv.conf; passing a public resolver instead is what made the
# Alpine musl resolver fail here (the network answered AAAA with NXDOMAIN).
discover_dns() {
    adb shell 'iface=$(ip route get 1.1.1.1 2>/dev/null | sed -n "s/.* dev \([^ ]*\).*/\1/p" | head -1); line=$(dumpsys connectivity 2>/dev/null | grep "InterfaceName: $iface" | head -1); echo "$line" | sed -n "s/.*DnsAddresses: \[ \([^]]*\) \].*/\1/p" | tr "," "\n" | tr -d "/ " | grep -E "^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$" | head -1' |
        tr -d '\r\n'
}

if [ "$DNS" = auto ]; then
    DNS=$(discover_dns || true)
    if [ -z "$DNS" ]; then
        DNS=8.8.8.8
        echo "warning: could not read the active DNS; falling back to $DNS" >&2
    fi
fi
case "$DNS" in
*:*) die "--dns needs an IPv4 address (passt's DHCPv4 option); got $DNS" ;;
esac
echo "dns=$DNS ipv6=$IPV6 ncpus=$NCPUS mem=$MEM"

# Push helpers once.  Push, then compare hashes on the device rather than
# assuming adb transferred the bytes we think it did.
adb shell "mkdir -p '$NET_DIR/session' '$NET_DIR/tmp'" >/dev/null
adb shell "chmod 777 '$NET_DIR' '$NET_DIR/session' '$NET_DIR/tmp'" >/dev/null
push_and_verify() {
    local local_file=$1 remote_name=$2
    adb push "$local_file" "$NET_DIR/$remote_name" >/dev/null
    adb shell "chmod 755 '$NET_DIR/$remote_name'" >/dev/null
    local h_local h_remote
    h_local=$(sha256sum "$local_file" | awk '{print $1}')
    h_remote=$(adb shell "sha256sum '$NET_DIR/$remote_name'" | tr -d '\r' | awk '{print $1}')
    [ "$h_local" = "$h_remote" ] ||
        die "hash mismatch after push: $remote_name ($h_local != $h_remote)"
}
push_and_verify "$ART/umnet_bionic" umnet
push_and_verify "$ART/passt_bionic" passt-bionic
push_and_verify "$ART/passt-mtu1500_bionic" passt-mtu1500
push_and_verify "$KERNEL" linux-bionic

run_case() {
    local case_name=$1 image=$2 probe=$3 out remote_script
    remote_script=$NET_DIR/run-umnet-$case_name.sh
    out=$NET_DIR/boot-net-$case_name.out

    adb shell "[ -f '$image' ]" || die "missing device rootfs image: $image"
    adb push "$probe" "$NET_DIR/session/init.sh" >/dev/null
    adb shell "chmod 755 '$NET_DIR/session/init.sh'" >/dev/null

    local ipv6_umnet= ipv6_probe=
    if [ "$IPV6" = 1 ]; then
        ipv6_umnet="--ipv6 --ipv6-dns none"
        ipv6_probe="umnet_ipv6=1"
    fi

    local inner
    # No single quotes inside $inner: it is embedded in a single-quoted
    # argument to su below.  The paths and values used here contain no spaces.
    inner="cd $NET_DIR && HOME=$NET_DIR TMPDIR=$NET_DIR/tmp timeout $UML_TIMEOUT ./umnet --dns $DNS $ipv6_umnet --passt ./passt-mtu1500 -- ./linux-bionic mem=$MEM ncpus=$NCPUS seccomp=on panic=-1 con=null con0=null,fd:1 init=/um-init ubd0=$image root=/dev/ubda rw neoproot_session=$NET_DIR/session umnet_dns=$DNS $ipv6_probe 2>&1"

    {
        echo '#!/system/bin/sh'
        echo 'set -u'
        echo "out='$out'"
        echo 'if [ "$(id -u)" = 0 ]; then'
        echo "    su shell -c '$inner' | cat > \"\$out\""
        echo 'else'
        echo "    sh -c '$inner' | cat > \"\$out\""
        echo 'fi'
    } >"$LOGDIR/.run-umnet-$case_name.sh"
    chmod 755 "$LOGDIR/.run-umnet-$case_name.sh"
    adb push "$LOGDIR/.run-umnet-$case_name.sh" "$remote_script" >/dev/null
    adb shell "chmod 755 '$remote_script'" >/dev/null

    echo "=== $case_name: image=$image probe=$(basename "$probe") ==="
    adb shell "$remote_script" || true
    adb exec-out cat "$out" > "$LOGDIR/device-net-$case_name.log" 2>/dev/null ||
        adb shell "cat '$out'" > "$LOGDIR/device-net-$case_name.log"
    tr -d '\r' < "$LOGDIR/device-net-$case_name.log" > "$LOGDIR/.tmp" &&
        mv "$LOGDIR/.tmp" "$LOGDIR/device-net-$case_name.log"
    rm -f "$LOGDIR/.run-umnet-$case_name.sh"

    if grep -q '^NET_PROBE_OK=1$' "$LOGDIR/device-net-$case_name.log"; then
        echo "verdict=$case_name PASS log=$LOGDIR/device-net-$case_name.log"
        grep -E '^NET_[A-Z0-9_]+_OK=1$' "$LOGDIR/device-net-$case_name.log" |
            sed 's/^/  /' || true
        return 0
    else
        echo "verdict=$case_name FAIL log=$LOGDIR/device-net-$case_name.log"
        grep -E '^NET_[A-Z0-9_]+_OK=0$|^GUEST_|^NET_PROBE' \
            "$LOGDIR/device-net-$case_name.log" | tail -30 | sed 's/^/  /' ||
            true
        return 1
    fi
}

rc=0
if [ "$ROOTFS" = alpine ] || [ "$ROOTFS" = both ]; then
    run_case alpine /data/local/tmp/alpine.ext4 "$PROBE_ALPINE" || rc=1
fi
if [ "$ROOTFS" = armbian ] || [ "$ROOTFS" = both ]; then
    run_case armbian /data/local/tmp/armbian.ext4 "$PROBE_GLIBC" || rc=1
fi
if [ "$ROOTFS" = debian13 ]; then
    run_case debian13 /data/local/tmp/debian13.ext4 "$PROBE_GLIBC" || rc=1
fi

# Leftovers are an actual failure of teardown: the next run would inherit a
# stale helper holding a socket.
left=$(adb shell 'ps -A 2>/dev/null | grep -E "umnet|passt-bionic|linux-bionic" | grep -v grep || true' | tr -d '\r')
if [ -n "$left" ]; then
    echo "leftover network processes on device:" >&2
    echo "$left" >&2
    rc=1
fi

exit "$rc"
