#!/usr/bin/env python3
"""Apply the ownership manifest to the editable Debian 13 rootfs tree.

debugfs rdump cannot restore owners or setuid/setgid/sticky bits for an
unprivileged user.  This script fakes chown through fakeroot, restores those
bits from the manifest, and finally writes the exact mode/uid/gid set that
mke2fs -d must reproduce in the image.

Run it under fakeroot (or as real root):

    fakeroot -- python3 scripts/debian13-apply-manifest.py \
        rootfs/debian13/root rootfs/debian13/root.manifest \
        rootfs/debian13/work/tree.expected.manifest

Paths present in the tree but absent from the manifest (newly added editable
files) become root:root and keep their host mode bits.  Paths in the manifest
that no longer exist in the tree are reported; --allow-missing permits them.

IMPORTANT: this container's fakeroot intercepts chown but returns EINVAL while
still recording the fake ownership.  Every chown is therefore verified with
lstat; a genuine failure raises.  The final image is verified separately by
make-rootfs-debian13.sh.
"""

import argparse
import errno
import os
import stat
import sys


def read_manifest(path):
    entries = {}
    with open(
        path, encoding="utf-8", errors="surrogateescape", newline=""
    ) as handle:
        for lineno, line in enumerate(handle, 1):
            if not line.strip() or line.startswith("#"):
                continue
            line = line.rstrip("\n")
            try:
                mode_text, uid_text, gid_text, rel = line.split("\t", 3)
                mode = int(mode_text, 8) & 0o7777
                uid = int(uid_text)
                gid = int(gid_text)
            except ValueError:
                raise SystemExit(
                    "%s:%d: malformed manifest line" % (path, lineno)
                )
            if rel in entries:
                raise SystemExit(
                    "%s:%d: duplicate manifest path %r" % (path, lineno, rel)
                )
            entries[rel] = (mode, uid, gid)
    return entries


def collect_tree(root):
    """Return [(path, rel, mode, is_link, is_dir)] for the whole tree."""
    result = []

    def add(path, rel):
        st = os.lstat(path)
        result.append(
            (
                path,
                rel,
                stat.S_IMODE(st.st_mode),
                stat.S_ISLNK(st.st_mode),
                stat.S_ISDIR(st.st_mode),
            )
        )

    add(root, ".")
    for dirpath, dirnames, filenames in os.walk(root):
        for name in dirnames:
            path = os.path.join(dirpath, name)
            add(path, os.path.relpath(path, root))
        for name in filenames:
            path = os.path.join(dirpath, name)
            add(path, os.path.relpath(path, root))
    return result


def set_owner(path, uid, gid, is_link):
    st = os.lstat(path)
    if (st.st_uid, st.st_gid) == (uid, gid):
        return False
    error = None
    try:
        if is_link:
            os.lchown(path, uid, gid)
        else:
            os.chown(path, uid, gid)
    except OSError as exc:
        error = exc
    st = os.lstat(path)
    if (st.st_uid, st.st_gid) != (uid, gid):
        if error is not None and error.errno != errno.EINVAL:
            raise error
        raise SystemExit(
            "chown failed for %s: wanted %d:%d, got %d:%d"
            % (path, uid, gid, st.st_uid, st.st_gid)
        )
    # This fakeroot returns EINVAL but records the ownership.  Accept that only
    # after lstat proves the fake owner changed.
    return True


def set_mode(path, mode):
    st = os.lstat(path)
    if stat.S_IMODE(st.st_mode) == mode:
        return False
    os.chmod(path, mode)
    return True


def write_expected(entries, output, root):
    with open(
        output,
        "w",
        encoding="utf-8",
        errors="surrogateescape",
        newline="",
    ) as handle:
        handle.write("# expected image ownership manifest\n")
        handle.write("# generated from the current editable rootfs tree\n")
        handle.write("# format: mode<TAB>uid<TAB>gid<TAB>path\n")
        for rel in sorted(entries):
            mode, uid, gid = entries[rel]
            handle.write("%04o\t%d\t%d\t%s\n" % (mode, uid, gid, rel))
    del root


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", help="editable rootfs tree")
    parser.add_argument("manifest", help="ownership manifest to apply")
    parser.add_argument(
        "expected", help="where to write the expected image manifest"
    )
    parser.add_argument(
        "--allow-missing",
        action="store_true",
        help="permit manifest paths that were deliberately removed from the tree",
    )
    args = parser.parse_args()

    if os.geteuid() != 0:
        raise SystemExit(
            "must run as root/fakeroot; otherwise arbitrary owners cannot be applied"
        )

    root = os.path.abspath(args.root)
    manifest = read_manifest(args.manifest)
    tree = collect_tree(root)
    seen = set()
    chowned = 0
    chmodded = 0
    extra = []

    # Pass 1: ownership.  Manifest entries get their recorded owners; editable
    # additions default to root:root.
    for path, rel, _mode, is_link, _is_dir in tree:
        seen.add(rel)
        if rel in manifest:
            _want_mode, uid, gid = manifest[rel]
        else:
            uid, gid = 0, 0
            extra.append(rel)
        if set_owner(path, uid, gid, is_link):
            chowned += 1

    # Pass 2: file modes.  Directories are handled last, deepest first, so a
    # restrictive directory mode cannot block access while the tree is walked.
    dirs = []
    for path, rel, mode, is_link, is_dir in tree:
        if rel in manifest:
            want = manifest[rel][0]
        else:
            want = mode
        if is_dir:
            dirs.append((path, want))
        elif not is_link:
            if set_mode(path, want):
                chmodded += 1
    for path, want in sorted(dirs, key=lambda item: item[0].count("/"), reverse=True):
        if set_mode(path, want):
            chmodded += 1

    # Build the expected post-apply metadata and verify the real fake stat.
    expected = {}
    problems = []
    for path, rel, _mode, is_link, _is_dir in tree:
        st = os.lstat(path)
        if rel in manifest:
            want_mode, want_uid, want_gid = manifest[rel]
        else:
            want_mode, want_uid, want_gid = (
                stat.S_IMODE(st.st_mode),
                0,
                0,
            )
        if not is_link:
            if stat.S_IMODE(st.st_mode) != want_mode:
                problems.append(
                    "%s: mode %04o, want %04o"
                    % (rel, stat.S_IMODE(st.st_mode), want_mode)
                )
        if (st.st_uid, st.st_gid) != (want_uid, want_gid):
            problems.append(
                "%s: owner %d:%d, want %d:%d"
                % (rel, st.st_uid, st.st_gid, want_uid, want_gid)
            )
        expected[rel] = (want_mode, want_uid, want_gid)

    missing = sorted(set(manifest) - seen)
    if missing:
        preview = ", ".join(missing[:5])
        print(
            "manifest paths missing from tree: %d (%s%s)"
            % (len(missing), preview, ", ..." if len(missing) > 5 else ""),
            file=sys.stderr,
        )
        if not args.allow_missing:
            raise SystemExit(
                "refusing to build: manifest entries are missing; pass "
                "--allow-missing if they were removed intentionally"
            )

    if problems:
        for problem in problems[:20]:
            print("metadata mismatch: " + problem, file=sys.stderr)
        raise SystemExit(
            "%d metadata mismatches after applying the manifest" % len(problems)
        )

    write_expected(expected, args.expected, root)
    print(
        "applied manifest: %d tree entries, %d chown, %d chmod, "
        "%d editable extras (root:root), %d missing"
        % (len(tree), chowned, chmodded, len(extra), len(missing)),
        file=sys.stderr,
    )
    if extra:
        preview = ", ".join(extra[:8])
        print(
            "new files (root:root by default): %s%s"
            % (preview, ", ..." if len(extra) > 8 else ""),
            file=sys.stderr,
        )
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except OSError as error:
        print("ERROR: %s" % error, file=sys.stderr)
        sys.exit(1)
