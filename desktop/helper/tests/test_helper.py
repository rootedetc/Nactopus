#!/usr/bin/env python3
"""Fixture-only tests for the Nactopus desktop helper.

These tests never touch a NAC, a network socket or the user's real files. They
use synthetic stock pages, disposable RSA keys and temporary directories.
"""
import hashlib
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
ROOT = HERE.parent.parent
sys.path.insert(0, str(HERE))
import nactopus_helper as helper  # noqa: E402

FIXTURE_STOCK_MD5 = "0a06510926c00a3d4c36e57f58a03e47"
REPO_VERSION = (ROOT / "VERSION").read_text(encoding="utf-8").strip()


def make_stock_page() -> bytes:
    return (
        "Page {\n"
        "    Item {\n"
        "        TabView {\n"
        "            id: tabs\n"
        "            tabs: [\n"
        "                Tab {\n"
        '                    name: "Connectivity"\n'
        "                    contentComponent: Item {\n"
        "                        TwoToneButton {\n"
        "                                    onClicked: InternetApi.requestBaiduScreen()\n"
        "                                }\n"
        "                    }\n"
        "                },\n"
        "                Tab {\n"
        '                    name: "Vehicle Apps"\n'
        "                    contentComponent: Item {\n"
        "                        TwoToneButton {\n"
        "                                    onClicked: {\n"
        "                                        InternetApi.requestVehicleScreen(InternetApiTypes.PanelLaunch_EcoCoaching)\n"
        "                                    }\n"
        "                                }\n"
        "                    }\n"
        "                }\n"
        "            ]\n"
        "        }\n"
        "    }\n"
        "\n"
        "    onTabStateChanged: helper.selectActiveTab()\n"
        "}\n"
    ).encode("utf-8")

def base_policy(**overrides):
    policy = {
        "format": "nactopus-installer-policy-v1",
        "expected_version": REPO_VERSION,
        "expected_firmware": "44.07.33.32",
        "expected_wave": "Wave 4",
        "stock_md5": "0a06510926c00a3d4c36e57f58a03e47",
        "stock_sha256": "a" * 64,
        "approved_matrix": {"firmware": ["44.07.33.32"], "wave": "Wave 4", "hardware": ["vp2"]},
        "thresholds_kb": {"min_mem_available": 65536, "min_tmp_free": 32768, "min_persistent_free": 65536},
        "open_my_nac_marker": None,
        "pinned_signing_pubkey_pem": None,
        "release_dir": "release",
    }
    policy.update(overrides)
    return policy


def facts_text(extra=None, **overrides):
    facts = {
        "uid": "0",
        "user": "root",
        "boot_id": "boot-before",
        "managed_version": "",
        "install_dir": "absent",
        "install_dir_symlink": "no",
        "firmware_file": "44.07.33.32",
        "build_id": "",
        "hardware": "vp2",
        "wave": "",
        "root_mount": "ro,relatime",
        "overlay_mounted": "no",
        "stock_present": "yes",
        "stock_md5": FIXTURE_STOCK_MD5,
        "stock_sha256": "a" * 64,
        "arch": "armv7l",
        "loader_armhf": "yes",
        "systemd_dir": "yes",
        "systemd_target": "yes",
        "foreign_units": "",
        "missing_tools": "",
        "signing_capable": "yes",
        "signing_detail": "OpenSSL 1.0.2k",
        "mem_total_kb": "512000",
        "mem_available_kb": "200000",
        "tmp_free_kb": "120000",
        "opt_free_kb": "200000",
        "state_digest": hashlib.sha256(b"").hexdigest(),
        "tx_marker": "no",
        "reinstall_journal": "no",
        "broken_marker": "no",
        "desktop_op_marker": "no",
        "keys_symlink": "no",
        "state_valid": "no",
        "rescue_available": "no",
        "rescue_boot_count": "",
        "rescue_overlay_disabled": "",
        "rescue_tweaks_disabled": "",
        "open_my_nac": "unknown",
    }
    facts.update(overrides)
    if extra:
        facts.update(extra)
    return "".join(f"{k}={v}\n" for k, v in facts.items())


class HelperTests(unittest.TestCase):
    def setUp(self):
        self.ctx = helper.Context(ROOT)
        self.ctx.policy = base_policy()

    def test_endpoint_validation_rejects_public_loopback_and_fragments(self):
        self.assertEqual(helper.validate_endpoint_host("192.168.4.2", 22), ("192.168.4.2", 22))
        self.assertEqual(helper.validate_endpoint_host("10.0.0.5", 2222), ("10.0.0.5", 2222))
        self.assertEqual(helper.validate_endpoint_host("fe80::1%en0", 22), ("fe80::1%en0", 22))
        for host, port in [
            ("8.8.8.8", 22),
            ("127.0.0.1", 22),
            ("224.0.0.1", 22),
            ("255.255.255.255", 22),
            ("0.0.0.0", 22),
            ("::1", 22),
            ("2001:4860:4860::8888", 22),
            ("fe80::1", 22),
            ("192.168.4.2; reboot", 22),
            ("-oProxyCommand=sh", 22),
            ("192.168.4.2", 0),
            ("192.168.4.2", 70000),
        ]:
            with self.assertRaises(helper.HelperError, msg=f"{host}:{port}"):
                helper.validate_endpoint_host(host, port)

    def test_checks_pass_for_fixture_and_block_unknown_hardware(self):
        result = helper.op_parse_remote(self.ctx, {"kind": "checks", "text": facts_text()})
        statuses = {c["id"]: c["status"] for c in result["checks"]}
        mandatory = [c["status"] for c in result["checks"] if c["mandatory"]]
        self.assertTrue(all(s == "pass" for s in mandatory), statuses)
        self.assertFalse(result["existing_install"])

        unknown = helper.op_parse_remote(self.ctx, {"kind": "checks", "text": facts_text(hardware="")})
        statuses = {c["id"]: c["status"] for c in unknown["checks"]}
        self.assertEqual(statuses["hardware"], "unknown")

        wrong = helper.op_parse_remote(self.ctx, {"kind": "checks", "text": facts_text(hardware="other")})
        statuses = {c["id"]: c["status"] for c in wrong["checks"]}
        self.assertEqual(statuses["hardware"], "blocked")

    def test_checks_block_overlay_as_stock_missing_thresholds_and_conflicts(self):
        existing = facts_text(
            install_dir="present",
            managed_version=REPO_VERSION,
            overlay_mounted="yes",
            rescue_available="yes",
            rescue_overlay_disabled="no",
            rescue_tweaks_disabled="no",
            rescue_boot_count="1",
        )
        result = helper.op_parse_remote(self.ctx, {"kind": "checks", "text": existing})
        statuses = {c["id"]: c["status"] for c in result["checks"]}
        self.assertEqual(statuses["stock_page"], "blocked")
        self.assertEqual(statuses["stock_digest"], "blocked")
        self.assertTrue(result["existing_install"])

        self.ctx.policy = base_policy(thresholds_kb={})
        no_thresholds = helper.op_parse_remote(self.ctx, {"kind": "checks", "text": facts_text()})
        statuses = {c["id"]: c["status"] for c in no_thresholds["checks"]}
        self.assertEqual(statuses["ram"], "unknown")
        self.assertEqual(statuses["temp_space"], "unknown")
        self.assertEqual(statuses["persistent_space"], "unknown")

        self.ctx.policy = base_policy()
        conflict = helper.op_parse_remote(self.ctx, {"kind": "checks", "text": facts_text(tx_marker="yes")})
        statuses = {c["id"]: c["status"] for c in conflict["checks"]}
        self.assertEqual(statuses["transactions"], "recovery_required")

        badfw = helper.op_parse_remote(self.ctx, {"kind": "checks", "text": facts_text(firmware_file="44.07.05.22", build_id="44.07.05.22_NAC-r0")})
        statuses = {c["id"]: c["status"] for c in badfw["checks"]}
        self.assertEqual(statuses["firmware"], "blocked")

        suffix = helper.op_parse_remote(self.ctx, {"kind": "checks", "text": facts_text(firmware_file="", build_id="44.07.33.32_NAC-r0")})
        statuses = {c["id"]: c["status"] for c in suffix["checks"]}
        self.assertEqual(statuses["firmware"], "pass")

    def test_verify_install_and_post_restart_checks(self):
        existing = facts_text(
            install_dir="present",
            managed_version=REPO_VERSION,
            overlay_mounted="no",
            rescue_available="yes",
            state_valid="yes",
            extra={
                "unit_nactopusd": "active=active;enabled=enabled;link=yes;file=yes",
                "unit_nactopus-guard": "active=active;enabled=enabled;link=yes;file=yes",
                "unit_nactopus-overlay": "active=active;enabled=enabled;link=yes;file=yes",
                "unit_nactopus-rescue-watch": "active=active;enabled=enabled;link=yes;file=yes",
                "unit_nactopus-rescue": "active=active;enabled=enabled;link=yes;file=yes",
            },
            rescue_overlay_disabled="no",
            rescue_tweaks_disabled="no",
            rescue_boot_count="1",
        )
        verify = helper.op_parse_remote(self.ctx, {
            "kind": "verify_install",
            "text": existing,
            "params": {
                "expected_version": REPO_VERSION,
                "mode": "reinstall",
                "expected_root_ro": True,
                "expected_state_digest": hashlib.sha256(b"").hexdigest(),
                "stock_sha256": "a" * 64,
                "bundle_files": 12,
            },
        })
        self.assertTrue(verify["ok"], verify)
        self.assertTrue(verify["verification"]["service_links_ok"])
        self.assertTrue(verify["verification"]["data_preserved"])

        post = helper.op_parse_remote(self.ctx, {
            "kind": "verify_post",
            "text": existing.replace("boot_id=boot-before", "boot_id=boot-after"),
            "params": {"expected_version": REPO_VERSION, "boot_before": "boot-before"},
        })["verification"]
        self.assertTrue(post["new_boot"])
        self.assertTrue(post["daemon_healthy"])
        self.assertTrue(post["rescue_status_clean"])
        self.assertTrue(post["state_snapshot_valid"])
        same = helper.op_parse_remote(self.ctx, {
            "kind": "verify_post",
            "text": existing,
            "params": {"expected_version": REPO_VERSION, "boot_before": "boot-before"},
        })["verification"]
        self.assertFalse(same["new_boot"])

    def test_parse_avahi_deduplicates_and_rejects_public(self):
        text = "\n".join([
            "=;eth0;IPv4;NAC-A;_ssh._tcp;local;nac-a.local;192.168.4.2;22;",
            "=;eth0;IPv4;NAC-A duplicate;_ssh._tcp;local;nac-a.local;192.168.4.2;22;",
            "=;eth0;IPv4;Public;_ssh._tcp;local;evil.local;8.8.8.8;22;",
            "=;eth0;IPv4;Bad inject;_ssh._tcp;local;bad.local;192.168.4.3;99999;",
            "+;eth0;IPv4;NAC-A;_ssh._tcp;local",
        ])
        found = helper.parse_avahi_output(text, "eth0")
        self.assertEqual(len(found), 1)
        self.assertEqual(found[0]["host"], "192.168.4.2")
        self.assertEqual(found[0]["port"], 22)
        self.assertEqual(helper.parse_avahi_output(text, "wlan0"), [])
        cleaned = helper._clean_value("NAC\u202eevil\n", 64)
        self.assertNotIn("\u202e", cleaned)

    def test_backup_and_install_scripts_validate_parameters(self):
        scripts = helper.op_remote_script(self.ctx, {
            "name": "install",
            "params": {
                "run_id": "run-1",
                "bundle_sha256": "b" * 64,
                "stock_sha256": "c" * 64,
                "stock_md5": FIXTURE_STOCK_MD5,
                "expected_version": REPO_VERSION,
                "mode": "fresh",
                "tile": "tab",
            },
        })
        self.assertIn("NACTOPUS_DESKTOP_STAGE=ok", scripts["stage_script"])
        commit = scripts["commit_script"]
        self.assertIn("--no-reboot", commit)
        self.assertIn("NACTOPUS_DESKTOP_PHASE=commit", commit)
        self.assertIn("NACTOPUS_DESKTOP_COMMIT=ok", commit)
        self.assertNotIn("rm -f \"$MARKER\"", commit)
        finalize = helper.op_remote_script(self.ctx, {
            "name": "finalize_install",
            "params": {"run_id": "run-1", "expected_version": REPO_VERSION},
        })["script"]
        self.assertIn("NACTOPUS_DESKTOP_FINALIZE=ok", finalize)
        with self.assertRaises(helper.HelperError):
            helper.op_remote_script(self.ctx, {"name": "install", "params": {"run_id": "bad run; rm -rf /"}})
        with self.assertRaises(helper.HelperError):
            helper.op_remote_script(self.ctx, {"name": "backup", "params": {"run_id": "run-1", "expected_state_digest": "not-a-digest"}})

    def test_parse_remote_ignores_unknown_keys_and_control_characters(self):
        text = facts_text() + "evil_key=boom\nuser=root\u202e\n"
        facts = helper.parse_facts(text)
        self.assertNotIn("evil_key", facts)
        self.assertEqual(facts["user"], "root")

    def test_remote_restart_is_not_available(self):
        with self.assertRaises(helper.HelperError) as error:
            helper.op_remote_script(self.ctx, {"name": "reboot", "params": {}})
        self.assertEqual(error.exception.code, "unknown_script")

    def test_custom_build_has_no_signature_claim(self):
        with tempfile.TemporaryDirectory() as tmp:
            policy = Path(tmp) / "policy.json"
            policy.write_text(json.dumps(base_policy(custom_build=True)))
            ctx = helper.Context(ROOT, policy)
            result = helper.op_verify_release(ctx, {})["release"]
            self.assertFalse(result["signed"])
            self.assertNotIn("release_signature", [c["id"] for c in result["checks"]])
            ctx.policy["stock_sha256"] = None
            with self.assertRaises(helper.HelperError) as error:
                helper.op_verify_release(ctx, {})
            self.assertEqual(error.exception.code, "release_stock_digest_unconfigured")
            self.assertIsNone(ctx.verified_release_digest)

    def test_release_verification_requires_signed_manifest_and_pinned_key(self):
        # Default policy ships no key: must fail closed.
        with self.assertRaises(helper.HelperError) as cm:
            helper.op_verify_release(self.ctx, {})
        self.assertEqual(cm.exception.code, "release_signing_unconfigured")
        # Disposable fixture signing key and release directory.
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            key = tmp / "key.pem"
            subprocess.run(["openssl", "genrsa", "-out", str(key), "3072"], check=True, capture_output=True)
            pub = subprocess.run(["openssl", "rsa", "-in", str(key), "-pubout"], check=True, capture_output=True).stdout.decode()
            release_dir = tmp / "release"
            release_dir.mkdir()
            manifest = release_dir / "nactopus-release.json"
            archive = release_dir / f"nactopus-update-{REPO_VERSION}.tar.gz"
            archive.write_bytes(b"fixture")
            manifest.write_text(json.dumps({"version": REPO_VERSION, "firmware": ["44.07.33.32"], "sha256": hashlib.sha256(archive.read_bytes()).hexdigest()}))
            subprocess.run(["openssl", "dgst", "-sha256", "-sign", str(key), "-out", str(manifest) + ".sig", str(manifest)], check=True, capture_output=True)
            policy = tmp / "policy.json"
            policy.write_text(json.dumps(base_policy(
                pinned_signing_pubkey_pem=pub,
                release_dir=str(release_dir),
                stock_sha256="a" * 64,
            )))
            ctx = helper.Context(ROOT, policy)
            result = helper.op_verify_release(ctx, {})
            self.assertTrue(result["release"]["signed"])
            self.assertEqual(result["release"]["version"], REPO_VERSION)
            self.assertTrue(ctx.verified_release_digest)
            archive.write_bytes(b"changed")
            with self.assertRaises(helper.HelperError) as cm:
                helper.op_verify_release(ctx, {})
            self.assertEqual(cm.exception.code, "release_archive_mismatch")
            archive.unlink()
            with self.assertRaises(helper.HelperError) as cm:
                helper.op_verify_release(ctx, {})
            self.assertEqual(cm.exception.code, "release_archive_missing")
            self.assertIsNone(ctx.verified_release_digest)
            # Tamper with the manifest: verification must fail.
            manifest.write_text(manifest.read_text().replace(f'"{REPO_VERSION}"', '"0.9.9"'))
            with self.assertRaises(helper.HelperError) as cm:
                helper.op_verify_release(ctx, {})
            self.assertEqual(cm.exception.code, "release_signature_invalid")

    def test_bundle_matches_deploy_py_with_patched_fixture_stock(self):
        stock = make_stock_page()
        md5 = hashlib.md5(stock).hexdigest()
        sha = hashlib.sha256(stock).hexdigest()
        original_pages = self.ctx.make_pages.PAGES
        original_md5 = self.ctx.deploy.STOCK_MD5
        original_loader = self.ctx.deploy.load_make_pages
        self.ctx.make_pages.PAGES = tuple((md5 if p[0] == FIXTURE_STOCK_MD5 else p[0],) + tuple(p[1:]) for p in original_pages)
        self.ctx.deploy.load_make_pages = lambda: self.ctx.make_pages
        self.ctx.deploy.STOCK_MD5 = md5
        self.ctx.policy = base_policy(stock_md5=md5, stock_sha256=sha)
        self.ctx.verified_release_digest = "e" * 64
        try:
            with tempfile.TemporaryDirectory() as tmp:
                tmp = Path(tmp)
                stock_path = tmp / "stock.qml"
                stock_path.write_bytes(stock)
                out = tmp / "run" / "bundle.tar.gz"
                out.parent.mkdir(mode=0o700)
                result = helper.op_prepare_bundle(self.ctx, {
                    "release_digest": "e" * 64,
                    "stock_path": str(stock_path),
                    "out_path": str(out),
                    "tile": "tab",
                })["bundle"]
                self.assertEqual(result["stock_sha256"], sha)
                self.assertTrue(out.is_file())
                self.assertEqual(result["size"], out.stat().st_size)
                self.assertIn("pages/pages.txt", result["pages"])
                # Parity: build the same bundle directly with deploy.py functions.
                stock_dir = tmp / "direct-stock"
                stock_dir.mkdir()
                (stock_dir / self.ctx.deploy.STOCK_NAME).write_bytes(stock)
                other = tmp / "direct.tar.gz"
                self.ctx.deploy.build_bundle(stock_dir, other, tile="tab", repo_root=ROOT)
                self.assertEqual(out.read_bytes(), other.read_bytes())
        finally:
            self.ctx.make_pages.PAGES = original_pages
            self.ctx.deploy.load_make_pages = original_loader
            self.ctx.deploy.STOCK_MD5 = original_md5

    def test_frame_protocol_round_trip_and_subprocess(self):
        import io
        a, b = io.BytesIO(), io.BytesIO()
        helper.write_frame(a, {"v": 1, "id": 5, "payload": {"op": "ping"}})
        a.seek(0)
        self.assertEqual(helper.read_frame(a), {"v": 1, "id": 5, "payload": {"op": "ping"}})
        # Correct framing over the real helper process.
        proc = subprocess.Popen(
            [sys.executable, str(HERE / "nactopus_helper.py"), "--repo-root", str(ROOT)],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        )
        try:
            helper.write_frame(proc.stdin, {"v": 1, "id": 1, "payload": {"op": "ping"}})
            proc.stdin.flush()
            resp = helper.read_frame(proc.stdout)
            self.assertTrue(resp["payload"]["ok"])
            self.assertEqual(resp["payload"]["protocol"], 1)
            helper.write_frame(proc.stdin, {"v": 1, "id": 2, "payload": {"op": "shutdown"}})
            proc.stdin.flush()
            resp = helper.read_frame(proc.stdout)
            self.assertTrue(resp["payload"]["bye"])
        finally:
            try:
                if proc.poll() is None:
                    proc.terminate()
                proc.wait(timeout=5)
            finally:
                if proc.stdin is not None:
                    proc.stdin.close()
                if proc.stdout is not None:
                    proc.stdout.close()


if __name__ == "__main__":
    unittest.main()
