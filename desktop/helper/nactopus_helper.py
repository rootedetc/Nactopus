#!/usr/bin/env python3
"""Nactopus desktop installer helper.

Runs as a private child of the Rust worker over a versioned, length-prefixed
JSON pipe on stdin/stdout. It owns local packaging logic using the existing
tools in this repository (tools/deploy.py, tools/make_pages.py,
tools/fetch_deps.py), release verification against the pinned policy, parsing
of untrusted remote facts, and read-only OS integration (interfaces, DNS-SD
browsing, route validation).

No arbitrary remote command is accepted from the UI. Remote scripts are fixed
templates below or come from tools/deploy.py, and all parameters interpolated
into them are strictly validated.
"""
from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import re
import shlex
import socket
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

MAGIC = b"NACTHP"
PROTOCOL_VERSION = 1
MAX_FRAME_BYTES = 1024 * 1024
MAX_REMOTE_TEXT = 256 * 1024
SUPPORTED_FIRMWARE = "44.07.33.32"
SUPPORTED_WAVE = "Wave 4"
MANAGED_PATHS = ("etc/sources.json", "etc/keys", "etc/nactopus.conf", "packages", "config", "state")
UNITS = ("nactopus-rescue", "nactopus-rescue-watch", "nactopus-overlay", "nactopusd", "nactopus-guard")
RUN_ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]{3,47}\Z")
SHA256_RE = re.compile(r"^[0-9a-f]{64}\Z")
VERSION_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+\Z")
HEX_RE = re.compile(r"^[0-9a-f]+\Z")
TILE_CHOICES = ("tab", "connectivity", "vehicle")


class HelperError(Exception):
    def __init__(self, code: str, message: str, retryable: bool = False):
        super().__init__(message)
        self.code = code
        self.message = message
        self.retryable = retryable


def _safe_message(exc: BaseException, fallback: str) -> str:
    text = str(exc).replace("\r", " ").replace("\n", " ").strip()
    if len(text) > 300:
        text = text[:300]
    return text or fallback


def _read_repo_version(repo_root: Path) -> str:
    version_path = repo_root / "VERSION"
    if version_path.is_file():
        version = version_path.read_text(encoding="utf-8", errors="replace").strip()
        if VERSION_RE.match(version):
            return version
    if getattr(sys, "frozen", False):
        return "0.1.0"
    raise HelperError("release_version_missing", "Repository VERSION file is missing or invalid.")


class Context:
    def __init__(self, repo_root: Path, policy_path: Path | None = None):
        self.repo_root = Path(repo_root).resolve()
        self.tools_dir = self.repo_root / "tools"
        if not (self.tools_dir / "deploy.py").is_file():
            raise HelperError("helper_repo_invalid", "The bundled Nactopus tools directory is missing.")
        self.deploy = self._load_module("deploy")
        self.make_pages = self._load_module("make_pages")
        self.fetch_deps = self._load_module("fetch_deps")
        self.policy_path = Path(policy_path) if policy_path else self.repo_root / "desktop" / "release" / "release-policy.json"
        self.policy: dict | None = None
        self.policy_error: HelperError | None = None
        self.verified_release_digest: str | None = None
        self.verified_release_info: dict | None = None
        try:
            self.policy = self._load_policy()
        except HelperError as exc:
            self.policy_error = exc

    def _load_module(self, name: str):
        path = self.tools_dir / (name + ".py")
        spec = importlib.util.spec_from_file_location("nactopus_helper_" + name, path)
        if spec is None or spec.loader is None:
            raise HelperError("helper_repo_invalid", f"Cannot load bundled tool {name}.")
        module = importlib.util.module_from_spec(spec)
        sys.modules[spec.name] = module
        spec.loader.exec_module(module)
        return module

    def require_policy(self) -> dict:
        if self.policy is None:
            err = self.policy_error or HelperError("release_policy_missing", "Release policy is missing.")
            raise err
        return self.policy

    def _load_policy(self) -> dict:
        if not self.policy_path.is_file():
            raise HelperError(
                "release_policy_missing",
                "No release policy is bundled with this build. Release signing and measured thresholds must be provisioned before installation.",
            )
        try:
            data = json.loads(self.policy_path.read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            raise HelperError("release_policy_invalid", f"Cannot read release policy: {_safe_message(exc, 'invalid JSON')}")
        if not isinstance(data, dict) or data.get("format") != "nactopus-installer-policy-v1":
            raise HelperError("release_policy_invalid", "Release policy has an unknown format.")
        expected_version = _read_repo_version(self.repo_root)
        if data.get("expected_version") != expected_version or data.get("expected_firmware") != SUPPORTED_FIRMWARE:
            raise HelperError("release_policy_invalid", f"Release policy does not target manager {expected_version} / firmware {SUPPORTED_FIRMWARE}.")
        if data.get("stock_md5") != self.deploy.STOCK_MD5:
            raise HelperError("release_policy_invalid", "Release policy stock guard does not match the supported stock page guard.")
        return data


# ---------------------------------------------------------------------------
# Framing
# ---------------------------------------------------------------------------

def read_exact(stream, count: int) -> bytes:
    chunks = []
    remaining = count
    while remaining > 0:
        chunk = stream.read(remaining)
        if not chunk:
            break
        chunks.append(chunk)
        remaining -= len(chunk)
    data = b"".join(chunks)
    if len(data) != count:
        raise EOFError
    return data


def read_frame(stream):
    header = read_exact(stream, 12)
    if header[:6] != MAGIC:
        raise HelperError("protocol_bad_magic", "Invalid helper pipe framing.")
    version = struct.unpack(">H", header[6:8])[0]
    if version != PROTOCOL_VERSION:
        raise HelperError("protocol_unsupported_version", f"Unsupported helper protocol version {version}.")
    length = struct.unpack(">I", header[8:12])[0]
    if length > MAX_FRAME_BYTES:
        raise HelperError("protocol_frame_too_large", "Helper frame exceeds the size limit.")
    body = read_exact(stream, length)
    try:
        frame = json.loads(body.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        raise HelperError("protocol_invalid_json", "Helper frame is not valid JSON.")
    if not isinstance(frame, dict) or frame.get("v") != PROTOCOL_VERSION:
        raise HelperError("protocol_version_mismatch", "Helper frame version does not match.")
    if not isinstance(frame.get("id"), int) or isinstance(frame.get("id"), bool):
        raise HelperError("protocol_invalid_id", "Helper frame id is invalid.")
    if not isinstance(frame.get("payload"), dict):
        raise HelperError("protocol_invalid_payload", "Helper frame payload is invalid.")
    return frame


def write_frame(stream, frame: dict):
    body = json.dumps(frame, ensure_ascii=True, separators=(",", ":")).encode("utf-8")
    if len(body) > MAX_FRAME_BYTES:
        body = json.dumps({
            "v": PROTOCOL_VERSION,
            "id": frame.get("id", 0),
            "payload": {"ok": False, "error": {"code": "protocol_response_too_large", "message": "Response exceeds the size limit.", "retryable": False}},
        }, separators=(",", ":")).encode("utf-8")
    stream.write(MAGIC + struct.pack(">H", PROTOCOL_VERSION) + struct.pack(">I", len(body)) + body)
    stream.flush()


# ---------------------------------------------------------------------------
# Validation helpers
# ---------------------------------------------------------------------------

def _require_dict(value) -> dict:
    if not isinstance(value, dict):
        raise HelperError("invalid_argument", "Expected an object.")
    return value


def _require_str(payload: dict, key: str, max_len: int = 4096) -> str:
    value = payload.get(key)
    if not isinstance(value, str) or len(value) > max_len or "\x00" in value:
        raise HelperError("invalid_argument", f"Field {key} is missing or invalid.")
    return value


def _optional_str(payload: dict, key: str, max_len: int = 4096) -> str | None:
    value = payload.get(key)
    if value is None:
        return None
    if not isinstance(value, str) or len(value) > max_len or "\x00" in value:
        raise HelperError("invalid_argument", f"Field {key} is invalid.")
    return value


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _require_run_id(payload: dict) -> str:
    run_id = _require_str(payload, "run_id", 64)
    if not RUN_ID_RE.match(run_id):
        raise HelperError("invalid_argument", "Invalid run id.")
    return run_id


# ---------------------------------------------------------------------------
# Endpoint validation (mirrors Rust endpoint.rs; never trust candidate input)
# ---------------------------------------------------------------------------

def _valid_scope(scope: str) -> bool:
    return bool(scope) and len(scope) <= 32 and scope[0] != "-" and all(c.isalnum() or c in "_-." for c in scope) and scope.isascii()


def validate_endpoint_host(host: str, port: int) -> tuple[str, int]:
    import ipaddress
    if not isinstance(host, str) or not host or len(host) > 80:
        raise HelperError("invalid_argument", "Invalid address.")
    if any(c.isspace() or ord(c) < 32 or c in ";'\"`$|&<>()\\@/?#*{}" for c in host) or host.startswith("-"):
        raise HelperError("invalid_argument", "Invalid address characters.")
    if not isinstance(port, int) or isinstance(port, bool) or port < 1 or port > 65535:
        raise HelperError("invalid_argument", "Invalid port.")
    scope = None
    addr_part = host
    if host.startswith("[") and host.endswith("]"):
        addr_part = host[1:-1]
    if "%" in addr_part:
        addr_part, scope = addr_part.split("%", 1)
        if not _valid_scope(scope) or "%" in scope:
            raise HelperError("invalid_argument", "Invalid IPv6 scope.")
    try:
        ip = ipaddress.ip_address(addr_part)
    except ValueError:
        raise HelperError("invalid_argument", "Address must be a literal IP.")
    if ip.version == 4:
        if scope is not None:
            raise HelperError("invalid_argument", "IPv4 address cannot carry a scope.")
        if ip.is_loopback or ip.is_multicast or ip.is_unspecified or ip.is_reserved or str(ip) == "255.255.255.255":
            raise HelperError("invalid_argument", "Address is not a private unicast target.")
        if not (ip.is_private or ip.is_link_local):
            raise HelperError("invalid_argument", "Address is not private or link-local.")
        return str(ip), port
    if ip.is_loopback or ip.is_multicast or ip.is_unspecified or ip.ipv4_mapped is not None:
        raise HelperError("invalid_argument", "Address is not a private unicast target.")
    if ip.is_link_local and scope is None:
        raise HelperError("invalid_argument", "Link-local IPv6 needs an interface scope.")
    if not (ip.is_private or ip.is_link_local):
        raise HelperError("invalid_argument", "Address is not private or link-local.")
    normalized = str(ip) + (f"%{scope}" if scope else "")
    return normalized, port


# ---------------------------------------------------------------------------
# Release verification
# ---------------------------------------------------------------------------

RELEASE_FILES = (
    "VERSION",
    "system/install.sh",
    "system/uninstall.sh",
    "system/overlay.sh",
    "system/nactopus-rescue.sh",
    "tools/deploy.py",
    "tools/make_pages.py",
    "tools/fetch_deps.py",
    "daemon/nactopusd.sh",
    "daemon/nactopus-pkg.sh",
    "daemon/sources.sh",
    "daemon/resolve.jq",
    "ui/NactopusApp.qml",
    "ui/MyApps.qml",
    "ui/AppHost.qml",
    "etc/sources.json",
    "deps/bin/curl",
    "deps/bin/jq",
    "deps/etc/ca-bundle.crt",
)


def _inventory_digest(ctx: Context) -> tuple[str, int]:
    files = []
    for rel in RELEASE_FILES:
        path = ctx.repo_root / rel
        if not path.is_file():
            raise HelperError("release_inventory_missing", f"Required release file is missing: {rel}", True)
        files.append(rel)
    for sub in ("system", "daemon", "ui", "etc/keys", "etc"):
        base = ctx.repo_root / sub
        if base.is_dir():
            for path in sorted(base.rglob("*")):
                if path.is_file() and path.name != ".DS_Store" and "__pycache__" not in path.parts and path.suffix != ".pyc":
                    rel = path.relative_to(ctx.repo_root).as_posix()
                    if rel not in files and (sub != "etc" or rel in ("etc/nactopus.conf", "etc/sources.json") or rel.startswith("etc/keys/") or rel == "etc/ca-bundle.crt"):
                        files.append(rel)
    files = sorted(set(files))
    h = hashlib.sha256()
    for rel in files:
        path = ctx.repo_root / rel
        if path.is_symlink() or not path.is_file():
            raise HelperError("release_inventory_invalid", f"Release file is not a regular file: {rel}")
        h.update(rel.encode("utf-8") + b"\0" + _sha256_file(path).encode("ascii") + b"\n")
    return h.hexdigest(), len(files)


def _verify_inventory_file(ctx: Context, digest: str) -> tuple[str, int, bool]:
    inventory_path = ctx.repo_root / "desktop" / "release" / "inventory.sha256"
    if ctx.policy_path:
        alt = ctx.policy_path.parent / "inventory.sha256"
        if alt.is_file():
            inventory_path = alt
    if not inventory_path.is_file():
        return digest, 0, False
    checked = 0
    for line in inventory_path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = line.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) != 2 or not SHA256_RE.match(parts[0]):
            raise HelperError("release_inventory_invalid", "Release inventory contains an invalid line.")
        expected, rel = parts[0], parts[1].lstrip("*")
        if rel.startswith("/") or ".." in Path(rel).parts:
            raise HelperError("release_inventory_invalid", "Release inventory contains an unsafe path.")
        path = ctx.repo_root / rel
        if not path.is_file() or path.is_symlink():
            raise HelperError("release_inventory_mismatch", f"Release inventory file is missing: {rel}")
        if _sha256_file(path) != expected:
            raise HelperError("release_inventory_mismatch", f"Release inventory mismatch: {rel}")
        checked += 1
    return digest, checked, True


def _openssl_pubkey_fingerprint(pub_pem: str) -> str:
    proc = subprocess.run(
        ["openssl", "pkey", "-pubin", "-outform", "DER"],
        input=pub_pem.encode("utf-8"),
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        timeout=15,
    )
    if proc.returncode != 0 or not proc.stdout:
        raise HelperError("release_key_invalid", "Pinned release public key cannot be parsed.")
    return _sha256_bytes(proc.stdout)


def _verify_release_signature(ctx: Context, policy: dict) -> dict:
    policy_pem = policy.get("pinned_signing_pubkey_pem")
    if not isinstance(policy_pem, str) or "BEGIN PUBLIC KEY" not in policy_pem:
        raise HelperError(
            "release_signing_unconfigured",
            "No pinned release signing key is provisioned in this build. A signed release manifest and independently pinned public key are required before installation.",
        )
    release_dir = ctx.repo_root / "desktop" / "release"
    if policy.get("release_dir"):
        candidate = Path(str(policy["release_dir"]))
        release_dir = candidate if candidate.is_absolute() else (ctx.policy_path.parent / candidate)
    manifest_path = release_dir / "nactopus-release.json"
    sig_path = release_dir / "nactopus-release.json.sig"
    archive_path = release_dir / "nactopus-release.tar.gz"
    if not archive_path.is_file():
        archive_path = release_dir / f"nactopus-update-{policy.get('expected_version', '')}.tar.gz"
    if not manifest_path.is_file() or not sig_path.is_file():
        raise HelperError(
            "release_manifest_missing",
            "No signed release manifest (nactopus-release.json plus detached .sig) is bundled with this build.",
        )
    if manifest_path.stat().st_size > 256 * 1024:
        raise HelperError("release_manifest_invalid", "Release manifest is too large.")
    manifest_bytes = manifest_path.read_bytes()
    sig_bytes = sig_path.read_bytes()
    if not sig_bytes or len(sig_bytes) > 16 * 1024:
        raise HelperError("release_signature_invalid", "Release signature file is invalid.")
    fingerprint = _openssl_pubkey_fingerprint(policy_pem)
    with tempfile.TemporaryDirectory(prefix="nactopus-verify-") as tmp:
        os.chmod(tmp, 0o700)
        pub_path = Path(tmp) / "pinned.pem"
        sig_tmp = Path(tmp) / "sig.bin"
        pub_path.write_text(policy_pem, encoding="utf-8")
        pub_path.chmod(0o600)
        sig_tmp.write_bytes(sig_bytes)
        try:
            proc = subprocess.run(
                ["openssl", "dgst", "-sha256", "-verify", str(pub_path), "-signature", str(sig_tmp), str(manifest_path)],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                timeout=20,
            )
        except OSError:
            raise HelperError("release_verify_unavailable", "OpenSSL is required to verify the release signature.")
        if proc.returncode != 0:
            raise HelperError("release_signature_invalid", "Release manifest signature verification failed.")
    try:
        manifest = json.loads(manifest_bytes.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        raise HelperError("release_manifest_invalid", "Release manifest is not valid JSON.")
    if not isinstance(manifest, dict):
        raise HelperError("release_manifest_invalid", "Release manifest is not an object.")
    if manifest.get("version") != policy.get("expected_version"):
        raise HelperError("release_version_mismatch", "Release manifest version does not match the policy.")
    firmware = manifest.get("firmware")
    if not isinstance(firmware, list) or policy.get("expected_firmware") not in firmware:
        raise HelperError("release_firmware_mismatch", "Release manifest does not support firmware 44.07.33.32.")
    if not archive_path.is_file() or archive_path.is_symlink():
        raise HelperError("release_archive_missing", "A regular manager archive is required alongside the signed manifest.")
    expected_sha = manifest.get("sha256")
    if not isinstance(expected_sha, str) or not SHA256_RE.match(expected_sha):
        raise HelperError("release_manifest_invalid", "Release manifest lacks a valid archive digest.")
    if _sha256_file(archive_path) != expected_sha:
        raise HelperError("release_archive_mismatch", "Release archive digest does not match the signed manifest.")
    return {"signed": True, "signer": f"RSA pinned key {fingerprint}", "manifest_version": manifest.get("version")}


def op_verify_release(ctx: Context, payload: dict) -> dict:
    ctx.verified_release_digest = None
    ctx.verified_release_info = None
    policy = ctx.require_policy()
    version_path = ctx.repo_root / "VERSION"
    if not version_path.is_file():
        raise HelperError("release_inventory_missing", "VERSION file is missing.")
    version = version_path.read_text(encoding="utf-8", errors="replace").strip()
    if version != policy.get("expected_version"):
        raise HelperError("release_version_mismatch", "Local VERSION does not match the release policy.")
    for rel in RELEASE_FILES:
        if not (ctx.repo_root / rel).is_file():
            raise HelperError("release_inventory_missing", f"Required release file is missing: {rel}", True)
    # Verify target runtime dependencies using the existing verified ELF parser.
    try:
        ctx.fetch_deps.verify_jq_elf((ctx.repo_root / "deps/bin/jq").read_bytes(), "jq")
        ctx.fetch_deps.verify_static_arm_elf((ctx.repo_root / "deps/bin/curl").read_bytes(), "curl")
    except Exception as exc:
        raise HelperError("release_deps_invalid", f"Bundled ARMv7 runtime dependency failed verification: {_safe_message(exc, 'invalid ELF')}")
    ca = (ctx.repo_root / "deps/etc/ca-bundle.crt").read_bytes()
    if b"-----BEGIN CERTIFICATE-----" not in ca or len(ca) < 100:
        raise HelperError("release_deps_invalid", "Bundled CA certificate bundle is invalid.")
    install_sh = (ctx.repo_root / "system/install.sh").read_text(encoding="utf-8", errors="replace")
    if "--reinstall" not in install_sh or "--no-reboot" not in install_sh:
        raise HelperError("release_install_script_invalid", "system/install.sh does not support --reinstall and --no-reboot.")
    digest, file_count = _inventory_digest(ctx)
    digest, inventory_checked, inventory_verified = _verify_inventory_file(ctx, digest)
    # Custom source builds opt in explicitly. Never fall back after a signature failure.
    custom = policy.get("custom_build") is True and policy.get("pinned_signing_pubkey_pem") is None
    sig = {"signed": False, "signer": "Local custom build"} if custom else _verify_release_signature(ctx, policy)
    stock_sha256 = policy.get("stock_sha256")
    checks = [
        {
            "id": "release_signature",
            "title": "Signed release manifest",
            "status": "pass",
            "mandatory": True,
            "observed": sig["signer"],
            "expected": "Detached RSA SHA-256 signature from independently pinned public key",
            "detail": "Signed manifest signature and version/firmware fields verified.",
        },
        {
            "id": "release_inventory",
            "title": "Local release inventory",
            "status": "pass",
            "mandatory": True,
            "observed": f"{file_count} files, digest {digest[:16]}…" + (f", {inventory_checked} pinned hashes" if inventory_verified else ", computed locally"),
            "expected": "Regular files only; inventory and pinned hashes match",
            "detail": "Inventory verified before Find is enabled.",
        },
        {
            "id": "release_deps",
            "title": "Bundled ARMv7 runtime dependencies",
            "status": "pass",
            "mandatory": True,
            "observed": "curl, jq and CA bundle verified",
            "expected": "Static ARMv7 ELF with verified CA bundle; no downloads",
            "detail": "Existing fetch_deps ELF checks passed.",
        },
        {
            "id": "release_install",
            "title": "Target install script",
            "status": "pass",
            "mandatory": True,
            "observed": "supports --reinstall and --no-reboot",
            "expected": "Reviewed system/install.sh with explicit flags",
            "detail": "The same install.sh is bundled for target use.",
        },
        {
            "id": "release_stock_digest",
            "title": "Release-approved stock SHA-256",
            "status": "pass" if isinstance(stock_sha256, str) and SHA256_RE.match(stock_sha256) else "unknown",
            "mandatory": True,
            "observed": "configured" if isinstance(stock_sha256, str) and SHA256_RE.match(stock_sha256) else "not provisioned in release policy",
            "expected": "64 lowercase hex digest approved for firmware 44.07.33.32 stock page",
            "detail": "The legacy MD5 guard alone does not authorize stock; a release-approved SHA-256 is also required at bundle time.",
        },
    ]
    if custom:
        checks.pop(0)  # No signature claim for a locally built package.
    if checks[-1]["status"] != "pass":
        raise HelperError(
            "release_stock_digest_unconfigured",
            "The release policy has no approved SHA-256 digest for the firmware 44.07.33.32 stock page. Installation is blocked until the release owner provisions it.",
        )
    info = {
        "version": version,
        "firmware": SUPPORTED_FIRMWARE,
        "wave": SUPPORTED_WAVE,
        "digest": digest,
        "signed": sig["signed"],
        "signer": sig["signer"],
        "files": file_count,
        "checks": checks,
    }
    ctx.verified_release_digest = digest
    ctx.verified_release_info = info
    return {"release": info}


# ---------------------------------------------------------------------------
# Remote scripts (fixed templates; validated parameters only)
# ---------------------------------------------------------------------------

def _sh_quote(value: str) -> str:
    return shlex.quote(value)


def _emit_helper_functions() -> str:
    return r'''
emit() { printf '%s=%s\n' "$1" "$(printf '%s' "${2:-}" | tr -d '\r\n')"; }
sha_file() {
    if command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 "$1" 2>/dev/null | sed 's/^.*= //'
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" 2>/dev/null | awk '{print $1}'
    else
        printf ''
    fi
}
sha_stdin() {
    if command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 2>/dev/null | sed 's/^.*= //'
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum 2>/dev/null | awk '{print $1}'
    else
        printf ''
    fi
}
state_digest() {
    if [ ! -d /opt/nactopus ] || [ -L /opt/nactopus ]; then
        printf ''
        return 0
    fi
    (
        cd /opt/nactopus 2>/dev/null || exit 1
        find etc/sources.json etc/keys etc/nactopus.conf packages config state -type f 2>/dev/null | LC_ALL=C sort | while IFS= read -r _f; do
            _h=$(sha_file "$_f")
            printf '%s\t%s\n' "$_f" "$_h"
        done
    ) | sha_stdin
}
'''


def build_inspect_script(ctx: Context) -> str:
    policy = ctx.policy or {}
    deploy = ctx.deploy
    marker = policy.get("open_my_nac_marker")
    marker_js = ""
    if isinstance(marker, dict) and isinstance(marker.get("path"), str) and isinstance(marker.get("content"), str):
        mpath = marker["path"]
        mcontent = marker["content"]
        if mpath.startswith("/") and ".." not in Path(mpath).parts and len(mpath) < 200 and len(mcontent) < 200:
            marker_js = f'''
_marker_ok=no
if [ -r {_sh_quote(mpath)} ] && [ "$(cat {_sh_quote(mpath)} 2>/dev/null | tr -d '\\r\\n')" = {_sh_quote(mcontent)} ]; then _marker_ok=yes; fi
emit open_my_nac "$_marker_ok"
'''
    script = r'''set -u
''' + _emit_helper_functions() + f'''
STOCK_PATH={_sh_quote(deploy.STOCK_REMOTE)}
RESCUE_PATH={_sh_quote(deploy.RESCUE_SCRIPT)}
emit uid "$(id -u 2>/dev/null || printf unknown)"
emit user "$(id -un 2>/dev/null || printf unknown)"
if [ -r /proc/sys/kernel/random/boot_id ]; then
    emit boot_id "$(head -n1 /proc/sys/kernel/random/boot_id 2>/dev/null)"
else
    emit boot_id ""
fi
ver=""
if [ -r /opt/nactopus/VERSION ]; then ver=$(head -n1 /opt/nactopus/VERSION 2>/dev/null | tr -d '\\r'); fi
emit managed_version "$ver"
inst=absent
if [ -e /opt/nactopus ] || [ -L /opt/nactopus ]; then inst=present; fi
emit install_dir "$inst"
symlink=no
if [ -L /opt/nactopus ]; then symlink=yes; fi
emit install_dir_symlink "$symlink"
vfile="${{NACTOPUS_FIRMWARE_FILE:-/etc/nactopus-firmware-version}}"
fw=""
if [ -r "$vfile" ]; then fw=$(head -n1 "$vfile" 2>/dev/null | tr -d '\\r'); fi
emit firmware_file "$fw"
bid=""
if [ -r /etc/os-release ]; then
    bid=$(sed -n 's/^BUILD_ID=//p' /etc/os-release 2>/dev/null | head -n1 | tr -d '\\r')
    case $bid in
        \\"*\\") bid=${{bid#\\"}}; bid=${{bid%\\"}} ;;
        \\'*\\') bid=${{bid#\\'}}; bid=${{bid%\\'}} ;;
    esac
fi
emit build_id "$bid"
hw=""
if [ -r /opt/nactopus/hardware ]; then hw=$(head -n1 /opt/nactopus/hardware 2>/dev/null | tr -d '\\r'); fi
emit hardware "$hw"
wave=""
if [ -r /opt/nactopus/wave ]; then wave=$(head -n1 /opt/nactopus/wave 2>/dev/null | tr -d '\\r'); fi
emit wave "$wave"
root_opts=$(awk '$2=="/" {{print $4; exit}}' /proc/mounts 2>/dev/null || true)
emit root_mount "$root_opts"
ov=no
if grep -q ' /mnt/mmc_ovip/media/datastore/ui/HMIApplications/.*INTERNET_0006SkinLogic.qml ' /proc/mounts 2>/dev/null; then ov=yes; fi
emit overlay_mounted "$ov"
if [ -r "$STOCK_PATH" ]; then
    emit stock_present yes
    emit stock_md5 "$(md5sum "$STOCK_PATH" 2>/dev/null | awk '{{print $1}}')"
    emit stock_sha256 "$(sha_file "$STOCK_PATH")"
else
    emit stock_present no
    emit stock_md5 ""
    emit stock_sha256 ""
fi
emit arch "$(uname -m 2>/dev/null || printf unknown)"
loader=no
if [ -e /lib/ld-linux-armhf.so.3 ] || [ -e /lib/ld-linux.so.3 ]; then loader=yes; fi
emit loader_armhf "$loader"
sysd=no
if [ -d /etc/systemd/system ]; then sysd=yes; fi
emit systemd_dir "$sysd"
target=no
for t in /etc/systemd/system/oip-cpi-mandatory.target /lib/systemd/system/oip-cpi-mandatory.target /usr/lib/systemd/system/oip-cpi-mandatory.target; do
    if [ -f "$t" ]; then target=yes; fi
done
emit systemd_target "$target"
for u in nactopusd nactopus-guard nactopus-overlay nactopus-rescue-watch nactopus-rescue; do
    st=$(systemctl is-active "$u.service" 2>/dev/null | head -n1 | tr -d '\\r' || true)
    en=$(systemctl is-enabled "$u.service" 2>/dev/null | head -n1 | tr -d '\\r' || true)
    lk=no
    [ -L "/etc/systemd/system/oip-cpi-mandatory.target.wants/$u.service" ] && lk=yes
    fl=no
    [ -f "/etc/systemd/system/$u.service" ] && fl=yes
    emit "unit_$u" "active=${{st:-unknown}};enabled=${{en:-unknown}};link=$lk;file=$fl"
done
foreign=""
for f in /etc/systemd/system/nactopus*.service /etc/systemd/system/oip-cpi-mandatory.target.wants/nactopus*.service; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    base=${{f##*/}}
    name=${{base%.service}}
    case " nactopus-rescue nactopus-rescue-watch nactopus-overlay nactopusd nactopus-guard " in
        *" $name "*) ;;
        *) foreign="$foreign $base" ;;
    esac
done
for u in nactopusd nactopus-guard nactopus-overlay nactopus-rescue-watch nactopus-rescue; do
    l="/etc/systemd/system/oip-cpi-mandatory.target.wants/$u.service"
    if [ -L "$l" ]; then
        t=$(readlink "$l" 2>/dev/null || true)
        if [ "$t" != "/etc/systemd/system/$u.service" ]; then foreign="$foreign $u-wrong-link"; fi
    fi
done
emit foreign_units "$foreign"
missing=""
for tool in sh awk sed grep cat cp chmod ln mkdir rm mv sync md5sum tar gzip mount umount systemctl cut tr head readlink find touch df du; do
    command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
done
emit missing_tools "$missing"
signing=no
sign_detail=""
ossl=$(command -v openssl 2>/dev/null || true)
if [ -n "$ossl" ]; then
    pd="/tmp/nactopus-probe-$$"
    if (umask 077 && mkdir "$pd") 2>/dev/null; then
        if "$ossl" genrsa -out "$pd/k.pem" 3072 >/dev/null 2>&1 &&
           "$ossl" rsa -in "$pd/k.pem" -pubout -out "$pd/pub.pem" >/dev/null 2>&1 &&
           printf 'Nactopus probe' > "$pd/data" &&
           "$ossl" dgst -sha256 -sign "$pd/k.pem" -out "$pd/sig" "$pd/data" >/dev/null 2>&1 &&
           "$ossl" dgst -sha256 -verify "$pd/pub.pem" -signature "$pd/sig" "$pd/data" >/dev/null 2>&1; then
            printf 'Tampered probe' > "$pd/data2"
            if "$ossl" dgst -sha256 -verify "$pd/pub.pem" -signature "$pd/sig" "$pd/data2" >/dev/null 2>&1; then
                sign_detail="negative verification vector was accepted"
            else
                signing=yes
                sign_detail=$("$ossl" version 2>/dev/null | head -n1)
            fi
        else
            sign_detail="signing or verification failed"
        fi
        rm -rf "$pd"
    fi
fi
emit signing_capable "$signing"
emit signing_detail "$sign_detail"
mem_total=$(awk '/^MemTotal:/ {{print $2}}' /proc/meminfo 2>/dev/null || printf 0)
mem_avail=$(awk '/^MemAvailable:/ {{print $2}}' /proc/meminfo 2>/dev/null || printf 0)
emit mem_total_kb "${{mem_total:-0}}"
emit mem_available_kb "${{mem_avail:-0}}"
tmpfree=$(df -Pk /tmp 2>/dev/null | awk 'NR==2 {{print $4}}' | tr -d ' ' || true)
optfree=$(df -Pk /opt 2>/dev/null | awk 'NR==2 {{print $4}}' | tr -d ' ' || true)
emit tmp_free_kb "${{tmpfree:-0}}"
emit opt_free_kb "${{optfree:-0}}"
emit state_digest "$(state_digest)"
tx=no
[ -e /opt/nactopus/state/transaction-in-progress ] && tx=yes
emit tx_marker "$tx"
journal=no
[ -e /opt/nactopus/.nactopus-reinstall-journal ] || [ -L /opt/nactopus/.nactopus-reinstall-journal ] && journal=yes
emit reinstall_journal "$journal"
broken=no
[ -e /tmp/nactopus/broken ] && broken=yes
emit broken_marker "$broken"
desktop_op=no
[ -e /tmp/nactopus-desktop-op.json ] || [ -L /tmp/nactopus-desktop-op.json ] && desktop_op=yes
emit desktop_op_marker "$desktop_op"
keys_symlink=no
[ -L /opt/nactopus/etc/keys ] && keys_symlink=yes
emit keys_symlink "$keys_symlink"
state_valid=no
if [ -s /tmp/nactopus/state.json ]; then
    if [ -x /opt/nactopus/bin/jq ] && /opt/nactopus/bin/jq -e . /tmp/nactopus/state.json >/dev/null 2>&1; then state_valid=yes; fi
    if [ -z "$(command -v /opt/nactopus/bin/jq 2>/dev/null)" ] && grep -q '{{' /tmp/nactopus/state.json 2>/dev/null; then :; fi
fi
emit state_valid "$state_valid"
rescue_avail=no
bootcount=""
od=""
td=""
if [ -f "$RESCUE_PATH" ]; then
    rescue_avail=yes
    rout=$(sh "$RESCUE_PATH" status 2>/dev/null || true)
    bootcount=$(printf '%s\\n' "$rout" | sed -n 's/^boot-count: //p' | head -n1)
    od=$(printf '%s\\n' "$rout" | sed -n 's/^overlay-disabled: //p' | head -n1)
    td=$(printf '%s\\n' "$rout" | sed -n 's/^tweaks-disabled: //p' | head -n1)
fi
emit rescue_available "$rescue_avail"
emit rescue_boot_count "$bootcount"
emit rescue_overlay_disabled "$od"
emit rescue_tweaks_disabled "$td"
emit open_my_nac unknown
''' + marker_js
    script = script.replace("{{", "{").replace("}}", "}")
    return script


def build_fetch_stock_script(ctx: Context) -> str:
    return "set -eu\ncat " + _sh_quote(ctx.deploy.STOCK_REMOTE) + "\n"


def build_backup_script(ctx: Context, payload: dict) -> str:
    run_id = _require_run_id(payload)
    expected_state = _require_str(payload, "expected_state_digest", 64)
    if not SHA256_RE.match(expected_state):
        raise HelperError("invalid_argument", "Invalid expected state digest.")
    return f'''set -eu
umask 077
RUN={_sh_quote(run_id)}
EXPECTED_STATE={_sh_quote(expected_state)}
LOCK=/tmp/nactopus-desktop.lock
BASE=/tmp/nactopus-desktop-run-$RUN
{_emit_helper_functions()}
if [ "$(id -u)" != 0 ]; then exit 42; fi
if ! mkdir "$LOCK" 2>/dev/null; then exit 40; fi
printf '%s\\n' "$RUN" > "$LOCK/owner"
cleanup() {{
    if [ -f "$LOCK/owner" ] && [ "$(cat "$LOCK/owner" 2>/dev/null || true)" = "$RUN" ]; then
        rm -rf "$LOCK"
    fi
    rm -rf "$BASE"
}}
trap cleanup EXIT HUP INT TERM
if [ -e /tmp/nactopus-desktop-op.json ]; then exit 43; fi
if [ ! -d /opt/nactopus ] || [ -L /opt/nactopus ]; then exit 52; fi
now=$(state_digest)
if [ "$now" != "$EXPECTED_STATE" ]; then exit 51; fi
cd /opt/nactopus
paths=""
for p in etc/sources.json etc/keys etc/nactopus.conf packages config state; do
    if [ -e "$p" ] || [ -L "$p" ]; then paths="$paths $p"; fi
done
if [ -z "$paths" ]; then exit 57; fi
# shellcheck disable=SC2086
tar -cf - $paths
'''


def build_install_scripts(ctx: Context, payload: dict) -> dict:
    run_id = _require_run_id(payload)
    expected_sha = _require_str(payload, "bundle_sha256", 64)
    stock_sha = _require_str(payload, "stock_sha256", 64)
    stock_md5 = _require_str(payload, "stock_md5", 32)
    version = _require_str(payload, "expected_version", 32)
    mode = _require_str(payload, "mode", 16)
    tile = _require_str(payload, "tile", 16)
    state_digest = _optional_str(payload, "expected_state_digest", 64)
    if not SHA256_RE.match(expected_sha) or not SHA256_RE.match(stock_sha):
        raise HelperError("invalid_argument", "Invalid bundle or stock digest.")
    if not re.match(r"^[0-9a-f]{32}\Z", stock_md5):
        raise HelperError("invalid_argument", "Invalid stock MD5.")
    if not VERSION_RE.match(version):
        raise HelperError("invalid_argument", "Invalid expected version.")
    if mode not in ("fresh", "reinstall") or tile not in TILE_CHOICES:
        raise HelperError("invalid_argument", "Invalid install mode or placement.")
    if mode == "reinstall":
        if not state_digest or not SHA256_RE.match(state_digest):
            raise HelperError("invalid_argument", "Reinstall needs the verified state digest.")
        reinstall_flag=" --reinstall"
    else:
        state_digest = ""
        reinstall_flag=""
    stock_path = ctx.deploy.STOCK_REMOTE
    common = f'''
RUN={_sh_quote(run_id)}
EXPECTED_SHA={_sh_quote(expected_sha)}
STOCK_SHA={_sh_quote(stock_sha)}
STOCK_MD5={_sh_quote(stock_md5)}
EXPECTED_VERSION={_sh_quote(version)}
MODE={_sh_quote(mode)}
EXPECTED_STATE={_sh_quote(state_digest or "-")}
REINSTALL_FLAG={_sh_quote(reinstall_flag)}
BASE=/tmp/nactopus-install-$RUN
LOCK=/tmp/nactopus-desktop.lock
MARKER=/tmp/nactopus-desktop-op.json
STOCK_PATH={_sh_quote(stock_path)}
{_emit_helper_functions()}
'''
    stage = f'''set -eu
umask 077
{common}
ok=0
cleanup() {{
    if [ "$ok" != 1 ]; then rm -rf "$BASE"; fi
}}
trap cleanup EXIT HUP INT TERM
if [ "$(id -u)" != 0 ]; then exit 42; fi
if [ -e "$BASE" ] || [ -L "$BASE" ]; then exit 58; fi
if ! mkdir -m 700 "$BASE" 2>/dev/null; then exit 58; fi
printf 'NACTOPUS_DESKTOP_PHASE=transfer\n'
cat > "$BASE/bundle.tar.gz"
got=$(sha_file "$BASE/bundle.tar.gz")
if [ "$got" != "$EXPECTED_SHA" ]; then exit 44; fi
printf 'NACTOPUS_DESKTOP_PHASE=validate\n'
mkdir "$BASE/x"
if ! tar -xzf "$BASE/bundle.tar.gz" -C "$BASE/x" 2>/dev/null; then exit 45; fi
if find "$BASE/x" -type l 2>/dev/null | grep -q .; then exit 47; fi
if find "$BASE/x" ! -type f ! -type d 2>/dev/null | grep -q .; then exit 47; fi
if ! (cd "$BASE/x" && md5sum -c files.md5 >/dev/null 2>&1); then exit 46; fi
rm -rf "$BASE/x"
ok=1
printf 'NACTOPUS_DESKTOP_STAGE=ok\n'
exit 0
'''
    commit = f'''set -eu
umask 077
{common}
cleanup() {{
    if [ -f "$LOCK/owner" ] && [ "$(cat "$LOCK/owner" 2>/dev/null || true)" = "$RUN" ]; then
        rm -rf "$LOCK"
    fi
    rm -rf "$BASE"
}}
if [ "$(id -u)" != 0 ]; then exit 42; fi
if ! mkdir "$LOCK" 2>/dev/null; then exit 40; fi
printf '%s\n' "$RUN" > "$LOCK/owner"
trap cleanup EXIT HUP INT TERM
if [ -e "$MARKER" ] || [ -L "$MARKER" ]; then exit 43; fi
if [ ! -d "$BASE" ] || [ -L "$BASE" ] || [ ! -f "$BASE/bundle.tar.gz" ] || [ -L "$BASE/bundle.tar.gz" ]; then exit 58; fi
got=$(sha_file "$BASE/bundle.tar.gz")
if [ "$got" != "$EXPECTED_SHA" ]; then exit 44; fi
mkdir "$BASE/x"
if ! tar -xzf "$BASE/bundle.tar.gz" -C "$BASE/x" 2>/dev/null; then exit 45; fi
if find "$BASE/x" -type l 2>/dev/null | grep -q .; then exit 47; fi
if find "$BASE/x" ! -type f ! -type d 2>/dev/null | grep -q .; then exit 47; fi
if ! (cd "$BASE/x" && md5sum -c files.md5 >/dev/null 2>&1); then exit 46; fi
if [ ! -f "$STOCK_PATH" ] || [ -L "$STOCK_PATH" ]; then exit 48; fi
smd5=$(md5sum "$STOCK_PATH" 2>/dev/null | awk '{{print $1}}')
if [ "$smd5" != "$STOCK_MD5" ]; then exit 49; fi
ssha=$(sha_file "$STOCK_PATH")
if [ "$ssha" != "$STOCK_SHA" ]; then exit 50; fi
if [ "$MODE" = "reinstall" ]; then
    if [ ! -d /opt/nactopus ] || [ -L /opt/nactopus ]; then exit 52; fi
    now=$(state_digest)
    if [ "$now" != "$EXPECTED_STATE" ]; then exit 51; fi
else
    if [ -e /opt/nactopus ] || [ -L /opt/nactopus ]; then exit 53; fi
fi
if ! printf '{{"run":"%s","phase":"commit","version":"%s"}}\n' "$RUN" "$EXPECTED_VERSION" > "$MARKER.tmp"; then exit 59; fi
sync
if ! mv -f "$MARKER.tmp" "$MARKER"; then exit 59; fi
sync
printf 'NACTOPUS_DESKTOP_PHASE=commit\n'
set +e
# shellcheck disable=SC2086
sh "$BASE/x/system/install.sh" --no-reboot $REINSTALL_FLAG
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
    printf 'NACTOPUS_DESKTOP_PHASE=commit_failed\n'
    exit 54
fi
printf 'NACTOPUS_DESKTOP_PHASE=inspect\n'
iver=""
if [ -r /opt/nactopus/VERSION ]; then iver=$(head -n1 /opt/nactopus/VERSION 2>/dev/null | tr -d '\r'); fi
if [ "$iver" != "$EXPECTED_VERSION" ]; then exit 55; fi
if [ -e /opt/nactopus/.nactopus-reinstall-journal ] || [ -L /opt/nactopus/.nactopus-reinstall-journal ]; then exit 56; fi
sync
printf 'NACTOPUS_DESKTOP_COMMIT=ok\n'
exit 0
'''
    return {"stage_script": stage, "commit_script": commit}


def build_finalize_script(payload: dict) -> str:
    run_id = _require_run_id(payload)
    version = _require_str(payload, "expected_version", 32)
    if not VERSION_RE.match(version):
        raise HelperError("invalid_argument", "Invalid expected version.")
    return f'''set -eu
umask 077
RUN={_sh_quote(run_id)}
EXPECTED_VERSION={_sh_quote(version)}
MARKER=/tmp/nactopus-desktop-op.json
LOCK=/tmp/nactopus-desktop.lock
if [ "$(id -u)" != 0 ]; then exit 42; fi
if ! mkdir "$LOCK" 2>/dev/null; then exit 40; fi
printf '%s\\n' "$RUN" > "$LOCK/owner"
cleanup() {{
    if [ -f "$LOCK/owner" ] && [ "$(cat "$LOCK/owner" 2>/dev/null || true)" = "$RUN" ]; then
        rm -rf "$LOCK"
    fi
}}
trap cleanup EXIT HUP INT TERM
iver=""
if [ -r /opt/nactopus/VERSION ]; then iver=$(head -n1 /opt/nactopus/VERSION 2>/dev/null | tr -d '\\r'); fi
if [ "$iver" != "$EXPECTED_VERSION" ]; then exit 55; fi
if [ -e /opt/nactopus/.nactopus-reinstall-journal ] || [ -L /opt/nactopus/.nactopus-reinstall-journal ]; then exit 56; fi
if [ ! -f "$MARKER" ] || [ -L "$MARKER" ]; then exit 58; fi
rm -f "$MARKER"
sync
printf 'NACTOPUS_DESKTOP_FINALIZE=ok\\n'
exit 0
'''


def build_cleanup_run_script(payload: dict) -> str:
    run_id = _require_run_id(payload)
    return f"set -eu\nBASE=/tmp/nactopus-install-{run_id}\nif [ -d \"$BASE\" ] && [ ! -L \"$BASE\" ]; then rm -rf \"$BASE\"; fi\n"


def build_readonly_script(ctx: Context) -> str:
    # Inspect script is already read-only; used for outcome inspection and diagnostics.
    return build_inspect_script(ctx)


def op_remote_script(ctx: Context, payload: dict) -> dict:
    name = _require_str(payload, "name", 32)
    if name == "inspect" or name == "diagnostics":
        return {"script": build_inspect_script(ctx)}
    if name == "fetch_stock":
        return {"script": build_fetch_stock_script(ctx)}
    if name == "backup":
        return {"script": build_backup_script(ctx, _require_dict(payload.get("params")))}
    if name == "install":
        return build_install_scripts(ctx, _require_dict(payload.get("params")))
    if name == "cleanup_run":
        return {"script": build_cleanup_run_script(_require_dict(payload.get("params")))}
    if name == "finalize_install":
        return {"script": build_finalize_script(_require_dict(payload.get("params")))}
    raise HelperError("unknown_script", "Unknown remote script name.")


# ---------------------------------------------------------------------------
# Bundle preparation using existing tools
# ---------------------------------------------------------------------------

def op_prepare_bundle(ctx: Context, payload: dict) -> dict:
    policy = ctx.require_policy()
    release_digest = _require_str(payload, "release_digest", 64)
    if not SHA256_RE.match(release_digest):
        raise HelperError("invalid_argument", "Invalid release digest.")
    if ctx.verified_release_digest is None or release_digest != ctx.verified_release_digest:
        raise HelperError("release_not_verified", "The local release must be verified before building a bundle.", True)
    stock_path = Path(_require_str(payload, "stock_path", 1024))
    out_path = Path(_require_str(payload, "out_path", 1024))
    tile = _require_str(payload, "tile", 16)
    if tile not in TILE_CHOICES:
        raise HelperError("invalid_argument", "Invalid placement.")
    if not stock_path.is_absolute() or not out_path.is_absolute():
        raise HelperError("invalid_argument", "Bundle paths must be absolute.")
    if not stock_path.is_file():
        raise HelperError("stock_missing", "Fetched stock page file is missing.")
    data = stock_path.read_bytes()
    if len(data) > 4 * 1024 * 1024:
        raise HelperError("stock_too_large", "Stock page exceeds the expected size.")
    md5 = hashlib.md5(data).hexdigest()
    if md5 != ctx.deploy.STOCK_MD5:
        raise HelperError(
            "stock_page_mismatch",
            f"Applications page from the target has MD5 {md5}, expected {ctx.deploy.STOCK_MD5} (firmware {SUPPORTED_FIRMWARE}). Nothing was written.",
        )
    sha256 = _sha256_bytes(data)
    approved = policy.get("stock_sha256")
    if not isinstance(approved, str) or not SHA256_RE.match(approved):
        raise HelperError("stock_digest_unapproved", "No release-approved stock SHA-256 is configured.")
    if sha256 != approved:
        raise HelperError("stock_digest_mismatch", "The target's stock page SHA-256 does not match the release-approved digest.")
    run_dir = out_path.parent
    if not run_dir.is_dir():
        run_dir.mkdir(parents=True, mode=0o700, exist_ok=True)
    os.chmod(run_dir, 0o700)
    stock_dir = run_dir / "stock"
    stock_dir.mkdir(mode=0o700, exist_ok=False)
    (stock_dir / ctx.deploy.STOCK_NAME).write_bytes(data)
    try:
        files, said = ctx.deploy.bundle_files(
            stock_dir, tile=tile, repo_root=ctx.repo_root, allow_no_deps=False
        )
        ctx.deploy.write_bundle(files, out_path)
    except (Exception, SystemExit) as exc:
        raise HelperError("bundle_build_failed", f"Building the install bundle failed: {_safe_message(exc, 'bundle error')}")
    if out_path.is_symlink() or not out_path.is_file():
        raise HelperError("bundle_build_failed", "Bundle file was not created.")
    bundle_sha = _sha256_file(out_path)
    bundle_info = {
        "bundle_path": str(out_path),
        "sha256": bundle_sha,
        "size": out_path.stat().st_size,
        "file_count": len(files) + 1,
        "stock_sha256": sha256,
        "stock_md5": md5,
        "tile": tile,
        "pages": sorted(k for k in files.keys() if k.startswith("pages/")),
    }
    return {"bundle": bundle_info}


def op_verify_bundle(ctx: Context, payload: dict) -> dict:
    path = Path(_require_str(payload, "bundle_path", 1024))
    if not path.is_absolute() or not path.is_file() or path.is_symlink():
        raise HelperError("bundle_missing", "Bundle file is missing.")
    sha = _sha256_file(path)
    expected = payload.get("expected_sha256")
    if expected is not None and sha != expected:
        raise HelperError("bundle_digest_mismatch", "Bundle digest changed.")
    if path.stat().st_size > 64 * 1024 * 1024:
        raise HelperError("bundle_too_large", "Bundle exceeds the size limit.")
    return {"sha256": sha, "size": path.stat().st_size}


# ---------------------------------------------------------------------------
# Remote facts parsing and checks
# ---------------------------------------------------------------------------

ALLOWED_FACT_KEYS = {
    "uid", "user", "boot_id", "managed_version", "install_dir", "install_dir_symlink",
    "firmware_file", "build_id", "hardware", "wave", "root_mount", "overlay_mounted",
    "stock_present", "stock_md5", "stock_sha256", "arch", "loader_armhf", "systemd_dir",
    "systemd_target", "foreign_units", "missing_tools", "signing_capable", "signing_detail",
    "mem_total_kb", "mem_available_kb", "tmp_free_kb", "opt_free_kb", "state_digest",
    "tx_marker", "reinstall_journal", "broken_marker", "keys_symlink", "state_valid",
    "rescue_available", "rescue_boot_count", "rescue_overlay_disabled", "rescue_tweaks_disabled",
    "open_my_nac", "desktop_op_marker",
}


def _clean_value(value: str, limit: int = 240) -> str:
    cleaned = "".join(ch for ch in value if ord(ch) >= 32 and ord(ch) != 127 and ch not in "\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069\u200e\u200f")
    return cleaned.strip()[:limit]


def parse_facts(text: str) -> dict[str, str]:
    if not isinstance(text, str) or len(text.encode("utf-8", "replace")) > MAX_REMOTE_TEXT:
        raise HelperError("remote_output_too_large", "Remote diagnostic output exceeds the allowed size.")
    facts: dict[str, str] = {}
    for raw in text.splitlines()[:400]:
        line = raw.rstrip("\r")
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        if key in ALLOWED_FACT_KEYS or key.startswith("unit_") and key[5:] in UNITS:
            facts[key] = _clean_value(value)
    return facts


def _u64(value: str | None) -> int:
    try:
        return int(value or "0")
    except ValueError:
        return 0


def _unit_fact(facts: dict[str, str], unit: str) -> dict[str, str]:
    raw = facts.get("unit_" + unit, "")
    out = {}
    for part in raw.split(";"):
        if "=" in part:
            k, v = part.split("=", 1)
            out[k] = v
    return out


def _setup_evidence(ctx: Context, facts: dict[str, str]) -> dict:
    marker = (ctx.policy or {}).get("open_my_nac_marker")
    if isinstance(marker, dict) and facts.get("open_my_nac") == "yes":
        label = marker.get("label") if isinstance(marker.get("label"), str) else "documented marker"
        return {"detected": {"label": _clean_value(label, 80)}}
    return "unknown"


def _parse_hardware(raw: str) -> list[str]:
    return [tag for tag in re.split(r"[,\s]+", raw or "") if tag and len(tag) <= 64 and re.match(r"^[A-Za-z0-9_.-]+\Z", tag)]


def _firmware_ok(facts: dict[str, str], expected: str) -> tuple[bool, str]:
    fw_file = facts.get("firmware_file", "")
    build_id = facts.get("build_id", "")
    if fw_file == expected:
        return True, f"version file {fw_file}"
    if build_id == expected or build_id.startswith(expected + "_") or build_id.startswith(expected + "-"):
        return True, f"os-release BUILD_ID {build_id}"
    observed = fw_file or build_id or "not found"
    return False, observed


def op_parse_remote(ctx: Context, payload: dict) -> dict:
    kind = _require_str(payload, "kind", 32)
    text = _require_str(payload, "text", MAX_REMOTE_TEXT)
    facts = parse_facts(text)
    policy = ctx.policy or {}
    if kind == "identify":
        uid = _u64(facts.get("uid"))
        if "uid" not in facts:
            raise HelperError("identify_failed", "Could not read target user identity.")
        root = uid == 0
        user = facts.get("user", "unknown") or "unknown"
        fw_ok, _ = _firmware_ok(facts, SUPPORTED_FIRMWARE)
        firmware = facts.get("firmware_file") if fw_ok else (facts.get("build_id") or facts.get("firmware_file") or None)
        installed = facts.get("managed_version") or None
        root_mount = facts.get("root_mount", "")
        identity = {
            "uid": uid,
            "user": user,
            "root": root,
            "installed_version": installed,
            "firmware": firmware,
            "wave": facts.get("wave") or (SUPPORTED_WAVE if installed else None),
            "hardware": _parse_hardware(facts.get("hardware", "")),
            "boot_id": facts.get("boot_id", ""),
            "root_mount_readonly": root_mount.startswith("ro") and "rw" not in root_mount.split(","),
            "overlay_mounted": facts.get("overlay_mounted") == "yes",
            "open_my_nac": _setup_evidence(ctx, facts),
            "user_reported_open_my_nac": False,
            "state_digest": (facts.get("state_digest") or None) if facts.get("install_dir") == "present" else None,
        }
        return {"identity": identity, "facts": facts}
    if kind == "checks":
        deploy = ctx.deploy
        checks: list[dict] = []
        identity = op_parse_remote(ctx, {"kind": "identify", "text": text})["identity"]

        def add(cid, title, status, observed, expected, detail, mandatory=True):
            checks.append({"id": cid, "title": title, "status": status, "mandatory": mandatory, "observed": observed, "expected": expected, "detail": detail})

        if identity["root"]:
            add("access", "Root SSH authorization", "pass", f"uid {identity['uid']} ({identity['user']})", "uid 0 with existing authorized root SSH", "No escalation was attempted.")
        else:
            add("access", "Root SSH authorization", "blocked", f"uid {identity['uid']} ({identity['user']})", "uid 0 with existing authorized root SSH", "Authenticated non-root access stops here. Sign in as root over your existing authorized SSH access.")
        fw_ok, fw_observed = _firmware_ok(facts, SUPPORTED_FIRMWARE)
        add("firmware", "Firmware version", "pass" if fw_ok else "blocked", fw_observed, SUPPORTED_FIRMWARE, "Accepted from the target version file or os-release BUILD_ID suffix rules." if fw_ok else "Only firmware 44.07.33.32 is supported.")
        matrix = policy.get("approved_matrix") if isinstance(policy.get("approved_matrix"), dict) else {}
        approved_hw = matrix.get("hardware") if isinstance(matrix.get("hardware"), list) else []
        observed_hw = identity["hardware"]
        if not observed_hw:
            add("hardware", "Hardware identity", "unknown", "no approved hardware tag reported", ", ".join(approved_hw) or "approved matrix tags", "Unknown mandatory hardware evidence blocks Continue. Only a release-approved detected tag qualifies.")
        elif not approved_hw:
            add("hardware", "Hardware identity", "blocked", ", ".join(observed_hw), "approved matrix tags", "The release policy has no approved hardware matrix.")
        elif any(tag in approved_hw for tag in observed_hw):
            add("hardware", "Hardware identity", "pass", ", ".join(observed_hw), ", ".join(approved_hw), "Detected hardware tag matches the approved matrix.")
        else:
            add("hardware", "Hardware identity", "blocked", ", ".join(observed_hw), ", ".join(approved_hw), "Detected hardware tag is not in the approved matrix.")
        arch = facts.get("arch", "unknown")
        abi_ok = facts.get("loader_armhf") == "yes" and (arch.startswith("armv7") or arch == "arm")
        abi_status = "pass" if abi_ok else ("unknown" if arch == "unknown" or facts.get("loader_armhf") not in ("yes", "no") else "blocked")
        add("abi", "Target ABI", abi_status, f"{arch}; ARM hard-float loader {facts.get('loader_armhf', 'unknown')}", "ARMv7 hard-float (ARMv7 EABI5) userspace", "Bundled curl/jq are static ARMv7 EABI5 binaries.")
        sysd_ok = facts.get("systemd_dir") == "yes" and facts.get("systemd_target") == "yes"
        add("systemd", "systemd target", "pass" if sysd_ok else "blocked", f"systemd dir {facts.get('systemd_dir', 'unknown')}; target {facts.get('systemd_target', 'unknown')}", "systemd directory and oip-cpi-mandatory.target present", "Nactopus units integrate through oip-cpi-mandatory.target.")
        root_mount = facts.get("root_mount") or "unknown"
        mount_status = "pass" if root_mount != "unknown" else "unknown"
        mount_detail = "Original root mount mode is recorded and restored by system/install.sh."
        if facts.get("overlay_mounted") == "yes" and facts.get("install_dir") != "present":
            mount_status = "blocked"
            mount_detail = "An overlay is mounted but no recognized installation exists."
        add("mount", "Root and overlay mount state", mount_status, f"root [{root_mount}], overlay mounted {facts.get('overlay_mounted', 'unknown')}", "Known root mount mode; no conflicting overlay", mount_detail)
        missing = facts.get("missing_tools", "").split()
        add("utilities", "Required target utilities", "pass" if not missing else "blocked", "all present" if not missing else "missing: " + ", ".join(missing), "POSIX shell, coreutils/BusyBox, md5sum, tar, mount, systemctl, df, openssl", "The installer never installs missing target utilities.")
        signing_ok = facts.get("signing_capable") == "yes"
        add("signing", "Signing verification capability", "pass" if signing_ok else "blocked", facts.get("signing_detail") or "no detail", "RSA-3072 SHA-256 sign/verify succeeds and a negative vector fails", "Probed with passing and failing vectors; no downgrade allowed.")
        thresholds = policy.get("thresholds_kb") if isinstance(policy.get("thresholds_kb"), dict) else {}

        def threshold_check(cid, title, fact_key, policy_key, expected_label):
            threshold = thresholds.get(policy_key)
            observed = _u64(facts.get(fact_key))
            if not isinstance(threshold, int) or isinstance(threshold, bool) or threshold <= 0:
                add(cid, title, "unknown", f"{observed} kB observed; no measured release threshold", expected_label, "Missing measured release thresholds block installation.")
            elif observed >= threshold:
                add(cid, title, "pass", f"{observed} kB free/available", f"at least {threshold} kB", expected_label)
            else:
                add(cid, title, "blocked", f"{observed} kB free/available", f"at least {threshold} kB", "Insufficient measured space/RAM for a safe swap and rollback.")

        threshold_check("ram", "Free RAM", "mem_available_kb", "min_mem_available", "Measured release minimum for install operations")
        threshold_check("temp_space", "Temporary space", "tmp_free_kb", "min_tmp_free", "Measured release minimum for private staging and bundle extraction")
        threshold_check("persistent_space", "Persistent space", "opt_free_kb", "min_persistent_free", "Measured release minimum including simultaneous old/new trees and rollback")
        tx_issue = (
            facts.get("tx_marker") == "yes" or facts.get("reinstall_journal") == "yes"
            or facts.get("broken_marker") == "yes" or facts.get("keys_symlink") == "yes"
            or facts.get("desktop_op_marker") == "yes"
            or facts.get("install_dir_symlink") == "yes" or bool(facts.get("foreign_units", "").strip())
        )
        details = []
        if facts.get("tx_marker") == "yes": details.append("package transaction marker present")
        if facts.get("reinstall_journal") == "yes": details.append("reinstall journal present")
        if facts.get("broken_marker") == "yes": details.append("broken marker present")
        if facts.get("desktop_op_marker") == "yes": details.append("desktop operation marker present")
        if facts.get("keys_symlink") == "yes": details.append("etc/keys is a symlink")
        if facts.get("install_dir_symlink") == "yes": details.append("/opt/nactopus is a symlink")
        if facts.get("foreign_units", "").strip(): details.append("foreign nactopus units or wrong links: " + facts.get("foreign_units", ""))
        add("transactions", "Outstanding transactions and conflicts", "recovery_required" if tx_issue else "pass", "; ".join(details) if details else "none found", "No outstanding transaction, rescue, foreign unit, symlink or overlay conflict", "Interrupted transactions or conflicts must be resolved before install.")
        rescue_avail = facts.get("rescue_available") == "yes"
        rescue_problem = facts.get("rescue_overlay_disabled") == "yes" or facts.get("rescue_tweaks_disabled") == "yes" or _u64(facts.get("rescue_boot_count")) >= 2
        if rescue_problem or facts.get("broken_marker") == "yes":
            add("rescue", "Rescue state", "recovery_required", f"available={facts.get('rescue_available')}, boot-count={facts.get('rescue_boot_count')}, overlay-disabled={facts.get('rescue_overlay_disabled')}, tweaks-disabled={facts.get('rescue_tweaks_disabled')}", "clean rescue status", "Rescue has disabled features or recorded repeated failed boots. Review recovery instructions; counters are never reset automatically.")
        elif facts.get("install_dir") == "present" and not rescue_avail:
            add("rescue", "Rescue state", "blocked", "rescue script unavailable on existing installation", "independent rescue script present", "Repair or reinstall with a reviewed recovery procedure.")
        else:
            add("rescue", "Rescue state", "pass", "clean" if rescue_avail else "will be installed", "clean rescue status", "Rescue stays independent of the daemon and self-update.")
        stock_md5 = facts.get("stock_md5", "")
        stock_sha = facts.get("stock_sha256", "")
        approved_sha = policy.get("stock_sha256")
        stock_present = facts.get("stock_present") == "yes"
        if facts.get("overlay_mounted") == "yes" and facts.get("install_dir") == "present":
            add("stock_page", "Original Applications page", "blocked", "active overlay may be masking the stock page", deploy.STOCK_MD5, "Reinstall must verify the underlying stock page, never the active generated overlay. Stop the overlay with the reviewed procedure before reinstall.")
            add("stock_digest", "Release-approved stock digest", "blocked", "not verified under active overlay", "release-approved SHA-256", "Underlying stock digest cannot be confirmed while generated overlay is mounted.")
        elif not stock_present:
            add("stock_page", "Original Applications page", "blocked", "not found on target", ctx.deploy.STOCK_MD5, "The target's own firmware 44.07.33.32 Applications page is required. Stock is never distributed.")
            add("stock_digest", "Release-approved stock digest", "blocked", "not available", "release-approved SHA-256", "Fetch and verify the target's stock page before install.")
        else:
            md5_ok = stock_md5 == ctx.deploy.STOCK_MD5
            add("stock_page", "Original Applications page", "pass" if md5_ok else "blocked", f"MD5 {stock_md5 or 'unknown'}", f"MD5 {ctx.deploy.STOCK_MD5}", "Original firmware page matches the stock guard." if md5_ok else "Applications page from the target is not the supported stock page. Nothing is written.")
            if not isinstance(approved_sha, str) or not SHA256_RE.match(approved_sha):
                add("stock_digest", "Release-approved stock digest", "unknown", f"SHA-256 {stock_sha or 'unknown'}", "release-approved SHA-256 digest", "No release-approved stock SHA-256 digest is configured. MD5 alone checks only legacy compatibility.")
            else:
                digest_ok = stock_sha == approved_sha
                add("stock_digest", "Release-approved stock digest", "pass" if digest_ok else "blocked", f"SHA-256 {stock_sha[:16]}…" if stock_sha else "unknown", f"SHA-256 {approved_sha[:16]}…", "Digest matches the release-approved stock page." if digest_ok else "Target stock digest does not match the release-approved SHA-256.")
        existing = facts.get("install_dir") == "present"
        if existing:
            recognized = bool(facts.get("managed_version")) and facts.get("install_dir_symlink") != "yes"
            if recognized:
                add("install_state", "Existing installation", "pass", f"recognized Nactopus {facts.get('managed_version')}", "absent for fresh install, or recognized for explicit reinstall", "Reinstall requires explicit confirmation and a verified encrypted backup of all six data paths.")
            else:
                add("install_state", "Existing installation", "blocked", "existing /opt/nactopus is not a recognized installation", "absent or recognized Nactopus", "Unknown trees are never overwritten. Review removal/repair instructions.")
        else:
            conflicts = bool(facts.get("foreign_units", "").strip()) or facts.get("rescue_available") == "yes"
            add("install_state", "Fresh install destination", "pass" if not conflicts else "blocked", "absent" if not conflicts else "absent but conflicting units/links exist", "Absent /opt/nactopus with no conflicting units or links", "Fresh install requires an absent destination; unknown trees are never overwritten.")
        add("open_my_nac", "open-my-nac setup evidence", "pass" if identity["open_my_nac"] != "unknown" else "unknown", identity["open_my_nac"].get("detected", {}).get("label", "Unknown") if isinstance(identity["open_my_nac"], dict) else "Unknown", "Documented version-specific marker read after authentication", "User-reported setup is shown separately and never treated as detected provenance. Other authorized root SSH qualifies.", mandatory=False)
        state_digest = facts.get("state_digest") if existing else None
        return {
            "checks": checks,
            "existing_install": existing,
            "stock_sha256": facts.get("stock_sha256") or None,
            "state_digest": state_digest or None,
        }
    if kind == "verify_install":
        params = _require_dict(payload.get("params"))
        expected_version = _require_str(params, "expected_version", 32)
        mode = _require_str(params, "mode", 16)
        expected_root_ro = bool(params.get("expected_root_ro"))
        expected_state = _optional_str(params, "expected_state_digest", 64)
        stock_sha = _require_str(params, "stock_sha256", 64)
        bundle_files = params.get("bundle_files")
        if not isinstance(bundle_files, int) or isinstance(bundle_files, bool) or bundle_files < 1:
            raise HelperError("invalid_argument", "Invalid bundle file count.")
        errors = []
        version = facts.get("managed_version", "")
        if version != expected_version:
            errors.append("deployed_version_mismatch")
        links_ok = True
        for u in UNITS:
            unit = _unit_fact(facts, u)
            if unit.get("file") != "yes" or unit.get("link") != "yes":
                links_ok = False
                errors.append("unit_link_missing")
                break
        root_mount = facts.get("root_mount", "")
        root_ro = root_mount.startswith("ro") and "rw" not in root_mount.split(",")
        if root_mount and root_ro != expected_root_ro:
            errors.append("root_mount_mode_changed")
        if (facts.get("reinstall_journal") == "yes" or facts.get("tx_marker") == "yes"
                or facts.get("desktop_op_marker") == "yes" or facts.get("broken_marker") == "yes"):
            errors.append("operation_marker_or_journal_present")
        stock_ok = facts.get("stock_md5") == ctx.deploy.STOCK_MD5 and facts.get("stock_sha256") == stock_sha
        if not stock_ok:
            errors.append("underlying_stock_changed")
        data_preserved = True
        if mode == "reinstall":
            data_preserved = bool(expected_state) and facts.get("state_digest") == expected_state
            if not data_preserved:
                errors.append("preserved_data_changed")
        if facts.get("rescue_available") != "yes":
            errors.append("rescue_missing")
        verification = {
            "version": version,
            "stock_md5": facts.get("stock_md5", ""),
            "stock_sha256": facts.get("stock_sha256", ""),
            "files_verified": bundle_files,
            "service_links_ok": links_ok,
            "root_readonly": root_ro,
            "data_preserved": data_preserved,
            "boot_id_before": facts.get("boot_id", ""),
        }
        return {"verification": verification, "ok": not errors, "errors": sorted(set(errors))}
    if kind == "verify_post":
        params = _require_dict(payload.get("params"))
        expected_version = _require_str(params, "expected_version", 32)
        boot_before = _require_str(params, "boot_before", 128)
        boot_after = facts.get("boot_id", "")
        version = facts.get("managed_version", "")
        unit_states = {}
        for u in UNITS:
            unit = _unit_fact(facts, u)
            unit_states[u] = unit
        def active(u: str) -> bool:
            return unit_states[u].get("active") == "active"
        rescue_boot = _u64(facts.get("rescue_boot_count"))
        rescue_clean = (
            facts.get("rescue_overlay_disabled") in ("no", "")
            and facts.get("rescue_tweaks_disabled") in ("no", "")
            and rescue_boot <= 1
            and facts.get("rescue_available") == "yes"
        )
        verification = {
            "boot_id_after": boot_after,
            "new_boot": bool(boot_after) and boot_after != boot_before,
            "expected_version": expected_version,
            "observed_version": version or None,
            "overlay_mounted": facts.get("overlay_mounted") == "yes",
            "daemon_healthy": active("nactopusd"),
            "guard_healthy": active("nactopus-guard"),
            "rescue_watcher_healthy": active("nactopus-rescue-watch"),
            "rescue_status_clean": rescue_clean,
            "rescue_status": f"boot-count={facts.get('rescue_boot_count') or 'unknown'};overlay-disabled={facts.get('rescue_overlay_disabled') or 'unknown'};tweaks-disabled={facts.get('rescue_tweaks_disabled') or 'unknown'}",
            "state_snapshot_valid": facts.get("state_valid") == "yes",
        }
        return {"verification": verification}
    if kind == "diagnostics":
        facts_out = {}
        for key in (
            "managed_version", "install_dir", "firmware_file", "build_id", "hardware", "wave",
            "root_mount", "overlay_mounted", "stock_present", "stock_md5", "signing_capable",
            "mem_available_kb", "tmp_free_kb", "opt_free_kb", "tx_marker", "reinstall_journal",
            "broken_marker", "state_valid", "rescue_available", "rescue_boot_count",
            "rescue_overlay_disabled", "rescue_tweaks_disabled", "open_my_nac",
            "desktop_op_marker", "broken_marker",
        ):
            if key in facts:
                facts_out[key] = facts[key]
        for u in UNITS:
            unit = _unit_fact(facts, u)
            facts_out["unit." + u] = f"active={unit.get('active', 'unknown')};enabled={unit.get('enabled', 'unknown')};link={unit.get('link', 'unknown')}"
        notes = ["Read-only facts captured after authentication; raw remote output and logs are not included."]
        return {"summary": {"captured_unix": int(time.time()), "facts": facts_out, "notes": notes}}
    if kind == "inspect_outcome":
        params = _require_dict(payload.get("params"))
        expected_version = _require_str(params, "expected_version", 32)
        marker = (facts.get("tx_marker") == "yes" or facts.get("reinstall_journal") == "yes"
                  or facts.get("desktop_op_marker") == "yes" or facts.get("broken_marker") == "yes")
        version = facts.get("managed_version", "")
        # A private desktop marker is distinct from package transaction markers.
        state = "unknown"
        if marker:
            state = "marker_present"
        elif version == expected_version and facts.get("install_dir") == "present":
            state = "committed"
        elif version == "" and facts.get("install_dir") == "absent":
            state = "rolled_back"
        elif facts.get("install_dir") == "present":
            state = "partial"
        # Read-only inspection after an uncertain outcome never fabricates a
        # full pre-restart verification; it reports state and rescue facts
        # only, so the controller stays in recovery until reviewed.
        verification = None
        diag = op_parse_remote(ctx, {"kind": "diagnostics", "text": text})["summary"]
        return {"state": state, "verification": verification, "rescue": diag}
    raise HelperError("unknown_remote_kind", "Unknown remote parsing kind.")


# ---------------------------------------------------------------------------
# OS integration: interfaces, route validation, DNS-SD browsing
# ---------------------------------------------------------------------------

def list_interfaces() -> list[dict]:
    interfaces: dict[str, dict] = {}
    system = sys.platform
    if system == "darwin":
        try:
            names = subprocess.run(["ifconfig", "-l"], capture_output=True, text=True, timeout=5).stdout.split()
        except (OSError, subprocess.SubprocessError):
            names = []
        for name in names:
            try:
                out = subprocess.run(["ifconfig", name], capture_output=True, text=True, timeout=5).stdout
            except (OSError, subprocess.SubprocessError):
                continue
            addresses = []
            for line in out.splitlines():
                line = line.strip()
                if line.startswith("inet "):
                    addresses.append(line.split()[1])
                elif line.startswith("inet6 "):
                    addr = line.split()[1].split("%")[0]
                    if not addr.startswith("fe80"):
                        addresses.append(addr)
            flags_line = next((l.strip() for l in out.splitlines() if "flags=" in l), "")
            up = "UP" in flags_line.partition("<")[2].partition(">")[0].split(",") and "status: inactive" not in out
            private = False
            for addr in addresses:
                try:
                    host, _ = validate_endpoint_host(addr, 22)
                    private = True
                    break
                except HelperError:
                    continue
            interfaces[name] = {"name": name, "addresses": addresses[:8], "private": private, "up": up}
    elif system.startswith("linux"):
        try:
            out = subprocess.run(["ip", "-o", "addr", "show"], capture_output=True, text=True, timeout=5).stdout
        except (OSError, subprocess.SubprocessError):
            out = ""
        for line in out.splitlines():
            parts = line.split()
            if len(parts) < 4:
                continue
            name = parts[1]
            if name == "lo":
                continue
            entry = interfaces.setdefault(name, {"name": name, "addresses": [], "private": False, "up": "UP" in line or "UNKNOWN" in line})
            if " inet " in line:
                addr = line.split(" inet ")[1].split()[0]
                if "/" in addr:
                    addr = addr.split("/", 1)[0]
                if len(entry["addresses"]) < 8:
                    entry["addresses"].append(addr)
                try:
                    validate_endpoint_host(addr, 22)
                    entry["private"] = True
                except HelperError:
                    pass
        interfaces.pop("lo", None)
    else:
        # Windows: list IPv4/IPv6 addresses via ipconfig; browsing stays
        # unavailable unless dns-sd is installed.
        try:
            out = subprocess.run(["ipconfig"], capture_output=True, text=True, timeout=5).stdout
        except (OSError, subprocess.SubprocessError):
            out = ""
        current = None
        for line in out.splitlines():
            if line and not line.startswith(" ") and ":" in line:
                current = line.split(":", 1)[0].strip() or "adapter"
                interfaces.setdefault(current, {"name": current, "addresses": [], "private": False, "up": True})
            elif current and ("IPv4 Address" in line or "IPv6 Address" in line or "IP Address" in line):
                match = re.search(r"((?:\d{1,3}\.){3}\d{1,3}|[0-9a-fA-F:]{6,})", line)
                if match:
                    addr = match.group(1).split("%")[0]
                    if addr not in interfaces[current]["addresses"] and len(interfaces[current]["addresses"]) < 8:
                        interfaces[current]["addresses"].append(addr)
                    try:
                        validate_endpoint_host(addr, 22)
                        interfaces[current]["private"] = True
                    except HelperError:
                        pass
    return sorted(interfaces.values(), key=lambda i: i["name"])


def parse_avahi_output(text: str, iface: str | None) -> list[dict]:
    found = {}
    now_ms = int(time.time() * 1000)
    for line in text.splitlines()[:1000]:
        if not line.startswith("="):
            continue
        parts = line.split(";")
        if len(parts) < 9 or parts[0] != "=" or parts[2] not in ("IPv4", "IPv6"):
            continue
        interface, proto, name, service, domain, host, address, port_s = (
            parts[1], parts[2], parts[3], parts[4], parts[5], parts[6], parts[7], parts[8],
        )
        if service != "_ssh._tcp" or domain != "local":
            continue
        if iface and interface != iface:
            continue
        try:
            port = int(port_s)
            host_norm, port = validate_endpoint_host(address, port)
        except (ValueError, HelperError):
            continue
        key = (host_norm, port)
        if key not in found or now_ms > found[key]["last_seen_ms"]:
            found[key] = {
                "host": host_norm,
                "port": port,
                "interface": interface or "",
                "advertised_name": _clean_value(name, 64),
                "last_seen_ms": now_ms,
                "source": "dns-sd",
            }
    return list(found.values())


def browse_services(interface: str | None, timeout: int) -> list[dict]:
    timeout = max(1, min(15, timeout if isinstance(timeout, int) else 15))
    if sys.platform.startswith("linux"):
        avahi = None
        for candidate in ("avahi-browse", "/usr/bin/avahi-browse"):
            try:
                subprocess.run([candidate, "--version"], capture_output=True, timeout=2)
                avahi = candidate
                break
            except (OSError, subprocess.SubprocessError):
                continue
        if avahi is None:
            raise HelperError("browse_unavailable", "DNS-SD browsing is unavailable on this system. Enter the NAC address manually.", False)
        proc = subprocess.Popen([avahi, "-rpt", "_ssh._tcp"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        try:
            out, _ = proc.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            proc.kill()
            out, _ = proc.communicate()
        return parse_avahi_output(out or "", interface)
    if sys.platform == "darwin":
        dns_sd = None
        for candidate in ("dns-sd", "/usr/bin/dns-sd"):
            if os.path.exists(candidate) or candidate == "dns-sd":
                dns_sd = candidate
                break
        if dns_sd is None:
            raise HelperError("browse_unavailable", "DNS-SD browsing is unavailable. Enter the NAC address manually.", False)
        proc = subprocess.Popen([dns_sd, "-B", "_ssh._tcp", "local."], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        try:
            out, _ = proc.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            proc.kill()
            out, _ = proc.communicate()
        names = []
        for line in (out or "").splitlines():
            parts = line.split()
            if len(parts) >= 6 and parts[1] == "Add":
                instance = " ".join(parts[5:]).strip()
                if instance and instance not in names:
                    names.append(instance)
        found = []
        now_ms = int(time.time() * 1000)
        seen = set()
        for instance in names[:12]:
            proc2 = subprocess.Popen([dns_sd, "-L", instance, "_ssh._tcp", "local."], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
            try:
                out2, _ = proc2.communicate(timeout=2)
            except subprocess.TimeoutExpired:
                proc2.kill()
                out2, _ = proc2.communicate()
            host = None
            port = None
            for line in (out2 or "").splitlines():
                match = re.search(r"can be reached at ([^\s:]+):(\d+)", line)
                if match:
                    host = match.group(1).rstrip(".")
                    port = int(match.group(2))
                    break
            if not host or not port:
                continue
            resolved = []
            try:
                for info in socket.getaddrinfo(host, port, proto=socket.IPPROTO_TCP):
                    addr = info[4][0]
                    if addr not in resolved:
                        resolved.append(addr)
            except OSError:
                continue
            for address in resolved:
                try:
                    host_norm, port_norm = validate_endpoint_host(address, port)
                except HelperError:
                    continue
                key = (host_norm, port_norm)
                if key in seen:
                    continue
                seen.add(key)
                found.append({
                    "host": host_norm,
                    "port": port_norm,
                    "interface": interface or "",
                    "advertised_name": _clean_value(instance, 64),
                    "last_seen_ms": now_ms,
                    "source": "dns-sd",
                })
        return found
    raise HelperError("browse_unavailable", "DNS-SD browsing is unavailable on this system. Enter the NAC address manually.", False)


def parse_route_output(text: str) -> str | None:
    match = re.search(r"interface:\s*(\S+)", text)
    if match:
        return match.group(1)
    match = re.search(r"\bdev\s+(\S+)", text)
    if match:
        return match.group(1)
    return None


def validate_route(host: str, port: int, interface: str | None) -> dict:
    host, port = validate_endpoint_host(host, port)
    interface_names = {i["name"] for i in list_interfaces()}
    if interface and interface not in interface_names:
        raise HelperError("no_route", "The selected network interface is not available.", True)
    route_iface = None
    if sys.platform == "darwin":
        try:
            out = subprocess.run(["route", "-n", "get", host.split("%")[0]], capture_output=True, text=True, timeout=5).stdout
            route_iface = parse_route_output(out)
        except (OSError, subprocess.SubprocessError):
            route_iface = None
    elif sys.platform.startswith("linux"):
        try:
            out = subprocess.run(["ip", "route", "get", host.split("%")[0]], capture_output=True, text=True, timeout=5).stdout
            route_iface = parse_route_output(out)
        except (OSError, subprocess.SubprocessError):
            route_iface = None
    if route_iface and interface and route_iface != interface:
        raise HelperError("ambiguous_route", "The address routes through a different interface than the one selected.", True)
    return {"ok": True, "route_interface": route_iface or interface or "", "host": host, "port": port}


# ---------------------------------------------------------------------------
# Dispatch
# ---------------------------------------------------------------------------

def dispatch(ctx: Context, payload: dict) -> dict:
    op = payload.get("op")
    if not isinstance(op, str):
        raise HelperError("invalid_argument", "Missing helper operation.")
    if op == "ping":
        return {"protocol": PROTOCOL_VERSION, "version": _read_repo_version(ctx.repo_root)}
    if op == "verify_release":
        return op_verify_release(ctx, payload)
    if op == "prepare_bundle":
        return op_prepare_bundle(ctx, payload)
    if op == "verify_bundle":
        return op_verify_bundle(ctx, payload)
    if op == "remote_script":
        return op_remote_script(ctx, payload)
    if op == "parse_remote":
        return op_parse_remote(ctx, payload)
    if op == "interfaces":
        return {"interfaces": list_interfaces()}
    if op == "browse_services":
        interface = _optional_str(payload, "interface", 64)
        timeout = payload.get("timeout_secs", 15)
        if not isinstance(timeout, int) or isinstance(timeout, bool):
            timeout = 15
        candidates = browse_services(interface, timeout)
        return {"candidates": candidates}
    if op == "validate_route":
        host = _require_str(payload, "host", 80)
        port = payload.get("port", 22)
        if not isinstance(port, int) or isinstance(port, bool):
            raise HelperError("invalid_argument", "Invalid port.")
        interface = _optional_str(payload, "interface", 64)
        return validate_route(host, port, interface)
    if op == "shutdown":
        return {"bye": True}
    raise HelperError("unknown_operation", "Unknown helper operation.")


def serve(ctx: Context, stdin, stdout):
    while True:
        try:
            frame = read_frame(stdin)
        except EOFError:
            return
        except HelperError as exc:
            try:
                write_frame(stdout, {"v": PROTOCOL_VERSION, "id": 0, "payload": {"ok": False, "error": {"code": exc.code, "message": exc.message, "retryable": exc.retryable}}})
            except Exception:
                pass
            return
        frame_id = frame["id"]
        try:
            result = dispatch(ctx, frame["payload"])
            response = {"v": PROTOCOL_VERSION, "id": frame_id, "payload": {"ok": True, **result}}
            if frame["payload"].get("op") == "shutdown":
                write_frame(stdout, response)
                return
        except HelperError as exc:
            response = {"v": PROTOCOL_VERSION, "id": frame_id, "payload": {"ok": False, "error": {"code": exc.code, "message": exc.message, "retryable": exc.retryable}}}
        except Exception as exc:
            response = {"v": PROTOCOL_VERSION, "id": frame_id, "payload": {"ok": False, "error": {"code": "helper_internal_error", "message": _safe_message(exc, "Helper operation failed."), "retryable": True}}}
        try:
            write_frame(stdout, response)
        except (BrokenPipeError, OSError):
            return


def main(argv=None) -> int:
    import argparse
    parser = argparse.ArgumentParser(description="Nactopus desktop installer helper")
    parser.add_argument("--repo-root", default=os.environ.get("NACTOPUS_REPO_ROOT"))
    parser.add_argument("--policy", default=os.environ.get("NACTOPUS_RELEASE_POLICY"))
    args = parser.parse_args(argv)
    repo_root = Path(args.repo_root) if args.repo_root else Path(__file__).resolve().parent.parent.parent
    try:
        ctx = Context(repo_root, Path(args.policy) if args.policy else None)
    except HelperError as exc:
        # Still speak the framed protocol so the worker can surface the reason.
        while True:
            try:
                frame = read_frame(sys.stdin.buffer)
            except EOFError:
                return 0
            except HelperError:
                return 1
            write_frame(sys.stdout.buffer, {
                "v": PROTOCOL_VERSION,
                "id": frame["id"],
                "payload": {"ok": False, "error": {"code": exc.code, "message": exc.message, "retryable": False}},
            })
    serve(ctx, sys.stdin.buffer, sys.stdout.buffer)
    return 0


if __name__ == "__main__":
    sys.exit(main())
