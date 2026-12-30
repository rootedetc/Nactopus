"""pack_pkg.py <pkg-dir> <out-tar.gz> [--update-index <index.json> --url <https-url>] [--write-manifest]

Builds a PACKAGE_SPEC.md-compliant package archive from a package source
directory (manifest.json at the root, the five lifecycle hooks and a
payload/ tree).

The payload digest (manifest `sha256`) is recomputed from the payload/
tree and written into the packed manifest; the source manifest is left
untouched unless --write-manifest is given.  The archive is deterministic
(USTAR, mtime/uid/gid zeroed, root-owned, sorted entries, gzip mtime 0)
so the same input always produces the same archive sha256.

With --update-index/--url the catalog entry (payload digest under
`payload_sha256`, archive digest under `sha256`, `example: false`, `url`)
is printed as JSON and atomically inserted/replaced in the index.
"""
import argparse
import gzip
import hashlib
import io
import json
import os
import re
import stat
import subprocess
import sys
import tarfile
from pathlib import Path

MAX_ENTRIES = 512
MAX_UNCOMPRESSED_BYTES = 33554432
ID_RE = re.compile(r"[a-z][a-z0-9_]{0,63}\Z")
VERSION_RE = re.compile(r"\d+\.\d+\.\d+\Z")
SHA256_RE = re.compile(r"[0-9a-f]{64}\Z")
ICON_RE = re.compile(r"payload/(?:[^/\r\n]+/)*[^/\r\n]+\.png\Z")

REQUIRED_FIELDS = ("id", "name", "author", "description", "version",
                   "category", "icon", "firmware", "hardware", "conflicts",
                   "sha256", "requires_reboot", "settings_schema")
CATEGORIES = ("app", "interface", "audio", "camera", "utility")
HOOKS = ("install.sh", "enable.sh", "apply.sh", "disable.sh", "uninstall.sh")
CATALOG_ONLY = ("payload_sha256", "example", "url")
OPTIONAL_RICH_FIELDS = ("summary", "changelog", "screenshots", "icon_url")
OPTIONAL_NEW_FIELDS = ("entrypoint", "depends", "lockstep", "min_manager")
ALLOWED_MANIFEST_FIELDS = (
    set(REQUIRED_FIELDS) | set(OPTIONAL_RICH_FIELDS) | set(OPTIONAL_NEW_FIELDS)
)


class PackageError(ValueError):
    """A package source directory does not meet PACKAGE_SPEC.md."""


def _fail(message):
    raise PackageError(message)


def _is_int(value):
    return isinstance(value, int) and not isinstance(value, bool)


def _nonempty_str(value):
    return isinstance(value, str) and value.strip() != ""


def _is_valid_https_url(value):
    if not isinstance(value, str):
        return False
    if not value.startswith("https://") or len(value) <= 8:
        return False
    if value[8] in ("/", "?", "#"):
        return False
    if any(ch.isspace() or ord(ch) < 0x20 or ord(ch) == 0x7f for ch in value):
        return False
    return True


def _validate_optional_metadata(manifest):
    if "summary" in manifest:
        if not _nonempty_str(manifest["summary"]):
            _fail("manifest summary must be a nonempty string")

    if "changelog" in manifest:
        changelog = manifest["changelog"]
        if isinstance(changelog, str):
            if not _nonempty_str(changelog):
                _fail("manifest changelog must be a nonempty string")
        elif isinstance(changelog, list):
            if not changelog:
                _fail("manifest changelog array must not be empty")
            all_strings = all(_nonempty_str(item) for item in changelog)
            all_objects = all(
                isinstance(item, dict)
                and _nonempty_str(item.get("version"))
                and _nonempty_str(item.get("notes"))
                for item in changelog
            )
            if not (all_strings or all_objects):
                _fail(
                    "manifest changelog array must contain nonempty strings or "
                    "{version, notes} objects with nonempty strings"
                )
        else:
            _fail("manifest changelog must be a nonempty string or an array")

    if "screenshots" in manifest:
        shots = manifest["screenshots"]
        if not isinstance(shots, list):
            _fail("manifest screenshots must be an array")
        if len(shots) > 4:
            _fail("manifest screenshots must contain at most 4 URLs")
        for shot in shots:
            if not _is_valid_https_url(shot):
                _fail(f"manifest screenshots entry {shot!r} must be a valid https:// URL")

    if "icon_url" in manifest:
        if not _is_valid_https_url(manifest["icon_url"]):
            _fail(f"manifest icon_url {manifest['icon_url']!r} must be a valid https:// URL")


def _check_str_list(value, field, allow_empty):
    if not isinstance(value, list):
        _fail(f"manifest {field} must be an array")
    if not allow_empty and not value:
        _fail(f"manifest {field} must be a nonempty array")
    for item in value:
        if not _nonempty_str(item):
            _fail(f"manifest {field} entries must be nonempty strings")
    return value


def validate_settings_schema(schema):
    if not isinstance(schema, list):
        _fail("manifest settings_schema must be an array")
    seen_keys = set()
    for control in schema:
        if not isinstance(control, dict):
            _fail("each settings_schema control must be an object")
        for field in ("key", "label", "type", "default"):
            if field not in control:
                _fail(f"settings_schema control is missing {field!r}")
        key = control["key"]
        if not isinstance(key, str) or not ID_RE.match(key):
            _fail(f"settings_schema key {key!r} must match ^[a-z][a-z0-9_]{{0,63}}$")
        if key in seen_keys:
            _fail(f"duplicate settings_schema key {key!r}")
        seen_keys.add(key)
        if not _nonempty_str(control["label"]):
            _fail(f"settings_schema {key}: label must be a nonempty string")
        ctype = control["type"]
        default = control["default"]
        if ctype == "toggle":
            if not isinstance(default, bool):
                _fail(f"settings_schema {key}: toggle default must be a boolean")
        elif ctype == "slider":
            for field in ("min", "max", "step"):
                if field not in control:
                    _fail(f"settings_schema {key}: slider is missing {field!r}")
                if not _is_int(control[field]):
                    _fail(f"settings_schema {key}: slider {field} must be an integer")
            low, high, step = control["min"], control["max"], control["step"]
            if step <= 0:
                _fail(f"settings_schema {key}: slider step must be positive")
            if low > high:
                _fail(f"settings_schema {key}: slider min must not exceed max")
            if not _is_int(default):
                _fail(f"settings_schema {key}: slider default must be an integer")
            if not (low <= default <= high):
                _fail(f"settings_schema {key}: slider default outside min/max")
            if (default - low) % step != 0:
                _fail(f"settings_schema {key}: slider default {default} is not "
                      f"aligned to step {step} from min {low}")
        elif ctype == "select":
            if "options" not in control:
                _fail(f"settings_schema {key}: select is missing 'options'")
            options = control["options"]
            if not isinstance(options, list) or not options:
                _fail(f"settings_schema {key}: select options must be a nonempty array")
            for option in options:
                if not _nonempty_str(option):
                    _fail(f"settings_schema {key}: select options must be nonempty strings")
            if len(set(options)) != len(options):
                _fail(f"settings_schema {key}: select options must be unique")
            if default not in options:
                _fail(f"settings_schema {key}: select default must be one of its options")
        else:
            _fail(f"settings_schema {key}: unknown type {ctype!r} "
                  "(toggle, slider and select are supported)")
    return schema


def validate_manifest(manifest, pkg_dir):
    """Validate a parsed manifest dict against PACKAGE_SPEC.md."""
    if not isinstance(manifest, dict):
        _fail("manifest.json must contain a JSON object")
    for field in REQUIRED_FIELDS:
        if field not in manifest:
            _fail(f"manifest is missing required field {field!r}")
    for field in CATALOG_ONLY:
        if field in manifest:
            _fail(f"manifest must not contain catalog-only field {field!r}")
    for field in manifest:
        if field not in ALLOWED_MANIFEST_FIELDS:
            _fail(f"manifest contains unknown field {field!r}")

    pkg_id = manifest["id"]
    if not isinstance(pkg_id, str) or not ID_RE.match(pkg_id):
        _fail(f"manifest id {pkg_id!r} must match ^[a-z][a-z0-9_]{{0,63}}$")
    for field in ("name", "author", "description"):
        if not _nonempty_str(manifest[field]):
            _fail(f"manifest {field} must be a nonempty string")
    version = manifest["version"]
    if not isinstance(version, str):
        _fail(f"manifest version {version!r} must be X.Y.Z (three decimal components)")
    try:
        from sdk.versions import VersionError, parse_version

        parse_version(version)
    except VersionError as exc:
        _fail(f"manifest version: {exc}")
    if manifest["category"] not in CATEGORIES:
        _fail(f"manifest category {manifest['category']!r} must be one of "
              + "|".join(CATEGORIES))

    icon = manifest["icon"]
    if not isinstance(icon, str) or not ICON_RE.match(icon):
        _fail(f"manifest icon {icon!r} must be a relative PNG path under payload/")
    if ".." in icon or "\\" in icon:
        _fail(f"manifest icon {icon!r} must not contain traversal")
    icon_path = pkg_dir.joinpath(*icon.split("/"))
    check_entry(icon_path, f"icon {icon}")
    if not stat.S_ISREG(icon_path.lstat().st_mode):
        _fail(f"manifest icon {icon!r} must be an existing regular file under payload/")

    _check_str_list(manifest["firmware"], "firmware", allow_empty=False)
    _check_str_list(manifest["hardware"], "hardware", allow_empty=True)
    _check_str_list(manifest["conflicts"], "conflicts", allow_empty=True)
    for conflict in manifest["conflicts"]:
        if not ID_RE.match(conflict):
            _fail(f"manifest conflicts entry {conflict!r} is not a valid package id")
        if conflict == pkg_id:
            _fail("manifest conflicts must not list the package's own id")

    if not isinstance(manifest["requires_reboot"], bool):
        _fail("manifest requires_reboot must be a boolean")
    sha = manifest["sha256"]
    if not isinstance(sha, str) or not SHA256_RE.match(sha):
        _fail("manifest sha256 must be 64 lowercase hex characters "
              "(it is recomputed from payload/ when packing)")
    validate_settings_schema(manifest["settings_schema"])
    _validate_optional_metadata(manifest)
    try:
        from sdk.manifest import validate_optional_new_fields
        from sdk.errors import SdkError

        validate_optional_new_fields(
            manifest,
            source="manifest.json",
            pkg_dir=pkg_dir,
            require_sdk_app_entrypoint=False,
        )
    except SdkError as exc:
        _fail(str(exc))
    return manifest


def check_entry(path, what):
    """Reject symlinks, hardlinks, special files and CR/LF in the name."""
    try:
        info = path.lstat()
    except OSError as exc:
        _fail(f"{what} is missing: {path} ({exc.strerror or exc})")
    name = path.name
    if "\r" in name or "\n" in name or "\0" in name:
        _fail(f"{what} has CR/LF in its path: {path}")
    if stat.S_ISLNK(info.st_mode):
        _fail(f"{what} is a symlink, refusing to pack it: {path}")
    if stat.S_ISREG(info.st_mode) and info.st_nlink > 1:
        _fail(f"{what} is a hardlink, refusing to pack it: {path}")
    if not (stat.S_ISREG(info.st_mode) or stat.S_ISDIR(info.st_mode)):
        _fail(f"{what} is not a regular file or directory, refusing to pack it: {path}")
    return info


def collect_entries(pkg_dir):
    """Walk pkg_dir; return (dirs, files) as posix relpaths, layout-checked."""
    if not pkg_dir.is_dir() or pkg_dir.is_symlink():
        _fail(f"package directory does not exist or is a symlink: {pkg_dir}")
    allowed_root_files = {"manifest.json"} | set(HOOKS)
    dirs, files = [], {}
    stack = [pkg_dir]
    while stack:
        current = stack.pop()
        for entry in sorted(current.iterdir(), key=lambda p: p.name):
            rel = entry.relative_to(pkg_dir).as_posix()
            if "\r" in rel or "\n" in rel or "\0" in rel:
                _fail(f"path contains CR/LF: {rel!r}")
            if ".." in rel.split("/") or rel.startswith("/"):
                _fail(f"unsafe path (traversal): {rel!r}")
            if len(dirs) + len(files) >= MAX_ENTRIES:
                _fail(f"archive exceeds {MAX_ENTRIES} entries")
            info = check_entry(entry, rel)
            if stat.S_ISDIR(info.st_mode):
                if rel not in ("payload",) and not rel.startswith("payload/"):
                    _fail(f"entry outside the declared layout: {rel!r} "
                          "(only manifest.json, the five hooks and payload/ are packed)")
                dirs.append(rel)
                stack.append(entry)
            else:
                if "/" not in rel and rel not in allowed_root_files:
                    _fail(f"entry outside the declared layout: {rel!r} "
                          "(only manifest.json, the five hooks and payload/ are packed)")
                if rel in files:
                    _fail(f"duplicate path: {rel!r}")
                if "/" not in rel or rel.startswith("payload/"):
                    files[rel] = entry
                else:
                    _fail(f"entry outside the declared layout: {rel!r}")
    if "payload" not in dirs:
        _fail("package has no payload/ directory")
    for hook in HOOKS:
        if hook not in files:
            _fail(f"missing lifecycle hook: {hook}")
    if "manifest.json" not in files:
        _fail("missing manifest.json")
    return dirs, files


def check_hooks(pkg_dir, files):
    for hook in HOOKS:
        path = files[hook]
        done = subprocess.run(["sh", "-n", str(path)],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if done.returncode != 0:
            detail = done.stderr.decode("utf-8", "replace").strip()
            _fail(f"hook {hook} fails `sh -n`" + (f": {detail}" if detail else ""))


def load_manifest(pkg_dir, files):
    path = files["manifest.json"]
    try:
        manifest = json.loads(path.read_bytes().decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        _fail(f"manifest.json is not valid UTF-8 JSON: {exc}")
    return validate_manifest(manifest, pkg_dir)


def compute_payload_sha256(pkg_dir, files=None):
    """SHA-256 of '<sha256>  <path>\\n' lines for payload/ files, byte-sorted."""
    if files is None:
        _, files = collect_entries(pkg_dir)
    payload_files = sorted(
        (rel for rel in files if rel.startswith("payload/")),
        key=lambda p: p.encode("utf-8"))
    if not payload_files:
        _fail("payload/ contains no regular files")
    stream = io.BytesIO()
    for rel in payload_files:
        digest = hashlib.sha256(files[rel].read_bytes()).hexdigest()
        stream.write(f"{digest}  {rel}\n".encode("utf-8"))
    return hashlib.sha256(stream.getvalue()).hexdigest()


def build_catalog_entry(manifest, payload_sha256, archive_sha256, url):
    entry = {}
    for key, value in manifest.items():
        if key == "sha256":
            continue
        entry[key] = value
        if key == "conflicts":
            entry["payload_sha256"] = payload_sha256
    if "payload_sha256" not in entry:
        entry["payload_sha256"] = payload_sha256
    entry["example"] = False
    entry["url"] = url
    entry["sha256"] = archive_sha256
    return entry


def write_archive(out_path, dirs, files, manifest_bytes):
    """Write the deterministic USTAR .tar.gz; return its sha256 hex digest."""
    entries = []  # (arcname, is_dir, source_path_or_None, data_or_None)
    for rel in dirs:
        entries.append((rel, True, None, None))
    for rel, path in files.items():
        if rel == "manifest.json":
            entries.append((rel, False, None, manifest_bytes))
        else:
            entries.append((rel, False, path, None))
    entries.sort(key=lambda e: e[0].encode("utf-8"))

    out_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = out_path.with_name(out_path.name + f".tmp{os.getpid()}")
    digest = hashlib.sha256()
    try:
        with open(tmp_path, "wb") as raw:
            with gzip.GzipFile(filename="", mode="wb", compresslevel=9,
                                 mtime=0, fileobj=raw) as gz:
                with tarfile.open(fileobj=gz, mode="w",
                                  format=tarfile.USTAR_FORMAT) as tar:
                    for arcname, is_dir, path, data in entries:
                        info = tarfile.TarInfo(arcname)
                        info.mtime = 0
                        info.uid = info.gid = 0
                        info.uname = info.gname = "root"
                        if is_dir:
                            info.type = tarfile.DIRTYPE
                            info.mode = 0o755
                            info.size = 0
                            tar.addfile(info)
                        else:
                            payload = data if data is not None else path.read_bytes()
                            info.type = tarfile.REGTYPE
                            info.mode = 0o755 if arcname in HOOKS else 0o644
                            info.size = len(payload)
                            tar.addfile(info, io.BytesIO(payload))
                # Include USTAR headers, end markers and final record padding.
                if gz.tell() > MAX_UNCOMPRESSED_BYTES:
                    _fail(f"uncompressed archive exceeds {MAX_UNCOMPRESSED_BYTES} bytes")
        tmp_bytes = tmp_path.read_bytes()
        digest.update(tmp_bytes)
        os.replace(tmp_path, out_path)
    except BaseException:
        try:
            tmp_path.unlink()
        except OSError:
            pass
        raise
    return digest.hexdigest()


def dump_manifest(manifest, payload_sha256):
    packed = dict(manifest)
    packed["sha256"] = payload_sha256
    return (json.dumps(packed, indent=2, ensure_ascii=False) + "\n").encode("utf-8")


def load_index(index_path):
    try:
        index = json.loads(index_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        _fail(f"cannot read index {index_path}: {exc}")
    if not isinstance(index, dict) or not isinstance(index.get("packages"), list):
        _fail(f"index {index_path} must be an object with a 'packages' array")
    return index


def update_index(index_path, entry):
    index = load_index(index_path)
    packages = index["packages"]
    for pos, existing in enumerate(packages):
        if isinstance(existing, dict) and existing.get("id") == entry["id"]:
            packages[pos] = entry
            break
    else:
        packages.append(entry)
    text = json.dumps(index, indent=2, ensure_ascii=False) + "\n"
    tmp_path = index_path.with_name(index_path.name + f".tmp{os.getpid()}")
    try:
        with open(tmp_path, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, index_path)
    except BaseException:
        try:
            tmp_path.unlink()
        except OSError:
            pass
        raise
    try:  # fsync the directory so the rename itself is durable
        dir_fd = os.open(str(index_path.parent), os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    except OSError:
        pass


def pack_package(pkg_dir, out_path, url=None, index_path=None, write_manifest=False):
    pkg_dir = Path(pkg_dir)
    out_path = Path(out_path)
    if index_path is not None:
        index_path = Path(index_path)
        if not url or not url.startswith("https://") or len(url) <= 8 or " " in url:
            _fail("--update-index requires --url https://...")
        load_index(index_path)  # validate before writing anything

    if (pkg_dir / "package.yml").exists() or (pkg_dir / "manifest.json").exists():
        if (pkg_dir / "package.yml").exists():
            try:
                from sdk.archive import write_archive_atomic
                from sdk.build import compile_package as sdk_compile_package
                from sdk.errors import SdkError

                if write_manifest:
                    _fail("--write-manifest is not supported for package.yml sources")
                compiled = sdk_compile_package(pkg_dir)
            except SdkError as exc:
                _fail(str(exc))
            write_archive_atomic(out_path, compiled.archive_bytes)
            entry = build_catalog_entry(
                compiled.manifest,
                compiled.payload_sha256,
                compiled.archive_sha256,
                url,
            )
            if index_path is not None:
                update_index(index_path, entry)
            return entry
    else:
        _fail(f"package directory does not exist or is missing a manifest: {pkg_dir}")

    dirs, files = collect_entries(pkg_dir)
    if sum(path.stat().st_size for path in files.values()) > MAX_UNCOMPRESSED_BYTES:
        _fail("package exceeds uncompressed size limit")
    check_hooks(pkg_dir, files)
    manifest = load_manifest(pkg_dir, files)
    payload_sha256 = compute_payload_sha256(pkg_dir, files)
    manifest_bytes = dump_manifest(manifest, payload_sha256)

    archive_sha256 = write_archive(out_path, dirs, files, manifest_bytes)
    if write_manifest:
        files["manifest.json"].write_bytes(manifest_bytes)

    entry = build_catalog_entry(manifest, payload_sha256, archive_sha256, url)
    if index_path is not None:
        update_index(index_path, entry)
    return entry


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Pack a Nactopus package directory into a deterministic "
                    ".tar.gz and (optionally) update a catalog index.")
    parser.add_argument("pkg_dir", help="package source directory")
    parser.add_argument("out", help="output .tar.gz path")
    parser.add_argument("--update-index", metavar="INDEX.json",
                        help="catalog index to update with the new entry")
    parser.add_argument("--url", metavar="HTTPS-URL",
                        help="download URL recorded in the catalog entry")
    parser.add_argument("--write-manifest", action="store_true",
                        help="also write the recomputed payload digest back "
                             "to the source manifest.json")
    args = parser.parse_args(argv)
    if args.url and (not args.url.startswith("https://") or len(args.url) <= 8):
        parser.error("--url must be an https:// URL")
    try:
        entry = pack_package(args.pkg_dir, args.out, url=args.url,
                             index_path=args.update_index,
                             write_manifest=args.write_manifest)
    except (PackageError, OSError, tarfile.TarError) as exc:
        print(f"pack_pkg: error: {exc}", file=sys.stderr)
        return 1
    print(json.dumps(entry, indent=2, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
