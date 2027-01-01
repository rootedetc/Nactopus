#!/usr/bin/env python3
"""Launcher row tests: generated Applications page, MyApps.qml and AppHost.qml.

Covers the Launcher contract in docs/FIRST_RELEASE.md:
- tools/make_pages.py adds My Apps beside Nactopus in connectivity, vehicle and
  tab placements while preserving stock lines, checksum gating and existing tabs.
- ui/MyApps.qml is the single shared model from installed snapshot rows and only
  lists enabled, compatible, healthy app packages with validated local entrypoints.
- ui/AppHost.qml loads one content-addressed RAM mirror, supplies a frozen
  settings copy and handles closeRequested()/load errors. Generation URLs cover
  relative imports; lease requests use a dedicated channel.
Host tests simulate the QML JavaScript logic in Node; real target Qt rendering,
cache behavior and on-device HMI evidence remain emulator/release gates.
"""
import difflib
import hashlib
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

import make_pages

FIXTURE = json.loads((ROOT / "tests" / "fixtures" / "first-release.json").read_text(encoding="utf-8"))
MYAPPS_PATH = ROOT / "ui" / "MyApps.qml"
APPHOST_PATH = ROOT / "ui" / "AppHost.qml"
NODE = shutil.which("node")

MYAPPS_START = "// ==================== Model & lifecycle ===================="
MYAPPS_END = "// ==================== UI ===================="
APPHOST_START = "// ==================== Validation & settings ===================="
APPHOST_END = "// ==================== UI ===================="


def make_stock_page():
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


def make_tabview_stock_page(trailing_comma=False):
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


def qml_tokens(text):
    return [value for _, value, _, _ in make_pages._scan_qml_tokens(text)]


def assert_balanced(testcase, text, label="qml"):
    tokens = qml_tokens(text)
    testcase.assertEqual(tokens.count("{"), tokens.count("}"), label + ": unbalanced braces")
    testcase.assertEqual(tokens.count("["), tokens.count("]"), label + ": unbalanced brackets")
    testcase.assertEqual(tokens.count("("), tokens.count(")"), label + ": unbalanced parens")


def extract_block(path, start_marker, end_marker):
    text = path.read_text(encoding="utf-8")
    start = text.index(start_marker)
    end = text.index(end_marker, start)
    return text[start:end]


def run_node(script):
    if NODE is None:
        raise AssertionError("node is required for Launcher behavioral tests")
    done = subprocess.run(
        [NODE, "-"],
        input=script.encode("utf-8"),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=30,
    )
    if done.returncode != 0:
        raise AssertionError(
            "node scenario failed:\n" + done.stderr.decode("utf-8", "replace")
        )
    return json.loads(done.stdout.decode("utf-8"))


def myapps_node(body):
    block = extract_block(MYAPPS_PATH, MYAPPS_START, MYAPPS_END)
    script = (
        "const vm = require('vm');\n"
        "const focus = { count: 0 };\n"
        "const ctx = {\n"
        "  myApps: null,\n"
        "  appList: { forceActiveFocus: function() { focus.count++; } }\n"
        "};\n"
        "vm.createContext(ctx);\n"
        "ctx.myApps = ctx;\n"
        "ctx.shown = true;\n"
        "ctx.snapshot = null;\n"
        "ctx.polledSnapshot = null;\n"
        "ctx.hasSnapshot = false;\n"
        "ctx.sourceSnapshot = null;\n"
        "ctx.installedRoot = '/opt/nactopus/packages';\n"
        "ctx.statusMessage = '';\n"
        "ctx.stateError = '';\n"
        "ctx.selectedKey = '';\n"
        "ctx.activeApp = null;\n"
        "ctx.appsModel = [];\n"
        "ctx.pollSeq = 0;\n"
        "vm.runInContext(" + json.dumps(block) + ", ctx);\n"
        "function setSnapshot(s) {\n"
        "  ctx.snapshot = s;\n"
        "  ctx.hasSnapshot = s !== null && s !== undefined;\n"
        "  ctx.sourceSnapshot = ctx.hasSnapshot ? s : ctx.polledSnapshot;\n"
        "  ctx.refreshModel();\n"
        "}\n"
        "function syncPolled() {\n"
        "  ctx.sourceSnapshot = ctx.hasSnapshot ? ctx.snapshot : ctx.polledSnapshot;\n"
        "  ctx.refreshModel();\n"
        "}\n"
        "const result = (function() {\n" + body + "\n})();\n"
        "process.stdout.write(JSON.stringify(result));\n"
    )
    return run_node(script)


def apphost_node(body):
    block = extract_block(APPHOST_PATH, APPHOST_START, APPHOST_END)
    script = (
        "const vm = require('vm');\n"
        "const emitted = [];\n"
        "const requests = [];\n"
        "const deferTimer = {\n"
        "  restartCount: 0, stopCount: 0,\n"
        "  restart: function() { this.restartCount++; },\n"
        "  stop: function() { this.stopCount++; }\n"
        "};\n"
        "function FakeXHR() {\n"
        "  this.readyState = 0; this.status = 0; this.responseText = '';\n"
        "  this.method = ''; this.url = ''; this.body = ''; requests.push(this);\n"
        "}\n"
        "FakeXHR.DONE = 4;\n"
        "FakeXHR.prototype.open = function(method, url) { this.method = method; this.url = url; };\n"
        "FakeXHR.prototype.send = function(body) { this.body = body || ''; };\n"
        "const ctx = {\n"
        "  host: null,\n"
        "  settings: {},\n"
        "  active: false,\n"
        "  failed: false,\n"
        "  errorMessage: '',\n"
        "  installedRoot: '/opt/nactopus/packages',\n"
        "  runtimeRoot: '/tmp/nactopus',\n"
        "  packageId: '',\n"
        "  entrypoint: '',\n"
        "  entrypointUrl: '',\n"
        "  launchToken: '',\n"
        "  launchGeneration: '',\n"
        "  pendingGeneration: '',\n"
        "  pendingLaunchToken: '',\n"
        "  deferTimer: deferTimer,\n"
        "  launchSequence: 0,\n"
        "  launchPollSequence: 0,\n"
        "  launchPollInFlight: false,\n"
        "  launchRequestUrl: 'file:///tmp/nactopus/launch-req',\n"
        "  state: 'idle',\n"
        "  XMLHttpRequest: FakeXHR,\n"
        "  Date: { now: function() { return 1700000000000; } },\n"
        "  Math: { random: function() { return 0.123456; } },\n"
        "  loadFailed: function(message) { emitted.push(String(message)); }\n"
        "};\n"
        "vm.createContext(ctx);\n"
        "ctx.host = ctx;\n"
        "vm.runInContext(" + json.dumps(block) + ", ctx);\n"
        "const result = (function() {\n" + body + "\n})();\n"
        "const sent = requests.map(function(r) { return { method: r.method, url: r.url, body: r.body }; });\n"
        "process.stdout.write(JSON.stringify({ result: result, emitted: emitted, requests: sent }));\n"
    )
    return run_node(script)


class TestQmlContracts(unittest.TestCase):
    def test_myapps_and_apphost_static_rules(self):
        for path in (MYAPPS_PATH, APPHOST_PATH):
            self.assertTrue(path.is_file(), f"missing {path}")
            src = path.read_text(encoding="utf-8")
            self.assertRegex(src, r"(?m)^import QtQuick 2\.0$")
            self.assertRegex(src, r"(?m)^import UiKit 1\.0$")
            self.assertIn("trusted code", src)
            self.assertIn("Theme.ambiance", src)
            self.assertNotIn("http://", src)
            self.assertNotIn("https://", src)
            self.assertNotIn(".includes(", src)
            self.assertNotIn(".startsWith(", src)
            self.assertNotIn(".endsWith(", src)
            self.assertNotIn("Object.assign", src)
            self.assertNotRegex(src, r"\b(?:let|const)\s+")
            self.assertNotIn("=>", src)
            self.assertNotIn("`", src)
            self.assertNotIn("radius:", src)
            self.assertNotIn("/tmp/nactopus/broken", src)
            assert_balanced(self, src, path.name)

    def test_myapps_interface_and_lifecycle_contract(self):
        src = MYAPPS_PATH.read_text(encoding="utf-8")
        for token in (
            "property var snapshot: null",
            "property bool embedded: false",
            "property string installedRoot: \"/opt/nactopus/packages\"",
            "signal closeRequested()",
            MYAPPS_START,
            "function idValid(id)",
            "function entrypointValid(path)",
            "function resolveEntrypoint(root, id, path)",
            "function isLaunchableRow(row, snap, root)",
            "function buildModel(snap, root)",
            "String(row.sha256 || \"\")",
            "row.enabled !== true",
            "row.quarantined === true",
            "row.healthy === false",
            "row.compatible === false",
            "row.launchable !== true",
            "row.category !== \"app\"",
            "deviceCompatible(row, snap)",
            "payload",
            ".qml",
            "function refreshModel()",
            "function launchRow(row)",
            "function closeApp()",
            "function handleLoadFailed(message)",
            "function acceptState(parsed)",
            "function pollState()",
            "XMLHttpRequest.DONE",
            "\"GET\", \"file:///tmp/nactopus/state.json\"",
            "onPolledSnapshotChanged: refreshModel()",
            "isBusyFor(snap, activeApp.id)",
            "AppHost {",
            "active: myApps.activeApp !== null",
            "onCloseRequested: myApps.closeApp()",
            "onLoadFailed: myApps.handleLoadFailed(message)",
            "forceActiveFocus()",
            "No apps to launch",
            "Arbitrary QML is trusted code",
        ):
            self.assertIn(token, src, f"MyApps.qml missing {token!r}")

    def test_apphost_interface_and_error_contract(self):
        src = APPHOST_PATH.read_text(encoding="utf-8")
        for token in (
            "property bool active: false",
            "property string installedRoot: \"/opt/nactopus/packages\"",
            "property string runtimeRoot: \"/tmp/nactopus\"",
            "property string packageId: \"\"",
            "property string packageName: \"\"",
            "property string entrypoint: \"\"",
            "property var settings: ({})",
            "property string launchToken: \"\"",
            "property string launchGeneration: \"\"",
            "property string pendingGeneration: \"\"",
            "property string pendingLaunchToken: \"\"",
            "readonly property string entrypointUrl: resolveEntrypoint(installedRoot, packageId, entrypoint)",
            "readonly property string loaderUrl: loaderUrlFor(runtimeRoot, packageId, entrypoint, launchGeneration)",
            "readonly property string launchRequestUrl: launchRequestUrlFor(runtimeRoot)",
            "signal closeRequested()",
            "signal loadFailed(string message)",
            "function resolveEntrypoint(root, id, path)",
            "function loaderUrlFor(root, id, path, generation)",
            "function launchResultUrlFor(root, token, poll)",
            "function sendLaunchAction(action, token)",
            "function acceptLaunchResult(parsed, token)",
            "function cancelPendingGeneration()",
            "function commitPendingGeneration()",
            "function pollLaunchResult()",
            "function newLoadToken()",
            "function resetLoadState()",
            "function settingsCopy()",
            "function attachSettings(item)",
            "Object.freeze",
            "try { item.settings = copy } catch (e) {}",
            "Loader {",
            "id: appLoader",
            "id: deferTimer",
            "onTriggered: host.commitPendingGeneration()",
            "active: host.active && !host.failed && host.loaderUrl !== \"\"",
            "source: host.loaderUrl",
            "status === Loader.Error && host.active && !host.failed",
            "Component.onCompleted: if (active) loadTimer.restart()",
            "target: appLoader.item",
            "ignoreUnknownSignals: true",
            "onCloseRequested: host.closeRequested()",
            "App could not open",
            "host.errorMessage",
            "LabelButton {",
            "text: \"Back\"",
            "onClicked: host.closeRequested()",
            "item.forceActiveFocus()",
        ):
            self.assertIn(token, src, f"AppHost.qml missing {token!r}")
        self.assertNotIn("?nactopus_launch=", src)
        self.assertNotIn("Qt.callLater(", src)
        self.assertNotIn("launchGeneration = data.generation", src)
        self.assertIn("pendingGeneration = data.generation", src)
        self.assertIn("onLoaded: if (item && host.active && !host.failed && host.state === \"loading\"", src)
        self.assertIn("token !== launchToken", src)
        self.assertIn("cancelPendingGeneration()", src)
        self.assertIn('"file://" + root + "/launch-req"', src)
        self.assertIn("host.state === \"preparing\"", src)
        self.assertIn("data.url !== expected", src)


class TestGeneratedPages(unittest.TestCase):
    def test_all_tiles_add_myapps_beside_nactopus_and_preserve_stock(self):
        cases = (
            (make_stock_page(), "connectivity"),
            (make_stock_page(), "vehicle"),
            (make_tabview_stock_page(trailing_comma=False), "tab"),
            (make_tabview_stock_page(trailing_comma=True), "tab"),
        )
        for stock, tile in cases:
            with self.subTest(tile=tile):
                out = make_pages.applications(stock, tile)
                for line in stock.splitlines():
                    self.assertIn(line, out)
                diff = [
                    x for x in difflib.unified_diff(stock.splitlines(), out.splitlines(), lineterm="", n=0)
                    if x[:3] not in ("+++", "---")
                ]
                self.assertEqual(sum(x[0] == "-" for x in diff), 0)
                self.assertGreater(sum(x[0] == "+" for x in diff), 0)
                assert_balanced(self, out, f"{tile} page")
                self.assertIn("id: nactopusLoader", out)
                self.assertIn("id: nactopusPromptLoader", out)
                self.assertIn("id: myAppsLoader", out)
                self.assertIn('source: "file:///opt/nactopus/ui/MyApps.qml"', out)
                self.assertIn('note.send("MyApps.qml")', out)
                self.assertIn("myAppsLoader.parent.forceActiveFocus()", out)
                self.assertIn("if (myAppsLoader.parent) myAppsLoader.parent.forceActiveFocus()", out)
                if tile in ("connectivity", "vehicle"):
                    self.assertIn('text: "Nactopus"', out)
                    self.assertIn('text: "My Apps"', out)
                    self.assertIn("onClicked: nactopusLoader.active = true", out)
                    self.assertIn("onClicked: myAppsLoader.active = true", out)
                    self.assertLess(out.index('text: "Nactopus"'), out.index('text: "My Apps"'))
                    self.assertIn("if (myAppsLoader.item) myAppsLoader.item.shown = true", out)
                    self.assertIn("if (myAppsLoader.item) myAppsLoader.item.shown = false", out)
                else:
                    self.assertIn("id: nactopusTab", out)
                    self.assertIn("id: myAppsTab", out)
                    self.assertIn('name: "Nactopus"', out)
                    self.assertIn('name: "My Apps"', out)
                    self.assertIn('contentUrl: "file:///opt/nactopus/ui/MyApps.qml"', out)
                    self.assertIn("content.embedded = true", out)
                    self.assertIn("if (myAppsTab.content) myAppsTab.content.shown = true", out)
                    self.assertIn("if (myAppsTab.content) myAppsTab.content.shown = false", out)
                    self.assertIn("onOpenStoreRequested: tabs.switchToTab(2)", out)
                    self.assertNotIn("tabs.currentIndex = 2", out)
                    self.assertLess(out.index("id: nactopusTab"), out.index("id: myAppsTab"))
                    if stock == make_tabview_stock_page(trailing_comma=True):
                        self.assertNotIn(", Tab {", out)
                    else:
                        self.assertIn(", Tab {", out)

    def test_tab_target_with_extra_stock_tabs_keeps_nactopus_index(self):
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
        self.assertLess(out.index("id: nactopusTab"), out.index("id: myAppsTab"))

    def test_inspect_stock_preserves_placements(self):
        plain = make_pages.inspect_stock(make_stock_page())
        self.assertTrue(plain["placements"]["connectivity"]["ok"])
        self.assertTrue(plain["placements"]["vehicle"]["ok"])
        self.assertFalse(plain["placements"]["tab"]["ok"])
        self.assertFalse(plain["has_tabview"])

        tabbed = make_pages.inspect_stock(make_tabview_stock_page())
        self.assertTrue(tabbed["placements"]["connectivity"]["ok"])
        self.assertTrue(tabbed["placements"]["vehicle"]["ok"])
        self.assertTrue(tabbed["placements"]["tab"]["ok"])
        self.assertTrue(tabbed["has_tabview"])

        with self.assertRaisesRegex(SystemExit, "requires an id"):
            make_pages.applications(make_tabview_stock_page().replace("            id: tabs\n", ""), "tab")
        with self.assertRaises(SystemExit) as ctx:
            make_pages.applications(make_stock_page(), "tab")
        self.assertIn("inspect", str(ctx.exception))
        self.assertIn("connectivity", str(ctx.exception))

    def test_checksum_gated_generation_and_pages_manifest(self):
        stock = make_tabview_stock_page()
        stock_bytes = stock.encode("utf-8")
        stock_md5 = hashlib.md5(stock_bytes).hexdigest()
        place = "Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml"
        with tempfile.TemporaryDirectory() as tmp:
            out_dir = Path(tmp) / "pages"
            with mock.patch.object(make_pages, "PAGES", (
                (stock_md5, place, make_pages.applications, "InternetApplication", "ovip-sys-conn-internet-app"),
            )):
                made, listing, said = make_pages.make({"INTERNET_0006SkinLogic.qml": stock_bytes})
                changed = made["INTERNET_0006SkinLogic.qml"]
                changed_text = changed.decode("utf-8")
                self.assertIn("id: myAppsTab", changed_text)
                self.assertIn('name: "My Apps"', changed_text)
                fields = listing.strip().split()
                self.assertEqual(len(fields), 6)
                self.assertEqual(fields[0], stock_md5)
                self.assertEqual(fields[1], hashlib.md5(changed).hexdigest())
                self.assertEqual(fields[2], place)
                self.assertEqual(fields[3], "INTERNET_0006SkinLogic.qml")
                self.assertEqual(fields[4], "InternetApplication")
                self.assertEqual(fields[5], "ovip-sys-conn-internet-app")
                self.assertTrue(any("lines added" in line for line in said))
                out_dir.mkdir(parents=True, exist_ok=True)
                (out_dir / "INTERNET_0006SkinLogic.qml").write_bytes(changed)
                (out_dir / "pages.txt").write_bytes(listing.encode("ascii"))
                self.assertTrue((out_dir / "pages.txt").is_file())
                with self.assertRaises(SystemExit):
                    make_pages.make({"INTERNET_0006SkinLogic.qml": b"not the stock page"})

    def test_launcher_ui_files_are_regular_and_nonempty(self):
        for path in (MYAPPS_PATH, APPHOST_PATH):
            self.assertTrue(path.is_file())
            self.assertFalse(path.is_symlink())
            self.assertGreater(path.stat().st_size, 500)


class TestMyAppsBehavior(unittest.TestCase):
    def test_model_filters_health_compatibility_and_entrypoints(self):
        body = r"""
        const root = "/opt/nactopus/packages";
        function base(extra) {
            var row = {
                id: "hello", name: "Hello", version: "1.0.0", category: "app",
                enabled: true, compatible: true, quarantined: false, healthy: true,
                launchable: true, entrypoint: "payload/Main.qml", source_id: "official",
                firmware: ["44.07.33.32"], hardware: ["vp2"],
                settings_values: { friendly: true, nested: { level: 2 } },
                url: "https://evil.invalid/ignored.qml"
            };
            if (extra) {
                for (var k in extra) row[k] = extra[k];
            }
            return row;
        }
        function without(row, key) {
            var copy = {};
            for (var k in row) if (k !== key) copy[k] = row[k];
            return copy;
        }
        const rows = [
            base({}),
            base({ id: "disabled", enabled: false }),
            base({ id: "incompat_flag", compatible: false }),
            base({ id: "incompat_obj", compatibility: { compatible: false } }),
            base({ id: "quarantine", quarantined: true }),
            base({ id: "unhealthy", healthy: false }),
            base({ id: "not_launch", launchable: false }),
            without(base({ id: "no_launch" }), "launchable"),
            without(base({ id: "no_entry" }), "entrypoint"),
            base({ id: "entry_dotdot", entrypoint: "payload/../bad.qml" }),
            base({ id: "entry_abs", entrypoint: "/payload/Main.qml" }),
            base({ id: "entry_outside", entrypoint: "Main.qml" }),
            base({ id: "entry_js", entrypoint: "payload/Main.js" }),
            base({ id: "entry_backslash", entrypoint: "payload\\Main.qml" }),
            base({ id: "entry_slashes", entrypoint: "payload//Main.qml" }),
            base({ id: "entry_dot", entrypoint: "payload/./Main.qml" }),
            base({ id: "entry_encoded", entrypoint: "payload/%2e%2e/Main.qml" }),
            base({ id: "entry_space", entrypoint: "payload/My App.qml" }),
            base({ id: "utility_cat", category: "utility" }),
            without(base({ id: "missing_cat" }), "category"),
            base({ id: "../bad_id" }),
            base({ id: "UpperId" }),
            base({ id: "fw_mismatch", firmware: ["21.08.87.32_NAC-r0"] }),
            base({ id: "hw_mismatch", hardware: ["vp3"] }),
            base({ id: "example_flag", example: true }),
            base({ id: "alpha", name: "alpha", version: "2.0.0", entrypoint: "payload/ui/Main.qml", hardware: [] }),
            base({ id: "hello", name: "Duplicate Hello", source_id: "official" }),
            base({ id: "hello", name: "Other source", source_id: "extra" }),
            null,
            "not-an-object"
        ];
        const snap = {
            device: { firmware: "44.07.33.32", hardware: ["vp2"] },
            installed: rows
        };
        const model = ctx.buildModel(snap, root);
        const ids = model.map(function(m) { return m.source_id + ":" + m.id; });
        const valid = model.filter(function(m) { return m.id === "hello" && m.source_id === "official"; })[0];
        const resolved = valid ? valid.url : "";
        const customRoot = ctx.resolveEntrypoint("/tmp/nactopus-test/packages", "hello", "payload/Main.qml");
        const badRoots = [
            "", "relative/path", "/opt/../x", "/opt//x", "/opt/x/", "/opt/my packages"
        ].map(function(r) { return ctx.resolveEntrypoint(r, "hello", "payload/Main.qml"); });
        const directResolve = [
            ctx.resolveEntrypoint(root, "hello", "payload/Main.qml"),
            ctx.resolveEntrypoint(root, "../x", "payload/Main.qml"),
            ctx.resolveEntrypoint(root, "hello", "payload/../bad.qml"),
            ctx.resolveEntrypoint(root, "hello", "Main.qml")
        ];
        setSnapshot(snap);
        const modelAfterRefresh = ctx.appsModel.map(function(m) { return m.id; });
        const arrayModel = ctx.buildModel([base({})], root).map(function(m) { return m.id; });
        const noDeviceModel = ctx.buildModel([base({ firmware: ["other"] })], root).map(function(m) { return m.id; });
        const unknownFirmware = ctx.buildModel(
            { device: { firmware: "unknown", hardware: ["vp2"] }, installed: [base({})] }, root
        ).map(function(m) { return m.id; });
        const noHardware = ctx.buildModel(
            { device: { firmware: "44.07.33.32", hardware: [] }, installed: [base({})] }, root
        ).map(function(m) { return m.id; });
        const originalSettings = snap.installed[0].settings_values;
        const modelSettings = valid ? valid.settings : null;
        const sameSettingsRef = modelSettings === originalSettings;
        const nestedSameRef = !!(modelSettings && modelSettings.nested === originalSettings.nested);
        originalSettings.friendly = false;
        const afterOriginalMutation = modelSettings ? modelSettings.friendly : null;
        try { modelSettings.friendly = false; } catch (e) {}
        try { modelSettings.nested.level = 99; } catch (e) {}
        const frozenAfterMutation = modelSettings ? { friendly: modelSettings.friendly, level: modelSettings.nested.level } : null;
        const badSnapshot = ctx.buildModel({ installed: "not-an-array" }, root);
        const rootEmpty = ctx.buildModel(null, root);
        result = {
            ids: ids,
            resolved: resolved,
            customRoot: customRoot,
            badRoots: badRoots,
            directResolve: directResolve,
            modelAfterRefresh: modelAfterRefresh,
            arrayModel: arrayModel,
            noDeviceModel: noDeviceModel,
            unknownFirmware: unknownFirmware,
            noHardware: noHardware,
            sameSettingsRef: sameSettingsRef,
            nestedSameRef: nestedSameRef,
            afterOriginalMutation: afterOriginalMutation,
            frozenAfterMutation: frozenAfterMutation,
            badSnapshotLen: badSnapshot.length,
            rootEmptyLen: rootEmpty.length
        };
        """
        # The JS body above uses an implicit result variable; make it explicit.
        body = body.replace("result = {", "return {")
        out = myapps_node(body)
        self.assertEqual(
            out["ids"],
            ["official:alpha", "official:hello", "extra:hello"],
        )
        self.assertEqual(out["resolved"], "file:///opt/nactopus/packages/hello/payload/Main.qml")
        self.assertEqual(
            out["customRoot"],
            "file:///tmp/nactopus-test/packages/hello/payload/Main.qml",
        )
        self.assertTrue(all(v == "" for v in out["badRoots"]))
        self.assertEqual(
            out["directResolve"],
            ["file:///opt/nactopus/packages/hello/payload/Main.qml", "", "", ""],
        )
        self.assertEqual(out["modelAfterRefresh"], ["alpha", "hello", "hello"])
        self.assertEqual(out["arrayModel"], ["hello"])
        self.assertEqual(out["noDeviceModel"], ["hello"])
        self.assertEqual(out["unknownFirmware"], [])
        self.assertEqual(out["noHardware"], [])
        self.assertFalse(out["sameSettingsRef"])
        self.assertFalse(out["nestedSameRef"])
        self.assertTrue(out["afterOriginalMutation"])
        self.assertEqual(out["frozenAfterMutation"], {"friendly": True, "level": 2})
        self.assertEqual(out["badSnapshotLen"], 0)
        self.assertEqual(out["rootEmptyLen"], 0)

    def test_fixture_entrypoint_vectors(self):
        valid = FIXTURE["valid"]["entrypoint"]
        invalid = FIXTURE["invalid"][0]["entrypoint"]
        out = myapps_node(
            "return { valid: ctx.entrypointValid(%s), invalid: ctx.entrypointValid(%s) };" % (
                json.dumps(valid), json.dumps(invalid)
            )
        )
        self.assertTrue(out["valid"])
        self.assertFalse(out["invalid"])

    def test_lifecycle_unloads_on_back_disable_update_removal_busy_and_error(self):
        body = r"""
        const root = "/opt/nactopus/packages";
        function row(extra) {
            var item = {
                id: "hello", name: "Hello", version: "1.0.0", category: "app",
                enabled: true, compatible: true, quarantined: false, launchable: true,
                entrypoint: "payload/Main.qml", source_id: "official",
                firmware: ["44.07.33.32"], hardware: ["vp2"],
                settings_values: { friendly: true }
            };
            if (extra) for (var k in extra) item[k] = extra[k];
            return item;
        }
        const device = { firmware: "44.07.33.32", hardware: ["vp2"] };
        function snap(extra) {
            var s = { device: device, installed: [row({})], online: false };
            if (extra) for (var k in extra) s[k] = extra[k];
            return s;
        }
        setSnapshot(snap());
        const first = ctx.appsModel[0];
        const launched = ctx.launchRow(first);
        const active1 = ctx.activeApp ? ctx.activeApp.id : null;
        const selected1 = ctx.selectedKey;
        const stale = { id: first.id, source_id: first.source_id, key: first.key, signature: "stale" };
        const staleRejected = ctx.launchRow(stale) === false;

        // Unchanged refresh keeps the app open; same data in a new object.
        setSnapshot(snap());
        const preserved = ctx.activeApp !== null;

        // Active update / queued mutation / busy_pkg unload the app.
        setSnapshot(snap({ active_job: { action: "update", package: "hello", phase: "downloading" } }));
        const afterActiveJob = ctx.activeApp === null;
        const activeJobMsg = ctx.statusMessage;
        const relaunchedAfterJob = ctx.launchRow(ctx.appsModel[0]) === true;
        setSnapshot(snap({ queue: [{ id: "q1", action: "uninstall", package: "hello" }] }));
        const afterQueue = ctx.activeApp === null;
        const queueMsg = ctx.statusMessage;
        const relaunchedAfterQueue = ctx.launchRow(ctx.appsModel[0]) === true;
        setSnapshot(snap({ busy_pkg: "hello" }));
        const afterBusyPkg = ctx.activeApp === null;
        const busyMsg = ctx.statusMessage;

        // Version update unloads and changes launch signature.
        const relaunched2 = ctx.launchRow(ctx.appsModel[0]) === true;
        setSnapshot(snap({ installed: [row({ version: "1.1.0" })] }));
        const afterUpdate = ctx.activeApp === null;
        const updateMsg = ctx.statusMessage;
        const updatedModel = ctx.appsModel.map(function(m) { return m.version; });

        // Entrypoint change unloads too.
        const launchedNew = ctx.launchRow(ctx.appsModel[0]) === true;
        setSnapshot(snap({ installed: [row({ version: "1.1.0", entrypoint: "payload/Other.qml" })] }));
        const afterEntrypointChange = ctx.activeApp === null;
        const entryMsg = ctx.statusMessage;

        // Disable, quarantine and removal unload and drop from the model.
        const launchedAgain = ctx.launchRow(ctx.appsModel[0]) === true;
        setSnapshot(snap({ installed: [row({ version: "1.1.0", entrypoint: "payload/Other.qml", enabled: false })] }));
        const afterDisable = ctx.activeApp === null;
        const disabledModelLen = ctx.appsModel.length;
        const launchDisabled = ctx.launchRow({ id: "hello", source_id: "official" }) === false;

        setSnapshot(snap({ installed: [row({ version: "1.1.0", entrypoint: "payload/Other.qml" })] }));
        const relaunched3 = ctx.launchRow(ctx.appsModel[0]) === true;
        setSnapshot(snap({ installed: [] }));
        const afterRemoval = ctx.activeApp === null;
        const removalMsg = ctx.statusMessage;
        const removedModelLen = ctx.appsModel.length;

        // Back from the app: unload, keep selection, restore list focus.
        setSnapshot(snap());
        const beforeFocus = focus.count;
        const launchedForClose = ctx.launchRow(ctx.appsModel[0]) === true;
        const selectedBeforeClose = ctx.selectedKey;
        ctx.closeApp();
        const afterClose = ctx.activeApp === null;
        const focusRestored = focus.count === beforeFocus + 1;
        const selectionKept = ctx.selectedKey === selectedBeforeClose;

        // Load error: useful message kept for the list state after Back.
        const launchedError = ctx.launchRow(ctx.appsModel[0]) === true;
        ctx.handleLoadFailed("The app failed to load.");
        const errorMsg = ctx.statusMessage;
        const activeDuringErrorPanel = ctx.activeApp !== null;
        ctx.closeApp();
        const afterErrorBack = ctx.activeApp === null;
        const errorMsgAfterBack = ctx.statusMessage;

        // Offline launch/return works from a local snapshot array with no online flag.
        ctx.installedRoot = "/opt/nactopus/packages";
        var offlineRow = row({ id: "offline_app", name: "Offline App" });
        setSnapshot([offlineRow]);
        const offlineLaunch = ctx.launchRow(ctx.appsModel[0]) === true;
        const offlineActive = ctx.activeApp ? ctx.activeApp.id : null;
        ctx.closeApp();
        const offlineClosed = ctx.activeApp === null;

        // Launch clears stale status and ignores stale rows.
        setSnapshot(snap());
        ctx.statusMessage = "old";
        const launchClears = ctx.launchRow(ctx.appsModel[0]) === true && ctx.statusMessage === "";

        return {
            launched: launched, active1: active1, selected1: selected1,
            staleRejected: staleRejected, preserved: preserved,
            afterActiveJob: afterActiveJob, activeJobMsg: activeJobMsg,
            relaunchedAfterJob: relaunchedAfterJob, afterQueue: afterQueue,
            queueMsg: queueMsg, relaunchedAfterQueue: relaunchedAfterQueue,
            afterBusyPkg: afterBusyPkg, busyMsg: busyMsg,
            relaunched2: relaunched2, afterUpdate: afterUpdate, updateMsg: updateMsg,
            updatedModel: updatedModel, launchedNew: launchedNew,
            afterEntrypointChange: afterEntrypointChange, entryMsg: entryMsg,
            launchedAgain: launchedAgain, afterDisable: afterDisable,
            disabledModelLen: disabledModelLen, launchDisabled: launchDisabled,
            relaunched3: relaunched3, afterRemoval: afterRemoval,
            removalMsg: removalMsg, removedModelLen: removedModelLen,
            launchedForClose: launchedForClose, selectedBeforeClose: selectedBeforeClose,
            afterClose: afterClose, focusRestored: focusRestored,
            selectionKept: selectionKept, launchedError: launchedError,
            errorMsg: errorMsg, activeDuringErrorPanel: activeDuringErrorPanel,
            afterErrorBack: afterErrorBack, errorMsgAfterBack: errorMsgAfterBack,
            offlineLaunch: offlineLaunch, offlineActive: offlineActive,
            offlineClosed: offlineClosed, launchClears: launchClears
        };
        """
        out = myapps_node(body)
        self.assertTrue(out["launched"])
        self.assertEqual(out["active1"], "hello")
        self.assertEqual(out["selected1"], "official|hello")
        self.assertTrue(out["staleRejected"])
        self.assertTrue(out["preserved"])
        self.assertTrue(out["afterActiveJob"])
        self.assertTrue(out["activeJobMsg"])
        self.assertTrue(out["relaunchedAfterJob"])
        self.assertTrue(out["afterQueue"])
        self.assertTrue(out["queueMsg"])
        self.assertTrue(out["relaunchedAfterQueue"])
        self.assertTrue(out["afterBusyPkg"])
        self.assertTrue(out["busyMsg"])
        self.assertTrue(out["relaunched2"])
        self.assertTrue(out["afterUpdate"])
        self.assertTrue(out["updateMsg"])
        self.assertEqual(out["updatedModel"], ["1.1.0"])
        self.assertTrue(out["launchedNew"])
        self.assertTrue(out["afterEntrypointChange"])
        self.assertTrue(out["entryMsg"])
        self.assertTrue(out["launchedAgain"])
        self.assertTrue(out["afterDisable"])
        self.assertEqual(out["disabledModelLen"], 0)
        self.assertTrue(out["launchDisabled"])
        self.assertTrue(out["relaunched3"])
        self.assertTrue(out["afterRemoval"])
        self.assertTrue(out["removalMsg"])
        self.assertEqual(out["removedModelLen"], 0)
        self.assertTrue(out["launchedForClose"])
        self.assertEqual(out["selectedBeforeClose"], "official|hello")
        self.assertTrue(out["afterClose"])
        self.assertTrue(out["focusRestored"])
        self.assertTrue(out["selectionKept"])
        self.assertTrue(out["launchedError"])
        self.assertEqual(out["errorMsg"], "The app failed to load.")
        self.assertTrue(out["activeDuringErrorPanel"])
        self.assertTrue(out["afterErrorBack"])
        self.assertEqual(out["errorMsgAfterBack"], "The app failed to load.")
        self.assertTrue(out["offlineLaunch"])
        self.assertEqual(out["offlineActive"], "offline_app")
        self.assertTrue(out["offlineClosed"])
        self.assertTrue(out["launchClears"])

    def test_same_version_payload_hash_change_unloads_active_app(self):
        body = r"""
        function row(hash) {
            return {
                id: "hello", name: "Hello", version: "1.0.0", category: "app",
                enabled: true, compatible: true, quarantined: false, launchable: true,
                entrypoint: "payload/Main.qml", source_id: "official", sha256: hash,
                settings_values: {}
            };
        }
        setSnapshot([row("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")]);
        const firstSignature = ctx.appsModel[0].signature;
        const launched = ctx.launchRow(ctx.appsModel[0]);
        setSnapshot([row("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")]);
        const secondSignature = ctx.appsModel[0].signature;
        return {
            launched: launched,
            unloaded: ctx.activeApp === null,
            changed: firstSignature !== secondSignature,
            message: ctx.statusMessage
        };
        """
        out = myapps_node(body)
        self.assertTrue(out["launched"])
        self.assertTrue(out["unloaded"])
        self.assertTrue(out["changed"])
        self.assertIn("launch it again", out["message"])

    def test_polling_state_and_stale_sequence(self):
        body = r"""
        const snapshot = {
            device: { firmware: "44.07.33.32", hardware: ["vp2"] },
            installed: [{
                id: "plain", name: "Plain", version: "1.0.0", category: "app",
                enabled: true, compatible: true, quarantined: false, launchable: true,
                entrypoint: "payload/Main.qml", source_id: "official", settings_values: {}
            }]
        };
        const requests = [];
        const pending = [];
        function FakeXHR() {
            this.readyState = 0;
            this.status = 0;
            this.responseText = "";
        }
        FakeXHR.DONE = 4;
        FakeXHR.prototype.open = function(method, url) {
            this.method = method;
            this.url = url;
            requests.push({ method: method, url: url });
        };
        FakeXHR.prototype.send = function() {
            pending.push(this);
        };
        ctx.XMLHttpRequest = FakeXHR;
        ctx.snapshot = null;
        ctx.hasSnapshot = false;
        ctx.sourceSnapshot = null;
        ctx.shown = false;
        ctx.pollState();
        const hiddenRequests = requests.length;
        ctx.shown = true;
        ctx.pollState();
        const shownRequests = requests.length;
        const first = pending[0];
        first.readyState = FakeXHR.DONE;
        first.status = 200;
        first.responseText = JSON.stringify(snapshot);
        first.onreadystatechange();
        const accepted = ctx.polledSnapshot !== null;
        const stateErrorAfterGood = ctx.stateError;
        syncPolled();
        const modelIds = ctx.appsModel.map(function(m) { return m.id; });

        // Missing response before any good state gives a useful empty/error hint.
        ctx.polledSnapshot = null;
        ctx.sourceSnapshot = null;
        ctx.stateError = "";
        ctx.refreshModel();
        ctx.pollState();
        const second = pending[1];
        second.readyState = FakeXHR.DONE;
        second.status = 404;
        second.responseText = "";
        second.onreadystatechange();
        const errorHint = ctx.stateError;
        const noSnapshotModel = ctx.appsModel.length;

        // A stale response from an older request is ignored.
        ctx.pollState();
        const older = pending[2];
        ctx.pollState();
        const newer = pending[3];
        older.readyState = FakeXHR.DONE;
        older.status = 200;
        older.responseText = JSON.stringify({ installed: [{ id: "stale" }] });
        older.onreadystatechange();
        const staleIgnored = ctx.polledSnapshot === null;
        newer.readyState = FakeXHR.DONE;
        newer.status = 200;
        newer.responseText = JSON.stringify(snapshot);
        newer.onreadystatechange();
        const newerAccepted = ctx.polledSnapshot !== null;

        // Embedded snapshot prevents polling entirely.
        ctx.snapshot = snapshot;
        ctx.hasSnapshot = true;
        const beforeEmbedded = requests.length;
        ctx.pollState();
        const embeddedRequests = requests.length - beforeEmbedded;

        return {
            hiddenRequests: hiddenRequests, shownRequests: shownRequests,
            accepted: accepted, stateErrorAfterGood: stateErrorAfterGood,
            modelIds: modelIds, errorHint: errorHint,
            noSnapshotModel: noSnapshotModel, staleIgnored: staleIgnored,
            newerAccepted: newerAccepted, embeddedRequests: embeddedRequests,
            firstMethod: requests[0] ? requests[0].method : "",
            firstUrl: requests[0] ? requests[0].url : ""
        };
        """
        out = myapps_node(body)
        self.assertEqual(out["hiddenRequests"], 0)
        self.assertEqual(out["shownRequests"], 1)
        self.assertTrue(out["accepted"])
        self.assertEqual(out["stateErrorAfterGood"], "")
        self.assertEqual(out["modelIds"], ["plain"])
        self.assertEqual(out["errorHint"], "Waiting for Nactopus state.")
        self.assertEqual(out["noSnapshotModel"], 0)
        self.assertTrue(out["staleIgnored"])
        self.assertTrue(out["newerAccepted"])
        self.assertEqual(out["embeddedRequests"], 0)
        self.assertEqual(out["firstMethod"], "GET")
        self.assertEqual(out["firstUrl"], "file:///tmp/nactopus/state.json")


class TestAppHostBehavior(unittest.TestCase):
    def test_resolve_settings_copy_and_error_state(self):
        body = r"""
        const root = "/opt/nactopus/packages";
        const resolved = ctx.resolveEntrypoint(root, "hello", "payload/Main.qml");
        const bad = [
            ctx.resolveEntrypoint(root, "../x", "payload/Main.qml"),
            ctx.resolveEntrypoint(root, "hello", "payload/../bad.qml"),
            ctx.resolveEntrypoint(root, "hello", "/payload/Main.qml"),
            ctx.resolveEntrypoint(root, "hello", "payload/Main.js"),
            ctx.resolveEntrypoint("relative", "hello", "payload/Main.qml"),
            ctx.resolveEntrypoint(root, "UpperId", "payload/Main.qml")
        ];
        ctx.settings = { friendly: true, level: 2, nested: { mode: "A" }, list: [1, { deep: 3 }] };
        const original = ctx.settings;
        const copy1 = ctx.settingsCopy();
        const copy2 = ctx.settingsCopy();
        const copyDistinct = copy1 !== copy2 && copy1 !== original;
        const nestedDistinct = copy1.nested !== original.nested;
        const copyFrozen = Object.isFrozen(copy1) && Object.isFrozen(copy1.nested) &&
                           Object.isFrozen(copy1.list) && Object.isFrozen(copy1.list[1]);
        original.friendly = false;
        original.nested.mode = "B";
        const unaffectedByOriginal = copy1.friendly === true && copy1.nested.mode === "A";
        try { copy1.friendly = false; } catch (e) {}
        try { copy1.nested.mode = "B"; } catch (e) {}
        const frozenReadOnly = copy1.friendly === true && copy1.nested.mode === "A";
        ctx.settings = { friendly: true, level: 2, nested: { mode: "A" } };
        const original2 = ctx.settings;
        const fakeItem = {};
        ctx.attachSettings(fakeItem);
        const attached = !!fakeItem.settings && fakeItem.settings !== original2 &&
                         fakeItem.settings.friendly === true;
        const secondItem = {};
        ctx.attachSettings(secondItem);
        const attachedFresh = fakeItem.settings !== secondItem.settings;

        ctx.failed = false;
        ctx.active = true;
        ctx.state = "loading";
        ctx.errorMessage = "";
        ctx.failLoad("The app failed to load.");
        const failedState = ctx.failed;
        const errorState = ctx.state;
        const errorMessage = ctx.errorMessage;
        ctx.failLoad("second");
        const emittedCount = emitted.length;

        ctx.failed = false;
        ctx.active = true;
        ctx.entrypointUrl = "";
        ctx.prepareLoad();
        const invalidEntrypointState = ctx.state;
        const invalidEntrypointError = ctx.errorMessage;

        return {
            resolved: resolved,
            bad: bad,
            copyDistinct: copyDistinct,
            nestedDistinct: nestedDistinct,
            copyFrozen: copyFrozen,
            unaffectedByOriginal: unaffectedByOriginal,
            frozenReadOnly: frozenReadOnly,
            attached: attached,
            attachedFresh: attachedFresh,
            failedState: failedState,
            errorState: errorState,
            errorMessage: errorMessage,
            emittedCount: emittedCount,
            invalidEntrypointState: invalidEntrypointState,
            invalidEntrypointError: invalidEntrypointError
        };
        """
        out = apphost_node(body)
        result = out["result"]
        self.assertEqual(result["resolved"], "file:///opt/nactopus/packages/hello/payload/Main.qml")
        self.assertEqual(result["bad"], ["", "", "", "", "", ""])
        self.assertTrue(result["copyDistinct"])
        self.assertTrue(result["nestedDistinct"])
        self.assertTrue(result["copyFrozen"])
        self.assertTrue(result["unaffectedByOriginal"])
        self.assertTrue(result["frozenReadOnly"])
        self.assertTrue(result["attached"])
        self.assertTrue(result["attachedFresh"])
        self.assertTrue(result["failedState"])
        self.assertEqual(result["errorState"], "error")
        self.assertEqual(result["errorMessage"], "The app failed to load.")
        self.assertEqual(result["emittedCount"], 1)
        self.assertEqual(out["emitted"][0], "The app failed to load.")
        self.assertEqual(len(out["emitted"]), 2)
        self.assertEqual(result["invalidEntrypointState"], "error")
        self.assertIn("invalid or missing", result["invalidEntrypointError"])
        self.assertEqual(out["emitted"][-1], result["invalidEntrypointError"])

    def test_generation_urls_cover_relative_imports_and_validate_input(self):
        body = r"""
        const genA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        const genB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
        const first = ctx.loaderUrlFor("/tmp/nactopus", "hello", "payload/Main.qml", genA);
        const same = ctx.loaderUrlFor("/tmp/nactopus", "hello", "payload/Main.qml", genA);
        const updated = ctx.loaderUrlFor("/tmp/nactopus", "hello", "payload/Main.qml", genB);
        const relativeFirst = first.replace(/Main\.qml$/, "components/Widget.qml");
        const relativeUpdated = updated.replace(/Main\.qml$/, "components/Widget.qml");
        const rejected = [
            ctx.loaderUrlFor("/tmp/../outside", "hello", "payload/Main.qml", genA),
            ctx.loaderUrlFor("/tmp/nactopus", "../hello", "payload/Main.qml", genA),
            ctx.loaderUrlFor("/tmp/nactopus", "hello", "payload/../outside.qml", genA),
            ctx.loaderUrlFor("/tmp/nactopus", "hello", "payload/Main.qml", "../inject"),
            ctx.loaderUrlFor("/tmp/nactopus", "hello", "payload/Main.qml", genA.toUpperCase())
        ];
        return {
            first: first, same: same, updated: updated,
            relativeFirst: relativeFirst, relativeUpdated: relativeUpdated,
            rejected: rejected,
            resultUrl: ctx.launchResultUrlFor("/tmp/nactopus", "lease-1", 7),
            badResultUrl: ctx.launchResultUrlFor("/tmp/nactopus", "../lease", 7),
            requestUrl: ctx.launchRequestUrlFor("/tmp/nactopus")
        };
        """
        result = apphost_node(body)["result"]
        gen_a = "a" * 64
        gen_b = "b" * 64
        base_a = f"file:///tmp/nactopus/launch/hello-{gen_a}/package/hello/payload/Main.qml"
        base_b = f"file:///tmp/nactopus/launch/hello-{gen_b}/package/hello/payload/Main.qml"
        self.assertEqual(result["first"], base_a)
        self.assertEqual(result["same"], base_a)
        self.assertEqual(result["updated"], base_b)
        self.assertEqual(
            result["relativeFirst"],
            f"file:///tmp/nactopus/launch/hello-{gen_a}/package/hello/payload/components/Widget.qml",
        )
        self.assertEqual(
            result["relativeUpdated"],
            f"file:///tmp/nactopus/launch/hello-{gen_b}/package/hello/payload/components/Widget.qml",
        )
        self.assertNotEqual(result["relativeFirst"], result["relativeUpdated"])
        self.assertEqual(result["rejected"], ["", "", "", "", ""])
        self.assertEqual(
            result["resultUrl"],
            "file:///tmp/nactopus/launch-results/lease-1.json?nactopus_poll=7",
        )
        self.assertEqual(result["badResultUrl"], "")
        self.assertEqual(result["requestUrl"], "file:///tmp/nactopus/launch-req")

    def test_prepare_poll_generation_reuse_update_and_release(self):
        body = r"""
        const genA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        const genB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
        ctx.installedRoot = "/opt/nactopus/packages";
        ctx.runtimeRoot = "/tmp/nactopus";
        ctx.packageId = "hello";
        ctx.entrypoint = "payload/Main.qml";
        ctx.entrypointUrl = ctx.resolveEntrypoint(ctx.installedRoot, "hello", ctx.entrypoint);
        ctx.active = true;
        function response(token, generation) {
            return {
                id: token, ok: true, code: "ok", message: "",
                data: {
                    token: token, package: "hello", entrypoint: "payload/Main.qml",
                    generation: generation, payload_sha256: generation, manifest_sha256: generation,
                    url: ctx.loaderUrlFor("/tmp/nactopus", "hello", "payload/Main.qml", generation)
                }
            };
        }
        function finishPoll(token, generation) {
            ctx.pollLaunchResult();
            const request = requests[requests.length - 1];
            request.readyState = FakeXHR.DONE;
            request.status = 200;
            request.responseText = JSON.stringify(response(token, generation));
            request.onreadystatechange();
            const deferred = {
                state: ctx.state,
                generation: ctx.launchGeneration,
                pendingGeneration: ctx.pendingGeneration,
                pendingLaunchToken: ctx.pendingLaunchToken
            };
            ctx.commitPendingGeneration();
            return deferred;
        }
        ctx.prepareLoad();
        const firstToken = ctx.launchToken;
        const firstState = ctx.state;
        const firstDeferral = finishPoll(firstToken, genA);
        const firstUrl = ctx.loaderUrlFor("/tmp/nactopus", "hello", "payload/Main.qml", ctx.launchGeneration);
        const firstLoadedState = ctx.state;

        // A new lease for identical bytes deliberately reuses the generation URL.
        ctx.prepareLoad();
        const secondToken = ctx.launchToken;
        finishPoll(secondToken, genA);
        const secondUrl = ctx.loaderUrlFor("/tmp/nactopus", "hello", "payload/Main.qml", ctx.launchGeneration);

        // Updated payload gets a new base for Main and every relative import.
        ctx.prepareLoad();
        const thirdToken = ctx.launchToken;
        const staleAccepted = ctx.acceptLaunchResult(response(secondToken, genA), secondToken);
        const stateAfterStale = ctx.state;
        finishPoll(thirdToken, genB);
        const thirdUrl = ctx.loaderUrlFor("/tmp/nactopus", "hello", "payload/Main.qml", ctx.launchGeneration);
        const relativeUpdated = thirdUrl.replace(/Main\.qml$/, "components/Widget.qml");
        ctx.resetLoadState();
        const closeCleared = ctx.launchToken === "" && ctx.launchGeneration === "" &&
                             ctx.state === "idle" && !ctx.failed && ctx.errorMessage === "";
        return {
            firstToken: firstToken, secondToken: secondToken, thirdToken: thirdToken,
            firstState: firstState, firstLoadedState: firstLoadedState, firstDeferral: firstDeferral,
            firstUrl: firstUrl, secondUrl: secondUrl, thirdUrl: thirdUrl,
            relativeUpdated: relativeUpdated, staleAccepted: staleAccepted,
            stateAfterStale: stateAfterStale, closeCleared: closeCleared
        };
        """
        out = apphost_node(body)
        result = out["result"]
        self.assertEqual(result["firstState"], "preparing")
        self.assertEqual(result["firstLoadedState"], "loading")
        self.assertEqual(result["firstDeferral"]["state"], "loading")
        self.assertEqual(result["firstDeferral"]["generation"], "")
        self.assertEqual(result["firstDeferral"]["pendingGeneration"], "a" * 64)
        self.assertEqual(result["firstDeferral"]["pendingLaunchToken"], result["firstToken"])
        self.assertNotEqual(result["firstToken"], result["secondToken"])
        self.assertNotEqual(result["secondToken"], result["thirdToken"])
        self.assertEqual(result["firstUrl"], result["secondUrl"])
        self.assertNotEqual(result["firstUrl"], result["thirdUrl"])
        self.assertIn("bbbbbbbb", result["relativeUpdated"])
        self.assertIn("/components/Widget.qml", result["relativeUpdated"])
        self.assertFalse(result["staleAccepted"])
        self.assertEqual(result["stateAfterStale"], "preparing")
        self.assertTrue(result["closeCleared"])
        actions = [json.loads(request["body"]) for request in out["requests"] if request["method"] == "PUT"]
        self.assertEqual(actions[0]["action"], "prepare_launch")
        self.assertEqual(actions[0]["id"], "prepare-" + result["firstToken"])
        self.assertEqual(actions[0]["package"], "hello")
        self.assertTrue(all(request["url"] == "file:///tmp/nactopus/launch-req" for request in out["requests"] if request["method"] == "PUT"))
        self.assertEqual([item["action"] for item in actions].count("release_launch"), 3)
        gets = [request for request in out["requests"] if request["method"] == "GET"]
        self.assertEqual(len(gets), 3)
        self.assertIn("/launch-results/" + result["firstToken"] + ".json?nactopus_poll=", gets[0]["url"])

    def test_deferred_generation_cancellation_and_stale_callbacks(self):
        body = r"""
        const genA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        const genB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
        ctx.runtimeRoot = "/tmp/nactopus";
        ctx.packageId = "hello";
        ctx.entrypoint = "payload/Main.qml";
        ctx.entrypointUrl = ctx.resolveEntrypoint("/opt/nactopus/packages", "hello", ctx.entrypoint);
        ctx.active = true;
        function response(token, generation) {
            return {
                id: token, ok: true,
                data: {
                    token: token, package: "hello", entrypoint: "payload/Main.qml",
                    generation: generation, payload_sha256: generation, manifest_sha256: generation,
                    url: ctx.loaderUrlFor("/tmp/nactopus", "hello", "payload/Main.qml", generation)
                }
            };
        }
        ctx.prepareLoad();
        const firstToken = ctx.launchToken;
        ctx.acceptLaunchResult(response(firstToken, genA), firstToken);
        const scheduled = ctx.state === "loading" && ctx.launchGeneration === "" &&
                          ctx.pendingGeneration === genA && ctx.pendingLaunchToken === firstToken &&
                          deferTimer.restartCount === 1;

        // A newer launch cancels the old timer and its already queued callback.
        ctx.prepareLoad();
        const secondToken = ctx.launchToken;
        const replacedCleared = ctx.state === "preparing" && ctx.launchGeneration === "" &&
                                ctx.pendingGeneration === "" && ctx.pendingLaunchToken === "";
        const staleAfterReplace = ctx.commitPendingGeneration();
        const generationAfterReplace = ctx.launchGeneration;

        // Back/reset also clears pending state before a queued callback can run.
        ctx.acceptLaunchResult(response(secondToken, genB), secondToken);
        ctx.resetLoadState();
        const resetCleared = ctx.state === "idle" && ctx.launchGeneration === "" &&
                             ctx.pendingGeneration === "" && ctx.pendingLaunchToken === "" &&
                             deferTimer.stopCount > 0;
        const staleAfterReset = ctx.commitPendingGeneration();

        // Failure is cancellation too.
        ctx.active = true;
        ctx.prepareLoad();
        const thirdToken = ctx.launchToken;
        ctx.acceptLaunchResult(response(thirdToken, genA), thirdToken);
        ctx.failLoad("cancelled");
        const failureCleared = ctx.state === "error" && ctx.launchGeneration === "" &&
                               ctx.pendingGeneration === "" && ctx.pendingLaunchToken === "";
        const staleAfterFailure = ctx.commitPendingGeneration();

        // Even a manually injected stale token cannot commit. A current token can.
        ctx.resetLoadState();
        ctx.active = true;
        ctx.prepareLoad();
        const fourthToken = ctx.launchToken;
        ctx.state = "loading";
        ctx.pendingGeneration = genA;
        ctx.pendingLaunchToken = "stale-token";
        const mismatchedCommit = ctx.commitPendingGeneration();
        const mismatchCleared = ctx.launchGeneration === "" && ctx.pendingGeneration === "" &&
                                ctx.pendingLaunchToken === "";
        ctx.pendingGeneration = genB;
        ctx.pendingLaunchToken = fourthToken;
        const currentCommit = ctx.commitPendingGeneration();
        const committedGeneration = ctx.launchGeneration;
        const commitCleared = ctx.pendingGeneration === "" && ctx.pendingLaunchToken === "";
        return {
            scheduled: scheduled, replacedCleared: replacedCleared,
            staleAfterReplace: staleAfterReplace, generationAfterReplace: generationAfterReplace,
            resetCleared: resetCleared, staleAfterReset: staleAfterReset,
            failureCleared: failureCleared, staleAfterFailure: staleAfterFailure,
            mismatchedCommit: mismatchedCommit, mismatchCleared: mismatchCleared,
            currentCommit: currentCommit, committedGeneration: committedGeneration,
            commitCleared: commitCleared
        };
        """
        result = apphost_node(body)["result"]
        self.assertTrue(result["scheduled"])
        self.assertTrue(result["replacedCleared"])
        self.assertFalse(result["staleAfterReplace"])
        self.assertEqual(result["generationAfterReplace"], "")
        self.assertTrue(result["resetCleared"])
        self.assertFalse(result["staleAfterReset"])
        self.assertTrue(result["failureCleared"])
        self.assertFalse(result["staleAfterFailure"])
        self.assertFalse(result["mismatchedCommit"])
        self.assertTrue(result["mismatchCleared"])
        self.assertTrue(result["currentCommit"])
        self.assertEqual(result["committedGeneration"], "b" * 64)
        self.assertTrue(result["commitCleared"])

    def test_launch_response_validation_fails_closed(self):
        body = r"""
        const generation = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc";
        ctx.runtimeRoot = "/tmp/nactopus";
        ctx.packageId = "hello";
        ctx.entrypoint = "payload/Main.qml";
        ctx.entrypointUrl = ctx.resolveEntrypoint("/opt/nactopus/packages", "hello", ctx.entrypoint);
        ctx.active = true;
        ctx.prepareLoad();
        const token = ctx.launchToken;
        const expected = ctx.loaderUrlFor("/tmp/nactopus", "hello", "payload/Main.qml", generation);
        const unsafe = {
            id: token, ok: true,
            data: { token: token, package: "hello", entrypoint: "payload/Main.qml",
                    generation: generation, payload_sha256: generation, manifest_sha256: generation,
                    url: "file:///tmp/outside.qml" }
        };
        const unsafeAccepted = ctx.acceptLaunchResult(unsafe, token);
        const unsafeState = ctx.state;
        const unsafeGeneration = ctx.launchGeneration;
        const unsafeMessage = ctx.errorMessage;
        ctx.resetLoadState();
        ctx.active = true;
        ctx.prepareLoad();
        const secondToken = ctx.launchToken;
        const staleAccepted = ctx.acceptLaunchResult(unsafe, token);
        const stateAfterStale = ctx.state;
        const wrongPackage = {
            id: secondToken, ok: true,
            data: { token: secondToken, package: "other", entrypoint: "payload/Main.qml",
                    generation: generation, payload_sha256: generation, manifest_sha256: generation,
                    url: expected }
        };
        const wrongAccepted = ctx.acceptLaunchResult(wrongPackage, secondToken);
        const wrongState = ctx.state;
        const wrongMessage = ctx.errorMessage;
        return {
            unsafeAccepted: unsafeAccepted, unsafeState: unsafeState,
            unsafeGeneration: unsafeGeneration, unsafeMessage: unsafeMessage,
            staleAccepted: staleAccepted, stateAfterStale: stateAfterStale,
            wrongAccepted: wrongAccepted, wrongState: wrongState, wrongMessage: wrongMessage
        };
        """
        out = apphost_node(body)
        result = out["result"]
        self.assertTrue(result["unsafeAccepted"])
        self.assertEqual(result["unsafeState"], "error")
        self.assertEqual(result["unsafeGeneration"], "")
        self.assertIn("unsafe URL", result["unsafeMessage"])
        self.assertFalse(result["staleAccepted"])
        self.assertEqual(result["stateAfterStale"], "preparing")
        self.assertTrue(result["wrongAccepted"])
        self.assertEqual(result["wrongState"], "error")
        self.assertIn("invalid", result["wrongMessage"])
        release_actions = [
            json.loads(request["body"])["action"]
            for request in out["requests"]
            if request["method"] == "PUT" and json.loads(request["body"])["action"] == "release_launch"
        ]
        self.assertGreaterEqual(len(release_actions), 2)


if __name__ == "__main__":
    unittest.main()
