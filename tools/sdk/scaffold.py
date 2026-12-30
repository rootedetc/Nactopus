"""Scaffold new SDK packages (package.yml, payload, optional hooks, test)."""
import json
import re
import struct
import zlib
from pathlib import Path

from .errors import BuildError
from .manifest import ID_RE

DEFAULT_FIRMWARE = "44.07.33.32"
TEMPLATE_TYPES = ("app", "utility")
_PLAIN_YAML_RE = re.compile(r"^[A-Za-z][A-Za-z0-9 ._()%/+ -]*$")
_NUMERICISH_RE = re.compile(r"^[0-9]+(?:\.[0-9]+)*$")


class InitError(BuildError):
    """Invalid arguments or destination state for package scaffolding."""


def minimal_png_bytes():
    """Return a deterministic valid 1x1 RGBA PNG using only stdlib."""
    def chunk(tag, data):
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", 1, 1, 8, 6, 0, 0, 0)
    raw = b"\x00\x00\xc8\xff\xff"
    idat = zlib.compress(raw)
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", idat)
        + chunk(b"IEND", b"")
    )


def _yaml_scalar(value, *, plain_ok=True, flow=False):
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, int):
        return str(value)
    if value is None:
        return "null"
    text = str(value)
    if (
        plain_ok
        and text
        and _PLAIN_YAML_RE.match(text)
        and not _NUMERICISH_RE.match(text)
        and text.lower() not in {
            "true", "false", "null", "yes", "no", "on", "off", "y", "n",
        }
        and ": " not in text
        and " #" not in text
        and not text.endswith(":")
        and not (flow and any(ch in text for ch in "{}[],"))
    ):
        return text
    return json.dumps(text, ensure_ascii=False)


def _default_name(pkg_id):
    return " ".join(part.capitalize() for part in pkg_id.split("_") if part)


def _app_qml(display_name):
    return (
        "import QtQuick 2.0\n"
        "import UiKit 1.0\n\n"
        "Item {\n"
        "    id: root\n"
        "    anchors.fill: parent\n"
        "    signal closeRequested()\n"
        "    property var settings: ({})\n\n"
        "    Text {\n"
        "        anchors.centerIn: parent\n"
        f"        text: {json.dumps(display_name, ensure_ascii=False)}\n"
        '        color: "#ffffff"\n'
        "        font.pixelSize: 28\n"
        "    }\n"
        "}\n"
    )


def _package_yaml(
    pkg_id, display_name, description, package_type, author, firmware
):
    lines = [
        f"id: {_yaml_scalar(pkg_id)}",
        f"name: {_yaml_scalar(display_name)}",
        'version: "1.0.0"',
        f"author: {_yaml_scalar(author)}",
        f"description: {_yaml_scalar(description)}",
        f"category: {_yaml_scalar(package_type)}",
        f"firmware: [{json.dumps(firmware, ensure_ascii=False)}]",
    ]
    if package_type == "app":
        lines.append("entrypoint: payload/Main.qml")
    lines.extend([
        "settings:",
        "  - {key: friendly, label: Friendly greeting, type: toggle, default: true}",
        "",
    ])
    return "\n".join(lines)


def _package_test(pkg_id, package_type, entrypoint):
    lines = [
        "#!/usr/bin/env python3",
        '"""Generated package smoke test (synthetic data only)."""',
        "import unittest",
        "from pathlib import Path",
        "",
        "PKG_ROOT = Path(__file__).resolve().parent.parent",
        "",
        "",
        "class TestPackage(unittest.TestCase):",
        "    def test_manifest_present(self):",
        '        self.assertTrue((PKG_ROOT / "package.yml").is_file())',
        '        text = (PKG_ROOT / "package.yml").read_text(encoding="utf-8")',
        f"        self.assertIn({pkg_id!r}, text)",
        "",
        "    def test_icon_png(self):",
        '        data = (PKG_ROOT / "payload" / "icon.png").read_bytes()',
        '        self.assertEqual(data[:8], b"\\x89PNG\\r\\n\\x1a\\n")',
        "",
    ]
    if package_type == "app" and entrypoint:
        lines.extend([
            "    def test_app_entrypoint(self):",
            f"        self.assertTrue((PKG_ROOT / {entrypoint!r}).is_file())",
            "",
        ])
    return "\n".join(lines)


def init_package(
    pkg_id,
    target_dir=None,
    *,
    package_type="app",
    name=None,
    author="Nactopus Developer",
    description=None,
    firmware=DEFAULT_FIRMWARE,
    version="1.0.0",
    force=False,
):
    if not isinstance(pkg_id, str) or not ID_RE.match(pkg_id):
        raise InitError(
            f"invalid package id {pkg_id!r}: must match ^[a-z][a-z0-9_]{{0,63}}$",
            file=str(target_dir or pkg_id), field="id",
        )
    if package_type not in TEMPLATE_TYPES:
        raise InitError(
            f"invalid package type {package_type!r}: must be app or utility",
            file=str(target_dir or pkg_id), field="type",
        )
    if version != "1.0.0":
        # The CLI template starts at 1.0.0 unless overridden through package.yml.
        if not isinstance(version, str) or not version:
            raise InitError("version must be a nonempty string", field="version")
    if not isinstance(firmware, str) or not firmware.strip():
        raise InitError("firmware must be a nonempty string", field="firmware")
    if not isinstance(author, str) or not author.strip():
        raise InitError("author must be a nonempty string", field="author")

    target = Path(target_dir if target_dir is not None else pkg_id)
    if target.exists():
        if target.is_symlink() or not target.is_dir():
            raise InitError(
                "destination exists and is not a directory", file=str(target), field="path"
            )
        if any(target.iterdir()) and not force:
            raise InitError(
                "destination directory is not empty (pass --force to overwrite)",
                file=str(target), field="path",
            )
    target.mkdir(parents=True, exist_ok=True)

    display_name = name.strip() if isinstance(name, str) and name.strip() else _default_name(pkg_id)
    author_str = author.strip()
    desc = (
        description.strip()
        if isinstance(description, str) and description.strip()
        else f"Show a local greeting for {display_name} (synthetic example)."
    )

    payload = target / "payload"
    payload.mkdir(parents=True, exist_ok=True)
    (payload / "icon.png").write_bytes(minimal_png_bytes())
    entrypoint = "payload/Main.qml"
    if package_type == "app":
        (payload / "Main.qml").write_text(_app_qml(display_name), encoding="utf-8")

    (target / "package.yml").write_text(
        _package_yaml(pkg_id, display_name, desc, package_type, author_str, firmware.strip()),
        encoding="utf-8",
    )
    tests_dir = target / "tests"
    tests_dir.mkdir(parents=True, exist_ok=True)
    test_path = tests_dir / "test_package.py"
    test_path.write_text(
        _package_test(pkg_id, package_type, entrypoint if package_type == "app" else None),
        encoding="utf-8",
    )
    return target
