#!/bin/sh
# Debian 13 UML boot gate.
#
# Injected into the image as /um-command.sh by
# scripts/make-rootfs-debian13.sh.  /um-init runs it as PID 1 with /proc, /sys,
# /dev and /dev/pts mounted.  This script only probes the rootfs; it does not
# install anything and does not use the network.
#
# Exit 0 prints DEBIAN13_BOOT_OK.  A non-zero exit prints DEBIAN13_BOOT_FAILED,
# and /um-init then skips UMARM_BOOT_OK.

set -u

fail=0

section() {
    printf '\n===== %s =====\n' "$1"
}

mark_missing() {
    printf 'MISSING: %s\n' "$1"
    fail=1
}

section "cmdline"
cat /proc/cmdline

section "os-release"
if [ -r /etc/os-release ]; then
    cat /etc/os-release
else
    mark_missing /etc/os-release
fi

section "debian_version"
if [ -r /etc/debian_version ]; then
    printf 'debian_version='
    cat /etc/debian_version
else
    mark_missing /etc/debian_version
fi

section "uname"
uname -a

section "shells"
for p in /bin/bash /bin/sh; do
    if [ -x "$p" ]; then
        target=$(readlink -f "$p" 2>/dev/null || printf '%s' "$p")
        printf 'PRESENT %s -> %s\n' "$p" "$target"
    else
        mark_missing "$p"
    fi
done

section "glibc"
if [ -x /lib/aarch64-linux-gnu/libc.so.6 ]; then
    /lib/aarch64-linux-gnu/libc.so.6 2>&1 | sed -n '1,2p'
else
    mark_missing /lib/aarch64-linux-gnu/libc.so.6
fi

section "apt-get"
if [ -x /usr/bin/apt-get ]; then
    printf 'PRESENT /usr/bin/apt-get (not invoked in this phase)\n'
else
    mark_missing /usr/bin/apt-get
fi

section "init"
found_init=0
for p in /sbin/init /lib/systemd/systemd; do
    if [ -e "$p" ]; then
        printf 'PRESENT %s\n' "$p"
        found_init=1
    fi
done
if [ "$found_init" -eq 0 ]; then
    mark_missing '/sbin/init or /lib/systemd/systemd'
fi

section "mesa-vulkan"
# Presence probe only.  This phase must not install Mesa or Vulkan.
mesa_found=0
for pat in \
    /usr/lib/aarch64-linux-gnu/libGL.so* \
    /usr/lib/aarch64-linux-gnu/libEGL.so* \
    /usr/lib/aarch64-linux-gnu/libGLESv2.so* \
    /usr/lib/aarch64-linux-gnu/libgbm.so* \
    /usr/lib/aarch64-linux-gnu/libvulkan.so* \
    /usr/share/vulkan/icd.d/*.json; do
    for f in $pat; do
        if [ -e "$f" ]; then
            printf 'PRESENT %s\n' "$f"
            mesa_found=1
        fi
    done
done
if [ "$mesa_found" -eq 0 ]; then
    printf 'ABSENT: Mesa/Vulkan libraries (expected: not installed in this phase)\n'
fi

section "cpu"
online=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || printf '0')
proc_cpu=$(grep -c '^processor' /proc/cpuinfo 2>/dev/null || printf '0')
requested=0
for word in $(cat /proc/cmdline); do
    case "$word" in
        ncpus=*) requested=${word#ncpus=} ;;
    esac
done
printf 'ONLINE_CPUS=%s\n' "$online"
printf 'PROC_CPUINFO_PROCESSORS=%s\n' "$proc_cpu"
printf 'REQUESTED_NCPUS=%s\n' "$requested"
if [ "$online" -lt 1 ]; then
    mark_missing 'online CPU count'
fi
# If the boot command requested a specific ncpus, a lower online count means
# the kernel fell back (for example ptrace userspace without seccomp=on).
# That is not a valid SMP boot, so it must not report DEBIAN13_BOOT_OK.
if [ "$requested" -gt 0 ] && [ "$online" -ne "$requested" ]; then
    printf 'CPU_COUNT_MISMATCH=requested:%s online:%s\n' "$requested" "$online"
    fail=1
fi

section "memory"
grep -E '^(MemTotal|MemFree|MemAvailable):' /proc/meminfo
if command -v free >/dev/null 2>&1; then
    free -m
else
    printf 'free: not installed\n'
fi

section "system"
printf 'PID1='
tr '\0' ' ' < /proc/1/cmdline 2>/dev/null
printf '\n'
if [ -e /etc/cloud/cloud.cfg ]; then
    printf 'cloud-init=present\n'
else
    printf 'cloud-init=absent\n'
fi
printf 'fstab-root-entry: '
grep -E '^[^#].*[[:space:]]/[[:space:]]' /etc/fstab 2>/dev/null || printf 'none\n'

if [ "$fail" -eq 0 ]; then
    printf '\nDEBIAN13_BOOT_OK\n'
    exit 0
fi
printf '\nDEBIAN13_BOOT_FAILED\n'
exit 1
