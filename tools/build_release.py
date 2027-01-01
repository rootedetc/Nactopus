"""build_release.py - builds a deterministic Nactopus self-update archive and manifest.

  python3 tools/build_release.py <out-dir> --url-base <https-url-base>
      [--version X.Y.Z]
      [--changelog "..." | --changelog-file <path>]
      [--firmware 44.07.33.32 ...]
      [--requires-reboot]
      [--requires-reinstall | --allow-self-update]
      [--reinstall-instructions "..."]
      [--include-deps]
      [--sign-key <pem>]

The archive strictly contains ONLY:
  VERSION                      (generated from --version, repo VERSION, or CHANGELOG.md)
  ui/**                        (regular files; skips hidden paths, __pycache__,
                                         *.pyc, .DS_Store)
  daemon/nactopusd.sh, daemon/nactopus-pkg.sh, daemon/sources.sh
                                         (syntax-checked with sh -n)
  daemon/resolve.jq            (syntax-checked by the daemon before installation)
  etc/ca-bundle.crt, bin/curl, bin/jq   (only when --include-deps is given;
                                         binaries verified as static ARMv7 ELF)
  REINSTALL_REQUIRED.txt       (only for reinstall-required releases; legacy
                                         updaters reject it before any swap)

Reinstall-required is the safe default. --allow-self-update is an explicit
opt-in for releases certified not to require generated-page or overlay changes.

Outputs (written atomically via temp files + os.replace):
  <out-dir>/nactopus-update-<version>.tar.gz
  <out-dir>/nactopus-release.json
  <out-dir>/nactopus-release.json.sig  (only when --sign-key is given)
"""
import argparse
import gzip
import hashlib
import importlib.util
import io
import json
import os
import re
import stat
import subprocess
import sys
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TOOLS = ROOT / "tools"

VERSION_PART_RE = re.compile(r"[0-9]+\Z")
MAX_SEMVER_COMPONENT = 2147483647
CHANGELOG_HEADING_RE = re.compile(r"^## \[([0-9]+\.[0-9]+\.[0-9]+)\](?:\s|$)", re.MULTILINE)
DEFAULT_FIRMWARE = ("44.07.33.32",)
REINSTALL_GUARD = "REINSTALL_REQUIRED.txt"
DEFAULT_REINSTALL_INSTRUCTIONS = (
    "Back up your data, then run python3 tools/deploy.py setup --reinstall "
    "with your usual connection options from the new full installer. Do not uninstall first."
)
MAX_ENTRIES = 512
MAX_UNCOMPRESSED_BYTES = 33554432

DAEMON_FILES = (
    "daemon/nactopusd.sh",
    "daemon/nactopus-pkg.sh",
    "daemon/sources.sh",
    "daemon/resolve.jq",
)
DEP_FILES = (
    "etc/ca-bundle.crt",
    "bin/curl",
    "bin/jq",
)
FORBIDDEN_PREFIXES = (
    "system/",
    "pages/",
    "etc/sources.json",
    "etc/nactopus.conf",
    "packages/",
    "config/",
    "state/",
    "repo/",
    "tests/",
    "tools/",
)


class ReleaseError(RuntimeError):
    """Invalid input or repository state for building a self-update release."""


def _fail(message):
    raise ReleaseError(message)


def _has_control_chars(value):
    """Match the daemon jq validator's POSIX [[:cntrl:]] rejection."""
    return any(ord(ch) < 0x20 or 0x7F <= ord(ch) <= 0x9F for ch in value)


def _load_fetch_deps():
    path = TOOLS / "fetch_deps.py"
    spec = importlib.util.spec_from_file_location("nactopus_fetch_deps", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def validate_version(version):
    if not isinstance(version, str):
        _fail(f"invalid version {version!r}: must match X.Y.Z")
    parts = version.split(".")
    if len(parts) != 3:
        _fail(f"invalid version {version!r}: must match X.Y.Z")
    for part in parts:
        if not VERSION_PART_RE.match(part) or (len(part) > 1 and part[0] == "0"):
            _fail(f"invalid version {version!r}: must use canonical X.Y.Z components")
        if len(part) > 10 or int(part) > MAX_SEMVER_COMPONENT:
            _fail(f"invalid version {version!r}: components must be between 0 and {MAX_SEMVER_COMPONENT}")
    return version


def validate_reinstall_instructions(instructions):
    if not isinstance(instructions, str) or not instructions.strip():
        _fail("reinstall instructions must be a nonempty string")
    if _has_control_chars(instructions):
        _fail("reinstall instructions must not contain control characters")
    if len(instructions) > 4096:
        _fail("reinstall instructions must not exceed 4096 characters")
    return instructions.strip()


def extract_latest_changelog_version(repo_root=None):
    changelog_path = Path(ROOT if repo_root is None else repo_root) / "CHANGELOG.md"
    if changelog_path.is_file() and not changelog_path.is_symlink():
        text = changelog_path.read_text(encoding="utf-8")
        match = CHANGELOG_HEADING_RE.search(text)
        if match:
            return match.group(1)
    return None


def extract_changelog_section(version, repo_root=None):
    changelog_path = Path(ROOT if repo_root is None else repo_root) / "CHANGELOG.md"
    if not (changelog_path.is_file() and not changelog_path.is_symlink()):
        return None
    text = changelog_path.read_text(encoding="utf-8")
    heading_re = re.compile(rf"^## \[{re.escape(version)}\](?:\s.*)?$", re.MULTILINE)
    match = heading_re.search(text)
    if not match:
        return None
    rest = text[match.end():]
    next_heading = re.search(r"^## \[", rest, re.MULTILINE)
    section = rest[:next_heading.start()] if next_heading else rest
    section = section.strip()
    return section or None


def resolve_version(version_arg, repo_root=None):
    if version_arg is not None:
        return validate_version(version_arg)
    repo_root = ROOT if repo_root is None else repo_root
    version_file = Path(repo_root) / "VERSION"
    if version_file.is_file() and not version_file.is_symlink():
        raw = version_file.read_text(encoding="utf-8").strip()
        return validate_version(raw)
    changelog_version = extract_latest_changelog_version(repo_root)
    if changelog_version is not None:
        return validate_version(changelog_version)
    _fail("missing VERSION file and no version section in CHANGELOG.md; pass --version X.Y.Z")


def validate_url_base(url_base):
    if not isinstance(url_base, str) or not url_base.startswith("https://"):
        _fail("--url-base must start with https://")
    if any(ch.isspace() for ch in url_base) or _has_control_chars(url_base):
        _fail("--url-base must not contain whitespace or control characters")
    stripped = url_base.rstrip("/")
    if (not stripped.startswith("https://") or len(stripped) <= 8
            or stripped[8] in "/?#"):
        _fail("--url-base must be a valid https:// URL")
    return stripped


def validate_firmware(firmware):
    if not firmware:
        return list(DEFAULT_FIRMWARE)
    result = []
    for item in firmware:
        if not isinstance(item, str) or not item.strip():
            _fail("firmware entries must be nonempty strings")
        if _has_control_chars(item):
            _fail("firmware entries must not contain control characters")
        result.append(item)
    return result


def _is_allowed_arcname(arcname, include_deps, requires_reinstall=False):
    if "\r" in arcname or "\n" in arcname or "\0" in arcname or "\\" in arcname:
        return False
    if arcname.startswith("/") or ".." in arcname or "//" in arcname:
        return False
    if any(not part or part == "." or part.startswith(".") for part in arcname.split("/")):
        return False
    for prefix in FORBIDDEN_PREFIXES:
        if arcname == prefix.rstrip("/") or arcname.startswith(prefix):
            return False
    if arcname == "VERSION":
        return True
    if arcname == REINSTALL_GUARD:
        return bool(requires_reinstall)
    if arcname in DAEMON_FILES:
        return True
    if arcname.startswith("ui/"):
        return True
    if include_deps and arcname in DEP_FILES:
        return True
    return False


def _entry_mode(arcname):
    if arcname.startswith("daemon/") and arcname.endswith(".sh"):
        return 0o755
    if arcname.startswith("bin/"):
        return 0o755
    return 0o644


def _check_regular_file(path, label):
    try:
        info = path.lstat()
    except OSError as exc:
        _fail(f"missing {label}: {path} ({exc.strerror or exc})")
    if stat.S_ISLNK(info.st_mode):
        _fail(f"refusing to include symlink for {label}: {path}")
    if not stat.S_ISREG(info.st_mode):
        _fail(f"refusing to include non-regular file for {label}: {path}")
    return info


def _collect_ui_files(ui_dir, files):
    if not ui_dir.is_dir() or ui_dir.is_symlink():
        _fail(f"ui directory missing or is a symlink: {ui_dir}")
    for path in sorted(ui_dir.rglob("*"), key=lambda p: p.as_posix()):
        rel = path.relative_to(ui_dir)
        if "__pycache__" in rel.parts or path.suffix == ".pyc" or any(part.startswith(".") for part in rel.parts):
            continue
        if any(part == ".." for part in rel.parts):
            _fail(f"refusing to include unsafe path: {path}")
        arcname = f"ui/{rel.as_posix()}"
        if ".." in arcname or "//" in arcname:
            _fail(f"refusing to include unsafe path: {arcname!r}")
        if "\r" in arcname or "\n" in arcname or "\0" in arcname or "\\" in arcname:
            _fail(f"refusing to include path with CR/LF/NUL/backslash: {arcname!r}")
        info = path.lstat()
        if stat.S_ISLNK(info.st_mode):
            _fail(f"refusing to include symlink: {path}")
        if stat.S_ISDIR(info.st_mode):
            continue
        if not stat.S_ISREG(info.st_mode):
            _fail(f"refusing to include non-regular file: {path}")
        files[arcname] = path.read_bytes()


def check_daemon_scripts(repo_root):
    for rel in DAEMON_FILES:
        path = Path(repo_root) / rel
        _check_regular_file(path, rel)
        if rel.endswith(".jq"):
            continue  # Compiled with runtime bindings by tests/test_resolver.sh
        done = subprocess.run(
            ["sh", "-n", str(path)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        if done.returncode != 0:
            detail = done.stderr.decode("utf-8", "replace").strip()
            _fail(f"{rel} fails `sh -n`" + (f": {detail}" if detail else ""))


def collect_release_files(
    version,
    repo_root=None,
    include_deps=False,
    requires_reinstall=True,
    reinstall_instructions=None,
):
    repo_root = Path(ROOT if repo_root is None else repo_root)
    check_daemon_scripts(repo_root)

    files = {"VERSION": f"{version}\n".encode("ascii")}
    if requires_reinstall:
        instructions = validate_reinstall_instructions(
            DEFAULT_REINSTALL_INSTRUCTIONS
            if reinstall_instructions is None else reinstall_instructions
        )
        files[REINSTALL_GUARD] = (instructions + "\n").encode("utf-8")
    elif reinstall_instructions is not None:
        _fail("reinstall instructions require requires_reinstall=True")
    _collect_ui_files(repo_root / "ui", files)
    for rel in DAEMON_FILES:
        path = repo_root / rel
        _check_regular_file(path, rel)
        files[rel] = path.read_bytes()

    if include_deps:
        verifier = _load_fetch_deps()
        deps_dir = repo_root / "deps"
        for rel in DEP_FILES:
            dep_path = deps_dir / rel
            _check_regular_file(dep_path, f"deps/{rel}")
            data = dep_path.read_bytes()
            if not data:
                _fail(f"empty dependency file: deps/{rel}")
            if rel in ("bin/curl", "bin/jq"):
                try:
                    verifier.verify_static_arm_elf(data, rel)
                except verifier.FetchDepsError as exc:
                    _fail(f"invalid {rel}: {exc}")
            files[rel] = data

    for arcname in files:
        if not _is_allowed_arcname(arcname, include_deps, requires_reinstall):
            _fail(f"internal allowlist violation for {arcname!r}")

    if len(files) > MAX_ENTRIES:
        _fail(f"release archive exceeds {MAX_ENTRIES} entries ({len(files)})")
    if sum(len(data) for data in files.values()) > MAX_UNCOMPRESSED_BYTES:
        _fail(f"release archive exceeds {MAX_UNCOMPRESSED_BYTES} bytes uncompressed")

    return files


def _atomic_write(out_path, data):
    out_path = Path(out_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = out_path.with_name(out_path.name + f".tmp{os.getpid()}")
    try:
        with open(tmp_path, "wb") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, out_path)
    except BaseException:
        try:
            tmp_path.unlink()
        except OSError:
            pass
        raise


def write_release_archive(files, out_path):
    out_path = Path(out_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = out_path.with_name(out_path.name + f".tmp{os.getpid()}")
    try:
        with open(tmp_path, "wb") as raw:
            with gzip.GzipFile(filename="", mode="wb", compresslevel=9,
                                 mtime=0, fileobj=raw) as gz:
                with tarfile.open(fileobj=gz, mode="w",
                                  format=tarfile.USTAR_FORMAT) as tar:
                    for arcname in sorted(files, key=lambda name: name.encode("utf-8")):
                        payload = files[arcname]
                        info = tarfile.TarInfo(arcname)
                        info.type = tarfile.REGTYPE
                        info.mode = _entry_mode(arcname)
                        info.mtime = 0
                        info.uid = info.gid = 0
                        info.uname = info.gname = "root"
                        info.size = len(payload)
                        tar.addfile(info, io.BytesIO(payload))
                if gz.tell() > MAX_UNCOMPRESSED_BYTES:
                    _fail(f"uncompressed archive exceeds {MAX_UNCOMPRESSED_BYTES} bytes")
        archive_bytes = tmp_path.read_bytes()
        digest = hashlib.sha256(archive_bytes).hexdigest()
        os.replace(tmp_path, out_path)
    except BaseException:
        try:
            tmp_path.unlink()
        except OSError:
            pass
        raise
    return digest


def sign_manifest(manifest_path, sign_key_path):
    key_path = Path(sign_key_path)
    if not key_path.is_file():
        _fail(f"signing key not found: {key_path}")
    sig_path = manifest_path.with_name(manifest_path.name + ".sig")
    tmp_sig = sig_path.with_name(sig_path.name + f".tmp{os.getpid()}")
    try:
        done = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", str(key_path),
             "-out", str(tmp_sig), str(manifest_path)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        if done.returncode != 0:
            detail = done.stderr.decode("utf-8", "replace").strip()
            _fail("openssl signing failed" + (f": {detail}" if detail else ""))
        os.replace(tmp_sig, sig_path)
    except BaseException:
        try:
            tmp_sig.unlink()
        except OSError:
            pass
        raise
    return sig_path


def build_release(
    out_dir,
    url_base,
    version=None,
    changelog=None,
    firmware=None,
    requires_reboot=False,
    include_deps=False,
    sign_key=None,
    repo_root=None,
    requires_reinstall=True,
    reinstall_instructions=None,
):
    repo_root = ROOT if repo_root is None else repo_root
    resolved_version = resolve_version(version, repo_root=repo_root)
    base = validate_url_base(url_base)
    fw_list = validate_firmware(firmware)
    reinstall_required = bool(requires_reinstall)
    if reinstall_required:
        instructions = validate_reinstall_instructions(
            DEFAULT_REINSTALL_INSTRUCTIONS
            if reinstall_instructions is None else reinstall_instructions
        )
    else:
        if reinstall_instructions is not None:
            _fail("reinstall instructions require requires_reinstall=True")
        instructions = None
    if changelog is None:
        extracted = extract_changelog_section(resolved_version, repo_root=repo_root)
        changelog_text = extracted if extracted is not None else f"Nactopus release {resolved_version}"
    else:
        changelog_text = changelog
        if not isinstance(changelog_text, str) or not changelog_text.strip():
            _fail("changelog must be a nonempty string")

    files = collect_release_files(
        resolved_version,
        repo_root=repo_root,
        include_deps=include_deps,
        requires_reinstall=reinstall_required,
        reinstall_instructions=instructions,
    )

    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    archive_name = f"nactopus-update-{resolved_version}.tar.gz"
    archive_path = out_dir / archive_name
    manifest_path = out_dir / "nactopus-release.json"

    archive_sha256 = write_release_archive(files, archive_path)
    manifest = {
        "schema_version": 1,
        "version": resolved_version,
        "firmware": fw_list,
        "url": f"{base}/{archive_name}",
        "sha256": archive_sha256,
        "changelog": changelog_text,
        "requires_reboot": bool(requires_reboot),
        "requires_reinstall": reinstall_required,
    }
    if reinstall_required:
        manifest["reinstall_instructions"] = instructions
    manifest_bytes = (json.dumps(manifest, indent=2, ensure_ascii=False) + "\n").encode("utf-8")
    _atomic_write(manifest_path, manifest_bytes)

    if sign_key is not None:
        sig_path = sign_manifest(manifest_path, sign_key)
    else:
        # Do not leave a previous release's signature beside a new unsigned manifest.
        sig_path = manifest_path.with_name(manifest_path.name + ".sig")
        try:
            sig_path.unlink()
        except FileNotFoundError:
            pass
        sig_path = None
    return manifest, archive_path, manifest_path, sig_path


def build_parser():
    parser = argparse.ArgumentParser(
        description="Build a deterministic Nactopus self-update archive and release manifest."
    )
    parser.add_argument("out_dir", help="output directory for release artifacts")
    parser.add_argument("--url-base", required=True, help="HTTPS base URL hosting the archive")
    parser.add_argument("--version", default=None, help="release version X.Y.Z (default: VERSION file or latest CHANGELOG.md heading)")
    cl_group = parser.add_mutually_exclusive_group()
    cl_group.add_argument("--changelog", default=None, help="changelog string (default: matching CHANGELOG.md section)")
    cl_group.add_argument("--changelog-file", default=None, help="path to UTF-8 changelog file")
    parser.add_argument("--firmware", nargs="+", default=None, help="supported firmware versions (default: 44.07.33.32)")
    parser.add_argument("--requires-reboot", action="store_true", help="mark release as requiring reboot")
    reinstall_group = parser.add_mutually_exclusive_group()
    reinstall_group.add_argument(
        "--requires-reinstall", dest="requires_reinstall", action="store_true",
        help="require a full reinstall (default; includes the legacy refusal guard)",
    )
    reinstall_group.add_argument(
        "--allow-self-update", dest="requires_reinstall", action="store_false",
        help="allow in-place UI/daemon updates only when no page/overlay migration is needed",
    )
    parser.set_defaults(requires_reinstall=True)
    parser.add_argument("--reinstall-instructions", default=None, help="instructions shown when reinstall is required")
    parser.add_argument("--include-deps", action="store_true", help="include verified deps (curl, jq, ca-bundle.crt)")
    parser.add_argument("--sign-key", default=None, help="PEM private key to sign nactopus-release.json via openssl")
    return parser


def main(argv=None):
    args = build_parser().parse_args(argv)
    try:
        changelog = args.changelog
        if args.changelog_file is not None:
            changelog = Path(args.changelog_file).read_text(encoding="utf-8").strip()
        manifest, archive_path, manifest_path, sig_path = build_release(
            args.out_dir,
            args.url_base,
            version=args.version,
            changelog=changelog,
            firmware=args.firmware,
            requires_reboot=args.requires_reboot,
            requires_reinstall=args.requires_reinstall,
            reinstall_instructions=args.reinstall_instructions,
            include_deps=args.include_deps,
            sign_key=args.sign_key,
        )
    except (ReleaseError, OSError, tarfile.TarError) as exc:
        print(f"build_release: error: {exc}", file=sys.stderr)
        return 1
    print(f"archive:  {archive_path} ({manifest['sha256']})")
    print(f"manifest: {manifest_path}")
    if sig_path is not None:
        print(f"sig:      {sig_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
