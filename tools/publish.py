#!/usr/bin/env python3
"""Nactopus publisher.

Builds deterministic package archives and a v1 catalog from a complete
checkout of package.yml sources, verifies the result independently, and (when
not in dry-run mode) publishes it through the GitHub Releases API.

The same module is used locally and by the composite action in action.yml.
Checksums (SHA256SUMS) are always generated and verified. Repository signing
is optional and disabled unless NACTOPUS_SIGNING_KEY_PEM is set; when set it
must be a valid RSA-3072 private key or publication fails. A previously signed
catalog cannot be silently downgraded to an unsigned release.

Security notes:
  * GH_TOKEN and NACTOPUS_SIGNING_KEY_PEM are read only from the process
    environment.  They are never accepted as command-line options and are never
    printed or written into the assets directory.
  * Dry runs never touch the network and never use GH_TOKEN. If
    NACTOPUS_SIGNING_KEY_PEM is set it is validated and used for local signing;
    otherwise dry runs produce unsigned assets. No key is generated implicitly.
"""
from __future__ import annotations

import argparse
import contextlib
import gzip
import hashlib
try:
    import fcntl
except ImportError:  # pragma: no cover - non-POSIX fallback
    fcntl = None  # type: ignore[assignment]
import io
import json
import os
import re
import shutil
import signal
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterator, Mapping

_TOOLS_DIR = Path(__file__).resolve().parent
if str(_TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(_TOOLS_DIR))
try:
    from sdk import archive as _sdk_archive
    from sdk import build as _sdk_build
    from sdk import manifest as _sdk_manifest
    from sdk import versions as _sdk_versions
    from sdk import yaml_parser as _sdk_yaml
except Exception:  # pragma: no cover - fallback for a standalone copy
    _sdk_archive = None
    _sdk_build = None
    _sdk_manifest = None
    _sdk_versions = None
    _sdk_yaml = None

MAX_VERSION_COMPONENT = 2147483647
MAX_ENTRIES = 512
MAX_UNCOMPRESSED_BYTES = 33554432
MAX_COMPRESSED_BYTES = 33554432
MAX_API_RESPONSE_BYTES = 64 * 1024 * 1024

ID_RE = re.compile(r"^[a-z][a-z0-9_]{0,63}\Z")
VERSION_TEXT_RE = re.compile(
    r"^(0|[1-9][0-9]{0,9})\.(0|[1-9][0-9]{0,9})\.(0|[1-9][0-9]{0,9})\Z"
)
SHA256_RE = re.compile(r"^[0-9a-f]{64}\Z")
TAG_RE = re.compile(r"^v([0-9]+)\.([0-9]+)\.([0-9]+)\Z")
ICON_RE = re.compile(r"^payload/(?:[^/\r\n]+/)*[^/\r\n]+\.png\Z")
ENTRYPOINT_RE = re.compile(r"^payload/(?:[^/\r\n]+/)*[^/\r\n]+\.qml\Z")
JSON_STR_TYPES = ("summary", "changelog", "screenshots", "icon_url")

CATEGORIES = ("app", "interface", "audio", "camera", "utility")
HOOKS = ("install.sh", "enable.sh", "apply.sh", "disable.sh", "uninstall.sh")
REQUIRED_MANIFEST_FIELDS = (
    "id", "name", "version", "category", "author", "description", "icon",
    "firmware", "hardware", "conflicts", "sha256", "requires_reboot",
    "settings_schema",
)
OPTIONAL_MANIFEST_FIELDS = (
    "summary", "changelog", "screenshots", "icon_url",
    "entrypoint", "depends", "lockstep", "min_manager",
    "hook_timeout_seconds", "prompts", "resources",
)
ALL_MANIFEST_FIELDS = set(REQUIRED_MANIFEST_FIELDS) | set(OPTIONAL_MANIFEST_FIELDS)
CATALOG_ONLY_FIELDS = {"example", "url"}
CATALOG_SIZE_FIELDS = ("download_bytes", "archive_bytes", "installed_bytes", "file_count")
PACKAGE_YAML_FIELDS = {
    "id", "name", "version", "author", "description", "category", "firmware",
    "icon", "hardware", "conflicts", "requires_reboot", "settings",
    "entrypoint", "depends", "lockstep", "min_manager",
    "hook_timeout_seconds", "prompts", "resources",
    "summary", "changelog", "screenshots", "icon_url",
}
PROMPT_TYPES = ("confirm", "select", "firmware_confirmation")
HOOK_TIMEOUT_MIN = 10
HOOK_TIMEOUT_MAX = 300
HOOK_TIMEOUT_DEFAULT = 60
RESOURCE_FIELDS = ("temporary_bytes", "persistent_bytes")
REPO_DEFAULTS_FIELDS = ("author", "firmware", "license", "version", "lockstep")
REPO_INHERITABLE_FIELDS = ("author", "firmware", "version")
CONTROL_FIELDS = {
    "toggle": {"key", "label", "type", "default"},
    "slider": {"key", "label", "type", "min", "max", "step", "default"},
    "select": {"key", "label", "type", "options", "default"},
}
NOOP_HOOK = b"#!/bin/sh\nexit 0\n"


class PublisherError(RuntimeError):
    """A publisher input, build, verification or release operation failed."""


def _fail(message: str) -> None:
    raise PublisherError(message)


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _is_int(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _nonempty_str(value: Any) -> bool:
    return isinstance(value, str) and value.strip() != ""


def _is_valid_https_url(value: Any, *, allow_loopback_http: bool = False) -> bool:
    if not isinstance(value, str):
        return False
    if any(ch.isspace() or ord(ch) < 0x20 or ord(ch) == 0x7f for ch in value):
        return False
    parsed = urllib.parse.urlsplit(value)
    if allow_loopback_http and parsed.scheme == "http" and parsed.hostname in (
        "127.0.0.1", "localhost", "::1"
    ):
        return parsed.netloc != ""
    if parsed.scheme != "https" or not parsed.netloc:
        return False
    if parsed.username is not None or parsed.password is not None:
        return False
    if parsed.fragment:
        return False
    return True


# ---------------------------------------------------------------------------
# Version and constraint helpers
# ---------------------------------------------------------------------------

def parse_version(value: Any, where: str = "version") -> tuple[int, int, int]:
    if not isinstance(value, str) or not VERSION_TEXT_RE.match(value):
        if isinstance(value, str) and re.match(r"^[0-9]+\.[0-9]+\.[0-9]+\Z", value):
            _fail(
                f"{where}: version {value!r} must use canonical decimal components "
                "(no leading zeros)"
            )
        _fail(f"{where}: version {value!r} must be three unsigned decimal components X.Y.Z")
    comps = tuple(int(p) for p in value.split("."))
    assert len(comps) == 3
    if any(c < 0 or c > MAX_VERSION_COMPONENT for c in comps):
        _fail(
            f"{where}: version {value!r} component exceeds 0-{MAX_VERSION_COMPONENT}"
        )
    return comps  # type: ignore[return-value]


def format_version(comps: tuple[int, int, int]) -> str:
    return f"{comps[0]}.{comps[1]}.{comps[2]}"


def canonical_version(value: Any, where: str = "version") -> str:
    return format_version(parse_version(value, where))


def _successor(v: tuple[int, int, int]) -> tuple[int, int, int] | None:
    a, b, c = v
    if c < MAX_VERSION_COMPONENT:
        return (a, b, c + 1)
    if b < MAX_VERSION_COMPONENT:
        return (a, b + 1, 0)
    if a < MAX_VERSION_COMPONENT:
        return (a + 1, 0, 0)
    return None


def _predecessor(v: tuple[int, int, int]) -> tuple[int, int, int] | None:
    a, b, c = v
    if c > 0:
        return (a, b, c - 1)
    if b > 0:
        return (a, b - 1, MAX_VERSION_COMPONENT)
    if a > 0:
        return (a - 1, MAX_VERSION_COMPONENT, MAX_VERSION_COMPONENT)
    return None


def _compare_op(op: str, left: tuple[int, int, int], right: tuple[int, int, int]) -> bool:
    if op == "=":
        return left == right
    if op == ">":
        return left > right
    if op == ">=":
        return left >= right
    if op == "<":
        return left < right
    if op == "<=":
        return left <= right
    raise ValueError(op)


def _parse_constraint_terms(
    value: Any, where: str
) -> list[tuple[str, tuple[int, int, int]]]:
    if not isinstance(value, str) or not value:
        _fail(f"{where}: constraint must be a nonempty string")
    if any(ch.isspace() for ch in value):
        _fail(f"{where}: constraint {value!r} must not contain spaces")
    raw_terms = value.split(",")
    terms: list[tuple[str, tuple[int, int, int]]] = []
    seen_canonical: set[str] = set()
    for raw in raw_terms:
        if not raw:
            _fail(f"{where}: constraint {value!r} contains an empty term")
        match = re.match(r"^(>=|<=|=|>|<)(.*)\Z", raw)
        if not match:
            _fail(
                f"{where}: constraint term {raw!r} must start with exactly one of "
                "=, >, >=, <, <="
            )
        op, version_text = match.group(1), match.group(2)
        if not version_text or not VERSION_TEXT_RE.match(version_text):
            _fail(
                f"{where}: constraint term {raw!r} must use a full X.Y.Z version "
                "without wildcards or suffixes"
            )
        comps = parse_version(version_text, where)
        canonical_term = op + format_version(comps)
        if canonical_term in seen_canonical:
            _fail(f"{where}: duplicate constraint term {canonical_term!r}")
        seen_canonical.add(canonical_term)
        terms.append((op, comps))
    return terms


def _constraint_solution(
    terms: list[tuple[str, tuple[int, int, int]]], where: str
) -> tuple[int, int, int]:
    eq_values = [v for op, v in terms if op == "="]
    if eq_values:
        target = eq_values[0]
        if any(v != target for v in eq_values):
            _fail(f"{where}: constraint has conflicting equality terms with no solution")
        if not all(_compare_op(op, target, v) for op, v in terms):
            _fail(f"{where}: constraint has no solution")
        return target
    lower: tuple[int, int, int] | None = None
    upper: tuple[int, int, int] | None = None
    impossible = False
    for op, v in terms:
        if op == ">=":
            cand = v
        elif op == ">":
            cand = _successor(v)
            if cand is None:
                impossible = True
                break
        elif op == "<=":
            cand = None
            upper = v if upper is None else min(upper, v)
        elif op == "<":
            cand = None
            pred = _predecessor(v)
            if pred is None:
                impossible = True
                break
            upper = pred if upper is None else min(upper, pred)
        else:
            raise AssertionError(op)
        if cand is not None:
            lower = cand if lower is None else max(lower, cand)
    if impossible:
        _fail(f"{where}: constraint has no solution")
    if lower is None:
        lower = (0, 0, 0)
    if upper is not None and lower > upper:
        _fail(f"{where}: constraint range has no solution")
    return lower


def validate_constraint(
    value: Any, where: str
) -> tuple[str, list[tuple[str, tuple[int, int, int]]]]:
    terms = _parse_constraint_terms(value, where)
    _constraint_solution(terms, where)
    canonical = ",".join(op + format_version(v) for op, v in terms)
    return canonical, terms


def version_satisfies_constraint(
    version: tuple[int, int, int], constraint_terms: list[tuple[str, tuple[int, int, int]]]
) -> bool:
    return all(_compare_op(op, version, bound) for op, bound in constraint_terms)


def version_satisfies(
    version: tuple[int, int, int], constraint_text: str, where: str = "constraint"
) -> bool:
    _, terms = validate_constraint(constraint_text, where)
    return version_satisfies_constraint(version, terms)


# ---------------------------------------------------------------------------
# Strict YAML subset parser (safe, stdlib only)
# ---------------------------------------------------------------------------

def _strip_yaml_comment(raw: str, where: str) -> str:
    in_single = False
    in_double = False
    i = 0
    while i < len(raw):
        ch = raw[i]
        if in_double:
            if ch == "\\":
                i += 2
                continue
            if ch == '"':
                in_double = False
        elif in_single:
            if ch == "'":
                if i + 1 < len(raw) and raw[i + 1] == "'":
                    i += 2
                    continue
                in_single = False
        else:
            if ch == '"':
                in_double = True
            elif ch == "'":
                in_single = True
            elif ch == "#" and (i == 0 or raw[i - 1] in " \t"):
                return raw[:i]
        i += 1
    if in_single or in_double:
        _fail(f"{where}: unterminated quoted string")
    return raw


class _FlowParser:
    def __init__(self, text: str, where: str):
        self.text = text
        self.where = where
        self.pos = 0
        self.n = len(text)

    def _err(self, message: str) -> None:
        _fail(f"{self.where}: {message}")

    def _skip_ws(self) -> None:
        while self.pos < self.n and self.text[self.pos] in " \t":
            self.pos += 1

    def parse(self) -> Any:
        value = self._parse_value()
        self._skip_ws()
        if self.pos != self.n:
            self._err(f"unexpected trailing characters {self.text[self.pos:]!r}")
        return value

    def _parse_value(self) -> Any:
        self._skip_ws()
        if self.pos >= self.n:
            self._err("expected a value")
        ch = self.text[self.pos]
        if ch == "[":
            return self._parse_seq()
        if ch == "{":
            return self._parse_map()
        if ch in "\"'":
            return self._parse_quoted()
        if ch in "&*!|>%@`?":
            self._err(f"unsupported YAML construct starting with {ch!r}")
        start = self.pos
        while self.pos < self.n and self.text[self.pos] not in ",]}":
            self.pos += 1
        raw = self.text[start:self.pos].strip()
        if not raw:
            self._err("empty flow scalar")
        return _parse_plain_scalar(raw, self.where)

    def _parse_quoted(self) -> str:
        quote = self.text[self.pos]
        self.pos += 1
        out: list[str] = []
        while self.pos < self.n:
            ch = self.text[self.pos]
            if quote == '"':
                if ch == "\\":
                    self.pos += 1
                    if self.pos >= self.n:
                        self._err("unterminated escape in quoted string")
                    esc = self.text[self.pos]
                    mapping = {
                        '"': '"', "\\": "\\", "/": "/", "n": "\n",
                        "r": "\r", "t": "\t", "b": "\b", "f": "\f",
                    }
                    if esc in mapping:
                        out.append(mapping[esc])
                        self.pos += 1
                    elif esc == "u":
                        hexpart = self.text[self.pos + 1:self.pos + 5]
                        if len(hexpart) != 4 or not re.match(r"^[0-9a-fA-F]{4}\Z", hexpart):
                            self._err("invalid \\u escape in quoted string")
                        out.append(chr(int(hexpart, 16)))
                        self.pos += 5
                    else:
                        self._err(f"unsupported escape \\{esc} in quoted string")
                    continue
                if ch == '"':
                    self.pos += 1
                    return "".join(out)
                if ord(ch) < 0x20:
                    self._err("control character in quoted string")
                out.append(ch)
                self.pos += 1
            else:
                if ch == "'":
                    if self.pos + 1 < self.n and self.text[self.pos + 1] == "'":
                        out.append("'")
                        self.pos += 2
                        continue
                    self.pos += 1
                    return "".join(out)
                if ord(ch) < 0x20:
                    self._err("control character in quoted string")
                out.append(ch)
                self.pos += 1
        self._err("unterminated quoted string")

    def _parse_seq(self) -> list[Any]:
        self.pos += 1  # [
        items: list[Any] = []
        self._skip_ws()
        if self.pos < self.n and self.text[self.pos] == "]":
            self.pos += 1
            return items
        while True:
            items.append(self._parse_value())
            self._skip_ws()
            if self.pos >= self.n:
                self._err("unterminated flow sequence")
            ch = self.text[self.pos]
            if ch == ",":
                self.pos += 1
                self._skip_ws()
                if self.pos < self.n and self.text[self.pos] == "]":
                    self._err("trailing comma in flow sequence")
                continue
            if ch == "]":
                self.pos += 1
                return items
            self._err(f"expected ',' or ']' in flow sequence, found {ch!r}")

    def _parse_map(self) -> dict[str, Any]:
        self.pos += 1  # {
        mapping: dict[str, Any] = {}
        self._skip_ws()
        if self.pos < self.n and self.text[self.pos] == "}":
            self.pos += 1
            return mapping
        while True:
            self._skip_ws()
            if self.pos >= self.n:
                self._err("unterminated flow mapping")
            key_where = self.where
            if self.text[self.pos] in "\"'":
                key = self._parse_quoted()
            else:
                start = self.pos
                while self.pos < self.n and self.text[self.pos] not in ":,{}[]":
                    self.pos += 1
                raw_key = self.text[start:self.pos].strip()
                if not raw_key:
                    self._err("empty flow mapping key")
                parsed_key = _parse_plain_scalar(raw_key, key_where)
                if not isinstance(parsed_key, str):
                    self._err(f"flow mapping key {raw_key!r} must be a string")
                key = parsed_key
            if not isinstance(key, str) or key == "":
                self._err("mapping keys must be nonempty strings")
            self._skip_ws()
            if self.pos >= self.n or self.text[self.pos] != ":":
                self._err(f"expected ':' after flow mapping key {key!r}")
            self.pos += 1
            if key in mapping:
                self._err(f"duplicate key {key!r}")
            value = self._parse_value()
            mapping[key] = value
            self._skip_ws()
            if self.pos >= self.n:
                self._err("unterminated flow mapping")
            ch = self.text[self.pos]
            if ch == ",":
                self.pos += 1
                self._skip_ws()
                if self.pos < self.n and self.text[self.pos] == "}":
                    self._err("trailing comma in flow mapping")
                continue
            if ch == "}":
                self.pos += 1
                return mapping
            self._err(f"expected ',' or '}}' in flow mapping, found {ch!r}")


def _parse_plain_scalar(raw: str, where: str) -> Any:
    if not raw:
        _fail(f"{where}: empty scalar")
    if any(ord(ch) < 0x20 or ord(ch) == 0x7f for ch in raw):
        _fail(f"{where}: control character in scalar {raw!r}")
    if ": " in raw or raw.endswith(":"):
        _fail(f"{where}: ambiguous plain scalar {raw!r} contains ': '")
    lowered = raw.lower()
    if raw in ("~", "null", "Null", "NULL"):
        _fail(f"{where}: null values are not supported (got {raw!r})")
    if lowered in ("yes", "no", "on", "off", "y", "n") or raw in (
        "True", "False", "TRUE", "FALSE"
    ):
        _fail(f"{where}: ambiguous implicit boolean {raw!r}; use true or false")
    if raw in ("true", "false"):
        return raw == "true"
    if re.match(r"^[+-]?[0-9][0-9_]*\Z", raw) and not re.match(r"^-?(0|[1-9][0-9]*)\Z", raw):
        _fail(f"{where}: ambiguous or unsupported integer {raw!r}")
    if re.match(r"^-?(0|[1-9][0-9]*)\Z", raw):
        return int(raw)
    if re.match(r"^[+-]?(?:[0-9]+\.[0-9]*|\.[0-9]+|[0-9]+[eE][+-]?[0-9]+)\Z", raw):
        _fail(f"{where}: floating point numbers are not supported ({raw!r})")
    if re.match(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}(?:[Tt ].*)?\Z", raw):
        _fail(f"{where}: implicit timestamp {raw!r} is not supported; quote it")
    if lowered in ("inf", "+inf", "-inf", "nan", ".inf", "-.inf"):
        _fail(f"{where}: non-finite numbers are not supported ({raw!r})")
    if raw[0] in "&*!|>%@`?,{}[]":
        _fail(f"{where}: unsupported YAML construct {raw!r}")
    if raw[0] in "-+":
        # Allow negative integers above, but reject arbitrary indicator-led scalars.
        if re.match(r"^-[A-Za-z]", raw) or raw.startswith("--"):
            _fail(f"{where}: unsupported YAML construct {raw!r}")
    return raw


def _split_block_entry(content: str, where: str) -> tuple[str, str]:
    in_single = False
    in_double = False
    depth = 0
    i = 0
    while i < len(content):
        ch = content[i]
        if in_double:
            if ch == "\\":
                i += 2
                continue
            if ch == '"':
                in_double = False
        elif in_single:
            if ch == "'":
                if i + 1 < len(content) and content[i + 1] == "'":
                    i += 2
                    continue
                in_single = False
        else:
            if ch == '"':
                in_double = True
            elif ch == "'":
                in_single = True
            elif ch in "[{":
                depth += 1
            elif ch in "]}":
                depth = max(0, depth - 1)
            elif ch == ":" and depth == 0:
                if i + 1 == len(content) or content[i + 1] in " \t":
                    key_raw = content[:i].strip()
                    rest = content[i + 1:].strip()
                    if not key_raw:
                        _fail(f"{where}: empty mapping key")
                    return key_raw, rest
        i += 1
    _fail(f"{where}: expected 'key: value' mapping entry, found {content!r}")


def _has_block_map_colon(content: str) -> bool:
    try:
        _split_block_entry(content, "")
        return True
    except PublisherError:
        return False


class StrictYamlParser:
    def __init__(self, text: str, filename: str = "<yaml>"):
        self.filename = filename
        if text.startswith("\ufeff"):
            _fail(f"{filename}: UTF-8 BOM is not supported")
        self.lines: list[tuple[int, str, int]] = []
        for lineno, raw in enumerate(text.splitlines(), 1):
            where = f"{filename}:{lineno}"
            if "\t" in raw:
                _fail(f"{where}: tab characters are not supported in this YAML subset")
            cleaned = _strip_yaml_comment(raw, where)
            if cleaned.strip() == "":
                continue
            indent = len(cleaned) - len(cleaned.lstrip(" "))
            content = cleaned[indent:].rstrip()
            if content.startswith("---") or content.startswith("..."):
                _fail(f"{where}: YAML document markers are not supported")
            if content[0] in "%":
                _fail(f"{where}: YAML directives are not supported")
            self.lines.append((indent, content, lineno))
        self.pos = 0

    def _where(self, lineno: int | None = None) -> str:
        if lineno is None:
            return self.filename
        return f"{self.filename}:{lineno}"

    def parse(self) -> dict[str, Any]:
        if not self.lines:
            _fail(f"{self.filename}: empty YAML document")
        if self.lines[0][0] != 0:
            _fail(f"{self._where(self.lines[0][2])}: top-level indentation must be 0")
        if len(self.lines) == 1 and self.lines[0][1][0] in "{[":
            value = _FlowParser(self.lines[0][1], self._where(self.lines[0][2])).parse()
            if not isinstance(value, dict):
                _fail(f"{self._where(self.lines[0][2])}: top-level YAML value must be a mapping")
            return value
        value, idx = self._parse_block(0, 0)
        if idx != len(self.lines):
            ind, content, lineno = self.lines[idx]
            _fail(f"{self._where(lineno)}: unexpected content {content!r}")
        if not isinstance(value, dict):
            _fail(f"{self.filename}: top-level YAML value must be a mapping")
        return value

    def _parse_block(self, idx: int, indent: int) -> tuple[Any, int]:
        ind, content, lineno = self.lines[idx]
        if ind != indent:
            _fail(f"{self._where(lineno)}: unexpected indentation")
        if content == "-" or content.startswith("- "):
            return self._parse_seq(idx, indent)
        return self._parse_map(idx, indent)

    def _parse_key(self, raw: str, lineno: int) -> str:
        where = self._where(lineno)
        text = raw.strip()
        if not text:
            _fail(f"{where}: empty mapping key")
        if text[0] in "\"'":
            parser = _FlowParser(text, where)
            value = parser.parse()
            if not isinstance(value, str):
                _fail(f"{where}: mapping key must be a string")
            key = value
        else:
            value = _parse_plain_scalar(text, where)
            if not isinstance(value, str):
                _fail(f"{where}: mapping key {text!r} must be a string")
            key = value
        if key == "":
            _fail(f"{where}: mapping key must be a nonempty string")
        return key

    def _parse_inline(self, text: str, lineno: int) -> Any:
        where = self._where(lineno)
        stripped = text.strip()
        if not stripped:
            _fail(f"{where}: expected a value")
        if stripped[0] in "[{\"'":
            return _FlowParser(stripped, where).parse()
        return _parse_plain_scalar(stripped, where)

    def _parse_map(
        self, idx: int, indent: int, initial: tuple[str, int] | None = None
    ) -> tuple[dict[str, Any], int]:
        result: dict[str, Any] = {}
        pending = initial
        while True:
            if pending is not None:
                content, lineno = pending
                pending = None
            else:
                if idx >= len(self.lines):
                    break
                cind, content, lineno = self.lines[idx]
                if cind < indent:
                    break
                if cind > indent:
                    _fail(f"{self._where(lineno)}: unexpected indentation")
                if content == "-" or content.startswith("- "):
                    if not result:
                        _fail(f"{self._where(lineno)}: expected a mapping, found a sequence")
                    break
                idx += 1
            key_raw, rest = _split_block_entry(content, self._where(lineno))
            key = self._parse_key(key_raw, lineno)
            if key in result:
                _fail(f"{self._where(lineno)}: duplicate key {key!r}")
            if rest == "":
                if idx < len(self.lines) and self.lines[idx][0] > indent:
                    value, idx = self._parse_block(idx, self.lines[idx][0])
                else:
                    _fail(
                        f"{self._where(lineno)}: key {key!r} has no value "
                        "(empty/null values are not supported)"
                    )
            else:
                value = self._parse_inline(rest, lineno)
            result[key] = value
        return result, idx

    def _parse_seq(self, idx: int, indent: int) -> tuple[list[Any], int]:
        result: list[Any] = []
        while idx < len(self.lines):
            cind, content, lineno = self.lines[idx]
            if cind < indent:
                break
            if cind > indent:
                _fail(f"{self._where(lineno)}: unexpected indentation")
            if not (content == "-" or content.startswith("- ")):
                break
            idx += 1
            if content == "-":
                rest = ""
                offset = indent + 1
            else:
                rest = content[1:].lstrip(" ")
                offset = indent + (len(content) - len(rest))
            if rest == "":
                if idx < len(self.lines) and self.lines[idx][0] > indent:
                    value, idx = self._parse_block(idx, self.lines[idx][0])
                else:
                    _fail(
                        f"{self._where(lineno)}: sequence item has no value "
                        "(empty/null values are not supported)"
                    )
                result.append(value)
            elif rest[0] in "{[":
                value = _FlowParser(rest, self._where(lineno)).parse()
                result.append(value)
            elif _has_block_map_colon(rest):
                virtual_indent = offset
                value, idx = self._parse_map(
                    idx, virtual_indent, initial=(rest, lineno)
                )
                result.append(value)
            else:
                value = self._parse_inline(rest, lineno)
                result.append(value)
        return result, idx


def parse_yaml_text(text: str, filename: str = "<yaml>") -> dict[str, Any]:
    if _sdk_yaml is not None:
        try:
            return _sdk_yaml.parse_yaml(text, filename=filename)
        except Exception as exc:
            _fail(f"{filename}: {exc}")
    return StrictYamlParser(text, filename).parse()


def parse_yaml_file(path: Path) -> dict[str, Any]:
    if _sdk_yaml is not None:
        try:
            return _sdk_yaml.load_yaml(path)
        except Exception as exc:
            _fail(f"{path}: {exc}")
    try:
        data = path.read_bytes()
    except OSError as exc:
        _fail(f"{path}: cannot read YAML: {exc}")
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as exc:
        _fail(f"{path}: not valid UTF-8: {exc}")
    return parse_yaml_text(text, str(path))


# ---------------------------------------------------------------------------
# Manifest / package YAML validation
# ---------------------------------------------------------------------------

def _validate_string_list(
    value: Any, where: str, *, allow_empty: bool, check_ids: bool = False
) -> list[str]:
    if not isinstance(value, list):
        _fail(f"{where}: must be an array")
    if not allow_empty and not value:
        _fail(f"{where}: must not be empty")
    result: list[str] = []
    seen: set[str] = set()
    for index, item in enumerate(value):
        if not _nonempty_str(item):
            _fail(f"{where}[{index}]: entries must be nonempty strings")
        if any(ord(ch) < 0x20 or ord(ch) == 0x7f for ch in item):
            _fail(f"{where}[{index}]: must not contain control characters")
        if check_ids and not ID_RE.match(item):
            _fail(f"{where}[{index}]: {item!r} is not a valid package id")
        if check_ids and item in seen:
            _fail(f"{where}[{index}]: duplicate entry {item!r}")
        seen.add(item)
        result.append(item)
    return result


def validate_settings_schema(schema: Any, where: str) -> list[dict[str, Any]]:
    if not isinstance(schema, list):
        _fail(f"{where}: settings must be an array")
    seen_keys: set[str] = set()
    cleaned: list[dict[str, Any]] = []
    for index, control in enumerate(schema):
        cw = f"{where}[{index}]"
        if not isinstance(control, dict):
            _fail(f"{cw}: control must be an object")
        ctype = control.get("type")
        if ctype not in CONTROL_FIELDS:
            _fail(
                f"{cw}.type: unknown control type {ctype!r} "
                "(toggle, slider and select are supported)"
            )
        if "key" not in control:
            _fail(f"{cw}.key: missing field")
        key = control["key"]
        if not isinstance(key, str) or not ID_RE.match(key):
            _fail(f"{cw}.key: {key!r} must match ^[a-z][a-z0-9_]{{0,63}}$")
        if key in seen_keys:
            _fail(f"{cw}.key: duplicate settings key {key!r}")
        seen_keys.add(key)
        allowed = CONTROL_FIELDS[ctype]
        unknown = set(control) - allowed
        if unknown:
            _fail(f"{cw}: unknown field {sorted(unknown)[0]!r}")
        missing = allowed - set(control)
        if missing:
            _fail(f"{cw}: missing field {sorted(missing)[0]!r}")
        if not _nonempty_str(control["label"]):
            _fail(f"{cw}.label: must be a nonempty string")
        default = control["default"]
        if ctype == "toggle":
            if not isinstance(default, bool):
                _fail(f"{cw}.default: toggle default must be a boolean")
        elif ctype == "slider":
            for field in ("min", "max", "step"):
                if not _is_int(control[field]):
                    _fail(f"{cw}.{field}: slider {field} must be an integer")
            low, high, step = control["min"], control["max"], control["step"]
            if step <= 0:
                _fail(f"{cw}.step: slider step must be positive")
            if low > high:
                _fail(f"{cw}.min: slider min must not exceed max")
            if not _is_int(default):
                _fail(f"{cw}.default: slider default must be an integer")
            if not (low <= default <= high):
                _fail(f"{cw}.default: slider default outside min/max")
            if (default - low) % step != 0:
                _fail(
                    f"{cw}.default: slider default {default} is not aligned to "
                    f"step {step} from min {low}"
                )
        elif ctype == "select":
            options = control["options"]
            if not isinstance(options, list) or not options:
                _fail(f"{cw}.options: select options must be a nonempty array")
            if not all(_nonempty_str(opt) for opt in options):
                _fail(f"{cw}.options: select options must be nonempty strings")
            if len(set(options)) != len(options):
                _fail(f"{cw}.options: select options must be unique")
            if default not in options:
                _fail(f"{cw}.default: select default must be one of its options")
        cleaned.append(dict(control))
    return cleaned


def _validate_changelog(value: Any, where: str) -> None:
    if isinstance(value, str):
        if not _nonempty_str(value):
            _fail(f"{where}: changelog must be a nonempty string")
        return
    if isinstance(value, list):
        if not value:
            _fail(f"{where}: changelog array must not be empty")
        all_strings = all(_nonempty_str(item) for item in value)
        all_objects = all(
            isinstance(item, dict)
            and set(item.keys()) == {"version", "notes"}
            and _nonempty_str(item.get("version"))
            and _nonempty_str(item.get("notes"))
            for item in value
        )
        if not (all_strings or all_objects):
            _fail(
                f"{where}: changelog array must contain nonempty strings or "
                "{version, notes} objects with nonempty strings"
            )
        return
    _fail(f"{where}: changelog must be a nonempty string or an array")


def _validate_optional_metadata(data: Mapping[str, Any], where: str) -> None:
    if "summary" in data and not _nonempty_str(data["summary"]):
        _fail(f"{where}.summary: must be a nonempty string")
    if "changelog" in data:
        _validate_changelog(data["changelog"], f"{where}.changelog")
    if "screenshots" in data:
        shots = data["screenshots"]
        if not isinstance(shots, list):
            _fail(f"{where}.screenshots: must be an array")
        if len(shots) > 4:
            _fail(f"{where}.screenshots: must contain at most 4 URLs")
        for index, shot in enumerate(shots):
            if not _is_valid_https_url(shot):
                _fail(
                    f"{where}.screenshots[{index}]: must be a valid https:// URL"
                )
    if "icon_url" in data and not _is_valid_https_url(data["icon_url"]):
        _fail(f"{where}.icon_url: must be a valid https:// URL")


def validate_depends(
    value: Any, pkg_id: str, where: str
) -> list[dict[str, str]]:
    if not isinstance(value, list):
        _fail(f"{where}: depends must be an array")
    seen: set[str] = set()
    result: list[dict[str, str]] = []
    for index, item in enumerate(value):
        iw = f"{where}[{index}]"
        if not isinstance(item, dict):
            _fail(f"{iw}: dependency must be an object with id and version")
        unknown = set(item) - {"id", "version"}
        if unknown:
            _fail(f"{iw}: unknown field {sorted(unknown)[0]!r}")
        for field in ("id", "version"):
            if field not in item:
                _fail(f"{iw}.{field}: missing field")
        dep_id = item["id"]
        if not isinstance(dep_id, str) or not ID_RE.match(dep_id):
            _fail(f"{iw}.id: {dep_id!r} is not a valid package id")
        if dep_id == pkg_id:
            _fail(f"{iw}.id: package must not depend on itself")
        if dep_id in seen:
            _fail(f"{iw}.id: duplicate dependency {dep_id!r}")
        seen.add(dep_id)
        canonical, _ = validate_constraint(item["version"], f"{iw}.version")
        dep_obj: dict[str, str] = {}
        for key in item:
            dep_obj[key] = canonical if key == "version" else item[key]
        result.append(dep_obj)
    return result


def validate_lockstep(
    value: Any,
    pkg_id: str,
    pkg_version: tuple[int, int, int],
    depends: list[dict[str, str]],
    where: str,
) -> list[str]:
    if not isinstance(value, list):
        _fail(f"{where}: lockstep must be an array")
    dep_map = {d["id"]: d["version"] for d in depends}
    seen: set[str] = set()
    result: list[str] = []
    for index, dep_id in enumerate(value):
        iw = f"{where}[{index}]"
        if not isinstance(dep_id, str) or not ID_RE.match(dep_id):
            _fail(f"{iw}: {dep_id!r} is not a valid package id")
        if dep_id == pkg_id:
            _fail(f"{iw}: lockstep must not reference the package itself")
        if dep_id in seen:
            _fail(f"{iw}: duplicate lockstep id {dep_id!r}")
        seen.add(dep_id)
        if dep_id not in dep_map:
            _fail(
                f"{iw}: lockstep id {dep_id!r} must also be a direct dependency in depends"
            )
        constraint = dep_map[dep_id]
        if not version_satisfies(pkg_version, constraint, f"{iw}.depends"):
            _fail(
                f"{iw}: lockstep requires {dep_id} == {format_version(pkg_version)}, "
                f"which contradicts depends constraint {constraint!r}"
            )
        result.append(dep_id)
    return result


def validate_hook_timeout_seconds(value: Any, where: str) -> int:
    if not _is_int(value):
        _fail(f"{where}: must be an integer between {HOOK_TIMEOUT_MIN} and {HOOK_TIMEOUT_MAX}")
    if not (HOOK_TIMEOUT_MIN <= value <= HOOK_TIMEOUT_MAX):
        _fail(f"{where}: must be between {HOOK_TIMEOUT_MIN} and {HOOK_TIMEOUT_MAX}")
    return value


def _validate_prompt_when(value: Any, where: str) -> Any:
    if isinstance(value, str):
        if not value.strip():
            _fail(f"{where}: when condition string must be nonempty")
        return value
    if isinstance(value, dict):
        if not value:
            _fail(f"{where}: when condition mapping must not be empty")
        for key, cond in value.items():
            if not _nonempty_str(key):
                _fail(f"{where}: when condition keys must be nonempty strings")
            if isinstance(cond, (bool, str)):
                if isinstance(cond, str) and not cond.strip():
                    _fail(f"{where}.{key}: must be a nonempty string")
            elif _is_int(cond):
                pass
            elif isinstance(cond, list) and cond and all(_nonempty_str(x) for x in cond):
                pass
            else:
                _fail(
                    f"{where}.{key}: must be a boolean, integer, nonempty string, "
                    "or nonempty list of strings"
                )
        return value
    _fail(f"{where}: when must be a nonempty string or mapping")


def validate_prompts(prompts: Any, where: str) -> list[dict[str, Any]]:
    if not isinstance(prompts, list):
        _fail(f"{where}: must be an array of prompt objects")
    seen_ids: set[str] = set()
    result: list[dict[str, Any]] = []
    for index, prompt in enumerate(prompts):
        pw = f"{where}[{index}]"
        if not isinstance(prompt, dict):
            _fail(f"{pw}: each prompt must be an object")
        for required in ("id", "type", "label"):
            if required not in prompt:
                _fail(f"{pw}.{required}: prompt is missing {required!r}")
        pid = prompt["id"]
        if not isinstance(pid, str) or not ID_RE.match(pid):
            _fail(f"{pw}.id: id {pid!r} must match ^[a-z][a-z0-9_]{{0,63}}$")
        if pid in seen_ids:
            _fail(f"{pw}.id: duplicate prompt id {pid!r}")
        seen_ids.add(pid)
        ptype = prompt["type"]
        if ptype not in PROMPT_TYPES:
            _fail(
                f"{pw}.type: unknown prompt type {ptype!r} "
                "(confirm, select and firmware_confirmation are supported)"
            )
        if not _nonempty_str(prompt["label"]):
            _fail(f"{pw}.label: label must be a nonempty string")
        allowed = {"id", "type", "label", "description", "required", "default", "persist", "when"}
        if ptype == "select":
            allowed.add("options")
            if "options" not in prompt:
                _fail(f"{pw}.options: select prompt is missing 'options'")
            options = prompt["options"]
            if not isinstance(options, list) or not options:
                _fail(f"{pw}.options: select options must be a nonempty array")
            for opt in options:
                if not _nonempty_str(opt):
                    _fail(f"{pw}.options: select options must be nonempty strings")
            if len(set(options)) != len(options):
                _fail(f"{pw}.options: select options must be unique")
        elif "options" in prompt:
            _fail(f"{pw}.options: options is only allowed for select prompts, not {ptype!r}")
        if "description" in prompt and not _nonempty_str(prompt["description"]):
            _fail(f"{pw}.description: description must be a nonempty string")
        for bfield in ("required", "persist"):
            if bfield in prompt and not isinstance(prompt[bfield], bool):
                _fail(f"{pw}.{bfield}: {bfield} must be a boolean")
        if "default" in prompt:
            default = prompt["default"]
            if ptype == "select":
                if not isinstance(default, str) or default not in prompt["options"]:
                    _fail(f"{pw}.default: select prompt default must be one of its options")
            else:
                if not isinstance(default, bool):
                    _fail(f"{pw}.default: {ptype} prompt default must be a boolean")
        if "when" in prompt:
            _validate_prompt_when(prompt["when"], f"{pw}.when")
        extra = sorted(set(prompt.keys()) - allowed)
        if extra:
            _fail(f"{pw}.{extra[0]}: unknown field on prompt")
        copied: dict[str, Any] = {}
        for k, v in prompt.items():
            if isinstance(v, list):
                copied[k] = list(v)
            elif isinstance(v, dict):
                copied[k] = {
                    dk: (list(dv) if isinstance(dv, list) else dv)
                    for dk, dv in v.items()
                }
            else:
                copied[k] = v
        result.append(copied)
    return result


def validate_resources(resources: Any, where: str) -> dict[str, int]:
    if not isinstance(resources, dict):
        _fail(f"{where}: must be an object")
    extra = sorted(set(resources.keys()) - set(RESOURCE_FIELDS))
    if extra:
        _fail(f"{where}.{extra[0]}: unknown field on resources")
    result: dict[str, int] = {}
    for field in RESOURCE_FIELDS:
        if field in resources:
            val = resources[field]
            if not _is_int(val) or val < 0:
                _fail(f"{where}.{field}: {field} must be a non-negative integer")
            result[field] = val
    return result


def validate_repo_defaults(data: Any, where: str = "repo.yml") -> dict[str, Any]:
    if not isinstance(data, dict):
        _fail(f"{where}: repo.yml root must be a mapping")
    extra = sorted(set(data.keys()) - set(REPO_DEFAULTS_FIELDS))
    if extra:
        _fail(f"{where}.{extra[0]}: unknown field in repo.yml")
    if "author" in data and not _nonempty_str(data["author"]):
        _fail(f"{where}.author: must be a nonempty string")
    if "license" in data and not _nonempty_str(data["license"]):
        _fail(f"{where}.license: must be a nonempty string")
    if "version" in data:
        canonical_version(data["version"], f"{where}.version")
    if "firmware" in data:
        _validate_string_list(data["firmware"], f"{where}.firmware", allow_empty=False)
    if "lockstep" in data and not isinstance(data["lockstep"], bool):
        _fail(f"{where}.lockstep: must be a boolean")
    return dict(data)


def load_repo_defaults(repo_root: Path) -> dict[str, Any]:
    repo_yml = Path(repo_root) / "repo.yml"
    try:
        info = repo_yml.lstat()
    except OSError:
        return {}
    if stat.S_ISLNK(info.st_mode) or not stat.S_ISREG(info.st_mode):
        _fail(f"{repo_yml}: repo.yml must be a regular file")
    if info.st_nlink > 1:
        _fail(f"{repo_yml}: repo.yml must not be a hardlink")
    data = parse_yaml_file(repo_yml)
    return validate_repo_defaults(data, str(repo_yml))


def apply_repo_defaults(
    yaml_data: Mapping[str, Any], repo_defaults: Mapping[str, Any] | None
) -> dict[str, Any]:
    merged = dict(yaml_data)
    if not repo_defaults:
        return merged
    for field in REPO_INHERITABLE_FIELDS:
        if field not in merged and field in repo_defaults:
            val = repo_defaults[field]
            merged[field] = list(val) if isinstance(val, list) else val
    return merged


def _validate_entrypoint_string(value: Any, where: str) -> str:
    if not isinstance(value, str) or not value:
        _fail(f"{where}: entrypoint must be a nonempty string")
    if "\r" in value or "\n" in value or "\0" in value or "\\" in value:
        _fail(f"{where}: entrypoint {value!r} contains an unsafe character")
    parts = value.split("/")
    if (
        not ENTRYPOINT_RE.match(value)
        or ".." in parts
        or any(part.startswith(".") for part in parts)
        or "//" in value
    ):
        _fail(
            f"{where}: entrypoint {value!r} must be a regular .qml file below payload/"
        )
    return value


def _validate_icon_string(value: Any, where: str) -> str:
    parts = value.split("/") if isinstance(value, str) else []
    if (
        not isinstance(value, str)
        or not ICON_RE.match(value)
        or ".." in parts
        or "\\" in value
        or "//" in value
        or any(part.startswith(".") for part in parts)
    ):
        _fail(f"{where}: icon {value!r} must be a relative PNG path under payload/")
    return value


def _validate_manifest_object(
    manifest: Any,
    where: str,
    *,
    payload_paths: set[str] | None = None,
    require_app_entrypoint: bool = False,
) -> None:
    if not isinstance(manifest, dict):
        _fail(f"{where}: manifest must be a JSON object")
    missing = [f for f in REQUIRED_MANIFEST_FIELDS if f not in manifest]
    if missing:
        _fail(f"{where}.{missing[0]}: missing required field")
    unknown = set(manifest) - ALL_MANIFEST_FIELDS
    if unknown:
        _fail(f"{where}.{sorted(unknown)[0]}: unknown field")
    pkg_id = manifest["id"]
    if not isinstance(pkg_id, str) or not ID_RE.match(pkg_id):
        _fail(f"{where}.id: {pkg_id!r} must match ^[a-z][a-z0-9_]{{0,63}}$")
    for field in ("name", "author", "description"):
        if not _nonempty_str(manifest[field]):
            _fail(f"{where}.{field}: must be a nonempty string")
    version_text = manifest["version"]
    canonical_version(version_text, f"{where}.version")
    if manifest["category"] not in CATEGORIES:
        _fail(
            f"{where}.category: must be one of {'|'.join(CATEGORIES)}"
        )
    icon = _validate_icon_string(manifest["icon"], f"{where}.icon")
    if payload_paths is not None and icon not in payload_paths:
        _fail(f"{where}.icon: {icon!r} is not present as a regular payload file")
    _validate_string_list(manifest["firmware"], f"{where}.firmware", allow_empty=False)
    _validate_string_list(manifest["hardware"], f"{where}.hardware", allow_empty=True)
    conflicts = manifest["conflicts"]
    if not isinstance(conflicts, list):
        _fail(f"{where}.conflicts: must be an array")
    for index, conflict in enumerate(conflicts):
        if not _nonempty_str(conflict):
            _fail(f"{where}.conflicts[{index}]: must be a nonempty string")
        if not ID_RE.match(conflict):
            _fail(f"{where}.conflicts[{index}]: {conflict!r} is not a valid package id")
        if conflict == pkg_id:
            _fail(f"{where}.conflicts: must not list the package's own id")
    if not isinstance(manifest["requires_reboot"], bool):
        _fail(f"{where}.requires_reboot: must be a boolean")
    sha = manifest["sha256"]
    if not isinstance(sha, str) or not SHA256_RE.match(sha):
        _fail(f"{where}.sha256: must be 64 lowercase hex characters")
    validate_settings_schema(manifest["settings_schema"], f"{where}.settings_schema")
    _validate_optional_metadata(manifest, where)
    entrypoint_present = "entrypoint" in manifest
    if entrypoint_present:
        if manifest["category"] != "app":
            _fail(f"{where}.entrypoint: entrypoint is only allowed for apps")
        ep = _validate_entrypoint_string(manifest["entrypoint"], f"{where}.entrypoint")
        if payload_paths is not None and ep not in payload_paths:
            _fail(f"{where}.entrypoint: {ep!r} is not present as a regular payload file")
    elif manifest["category"] == "app" and require_app_entrypoint:
        _fail(f"{where}.entrypoint: apps require an entrypoint below payload/")
    depends: list[dict[str, str]] = []
    if "depends" in manifest:
        depends = validate_depends(manifest["depends"], pkg_id, f"{where}.depends")
        validate_depends(manifest["depends"], pkg_id, f"{where}.depends")
    version_tuple = parse_version(version_text)
    if "lockstep" in manifest:
        validate_lockstep(
            manifest["lockstep"], pkg_id, version_tuple, depends, f"{where}.lockstep"
        )
    if "min_manager" in manifest:
        mm = manifest["min_manager"]
        canonical_version(mm, f"{where}.min_manager")
    if "hook_timeout_seconds" in manifest:
        validate_hook_timeout_seconds(
            manifest["hook_timeout_seconds"], f"{where}.hook_timeout_seconds"
        )
    if "prompts" in manifest:
        validate_prompts(manifest["prompts"], f"{where}.prompts")
    if "resources" in manifest:
        validate_resources(manifest["resources"], f"{where}.resources")


@dataclass
class PackageSource:
    directory: Path
    yaml_path: Path
    data: dict[str, Any]
    pkg_id: str
    version: str
    version_tuple: tuple[int, int, int]
    category: str
    icon: str
    entrypoint: str | None
    depends: list[dict[str, str]] | None
    lockstep: list[str] | None
    min_manager: str | None
    changelog: Any | None
    manifest_base: dict[str, Any]
    hook_timeout_seconds: int | None = None
    prompts: list[dict[str, Any]] | None = None
    resources: dict[str, int] | None = None


def _check_regular(path: Path, where: str) -> os.stat_result:
    try:
        info = path.lstat()
    except OSError as exc:
        _fail(f"{where}: missing or unreadable ({exc.strerror or exc})")
    if stat.S_ISLNK(info.st_mode):
        _fail(f"{where}: symlinks are not allowed")
    return info


def _walk_payload(payload_dir: Path, where: str) -> tuple[set[str], dict[str, Path]]:
    info = _check_regular(payload_dir, where)
    if not stat.S_ISDIR(info.st_mode):
        _fail(f"{where}: payload must be a directory")
    dirs: set[str] = {"payload"}
    files: dict[str, Path] = {}
    stack: list[tuple[Path, str]] = [(payload_dir, "payload")]
    count = 1
    while stack:
        current, rel_dir = stack.pop()
        try:
            children = sorted(current.iterdir(), key=lambda p: p.name)
        except OSError as exc:
            _fail(f"{where}: cannot list directory ({exc.strerror or exc})")
        for child in children:
            rel = f"{rel_dir}/{child.name}"
            cw = f"{where}/{rel}"
            if "\r" in child.name or "\n" in child.name or "\0" in child.name:
                _fail(f"{cw}: path contains CR/LF/NUL")
            if child.name in (".", "..") or "\\" in child.name or child.name.startswith("."):
                _fail(f"{cw}: unsafe payload path")
            try:
                rel.encode("utf-8")
            except UnicodeEncodeError:
                _fail(f"{cw}: path is not valid UTF-8")
            info = _check_regular(child, cw)
            count += 1
            if count > MAX_ENTRIES:
                _fail(f"{where}: payload exceeds {MAX_ENTRIES} entries")
            if stat.S_ISDIR(info.st_mode):
                dirs.add(rel)
                stack.append((child, rel))
            elif stat.S_ISREG(info.st_mode):
                if info.st_nlink > 1:
                    _fail(f"{cw}: hardlinks are not allowed")
                files[rel] = child
            else:
                _fail(f"{cw}: special files are not allowed")
    return dirs, files


def parse_package_source(
    pkg_dir: Path, *, repo_defaults: Mapping[str, Any] | None = None
) -> PackageSource:
    pkg_dir = Path(pkg_dir)
    where = str(pkg_dir)
    info = _check_regular(pkg_dir, where)
    if not stat.S_ISDIR(info.st_mode):
        _fail(f"{where}: package directory must be a directory")
    yaml_path = pkg_dir / "package.yml"
    yinfo = _check_regular(yaml_path, str(yaml_path))
    if not stat.S_ISREG(yinfo.st_mode):
        _fail(f"{yaml_path}: package.yml must be a regular file")
    if yinfo.st_nlink > 1:
        _fail(f"{yaml_path}: package.yml must not be a hardlink")
    # Mirror the SDK source layout contract before reading package code.
    for child in sorted(pkg_dir.iterdir(), key=lambda p: p.name):
        cinfo = _check_regular(child, str(child))
        name = child.name
        if name in ("package.yml", *HOOKS):
            if not stat.S_ISREG(cinfo.st_mode):
                _fail(f"{child}: source entry {name!r} must be a regular file")
            if cinfo.st_nlink > 1:
                _fail(f"{child}: source entry {name!r} must not be a hardlink")
        elif name == "payload":
            if not stat.S_ISDIR(cinfo.st_mode):
                _fail(f"{child}: payload must be a directory")
        elif name in ("tests", "dist"):
            if not stat.S_ISDIR(cinfo.st_mode):
                _fail(f"{child}: {name} source output entry must be a directory")
        else:
            _fail(
                f"{child}: undeclared source entry (only package.yml, optional hooks, "
                "payload/ and source-only tests/ are allowed)"
            )
    data = parse_yaml_file(yaml_path)
    yw = str(yaml_path)
    if not isinstance(data, dict):
        _fail(f"{yw}: top-level YAML value must be a mapping")
    unknown = set(data) - PACKAGE_YAML_FIELDS
    if unknown:
        _fail(f"{yw}: field {sorted(unknown)[0]!r}: unknown field")
    if repo_defaults:
        data = apply_repo_defaults(data, repo_defaults)
    for required in (
        "id", "name", "version", "author", "description", "category", "firmware"
    ):
        if required not in data:
            _fail(f"{yw}: field {required!r}: missing required field")
    pkg_id = data["id"]
    if not isinstance(pkg_id, str) or not ID_RE.match(pkg_id):
        _fail(f"{yw}: field 'id': {pkg_id!r} must match ^[a-z][a-z0-9_]{{0,63}}$")
    for field in ("name", "author", "description"):
        if not _nonempty_str(data[field]):
            _fail(f"{yw}: field {field!r}: must be a nonempty string")
    version_text = data["version"]
    version_tuple = parse_version(version_text, f"{yw}: field 'version'")
    version = format_version(version_tuple)
    category = data["category"]
    if category not in CATEGORIES:
        _fail(
            f"{yw}: field 'category': must be one of {'|'.join(CATEGORIES)}"
        )
    firmware = _validate_string_list(
        data["firmware"], f"{yw}: field 'firmware'", allow_empty=False
    )
    icon = data.get("icon", "payload/icon.png")
    icon = _validate_icon_string(icon, f"{yw}: field 'icon'")
    payload_dirs, payload_files = _walk_payload(pkg_dir / "payload", str(pkg_dir / "payload"))
    if icon not in payload_files:
        _fail(f"{yw}: field 'icon': {icon!r} is not an existing regular file under payload/")
    hardware = _validate_string_list(
        data.get("hardware", []), f"{yw}: field 'hardware'", allow_empty=True
    )
    raw_conflicts = data.get("conflicts", [])
    if not isinstance(raw_conflicts, list):
        _fail(f"{yw}: field 'conflicts': must be an array")
    conflicts: list[str] = []
    for index, conflict in enumerate(raw_conflicts):
        if not _nonempty_str(conflict):
            _fail(f"{yw}: field 'conflicts[{index}]': must be a nonempty string")
        if not ID_RE.match(conflict):
            _fail(f"{yw}: field 'conflicts[{index}]': {conflict!r} is not a valid package id")
        if conflict == pkg_id:
            _fail(f"{yw}: field 'conflicts': must not list the package's own id")
        conflicts.append(conflict)
    requires_reboot = data.get("requires_reboot", False)
    if not isinstance(requires_reboot, bool):
        _fail(f"{yw}: field 'requires_reboot': must be a boolean")
    settings_schema = validate_settings_schema(
        data.get("settings", []), f"{yw}: field 'settings'"
    )
    entrypoint_present = "entrypoint" in data
    entrypoint: str | None = None
    if entrypoint_present:
        if category != "app":
            _fail(f"{yw}: field 'entrypoint': entrypoint is only allowed for apps")
        entrypoint = _validate_entrypoint_string(
            data["entrypoint"], f"{yw}: field 'entrypoint'"
        )
        if entrypoint not in payload_files:
            _fail(
                f"{yw}: field 'entrypoint': {entrypoint!r} is not an existing regular "
                "file under payload/"
            )
    elif category == "app":
        _fail(f"{yw}: field 'entrypoint': apps require a .qml entrypoint below payload/")
    depends_present = "depends" in data
    depends: list[dict[str, str]] | None = None
    if depends_present:
        depends = validate_depends(data["depends"], pkg_id, f"{yw}: field 'depends'")
    lockstep_present = "lockstep" in data
    lockstep: list[str] | None = None
    if lockstep_present:
        lockstep = validate_lockstep(
            data["lockstep"],
            pkg_id,
            version_tuple,
            depends or [],
            f"{yw}: field 'lockstep'",
        )
    min_manager_present = "min_manager" in data
    min_manager: str | None = None
    if min_manager_present:
        mm = data["min_manager"]
        if not isinstance(mm, str):
            _fail(f"{yw}: field 'min_manager': must be a version string")
        min_manager = canonical_version(mm, f"{yw}: field 'min_manager'")

    hook_timeout_seconds: int | None = None
    if "hook_timeout_seconds" in data:
        hook_timeout_seconds = validate_hook_timeout_seconds(
            data["hook_timeout_seconds"], f"{yw}: field 'hook_timeout_seconds'"
        )
    prompts: list[dict[str, Any]] | None = None
    if "prompts" in data:
        prompts = validate_prompts(data["prompts"], f"{yw}: field 'prompts'")
    resources: dict[str, int] | None = None
    if "resources" in data:
        resources = validate_resources(data["resources"], f"{yw}: field 'resources'")

    # Optional metadata (validated under existing rules)
    for field in ("summary", "screenshots", "icon_url"):
        if field in data:
            _validate_optional_metadata({field: data[field]}, f"{yw}: field '{field}'")
    if "changelog" in data:
        _validate_changelog(data["changelog"], f"{yw}: field 'changelog'")
    # Validate optional manifest-shaped ordering/structure later after changelog merge.
    manifest_base: dict[str, Any] = {
        "id": pkg_id,
        "name": data["name"],
        "version": version,
        "category": category,
        "author": data["author"],
        "description": data["description"],
    }
    if "summary" in data:
        manifest_base["summary"] = data["summary"]
    if "screenshots" in data:
        manifest_base["screenshots"] = list(data["screenshots"])
    if "icon_url" in data:
        manifest_base["icon_url"] = data["icon_url"]
    manifest_base["icon"] = icon
    manifest_base["firmware"] = list(firmware)
    manifest_base["hardware"] = list(hardware)
    manifest_base["conflicts"] = list(conflicts)
    if entrypoint is not None:
        manifest_base["entrypoint"] = entrypoint
    if depends is not None:
        manifest_base["depends"] = depends
    if lockstep is not None:
        manifest_base["lockstep"] = lockstep
    if min_manager is not None:
        manifest_base["min_manager"] = min_manager
    if hook_timeout_seconds is not None:
        manifest_base["hook_timeout_seconds"] = hook_timeout_seconds
    if prompts is not None:
        manifest_base["prompts"] = prompts
    if resources is not None:
        manifest_base["resources"] = resources
    manifest_base["requires_reboot"] = requires_reboot
    manifest_base["settings_schema"] = settings_schema

    # Validate hooks if present, and reject unsafe entries in the source tree.
    for hook in HOOKS:
        hook_path = pkg_dir / hook
        if hook_path.exists() or hook_path.is_symlink():
            hinfo = _check_regular(hook_path, str(hook_path))
            if not stat.S_ISREG(hinfo.st_mode):
                _fail(f"{hook_path}: lifecycle hook must be a regular file")
            if hinfo.st_nlink > 1:
                _fail(f"{hook_path}: lifecycle hook must not be a hardlink")
            _check_shell_syntax(hook_path, hook)
    return PackageSource(
        directory=pkg_dir,
        yaml_path=yaml_path,
        data=data,
        pkg_id=pkg_id,
        version=version,
        version_tuple=version_tuple,
        category=category,
        icon=icon,
        entrypoint=entrypoint,
        depends=depends,
        lockstep=lockstep,
        min_manager=min_manager,
        changelog=data.get("changelog") if "changelog" in data else None,
        manifest_base=manifest_base,
        hook_timeout_seconds=hook_timeout_seconds,
        prompts=prompts,
        resources=resources,
    )


def _check_shell_syntax(path: Path, label: str) -> None:
    proc = subprocess.run(
        ["sh", "-n", str(path)], stdout=subprocess.PIPE, stderr=subprocess.PIPE
    )
    if proc.returncode != 0:
        detail = proc.stderr.decode("utf-8", "replace").strip()
        _fail(f"{label}: fails sh -n" + (f": {detail}" if detail else ""))


# ---------------------------------------------------------------------------
# Changelog parsing, merging and manifest/archive construction
# ---------------------------------------------------------------------------

def _changelog_is_legacy(value: Any, where: str) -> bool:
    if isinstance(value, str):
        if not _nonempty_str(value):
            _fail(f"{where}: changelog must be a nonempty string")
        return True
    if isinstance(value, list) and value and all(isinstance(item, str) for item in value):
        if not all(_nonempty_str(item) for item in value):
            _fail(f"{where}: changelog entries must be nonempty strings")
        return True
    return False


def _legacy_notes(value: Any, where: str) -> list[str]:
    if isinstance(value, str):
        return [value]
    return list(value)


def _object_entries(value: Any, where: str) -> list[dict[str, str]]:
    if value is None:
        return []
    if _changelog_is_legacy(value, where):
        return []
    if isinstance(value, list):
        out: list[dict[str, str]] = []
        for index, item in enumerate(value):
            if not isinstance(item, dict) or set(item) != {"version", "notes"}:
                _fail(f"{where}[{index}]: invalid changelog entry")
            if not _nonempty_str(item.get("version")) or not _nonempty_str(item.get("notes")):
                _fail(f"{where}[{index}]: invalid changelog entry")
            out.append({"version": item["version"], "notes": item["notes"]})
        return out
    _fail(f"{where}: invalid changelog")


def merge_changelog(
    source: PackageSource,
    prior_entry: dict[str, Any] | None,
    release_notes: str | None,
    where: str,
) -> Any | None:
    version = source.version
    source_cl = source.changelog
    prior_cl = prior_entry.get("changelog") if prior_entry else None
    prior_version = prior_entry.get("version") if prior_entry else None

    source_objects = _object_entries(source_cl, f"{where}.changelog")
    prior_objects = _object_entries(prior_cl, f"{where}.prior_changelog")
    source_legacy = (
        _legacy_notes(source_cl, f"{where}.changelog")
        if source_cl is not None and _changelog_is_legacy(source_cl, f"{where}.changelog")
        else []
    )
    prior_legacy = (
        _legacy_notes(prior_cl, f"{where}.prior_changelog")
        if prior_cl is not None and _changelog_is_legacy(prior_cl, f"{where}.prior_changelog")
        else []
    )

    # Contradictory versioned metadata checks across provided changelogs.
    by_version: dict[str, str] = {}
    for entries, label in ((source_objects, "package.yml"), (prior_objects, "prior catalog")):
        for entry in entries:
            if entry["version"] in by_version and by_version[entry["version"]] != entry["notes"]:
                _fail(
                    f"{where}.changelog: contradictory notes for version "
                    f"{entry['version']} between {label} and existing metadata"
                )
            by_version[entry["version"]] = entry["notes"]

    if release_notes is not None:
        if version in by_version and by_version[version] != release_notes:
            _fail(
                f"{where}.changelog: release notes for {version} contradict existing "
                "package.yml or prior catalog changelog"
            )
        by_version[version] = release_notes

    # Unchanged package version: preserve the prior representation exactly where
    # possible so unchanged archive bytes remain reproducible.
    if prior_entry is not None and prior_version == version:
        prior_has_current = any(e["version"] == version for e in prior_objects)
        if release_notes is None or (
            prior_has_current and by_version.get(version) == release_notes
        ):
            if prior_cl is not None:
                return prior_cl
            if source_cl is not None:
                return source_cl
            return None

    # Build a merged object list: current release entry first, then prior object
    # entries, source object entries, and finally any legacy string notes (which
    # have no explicit version and are preserved as objects when conversion is
    # required by adding a new versioned entry).
    merged: list[dict[str, str]] = []
    seen: dict[str, str] = {}
    if release_notes is not None and version not in {
        e["version"] for e in prior_objects + source_objects
    }:
        merged.append({"version": version, "notes": release_notes})
        seen[version] = release_notes
    for entries in (prior_objects, source_objects):
        for entry in entries:
            ver = entry["version"]
            notes = entry["notes"]
            if ver in seen:
                if seen[ver] != notes:
                    _fail(f"{where}.changelog: contradictory changelog entry {ver}")
                continue
            seen[ver] = notes
            merged.append({"version": ver, "notes": notes})
    legacy_fallback_prior = str(prior_version or "0.0.0")
    for notes in prior_legacy:
        merged.append({"version": legacy_fallback_prior, "notes": notes})
    for notes in source_legacy:
        merged.append({"version": "0.0.0", "notes": notes})

    if not merged:
        if release_notes is None:
            if prior_cl is not None:
                return prior_cl
            if source_cl is not None:
                return source_cl
        else:
            return [{"version": version, "notes": release_notes}]
        return None
    # If no new release entry was added and there is a single legacy form,
    # keep its original representation to avoid changing unchanged archives.
    if release_notes is None and not prior_objects and not source_objects:
        if prior_cl is not None and source_cl is None:
            return prior_cl
        if source_cl is not None and prior_cl is None:
            return source_cl
    if release_notes is None and source_cl is not None and prior_cl is None and not prior_objects:
        return source_cl
    if release_notes is None and prior_cl is not None and source_cl is None and not source_objects:
        return prior_cl
    return merged

def parse_release_changelog(
    markdown: str, tag: str, sources: list[PackageSource]
) -> tuple[str, dict[str, str | None]]:
    tag_match = TAG_RE.match(tag)
    if not tag_match:
        _fail(f"tag {tag!r}: must be vX.Y.Z")
    tag_version = format_version(
        (
            int(tag_match.group(1)),
            int(tag_match.group(2)),
            int(tag_match.group(3)),
        )
    )
    parse_version(tag_version, f"tag {tag!r}")
    if tag != "v" + tag_version:
        _fail(f"tag {tag!r}: must use canonical decimal version")
    lines = markdown.splitlines()
    heading_re = re.compile(r"^## v([0-9]+\.[0-9]+\.[0-9]+)\s*$")
    matches: list[int] = []
    for idx, line in enumerate(lines):
        m = heading_re.match(line)
        if m:
            if m.group(1) == tag_version:
                matches.append(idx)
    if not matches:
        _fail(f"changelog: missing heading '## {tag}' for release notes")
    if len(matches) > 1:
        _fail(f"changelog: duplicate heading '## {tag}'")
    start = matches[0] + 1
    end = len(lines)
    for idx in range(start, len(lines)):
        if lines[idx].startswith("## ") and not lines[idx].startswith("### "):
            end = idx
            break
    section_lines = lines[start:end]
    body = "\n".join(section_lines).strip()
    if not body:
        _fail(f"changelog: heading '## {tag}' has empty release notes")
    selected_ids = {s.pkg_id: s for s in sources}
    parsed: dict[str, str | None] = {}
    current: str | None = None
    current_lines: list[str] = []
    section_header_re = re.compile(
        r"^### ([a-z][a-z0-9_]{0,63}) ([0-9]+\.[0-9]+\.[0-9]+)\s*$"
    )

    def flush() -> None:
        nonlocal current, current_lines
        if current is not None:
            notes = "\n".join(current_lines).strip()
            parsed[current] = notes if notes else None
        current = None
        current_lines = []

    for offset, line in enumerate(section_lines, start + 1):
        if line.startswith("### "):
            flush()
            match = section_header_re.match(line)
            if not match:
                _fail(
                    f"changelog:{offset}: malformed package section heading {line!r} "
                    "(expected '### ID X.Y.Z')"
                )
            pkg_id = match.group(1)
            heading_version = match.group(2)
            try:
                canonical = format_version(parse_version(heading_version))
            except PublisherError as exc:
                _fail(f"changelog:{offset}: {exc}")
            if canonical != heading_version:
                _fail(
                    f"changelog:{offset}: heading version {heading_version!r} must be canonical"
                )
            if pkg_id not in selected_ids:
                _fail(
                    f"changelog:{offset}: package section {pkg_id!r} is not a selected package"
                )
            if pkg_id in parsed:
                _fail(f"changelog:{offset}: duplicate section for package {pkg_id!r}")
            if heading_version != selected_ids[pkg_id].version:
                _fail(
                    f"changelog:{offset}: section version {heading_version} for "
                    f"{pkg_id} contradicts package.yml version {selected_ids[pkg_id].version}"
                )
            current = pkg_id
            current_lines = []
        elif current is not None:
            current_lines.append(line)
        elif line.strip():
            # Prose under ## vX.Y.Z before any ### section is allowed as release
            # notes but not assigned to any package.
            continue
    flush()
    missing = sorted(set(selected_ids) - set(parsed))
    if missing:
        _fail(
            f"changelog: missing package section(s) under '## {tag}': {', '.join(missing)}"
        )
    return body, parsed


def compute_payload_sha256(files: Mapping[str, bytes]) -> str:
    payload_names = sorted(
        (name for name in files if name.startswith("payload/")),
        key=lambda p: p.encode("utf-8"),
    )
    if not payload_names:
        _fail("package has no regular files under payload/")
    stream = io.BytesIO()
    for name in payload_names:
        stream.write(f"{_sha256(files[name])}  {name}\n".encode("utf-8"))
    return _sha256(stream.getvalue())


def _collect_package_for_archive(source: PackageSource) -> tuple[set[str], dict[str, bytes], dict[str, bytes]]:
    pkg_dir = source.directory
    dirs, payload_paths = _walk_payload(pkg_dir / "payload", str(pkg_dir / "payload"))
    payload_files: dict[str, bytes] = {}
    total = 0
    for rel, path in sorted(payload_paths.items(), key=lambda item: item[0].encode("utf-8")):
        try:
            data = path.read_bytes()
        except OSError as exc:
            _fail(f"{path}: cannot read payload file ({exc.strerror or exc})")
        total += len(data)
        if total > MAX_UNCOMPRESSED_BYTES:
            _fail(f"{pkg_dir}: package exceeds {MAX_UNCOMPRESSED_BYTES} uncompressed bytes")
        payload_files[rel] = data
    hooks: dict[str, bytes] = {}
    for hook in HOOKS:
        path = pkg_dir / hook
        if path.exists() or path.is_symlink():
            _check_regular(path, str(path))
            if not path.is_file():
                _fail(f"{path}: lifecycle hook must be a regular file")
            try:
                hooks[hook] = path.read_bytes()
            except OSError as exc:
                _fail(f"{path}: cannot read hook ({exc.strerror or exc})")
        else:
            hooks[hook] = NOOP_HOOK
    return dirs, payload_files, hooks


def _build_archive_bytes(
    dirs: set[str], files: Mapping[str, bytes], modes: Mapping[str, int]
) -> bytes:
    entries: list[tuple[str, str | None]] = []
    for rel in dirs:
        entries.append((rel, None))
    for rel in files:
        entries.append((rel, rel))
    entries.sort(key=lambda item: item[0].encode("utf-8"))
    if len(entries) > MAX_ENTRIES:
        _fail(f"archive exceeds {MAX_ENTRIES} entries")
    tar_buf = io.BytesIO()
    with tarfile.open(fileobj=tar_buf, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        for arcname, rel_file in entries:
            info = tarfile.TarInfo(arcname)
            info.mtime = 0
            info.uid = info.gid = 0
            info.uname = info.gname = "root"
            if rel_file is None:
                info.type = tarfile.DIRTYPE
                info.mode = 0o755
                info.size = 0
                tar.addfile(info)
            else:
                data = files[rel_file]
                info.type = tarfile.REGTYPE
                info.mode = modes.get(arcname, 0o644)
                info.size = len(data)
                tar.addfile(info, io.BytesIO(data))
                if tar_buf.tell() > MAX_UNCOMPRESSED_BYTES:
                    _fail(f"uncompressed archive exceeds {MAX_UNCOMPRESSED_BYTES} bytes")
    tar_bytes = tar_buf.getvalue()
    if len(tar_bytes) > MAX_UNCOMPRESSED_BYTES:
        _fail(f"uncompressed archive exceeds {MAX_UNCOMPRESSED_BYTES} bytes")
    gz_buf = io.BytesIO()
    with gzip.GzipFile(filename="", mode="wb", compresslevel=9, mtime=0, fileobj=gz_buf) as gz:
        gz.write(tar_bytes)
    result = gz_buf.getvalue()
    if len(result) > MAX_COMPRESSED_BYTES:
        _fail(f"compressed archive exceeds {MAX_COMPRESSED_BYTES} bytes")
    return result


def _yaml_scalar(value: Any) -> str:
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, int) and not isinstance(value, bool):
        return str(value)
    if isinstance(value, str):
        return json.dumps(value, ensure_ascii=False)
    if value is None:
        return "null"
    _fail(f"unsupported YAML scalar value {value!r}")


def _serialize_package_yaml(data: Mapping[str, Any]) -> bytes:
    lines: list[str] = []
    for key, value in data.items():
        if not re.match(r"^[A-Za-z_][A-Za-z0-9_-]*\Z", str(key)):
            _fail(f"cannot serialize YAML key {key!r}")
        if isinstance(value, (dict, list)):
            lines.append(
                f"{key}: "
                + json.dumps(value, ensure_ascii=False, separators=(", ", ": "))
            )
        else:
            lines.append(f"{key}: {_yaml_scalar(value)}")
    return ("\n".join(lines) + "\n").encode("utf-8")


def _manifest_from_source(
    source: PackageSource, changelog_value: Any | None, payload_sha: str
) -> dict[str, Any]:
    manifest: dict[str, Any] = {}
    manifest["id"] = source.pkg_id
    manifest["name"] = source.data["name"]
    manifest["version"] = source.version
    manifest["author"] = source.data["author"]
    manifest["description"] = source.data["description"]
    manifest["category"] = source.category
    manifest["icon"] = source.icon
    manifest["firmware"] = list(source.data["firmware"])
    manifest["hardware"] = list(source.data.get("hardware", []))
    manifest["conflicts"] = list(source.data.get("conflicts", []))
    manifest["requires_reboot"] = bool(source.data.get("requires_reboot", False))
    manifest["settings_schema"] = [
        dict(control) for control in source.manifest_base["settings_schema"]
    ]
    if "summary" in source.data:
        manifest["summary"] = source.data["summary"]
    if changelog_value is not None:
        manifest["changelog"] = changelog_value
    if "screenshots" in source.data:
        manifest["screenshots"] = list(source.data["screenshots"])
    if "icon_url" in source.data:
        manifest["icon_url"] = source.data["icon_url"]
    if source.entrypoint is not None:
        manifest["entrypoint"] = source.entrypoint
    if source.depends is not None:
        manifest["depends"] = [dict(d) for d in source.depends]
    if source.lockstep is not None:
        manifest["lockstep"] = list(source.lockstep)
    if source.min_manager is not None:
        manifest["min_manager"] = source.min_manager
    if source.hook_timeout_seconds is not None:
        manifest["hook_timeout_seconds"] = source.hook_timeout_seconds
    if source.prompts is not None:
        manifest["prompts"] = [dict(p) for p in source.prompts]
    if source.resources is not None:
        manifest["resources"] = dict(source.resources)
    manifest["sha256"] = payload_sha
    return manifest


def _compile_with_sdk(
    source: PackageSource, yaml_data: Mapping[str, Any]
) -> tuple[dict[str, Any], bytes, bytes, str, str]:
    assert _sdk_build is not None
    original_yaml = source.yaml_path.read_bytes()
    serialized = _serialize_package_yaml(yaml_data)
    with tempfile.TemporaryDirectory(prefix="nactopus-publish-src-") as td:
        if original_yaml == serialized:
            build_dir = source.directory
            tmp_owned = False
        else:
            build_dir = Path(td) / source.pkg_id
            build_dir.mkdir(parents=True, exist_ok=True)
            (build_dir / "package.yml").write_bytes(serialized)
            for hook in HOOKS:
                hp = source.directory / hook
                if hp.exists() and not hp.is_symlink():
                    (build_dir / hook).write_bytes(hp.read_bytes())
            shutil.copytree(source.directory / "payload", build_dir / "payload")
            tmp_owned = True
        try:
            compiled = _sdk_build.compile_package(build_dir)
        except Exception as exc:
            _fail(f"{source.yaml_path}: {exc}")
        if isinstance(compiled.manifest, dict):
            manifest = compiled.manifest
        else:
            manifest = dict(compiled.manifest)
        manifest_bytes = compiled.manifest_bytes
        archive_bytes = compiled.archive_bytes
        payload_sha = compiled.payload_sha256
        archive_sha = compiled.archive_sha256
    return manifest, manifest_bytes, archive_bytes, payload_sha, archive_sha


def compile_package(
    source: PackageSource,
    changelog_value: Any | None,
) -> tuple[dict[str, Any], bytes, bytes, str, str]:
    dirs, payload_files, hooks = _collect_package_for_archive(source)
    all_payload_paths = set(payload_files)
    if source.icon not in all_payload_paths:
        _fail(f"{source.yaml_path}: field 'icon': missing file {source.icon!r}")
    if source.entrypoint is not None and source.entrypoint not in all_payload_paths:
        _fail(
            f"{source.yaml_path}: field 'entrypoint': missing file {source.entrypoint!r}"
        )
    payload_sha = compute_payload_sha256(payload_files)
    manifest = _manifest_from_source(source, changelog_value, payload_sha)
    _validate_manifest_object(
        manifest,
        str(source.yaml_path),
        payload_paths=all_payload_paths,
        require_app_entrypoint=True,
    )
    if _sdk_build is not None:
        # Compile an equivalent source through the SDK so archive bytes are
        # identical to `nactopus build` for the same effective package.yml.
        yaml_data = dict(source.data)
        if changelog_value is None:
            yaml_data.pop("changelog", None)
        else:
            yaml_data["changelog"] = changelog_value
        sdk_manifest, manifest_bytes, archive_bytes, sdk_payload_sha, sdk_archive_sha = (
            _compile_with_sdk(source, yaml_data)
        )
        if sdk_manifest != manifest:
            differing = sorted(
                set(sdk_manifest) ^ set(manifest)
                | {
                    k
                    for k in set(sdk_manifest) & set(manifest)
                    if sdk_manifest[k] != manifest[k]
                }
            )
            _fail(
                f"{source.yaml_path}: internal manifest mismatch with SDK at "
                f"{differing[0] if differing else 'manifest'}"
            )
        return sdk_manifest, manifest_bytes, archive_bytes, sdk_payload_sha, sdk_archive_sha
    manifest_bytes = (
        json.dumps(manifest, indent=2, ensure_ascii=False, allow_nan=False) + "\n"
    ).encode("utf-8")
    files: dict[str, bytes] = {"manifest.json": manifest_bytes}
    files.update(hooks)
    files.update(payload_files)
    modes: dict[str, int] = {}
    for hook in HOOKS:
        modes[hook] = 0o755
    archive_bytes = _build_archive_bytes(dirs, files, modes)
    archive_sha = _sha256(archive_bytes)
    return manifest, manifest_bytes, archive_bytes, payload_sha, archive_sha

def _measure_archive_sizes(
    archive_bytes: bytes,
    files_in_archive: Mapping[str, bytes] | None = None,
) -> dict[str, int]:
    """Compute deterministic catalog size metadata from archive bytes."""
    download_bytes = len(archive_bytes)
    decompressed = 0
    try:
        with gzip.GzipFile(fileobj=io.BytesIO(archive_bytes), mode="rb") as gz:
            while True:
                chunk = gz.read(65536)
                if not chunk:
                    break
                decompressed += len(chunk)
                if decompressed > MAX_UNCOMPRESSED_BYTES:
                    _fail(
                        f"uncompressed archive exceeds {MAX_UNCOMPRESSED_BYTES} bytes"
                    )
    except OSError as exc:
        _fail(f"cannot decompress archive to compute size metadata: {exc}")
    if files_in_archive is None:
        files_in_archive, _, _ = inspect_archive(archive_bytes, "archive")
    payload_files = {
        name: data
        for name, data in files_in_archive.items()
        if name.startswith("payload/")
    }
    return {
        "download_bytes": download_bytes,
        "archive_bytes": decompressed,
        "installed_bytes": sum(len(data) for data in payload_files.values()),
        "file_count": len(payload_files),
    }


def build_catalog_entry(
    manifest: Mapping[str, Any],
    payload_sha: str,
    archive_sha: str,
    url: str,
    *,
    archive_bytes: bytes | None = None,
) -> dict[str, Any]:
    entry: dict[str, Any] = {}
    for key, value in manifest.items():
        if key == "sha256":
            entry["payload_sha256"] = payload_sha
        else:
            entry[key] = value
    entry["example"] = False
    entry["url"] = url
    entry["sha256"] = archive_sha
    if archive_bytes is not None:
        sizes = _measure_archive_sizes(archive_bytes)
        for field in CATALOG_SIZE_FIELDS:
            entry[field] = sizes[field]
    return entry


def validate_catalog_dependencies(entries: list[dict[str, Any]], where: str) -> None:
    by_id: dict[str, dict[str, Any]] = {}
    for entry in entries:
        by_id[entry["id"]] = entry
    for entry in entries:
        pkg_id = entry["id"]
        version = parse_version(entry["version"], f"{where}.{pkg_id}.version")
        depends = entry.get("depends") or []
        for dep in depends:
            dep_id = dep["id"]
            if dep_id not in by_id:
                _fail(
                    f"{where}.{pkg_id}.depends: dependency {dep_id!r} is missing from the catalog"
                )
            dep_version = parse_version(
                by_id[dep_id]["version"], f"{where}.{dep_id}.version"
            )
            constraint, _ = validate_constraint(
                dep["version"], f"{where}.{pkg_id}.depends.{dep_id}"
            )
            if not version_satisfies(dep_version, constraint, f"{where}.{pkg_id}.depends.{dep_id}"):
                _fail(
                    f"{where}.{pkg_id}.depends: requires {dep_id} {constraint}, "
                    f"but catalog provides {format_version(dep_version)}"
                )
        for dep_id in entry.get("lockstep") or []:
            if dep_id not in by_id:
                _fail(
                    f"{where}.{pkg_id}.lockstep: dependency {dep_id!r} is missing from the catalog"
                )
            if by_id[dep_id]["version"] != entry["version"]:
                _fail(
                    f"{where}.{pkg_id}.lockstep: requires {dep_id} == {entry['version']}, "
                    f"but catalog provides {by_id[dep_id]['version']}"
                )


def build_catalog_bytes(repo_meta: dict[str, Any], entries: list[dict[str, Any]]) -> bytes:
    catalog = {
        "schema_version": 1,
        "repo": repo_meta,
        "packages": sorted(entries, key=lambda e: e["id"]),
    }
    return (
        json.dumps(catalog, indent=2, ensure_ascii=False, allow_nan=False) + "\n"
    ).encode("utf-8")


def build_checksums(files: Mapping[str, bytes]) -> bytes:
    names = sorted(name for name in files if name != "SHA256SUMS")
    lines = "".join(f"{_sha256(files[name])}  {name}\n" for name in names)
    return lines.encode("utf-8")


# ---------------------------------------------------------------------------
# OpenSSL signing and fingerprints
# ---------------------------------------------------------------------------

def _openssl(args: list[str], *, input_bytes: bytes | None = None, what: str) -> bytes:
    kwargs: dict[str, Any] = {}
    if input_bytes is not None:
        kwargs["input"] = input_bytes
    else:
        kwargs["stdin"] = subprocess.DEVNULL
    try:
        proc = subprocess.run(
            ["openssl", *args],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            **kwargs,
        )
    except OSError as exc:
        _fail(f"{what}: unable to execute openssl: {exc}")
    if proc.returncode != 0:
        detail = proc.stderr.decode("utf-8", "replace").strip().splitlines()
        tail = detail[-1] if detail else f"exit {proc.returncode}"
        _fail(f"{what}: openssl failed: {tail}")
    return proc.stdout


def _write_private_file(path: Path, data: bytes) -> None:
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
    fd = os.open(path, flags, 0o600)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "wb", closefd=False) as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
    finally:
        os.close(fd)


@contextlib.contextmanager
def signing_key_context() -> Iterator[Path | None]:
    """Yield a validated private key path when signing is configured, else None.

    Reads NACTOPUS_SIGNING_KEY_PEM only. An unset or empty value selects
    unsigned mode. Any nonempty invalid key fails rather than falling back to
    unsigned output. Temporary key files use mode 0600 in a 0700 directory and
    are removed in the finally block.
    """
    pem = os.environ.get("NACTOPUS_SIGNING_KEY_PEM")
    if pem is None or pem == "":
        yield None
        return
    if not isinstance(pem, str) or "PRIVATE KEY" not in pem:
        _fail(
            "NACTOPUS_SIGNING_KEY_PEM: invalid signing key: "
            "does not contain a PEM private key"
        )
    temp_dir = Path(tempfile.mkdtemp(prefix="nactopus-publisher-"))
    previous_sigterm = None
    previous_sigint = None
    try:
        os.chmod(temp_dir, 0o700)
        if threading_current_main():
            def _cleanup_signal(signum, frame):
                raise KeyboardInterrupt(f"terminated by signal {signum}")
            try:
                previous_sigterm = signal.getsignal(signal.SIGTERM)
                previous_sigint = signal.getsignal(signal.SIGINT)
                signal.signal(signal.SIGTERM, _cleanup_signal)
                signal.signal(signal.SIGINT, _cleanup_signal)
            except (ValueError, OSError):
                previous_sigterm = previous_sigint = None
        key_path = temp_dir / "signing-key.pem"
        _write_private_file(key_path, pem.encode("utf-8"))
        _validate_signing_key(key_path)
        yield key_path
    finally:
        try:
            if (temp_dir / "signing-key.pem").exists():
                (temp_dir / "signing-key.pem").unlink()
        except OSError:
            pass
        shutil.rmtree(temp_dir, ignore_errors=True)
        if previous_sigterm is not None:
            try:
                signal.signal(signal.SIGTERM, previous_sigterm)
            except (ValueError, OSError):
                pass
        if previous_sigint is not None:
            try:
                signal.signal(signal.SIGINT, previous_sigint)
            except (ValueError, OSError):
                pass


def threading_current_main() -> bool:
    import threading
    return threading.current_thread() is threading.main_thread()


def _validate_signing_key(key_path: Path) -> None:
    # Confirm RSA and extract exact key size.
    try:
        _openssl(
            ["rsa", "-in", str(key_path), "-check", "-noout"],
            what="validate RSA signing key",
        )
        text = _openssl(
            ["pkey", "-in", str(key_path), "-text", "-noout"],
            what="inspect signing key",
        ).decode("utf-8", "replace")
    except PublisherError as exc:
        _fail(f"NACTOPUS_SIGNING_KEY_PEM: invalid signing key: {exc}")
    match = re.search(r"Private-Key:\s*\((\d+)\s+bit", text)
    if not match:
        match = re.search(r"(\d+)\s+bit", text)
    if not match or int(match.group(1)) != 3072:
        size = match.group(1) if match else "unknown"
        _fail(
            "NACTOPUS_SIGNING_KEY_PEM: invalid signing key: "
            f"must be RSA-3072 (got {size} bit)"
        )


def export_public_pem(key_path: Path) -> bytes:
    pem = _openssl(
        ["pkey", "-in", str(key_path), "-pubout"],
        what="export public key",
    )
    if b"-----BEGIN PUBLIC KEY-----" not in pem:
        _fail("export public key: openssl did not return a PEM public key")
    return pem


def fingerprint_public_pem(pem_bytes: bytes) -> str:
    # Required contract: openssl pkey -pubin -outform DER | SHA256
    der_proc = subprocess.run(
        ["openssl", "pkey", "-pubin", "-outform", "DER"],
        input=pem_bytes,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if der_proc.returncode != 0:
        detail = der_proc.stderr.decode("utf-8", "replace").strip()
        _fail(f"fingerprint: openssl pkey failed: {detail}")
    hash_proc = subprocess.run(
        ["openssl", "dgst", "-sha256", "-binary"],
        input=der_proc.stdout,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if hash_proc.returncode != 0 or len(hash_proc.stdout) != 32:
        detail = hash_proc.stderr.decode("utf-8", "replace").strip()
        _fail(f"fingerprint: openssl dgst -sha256 failed: {detail}")
    return hash_proc.stdout.hex()


def sign_catalog(catalog_bytes: bytes, key_path: Path, sig_path: Path, pub_pem: bytes) -> bytes:
    with tempfile.TemporaryDirectory(prefix="nactopus-sign-") as td:
        tdp = Path(td)
        catalog_path = tdp / "nactopus.json"
        sig_file = tdp / "nactopus.json.sig"
        pub_file = tdp / "publisher.pub"
        catalog_path.write_bytes(catalog_bytes)
        pub_file.write_bytes(pub_pem)
        _openssl(
            [
                "dgst", "-sha256", "-sign", str(key_path),
                "-out", str(sig_file), str(catalog_path),
            ],
            what="sign catalog",
        )
        sig_bytes = sig_file.read_bytes()
        if not sig_bytes:
            _fail("sign catalog: openssl produced an empty signature")
        _openssl(
            [
                "dgst", "-sha256", "-verify", str(pub_file),
                "-signature", str(sig_file), str(catalog_path),
            ],
            what="verify signed catalog",
        )
    if sig_path != Path("-"):
        sig_path.parent.mkdir(parents=True, exist_ok=True)
        sig_path.write_bytes(sig_bytes)
    return sig_bytes


def verify_catalog_signature(catalog_bytes: bytes, sig_bytes: bytes, pub_pem: bytes) -> str:
    with tempfile.TemporaryDirectory(prefix="nactopus-verify-") as td:
        tdp = Path(td)
        catalog_path = tdp / "nactopus.json"
        sig_path = tdp / "nactopus.json.sig"
        pub_path = tdp / "publisher.pub"
        catalog_path.write_bytes(catalog_bytes)
        sig_path.write_bytes(sig_bytes)
        pub_path.write_bytes(pub_pem)
        _openssl(
            [
                "dgst", "-sha256", "-verify", str(pub_path),
                "-signature", str(sig_path), str(catalog_path),
            ],
            what="verify catalog signature",
        )
    return fingerprint_public_pem(pub_pem)


# ---------------------------------------------------------------------------
# Independent asset verification
# ---------------------------------------------------------------------------

def parse_checksums(data: bytes, where: str = "SHA256SUMS") -> dict[str, str]:
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as exc:
        _fail(f"{where}: not valid UTF-8: {exc}")
    if not text.endswith("\n") and text != "":
        _fail(f"{where}: missing trailing newline")
    result: dict[str, str] = {}
    for lineno, line in enumerate(text.splitlines(), 1):
        match = re.match(r"^([0-9a-f]{64})  ([A-Za-z0-9._-]+)\Z", line)
        if not match:
            _fail(f"{where}:{lineno}: malformed checksum line")
        digest, name = match.group(1), match.group(2)
        if name in ("", ".", "..") or "/" in name or "\\" in name:
            _fail(f"{where}:{lineno}: unsafe asset name {name!r}")
        if name in result:
            _fail(f"{where}:{lineno}: duplicate entry for {name!r}")
        result[name] = digest
    return result


def _validate_tar_name(name: str, *, is_dir: bool, where: str) -> str:
    if name == "" or name.startswith("/") or "\\" in name:
        _fail(f"{where}: unsafe archive path {name!r}")
    if "\r" in name or "\n" in name or "\0" in name:
        _fail(f"{where}: archive path contains CR/LF/NUL")
    trimmed = name[:-1] if is_dir and name.endswith("/") else name
    if trimmed.endswith("/") or "//" in trimmed:
        _fail(f"{where}: unsafe archive path {name!r}")
    parts = trimmed.split("/")
    if any(part in ("", ".", "..") for part in parts):
        _fail(f"{where}: unsafe archive path {name!r}")
    return trimmed


def inspect_archive(
    archive_bytes: bytes, where: str
) -> tuple[dict[str, bytes], dict[str, Any], str]:
    if len(archive_bytes) > MAX_COMPRESSED_BYTES:
        _fail(f"{where}: compressed archive exceeds {MAX_COMPRESSED_BYTES} bytes")
    if _sdk_archive is not None:
        try:
            verified = _sdk_archive.verify_archive_bytes(
                archive_bytes, source=where
            )
        except Exception as exc:
            _fail(f"{where}: {exc}")
        files = dict(verified.files)
        manifest = verified.manifest
        payload_sha = verified.payload_sha256
        for hook in HOOKS:
            if not (verified.modes.get(hook, 0) & 0o111):
                _fail(f"{where}: hook {hook} is not executable")
        with tempfile.TemporaryDirectory(prefix="nactopus-hookcheck-") as td:
            for hook in HOOKS:
                hp = Path(td) / hook
                hp.write_bytes(files[hook])
                _check_shell_syntax(hp, f"{where}: hook {hook}")
        return files, manifest, payload_sha

    seen: set[str] = set()
    files: dict[str, bytes] = {}
    dirs: set[str] = set()
    total = 0
    try:
        with tarfile.open(fileobj=io.BytesIO(archive_bytes), mode="r:gz") as tar:
            count = 0
            for member in tar:
                count += 1
                if count > MAX_ENTRIES:
                    _fail(f"{where}: archive exceeds {MAX_ENTRIES} entries")
                name = _validate_tar_name(member.name, is_dir=member.isdir(), where=where)
                if name in seen:
                    _fail(f"{where}: duplicate archive path {name!r}")
                seen.add(name)
                mode = member.mode & 0o7777
                if member.isdir():
                    if mode & 0o7000:
                        _fail(f"{where}: special mode bits on directory {name!r}")
                    if name != "payload" and not name.startswith("payload/"):
                        _fail(f"{where}: directory outside payload layout: {name!r}")
                    dirs.add(name)
                elif member.isreg():
                    if mode & 0o7000:
                        _fail(f"{where}: special mode bits on file {name!r}")
                    if member.size < 0:
                        _fail(f"{where}: negative size for {name!r}")
                    total += member.size
                    if total > MAX_UNCOMPRESSED_BYTES:
                        _fail(f"{where}: expanded archive exceeds {MAX_UNCOMPRESSED_BYTES} bytes")
                    extracted = tar.extractfile(member)
                    data = extracted.read() if extracted is not None else b""
                    if len(data) != member.size:
                        _fail(f"{where}: truncated member {name!r}")
                    files[name] = data
                else:
                    _fail(f"{where}: links and special files are not allowed ({member.name!r})")
    except (tarfile.TarError, EOFError, gzip.BadGzipFile, OSError) as exc:
        _fail(f"{where}: invalid tar.gz archive: {exc}")
    for hook in HOOKS:
        if hook not in files:
            _fail(f"{where}: missing lifecycle hook {hook}")
    if "manifest.json" not in files:
        _fail(f"{where}: missing manifest.json")
    if "payload" not in dirs:
        _fail(f"{where}: missing payload/ directory")
    for name in files:
        if name == "manifest.json" or name in HOOKS:
            continue
        if not name.startswith("payload/"):
            _fail(f"{where}: undeclared archive member {name!r}")
    try:
        manifest = json.loads(files["manifest.json"].decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        _fail(f"{where}: manifest.json is not valid UTF-8 JSON: {exc}")
    if not isinstance(manifest, dict):
        _fail(f"{where}: manifest.json must contain an object")
    payload_files = {
        name: data for name, data in files.items() if name.startswith("payload/")
    }
    _validate_manifest_object(
        manifest,
        f"{where}: manifest.json",
        payload_paths=set(payload_files),
        require_app_entrypoint=False,
    )
    payload_sha = compute_payload_sha256(payload_files)
    if manifest["sha256"] != payload_sha:
        _fail(
            f"{where}: payload sha256 mismatch (manifest {manifest['sha256']}, actual {payload_sha})"
        )
    with tarfile.open(fileobj=io.BytesIO(archive_bytes), mode="r:gz") as tar:
        for member in tar:
            if member.name in HOOKS and not (member.mode & 0o111):
                _fail(f"{where}: hook {member.name} is not executable")
    with tempfile.TemporaryDirectory(prefix="nactopus-hookcheck-") as td:
        for hook in HOOKS:
            hp = Path(td) / hook
            hp.write_bytes(files[hook])
            _check_shell_syntax(hp, f"{where}: hook {hook}")
    return files, manifest, payload_sha

def verify_asset_bundle(
    files: Mapping[str, bytes],
    *,
    owner: str,
    repo: str,
    tag: str,
    public_base: str,
    label: str = "release assets",
    prior_release: bool = False,
) -> dict[str, Any]:
    asset_files = dict(files)
    required_meta = ("nactopus.json", "SHA256SUMS")
    signature_names = ("nactopus.json.sig", "publisher.pub")
    for name in required_meta:
        if name not in asset_files:
            _fail(f"{label}: missing required asset {name}")
        if not isinstance(asset_files[name], bytes):
            _fail(f"{label}: asset {name} must be bytes")
    present_signature = [name for name in signature_names if name in asset_files]
    if len(present_signature) == 1:
        missing = next(name for name in signature_names if name not in asset_files)
        _fail(
            f"{label}: missing required signed asset {missing} "
            "(nactopus.json.sig and publisher.pub must be provided together or omitted)"
        )
    signed = len(present_signature) == 2
    for name in signature_names:
        if name in asset_files and not isinstance(asset_files[name], bytes):
            _fail(f"{label}: asset {name} must be bytes")
    sums = parse_checksums(asset_files["SHA256SUMS"], f"{label}:SHA256SUMS")
    non_sum = set(asset_files) - {"SHA256SUMS"}
    if set(sums) != non_sum:
        missing = sorted(non_sum - set(sums))
        extra = sorted(set(sums) - non_sum)
        if extra:
            _fail(f"{label}: SHA256SUMS lists missing asset {extra[0]}")
        _fail(f"{label}: SHA256SUMS does not cover asset {missing[0]}")
    for name, digest in sums.items():
        if _sha256(asset_files[name]) != digest:
            _fail(f"{label}: checksum mismatch for {name}")
    fingerprint: str | None = None
    if signed:
        fingerprint = verify_catalog_signature(
            asset_files["nactopus.json"],
            asset_files["nactopus.json.sig"],
            asset_files["publisher.pub"],
        )
    try:
        catalog = json.loads(asset_files["nactopus.json"].decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        _fail(f"{label}: nactopus.json is not valid UTF-8 JSON: {exc}")
    if not isinstance(catalog, dict):
        _fail(f"{label}: catalog must be an object")
    unknown_top = set(catalog) - {"schema_version", "repo", "packages"}
    if unknown_top:
        _fail(f"{label}: unknown catalog field {sorted(unknown_top)[0]!r}")
    if catalog.get("schema_version") != 1 or isinstance(catalog.get("schema_version"), bool):
        _fail(f"{label}: catalog schema_version must be 1")
    repo_meta = catalog.get("repo")
    if not isinstance(repo_meta, dict):
        _fail(f"{label}: catalog repo metadata must be an object")
    # Historical display flags never confer trust. Checksums above cover
    # the original bytes, while only sanitized metadata reaches the builder.
    if prior_release and not signed:
        for flag in ("official", "verified"):
            if flag in repo_meta and isinstance(repo_meta[flag], bool):
                del repo_meta[flag]
    unknown_repo = set(repo_meta) - {"name", "description", "maintainer", "url"}
    if unknown_repo:
        _fail(f"{label}: unknown catalog repo field {sorted(unknown_repo)[0]!r}")
    for field in ("name", "description", "maintainer", "url"):
        if field in repo_meta:
            if not isinstance(repo_meta[field], str):
                _fail(f"{label}: catalog repo.{field} must be a string")
    if "name" in repo_meta and not _nonempty_str(repo_meta["name"]):
        _fail(f"{label}: catalog repo.name must be nonempty")
    if "url" in repo_meta and not _is_valid_https_url(
        repo_meta["url"], allow_loopback_http=True
    ):
        _fail(f"{label}: catalog repo.url must be a valid URL")
    packages = catalog.get("packages")
    if not isinstance(packages, list) or not packages:
        _fail(f"{label}: catalog packages must be a nonempty array")
    ids: list[str] = []
    base_url = f"{public_base.rstrip('/')}/{owner}/{repo}/releases/download/{tag}/"
    expected_archives: dict[str, str] = {}
    for index, entry in enumerate(packages):
        ew = f"{label}.packages[{index}]"
        if not isinstance(entry, dict):
            _fail(f"{ew}: catalog package must be an object")
        pkg_id = entry.get("id")
        if not isinstance(pkg_id, str) or not ID_RE.match(pkg_id):
            _fail(f"{ew}.id: invalid package id")
        ids.append(pkg_id)
        for field in REQUIRED_MANIFEST_FIELDS:
            if field == "sha256":
                continue
            if field not in entry:
                _fail(f"{ew}.{field}: missing field")
        for field in ("example", "url", "payload_sha256"):
            if field not in entry:
                _fail(f"{ew}.{field}: missing catalog field")
        if entry["example"] is not False:
            _fail(f"{ew}.example: must be false")
        if not isinstance(entry["sha256"], str) or not SHA256_RE.match(entry["sha256"]):
            _fail(f"{ew}.sha256: must be 64 lowercase hex characters")
        if entry["sha256"] == "0" * 64:
            _fail(f"{ew}.sha256: all-zero digest is reserved for display fixtures")
        if not isinstance(entry["payload_sha256"], str) or not SHA256_RE.match(entry["payload_sha256"]):
            _fail(f"{ew}.payload_sha256: must be 64 lowercase hex characters")
        if entry["payload_sha256"] == "0" * 64:
            _fail(f"{ew}.payload_sha256: all-zero digest is reserved for display fixtures")
        # Build manifest-shaped dict for validation/parity.
        manifest_like = {}
        for key, value in entry.items():
            if key in ("example", "url") or key in CATALOG_SIZE_FIELDS:
                continue
            if key == "payload_sha256":
                manifest_like["sha256"] = value
            elif key == "sha256":
                continue
            else:
                manifest_like[key] = value
        allowed_catalog = ALL_MANIFEST_FIELDS | {"payload_sha256", "example", "url"} | set(CATALOG_SIZE_FIELDS)
        unknown_catalog = set(entry) - allowed_catalog
        if unknown_catalog:
            _fail(f"{ew}.{sorted(unknown_catalog)[0]}: unknown catalog field")
        for sfield in CATALOG_SIZE_FIELDS:
            if sfield in entry and (not _is_int(entry[sfield]) or entry[sfield] < 0):
                _fail(f"{ew}.{sfield}: must be a non-negative integer")
        _validate_manifest_object(
            manifest_like,
            ew,
            payload_paths=None,
            require_app_entrypoint=False,
        )
        # Exact URL and archive asset naming rules.
        version = entry["version"]
        asset_name = f"{pkg_id}-{version}.tar.gz"
        expected_url = base_url + asset_name
        if entry["url"] != expected_url:
            _fail(
                f"{ew}.url: expected {expected_url!r}, found {entry['url']!r}"
            )
        if asset_name in expected_archives:
            _fail(f"{ew}: duplicate asset name {asset_name}")
        expected_archives[asset_name] = entry["sha256"]
    if ids != sorted(ids) or len(set(ids)) != len(ids):
        _fail(f"{label}: catalog packages must be unique and sorted by id")
    expected_names = (
        set(expected_archives)
        | set(required_meta)
        | (set(signature_names) if signed else set())
    )
    actual_names = set(asset_files)
    if actual_names != expected_names:
        extra = sorted(actual_names - expected_names)
        missing = sorted(expected_names - actual_names)
        if extra:
            _fail(f"{label}: unexpected asset {extra[0]}")
        _fail(f"{label}: missing archive asset {missing[0]}")
    for entry in packages:
        asset_name = f"{entry['id']}-{entry['version']}.tar.gz"
        archive_bytes = asset_files[asset_name]
        if _sha256(archive_bytes) != entry["sha256"]:
            _fail(f"{label}: archive digest mismatch for {asset_name}")
        files_in_archive, manifest, payload_sha = inspect_archive(
            archive_bytes, f"{label}:{asset_name}"
        )
        # Allow legacy app packages without entrypoint, but if present validate done.
        expected_manifest: dict[str, Any] = {}
        for key, value in entry.items():
            if key in ("example", "url") or key in CATALOG_SIZE_FIELDS:
                continue
            if key == "payload_sha256":
                expected_manifest["sha256"] = value
            elif key == "sha256":
                continue
            else:
                expected_manifest[key] = value
        if manifest != expected_manifest:
            differing = sorted(
                set(manifest) ^ set(expected_manifest)
                | {
                    k
                    for k in set(manifest) & set(expected_manifest)
                    if manifest[k] != expected_manifest[k]
                }
            )
            detail = differing[0] if differing else "field set"
            _fail(
                f"{label}: manifest parity mismatch for {asset_name} at {detail!r}"
            )
        if payload_sha != entry["payload_sha256"]:
            _fail(f"{label}: payload digest mismatch for {asset_name}")
        if any(sfield in entry for sfield in CATALOG_SIZE_FIELDS):
            actual_sizes = _measure_archive_sizes(archive_bytes, files_in_archive)
            for sfield in CATALOG_SIZE_FIELDS:
                if sfield in entry and entry[sfield] != actual_sizes[sfield]:
                    _fail(
                        f"{label}: {sfield} mismatch for {asset_name}: "
                        f"catalog has {entry[sfield]}, archive has {actual_sizes[sfield]}"
                    )
    validate_catalog_dependencies(packages, f"{label}.catalog")
    return {
        "catalog": catalog,
        "fingerprint": fingerprint,
        "signed": signed,
        "asset_names": sorted(expected_names),
    }


# ---------------------------------------------------------------------------
# Repo/package discovery, prior catalog and complete snapshot checks
# ---------------------------------------------------------------------------

def validate_repository_segments(owner: str, repo: str, where: str = "repository") -> tuple[str, str]:
    for value in (owner, repo):
        if not isinstance(value, str) or not re.match(r"^[A-Za-z0-9_.-]+\Z", value):
            _fail(f"{where}: unsafe GitHub repository segment {value!r}")
        if value in (".", ".."):
            _fail(f"{where}: unsafe GitHub repository segment {value!r}")
    return owner, repo


def parse_repository(value: str) -> tuple[str, str]:
    if not isinstance(value, str) or value.count("/") != 1:
        _fail(f"repository {value!r}: expected OWNER/REPO")
    owner, repo = value.split("/")
    return validate_repository_segments(owner, repo)


def discover_package_dirs(repo_root: Path) -> set[str]:
    found: set[str] = set()
    skip_dirs = {".git", "dist", "node_modules", "__pycache__"}
    for current, dirnames, filenames in os.walk(repo_root):
        dirnames[:] = sorted(d for d in dirnames if d not in skip_dirs)
        if "package.yml" in filenames:
            rel = Path(current).relative_to(repo_root).as_posix()
            found.add(rel)
    return found


def normalize_package_dirs(value: Any, repo_root: Path) -> list[str]:
    if isinstance(value, str):
        try:
            parsed = json.loads(value)
        except json.JSONDecodeError as exc:
            _fail(f"packages: must be a JSON array of relative directories ({exc})")
    else:
        parsed = value
    if not isinstance(parsed, list) or not parsed:
        _fail("packages: must be a nonempty JSON array of relative directories")
    seen: set[str] = set()
    result: list[str] = []
    for index, item in enumerate(parsed):
        if not isinstance(item, str) or not item.strip():
            _fail(f"packages[{index}]: must be a nonempty relative directory string")
        if item.startswith("/") or "\\" in item or "\0" in item or "\r" in item or "\n" in item:
            _fail(f"packages[{index}]: unsafe relative directory {item!r}")
        raw_parts = item.rstrip("/").split("/")
        while raw_parts and raw_parts[0] == ".":
            raw_parts.pop(0)
        if not raw_parts or any(part in ("", ".", "..") for part in raw_parts):
            _fail(f"packages[{index}]: unsafe relative directory {item!r}")
        normalized = "/".join(raw_parts)
        if normalized in seen:
            _fail(f"packages[{index}]: duplicate package directory {normalized!r}")
        seen.add(normalized)
        candidate = repo_root / normalized
        _check_regular(candidate, f"packages[{index}]")
        if not candidate.is_dir():
            _fail(f"packages[{index}]: {normalized!r} is not a directory")
        # Ensure no symlink component escapes the repository root.
        resolved_root = repo_root.resolve()
        try:
            candidate.resolve().relative_to(resolved_root)
        except ValueError:
            _fail(f"packages[{index}]: {normalized!r} escapes the repository root")
        if not (candidate / "package.yml").is_file():
            _fail(f"packages[{index}]: {normalized!r} is missing package.yml")
        result.append(normalized)
    return result


def verify_complete_snapshot(repo_root: Path, selected: list[str]) -> None:
    discovered = discover_package_dirs(repo_root)
    selected_set = set(selected)
    missing = sorted(discovered - selected_set)
    if missing:
        _fail(
            "packages: complete source snapshot required; unselected package.yml "
            f"source(s): {', '.join(missing)}"
        )
    extra = sorted(selected_set - discovered)
    if extra:
        _fail(
            "packages: selected directory has no discoverable package.yml: "
            + ", ".join(extra)
        )


def verify_tag_checkout(repo_root: Path, tag: str, *, live: bool) -> str | None:
    if not TAG_RE.match(tag):
        _fail(f"tag {tag!r}: must be an existing v-prefixed X.Y.Z release version")
    git_dir = repo_root / ".git"
    if not git_dir.exists():
        if live:
            _fail(f"repo root {repo_root}: git checkout is required for live publication")
        return None
    def git(*args: str) -> subprocess.CompletedProcess[bytes]:
        return subprocess.run(
            ["git", "-C", str(repo_root), *args],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
    head = git("rev-parse", "HEAD")
    if head.returncode != 0:
        _fail("tag check: cannot resolve HEAD in git checkout")
    tag_ref = git("rev-parse", "--verify", f"refs/tags/{tag}^{{commit}}")
    if tag_ref.returncode != 0:
        _fail(f"tag check: tag {tag!r} does not exist in this checkout")
    head_sha = head.stdout.decode().strip()
    tag_sha = tag_ref.stdout.decode().strip()
    if head_sha != tag_sha:
        _fail(
            f"tag check: HEAD {head_sha[:12]} is not the exact commit of tag {tag} "
            f"({tag_sha[:12]})"
        )
    describe = git("describe", "--tags", "--exact-match", "HEAD")
    if describe.returncode != 0 or describe.stdout.decode().strip() != tag:
        _fail(f"tag check: HEAD is not exactly tagged {tag!r}")
    return head_sha


def resolve_changelog_path(repo_root: Path, rel: str) -> Path:
    if not isinstance(rel, str) or not rel.strip():
        _fail("changelog: relative Markdown file is required")
    if rel.startswith("/") or "\\" in rel or "\0" in rel or "\r" in rel or "\n" in rel:
        _fail(f"changelog: unsafe relative path {rel!r}")
    parts = rel.split("/")
    while parts and parts[0] == ".":
        parts.pop(0)
    if not parts or any(p in ("", ".", "..") for p in parts):
        _fail(f"changelog: unsafe relative path {rel!r}")
    rel = "/".join(parts)
    path = repo_root / rel
    info = _check_regular(path, f"changelog {rel}")
    if not stat.S_ISREG(info.st_mode):
        _fail(f"changelog: {rel!r} must be a regular file")
    try:
        path.resolve().relative_to(repo_root.resolve())
    except ValueError:
        _fail(f"changelog: {rel!r} escapes the repository root")
    return path


def derive_repo_metadata(
    repo_root: Path,
    prior_catalog: dict[str, Any] | None,
    *,
    owner: str,
    repo: str,
    public_base: str,
    overrides: Mapping[str, str | None],
) -> dict[str, str]:
    base: dict[str, Any] = {}
    if prior_catalog and isinstance(prior_catalog.get("repo"), dict):
        base.update(prior_catalog["repo"])
    for candidate in (repo_root / "repo.json", repo_root / "index.json"):
        if candidate.is_file() and not candidate.is_symlink():
            try:
                obj = json.loads(candidate.read_text(encoding="utf-8"))
            except (OSError, UnicodeDecodeError, json.JSONDecodeError):
                continue
            if isinstance(obj, dict):
                if candidate.name == "repo.json":
                    if isinstance(obj.get("repo"), dict):
                        base.update({k: v for k, v in obj["repo"].items() if k not in base})
                    else:
                        base.update({k: v for k, v in obj.items() if k in ("name", "description", "maintainer", "url") and k not in base})
                elif isinstance(obj.get("repo"), dict):
                    base.update({k: v for k, v in obj["repo"].items() if k not in base})
    default_url = f"{public_base.rstrip('/')}/{owner}/{repo}/releases/latest/download/nactopus.json"
    meta = {
        "name": overrides.get("name") or base.get("name") or repo,
        "description": overrides.get("description") or base.get("description") or f"Nactopus package repository for {owner}/{repo}.",
        "maintainer": overrides.get("maintainer") or base.get("maintainer") or owner,
        "url": overrides.get("url") or base.get("url") or default_url,
    }
    for key, value in meta.items():
        if not isinstance(value, str) or not value.strip():
            meta[key] = default_url if key == "url" else str(value or repo)
    return meta


# ---------------------------------------------------------------------------
# GitHub API client (stdlib urllib)
# ---------------------------------------------------------------------------

class GitHubError(PublisherError):
    def __init__(self, status: int, message: str, method: str = "", url: str = ""):
        self.status = status
        self.api_message = message
        self.method = method
        self.url = url
        text = f"GitHub API {method} {url}: HTTP {status}: {message}" if url else message
        super().__init__(text)


class _SafeRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        new = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new is not None:
            old_host = urllib.parse.urlsplit(req.full_url).netloc.lower()
            new_host = urllib.parse.urlsplit(newurl).netloc.lower()
            if old_host != new_host:
                new.headers.pop("Authorization", None)
                new.headers.pop("authorization", None)
                new.unredirected_hdrs.pop("Authorization", None)
                new.unredirected_hdrs.pop("authorization", None)
        return new


def _validate_endpoint_url(url: str, label: str) -> None:
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme == "https" and parsed.netloc:
        return
    if parsed.scheme == "http" and parsed.hostname in ("127.0.0.1", "localhost", "::1"):
        return
    _fail(f"{label}: URL must use https:// (got {url!r})")


def _read_limited(resp, limit: int, label: str) -> bytes:
    chunks: list[bytes] = []
    total = 0
    while True:
        chunk = resp.read(65536)
        if not chunk:
            break
        total += len(chunk)
        if total > limit:
            _fail(f"{label}: response exceeds {limit} bytes")
        chunks.append(chunk)
    return b"".join(chunks)


class GitHubClient:
    def __init__(
        self,
        *,
        api_url: str,
        token: str,
        owner: str,
        repo: str,
        timeout: float = 60.0,
    ):
        self.api_url = api_url.rstrip("/")
        _validate_endpoint_url(self.api_url, "GitHub API URL")
        self.token = token
        self.owner = owner
        self.repo = repo
        self.timeout = timeout
        self.opener = urllib.request.build_opener(_SafeRedirectHandler())

    def _api_url(self, path: str) -> str:
        if path.startswith("http://") or path.startswith("https://"):
            return path
        return f"{self.api_url}/{path.lstrip('/')}"

    def _request(
        self,
        method: str,
        path_or_url: str,
        *,
        data: bytes | None = None,
        json_body: Any | None = None,
        headers: Mapping[str, str] | None = None,
        auth: bool = True,
        expected: tuple[int, ...] = (200,),
        accept: str = "application/vnd.github+json",
        limit: int = MAX_API_RESPONSE_BYTES,
        timeout: float | None = None,
    ) -> tuple[int, bytes, dict[str, str]]:
        url = self._api_url(path_or_url)
        _validate_endpoint_url(url, "GitHub request URL")
        req_headers = {
            "User-Agent": "nactopus-publisher/1.0",
            "Accept": accept,
        }
        if headers:
            req_headers.update(headers)
        if auth and self.token:
            req_headers["Authorization"] = f"Bearer {self.token}"
        body = data
        if json_body is not None:
            body = json.dumps(json_body, ensure_ascii=False).encode("utf-8")
            req_headers["Content-Type"] = "application/json"
        req = urllib.request.Request(url, data=body, headers=req_headers, method=method)
        try:
            with self.opener.open(req, timeout=timeout or self.timeout) as resp:
                status = resp.status
                raw = _read_limited(resp, limit, f"GitHub response from {url}")
                resp_headers = {k.lower(): v for k, v in resp.headers.items()}
        except urllib.error.HTTPError as exc:
            status = exc.code
            try:
                raw = exc.read(65536)
            except Exception:
                raw = b""
            message = ""
            try:
                obj = json.loads(raw.decode("utf-8"))
                if isinstance(obj, dict):
                    message = str(obj.get("message", ""))
            except Exception:
                message = raw.decode("utf-8", "replace").strip()
            sanitized_url = urllib.parse.urlsplit(url)._replace(query="").geturl()
            if status in expected:
                return status, raw, {}
            raise GitHubError(status, message or "request failed", method, sanitized_url) from None
        except urllib.error.URLError as exc:
            raise PublisherError(f"GitHub request failed ({method}): {exc.reason}") from None
        except TimeoutError:
            raise PublisherError(f"GitHub request timed out ({method})") from None
        sanitized_url = urllib.parse.urlsplit(url)._replace(query="").geturl()
        if status not in expected:
            raise GitHubError(status, "unexpected status", method, sanitized_url)
        return status, raw, resp_headers

    def _json(
        self,
        method: str,
        path: str,
        *,
        expected: tuple[int, ...] = (200,),
        json_body: Any | None = None,
        allow_missing: bool = False,
    ) -> Any:
        try:
            status, raw, _ = self._request(
                method, path, json_body=json_body, expected=expected + ((404,) if allow_missing else ())
            )
        except GitHubError:
            raise
        if allow_missing and status == 404:
            return None
        if not raw:
            return None
        try:
            return json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise PublisherError(f"GitHub API returned invalid JSON: {exc}") from None

    def authenticated_login(self) -> str | None:
        try:
            obj = self._json("GET", "user", allow_missing=True)
        except GitHubError:
            return None
        if isinstance(obj, dict) and _nonempty_str(obj.get("login")):
            return obj["login"]
        return None

    def release_by_tag(self, tag: str) -> dict[str, Any] | None:
        obj = self._json(
            "GET",
            f"repos/{self.owner}/{self.repo}/releases/tags/{urllib.parse.quote(tag, safe='')}",
            allow_missing=True,
        )
        if obj is None:
            return None
        if not isinstance(obj, dict):
            _fail("GitHub release response must be an object")
        return obj

    def list_releases(self) -> list[dict[str, Any]]:
        url: str | None = f"repos/{self.owner}/{self.repo}/releases?per_page=100"
        result: list[dict[str, Any]] = []
        pages = 0
        while url is not None:
            pages += 1
            if pages > 50:
                _fail("GitHub release listing exceeded 50 pages")
            status, raw, headers = self._request("GET", url, expected=(200,))
            try:
                page = json.loads(raw.decode("utf-8"))
            except (UnicodeDecodeError, json.JSONDecodeError) as exc:
                raise PublisherError(f"GitHub release listing returned invalid JSON: {exc}") from None
            if not isinstance(page, list):
                _fail("GitHub release listing response must be an array")
            result.extend(item for item in page if isinstance(item, dict))
            link = headers.get("link", "")
            next_url = None
            for part in link.split(","):
                if 'rel="next"' in part:
                    m = re.search(r"<([^>]+)>", part)
                    if m:
                        next_url = m.group(1)
            url = next_url
        return result

    def list_release_assets(self, release_id: int) -> list[dict[str, Any]]:
        path = f"repos/{self.owner}/{self.repo}/releases/{release_id}/assets?per_page=100"
        url: str | None = path
        assets: list[dict[str, Any]] = []
        pages = 0
        while url is not None:
            pages += 1
            if pages > 50:
                _fail("GitHub release asset listing exceeded 50 pages")
            status, raw, headers = self._request("GET", url, expected=(200,))
            try:
                page = json.loads(raw.decode("utf-8"))
            except (UnicodeDecodeError, json.JSONDecodeError) as exc:
                raise PublisherError(f"GitHub asset listing returned invalid JSON: {exc}") from None
            if not isinstance(page, list):
                _fail("GitHub asset listing response must be an array")
            assets.extend(item for item in page if isinstance(item, dict))
            link = headers.get("link", "")
            next_url = None
            for part in link.split(","):
                if 'rel="next"' in part:
                    m = re.search(r"<([^>]+)>", part)
                    if m:
                        next_url = m.group(1)
            url = next_url
        return assets

    def create_draft_release(
        self, tag: str, target_commitish: str, name: str, body: str
    ) -> dict[str, Any]:
        obj = self._json(
            "POST",
            f"repos/{self.owner}/{self.repo}/releases",
            expected=(201,),
            json_body={
                "tag_name": tag,
                "target_commitish": target_commitish,
                "name": name,
                "body": body,
                "draft": True,
                "prerelease": False,
                "generate_release_notes": False,
            },
        )
        if not isinstance(obj, dict):
            _fail("GitHub create release response must be an object")
        return obj

    def update_release(self, release_id: int, payload: Mapping[str, Any]) -> dict[str, Any]:
        obj = self._json(
            "PATCH",
            f"repos/{self.owner}/{self.repo}/releases/{release_id}",
            expected=(200,),
            json_body=dict(payload),
        )
        if not isinstance(obj, dict):
            _fail("GitHub update release response must be an object")
        return obj

    def upload_asset(self, upload_url: str, name: str, data: bytes) -> dict[str, Any]:
        clean = re.sub(r"\{[^}]*\}\Z", "", upload_url)
        sep = "&" if "?" in clean else "?"
        url = f"{clean}{sep}name={urllib.parse.quote(name, safe='')}"
        status, raw, _ = self._request(
            "POST",
            url,
            data=data,
            headers={
                "Content-Type": "application/octet-stream",
                "Content-Length": str(len(data)),
            },
            expected=(201,),
        )
        try:
            obj = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise PublisherError(f"GitHub upload response for {name} was invalid JSON: {exc}") from None
        if not isinstance(obj, dict):
            _fail(f"GitHub upload response for {name} must be an object")
        if obj.get("name") not in (None, name):
            _fail(f"GitHub upload response for {name} named {obj.get('name')!r}")
        state = obj.get("state")
        if state is not None and state != "uploaded":
            _fail(f"GitHub upload response for {name} has unexpected state {state!r}")
        return obj

    def download_asset(self, asset: Mapping[str, Any], name_hint: str = "asset") -> bytes:
        url = asset.get("url")
        if not isinstance(url, str) or not url:
            url = asset.get("browser_download_url")
        if not isinstance(url, str) or not url:
            _fail(f"GitHub asset {name_hint} has no download URL")
        _, raw, _ = self._request(
            "GET", url, accept="application/octet-stream", expected=(200,), limit=MAX_API_RESPONSE_BYTES
        )
        return raw

    def get_repo(self) -> dict[str, Any] | None:
        try:
            obj = self._json("GET", f"repos/{self.owner}/{self.repo}", allow_missing=True)
        except GitHubError:
            return None
        return obj if isinstance(obj, dict) else None


def anonymous_download(url: str, *, timeout: float = 60.0) -> bytes:
    _validate_endpoint_url(url, "public verification URL")
    req = urllib.request.Request(
        url, headers={"User-Agent": "nactopus-publisher/1.0"}, method="GET"
    )
    opener = urllib.request.build_opener(_SafeRedirectHandler())
    try:
        with opener.open(req, timeout=timeout) as resp:
            if resp.status != 200:
                _fail(f"public verification {url}: unexpected HTTP {resp.status}")
            return _read_limited(resp, MAX_API_RESPONSE_BYTES, url)
    except urllib.error.HTTPError as exc:
        _fail(f"public verification {url}: HTTP {exc.code}")
    except urllib.error.URLError as exc:
        _fail(f"public verification {url}: {exc.reason}")
    except TimeoutError:
        _fail(f"public verification {url}: timed out")


# ---------------------------------------------------------------------------
# Release verification, prior catalog and publication orchestration
# ---------------------------------------------------------------------------

def _visible_release_assets_map(assets: list[dict[str, Any]], where: str) -> dict[str, dict[str, Any]]:
    result: dict[str, dict[str, Any]] = {}
    for asset in assets:
        name = asset.get("name")
        if not isinstance(name, str) or not name:
            _fail(f"{where}: release asset with missing name")
        if name in result:
            _fail(f"{where}: duplicate release asset {name!r}")
        result[name] = asset
    return result


def verify_release_downloads(
    client: GitHubClient,
    release: Mapping[str, Any],
    expected_assets: Mapping[str, bytes],
    *,
    owner: str,
    repo: str,
    tag: str,
    public_base: str,
    stage: str,
) -> None:
    release_id = release.get("id")
    if not isinstance(release_id, int):
        _fail(f"{stage}: release response missing numeric id")
    assets = client.list_release_assets(release_id)
    by_name = _visible_release_assets_map(assets, f"{stage} release")
    expected_names = set(expected_assets)
    actual_names = set(by_name)
    if actual_names != expected_names:
        extra = sorted(actual_names - expected_names)
        missing = sorted(expected_names - actual_names)
        if extra:
            _fail(f"{stage}: unexpected asset {extra[0]}")
        _fail(f"{stage}: missing asset {missing[0]}")
    downloaded: dict[str, bytes] = {}
    for name in sorted(expected_names):
        raw = client.download_asset(by_name[name], name)
        if raw != expected_assets[name]:
            _fail(f"{stage}: downloaded asset {name} does not match built bytes")
        downloaded[name] = raw
    verify_asset_bundle(
        downloaded,
        owner=owner,
        repo=repo,
        tag=tag,
        public_base=public_base,
        label=f"{stage} downloaded assets",
    )


def verify_public_downloads(
    expected_assets: Mapping[str, bytes],
    *,
    owner: str,
    repo: str,
    tag: str,
    public_base: str,
) -> None:
    base = f"{public_base.rstrip('/')}/{owner}/{repo}/releases"
    tagged: dict[str, bytes] = {}
    for name in sorted(expected_assets):
        quoted = urllib.parse.quote(name, safe="")
        tagged_url = f"{base}/download/{urllib.parse.quote(tag, safe='')}/{quoted}"
        latest_url = f"{base}/latest/download/{quoted}"
        raw_tagged = anonymous_download(tagged_url)
        if raw_tagged != expected_assets[name]:
            _fail(f"public tagged download {tagged_url} did not match validated bytes")
        tagged[name] = raw_tagged
        raw_latest = anonymous_download(latest_url)
        if raw_latest != expected_assets[name]:
            _fail(f"public latest download {latest_url} did not match validated bytes")
    verify_asset_bundle(
        tagged,
        owner=owner,
        repo=repo,
        tag=tag,
        public_base=public_base,
        label="public tagged downloads",
    )


def fetch_prior_catalog(
    client: GitHubClient,
    *,
    current_tag: str,
    owner: str,
    repo: str,
    public_base: str,
) -> tuple[dict[str, Any] | None, dict[str, Any] | None]:
    """Return (release, verified_info) for the newest verified published catalog."""
    try:
        releases = client.list_releases()
    except PublisherError as exc:
        _fail(
            "inaccessible prior release history (fail-closed: refusing to assume "
            f"no prior release exists): {exc}"
        )
    candidates = [
        r for r in releases
        if isinstance(r, dict)
        and not r.get("draft")
        and not r.get("prerelease")
        and r.get("tag_name") != current_tag
    ]
    candidates.sort(
        key=lambda r: str(r.get("published_at") or r.get("created_at") or ""),
        reverse=True,
    )
    for release in candidates:
        tag_name = release.get("tag_name")
        if not isinstance(tag_name, str):
            continue
        rid = release.get("id")
        if not isinstance(rid, int):
            continue
        try:
            assets = client.list_release_assets(rid)
        except PublisherError as exc:
            _fail(
                f"inaccessible prior release history for {tag_name} (fail-closed: "
                f"refusing to assume no prior release exists): {exc}"
            )
        try:
            by_name = _visible_release_assets_map(assets, f"prior release {tag_name}")
        except PublisherError as exc:
            _fail(
                f"invalid prior release history for {tag_name} (fail-closed): {exc}"
            )
        if "nactopus.json" not in by_name:
            continue
        downloaded: dict[str, bytes] = {}
        for name, asset in by_name.items():
            try:
                downloaded[name] = client.download_asset(asset, name)
            except PublisherError as exc:
                _fail(
                    f"inaccessible prior release history for {tag_name} asset {name!r} "
                    f"(fail-closed: refusing to assume no prior release exists): {exc}"
                )
        try:
            info = verify_asset_bundle(
                downloaded,
                owner=owner,
                repo=repo,
                tag=tag_name,
                public_base=public_base,
                label=f"prior release {tag_name}", prior_release=True,
            )
        except PublisherError as exc:
            _fail(
                f"invalid prior release history for {tag_name} (fail-closed): {exc}"
            )
        return release, info
    return None, None


def load_local_prior_assets(
    directory: Path, *, owner: str, repo: str, public_base: str
) -> tuple[str, dict[str, Any]]:
    """Return (prior_tag, verified_info) for local prior release assets."""
    directory = Path(directory)
    info = _check_regular(directory, f"prior assets {directory}")
    if not stat.S_ISDIR(info.st_mode):
        _fail(f"prior assets: {directory} is not a directory")
    files: dict[str, bytes] = {}
    for child in sorted(directory.iterdir(), key=lambda p: p.name):
        cinfo = _check_regular(child, f"prior assets {child}")
        if not stat.S_ISREG(cinfo.st_mode):
            _fail(f"prior assets: {child.name} must be a regular file")
        files[child.name] = child.read_bytes()
    if "nactopus.json" not in files:
        _fail(f"prior assets {directory}: missing nactopus.json")
    try:
        catalog_obj = json.loads(files["nactopus.json"].decode("utf-8"))
    except Exception as exc:
        _fail(f"prior assets {directory}: invalid catalog JSON: {exc}")
    tag = None
    if isinstance(catalog_obj, dict) and isinstance(catalog_obj.get("packages"), list):
        for entry in catalog_obj["packages"]:
            if isinstance(entry, dict) and isinstance(entry.get("url"), str):
                m = re.search(r"/releases/(?:download/(v[^/]+)|tag/(v[^/]+))/", entry["url"])
                if m:
                    tag = m.group(1) or m.group(2)
                    break
    if not tag:
        _fail(f"prior assets {directory}: cannot determine prior release tag from catalog URLs")
    info = verify_asset_bundle(
        files,
        owner=owner,
        repo=repo,
        tag=tag,
        public_base=public_base,
        label=f"prior assets {directory}", prior_release=True,
    )
    return tag, info


def validate_against_prior(
    new_entries: list[dict[str, Any]],
    prior_catalog: dict[str, Any] | None,
    *,
    tag: str,
    initial_release: bool,
    prior_tag: str | None = None,
) -> None:
    if prior_catalog is None:
        if not initial_release:
            _fail(
                "no prior published catalog exists; pass --initial-release (or "
                "initial_release: true) to explicitly publish the first release"
            )
        return
    if initial_release:
        _fail("--initial-release cannot be used because a prior published catalog exists")
    prior_packages = prior_catalog.get("packages")
    if not isinstance(prior_packages, list):
        _fail("invalid prior release history: prior catalog packages must be an array")
    prior_by_id: dict[str, dict[str, Any]] = {}
    for p in prior_packages:
        if isinstance(p, dict) and isinstance(p.get("id"), str):
            prior_by_id[p["id"]] = p
    new_by_id = {e["id"]: e for e in new_entries}
    missing = sorted(set(prior_by_id) - set(new_by_id))
    if missing:
        _fail(
            "complete source snapshot required: prior package(s) missing from "
            f"selected release: {', '.join(missing)}"
        )
    if prior_tag is not None:
        prior_tag_match = TAG_RE.match(prior_tag)
        new_tag_match = TAG_RE.match(tag)
        if prior_tag_match and new_tag_match:
            pv = tuple(int(prior_tag_match.group(i)) for i in (1, 2, 3))
            nv = tuple(int(new_tag_match.group(i)) for i in (1, 2, 3))
            if nv <= pv:
                _fail(
                    f"tag version regression: {tag} must be greater than prior release {prior_tag}"
                )
    for pkg_id, new_entry in new_by_id.items():
        prior_entry = prior_by_id.get(pkg_id)
        if prior_entry is None:
            continue
        prior_ver = parse_version(str(prior_entry.get("version")), f"prior.{pkg_id}.version")
        new_ver = parse_version(new_entry["version"], f"{pkg_id}.version")
        if new_ver < prior_ver:
            _fail(
                f"{pkg_id}: version regression from prior "
                f"{prior_entry.get('version')} to {new_entry['version']}"
            )
        if new_ver == prior_ver:
            if new_entry["sha256"] != prior_entry.get("sha256"):
                _fail(
                    f"{pkg_id}: changed archive bytes at existing version {new_entry['version']}"
                )
            # All catalog fields other than the tag-relative URL must also remain stable.
            # Allow additive migration of auto-emitted size metadata absent from legacy catalogs.
            for field in set(new_entry) | set(prior_entry):
                if field in ("url", "sha256"):
                    continue
                if field in CATALOG_SIZE_FIELDS and field not in prior_entry:
                    continue
                if new_entry.get(field) != prior_entry.get(field):
                    _fail(
                        f"{pkg_id}: changed catalog field {field!r} at existing version "
                        f"{new_entry['version']}"
                    )


def _write_assets_dir(assets_dir: Path, assets: Mapping[str, bytes]) -> None:
    if assets_dir.exists() or assets_dir.is_symlink():
        info = _check_regular(assets_dir, f"assets_dir {assets_dir}")
        if not stat.S_ISDIR(info.st_mode):
            _fail(f"assets_dir: {assets_dir} exists and is not a directory")
        for child in assets_dir.iterdir():
            _check_regular(child, f"assets_dir/{child.name}")
            if child.is_dir() and not child.is_symlink():
                _fail(f"assets_dir: unexpected directory {child.name!r}")
            child.unlink()
    else:
        assets_dir.mkdir(parents=True, exist_ok=True)
    for name, data in sorted(assets.items()):
        target = assets_dir / name
        fd, tmp_name = tempfile.mkstemp(prefix=f".{name}.", dir=str(assets_dir))
        try:
            os.fchmod(fd, 0o644)
            with os.fdopen(fd, "wb", closefd=False) as fh:
                fh.write(data)
                fh.flush()
                os.fsync(fh.fileno())
            os.replace(tmp_name, target)
        finally:
            os.close(fd) if isinstance(fd, int) else None
            try:
                if os.path.exists(tmp_name):
                    os.unlink(tmp_name)
            except OSError:
                pass


def _check_release_owned(release: Mapping[str, Any], login: str | None) -> None:
    author = release.get("author")
    author_login = author.get("login") if isinstance(author, dict) else None
    identities = set()
    if isinstance(login, str) and login:
        identities.add(login.lower())
    actor = os.environ.get("GITHUB_ACTOR")
    if actor:
        identities.add(actor.lower())
    if os.environ.get("GITHUB_ACTIONS"):
        identities.add("github-actions[bot]")
    if isinstance(author_login, str) and identities:
        if author_login.lower() not in identities:
            _fail(
                f"release {release.get('tag_name')!r} belongs to another publisher "
                f"({author_login!r}); refusing to rewrite it"
            )
        return
    # If the server/API did not expose an authenticated identity or author
    # field, fall through; identical-draft/asset collision checks still apply.


def _check_release_identity(
    release: Mapping[str, Any], *, tag: str, target_commitish: str | None
) -> None:
    if release.get("tag_name") != tag:
        _fail(
            f"draft collision for tag {tag!r}: existing draft has tag "
            f"{release.get('tag_name')!r}"
        )
    if release.get("prerelease"):
        _fail(f"draft collision for tag {tag!r}: existing draft is marked prerelease")
    if release.get("name") not in (None, tag):
        _fail(
            f"draft collision for tag {tag!r}: existing draft has different name "
            f"{release.get('name')!r}"
        )


def attach_or_resume_assets(
    client: GitHubClient,
    release: Mapping[str, Any],
    assets: Mapping[str, bytes],
    *,
    stage: str,
) -> None:
    release_id = release.get("id")
    if not isinstance(release_id, int):
        _fail(f"{stage}: release missing numeric id")
    existing = client.list_release_assets(release_id)
    by_name = _visible_release_assets_map(existing, stage)
    expected = set(assets)
    unexpected = sorted(set(by_name) - expected)
    if unexpected:
        _fail(
            f"{stage}: collision: unexpected existing asset {unexpected[0]!r}; "
            "refusing to overwrite or delete it"
        )
    for name, asset in by_name.items():
        raw = client.download_asset(asset, name)
        if raw != assets[name]:
            _fail(
                f"{stage}: collision: existing asset {name!r} differs from built bytes; "
                "refusing to overwrite published/draft assets"
            )
    missing = sorted(expected - set(by_name))
    if missing:
        upload_url = release.get("upload_url")
        if not isinstance(upload_url, str) or not upload_url:
            _fail(f"{stage}: release response missing upload_url")
        for name in missing:
            try:
                client.upload_asset(upload_url, name, assets[name])
            except Exception as exc:
                draft_url = release.get("html_url") or ""
                _fail(
                    f"{stage}: failed asset {name!r}: {exc}; draft retained at "
                    f"{draft_url or release.get('id')}"
                )


def build_release_assets(
    repo_root: Path,
    selected_dirs: list[str],
    tag: str,
    markdown: str,
    *,
    owner: str,
    repo: str,
    public_base: str,
    prior_catalog: dict[str, Any] | None,
    key_path: Path | None,
    repo_overrides: Mapping[str, str | None],
) -> tuple[dict[str, bytes], dict[str, Any]]:
    repo_defaults = load_repo_defaults(repo_root)
    sources: list[PackageSource] = []
    seen_ids: set[str] = set()
    seen_assets: set[str] = set()
    for rel_dir in selected_dirs:
        src = parse_package_source(repo_root / rel_dir, repo_defaults=repo_defaults)
        if src.pkg_id in seen_ids:
            _fail(f"duplicate package id {src.pkg_id!r} across selected directories")
        seen_ids.add(src.pkg_id)
        asset_name = f"{src.pkg_id}-{src.version}.tar.gz"
        if asset_name in seen_assets:
            _fail(f"duplicate asset name {asset_name!r}")
        seen_assets.add(asset_name)
        sources.append(src)
    if repo_defaults.get("lockstep") is True and len(sources) > 1:
        versions = {s.pkg_id: s.version for s in sources}
        if len(set(versions.values())) != 1:
            detail = ", ".join(f"{pid}={ver}" for pid, ver in sorted(versions.items()))
            _fail(
                "repo.yml lockstep violation: all packages in this repository must share "
                f"one version ({detail})"
            )
    release_body, section_notes = parse_release_changelog(markdown, tag, sources)
    prior_entries: dict[str, dict[str, Any]] = {}
    if prior_catalog is not None:
        for p in prior_catalog.get("packages", []):
            if isinstance(p, dict) and isinstance(p.get("id"), str):
                prior_entries[p["id"]] = p
    repo_meta = derive_repo_metadata(
        repo_root,
        prior_catalog,
        owner=owner,
        repo=repo,
        public_base=public_base,
        overrides=repo_overrides,
    )

    def build_once() -> tuple[dict[str, bytes], list[dict[str, Any]], bytes]:
        archives: dict[str, bytes] = {}
        entries: list[dict[str, Any]] = []
        for src in sorted(sources, key=lambda s: s.pkg_id):
            where = f"{src.pkg_id} ({src.yaml_path})"
            cl = merge_changelog(
                src, prior_entries.get(src.pkg_id), section_notes.get(src.pkg_id), where
            )
            manifest, manifest_bytes, archive_bytes, payload_sha, archive_sha = compile_package(
                src, cl
            )
            asset_name = f"{src.pkg_id}-{src.version}.tar.gz"
            url = (
                f"{public_base.rstrip('/')}/{owner}/{repo}/releases/download/"
                f"{tag}/{urllib.parse.quote(asset_name, safe='')}"
            )
            entry = build_catalog_entry(
                manifest, payload_sha, archive_sha, url, archive_bytes=archive_bytes
            )
            archives[asset_name] = archive_bytes
            entries.append(entry)
        validate_catalog_dependencies(entries, "catalog")
        catalog_bytes = build_catalog_bytes(repo_meta, entries)
        return archives, entries, catalog_bytes

    archives1, entries1, catalog1 = build_once()
    archives2, entries2, catalog2 = build_once()
    if archives1 != archives2 or entries1 != entries2 or catalog1 != catalog2:
        _fail("reproducibility check failed: two builds did not produce identical bytes")
    # Optionally sign the exact catalog bytes. Unsigned releases still carry
    # SHA256SUMS so downloads and archives remain checksum-verifiable.
    catalog_bytes = catalog1
    assets: dict[str, bytes] = dict(archives1)
    assets["nactopus.json"] = catalog_bytes
    fingerprint: str | None = None
    signed = key_path is not None
    if key_path is not None:
        pub_pem = export_public_pem(key_path)
        sig_bytes = sign_catalog(catalog_bytes, key_path, Path("-"), pub_pem)
        fingerprint = fingerprint_public_pem(pub_pem)
        assets["nactopus.json.sig"] = sig_bytes
        assets["publisher.pub"] = pub_pem
    assets["SHA256SUMS"] = build_checksums(assets)
    # Independent verification through the consumer-side validator.
    verify_asset_bundle(
        assets,
        owner=owner,
        repo=repo,
        tag=tag,
        public_base=public_base,
        label="local release assets",
    )
    info = {
        "catalog": json.loads(catalog_bytes.decode("utf-8")),
        "fingerprint": fingerprint,
        "signed": signed,
        "release_body": release_body,
        "asset_names": sorted(assets),
    }
    return assets, info


# ---------------------------------------------------------------------------
# Main orchestration
# ---------------------------------------------------------------------------

def _parse_bool_input(value: Any, default: bool, name: str) -> bool:
    if value is None:
        return default
    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        low = value.strip().lower()
        if low == "true":
            return True
        if low == "false":
            return False
    _fail(f"{name}: expected true or false, got {value!r}")
    return default


@contextlib.contextmanager
def release_lock(owner: str, repo: str) -> Iterator[None]:
    """Serialize releases per repository on hosts that support flock."""
    if fcntl is None:  # pragma: no cover
        yield
        return
    lock_root = Path(tempfile.gettempdir()) / "nactopus-publisher-locks"
    lock_root.mkdir(mode=0o700, parents=True, exist_ok=True)
    key = _sha256(f"{owner.lower()}/{repo.lower()}".encode("utf-8"))[:32]
    lock_path = lock_root / f"{key}.lock"
    try:
        fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
    except OSError as exc:
        _fail(f"cannot open publisher lock {lock_path}: {exc}")
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)


def _run_publish_inner(args: argparse.Namespace) -> tuple[dict[str, Any], int]:
    repo_root = Path(args.repo_root or os.environ.get("GITHUB_WORKSPACE") or ".").resolve()
    if not repo_root.is_dir():
        _fail(f"repo root is not a directory: {repo_root}")
    env = os.environ
    packages_raw = args.packages if args.packages is not None else env.get("INPUT_PACKAGES")
    if packages_raw is None:
        _fail("--packages (or INPUT_PACKAGES) is required: JSON array of relative directories")
    selected_dirs = normalize_package_dirs(packages_raw, repo_root)
    tag = args.tag if args.tag is not None else env.get("INPUT_TAG")
    if not isinstance(tag, str) or not tag:
        _fail("--tag (or INPUT_TAG) is required")
    changelog_arg = args.changelog if args.changelog is not None else env.get("INPUT_CHANGELOG")
    if not isinstance(changelog_arg, str) or not changelog_arg:
        _fail("--changelog (or INPUT_CHANGELOG) is required")
    dry_run_value: Any = args.dry_run
    if dry_run_value is None:
        dry_run_value = env.get("INPUT_DRY_RUN", "true")
    dry_run = _parse_bool_input(dry_run_value, True, "dry_run")
    initial_arg: Any = True if args.initial_release else None
    if initial_arg is None:
        initial_arg = env.get("INPUT_INITIAL_RELEASE", "false")
    initial_release = _parse_bool_input(initial_arg, False, "initial_release")
    mode_arg = getattr(args, "mode", None)
    release_published_arg: Any = True if args.release_published else None
    if mode_arg == "release-published":
        release_published_arg = True
    elif mode_arg == "draft" and release_published_arg is None:
        release_published_arg = False
    if release_published_arg is None:
        release_published_arg = env.get("INPUT_RELEASE_PUBLISHED", "false")
    release_published = _parse_bool_input(release_published_arg, False, "release_published")
    draft_only_arg: Any = True if getattr(args, "draft_only", False) else None
    if mode_arg == "draft-only":
        draft_only_arg = True
    if draft_only_arg is None:
        draft_only_arg = env.get("INPUT_DRAFT_ONLY", "false")
    draft_only = _parse_bool_input(draft_only_arg, False, "draft_only")

    repository_arg = args.repository or env.get("GITHUB_REPOSITORY")
    if not repository_arg:
        # Best-effort remote fallback for a local checkout.
        try:
            proc = subprocess.run(
                ["git", "-C", str(repo_root), "remote", "get-url", "origin"],
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            )
            remote = proc.stdout.decode().strip() if proc.returncode == 0 else ""
            m = re.search(r"github\.com[:/]([^/]+)/([^/]+?)(?:\.git)?\Z", remote)
            if m:
                repository_arg = f"{m.group(1)}/{m.group(2)}"
        except OSError:
            pass
    if not repository_arg:
        _fail("--repository OWNER/REPO (or GITHUB_REPOSITORY) is required")
    owner, repo = parse_repository(repository_arg)
    public_base = (args.server_url or env.get("GITHUB_SERVER_URL") or "https://github.com").rstrip("/")
    _validate_endpoint_url(public_base, "GITHUB_SERVER_URL")
    api_url = args.api_url or env.get("GITHUB_API_URL") or "https://api.github.com"
    _validate_endpoint_url(api_url, "GITHUB_API_URL")

    if dry_run and release_published:
        _fail("--release-published cannot be combined with dry_run=true")
    if dry_run and draft_only:
        _fail(
            "--draft-only (draft_only: true) cannot be combined with dry_run=true; "
            "pass --no-dry-run (or dry_run: 'false') to upload and verify a draft"
        )
    if draft_only and release_published:
        _fail(
            "--draft-only (draft_only: true) cannot be combined with "
            "--release-published (release_published: true)"
        )
    if draft_only and mode_arg == "draft":
        _fail("--draft-only (draft_only: true) cannot be combined with --mode draft")

    commit_sha = verify_tag_checkout(repo_root, tag, live=not dry_run)
    verify_complete_snapshot(repo_root, selected_dirs)
    changelog_path = resolve_changelog_path(repo_root, changelog_arg)
    try:
        markdown = changelog_path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        _fail(f"changelog {changelog_arg}: cannot read UTF-8 Markdown: {exc}")

    assets_dir = Path(args.assets_dir).resolve() if args.assets_dir else (repo_root / "dist" / "publish")
    if assets_dir == repo_root:
        _fail("assets_dir must not be the repository root")

    repo_overrides = {
        "name": args.repo_name,
        "description": args.repo_description,
        "maintainer": args.repo_maintainer,
        "url": args.repo_url,
    }
    live = not dry_run
    token = ""
    client: GitHubClient | None = None
    prior_catalog: dict[str, Any] | None = None
    prior_info: dict[str, Any] | None = None
    prior_tag: str | None = None
    prior_release: dict[str, Any] | None = None
    login: str | None = None
    existing_release_target: dict[str, Any] | None = None
    if live:
        token = env.get("GH_TOKEN", "")
        if not token:
            _fail("GH_TOKEN is required for live publication (provide it only from the protected release job environment)")
        client = GitHubClient(api_url=api_url, token=token, owner=owner, repo=repo)
        login = client.authenticated_login()
        existing_release_target = client.release_by_tag(tag)
        # GitHub's tag endpoint can omit drafts. Use the authenticated
        # paginated listing before deciding that a new draft is needed.
        if existing_release_target is None and not release_published:
            matches = [r for r in client.list_releases() if r.get("tag_name") == tag]
            if len(matches) > 1:
                _fail(f"Multiple releases for tag {tag!r}; refusing ambiguous retry")
            existing_release_target = matches[0] if matches else None
        if release_published:
            if existing_release_target is None:
                _fail(f"--release-published requires an existing release for tag {tag!r}")
            if existing_release_target.get("draft"):
                _fail(f"existing release for tag {tag!r} is a draft; use the draft flow")
            if existing_release_target.get("prerelease"):
                _fail(f"existing release for tag {tag!r} is a prerelease, not stable")
            _check_release_owned(existing_release_target, login)
        elif existing_release_target is not None and not existing_release_target.get("draft"):
            _fail(
                f"release for tag {tag!r} is already published; refusing to rewrite it "
                "(use --release-published to verify/attach)"
            )
        if args.prior_assets_dir:
            prior_tag, prior_info = load_local_prior_assets(
                Path(args.prior_assets_dir), owner=owner, repo=repo, public_base=public_base
            )
            prior_catalog = prior_info["catalog"]
        else:
            prior_release, prior_info = fetch_prior_catalog(
                client, current_tag=tag, owner=owner, repo=repo, public_base=public_base
            )
            if prior_info is not None:
                prior_catalog = prior_info["catalog"]
            if initial_release:
                if prior_catalog is not None:
                    _fail("--initial-release requested but a prior published catalog exists")
            elif prior_catalog is None and release_published and existing_release_target is not None:
                # In release-published mode an already-published release may
                # itself be the only verified catalog; use it as the prior for
                # idempotent verification without rewriting its metadata.
                rid = existing_release_target.get("id")
                if isinstance(rid, int):
                    existing_assets = client.list_release_assets(rid)
                    by_name = _visible_release_assets_map(
                        existing_assets, f"existing release {tag}"
                    )
                    if "nactopus.json" in by_name:
                        downloaded: dict[str, bytes] = {}
                        for name, asset in by_name.items():
                            downloaded[name] = client.download_asset(asset, name)
                        info_existing = verify_asset_bundle(
                            downloaded,
                            owner=owner,
                            repo=repo,
                            tag=tag,
                            public_base=public_base,
                            label=f"existing release {tag}",
                        )
                        prior_info = info_existing
                        prior_catalog = info_existing["catalog"]
                        prior_tag = None
            if prior_catalog is None and not initial_release:
                _fail(
                    "no prior published catalog exists in repository history; pass "
                    "--initial-release (or initial_release: true) to explicitly publish "
                    "the first release"
                )
            if prior_release is not None:
                prior_tag = prior_release.get("tag_name") or prior_tag
    else:
        if args.prior_assets_dir:
            prior_tag, prior_info = load_local_prior_assets(
                Path(args.prior_assets_dir), owner=owner, repo=repo, public_base=public_base
            )
            prior_catalog = prior_info["catalog"]

    with signing_key_context() as key_path:
        if prior_info is not None and prior_info.get("signed") and key_path is None:
            prior_label = prior_tag or f"existing release {tag}"
            _fail(
                "refusing signed-to-unsigned downgrade: prior catalog "
                f"({prior_label}) is signed; set NACTOPUS_SIGNING_KEY_PEM to "
                "sign this release"
            )
        assets, info = build_release_assets(
            repo_root,
            selected_dirs,
            tag,
            markdown,
            owner=owner,
            repo=repo,
            public_base=public_base,
            prior_catalog=prior_catalog,
            key_path=key_path,
            repo_overrides=repo_overrides,
        )
        validate_against_prior(
            info["catalog"]["packages"],
            prior_catalog,
            tag=tag,
            initial_release=initial_release,
            prior_tag=prior_tag,
        )
        # If prior catalog exists, compare embedded prior entries as well.
        _write_assets_dir(assets_dir, assets)
        catalog_path = assets_dir / "nactopus.json"
        result_mode = (
            "dry_run" if dry_run
            else ("release_published" if release_published
                  else ("draft_only" if draft_only else "draft"))
        )
        result: dict[str, Any] = {
            "ok": True,
            "mode": result_mode,
            "tag": tag,
            "repository": f"{owner}/{repo}",
            "catalog_path": str(catalog_path),
            "assets_dir": str(assets_dir),
            "release_url": "",
            "fingerprint": info["fingerprint"],
            "signed": info["signed"],
            "assets": info["asset_names"],
        }
        if not dry_run:
            assert client is not None
            release_url = ""
            if release_published:
                existing = existing_release_target
                if existing is None:
                    _fail(f"--release-published requires an existing release for tag {tag!r}")
                if existing.get("draft"):
                    _fail(f"existing release for tag {tag!r} is a draft; use the draft flow")
                if existing.get("prerelease"):
                    _fail(f"existing release for tag {tag!r} is a prerelease, not stable")
                _check_release_owned(existing, login)
                attach_or_resume_assets(
                    client, existing, assets, stage=f"release-published {tag}"
                )
                verify_release_downloads(
                    client,
                    existing,
                    assets,
                    owner=owner,
                    repo=repo,
                    tag=tag,
                    public_base=public_base,
                    stage=f"release-published {tag}",
                )
                release = existing
            else:
                existing = existing_release_target
                if existing is not None:
                    if not existing.get("draft"):
                        _fail(
                            f"release for tag {tag!r} is already published; refusing to "
                            "rewrite it (use --release-published to verify/attach)"
                        )
                    _check_release_owned(existing, login)
                    _check_release_identity(
                        existing,
                        tag=tag,
                        target_commitish=commit_sha,
                    )
                    # Check exact commit target if API exposes it.
                    if (
                        commit_sha
                        and existing.get("target_commitish")
                        and existing.get("target_commitish") != commit_sha
                    ):
                        _fail(
                            f"draft collision for tag {tag!r}: target commit "
                            f"{existing.get('target_commitish')!r} does not match {commit_sha}"
                        )
                    if existing.get("body") not in (None, info["release_body"]):
                        _fail(
                            f"draft collision for tag {tag!r}: existing draft body differs"
                        )
                    release = existing
                else:
                    release = client.create_draft_release(
                        tag,
                        commit_sha or "",
                        tag,
                        info["release_body"],
                    )
                attach_or_resume_assets(
                    client, release, assets, stage=f"draft {tag}"
                )
                verify_release_downloads(
                    client,
                    release,
                    assets,
                    owner=owner,
                    repo=repo,
                    tag=tag,
                    public_base=public_base,
                    stage=f"draft {tag}",
                )
                if not draft_only:
                    try:
                        release = client.update_release(
                            int(release["id"]),
                            {"draft": False, "prerelease": False, "make_latest": "true"},
                        )
                    except Exception as exc:
                        _fail(
                            f"failed to publish validated draft for {tag}: {exc}; draft retained"
                        )
            if not draft_only:
                try:
                    verify_public_downloads(
                        assets,
                        owner=owner,
                        repo=repo,
                        tag=tag,
                        public_base=public_base,
                    )
                except PublisherError as exc:
                    # Published bytes did not verify anonymously: stop announcements
                    # and flag the source unavailable instead of reporting success.
                    _fail(
                        f"source unavailable: public verification failed after publication: {exc}"
                    )
                release_url = (
                    release.get("html_url")
                    if isinstance(release.get("html_url"), str)
                    else f"{public_base}/{owner}/{repo}/releases/tag/{tag}"
                )
                result["release_url"] = release_url
        if info["signed"]:
            # Expose the fingerprint for operator verification of signed releases.
            print(f"publisher fingerprint: {info['fingerprint']}", file=sys.stderr)
        else:
            print(
                "publisher signing: unsigned (NACTOPUS_SIGNING_KEY_PEM not set)",
                file=sys.stderr,
            )
        return result, 0


def run_publish(args: argparse.Namespace) -> tuple[dict[str, Any], int]:
    dry_run_value: Any = args.dry_run
    if dry_run_value is None:
        dry_run_value = os.environ.get("INPUT_DRY_RUN", "true")
    dry_run = _parse_bool_input(dry_run_value, True, "dry_run")
    if dry_run:
        return _run_publish_inner(args)
    repository_arg = args.repository or os.environ.get("GITHUB_REPOSITORY")
    owner, repo = ("unknown", "unknown")
    if repository_arg:
        try:
            owner, repo = parse_repository(repository_arg)
        except PublisherError:
            pass
    with release_lock(owner, repo):
        return _run_publish_inner(args)


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="publish.py",
        description=(
            "Build, verify, optionally sign and publish Nactopus packages from "
            "package.yml sources. Dry-run is the default and never uses the "
            "network or GH_TOKEN; signing requires NACTOPUS_SIGNING_KEY_PEM."
        ),
    )
    parser.add_argument("--repo-root", default=None, help="Checkout root (default: $GITHUB_WORKSPACE or cwd)")
    parser.add_argument("--packages", default=None, help="JSON array of relative package directories")
    parser.add_argument("--tag", default=None, help="Existing v-prefixed release tag (vX.Y.Z)")
    parser.add_argument("--changelog", default=None, help="Relative Markdown changelog path")
    parser.add_argument(
        "--dry-run",
        nargs="?",
        const="true",
        default=None,
        help=(
            "true (default) builds and verifies locally with no network calls; "
            "signs when NACTOPUS_SIGNING_KEY_PEM is set, otherwise unsigned"
        ),
    )
    parser.add_argument("--no-dry-run", dest="dry_run", action="store_const", const="false", help="Enable live GitHub publication")
    parser.add_argument(
        "--initial-release",
        action="store_true",
        default=False,
        help="Explicitly allow creating the first release when no prior catalog exists",
    )
    parser.add_argument(
        "--release-published",
        action="store_true",
        default=False,
        help="Attach to/verify an existing published release without rewriting it",
    )
    parser.add_argument(
        "--draft-only",
        action="store_true",
        default=False,
        help=(
            "Upload and verify assets on a retained draft without publishing "
            "or changing latest (requires --no-dry-run; conflicts with "
            "--release-published)"
        ),
    )
    parser.add_argument(
        "--mode",
        choices=("draft", "release-published", "draft-only"),
        default=None,
        help="Release flow mode: draft (default), release-published or draft-only",
    )
    parser.add_argument("--repository", default=None, help="OWNER/REPO (default: $GITHUB_REPOSITORY)")
    parser.add_argument("--api-url", default=None, help="GitHub API base (default: $GITHUB_API_URL or https://api.github.com)")
    parser.add_argument("--server-url", default=None, help="GitHub public base (default: $GITHUB_SERVER_URL or https://github.com)")
    parser.add_argument("--assets-dir", default=None, help="Output assets directory (default: <repo>/dist/publish)")
    parser.add_argument(
        "--prior-assets-dir",
        default=None,
        help="Local prior verified release assets directory (dry-run fixtures/tests)",
    )
    parser.add_argument("--repo-name", default=None, help="Override catalog repo.name")
    parser.add_argument("--repo-description", default=None, help="Override catalog repo.description")
    parser.add_argument("--repo-maintainer", default=None, help="Override catalog repo.maintainer")
    parser.add_argument("--repo-url", default=None, help="Override catalog repo.url")
    parser.add_argument(
        "--github-output",
        default=None,
        help="Write catalog_path/assets_dir/release_url to a GitHub Actions output file",
    )
    parser.add_argument("--result-file", default=None, help="Optional path to write the result JSON")
    return parser


def _write_github_output(path_str: str, result: Mapping[str, Any]) -> None:
    path = Path(path_str)
    lines = []
    for key in ("catalog_path", "assets_dir", "release_url"):
        value = str(result.get(key, ""))
        if "\n" in value or "\r" in value:
            _fail(f"github output {key} contains a newline")
        lines.append(f"{key}={value}\n")
    with open(path, "a", encoding="utf-8") as fh:
        fh.writelines(lines)


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        result, code = run_publish(args)
    except PublisherError as exc:
        print(f"publish: error: {exc}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("publish: interrupted; temporary key files cleaned up", file=sys.stderr)
        return 130
    except Exception as exc:  # pragma: no cover - defensive top-level guard
        print(f"publish: error: {exc}", file=sys.stderr)
        return 1
    github_output = args.github_output or os.environ.get("GITHUB_OUTPUT")
    if github_output:
        try:
            _write_github_output(github_output, result)
        except (OSError, PublisherError) as exc:
            print(f"publish: error: cannot write GitHub output: {exc}", file=sys.stderr)
            return 1
    if args.result_file:
        try:
            Path(args.result_file).write_text(
                json.dumps(result, indent=2, ensure_ascii=False) + "\n",
                encoding="utf-8",
            )
        except OSError as exc:
            print(f"publish: error: cannot write result file: {exc}", file=sys.stderr)
            return 1
    print(json.dumps(result, ensure_ascii=False))
    return code


if __name__ == "__main__":
    sys.exit(main())
