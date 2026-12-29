#!/usr/bin/env python3
"""init_pkg.py <pkg-id> <out-dir> [--kind tweak|app|payload] [--name "..."] ...

Scaffolds a ready-to-pack Nactopus package directory that conforms strictly
to docs/PACKAGE_SPEC.md (only manifest.json, the five POSIX lifecycle hooks,
and payload/ at the package root).
"""
import argparse
import json
import re
import shutil
import struct
import sys
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_LOGO = ROOT / "ui" / "assets" / "nactopus-logo.png"

ID_RE = re.compile(r"^[a-z][a-z0-9_]{0,63}\Z")
CATEGORIES = ("app", "interface", "audio", "camera", "utility")
KINDS = ("tweak", "app", "payload")
DEFAULT_FIRMWARE = "44.07.33.32"


class InitPkgError(ValueError):
    """Invalid arguments or destination state for package scaffolding."""


def _minimal_png_bytes() -> bytes:
    """Return a valid 1x1 RGBA PNG using only Python stdlib."""
    def _chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", 1, 1, 8, 6, 0, 0, 0)
    raw = b"\x00\x00\xc8\xff\xff"
    idat = zlib.compress(raw)
    return (
        b"\x89PNG\r\n\x1a\n"
        + _chunk(b"IHDR", ihdr)
        + _chunk(b"IDAT", idat)
        + _chunk(b"IEND", b"")
    )


def _default_name(pkg_id: str) -> str:
    return " ".join(part.capitalize() for part in pkg_id.split("_") if part)


def _hook_install(pkg_id: str) -> str:
    return (
        "#!/bin/sh\n"
        "set -eu\n"
        f'STATE_DIR="${{NACTOPUS_ROOT:-/opt/nactopus}}/state/{pkg_id}"\n'
        'mkdir -p "$STATE_DIR"\n'
        "exit 0\n"
    )


def _hook_enable(pkg_id: str) -> str:
    return (
        "#!/bin/sh\n"
        "set -eu\n"
        f'STATE_DIR="${{NACTOPUS_ROOT:-/opt/nactopus}}/state/{pkg_id}"\n'
        'mkdir -p "$STATE_DIR"\n'
        'printf "%s\\n" "1" > "$STATE_DIR/active"\n'
        "exit 0\n"
    )


def _hook_apply(pkg_id: str) -> str:
    return (
        "#!/bin/sh\n"
        "set -eu\n"
        f'STATE_DIR="${{NACTOPUS_ROOT:-/opt/nactopus}}/state/{pkg_id}"\n'
        'mkdir -p "$STATE_DIR"\n'
        'JQ="${NACTOPUS_JQ:-/opt/nactopus/bin/jq}"\n'
        'if [ ! -x "$JQ" ]; then\n'
        "    JQ=jq\n"
        "fi\n"
        'ENABLED="true"\n'
        'if [ -n "${NACTOPUS_CONFIG:-}" ] && [ -r "$NACTOPUS_CONFIG" ]; then\n'
        '    ENABLED=$("$JQ" -r "if .enabled_feature == false then \\"false\\" else \\"true\\" end" "$NACTOPUS_CONFIG")\n'
        "fi\n"
        'printf "%s\\n" "$ENABLED" > "$STATE_DIR/enabled_feature"\n'
        "exit 0\n"
    )


def _hook_disable(pkg_id: str) -> str:
    return (
        "#!/bin/sh\n"
        "set -eu\n"
        f'STATE_DIR="${{NACTOPUS_ROOT:-/opt/nactopus}}/state/{pkg_id}"\n'
        'rm -f "$STATE_DIR/active"\n'
        "exit 0\n"
    )


def _hook_uninstall(pkg_id: str) -> str:
    return (
        "#!/bin/sh\n"
        "set -eu\n"
        f'STATE_DIR="${{NACTOPUS_ROOT:-/opt/nactopus}}/state/{pkg_id}"\n'
        'rm -rf "$STATE_DIR"\n'
        "exit 0\n"
    )


def _payload_starter(pkg_id: str, name: str, kind: str) -> tuple[str, str, int]:
    if kind == "tweak":
        return (
            "tweak.sh",
            (
                "#!/bin/sh\n"
                "set -eu\n"
                f"# Starter POSIX shell helper for {name} ({pkg_id}).\n"
                "exit 0\n"
            ),
            0o755,
        )
    if kind == "app":
        return (
            "App.qml",
            (
                "import QtQuick 2.0\n"
                "import UiKit 1.0\n\n"
                "Item {\n"
                "    id: root\n"
                "    anchors.fill: parent\n\n"
                "    Text {\n"
                "        anchors.centerIn: parent\n"
                f'        text: "{name}"\n'
                '        color: "#ffffff"\n'
                "        font.pixelSize: 28\n"
                "    }\n"
                "}\n"
            ),
            0o644,
        )
    return (
        "payload.conf",
        (
            f"# Starter payload configuration for {name} ({pkg_id}).\n"
            "enabled_feature=true\n"
        ),
        0o644,
    )


def init_package(
    pkg_id: str,
    out_dir: Path | str,
    *,
    kind: str = "tweak",
    name: str | None = None,
    author: str = "Nactopus Developer",
    category: str = "utility",
    firmware: str = DEFAULT_FIRMWARE,
    force: bool = False,
) -> Path:
    if not isinstance(pkg_id, str) or not ID_RE.match(pkg_id):
        raise InitPkgError(
            f"invalid package id {pkg_id!r}: must match ^[a-z][a-z0-9_]{{0,63}}$"
        )
    if category not in CATEGORIES:
        raise InitPkgError(
            f"invalid category {category!r}: must be one of {'|'.join(CATEGORIES)}"
        )
    if kind not in KINDS:
        raise InitPkgError(
            f"invalid kind {kind!r}: must be one of {'|'.join(KINDS)}"
        )
    if not firmware or not firmware.strip():
        raise InitPkgError("firmware must be a nonempty string")

    out = Path(out_dir)
    if out.exists():
        if not out.is_dir():
            raise InitPkgError(f"destination exists and is not a directory: {out}")
        if any(out.iterdir()) and not force:
            raise InitPkgError(
                f"destination directory is not empty: {out} (pass --force to overwrite)"
            )
    out.mkdir(parents=True, exist_ok=True)
    payload_dir = out / "payload"
    payload_dir.mkdir(parents=True, exist_ok=True)

    display_name = name.strip() if name and name.strip() else _default_name(pkg_id)
    author_str = author.strip() if author and author.strip() else "Nactopus Developer"

    manifest = {
        "id": pkg_id,
        "name": display_name,
        "version": "1.0.0",
        "category": category,
        "author": author_str,
        "description": f"{display_name} ({kind}) package for Nactopus.",
        "icon": "payload/icon.png",
        "firmware": [firmware.strip()],
        "hardware": [],
        "conflicts": [],
        "requires_reboot": False,
        "settings_schema": [
            {
                "key": "enabled_feature",
                "label": "Enable feature",
                "type": "toggle",
                "default": True,
            }
        ],
        "sha256": "0" * 64,
    }
    (out / "manifest.json").write_text(
        json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )

    hooks = {
        "install.sh": _hook_install(pkg_id),
        "enable.sh": _hook_enable(pkg_id),
        "apply.sh": _hook_apply(pkg_id),
        "disable.sh": _hook_disable(pkg_id),
        "uninstall.sh": _hook_uninstall(pkg_id),
    }
    for hook_name, content in hooks.items():
        hook_path = out / hook_name
        hook_path.write_text(content, encoding="utf-8")
        hook_path.chmod(0o755)

    icon_dest = payload_dir / "icon.png"
    if DEFAULT_LOGO.is_file():
        shutil.copyfile(DEFAULT_LOGO, icon_dest)
    else:
        icon_dest.write_bytes(_minimal_png_bytes())

    starter_name, starter_body, starter_mode = _payload_starter(
        pkg_id, display_name, kind
    )
    starter_path = payload_dir / starter_name
    starter_path.write_text(starter_body, encoding="utf-8")
    starter_path.chmod(starter_mode)

    return out


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Scaffold a ready-to-pack Nactopus package directory."
    )
    parser.add_argument("pkg_id", help="Package ID matching ^[a-z][a-z0-9_]{0,63}$")
    parser.add_argument("out_dir", help="Destination directory for the package")
    parser.add_argument(
        "--kind",
        choices=KINDS,
        default="tweak",
        help="Starter payload kind (default: tweak)",
    )
    parser.add_argument("--name", default=None, help="Human-readable package name")
    parser.add_argument(
        "--author", default="Nactopus Developer", help="Package author"
    )
    parser.add_argument(
        "--category",
        choices=CATEGORIES,
        default="utility",
        help="Package category (default: utility)",
    )
    parser.add_argument(
        "--firmware",
        default=DEFAULT_FIRMWARE,
        help=f"Target NAC firmware version (default: {DEFAULT_FIRMWARE})",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Allow scaffolding into a non-empty directory",
    )
    return parser


def main(argv=None) -> int:
    args = build_parser().parse_args(argv)
    try:
        out = init_package(
            args.pkg_id,
            args.out_dir,
            kind=args.kind,
            name=args.name,
            author=args.author,
            category=args.category,
            firmware=args.firmware,
            force=args.force,
        )
    except (InitPkgError, OSError) as exc:
        print(f"init_pkg: error: {exc}", file=sys.stderr)
        return 1
    print(f"Scaffolded Nactopus {args.kind} package '{args.pkg_id}' in {out}")
    print("Next steps:")
    print(f"  python3 tools/pack_pkg.py {out} {args.pkg_id}-1.0.0.tar.gz")
    return 0


if __name__ == "__main__":
    sys.exit(main())
