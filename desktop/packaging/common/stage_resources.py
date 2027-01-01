#!/usr/bin/env python3
"""Copy the minimal runtime resources needed by the bundled helper.

The desktop app does not embed Python tools in the Rust binary; the packaged
helper is a PyInstaller executable that reads these staged release files. Only
files used by the existing deployment tools and release policy are copied.
No stock pages, device data, private keys, tests or fixtures are staged as
device content.
"""
import argparse
import json
import hashlib
import shutil
import sys
from pathlib import Path

REQUIRED_FILES = (
    "VERSION",
    "tools/deploy.py",
    "tools/make_pages.py",
    "tools/fetch_deps.py",
    "deps/bin/curl",
    "deps/bin/jq",
    "deps/etc/ca-bundle.crt",
    "etc/sources.json",
    "daemon/nactopusd.sh",
    "daemon/nactopus-pkg.sh",
    "daemon/sources.sh",
    "daemon/resolve.jq",
    "system/install.sh",
    "system/uninstall.sh",
    "system/overlay.sh",
    "system/nactopus-rescue.sh",
    "ui/NactopusApp.qml",
    "ui/MyApps.qml",
    "ui/AppHost.qml",
)

COPY_TREES = ("system", "daemon", "ui")
IGNORE_SUFFIXES = (".pyc",)
IGNORE_NAMES = {".DS_Store", "__pycache__"}


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def copy_file(repo_root: Path, out_root: Path, rel: str, files: list[str]) -> None:
    src = repo_root / rel
    if src.is_symlink():
        raise SystemExit(f"refusing symlink resource: {rel}")
    if not src.is_file():
        raise SystemExit(f"required resource missing: {rel}")
    data = src.read_bytes()
    if not rel.startswith("deps/bin/") and b"-----BEGIN" in data and b"PRIVATE KEY-----" in data:
        raise SystemExit(f"refusing private key material in resources: {rel}")
    dst = out_root / rel
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(src, dst)
    if rel.startswith(("deps/bin/", "system/", "daemon/")) and src.suffix in (".sh", "") and rel.startswith(("deps/bin/", "system/", "daemon/")):
        mode = 0o755 if (rel.startswith("deps/bin/") or rel.endswith(".sh")) else 0o644
    else:
        mode = 0o644
    dst.chmod(mode)
    files.append(rel)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo-root", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--custom-build", action="store_true", help="Stage a local build without an official signing key")
    args = parser.parse_args(argv)
    repo_root = Path(args.repo_root).resolve()
    out_arg = Path(args.out)
    if out_arg.is_symlink():
        raise SystemExit("refusing symlink output directory")
    out_root = out_arg.resolve()
    if out_root == repo_root or out_root in repo_root.parents:
        raise SystemExit("refusing to replace the repository root or one of its ancestors")
    if repo_root in out_root.parents:
        rel_out = out_root.relative_to(repo_root)
        in_target = len(rel_out.parts) > 2 and rel_out.parts[:2] == ("desktop", "target")
        in_build = len(rel_out.parts) > 1 and rel_out.parts[0] in {"dist", "build"}
        if not (in_target or in_build):
            raise SystemExit(
                "refusing to replace a source directory; use an external output, "
                "desktop/target/<dir>, dist/<dir>, or build/<dir>"
            )
    if out_root.exists():
        if not out_root.is_dir():
            raise SystemExit("output path exists and is not a directory")
        shutil.rmtree(out_root)
    out_root.mkdir(parents=True)
    files: list[str] = []
    for rel in REQUIRED_FILES:
        copy_file(repo_root, out_root, rel, files)
    for tree in COPY_TREES:
        base = repo_root / tree
        for path in sorted(base.rglob("*")):
            if not path.is_file():
                continue
            if any(part in IGNORE_NAMES for part in path.parts) or path.suffix in IGNORE_SUFFIXES:
                continue
            rel = path.relative_to(repo_root).as_posix()
            if rel.startswith("system/README.md") or rel.startswith("daemon/README.md") or rel.startswith("ui/README.md"):
                continue
            copy_file(repo_root, out_root, rel, files)
    # Optional etc files and public source keys only.
    for rel in ("etc/nactopus.conf",):
        if (repo_root / rel).is_file():
            copy_file(repo_root, out_root, rel, files)
    keys_dir = repo_root / "etc" / "keys"
    if keys_dir.is_dir():
        for path in sorted(keys_dir.iterdir()):
            if path.is_file() and path.name.endswith(".pub") and not path.is_symlink():
                copy_file(repo_root, out_root, "etc/keys/" + path.name, files)
    # repo/index.json is optional in deploy.py and never copied to NAND by
    # system/install.sh; include it only for bundle parity with deploy.py.
    if (repo_root / "repo" / "index.json").is_file():
        copy_file(repo_root, out_root, "repo/index.json", files)
    # Release policy and optional signed release directory.
    policy_rel = "desktop/release/release-policy.json"
    if (repo_root / policy_rel).is_file():
        copy_file(repo_root, out_root, policy_rel, files)
        if args.custom_build:
            path = out_root / policy_rel
            policy = json.loads(path.read_text(encoding="utf-8"))
            if policy.get("pinned_signing_pubkey_pem") is not None:
                parser.error("Custom builds cannot override a configured signing key")
            policy["custom_build"] = True
            path.write_text(json.dumps(policy, indent=2) + "\n", encoding="utf-8")
        release_dir = repo_root / "desktop" / "release"
        for path in sorted(release_dir.rglob("*")):
            if not path.is_file():
                continue
            rel = path.relative_to(repo_root).as_posix()
            if rel == policy_rel or rel.endswith("inventory.sha256"):
                if rel != policy_rel:
                    copy_file(repo_root, out_root, rel, files)
                continue
            if path.name in ("nactopus-release.json", "nactopus-release.json.sig", "nactopus-release.tar.gz") or path.name.startswith("nactopus-update-"):
                copy_file(repo_root, out_root, rel, files)
    # Manifest for SBOM/inventory and tamper checks.
    files = sorted(set(files))
    lines = [f"{sha256(out_root / rel)}  {rel}\n" for rel in files]
    (out_root / "resources.sha256").write_text("".join(lines), encoding="utf-8")
    print(f"staged {len(files)} runtime resources -> {out_root}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
