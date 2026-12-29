#!/usr/bin/env python3
"""Unit tests for Nactopus tools (icons, make_pages, pack_pkg, fetch_deps)."""
import hashlib
import os
import shutil
import subprocess
from unittest import mock
import json
import struct
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

import deploy
import fetch_deps
import init_pkg
import init_repo
import make_pages
import pack_pkg


def make_synthetic_elf32_arm(with_interp=False, arch=10, executable=True):
    ident = b"\x7fELF" + bytes([1, 1, 1]) + bytes(9)
    attrs = b"\x05Cortex-A9\0\x06" + bytes([arch])
    record = b"\x01" + struct.pack("<I", 5 + len(attrs)) + attrs
    section = b"A" + struct.pack("<I", 10 + len(record)) + b"aeabi\0" + record
    ph = struct.pack("<8I", 1, 0, 0, 0, 84, 84, 5 if executable else 4, 4)
    if with_interp:
        ph += struct.pack("<8I", 3, 0, 0, 0, 0, 0, 0, 0)
    shoff = 52 + len(ph)
    header = ident + struct.pack("<HHIIIIIHHHHHH", 2, 40, 1, 0, 52, shoff,
                                 0x05000400, 52, 32, len(ph)//32, 40, 2, 0)
    sh = bytes(40) + struct.pack("<10I", 0, 0x70000003, 0, 0, shoff + 80,
                                 len(section), 0, 0, 1, 0)
    return header + ph + sh + section


def make_stock_page() -> str:
    return (
        "Item {\n"
        "    Item {\n"
        "        Grid {\n"
        "            TwoToneButton {\n"
        "                onClicked: {\n"
        "                    InternetApi.requestVehicleScreen(InternetApiTypes.PanelLaunch_EcoCoaching)\n"
        "                }\n"
        "            }\n"
        "            TwoToneButton {\n"
        "                onClicked: InternetApi.requestBaiduScreen()\n"
        "            }\n"
        "        }\n"
        "    }\n"
        "\n"
        "    onTabStateChanged: helper.selectActiveTab()\n"
        "}\n"
    ).replace(
        "                onClicked: {\n"
        "                    InternetApi.requestVehicleScreen(InternetApiTypes.PanelLaunch_EcoCoaching)\n"
        "                }\n"
        "            }\n",
        "                                    onClicked: {\n"
        "                                        InternetApi.requestVehicleScreen(InternetApiTypes.PanelLaunch_EcoCoaching)\n"
        "                                    }\n"
        "                                }\n",
    ).replace(
        "                onClicked: InternetApi.requestBaiduScreen()\n"
        "            }\n",
        "                                    onClicked: InternetApi.requestBaiduScreen()\n"
        "                                }\n",
    )


def make_tabview_stock_page(trailing_comma: bool = False) -> str:
    comma = "," if trailing_comma else ""
    return (
        "Page {\n"
        "    Item {\n"
        "        TabView {\n"
        "            id: tabs\n"
        "            tabs: [\n"
        "                Tab {\n"
        "                    name: \"Connectivity\"\n"
        "                    contentComponent: Item {\n"
        "                        TwoToneButton {\n"
        "                                    onClicked: InternetApi.requestBaiduScreen()\n"
        "                                }\n"
        "                    }\n"
        "                },\n"
        "                Tab {\n"
        "                    name: \"Vehicle Apps\"\n"
        "                    contentComponent: Item {\n"
        "                        TwoToneButton {\n"
        "                                    onClicked: {\n"
        "                                        InternetApi.requestVehicleScreen(InternetApiTypes.PanelLaunch_EcoCoaching)\n"
        "                                    }\n"
        "                                }\n"
        "                    }\n"
        "                }" + comma + "\n"
        "            ]\n"
        "        }\n"
        "    }\n"
        "\n"
        "    onTabStateChanged: helper.selectActiveTab()\n"
        "}\n"
    )


def create_valid_pkg(pkg_dir: Path, manifest_override: dict | None = None) -> None:
    (pkg_dir / "payload").mkdir(parents=True, exist_ok=True)
    # 1x1 PNG
    img = Image.new("RGBA", (1, 1), (0, 200, 255, 255))
    img.save(pkg_dir / "payload" / "icon.png", format="PNG")
    (pkg_dir / "payload" / "hello.txt").write_text("hello nac\n", encoding="utf-8")

    for hook in ("install.sh", "enable.sh", "apply.sh", "disable.sh", "uninstall.sh"):
        (pkg_dir / hook).write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")

    manifest = {
        "id": "demo_pkg",
        "name": "Demo Package",
        "version": "1.0.0",
        "category": "utility",
        "author": "Nactopus Test",
        "description": "A test package for unit testing.",
        "icon": "payload/icon.png",
        "firmware": ["44.07.33.32"],
        "hardware": ["vp2"],
        "conflicts": [],
        "requires_reboot": False,
        "settings_schema": [
            {"key": "enabled_opt", "label": "Opt", "type": "toggle", "default": True},
            {"key": "level", "label": "Level", "type": "slider", "min": 0, "max": 10, "step": 2, "default": 4},
            {"key": "mode", "label": "Mode", "type": "select", "options": ["A", "B"], "default": "A"},
        ],
        "sha256": "0" * 64,
    }
    if manifest_override:
        manifest.update(manifest_override)
    (pkg_dir / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")


class TestIcons(unittest.TestCase):
    def test_logo_png(self):
        path = ROOT / "ui" / "assets" / "nactopus-logo.png"
        self.assertTrue(path.is_file(), f"missing {path}")
        with Image.open(path) as img:
            self.assertEqual(img.format, "PNG")
            self.assertEqual(img.mode, "RGBA")
            self.assertEqual(img.size, (256, 256))

    def test_tile_icons(self):
        for name in ("nactopus", "nactopus_click", "nactopus_disable"):
            path = ROOT / "ui" / "icons" / name
            self.assertTrue(path.is_file(), f"missing {path}")
            with Image.open(path) as img:
                self.assertEqual(img.format, "PNG")
                self.assertEqual(img.mode, "RGBA")
                self.assertEqual(img.size, (192, 141))
                for corner in ((0, 0), (191, 0), (0, 140), (191, 140)):
                    self.assertEqual(img.getpixel(corner)[3], 0, f"{name} corner {corner} not transparent")
                pixels = img.get_flattened_data() if hasattr(img, "get_flattened_data") else img.getdata()
                non_empty = sum(1 for px in pixels if px[3] > 0)
                self.assertGreater(non_empty, 100, f"{name} has too few visible pixels")


class TestMakePages(unittest.TestCase):
    def test_wrong_md5_rejected(self):
        with self.assertRaises(SystemExit):
            make_pages.make({"INTERNET_0006SkinLogic.qml": b"not stock"}, "vehicle")

    def test_vehicle_and_connectivity_tiles(self):
        stock = make_stock_page()
        conn_anchor = "InternetApi.requestBaiduScreen()"
        veh_anchor = "InternetApiTypes.PanelLaunch_EcoCoaching"
        # Default placement is Applications > Connectivity.
        with mock.patch.object(make_pages, "PAGES", (
            (hashlib.md5(stock.encode("utf-8")).hexdigest(),
             "Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml",
             make_pages.applications, "InternetApplication", "ovip-sys-conn-internet-app"),
        )):
            made, _, _ = make_pages.make({"INTERNET_0006SkinLogic.qml": stock.encode("utf-8")})
            default_out = made["INTERNET_0006SkinLogic.qml"].decode("utf-8")
            self.assertLess(default_out.index(conn_anchor), default_out.index("nactopusLoader.active = true"))
            self.assertEqual(deploy.build_parser().parse_args(["bundle", "s", "o"]).tile, "connectivity")
            self.assertEqual(deploy.build_parser().parse_args(["install", "s"]).tile, "connectivity")
        for tile in ("connectivity", "vehicle"):
            out = make_pages.applications(stock, tile)
            self.assertIn('directSource: "file:///opt/nactopus/ui/icons/nactopus"', out)
            self.assertIn('source: "file:///opt/nactopus/ui/NactopusApp.qml"', out)
            self.assertIn('file:///tmp/nactopus/broken', out)
            if tile == "connectivity":
                self.assertLess(out.index(conn_anchor), out.index("nactopusLoader.active = true"))
            else:
                self.assertLess(out.index(veh_anchor), out.index("nactopusLoader.active = true"))
            for line in stock.splitlines():
                self.assertIn(line, out)

    def test_tab_placement_and_balanced_brackets(self):
        import difflib
        for trailing_comma in (False, True):
            stock = make_tabview_stock_page(trailing_comma=trailing_comma)
            out = make_pages.applications(stock, "tab")
            self.assertIn('name: "Nactopus"', out)
            self.assertIn("showTabButton: true", out)
            self.assertIn('directSource: "file:///opt/nactopus/ui/icons/nactopus"', out)
            self.assertIn("id: nactopusLoader", out)
            diff = [
                x for x in difflib.unified_diff(stock.splitlines(), out.splitlines(), lineterm="", n=0)
                if x[:3] not in ("+++", "---")
            ]
            self.assertEqual(sum(x[0] == "-" for x in diff), 0)
            self.assertGreater(sum(x[0] == "+" for x in diff), 0)
            # Balanced QML brackets ignoring strings/comments
            tokens = [v for _, v, _, _ in make_pages._scan_qml_tokens(out)]
            self.assertEqual(tokens.count("{"), tokens.count("}"))
            self.assertEqual(tokens.count("["), tokens.count("]"))
            if trailing_comma:
                self.assertNotIn(", Tab {", out)
            else:
                self.assertIn(", Tab {", out)

    def test_tab_placement_fails_cleanly_without_tabview(self):
        stock = make_stock_page()
        with self.assertRaises(SystemExit) as ctx:
            make_pages.applications(stock, "tab")
        msg = str(ctx.exception)
        self.assertIn("inspect", msg)
        self.assertIn("connectivity", msg)

    def test_inspect_stock_and_deploy_cli_tab_options(self):
        plain = make_pages.inspect_stock(make_stock_page())
        self.assertTrue(plain["placements"]["connectivity"]["ok"])
        self.assertTrue(plain["placements"]["vehicle"]["ok"])
        self.assertFalse(plain["placements"]["tab"]["ok"])
        self.assertTrue(any("selectActiveTab" in line for _, line in plain["tab_lines"]))

        tabbed = make_pages.inspect_stock(make_tabview_stock_page())
        self.assertTrue(tabbed["placements"]["connectivity"]["ok"])
        self.assertTrue(tabbed["placements"]["vehicle"]["ok"])
        self.assertTrue(tabbed["placements"]["tab"]["ok"])
        self.assertTrue(tabbed["has_tabview"])

        parser = deploy.build_parser()
        self.assertEqual(parser.parse_args(["bundle", "s", "o", "--tile", "tab"]).tile, "tab")
        self.assertEqual(parser.parse_args(["install", "s", "--tile", "tab"]).tile, "tab")
        insp = parser.parse_args(["inspect-stock", "stock_dir"])
        self.assertEqual(insp.command, "inspect-stock")
        self.assertEqual(insp.stock_dir, "stock_dir")


class TestPackPkg(unittest.TestCase):
    def test_valid_pack_and_update_index(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            pkg_dir = t / "pkg"
            out_tar = t / "demo_pkg-1.0.0.tar.gz"
            index_path = t / "index.json"
            index_path.write_text(json.dumps({"packages": []}), encoding="utf-8")

            create_valid_pkg(pkg_dir)
            rc = pack_pkg.main([
                str(pkg_dir),
                str(out_tar),
                "--update-index", str(index_path),
                "--url", "https://example.invalid/demo_pkg-1.0.0.tar.gz",
            ])
            self.assertEqual(rc, 0)
            self.assertTrue(out_tar.is_file())

            with tarfile.open(out_tar, "r:gz") as tf:
                names = tf.getnames()
                self.assertIn("manifest.json", names)
                manifest = json.loads(tf.extractfile("manifest.json").read().decode("utf-8"))
                self.assertEqual(manifest["id"], "demo_pkg")
                self.assertNotEqual(manifest["sha256"], "0" * 64)

            idx = json.loads(index_path.read_text(encoding="utf-8"))
            self.assertEqual(len(idx["packages"]), 1)
            entry = idx["packages"][0]
            self.assertEqual(entry["id"], "demo_pkg")
            self.assertEqual(entry["sha256"], hashlib.sha256(out_tar.read_bytes()).hexdigest())
            self.assertEqual(entry["payload_sha256"], manifest["sha256"])

    def test_rejects_missing_hook(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            pkg_dir = t / "pkg"
            create_valid_pkg(pkg_dir)
            (pkg_dir / "apply.sh").unlink()
            self.assertNotEqual(pack_pkg.main([str(pkg_dir), str(t / "out.tar.gz")]), 0)

    def test_rejects_symlink(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            pkg_dir = t / "pkg"
            create_valid_pkg(pkg_dir)
            (pkg_dir / "payload" / "link.txt").symlink_to("hello.txt")
            self.assertNotEqual(pack_pkg.main([str(pkg_dir), str(t / "out.tar.gz")]), 0)

    def test_rejects_bad_slider_step(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            pkg_dir = t / "pkg"
            create_valid_pkg(pkg_dir, {
                "settings_schema": [
                    {"key": "level", "label": "Level", "type": "slider", "min": 0, "max": 10, "step": 3, "default": 4},
                ]
            })
            self.assertNotEqual(pack_pkg.main([str(pkg_dir), str(t / "out.tar.gz")]), 0)


    def test_layout_and_limits(self):
        with tempfile.TemporaryDirectory() as tmp:
            pkg = Path(tmp) / "pkg"
            out = Path(tmp) / "out.tar.gz"
            create_valid_pkg(pkg)
            extra = pkg / "extra"
            extra.touch()
            with self.assertRaisesRegex(pack_pkg.PackageError, "layout"):
                pack_pkg.pack_package(pkg, out)
            extra.unlink()
            create_valid_pkg(pkg, {"icon": "payload/a..b.png"})
            (pkg / "payload/a..b.png").touch()
            with self.assertRaisesRegex(pack_pkg.PackageError, "traversal"):
                pack_pkg.pack_package(pkg, out)
            create_valid_pkg(pkg, {"settings_schema": [
                dict(key="mode", type="select", label="Mode", options=["a", "a"], default="a")]})
            with self.assertRaisesRegex(pack_pkg.PackageError, "unique"):
                pack_pkg.pack_package(pkg, out)
            create_valid_pkg(pkg)
            with mock.patch.object(pack_pkg, "MAX_UNCOMPRESSED_BYTES", 8192):
                with self.assertRaisesRegex(pack_pkg.PackageError, "uncompressed"):
                    pack_pkg.pack_package(pkg, out)
            for i in range(503):
                (pkg / "payload" / str(i)).touch()
            with self.assertRaisesRegex(pack_pkg.PackageError, "512 entries"):
                pack_pkg.pack_package(pkg, out)
            self.assertFalse(out.exists())


class TestFetchDepsElf(unittest.TestCase):
    def test_static_elf_accepted(self):
        static_elf = make_synthetic_elf32_arm(with_interp=False)
        fetch_deps.verify_static_arm_elf(static_elf, label="static_arm")

    def test_dynamic_elf_rejected(self):
        dyn_elf = make_synthetic_elf32_arm(with_interp=True)
        with self.assertRaises((SystemExit, ValueError, RuntimeError)):
            fetch_deps.verify_static_arm_elf(dyn_elf, label="dyn_arm")


    def test_bad_arch_and_bounds(self):
        good = make_synthetic_elf32_arm()
        for bad in (make_synthetic_elf32_arm(arch=14), make_synthetic_elf32_arm(executable=False),
                    good[:36] + bytes(4) + good[40:], good[:60], good[:90], good[:-1],
                    good[:-1] + b"\x80"):
            with self.assertRaises(fetch_deps.FetchDepsError):
                fetch_deps.verify_static_arm_elf(bad)

    def test_preserve_verified_binary(self):
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "curl"
            dest.write_bytes(b"old")
            with self.assertRaises(fetch_deps.FetchDepsError):
                fetch_deps.write_verified(dest, b"bad", 0o755, fetch_deps.verify_static_arm_elf)
            self.assertEqual(dest.read_bytes(), b"old")


class TestIntegration(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.tmp = Path(directory.name)
        self.root = self.tmp / "root"
        self.env = dict(os.environ, NACTOPUS_ROOT=str(self.root), NACTOPUS_TEST_MODE="1",
                        NACTOPUS_FIRMWARE="44.07.33.32", NACTOPUS_HARDWARE="vp2",
                        NACTOPUS_RUN=str(self.tmp / "run"),
                        NACTOPUS_INDEX_URL="https://mock.invalid/index.json")

    def script(self, path, body):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("#!/bin/sh\nset -eu\n" + body + "\n")
        path.chmod(0o755)

    def test_package_lifecycle(self):
        pkg = self.tmp / "pkg"
        create_valid_pkg(pkg)
        index = self.tmp / "index.json"
        index.write_text('{"schema_version":1,"packages":[]}')
        subprocess.run([sys.executable, ROOT / "tools/pack_pkg.py", pkg, self.tmp / "pkg.tar.gz",
                        "--update-index", index, "--url", "https://mock.invalid/pkg.tar.gz"],
                       check=True, stdout=subprocess.PIPE)
        self.script(self.root / "bin/curl", """
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift ;;
        https://mock.invalid/*) file=${1##*/} ;;
    esac
    shift
done
cp "$FIXTURES/$file" "$out" """)
        self.env["FIXTURES"] = str(self.tmp)

        def engine(*args):
            return subprocess.check_output(["sh", ROOT / "daemon/nactopus-pkg.sh", *args],
                                           env=self.env, timeout=30)

        engine("sync")
        engine("install", "demo_pkg")
        installed = self.root / "packages/demo_pkg"
        self.assertEqual(installed.stat().st_mode & 0o777, 0o755)
        engine("enable", "demo_pkg")
        engine("set-config-json", "demo_pkg", '{"level":8}')
        item = json.loads(engine("snapshot"))["installed"][0]
        self.assertTrue(item["enabled"])
        self.assertEqual(item["settings_values"]["level"], 8)
        self.assertEqual(item["icon"], "file://" + str(installed / "payload/icon.png"))
        self.assertIs(item["quarantined"], False)

    def test_ssh_arguments(self):
        for bad in ("", "-oProxyCommand=x", "a b", "a\x01"):
            for args in ((bad, "root"), ("host", bad)):
                with self.assertRaises(deploy.DeployError):
                    deploy.ssh_run(*args, "true")
        with mock.patch.object(deploy.subprocess, "run") as run:
            deploy.ssh_run("host", "root", "true")
            self.assertEqual(run.call_args.args[0][-3:], ["--", "root@host", "true"])

    def test_bundle_install(self):
        repo = self.tmp / "repo"
        for name in ("system", "ui", "daemon", "repo", "etc"):
            shutil.copytree(ROOT / name, repo / name)
        archive = self.tmp / "bundle.tar.gz"
        (self.tmp / deploy.STOCK_NAME).write_text(make_stock_page())
        modes = {"bin/curl": 0o755, "bin/jq": 0o755, "etc/ca-bundle.crt": 0o644,
                 "etc/sources.json": 0o644}
        with mock.patch.object(deploy, "load_make_pages") as pages:
            pages.return_value.make.return_value = ({"test.qml": b"test"}, "test.qml\n", [])
            with self.assertRaisesRegex(deploy.DeployError, "Missing runtime deps"):
                deploy.build_bundle(self.tmp, archive, repo_root=repo)
            files, _ = deploy.bundle_files(self.tmp, repo_root=repo, allow_no_deps=True)
            self.assertNotIn("bin/jq", files)
            self.assertIn("etc/sources.json", files)
            for rel in ("bin/curl", "bin/jq", "etc/ca-bundle.crt"):
                dep = repo / "deps" / rel
                dep.parent.mkdir(parents=True, exist_ok=True)
                dep.write_bytes(make_synthetic_elf32_arm() if rel.startswith("bin/") else b"test CA")
            curl = repo / "deps/bin/curl"
            curl.write_bytes(make_synthetic_elf32_arm(arch=14))
            with self.assertRaisesRegex(deploy.DeployError, "Tag_CPU_arch"):
                deploy.build_bundle(self.tmp, archive, repo_root=repo)
            curl.write_bytes(make_synthetic_elf32_arm())
            deploy.build_bundle(self.tmp, archive, repo_root=repo)
        stage = self.tmp / "stage"
        with tarfile.open(archive) as tf:
            self.assertFalse(any(name.startswith("deps/") for name in tf.getnames()))
            for rel, mode in modes.items():
                self.assertEqual(tf.getmember(rel).mode, mode)
            tf.extractall(stage, filter="data")
        for line in (stage / "files.md5").read_text().splitlines():
            digest, rel = line.split("  ", 1)
            self.assertEqual(hashlib.md5((stage / rel).read_bytes()).hexdigest(), digest)
        stock = self.root / deploy.STOCK_REMOTE.lstrip("/")
        stock.parent.mkdir(parents=True)
        stock.write_text(make_stock_page())
        stubs = self.tmp / "stubs"
        self.script(stubs / "systemctl", "exit 0")
        self.script(stubs / "md5sum", "echo " + deploy.STOCK_MD5)
        self.env.update(PATH=str(stubs) + os.pathsep + os.environ["PATH"],
                        NACTOPUS_SYSTEMCTL=str(stubs / "systemctl"))
        subprocess.run(["sh", stage / "system/install.sh", "--no-reboot"],
                       env=self.env, check=True, timeout=30)
        dest = self.root / "opt/nactopus"
        for rel in (*modes, "ui/icons/nactopus"):
            self.assertEqual((dest / rel).read_bytes(), (stage / rel).read_bytes())
        self.assertTrue((dest / "etc/sources.json").is_file())
        self.assertTrue((dest / "cache/sources/official.json").is_file())
        for unit in deploy.UNITS:
            self.assertTrue((self.root / "etc/systemd/system" / (unit + ".service")).is_file())

    def test_init_pkg_kinds_and_validation(self):
        expected_starters = {
            "tweak": "tweak.sh",
            "app": "App.qml",
            "payload": "payload.conf",
        }
        allowed_root = {"manifest.json", "payload", "install.sh", "enable.sh",
                        "apply.sh", "disable.sh", "uninstall.sh"}
        for kind, starter in expected_starters.items():
            pkg_dir = self.tmp / f"scaffold_{kind}"
            rc = init_pkg.main([f"demo_{kind}", str(pkg_dir), "--kind", kind])
            self.assertEqual(rc, 0)
            self.assertEqual({p.name for p in pkg_dir.iterdir()}, allowed_root)
            self.assertTrue((pkg_dir / "payload" / "icon.png").is_file())
            self.assertTrue((pkg_dir / "payload" / starter).is_file())
            for hook in pack_pkg.HOOKS:
                hook_path = pkg_dir / hook
                self.assertEqual(hook_path.stat().st_mode & 0o777, 0o755)
                res = subprocess.run(["sh", "-n", str(hook_path)],
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                self.assertEqual(res.returncode, 0, res.stderr.decode("utf-8", "replace"))
                body = hook_path.read_text(encoding="utf-8")
                self.assertNotIn("[[", body)
                self.assertNotIn("local ", body)
                self.assertNotIn("source ", body)
            # Refuses non-empty dir without --force
            self.assertNotEqual(init_pkg.main([f"demo_{kind}", str(pkg_dir)]), 0)
            self.assertEqual(init_pkg.main([f"demo_{kind}", str(pkg_dir), "--force"]), 0)

        # Bad ID rejected
        self.assertNotEqual(init_pkg.main(["Bad-ID", str(self.tmp / "bad")]), 0)
        self.assertNotEqual(init_pkg.main(["1starts_digit", str(self.tmp / "bad2")]), 0)

    def test_init_pkg_pack_and_daemon_roundtrip(self):
        pkg_dir = self.tmp / "my_tweak"
        self.assertEqual(init_pkg.main(["my_tweak", str(pkg_dir), "--kind", "tweak"]), 0)
        index = self.tmp / "index.json"
        index.write_text('{"schema_version":1,"packages":[]}', encoding="utf-8")
        out_tar = self.tmp / "my_tweak-1.0.0.tar.gz"
        self.assertEqual(pack_pkg.main([
            str(pkg_dir), str(out_tar),
            "--update-index", str(index),
            "--url", "https://mock.invalid/my_tweak-1.0.0.tar.gz",
        ]), 0)
        self.script(self.root / "bin/curl", """
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift ;;
        https://mock.invalid/*) file=${1##*/} ;;
    esac
    shift
done
cp "$FIXTURES/$file" "$out" """)
        self.env["FIXTURES"] = str(self.tmp)

        def engine(*args):
            return subprocess.check_output(["sh", ROOT / "daemon/nactopus-pkg.sh", *args],
                                           env=self.env, timeout=30)

        engine("sync")
        engine("install", "my_tweak")
        state_dir = self.root / "state/my_tweak"
        self.assertTrue(state_dir.is_dir())
        engine("enable", "my_tweak")
        self.assertTrue((state_dir / "active").is_file())
        self.assertEqual((state_dir / "enabled_feature").read_text().strip(), "true")
        engine("set-config-json", "my_tweak", '{"enabled_feature":false}')
        self.assertEqual((state_dir / "enabled_feature").read_text().strip(), "false")
        engine("disable", "my_tweak")
        self.assertFalse((state_dir / "active").exists())
        engine("uninstall", "my_tweak")
        self.assertFalse(state_dir.exists())

    def test_third_party_repo_roundtrip(self):
        # Official empty catalog + 3rd-party repo scaffolded with init_repo.py
        official_idx = self.tmp / "official-index.json"
        official_idx.write_text('{"schema_version":1,"packages":[]}', encoding="utf-8")

        repo_dir = self.tmp / "third_party_repo"
        repo_url = "https://community.example/repo/index.json"
        self.assertEqual(init_repo.main([
            str(repo_dir),
            "--name", "Community Repo",
            "--maintainer", "alice",
            "--url", repo_url,
        ]), 0)
        self.assertTrue((repo_dir / "packages" / ".gitkeep").is_file())
        self.assertTrue((repo_dir / ".github" / "workflows" / "validate.yml").is_file())
        self.assertTrue((repo_dir / "README.md").is_file())

        pkg_dir = self.tmp / "comm_app"
        self.assertEqual(init_pkg.main(["comm_app", str(pkg_dir), "--kind", "app"]), 0)
        pkg_tar = repo_dir / "packages" / "comm_app-1.0.0.tar.gz"
        pkg_url = "https://community.example/repo/packages/comm_app-1.0.0.tar.gz"
        self.assertEqual(pack_pkg.main([
            str(pkg_dir), str(pkg_tar),
            "--update-index", str(repo_dir / "index.json"),
            "--url", pkg_url,
        ]), 0)

        self.script(self.root / "bin/curl", """
url=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift ;;
        https://*) url=$1 ;;
    esac
    shift
done
case "$url" in
    https://mock.invalid/index.json) cp "$OFFICIAL_IDX" "$out" ;;
    https://community.example/repo/index.json) cp "$REPO_DIR/index.json" "$out" ;;
    https://community.example/repo/packages/*) cp "$REPO_DIR/packages/${url##*/}" "$out" ;;
    *) exit 22 ;;
esac """)
        self.env["OFFICIAL_IDX"] = str(official_idx)
        self.env["REPO_DIR"] = str(repo_dir)

        def engine(*args):
            return subprocess.check_output(["sh", ROOT / "daemon/nactopus-pkg.sh", *args],
                                           env=self.env, timeout=30)

        added = json.loads(engine("source-add", repo_url))
        self.assertTrue(added["ok"])
        sid = added["source_id"]
        engine("sync")
        engine("install", "comm_app", sid)
        snap = json.loads(engine("snapshot"))
        src_ids = [s["id"] for s in snap["sources"]]
        self.assertIn(sid, src_ids)
        inst = [p for p in snap["installed"] if p["id"] == "comm_app"]
        self.assertEqual(len(inst), 1)
        self.assertIs(inst[0]["official"], False)
        self.assertEqual(inst[0]["source_id"], sid)

    def test_deploy_source_cli(self):
        def run_cli(argv):
            fake = mock.Mock(returncode=0, stdout=b"ok\n", stderr=b"")
            with mock.patch.object(deploy.subprocess, "run", return_value=fake) as run:
                rc = deploy.main(argv)
                return rc, run.call_args.args[0][-1] if run.called else None

        rc, cmd = run_cli(["--host", "10.0.0.2", "source", "list"])
        self.assertEqual(rc, 0)
        self.assertEqual(cmd, "sh /opt/nactopus/daemon/nactopus-pkg.sh sources")

        rc, cmd = run_cli(["source", "add", "https://example.com/index.json", "--name", "My Repo's"])
        self.assertEqual(rc, 0)
        self.assertEqual(
            cmd,
            "sh /opt/nactopus/daemon/nactopus-pkg.sh source-add "
            "https://example.com/index.json 'My Repo'\"'\"'s'",
        )

        for action in ("remove", "enable", "disable"):
            rc, cmd = run_cli(["source", action, "community_repo"])
            self.assertEqual(rc, 0)
            self.assertEqual(
                cmd,
                f"sh /opt/nactopus/daemon/nactopus-pkg.sh source-{action} community_repo",
            )

        # Reject non-HTTPS URL and bad source IDs locally without calling SSH
        for bad_argv in (
            ["source", "add", "http://insecure.example/index.json"],
            ["source", "add", "https://example.com/a\nb"],
            ["source", "remove", "Bad-ID"],
            ["source", "enable", "1bad"],
            ["source", "disable", "a;rm -rf /"],
        ):
            rc, cmd = run_cli(bad_argv)
            self.assertNotEqual(rc, 0)
            self.assertIsNone(cmd)


if __name__ == "__main__":
    unittest.main()
