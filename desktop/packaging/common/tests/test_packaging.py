#!/usr/bin/env python3
"""Fixture tests for desktop packaging helpers; no target OS is emulated."""

import contextlib
import hashlib
import importlib.util
import io
import struct
import tempfile
import unittest
from pathlib import Path

COMMON_DIR = Path(__file__).resolve().parents[1]
REPO_ROOT = Path(__file__).resolve().parents[4]


def load_module(name):
    spec = importlib.util.spec_from_file_location(name, COMMON_DIR / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


stage_resources = load_module("stage_resources")
make_ico = load_module("make_ico")
checksum_artifacts = load_module("checksum_artifacts")


def make_fixture_repo(root: Path) -> None:
    root.mkdir(parents=True)
    for rel in stage_resources.REQUIRED_FILES:
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("fixture\n", encoding="utf-8")
    for tree in stage_resources.COPY_TREES:
        (root / tree).mkdir(parents=True, exist_ok=True)


def run_quietly(module, args):
    with contextlib.redirect_stdout(io.StringIO()):
        return module.main(args)


class StageResourcesTests(unittest.TestCase):
    def test_refuses_repository_ancestors_and_source_outputs(self):
        cases = ("repository", "ancestor", "source", "nested-source", "target-root", "dist-root")
        for case in cases:
            with self.subTest(case=case), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp) / "repo"
                make_fixture_repo(root)
                outputs = {
                    "repository": root,
                    "ancestor": Path(tmp),
                    "source": root / "tools",
                    "nested-source": root / "tools" / "generated",
                    "target-root": root / "desktop" / "target",
                    "dist-root": root / "dist",
                }
                with self.assertRaises(SystemExit):
                    run_quietly(stage_resources, ["--repo-root", str(root), "--out", str(outputs[case])])
                self.assertEqual((root / "VERSION").read_text(encoding="utf-8"), "fixture\n")

    def test_allows_only_dedicated_build_subdirectories_inside_repo(self):
        for rel in ("desktop/target/resources", "dist/resources", "build/resources"):
            with self.subTest(rel=rel), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp) / "repo"
                make_fixture_repo(root)
                out = root / rel
                self.assertEqual(
                    run_quietly(stage_resources, ["--repo-root", str(root), "--out", str(out)]),
                    0,
                )
                self.assertTrue((out / "resources.sha256").is_file())
                self.assertTrue((out / "tools" / "deploy.py").is_file())

    def test_external_staging_manifest_matches_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "repo"
            out = Path(tmp) / "staged"
            make_fixture_repo(root)
            self.assertEqual(
                run_quietly(stage_resources, ["--repo-root", str(root), "--out", str(out)]),
                0,
            )
            lines = (out / "resources.sha256").read_text(encoding="utf-8").splitlines()
            self.assertTrue(lines)
            for line in lines:
                expected, rel = line.split("  ", 1)
                self.assertEqual(hashlib.sha256((out / rel).read_bytes()).hexdigest(), expected)

    def test_refuses_private_key_material(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "repo"
            out = Path(tmp) / "staged"
            make_fixture_repo(root)
            (root / "etc" / "sources.json").write_text(
                "-----BEGIN PRIVATE KEY-----\nfixture\n-----END PRIVATE KEY-----\n",
                encoding="utf-8",
            )
            with self.assertRaises(SystemExit):
                run_quietly(stage_resources, ["--repo-root", str(root), "--out", str(out)])
            self.assertFalse((out / "etc" / "sources.json").exists())


class IconTests(unittest.TestCase):
    def test_workflow_logo_produces_valid_single_image_ico(self):
        logo = REPO_ROOT / "ui" / "assets" / "nactopus-logo.png"
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "nactopus.ico"
            self.assertEqual(make_ico.main([str(logo), str(out)]), 0)
            data = out.read_bytes()
            self.assertEqual(struct.unpack_from("<HHH", data, 0), (0, 1, 1))
            size, offset = struct.unpack_from("<II", data, 14)
            self.assertEqual(offset, 22)
            self.assertEqual(size, logo.stat().st_size)
            self.assertEqual(data[offset:], logo.read_bytes())


class ArtifactChecksumTests(unittest.TestCase):
    def test_checksums_are_relative_sorted_and_exclude_inputs_and_output(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "dist"
            (root / "macos").mkdir(parents=True)
            (root / "resources").mkdir()
            (root / "helper").mkdir()
            (root / "macos" / "z-last").write_bytes(b"z")
            (root / "macos" / "a-first").write_bytes(b"a")
            (root / "resources" / "resources.sha256").write_text("excluded\n", encoding="utf-8")
            (root / "resources" / "runtime").write_bytes(b"excluded")
            (root / "helper" / "helper").write_bytes(b"excluded")
            (root / "PROVENANCE.txt").write_text("fixture\n", encoding="utf-8")
            output = root / "SHA256SUMS.artifacts"
            output.write_text("stale self-entry\n", encoding="utf-8")

            self.assertEqual(
                run_quietly(
                    checksum_artifacts,
                    ["--root", str(root), "--output", str(output)],
                ),
                0,
            )
            lines = output.read_text(encoding="utf-8").splitlines()
            paths = [line.split("  ", 1)[1] for line in lines]
            self.assertEqual(paths, ["PROVENANCE.txt", "macos/a-first", "macos/z-last"])
            self.assertNotIn("SHA256SUMS.artifacts", paths)
            for line in lines:
                expected, rel = line.split("  ", 1)
                self.assertEqual(hashlib.sha256((root / rel).read_bytes()).hexdigest(), expected)


if __name__ == "__main__":
    unittest.main()
