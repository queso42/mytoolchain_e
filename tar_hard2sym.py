#!/usr/bin/env python3
"""Convert hardlinks in a tar archive to (relative) symlinks.

Usage:
    tar_hardlinks_to_symlinks.py input.tar[.gz|.bz2|.xz] output.tar[.gz|.bz2|.xz]

Input compression is auto-detected; output compression is chosen from the
output file extension. The archive is processed as a stream, so large
archives are not loaded into memory.
"""
import argparse
import os
import posixpath
import tarfile


def out_mode(path: str) -> str:
    p = path.lower()
    if p.endswith((".tar.gz", ".tgz")):
        return "w|gz"
    if p.endswith((".tar.bz2", ".tbz", ".tbz2")):
        return "w|bz2"
    if p.endswith((".tar.xz", ".txz")):
        return "w|xz"
    return "w|"


def to_symlink(member: tarfile.TarInfo) -> tarfile.TarInfo:
    """Return a symlink TarInfo equivalent to the given hardlink member."""
    # Hardlink targets are archive-root-relative; symlink targets are
    # relative to the link's own directory.
    link_dir = posixpath.dirname(member.name) or "."
    target = posixpath.relpath(member.linkname, link_dir)

    new = tarfile.TarInfo(member.name)
    new.type = tarfile.SYMTYPE
    new.linkname = target
    new.size = 0
    new.mode = member.mode
    new.uid, new.gid = member.uid, member.gid
    new.uname, new.gname = member.uname, member.gname
    new.mtime = member.mtime
    return new


def convert(src: str, dst: str) -> int:
    converted = 0
    with tarfile.open(src, "r|*") as tin, \
         tarfile.open(dst, out_mode(dst), format=tarfile.PAX_FORMAT) as tout:
        for member in tin:
            if member.islnk():
                tout.addfile(to_symlink(member))
                converted += 1
            elif member.isreg():
                tout.addfile(member, tin.extractfile(member))
            else:
                tout.addfile(member)
    return converted


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("input")
    ap.add_argument("output")
    args = ap.parse_args()

    if os.path.abspath(args.input) == os.path.abspath(args.output):
        ap.error("input and output must be different files")

    n = convert(args.input, args.output)
    print(f"Converted {n} hardlink(s) to symlink(s) -> {args.output}")


if __name__ == "__main__":
    main()
