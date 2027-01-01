#!/bin/sh
# Armbian 26.11.11 XFCE UML boot gate.
#
# Injected into the image as /um-command.sh by
# scripts/make-rootfs-armbian.sh.  /um-init runs it as PID 1 with /proc, /sys,
# /dev and /dev/pts mounted.  The same script doubles as the boot gate for the
# optional systemd probe (see scripts/armbian-um-boot-gate.service).
#
# This script only probes the rootfs.  It installs nothing, uses no network and
# does not start Xorg/LightDM.  The current 7.3.1 UML kernel has no DRM, FB or
# VT support, so a graphical display is deliberately NOT verified here; the
# gate verifies that the graphical userspace is present and reports the missing
# kernel display nodes instead.
#
# Exit 0 prints ARMBIAN_GUI_BOOT_OK.  Any missing required component fails the
# gate and /um-init then skips UMARM_BOOT_OK.

set -u

fail=0

section() {
    printf '\n===== %s =====\n' "$1"
}

mark_missing() {
    printf 'MISSING: %s\n' "$1"
    fail=1
}

req_file() {
    if [ -e "$1" ]; then
        printf 'PRESENT %s\n' "$1"
    else
        mark_missing "$1"
    fi
}

req_exec() {
    if [ -x "$1" ]; then
        printf 'PRESENT %s\n' "$1"
    else
        mark_missing "$1"
    fi
}

opt_file() {
    if [ -e "$1" ]; then
        printf 'PRESENT %s\n' "$1"
    else
        printf 'ABSENT %s\n' "$1"
    fi
}

req_glob() {
    req_glob_pattern=$1
    req_glob_found=0
    for req_glob_path in $req_glob_pattern; do
        if [ -e "$req_glob_path" ]; then
            printf 'PRESENT %s\n' "$req_glob_path"
            req_glob_found=1
        fi
    done
    if [ "$req_glob_found" -eq 0 ]; then
        mark_missing "$req_glob_pattern"
    fi
}

dpkg_version() {
    dpkg_pkg=$1
    dpkg_ver=
    if [ -r /var/lib/dpkg/status ]; then
        dpkg_ver=$(awk -v p="$dpkg_pkg" 'BEGIN { RS=""; FS="\n" }
            $1 == "Package: " p {
                for (i = 1; i <= NF; i++)
                    if ($i ~ /^Version: /) { print substr($i, 10); exit }
            }' /var/lib/dpkg/status)
    fi
    if [ -n "$dpkg_ver" ]; then
        printf '%s=%s\n' "$dpkg_pkg" "$dpkg_ver"
    else
        printf '%s=NOT_IN_DPKG_STATUS\n' "$dpkg_pkg"
    fi
}

shadow_state() {
    shadow_user=$1
    if [ ! -r /etc/shadow ]; then
        printf '%s-shadow=UNREADABLE\n' "$shadow_user"
        return 0
    fi
    shadow_value=$(awk -F: -v u="$shadow_user" '$1 == u {
        if ($2 == "") print "EMPTY";
        else if ($2 ~ /^[!*]/) print "LOCKED";
        else print "HASHED";
        exit
    }' /etc/shadow)
    if [ -z "$shadow_value" ]; then
        printf '%s-shadow=ABSENT\n' "$shadow_user"
    else
        printf '%s-shadow=%s\n' "$shadow_user" "$shadow_value"
    fi
}

password_usable() {
    password_user=$1
    password_hash=$(awk -F: -v u="$password_user" '$1 == u { print $2; exit }' /etc/shadow 2>/dev/null)
    case "$password_hash" in
        ''|'!'*|'*'*)
            printf '%s_password_usable=no\n' "$password_user"
            return 1
            ;;
        *)
            printf '%s_password_usable=yes\n' "$password_user"
            return 0
            ;;
    esac
}

section "cmdline"
if [ -r /proc/cmdline ]; then
    cat /proc/cmdline
else
    mark_missing /proc/cmdline
fi

section "os-release"
if [ -r /etc/os-release ]; then
    cat /etc/os-release
else
    mark_missing /etc/os-release
fi
printf 'UBUNTU_VERSION_ID='
sed -n 's/^VERSION_ID=//p' /etc/os-release 2>/dev/null | head -n 1
if [ -r /etc/debian_version ]; then
    printf 'debian_version='
    cat /etc/debian_version
else
    mark_missing /etc/debian_version
fi

section "uname"
uname -a

section "shell-and-glibc"
req_exec /bin/bash
req_exec /bin/sh
if [ -x /lib/aarch64-linux-gnu/libc.so.6 ]; then
    /lib/aarch64-linux-gnu/libc.so.6 2>&1 | sed -n '1,2p'
else
    mark_missing /lib/aarch64-linux-gnu/libc.so.6
fi

section "cpu"
online_cpus=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || printf '0')
proc_cpu_processors=$(awk '/^processor/ { n++ } END { print n + 0 }' /proc/cpuinfo 2>/dev/null || printf '0')
requested_ncpus=0
for word in $(cat /proc/cmdline 2>/dev/null); do
    case "$word" in
        ncpus=*) requested_ncpus=${word#ncpus=} ;;
    esac
done
printf 'ONLINE_CPUS=%s\n' "$online_cpus"
printf 'PROC_CPUINFO_PROCESSORS=%s\n' "$proc_cpu_processors"
printf 'REQUESTED_NCPUS=%s\n' "$requested_ncpus"
if command -v dmesg >/dev/null 2>&1; then
    smp_brought_up=$(dmesg 2>/dev/null | grep -m1 'smp: Brought up' || true)
    if [ -n "$smp_brought_up" ]; then
        printf 'SMP_BROUGHT_UP=%s\n' "$smp_brought_up"
    else
        printf 'SMP_BROUGHT_UP=not-found-in-dmesg\n'
    fi
else
    printf 'SMP_BROUGHT_UP=dmesg-not-installed\n'
fi
if [ "$online_cpus" -lt 1 ]; then
    mark_missing 'online CPU count'
fi
# A lower online count than ncpus= means the kernel fell back, e.g. ptrace
# userspace without seccomp=on.  That is not an SMP boot and must not pass.
if [ "$requested_ncpus" -gt 0 ] && [ "$online_cpus" -ne "$requested_ncpus" ]; then
    printf 'CPU_COUNT_MISMATCH=requested:%s online:%s\n' "$requested_ncpus" "$online_cpus"
    fail=1
fi

section "memory"
grep -E '^(MemTotal|MemFree|MemAvailable):' /proc/meminfo 2>/dev/null
if command -v free >/dev/null 2>&1; then
    free -m
else
    printf 'free: not installed\n'
fi

section "uml-boot-gate"
req_exec /um-init
req_file /um-command.sh

section "accounts-and-login"
for account in root uml; do
    if account_info=$(awk -F: -v u="$account" '$1 == u {
            printf "uid=%s gid=%s home=%s shell=%s", $3, $4, $6, $7;
            found = 1
        } END { if (!found) exit 1 }' /etc/passwd); then
        printf 'ACCOUNT %s %s\n' "$account" "$account_info"
    else
        mark_missing "passwd entry for $account"
    fi
    shadow_state "$account"
done
if ! password_usable root; then
    mark_missing 'usable root password'
fi
if ! password_usable uml; then
    mark_missing 'usable uml password'
fi
if [ -d /home/uml ]; then
    printf 'HOME /home/uml owner=%s mode=%s\n' \
        "$(stat -c '%u:%g' /home/uml 2>/dev/null)" \
        "$(stat -c '%a' /home/uml 2>/dev/null)"
else
    mark_missing /home/uml
fi
if command -v id >/dev/null 2>&1; then
    printf 'UML_GROUPS='
    id -nG uml 2>/dev/null || printf 'unknown'
    printf '\n'
fi
req_exec /bin/login
if [ -L /etc/systemd/system/getty.target.wants/getty@tty1.service ]; then
    printf 'GETTY_TTY1=enabled\n'
else
    printf 'GETTY_TTY1=disabled\n'
fi
if grep -q 'autologin root' /etc/systemd/system/getty@.service.d/override.conf 2>/dev/null; then
    printf 'GETTY_TTY1_AUTOLOGIN=root\n'
else
    printf 'GETTY_TTY1_AUTOLOGIN=disabled\n'
fi
if [ -L /etc/systemd/system/display-manager.service ]; then
    printf 'DISPLAY_MANAGER_LINK=present -> %s\n' \
        "$(readlink /etc/systemd/system/display-manager.service 2>/dev/null)"
else
    printf 'DISPLAY_MANAGER_LINK=absent\n'
fi
ssh_enabled=no
for ssh_link in \
    /etc/systemd/system/sockets.target.wants/ssh.socket \
    /etc/systemd/system/multi-user.target.wants/ssh.service
do
    if [ -L "$ssh_link" ]; then
        ssh_enabled=yes
    fi
done
ssh_masked=yes
for ssh_unit in ssh.service ssh.socket sshd.service sshd@.service sshd-keygen.service; do
    if [ ! -L "/etc/systemd/system/$ssh_unit" ] ||
       [ "$(readlink "/etc/systemd/system/$ssh_unit" 2>/dev/null)" != /dev/null ]; then
        ssh_masked=no
    fi
done
printf 'SSH_ENABLED=%s\n' "$ssh_enabled"
printf 'SSH_UNITS_MASKED=%s\n' "$ssh_masked"
printf 'SSH_CONFIG_PERMIT_ROOT_LOGIN='
awk '/^[[:space:]]*PermitRootLogin/ { print $2; exit }' /etc/ssh/sshd_config 2>/dev/null || printf 'unknown'
printf '\n'

section "first-run-and-bsp-cleanup"
for marker in /root/.not_logged_in_yet /root/.defer_rootfs_resize; do
    if [ -e "$marker" ]; then
        printf 'STALE_MARKER_PRESENT %s\n' "$marker"
        fail=1
    else
        printf 'STALE_MARKER_ABSENT %s\n' "$marker"
    fi
done
for unit in \
    armbian-boot-preset.service \
    armbian-console-loglevel.service \
    armbian-desktop-switch.service \
    armbian-desktop-translations.service \
    armbian-disable-autologin.service \
    armbian-disable-autologin.timer \
    armbian-firstrun.service \
    armbian-firstrun-gui.service \
    armbian-hardware-monitor.service \
    armbian-hardware-optimize.service \
    armbian-kernel-switch.service \
    armbian-led-state.service \
    armbian-luks-rekey.service \
    armbian-ramlog.service \
    armbian-resize-filesystem.service \
    armbian-zram-config.service
do
    unit_path=/etc/systemd/system/$unit
    if [ -L "$unit_path" ] && [ "$(readlink "$unit_path" 2>/dev/null)" = /dev/null ]; then
        printf 'MASKED %s\n' "$unit"
    else
        printf 'NOT_MASKED %s\n' "$unit"
        fail=1
    fi
done
remaining_armbian_links=$(find /etc/systemd/system -mindepth 2 -type l -name 'armbian-*' 2>/dev/null || true)
if [ -n "$remaining_armbian_links" ]; then
    printf 'ARMBIAN_ENABLED_LINKS=%s\n' "$remaining_armbian_links"
    fail=1
else
    printf 'ARMBIAN_ENABLED_LINKS=none\n'
fi
if [ -e /etc/profile.d/armbian-check-first-login.sh ]; then
    printf 'FIRSTLOGIN_PROFILE_HOOK=present\n'
else
    printf 'FIRSTLOGIN_PROFILE_HOOK=removed\n'
fi
bsp_boot_entries=$(ls -A /boot 2>/dev/null | wc -l | tr -d ' ')
bsp_module_entries=$(find /lib/modules -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' ')
printf 'BSP_BOOT_ENTRIES=%s\n' "$bsp_boot_entries"
printf 'BSP_MODULE_ENTRIES=%s\n' "$bsp_module_entries"
if [ -e /usr/lib/firmware ] || [ -e /lib/firmware ]; then
    printf 'BSP_FIRMWARE=present\n'
else
    printf 'BSP_FIRMWARE=removed\n'
fi
if [ -d /usr/lib/linux-u-boot-current-bananapim5 ]; then
    printf 'BSP_UBOOT=present\n'
else
    printf 'BSP_UBOOT=removed\n'
fi
if [ -r /etc/armbian-release ]; then
    printf 'ARMBIAN_BOARD='
    sed -n 's/^BOARD=//p' /etc/armbian-release | head -n 1
fi

section "xfce"
req_exec /usr/bin/startxfce4
req_exec /usr/bin/xfce4-session
req_exec /usr/bin/xfwm4
req_exec /usr/bin/xfce4-panel
req_file /usr/share/xsessions/xfce.desktop
req_file /usr/share/wayland-sessions/xfce-wayland.desktop
opt_file /usr/bin/xfce4-terminal
dpkg_version xfce4
dpkg_version xfce4-session
dpkg_version xfwm4
dpkg_version xfce4-panel

section "lightdm-xorg-wayland"
req_exec /usr/sbin/lightdm
req_exec /usr/lib/xorg/Xorg
req_file /usr/lib/xorg/modules/drivers/modesetting_drv.so
req_exec /usr/sbin/slick-greeter
req_file /usr/share/xsessions/xfce.desktop
opt_file /usr/bin/Xwayland
opt_file /usr/bin/Xvfb
opt_file /usr/lib/xorg/modules/drivers/dummy_drv.so
opt_file /usr/lib/xorg/modules/drivers/fbdev_drv.so
printf 'LIGHTDM_SERVICE='
if [ -e /usr/lib/systemd/system/lightdm.service ]; then
    printf 'present\n'
else
    printf 'absent\n'
    mark_missing /usr/lib/systemd/system/lightdm.service
fi
dpkg_version lightdm
dpkg_version slick-greeter
dpkg_version xserver-xorg-core

section "mesa-vulkan"
req_glob '/usr/lib/aarch64-linux-gnu/libGL.so*'
req_glob '/usr/lib/aarch64-linux-gnu/libEGL.so*'
req_glob '/usr/lib/aarch64-linux-gnu/libGLESv2.so*'
req_glob '/usr/lib/aarch64-linux-gnu/libgbm.so*'
req_glob '/usr/lib/aarch64-linux-gnu/libvulkan.so*'
req_file /usr/lib/aarch64-linux-gnu/libvulkan_virtio.so
req_file /usr/lib/aarch64-linux-gnu/libvulkan_lvp.so
req_file /usr/lib/aarch64-linux-gnu/dri/virtio_gpu_dri.so
req_file /usr/lib/aarch64-linux-gnu/dri/zink_dri.so
req_file /usr/lib/aarch64-linux-gnu/dri/swrast_dri.so
req_file /usr/share/vulkan/icd.d/virtio_icd.json
req_file /usr/share/vulkan/icd.d/lvp_icd.json
req_exec /usr/bin/vulkaninfo
req_exec /usr/bin/vkcube
for icd in /usr/share/vulkan/icd.d/virtio_icd.json \
           /usr/share/vulkan/icd.d/lvp_icd.json
do
    if [ -r "$icd" ]; then
        printf 'ICD %s\n' "$icd"
        sed -n '/"library_path"/p; /"api_version"/p' "$icd"
    fi
done
dpkg_version mesa-vulkan-drivers
dpkg_version libgl1-mesa-dri
dpkg_version libegl-mesa0
dpkg_version libvulkan1
dpkg_version vulkan-tools

section "kernel-display-capabilities"
if [ -d /sys/class/drm ]; then
    printf 'SYS_CLASS_DRM=present\n'
    printf 'SYS_CLASS_DRM_ENTRIES=%s\n' \
        "$(ls -A /sys/class/drm 2>/dev/null | wc -l | tr -d ' ')"
else
    printf 'SYS_CLASS_DRM=absent\n'
fi
for node in /dev/dri /dev/fb0 /dev/tty0; do
    if [ -e "$node" ]; then
        printf 'NODE_PRESENT %s\n' "$node"
    else
        printf 'NODE_ABSENT %s\n' "$node"
    fi
done
# The installed rootfs is complete, but this kernel cannot present a display.
# Do not claim a GUI boot until DRM/FB/VT (and later virtio-gpu) exist.
printf 'GUI_DISPLAY_STATUS=not-verified-kernel-has-no-drm-fb-vt\n'

section "init-systemd"
printf 'PID1='
tr '\0' ' ' < /proc/1/cmdline 2>/dev/null
printf '\n'
for init_path in /sbin/init /lib/systemd/systemd; do
    if [ -e "$init_path" ]; then
        printf 'PRESENT %s\n' "$init_path"
    else
        printf 'ABSENT %s\n' "$init_path"
    fi
done
pid1_cmdline=$(tr '\0' ' ' < /proc/1/cmdline 2>/dev/null || true)
case "$pid1_cmdline" in
    *systemd*)
        printf 'SYSTEMD_PID1=yes\n'
        systemctl --version 2>/dev/null | sed -n '1p'
        systemd_state=$(systemctl is-system-running 2>/dev/null || true)
        printf 'SYSTEMD_STATE=%s\n' "${systemd_state:-unknown}"
        systemctl --no-pager --plain --no-legend --state=failed list-units 2>/dev/null |
            sed 's/^/FAILED_UNIT /'
        ;;
    *)
        printf 'SYSTEMD_PID1=no\n'
        ;;
esac

section "fstab"
if [ -r /etc/fstab ]; then
    cat /etc/fstab
else
    mark_missing /etc/fstab
fi
if grep -Eq '^/dev/ubda[[:space:]]+/[[:space:]]' /etc/fstab 2>/dev/null; then
    printf 'FSTAB_ROOT_DEVICE=/dev/ubda\n'
else
    printf 'FSTAB_ROOT_DEVICE=missing\n'
    mark_missing '/dev/ubda root entry in /etc/fstab'
fi
if grep -Eq '^[^#].*(PARTUUID=|/boot/firmware)' /etc/fstab 2>/dev/null; then
    printf 'FSTAB_PARTUUID_OR_BOOT_FIRMWARE=present\n'
    fail=1
else
    printf 'FSTAB_PARTUUID_OR_BOOT_FIRMWARE=absent\n'
fi

if [ "$fail" -eq 0 ]; then
    printf '\nARMBIAN_GUI_BOOT_OK\n'
    exit 0
fi
printf '\nARMBIAN_GUI_BOOT_FAILED\n'
exit 1
