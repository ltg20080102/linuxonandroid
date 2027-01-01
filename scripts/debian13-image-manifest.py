#!/usr/bin/env python3
"""Emit an ownership/mode manifest for an ext4 image using debugfs.

The official Debian 13 cloud image ships a disk image, not a file tree.  An
unprivileged debugfs rdump can extract the contents and ordinary permission
bits, but it cannot chown files, and it drops setuid/setgid/sticky bits.  This
script walks the ext4 image with debugfs's parseable listing and records each
inode's mode, uid and gid.  The build uses that manifest to restore metadata
under fakeroot before running mke2fs -d, and again afterwards to verify the
packed image.

Two things call this:
  * make-rootfs-debian13.sh, to record the official partition's metadata in
    rootfs/debian13/root.manifest before extracting the editable tree;
  * make-rootfs-debian13.sh again after mke2fs -d, to verify every path in the
    built image matches the metrics produced by debian13-apply-manifest.py.

Output (one entry per line, sorted by path):
    mode<TAB>uid<TAB>gid<TAB>path
mode is the permission bits only (no file type), in four octal digits.  Paths
are relative to the filesystem root; "." is the root directory.  Lines starting
with '#' are comments.
"""

import argparse
import os
import re
import stat
import subprocess
import sys

DEBUGFS = os.environ.get("DEBUGFS", "debugfs")


class ManifestError(RuntimeError):
    pass


def _run_debugfs(image, command):
    proc = subprocess.run(
        [DEBUGFS, "-R", command, image],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
    )
    if proc.returncode != 0:
        raise ManifestError(
            "debugfs failed (%s): %s" % (proc.returncode, command)
        )
    return proc.stdout.decode("utf-8", "surrogateescape")


def _quote(path):
    # libss (debugfs's command parser) understands double quotes and backslash
    # escapes.  The shell is not involved.
    return '"' + path.replace("\\", "\\\\").replace('"', '\\"') + '"'


def _root_metadata(image):
    text = _run_debugfs(image, "stat /")
    mode_match = re.search(r"Mode:\s+([0-7]+)", text)
    owner_match = re.search(r"User:\s+(\d+)\s+Group:\s+(\d+)", text)
    if not mode_match or not owner_match:
        raise ManifestError("could not parse debugfs stat / output")
    return (
        int(mode_match.group(1), 8) & 0o7777,
        int(owner_match.group(1)),
        int(owner_match.group(2)),
    )


def _parse_ls(output):
    # Parseable output is: /inode/mode/uid/gid/name/size/
    # A POSIX file name cannot contain '/', so splitting on '/' is safe.
    for line in output.splitlines():
        if not line.startswith("/"):
            continue
        parts = line.split("/")
        if len(parts) != 8:
            raise ManifestError("unexpected ls -p line: %r" % line)
        _, inode, mode_text, uid_text, gid_text, name, _size, _ = parts
        # Deleted directory entries can survive in directory blocks with inode
        # 0 and an empty name.  They are not part of the filesystem tree.
        if inode == "0" or name == "":
            continue
        if any(ch in name for ch in "\n\r\t"):
            raise ManifestError(
                "file name contains newline/tab, unsupported by manifest: %r"
                % name
            )
        yield name, int(mode_text, 8), int(uid_text), int(gid_text)


def build_manifest(image):
    entries = {}
    root_mode, root_uid, root_gid = _root_metadata(image)
    entries["."] = (root_mode, root_uid, root_gid)

    # Iterative DFS.  Each stack item is (absolute guest path, relative path).
    stack = [("/", "")]
    seen_dirs = set()
    while stack:
        guest_dir, rel_dir = stack.pop()
        if guest_dir in seen_dirs:
            raise ManifestError("directory reached twice: %s" % guest_dir)
        seen_dirs.add(guest_dir)
        listing = _run_debugfs(image, "ls -l -p " + _quote(guest_dir))
        for name, mode, uid, gid in _parse_ls(listing):
            if name in (".", ".."):
                continue
            if "/" in name:
                raise ManifestError("name contains '/': %r" % name)
            child_rel = name if rel_dir == "" else rel_dir + "/" + name
            child_guest = (
                "/" + name if guest_dir == "/" else guest_dir + "/" + name
            )
            if child_rel in entries:
                raise ManifestError("path reached twice: /%s" % child_rel)
            entries[child_rel] = (mode & 0o7777, uid, gid)
            if stat.S_ISDIR(mode):
                stack.append((child_guest, child_rel))
    return entries


def write_manifest(entries, output, source):
    count = len(entries)
    special = sum(1 for mode, _uid, _gid in entries.values() if mode & 0o7000)
    owners = {(uid, gid) for _mode, uid, gid in entries.values()}
    with open(
        output,
        "w",
        encoding="utf-8",
        errors="surrogateescape",
        newline="",
    ) as handle:
        handle.write("# Debian 13 arm64 rootfs ownership manifest\n")
        handle.write("# source: %s\n" % source)
        handle.write("# format: mode<TAB>uid<TAB>gid<TAB>path\n")
        handle.write("# mode is permission bits only (no file type), octal\n")
        for rel in sorted(entries):
            mode, uid, gid = entries[rel]
            handle.write("%04o\t%d\t%d\t%s\n" % (mode, uid, gid, rel))
    print(
        "manifest: %d entries, %d with setuid/setgid/sticky, %d distinct owners"
        % (count, special, len(owners)),
        file=sys.stderr,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", help="ext4 image to inspect")
    parser.add_argument("output", help="manifest file to write")
    args = parser.parse_args()

    entries = build_manifest(args.image)
    write_manifest(entries, args.output, os.path.basename(args.image))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ManifestError as error:
        print("ERROR: %s" % error, file=sys.stderr)
        sys.exit(1)
