#!/usr/bin/env python3
"""Canonical Nactopus package SDK CLI.

Usage from a publisher checkout::

    python3 tools/nactopus.py init hello --type app
    python3 tools/nactopus.py validate hello
    python3 tools/nactopus.py build hello --out dist
    python3 tools/nactopus.py test hello

All manifest-internal paths resolve relative to the package root.  Validation
and build parse package.yml with the strict stdlib YAML subset and never
execute publisher code.  ``test`` runs hooks only inside a required OS
sandbox in a disposable root.
"""
import argparse
import json
import sys
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

from sdk.build import build_package, compile_package  # noqa: E402
from sdk.errors import SdkError  # noqa: E402
from sdk.scaffold import init_package  # noqa: E402
from sdk.testing import run_package_test  # noqa: E402


def _repo_version():
    version_file = TOOLS_DIR.parent / "VERSION"
    try:
        text = version_file.read_text(encoding="utf-8").strip()
    except OSError:
        return "0.2.1"
    return text or "0.2.1"


def build_parser():
    parser = argparse.ArgumentParser(
        prog="nactopus",
        description="Build, validate and isolated-test Nactopus packages.",
    )
    parser.add_argument(
        "--version", action="version", version=f"nactopus {_repo_version()}"
    )
    sub = parser.add_subparsers(dest="command", required=True)

    init = sub.add_parser("init", help="scaffold a new package directory")
    init.add_argument("id", help="package ID matching ^[a-z][a-z0-9_]{0,63}$")
    init.add_argument(
        "target", nargs="?", default=None,
        help="optional destination directory (same as --dir; default: ./<id>)",
    )
    init.add_argument(
        "--type", dest="package_type", choices=("app", "utility"), default="utility",
        help="package template type (default: utility)",
    )
    init.add_argument("--dir", default=None, help="destination directory (default: ./<id>)")
    init.add_argument("--name", default=None, help="display name")
    init.add_argument("--author", default="Nactopus Developer", help="package author")
    init.add_argument("--description", default=None, help="package description")
    init.add_argument(
        "--firmware", default="44.07.33.32", help="target firmware (default: 44.07.33.32)"
    )
    init.add_argument("--force", action="store_true", help="overwrite into a non-empty directory")

    validate = sub.add_parser("validate", help="validate a package directory")
    validate.add_argument("package", help="package root directory")

    build = sub.add_parser("build", help="compile package.yml into a reproducible archive")
    build.add_argument("package", help="package root directory")
    build.add_argument("--out", default="dist", help="output directory (default: dist)")

    test = sub.add_parser("test", help="run the lifecycle in a disposable isolated root")
    test.add_argument("package", help="package root directory")
    test.add_argument(
        "--timeout", type=float, default=None,
        help="per-hook timeout in seconds (default: NACTOPUS_HOOK_TIMEOUT or 60)",
    )
    return parser


def main(argv=None):
    args = build_parser().parse_args(argv)
    try:
        if args.command == "init":
            if args.dir is not None and args.target is not None:
                raise SdkError(
                    "specify the destination with either --dir or the positional path, not both",
                    field="dir",
                )
            destination = args.dir if args.dir is not None else (
                args.target if args.target is not None else args.id
            )
            target = init_package(
                args.id,
                destination,
                package_type=args.package_type,
                name=args.name,
                author=args.author,
                description=args.description,
                firmware=args.firmware,
                force=args.force,
            )
            print(f"Scaffolded Nactopus {args.package_type} package '{args.id}' in {target}")
            print(f"  python3 tools/nactopus.py validate {target}")
            print(f"  python3 tools/nactopus.py build {target} --out dist")
            print(f"  python3 tools/nactopus.py test {target}")
            return 0
        if args.command == "validate":
            compiled = compile_package(args.package)
            print(
                f"OK: {compiled.manifest['id']} {compiled.manifest['version']} "
                f"({compiled.source_kind})"
            )
            return 0
        if args.command == "build":
            artifacts = build_package(args.package, args.out)
            summary = {
                "id": artifacts.id,
                "version": artifacts.version,
                "archive": str(artifacts.archive_path),
                "manifest": str(artifacts.manifest_path),
                "archive_sha256": artifacts.archive_sha256,
                "payload_sha256": artifacts.payload_sha256,
            }
            print(json.dumps(summary, indent=2))
            return 0
        if args.command == "test":
            result = run_package_test(args.package, timeout=args.timeout)
            print(json.dumps(result, indent=2))
            return 0
        raise AssertionError(f"unknown command {args.command}")
    except SdkError as exc:
        print(f"nactopus: error: {exc}", file=sys.stderr)
        return 1
    except OSError as exc:
        print(f"nactopus: error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
