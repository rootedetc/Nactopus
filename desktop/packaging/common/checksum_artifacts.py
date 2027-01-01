#!/usr/bin/env python3
"""Write deterministic SHA-256 checksums for packaged artifact files."""

import argparse
import hashlib
from pathlib import Path

EXCLUDED_TOP_LEVEL_DIRS = {"helper", "resources"}


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def main(argv=None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True)
    parser.add_argument("--output", required=True)
    args = parser.parse_args(argv)

    root = Path(args.root).resolve()
    output_arg = Path(args.output)
    if output_arg.is_symlink():
        raise SystemExit("refusing symlink checksum output")
    output = output_arg.resolve()
    if not root.is_dir():
        raise SystemExit("artifact root is not a directory")
    if output == root or root not in output.parents:
        raise SystemExit("checksum output must be a file inside the artifact root")

    files = []
    for path in root.rglob("*"):
        if path.is_symlink() or not path.is_file() or path == output:
            continue
        rel = path.relative_to(root)
        if rel.parts[0] in EXCLUDED_TOP_LEVEL_DIRS or path.name == "resources.sha256":
            continue
        if "\n" in rel.as_posix() or "\r" in rel.as_posix():
            raise SystemExit(f"artifact path contains a newline: {rel}")
        files.append((rel.as_posix(), path))

    lines = [f"{sha256(path)}  {rel}\n" for rel, path in sorted(files)]
    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open("w", encoding="utf-8", newline="\n") as handle:
        handle.writelines(lines)
    print(f"checksummed {len(lines)} artifact files -> {output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
