#!/usr/bin/env python3
"""Unit tests for Nactopus tools (icons, make_pages, pack_pkg, fetch_deps)."""
import copy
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

import build_release
import deploy
import fetch_deps
import init_pkg
import init_repo
import make_pages
import pack_pkg
import validate_directory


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

    def test_default_tab(self):
        stock = make_tabview_stock_page()
        with mock.patch.object(make_pages, "PAGES", (
            (hashlib.md5(stock.encode("utf-8")).hexdigest(),
             "Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml",
             make_pages.applications, "InternetApplication", "ovip-sys-conn-internet-app"),
        )):
            made, _, _ = make_pages.make({"INTERNET_0006SkinLogic.qml": stock.encode("utf-8")})
            default_out = made["INTERNET_0006SkinLogic.qml"].decode("utf-8")
            self.assertIn("id: nactopusTab", default_out)
            self.assertIn('contentUrl: "file:///opt/nactopus/ui/NactopusApp.qml"', default_out)
        for argv in (["bundle", "s", "o"], ["setup"], ["install", "s"]):
            self.assertEqual(deploy.build_parser().parse_args(argv).tile, "tab")

    def test_vehicle_and_connectivity_tiles(self):
        stock = make_stock_page()
        conn_anchor = "InternetApi.requestBaiduScreen()"
        veh_anchor = "InternetApiTypes.PanelLaunch_EcoCoaching"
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

    def test_prompt_loader_fault_isolated_and_balanced(self):
        import difflib
        cases = (
            (make_stock_page(), "connectivity"),
            (make_stock_page(), "vehicle"),
            (make_tabview_stock_page(trailing_comma=False), "tab"),
            (make_tabview_stock_page(trailing_comma=True), "tab"),
        )
        for stock, tile in cases:
            out = make_pages.applications(stock, tile)
            self.assertIn("id: nactopusPromptLoader", out)
            self.assertIn('source: "file:///opt/nactopus/ui/UpdateNotifier.qml"', out)
            self.assertIn("asynchronous: true", out)
            self.assertIn("property bool nactopusScreenShown: parent.visible", out)
            self.assertIn("onLoaded: if (item) item.shown = nactopusScreenShown && active", out)
            self.assertIn("onActiveChanged: if (item) item.shown = nactopusScreenShown && active", out)
            self.assertIn("onNactopusScreenShownChanged: if (item) item.shown = nactopusScreenShown && active", out)
            self.assertNotIn("onLoaded: if (item) item.shown = true", out)
            if tile == "tab":
                self.assertIn("active: !nactopusLoader.active && tabs.currentIndex !== 2\n", out)
                self.assertIn("onOpenStoreRequested: tabs.switchToTab(2)\n", out)
                self.assertNotIn("tabs.currentIndex = 2", out)
                self.assertNotIn("tabView.currentIndex", out)
                self.assertNotIn("nactopusLoader.active = true", out)
                self.assertIn("if (nactopusTab.content) nactopusTab.content.shown = true", out)
                self.assertIn("if (nactopusTab.content) nactopusTab.content.shown = false", out)
            else:
                self.assertIn("active: !nactopusLoader.active\n", out)
                self.assertIn("onOpenStoreRequested: nactopusLoader.active = true\n", out)
                self.assertNotIn("nactopusTab.content", out)
            self.assertIn("if (nactopusLoader.item) nactopusLoader.item.shown = true", out)
            self.assertIn("if (nactopusLoader.item) nactopusLoader.item.shown = false", out)
            self.assertIn("nactopusPromptLoader.item.shown = nactopusPromptLoader.nactopusScreenShown && nactopusPromptLoader.active", out)
            self.assertIn("if (nactopusPromptLoader.item) nactopusPromptLoader.item.shown = false", out)
            # Prompt loader must NOT touch /tmp/nactopus/broken
            start = out.index("id: nactopusPromptLoader")
            prompt_block = out[start:out.index("Connections {", start)]
            self.assertIn("active = false", prompt_block)
            self.assertNotIn("/tmp/nactopus/broken", prompt_block)
            # 0 lines removed and balanced QML brackets
            diff = [
                x for x in difflib.unified_diff(stock.splitlines(), out.splitlines(), lineterm="", n=0)
                if x[:3] not in ("+++", "---")
            ]
            self.assertEqual(sum(x[0] == "-" for x in diff), 0)
            tokens = [v for _, v, _, _ in make_pages._scan_qml_tokens(out)]
            self.assertEqual(tokens.count("{"), tokens.count("}"))
            self.assertEqual(tokens.count("["), tokens.count("]"))

    def test_prompt_loader_hidden_reactivation_uses_visibility_latch(self):
        # Regression for: hide Applications -> close the app -> asynchronously reload
        # the prompt while still hidden. The load must inherit the latched false state.
        cases = (
            (make_stock_page(), "connectivity"),
            (make_stock_page(), "vehicle"),
            (make_tabview_stock_page(), "tab"),
        )
        for stock, tile in cases:
            with self.subTest(tile=tile):
                out = make_pages.applications(stock, tile)
                prompt_start = out.index("id: nactopusPromptLoader")
                prompt_end = out.index("Connections {", prompt_start)
                prompt = out[prompt_start:prompt_end]
                self.assertIn("property bool nactopusScreenShown: parent.visible", prompt)
                self.assertIn("onLoaded: if (item) item.shown = nactopusScreenShown && active", prompt)
                self.assertNotIn("onLoaded: if (item) item.shown = true", prompt)
                hiding = out[out.index("onSgnHiding:", prompt_end):]
                self.assertIn("nactopusPromptLoader.nactopusScreenShown = false", hiding)
                self.assertIn("nactopusPromptLoader.item.shown = false", hiding)
                showing = out[out.index("onSgnShowing:", prompt_end):out.index("onSgnHiding:", prompt_end)]
                self.assertIn("nactopusPromptLoader.nactopusScreenShown = true", showing)
                self.assertIn("nactopusPromptLoader.nactopusScreenShown && nactopusPromptLoader.active", showing)

    def test_tab_placement_and_balanced_brackets(self):
        import difflib
        for trailing_comma in (False, True):
            stock = make_tabview_stock_page(trailing_comma=trailing_comma)
            out = make_pages.applications(stock, "tab")
            self.assertIn("id: nactopusTab", out)
            self.assertIn('name: "Nactopus"', out)
            self.assertIn("showTabButton: true", out)
            self.assertIn("unloadContentWhenHidden: true", out)
            self.assertIn("asynchronousLoading: false", out)
            self.assertIn("enableTransitions: false", out)
            self.assertIn('contentUrl: "file:///opt/nactopus/ui/NactopusApp.qml"', out)
            self.assertIn("content.embedded = true", out)
            self.assertIn("content.shown = nactopusPromptLoader.nactopusScreenShown", out)
            self.assertNotIn("nactopusTabLoader", out)
            tab = make_pages._add_tab_entry(stock)
            self.assertIn("id: nactopusTab", tab)
            self.assertIn('contentUrl: "file:///opt/nactopus/ui/NactopusApp.qml"', tab)
            self.assertIn("status === Loader.Ready && content", tab)
            self.assertIn("content.embedded = true", tab)
            self.assertIn("content.shown = nactopusPromptLoader.nactopusScreenShown", tab)
            self.assertIn("status === Loader.Error", tab)
            self.assertIn('note.open("PUT", "file:///tmp/nactopus/broken")', tab)
            self.assertIn('note.send("NactopusApp.qml")', tab)
            self.assertIn("if (nactopusTab.content) nactopusTab.content.shown = true", out)
            self.assertIn("if (nactopusTab.content) nactopusTab.content.shown = false", out)
            self.assertNotIn("nactopusTabLoader", make_pages.make_loader_snippet("tab", ("tabs", 2)))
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

    def test_tab_target_uses_stock_id_and_appended_index(self):
        # Also cover an id declared after the tabs array.
        stock = make_tabview_stock_page().replace("            id: tabs\n", "")
        needle = (
            "                }\n"
            "            ]\n"
            "        }\n"
        )
        replacement = (
            "                },\n"
            "                Tab {\n"
            "                    name: \"Extra\"\n"
            "                    contentComponent: Item {\n"
            "                    }\n"
            "                }\n"
            "            ]\n"
            "            id: stockTabs\n"
            "        }\n"
        )
        self.assertIn(needle, stock)
        stock = stock.replace(needle, replacement, 1)
        out = make_pages.applications(stock, "tab")
        self.assertIn("active: !nactopusLoader.active && stockTabs.currentIndex !== 3\n", out)
        self.assertIn("onOpenStoreRequested: stockTabs.switchToTab(3)\n", out)
        self.assertNotIn("stockTabs.currentIndex = 3", out)
        self.assertNotIn("tabView.currentIndex", out)

    def test_tab_placement_requires_stock_tabview_id(self):
        stock = make_tabview_stock_page().replace("            id: tabs\n", "")
        with self.assertRaisesRegex(SystemExit, "requires an id"):
            make_pages.applications(stock, "tab")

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

    def test_optional_rich_metadata_valid(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            pkg = t / "pkg"
            out = t / "out.tar.gz"
            shots = [f"https://example.invalid/shot{i}.png" for i in range(1, 5)]
            changelog_variants = (
                "Initial release notes.",
                ["Added feature A", "Fixed bug B"],
                [
                    {"version": "1.0.0", "notes": "First release"},
                    {"version": "1.1.0", "notes": "Added presets"},
                ],
            )
            for idx, changelog in enumerate(changelog_variants):
                override = {
                    "summary": "Short one-line summary",
                    "changelog": changelog,
                    "screenshots": shots if idx > 0 else [],
                    "icon_url": "https://example.invalid/icon.png",
                }
                create_valid_pkg(pkg, override)
                entry = pack_pkg.pack_package(
                    pkg,
                    out,
                    url="https://example.invalid/demo_pkg-1.0.0.tar.gz",
                )
                self.assertEqual(entry["summary"], override["summary"])
                self.assertEqual(entry["changelog"], changelog)
                self.assertEqual(entry["screenshots"], override["screenshots"])
                self.assertEqual(entry["icon_url"], override["icon_url"])
                with tarfile.open(out, "r:gz") as tf:
                    packed_manifest = json.loads(tf.extractfile("manifest.json").read().decode("utf-8"))
                self.assertEqual(packed_manifest["summary"], override["summary"])
                self.assertEqual(packed_manifest["changelog"], changelog)
                self.assertEqual(packed_manifest["screenshots"], override["screenshots"])
                self.assertEqual(packed_manifest["icon_url"], override["icon_url"])

    def test_optional_rich_metadata_invalid(self):
        bad_cases = (
            {"summary": ""},
            {"summary": "   "},
            {"summary": 123},
            {"changelog": ""},
            {"changelog": []},
            {"changelog": 42},
            {"changelog": [""]},
            {"changelog": ["ok", 5]},
            {"changelog": [{"version": "1.0.0"}]},
            {"changelog": [{"version": "", "notes": "x"}]},
            {"changelog": [{"version": "1.0.0", "notes": "   "}]},
            {"changelog": ["mixed", {"version": "1.0.0", "notes": "entry"}]},
            {"screenshots": "https://example.invalid/1.png"},
            {"screenshots": [f"https://example.invalid/{i}.png" for i in range(5)]},
            {"screenshots": ["http://example.invalid/1.png"]},
            {"screenshots": ["https://"]},
            {"screenshots": ["https://example.invalid/bad shot.png"]},
            {"screenshots": ["https://example.invalid/bad\nshot.png"]},
            {"icon_url": "http://example.invalid/icon.png"},
            {"icon_url": "https://"},
            {"icon_url": "https:///empty-host.png"},
            {"icon_url": "https://example.invalid/my icon.png"},
            {"icon_url": "https://example.invalid/icon.png\t"},
            {"icon_url": 123},
        )
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            pkg = t / "pkg"
            out = t / "out.tar.gz"
            for override in bad_cases:
                with self.subTest(override=override):
                    create_valid_pkg(pkg, override)
                    with self.assertRaises(pack_pkg.PackageError):
                        pack_pkg.pack_package(pkg, out)


class TestValidateDirectory(unittest.TestCase):
    def make_entry(self, **overrides):
        entry = {
            "id": "community",
            "name": "Community Source",
            "author": "publisher",
            "description": "A curated community source.",
            "url": "https://example.invalid/sources/index.json",
            "homepage": "https://example.invalid/sources",
            "tags": ["apps", "demo"],
        }
        entry.update(overrides)
        return entry

    def make_doc(self, entries=None, **top):
        doc = {"schema_version": 1, "sources": entries or [self.make_entry()]}
        doc.update(top)
        return doc

    def write_doc(self, tmp, doc):
        path = Path(tmp) / "sources-directory.json"
        path.write_text(json.dumps(doc), encoding="utf-8")
        return path

    def test_repository_directory_valid(self):
        data = validate_directory.load_directory(ROOT / "sources-directory.json")
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual(len(data["sources"]), 1)
        official = data["sources"][0]
        self.assertEqual(official["id"], "official")
        self.assertEqual(official["name"], "Nactopus Demo Source")
        self.assertEqual(official["author"], "rootedetc")
        self.assertEqual(
            official["url"],
            "https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json",
        )
        self.assertEqual(official["tags"], ["official", "apps", "demo"])

    def test_valid_variants_and_cli(self):
        first = self.make_entry()
        second = self.make_entry(
            id="a" * 48,
            name="n" * 80,
            author="a" * 60,
            description="d" * 240,
            url="https://example.invalid/other.json",
            tags=["t" * 32],
        )
        del second["homepage"]
        third = self.make_entry(
            id="no-optional",
            url="https://example.invalid/third.json",
        )
        del third["homepage"]
        del third["tags"]
        doc = self.make_doc([first, second, third])
        self.assertEqual(validate_directory.validate_directory(doc), doc)
        with tempfile.TemporaryDirectory() as tmp:
            path = self.write_doc(tmp, doc)
            self.assertEqual(validate_directory.load_directory(path), doc)
            proc = subprocess.run(
                [sys.executable, str(ROOT / "tools/validate_directory.py"), "--file", str(path)],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertIn("3 sources", proc.stdout)

    def test_invalid_cases(self):
        base = self.make_doc()

        def invalid_docs():
            yield [], "root"
            yield self.make_doc(schema_version=2), "schema_version"
            yield self.make_doc(schema_version="1"), "schema_version"
            yield self.make_doc(schema_version=True), "schema_version"
            yield self.make_doc(sources={}), "sources"
            yield self.make_doc(sources="x"), "sources"
            yield self.make_doc(entries=["not-an-object"]), "object"

            bad_entries = []
            bad_entries.append(({"id": "a"}, "id"))
            bad_entries.append(({"id": "UPPER"}, "id"))
            bad_entries.append(({"id": "_leading"}, "id"))
            bad_entries.append(({"id": "bad.id"}, "id"))
            bad_entries.append(({"id": "a" * 49}, "id"))
            bad_entries.append(({"name": ""}, "name"))
            bad_entries.append(({"name": "   "}, "name"))
            bad_entries.append(({"name": "n" * 81}, "name"))
            bad_entries.append(({"name": 5}, "name"))
            bad_entries.append(({"author": ""}, "author"))
            bad_entries.append(({"author": "a" * 61}, "author"))
            bad_entries.append(({"description": ""}, "description"))
            bad_entries.append(({"description": "d" * 241}, "description"))
            bad_entries.append(({"url": "http://example.invalid/index.json"}, "url"))
            bad_entries.append(({"url": "https://"}, "url"))
            bad_entries.append(({"url": "https:///path"}, "url"))
            bad_entries.append(({"url": "https://user:pass@example.invalid/x"}, "url"))
            bad_entries.append(({"url": "https://user@example.invalid/x"}, "url"))
            bad_entries.append(({"url": "https://example.invalid/x?q=1"}, "url"))
            bad_entries.append(({"url": "https://example.invalid/x#frag"}, "url"))
            bad_entries.append(({"url": "https://example.invalid/a b"}, "url"))
            bad_entries.append(({"url": "https://example.invalid/a\nb"}, "url"))
            bad_entries.append(({"url": 7}, "url"))
            bad_entries.append(({"homepage": "http://example.invalid"}, "homepage"))
            bad_entries.append(({"homepage": "https://example.invalid/x?y=1"}, "homepage"))
            bad_entries.append(({"tags": "apps"}, "tags"))
            bad_entries.append(({"tags": ["a"] * 6}, "tags"))
            bad_entries.append(({"tags": [""]}, "tags"))
            bad_entries.append(({"tags": ["   "]}, "tags"))
            bad_entries.append(({"tags": ["x" * 33]}, "tags"))
            bad_entries.append(({"tags": [1]}, "tags"))
            for overrides, pattern in bad_entries:
                entry = self.make_entry(**overrides)
                if "id" in overrides and len(overrides) == 1:
                    pass
                yield self.make_doc([entry]), pattern

            missing = self.make_entry()
            del missing["id"]
            yield self.make_doc([missing]), "id"
            missing = self.make_entry()
            del missing["name"]
            yield self.make_doc([missing]), "name"
            missing = self.make_entry()
            del missing["author"]
            yield self.make_doc([missing]), "author"
            missing = self.make_entry()
            del missing["description"]
            yield self.make_doc([missing]), "description"
            missing = self.make_entry()
            del missing["url"]
            yield self.make_doc([missing]), "url"

            same_id = self.make_entry()
            dup_id = self.make_entry(url="https://example.invalid/dup.json")
            yield self.make_doc([same_id, dup_id]), "duplicate source id"
            dup_url = self.make_entry(id="other")
            yield self.make_doc([self.make_entry(), dup_url]), "duplicate source url"

        for doc, pattern in invalid_docs():
            with self.subTest(doc=doc):
                with self.assertRaisesRegex(validate_directory.DirectoryError, pattern):
                    validate_directory.validate_directory(doc)

        with tempfile.TemporaryDirectory() as tmp:
            path = self.write_doc(tmp, self.make_doc(schema_version=2))
            with self.assertRaises(validate_directory.DirectoryError):
                validate_directory.load_directory(path)
            proc = subprocess.run(
                [sys.executable, str(ROOT / "tools/validate_directory.py"), "--file", str(path)],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("schema_version", proc.stderr)

            bad_json = Path(tmp) / "bad.json"
            bad_json.write_text("{not json", encoding="utf-8")
            proc = subprocess.run(
                [sys.executable, str(ROOT / "tools/validate_directory.py"), "--file", str(bad_json)],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            self.assertNotEqual(proc.returncode, 0)


class TestFetchDepsElf(unittest.TestCase):
    def test_static_elf_accepted(self):
        static_elf = make_synthetic_elf32_arm(with_interp=False)
        fetch_deps.verify_static_arm_elf(static_elf, label="static_arm")

    def test_jq_entropy_dependency(self):
        clean = make_synthetic_elf32_arm()
        fetch_deps.verify_jq_elf(clean, "jq")
        with self.assertRaises(fetch_deps.FetchDepsError):
            fetch_deps.verify_jq_elf(clean + b"cannot get entropy for arc4random", "jq")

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


class TestBuildRelease(unittest.TestCase):
    def _make_fake_repo(self, root: Path, with_version=True, with_deps=False):
        (root / "ui" / "components").mkdir(parents=True)
        (root / "ui" / "NactopusApp.qml").write_text("import QtQuick 2.0\nItem {}\n", encoding="utf-8")
        (root / "ui" / "UpdateNotifier.qml").write_text("import QtQuick 2.0\nItem {}\n", encoding="utf-8")
        (root / "ui" / "components" / "Card.qml").write_text("import QtQuick 2.0\nItem {}\n", encoding="utf-8")
        (root / "ui" / "__pycache__").mkdir()
        (root / "ui" / "__pycache__" / "junk.pyc").write_bytes(b"pyc")
        (root / "ui" / ".DS_Store").write_bytes(b"ds")
        (root / "daemon").mkdir()
        (root / "daemon/resolve.jq").write_text(".packages[] | .id\n")
        for name in ("nactopusd.sh", "nactopus-pkg.sh", "sources.sh"):
            (root / "daemon" / name).write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        # Forbidden directories/files that MUST NOT enter the update archive
        for rel in (
            "system/install.sh",
            "pages/pages.txt",
            "etc/sources.json",
            "etc/nactopus.conf",
            "packages/demo/manifest.json",
            "config/demo.json",
            "state/boot-count",
            "repo/index.json",
            "tests/test.py",
            "tools/deploy.py",
        ):
            p = root / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text("forbidden\n", encoding="utf-8")
        if with_version:
            (root / "VERSION").write_text("0.3.1\n", encoding="utf-8")
        if with_deps:
            (root / "deps" / "bin").mkdir(parents=True)
            (root / "deps" / "etc").mkdir(parents=True)
            (root / "deps" / "bin" / "curl").write_bytes(make_synthetic_elf32_arm())
            (root / "deps" / "bin" / "jq").write_bytes(make_synthetic_elf32_arm())
            (root / "deps" / "etc" / "ca-bundle.crt").write_text(
                "-----BEGIN CERTIFICATE-----\nTEST\n-----END CERTIFICATE-----\n",
                encoding="utf-8",
            )

    def test_reproducible_allowlist_and_manifest(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            repo = t / "repo"
            self._make_fake_repo(repo, with_version=True, with_deps=False)
            (repo / "ui" / ".gitkeep").write_text("", encoding="utf-8")
            out1 = t / "out1"
            out2 = t / "out2"
            m1, a1, mp1, s1 = build_release.build_release(
                out1,
                "https://updates.example.invalid/nactopus/",
                changelog="Release 0.3.1 notes",
                repo_root=repo,
                requires_reinstall=False,
            )
            m2, a2, _, _ = build_release.build_release(
                out2,
                "https://updates.example.invalid/nactopus",
                changelog="Release 0.3.1 notes",
                repo_root=repo,
                requires_reinstall=False,
            )
            self.assertIsNone(s1)
            self.assertEqual(a1.read_bytes(), a2.read_bytes())
            self.assertEqual(m1["sha256"], m2["sha256"])
            self.assertEqual(m1["sha256"], hashlib.sha256(a1.read_bytes()).hexdigest())
            self.assertEqual(m1["schema_version"], 1)
            self.assertEqual(m1["version"], "0.3.1")
            self.assertEqual(m1["firmware"], ["44.07.33.32"])
            self.assertEqual(m1["url"], "https://updates.example.invalid/nactopus/nactopus-update-0.3.1.tar.gz")
            self.assertEqual(m1["changelog"], "Release 0.3.1 notes")
            self.assertIs(m1["requires_reboot"], False)
            self.assertIs(m1["requires_reinstall"], False)
            self.assertNotIn("reinstall_instructions", m1)
            self.assertEqual(json.loads(mp1.read_text(encoding="utf-8")), m1)

            with tarfile.open(a1, "r:gz") as tf:
                members = tf.getmembers()
                names = [m.name for m in members]
                self.assertEqual(names, sorted(names))
                self.assertEqual(names, [
                    "VERSION",
                    "daemon/nactopus-pkg.sh",
                    "daemon/nactopusd.sh",
                    "daemon/resolve.jq",
                    "daemon/sources.sh",
                    "ui/NactopusApp.qml",
                    "ui/UpdateNotifier.qml",
                    "ui/components/Card.qml",
                ])
                for m in members:
                    self.assertEqual(m.mtime, 0)
                    self.assertEqual(m.uid, 0)
                    self.assertEqual(m.gid, 0)
                    expected_mode = 0o755 if m.name.endswith(".sh") else 0o644
                    self.assertEqual(m.mode, expected_mode)
                self.assertEqual(tf.extractfile("VERSION").read(), b"0.3.1\n")

    def test_default_version_fallback_and_cli_options(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            repo = t / "repo"
            self._make_fake_repo(repo, with_version=False, with_deps=False)
            cl_file = t / "CHANGELOG.txt"
            cl_file.write_text("From file notes\n", encoding="utf-8")
            with mock.patch.object(build_release, "ROOT", repo):
                rc = build_release.main([
                    str(t / "missing"),
                    "--url-base", "https://example.invalid/rel",
                ])
            self.assertEqual(rc, 1)

            (repo / "CHANGELOG.md").write_text(
                "# Changelog\n\n"
                "## [1.2.3] - 2026-12-30\n\n"
                "### Added\n- Auto changelog item.\n\n"
                "## [1.2.2] - 2026-12-29\n\n"
                "- Older item.\n",
                encoding="utf-8",
            )
            with mock.patch.object(build_release, "ROOT", repo):
                rc = build_release.main([
                    str(t / "out_auto"),
                    "--url-base", "https://example.invalid/rel",
                ])
            self.assertEqual(rc, 0)
            auto_manifest = json.loads((t / "out_auto" / "nactopus-release.json").read_text(encoding="utf-8"))
            self.assertEqual(auto_manifest["version"], "1.2.3")
            self.assertEqual(auto_manifest["changelog"], "### Added\n- Auto changelog item.")
            self.assertNotIn("Older item", auto_manifest["changelog"])

            with mock.patch.object(build_release, "ROOT", repo):
                rc = build_release.main([
                    str(t / "out"),
                    "--url-base", "https://example.invalid/rel",
                    "--changelog-file", str(cl_file),
                    "--firmware", "44.07.33.32", "44.07.33.99",
                    "--requires-reboot",
                ])
            self.assertEqual(rc, 0)
            manifest = json.loads((t / "out" / "nactopus-release.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest["version"], "1.2.3")
            self.assertEqual(manifest["changelog"], "From file notes")
            self.assertEqual(manifest["firmware"], ["44.07.33.32", "44.07.33.99"])
            self.assertIs(manifest["requires_reboot"], True)
            self.assertIs(manifest["requires_reinstall"], True)
            self.assertEqual(
                manifest["reinstall_instructions"],
                build_release.DEFAULT_REINSTALL_INSTRUCTIONS,
            )

    def test_single_source_of_truth_version_and_changelog(self):
        repo_version = (ROOT / "VERSION").read_text(encoding="utf-8").strip()
        self.assertEqual(build_release.validate_version(repo_version), repo_version)
        self.assertEqual(build_release.extract_latest_changelog_version(ROOT), repo_version)
        section = build_release.extract_changelog_section(repo_version, ROOT)
        self.assertIsInstance(section, str)
        self.assertTrue(section.strip())
        self.assertEqual(build_release.resolve_version(None, ROOT), repo_version)
        self.assertFalse(hasattr(build_release, "DEFAULT_VERSION"))

        app_qml = (ROOT / "ui" / "NactopusApp.qml").read_text(encoding="utf-8")
        self.assertIn('nactopus_version: ""', app_qml)
        self.assertIn('current_version: ""', app_qml)

        for rel in ("daemon/nactopus-pkg.sh", "daemon/nactopusd.sh"):
            script = (ROOT / rel).read_text(encoding="utf-8")
            self.assertIn("${_ver:-0.0.0}", script)
            self.assertIn("'0.0.0'", script)

    def test_reinstall_guard_is_safe_default_and_opt_in_is_explicit(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            repo = t / "repo"
            self._make_fake_repo(repo, with_version=True, with_deps=False)
            manifest, archive, _, _ = build_release.build_release(
                t / "out",
                "https://example.invalid/rel",
                repo_root=repo,
            )
            self.assertIs(manifest["requires_reinstall"], True)
            self.assertEqual(
                manifest["reinstall_instructions"],
                build_release.DEFAULT_REINSTALL_INSTRUCTIONS,
            )
            with tarfile.open(archive, "r:gz") as tf:
                by_name = {m.name: m for m in tf.getmembers()}
                self.assertIn(build_release.REINSTALL_GUARD, by_name)
                self.assertEqual(by_name[build_release.REINSTALL_GUARD].mode, 0o644)
                self.assertEqual(
                    tf.extractfile(build_release.REINSTALL_GUARD).read(),
                    (build_release.DEFAULT_REINSTALL_INSTRUCTIONS + "\n").encode("utf-8"),
                )
                self.assertFalse(any(
                    name.startswith(("system/", "pages/", "packages/", "config/", "state/"))
                    for name in by_name
                ))

            parser = build_release.build_parser()
            argv = [str(t / "unused"), "--url-base", "https://example.invalid/rel"]
            self.assertIs(parser.parse_args(argv).requires_reinstall, True)
            self.assertIs(parser.parse_args(argv + ["--allow-self-update"]).requires_reinstall, False)
            self.assertIs(parser.parse_args(argv + ["--requires-reinstall"]).requires_reinstall, True)

            for bad in ("", "line one\nline two", "x" * 4097):
                with self.subTest(bad=bad[:20]):
                    with self.assertRaises(build_release.ReleaseError):
                        build_release.build_release(
                            t / "bad", "https://example.invalid/rel",
                            reinstall_instructions=bad, repo_root=repo,
                        )
            with self.assertRaisesRegex(build_release.ReleaseError, "require requires_reinstall"):
                build_release.build_release(
                    t / "contradictory", "https://example.invalid/rel",
                    requires_reinstall=False, reinstall_instructions="Use the installer",
                    repo_root=repo,
                )

    def test_include_deps_and_bad_elf(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            repo = t / "repo"
            self._make_fake_repo(repo, with_version=True, with_deps=True)
            _, archive, _, _ = build_release.build_release(
                t / "out",
                "https://example.invalid/rel",
                include_deps=True,
                repo_root=repo,
            )
            with tarfile.open(archive, "r:gz") as tf:
                by_name = {m.name: m for m in tf.getmembers()}
                self.assertIn("bin/curl", by_name)
                self.assertIn("bin/jq", by_name)
                self.assertIn("etc/ca-bundle.crt", by_name)
                self.assertEqual(by_name["bin/curl"].mode, 0o755)
                self.assertEqual(by_name["bin/jq"].mode, 0o755)
                self.assertEqual(by_name["etc/ca-bundle.crt"].mode, 0o644)

            (repo / "deps" / "bin" / "curl").write_bytes(make_synthetic_elf32_arm(arch=14))
            with self.assertRaisesRegex(build_release.ReleaseError, "Tag_CPU_arch"):
                build_release.build_release(
                    t / "out_bad",
                    "https://example.invalid/rel",
                    include_deps=True,
                    repo_root=repo,
                )

    def test_rejects_bad_url_version_and_daemon_syntax(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            repo = t / "repo"
            self._make_fake_repo(repo, with_version=True)
            for bad_url in (
                "http://example.invalid/rel",
                "https://",
                "https://example.invalid/a b",
                "https://example.invalid/a\nb",
            ):
                with self.subTest(bad_url=bad_url):
                    with self.assertRaises(build_release.ReleaseError):
                        build_release.build_release(t / "out", bad_url, repo_root=repo)
            for bad_ver in (
                "1.0", "v0.2.0", "0.2.0-rc1", "",
                "01.2.3", "1.02.3", "1.2.03",
                "2147483648.0.0", "9999999999.0.0", "1.2.2147483648",
                "１.２.３",
            ):
                with self.subTest(bad_ver=bad_ver):
                    with self.assertRaises(build_release.ReleaseError):
                        build_release.build_release(
                            t / "out", "https://example.invalid/rel",
                            version=bad_ver, repo_root=repo,
                        )
            self.assertEqual(
                build_release.validate_version("2147483647.0.0"),
                "2147483647.0.0",
            )
            (repo / "daemon" / "nactopusd.sh").write_text("#!/bin/sh\nif then fi\n", encoding="utf-8")
            with self.assertRaisesRegex(build_release.ReleaseError, "sh -n"):
                build_release.build_release(
                    t / "out_syntax", "https://example.invalid/rel", repo_root=repo,
                )
            self.assertFalse((t / "out_syntax" / "nactopus-update-0.3.1.tar.gz").exists())

    @unittest.skipUnless(shutil.which("openssl"), "openssl not available")
    def test_sign_key(self):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            repo = t / "repo"
            self._make_fake_repo(repo, with_version=True)
            key = t / "key.pem"
            pub = t / "pub.pem"
            subprocess.run(
                ["openssl", "genrsa", "-out", str(key), "2048"],
                check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            )
            subprocess.run(
                ["openssl", "rsa", "-in", str(key), "-pubout", "-out", str(pub)],
                check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            )
            _, _, manifest_path, sig_path = build_release.build_release(
                t / "out",
                "https://example.invalid/rel",
                sign_key=key,
                repo_root=repo,
            )
            self.assertIsNotNone(sig_path)
            self.assertTrue(sig_path.is_file())
            self.assertEqual(sig_path.name, "nactopus-release.json.sig")
            verify = subprocess.run(
                ["openssl", "dgst", "-sha256", "-verify", str(pub),
                 "-signature", str(sig_path), str(manifest_path)],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            )
            self.assertEqual(verify.returncode, 0, verify.stderr.decode("utf-8", "replace"))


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

    def make_ephemeral_key(self):
        if getattr(self, "_ephemeral_key", None) is not None:
            return self._ephemeral_key, self._ephemeral_pub
        key = self.tmp / "ephemeral.pem"
        pub = self.tmp / "ephemeral.pub"
        subprocess.run(["openssl", "genrsa", "-out", str(key), "2048"],
                       check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        subprocess.run(["openssl", "rsa", "-in", str(key), "-pubout", "-out", str(pub)],
                       check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self._ephemeral_key, self._ephemeral_pub = key, pub
        return key, pub

    def pin_official(self):
        key, pub = self.make_ephemeral_key()
        keys = self.root / "etc/keys"
        keys.mkdir(parents=True, exist_ok=True)
        shutil.copy2(pub, keys / "official.pub")
        return key, pub

    def sign_catalog(self, src, dst):
        key, _ = self.make_ephemeral_key()
        subprocess.run(["openssl", "dgst", "-sha256", "-sign", str(key),
                        "-out", str(dst), str(src)],
                       check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def write_curl_mock(self, cases):
        # Mirrors curl's -D/-w handling and returns a real HTTP 404 for missing
        # assets (with exit 22 only when -f is used, as curl does).
        body = """set +e
out=""; url=""; hdr=""; wout=""; fail=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift 2 ;;
        -D) hdr=$2; shift 2 ;;
        -w) wout=$2; shift 2 ;;
        --max-filesize|--connect-timeout|--max-time|--proto|--proto-redir|--cacert|--max-redirs) shift 2 ;;
        https://*) url=$1; shift ;;
        -*f*) fail=1; shift ;;
        *) shift ;;
    esac
done
[ -n "$out" ] && [ -n "$url" ] || exit 1
status=404; src=""
case "$url" in
""" + cases + """
esac
if [ -n "$src" ] && [ -f "$src" ]; then status=200; fi
if [ -n "$hdr" ]; then printf 'HTTP/1.1 %s X\r\n\r\n' "$status" > "$hdr"; fi
if [ -n "$wout" ]; then printf '%s' "$status"; fi
if [ "$status" = 200 ]; then cp "$src" "$out"; exit 0; fi
[ "$fail" = 1 ] && exit 22
exit 0
"""
        self.script(self.root / "bin/curl", body)

    def test_package_lifecycle(self):
        pkg = self.tmp / "pkg"
        create_valid_pkg(pkg)
        index = self.tmp / "index.json"
        index.write_text('{"schema_version":1,"packages":[]}')
        subprocess.run([sys.executable, ROOT / "tools/pack_pkg.py", pkg, self.tmp / "pkg.tar.gz",
                        "--update-index", index, "--url", "https://mock.invalid/pkg.tar.gz"],
                       check=True, stdout=subprocess.PIPE)
        self.pin_official()
        self.sign_catalog(index, self.tmp / "index.json.sig")
        self.write_curl_mock("""
    https://mock.invalid/index.json) src="$FIXTURES/index.json" ;;
    https://mock.invalid/index.json.sig) src="$FIXTURES/index.json.sig" ;;
    https://mock.invalid/publisher.pub) src="$FIXTURES/ephemeral.pub" ;;
    https://mock.invalid/pkg.tar.gz) src="$FIXTURES/pkg.tar.gz" ;;
""")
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
        shutil.copy2(ROOT / "VERSION", repo / "VERSION")
        archive = self.tmp / "bundle.tar.gz"
        (self.tmp / deploy.STOCK_NAME).write_text(make_stock_page())
        modes = {"bin/curl": 0o755, "bin/jq": 0o755, "etc/ca-bundle.crt": 0o644,
                 "etc/sources.json": 0o644, "VERSION": 0o644}
        with mock.patch.object(deploy, "load_make_pages") as pages:
            pages.return_value.make.return_value = ({"test.qml": b"test"}, "test.qml\n", [])
            with self.assertRaisesRegex(deploy.DeployError, "Missing runtime deps"):
                deploy.build_bundle(self.tmp, archive, repo_root=repo)
            files, _ = deploy.bundle_files(self.tmp, repo_root=repo, allow_no_deps=True)
            self.assertNotIn("bin/jq", files)
            self.assertIn("etc/sources.json", files)
            self.assertIn("VERSION", files)
            # repo/index.json is optional in bundle_files
            (repo / "repo" / "index.json").unlink()
            files_no_idx, _ = deploy.bundle_files(self.tmp, repo_root=repo, allow_no_deps=True)
            self.assertNotIn("repo/index.json", files_no_idx)
            shutil.copy2(ROOT / "repo" / "index.json", repo / "repo" / "index.json")
            for rel in ("bin/curl", "bin/jq", "etc/ca-bundle.crt"):
                dep = repo / "deps" / rel
                dep.parent.mkdir(parents=True, exist_ok=True)
                dep.write_bytes(make_synthetic_elf32_arm() if rel.startswith("bin/") else b"test CA")
            curl = repo / "deps/bin/curl"
            curl.write_bytes(make_synthetic_elf32_arm(arch=14))
            with self.assertRaisesRegex(deploy.DeployError, "Tag_CPU_arch"):
                deploy.build_bundle(self.tmp, archive, repo_root=repo)
            curl.write_bytes(make_synthetic_elf32_arm())
            jq = repo / "deps/bin/jq"
            jq.write_bytes(make_synthetic_elf32_arm() + b"cannot get entropy for arc4random")
            with self.assertRaisesRegex(deploy.DeployError, "Invalid bin/jq"):
                deploy.build_bundle(self.tmp, archive, repo_root=repo)
            jq.write_bytes(make_synthetic_elf32_arm())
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
        self.assertEqual((dest / "VERSION").stat().st_mode & 0o777, 0o644)
        self.assertTrue((dest / "etc/sources.json").is_file())
        self.assertFalse((dest / "backups").exists())
        self.assertFalse((dest / "cache").exists())
        self.assertFalse((dest / "cache/sources/official.json").exists())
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
        self.pin_official()
        self.sign_catalog(index, self.tmp / "index.json.sig")
        self.write_curl_mock("""
    https://mock.invalid/index.json) src="$FIXTURES/index.json" ;;
    https://mock.invalid/index.json.sig) src="$FIXTURES/index.json.sig" ;;
    https://mock.invalid/publisher.pub) src="$FIXTURES/ephemeral.pub" ;;
    https://mock.invalid/my_tweak-1.0.0.tar.gz) src="$FIXTURES/my_tweak-1.0.0.tar.gz" ;;
""")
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
        self.pin_official()
        self.sign_catalog(official_idx, self.tmp / "official-index.json.sig")
        self.sign_catalog(repo_dir / "index.json", repo_dir / "index.json.sig")
        self.write_curl_mock("""
    https://mock.invalid/index.json) src="$FIXTURES/official-index.json" ;;
    https://mock.invalid/index.json.sig) src="$FIXTURES/official-index.json.sig" ;;
    https://mock.invalid/publisher.pub) src="$FIXTURES/ephemeral.pub" ;;
    https://community.example/repo/index.json) src="$REPO_DIR/index.json" ;;
    https://community.example/repo/index.json.sig) src="$REPO_DIR/index.json.sig" ;;
    https://community.example/repo/publisher.pub) src="$FIXTURES/ephemeral.pub" ;;
    https://community.example/repo/packages/*) src="$REPO_DIR/packages/${url##*/}" ;;
""")
        self.env["OFFICIAL_IDX"] = str(official_idx)
        self.env["REPO_DIR"] = str(repo_dir)
        self.env["FIXTURES"] = str(self.tmp)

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

    def test_deploy_setup_cli(self):
        stock = self.tmp / "stock"
        host = "192.168.4.99"
        argv = ["setup", "--host", host, "--user", "tester", "--tile", "tab",
                "--stock-dir", str(stock), "--reboot"]
        args = deploy.build_parser().parse_args(argv + ["--allow-no-deps"])
        self.assertEqual((args.command, args.host, args.user, args.tile, args.stock_dir),
                         ("setup", host, "tester", "tab", str(stock)))
        self.assertTrue(args.reboot and args.allow_no_deps)

        calls = mock.Mock()
        calls.deps.return_value = calls.install.return_value = 0
        data = make_stock_page().encode()
        with mock.patch.object(deploy, "ROOT", self.tmp), \
                mock.patch.object(deploy, "load_tool", return_value=fetch_deps), \
                mock.patch.object(fetch_deps, "main", calls.deps), \
                mock.patch.object(deploy, "fetch_stock", calls.stock), \
                mock.patch.object(deploy, "cmd_install", calls.install), \
                mock.patch.object(deploy, "STOCK_MD5", hashlib.md5(data).hexdigest()):
            self.assertEqual(deploy.main(argv), 0)
            self.assertEqual(calls.mock_calls, [
                mock.call.deps([]), mock.call.stock(str(stock), host, user="tester"),
                mock.call.install(deploy.build_parser().parse_args(argv), host)])

            for rel in ("bin/curl", "bin/jq", "etc/ca-bundle.crt"):
                path = self.tmp / "deps" / rel
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(make_synthetic_elf32_arm() if rel.startswith("bin/") else b"CA")
            page = stock / deploy.STOCK_PLACE
            page.parent.mkdir(parents=True)
            page.write_bytes(data)
            calls.reset_mock()
            self.assertEqual(deploy.main(argv), 0)
            self.assertEqual(calls.mock_calls, [mock.call.install(mock.ANY, host)])

            calls.reset_mock()
            direct = stock / deploy.STOCK_NAME
            direct.write_bytes(b"wrong")
            self.assertNotEqual(deploy.main(argv), 0)
            self.assertEqual(calls.mock_calls, [])
            self.assertEqual(direct.read_bytes(), b"wrong")

            direct.write_bytes(data)
            (self.tmp / "deps/bin/jq").write_bytes(b"invalid")
            calls.deps.return_value = 1
            self.assertNotEqual(deploy.main(argv), 0)
            self.assertEqual(calls.mock_calls, [mock.call.deps([])])
            calls.reset_mock()
            self.assertEqual(deploy.main(argv + ["--allow-no-deps"]), 0)
            self.assertEqual(calls.mock_calls, [mock.call.install(args, host)])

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

    def test_deploy_diag_cli(self):
        fake = mock.Mock(returncode=0, stdout=b"diag ok\n", stderr=b"")
        with mock.patch.object(deploy.subprocess, "run", return_value=fake) as run:
            self.assertEqual(deploy.main(["diag"]), 0)
            cmd = run.call_args.args[0][-1]
            self.assertIn("df -h /opt /tmp", cmd)
            self.assertIn("du -sh /opt/nactopus/* /tmp/nactopus/*", cmd)
            self.assertIn("cat /opt/nactopus/VERSION", cmd)
            self.assertIn("cat /tmp/nactopus/state.json", cmd)
            self.assertIn("sh /opt/nactopus/system/nactopus-rescue.sh status", cmd)
            self.assertIn("-u nactopus-rescue.service -u nactopus-rescue-watch.service "
                          "-u nactopus-overlay.service -u nactopusd.service -u nactopus-guard.service -n 100", cmd)
        with mock.patch.object(deploy.subprocess, "run", return_value=fake) as run:
            self.assertEqual(deploy.main(["diag", "--lines", "42"]), 0)
            self.assertIn("-n 42", run.call_args.args[0][-1])
        with mock.patch.object(deploy.subprocess, "run", return_value=fake) as run:
            self.assertNotEqual(deploy.main(["diag", "--lines", "0"]), 0)
            run.assert_not_called()

    def test_reinstall_required_self_update_preserves_entire_installation(self):
        rel_out = self.tmp / "reinstall-release"
        key, pub = self.make_ephemeral_key()
        manifest, archive, manifest_path, sig_path = build_release.build_release(
            rel_out,
            "https://mock.invalid/releases/v0.2.1",
            version="0.2.1",
            changelog="Generated page and overlay fixes require a full reinstall",
            repo_root=ROOT,
            sign_key=key,
        )
        self.assertIs(manifest["requires_reinstall"], True)
        self.assertTrue(archive.is_file())
        self.assertTrue(sig_path.is_file())

        shutil.copytree(ROOT / "daemon", self.root / "daemon")
        (self.root / "ui").mkdir(parents=True)
        (self.root / "ui" / "NactopusApp.qml").write_text("old UI sentinel\n", encoding="utf-8")
        (self.root / "etc").mkdir()
        shutil.copy2(ROOT / "etc" / "nactopus.conf", self.root / "etc" / "nactopus.conf")
        shutil.copy2(ROOT / "etc" / "sources.json", self.root / "etc" / "sources.json")
        # Manager self-update fails closed without a provisioned pin, so the
        # reinstall-refusal path is exercised behind a real signed manifest.
        shutil.copy2(pub, self.root / "etc" / "self-update.pub")
        (self.root / "packages" / "demo").mkdir(parents=True)
        (self.root / "packages" / "demo" / "manifest.json").write_text(
            "package sentinel\n", encoding="utf-8"
        )
        (self.root / "config").mkdir()
        (self.root / "config" / "demo.json").write_text("configuration sentinel\n", encoding="utf-8")
        (self.root / "state").mkdir()
        (self.root / "state" / "sentinel").write_text("state sentinel\n", encoding="utf-8")
        (self.root / "system").mkdir()
        (self.root / "system" / "overlay.sh").write_text("overlay sentinel\n", encoding="utf-8")
        (self.root / "pages").mkdir()
        (self.root / "pages" / "pages.txt").write_text("pages sentinel\n", encoding="utf-8")
        (self.root / "VERSION").write_text("0.2.0\n", encoding="utf-8")
        self.root.chmod(0o755)
        (self.root / "packages").chmod(0o755)
        (self.root / "config").chmod(0o700)
        (self.root / "state").chmod(0o700)
        stock = self.tmp / "stock" / "INTERNET_0006SkinLogic.qml"
        stock.parent.mkdir()
        stock.write_text("stock sentinel\n", encoding="utf-8")

        curl_log = self.tmp / "reinstall-curl.log"
        self.script(self.root / "bin" / "curl", """
url=""
out=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift 2 ;;
        https://*) url=$1; shift ;;
        *) shift ;;
    esac
done
[ -n "$out" ] && [ -n "$url" ] || exit 2
if [ -n "${CURL_LOG:-}" ]; then printf '%s\\n' "$url" >> "$CURL_LOG"; fi
case "$url" in
    https://mock.invalid/releases/v0.2.1/nactopus-release.json)
        cp "$REL_OUT/nactopus-release.json" "$out" ;;
    https://mock.invalid/releases/v0.2.1/nactopus-release.json.sig)
        cp "$REL_OUT/nactopus-release.json.sig" "$out" ;;
    https://mock.invalid/releases/v0.2.1/nactopus-update-0.2.1.tar.gz)
        cp "$REL_OUT/nactopus-update-0.2.1.tar.gz" "$out" ;;
    *) exit 22 ;;
esac """)

        env = dict(self.env)
        env["REL_OUT"] = str(rel_out)
        env["CURL_LOG"] = str(curl_log)
        env["NACTOPUS_SELF_UPDATE_URL"] = "https://mock.invalid/releases/v0.2.1/nactopus-release.json"
        env.pop("NACTOPUS_VERSION", None)

        def engine(*args):
            return subprocess.run(
                ["sh", self.root / "daemon" / "nactopus-pkg.sh", *args],
                env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30,
            )

        def persistent_tree():
            snapshot = {}
            for path in (self.root, *sorted(self.root.rglob("*"))):
                rel = "." if path == self.root else path.relative_to(self.root).as_posix()
                mode = path.lstat().st_mode & 0o7777
                if path.is_symlink():
                    snapshot[rel] = ("symlink", mode, os.readlink(path))
                elif path.is_dir():
                    snapshot[rel] = ("directory", mode)
                elif path.is_file():
                    snapshot[rel] = ("file", mode, path.read_bytes())
                else:
                    snapshot[rel] = ("other", mode)
            snapshot["<stock>"] = ("file", stock.lstat().st_mode & 0o7777, stock.read_bytes())
            return snapshot

        before = persistent_tree()
        checked = engine("check-self-update")
        self.assertEqual(checked.returncode, 0, checked.stderr.decode("utf-8", "replace"))
        checked_json = json.loads(checked.stdout)
        self.assertIs(checked_json["available"], False)
        self.assertIs(checked_json["requires_reinstall"], True)
        self.assertEqual(checked_json["current_version"], "0.2.0")
        self.assertEqual(checked_json["version"], "0.2.1")
        self.assertIn("Reinstall required", checked_json["error"])
        self.assertEqual(persistent_tree(), before)

        curl_log.write_text("", encoding="utf-8")
        refused = engine("self-update")
        self.assertNotEqual(refused.returncode, 0)
        error = refused.stderr.decode("utf-8", "replace")
        self.assertIn("Reinstall required for Nactopus 0.2.1", error)
        self.assertIn("no installation files were changed", error)
        requests = curl_log.read_text(encoding="utf-8")
        self.assertIn("nactopus-release.json", requests)
        self.assertNotIn("nactopus-update-0.2.1.tar.gz", requests)
        self.assertEqual(persistent_tree(), before)

        # Model a legacy 0.2.0 client, which ignores the new manifest fields but
        # rejects the guard with its existing archive allowlist before any swap.
        legacy_manifest = dict(manifest)
        legacy_manifest.pop("requires_reinstall")
        legacy_manifest.pop("reinstall_instructions")
        manifest_path.write_text(json.dumps(legacy_manifest, indent=2) + "\n", encoding="utf-8")
        self.sign_catalog(manifest_path, sig_path)
        curl_log.write_text("", encoding="utf-8")
        legacy_refused = engine("self-update")
        self.assertNotEqual(legacy_refused.returncode, 0)
        legacy_error = legacy_refused.stderr.decode("utf-8", "replace")
        self.assertIn("Disallowed self-update archive entry: REINSTALL_REQUIRED.txt", legacy_error)
        self.assertIn(
            "nactopus-update-0.2.1.tar.gz",
            curl_log.read_text(encoding="utf-8"),
        )
        self.assertEqual(persistent_tree(), before)

    def test_build_release_and_self_update_roundtrip(self):
        rel_out = self.tmp / "release"
        key, pub = self.make_ephemeral_key()
        manifest, archive, manifest_path, sig_path = build_release.build_release(
            rel_out,
            "https://mock.invalid/releases/v0.3.0",
            version="0.3.0",
            changelog="End-to-end self-update integration test",
            repo_root=ROOT,
            requires_reinstall=False,
            sign_key=key,
        )
        self.assertEqual(manifest["version"], "0.3.0")
        self.assertTrue(archive.is_file())
        self.assertTrue(manifest_path.is_file())
        self.assertTrue(sig_path.is_file())

        # Populate an installed v0.2.0 NAC tree with sentinels that must remain untouched
        shutil.copytree(ROOT / "ui", self.root / "ui")
        shutil.copytree(ROOT / "daemon", self.root / "daemon")
        (self.root / "etc").mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT / "etc" / "nactopus.conf", self.root / "etc" / "nactopus.conf")
        shutil.copy2(ROOT / "etc" / "sources.json", self.root / "etc" / "sources.json")
        # Signed explicit allow-self-update release: provision the manager pin
        # so check-self-update/self-update can verify the detached signature.
        shutil.copy2(pub, self.root / "etc" / "self-update.pub")
        (self.root / "VERSION").write_text("0.2.0\n", encoding="utf-8")
        (self.root / "system").mkdir(parents=True, exist_ok=True)
        (self.root / "system" / "nactopus-rescue.sh").write_text("#!/bin/sh\n# rescue sentinel\n", encoding="utf-8")
        (self.root / "pages").mkdir(parents=True, exist_ok=True)
        (self.root / "pages" / "pages.txt").write_text("sentinel-pages\n", encoding="utf-8")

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
    https://mock.invalid/releases/v0.3.0/nactopus-release.json)
        cp "$REL_OUT/nactopus-release.json" "$out" ;;
    https://mock.invalid/releases/v0.3.0/nactopus-release.json.sig)
        cp "$REL_OUT/nactopus-release.json.sig" "$out" ;;
    https://mock.invalid/releases/v0.3.0/nactopus-update-0.3.0.tar.gz)
        cp "$REL_OUT/nactopus-update-0.3.0.tar.gz" "$out" ;;
    *) exit 22 ;;
esac """)

        env = dict(self.env)
        env["REL_OUT"] = str(rel_out)
        env["NACTOPUS_SELF_UPDATE_URL"] = "https://mock.invalid/releases/v0.3.0/nactopus-release.json"
        env.pop("NACTOPUS_VERSION", None)

        def engine(*args):
            return subprocess.check_output(
                ["sh", self.root / "daemon/nactopus-pkg.sh", *args],
                env=env, timeout=30,
            )

        checked = json.loads(engine("check-self-update"))
        self.assertTrue(checked["available"])
        self.assertEqual(checked["current_version"], "0.2.0")
        self.assertEqual(checked["version"], "0.3.0")

        applied = json.loads(engine("self-update"))
        self.assertTrue(applied["ok"])
        self.assertEqual(applied["applied_version"], "0.3.0")
        self.assertEqual((self.root / "VERSION").read_text(encoding="utf-8").strip(), "0.3.0")
        self.assertTrue((self.root / "ui" / "NactopusApp.qml").is_file())
        self.assertTrue((self.root / "ui" / "UpdateNotifier.qml").is_file())
        self.assertTrue((self.root / "daemon" / "nactopusd.sh").stat().st_mode & 0o111)
        self.assertTrue((self.root / "daemon" / "nactopus-pkg.sh").stat().st_mode & 0o111)
        self.assertEqual(
            (self.root / "system" / "nactopus-rescue.sh").read_text(encoding="utf-8"),
            "#!/bin/sh\n# rescue sentinel\n",
        )
        self.assertEqual((self.root / "pages" / "pages.txt").read_text(encoding="utf-8"), "sentinel-pages\n")
        # Minimal NAND invariants
        self.assertFalse((self.root / "backups").exists())
        self.assertFalse((self.root / "cache").exists())
        self.assertEqual(list(self.root.rglob("*.log")), [])


if __name__ == "__main__":
    unittest.main()
