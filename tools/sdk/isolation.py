"""Explicit OS-level isolation for ``nactopus test``.

The package test command never executes publisher hooks unsandboxed.  It
requires a working sandbox provider (macOS ``sandbox-exec`` or Linux
``bwrap``) and probes it before running any package code.  If no working
provider is available the command fails with an explicit isolation error
instead of falling back to the host.

The sandbox denies network access by default and only permits filesystem
writes beneath the disposable test root (plus ``/dev/null``).
"""
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from .errors import IsolationUnavailable

ISOLATION_ENV = "NACTOPUS_SDK_ISOLATION"


def _sbpl_quote(path):
    return '"' + str(path).replace("\\", "\\\\").replace('"', '\\"') + '"'


class SandboxExecProvider:
    name = "sandbox-exec"

    def __init__(self, executable="/usr/bin/sandbox-exec"):
        self.executable = str(executable)

    def profile(self, root):
        root_path = _sbpl_quote(Path(root).resolve())
        return (
            "(version 1)\n"
            "(deny default)\n"
            "(allow process*)\n"
            "(allow file-read*)\n"
            f"(allow file-write* (subpath {root_path}) (literal \"/dev/null\"))\n"
        )

    def command(self, argv, root):
        return [self.executable, "-p", self.profile(root), *argv]


class BwrapProvider:
    name = "bwrap"

    def __init__(self, executable, *, use_proc=True):
        self.executable = str(executable)
        self.use_proc = use_proc

    def command(self, argv, root):
        root_path = str(Path(root).resolve())
        cmd = [
            self.executable,
            "--die-with-parent",
            "--new-session",
            "--unshare-all",
            "--ro-bind", "/", "/",
            "--bind", root_path, root_path,
            "--dev", "/dev",
        ]
        if self.use_proc:
            cmd.extend(["--proc", "/proc"])
        cmd.extend(["--", *argv])
        return cmd


def _probe_provider(provider, timeout=10):
    """Verify writes inside root succeed and writes outside root are denied."""
    temp = Path(tempfile.mkdtemp(prefix="nactopus-isolation-probe-"))
    try:
        root = temp / "root"
        root.mkdir()
        outside = temp / "outside-sentinel"
        script = (
            'printf ok > "$1/inside" || exit 41\n'
            'if printf bad > "$2" 2>/dev/null; then exit 42; fi\n'
            'exit 0\n'
        )
        argv = ["/bin/sh", "-c", script, "sh", str(root), str(outside)]
        cmd = provider.command(argv, root)
        env = {
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": str(root),
            "TMPDIR": str(root),
            "LC_ALL": "C",
            "LANG": "C",
        }
        proc = subprocess.Popen(
            cmd,
            cwd=str(root),
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            start_new_session=True,
        )
        try:
            stdout, stderr = proc.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(proc.pid, 9)
            except OSError:
                pass
            proc.kill()
            proc.communicate()
            return False, "isolation probe timed out"
        if proc.returncode != 0:
            detail = (stderr or stdout or b"").decode("utf-8", "replace").strip()
            return False, f"isolation probe failed (exit {proc.returncode})" + (
                f": {detail}" if detail else ""
            )
        if not (root / "inside").is_file() or (root / "inside").read_text() != "ok":
            return False, "isolation probe could not write inside disposable root"
        if outside.exists():
            return False, "isolation probe allowed a write outside the disposable root"
        return True, None
    except OSError as exc:
        return False, f"isolation probe failed: {exc.strerror or exc}"
    finally:
        shutil.rmtree(temp, ignore_errors=True)


def detect_isolation():
    """Return a probed isolation provider or raise IsolationUnavailable."""
    override = os.environ.get(ISOLATION_ENV, "").strip().lower()
    if override in ("none", "off", "disabled", "0"):
        raise IsolationUnavailable(
            "explicit isolation support is required for `nactopus test`; "
            f"{ISOLATION_ENV}={override!r} disables it"
        )
    if override in ("", "auto", "required"):
        pass
    else:
        raise IsolationUnavailable(
            f"unsupported {ISOLATION_ENV} value {override!r}; "
            "supported values are 'auto' and 'none' (none deliberately fails)"
        )

    errors = []
    candidates = []
    if sys.platform == "darwin":
        executable = "/usr/bin/sandbox-exec"
        if os.path.isfile(executable) and os.access(executable, os.X_OK):
            candidates.append(SandboxExecProvider(executable))
        else:
            errors.append("sandbox-exec is unavailable on this macOS host")
    elif sys.platform.startswith("linux"):
        bwrap = shutil.which("bwrap")
        if bwrap:
            candidates.append(BwrapProvider(bwrap, use_proc=True))
            candidates.append(BwrapProvider(bwrap, use_proc=False))
        else:
            errors.append("bubblewrap (bwrap) is not installed")
    else:
        errors.append(f"no isolation provider is supported on {sys.platform}")

    for provider in candidates:
        ok, reason = _probe_provider(provider)
        if ok:
            return provider
        errors.append(f"{provider.name}: {reason}")

    detail = "; ".join(errors) if errors else "no isolation provider found"
    raise IsolationUnavailable(
        "explicit isolation support is required for `nactopus test` but no "
        f"working sandbox was found ({detail})"
    )
