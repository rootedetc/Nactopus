#!/usr/bin/env python3
"""Validate the curated Nactopus community source directory.

Usage:
    python3 tools/validate_directory.py [--file PATH]

The file defaults to sources-directory.json at the repository root. Validation
checks the v1 schema, required fields, bounded text fields, safe HTTPS URLs,
optional homepage/tags and unique source ids and urls.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_FILE = ROOT / "sources-directory.json"

ID_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{1,47}\Z")
MAX_NAME = 80
MAX_AUTHOR = 60
MAX_DESCRIPTION = 240
MAX_TAGS = 5
MAX_TAG_LENGTH = 32


class DirectoryError(ValueError):
    """The source directory does not satisfy the directory schema."""


def validate_https_url(value, field):
    if not isinstance(value, str) or not value:
        raise DirectoryError(f"{field} must be a nonempty https:// URL")
    if len(value) > 2048:
        raise DirectoryError(f"{field} exceeds 2048 characters")
    if not value.startswith("https://"):
        raise DirectoryError(f"{field} must use https://")
    if any(ord(ch) <= 0x20 or ord(ch) == 0x7F for ch in value):
        raise DirectoryError(f"{field} must not contain whitespace or control characters")
    if "?" in value or "#" in value:
        raise DirectoryError(f"{field} must not contain a query or fragment")
    try:
        parts = urlsplit(value)
        host = parts.hostname
        _ = parts.port
    except ValueError as exc:
        raise DirectoryError(f"{field} is not a valid URL: {exc}") from None
    if parts.scheme != "https" or not parts.netloc or not host:
        raise DirectoryError(f"{field} must be a valid https:// URL with a host")
    if parts.username is not None or parts.password is not None or "@" in parts.netloc:
        raise DirectoryError(f"{field} must not contain credentials")
    if parts.query or parts.fragment:
        raise DirectoryError(f"{field} must not contain a query or fragment")
    return value


def _validate_text(entry, field, max_length, entry_label):
    value = entry.get(field)
    if not isinstance(value, str):
        raise DirectoryError(f"{entry_label}: {field} must be a string")
    if not value.strip():
        raise DirectoryError(f"{entry_label}: {field} must be nonempty")
    if len(value) > max_length:
        raise DirectoryError(
            f"{entry_label}: {field} must be at most {max_length} characters"
        )
    return value


def validate_entry(entry, index):
    if not isinstance(entry, dict):
        raise DirectoryError(f"sources[{index}] must be an object")
    entry_id = entry.get("id")
    if not isinstance(entry_id, str) or not ID_RE.fullmatch(entry_id):
        raise DirectoryError(
            f"sources[{index}]: id must match ^[a-z0-9][a-z0-9_-]{{1,47}}$"
        )
    label = f"sources[{index}] ({entry_id})"
    _validate_text(entry, "name", MAX_NAME, label)
    _validate_text(entry, "author", MAX_AUTHOR, label)
    _validate_text(entry, "description", MAX_DESCRIPTION, label)
    if "url" not in entry:
        raise DirectoryError(f"{label}: missing url")
    validate_https_url(entry.get("url"), f"{label}: url")
    if "homepage" in entry:
        validate_https_url(entry.get("homepage"), f"{label}: homepage")
    if "tags" in entry:
        tags = entry.get("tags")
        if not isinstance(tags, list):
            raise DirectoryError(f"{label}: tags must be a list")
        if len(tags) > MAX_TAGS:
            raise DirectoryError(f"{label}: tags must contain at most {MAX_TAGS} entries")
        for tag_index, tag in enumerate(tags):
            if not isinstance(tag, str) or not tag.strip():
                raise DirectoryError(
                    f"{label}: tags[{tag_index}] must be a nonempty string"
                )
            if len(tag) > MAX_TAG_LENGTH:
                raise DirectoryError(
                    f"{label}: tags[{tag_index}] must be at most "
                    f"{MAX_TAG_LENGTH} characters"
                )
            if any(ord(ch) < 0x20 or ord(ch) == 0x7F for ch in tag):
                raise DirectoryError(
                    f"{label}: tags[{tag_index}] must not contain control characters"
                )
    return entry_id, entry["url"]


def validate_directory(data):
    if not isinstance(data, dict):
        raise DirectoryError("directory root must be a JSON object")
    schema_version = data.get("schema_version")
    if type(schema_version) is not int or schema_version != 1:
        raise DirectoryError("schema_version must be 1")
    sources = data.get("sources")
    if not isinstance(sources, list):
        raise DirectoryError("sources must be a list")
    seen_ids = set()
    seen_urls = set()
    for index, entry in enumerate(sources):
        entry_id, url = validate_entry(entry, index)
        if entry_id in seen_ids:
            raise DirectoryError(f"duplicate source id: {entry_id}")
        if url in seen_urls:
            raise DirectoryError(f"duplicate source url: {url}")
        seen_ids.add(entry_id)
        seen_urls.add(url)
    return data


def load_directory(path):
    try:
        text = Path(path).read_text(encoding="utf-8")
    except OSError as exc:
        raise DirectoryError(f"cannot read {path}: {exc}") from None
    except UnicodeDecodeError as exc:
        raise DirectoryError(f"{path} is not valid UTF-8: {exc}") from None
    try:
        data = json.loads(text, parse_constant=lambda value: (_ for _ in ()).throw(
            ValueError(f"invalid JSON constant: {value}")
        ))
    except (json.JSONDecodeError, ValueError) as exc:
        raise DirectoryError(f"{path} is not valid JSON: {exc}") from None
    return validate_directory(data)


def build_parser():
    parser = argparse.ArgumentParser(
        description="Validate the curated Nactopus source directory JSON."
    )
    parser.add_argument(
        "--file",
        default=str(DEFAULT_FILE),
        help="path to sources-directory.json (default: sources-directory.json)",
    )
    return parser


def main(argv=None):
    args = build_parser().parse_args(argv)
    try:
        data = load_directory(args.file)
    except DirectoryError as exc:
        print(f"{args.file}: {exc}", file=sys.stderr)
        return 1
    print(f"{args.file} valid ({len(data['sources'])} sources)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
