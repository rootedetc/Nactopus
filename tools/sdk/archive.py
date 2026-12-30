"""Deterministic PACKAGE_SPEC v1 archive writer, verifier and safe extractor."""
import gzip
import hashlib
import io
import json
import os
import stat
import tarfile
import tempfile
import zlib
from dataclasses import dataclass
from pathlib import Path

from .errors import ArchiveError, BuildError
from .manifest import (
    HOOKS,
    SHA256_RE,
    validate_manifest,
)

MAX_ENTRIES = 512
MAX_UNCOMPRESSED_BYTES = 33554432
MAX_COMPRESSED_BYTES = 33554432
ROOT_FILES = {"manifest.json", *HOOKS}


@dataclass
class ArchiveEntry:
    name: str
    is_dir: bool
    mode: int
    data: bytes | None = None


@dataclass
class VerifiedArchive:
    manifest: dict
    manifest_bytes: bytes
    files: dict
    dirs: list
    modes: dict
    archive_sha256: str
    payload_sha256: str
    raw: bytes = b""


def compute_payload_sha256_from_bytes_map(files):
    """v1 payload digest: '<file sha256>  <path>\\n' lines, byte-sorted."""
    payload_names = sorted(
        (name for name in files if name.startswith("payload/")),
        key=lambda name: name.encode("utf-8"),
    )
    if not payload_names:
        raise ArchiveError("payload/ contains no regular files")
    stream = io.BytesIO()
    for name in payload_names:
        data = files[name]
        digest = hashlib.sha256(data).hexdigest()
        stream.write(f"{digest}  {name}\n".encode("utf-8"))
    return hashlib.sha256(stream.getvalue()).hexdigest()


def build_tar_gz(entries, *, max_entries=MAX_ENTRIES, max_expanded=MAX_UNCOMPRESSED_BYTES):
    """Serialize entries to a deterministic USTAR+gzip archive.

    Stable paths (UTF-8 byte order), modes, owner root:root and zero
    timestamps.  Returns ``(tar_gz_bytes, tar_bytes)``.
    """
    if len(entries) > max_entries:
        raise BuildError(f"archive exceeds {max_entries} entries")
    names = [entry.name for entry in entries]
    if len(set(names)) != len(names):
        raise BuildError("duplicate archive path")
    ordered = sorted(entries, key=lambda entry: entry.name.encode("utf-8"))

    tar_buf = io.BytesIO()
    try:
        with tarfile.open(fileobj=tar_buf, mode="w", format=tarfile.USTAR_FORMAT) as tar:
            for entry in ordered:
                if "\r" in entry.name or "\n" in entry.name or "\0" in entry.name:
                    raise BuildError(f"unsafe archive path: {entry.name!r}")
                try:
                    entry.name.encode("utf-8")
                except UnicodeEncodeError as exc:
                    raise BuildError(
                        f"archive path is not valid UTF-8: {entry.name!r}"
                    ) from exc
                info = tarfile.TarInfo(entry.name)
                info.mtime = 0
                info.uid = info.gid = 0
                info.uname = info.gname = "root"
                if entry.is_dir:
                    info.type = tarfile.DIRTYPE
                    info.mode = 0o755
                    info.size = 0
                    tar.addfile(info)
                else:
                    if entry.data is None:
                        raise BuildError(f"missing file data for {entry.name!r}")
                    info.type = tarfile.REGTYPE
                    info.mode = entry.mode & 0o777
                    info.size = len(entry.data)
                    tar.addfile(info, io.BytesIO(entry.data))
                    if tar_buf.tell() > max_expanded:
                        raise BuildError(
                            f"uncompressed archive exceeds {max_expanded} bytes"
                        )
    except BuildError:
        raise
    except (tarfile.TarError, ValueError, OverflowError, UnicodeError) as exc:
        raise BuildError(f"cannot build archive: {exc}") from exc
    tar_bytes = tar_buf.getvalue()
    if len(tar_bytes) > max_expanded:
        raise BuildError(f"uncompressed archive exceeds {max_expanded} bytes")

    gz_buf = io.BytesIO()
    with gzip.GzipFile(filename="", mode="wb", compresslevel=9, mtime=0, fileobj=gz_buf) as gz:
        gz.write(tar_bytes)
    archive_bytes = gz_buf.getvalue()
    return archive_bytes, tar_bytes


def write_archive_atomic(path, archive_bytes):
    """Write archive bytes to ``path`` using a same-directory temp + replace."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + f".tmp{os.getpid()}")
    try:
        with open(tmp, "wb") as fh:
            fh.write(archive_bytes)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, path)
    except BaseException:
        try:
            tmp.unlink()
        except OSError:
            pass
        raise


def _strict_json_loads(text, source):
    def reject_constant(value):
        raise ArchiveError(f"manifest contains non-standard JSON constant {value}", file=source)

    def object_pairs(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ArchiveError(f"manifest contains duplicate JSON key {key!r}", file=source)
            result[key] = value
        return result

    try:
        return json.loads(text, parse_constant=reject_constant, object_pairs_hook=object_pairs)
    except ArchiveError:
        raise
    except (ValueError, TypeError) as exc:
        raise ArchiveError(f"manifest.json is not valid JSON: {exc}", file=source) from exc


def _validate_member_name(name, *, is_dir, source):
    if name == "":
        raise ArchiveError("empty archive member name", file=source)
    try:
        name.encode("utf-8")
    except UnicodeEncodeError as exc:
        raise ArchiveError(f"archive path is not valid UTF-8: {name!r}", file=source) from exc
    if any(ch in name for ch in ("\r", "\n", "\0")):
        raise ArchiveError(f"archive path contains CR/LF/NUL: {name!r}", file=source)
    if "\\" in name:
        raise ArchiveError(f"unsafe archive path (backslash): {name!r}", file=source)
    if name.startswith("/"):
        raise ArchiveError(f"unsafe archive path (absolute): {name!r}", file=source)
    if name.endswith("/"):
        if not is_dir:
            raise ArchiveError(f"regular file path ends with '/': {name!r}", file=source)
        name = name[:-1]
    if name == "" or name == ".":
        raise ArchiveError("empty archive member name", file=source)
    if ".." in name:
        raise ArchiveError(f"unsafe archive path (traversal): {name!r}", file=source)
    if "//" in name:
        raise ArchiveError(f"unsafe archive path (empty component): {name!r}", file=source)
    parts = name.split("/")
    for part in parts:
        if part in ("", ".", ".."):
            raise ArchiveError(f"unsafe archive path component: {name!r}", file=source)
        if part.startswith("."):
            raise ArchiveError(f"unsafe hidden archive path component: {name!r}", file=source)
    if len(parts) == 1:
        if name == "payload":
            if not is_dir:
                raise ArchiveError("payload must be a directory", file=source)
        elif name in ROOT_FILES:
            if is_dir:
                raise ArchiveError(f"{name} must be a regular file", file=source)
        else:
            raise ArchiveError(f"undeclared archive member: {name!r}", file=source)
    else:
        if parts[0] != "payload":
            raise ArchiveError(f"undeclared archive member: {name!r}", file=source)
    return name


def verify_archive_bytes(
    data,
    *,
    source="<archive>",
    max_compressed=MAX_COMPRESSED_BYTES,
    max_expanded=MAX_UNCOMPRESSED_BYTES,
    max_entries=MAX_ENTRIES,
):
    if not isinstance(data, (bytes, bytearray)):
        raise ArchiveError("archive data must be bytes", file=source)
    data = bytes(data)
    if len(data) > max_compressed:
        raise ArchiveError(
            f"compressed archive exceeds {max_compressed} bytes", file=source
        )
    bio = io.BytesIO(data)
    chunks = []
    total = 0
    try:
        with gzip.GzipFile(fileobj=bio, mode="rb") as gz:
            while True:
                chunk = gz.read(65536)
                if not chunk:
                    break
                total += len(chunk)
                if total > max_expanded:
                    raise ArchiveError(
                        f"expanded archive exceeds {max_expanded} bytes", file=source
                    )
                chunks.append(chunk)
    except ArchiveError:
        raise
    except (OSError, EOFError, zlib.error, gzip.BadGzipFile) as exc:
        raise ArchiveError(f"invalid gzip archive: {exc}", file=source) from exc
    tar_bytes = b"".join(chunks)
    if len(tar_bytes) > max_expanded:
        raise ArchiveError(f"expanded archive exceeds {max_expanded} bytes", file=source)

    try:
        tf = tarfile.open(fileobj=io.BytesIO(tar_bytes), mode="r:")
    except tarfile.TarError as exc:
        raise ArchiveError(f"invalid tar archive: {exc}", file=source) from exc
    try:
        try:
            members = tf.getmembers()
        except (tarfile.TarError, OSError, EOFError, ValueError) as exc:
            raise ArchiveError(f"invalid tar archive: {exc}", file=source) from exc
        if len(members) > max_entries:
            raise ArchiveError(f"archive exceeds {max_entries} entries", file=source)
        files = {}
        dirs = []
        modes = {}
        seen = set()
        total_file_bytes = 0
        for member in members:
            if member.issym() or member.islnk() or member.sparse:
                raise ArchiveError(
                    f"archive contains a link or sparse member: {member.name!r}",
                    file=source,
                )
            if member.isdir():
                if member.type != tarfile.DIRTYPE:
                    raise ArchiveError(
                        f"unsupported directory member type: {member.name!r}",
                        file=source,
                    )
                is_dir = True
            elif member.isreg():
                if member.type != tarfile.REGTYPE:
                    raise ArchiveError(
                        f"unsupported regular member type: {member.name!r}",
                        file=source,
                    )
                is_dir = False
            else:
                raise ArchiveError(
                    f"archive contains a link or special file: {member.name!r}",
                    file=source,
                )
            if member.mode & 0o7000:
                raise ArchiveError(
                    f"archive member has unsafe mode bits: {member.name!r}",
                    file=source,
                )
            name = _validate_member_name(member.name, is_dir=is_dir, source=source)
            if name in seen:
                raise ArchiveError(f"archive contains duplicate path: {name!r}", file=source)
            seen.add(name)
            if is_dir:
                if member.size != 0:
                    raise ArchiveError(
                        f"directory member has nonzero size: {name!r}", file=source
                    )
                dirs.append(name)
                modes[name] = member.mode & 0o777
                continue
            if member.size < 0:
                raise ArchiveError(f"negative member size: {name!r}", file=source)
            total_file_bytes += member.size
            if total_file_bytes > max_expanded:
                raise ArchiveError(
                    f"expanded archive exceeds {max_expanded} bytes", file=source
                )
            try:
                extracted = tf.extractfile(member)
                if extracted is None:
                    raise ArchiveError(f"cannot read archive member {name!r}", file=source)
                content = extracted.read(member.size + 1)
            except ArchiveError:
                raise
            except (tarfile.TarError, OSError, EOFError, ValueError) as exc:
                raise ArchiveError(
                    f"cannot read archive member {name!r}: {exc}", file=source
                ) from exc
            if len(content) != member.size:
                raise ArchiveError(
                    f"archive member size mismatch: {name!r}", file=source
                )
            files[name] = content
            modes[name] = member.mode & 0o777
    finally:
        tf.close()

    for required in ("manifest.json", *HOOKS):
        if required not in files:
            raise ArchiveError(f"archive missing required member {required}", file=source)
    if "payload" not in dirs:
        # Be strict: archives must declare payload/ explicitly.
        raise ArchiveError("archive missing payload/ directory", file=source)
    manifest_source = f"{source}:manifest.json"
    try:
        manifest_text = files["manifest.json"].decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ArchiveError(f"manifest.json is not valid UTF-8: {exc}", file=manifest_source) from exc
    manifest = _strict_json_loads(manifest_text, manifest_source)
    validate_manifest(manifest, source=manifest_source, files=files)
    payload_sha = compute_payload_sha256_from_bytes_map(files)
    if manifest.get("sha256") != payload_sha:
        raise ArchiveError(
            "manifest sha256 does not match payload/ tree digest", file=manifest_source
        )
    return VerifiedArchive(
        manifest=manifest,
        manifest_bytes=files["manifest.json"],
        files=files,
        dirs=dirs,
        modes=modes,
        archive_sha256=hashlib.sha256(data).hexdigest(),
        payload_sha256=payload_sha,
        raw=data,
    )


def verify_archive_file(path, **kwargs):
    path = Path(path)
    try:
        data = path.read_bytes()
    except OSError as exc:
        raise ArchiveError(
            f"cannot read archive: {exc.strerror or exc}", file=str(path)
        ) from exc
    return verify_archive_bytes(data, source=str(path), **kwargs)


def extract_verified(verified, destination):
    """Write a verified archive into a fresh destination directory safely."""
    dest = Path(destination)
    if dest.exists():
        if not dest.is_dir() or any(dest.iterdir()):
            raise ArchiveError(
                "extraction destination must be a new or empty directory",
                file=str(dest),
            )
    else:
        dest.mkdir(parents=True, exist_ok=True)
    dest_resolved = dest.resolve()
    for rel in sorted(verified.dirs, key=lambda p: (p.count("/"), p)):
        target = dest.joinpath(*rel.split("/"))
        if target.exists() or target.is_symlink():
            if not target.is_dir() or target.is_symlink():
                raise ArchiveError(f"unsafe extraction target {rel!r}", file=str(dest))
        else:
            target.mkdir()
        if dest_resolved not in target.resolve().parents and target.resolve() != dest_resolved:
            raise ArchiveError(f"extraction escaped destination: {rel!r}", file=str(dest))
        os.chmod(target, 0o755)
    for rel in sorted(verified.files):
        target = dest.joinpath(*rel.split("/"))
        parent = target.parent
        parent.mkdir(parents=True, exist_ok=True)
        resolved_parent = parent.resolve()
        if resolved_parent != dest_resolved and dest_resolved not in resolved_parent.parents:
            raise ArchiveError(f"extraction escaped destination: {rel!r}", file=str(dest))
        if target.exists() or target.is_symlink():
            raise ArchiveError(f"duplicate extraction target {rel!r}", file=str(dest))
        fd = os.open(
            target,
            os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
            0o600,
        )
        try:
            with os.fdopen(fd, "wb") as fh:
                fh.write(verified.files[rel])
                fh.flush()
                os.fsync(fh.fileno())
            os.chmod(target, verified.modes.get(rel, 0o644) & 0o777)
        except BaseException:
            try:
                target.unlink()
            except OSError:
                pass
            raise
    return dest
