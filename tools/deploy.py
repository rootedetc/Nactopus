"""deploy.py - manages Nactopus on the car (NAC) over SSH.

Modelled on nac-garage's garage.py.  The NAC is reached as root at
$NAC_ADDRESS or --host (default 192.168.4.2, the board's Wi-Fi address).

  fetch-stock <out-dir>
      Pulls the NAC's own INTERNET_0006SkinLogic.qml and verifies it is the
      firmware 44.07.33.32 stock page (MD5 checked, nothing written on
      mismatch).

  inspect-stock <stock-dir>
      Verifies the fetched INTERNET_0006SkinLogic.qml MD5 and checks whether
      connectivity, vehicle, and tab placements match cleanly.

  bundle <stock-dir> <out-tar.gz> [--tile connectivity|vehicle|tab]
      Generates the changed Applications page with tools/make_pages.py
      (default: Applications › Nactopus) and packs system/, daemon/, ui/,
      pages/, VERSION (if present), etc/nactopus.conf (if present), optional
      repo/index.json and runtime dependencies into a reproducible .tar.gz
      with a files.md5 manifest.

  install <stock-dir> [--tile connectivity|vehicle|tab] [--reboot] [--reinstall]
      Probes target capabilities (including OpenSSL RSA/SHA-256 detached
      signature verification), builds the bundle, uploads it over SSH,
      extracts it into /tmp/nactopus-install and runs system/install.sh there.
      --no-reboot is passed unless --reboot is given. An existing
      /opt/nactopus is refused unless --reinstall is given; --reinstall keeps
      etc/sources.json, etc/keys, etc/nactopus.conf, packages, config and
      state while swapping code with rollback protection.

  uninstall [--reboot]
      Runs /opt/nactopus/system/uninstall.sh over SSH (--no-reboot by
      default, unless --reboot is given).

  status | rescue-status | rescue-reset | logs [--lines N] | diag [--lines N]
      systemd unit status, /tmp/nactopus/state.json, the broken marker,
      the rescue script's status/reset, journalctl logs for the nactopus
      units, and read-only volatile diagnostics.

  source list | add <url> [--name "..."] | remove <id> | enable <id> | disable <id>
      Manage Nactopus package repository sources on the NAC over SSH.

--host/--user may be given before or after the subcommand.
"""
import argparse
import gzip
import hashlib
import importlib.util
import io
import os
import re
import shlex
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TOOLS = ROOT / "tools"

STOCK_MD5 = "0a06510926c00a3d4c36e57f58a03e47"
STOCK_PLACE = "Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml"
STOCK_NAME = "INTERNET_0006SkinLogic.qml"
STOCK_REMOTE = ("/mnt/mmc_ovip/media/datastore/ui/HMIApplications/"
                "Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml")
INSTALL_DIR = "/tmp/nactopus-install"
UNITS = ("nactopus-rescue", "nactopus-rescue-watch",
         "nactopus-overlay", "nactopusd", "nactopus-guard")
RESCUE_SCRIPT = "/opt/nactopus/system/nactopus-rescue.sh"
UNINSTALL_SCRIPT = "/opt/nactopus/system/uninstall.sh"
PKG_SCRIPT = "/opt/nactopus/daemon/nactopus-pkg.sh"
SOURCE_ID_RE = re.compile(r"^[a-z][a-z0-9_]{0,63}\Z")
DEFAULT_HOST = "192.168.4.2"


class DeployError(RuntimeError):
    pass


def resolve_host(host_arg):
    return host_arg if host_arg is not None else os.environ.get("NAC_ADDRESS", DEFAULT_HOST)


def load_tool(name):
    path = TOOLS / (name + ".py")
    spec = importlib.util.spec_from_file_location("nactopus_" + name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def load_make_pages():
    return load_tool("make_pages")


def ssh_run(host, user, command, data=None):
    """Run a shell command on the NAC; return (exit code, stdout, stderr)."""
    for field, value in (("host", host), ("user", user)):
        if not value or value.startswith("-") or not value.isprintable() or any(c.isspace() or c == "@" for c in value):
            raise DeployError(f"invalid SSH {field}")
    ssh = "ssh"
    line = [ssh,
            "-o", "ConnectTimeout=15",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=8",
            "-o", "StrictHostKeyChecking=accept-new",
            "--", f"{user}@{host}", command]
    try:
        done = subprocess.run(line, input=data, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE)
    except OSError as exc:
        raise DeployError(f"could not run ssh: {exc}") from exc
    return done.returncode, done.stdout, done.stderr


def remote_text(host, user, command, data=None):
    """Run a remote command, print its output, return the exit code."""
    code, out, err = ssh_run(host, user, command, data=data)
    if out:
        sys.stdout.write(out.decode("utf-8", "replace"))
        if not out.endswith(b"\n"):
            sys.stdout.write("\n")
    if err:
        sys.stderr.write(err.decode("utf-8", "replace"))
    return code


def verify_stock(data):
    digest = hashlib.md5(data).hexdigest()
    if digest != STOCK_MD5:
        raise DeployError(
            f"{STOCK_NAME} from the NAC has MD5 {digest}, expected {STOCK_MD5} "
            "(firmware 44.07.33.32 stock page); nothing was written")
    return True


def fetch_stock(out_dir, host, user="root"):
    out_dir = Path(out_dir)
    code, out, err = ssh_run(host, user, f"cat {shlex.quote(STOCK_REMOTE)}")
    if code != 0:
        detail = err.decode("utf-8", "replace").strip()
        raise DeployError(
            f"could not read {STOCK_REMOTE} on the NAC (ssh exit {code})"
            + (f": {detail}" if detail else ""))
    verify_stock(out)
    out_dir.mkdir(parents=True, exist_ok=True)
    dest = out_dir / STOCK_NAME
    dest.write_bytes(out)
    print(f"{dest}: stock page fetched and verified (MD5 {STOCK_MD5})")
    return dest


def _collect_tree(files, arc_prefix, source):
    source = Path(source)
    for path in sorted(source.rglob("*"), key=lambda p: p.as_posix()):
        rel = path.relative_to(source)
        if "__pycache__" in rel.parts or path.suffix == ".pyc" or path.name == ".DS_Store":
            continue
        arcname = f"{arc_prefix}/{rel.as_posix()}"
        if path.is_symlink():
            raise DeployError(f"refusing to bundle a symlink: {path}")
        if path.is_dir():
            continue
        if not path.is_file():
            raise DeployError(f"refusing to bundle a non-regular file: {path}")
        if "\r" in arcname or "\n" in arcname:
            raise DeployError(f"refusing to bundle a path with CR/LF: {arcname}")
        files[arcname] = path.read_bytes()


def _read_stock_bytes(stock_dir):
    stock_dir = Path(stock_dir)
    direct = stock_dir / STOCK_NAME
    nested = stock_dir / STOCK_PLACE
    if direct.is_file():
        return direct.read_bytes()
    if nested.is_file():
        return nested.read_bytes()
    raise DeployError(
        f"stock page not found under {stock_dir} "
        f"(looked for {STOCK_NAME} and {STOCK_PLACE}); "
        "fetch it first with: deploy.py fetch-stock <stock-dir>")


def generated_pages(stock_dir, tile):
    data = _read_stock_bytes(stock_dir)
    make_pages = load_make_pages()
    made, listing, said = make_pages.make({STOCK_NAME: data}, tile or "tab")
    return made, listing, said


def _verify_runtime_binary(verifier, rel, data):
    verify = verifier.verify_static_arm_elf
    if rel == "bin/jq":
        verify = getattr(verifier, "verify_jq_elf", verifier.verify_static_arm_elf)
    verify(data, rel)


def _collect_keys(files, repo_root):
    """Include public source keys from etc/keys, refusing private/special files."""
    keys_dir = Path(repo_root) / "etc" / "keys"
    if not keys_dir.exists() and not keys_dir.is_symlink():
        return
    if keys_dir.is_symlink() or not keys_dir.is_dir():
        raise DeployError(f"invalid source keys directory: {keys_dir}")
    for path in sorted(keys_dir.rglob("*"), key=lambda p: p.as_posix()):
        rel = path.relative_to(keys_dir)
        if any(part.startswith(".") for part in rel.parts):
            continue
        if path.is_symlink():
            raise DeployError(f"refusing to bundle a symlink: {path}")
        if path.is_dir():
            raise DeployError(f"source keys must be flat under etc/keys: {path}")
        if not path.is_file():
            raise DeployError(f"refusing to bundle a non-regular file: {path}")
        if len(rel.parts) != 1:
            raise DeployError(f"source keys must be flat under etc/keys: {path}")
        name = rel.as_posix()
        if not name.endswith(".pub"):
            raise DeployError(f"source keys must be .pub files: {path}")
        if not re.match(r"^[A-Za-z0-9._-]+\Z", name) or ".." in name:
            raise DeployError(f"invalid source key file name: {name}")
        arcname = "etc/keys/" + name
        if "\r" in arcname or "\n" in arcname or "\0" in arcname:
            raise DeployError(f"refusing to bundle a path with CR/LF/NUL: {arcname!r}")
        data = path.read_bytes()
        if b"PRIVATE KEY" in data:
            raise DeployError(f"refusing to bundle private key material: {path}")
        files[arcname] = data


def bundle_files(stock_dir, tile="tab", repo_root=ROOT, allow_no_deps=False):
    """Return {arcname: bytes} for the install bundle (without files.md5)."""
    repo_root = Path(repo_root)
    for name in ("nactopus", "nactopus_click", "nactopus_disable"):
        icon = repo_root / "ui" / "icons" / name
        if not icon.is_file() or icon.stat().st_size == 0:
            raise DeployError(
                f"missing tile icon {icon}; run tools/make_icons.py first")
    logo = repo_root / "ui" / "assets" / "nactopus-logo.png"
    if not logo.is_file() or logo.stat().st_size == 0:
        raise DeployError(
            f"missing logo {logo}; run tools/make_icons.py first")

    files = {}
    for rel in ("bin/curl", "bin/jq", "etc/ca-bundle.crt"):
        candidate = repo_root / "deps" / rel
        if candidate.is_file() and candidate.stat().st_size:
            files[rel] = candidate.read_bytes()
        elif not allow_no_deps:
            raise DeployError("Missing runtime deps; run python3 tools/fetch_deps.py first")
    # Older checkouts may still have the ARMv8 curl in deps/bin.
    verifier = load_tool("fetch_deps")
    for rel in ("bin/curl", "bin/jq"):
        if rel in files:
            try:
                _verify_runtime_binary(verifier, rel, files[rel])
            except verifier.FetchDepsError as exc:
                raise DeployError(f"Invalid {rel}: {exc}. Run python3 tools/fetch_deps.py first") from exc
    _collect_tree(files, "system", repo_root / "system")
    _collect_tree(files, "daemon", repo_root / "daemon")
    _collect_tree(files, "ui", repo_root / "ui")

    made, listing, said = generated_pages(stock_dir, tile)
    for name, data in made.items():
        files[f"pages/{name}"] = data
    files["pages/pages.txt"] = listing.encode("ascii")

    index = repo_root / "repo" / "index.json"
    if index.is_file():
        files["repo/index.json"] = index.read_bytes()

    version = repo_root / "VERSION"
    if version.is_symlink():
        raise DeployError(f"refusing to bundle a symlink: {version}")
    if version.is_file():
        files["VERSION"] = version.read_bytes()

    conf = repo_root / "etc" / "nactopus.conf"
    if conf.is_file():
        files["etc/nactopus.conf"] = conf.read_bytes()

    sources = repo_root / "etc" / "sources.json"
    if sources.is_file():
        files["etc/sources.json"] = sources.read_bytes()

    _collect_keys(files, repo_root)

    return files, said


def _bundle_mode(arcname):
    if arcname in ("bin/curl", "bin/jq"):
        return 0o755
    if (arcname.startswith("system/") or arcname.startswith("daemon/")) \
            and arcname.endswith(".sh"):
        return 0o755
    return 0o644


def write_bundle(files, out_path):
    """Write files (+files.md5) as a reproducible .tar.gz; return its path."""
    out_path = Path(out_path)
    all_files = dict(files)
    all_files["files.md5"] = "".join(
        f"{hashlib.md5(files[name]).hexdigest()}  {name}\n"
        for name in sorted(files)).encode("ascii")
    out_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = out_path.with_name(out_path.name + f".tmp{os.getpid()}")
    try:
        with open(tmp_path, "wb") as raw:
            with gzip.GzipFile(filename="", mode="wb", compresslevel=9,
                                 mtime=0, fileobj=raw) as gz:
                with tarfile.open(fileobj=gz, mode="w",
                                  format=tarfile.USTAR_FORMAT) as tar:
                    for name in sorted(all_files):
                        data = all_files[name]
                        info = tarfile.TarInfo(name)
                        info.size = len(data)
                        info.mode = _bundle_mode(name)
                        info.mtime = 0
                        info.uid = info.gid = 0
                        info.uname = info.gname = "root"
                        tar.addfile(info, io.BytesIO(data))
        os.replace(tmp_path, out_path)
    except BaseException:
        tmp_path.unlink(missing_ok=True)
        raise
    return out_path


def build_bundle(stock_dir, out_path, tile="tab", repo_root=ROOT, allow_no_deps=False):
    files, said = bundle_files(stock_dir, tile=tile, repo_root=repo_root, allow_no_deps=allow_no_deps)
    write_bundle(files, out_path)
    for line in said:
        print(line)
    print(f"bundle: {len(files) + 1} files -> {out_path}")
    return Path(out_path)


TARGET_PROBE_SCRIPT = r"""
set -eu
find_cmd() {
    case "$1" in
        */*)
            [ -f "$1" ] && [ -x "$1" ] || return 1
            printf '%s\n' "$1"
            return 0
            ;;
    esac
    old_ifs=${IFS-}
    ifs_set=${IFS+x}
    path=${PATH-}
    if [ -z "$path" ]; then
        path=.
    else
        case $path in *:) path="${path}." ;; esac
    fi
    IFS=:
    for dir in $path; do
        [ -n "$dir" ] || dir=.
        if [ -f "$dir/$1" ] && [ -x "$dir/$1" ]; then
            if [ "$ifs_set" = x ]; then IFS=$old_ifs; else unset IFS; fi
            printf '%s\n' "$dir/$1"
            return 0
        fi
    done
    if [ "$ifs_set" = x ]; then IFS=$old_ifs; else unset IFS; fi
    return 1
}
for tool in sh awk sed grep cat cp chmod ln mkdir rm mv sync md5sum tar gzip mount umount systemctl cut tr head readlink find touch; do
    find_cmd "$tool" >/dev/null || { echo "missing required target tool: $tool" >&2; exit 1; }
done
ossl=$(find_cmd openssl) || { echo "openssl not found; target cannot verify signatures" >&2; exit 1; }
dir=${TMPDIR:-/tmp}/nactopus-probe.$$
rm -rf "$dir"
(umask 077 && mkdir "$dir") || { echo "cannot create target probe directory" >&2; exit 1; }
rc=0
if ! (
    umask 077
    printf 'Nactopus target capability probe\n' > "$dir/data" &&
    "$ossl" genrsa -out "$dir/key.pem" 3072 >/dev/null 2>&1 &&
    "$ossl" rsa -in "$dir/key.pem" -pubout -out "$dir/pub.pem" >/dev/null 2>&1 &&
    "$ossl" dgst -sha256 -sign "$dir/key.pem" -out "$dir/sig.bin" "$dir/data" >/dev/null 2>&1 &&
    "$ossl" dgst -sha256 -verify "$dir/pub.pem" -signature "$dir/sig.bin" "$dir/data" >/dev/null 2>&1
); then
    rc=1
fi
rm -rf "$dir"
if [ "$rc" -ne 0 ]; then
    echo "target OpenSSL lacks RSA-3072 SHA-256 signing verification support" >&2
    exit 1
fi
version=$("$ossl" version 2>/dev/null | head -n 1 || true)
printf 'openssl %s\n' "$version"
"""


def probe_target_capabilities(host, user="root"):
    """Probe the NAC target read-only and reject unsupported signing."""
    code, out, err = ssh_run(host, user, "sh -c " + shlex.quote(TARGET_PROBE_SCRIPT))
    if code != 0:
        detail = (err or out).decode("utf-8", "replace").strip()
        if len(detail) > 400:
            detail = detail[:400]
        suffix = f": {detail}" if detail else ""
        raise DeployError(
            "target capability probe failed"
            + suffix
            + "; refusing installation without supported SHA-256 signing verification"
        )
    return out.decode("utf-8", "replace").strip()


def cmd_setup(args, host):
    if not args.allow_no_deps:
        deps = ROOT / "deps"
        fetch_deps = load_tool("fetch_deps")
        try:
            for rel in ("bin/curl", "bin/jq"):
                _verify_runtime_binary(fetch_deps, rel, (deps / rel).read_bytes())
            ca = deps / "etc/ca-bundle.crt"
            ready = ca.is_file() and ca.stat().st_size > 0
        except (OSError, fetch_deps.FetchDepsError):
            ready = False
        if not ready and fetch_deps.main([]) != 0:
            raise DeployError("failed to fetch ARMv7 runtime dependencies; "
                              "run python3 tools/fetch_deps.py for details")

    stock = Path(args.stock_dir)
    if (stock / STOCK_NAME).exists() or (stock / STOCK_PLACE).exists():
        verify_stock(_read_stock_bytes(stock))
    else:
        fetch_stock(args.stock_dir, host, user=args.user)
    return cmd_install(args, host)


def cmd_install(args, host):
    probe_target_capabilities(host, args.user)
    fd, tmp_name = tempfile.mkstemp(prefix="nactopus-bundle-", suffix=".tar.gz")
    os.close(fd)
    tmp_path = Path(tmp_name)
    try:
        build_bundle(args.stock_dir, tmp_path, tile=args.tile, allow_no_deps=args.allow_no_deps)
        reboot_flag = "" if args.reboot else " --no-reboot"
        reinstall_flag = " --reinstall" if getattr(args, "reinstall", False) else ""
        command = (
            f"rm -rf {shlex.quote(INSTALL_DIR)} && "
            f"mkdir -p {shlex.quote(INSTALL_DIR)} && "
            f"tar -xzf - -C {shlex.quote(INSTALL_DIR)} && "
            f"cd {shlex.quote(INSTALL_DIR)} && md5sum -c files.md5 >/dev/null && "
            f"sh {shlex.quote(INSTALL_DIR + '/system/install.sh')}{reboot_flag}{reinstall_flag}"
        )
        print("installing on the NAC (this may take a while)...")
        code = remote_text(host, args.user, command, data=tmp_path.read_bytes())
    finally:
        tmp_path.unlink(missing_ok=True)
    if code != 0:
        raise DeployError(f"install failed on the NAC (exit {code})")
    print("Nactopus installed." + ("" if args.reboot else
          " Restart the NAC (or reboot later) to activate the overlay."))
    return 0


def cmd_uninstall(args, host):
    reboot_flag = "" if args.reboot else " --no-reboot"
    command = f"sh {shlex.quote(UNINSTALL_SCRIPT)}{reboot_flag}"
    code = remote_text(host, args.user, command)
    if code != 0:
        raise DeployError(f"uninstall failed on the NAC (exit {code})")
    print("Nactopus removed." + ("" if args.reboot else
          " Restart the NAC to drop the overlay if it is still mounted."))
    return 0


STATUS_SCRIPT = (
    "echo '== units =='; "
    + " ".join(
        f"echo '-- {u}'; systemctl status --no-pager -l {u}.service 2>&1 "
        f"|| systemctl is-active {u}.service 2>&1 || true;"
        for u in UNITS)
    + " echo '== /tmp/nactopus/state.json =='; "
      "cat /tmp/nactopus/state.json 2>/dev/null || echo 'no state.json (daemon not running?)'; "
      "echo; echo '== /tmp/nactopus/broken =='; "
      "cat /tmp/nactopus/broken 2>/dev/null || echo 'not present (app not marked broken)'; "
      "echo; echo '== rescue =='; "
    + f"sh {shlex.quote(RESCUE_SCRIPT)} status 2>&1 "
      "|| echo 'rescue script unavailable (Nactopus not installed?)'"
)


def cmd_status(args, host):
    return 0 if remote_text(host, args.user, STATUS_SCRIPT) == 0 else 1


def cmd_rescue_status(args, host):
    code = remote_text(host, args.user,
                       f"sh {shlex.quote(RESCUE_SCRIPT)} status")
    return code


def cmd_rescue_reset(args, host):
    code = remote_text(host, args.user,
                       f"sh {shlex.quote(RESCUE_SCRIPT)} reset "
                       f"&& sh {shlex.quote(RESCUE_SCRIPT)} status")
    return code


def cmd_logs(args, host):
    units = " ".join(f"-u {u}.service" for u in UNITS)
    command = (f"journalctl --no-pager {units} -n {int(args.lines)} 2>&1 "
               "|| journalctl --no-pager -n " + str(int(args.lines)))
    return remote_text(host, args.user, command)


def build_diag_command(lines=100):
    count = int(lines)
    if count < 1:
        raise DeployError("--lines must be at least 1")
    units = " ".join(f"-u {u}.service" for u in UNITS)
    return (
        "echo '== df =='; "
        "df -h /opt /tmp; "
        "echo '== du =='; "
        "du -sh /opt/nactopus/* /tmp/nactopus/* 2>/dev/null || true; "
        "echo '== version =='; "
        "cat /opt/nactopus/VERSION 2>/dev/null || echo unknown; "
        "echo '== state.json =='; "
        "cat /tmp/nactopus/state.json 2>/dev/null || echo 'no state.json'; "
        "echo; echo '== rescue =='; "
        f"sh {shlex.quote(RESCUE_SCRIPT)} status 2>/dev/null || true; "
        "echo '== logs =='; "
        f"journalctl --no-pager {units} -n {count} 2>&1 || true"
    )


def cmd_diag(args, host):
    return remote_text(host, args.user, build_diag_command(args.lines))


def cmd_fetch_stock(args, host):
    fetch_stock(args.out_dir, host, user=args.user)
    return 0


def cmd_inspect_stock(args, host):
    data = _read_stock_bytes(args.stock_dir)
    make_pages = load_make_pages()
    md5_ok, _, report = make_pages.format_inspect_report(STOCK_NAME, data, STOCK_MD5)
    print(report)
    return 0 if md5_ok else 1


def cmd_bundle(args, host):
    build_bundle(args.stock_dir, args.out, tile=args.tile, allow_no_deps=args.allow_no_deps)
    return 0


def _validate_source_url(url):
    if not isinstance(url, str) or not url.startswith("https://") or len(url) <= 8:
        raise DeployError("source URL must start with https://")
    if "\r" in url or "\n" in url or "\0" in url:
        raise DeployError("source URL must not contain CR/LF")
    return url


def _validate_source_id(source_id):
    if not isinstance(source_id, str) or not SOURCE_ID_RE.match(source_id):
        raise DeployError(
            f"invalid source id {source_id!r}: must match ^[a-z][a-z0-9_]{{0,63}}$"
        )
    return source_id


def cmd_source(args, host):
    action = args.source_action
    if action == "list":
        command = f"sh {shlex.quote(PKG_SCRIPT)} sources"
    elif action == "add":
        url = _validate_source_url(args.url)
        parts = ["sh", shlex.quote(PKG_SCRIPT), "source-add", shlex.quote(url)]
        if args.name is not None:
            if "\r" in args.name or "\n" in args.name or "\0" in args.name:
                raise DeployError("source name must not contain CR/LF")
            parts.append(shlex.quote(args.name))
        command = " ".join(parts)
    elif action in ("remove", "enable", "disable"):
        sid = _validate_source_id(args.source_id)
        command = f"sh {shlex.quote(PKG_SCRIPT)} source-{action} {shlex.quote(sid)}"
    else:
        raise DeployError(f"unknown source action: {action}")
    return remote_text(host, args.user, command)


def _add_connection_args(parser, suppress_defaults=False):
    # Subparsers use SUPPRESS defaults so a --host given before the
    # subcommand is not overwritten by the subparser's own default.
    host_default = argparse.SUPPRESS if suppress_defaults else None
    user_default = argparse.SUPPRESS if suppress_defaults else "root"
    parser.add_argument("--host", default=host_default,
                        help="NAC address (default: $NAC_ADDRESS or 192.168.4.2)")
    parser.add_argument("--user", default=user_default,
                        help="SSH user (default: root)")


def build_parser():
    parser = argparse.ArgumentParser(
        description="Manage Nactopus on the car (NAC) over SSH.")
    _add_connection_args(parser)
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("fetch-stock", help="fetch and verify the stock Applications page")
    _add_connection_args(p, suppress_defaults=True)
    p.add_argument("out_dir")
    p.set_defaults(func=cmd_fetch_stock)

    p = sub.add_parser("inspect-stock", help="verify stock MD5 and check connectivity/vehicle/tab placements")
    _add_connection_args(p, suppress_defaults=True)
    p.add_argument("stock_dir")
    p.set_defaults(func=cmd_inspect_stock)

    p = sub.add_parser("bundle", help="build a reproducible install bundle .tar.gz")
    _add_connection_args(p, suppress_defaults=True)
    p.add_argument("--allow-no-deps", action="store_true")
    p.add_argument("stock_dir")
    p.add_argument("out")
    p.add_argument("--tile", choices=("connectivity", "vehicle", "tab"), default="tab",
                   help="Applications placement: tab (default), connectivity, or vehicle")
    p.set_defaults(func=cmd_bundle)

    p = sub.add_parser("setup", help="prepare dependencies and stock page, then install")
    _add_connection_args(p, suppress_defaults=True)
    p.add_argument("--allow-no-deps", action="store_true")
    p.add_argument("--stock-dir", default="stock")
    p.add_argument("--tile", choices=("connectivity", "vehicle", "tab"), default="tab",
                   help="Applications placement: tab (default), connectivity, or vehicle")
    p.add_argument("--reboot", action="store_true",
                   help="reboot the NAC after installing (default: --no-reboot)")
    p.add_argument("--reinstall", action="store_true",
                   help="preserve sources, keys, config, packages and state while replacing code")
    p.set_defaults(func=cmd_setup)

    p = sub.add_parser("install", help="bundle, upload and install on the NAC")
    _add_connection_args(p, suppress_defaults=True)
    p.add_argument("--allow-no-deps", action="store_true")
    p.add_argument("stock_dir")
    p.add_argument("--tile", choices=("connectivity", "vehicle", "tab"), default="tab",
                   help="Applications placement: tab (default), connectivity, or vehicle")
    p.add_argument("--reboot", action="store_true",
                   help="reboot the NAC after installing (default: --no-reboot)")
    p.add_argument("--reinstall", action="store_true",
                   help="preserve sources, keys, config, packages and state while replacing code")
    p.set_defaults(func=cmd_install)

    p = sub.add_parser("uninstall", help="remove Nactopus from the NAC")
    _add_connection_args(p, suppress_defaults=True)
    p.add_argument("--reboot", action="store_true",
                   help="reboot the NAC after uninstalling (default: --no-reboot)")
    p.set_defaults(func=cmd_uninstall)

    for name, func, help_text in (
            ("status", cmd_status, "units, state.json, broken marker, rescue status"),
            ("rescue-status", cmd_rescue_status, "nactopus-rescue.sh status"),
            ("rescue-reset", cmd_rescue_reset, "nactopus-rescue.sh reset, then status")):
        p = sub.add_parser(name, help=help_text)
        _add_connection_args(p, suppress_defaults=True)
        p.set_defaults(func=func)

    p = sub.add_parser("logs", help="journalctl logs for the nactopus units")
    _add_connection_args(p, suppress_defaults=True)
    p.add_argument("--lines", type=int, default=200)
    p.set_defaults(func=cmd_logs)

    p = sub.add_parser("diag", help="read-only volatile diagnostics (no writes to NAND)")
    _add_connection_args(p, suppress_defaults=True)
    p.add_argument("--lines", type=int, default=100)
    p.set_defaults(func=cmd_diag)

    p = sub.add_parser("source", help="manage Nactopus package repository sources on the NAC")
    _add_connection_args(p, suppress_defaults=True)
    src_sub = p.add_subparsers(dest="source_action", required=True)

    sp = src_sub.add_parser("list", help="list configured sources")
    _add_connection_args(sp, suppress_defaults=True)
    sp.set_defaults(func=cmd_source)

    sp = src_sub.add_parser("add", help="add a third-party HTTPS source")
    _add_connection_args(sp, suppress_defaults=True)
    sp.add_argument("url", help="HTTPS URL of the repository index.json")
    sp.add_argument("--name", default=None, help="optional display name override")
    sp.set_defaults(func=cmd_source)

    for action, help_text in (
            ("remove", "remove a third-party source"),
            ("enable", "enable a source"),
            ("disable", "disable a source")):
        sp = src_sub.add_parser(action, help=help_text)
        _add_connection_args(sp, suppress_defaults=True)
        sp.add_argument("source_id", help="source ID")
        sp.set_defaults(func=cmd_source)

    return parser


def main(argv=None):
    args = build_parser().parse_args(argv)
    host = resolve_host(getattr(args, "host", None))
    args.user = getattr(args, "user", "root")
    try:
        return args.func(args, host)
    except DeployError as exc:
        print(f"deploy: error: {exc}", file=sys.stderr)
        return 1
    except (OSError, tarfile.TarError) as exc:
        print(f"deploy: error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
