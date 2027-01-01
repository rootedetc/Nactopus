"""Package source compilation and reproducible archive building."""
import hashlib
import json
import os
import stat
import subprocess
from dataclasses import dataclass
from pathlib import Path

from .archive import (
    MAX_ENTRIES,
    MAX_UNCOMPRESSED_BYTES,
    ArchiveEntry,
    build_tar_gz,
    compute_payload_sha256_from_bytes_map,
    verify_archive_bytes,
    write_archive_atomic,
)
from .errors import BuildError, ManifestError
from .manifest import (
    HOOKS,
    apply_repo_defaults,
    compile_yaml_manifest,
    validate_manifest,
    validate_repo_defaults,
)
from .yaml_parser import load_yaml

NOOP_HOOK = b"#!/bin/sh\nexit 0\n"
SOURCE_OUTPUT_DIRS = {"tests", "dist"}


@dataclass
class CompiledPackage:
    root: Path
    source_kind: str
    manifest: dict
    manifest_bytes: bytes
    payload_sha256: str
    archive_sha256: str
    archive_bytes: bytes
    entries: list
    verified: object


@dataclass
class BuildArtifacts:
    id: str
    version: str
    archive_path: Path
    manifest_path: Path
    archive_sha256: str
    payload_sha256: str
    manifest: dict
    manifest_bytes: bytes


def _lstat_or_none(path):
    try:
        return path.lstat()
    except OSError:
        return None


def _check_regular_file(path, *, label, source=None):
    info = _lstat_or_none(path)
    if info is None:
        raise ManifestError(
            f"{label} is missing", file=str(source or path), field=label.split("/")[0] or None
        )
    if stat.S_ISLNK(info.st_mode):
        raise BuildError("symlinks are not allowed", file=str(path), field="path")
    if not stat.S_ISREG(info.st_mode):
        raise BuildError("must be a regular file", file=str(path), field="path")
    if info.st_nlink > 1:
        raise BuildError("hardlinks are not allowed", file=str(path), field="path")


def _walk_payload(pkg_dir):
    payload_dir = pkg_dir / "payload"
    info = _lstat_or_none(payload_dir)
    if info is None:
        raise BuildError(
            "package is missing payload/ directory",
            file=str(payload_dir), field="payload",
        )
    if stat.S_ISLNK(info.st_mode) or not stat.S_ISDIR(info.st_mode):
        raise BuildError(
            "payload must be a regular directory", file=str(payload_dir), field="payload"
        )
    dirs = ["payload"]
    files = {}
    total_bytes = 0
    stack = [payload_dir]
    while stack:
        current = stack.pop()
        try:
            entries = sorted(current.iterdir(), key=lambda p: p.name)
        except OSError as exc:
            raise BuildError(
                f"cannot read payload directory: {exc.strerror or exc}",
                file=str(current), field="payload",
            ) from exc
        for entry in entries:
            entry_info = _lstat_or_none(entry)
            if entry_info is None or stat.S_ISLNK(entry_info.st_mode):
                raise BuildError(
                    "symlinks are not allowed in payload/",
                    file=str(entry), field="payload",
                )
            rel = entry.relative_to(pkg_dir).as_posix()
            if any(ch in rel for ch in ("\r", "\n", "\0")):
                raise BuildError(
                    "payload path contains CR/LF/NUL", file=str(entry), field="payload"
                )
            if "\\" in rel or "//" in rel or ".." in rel:
                raise BuildError(
                    "unsafe payload path", file=str(entry), field="payload"
                )
            parts = rel.split("/")
            if any(part in ("", ".", "..") or part.startswith(".") for part in parts):
                raise BuildError(
                    "unsafe or hidden payload path component",
                    file=str(entry), field="payload",
                )
            info = entry.lstat()
            if stat.S_ISLNK(info.st_mode):
                raise BuildError(
                    "symlinks are not allowed in payload/",
                    file=str(entry), field="payload",
                )
            if stat.S_ISDIR(info.st_mode):
                dirs.append(rel)
                stack.append(entry)
            elif stat.S_ISREG(info.st_mode):
                if info.st_nlink > 1:
                    raise BuildError(
                        "hardlinks are not allowed in payload/",
                        file=str(entry), field="payload",
                    )
                if total_bytes + info.st_size > MAX_UNCOMPRESSED_BYTES:
                    raise BuildError(
                        f"payload exceeds {MAX_UNCOMPRESSED_BYTES} uncompressed bytes",
                        file=str(entry), field="payload",
                    )
                try:
                    data = entry.read_bytes()
                except OSError as exc:
                    raise BuildError(
                        f"cannot read payload file: {exc.strerror or exc}",
                        file=str(entry), field="payload",
                    ) from exc
                total_bytes += len(data)
                if total_bytes > MAX_UNCOMPRESSED_BYTES:
                    raise BuildError(
                        f"payload exceeds {MAX_UNCOMPRESSED_BYTES} uncompressed bytes",
                        file=str(entry), field="payload",
                    )
                files[rel] = data
            else:
                raise BuildError(
                    "special files are not allowed in payload/",
                    file=str(entry), field="payload",
                )
    if len(dirs) + len(files) + 1 + len(HOOKS) > MAX_ENTRIES:
        raise BuildError(
            f"archive exceeds {MAX_ENTRIES} entries", file=str(payload_dir), field="payload"
        )
    return dirs, files


def _check_hook_syntax(pkg_dir, hook):
    path = pkg_dir / hook
    if _lstat_or_none(path) is None:
        return None
    try:
        done = subprocess.run(
            ["sh", "-n", str(path)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
        )
    except OSError as exc:
        raise BuildError(
            f"cannot run sh -n: {exc.strerror or exc}",
            file=str(path), field="hook",
        ) from exc
    if done.returncode != 0:
        detail = done.stderr.decode("utf-8", "replace").strip()
        raise BuildError(
            "fails sh -n" + (f": {detail}" if detail else ""),
            file=str(path), field="hook",
        )
    return path


def _find_repo_defaults(pkg_dir):
    """Load optional repo.yml from pkg_dir's parent (or grandparent under packages/)."""
    candidates = [pkg_dir.parent / "repo.yml"]
    if pkg_dir.parent.name == "packages":
        candidates.append(pkg_dir.parent.parent / "repo.yml")
    for candidate in candidates:
        info = _lstat_or_none(candidate)
        if info is None:
            continue
        if stat.S_ISLNK(info.st_mode) or not stat.S_ISREG(info.st_mode):
            raise BuildError(
                "repo.yml must be a regular file", file=str(candidate), field="repo.yml"
            )
        if info.st_nlink > 1:
            raise BuildError(
                "repo.yml must not be a hardlink", file=str(candidate), field="repo.yml"
            )
        data = load_yaml(candidate)
        return validate_repo_defaults(data, source=str(candidate))
    return None


def _collect_yaml_source(pkg_dir, *, repo_defaults=None):
    yaml_path = pkg_dir / "package.yml"
    if _lstat_or_none(yaml_path) is None:
        raise BuildError(
            "package.yml is missing", file=str(yaml_path), field="manifest"
        )
    if stat.S_ISLNK(yaml_path.lstat().st_mode) or not stat.S_ISREG(yaml_path.lstat().st_mode):
        raise BuildError(
            "package.yml must be a regular file", file=str(yaml_path), field="manifest"
        )
    if yaml_path.lstat().st_nlink > 1:
        raise BuildError(
            "package.yml must not be a hardlink", file=str(yaml_path), field="manifest"
        )

    # Validate the source directory layout before reading package code.
    for entry in sorted(pkg_dir.iterdir(), key=lambda p: p.name):
        name = entry.name
        info = entry.lstat()
        if stat.S_ISLNK(info.st_mode):
            raise BuildError(
                "symlinks are not allowed in the package source",
                file=str(entry), field="layout",
            )
        if name == "package.yml":
            continue
        if name in HOOKS:
            if not stat.S_ISREG(info.st_mode):
                raise BuildError(
                    "hook must be a regular file", file=str(entry), field=name
                )
            if info.st_nlink > 1:
                raise BuildError(
                    "hook must not be a hardlink", file=str(entry), field=name
                )
            continue
        if name == "payload":
            if not stat.S_ISDIR(info.st_mode):
                raise BuildError(
                    "payload must be a directory", file=str(entry), field="payload"
                )
            continue
        if name in SOURCE_OUTPUT_DIRS:
            if not stat.S_ISDIR(info.st_mode):
                raise BuildError(
                    f"{name} source output entry must be a directory",
                    file=str(entry), field="layout",
                )
            continue
        raise BuildError(
            "undeclared source entry (only package.yml, optional hooks, "
            "payload/ and source-only tests/ are allowed)",
            file=str(entry), field="layout",
        )

    yaml_data = load_yaml(yaml_path)
    effective_defaults = repo_defaults if repo_defaults is not None else _find_repo_defaults(pkg_dir)
    if effective_defaults:
        yaml_data = apply_repo_defaults(yaml_data, effective_defaults)
    dirs, payload_files = _walk_payload(pkg_dir)
    manifest = compile_yaml_manifest(
        yaml_data,
        source=str(yaml_path),
        pkg_dir=pkg_dir,
        files=payload_files,
        payload_sha256=None,
    )
    payload_sha = compute_payload_sha256_from_bytes_map(payload_files)
    manifest["sha256"] = payload_sha
    # Re-validate after inserting the computed digest.
    validate_manifest(
        manifest,
        source=str(yaml_path),
        pkg_dir=pkg_dir,
        files=payload_files,
        require_sdk_app_entrypoint=True,
    )
    manifest_bytes = (json.dumps(manifest, indent=2, ensure_ascii=False) + "\n").encode("utf-8")

    hook_entries = []
    for hook in HOOKS:
        hook_path = pkg_dir / hook
        if _lstat_or_none(hook_path) is None:
            hook_entries.append(
                ArchiveEntry(hook, False, 0o755, NOOP_HOOK)
            )
            continue
        _check_hook_syntax(pkg_dir, hook)
        try:
            data = hook_path.read_bytes()
        except OSError as exc:
            raise BuildError(
                f"cannot read hook: {exc.strerror or exc}",
                file=str(hook_path), field=hook,
            ) from exc
        hook_entries.append(ArchiveEntry(hook, False, 0o755, data))

    entries = [ArchiveEntry("manifest.json", False, 0o644, manifest_bytes)]
    entries.extend(hook_entries)
    for rel in dirs:
        entries.append(ArchiveEntry(rel, True, 0o755, None))
    for rel in sorted(payload_files):
        entries.append(ArchiveEntry(rel, False, 0o644, payload_files[rel]))

    archive_bytes, _ = build_tar_gz(entries)
    archive_name = f"{manifest['id']}-{manifest['version']}.tar.gz"
    verified = verify_archive_bytes(archive_bytes, source=archive_name)
    return CompiledPackage(
        root=pkg_dir,
        source_kind="yaml",
        manifest=manifest,
        manifest_bytes=manifest_bytes,
        payload_sha256=payload_sha,
        archive_sha256=hashlib.sha256(archive_bytes).hexdigest(),
        archive_bytes=archive_bytes,
        entries=entries,
        verified=verified,
    )


def _collect_legacy_source(pkg_dir):
    manifest_path = pkg_dir / "manifest.json"
    if _lstat_or_none(manifest_path) is None:
        raise BuildError(
            "package is missing package.yml (and legacy manifest.json)",
            file=str(pkg_dir), field="manifest",
        )
    if stat.S_ISLNK(manifest_path.lstat().st_mode) or not stat.S_ISREG(manifest_path.lstat().st_mode):
        raise BuildError(
            "manifest.json must be a regular file",
            file=str(manifest_path), field="manifest",
        )
    if manifest_path.lstat().st_nlink > 1:
        raise BuildError(
            "manifest.json must not be a hardlink",
            file=str(manifest_path), field="manifest",
        )

    for entry in sorted(pkg_dir.iterdir(), key=lambda p: p.name):
        name = entry.name
        info = entry.lstat()
        if stat.S_ISLNK(info.st_mode):
            raise BuildError(
                "symlinks are not allowed in the package source",
                file=str(entry), field="layout",
            )
        if name == "manifest.json":
            continue
        if name in HOOKS:
            if not stat.S_ISREG(info.st_mode) or info.st_nlink > 1:
                raise BuildError(
                    "hook must be a regular non-hardlinked file",
                    file=str(entry), field=name,
                )
            continue
        if name == "payload":
            if not stat.S_ISDIR(info.st_mode):
                raise BuildError(
                    "payload must be a directory", file=str(entry), field="payload"
                )
            continue
        raise BuildError(
            "undeclared source entry (only manifest.json, the five hooks and "
            "payload/ are allowed for legacy packages)",
            file=str(entry), field="layout",
        )

    dirs, payload_files = _walk_payload(pkg_dir)
    for hook in HOOKS:
        hook_path = pkg_dir / hook
        if _lstat_or_none(hook_path) is None:
            raise BuildError(
                f"missing lifecycle hook: {hook}", file=str(hook_path), field="hook"
            )
        _check_hook_syntax(pkg_dir, hook)

    try:
        manifest_text = manifest_path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        raise ManifestError(
            f"cannot read manifest.json: {exc}", file=str(manifest_path), field="manifest"
        ) from exc

    def _reject_constant(value):
        raise ManifestError(
            f"non-standard JSON constant {value}", file=str(manifest_path), field="manifest"
        )

    def _pairs(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ManifestError(
                    f"duplicate JSON key {key!r}", file=str(manifest_path), field="manifest"
                )
            result[key] = value
        return result

    try:
        manifest = json.loads(
            manifest_text, parse_constant=_reject_constant, object_pairs_hook=_pairs
        )
    except ManifestError:
        raise
    except (ValueError, TypeError) as exc:
        raise ManifestError(
            f"manifest.json is not valid JSON: {exc}",
            file=str(manifest_path), field="manifest",
        ) from exc
    validate_manifest(
        manifest,
        source=str(manifest_path),
        pkg_dir=pkg_dir,
        files=payload_files,
        require_sdk_app_entrypoint=False,
    )
    payload_sha = compute_payload_sha256_from_bytes_map(payload_files)
    manifest["sha256"] = payload_sha
    manifest_bytes = (json.dumps(manifest, indent=2, ensure_ascii=False) + "\n").encode("utf-8")

    hook_entries = []
    for hook in HOOKS:
        hook_path = pkg_dir / hook
        hook_entries.append(ArchiveEntry(hook, False, 0o755, hook_path.read_bytes()))
    entries = [ArchiveEntry("manifest.json", False, 0o644, manifest_bytes)]
    entries.extend(hook_entries)
    for rel in dirs:
        entries.append(ArchiveEntry(rel, True, 0o755, None))
    for rel in sorted(payload_files):
        entries.append(ArchiveEntry(rel, False, 0o644, payload_files[rel]))

    archive_bytes, _ = build_tar_gz(entries)
    archive_name = f"{manifest['id']}-{manifest['version']}.tar.gz"
    verified = verify_archive_bytes(archive_bytes, source=archive_name)
    return CompiledPackage(
        root=pkg_dir,
        source_kind="legacy",
        manifest=manifest,
        manifest_bytes=manifest_bytes,
        payload_sha256=payload_sha,
        archive_sha256=hashlib.sha256(archive_bytes).hexdigest(),
        archive_bytes=archive_bytes,
        entries=entries,
        verified=verified,
    )


def resolve_package_root(path):
    p = Path(path)
    if p.is_file() and p.name in ("package.yml", "manifest.json"):
        p = p.parent
    if not p.exists():
        raise BuildError(
            "package directory does not exist", file=str(path), field="path"
        )
    if p.is_symlink() or not p.is_dir():
        raise BuildError(
            "package path must be a directory", file=str(path), field="path"
        )
    return p


def compile_package(package_dir, *, repo_defaults=None):
    """Validate and compile a YAML or legacy JSON package without executing it."""
    pkg_dir = resolve_package_root(package_dir)
    has_yaml = _lstat_or_none(pkg_dir / "package.yml") is not None
    has_json = _lstat_or_none(pkg_dir / "manifest.json") is not None
    if has_yaml and has_json:
        raise BuildError(
            "package contains both package.yml and manifest.json; keep a single source manifest",
            file=str(pkg_dir), field="manifest",
        )
    if has_yaml:
        return _collect_yaml_source(pkg_dir, repo_defaults=repo_defaults)
    if has_json:
        return _collect_legacy_source(pkg_dir)
    raise BuildError(
        "package is missing package.yml",
        file=str(pkg_dir / "package.yml"), field="manifest",
    )


def validate_package(package_dir, *, repo_defaults=None):
    return compile_package(package_dir, repo_defaults=repo_defaults)


def _write_text_atomic(path, data):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + f".tmp{os.getpid()}")
    try:
        with open(tmp, "wb") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
    except BaseException:
        try:
            tmp.unlink()
        except OSError:
            pass
        raise


def build_package(package_dir, out_dir="dist"):
    compiled = compile_package(package_dir)
    out = Path(out_dir)
    if out.exists() and (out.is_symlink() or not out.is_dir()):
        raise BuildError("output path must be a directory", file=str(out), field="out")
    out.mkdir(parents=True, exist_ok=True)
    stem = f"{compiled.manifest['id']}-{compiled.manifest['version']}"
    archive_path = out / f"{stem}.tar.gz"
    manifest_path = out / f"{stem}.json"
    if archive_path.is_symlink() or manifest_path.is_symlink():
        raise BuildError(
            "refusing to write through a symlink output path", file=str(out), field="out"
        )
    write_archive_atomic(archive_path, compiled.archive_bytes)
    _write_text_atomic(manifest_path, compiled.manifest_bytes)
    return BuildArtifacts(
        id=compiled.manifest["id"],
        version=compiled.manifest["version"],
        archive_path=archive_path,
        manifest_path=manifest_path,
        archive_sha256=compiled.archive_sha256,
        payload_sha256=compiled.payload_sha256,
        manifest=compiled.manifest,
        manifest_bytes=compiled.manifest_bytes,
    )
