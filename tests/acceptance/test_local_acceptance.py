#!/usr/bin/env python3
"""Nactopus local acceptance checks (host-only, no network, no emulator/device).

Run from the checkout root:

    python3 tests/acceptance/test_local_acceptance.py

The script prints [PASS], [FAIL] or [GAP]. A GAP is a mandatory first-release
component or evidence artifact that is not present yet; it is never counted as
a pass and makes the command exit nonzero, matching the release rule that CI
fails on missing suites or skipped mandatory scenarios.

This file intentionally uses only the Python standard library. It does not
touch a vehicle, emulator, real installation, GitHub or the public internet.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import shlex
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
OFFICIAL_RAW_URL = (
    "https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json"
)
SCREENSHOTS = [
    "demo-store-default.png",
    "demo-sources-default.png",
    "demo-discover-live.png",
    "demo-addsource-unsigned-preview.png",
]
INSTALLER_SCREENSHOTS = [
    "installer-welcome.png",
    "installer-prepare.png",
    "installer-connect.png",
    "installer-finish.png",
]
LEGACY_SCREENSHOTS = [
    "nactopus-tab-store.png",
    "nactopus-detail.png",
    "nactopus-installed.png",
    "nactopus-update-prompt.png",
    "nactopus-sources.png",
    "nactopus-add-source.png",
    "nactopus-settings.png",
]
MIN_PNG = bytes.fromhex(
    "89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4"
    "890000000d49444154789c6360000000020001e221bc330000000049454e44ae426082"
)


class Gap(Exception):
    """A mandatory first-release artifact/feature is not present yet."""


PASSES = 0
FAILURES = 0
GAPS = 0


def check(name, fn):
    global PASSES, FAILURES, GAPS
    try:
        fn()
    except Gap as exc:
        GAPS += 1
        print(f"[GAP]  {name}: {exc}")
    except Exception as exc:  # noqa: BLE001 - report any local assertion failure
        FAILURES += 1
        print(f"[FAIL] {name}: {type(exc).__name__}: {exc}")
    else:
        PASSES += 1
        print(f"[PASS] {name}")


def run(cmd, cwd=None, env=None, timeout=90, check_result=True):
    proc = subprocess.run(
        cmd,
        cwd=str(cwd) if cwd else None,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=timeout,
    )
    if check_result and proc.returncode != 0:
        raise AssertionError(
            f"command failed ({proc.returncode}): {' '.join(map(str, cmd))}\n"
            f"stdout:\n{proc.stdout[-2000:]}\nstderr:\n{proc.stderr[-2000:]}"
        )
    return proc


def require_file(rel, reason="mandatory first-release component missing"):
    path = ROOT / rel
    if not path.is_file():
        raise Gap(f"{rel} absent ({reason})")
    return path


def write(path: Path, text: str, mode: int | None = None):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    if mode is not None:
        path.chmod(mode)


# ---------------------------------------------------------------------------
# Repository invariants and fixtures
# ---------------------------------------------------------------------------

def test_version_and_target():
    version = (ROOT / "VERSION").read_text(encoding="utf-8").strip()
    assert version == "0.1.0", f"Expected first release 0.1.0, got {version!r}"
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    assert "44.07.33.32" in readme, "README must name the supported Wave 4 firmware"
    assert "PSA NAC" in readme


def test_official_source_and_no_fabricated_keys():
    sources = json.loads((ROOT / "etc/sources.json").read_text(encoding="utf-8"))
    assert sources.get("schema_version") == 1
    official = [s for s in sources.get("sources", []) if s.get("id") == "official"]
    assert len(official) == 1, "exactly one official source expected"
    src = official[0]
    assert src.get("url") == OFFICIAL_RAW_URL, (
        "keep the existing official raw URL in 0.1.0; got " + repr(src.get("url"))
    )
    assert src.get("official") is True and src.get("enabled") is True

    # Never ship private key material. Public pins may only be provisioned by trusted
    # installation; this checkout must not fabricate keys/fingerprints.
    private_headers = (
        b"-----BEGIN " + b"PRIVATE KEY-----",
        b"-----BEGIN RSA PRIVATE KEY-----",
        b"-----BEGIN EC PRIVATE KEY-----",
    )
    # Scan distribution paths only. Build caches (target/), dependency downloads,
    # generated artifacts and synthetic negative test fixtures are not distribution.
    distribution_roots = [
        ROOT / "README.md", ROOT / "ARCHITECTURE.md", ROOT / "action.yml",
        ROOT / "VERSION", ROOT / "CHANGELOG.md",
        ROOT / "daemon", ROOT / "system", ROOT / "ui", ROOT / "tools",
        ROOT / "etc", ROOT / "repo", ROOT / "examples", ROOT / "docs",
    ]
    candidates = []
    for item in distribution_roots:
        if item.is_file():
            candidates.append(item)
        elif item.is_dir():
            candidates.extend(p for p in item.rglob("*") if p.is_file())
    for path in candidates:
        rel_parts = path.relative_to(ROOT).parts
        if any(part in {".git", "deps", "tests", "target", "__pycache__", "dist"} for part in rel_parts):
            continue
        if path.stat().st_size > 2_000_000:
            continue
        try:
            data = path.read_bytes()
        except OSError:
            continue
        for header in private_headers:
            # A real PEM private key has a base64 body after the header.
            if header in data and len(data.split(header, 1)[1].split(b"-----END", 1)[0].strip()) >= 40:
                raise AssertionError(f"private key material found in {path.relative_to(ROOT)}")
    key_dir = ROOT / "etc/keys"
    if key_dir.exists():
        for key in key_dir.rglob("*"):
            if not key.is_file() or key.name in {".gitkeep", ".DS_Store"}:
                continue
            text = key.read_text(encoding="utf-8", errors="replace")
            if "PRIVATE KEY" in text:
                raise AssertionError(f"private key under etc/keys: {key}")
            if not text.startswith("-----BEGIN PUBLIC KEY-----"):
                raise AssertionError(f"unexpected fabricated key material: {key}")


def test_repo_index_is_display_fixture_only():
    catalog = json.loads((ROOT / "repo/index.json").read_text(encoding="utf-8"))
    assert catalog.get("schema_version") == 1
    packages = catalog.get("packages", [])
    assert packages, "repo/index.json has example packages"
    for pkg in packages:
        assert pkg.get("example") is True, f"{pkg.get('id')}: must stay example:true"
        assert pkg.get("url") is None, f"{pkg.get('id')}: fixture URL must stay null"
        for digest in ("sha256", "payload_sha256"):
            assert pkg.get(digest) == "0" * 64, f"{pkg.get('id')}: fixture digest must be all zeros"
    # Never ship the stock factory page.
    for path in ROOT.rglob("INTERNET_0006SkinLogic.qml"):
        if ".git" not in path.parts:
            raise AssertionError(f"stock factory page found in checkout: {path}")


def test_first_release_fixture_vectors():
    fixture = require_file("tests/fixtures/first-release.json", "shared contract fixture")
    data = json.loads(fixture.read_text(encoding="utf-8"))
    valid = data["valid"]
    assert valid["entrypoint"] == "payload/Main.qml"
    assert valid["depends"] == [{"id": "base", "version": ">=1.2.0,<2.0.0"}]
    assert valid["lockstep"] == ["base"]
    assert valid["min_manager"] == "0.2.1"
    invalid = data["invalid"]
    assert len(invalid) >= 3
    assert ".." in invalid[0]["entrypoint"], "invalid entrypoint vector must test traversal"
    assert len(invalid[1]["min_manager"].split(".")) != 3, "min_manager vector must test short version"
    assert set(invalid[2]["lockstep"]) - {d["id"] for d in invalid[2]["depends"]}, (
        "lockstep vector must reference a non-dependency"
    )
    assert data["state"]["last_result"] is None
    assert data["state"]["installed"] == [] and data["state"]["sources"] == []
    src = data["source"]
    assert src["input"] == "owner/repo"
    assert src["url"] == "https://github.com/owner/repo/releases/latest/download/nactopus.json"


# ---------------------------------------------------------------------------
# Documentation, screenshots and evidence labels
# ---------------------------------------------------------------------------

def markdown_links(path: Path):
    text = path.read_text(encoding="utf-8")
    for match in re.finditer(r"\[[^\]]*\]\(([^)]+)\)", text):
        target = match.group(1).strip()
        if target.startswith("<") and target.endswith(">"):
            target = target[1:-1]
        target = target.split()[0] if target else target
        if not target or target.startswith("#") or re.match(r"^[a-z][a-z0-9+.-]*:", target):
            continue
        yield target.split("#", 1)[0]


def test_docs_exist_and_local_links_resolve():
    required = [
        "README.md",
        "ARCHITECTURE.md",
        "daemon/README.md",
        "ui/README.md",
        "docs/README.md",
        "docs/CREATING_PACKAGES.md",
        "docs/HOSTING_A_REPO.md",
        "docs/PACKAGE_SPEC.md",
        "docs/SOURCES.md",
        "docs/OPERATIONS.md",
        "docs/RELEASE_EVIDENCE.md",
        "docs/MANAGER_RELEASE.md",
        "docs/NATIVE_INSTALLER.md",
        "docs/archive/FIRST_RELEASE.md",
        "tests/acceptance/README.md",
    ]
    missing = [rel for rel in required if not (ROOT / rel).is_file()]
    assert not missing, f"missing docs: {missing}"
    broken = []
    for path in [ROOT / "README.md", ROOT / "ARCHITECTURE.md", ROOT / "daemon/README.md",
                 ROOT / "ui/README.md", *sorted((ROOT / "docs").rglob("*.md"))]:
        for link in markdown_links(path):
            candidate = (path.parent / link).resolve()
            if not str(candidate).startswith(str(ROOT.resolve())):
                broken.append(f"{path.relative_to(ROOT)}: link escapes repo: {link}")
            elif not candidate.exists():
                broken.append(f"{path.relative_to(ROOT)}: missing link target {link}")
    assert not broken, "\n".join(broken)


def test_screenshots_and_readme_gallery_labels():
    shot_dir = ROOT / "docs/screenshots"
    for name in SCREENSHOTS:
        path = shot_dir / name
        assert path.is_file(), f"missing current README screenshot {name}"
        data = path.read_bytes()
        assert data.startswith(b"\x89PNG\r\n\x1a\n"), f"{name} is not PNG"
        width, height = struct.unpack(">II", data[16:24])
        assert (width, height) == (1920, 720), f"{name}: expected 1920x720, got {width}x{height}"

    for name in INSTALLER_SCREENSHOTS:
        path = shot_dir / name
        assert path.is_file(), f"missing current README installer screenshot {name}"
        assert path.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"), f"{name} is not PNG"

    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    referenced = set(re.findall(r"docs/screenshots/([A-Za-z0-9._-]+\.png)", readme))
    expected_readme_shots = set(SCREENSHOTS) | set(INSTALLER_SCREENSHOTS)
    assert referenced == expected_readme_shots, (
        f"README gallery must contain exactly the current eight images: {sorted(referenced)}"
    )
    for name in LEGACY_SCREENSHOTS:
        assert f"docs/screenshots/{name}" not in readme, f"historical gallery image restored: {name}"
    for label in (
        "Emulator captures with demo or fixture data",
        "not physical NAC evidence",
        'alt="Add Source check with Not verified warning"',
    ):
        assert label in readme, f"current README gallery provenance label missing: {label}"
    for label in (
        "Earlier 0.2.1 emulator UI",
        "Older emulator captures",
        "previous source-add flow",
        "no source submission",
        "simulated update data",
    ):
        assert label not in readme, f"obsolete README gallery provenance restored: {label}"


def test_docs_cover_first_release_contract():
    expectations = {
        "README.md": [
            "0.1.0", "44.07.33.32", "nactopus.py",
            "RELEASE_EVIDENCE.md", "docs/README.md", "docs/OPERATIONS.md",
            "Check Source", "Verified publisher", "Not verified", "Add Source Anyway",
        ],
        "ARCHITECTURE.md": [
            "last_result", "resolve.jq", "sources.sh", "daemon/README.md",
            "MyApps.qml", "AppHost.qml", "--reinstall",
            "existing raw URL", "no isolation",
        ],
        "docs/PACKAGE_SPEC.md": [
            "entrypoint", "depends", "lockstep", "min_manager", "2147483647",
            "1.10.0", "payload_sha256", "nactopus.json", "yaml_parser.py",
            "Check Source", "check-self-update", "self-update", "requires_reinstall",
            "update_all", "512",
        ],
        "docs/CREATING_PACKAGES.md": [
            "tools/nactopus.py", "Python 3.10", "--type app", "--type utility",
            "1.10.0", "no isolation", "package.yml",
        ],
        "docs/HOSTING_A_REPO.md": [
            "initial_release", "dry_run", "pkey -pubin -outform DER", "RSA-3072",
            "SHA256SUMS", "contents: write", "protected `release` environment",
            "existing release", "Check Source", "Verified publisher",
            "Not verified", "Add Source Anyway", "Approve Anyway", "Advanced",
            "self-update", "PACKAGE_SPEC.md", "MANAGER_RELEASE.md",
        ],
        "docs/SOURCES.md": [
            "owner/repo", "releases/latest/download/nactopus.json", "publisher.pub",
            "key_changed", "bad_signature", "rate_limited", "too_large",
            "invalid_catalog", "Retry-After", "stale", "source_rows",
            "Check Source", "Verified publisher", "Not verified",
            "Add Source Anyway", "Approve Anyway", "Advanced", "OPERATIONS.md",
        ],
        "docs/OPERATIONS.md": [
            "--reinstall", "etc/keys", "rescue", "safe mode", "uninstall",
            "44.07.33.32", "no automatic", "without `--reinstall`",
            "check-self-update", "self-update", "requires_reinstall",
            "--allow-self-update", "update_all",
            "No public release or manager-update URL is published yet",
        ],
        "docs/RELEASE_EVIDENCE.md": [
            "emulator", "device", "stale post-update", "v0.1.0",
            "Open release blockers", "unretained local scratch",
        ],
        "daemon/README.md": [
            "last_result", "source_rows", "source-preview", "source-confirm",
            "plan", "apply-plan", "resolve.jq", "sources.sh", "last_request",
            "stale_plan", "confirmation_required",
        ],
        "ui/README.md": [
            "MyApps.qml", "AppHost.qml", "property var snapshot", "closeRequested",
            "trusted code",
        ],
    }
    missing = []
    for rel, needles in expectations.items():
        text = (ROOT / rel).read_text(encoding="utf-8")
        for needle in needles:
            if needle not in text:
                missing.append(f"{rel}: {needle!r}")
    assert not missing, "docs miss first-release contract vocabulary:\n" + "\n".join(missing)

    # Guard the current touch flow without banning technical preview_token/API names.
    for rel in (
        "README.md", "docs/SOURCES.md", "docs/HOSTING_A_REPO.md",
        "docs/archive/FIRST_RELEASE.md", "docs/PACKAGE_SPEC.md",
    ):
        text = (ROOT / rel).read_text(encoding="utf-8").lower()
        for obsolete in ("i trust this publisher", "use key", "choose **preview**", "**key** panel"):
            assert obsolete not in text, f"{rel}: obsolete Add Source UI wording {obsolete!r}"


# ---------------------------------------------------------------------------
# Legacy package workflow (still supported, host-local, synthetic data)
# ---------------------------------------------------------------------------

FAKE_CURL = r'''#!/bin/sh
_out=""
_hdr=""
_wout=""
_url=""
while [ $# -gt 0 ]; do
    case $1 in
        -o|--output) _out=$2; shift 2 ;;
        -D) _hdr=$2; shift 2 ;;
        -w) _wout=$2; shift 2 ;;
        --max-filesize|--connect-timeout|--max-time|--proto|--proto-redir|--cacert|--max-redirs|--retry|--retry-delay|--retry-max-time|--user-agent) shift 2 ;;
        -sSL|-s|-S|-L|-f|-g) shift ;;
        https://*) _url=$1; shift ;;
        *) shift ;;
    esac
done
[ -n "$_out" ] && [ -n "$_url" ] || exit 1
_rel=${_url#https://mock.local/}
if [ -n "${MOCK_CURL_LOG:-}" ]; then printf '%s\n' "$_url" >> "$MOCK_CURL_LOG"; fi
_status=200
[ -f "$FIXTURES/$_rel" ] || _status=404
[ -n "$_hdr" ] && printf 'HTTP/1.1 %s X\r\n\r\n' "$_status" > "$_hdr"
[ -n "$_wout" ] && printf '%s' "$_status"
if [ "$_status" = 200 ]; then cp "$FIXTURES/$_rel" "$_out"; exit 0; fi
exit 22
'''


def make_synthetic_pkg(pkg_dir: Path, hook_log: Path, applied_json: Path, fail_marker: Path):
    (pkg_dir / "payload").mkdir(parents=True, exist_ok=True)
    (pkg_dir / "payload/icon.png").write_bytes(MIN_PNG)
    manifest = {
        "id": "qa_pkg",
        "name": "QA Package",
        "author": "Nactopus QA",
        "description": "Synthetic local acceptance package.",
        "version": "1.0.0",
        "category": "utility",
        "icon": "payload/icon.png",
        "firmware": ["44.07.33.32"],
        "hardware": [],
        "conflicts": [],
        "sha256": "0" * 64,
        "requires_reboot": False,
        "settings_schema": [
            {"key": "greeting", "label": "Greeting", "type": "toggle", "default": True}
        ],
    }
    (pkg_dir / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    log = shlex.quote(str(hook_log))
    applied = shlex.quote(str(applied_json))
    fail = shlex.quote(str(fail_marker))
    hooks = {
        "install.sh": f"printf 'install\\n' >> {log}\n",
        "enable.sh": f"printf 'enable\\n' >> {log}\n",
        "apply.sh": (
            f"if [ -f {fail} ]; then printf 'apply-fail\\n' >> {log}; exit 1; fi\n"
            f"printf 'apply\\n' >> {log}\n"
            f"cat \"$NACTOPUS_CONFIG\" > {applied}\n"
        ),
        "disable.sh": f"printf 'disable\\n' >> {log}\n",
        "uninstall.sh": f"printf 'uninstall\\n' >> {log}\n",
    }
    for name, body in hooks.items():
        write(pkg_dir / name, "#!/bin/sh\nset -eu\n" + body, 0o755)


def test_legacy_package_tooling_and_archive_hygiene():
    with tempfile.TemporaryDirectory(prefix="nac-qa-pack-") as tmp_s:
        tmp = Path(tmp_s)
        pkg = tmp / "qa_pkg"
        log = tmp / "hooks.log"
        applied = tmp / "applied.json"
        fail = tmp / "fail-apply"
        make_synthetic_pkg(pkg, log, applied, fail)
        # A package archive must reject undeclared root members and symlinks.
        bad = tmp / "bad_pkg"
        shutil.copytree(pkg, bad)
        write(bad / "README.md", "not allowed at archive root\n")
        proc = run([sys.executable, str(ROOT / "tools/pack_pkg.py"), str(bad), str(tmp / "bad.tar.gz")],
                   check_result=False)
        assert proc.returncode != 0, "pack_pkg accepted an undeclared root file"
        assert not (tmp / "bad.tar.gz").exists(), "rejected package left an archive behind"

        link_pkg = tmp / "link_pkg"
        shutil.copytree(pkg, link_pkg)
        (link_pkg / "payload/link").symlink_to("/etc/passwd")
        proc = run([sys.executable, str(ROOT / "tools/pack_pkg.py"), str(link_pkg), str(tmp / "link.tar.gz")],
                   check_result=False)
        assert proc.returncode != 0, "pack_pkg accepted a symlink"

        index = tmp / "index.json"
        write(index, '{"schema_version": 1, "packages": []}\n')
        arc1 = tmp / "qa1.tar.gz"
        arc2 = tmp / "qa2.tar.gz"
        args = ["--update-index", str(index), "--url",
                "https://mock.local/qa_pkg-1.0.0.tar.gz", "--write-manifest"]
        run([sys.executable, str(ROOT / "tools/pack_pkg.py"), str(pkg), str(arc1), *args])
        run([sys.executable, str(ROOT / "tools/pack_pkg.py"), str(pkg), str(arc2), *args])
        assert arc1.read_bytes() == arc2.read_bytes(), "pack_pkg archive is not deterministic"

        with tarfile.open(arc1, "r:gz") as tf:
            members = tf.getmembers()
            names = [m.name for m in members]
            assert names == sorted(names), "archive members must be sorted"
            assert set(names) >= {"manifest.json", "payload/icon.png", "install.sh", "enable.sh",
                                  "apply.sh", "disable.sh", "uninstall.sh"}
            for m in members:
                assert m.mtime == 0 and m.uid == 0 and m.gid == 0, f"unstable metadata on {m.name}"
                assert m.isfile() or m.isdir(), f"non-regular member {m.name}"
                if m.isfile():
                    expected = 0o755 if m.name in {"install.sh", "enable.sh", "apply.sh",
                                                   "disable.sh", "uninstall.sh"} else 0o644
                    assert (m.mode & 0o777) == expected, f"bad mode on {m.name}: {oct(m.mode)}"
        # No private key/secret or generated large binary leaked into the checkout.
        fixtures = tmp / "fixtures"
        fixture_catalog = fixtures / "index.json"
        fixture_catalog.parent.mkdir()
        shutil.copy2(index, fixture_catalog)
        shutil.copy2(arc1, fixtures / "qa_pkg-1.0.0.tar.gz")

        # Isolated daemon root: synthetic config/root/run only.
        root = tmp / "root"
        run_dir = tmp / "run"
        for d in (root / "bin", root / "etc", root / "etc/keys", root / "daemon", root / "ui",
                  root / "state", root / "config", root / "packages",
                  run_dir, fixtures):
            d.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT / "etc/nactopus.conf", root / "etc/nactopus.conf")
        shutil.copy2(ROOT / "VERSION", root / "VERSION")
        for script in (ROOT / "daemon").glob("*"):
            if script.suffix in {".sh", ".jq"} and script.is_file():
                shutil.copy2(script, root / "daemon" / script.name)
                if script.suffix == ".sh":
                    (root / "daemon" / script.name).chmod(0o755)
        write(root / "bin/curl", FAKE_CURL, 0o755)
        write(root / "ui/app.qml", "// synthetic ui\n")

        # First-release trust: an unsigned/unpinned feed is browse-only, so the
        # isolated acceptance install pins a disposable local key and signs the
        # synthetic catalog. Nothing here touches a real key or network.
        openssl = shutil.which("openssl")
        if not openssl:
            raise Gap("openssl unavailable for isolated signed-feed acceptance")
        key = tmp / "qa-private.pem"
        pub = root / "etc/keys/official.pub"
        run([openssl, "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048",
             "-out", str(key)])
        key.chmod(0o600)
        run([openssl, "pkey", "-in", str(key), "-pubout", "-out", str(pub)])
        pub.chmod(0o644)
        shutil.copy2(pub, fixtures / "publisher.pub")
        run([openssl, "dgst", "-sha256", "-sign", str(key), "-out",
             str(fixtures / "index.json.sig"), str(fixture_catalog)])

        env = dict(os.environ)
        env.update({
            "NACTOPUS_ROOT": str(root),
            "NACTOPUS_RUN": str(run_dir),
            "NACTOPUS_FIRMWARE": "44.07.33.32",
            "NACTOPUS_HARDWARE": "vp2",
            "NACTOPUS_WAVE": "Wave 4",
            "NACTOPUS_INDEX_URL": "https://mock.local/index.json",
            "NACTOPUS_SELF_UPDATE_URL": "https://mock.local/nactopus-release.json",
            "NACTOPUS_BOOT_UPDATE_CHECK": "0",
            "NACTOPUS_NO_REEXEC": "1",
            "FIXTURES": str(fixtures),
            "MOCK_CURL_LOG": str(tmp / "curl.log"),
        })
        pkg_script = root / "daemon/nactopus-pkg.sh"

        def engine(*cmd, expect_ok=True, timeout=60):
            proc = run(["sh", str(pkg_script), *cmd], env=env, timeout=timeout,
                       check_result=False)
            if expect_ok and proc.returncode != 0:
                raise AssertionError(
                    f"daemon {cmd} failed ({proc.returncode})\n"
                    f"out:\n{proc.stdout[-1500:]}\nerr:\n{proc.stderr[-1500:]}"
                )
            return proc

        engine("sync")
        cache = json.loads((run_dir / "cache/index.json").read_text(encoding="utf-8"))
        assert any(p.get("id") == "qa_pkg" for p in cache.get("packages", []))
        assert not (root / "cache").exists(), "cache must remain in RAM run dir, not NAND root"

        engine("install", "qa_pkg")
        inst = root / "packages/qa_pkg"
        assert (inst / "manifest.json").is_file() and (inst / "DISABLED").exists()
        engine("enable", "qa_pkg")
        assert not (inst / "DISABLED").exists()
        assert json.loads(applied.read_text(encoding="utf-8"))["greeting"] is True

        cfg_before = (root / "config/qa_pkg.json").read_bytes()
        proc = engine("set-config-json", "qa_pkg", '{"unknown": true}', expect_ok=False)
        assert proc.returncode != 0, "unknown setting key must be rejected"
        assert (root / "config/qa_pkg.json").read_bytes() == cfg_before

        fail.write_text("1", encoding="utf-8")
        proc = engine("set-config-json", "qa_pkg", '{"greeting": false}', expect_ok=False)
        assert proc.returncode != 0, "failed apply hook must fail the setting change"
        assert (root / "config/qa_pkg.json").read_bytes() == cfg_before, "config must roll back"
        fail.unlink()
        # Failed reapply quarantines the package; explicit disable clears quarantine
        # (verified by the legacy daemon contract), then re-enable for a clean edit.
        assert (inst / "QUARANTINED").exists(), "failed apply should quarantine the package"
        engine("disable", "qa_pkg")
        assert (inst / "DISABLED").exists() and not (inst / "QUARANTINED").exists()
        engine("enable", "qa_pkg")
        engine("set-config-json", "qa_pkg", '{"greeting": false}')
        assert json.loads(applied.read_text(encoding="utf-8"))["greeting"] is False

        engine("disable", "qa_pkg")
        assert (inst / "DISABLED").exists()
        engine("uninstall", "qa_pkg")
        assert not inst.exists()
        events = log.read_text(encoding="utf-8").splitlines()
        assert events[0] == "install" and events[-1] == "uninstall", events
        assert "enable" in events and "disable" in events and "apply-fail" in events, events
        # Minimal NAND: no persistent backups/logs/cache under the installed root.
        assert not (root / "backups").exists() and not (root / "cache").exists()
        assert list(root.rglob("*.log")) == []


# ---------------------------------------------------------------------------
# Release builder, reinstall path, and signing fingerprint (local only)
# ---------------------------------------------------------------------------

def test_manager_release_builder_is_reproducible_and_fail_closed():
    for rel in ("daemon/sources.sh", "daemon/resolve.jq"):
        require_file(rel, "manager release allowlist requires first-release helper")
    with tempfile.TemporaryDirectory(prefix="nac-qa-release-") as tmp_s:
        tmp = Path(tmp_s)
        out1, out2 = tmp / "out1", tmp / "out2"
        base = [sys.executable, str(ROOT / "tools/build_release.py")]
        for out in (out1, out2):
            run([*base, str(out), "--url-base", "https://updates.example.invalid/nactopus",
                 "--requires-reinstall"])
        archives1 = sorted(p.name for p in out1.glob("nactopus-update-*.tar.gz"))
        archives2 = sorted(p.name for p in out2.glob("nactopus-update-*.tar.gz"))
        assert archives1 == archives2 and len(archives1) == 1
        arc1, arc2 = out1 / archives1[0], out2 / archives2[0]
        assert arc1.read_bytes() == arc2.read_bytes(), "manager release archive not reproducible"
        manifest1 = json.loads((out1 / "nactopus-release.json").read_text(encoding="utf-8"))
        manifest2 = json.loads((out2 / "nactopus-release.json").read_text(encoding="utf-8"))
        assert manifest1 == manifest2
        assert manifest1["version"] == (ROOT / "VERSION").read_text(encoding="utf-8").strip()
        assert manifest1["firmware"] == ["44.07.33.32"]
        assert manifest1["requires_reinstall"] is True
        assert manifest1.get("reinstall_instructions")
        assert manifest1["sha256"] == hashlib.sha256(arc1.read_bytes()).hexdigest()
        with tarfile.open(arc1, "r:gz") as tf:
            names = tf.getnames()
        assert "REINSTALL_REQUIRED.txt" in names
        assert "daemon/sources.sh" in names and "daemon/resolve.jq" in names
        for forbidden in ("system/", "pages/", "etc/sources.json", "etc/keys/",
                          "etc/nactopus.conf", "packages/", "config/", "state/"):
            assert not any(n == forbidden or n.startswith(forbidden) for n in names), forbidden
        # No package publisher catalog is crossed with manager release metadata.
        assert not (out1 / "nactopus.json").exists()


def test_reinstall_path_exists_and_preserves_contract_directory_list():
    install = require_file("system/install.sh", "reinstall path missing")
    install_text = install.read_text(encoding="utf-8")
    if "--reinstall" not in install_text and "reinstall" not in install_text:
        raise Gap("system/install.sh does not implement --reinstall yet")
    deploy = require_file("tools/deploy.py")
    deploy_text = deploy.read_text(encoding="utf-8")
    if "--reinstall" not in deploy_text:
        raise Gap("tools/deploy.py install --reinstall not implemented yet")
    # Contract requires preservation of these persistent locations.
    for token in ("sources.json", "keys", "nactopus.conf", "packages", "config", "state"):
        assert token in install_text, f"system/install.sh reinstall path does not mention {token}"
    # Fresh install refusal guard must remain in place.
    assert "Existing installation detected" in install_text, "fresh install refusal was removed"


def test_signing_fingerprint_formula_local_only():
    openssl = shutil.which("openssl")
    if not openssl:
        raise Gap("openssl unavailable for local fingerprint/crypto check")
    with tempfile.TemporaryDirectory(prefix="nac-qa-crypto-") as tmp_s:
        tmp = Path(tmp_s)
        key = tmp / "test-private.pem"
        pub = tmp / "publisher.pub"
        data = tmp / "nactopus.json"
        sig = tmp / "nactopus.json.sig"
        run([openssl, "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:3072",
             "-out", str(key)])
        key.chmod(0o600)
        run([openssl, "pkey", "-in", str(key), "-pubout", "-out", str(pub)])
        data.write_text('{"schema_version":1,"packages":[]}\n', encoding="utf-8")
        run([openssl, "dgst", "-sha256", "-sign", str(key), "-out", str(sig), str(data)])
        run([openssl, "dgst", "-sha256", "-verify", str(pub), "-signature", str(sig), str(data)])
        # Amendment: fingerprint = openssl pkey -pubin -outform DER | SHA256,
        # lowercase hex, checking both command exits.
        der = subprocess.run([openssl, "pkey", "-pubin", "-outform", "DER", "-in", str(pub)],
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
        fingerprint = hashlib.sha256(der.stdout).hexdigest()
        assert re.fullmatch(r"[0-9a-f]{64}", fingerprint)
        # Tampered bytes must fail verification.
        data.write_bytes(data.read_bytes() + b" ")
        bad = run([openssl, "dgst", "-sha256", "-verify", str(pub), "-signature", str(sig),
                   str(data)], check_result=False)
        assert bad.returncode != 0, "tampered catalog verified"


# ---------------------------------------------------------------------------
# Mandatory first-release component presence / local smoke checks
# ---------------------------------------------------------------------------

def test_sdk_component_local_smoke():
    cli = require_file("tools/nactopus.py", "SDK CLI")
    require_file("tools/sdk/yaml_parser.py", "strict YAML subset parser")
    require_file("examples/README.md", "runnable examples guide")
    with tempfile.TemporaryDirectory(prefix="nac-qa-sdk-") as tmp_s:
        tmp = Path(tmp_s)
        env = dict(os.environ)
        proc = run([sys.executable, str(cli), "--help"], cwd=tmp, check_result=False)
        assert proc.returncode == 0, f"nactopus.py --help failed:\n{proc.stderr}"
        for kind in ("app", "utility"):
            pkg_name = f"qa_{kind}"
            run([sys.executable, str(cli), "init", pkg_name, "--type", kind], cwd=tmp)
            assert (tmp / pkg_name / "package.yml").is_file(), f"init --type {kind} missing package.yml"
            assert (tmp / pkg_name / "payload/icon.png").is_file()
            run([sys.executable, str(cli), "validate", pkg_name], cwd=tmp)
            run([sys.executable, str(cli), "build", pkg_name, "--out", str(tmp / "dist")], cwd=tmp)
            archives = list((tmp / "dist").glob(f"{pkg_name}-*.tar.gz"))
            assert len(archives) == 1, f"expected one built archive for {pkg_name}"
            assert archives[0].with_suffix(".json").is_file() or (
                tmp / "dist" / (archives[0].name[:-7] + ".json")
            ).is_file()
            run([sys.executable, str(cli), "test", pkg_name], cwd=tmp, timeout=120)
        # App template requires entrypoint; utility template is hook-free.
        app_yaml = (tmp / "qa_app/package.yml").read_text(encoding="utf-8")
        assert "entrypoint:" in app_yaml
        util_yaml = (tmp / "qa_utility/package.yml").read_text(encoding="utf-8")
        assert "entrypoint:" not in util_yaml

        # Runnable examples must cover app, configurable utility with reversible
        # hooks, and a two-package lockstep bundle (synthetic data only).
        for rel in (
            "examples/hello_app/package.yml",
            "examples/configurable_utility/package.yml",
            "examples/lockstep_bundle/base/package.yml",
            "examples/lockstep_bundle/addon/package.yml",
        ):
            assert (ROOT / rel).is_file(), f"example missing: {rel}"
        for example in ("examples/hello_app", "examples/configurable_utility",
                        "examples/lockstep_bundle/base", "examples/lockstep_bundle/addon"):
            run([sys.executable, str(cli), "validate", str(ROOT / example)], cwd=tmp)

        # Strict YAML subset rejection: duplicate keys and unknown fields.
        bad_dir = tmp / "bad_pkg"
        shutil.copytree(tmp / "qa_utility", bad_dir)
        good_yaml = (bad_dir / "package.yml").read_text(encoding="utf-8")
        (bad_dir / "package.yml").write_text(good_yaml + "id: duplicate\n", encoding="utf-8")
        proc = run([sys.executable, str(cli), "validate", "bad_pkg"], cwd=tmp, check_result=False)
        assert proc.returncode != 0, "SDK accepted duplicate YAML key"
        (bad_dir / "package.yml").write_text(good_yaml + "unknown_field: true\n", encoding="utf-8")
        proc = run([sys.executable, str(cli), "validate", "bad_pkg"], cwd=tmp, check_result=False)
        assert proc.returncode != 0, "SDK accepted unknown package.yml field"

        # Golden invalid entrypoint vector must be rejected.
        (bad_dir / "package.yml").write_text(
            good_yaml.rstrip() + "\nentrypoint: payload/../bad.qml\n", encoding="utf-8")
        proc = run([sys.executable, str(cli), "validate", "bad_pkg"], cwd=tmp, check_result=False)
        assert proc.returncode != 0, "SDK accepted traversal entrypoint"


def test_publisher_action_and_catalog_contract():
    action = require_file("action.yml", "reusable composite publisher action")
    require_file("tools/publish.py", "publisher implementation")
    text = action.read_text(encoding="utf-8")
    assert "using: composite" in text or "using: 'composite'" in text or 'using: "composite"' in text
    for token in ("packages", "tag", "changelog", "dry_run", "catalog_path", "assets_dir",
                  "release_url", "GH_TOKEN", "NACTOPUS_SIGNING_KEY_PEM"):
        assert token in text, f"action.yml missing {token}"
    if re.search(r"dry_run:.*\n\s+default:\s*[^'\"]*false", text):
        raise AssertionError("dry_run must default true")
    publish_text = (ROOT / "tools/publish.py").read_text(encoding="utf-8")
    for token in ("initial_release", "nactopus.json", "payload_sha256", "SHA256SUMS",
                  "nactopus.json.sig", "publisher.pub", "RSA", "3072"):
        assert token.lower() in publish_text.lower(), f"tools/publish.py missing {token}"
    if "--initial-release" not in publish_text and "initial_release" not in publish_text:
        raise Gap("publisher initial-release opt-in not implemented")
    # Publisher must not be a documented secret leak path: action has no secrets inputs.
    inputs_block = text.split("inputs:", 1)[1].split("outputs:", 1)[0] if "inputs:" in text else ""
    assert "secrets" not in inputs_block.lower(), "action inputs must not declare secrets"
    for rel in ("tests/test_publish.py", "tests/test_sdk.py", "tests/test_launcher.py"):
        if not (ROOT / rel).is_file():
            raise Gap(f"mandatory owner suite {rel} absent")


def test_sources_component_contract():
    sources = require_file("daemon/sources.sh", "sources helper")
    text = sources.read_text(encoding="utf-8")
    run(["sh", "-n", str(sources)])
    for token in ("source_rows", "source_preview", "source_confirm", "nactopus.json",
                  "publisher.pub", "invalid_input", "key_changed", "bad_signature",
                  "rate_limited", "too_large", "invalid_catalog"):
        assert token in text, f"daemon/sources.sh missing {token}"
    require_file("tests/test_sources.sh", "mandatory owner suite")
    pkg_text = (ROOT / "daemon/nactopus-pkg.sh").read_text(encoding="utf-8")
    assert "sources.sh" in pkg_text, "transactions CLI does not source daemon/sources.sh"
    for token in ("source-preview", "source-confirm"):
        assert token in pkg_text, f"daemon/nactopus-pkg.sh CLI missing {token}"


def test_transactions_and_ipc_contract():
    require_file("daemon/resolve.jq", "dependency planner")
    require_file("tests/test_resolver.sh", "mandatory owner suite")
    require_file("tests/test_ipc.sh", "mandatory owner suite")
    pkg_text = (ROOT / "daemon/nactopus-pkg.sh").read_text(encoding="utf-8")
    for token in ("plan", "apply-plan", "plan_token", "source_rows", "last_result",
                  "stale_plan", "confirmation_required"):
        assert token in pkg_text, f"daemon/nactopus-pkg.sh missing {token}"
    daemon = require_file("daemon/nactopusd.sh", "IPC daemon")
    run(["sh", "-n", str(daemon)])
    dtext = daemon.read_text(encoding="utf-8")
    for token in ("source_preview", "source_add", "plan", "apply_plan", "last_result",
                  "last_request"):
        assert token in dtext, f"daemon/nactopusd.sh missing {token}"


def test_store_launcher_myapps_contract():
    myapps = require_file("ui/MyApps.qml", "shared My Apps model")
    apphost = require_file("ui/AppHost.qml", "app host")
    require_file("tests/test_launcher.py", "mandatory owner suite")
    mtext = myapps.read_text(encoding="utf-8")
    assert "property var snapshot" in mtext, "MyApps.qml must expose property var snapshot"
    assert "signal closeRequested" in mtext, "MyApps.qml must expose closeRequested signal"
    app = (ROOT / "ui/NactopusApp.qml").read_text(encoding="utf-8")
    if not ("MyApps.qml" in app or re.search(r"\bMyApps\s*\{", app)):
        raise Gap("NactopusApp.qml does not embed the shared ui/MyApps.qml yet")
    if re.search(r"\bMyApps\s*\{", app):
        block = app[app.index("MyApps {"):]
        block = block[:block.find("\n    }")] if "\n    }" in block else block[:500]
        assert "snapshot:" in block, "embedded MyApps must receive property var snapshot"
        assert "onCloseRequested:" in block, "embedded MyApps must connect closeRequested"
    ah = apphost.read_text(encoding="utf-8")
    assert "closeRequested" in ah
    # QtQuick 2.0 only is enforced by tests/test_ui.js; check basic file presence here.
    assert "import QtQuick 2.0" in mtext and "import QtQuick 2.0" in ah
    # No duplicate app registry files besides the single owned model/host.
    extra_models = [p.name for p in (ROOT / "ui").glob("*MyApps*.qml") if p.name != "MyApps.qml"]
    assert not extra_models, f"duplicate MyApps models: {extra_models}"


def test_evidence_document_distinguishes_verified_and_unverified():
    evidence = (ROOT / "docs/RELEASE_EVIDENCE.md").read_text(encoding="utf-8").lower()
    for token in ("unverified", "emulator", "device", "no commit", "simulated",
                  "linux", "busybox", "fingerprint", "stale post-update launch",
                  "open item"):
        assert token in evidence, f"RELEASE_EVIDENCE.md missing {token!r}"
    if "verified on device" in evidence and "not verified on device" not in evidence:
        raise AssertionError("evidence must not claim device verification")


def main():
    checks = [
        ("repository: first release version and target firmware", test_version_and_target),
        ("repository: official raw source and no fabricated keys", test_official_source_and_no_fabricated_keys),
        ("repository: repo/index.json remains display fixtures only", test_repo_index_is_display_fixture_only),
        ("fixtures: shared first-release vectors", test_first_release_fixture_vectors),
        ("docs: required guides exist and local links resolve", test_docs_exist_and_local_links_resolve),
        ("docs: current four-image README gallery and provenance labels", test_screenshots_and_readme_gallery_labels),
        ("docs: first-release contract vocabulary", test_docs_cover_first_release_contract),
        ("packages: legacy packer determinism and archive hygiene", test_legacy_package_tooling_and_archive_hygiene),
        ("release: manager builder deterministic and fail-closed", test_manager_release_builder_is_reproducible_and_fail_closed),
        ("system: install --reinstall implemented preserving persistent paths", test_reinstall_path_exists_and_preserves_contract_directory_list),
        ("crypto: RSA-3072 detached signature and DER fingerprint formula", test_signing_fingerprint_formula_local_only),
        ("sdk: canonical nactopus.py local flow and strict YAML rejections", test_sdk_component_local_smoke),
        ("publisher: composite action and catalog contract", test_publisher_action_and_catalog_contract),
        ("sources: helper CLI, errors and row enrichment contract", test_sources_component_contract),
        ("transactions/ipc: planner, tokens and last_result contract", test_transactions_and_ipc_contract),
        ("store/launcher: single MyApps/AppHost model contract", test_store_launcher_myapps_contract),
        ("evidence: verified vs unverified distinction", test_evidence_document_distinguishes_verified_and_unverified),
    ]
    for name, fn in checks:
        check(name, fn)
    print()
    print(f"Summary: {PASSES} passed, {FAILURES} failed, {GAPS} gaps")
    if FAILURES or GAPS:
        print("Local acceptance is NOT complete: resolve FAIL items and fill mandatory GAP items.")
        return 1
    print("Local host acceptance checks passed. Emulator/device/public-release evidence is still separate and unverified unless recorded in docs/RELEASE_EVIDENCE.md.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
