"""Isolated package lifecycle testing for ``nactopus test``.

Runs in a disposable root under a required OS sandbox, with a synthetic
read-only settings JSON copy in ``NACTOPUS_CONFIG``.  Exercises the full
five-hook lifecycle twice, rejects invalid settings, and verifies that hook
failures are detected (including an injected failing-hook negative control).
"""
import json
import os
import shutil
import signal
import subprocess
import tempfile
import time
from pathlib import Path

from .archive import extract_verified
from .build import compile_package
from .errors import HookError, ManifestError, PackageTestError
from .isolation import detect_isolation
from .manifest import schema_defaults, validate_settings_values

HOOK_ORDER = ("install.sh", "enable.sh", "apply.sh", "disable.sh", "uninstall.sh")


def _hook_timeout(timeout, environ=None):
    environ = os.environ if environ is None else environ
    if timeout is None:
        raw = environ.get("NACTOPUS_HOOK_TIMEOUT", "60")
        try:
            timeout = float(raw)
        except (TypeError, ValueError):
            timeout = 60.0
    try:
        timeout = float(timeout)
    except (TypeError, ValueError):
        timeout = 60.0
    if timeout <= 0:
        timeout = 60.0
    return timeout


def _descendant_pids(root_pid):
    try:
        output = subprocess.check_output(
            ["ps", "-axo", "pid=,ppid="],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=2,
        )
    except (OSError, subprocess.SubprocessError):
        output = ""
        proc_dir = Path("/proc")
        if proc_dir.is_dir():
            rows = []
            for entry in proc_dir.iterdir():
                if not entry.name.isdigit():
                    continue
                try:
                    stat_text = (entry / "stat").read_text()
                    tail = stat_text.rsplit(")", 1)[1].strip().split()
                    rows.append(f"{entry.name} {tail[1]}")
                except (OSError, IndexError):
                    continue
            output = "\n".join(rows)
    children = {}
    for line in output.splitlines():
        parts = line.split()
        if len(parts) != 2 or not parts[0].isdigit() or not parts[1].isdigit():
            continue
        pid, ppid = int(parts[0]), int(parts[1])
        children.setdefault(ppid, []).append(pid)
    result = []
    stack = [root_pid]
    seen = set()
    while stack:
        pid = stack.pop()
        for child in children.get(pid, []):
            if child not in seen:
                seen.add(child)
                result.append(child)
                stack.append(child)
    return result


def _kill_process_group(proc, grace=0.5):
    pgid = proc.pid
    descendants = _descendant_pids(proc.pid)
    try:
        os.killpg(pgid, signal.SIGTERM)
    except OSError:
        pass
    for pid in descendants:
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass
    try:
        proc.wait(timeout=grace)
    except subprocess.TimeoutExpired:
        pass
    try:
        os.killpg(pgid, signal.SIGKILL)
    except OSError:
        pass
    for pid in descendants:
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass
    try:
        proc.kill()
    except OSError:
        pass
    try:
        proc.wait(timeout=2)
    except subprocess.TimeoutExpired:
        pass


def _cleanup_residual_group(pgid, grace=0.1):
    try:
        os.killpg(pgid, 0)
    except OSError:
        return
    try:
        os.killpg(pgid, signal.SIGTERM)
    except OSError:
        return
    deadline = time.monotonic() + grace
    while time.monotonic() < deadline:
        try:
            os.killpg(pgid, 0)
        except OSError:
            return
        time.sleep(0.02)
    try:
        os.killpg(pgid, signal.SIGKILL)
    except OSError:
        pass


def _snip(data, limit=300):
    text = data.decode("utf-8", "replace").strip()
    text = " ".join(text.split())
    if len(text) > limit:
        text = text[: limit - 3] + "..."
    return text


def _write_config(path, defaults):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(defaults, ensure_ascii=False) + "\n", encoding="utf-8")
    os.chmod(path, 0o600)


def _alternative_settings(manifest):
    defaults = schema_defaults(manifest)
    alt = dict(defaults)
    for control in manifest["settings_schema"]:
        key = control["key"]
        ctype = control["type"]
        if ctype == "toggle":
            alt[key] = not control["default"]
        elif ctype == "slider":
            low, high, step, default = (
                control["min"], control["max"], control["step"], control["default"]
            )
            if default + step <= high:
                alt[key] = default + step
            elif default - step >= low:
                alt[key] = default - step
        elif ctype == "select":
            options = control["options"]
            if len(options) > 1:
                index = options.index(control["default"])
                alt[key] = options[(index + 1) % len(options)]
    return defaults, alt


def _invalid_setting_updates(manifest):
    updates = []
    if "settings_schema" in manifest:
        updates.append({"__unknown_setting__": True})
        for control in manifest["settings_schema"]:
            key = control["key"]
            ctype = control["type"]
            if ctype == "toggle":
                updates.append({key: "true"})
                updates.append({key: 1})
            elif ctype == "slider":
                updates.append({key: control["max"] + 1})
                updates.append({key: str(control["default"])})
                if control["step"] > 1:
                    unaligned = control["default"] + 1
                    if unaligned <= control["max"]:
                        updates.append({key: unaligned})
            elif ctype == "select":
                updates.append({key: "__not_an_option__"})
                updates.append({key: 1})
    return updates


def run_package_test(
    package_dir,
    *,
    timeout=None,
    keep_root=False,
    provider=None,
    environ=None,
):
    compiled = compile_package(package_dir)
    hook_timeout = _hook_timeout(timeout, environ)
    if provider is None:
        provider = detect_isolation()
    manifest = compiled.manifest
    pkg_id = manifest["id"]
    original_root = compiled.root

    root = Path(tempfile.mkdtemp(prefix="nactopus-sdk-test-")).resolve()
    result = {
        "id": pkg_id,
        "version": manifest["version"],
        "source": str(original_root),
        "isolation": getattr(provider, "name", "custom"),
        "root": str(root) if keep_root else None,
        "hooks": [],
        "rounds": 2,
        "invalid_settings_checked": 0,
        "hook_failure_checked": False,
    }
    try:
        for sub in ("home", "tmp", "run", "state", "etc", "cache", "config", "packages"):
            (root / sub).mkdir(parents=True, exist_ok=True)
        os.chmod(root / "config", 0o700)
        os.chmod(root / "state", 0o700)
        os.chmod(root / "tmp", 0o755)

        pkg_dir = root / "packages" / pkg_id
        extract_verified(compiled.verified, pkg_dir)
        config_path = root / "config" / f"{pkg_id}.json"
        hook_config = root / "tmp" / "hook-config.json"

        jq = shutil.which("jq")
        base_path = "/usr/bin:/bin:/usr/sbin:/sbin"
        if jq:
            jq_dir = str(Path(jq).parent)
            if jq_dir not in base_path.split(":"):
                base_path = base_path + ":" + jq_dir

        def make_env():
            env = {
                "PATH": base_path,
                "HOME": str(root / "home"),
                "TMPDIR": str(root / "tmp"),
                "LC_ALL": "C",
                "LANG": "C",
                "NACTOPUS_ROOT": str(root),
                "NACTOPUS_RUN": str(root / "run"),
                "NACTOPUS_FIRMWARE": str(manifest["firmware"][0]),
                "NACTOPUS_HARDWARE": (
                    str(manifest["hardware"][0]) if manifest["hardware"] else "synthetic"
                ),
                "NACTOPUS_WAVE": "Wave 4",
                "NACTOPUS_HOOK_TIMEOUT": str(hook_timeout),
                "NACTOPUS_BOOT_UPDATE_CHECK": "0",
                "NACTOPUS_NO_REEXEC": "1",
            }
            if jq:
                env["NACTOPUS_JQ"] = jq
            return env

        def run_hook(hook_name, working_pkg, error_root, *, record=True):
            hook_path = working_pkg / hook_name
            display_path = error_root / hook_name
            if (
                hook_path.is_symlink()
                or not hook_path.exists()
                or not hook_path.is_file()
            ):
                raise HookError(
                    "missing or not a regular file",
                    file=str(display_path), field="hook",
                )
            try:
                config_bytes = config_path.read_bytes()
            except OSError as exc:
                raise PackageTestError(
                    f"cannot read synthetic settings: {exc.strerror or exc}",
                    file=str(config_path), field="settings",
                ) from exc
            try:
                if hook_config.exists() or hook_config.is_symlink():
                    hook_config.unlink()
                hook_config.write_bytes(config_bytes)
                os.chmod(hook_config, 0o444)
            except OSError as exc:
                raise PackageTestError(
                    f"cannot create read-only settings copy: {exc.strerror or exc}",
                    file=str(hook_config), field="NACTOPUS_CONFIG",
                ) from exc
            env = make_env()
            env["NACTOPUS_CONFIG"] = str(hook_config)
            argv = ["/bin/sh", f"./{hook_name}"]
            cmd = provider.command(argv, root)
            out_path = root / "tmp" / ".hook-stdout"
            err_path = root / "tmp" / ".hook-stderr"
            started = time.monotonic()
            try:
                out_file = open(out_path, "wb")
                err_file = open(err_path, "wb")
            except OSError as exc:
                raise HookError(
                    f"cannot create hook output files: {exc.strerror or exc}",
                    file=str(display_path), field="hook",
                ) from exc
            try:
                try:
                    proc = subprocess.Popen(
                        cmd,
                        cwd=str(working_pkg),
                        env=env,
                        stdout=out_file,
                        stderr=err_file,
                        start_new_session=True,
                    )
                except OSError as exc:
                    raise HookError(
                        f"cannot start hook: {exc.strerror or exc}",
                        file=str(display_path), field="hook",
                    ) from exc
            finally:
                out_file.close()
                err_file.close()
            try:
                proc.wait(timeout=hook_timeout)
            except subprocess.TimeoutExpired:
                _kill_process_group(proc)
                try:
                    stdout = out_path.read_bytes()
                    stderr = err_path.read_bytes()
                except OSError:
                    stdout = stderr = b""
                detail = _snip(stderr or stdout)
                raise HookError(
                    f"timed out after {hook_timeout:g}s" + (f": {detail}" if detail else ""),
                    file=str(display_path), field="hook",
                ) from None
            _cleanup_residual_group(proc.pid)
            elapsed = time.monotonic() - started
            try:
                stdout = out_path.read_bytes()
                stderr = err_path.read_bytes()
            except OSError:
                stdout = stderr = b""
            if proc.returncode != 0:
                detail = _snip(stderr or stdout)
                reason = f"exited with status {proc.returncode}" + (
                    f": {detail}" if detail else ""
                )
                raise HookError(reason, file=str(display_path), field="hook")
            if record:
                result["hooks"].append(
                    {
                        "hook": hook_name,
                        "phase": "lifecycle",
                        "seconds": round(elapsed, 3),
                    }
                )
            return {"stdout": stdout, "stderr": stderr, "returncode": proc.returncode}

        defaults, alternative = _alternative_settings(manifest)
        # Defaults must validate as submitted settings.
        validate_settings_values(
            manifest, defaults, base={}, source=str(original_root / "package.yml")
        )
        invalid_updates = _invalid_setting_updates(manifest)
        for update in invalid_updates:
            try:
                validate_settings_values(
                    manifest, update, base=defaults, source=str(original_root / "package.yml")
                )
            except ManifestError:
                result["invalid_settings_checked"] += 1
                continue
            bad_key = next(iter(update))
            raise PackageTestError(
                f"invalid settings value for {bad_key!r} was accepted",
                file=str(original_root / "package.yml"),
                field=f"settings.{bad_key}",
            )

        # Exercise the full lifecycle twice with synthetic config and a valid
        # settings update in each round.
        for round_no in (1, 2):
            _write_config(config_path, defaults)
            run_hook("install.sh", pkg_dir, original_root)
            run_hook("enable.sh", pkg_dir, original_root)
            run_hook("apply.sh", pkg_dir, original_root)
            if alternative != defaults:
                _write_config(config_path, alternative)
                run_hook("apply.sh", pkg_dir, original_root)
            run_hook("disable.sh", pkg_dir, original_root)
            run_hook("uninstall.sh", pkg_dir, original_root)

        # Negative control: a failing hook must be detected and reported.
        negative_dir = root / "packages" / f"{pkg_id}_hook_failure"
        extract_verified(compiled.verified, negative_dir)
        failing_apply = negative_dir / "apply.sh"
        failing_apply.write_text("#!/bin/sh\nexit 7\n", encoding="utf-8")
        os.chmod(failing_apply, 0o755)
        _write_config(config_path, defaults)
        detected = False
        try:
            run_hook("apply.sh", negative_dir, negative_dir, record=False)
        except HookError:
            detected = True
        if not detected:
            raise PackageTestError(
                "injected failing hook was not detected",
                file=str(original_root / "apply.sh"),
                field="hook",
            )
        result["hook_failure_checked"] = True
        return result
    finally:
        if keep_root:
            # Leave root on disk for callers that want to inspect it.
            pass
        else:
            shutil.rmtree(root, ignore_errors=True)
