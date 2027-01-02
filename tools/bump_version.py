#!/usr/bin/env python3
"""Bump Nactopus version across all versioned files in one command.

Usage:
    python3 tools/bump_version.py 0.2.1
    python3 tools/bump_version.py --check
"""
from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SEMVER_RE = re.compile(r"^\d+\.\d+\.\d+$")


def replace_regex(rel: str, pattern: str, replacement: str) -> None:
    path = ROOT / rel
    text = path.read_text(encoding="utf-8")
    new_text, count = re.subn(pattern, replacement, text, count=1, flags=re.MULTILINE)
    if count != 1:
        raise RuntimeError(f"Expected 1 match in {rel} for {pattern!r}, found {count}")
    path.write_text(new_text, encoding="utf-8")


def current_version() -> str:
    return (ROOT / "VERSION").read_text(encoding="utf-8").strip()


def check_consistency() -> int:
    ver = current_version()
    mismatches = []

    def expect(rel: str, actual: str) -> None:
        if actual != ver:
            mismatches.append(f"{rel}: {actual!r} != {ver!r}")

    cargo = (ROOT / "desktop/Cargo.toml").read_text(encoding="utf-8")
    m = re.search(r'^version = "([^"]+)"', cargo, re.MULTILINE)
    expect("desktop/Cargo.toml", m.group(1) if m else "<missing>")

    policy = json.loads((ROOT / "desktop/release/release-policy.json").read_text(encoding="utf-8"))
    expect("desktop/release/release-policy.json", str(policy.get("expected_version")))

    plist = (ROOT / "desktop/packaging/macos/Info.plist").read_text(encoding="utf-8")
    for key in ("CFBundleShortVersionString", "CFBundleVersion"):
        m = re.search(rf"<key>{key}</key><string>([^<]+)</string>", plist)
        expect(f"desktop/packaging/macos/Info.plist:{key}", m.group(1) if m else "<missing>")

    desktop_entry = (ROOT / "desktop/packaging/linux/nactopus-installer.desktop").read_text(encoding="utf-8")
    m = re.search(r"^X-AppImage-Version=(.+)$", desktop_entry, re.MULTILINE)
    expect("desktop/packaging/linux/nactopus-installer.desktop", m.group(1) if m else "<missing>")

    iss = (ROOT / "desktop/packaging/windows/nactopus-installer.iss").read_text(encoding="utf-8")
    m = re.search(r'#define AppVersion "([^"]+)"', iss)
    expect("desktop/packaging/windows/nactopus-installer.iss:AppVersion", m.group(1) if m else "<missing>")
    m = re.search(r'#define OutputBaseFilename "Nactopus-Installer-([^"]+)-Windows-x64-setup"', iss)
    expect("desktop/packaging/windows/nactopus-installer.iss:OutputBaseFilename", m.group(1) if m else "<missing>")

    worker_tests = (ROOT / "desktop/tests/helper_worker_tests.rs").read_text(encoding="utf-8")
    m = re.search(r'"expected_version": "([^"]+)"', worker_tests)
    expect("desktop/tests/helper_worker_tests.rs", m.group(1) if m else "<missing>")

    if mismatches:
        print("Version mismatches detected:", file=sys.stderr)
        for line in mismatches:
            print(f"  - {line}", file=sys.stderr)
        return 1
    print(f"OK: all versioned files match {ver}")
    return 0


def bump(new_ver: str) -> int:
    if not SEMVER_RE.match(new_ver):
        print(f"Invalid version {new_ver!r}; expected X.Y.Z", file=sys.stderr)
        return 2

    (ROOT / "VERSION").write_text(new_ver + "\n", encoding="utf-8")
    replace_regex("desktop/Cargo.toml", r'^version = "[^"]+"', f'version = "{new_ver}"')

    policy_path = ROOT / "desktop/release/release-policy.json"
    policy_text = policy_path.read_text(encoding="utf-8")
    policy_text = re.sub(
        r'("expected_version":\s*)"[^"]+"',
        rf'\g<1>"{new_ver}"',
        policy_text,
        count=1,
    )
    policy_path.write_text(policy_text, encoding="utf-8")

    replace_regex(
        "desktop/packaging/macos/Info.plist",
        r"<key>CFBundleShortVersionString</key><string>[^<]+</string>",
        f"<key>CFBundleShortVersionString</key><string>{new_ver}</string>",
    )
    replace_regex(
        "desktop/packaging/macos/Info.plist",
        r"<key>CFBundleVersion</key><string>[^<]+</string>",
        f"<key>CFBundleVersion</key><string>{new_ver}</string>",
    )
    replace_regex(
        "desktop/packaging/linux/nactopus-installer.desktop",
        r"^X-AppImage-Version=.+$",
        f"X-AppImage-Version={new_ver}",
    )
    replace_regex(
        "desktop/packaging/windows/nactopus-installer.iss",
        r'#define AppVersion "[^"]+"',
        f'#define AppVersion "{new_ver}"',
    )
    replace_regex(
        "desktop/packaging/windows/nactopus-installer.iss",
        r'#define OutputBaseFilename "Nactopus-Installer-[^"]+-Windows-x64-setup"',
        f'#define OutputBaseFilename "Nactopus-Installer-{new_ver}-Windows-x64-setup"',
    )
    replace_regex(
        "desktop/tests/helper_worker_tests.rs",
        r'"expected_version": "[^"]+"',
        f'"expected_version": "{new_ver}"',
    )

    subprocess.run(
        ["cargo", "update", "--offline", "-p", "nactopus-installer", "--manifest-path", str(ROOT / "desktop/Cargo.toml")],
        check=True,
    )

    print(f"Bumped all versioned files to {new_ver}. Remember to add a ## [{new_ver}] entry to CHANGELOG.md.")
    return check_consistency()


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print("Usage: python3 tools/bump_version.py <X.Y.Z | --check>", file=sys.stderr)
        return 2
    if argv[1] == "--check":
        return check_consistency()
    return bump(argv[1])


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
