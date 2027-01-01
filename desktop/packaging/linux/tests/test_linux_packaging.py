#!/usr/bin/env python3
"""Fixture tests for the Linux AppImage packaging script.

These run the real desktop/packaging/linux/package_linux.sh with mocked
`ldd`, `appimagetool` and `gpg` on any host with a POSIX `sh`, so AppDir
assembly, refusal paths and checksum/signature wiring are exercised without
a Linux machine, FUSE or a real appimagetool. They are not native Linux
evidence: an actual x86-64 AppImage build and launch still requires a Linux
runner.
"""

import hashlib
import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

LINUX_DIR = Path(__file__).resolve().parents[1]
REPO_ROOT = Path(__file__).resolve().parents[4]
SCRIPT = LINUX_DIR / "package_linux.sh"
APPRUN = LINUX_DIR / "AppRun"
VERSION = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
IMAGE_NAME = f"Nactopus-Installer-{VERSION}-Linux-x86_64.AppImage"

LDD_MOCK = """#!/bin/sh
# Mock ldd: no dependencies by default; report one unresolvable library when
# MOCK_LDD_NOT_FOUND is set.
if [ -n "$MOCK_LDD_NOT_FOUND" ]; then
    echo "\\tlinux-vdso.so.1 (0x00007ffe)"
    echo "\\tlibmockmissing.so => not found"
fi
exit 0
"""

APPIMAGETOOL_MOCK = """#!/bin/sh
# Mock appimagetool: log the invocation, optionally refuse to run without
# --appimage-extract-and-run (simulating a FUSE-less host), then emit a fake
# image at the output path (the last argument).
echo "$@" >> "$MOCK_CALL_LOG"
case " $* " in
    *" --appimage-extract-and-run "*) ;;
    *) [ -z "$MOCK_REQUIRE_EXTRACT_AND_RUN" ] || exit 1 ;;
esac
for last; do :; done
printf 'mock-appimage-bytes\\n' > "$last"
chmod 755 "$last"
exit 0
"""

GPG_MOCK = """#!/bin/sh
# Mock gpg: write a fake detached signature to the -o output path.
out=
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift 2 ;;
        *) shift ;;
    esac
done
[ -z "$out" ] || printf 'mock-signature\\n' > "$out"
exit 0
"""

SHA256SUM_SHIM = """#!/bin/sh
# Shim for hosts without coreutils sha256sum (e.g. stock macOS).
exec shasum -a 256 "$@"
"""


def write_executable(path: Path, content: str) -> None:
    path.write_text(content, encoding="utf-8")
    path.chmod(path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


@unittest.skipIf(shutil.which("sh") is None, "requires a POSIX sh")
class LinuxPackagingTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.bin_dir = root / "bin"
        self.bin_dir.mkdir()
        write_executable(self.bin_dir / "ldd", LDD_MOCK)
        write_executable(self.bin_dir / "gpg", GPG_MOCK)
        self.appimagetool = self.bin_dir / "appimagetool"
        write_executable(self.appimagetool, APPIMAGETOOL_MOCK)
        if shutil.which("sha256sum") is None:
            write_executable(self.bin_dir / "sha256sum", SHA256SUM_SHIM)
        self.call_log = root / "appimagetool-calls.log"
        self.binary = root / "nactopus-installer"
        write_executable(self.binary, "#!/bin/sh\nexit 0\n")
        self.helper = root / "nactopus-helper"
        write_executable(self.helper, "#!/bin/sh\nexit 0\n")
        self.resources = root / "resources"
        (self.resources / "tools").mkdir(parents=True)
        (self.resources / "tools" / "deploy.py").write_text("# fixture\n", encoding="utf-8")
        self.out = root / "dist"

    def run_script(self, *extra_args, env_extra=None):
        env = dict(os.environ)
        env["PATH"] = str(self.bin_dir) + os.pathsep + env.get("PATH", "")
        env["MOCK_CALL_LOG"] = str(self.call_log)
        if env_extra:
            env.update(env_extra)
        return subprocess.run(
            [
                "sh", str(SCRIPT),
                "--binary", str(self.binary),
                "--helper", str(self.helper),
                "--resources", str(self.resources),
                "--out", str(self.out),
                "--appimagetool", str(self.appimagetool),
                *extra_args,
            ],
            env=env,
            capture_output=True,
            text=True,
        )

    def call_log_lines(self):
        if not self.call_log.is_file():
            return []
        return self.call_log.read_text(encoding="utf-8").splitlines()

    def test_scripts_parse_with_sh(self):
        for script in (SCRIPT, APPRUN):
            with self.subTest(script=script.name):
                result = subprocess.run(["sh", "-n", str(script)], capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_appirun_entries_reference_packaged_layout(self):
        content = APPRUN.read_text(encoding="utf-8")
        self.assertIn("LD_LIBRARY_PATH", content)
        self.assertIn("usr/lib", content)
        self.assertIn('exec "$HERE/usr/bin/nactopus-installer" "$@"', content)

    def test_assembles_appdir_and_appimage(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("unsigned", result.stderr)

        appdir = self.out / "NactopusInstaller.AppDir"
        binary = appdir / "usr" / "bin" / "nactopus-installer"
        helper = appdir / "usr" / "lib" / "nactopus" / "nactopus-helper"
        repo = appdir / "usr" / "lib" / "nactopus" / "repo"
        self.assertTrue(binary.is_file())
        self.assertTrue(os.access(binary, os.X_OK))
        self.assertTrue(helper.is_file())
        self.assertTrue(os.access(helper, os.X_OK))
        self.assertEqual((repo / "tools" / "deploy.py").read_text(encoding="utf-8"), "# fixture\n")
        self.assertTrue(os.access(appdir / "AppRun", os.X_OK))

        for entry in (
            appdir / "nactopus-installer.desktop",
            appdir / "usr" / "share" / "applications" / "nactopus-installer.desktop",
        ):
            with self.subTest(entry=entry):
                text = entry.read_text(encoding="utf-8")
                self.assertIn(f"X-AppImage-Version={VERSION}", text)
                self.assertIn("Exec=nactopus-installer", text)
        self.assertTrue((appdir / "nactopus-installer.png").is_file())
        self.assertTrue(
            (appdir / "usr" / "share" / "icons" / "hicolor" / "256x256" / "apps" / "nactopus-installer.png").is_file()
        )
        diricon = appdir / ".DirIcon"
        self.assertTrue(diricon.is_symlink())
        self.assertEqual(os.readlink(diricon), "nactopus-installer.png")

        image = self.out / IMAGE_NAME
        self.assertTrue(image.is_file())
        self.assertTrue(os.access(image, os.X_OK))
        sums = (self.out / "SHA256SUMS").read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(sums), 1)
        digest, name = sums[0].split("  ", 1)
        self.assertEqual(name, IMAGE_NAME)
        self.assertEqual(digest, hashlib.sha256(image.read_bytes()).hexdigest())
        verify = (self.out / "VERIFY.txt").read_text(encoding="utf-8")
        self.assertIn(IMAGE_NAME, verify)
        self.assertIn("--appimage-extract", verify)

        calls = self.call_log_lines()
        self.assertEqual(len(calls), 1)
        self.assertIn("--no-appstream", calls[0])
        self.assertNotIn("--appimage-extract-and-run", calls[0])
        self.assertNotIn("--sign", calls[0])

    def test_falls_back_to_extract_and_run_without_fuse(self):
        result = self.run_script(env_extra={"MOCK_REQUIRE_EXTRACT_AND_RUN": "1"})
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.call_log_lines()
        self.assertEqual(len(calls), 2)
        self.assertNotIn("--appimage-extract-and-run", calls[0])
        self.assertIn("--appimage-extract-and-run", calls[1])
        self.assertTrue((self.out / IMAGE_NAME).is_file())

    def test_signed_build_signs_image_and_keeps_fuse_fallback(self):
        result = self.run_script(
            "--sign-key", "FIXTURE-KEY-ID",
            env_extra={"MOCK_REQUIRE_EXTRACT_AND_RUN": "1"},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("unsigned", result.stderr)
        calls = self.call_log_lines()
        self.assertEqual(len(calls), 2)
        for call in calls:
            self.assertIn("--sign", call)
            self.assertIn("--sign-key FIXTURE-KEY-ID", call)
        self.assertIn("--appimage-extract-and-run", calls[1])
        signature = self.out / (IMAGE_NAME + ".asc")
        self.assertEqual(signature.read_text(encoding="utf-8"), "mock-signature\n")

    def test_refuses_symlink_in_resources(self):
        os.symlink("tools/deploy.py", self.resources / "linked")
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("refusing symlink", result.stderr)

    def test_refuses_private_key_material_in_resources(self):
        (self.resources / "leak.txt").write_text(
            "-----BEGIN PRIVATE KEY-----\nfixture\n-----END PRIVATE KEY-----\n",
            encoding="utf-8",
        )
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("private key", result.stderr)

    def test_refuses_resources_without_deploy_py(self):
        (self.resources / "tools" / "deploy.py").unlink()
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("tools/deploy.py", result.stderr)
        self.assertFalse((self.out / "NactopusInstaller.AppDir").exists())

    def test_refuses_unresolved_shared_libraries(self):
        result = self.run_script(env_extra={"MOCK_LDD_NOT_FOUND": "1"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing shared library", result.stderr)

    def test_refuses_missing_inputs(self):
        result = subprocess.run(
            ["sh", str(SCRIPT), "--binary", str(self.binary)],
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
