#!/usr/bin/env python3
"""Apply the repeatable UML adaptations to the editable Armbian rootfs tree.

This script is run by scripts/make-rootfs-armbian.sh on every build.  It edits
only rootfs/armbian/root; the ownership/mode metadata is applied later by the
ext4 manifest tool under fakeroot.  It never uses the network or a package
manager.

What it does
  * removes the Banana Pi M5 BSP kernel, initrd, DTB, kernel modules, U-Boot
    and (by default) the 565 MiB firmware tree;
  * masks Armbian first-run/first-login/BSP units and removes their enablement
    symlinks, removes the first-login shell hook and the first-run markers;
  * masks ssh.service/ssh.socket/sshd units (override with --keep-ssh);
  * installs a /dev/ubda-only /etc/fstab and preserves the original;
  * sets hostname/hosts to armbian-uml;
  * creates the normal user "uml" (uid/gid 1000, password "uml", sudo group),
    an /etc/skel home and /etc/subuid//etc/subgid entries;
  * writes a local ownership override manifest for /home/uml, because those
    files must be uid/gid 1000 inside the image while the host tree is owned by
    the unprivileged build user.

The created files are idempotent: rerunning the script on an already prepared
tree is safe, and user-added files under /home/uml are preserved.
"""

import argparse
import os
import shutil
import stat
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FSTAB_SRC = ROOT / "scripts" / "armbian-fstab"

HOSTNAME = "armbian-uml"
UM_USER = "uml"
UM_UID = 1000
UM_GID = 1000
# SHA-512 crypt of password "uml" with the deterministic salt "umlarmbian".
# Generated with: openssl passwd -6 -salt umlarmbian uml
UM_PASSWORD_HASH = (
    "$6$umlarmbian$2dXoo3Qv7SGqxPF.l9i95QcQzCAcTJkfZ8NMVbQURia2bfJLoWoqibFi4Le7YBCURBlTIb4fXEPjtfaPtmU2r/"
)
UM_SHADOW_AGE = "20817"
UM_GROUPS = [
    "adm",
    "dialout",
    "cdrom",
    "floppy",
    "sudo",
    "audio",
    "video",
    "plugdev",
    "users",
    "render",
    "bluetooth",
    "netdev",
    "input",
]

HOSTS_TEXT = """127.0.0.1   localhost
127.0.1.1   armbian-uml
::1         localhost armbian-uml ip6-localhost ip6-loopback
fe00::0     ip6-localnet
ff00::0     ip6-mcastprefix
ff02::1     ip6-allnodes
ff02::2     ip6-allrouters
"""

# All Armbian service/timer units in this image.  They are board-specific,
# first-run or kernel-management helpers and are masked in /etc/systemd/system.
ARMBIAN_UNITS = [
    "armbian-boot-preset.service",
    "armbian-console-loglevel.service",
    "armbian-desktop-switch.service",
    "armbian-desktop-translations.service",
    "armbian-disable-autologin.service",
    "armbian-disable-autologin.timer",
    "armbian-firstrun.service",
    "armbian-firstrun-gui.service",
    "armbian-hardware-monitor.service",
    "armbian-hardware-optimize.service",
    "armbian-kernel-switch.service",
    "armbian-led-state.service",
    "armbian-luks-rekey.service",
    "armbian-ramlog.service",
    "armbian-resize-filesystem.service",
    "armbian-zram-config.service",
]

SSH_UNITS = [
    "ssh.service",
    "ssh.socket",
    "sshd.service",
    "sshd@.service",
    "sshd-keygen.service",
]

FIRST_RUN_MARKERS = [
    "root/.not_logged_in_yet",
    "root/.defer_rootfs_resize",
]

FIRST_RUN_PROFILE_HOOK = "etc/profile.d/armbian-check-first-login.sh"

BSP_MODULE_DIRS = [
    "usr/lib/modules/7.3.11-current-meson64",
]
BSP_UBOOT_DIR = "usr/lib/linux-u-boot-current-bananapim5"
BSP_FIRMWARE_DIR = "usr/lib/firmware"


def say(message):
    print("[prepare-armbian] %s" % message, flush=True)


def die(message):
    print("[prepare-armbian] ERROR: %s" % message, file=sys.stderr)
    raise SystemExit(1)


def read_text(path, default=None):
    try:
        return path.read_text(encoding="utf-8", errors="surrogateescape")
    except FileNotFoundError:
        return default


def write_text(path, text, mode=None):
    """Replace path with text, preserving an existing mode unless one is given."""
    try:
        old_mode = stat.S_IMODE(path.lstat().st_mode)
    except FileNotFoundError:
        old_mode = 0o644
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".armbian-tmp")
    tmp.write_text(text, encoding="utf-8", errors="surrogateescape")
    if mode is not None:
        os.chmod(tmp, mode)
    else:
        os.chmod(tmp, old_mode)
    os.replace(tmp, path)


def write_if_changed(path, text, mode=None):
    current = read_text(path)
    if current == text:
        return False
    write_text(path, text, mode)
    return True


def remove_path(path):
    if not os.path.lexists(path):
        return False
    if path.is_symlink() or path.is_file():
        path.unlink()
    elif path.is_dir():
        shutil.rmtree(path)
    else:
        path.unlink()
    return True


def read_lines(path):
    text = read_text(path)
    if text is None:
        die("required file missing: %s" % path)
    return text.splitlines()


def write_lines(path, lines, mode=None):
    write_if_changed(path, "\n".join(lines) + "\n", mode)


def find_line(lines, key):
    for index, line in enumerate(lines):
        if line.split(":", 1)[0] == key:
            return index
    return -1


def remove_bsp(tree, keep_firmware):
    removed = []

    boot = tree / "boot"
    if boot.is_dir():
        for entry in sorted(boot.iterdir()):
            remove_path(entry)
            removed.append("/boot/" + entry.name)

    for rel in BSP_MODULE_DIRS:
        path = tree / rel
        if remove_path(path):
            removed.append("/" + rel)

    modules_dir = tree / "usr/lib/modules"
    if modules_dir.is_dir():
        # Only the Banana Pi kernel module tree.  A later GPU phase may add
        # modules named after the UML kernel under /lib/modules; keep those.
        for entry in sorted(modules_dir.iterdir()):
            if entry.name.endswith("-current-meson64"):
                remove_path(entry)
                removed.append("/usr/lib/modules/" + entry.name)

    if remove_path(tree / BSP_UBOOT_DIR):
        removed.append("/" + BSP_UBOOT_DIR)

    if not keep_firmware and remove_path(tree / BSP_FIRMWARE_DIR):
        removed.append("/" + BSP_FIRMWARE_DIR)

    for rel in FIRST_RUN_MARKERS:
        if remove_path(tree / rel):
            removed.append("/" + rel)

    if remove_path(tree / FIRST_RUN_PROFILE_HOOK):
        removed.append("/" + FIRST_RUN_PROFILE_HOOK)

    say("removed BSP/first-run files: %d" % len(removed))
    if removed:
        for item in removed[:20]:
            print("  - %s" % item)
        if len(removed) > 20:
            print("  ... and %d more" % (len(removed) - 20))
    return removed


def mask_units(tree, units, label):
    """Mask units and delete their enablement symlinks anywhere in /etc/systemd."""
    systemd = tree / "etc/systemd/system"
    if not systemd.is_dir():
        die("not a systemd rootfs tree: %s" % systemd)
    wanted = set(units)
    removed_links = []

    # Enablement links live in <target>.wants/ and <unit>.requires/ directories.
    for dirpath, dirnames, filenames in os.walk(systemd):
        for name in list(dirnames) + list(filenames):
            path = Path(dirpath) / name
            if path.is_symlink() and name in wanted:
                target = os.readlink(path)
                path.unlink()
                removed_links.append("%s -> %s" % (path.relative_to(systemd), target))

    for unit in units:
        path = systemd / unit
        if path.is_symlink() and os.readlink(path) == "/dev/null":
            continue
        if os.path.lexists(path):
            if path.is_dir() and not path.is_symlink():
                shutil.rmtree(path)
            else:
                path.unlink()
        os.symlink("/dev/null", path)

    say("masked %s units: %d; removed enablement links: %d"
        % (label, len(units), len(removed_links)))
    return removed_links


def manage_fstab(tree):
    path = tree / "etc/fstab"
    original = tree / "etc/fstab.armbian-orig"
    current = read_text(path, "")
    lines = current.splitlines()

    root_uses_ubda = False
    forbidden = False
    for line in lines:
        fields = line.split()
        if not fields or fields[0].startswith("#"):
            continue
        if len(fields) >= 2 and fields[0] == "/dev/ubda" and fields[1] == "/":
            root_uses_ubda = True
        if fields[0].startswith("PARTUUID=") or any(
            field == "/boot/firmware" for field in fields
        ):
            forbidden = True

    if root_uses_ubda and not forbidden:
        say("fstab already uses /dev/ubda and has no PARTUUID//boot/firmware entry")
        return

    if not original.exists():
        write_text(original, current, 0o644)
        say("preserved original fstab as /etc/fstab.armbian-orig")
    write_text(path, FSTAB_SRC.read_text(encoding="utf-8"), 0o644)
    say("installed UML fstab: /dev/ubda root + tmpfs /tmp")


def manage_identity(tree):
    if write_if_changed(tree / "etc/hostname", HOSTNAME + "\n", 0o644):
        say("set /etc/hostname=%s" % HOSTNAME)
    if write_if_changed(tree / "etc/hosts", HOSTS_TEXT, 0o644):
        say("set /etc/hosts for %s" % HOSTNAME)

    # The first-run service would regenerate SSH keys.  It is masked, but make
    # the default explicit for anyone who unmasks it later.
    firstrun_default = tree / "etc/default/armbian-firstrun"
    current = read_text(firstrun_default)
    if current is not None:
        new = current.replace(
            "OPENSSHD_REGENERATE_HOST_KEYS=true",
            "OPENSSHD_REGENERATE_HOST_KEYS=false",
        )
        if write_if_changed(firstrun_default, new):
            say("set OPENSSHD_REGENERATE_HOST_KEYS=false in /etc/default/armbian-firstrun")


def ensure_account(tree):
    passwd = tree / "etc/passwd"
    group = tree / "etc/group"
    shadow = tree / "etc/shadow"
    gshadow = tree / "etc/gshadow"

    passwd_lines = read_lines(passwd)
    group_lines = read_lines(group)
    shadow_lines = read_lines(shadow)
    gshadow_lines = read_lines(gshadow)

    # Validate or create the primary account.
    user_index = find_line(passwd_lines, UM_USER)
    if user_index >= 0:
        fields = passwd_lines[user_index].split(":")
        if len(fields) < 7 or fields[2] != str(UM_UID) or fields[3] != str(UM_GID):
            die("existing %s account has unexpected uid/gid: %r"
                % (UM_USER, passwd_lines[user_index]))
    else:
        for line in passwd_lines:
            fields = line.split(":")
            if len(fields) >= 3 and fields[2] == str(UM_UID):
                die("uid %d is already used by %r" % (UM_UID, line))
        passwd_lines.append(
            "%s:x:%d:%d:UML desktop user:/home/%s:/bin/bash"
            % (UM_USER, UM_UID, UM_GID, UM_USER)
        )
        write_lines(passwd, passwd_lines)
        say("created passwd entry for %s (uid/gid %d:%d)"
            % (UM_USER, UM_UID, UM_GID))

    # Validate or create the matching private group.
    group_index = find_line(group_lines, UM_USER)
    if group_index >= 0:
        fields = group_lines[group_index].split(":")
        if len(fields) < 3 or fields[2] != str(UM_GID):
            die("existing %s group has unexpected gid: %r"
                % (UM_USER, group_lines[group_index]))
    else:
        for line in group_lines:
            fields = line.split(":")
            if len(fields) >= 3 and fields[2] == str(UM_GID):
                die("gid %d is already used by %r" % (UM_GID, line))
        group_lines.append("%s:x:%d:" % (UM_USER, UM_GID))
        write_lines(group, group_lines)
        say("created group %s (gid %d)" % (UM_USER, UM_GID))

    if find_line(shadow_lines, UM_USER) < 0:
        shadow_lines.append(
            "%s:%s:%s:0:99999:7:::"
            % (UM_USER, UM_PASSWORD_HASH, UM_SHADOW_AGE)
        )
        write_lines(shadow, shadow_lines)
        say("set %s password to uml (SHA-512 crypt)" % UM_USER)

    if find_line(gshadow_lines, UM_USER) < 0:
        gshadow_lines.append("%s:!::" % UM_USER)
        write_lines(gshadow, gshadow_lines)

    # Supplementary groups, in both /etc/group and /etc/gshadow.
    added_groups = []
    group_changed = False
    gshadow_changed = False
    for name in UM_GROUPS:
        index = find_line(group_lines, name)
        if index < 0:
            print("warning: group %s not present, skipping" % name)
            continue
        fields = group_lines[index].split(":")
        while len(fields) < 4:
            fields.append("")
        members = [m for m in fields[3].split(",") if m]
        if UM_USER not in members:
            members.append(UM_USER)
            fields[3] = ",".join(members)
            group_lines[index] = ":".join(fields)
            group_changed = True
            added_groups.append(name)

        gindex = find_line(gshadow_lines, name)
        if gindex >= 0:
            gfields = gshadow_lines[gindex].split(":")
            while len(gfields) < 4:
                gfields.append("")
            gmembers = [m for m in gfields[3].split(",") if m]
            if UM_USER not in gmembers:
                gmembers.append(UM_USER)
                gfields[3] = ",".join(gmembers)
                gshadow_lines[gindex] = ":".join(gfields)
                gshadow_changed = True

    if group_changed:
        write_lines(group, group_lines)
        say("added %s to groups: %s" % (UM_USER, ", ".join(added_groups)))
    if gshadow_changed:
        write_lines(gshadow, gshadow_lines)

    # Id maps for rootless helpers; both files are empty upstream.
    for name in ("subuid", "subgid"):
        path = tree / "etc" / name
        lines = read_text(path, "").splitlines()
        if not any(line.split(":", 1)[0] == UM_USER for line in lines):
            lines.append("%s:100000:65536" % UM_USER)
            write_lines(path, lines, 0o644)
            say("added %s:100000:65536 to /etc/%s" % (UM_USER, name))

    # Home directory from /etc/skel.  Preserve an existing home so editable
    # files and user changes survive a rebuild.
    home = tree / "home" / UM_USER
    home.parent.mkdir(parents=True, exist_ok=True)
    if home.is_symlink() or (home.exists() and not home.is_dir()):
        die("unexpected non-directory at /home/%s" % UM_USER)
    if not home.exists():
        skel = tree / "etc/skel"
        if skel.is_dir():
            shutil.copytree(skel, home, symlinks=True)
        else:
            home.mkdir()
        os.chmod(home, 0o755)
        say("created /home/%s from /etc/skel" % UM_USER)
    else:
        os.chmod(home, 0o755)

    return home


def write_extra_owners(tree, home, output):
    entries = []
    if home.exists():
        entries.append((home, "home/" + UM_USER))
        for dirpath, dirnames, filenames in os.walk(home):
            # os.walk does not follow directory symlinks; include them as entries.
            for name in list(dirnames) + list(filenames):
                path = Path(dirpath) / name
                if path.is_symlink():
                    # Symlinks are listed as file entries by os.walk, but a
                    # symlinked directory may appear in dirnames.  Handle both.
                    continue
                entries.append((path, path.relative_to(tree).as_posix()))
            for name in list(dirnames) + list(filenames):
                path = Path(dirpath) / name
                if path.is_symlink():
                    entries.append((path, path.relative_to(tree).as_posix()))

    lines = [
        "# ownership overrides for Armbian UML-created files",
        "# generated by scripts/armbian-prepare-tree.py",
        "# format: mode<TAB>uid<TAB>gid<TAB>path",
    ]
    seen = set()
    for path, rel in sorted(entries, key=lambda item: item[1]):
        if rel in seen:
            continue
        seen.add(rel)
        st = os.lstat(path)
        lines.append("%04o\t%d\t%d\t%s"
                     % (stat.S_IMODE(st.st_mode), UM_UID, UM_GID, rel))
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text("\n".join(lines) + "\n", encoding="utf-8",
                      errors="surrogateescape")
    say("wrote %d local ownership overrides to %s"
        % (len(lines) - 3, output))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tree", help="editable Armbian rootfs tree")
    parser.add_argument("extra_manifest",
                        help="where to write local ownership overrides")
    parser.add_argument("--keep-ssh", action="store_true",
                        help="do not mask ssh.service/ssh.socket/sshd units")
    parser.add_argument("--keep-firmware", action="store_true",
                        help="keep /usr/lib/firmware")
    args = parser.parse_args()

    tree = Path(args.tree).resolve()
    if not (tree / "etc/os-release").is_file():
        die("not a rootfs tree: %s" % tree)
    osrel = read_text(tree / "etc/os-release", "")
    if "Armbian" not in osrel:
        die("unexpected /etc/os-release (expected Armbian): %s" % tree)

    removed = remove_bsp(tree, args.keep_firmware)
    mask_units(tree, ARMBIAN_UNITS, "Armbian first-run/BSP")
    if args.keep_ssh:
        say("--keep-ssh: keeping the upstream SSH units and Enablement symlinks")
    else:
        mask_units(tree, SSH_UNITS, "SSH")

    manage_fstab(tree)
    manage_identity(tree)
    home = ensure_account(tree)
    write_extra_owners(tree, home, Path(args.extra_manifest).resolve())

    say("done: tree=%s, removed entries=%d" % (tree, len(removed)))


if __name__ == "__main__":
    try:
        main()
    except OSError as error:
        die(str(error))
