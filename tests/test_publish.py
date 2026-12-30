#!/usr/bin/env python3
"""Publisher tests: strict YAML, deterministic builds, signing, local verification,
dry-run fixtures and a local fake GitHub release/draft API end-to-end flow.

No test touches the network outside a loopback fake GitHub server, no real
GitHub token or signing key is used, and no release is published anywhere.
"""
from __future__ import annotations

import contextlib
import hashlib
import http.server
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import threading
import unittest
import urllib.parse
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import publish  # noqa: E402


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def png_bytes() -> bytes:
    return b"\x89PNG\r\n\x1a\n" + b"\x00" * 16


def package_data(
    pkg_id="hello",
    version="1.0.0",
    *,
    category="app",
    entrypoint=True,
    depends=None,
    lockstep=None,
    min_manager=None,
    **extra,
):
    data = {
        "id": pkg_id,
        "name": pkg_id.replace("_", " ").title(),
        "version": version,
        "author": "Example",
        "description": f"A test package named {pkg_id}.",
        "category": category,
        "firmware": ["44.07.33.32"],
    }
    if category == "app" and entrypoint:
        data["entrypoint"] = "payload/Main.qml"
    if depends is not None:
        data["depends"] = depends
    if lockstep is not None:
        data["lockstep"] = lockstep
    if min_manager is not None:
        data["min_manager"] = min_manager
    data.update(extra)
    return data


def write_package(root: Path, rel: str, data: dict, *, hooks=None, extra_payload=None):
    pkg = root / rel
    payload = pkg / "payload"
    payload.mkdir(parents=True, exist_ok=True)
    (pkg / "package.yml").write_bytes(publish._serialize_package_yaml(data))
    (payload / "icon.png").write_bytes(png_bytes())
    if data.get("category") == "app" and "entrypoint" in data:
        ep = pkg / data["entrypoint"]
        ep.parent.mkdir(parents=True, exist_ok=True)
        ep.write_text("import QtQuick 2.0\nItem {}\n", encoding="utf-8")
    for name, content in (hooks or {}).items():
        hp = pkg / name
        hp.write_text(content, encoding="utf-8")
        hp.chmod(0o755)
    for name, content in (extra_payload or {}).items():
        p = pkg / "payload" / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(content)
    return pkg


def write_changelog(root: Path, tag: str, sections: dict[str, tuple[str, str]]):
    lines = ["# Changelog", "", f"## {tag}", "", "Release notes for " + tag + ".", ""]
    for pkg_id, (version, notes) in sections.items():
        lines += [f"### {pkg_id} {version}", ""]
        if notes:
            lines += [notes, ""]
    (root / "CHANGELOG.md").write_text("\n".join(lines), encoding="utf-8")


def make_repo(
    root: Path,
    *,
    tag: str = "v1.0.0",
    hello_version: str = "1.0.0",
    hello_notes: str = "- Initial hello release.",
    base_notes: str = "- Initial base release.",
    include_base: bool = True,
    hello_extra: dict | None = None,
    base_extra: dict | None = None,
    hooks: dict | None = None,
):
    packages = {}
    hello_data = package_data("hello", hello_version)
    if include_base:
        hello_data["depends"] = [{"id": "base", "version": ">=1.10.0,<2.0.0"}]
        base_data = package_data("base", "1.10.0", category="utility")
        if base_extra:
            base_data.update(base_extra)
        write_package(root, "packages/base", base_data, hooks=hooks)
        packages["base"] = "1.10.0"
    if hello_extra:
        hello_data.update(hello_extra)
    write_package(root, "packages/hello", hello_data, hooks=hooks)
    packages["hello"] = hello_version
    sections = {"hello": (hello_version, hello_notes)}
    if include_base:
        sections["base"] = ("1.10.0", base_notes)
    write_changelog(root, tag, sections)
    return sorted(f"packages/{pid}" for pid in packages)


def init_git(root: Path, tag: str | None = None):
    def git(*args):
        subprocess.run(
            ["git", "-C", str(root), *args],
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
    git("init", "-q")
    git("config", "user.email", "publisher-test@example.invalid")
    git("config", "user.name", "Publisher Test")
    git("add", "-A")
    git("commit", "-qm", "fixture")
    if tag:
        git("tag", tag)


def git_tag_head(root: Path, tag: str):
    subprocess.run(
        ["git", "-C", str(root), "add", "-A"], check=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )
    subprocess.run(
        ["git", "-C", str(root), "commit", "-qm", f"release {tag}"], check=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )
    subprocess.run(
        ["git", "-C", str(root), "tag", tag], check=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )


def run_cli(argv, env_overrides=None):
    env = {
        "PATH": os.environ.get("PATH", ""),
        "HOME": os.environ.get("HOME", ""),
        "TMPDIR": os.environ.get("TMPDIR", tempfile.gettempdir()),
    }
    if env_overrides:
        env.update(env_overrides)
    out_buf = io.StringIO()
    err_buf = io.StringIO()
    with mock.patch.dict(os.environ, env, clear=True):
        with contextlib.redirect_stdout(out_buf), contextlib.redirect_stderr(err_buf):
            try:
                rc = publish.main(list(argv))
            except SystemExit as exc:
                rc = int(exc.code or 0)
    result = None
    out = out_buf.getvalue()
    if rc == 0:
        try:
            result = json.loads(out.strip().splitlines()[-1])
        except Exception:
            result = None
    return rc, result, out, err_buf.getvalue()


def assets_to_dir(result: dict) -> Path:
    return Path(result["assets_dir"])


def read_assets(directory: Path) -> dict[str, bytes]:
    return {
        p.name: p.read_bytes()
        for p in sorted(directory.iterdir(), key=lambda x: x.name)
        if p.is_file()
    }


def openssl_key_pem(bits: int = 3072) -> str:
    with tempfile.TemporaryDirectory() as td:
        path = Path(td) / "key.pem"
        publish._openssl(
            [
                "genpkey", "-algorithm", "RSA", "-pkeyopt",
                f"rsa_keygen_bits:{bits}", "-out", str(path),
            ],
            what="test key",
        )
        return path.read_text(encoding="utf-8")


# ---------------------------------------------------------------------------
# Fake GitHub API + public release server
# ---------------------------------------------------------------------------

class FakeGitHub:
    def __init__(self, *, owner="owner", repo="repo", token="test-token", login="publisher"):
        self.owner = owner
        self.repo = repo
        self.token = token
        self.login = login
        self.releases: list[dict] = []
        self.assets: dict[int, bytes] = {}
        self.next_release_id = 1
        self.next_asset_id = 1
        self.mutations: list[tuple] = []
        self.uploads: list[tuple[int, str]] = []
        self.patches: list[tuple[int, dict]] = []
        self.fail_uploads: dict[str, int] = {}
        self.tamper_uploads: dict[str, bytes] = {}
        self.public_tamper: dict[str, bytes] = {}
        self.latest_tag: str | None = None
        self.require_asset_auth = True
        self.lock = threading.RLock()
        self._server = None
        self._thread = None

    @property
    def port(self) -> int:
        return self._server.server_port

    @property
    def api_url(self) -> str:
        return f"http://127.0.0.1:{self.port}"

    def start(self):
        fake = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def _send_json(self, code, obj):
                body = json.dumps(obj).encode("utf-8")
                self.send_response(code)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def _send_bytes(self, code, body: bytes):
                self.send_response(code)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def _check_auth(self):
                auth = self.headers.get("Authorization", "")
                if auth != f"Bearer {fake.token}":
                    self._send_json(401, {"message": "Requires authentication"})
                    return False
                return True

            def _read_body(self):
                length = int(self.headers.get("Content-Length", "0") or "0")
                return self.rfile.read(length)

            def _release_public(self, rel):
                return {k: v for k, v in rel.items() if not k.startswith("_")}

            def _asset_public(self, asset):
                return dict(asset)

            def _asset_url(self, asset_id):
                return f"{fake.api_url}/repos/{fake.owner}/{fake.repo}/releases/assets/{asset_id}"

            def _browser_url(self, tag, name):
                return (
                    f"{fake.api_url}/{fake.owner}/{fake.repo}/releases/download/"
                    f"{urllib.parse.quote(tag, safe='')}/{urllib.parse.quote(name, safe='')}"
                )

            def _add_asset_locked(self, rel, name, data):
                asset_id = fake.next_asset_id
                fake.next_asset_id += 1
                fake.assets[asset_id] = data
                asset = {
                    "id": asset_id,
                    "name": name,
                    "url": self._asset_url(asset_id),
                    "browser_download_url": self._browser_url(rel["tag_name"], name),
                    "state": "uploaded",
                    "size": len(data),
                    "digest": "sha256:" + hashlib.sha256(data).hexdigest(),
                }
                rel["_assets"].append(asset)
                return asset

            def _find_release(self, rid):
                return next((r for r in fake.releases if r["id"] == rid), None)

            def _handle(self, method):
                parsed = urllib.parse.urlsplit(self.path)
                path = parsed.path
                query = urllib.parse.parse_qs(parsed.query)

                # Public endpoints need no authentication.
                m = re.match(
                    rf"^/{re.escape(fake.owner)}/{re.escape(fake.repo)}/releases/download/([^/]+)/(.+)$",
                    path,
                )
                if m and method == "GET":
                    tag = urllib.parse.unquote(m.group(1))
                    name = urllib.parse.unquote(m.group(2))
                    with fake.lock:
                        rel = next(
                            (r for r in fake.releases
                             if r["tag_name"] == tag and not r["draft"] and not r["prerelease"]),
                            None,
                        )
                        if rel is None:
                            self._send_json(404, {"message": "Not Found"})
                            return
                        asset = next((a for a in rel["_assets"] if a["name"] == name), None)
                        if asset is None:
                            self._send_json(404, {"message": "Not Found"})
                            return
                        data = fake.public_tamper.get(f"tag:{tag}:{name}", fake.assets[asset["id"]])
                    self._send_bytes(200, data)
                    return
                m = re.match(
                    rf"^/{re.escape(fake.owner)}/{re.escape(fake.repo)}/releases/latest/download/(.+)$",
                    path,
                )
                if m and method == "GET":
                    name = urllib.parse.unquote(m.group(1))
                    with fake.lock:
                        rel = next(
                            (r for r in fake.releases
                             if not r["draft"] and not r["prerelease"]
                             and r["tag_name"] == fake.latest_tag),
                            None,
                        )
                        if rel is None:
                            self._send_json(404, {"message": "Not Found"})
                            return
                        asset = next((a for a in rel["_assets"] if a["name"] == name), None)
                        if asset is None:
                            self._send_json(404, {"message": "Not Found"})
                            return
                        data = fake.public_tamper.get(
                            f"latest:{name}", fake.assets[asset["id"]]
                        )
                    self._send_bytes(200, data)
                    return

                # API endpoints require authentication.
                if not self._check_auth():
                    return
                if path == "/user" and method == "GET":
                    self._send_json(200, {"login": fake.login})
                    return
                repo_path = f"/repos/{fake.owner}/{fake.repo}"
                if path == repo_path and method == "GET":
                    self._send_json(200, {
                        "name": fake.repo,
                        "description": "Fake repo",
                        "owner": {"login": fake.owner},
                        "html_url": f"{fake.api_url}/{fake.owner}/{fake.repo}",
                    })
                    return
                if path == repo_path + "/releases" and method == "GET":
                    with fake.lock:
                        items = [self._release_public(r) for r in reversed(fake.releases)]
                    self._send_json(200, items)
                    return
                if path == repo_path + "/releases" and method == "POST":
                    try:
                        body = json.loads(self._read_body().decode("utf-8"))
                    except Exception:
                        self._send_json(400, {"message": "bad json"})
                        return
                    with fake.lock:
                        if any(r["tag_name"] == body.get("tag_name") for r in fake.releases):
                            self._send_json(422, {"message": "already_exists"})
                            return
                        rid = fake.next_release_id
                        fake.next_release_id += 1
                        tag = body.get("tag_name", "")
                        rel = {
                            "id": rid,
                            "tag_name": tag,
                            "target_commitish": body.get("target_commitish", ""),
                            "name": body.get("name", tag),
                            "body": body.get("body", ""),
                            "draft": True,
                            "prerelease": False,
                            "author": {"login": fake.login},
                            "html_url": f"{fake.api_url}/{fake.owner}/{fake.repo}/releases/tag/{tag}",
                            "upload_url": f"{fake.api_url}/upload/{rid}{{?name,label}}",
                            "published_at": None,
                            "created_at": "2026-01-01T00:00:00Z",
                            "_assets": [],
                        }
                        fake.releases.append(rel)
                        fake.mutations.append(("create", tag))
                        self._send_json(201, self._release_public(rel))
                    return
                m = re.match(
                    rf"^{re.escape(repo_path)}/releases/tags/(.+)$", path
                )
                if m and method == "GET":
                    tag = urllib.parse.unquote(m.group(1))
                    with fake.lock:
                        rel = next((r for r in fake.releases if r["tag_name"] == tag and not r["draft"]), None)
                        if rel is None:
                            self._send_json(404, {"message": "Not Found"})
                            return
                        self._send_json(200, self._release_public(rel))
                    return
                m = re.match(
                    rf"^{re.escape(repo_path)}/releases/latest$", path
                )
                if m and method == "GET":
                    with fake.lock:
                        rel = next(
                            (r for r in fake.releases
                             if not r["draft"] and not r["prerelease"]
                             and r["tag_name"] == fake.latest_tag),
                            None,
                        )
                        if rel is None:
                            self._send_json(404, {"message": "Not Found"})
                            return
                        self._send_json(200, self._release_public(rel))
                    return
                m = re.match(rf"^{re.escape(repo_path)}/releases/(\d+)/assets$", path)
                if m and method == "GET":
                    rid = int(m.group(1))
                    with fake.lock:
                        rel = self._find_release(rid)
                        if rel is None:
                            self._send_json(404, {"message": "Not Found"})
                            return
                        assets = [self._asset_public(a) for a in rel["_assets"]]
                    self._send_json(200, assets)
                    return
                m = re.match(rf"^{re.escape(repo_path)}/releases/(\d+)$", path)
                if m and method == "PATCH":
                    rid = int(m.group(1))
                    try:
                        body = json.loads(self._read_body().decode("utf-8"))
                    except Exception:
                        self._send_json(400, {"message": "bad json"})
                        return
                    with fake.lock:
                        rel = self._find_release(rid)
                        if rel is None:
                            self._send_json(404, {"message": "Not Found"})
                            return
                        fake.patches.append((rid, dict(body)))
                        fake.mutations.append(("patch", rel["tag_name"], dict(body)))
                        if body.get("draft") is False:
                            rel["draft"] = False
                            rel["published_at"] = "2026-01-01T00:01:00Z"
                            if body.get("make_latest") == "true":
                                fake.latest_tag = rel["tag_name"]
                        if "prerelease" in body:
                            rel["prerelease"] = bool(body["prerelease"])
                        if "name" in body:
                            rel["name"] = body["name"]
                        if "body" in body:
                            rel["body"] = body["body"]
                        self._send_json(200, self._release_public(rel))
                    return
                m = re.match(rf"^{re.escape(repo_path)}/releases/assets/(\d+)$", path)
                if m and method == "GET":
                    aid = int(m.group(1))
                    with fake.lock:
                        data = fake.assets.get(aid)
                    if data is None:
                        self._send_json(404, {"message": "Not Found"})
                    else:
                        self._send_bytes(200, data)
                    return
                m = re.match(r"^/upload/(\d+)$", path)
                if m and method == "POST":
                    rid = int(m.group(1))
                    name = query.get("name", [""])[0]
                    body = self._read_body()
                    with fake.lock:
                        rel = self._find_release(rid)
                        if rel is None:
                            self._send_json(404, {"message": "Not Found"})
                            return
                        if not name:
                            self._send_json(400, {"message": "missing name"})
                            return
                        if any(a["name"] == name for a in rel["_assets"]):
                            self._send_json(422, {"message": "already_exists"})
                            return
                        remaining = fake.fail_uploads.get(name, 0)
                        if remaining:
                            fake.fail_uploads[name] = remaining - 1
                            if remaining - 1 == 0:
                                fake.fail_uploads.pop(name, None)
                            self._send_json(500, {"message": "injected upload failure"})
                            return
                        stored = fake.tamper_uploads.get(name, body)
                        fake.uploads.append((rid, name))
                        fake.mutations.append(("upload", rel["tag_name"], name))
                        asset = self._add_asset_locked(rel, name, stored)
                        self._send_json(201, self._asset_public(asset))
                    return
                if method == "DELETE":
                    with fake.lock:
                        fake.mutations.append(("delete", path))
                    self._send_json(405, {"message": "delete not allowed in fixture"})
                    return
                self._send_json(404, {"message": f"unknown {method} {path}"})

            def do_GET(self):
                self._handle("GET")

            def do_POST(self):
                self._handle("POST")

            def do_PATCH(self):
                self._handle("PATCH")

            def do_DELETE(self):
                self._handle("DELETE")

        self._server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()
        return self

    def stop(self):
        if self._server is not None:
            self._server.shutdown()
            self._server.server_close()
            self._server = None

    def add_asset_locked(self, rel, name, data):
        asset_id = self.next_asset_id
        self.next_asset_id += 1
        self.assets[asset_id] = data
        asset = {
            "id": asset_id,
            "name": name,
            "url": f"{self.api_url}/repos/{self.owner}/{self.repo}/releases/assets/{asset_id}",
            "browser_download_url": (
                f"{self.api_url}/{self.owner}/{self.repo}/releases/download/"
                f"{urllib.parse.quote(rel['tag_name'], safe='')}/"
                f"{urllib.parse.quote(name, safe='')}"
            ),
            "state": "uploaded",
            "size": len(data),
            "digest": "sha256:" + hashlib.sha256(data).hexdigest(),
        }
        rel["_assets"].append(asset)
        return asset

    def seed_release(
        self,
        tag: str,
        *,
        draft: bool,
        author: str = "publisher",
        assets: dict[str, bytes] | None = None,
        name: str | None = None,
        body: str = "seeded",
        prerelease: bool = False,
        target_commitish: str = "",
        make_latest: bool = True,
    ) -> dict:
        with self.lock:
            rid = self.next_release_id
            self.next_release_id += 1
            rel = {
                "id": rid,
                "tag_name": tag,
                "target_commitish": target_commitish,
                "name": name if name is not None else tag,
                "body": body,
                "draft": draft,
                "prerelease": prerelease,
                "author": {"login": author},
                "html_url": f"{self.api_url}/{self.owner}/{self.repo}/releases/tag/{tag}",
                "upload_url": f"{self.api_url}/upload/{rid}{{?name,label}}",
                "published_at": None if draft else "2026-01-01T00:00:00Z",
                "created_at": "2026-01-01T00:00:00Z",
                "_assets": [],
            }
            self.releases.append(rel)
            for asset_name, data in (assets or {}).items():
                self.add_asset_locked(rel, asset_name, data)
            if not draft and not prerelease and make_latest:
                self.latest_tag = tag
            return rel

    def release_bytes(self, tag: str) -> dict[str, bytes]:
        with self.lock:
            rel = next(r for r in self.releases if r["tag_name"] == tag)
            return {a["name"]: self.assets[a["id"]] for a in rel["_assets"]}

    def release(self, tag: str) -> dict:
        with self.lock:
            return next(r for r in self.releases if r["tag_name"] == tag)


# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

class PublisherUnitTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._key_tmp = tempfile.TemporaryDirectory()
        cls.key_path = Path(cls._key_tmp.name) / "key.pem"
        publish._openssl(
            [
                "genpkey", "-algorithm", "RSA", "-pkeyopt",
                "rsa_keygen_bits:3072", "-out", str(cls.key_path),
            ],
            what="test key",
        )
        os.chmod(cls.key_path, 0o600)
        cls.key_pem = cls.key_path.read_text(encoding="utf-8")
        cls.pub_pem = publish.export_public_pem(cls.key_path)
        cls.fingerprint = publish.fingerprint_public_pem(cls.pub_pem)

    @classmethod
    def tearDownClass(cls):
        cls._key_tmp.cleanup()

    def setUp(self):
        self.tmp_obj = tempfile.TemporaryDirectory()
        self.tmp = Path(self.tmp_obj.name)

    def tearDown(self):
        self.tmp_obj.cleanup()

    # ---- YAML / schema / version contracts ----

    def test_strict_yaml_subset_and_unknown_fields(self):
        example = (
            'id: hello\nname: Hello\nversion: "1.0.0"\nauthor: Example\n'
            'description: Show a local greeting.\ncategory: app\n'
            'firmware: ["44.07.33.32"]\nentrypoint: payload/Main.qml\n'
            'settings:\n  - {key: friendly, label: Friendly greeting, type: toggle, default: true}\n'
        )
        parsed = publish.parse_yaml_text(example, "package.yml")
        self.assertEqual(parsed["id"], "hello")
        self.assertEqual(parsed["settings"][0]["default"], True)
        root = self.tmp / "valid"
        (root / "payload").mkdir(parents=True)
        (root / "package.yml").write_text(example, encoding="utf-8")
        (root / "payload/Main.qml").write_text("Item {}\n", encoding="utf-8")
        (root / "payload/icon.png").write_bytes(png_bytes())
        src = publish.parse_package_source(root)
        self.assertEqual(src.pkg_id, "hello")
        self.assertEqual(src.entrypoint, "payload/Main.qml")

        rejects = [
            'id: a\nid: b\n',
            'id: &x hello\n',
            'id: *x\n',
            'id: !tag hello\n',
            'id: hello\nname: yes\n',
            'id: hello\nname: 1.0\n',
            'id: hello\nname: 44.07.33.32\n',
            'id: hello\nname: "unterminated\n',
            'id: hello\n\tname: Hello\n',
            'id: hello\nname: [a, b,]\n',
            'id: hello\nname:\n',
            'id: hello\n---\n',
            'id: hello\nname: {a: 1, a: 2}\n',
            'id: hello\nname: "ok" trailing\n',
        ]
        for text in rejects:
            with self.subTest(text=text):
                with self.assertRaises(publish.PublisherError):
                    publish.parse_yaml_text(text, "bad.yml")

        bad_root = self.tmp / "unknown"
        (bad_root / "payload").mkdir(parents=True)
        (bad_root / "payload/icon.png").write_bytes(png_bytes())
        (bad_root / "payload/Main.qml").write_text("Item {}\n", encoding="utf-8")
        text = (
            'id: hello\nname: Hello\nversion: "1.0.0"\nauthor: Example\n'
            'description: Test.\ncategory: app\nfirmware: ["44.07.33.32"]\n'
            'entrypoint: payload/Main.qml\nunknown_field: true\n'
        )
        (bad_root / "package.yml").write_text(text, encoding="utf-8")
        with self.assertRaises(publish.PublisherError) as cm:
            publish.parse_package_source(bad_root)
        self.assertIn("unknown field", str(cm.exception))
        self.assertIn("package.yml", str(cm.exception))

    def test_versions_constraints_and_optional_fields(self):
        self.assertEqual(publish.parse_version("1.10.0"), (1, 10, 0))
        self.assertGreater(publish.parse_version("1.10.0"), publish.parse_version("1.9.9"))
        self.assertLess(publish.parse_version("0.0.0"), publish.parse_version("0.0.1"))
        self.assertTrue(
            publish.version_satisfies((1, 10, 0), ">=1.2.0,<2.0.0")
        )
        self.assertTrue(
            publish.version_satisfies((1, 10, 0), ">=1.10.0,<1.10.1")
        )
        self.assertFalse(
            publish.version_satisfies((1, 10, 0), ">1.10.0,<2.0.0")
        )
        for bad in (
            "1.0", "1.0.0.0", "01.0.0", "1.00.0", "2147483648.0.0",
            "1.0.0-rc1", "v1.0.0", "",
        ):
            with self.subTest(version=bad):
                with self.assertRaises(publish.PublisherError):
                    publish.parse_version(bad)
        good_constraints = (
            ">=1.10.0,<2.0.0",
            "=1.10.0",
            ">1.9.9,<=1.10.0",
            ">1.0.0,<1.0.2",
            ">=0.0.0,<0.0.1",
        )
        for good in good_constraints:
            with self.subTest(constraint=good):
                publish.validate_constraint(good, "depends")
        for bad in (
            ">= 1.0.0", ">=1.0.0, <2.0.0", ">=1.0.0 ", "1.0.0",
            ">=1.0.0,*", ">=1.0.0,<2.0.0-rc1", ">=2.0.0,<1.0.0",
            ">1.0.0,<1.0.1", ">=1.0.0,>=1.0.0", "=1.0.0,=2.0.0",
            ">=1.0.0,", "", ">=", "~1.0.0", "^1.0.0",
        ):
            with self.subTest(constraint=bad):
                with self.assertRaises(publish.PublisherError):
                    publish.validate_constraint(bad, "depends")

        root = self.tmp / "deps"
        (root / "payload").mkdir(parents=True)
        (root / "payload/icon.png").write_bytes(png_bytes())
        (root / "package.yml").write_text(
            'id: app\nname: App\nversion: "1.20.0"\nauthor: A\ndescription: D\n'
            'category: utility\nfirmware: ["44.07.33.32"]\n'
            'depends: [{id: base, version: ">=1.10.0,<2.0.0"}]\n'
            'lockstep: [base]\nmin_manager: "0.2.1"\n',
            encoding="utf-8",
        )
        src = publish.parse_package_source(root)
        self.assertEqual(src.version, "1.20.0")
        self.assertEqual(src.depends, [{"id": "base", "version": ">=1.10.0,<2.0.0"}])
        self.assertEqual(src.lockstep, ["base"])
        self.assertEqual(src.min_manager, "0.2.1")

        fixture = json.loads((ROOT / "tests/fixtures/first-release.json").read_text())
        self.assertEqual(
            publish.validate_constraint(fixture["valid"]["depends"][0]["version"], "fixture")[0],
            ">=1.2.0,<2.0.0",
        )
        with self.assertRaises(publish.PublisherError):
            publish._validate_entrypoint_string(fixture["invalid"][0]["entrypoint"], "entrypoint")
        with self.assertRaises(publish.PublisherError):
            publish.parse_version(fixture["invalid"][1]["min_manager"])
        with self.assertRaises(publish.PublisherError):
            publish.validate_lockstep(
                fixture["invalid"][2]["lockstep"], "x", (1, 0, 0), [], "lockstep"
            )

        bad_deps = [
            ("self", [{"id": "app", "version": ">=1.0.0"}]),
            ("duplicate", [{"id": "base", "version": ">=1.0.0"}, {"id": "base", "version": "<2.0.0"}]),
            ("missing_version", [{"id": "base"}]),
            ("bad_version", [{"id": "base", "version": "1.0"}]),
        ]
        for label, deps in bad_deps:
            with self.subTest(label=label):
                with self.assertRaises(publish.PublisherError):
                    publish.validate_depends(deps, "app", "depends")
        with self.assertRaises(publish.PublisherError):
            publish.validate_lockstep(["base", "base"], "app", (1, 0, 0), [{"id": "base", "version": ">=1.0.0"}], "lockstep")
        with self.assertRaises(publish.PublisherError):
            publish.validate_lockstep(["base"], "app", (2, 0, 0), [{"id": "base", "version": "<2.0.0"}], "lockstep")

    def test_settings_entrypoint_and_defaults(self):
        schema = [
            {"key": "toggle_a", "label": "Toggle", "type": "toggle", "default": True},
            {"key": "slider_a", "label": "Slider", "type": "slider", "min": 0, "max": 10, "step": 2, "default": 4},
            {"key": "select_a", "label": "Select", "type": "select", "options": ["A", "B"], "default": "B"},
        ]
        self.assertEqual(publish.validate_settings_schema(schema, "settings"), schema)
        bad_schemas = [
            [{"key": "x", "label": "X", "type": "toggle", "default": "true"}],
            [{"key": "x", "label": "X", "type": "slider", "min": 0, "max": 10, "step": 0, "default": 0}],
            [{"key": "x", "label": "X", "type": "slider", "min": 0, "max": 10, "step": 2, "default": 3}],
            [{"key": "x", "label": "X", "type": "slider", "min": 0, "max": 10, "step": 2, "default": 11}],
            [{"key": "x", "label": "X", "type": "select", "options": ["A", "A"], "default": "A"}],
            [{"key": "x", "label": "X", "type": "select", "options": ["A"], "default": "B"}],
            [{"key": "x", "label": "X", "type": "toggle", "default": True, "extra": 1}],
            [{"key": "Bad", "label": "X", "type": "toggle", "default": True}],
        ]
        for bad in bad_schemas:
            with self.subTest(bad=bad):
                with self.assertRaises(publish.PublisherError):
                    publish.validate_settings_schema(bad, "settings")

        # App without entrypoint and utility with entrypoint are rejected.
        app_root = self.tmp / "app_no_entry"
        (app_root / "payload").mkdir(parents=True)
        (app_root / "payload/icon.png").write_bytes(png_bytes())
        (app_root / "package.yml").write_text(
            'id: a\nname: A\nversion: "1.0.0"\nauthor: X\ndescription: D\n'
            'category: app\nfirmware: ["44.07.33.32"]\n',
            encoding="utf-8",
        )
        with self.assertRaises(publish.PublisherError):
            publish.parse_package_source(app_root)
        util_root = self.tmp / "util_entry"
        (util_root / "payload").mkdir(parents=True)
        (util_root / "payload/icon.png").write_bytes(png_bytes())
        (util_root / "payload/Main.qml").write_text("Item {}\n", encoding="utf-8")
        (util_root / "package.yml").write_text(
            'id: u\nname: U\nversion: "1.0.0"\nauthor: X\ndescription: D\n'
            'category: utility\nfirmware: ["44.07.33.32"]\n'
            'entrypoint: payload/Main.qml\n',
            encoding="utf-8",
        )
        with self.assertRaises(publish.PublisherError):
            publish.parse_package_source(util_root)

        # Defaults are filled for required manifest fields; absent optional
        # new fields stay absent on the wire.
        base = write_package(
            self.tmp,
            "base",
            package_data("base", "1.0.0", category="utility"),
        )
        spec = publish.parse_package_source(base)
        manifest, manifest_bytes, archive, payload_sha, archive_sha = publish.compile_package(spec, None)
        for absent in ("entrypoint", "depends", "lockstep", "min_manager", "changelog"):
            self.assertNotIn(absent, manifest)
        self.assertEqual(manifest["icon"], "payload/icon.png")
        self.assertEqual(manifest["hardware"], [])
        self.assertEqual(manifest["conflicts"], [])
        self.assertEqual(manifest["settings_schema"], [])
        self.assertIs(manifest["requires_reboot"], False)
        files, embedded, psha = publish.inspect_archive(archive, "base.tar.gz")
        self.assertEqual(embedded, manifest)
        self.assertEqual(psha, payload_sha)
        self.assertTrue(all((files[h][:2] == b"#!") for h in publish.HOOKS))
        # Optional fields present on the wire when configured.
        opt = write_package(
            self.tmp,
            "opt",
            package_data(
                "opt",
                "1.0.0",
                category="utility",
                summary="Short summary",
                screenshots=["https://example.invalid/a.png"],
                icon_url="https://example.invalid/icon.png",
                changelog=["old note"],
                min_manager="0.2.1",
            ),
        )
        spec2 = publish.parse_package_source(opt)
        manifest2, _, _, _, _ = publish.compile_package(spec2, None)
        self.assertEqual(manifest2["summary"], "Short summary")
        self.assertEqual(manifest2["min_manager"], "0.2.1")
        self.assertNotIn("entrypoint", manifest2)
        self.assertNotIn("depends", manifest2)
        self.assertNotIn("lockstep", manifest2)

    # ---- Dry run assets, determinism, verification ----

    def test_local_unsigned_multi_package_release_and_determinism(self):
        repo = self.tmp / "repo"
        repo.mkdir()
        selected = make_repo(repo)  # base + hello multi-package snapshot
        a = self.tmp / "a"
        b = self.tmp / "b"
        argv = [
            "--repo-root", str(repo), "--packages", json.dumps(selected),
            "--tag", "v1.0.0", "--changelog", "CHANGELOG.md",
            "--repository", "owner/repo", "--initial-release",
        ]
        # No signing key and hostile GH_TOKEN: unsigned dry run succeeds locally
        # with no keys required and never touches the network.
        rc, result, out, err = run_cli(argv + ["--assets-dir", str(a)], {
            "GH_TOKEN": "must-not-be-used",
        })
        self.assertEqual(rc, 0, err)
        self.assertIn("publisher signing: unsigned", err)
        self.assertNotIn("publisher fingerprint:", err)
        self.assertEqual(result["mode"], "dry_run")
        self.assertIs(result["signed"], False)
        self.assertIsNone(result["fingerprint"])
        self.assertEqual(result["release_url"], "")
        self.assertEqual(Path(result["catalog_path"]).resolve(), (a / "nactopus.json").resolve())
        rc2, result2, _, err2 = run_cli(argv + ["--assets-dir", str(b)])
        self.assertEqual(rc2, 0, err2)
        assets_a = read_assets(a)
        assets_b = read_assets(b)
        expected_names = {
            "SHA256SUMS", "base-1.10.0.tar.gz", "hello-1.0.0.tar.gz",
            "nactopus.json",
        }
        legacy = dict(assets_a)
        metadata = json.loads(legacy["nactopus.json"])
        metadata["repo"].update(official=True, verified=True)
        args = dict(owner="owner", repo="repo", tag="v1.0.0", public_base="https://github.com")
        legacy["nactopus.json"] = json.dumps(metadata).encode()
        legacy.pop("SHA256SUMS")
        legacy["SHA256SUMS"] = publish.build_checksums(legacy)
        with self.assertRaises(publish.PublisherError):
            publish.verify_asset_bundle(legacy, **args)
        prior = publish.verify_asset_bundle(legacy, prior_release=True, **args)
        self.assertEqual(prior["catalog"], json.loads(assets_a["nactopus.json"]))
        self.assertFalse(prior["signed"])
        self.assertEqual(set(assets_a), expected_names)
        self.assertNotIn("nactopus.json.sig", assets_a)
        self.assertNotIn("publisher.pub", assets_a)
        # Unsigned output is deterministic byte-for-byte.
        self.assertEqual(assets_a, assets_b)
        self.assertEqual(result["assets"], sorted(expected_names))

        catalog = json.loads(assets_a["nactopus.json"])
        self.assertEqual(catalog["schema_version"], 1)
        self.assertEqual([p["id"] for p in catalog["packages"]], ["base", "hello"])
        self.assertEqual(catalog["repo"]["name"], "repo")
        self.assertIn("owner/repo", catalog["repo"]["url"])
        for entry in catalog["packages"]:
            self.assertIs(entry["example"], False)
            self.assertRegex(entry["sha256"], r"^[0-9a-f]{64}$")
            self.assertRegex(entry["payload_sha256"], r"^[0-9a-f]{64}$")
            self.assertTrue(
                entry["url"].startswith("https://github.com/owner/repo/releases/download/v1.0.0/")
            )
            self.assertTrue(entry["url"].endswith(f"{entry['id']}-{entry['version']}.tar.gz"))
        hello = next(p for p in catalog["packages"] if p["id"] == "hello")
        self.assertEqual(hello["entrypoint"], "payload/Main.qml")
        self.assertEqual(hello["depends"], [{"id": "base", "version": ">=1.10.0,<2.0.0"}])
        self.assertNotIn("lockstep", hello)
        self.assertNotIn("min_manager", hello)
        self.assertEqual(
            hello["changelog"], [{"version": "1.0.0", "notes": "- Initial hello release."}]
        )
        # SHA256SUMS is always present and covers everything except itself.
        sums = publish.parse_checksums(assets_a["SHA256SUMS"])
        self.assertEqual(set(sums), expected_names - {"SHA256SUMS"})
        for name, digest in sums.items():
            self.assertEqual(hashlib.sha256(assets_a[name]).hexdigest(), digest)
            self.assertEqual(publish._sha256(assets_a[name]), digest)
        # Independent consumer verification accepts an unsigned checksummed bundle.
        info = publish.verify_asset_bundle(
            assets_a, owner="owner", repo="repo", tag="v1.0.0",
            public_base="https://github.com",
        )
        self.assertIs(info["signed"], False)
        self.assertIsNone(info["fingerprint"])
        self.assertEqual(info["catalog"], catalog)
        self.assertEqual(
            info["asset_names"], sorted(expected_names)
        )
        # No temporary key files remain in the assets directory or repo.
        for path in list(a.iterdir()) + list(repo.rglob("*")):
            if path.is_file():
                self.assertNotIn(b"PRIVATE KEY", path.read_bytes()[:4096])
        # Archive reproduces the SDK's deterministic archive for the same
        # effective package.yml (with the release-note changelog inserted).
        import sdk.build as sdk_build
        hi_spec = publish.parse_package_source(repo / "packages/hello")
        hi_data = dict(hi_spec.data)
        hi_data["changelog"] = [{"version": "1.0.0", "notes": "- Initial hello release."}]
        temp_pkg = self.tmp / "sdk_equal"
        (temp_pkg / "payload").mkdir(parents=True)
        (temp_pkg / "package.yml").write_bytes(publish._serialize_package_yaml(hi_data))
        (temp_pkg / "payload/icon.png").write_bytes((repo / "packages/hello/payload/icon.png").read_bytes())
        (temp_pkg / "payload/Main.qml").write_bytes((repo / "packages/hello/payload/Main.qml").read_bytes())
        sdk_compiled = sdk_build.compile_package(temp_pkg)
        self.assertEqual(assets_a["hello-1.0.0.tar.gz"], sdk_compiled.archive_bytes)
        self.assertEqual(
            json.loads(assets_a["nactopus.json"])["packages"][1]["sha256"],
            hashlib.sha256(sdk_compiled.archive_bytes).hexdigest(),
        )

    def test_dry_run_optional_signing_fingerprint_and_invalid_key(self):
        repo = self.tmp / "repo"
        repo.mkdir()
        selected = make_repo(repo)
        argv = [
            "--repo-root", str(repo), "--packages", json.dumps(selected),
            "--tag", "v1.0.0", "--changelog", "CHANGELOG.md",
            "--repository", "owner/repo", "--initial-release",
        ]
        out_dir = self.tmp / "signed"
        key_tmp = self.tmp / "keytmp"
        key_tmp.mkdir()
        rc, result, _, err = run_cli(
            argv + ["--assets-dir", str(out_dir)],
            {
                "GH_TOKEN": "must-not-be-used",
                "NACTOPUS_SIGNING_KEY_PEM": self.key_pem,
                "TMPDIR": str(key_tmp),
            },
        )
        self.assertEqual(rc, 0, err)
        self.assertIn("publisher fingerprint:", err)
        self.assertIs(result["signed"], True)
        self.assertEqual(result["fingerprint"], self.fingerprint)
        self.assertEqual(list(key_tmp.iterdir()), [])
        assets = read_assets(out_dir)
        expected_names = {
            "SHA256SUMS", "base-1.10.0.tar.gz", "hello-1.0.0.tar.gz",
            "nactopus.json", "nactopus.json.sig", "publisher.pub",
        }
        self.assertEqual(set(assets), expected_names)
        sums = publish.parse_checksums(assets["SHA256SUMS"])
        self.assertEqual(set(sums), expected_names - {"SHA256SUMS"})
        for name, digest in sums.items():
            self.assertEqual(hashlib.sha256(assets[name]).hexdigest(), digest)
        fp = publish.verify_catalog_signature(
            assets["nactopus.json"], assets["nactopus.json.sig"], assets["publisher.pub"]
        )
        self.assertEqual(fp, result["fingerprint"])
        self.assertEqual(fp, self.fingerprint)
        self.assertRegex(fp, r"^[0-9a-f]{64}$")
        # Fingerprint equals openssl pkey -pubin -outform DER | sha256.
        der = subprocess.run(
            ["openssl", "pkey", "-pubin", "-outform", "DER"],
            input=assets["publisher.pub"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=True,
        ).stdout
        self.assertEqual(hashlib.sha256(der).hexdigest(), fp)
        info = publish.verify_asset_bundle(
            assets, owner="owner", repo="repo", tag="v1.0.0",
            public_base="https://github.com",
        )
        self.assertIs(info["signed"], True)
        self.assertEqual(info["fingerprint"], fp)
        for path in list(out_dir.iterdir()) + list(repo.rglob("*")):
            if path.is_file():
                self.assertNotIn(b"PRIVATE KEY", path.read_bytes()[:4096])

        # Nonempty invalid keys fail instead of silently producing unsigned output.
        weak_pem = openssl_key_pem(2048)
        bad_keys = {
            "garbage": "not a key",
            "public_only": self.pub_pem.decode("utf-8"),
            "whitespace": "   \n",
            "weak_rsa": weak_pem,
        }
        for label, bad_pem in bad_keys.items():
            with self.subTest(label=label):
                bad_dir = self.tmp / f"bad_{label}"
                bad_tmp = self.tmp / f"badtmp_{label}"
                bad_tmp.mkdir()
                rc, _, _, err = run_cli(
                    argv + ["--assets-dir", str(bad_dir)],
                    {"NACTOPUS_SIGNING_KEY_PEM": bad_pem, "TMPDIR": str(bad_tmp)},
                )
                self.assertNotEqual(rc, 0)
                self.assertIn("invalid signing key", err)
                self.assertIn("NACTOPUS_SIGNING_KEY_PEM", err)
                self.assertFalse(bad_dir.exists() and any(bad_dir.iterdir()))
                self.assertEqual(list(bad_tmp.iterdir()), [])

        # An explicitly empty environment value selects unsigned mode.
        empty_dir = self.tmp / "empty_key"
        rc, empty_result, _, err = run_cli(
            argv + ["--assets-dir", str(empty_dir)],
            {"NACTOPUS_SIGNING_KEY_PEM": ""},
        )
        self.assertEqual(rc, 0, err)
        self.assertIs(empty_result["signed"], False)
        self.assertIsNone(empty_result["fingerprint"])
        self.assertNotIn("nactopus.json.sig", read_assets(empty_dir))
        self.assertNotIn("publisher.pub", read_assets(empty_dir))

    def test_changelog_merge_older_notes_and_two_releases(self):
        repo = self.tmp / "repo"
        repo.mkdir()
        selected = make_repo(
            repo,
            hello_extra={"changelog": [{"version": "0.9.0", "notes": "- Older hello note."}]},
            base_extra={"changelog": [{"version": "0.8.0", "notes": "- Older base note."}]},
        )
        base_argv = [
            "--repo-root", str(repo), "--packages", json.dumps(selected),
            "--changelog", "CHANGELOG.md", "--repository", "owner/repo",
        ]
        first_dir = self.tmp / "first"
        rc, first, _, err = run_cli(
            base_argv + ["--tag", "v1.0.0", "--initial-release", "--assets-dir", str(first_dir)]
        )
        self.assertEqual(rc, 0, err)
        catalog1 = json.loads((first_dir / "nactopus.json").read_text())
        hello1 = next(p for p in catalog1["packages"] if p["id"] == "hello")
        self.assertEqual(
            hello1["changelog"],
            [
                {"version": "1.0.0", "notes": "- Initial hello release."},
                {"version": "0.9.0", "notes": "- Older hello note."},
            ],
        )

        # Release 2: hello updated, base unchanged with empty section.
        hello_data = package_data(
            "hello", "1.0.1", depends=[{"id": "base", "version": ">=1.10.0,<2.0.0"}],
            changelog=[{"version": "0.9.0", "notes": "- Older hello note."}],
        )
        write_package(repo, "packages/hello", hello_data)
        write_changelog(
            repo, "v1.0.1", {"hello": ("1.0.1", "- Second hello release."), "base": ("1.10.0", "")}
        )
        second_dir = self.tmp / "second"
        rc, second, _, err = run_cli(
            base_argv
            + [
                "--tag", "v1.0.1",
                "--prior-assets-dir", str(first_dir),
                "--assets-dir", str(second_dir),
            ]
        )
        self.assertEqual(rc, 0, err)
        catalog2 = json.loads((second_dir / "nactopus.json").read_text())
        hello2 = next(p for p in catalog2["packages"] if p["id"] == "hello")
        base2 = next(p for p in catalog2["packages"] if p["id"] == "base")
        self.assertEqual(
            hello2["changelog"],
            [
                {"version": "1.0.1", "notes": "- Second hello release."},
                {"version": "1.0.0", "notes": "- Initial hello release."},
                {"version": "0.9.0", "notes": "- Older hello note."},
            ],
        )
        # Unchanged package reproduces identical archive bytes and old notes.
        self.assertEqual(
            (first_dir / "base-1.10.0.tar.gz").read_bytes(),
            (second_dir / "base-1.10.0.tar.gz").read_bytes(),
        )
        self.assertEqual(
            base2["changelog"],
            [
                {"version": "1.10.0", "notes": "- Initial base release."},
                {"version": "0.8.0", "notes": "- Older base note."},
            ],
        )

        # Changed archive bytes at an existing ID/version are rejected.
        (repo / "packages/hello/payload/Main.qml").write_text(
            "import QtQuick 2.0\nItem { opacity: 0.5 }\n", encoding="utf-8"
        )
        write_changelog(
            repo, "v1.0.2",
            {"hello": ("1.0.1", "- Second hello release."), "base": ("1.10.0", "")},
        )
        rc, _, _, err = run_cli(
            base_argv + [
                "--tag", "v1.0.2", "--prior-assets-dir", str(second_dir),
                "--assets-dir", str(self.tmp / "bad_changed"),
            ]
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("changed", err)
        # Version regression is rejected.
        write_changelog(
            repo, "v1.0.2",
            {"hello": ("1.0.0", "- Initial hello release."), "base": ("1.10.0", "")},
        )
        write_package(
            repo, "packages/hello",
            package_data("hello", "1.0.0", depends=[{"id": "base", "version": ">=1.10.0,<2.0.0"}]),
        )
        rc, _, _, err = run_cli(
            base_argv + [
                "--tag", "v1.0.2", "--prior-assets-dir", str(second_dir),
                "--assets-dir", str(self.tmp / "bad_regression"),
            ]
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("regression", err)

        # No prior release requires --initial-release; initial with prior rejects.
        write_changelog(
            repo, "v1.0.3",
            {"hello": ("1.0.0", "- Initial hello release."), "base": ("1.10.0", "")},
        )
        rc, _, _, err = run_cli(
            base_argv + ["--tag", "v1.0.3", "--assets-dir", str(self.tmp / "no_prior")]
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("initial-release", err)
        rc, _, _, err = run_cli(
            base_argv + [
                "--tag", "v1.0.3", "--initial-release",
                "--prior-assets-dir", str(first_dir),
                "--assets-dir", str(self.tmp / "initial_with_prior"),
            ]
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("initial-release", err)

        # Missing prior package from complete snapshot is rejected.
        shutil.rmtree(repo / "packages/base")
        # Remove base section too, but complete snapshot scan also catches it.
        write_changelog(repo, "v1.0.3", {"hello": ("1.0.0", "")})
        rc, _, _, err = run_cli(
            base_argv + [
                "--packages", json.dumps(["packages/hello"]),
                "--tag", "v1.0.3", "--prior-assets-dir", str(first_dir),
                "--assets-dir", str(self.tmp / "missing_base"),
            ]
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("missing", err)

    def test_release_notes_and_complete_snapshot_validation(self):
        repo = self.tmp / "repo"
        repo.mkdir()
        selected = make_repo(repo)
        argv = [
            "--repo-root", str(repo), "--packages", json.dumps(selected),
            "--tag", "v1.0.0", "--changelog", "CHANGELOG.md",
            "--repository", "owner/repo", "--initial-release",
            "--assets-dir", str(self.tmp / "out"),
        ]
        cases = {
            "missing_release_heading": "# Changelog\n\n## v9.9.9\n\n### hello 1.0.0\n- x\n### base 1.10.0\n- y\n",
            "missing_section": "# Changelog\n\n## v1.0.0\n\nNotes\n\n### hello 1.0.0\n- x\n",
            "wrong_section_version": "# Changelog\n\n## v1.0.0\n\nNotes\n\n### hello 1.0.1\n- x\n### base 1.10.0\n- y\n",
            "duplicate_section": "# Changelog\n\n## v1.0.0\n\nNotes\n\n### hello 1.0.0\n- x\n### hello 1.0.0\n- z\n### base 1.10.0\n- y\n",
            "unknown_section": "# Changelog\n\n## v1.0.0\n\nNotes\n\n### hello 1.0.0\n- x\n### base 1.10.0\n- y\n### ghost 1.0.0\n- q\n",
            "malformed_section": "# Changelog\n\n## v1.0.0\n\nNotes\n\n### hello\n- x\n### base 1.10.0\n- y\n",
            "bad_tag": "# Changelog\n\n## v1.0.0\n\nNotes\n\n### hello 1.0.0\n- x\n### base 1.10.0\n- y\n",
        }
        (repo / "CHANGELOG.md").write_text(
            "# Changelog\n\n## v1.0.0\n\nNotes\n\n### hello 1.0.0\n- x\n### base 1.10.0\n- y\n",
            encoding="utf-8",
        )
        for label, text in cases.items():
            with self.subTest(label=label):
                (repo / "CHANGELOG.md").write_text(text, encoding="utf-8")
                if label == "bad_tag":
                    bad_argv = list(argv)
                    bad_argv[bad_argv.index("--tag") + 1] = "1.0.0"
                else:
                    bad_argv = argv
                rc, _, _, err = run_cli(bad_argv)
                self.assertNotEqual(rc, 0)
        # Restore valid notes; add an unselected package source.
        make_repo(repo)
        extra = write_package(repo, "packages/unselected", package_data("unselected", "1.0.0", category="utility"))
        rc, _, _, err = run_cli(argv)
        self.assertNotEqual(rc, 0)
        self.assertIn("unselected", err)
        shutil.rmtree(extra)
        # Unsafe package/changelog paths.
        for bad in ("../elsewhere", "/abs/path", "packages\\hello"):
            rc, _, _, err = run_cli([*argv[: argv.index("--packages") + 1], json.dumps([bad]), *argv[argv.index("--changelog") :]])
            self.assertNotEqual(rc, 0)
        rc, _, _, err = run_cli(
            [*argv[: argv.index("--changelog") + 1], "../CHANGELOG.md", *argv[argv.index("--repository") :]]
        )
        self.assertNotEqual(rc, 0)
        # Contradictory package.yml current changelog vs release section.
        write_package(
            repo, "packages/base",
            package_data("base", "1.10.0", category="utility", changelog=[{"version": "1.10.0", "notes": "- Different"}]),
        )
        rc, _, _, err = run_cli(argv)
        self.assertNotEqual(rc, 0)
        self.assertIn("contradict", err)

    def test_tag_checkout_check_and_init_repo_scaffold(self):
        import init_repo
        repo = self.tmp / "repo"
        repo.mkdir()
        selected = make_repo(repo)
        init_git(repo, "v1.0.0")
        argv = [
            "--repo-root", str(repo), "--packages", json.dumps(selected),
            "--tag", "v1.0.0", "--changelog", "CHANGELOG.md",
            "--repository", "owner/repo", "--initial-release",
            "--assets-dir", str(self.tmp / "out"),
        ]
        rc, res, _, err = run_cli(argv)
        self.assertEqual(rc, 0, err)
        # A missing tag fails the exact-tag checkout check.
        rc, _, _, err = run_cli(
            [*argv[: argv.index("--tag") + 1], "v9.9.9", *argv[argv.index("--tag") + 2 :]]
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("tag check", err)
        # HEAD advanced past the tagged commit fails.
        (repo / "extra.txt").write_text("x", encoding="utf-8")
        subprocess.run(["git", "-C", str(repo), "add", "extra.txt"], check=True)
        subprocess.run(
            ["git", "-C", str(repo), "commit", "-qm", "ahead"], check=True,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        rc, _, _, err = run_cli(argv)
        self.assertNotEqual(rc, 0)
        self.assertIn("tag check", err)

        scaffold = self.tmp / "scaffold"
        sha = "a" * 40
        rc = init_repo.main([
            str(scaffold), "--name", "Scaffold", "--maintainer", "alice",
            "--url", "https://example.invalid/repo/index.json",
            "--action-ref", sha, "--packages", '["packages/base","packages/hello"]',
        ])
        self.assertEqual(rc, 0)
        self.assertTrue((scaffold / "packages/.gitkeep").is_file())
        self.assertTrue((scaffold / ".github/workflows/validate.yml").is_file())
        self.assertTrue((scaffold / ".github/workflows/publish.yml").is_file())
        self.assertTrue((scaffold / "CHANGELOG.md").is_file())
        wf = (scaffold / ".github/workflows/publish.yml").read_text()
        self.assertIn(f"uses: rootedetc/Nactopus@{sha}", wf)
        self.assertIn('packages: \'["packages/base", "packages/hello"]\'', wf)
        self.assertIn("draft_only: 'false'", wf)
        self.assertIn("optional", wf.lower())
        readme_text = (scaffold / "README.md").read_text()
        self.assertIn("unsigned by default", readme_text)
        self.assertIn("Signing is optional", readme_text)
        self.assertIn("draft_only", readme_text)
        self.assertNotEqual(init_repo.main([
            str(self.tmp / "badref"), "--name", "N", "--maintainer", "m",
            "--action-ref", "abc",
        ]), 0)

    def test_verification_rejects_tampering_and_bad_archives(self):
        repo = self.tmp / "repo"
        repo.mkdir()
        selected = make_repo(repo)
        out = self.tmp / "out"
        rc, result, _, err = run_cli([
            "--repo-root", str(repo), "--packages", json.dumps(selected),
            "--tag", "v1.0.0", "--changelog", "CHANGELOG.md",
            "--repository", "owner/repo", "--initial-release",
            "--assets-dir", str(out),
        ], {"NACTOPUS_SIGNING_KEY_PEM": self.key_pem})
        self.assertEqual(rc, 0, err)
        self.assertIs(result["signed"], True)
        base_assets = read_assets(out)
        kwargs = dict(owner="owner", repo="repo", tag="v1.0.0", public_base="https://github.com")
        self.assertIs(publish.verify_asset_bundle(base_assets, **kwargs)["signed"], True)

        def tampered(name, mutate):
            files = dict(base_assets)
            files[name] = mutate(files[name])
            return files

        cases = {
            "catalog": tampered("nactopus.json", lambda b: b + b" "),
            "signature": tampered("nactopus.json.sig", lambda b: b[:-1] + bytes([b[-1] ^ 1])),
            "checksum": tampered("SHA256SUMS", lambda b: b + b"0" * 64 + b"  x\n"),
            "archive": tampered("hello-1.0.0.tar.gz", lambda b: b + b"junk"),
            "missing": {k: v for k, v in base_assets.items() if k != "publisher.pub"},
            "extra": {**base_assets, "nactopus-release.json": b"{}"},
            "sum_digest": tampered("SHA256SUMS", lambda b: b.replace(b"  base-1.10.0.tar.gz", b"  base-1.10.0.tar.gz".replace(b"base", b"BASE"))),
        }
        for label, files in cases.items():
            with self.subTest(label=label):
                with self.assertRaises(publish.PublisherError):
                    publish.verify_asset_bundle(files, **kwargs)

        # Unsigned bundles verify checksums only and reject partial signature
        # metadata or tampered bytes.
        unsigned_out = self.tmp / "unsigned_out"
        rc, unsigned_result, _, err = run_cli([
            "--repo-root", str(repo), "--packages", json.dumps(selected),
            "--tag", "v1.0.0", "--changelog", "CHANGELOG.md",
            "--repository", "owner/repo", "--initial-release",
            "--assets-dir", str(unsigned_out),
        ])
        self.assertEqual(rc, 0, err)
        self.assertIs(unsigned_result["signed"], False)
        unsigned_assets = read_assets(unsigned_out)
        self.assertNotIn("nactopus.json.sig", unsigned_assets)
        self.assertNotIn("publisher.pub", unsigned_assets)
        unsigned_info = publish.verify_asset_bundle(unsigned_assets, **kwargs)
        self.assertIs(unsigned_info["signed"], False)
        self.assertIsNone(unsigned_info["fingerprint"])
        unsigned_bad = {
            "catalog": {**unsigned_assets, "nactopus.json": unsigned_assets["nactopus.json"] + b" "},
            "signature_only": {**unsigned_assets, "nactopus.json.sig": b"x"},
            "public_key_only": {**unsigned_assets, "publisher.pub": b"x"},
            "extra": {**unsigned_assets, "nactopus-release.json": b"{}"},
        }
        for label, files in unsigned_bad.items():
            with self.subTest(label=f"unsigned_{label}"):
                with self.assertRaises(publish.PublisherError):
                    publish.verify_asset_bundle(files, **kwargs)

        # Bad archive members: traversal, symlink, duplicate, undeclared root,
        # and missing hook.
        def make_tar(entries):
            buf = io.BytesIO()
            with tarfile.open(fileobj=buf, mode="w:gz", format=tarfile.USTAR_FORMAT) as tar:
                for name, data, kind in entries:
                    info = tarfile.TarInfo(name)
                    if kind == "dir":
                        info.type = tarfile.DIRTYPE
                        info.mode = 0o755
                        tar.addfile(info)
                    elif kind == "link":
                        info.type = tarfile.SYMTYPE
                        info.linkname = data
                        info.mode = 0o777
                        tar.addfile(info)
                    else:
                        info.type = tarfile.REGTYPE
                        info.mode = 0o644
                        info.size = len(data)
                        tar.addfile(info, io.BytesIO(data))
            return buf.getvalue()

        manifest = json.loads(publish.inspect_archive(base_assets["hello-1.0.0.tar.gz"], "x")[0]["manifest.json"])
        mbytes = json.dumps(manifest, indent=2, ensure_ascii=False).encode() + b"\n"
        bad_archives = [
            [("payload", None, "dir"), ("manifest.json", mbytes, "reg"), ("../evil", b"x", "reg")],
            [("payload", None, "dir"), ("manifest.json", mbytes, "reg"), ("link", "manifest.json", "link")],
            [("payload", None, "dir"), ("manifest.json", mbytes, "reg"), ("manifest.json", mbytes, "reg")],
            [("payload", None, "dir"), ("manifest.json", mbytes, "reg"), ("README.md", b"x", "reg")],
        ]
        for entries in bad_archives:
            with self.subTest(entries=[e[0] for e in entries]):
                with self.assertRaises(publish.PublisherError):
                    publish.inspect_archive(make_tar(entries), "bad.tar.gz")

        # Dependency closure verification.
        catalog = json.loads(base_assets["nactopus.json"])
        packages = catalog["packages"]
        publish.validate_catalog_dependencies(packages, "catalog")
        missing_dep = json.loads(json.dumps(packages))
        hello = next(p for p in missing_dep if p["id"] == "hello")
        hello["depends"][0]["id"] = "ghost"
        with self.assertRaises(publish.PublisherError):
            publish.validate_catalog_dependencies(missing_dep, "catalog")
        unsatisfied = json.loads(json.dumps(packages))
        hello = next(p for p in unsatisfied if p["id"] == "hello")
        hello["depends"][0]["version"] = ">=99.0.0"
        with self.assertRaises(publish.PublisherError):
            publish.validate_catalog_dependencies(unsatisfied, "catalog")
        lock_bad = json.loads(json.dumps(packages))
        hello = next(p for p in lock_bad if p["id"] == "hello")
        hello["lockstep"] = ["base"]
        with self.assertRaises(publish.PublisherError):
            publish.validate_catalog_dependencies(lock_bad, "catalog")
        # Lockstep matching version passes.
        lock_ok = json.loads(json.dumps(packages))
        for p in lock_ok:
            p["version"] = "1.0.0"
        hello = next(p for p in lock_ok if p["id"] == "hello")
        hello["depends"][0]["version"] = "=1.0.0"
        hello["lockstep"] = ["base"]
        publish.validate_catalog_dependencies(lock_ok, "catalog")

    def test_release_rejects_invalid_keys_and_key_cleanup(self):
        repo = self.tmp / "repo"
        repo.mkdir()
        selected = make_repo(repo)
        init_git(repo, "v1.0.0")
        fake = FakeGitHub().start()
        try:
            weak_pem = openssl_key_pem(2048)
            argv = [
                "--repo-root", str(repo), "--packages", json.dumps(selected),
                "--tag", "v1.0.0", "--changelog", "CHANGELOG.md",
                "--repository", "owner/repo", "--initial-release",
                "--no-dry-run", "--api-url", fake.api_url, "--server-url", fake.api_url,
                "--assets-dir", str(self.tmp / "out"),
            ]
            rc, _, _, err = run_cli(argv, {
                "GH_TOKEN": "test-token", "NACTOPUS_SIGNING_KEY_PEM": weak_pem,
            })
            self.assertNotEqual(rc, 0)
            self.assertIn("RSA-3072", err)
            self.assertIn("invalid signing key", err)
            rc, _, _, err = run_cli(argv, {
                "GH_TOKEN": "test-token", "NACTOPUS_SIGNING_KEY_PEM": "not a key",
            })
            self.assertNotEqual(rc, 0)
            self.assertIn("invalid signing key", err)
            self.assertEqual(fake.mutations, [])
            # GH_TOKEN is still required for live publication, but no signing
            # key is required by default.
            rc, _, _, err = run_cli(argv, {})
            self.assertNotEqual(rc, 0)
            self.assertIn("GH_TOKEN", err)
            self.assertEqual(fake.mutations, [])
            # Dry-run ignores hostile GH_TOKEN and never contacts the fake server;
            # no key produces unsigned output, while an invalid key still fails.
            dry_argv = argv[: argv.index("--no-dry-run")] + argv[argv.index("--no-dry-run") + 1 :]
            dry_out = self.tmp / "dry_unsigned"
            rc, result, _, err = run_cli(
                [
                    *dry_argv[: dry_argv.index("--assets-dir") + 1],
                    str(dry_out),
                ],
                {"GH_TOKEN": "bad", "NACTOPUS_SIGNING_KEY_PEM": ""},
            )
            self.assertEqual(rc, 0, err)
            self.assertIs(result["signed"], False)
            self.assertIsNone(result["fingerprint"])
            self.assertNotIn("nactopus.json.sig", read_assets(dry_out))
            rc, _, _, err = run_cli(
                [*dry_argv[: dry_argv.index("--assets-dir") + 1], str(self.tmp / "dry_bad")],
                {"NACTOPUS_SIGNING_KEY_PEM": "bad"},
            )
            self.assertNotEqual(rc, 0)
            self.assertIn("invalid signing key", err)
            self.assertEqual(fake.mutations, [])
            # Valid optional key signs and cleans temporary files.
            signed_out = self.tmp / "dry_signed"
            signed_tmp = self.tmp / "dry_tmp"
            signed_tmp.mkdir()
            rc, result, _, err = run_cli(
                [*dry_argv[: dry_argv.index("--assets-dir") + 1], str(signed_out)],
                {"NACTOPUS_SIGNING_KEY_PEM": self.key_pem, "TMPDIR": str(signed_tmp)},
            )
            self.assertEqual(rc, 0, err)
            self.assertIs(result["signed"], True)
            self.assertEqual(result["fingerprint"], self.fingerprint)
            self.assertEqual(list(signed_tmp.iterdir()), [])
            for path in list(signed_out.iterdir()) + list(repo.rglob("*")):
                if path.is_file():
                    self.assertNotIn(b"PRIVATE KEY", path.read_bytes()[:4096])
            self.assertEqual(fake.mutations, [])
        finally:
            fake.stop()

    def test_local_signed_to_unsigned_downgrade_rejected(self):
        repo = self.tmp / "repo"
        repo.mkdir()
        selected = make_repo(repo)
        base_argv = [
            "--repo-root", str(repo), "--packages", json.dumps(selected),
            "--changelog", "CHANGELOG.md", "--repository", "owner/repo",
        ]
        signed_dir = self.tmp / "signed_v1"
        rc, result, _, err = run_cli(
            base_argv + [
                "--tag", "v1.0.0", "--initial-release",
                "--assets-dir", str(signed_dir),
            ],
            {"NACTOPUS_SIGNING_KEY_PEM": self.key_pem},
        )
        self.assertEqual(rc, 0, err)
        self.assertIs(result["signed"], True)
        # Next tag with the same package contents.
        write_changelog(
            repo, "v1.0.1",
            {"hello": ("1.0.0", "- Initial hello release."), "base": ("1.10.0", "- Initial base release.")},
        )
        unsigned_next = self.tmp / "unsigned_v2"
        rc, _, _, err = run_cli(
            base_argv + [
                "--tag", "v1.0.1", "--prior-assets-dir", str(signed_dir),
                "--assets-dir", str(unsigned_next),
            ]
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("signed-to-unsigned", err)
        self.assertIn("NACTOPUS_SIGNING_KEY_PEM", err)
        self.assertFalse(unsigned_next.exists() and any(unsigned_next.iterdir()))
        # Providing the key preserves the signed chain.
        signed_next = self.tmp / "signed_v2"
        rc, result2, _, err = run_cli(
            base_argv + [
                "--tag", "v1.0.1", "--prior-assets-dir", str(signed_dir),
                "--assets-dir", str(signed_next),
            ],
            {"NACTOPUS_SIGNING_KEY_PEM": self.key_pem},
        )
        self.assertEqual(rc, 0, err)
        self.assertIs(result2["signed"], True)
        self.assertIn("nactopus.json.sig", read_assets(signed_next))
        self.assertIn("publisher.pub", read_assets(signed_next))


class LivePublisherTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._key_tmp = tempfile.TemporaryDirectory()
        cls.key_path = Path(cls._key_tmp.name) / "key.pem"
        publish._openssl(
            [
                "genpkey", "-algorithm", "RSA", "-pkeyopt",
                "rsa_keygen_bits:3072", "-out", str(cls.key_path),
            ],
            what="test key",
        )
        cls.key_pem = cls.key_path.read_text(encoding="utf-8")
        cls.pub_pem = publish.export_public_pem(cls.key_path)

    @classmethod
    def tearDownClass(cls):
        cls._key_tmp.cleanup()

    def setUp(self):
        self.tmp_obj = tempfile.TemporaryDirectory()
        self.tmp = Path(self.tmp_obj.name)
        self.repo = self.tmp / "repo"
        self.repo.mkdir()
        self.selected = make_repo(self.repo)
        init_git(self.repo, "v1.0.0")
        self.fake = FakeGitHub().start()
        self.env = {
            "GH_TOKEN": "test-token",
            "NACTOPUS_SIGNING_KEY_PEM": self.key_pem,
        }
        self.base_argv = [
            "--repo-root", str(self.repo),
            "--packages", json.dumps(self.selected),
            "--tag", "v1.0.0",
            "--changelog", "CHANGELOG.md",
            "--repository", "owner/repo",
            "--api-url", self.fake.api_url,
            "--server-url", self.fake.api_url,
            "--no-dry-run",
            "--assets-dir", str(self.tmp / "out"),
        ]

    def tearDown(self):
        self.fake.stop()
        self.tmp_obj.cleanup()

    def test_initial_release_draft_upload_verify_publish_and_public(self):
        rc, result, out, err = run_cli(
            self.base_argv + ["--initial-release"], self.env
        )
        self.assertEqual(rc, 0, err)
        self.assertEqual(result["mode"], "draft")
        self.assertEqual(result["release_url"], f"{self.fake.api_url}/owner/repo/releases/tag/v1.0.0")
        rel = self.fake.release("v1.0.0")
        self.assertFalse(rel["draft"])
        self.assertFalse(rel["prerelease"])
        self.assertEqual(self.fake.latest_tag, "v1.0.0")
        names = {a["name"] for a in rel["_assets"]}
        self.assertIn("nactopus.json", names)
        self.assertIn("nactopus.json.sig", names)
        self.assertIn("publisher.pub", names)
        self.assertIn("SHA256SUMS", names)
        self.assertIn("hello-1.0.0.tar.gz", names)
        self.assertIn("base-1.10.0.tar.gz", names)
        self.assertNotIn("nactopus-release.json", names)
        self.assertEqual(
            [m[0] for m in self.fake.mutations].count("create"), 1
        )
        self.assertEqual([m[0] for m in self.fake.mutations].count("patch"), 1)
        self.assertFalse(any(m[0] == "delete" for m in self.fake.mutations))
        # Catalog URLs point at the local server base and public bytes verify.
        cat = json.loads(self.fake.release_bytes("v1.0.0")["nactopus.json"])
        for p in cat["packages"]:
            self.assertTrue(
                p["url"].startswith(f"{self.fake.api_url}/owner/repo/releases/download/v1.0.0/")
            )
        self.assertEqual(
            self.fake.release_bytes("v1.0.0")["nactopus.json"],
            (self.tmp / "out" / "nactopus.json").read_bytes(),
        )
        # Reattempting default flow on published release refuses to rewrite.
        self.fake.mutations.clear()
        rc, _, _, err = run_cli(self.base_argv, self.env)
        self.assertNotEqual(rc, 0)
        self.assertIn("already published", err)
        self.assertEqual(self.fake.mutations, [])

        # release-published mode verifies/attaches without PATCHing metadata.
        base = self.fake.release("v1.0.0")
        base["name"] = "Custom published name"
        base["body"] = "Custom published notes"
        patches_before = len(self.fake.patches)
        mutations_before = len(self.fake.mutations)
        rc, result2, _, err = run_cli(
            self.base_argv + ["--release-published"], self.env
        )
        self.assertEqual(rc, 0, err)
        self.assertEqual(result2["mode"], "release_published")
        self.assertEqual(len(self.fake.patches), patches_before)
        self.assertEqual(len(self.fake.mutations), mutations_before)
        self.assertEqual(self.fake.release("v1.0.0")["name"], "Custom published name")
        # release-published requires an existing published release.
        subprocess.run(
            ["git", "-C", str(self.repo), "commit", "--allow-empty", "-qm", "next"],
            check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        subprocess.run(
            ["git", "-C", str(self.repo), "tag", "v1.9.9"], check=True,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        rc, _, _, err = run_cli(
            [
                *self.base_argv[: self.base_argv.index("--tag") + 1],
                "v1.9.9",
                *self.base_argv[self.base_argv.index("--tag") + 2:],
                "--release-published",
            ],
            self.env,
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("requires an existing release", err)

    def test_second_release_prior_verification_and_tag_rules(self):
        rc, _, _, err = run_cli(self.base_argv + ["--initial-release"], self.env)
        self.assertEqual(rc, 0, err)
        prior_assets = self.fake.release_bytes("v1.0.0")
        prior_base_archive = prior_assets["base-1.10.0.tar.gz"]
        prior_release_mutations = len(self.fake.mutations)

        # Update hello, keep base unchanged (empty section).
        write_package(
            self.repo,
            "packages/hello",
            package_data("hello", "1.0.1", depends=[{"id": "base", "version": ">=1.10.0,<2.0.0"}]),
        )
        write_changelog(
            self.repo, "v1.0.1",
            {"hello": ("1.0.1", "- Second release."), "base": ("1.10.0", "")},
        )
        git_tag_head(self.repo, "v1.0.1")
        argv2 = [
            "--repo-root", str(self.repo),
            "--packages", json.dumps(self.selected),
            "--tag", "v1.0.1", "--changelog", "CHANGELOG.md",
            "--repository", "owner/repo",
            "--api-url", self.fake.api_url, "--server-url", self.fake.api_url,
            "--no-dry-run", "--assets-dir", str(self.tmp / "out2"),
        ]
        rc, result, _, err = run_cli(argv2, self.env)
        self.assertEqual(rc, 0, err)
        self.assertEqual(result["release_url"], f"{self.fake.api_url}/owner/repo/releases/tag/v1.0.1")
        self.assertEqual(self.fake.latest_tag, "v1.0.1")
        bytes2 = self.fake.release_bytes("v1.0.1")
        self.assertEqual(bytes2["base-1.10.0.tar.gz"], prior_base_archive)
        cat2 = json.loads(bytes2["nactopus.json"])
        hello = next(p for p in cat2["packages"] if p["id"] == "hello")
        self.assertEqual(hello["version"], "1.0.1")
        self.assertEqual(hello["changelog"][0], {"version": "1.0.1", "notes": "- Second release."})
        self.assertEqual(hello["changelog"][1], {"version": "1.0.0", "notes": "- Initial hello release."})
        # Prior release assets were not rewritten.
        prior_now = self.fake.release_bytes("v1.0.0")
        self.assertEqual(prior_now["nactopus.json"], prior_assets["nactopus.json"])
        self.assertEqual(
            len([m for m in self.fake.mutations if m[1] == "v1.0.0"]),
            len([m for m in self.fake.mutations[:prior_release_mutations] if m[1] == "v1.0.0"]),
        )

        # Changed archive bytes at an existing ID/version reject before
        # creating anything (same release note, changed payload).
        self.fake.mutations.clear()
        (self.repo / "packages/hello/payload/Main.qml").write_text(
            "import QtQuick 2.0\nItem { width: 1 }\n", encoding="utf-8"
        )
        write_changelog(
            self.repo, "v1.0.2",
            {"hello": ("1.0.1", "- Second release."), "base": ("1.10.0", "")},
        )
        git_tag_head(self.repo, "v1.0.2")
        argv3 = list(argv2)
        argv3[argv3.index("--tag") + 1] = "v1.0.2"
        argv3[argv3.index("--assets-dir") + 1] = str(self.tmp / "out3")
        rc, _, _, err = run_cli(argv3, self.env)
        self.assertNotEqual(rc, 0)
        self.assertIn("changed archive bytes", err)
        self.assertEqual(self.fake.mutations, [])
        # Tag version regression rejects too.
        rc, _, _, err = run_cli(
            [
                *argv3[: argv3.index("--tag") + 1], "v1.0.0",
                *argv3[argv3.index("--tag") + 2 :],
            ],
            self.env,
        )
        self.assertNotEqual(rc, 0)
        self.assertEqual(self.fake.mutations, [])
        # Missing prior package/complete snapshot.
        rc, _, _, err = run_cli(
            [
                *argv3[: argv3.index("--packages") + 1], json.dumps(["packages/hello"]),
                *argv3[argv3.index("--packages") + 2 :],
            ],
            self.env,
        )
        self.assertNotEqual(rc, 0)
        self.assertEqual(self.fake.mutations, [])

    def test_partial_draft_failure_retry_resume_and_collision(self):
        self.fake.fail_uploads["hello-1.0.0.tar.gz"] = 1
        rc, _, _, err = run_cli(self.base_argv + ["--initial-release"], self.env)
        self.assertNotEqual(rc, 0)
        self.assertIn("failed asset 'hello-1.0.0.tar.gz'", err)
        rel = self.fake.release("v1.0.0")
        self.assertTrue(rel["draft"])
        self.assertFalse(rel["published_at"] is not None and not rel["draft"])
        self.assertIn("base-1.10.0.tar.gz", {a["name"] for a in rel["_assets"]})
        self.assertNotIn("hello-1.0.0.tar.gz", {a["name"] for a in rel["_assets"]})
        uploads_before = len(self.fake.uploads)
        # Retry resumes identical owned draft; existing assets are not reuploaded.
        rc, result, _, err = run_cli(self.base_argv + ["--initial-release"], self.env)
        self.assertEqual(rc, 0, err)
        self.assertFalse(self.fake.release("v1.0.0")["draft"])
        self.assertEqual(len(self.fake.releases), 1)
        self.assertEqual(len([m for m in self.fake.mutations if m[0] == "create"]), 1)
        # Existing assets were not re-uploaded; only the missing ones were.
        retry_uploads = [u[1] for u in self.fake.uploads[uploads_before:]]
        self.assertEqual(
            set(retry_uploads),
            {"hello-1.0.0.tar.gz", "nactopus.json", "nactopus.json.sig", "publisher.pub"},
        )
        self.assertNotIn("SHA256SUMS", retry_uploads)
        self.assertNotIn("base-1.10.0.tar.gz", retry_uploads)

        # Fresh fixture for tampered existing draft asset collision and tamper.
        self.fake.stop()
        self.fake = FakeGitHub().start()
        self.base_argv[self.base_argv.index("--api-url") + 1] = self.fake.api_url
        self.base_argv[self.base_argv.index("--server-url") + 1] = self.fake.api_url
        self.fake.fail_uploads["nactopus.json"] = 1
        rc, _, _, err = run_cli(self.base_argv + ["--initial-release"], self.env)
        self.assertNotEqual(rc, 0)
        self.assertTrue(self.fake.release("v1.0.0")["draft"])
        # Tamper an already uploaded asset in the server fixture; retry must
        # reject collision and never overwrite it.
        rel = self.fake.release("v1.0.0")
        target = next(a for a in rel["_assets"] if a["name"] == "SHA256SUMS")
        original = self.fake.assets[target["id"]]
        self.fake.assets[target["id"]] = b"tampered"
        mutations_before = len(self.fake.mutations)
        rc, _, _, err = run_cli(self.base_argv + ["--initial-release"], self.env)
        self.assertNotEqual(rc, 0)
        self.assertIn("collision", err)
        self.assertIn("SHA256SUMS", err)
        self.assertEqual(self.fake.assets[target["id"]], b"tampered")
        self.assertEqual(len(self.fake.mutations), mutations_before)
        self.assertTrue(self.fake.release("v1.0.0")["draft"])
        # Fix fixture and retry succeeds.
        self.fake.assets[target["id"]] = original
        rc, _, _, err = run_cli(self.base_argv + ["--initial-release"], self.env)
        self.assertEqual(rc, 0, err)

    def test_wrong_owner_and_tampered_draft_and_public_failure(self):
        # Wrong owner draft collision.
        self.fake.seed_release("v1.0.0", draft=True, author="someone-else",
                               name="v1.0.0", body="Release notes for v1.0.0.\n\n### hello 1.0.0\n\n- Initial hello release.\n\n### base 1.10.0\n\n- Initial base release.")
        rc, _, _, err = run_cli(self.base_argv + ["--initial-release"], self.env)
        self.assertNotEqual(rc, 0)
        self.assertIn("another publisher", err)
        self.assertEqual(self.fake.mutations, [])

        # Tampered asset uploaded by server is detected before publishing.
        self.fake.stop()
        self.fake = FakeGitHub().start()
        self.base_argv[self.base_argv.index("--api-url") + 1] = self.fake.api_url
        self.base_argv[self.base_argv.index("--server-url") + 1] = self.fake.api_url
        self.fake.tamper_uploads["hello-1.0.0.tar.gz"] = b"tampered"
        rc, _, _, err = run_cli(self.base_argv + ["--initial-release"], self.env)
        self.assertNotEqual(rc, 0)
        self.assertIn("hello-1.0.0.tar.gz", err)
        self.assertTrue(self.fake.release("v1.0.0")["draft"])
        self.assertEqual(self.fake.patches, [])

        # Public verification failure after publish flags source unavailable.
        self.fake.stop()
        self.fake = FakeGitHub().start()
        self.fake.public_tamper["latest:nactopus.json"] = b"{}"
        self.base_argv[self.base_argv.index("--api-url") + 1] = self.fake.api_url
        self.base_argv[self.base_argv.index("--server-url") + 1] = self.fake.api_url
        rc, _, out, err = run_cli(self.base_argv + ["--initial-release"], self.env)
        self.assertNotEqual(rc, 0)
        self.assertIn("source unavailable", err)
        rel = self.fake.release("v1.0.0")
        self.assertFalse(rel["draft"])
        self.assertNotIn('"ok": true', out)

    def test_live_unsigned_release_without_signing_key_and_second_release(self):
        unsigned_env = {"GH_TOKEN": "test-token"}
        rc, result, _, err = run_cli(
            self.base_argv + ["--initial-release"], unsigned_env
        )
        self.assertEqual(rc, 0, err)
        self.assertEqual(result["mode"], "draft")
        self.assertIs(result["signed"], False)
        self.assertIsNone(result["fingerprint"])
        rel = self.fake.release("v1.0.0")
        self.assertFalse(rel["draft"])
        self.assertEqual(self.fake.latest_tag, "v1.0.0")
        expected = {
            "SHA256SUMS", "base-1.10.0.tar.gz", "hello-1.0.0.tar.gz",
            "nactopus.json",
        }
        assets = self.fake.release_bytes("v1.0.0")
        self.assertEqual(set(assets), expected)
        self.assertNotIn("nactopus.json.sig", assets)
        self.assertNotIn("publisher.pub", assets)
        info = publish.verify_asset_bundle(
            assets, owner="owner", repo="repo", tag="v1.0.0",
            public_base=self.fake.api_url,
        )
        self.assertIs(info["signed"], False)
        self.assertIsNone(info["fingerprint"])
        sums = publish.parse_checksums(assets["SHA256SUMS"])
        self.assertEqual(set(sums), expected - {"SHA256SUMS"})
        for name, digest in sums.items():
            self.assertEqual(hashlib.sha256(assets[name]).hexdigest(), digest)

        write_package(
            self.repo,
            "packages/hello",
            package_data("hello", "1.0.1", depends=[{"id": "base", "version": ">=1.10.0,<2.0.0"}]),
        )
        write_changelog(
            self.repo, "v1.0.1",
            {"hello": ("1.0.1", "- Second unsigned release."), "base": ("1.10.0", "")},
        )
        git_tag_head(self.repo, "v1.0.1")
        argv2 = [
            *self.base_argv[: self.base_argv.index("--tag") + 1],
            "v1.0.1",
            *self.base_argv[self.base_argv.index("--tag") + 2 :],
        ]
        argv2[argv2.index("--assets-dir") + 1] = str(self.tmp / "out2")
        rc, result2, _, err = run_cli(argv2, unsigned_env)
        self.assertEqual(rc, 0, err)
        self.assertIs(result2["signed"], False)
        self.assertIsNone(result2["fingerprint"])
        self.assertEqual(self.fake.latest_tag, "v1.0.1")
        assets2 = self.fake.release_bytes("v1.0.1")
        self.assertEqual(
            set(assets2),
            {"SHA256SUMS", "base-1.10.0.tar.gz", "hello-1.0.1.tar.gz", "nactopus.json"},
        )
        self.assertNotIn("nactopus.json.sig", assets2)
        self.assertNotIn("publisher.pub", assets2)
        self.assertEqual(
            assets2["base-1.10.0.tar.gz"], assets["base-1.10.0.tar.gz"]
        )

    def test_live_signed_to_unsigned_downgrade_rejected(self):
        rc, result, _, err = run_cli(
            self.base_argv + ["--initial-release"], self.env
        )
        self.assertEqual(rc, 0, err)
        self.assertIs(result["signed"], True)
        mutations_before = len(self.fake.mutations)
        write_package(
            self.repo,
            "packages/hello",
            package_data("hello", "1.0.1", depends=[{"id": "base", "version": ">=1.10.0,<2.0.0"}]),
        )
        write_changelog(
            self.repo, "v1.0.1",
            {"hello": ("1.0.1", "- Next signed release."), "base": ("1.10.0", "")},
        )
        git_tag_head(self.repo, "v1.0.1")
        argv2 = [
            *self.base_argv[: self.base_argv.index("--tag") + 1],
            "v1.0.1",
            *self.base_argv[self.base_argv.index("--tag") + 2 :],
        ]
        argv2[argv2.index("--assets-dir") + 1] = str(self.tmp / "out2")
        rc, _, _, err = run_cli(argv2, {"GH_TOKEN": "test-token"})
        self.assertNotEqual(rc, 0)
        self.assertIn("signed-to-unsigned", err)
        self.assertIn("NACTOPUS_SIGNING_KEY_PEM", err)
        self.assertEqual(len(self.fake.mutations), mutations_before)
        self.assertNotIn("v1.0.1", [r["tag_name"] for r in self.fake.releases])

    def test_draft_only_uploads_and_verifies_without_publishing(self):
        dry_argv = (
            self.base_argv[: self.base_argv.index("--no-dry-run")]
            + self.base_argv[self.base_argv.index("--no-dry-run") + 1 :]
        )
        # Conflicting modes are rejected before any API mutation.
        conflict_cases = [
            (
                dry_argv + ["--draft-only", "--initial-release"],
                {"GH_TOKEN": "test-token"},
                "dry_run",
            ),
            (
                self.base_argv + ["--draft-only", "--release-published", "--initial-release"],
                self.env,
                "cannot be combined",
            ),
            (
                self.base_argv + ["--draft-only", "--mode", "draft", "--initial-release"],
                self.env,
                "cannot be combined",
            ),
            (
                self.base_argv + ["--initial-release"],
                {
                    "GH_TOKEN": "test-token",
                    "INPUT_DRAFT_ONLY": "true",
                    "INPUT_RELEASE_PUBLISHED": "true",
                },
                "cannot be combined",
            ),
        ]
        for argv, env, needle in conflict_cases:
            with self.subTest(argv=argv, needle=needle):
                rc, _, _, err = run_cli(argv, env)
                self.assertNotEqual(rc, 0)
                self.assertIn(needle, err)
                self.assertEqual(self.fake.mutations, [])
        self.assertEqual(self.fake.releases, [])

        # Upload and verify the draft, but never PATCH it or touch latest.
        rc, result, out, err = run_cli(
            self.base_argv + ["--draft-only", "--initial-release"], self.env
        )
        self.assertEqual(rc, 0, err)
        self.assertEqual(result["mode"], "draft_only")
        self.assertEqual(result["release_url"], "")
        self.assertIs(result["signed"], True)
        rel = self.fake.release("v1.0.0")
        self.assertTrue(rel["draft"])
        self.assertIsNone(rel["published_at"])
        self.assertIsNone(self.fake.latest_tag)
        self.assertEqual(self.fake.patches, [])
        self.assertFalse(any(m[0] == "patch" for m in self.fake.mutations))
        names = {a["name"] for a in rel["_assets"]}
        self.assertEqual(
            names,
            {
                "SHA256SUMS", "base-1.10.0.tar.gz", "hello-1.0.0.tar.gz",
                "nactopus.json", "nactopus.json.sig", "publisher.pub",
            },
        )
        draft_assets = self.fake.release_bytes("v1.0.0")
        info = publish.verify_asset_bundle(
            draft_assets, owner="owner", repo="repo", tag="v1.0.0",
            public_base=self.fake.api_url,
        )
        self.assertIs(info["signed"], True)
        self.assertEqual(info["fingerprint"], result["fingerprint"])

        # Re-running resumes the identical draft without publishing or
        # reuploading, including through the action's INPUT_DRAFT_ONLY env.
        uploads_before = len(self.fake.uploads)
        mutations_before = len(self.fake.mutations)
        rc, result2, _, err = run_cli(
            self.base_argv + ["--initial-release"],
            {**self.env, "INPUT_DRAFT_ONLY": "true"},
        )
        self.assertEqual(rc, 0, err)
        self.assertEqual(result2["mode"], "draft_only")
        self.assertIsNone(self.fake.latest_tag)
        self.assertEqual(self.fake.patches, [])
        self.assertEqual(len(self.fake.uploads), uploads_before)
        self.assertEqual(len(self.fake.mutations), mutations_before)
        self.assertEqual(len(self.fake.releases), 1)
        self.assertTrue(self.fake.release("v1.0.0")["draft"])

    def test_release_lock_serializes(self):
        events = []
        started = threading.Event()

        def worker(name):
            with publish.release_lock("owner", "repo"):
                events.append(("enter", name))
                if name == "a":
                    started.set()
                    time_sleep = __import__("time").sleep
                    time_sleep(0.05)
                else:
                    time_sleep = __import__("time").sleep
                    time_sleep(0.01)
                events.append(("exit", name))

        t1 = threading.Thread(target=worker, args=("a",))
        t2 = threading.Thread(target=worker, args=("b",))
        t1.start()
        started.wait(2)
        t2.start()
        t1.join(5)
        t2.join(5)
        self.assertEqual([e[0] for e in events], ["enter", "exit", "enter", "exit"])
        self.assertEqual(events[0][1], events[1][1])
        self.assertEqual(events[2][1], events[3][1])


class WorkflowStaticTests(unittest.TestCase):
    def test_action_workflow_contracts(self):
        action = (ROOT / "action.yml").read_text(encoding="utf-8")
        self.assertIn("using: composite", action)
        self.assertIn("packages:", action)
        self.assertIn("tag:", action)
        self.assertIn("changelog:", action)
        self.assertIn("dry_run:", action)
        self.assertIn('default: "true"', action)
        for output in ("catalog_path:", "assets_dir:", "release_url:"):
            self.assertIn(output, action)
        self.assertIn("initial_release:", action)
        self.assertIn("release_published:", action)
        self.assertIn("draft_only:", action)
        self.assertIn("INPUT_PACKAGES", action)
        self.assertIn("INPUT_DRAFT_ONLY", action)
        self.assertIn("GITHUB_OUTPUT", action)
        self.assertIn("No key is required", action)
        # Secrets must not be action inputs.
        inputs_block = action.split("outputs:", 1)[0]
        self.assertNotIn("GH_TOKEN:", inputs_block)
        self.assertNotIn("NACTOPUS_SIGNING_KEY_PEM:", inputs_block)
        self.assertIn("tools/publish.py", action)

        test_wf = (ROOT / ".github/workflows/publisher-test.yml").read_text(encoding="utf-8")
        self.assertIn("contents: read", test_wf)
        self.assertNotIn("contents: write", test_wf)
        self.assertNotIn("secrets.", test_wf)
        self.assertNotIn("pull_request_target", test_wf)
        self.assertIn("tests/test_publish.py", test_wf)
        self.assertIn("unsigned", test_wf.lower())

        sample = (ROOT / "tools/publisher/publish.yml").read_text(encoding="utf-8")
        self.assertIn("uses: rootedetc/Nactopus@", sample)
        self.assertRegex(sample, r"uses: rootedetc/Nactopus@[0-9a-f]{40}\b")
        self.assertIn("uses: actions/checkout@[0-9a-f]{40}".replace("[0-9a-f]{40}", "11bd71901bbe5b1630ceea73d27597364c9af683"), sample)
        self.assertIn("permissions:\n  contents: read", sample)
        self.assertIn("contents: write", sample)
        self.assertIn("environment: release", sample)
        self.assertIn("concurrency:", sample)
        self.assertIn("nactopus-publish-${{ github.repository }}", sample)
        self.assertNotIn("pull_request_target", sample)
        # Dry-run job has no secret references; secrets only in publish job.
        dry_job, publish_job = sample.split("  publish:\n", 1)
        self.assertNotIn("secrets.", dry_job)
        self.assertNotIn("contents: write", dry_job)
        self.assertIn("secrets.NACTOPUS_SIGNING_KEY_PEM", publish_job)
        self.assertIn("secrets.GITHUB_TOKEN", publish_job)
        self.assertIn("contents: write", publish_job)
        self.assertIn("draft_only: 'false'", publish_job)
        self.assertIn("optional", sample.lower())


if __name__ == "__main__":
    unittest.main()
