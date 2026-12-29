"""fetch_deps.py [--deps-dir <dir>] - downloads static ARMv7 dependencies.

Downloads into <repo>/deps/ (override with --deps-dir):
  deps/bin/jq             jq-linux-armhf from jqlang/jq releases
  deps/bin/curl           curl-armhf from moparisthebest/static-curl
  deps/etc/ca-bundle.crt  https://curl.se/ca/cacert.pem

Both binaries are verified with a pure-Python ELF32 parser: ELFCLASS32,
ELFDATA2LSB, e_machine == EM_ARM (40) and no PT_INTERP program header, so
both must be statically linked.  A binary that fails the check is reported
and this script exits non-zero without keeping it.  A deps.sha256 manifest
of the downloaded files is written alongside.
"""
import argparse
import hashlib
import os
import struct
import sys
import tempfile
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_DEPS_DIR = ROOT / "deps"

JQ_URL = "https://github.com/jqlang/jq/releases/download/jq-1.7.1/jq-linux-armhf"
CURL_URL = "https://github.com/moparisthebest/static-curl/releases/latest/download/curl-armhf"
CA_URL = "https://curl.se/ca/cacert.pem"

ELF_MAGIC = b"\x7fELF"
ELFCLASS32 = 1
ELFDATA2LSB = 1
EM_ARM = 40
PT_INTERP = 3

# ELF32 header after e_ident: HHIIIIIHHHHHH (52 bytes total).
_EHDR = struct.Struct("<HHIIIIIHHHHHH")
# ELF32 program header: IIIIIIII (32 bytes).
_PHDR = struct.Struct("<IIIIIIII")


class FetchDepsError(RuntimeError):
    pass


def check_attributes(data):
    """Walk length-delimited vendor and file records per AAELF32."""
    def require(condition):
        if not condition:
            raise FetchDepsError("malformed ARM attributes")

    def number(pos, end):
        value = 0
        for shift in range(0, 35, 7):
            require(pos < end)
            byte = data[pos]
            pos += 1
            value |= (byte & 127) << shift
            if byte < 128:
                return value, pos
        raise FetchDepsError("oversized ARM attribute")

    def string_end(pos, end):
        stop = data.find(b"\0", pos, end)
        require(stop >= 0)
        return stop + 1

    def record_end(start, pos, end):
        require(pos + 4 <= end)
        stop = start + struct.unpack_from("<I", data, pos)[0]
        require(pos + 4 <= stop <= end)
        return stop

    require(data[:1] == b"A")
    pos = 1
    while pos < len(data):
        end = record_end(pos, pos, len(data))
        name = pos + 4
        pos = string_end(name, end)
        if data[name:pos-1] != b"aeabi":
            pos = end
            continue
        while pos < end:
            start = pos
            kind, pos = number(pos, end)
            stop = record_end(start, pos, end)
            pos += 4
            if kind == 1:
                while pos < stop:
                    tag, pos = number(pos, stop)
                    if tag in (4, 5) or (tag >= 32 and tag % 2):
                        pos = string_end(pos, stop)
                    else:
                        value, pos = number(pos, stop)
                        if tag == 6 and value > 10:
                            raise FetchDepsError(f"Tag_CPU_arch={value} exceeds ARMv7-A")
                        if tag == 32:  # compatibility also includes a vendor string
                            pos = string_end(pos, stop)
            pos = stop


def verify_static_arm_elf(data, label="binary"):
    def require(condition, reason):
        if not condition:
            raise FetchDepsError(f"{label}: {reason}")

    require(len(data) >= 52 and data[:6] == ELF_MAGIC + bytes([ELFCLASS32, ELFDATA2LSB]),
            "expected ELF32 little-endian header")
    (kind, machine, version, _, ph, sh, flags, size, ps, pn, ss, sn, _) = _EHDR.unpack_from(data, 16)
    require(kind in (2, 3) and machine == EM_ARM and version == 1 and size == 52,
            "invalid ARM executable header")
    require((flags & 0xff000600) == 0x05000400, "expected hard-float EABI5")
    require(pn and ph >= size and ps >= 32 and ph + pn * ps <= len(data),
            "invalid program header table")
    executable = False
    for i in range(pn):
        typ, offset, _, _, length, _, perms, _ = _PHDR.unpack_from(data, ph + i * ps)
        require(typ != PT_INTERP, "PT_INTERP present")
        if typ == 1:
            require(offset + length <= len(data), "truncated PT_LOAD")
            executable |= bool(perms & 1)
    require(executable, "no executable PT_LOAD")
    if sh or sn:
        require(sn and sh >= size and ss >= 40 and sh + sn * ss <= len(data),
                "invalid section header table")
        for i in range(sn):
            typ, _, _, offset, length = struct.unpack_from("<5I", data, sh + i * ss + 4)
            if typ == 0x70000003:
                require(offset + length <= len(data), "truncated ARM attributes")
                check_attributes(data[offset:offset + length])
    return True


def verify_jq_elf(data, label="jq"):
    verify_static_arm_elf(data, label)
    if b"cannot get entropy for arc4random" in data:
        raise FetchDepsError(f"{label}: contains glibc arc4random dependency incompatible with NAC kernel")
    return True


# Friendly aliases for callers/tests.
check_static_arm_elf = verify_static_arm_elf
is_static_arm_elf = verify_static_arm_elf


def download(url):
    request = urllib.request.Request(
        url, headers={"User-Agent": "Nactopus-fetch-deps/1.0"})
    try:
        with urllib.request.urlopen(request, timeout=120) as response:
            return response.read()
    except (OSError, urllib.request.URLError) as exc:
        raise FetchDepsError(f"download failed for {url}: {exc}") from exc


def write_verified(dest, data, mode, verifier):
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=dest.parent, delete=False) as output:
        tmp = Path(output.name)
        try:
            output.write(data)
            output.close()
            verifier(data)
            tmp.chmod(mode)
            os.replace(tmp, dest)
        finally:
            tmp.unlink(missing_ok=True)


def fetch_all(deps_dir):
    deps_dir = Path(deps_dir)
    jq_dest = deps_dir / "bin" / "jq"
    curl_dest = deps_dir / "bin" / "curl"
    ca_dest = deps_dir / "etc" / "ca-bundle.crt"

    print(f"jq:   {JQ_URL}")
    write_verified(jq_dest, download(JQ_URL), 0o755, verify_jq_elf)

    print(f"curl: {CURL_URL}")
    curl_bytes = download(CURL_URL)
    write_verified(curl_dest, curl_bytes, 0o755,
                   lambda d: verify_static_arm_elf(d, "curl"))

    def _check_ca(data):
        if b"-----BEGIN CERTIFICATE-----" not in data:
            raise FetchDepsError(
                "ca-bundle.crt does not contain -----BEGIN CERTIFICATE-----")

    print(f"ca:   {CA_URL}")
    write_verified(ca_dest, download(CA_URL), 0o644, _check_ca)

    lines = []
    for rel in ("bin/curl", "bin/jq", "etc/ca-bundle.crt"):
        path = deps_dir / rel
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        lines.append(f"{digest}  {rel}\n")
    sha_path = deps_dir / "deps.sha256"
    sha_path.write_text("".join(lines), encoding="utf-8", newline="\n")
    os.chmod(sha_path, 0o644)
    # Final mode assertions (paranoia: write_verified already chmodded).
    os.chmod(jq_dest, 0o755)
    os.chmod(curl_dest, 0o755)
    os.chmod(ca_dest, 0o644)
    print(f"deps ready in {deps_dir}")
    return deps_dir


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Download static ARMv7 jq/curl and the CA bundle into deps/.")
    parser.add_argument("--deps-dir", default=str(DEFAULT_DEPS_DIR),
                        help="destination directory (default: <repo>/deps)")
    args = parser.parse_args(argv)
    try:
        fetch_all(args.deps_dir)
    except (FetchDepsError, OSError) as exc:
        print(f"fetch_deps: error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
