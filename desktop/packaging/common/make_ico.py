#!/usr/bin/env python3
"""Wrap a PNG in a single-image Windows .ico container (Vista+ PNG format)."""
import struct
import sys
from pathlib import Path


def main(argv=None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) != 2:
        print("usage: make_ico.py <input.png> <output.ico>", file=sys.stderr)
        return 2
    src, dst = Path(argv[0]), Path(argv[1])
    data = src.read_bytes()
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        print("input is not a PNG", file=sys.stderr)
        return 1
    width, height = struct.unpack(">II", data[16:24])
    if width > 256 or height > 256:
        print("PNG must be at most 256x256", file=sys.stderr)
        return 1
    header = struct.pack("<HHH", 0, 1, 1)
    entry = struct.pack(
        "<BBBBHHII",
        0 if width == 256 else width,
        0 if height == 256 else height,
        0,
        0,
        1,
        32,
        len(data),
        6 + 16,
    )
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_bytes(header + entry + data)
    return 0


if __name__ == "__main__":
    sys.exit(main())
