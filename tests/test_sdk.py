#!/usr/bin/env python3
"""Tests for the Nactopus package SDK (strict YAML, manifests, archives, lifecycle)."""
import gzip
import hashlib
import io
import json
import os
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
TOOLS = ROOT / "tools"
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

from sdk import (  # noqa: E402
    ArchiveEntry,
    ArchiveError,
    BuildError,
    HookError,
    IsolationUnavailable,
    ManifestError,
    PackageTestError,
    VersionError,
    YamlError,
    build_package,
    build_tar_gz,
    compare_versions,
    compile_package,
    compile_yaml_manifest,
    compute_payload_sha256_from_bytes_map,
    constraint_satisfied,
    detect_isolation,
    extract_verified,
    format_version,
    load_yaml,
    parse_constraint,
    parse_version,
    parse_yaml,
    run_package_test,
    schema_defaults,
    validate_manifest,
    validate_settings_schema,
    validate_settings_values,
    verify_archive_bytes,
    verify_archive_file,
)
from sdk.manifest import HOOKS  # noqa: E402
from sdk.scaffold import minimal_png_bytes  # noqa: E402
import sdk.testing as sdk_testing  # noqa: E402
import pack_pkg  # noqa: E402


def run_cli(args, *, cwd=None, env=None, timeout=90):
    return subprocess.run(
        [sys.executable, str(TOOLS / "nactopus.py"), *args],
        cwd=str(cwd) if cwd else str(ROOT),
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=timeout,
    )


def write_pkg(path, yaml_text, *, files=None, hooks=None):
    root = Path(path)
    (root / "payload").mkdir(parents=True, exist_ok=True)
    (root / "payload" / "icon.png").write_bytes(minimal_png_bytes())
    if files:
        for rel, content in files.items():
            target = root / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            if isinstance(content, bytes):
                target.write_bytes(content)
            else:
                target.write_text(content, encoding="utf-8")
    if hooks:
        for name, body in hooks.items():
            target = root / name
            target.write_text(body, encoding="utf-8")
            target.chmod(0o755)
    (root / "package.yml").write_text(yaml_text, encoding="utf-8")
    return root


BASE_YAML = """\
id: hello
name: Hello
version: "1.0.0"
author: Example
description: Show a local greeting.
category: app
firmware: ["44.07.33.32"]
entrypoint: payload/Main.qml
settings:
  - {key: friendly, label: Friendly greeting, type: toggle, default: true}
"""


def make_raw_tar_gz(members):
    """members: list of dicts {name, type?, data?, linkname?, mode?}."""
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        for spec in members:
            info = tarfile.TarInfo(spec["name"])
            info.mtime = 0
            info.uid = info.gid = 0
            info.uname = info.gname = "root"
            info.mode = spec.get("mode", 0o644)
            kind = spec.get("type", "file")
            data = spec.get("data", b"")
            if isinstance(data, str):
                data = data.encode("utf-8")
            if kind == "dir":
                info.type = tarfile.DIRTYPE
                info.mode = spec.get("mode", 0o755)
                info.size = 0
                tar.addfile(info)
            elif kind == "symlink":
                info.type = tarfile.SYMTYPE
                info.linkname = spec.get("linkname", "manifest.json")
                info.size = 0
                tar.addfile(info)
            elif kind == "hardlink":
                info.type = tarfile.LNKTYPE
                info.linkname = spec.get("linkname", "manifest.json")
                info.size = 0
                tar.addfile(info)
            elif kind == "fifo":
                info.type = tarfile.FIFOTYPE
                info.size = 0
                tar.addfile(info)
            else:
                info.type = tarfile.REGTYPE
                info.size = len(data)
                tar.addfile(info, io.BytesIO(data))
    return gzip.compress(buf.getvalue(), mtime=0)


class TestYamlParser(unittest.TestCase):
    def test_block_and_inline_constructs(self):
        text = """\
# leading comment
id: hello
name: Hello # trailing comment
version: "1.0.0"
enabled: true
disabled: false
nothing: null
count: -5
tags: [one, "two, three", true, 4]
inline: {key: friendly, label: Friendly greeting, default: true}
nested:
  outer:
    - first
    - second
  inner:
    - id: base
      version: ">=1.2.0,<2.0.0"
    - id: two
      version: "=1.0.0"
    - {id: three, version: "<=2.0.0"}
single: 'it''s ok'
double: "line\\nA\\u0042"
url: https://example.com/path
empty_list: []
empty_map: {}
"""
        data = parse_yaml(text, "package.yml")
        self.assertEqual(data["id"], "hello")
        self.assertEqual(data["name"], "Hello")
        self.assertIs(data["enabled"], True)
        self.assertIs(data["disabled"], False)
        self.assertIsNone(data["nothing"])
        self.assertEqual(data["count"], -5)
        self.assertEqual(data["tags"], ["one", "two, three", True, 4])
        self.assertEqual(
            data["inline"],
            {"key": "friendly", "label": "Friendly greeting", "default": True},
        )
        self.assertEqual(
            data["nested"]["outer"], ["first", "second"]
        )
        self.assertEqual(
            data["nested"]["inner"],
            [
                {"id": "base", "version": ">=1.2.0,<2.0.0"},
                {"id": "two", "version": "=1.0.0"},
                {"id": "three", "version": "<=2.0.0"},
            ],
        )
        self.assertEqual(data["single"], "it's ok")
        self.assertEqual(data["double"], "line\nAB")
        self.assertEqual(data["url"], "https://example.com/path")
        self.assertEqual(data["empty_list"], [])
        self.assertEqual(data["empty_map"], {})

    def test_quoted_scalars_and_comments_hash_inside_quotes(self):
        data = parse_yaml('a: "x # y" # real comment\nb: \'# not comment\'\n', "f.yml")
        self.assertEqual(data, {"a": "x # y", "b": "# not comment"})
        self.assertEqual(parse_yaml("- one\n- two\n", "f.yml"), ["one", "two"])
        self.assertEqual(parse_yaml("a:\n  scalar\n", "f.yml"), {"a": "scalar"})

    def test_rejects_duplicate_keys_block_nested_and_inline(self):
        for text in (
            "a: 1\na: 2\n",
            "a:\n  b: 1\n  b: 2\n",
            "a: {x: 1, x: 2}\n",
            "a:\n  - {x: 1, x: 2}\n",
        ):
            with self.subTest(text=text):
                with self.assertRaisesRegex(YamlError, "duplicate key"):
                    parse_yaml(text, "f.yml")

    def test_rejects_anchors_aliases_tags_merge_and_directives(self):
        for text in (
            "a: &anchor x\n",
            "a: *alias\n",
            "a: !custom x\n",
            "a: !!str x\n",
            "a: <<\n",
            "%YAML 1.2\na: 1\n",
            "---\na: 1\n",
            "a: 1\n...\n",
        ):
            with self.subTest(text=text):
                with self.assertRaises(YamlError):
                    parse_yaml(text, "f.yml")

    def test_rejects_implicit_coercions_and_ambiguous_scalars(self):
        bad_values = (
            "yes", "no", "on", "off", "y", "n",
            "True", "TRUE", "False", "FALSE",
            "Null", "NULL", "~",
            "1.0", "1.0.0", "44.07.33.32", "0x10", "0o7", "0b101",
            "1e3", "1_000", ".5", ".inf", ".nan", "2026-01-01",
            "01", "-0", "+1",
        )
        for value in bad_values:
            with self.subTest(value=value):
                with self.assertRaises(YamlError):
                    parse_yaml(f"a: {value}\n", "f.yml")

    def test_rejects_unsupported_syntax_with_location(self):
        bad_docs = (
            "a: |\n  text\n",
            "a: >\n  text\n",
            "a: [one, two,]\n",
            "a: {x: 1,}\n",
            "a: [one, [nested]\n",
            "a: {x: }\n",
            'a: "unterminated\n',
            "a: 'unterminated\n",
            "a:\n\t- x\n",
            "a: 1\n   b: 2\n",
            "a: 1\na2: [x, y\n",
            "a:\n  b: 1\n c: 2\n",
            "a: [x, y] trailing\n",
        )
        for text in bad_docs:
            with self.subTest(text=text):
                with self.assertRaises(YamlError) as ctx:
                    parse_yaml(text, "pkg/package.yml")
                message = str(ctx.exception)
                self.assertIn("pkg/package.yml", message)
                self.assertIn("line", message)

    def test_load_yaml_file_errors_include_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            missing = Path(tmp) / "missing.yml"
            with self.assertRaises(YamlError) as ctx:
                load_yaml(missing)
            self.assertIn(str(missing), str(ctx.exception))
            bad = Path(tmp) / "bad.yml"
            bad.write_text("a: 1\na: 2\n", encoding="utf-8")
            with self.assertRaises(YamlError) as ctx:
                load_yaml(bad)
            self.assertIn(str(bad), str(ctx.exception))
            self.assertIn("duplicate key", str(ctx.exception))


class TestVersionsAndConstraints(unittest.TestCase):
    def test_version_parse_and_compare_vectors(self):
        self.assertEqual(parse_version("1.10.0"), (1, 10, 0))
        self.assertEqual(parse_version("1.9.9"), (1, 9, 9))
        self.assertEqual(compare_versions("1.10.0", "1.9.9"), 1)
        self.assertEqual(compare_versions("1.9.9", "1.10.0"), -1)
        self.assertEqual(compare_versions("1.2.3", "1.2.3"), 0)
        self.assertEqual(compare_versions("0.0.0", "0.0.0"), 0)
        self.assertEqual(compare_versions("2147483647.2147483647.2147483647",
                                          "2147483647.2147483647.2147483647"), 0)
        self.assertEqual(format_version((1, 10, 0)), "1.10.0")
        self.assertEqual(format_version("1.10.0"), "1.10.0")

    def test_version_rejects_noncanonical_and_out_of_range(self):
        for bad in (
            "1.0", "1.0.0.0", "01.2.3", "1.02.3", "1.2.03",
            "2147483648.0.0", "0.0.0-rc1", "v1.0.0", "1.0.x", "1.0.0 ",
            "", 100, None, "1.0.0\n", " 1.0.0",
        ):
            with self.subTest(bad=bad):
                with self.assertRaises(VersionError):
                    parse_version(bad)

    def test_constraint_syntax_and_solver_vectors(self):
        self.assertTrue(constraint_satisfied("1.10.0", ">=1.10.0,<2.0.0"))
        self.assertFalse(constraint_satisfied("1.9.9", ">=1.10.0,<2.0.0"))
        self.assertTrue(constraint_satisfied("1.2.3", "=1.2.3"))
        self.assertTrue(constraint_satisfied("1.2.3", ">=1.2.3,<=1.2.3"))
        self.assertFalse(constraint_satisfied("1.2.4", "<=1.2.3"))
        self.assertTrue(constraint_satisfied("1.9.10", ">1.9.9,<1.10.0"))
        self.assertTrue(constraint_satisfied("1.10.0", ">1.9.9,<=1.10.0"))
        self.assertFalse(constraint_satisfied("1.10.0", ">1.10.0,<2.0.0"))
        self.assertEqual(
            parse_constraint(">=1.2.0,<2.0.0"),
            ((">=", (1, 2, 0)), ("<", (2, 0, 0))),
        )
        for bad in (
            "", " ", ">= 1.0.0", ">=1.0.0, <2.0.0",
            ">=1.0.0,<2.0.0,", "1.0.0", "==1.0.0", "=>1.0.0",
            ">=1.*.0", ">=1.0.x", ">=1.0.0-rc1", "~1.0.0", "^1.0.0",
            ">=2.0.0,<1.0.0", ">=1.0.0,<1.0.0", ">1.0.0,<1.0.1",
            ">2147483647.2147483647.2147483647",
            "<0.0.0", ">=1.0.0,>=1.0.0", "=1.0.0,=1.0.1",
            ">=1.0.0,<2.0.0,>=1.0.0", ">=1.000.0",
        ):
            with self.subTest(bad=bad):
                with self.assertRaises(VersionError):
                    parse_constraint(bad)


class TestManifestValidation(unittest.TestCase):
    def setUp(self):
        self.fixture_path = ROOT / "tests" / "fixtures" / "first-release.json"
        self.fixture = json.loads(self.fixture_path.read_text(encoding="utf-8"))
        self.base_yaml = parse_yaml(BASE_YAML, "package.yml")
        self.files = {
            "payload/icon.png": minimal_png_bytes(),
            "payload/Main.qml": b"import QtQuick 2.0\nItem {}\n",
        }

    def test_shared_fixture_valid_fields_compile(self):
        data = dict(self.base_yaml)
        data.update(self.fixture["valid"])
        data["version"] = "1.2.0"
        data["settings"] = []
        manifest = compile_yaml_manifest(
            data, source="package.yml", files=self.files
        )
        self.assertEqual(manifest["entrypoint"], "payload/Main.qml")
        self.assertEqual(
            manifest["depends"],
            [{"id": "base", "version": ">=1.2.0,<2.0.0"}],
        )
        self.assertEqual(manifest["lockstep"], ["base"])
        self.assertEqual(manifest["min_manager"], "0.2.1")
        self.assertEqual(manifest["icon"], "payload/icon.png")
        self.assertEqual(manifest["hardware"], [])
        self.assertEqual(manifest["conflicts"], [])
        self.assertIs(manifest["requires_reboot"], False)
        self.assertEqual(manifest["settings_schema"], [])

    def test_shared_fixture_invalid_fields_rejected(self):
        for bad in self.fixture["invalid"]:
            with self.subTest(bad=bad):
                data = dict(self.base_yaml)
                data.update(bad)
                with self.assertRaises(ManifestError) as ctx:
                    compile_yaml_manifest(data, source="package.yml", files=self.files)
                message = str(ctx.exception)
                self.assertIn("package.yml", message)
                self.assertIn("field", message)
                self.assertTrue(
                    "entrypoint" in message
                    or "min_manager" in message
                    or "lockstep" in message
                )

    def test_absent_new_fields_omitted_and_defaults_only_for_legacy_fields(self):
        data = dict(self.base_yaml)
        data.pop("entrypoint")
        data["category"] = "utility"
        data["settings"] = []
        manifest = compile_yaml_manifest(data, source="package.yml", files=self.files)
        for field in ("entrypoint", "depends", "lockstep", "min_manager",
                      "summary", "changelog", "screenshots", "icon_url"):
            self.assertNotIn(field, manifest)
        self.assertEqual(manifest["icon"], "payload/icon.png")
        self.assertEqual(manifest["hardware"], [])
        self.assertEqual(manifest["conflicts"], [])
        self.assertEqual(manifest["settings_schema"], [])
        self.assertIs(manifest["requires_reboot"], False)
        # Empty present arrays stay on the wire.
        data["depends"] = []
        data["lockstep"] = []
        data["min_manager"] = "0.0.0"
        data["summary"] = "Short"
        manifest = compile_yaml_manifest(data, source="package.yml", files=self.files)
        self.assertEqual(manifest["depends"], [])
        self.assertEqual(manifest["lockstep"], [])
        self.assertEqual(manifest["min_manager"], "0.0.0")
        self.assertEqual(manifest["summary"], "Short")

    def test_app_entrypoint_required_and_restricted(self):
        data = dict(self.base_yaml)
        data.pop("entrypoint")
        with self.assertRaisesRegex(ManifestError, "required for new SDK apps"):
            compile_yaml_manifest(data, source="package.yml", files=self.files)
        data = dict(self.base_yaml)
        data["entrypoint"] = "payload/../bad.qml"
        with self.assertRaisesRegex(ManifestError, "traversal"):
            compile_yaml_manifest(data, source="package.yml", files=self.files)
        for bad in (
            "payload/Main.txt", "Main.qml", "/payload/Main.qml",
            "payload/.hidden.qml", "payload//Main.qml", "payload/a\\b.qml",
            "payload/dir/Main.qml", "other/Main.qml",
        ):
            with self.subTest(bad=bad):
                data = dict(self.base_yaml)
                data["entrypoint"] = bad
                with self.assertRaises(ManifestError):
                    compile_yaml_manifest(data, source="package.yml", files=self.files)
        # utility cannot declare entrypoint
        data = dict(self.base_yaml)
        data["category"] = "utility"
        with self.assertRaisesRegex(ManifestError, "only allowed for apps"):
            compile_yaml_manifest(data, source="package.yml", files=self.files)
        # nested regular qml is accepted
        data = dict(self.base_yaml)
        data["entrypoint"] = "payload/ui/Main.qml"
        files = dict(self.files)
        files["payload/ui/Main.qml"] = b"import QtQuick 2.0\nItem {}\n"
        manifest = compile_yaml_manifest(data, source="package.yml", files=files)
        self.assertEqual(manifest["entrypoint"], "payload/ui/Main.qml")
        # legacy manifest without entrypoint remains valid
        legacy = {
            "id": "legacy", "name": "Legacy", "author": "A",
            "description": "Legacy package", "version": "1.0.0",
            "category": "app", "icon": "payload/icon.png",
            "firmware": ["44.07.33.32"], "hardware": [], "conflicts": [],
            "sha256": "0" * 64, "requires_reboot": False,
            "settings_schema": [],
        }
        validate_manifest(legacy, source="manifest.json", files=self.files)
        with tempfile.TemporaryDirectory() as tmp:
            pkg = write_pkg(
                Path(tmp) / "legacy", "unused: true\n",
                files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n"},
                hooks={hook: "#!/bin/sh\nexit 0\n" for hook in HOOKS},
            )
            (pkg / "package.yml").unlink()
            (pkg / "manifest.json").write_text(json.dumps(legacy), encoding="utf-8")
            compiled = compile_package(pkg)
            self.assertNotIn("entrypoint", compiled.manifest)

    def test_depends_lockstep_and_min_manager_rules(self):
        def with_fields(**fields):
            data = dict(self.base_yaml)
            data.update(fields)
            return data

        valid = with_fields(
            depends=[{"id": "base", "version": ">=1.2.0,<2.0.0"}],
            lockstep=["base"],
            min_manager="0.2.1",
        )
        manifest = compile_yaml_manifest(valid, source="package.yml", files=self.files)
        self.assertEqual(manifest["lockstep"], ["base"])
        for bad_fields, pattern in (
            ({"depends": [{"id": "base", "version": ">=1.2.0,<2.0.0"},
                           {"id": "base", "version": ">=1.0.0"}]}, "duplicate dependency"),
            ({"depends": [{"id": "hello", "version": "=1.0.0"}]}, "itself"),
            ({"depends": [{"id": "base", "version": ">=1.0.0", "extra": 1}]}, "unknown field"),
            ({"depends": [{"id": "base"}]}, "missing"),
            ({"depends": [{"id": "BAD", "version": "=1.0.0"}]}, "invalid package id"),
            ({"depends": [{"id": "base", "version": ">=1.0.0, <2.0.0"}]}, "whitespace"),
            ({"depends": [{"id": "base", "version": ">=2.0.0,<1.0.0"}]}, "no solution"),
            ({"depends": [{"id": "base", "version": ">=1.*.0"}]}, "wildcard"),
            ({"lockstep": ["base"]}, "direct dependency"),
            ({"depends": [], "lockstep": ["base"]}, "direct dependency"),
            ({"depends": [{"id": "base", "version": "=1.0.0"}],
              "lockstep": ["base", "base"]}, "duplicate lockstep"),
            ({"depends": [{"id": "base", "version": "=1.0.0"}],
              "lockstep": ["hello"]}, "itself"),
            ({"min_manager": "1.0"}, "three unsigned"),
            ({"min_manager": "01.0.0"}, "canonical"),
            ({"min_manager": 2}, "string"),
            ({"depends": "base"}, "array"),
            ({"lockstep": "base"}, "array"),
        ):
            with self.subTest(fields=bad_fields):
                with self.assertRaisesRegex(ManifestError, pattern):
                    compile_yaml_manifest(
                        with_fields(**bad_fields), source="package.yml", files=self.files
                    )

    def test_settings_schema_and_values_match_contract(self):
        valid_schema = [
            {"key": "enabled_feature", "label": "Enable", "type": "toggle", "default": True},
            {"key": "level", "label": "Level", "type": "slider",
             "min": 0, "max": 10, "step": 2, "default": 4},
            {"key": "mode", "label": "Mode", "type": "select",
             "options": ["Standard", "Wide"], "default": "Standard"},
        ]
        validate_settings_schema(valid_schema)
        manifest = {
            "settings_schema": valid_schema,
        }
        self.assertEqual(
            schema_defaults(manifest),
            {"enabled_feature": True, "level": 4, "mode": "Standard"},
        )
        self.assertEqual(
            validate_settings_values(
                manifest, {"enabled_feature": False, "level": 10, "mode": "Wide"},
                base=schema_defaults(manifest),
            ),
            {"enabled_feature": False, "level": 10, "mode": "Wide"},
        )
        self.assertEqual(
            validate_settings_values(
                manifest, {"unknown": 1, "level": 5, "mode": "Bogus"},
                base=schema_defaults(manifest), migrate=True,
            ),
            {"enabled_feature": True, "level": 4, "mode": "Standard"},
        )
        bad_updates = (
            {"unknown": 1}, {"enabled_feature": "true"}, {"enabled_feature": 1},
            {"level": 11}, {"level": 5}, {"level": True}, {"level": "4"},
            {"mode": "Other"}, {"mode": 1},
        )
        for update in bad_updates:
            with self.subTest(update=update):
                with self.assertRaises(ManifestError):
                    validate_settings_values(
                        manifest, update, base=schema_defaults(manifest)
                    )
        bad_schemas = (
            "not a list",
            [{"key": "x", "label": "X", "type": "toggle"}],
            [{"key": "Bad", "label": "X", "type": "toggle", "default": True}],
            [{"key": "x", "label": "X", "type": "toggle", "default": "true"}],
            [{"key": "x", "label": "X", "type": "toggle", "default": True, "min": 0}],
            [{"key": "x", "label": "X", "type": "slider",
              "min": 0, "max": 10, "step": 0, "default": 0}],
            [{"key": "x", "label": "X", "type": "slider",
              "min": 0, "max": 10, "step": 2, "default": 5}],
            [{"key": "x", "label": "X", "type": "slider",
              "min": 0, "max": 10, "step": 2, "default": True}],
            [{"key": "x", "label": "X", "type": "slider",
              "min": 10, "max": 0, "step": 2, "default": 10}],
            [{"key": "x", "label": "X", "type": "select",
              "options": [], "default": "a"}],
            [{"key": "x", "label": "X", "type": "select",
              "options": ["a", "a"], "default": "a"}],
            [{"key": "x", "label": "X", "type": "select",
              "options": ["a"], "default": "b"}],
            [{"key": "x", "label": "X", "type": "unknown", "default": "a"}],
            [{"key": "x", "label": "X", "type": "toggle", "default": True},
             {"key": "x", "label": "Y", "type": "toggle", "default": True}],
            [{"key": "x", "label": "", "type": "toggle", "default": True}],
            [{"key": "x", "label": "X", "type": "toggle", "default": True, "options": []}],
        )
        for schema in bad_schemas:
            with self.subTest(schema=schema):
                with self.assertRaises(ManifestError):
                    validate_settings_schema(schema)

    def test_optional_rich_metadata_rules_and_unknown_fields(self):
        data = dict(self.base_yaml)
        data.update({
            "summary": "Short summary",
            "changelog": [{"version": "1.0.0", "notes": "Initial release"}],
            "screenshots": ["https://example.invalid/shot.png"],
            "icon_url": "https://example.invalid/icon.png",
        })
        manifest = compile_yaml_manifest(data, source="package.yml", files=self.files)
        self.assertEqual(manifest["summary"], "Short summary")
        self.assertEqual(manifest["changelog"],
                         [{"version": "1.0.0", "notes": "Initial release"}])
        self.assertEqual(manifest["screenshots"], ["https://example.invalid/shot.png"])
        self.assertEqual(manifest["icon_url"], "https://example.invalid/icon.png")
        bad_rich = (
            {"summary": ""},
            {"changelog": []},
            {"changelog": ["ok", 1]},
            {"changelog": [{"version": "1.0.0"}]},
            {"screenshots": ["http://example.invalid/x.png"]},
            {"screenshots": [f"https://example.invalid/{i}.png" for i in range(5)]},
            {"icon_url": "http://example.invalid/icon.png"},
        )
        for override in bad_rich:
            with self.subTest(override=override):
                data = dict(self.base_yaml)
                data.update(override)
                with self.assertRaises(ManifestError):
                    compile_yaml_manifest(data, source="package.yml", files=self.files)
        for unknown in ("unknown_field", "payload_sha256", "example", "url",
                        "settings_schema"):
            with self.subTest(unknown=unknown):
                data = dict(self.base_yaml)
                data[unknown] = "x"
                with self.assertRaises(ManifestError) as ctx:
                    compile_yaml_manifest(data, source="package.yml", files=self.files)
                self.assertIn(unknown, str(ctx.exception))
        data = dict(self.base_yaml)
        data["version"] = "01.0.0"
        with self.assertRaisesRegex(ManifestError, "canonical"):
            compile_yaml_manifest(data, source="package.yml", files=self.files)
        with self.assertRaisesRegex(ManifestError, "root must be a mapping"):
            compile_yaml_manifest(["not", "a", "mapping"], source="package.yml")


class TestCLIAndBuild(unittest.TestCase):
    def test_init_app_and_utility_templates(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            app = t / "hello"
            res = run_cli(["init", "hello", "--type", "app", "--dir", str(app)])
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertTrue((app / "package.yml").is_file())
            self.assertFalse((app / "manifest.json").exists())
            self.assertEqual((app / "payload" / "icon.png").read_bytes()[:8],
                             b"\x89PNG\r\n\x1a\n")
            self.assertTrue((app / "payload" / "Main.qml").is_file())
            self.assertTrue((app / "tests" / "test_package.py").is_file())
            for hook in HOOKS:
                self.assertFalse((app / hook).exists())
            data = parse_yaml((app / "package.yml").read_text(encoding="utf-8"),
                              str(app / "package.yml"))
            self.assertEqual(data["id"], "hello")
            self.assertEqual(data["category"], "app")
            self.assertEqual(data["entrypoint"], "payload/Main.qml")
            self.assertEqual(data["settings"][0]["key"], "friendly")
            self.assertTrue(run_cli(["validate", str(app)]).returncode == 0)
            out = t / "dist-app"
            built = run_cli(["build", str(app), "--out", str(out)])
            self.assertEqual(built.returncode, 0, built.stderr)
            self.assertTrue((out / "hello-1.0.0.tar.gz").is_file())
            self.assertTrue((out / "hello-1.0.0.json").is_file())
            tested = run_cli(["test", str(app)])
            self.assertEqual(tested.returncode, 0, tested.stderr)
            res_test = subprocess.run(
                [sys.executable, "-m", "unittest", "discover", "-s", str(app / "tests")],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            self.assertEqual(res_test.returncode, 0, res_test.stderr)

            util = t / "util"
            res = run_cli(["init", "util", "--type", "utility", "--dir", str(util)])
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertFalse((util / "payload" / "Main.qml").exists())
            self.assertFalse((util / "payload" / "App.qml").exists())
            for hook in HOOKS:
                self.assertFalse((util / hook).exists())
            out_u = t / "dist-util"
            self.assertEqual(run_cli(["build", str(util), "--out", str(out_u)]).returncode, 0)
            manifest = json.loads((out_u / "util-1.0.0.json").read_text(encoding="utf-8"))
            self.assertNotIn("entrypoint", manifest)
            self.assertEqual(manifest["category"], "utility")
            with tarfile.open(out_u / "util-1.0.0.tar.gz", "r:gz") as tf:
                for hook in HOOKS:
                    member = tf.getmember(hook)
                    self.assertEqual(member.mode & 0o777, 0o755)
                    self.assertEqual(tf.extractfile(hook).read(), b"#!/bin/sh\nexit 0\n")
            self.assertEqual(run_cli(["test", str(util)]).returncode, 0)

            # non-empty destination refuses without --force
            self.assertNotEqual(run_cli(["init", "hello", "--dir", str(app)]).returncode, 0)
            self.assertEqual(
                run_cli(["init", "hello", "--dir", str(app), "--force"]).returncode, 0
            )
            bad = run_cli(["init", "Bad-ID", "--dir", str(t / "bad")])
            self.assertNotEqual(bad.returncode, 0)
            self.assertIn("id", bad.stderr)

    def test_build_artifacts_reproducible_stable_and_metadata_pass_through(self):
        yaml_text = """\
id: rich_app
name: Rich App
version: "2.3.4"
author: Example
description: Rich optional metadata pass-through package.
category: app
firmware: ["44.07.33.32"]
entrypoint: payload/Main.qml
summary: Compact summary
changelog:
  - {version: "2.3.4", notes: "Synthetic release notes"}
screenshots: ["https://example.invalid/one.png"]
icon_url: "https://example.invalid/icon.png"
depends:
  - {id: base, version: ">=1.2.0,<2.0.0"}
lockstep: ["base"]
min_manager: "0.2.1"
settings:
  - key: friendly
    label: Friendly greeting
    type: toggle
    default: true
  - key: level
    label: Level
    type: slider
    min: 0
    max: 10
    step: 2
    default: 4
  - key: mode
    label: Mode
    type: select
    options: ["Standard", "Wide"]
    default: "Standard"
"""
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            hooks = {
                "install.sh": "#!/bin/sh\nset -eu\necho custom-install > /dev/null\nexit 0\n",
                "apply.sh": "#!/bin/sh\nexit 0\n",
            }
            pkg1 = write_pkg(
                t / "src1" / "rich_app", yaml_text,
                files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n",
                       "payload/sub/data.txt": "synthetic\n"},
                hooks=hooks,
            )
            pkg2 = write_pkg(
                t / "src2" / "rich_app", yaml_text,
                files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n",
                       "payload/sub/data.txt": "synthetic\n"},
                hooks=hooks,
            )
            out1 = t / "out1"
            out2 = t / "out2"
            a1 = build_package(pkg1, out1)
            time.sleep(1.05)
            a2 = build_package(pkg2, out2)
            self.assertEqual(a1.archive_sha256, a2.archive_sha256)
            archive_bytes = (out1 / "rich_app-2.3.4.tar.gz").read_bytes()
            self.assertEqual(archive_bytes, (out2 / "rich_app-2.3.4.tar.gz").read_bytes())
            manifest_bytes = (out1 / "rich_app-2.3.4.json").read_bytes()
            self.assertEqual(manifest_bytes, a1.manifest_bytes)
            manifest = json.loads(manifest_bytes.decode("utf-8"))
            self.assertEqual(manifest["id"], "rich_app")
            self.assertEqual(manifest["version"], "2.3.4")
            self.assertEqual(manifest["summary"], "Compact summary")
            self.assertEqual(manifest["changelog"],
                             [{"version": "2.3.4", "notes": "Synthetic release notes"}])
            self.assertEqual(manifest["screenshots"], ["https://example.invalid/one.png"])
            self.assertEqual(manifest["icon_url"], "https://example.invalid/icon.png")
            self.assertEqual(manifest["entrypoint"], "payload/Main.qml")
            self.assertEqual(manifest["depends"],
                             [{"id": "base", "version": ">=1.2.0,<2.0.0"}])
            self.assertEqual(manifest["lockstep"], ["base"])
            self.assertEqual(manifest["min_manager"], "0.2.1")
            self.assertEqual(manifest["sha256"],
                             compute_payload_sha256_from_bytes_map({
                                 "payload/icon.png": minimal_png_bytes(),
                                 "payload/Main.qml": b"import QtQuick 2.0\nItem {}\n",
                                 "payload/sub/data.txt": b"synthetic\n",
                             }))
            with tarfile.open(out1 / "rich_app-2.3.4.tar.gz", "r:gz") as tf:
                members = tf.getmembers()
                names = [m.name for m in members]
                self.assertEqual(names, sorted(names, key=lambda n: n.encode("utf-8")))
                self.assertEqual(names, [
                    "apply.sh", "disable.sh", "enable.sh", "install.sh",
                    "manifest.json", "payload", "payload/Main.qml",
                    "payload/icon.png", "payload/sub", "payload/sub/data.txt",
                    "uninstall.sh",
                ])
                for member in members:
                    self.assertEqual(member.mtime, 0)
                    self.assertEqual(member.uid, 0)
                    self.assertEqual(member.gid, 0)
                    self.assertEqual(member.uname, "root")
                    self.assertEqual(member.gname, "root")
                    if member.name in HOOKS:
                        self.assertEqual(member.mode & 0o777, 0o755)
                    elif member.isdir():
                        self.assertEqual(member.mode & 0o777, 0o755)
                    else:
                        self.assertEqual(member.mode & 0o777, 0o644)
                embedded = tf.extractfile("manifest.json").read()
                self.assertEqual(embedded, manifest_bytes)
                self.assertEqual(tf.extractfile("apply.sh").read(), b"#!/bin/sh\nexit 0\n")
                self.assertIn(b"custom-install", tf.extractfile("install.sh").read())
                self.assertEqual(tf.extractfile("uninstall.sh").read(),
                                 b"#!/bin/sh\nexit 0\n")
            # gzip header mtime (bytes 4..7) is zero
            self.assertEqual(archive_bytes[4:8], b"\x00\x00\x00\x00")
            verified = verify_archive_file(out1 / "rich_app-2.3.4.tar.gz")
            self.assertEqual(verified.manifest, manifest)
            self.assertEqual(verified.manifest_bytes, manifest_bytes)
            self.assertEqual(verified.archive_sha256, a1.archive_sha256)
            # pack_pkg legacy CLI accepts YAML package too
            index = t / "index.json"
            index.write_text('{"schema_version":1,"packages":[]}', encoding="utf-8")
            entry = pack_pkg.pack_package(
                pkg1, t / "pack.tar.gz", url="https://example.invalid/rich_app-2.3.4.tar.gz",
                index_path=index,
            )
            self.assertEqual(entry["payload_sha256"], manifest["sha256"])
            self.assertEqual(entry["depends"], manifest["depends"])

    def test_validate_and_build_never_execute_publisher_code(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            sentinel = t / "executed-sentinel"
            hooks = {
                "install.sh": f"#!/bin/sh\necho ran > '{sentinel}'\nexit 0\n",
            }
            pkg = write_pkg(
                t / "pkg", BASE_YAML,
                files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n"},
                hooks=hooks,
            )
            self.assertEqual(run_cli(["validate", str(pkg)]).returncode, 0)
            self.assertEqual(run_cli(["build", str(pkg), "--out", str(t / "dist")]).returncode, 0)
            self.assertFalse(sentinel.exists())
            # invalid hook shell syntax is caught by sh -n (not executed)
            bad = write_pkg(
                t / "bad", BASE_YAML,
                files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n"},
                hooks={"apply.sh": "#!/bin/sh\nif then fi\n"},
            )
            res = run_cli(["validate", str(bad)])
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("apply.sh", res.stderr)
            self.assertIn("sh -n", res.stderr)
            self.assertFalse(sentinel.exists())

    def test_errors_report_file_field_reason(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            missing = run_cli(["validate", str(t / "nope")])
            self.assertNotEqual(missing.returncode, 0)
            self.assertIn("nope", missing.stderr)

            pkg = write_pkg(
                t / "unknown", BASE_YAML,
                files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n"},
            )
            pkg.joinpath("package.yml").write_text(
                BASE_YAML + "bogus: value\n", encoding="utf-8"
            )
            res = run_cli(["validate", str(pkg)])
            self.assertNotEqual(res.returncode, 0)
            self.assertIn(str(pkg / "package.yml"), res.stderr)
            self.assertIn("bogus", res.stderr)
            self.assertIn("unknown field", res.stderr)

            bad_icon = write_pkg(
                t / "badicon", BASE_YAML.replace("payload/Main.qml", "payload/Main.qml"),
                files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n"},
            )
            (bad_icon / "payload" / "icon.png").unlink()
            res = run_cli(["build", str(bad_icon), "--out", str(t / "out")])
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("icon", res.stderr)
            self.assertIn("missing", res.stderr)

            symlink_pkg = write_pkg(
                t / "symlink", BASE_YAML,
                files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n"},
            )
            (symlink_pkg / "payload" / "link.txt").symlink_to("Main.qml")
            res = run_cli(["validate", str(symlink_pkg)])
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("link", res.stderr.lower())

    def test_source_layout_rejects_extra_entries_links_and_special_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            pkg = write_pkg(
                t / "pkg", BASE_YAML,
                files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n"},
            )
            (pkg / "README.md").write_text("extra", encoding="utf-8")
            with self.assertRaisesRegex(BuildError, "undeclared"):
                compile_package(pkg)
            (pkg / "README.md").unlink()
            # tests/ is allowed source-only (generated by init)
            (pkg / "tests").mkdir()
            (pkg / "tests" / "test_package.py").write_text("ok", encoding="utf-8")
            compile_package(pkg)
            # hardlink in payload rejected
            (pkg / "payload" / "Main.qml").unlink()
            (pkg / "payload" / "Main.qml").write_text("import QtQuick 2.0\nItem {}\n",
                                                       encoding="utf-8")
            os.link(pkg / "payload" / "Main.qml", pkg / "payload" / "hard.txt")
            with self.assertRaisesRegex(BuildError, "hardlink"):
                compile_package(pkg)
            (pkg / "payload" / "hard.txt").unlink()
            # FIFO special file rejected
            try:
                os.mkfifo(pkg / "payload" / "fifo")
            except (AttributeError, OSError):
                pass
            else:
                with self.assertRaisesRegex(BuildError, "special"):
                    compile_package(pkg)


class TestArchiveVerification(unittest.TestCase):
    def _valid_members(self):
        manifest = {
            "id": "demo", "name": "Demo", "author": "Test",
            "description": "Synthetic archive test package", "version": "1.0.0",
            "category": "utility", "icon": "payload/icon.png",
            "firmware": ["44.07.33.32"], "hardware": [], "conflicts": [],
            "sha256": compute_payload_sha256_from_bytes_map({
                "payload/icon.png": minimal_png_bytes()
            }),
            "requires_reboot": False, "settings_schema": [],
        }
        manifest_bytes = (json.dumps(manifest, indent=2) + "\n").encode("utf-8")
        members = [{"name": "manifest.json", "data": manifest_bytes}]
        for hook in HOOKS:
            members.append({"name": hook, "data": b"#!/bin/sh\nexit 0\n", "mode": 0o755})
        members.append({"name": "payload", "type": "dir"})
        members.append({"name": "payload/icon.png", "data": minimal_png_bytes()})
        return members, manifest_bytes

    def test_valid_archive_verifies_and_extracts_safely(self):
        members, manifest_bytes = self._valid_members()
        archive = make_raw_tar_gz(members)
        verified = verify_archive_bytes(archive, source="test.tar.gz")
        self.assertEqual(verified.manifest["id"], "demo")
        self.assertEqual(verified.manifest_bytes, manifest_bytes)
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "out"
            extract_verified(verified, dest)
            self.assertEqual((dest / "manifest.json").read_bytes(), manifest_bytes)
            self.assertEqual((dest / "apply.sh").stat().st_mode & 0o777, 0o755)
            self.assertEqual((dest / "payload" / "icon.png").read_bytes(),
                             minimal_png_bytes())
            # non-empty destination refused
            with self.assertRaises(ArchiveError):
                extract_verified(verified, dest)
            second = Path(tmp) / "out2"
            extract_verified(verified, second)

    def test_rejects_unsafe_paths_types_duplicates_and_undeclared_before_extraction(self):
        base, _ = self._valid_members()
        cases = {
            "absolute": base + [{"name": "/tmp/evil", "data": b"x"}],
            "traversal": base + [{"name": "payload/../evil", "data": b"x"}],
            "backslash": base + [{"name": "payload\\evil", "data": b"x"}],
            "hidden": base + [{"name": "payload/.hidden", "data": b"x"}],
            "undeclared": base + [{"name": "extra.txt", "data": b"x"}],
            "package_yml": base + [{"name": "package.yml", "data": b"x"}],
            "nested_outside": base + [{"name": "other/file", "data": b"x"}],
            "symlink": base + [{"name": "payload/link", "type": "symlink"}],
            "hardlink": base + [{"name": "payload/link", "type": "hardlink"}],
            "fifo": base + [{"name": "payload/fifo", "type": "fifo"}],
            "duplicate": base + [{"name": "payload/icon.png", "data": b"x"}],
            "cr_in_name": base + [{"name": "payload/a\rb", "data": b"x"}],
        }
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            for name, members in cases.items():
                with self.subTest(case=name):
                    archive = make_raw_tar_gz(members)
                    dest = t / ("dest-" + name)
                    with self.assertRaises(ArchiveError):
                        verify_archive_bytes(archive, source="bad.tar.gz")
                    self.assertFalse(dest.exists())

    def test_rejects_oversized_expansion_entry_count_and_bad_archives(self):
        members, _ = self._valid_members()
        archive = make_raw_tar_gz(members)
        with self.assertRaisesRegex(ArchiveError, "expanded archive exceeds"):
            verify_archive_bytes(archive, source="big.tar.gz", max_expanded=100)
        with self.assertRaisesRegex(ArchiveError, "exceeds 5 entries"):
            verify_archive_bytes(archive, source="many.tar.gz", max_entries=5)
        with self.assertRaisesRegex(ArchiveError, "compressed archive exceeds"):
            verify_archive_bytes(archive, source="big.tar.gz", max_compressed=10)
        for bad in (b"", b"not gzip", archive[:-5]):
            with self.subTest(bad=bad[:8]):
                with self.assertRaises(ArchiveError):
                    verify_archive_bytes(bad, source="bad.tar.gz")
        # missing required files / payload dir
        missing = [m for m in members if m["name"] != "apply.sh"]
        with self.assertRaisesRegex(ArchiveError, "missing required member"):
            verify_archive_bytes(make_raw_tar_gz(missing), source="missing.tar.gz")
        no_payload_dir = [m for m in members if m["name"] != "payload"]
        with self.assertRaisesRegex(ArchiveError, "missing payload"):
            verify_archive_bytes(make_raw_tar_gz(no_payload_dir), source="nopayload.tar.gz")

    def test_rejects_manifest_and_payload_hash_mismatch(self):
        members, _ = self._valid_members()
        # Change payload bytes without updating hash
        for member in members:
            if member["name"] == "payload/icon.png":
                member["data"] = b"not-the-same-bytes"
        archive = make_raw_tar_gz(members)
        with self.assertRaisesRegex(ArchiveError, "payload"):
            verify_archive_bytes(archive, source="tampered.tar.gz")
        # Invalid manifest JSON duplicate keys
        members, _ = self._valid_members()
        for member in members:
            if member["name"] == "manifest.json":
                member["data"] = b'{"id":"a","id":"b"}'
        with self.assertRaises(ArchiveError):
            verify_archive_bytes(make_raw_tar_gz(members), source="badjson.tar.gz")


class TestLifecycleAndIsolation(unittest.TestCase):
    def _provider_or_assert_explicit_failure(self):
        try:
            return detect_isolation()
        except IsolationUnavailable as exc:
            # The contract requires failing explicitly when isolation is absent.
            self.assertIn("isolation", str(exc).lower())
            with tempfile.TemporaryDirectory() as tmp:
                sentinel = Path(tmp) / "ran"
                pkg = write_pkg(
                    Path(tmp) / "pkg", BASE_YAML,
                    files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n"},
                    hooks={"install.sh": f"#!/bin/sh\necho ran > '{sentinel}'\n"},
                )
                res = run_cli(["test", str(pkg)])
                self.assertNotEqual(res.returncode, 0)
                self.assertIn("isolation", res.stderr.lower())
                self.assertFalse(sentinel.exists())
            return None

    def test_lifecycle_twice_config_is_read_only_and_negative_control(self):
        provider = self._provider_or_assert_explicit_failure()
        if provider is None:
            return
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            pkg_id = "lifecycle_pkg"
            yaml_text = f"""\
id: {pkg_id}
name: Lifecycle
version: "1.0.0"
author: Test
description: Synthetic lifecycle test package.
category: utility
firmware: ["44.07.33.32"]
settings:
  - key: friendly
    label: Friendly
    type: toggle
    default: true
  - key: level
    label: Level
    type: slider
    min: 0
    max: 10
    step: 2
    default: 4
  - key: mode
    label: Mode
    type: select
    options: ["Standard", "Wide"]
    default: "Standard"
"""
            hook_common = f"""\
#!/bin/sh
set -eu
STATE_DIR="${{NACTOPUS_ROOT:-/opt/nactopus}}/state/{pkg_id}"
CFG="$NACTOPUS_CONFIG"
JQ="${{NACTOPUS_JQ:-/opt/nactopus/bin/jq}}"
if [ ! -x "$JQ" ]; then JQ=jq; fi
[ -r "$CFG" ] || exit 21
"$JQ" -e 'has("friendly") and has("level") and has("mode")' "$CFG" >/dev/null || exit 23
printf '%s\\n' "HOOK" >> "$NACTOPUS_ROOT/hook.log"
"""
            hooks = {
                "install.sh": hook_common.replace("HOOK", "install") +
                'mkdir -p "$STATE_DIR"\nexit 0\n',
                "enable.sh": hook_common.replace("HOOK", "enable") +
                'mkdir -p "$STATE_DIR"\nprintf 1 > "$STATE_DIR/active"\nexit 0\n',
                "apply.sh": hook_common.replace("HOOK", "apply") +
                'mkdir -p "$STATE_DIR"\nprintf "%s\\n" "$("$JQ" -r .mode "$CFG")" > "$STATE_DIR/applied"\nexit 0\n',
                "disable.sh": hook_common.replace("HOOK", "disable") +
                'rm -f "$STATE_DIR/active" "$STATE_DIR/applied"\nexit 0\n',
                "uninstall.sh": hook_common.replace("HOOK", "uninstall") +
                'rm -rf "$STATE_DIR"\nexit 0\n',
            }
            pkg = write_pkg(t / pkg_id, yaml_text, hooks=hooks)
            result = run_package_test(pkg, keep_root=True)
            root = Path(result["root"])
            try:
                self.assertEqual(result["rounds"], 2)
                names = [entry["hook"] for entry in result["hooks"]]
                self.assertEqual(names, [
                    "install.sh", "enable.sh", "apply.sh", "apply.sh",
                    "disable.sh", "uninstall.sh",
                    "install.sh", "enable.sh", "apply.sh", "apply.sh",
                    "disable.sh", "uninstall.sh",
                ])
                self.assertTrue(result["hook_failure_checked"])
                self.assertGreaterEqual(result["invalid_settings_checked"], 4)
                log_lines = (root / "hook.log").read_text(encoding="utf-8").splitlines()
                self.assertEqual(log_lines, [
                    "install", "enable", "apply", "apply", "disable", "uninstall",
                    "install", "enable", "apply", "apply", "disable", "uninstall",
                ])
                config_copy = root / "tmp" / "hook-config.json"
                self.assertEqual(stat.S_IMODE(config_copy.stat().st_mode), 0o444)
                # Hook working directory was the extracted package dir and
                # uninstall cleaned synthetic state after each round.
                self.assertFalse((root / "state" / pkg_id).exists())
            finally:
                shutil.rmtree(root, ignore_errors=True)

    def test_host_write_and_network_are_blocked(self):
        provider = self._provider_or_assert_explicit_failure()
        if provider is None:
            return
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            host_sentinel = t / "host-write-sentinel"
            hook = f"""\
#!/bin/sh
set -eu
if printf bad > '{host_sentinel}' 2>/dev/null; then
    exit 42
fi
if curl --max-time 1 -sS https://example.invalid >/dev/null 2>&1; then
    exit 43
fi
exit 0
"""
            pkg = write_pkg(
                t / "pkg", BASE_YAML,
                files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n"},
                hooks={"apply.sh": hook},
            )
            result = run_package_test(pkg)
            self.assertTrue(result["hook_failure_checked"])
            self.assertFalse(host_sentinel.exists())

    def test_hook_failure_and_invalid_settings_report_reason(self):
        provider = self._provider_or_assert_explicit_failure()
        if provider is None:
            return
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            pkg = write_pkg(
                t / "pkg", BASE_YAML,
                files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n"},
                hooks={"apply.sh": "#!/bin/sh\necho synthetic-hook-failure >&2\nexit 3\n"},
            )
            res = run_cli(["test", str(pkg)])
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("apply.sh", res.stderr)
            self.assertIn("exit", res.stderr.lower())
            self.assertIn("synthetic-hook-failure", res.stderr)
            # Invalid settings schema/IPC vector rejected with file/field/reason
            bad_pkg = write_pkg(
                t / "badsettings",
                BASE_YAML.replace("default: true", "default: 5"),
                files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n"},
            )
            res = run_cli(["validate", str(bad_pkg)])
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("package.yml", res.stderr)
            self.assertIn("settings_schema", res.stderr)
            self.assertIn("boolean", res.stderr)

    def test_hook_timeout_kills_process_tree(self):
        provider = self._provider_or_assert_explicit_failure()
        if provider is None:
            return
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            root_holder = t / "isolated-root"
            root_holder.mkdir()
            hook = """\
#!/bin/sh
set -eu
sleep 30 &
printf '%s\\n' "$!" > "$NACTOPUS_ROOT/child.pid"
wait
"""
            pkg = write_pkg(
                t / "pkg", BASE_YAML,
                files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n"},
                hooks={"apply.sh": hook},
            )
            started = time.monotonic()
            with mock.patch.object(
                sdk_testing.tempfile, "mkdtemp", return_value=str(root_holder)
            ):
                with self.assertRaisesRegex(HookError, "timed out"):
                    run_package_test(
                        pkg, timeout=1, keep_root=True, provider=provider
                    )
            elapsed = time.monotonic() - started
            self.assertLess(elapsed, 10)
            pid_file = root_holder / "child.pid"
            self.assertTrue(pid_file.is_file())
            child_pid = int(pid_file.read_text(encoding="utf-8").strip())
            deadline = time.monotonic() + 2
            alive = True
            while time.monotonic() < deadline:
                try:
                    os.kill(child_pid, 0)
                except ProcessLookupError:
                    alive = False
                    break
                except PermissionError:
                    alive = False
                    break
                time.sleep(0.05)
            self.assertFalse(alive, f"timed out hook left child PID {child_pid}")

    def test_isolation_disabled_fails_without_running_hooks(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            sentinel = t / "ran-unsandboxed"
            pkg = write_pkg(
                t / "pkg", BASE_YAML,
                files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n"},
                hooks={"install.sh": f"#!/bin/sh\necho ran > '{sentinel}'\nexit 0\n"},
            )
            env = dict(os.environ, NACTOPUS_SDK_ISOLATION="none")
            res = run_cli(["test", str(pkg)], env=env)
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("isolation", res.stderr.lower())
            self.assertFalse(sentinel.exists())

    def test_examples_validate_build_and_test(self):
        provider = self._provider_or_assert_explicit_failure()
        examples = [
            ROOT / "examples" / "hello_app",
            ROOT / "examples" / "configurable_utility",
            ROOT / "examples" / "lockstep_bundle" / "base",
            ROOT / "examples" / "lockstep_bundle" / "addon",
        ]
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            for pkg in examples:
                with self.subTest(pkg=pkg.name):
                    self.assertTrue((pkg / "package.yml").is_file())
                    self.assertEqual(run_cli(["validate", str(pkg)]).returncode, 0)
                    out = t / ("dist-" + pkg.parent.name + "-" + pkg.name)
                    build = run_cli(["build", str(pkg), "--out", str(out)])
                    self.assertEqual(build.returncode, 0, build.stderr)
                    manifests = list(out.glob("*.json"))
                    self.assertEqual(len(manifests), 1)
                    manifest = json.loads(manifests[0].read_text(encoding="utf-8"))
                    archive = next(out.glob("*.tar.gz"))
                    # build in transport test needs consistent naming
                    self.assertEqual(archive.name, f"{manifest['id']}-{manifest['version']}.tar.gz")
                    verified = verify_archive_file(archive)
                    self.assertEqual(verified.manifest, manifest)
                    if provider is not None:
                        tested = run_cli(["test", str(pkg)])
                        self.assertEqual(tested.returncode, 0, tested.stderr)
            addon = json.loads(
                (t / "dist-lockstep_bundle-addon" / "addon-1.2.0.json").read_text(
                    encoding="utf-8"
                )
            )
            self.assertEqual(addon["depends"],
                             [{"id": "base", "version": ">=1.2.0,<2.0.0"}])
            self.assertEqual(addon["lockstep"], ["base"])
            base = json.loads(
                (t / "dist-lockstep_bundle-base" / "base-1.2.0.json").read_text(
                    encoding="utf-8"
                )
            )
            self.assertEqual(base["version"], "1.2.0")


class TestPackPkgCompatibility(unittest.TestCase):
    def test_legacy_pack_pkg_accepts_new_optional_fields_and_rejects_invalid(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            manifest = {
                "id": "legacy_app", "name": "Legacy App", "author": "Test",
                "description": "Legacy JSON manifest with new optional fields",
                "version": "1.2.3", "category": "app",
                "icon": "payload/icon.png", "firmware": ["44.07.33.32"],
                "hardware": [], "conflicts": [], "sha256": "0" * 64,
                "requires_reboot": False, "settings_schema": [],
                "entrypoint": "payload/Main.qml",
                "depends": [{"id": "base", "version": ">=1.2.0,<2.0.0"}],
                "lockstep": ["base"], "min_manager": "0.2.1",
            }
            pkg_dir = write_pkg(
                t / "legacy_app", "unused: true\n",
                files={"payload/Main.qml": "import QtQuick 2.0\nItem {}\n"},
            )
            (pkg_dir / "package.yml").unlink()
            (pkg_dir / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            for hook in HOOKS:
                (pkg_dir / hook).write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            entry = pack_pkg.pack_package(
                pkg_dir, t / "legacy_app-1.2.3.tar.gz",
                url="https://example.invalid/legacy_app-1.2.3.tar.gz",
            )
            self.assertEqual(entry["entrypoint"], "payload/Main.qml")
            self.assertEqual(entry["lockstep"], ["base"])
            verified = verify_archive_file(t / "legacy_app-1.2.3.tar.gz")
            self.assertEqual(verified.manifest["min_manager"], "0.2.1")
            # invalid new optional fields rejected by legacy pack_pkg too
            manifest["lockstep"] = ["missing"]
            (pkg_dir / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            with self.assertRaises(pack_pkg.PackageError):
                pack_pkg.pack_package(pkg_dir, t / "bad.tar.gz")
            manifest["lockstep"] = ["base"]
            manifest["unknown"] = "field"
            (pkg_dir / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            with self.assertRaises(pack_pkg.PackageError):
                pack_pkg.pack_package(pkg_dir, t / "bad2.tar.gz")


if __name__ == "__main__":
    unittest.main()
