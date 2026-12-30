#!/usr/bin/env python3
"""init_repo.py <out-dir> --name "..." --maintainer "..." [--description "..."] [--url "..."]

Scaffolds a Cydia-style third-party GitHub repository for Nactopus packages,
including index.json, packages/.gitkeep, a GitHub Actions validation workflow,
and a README.md.
"""
import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_ACTION_REF = "0123456789abcdef0123456789abcdef01234567"
ACTION_REF_RE = re.compile(r"^[0-9a-f]{40}\Z")


class InitRepoError(ValueError):
    """Invalid arguments or destination state for repository scaffolding."""


VALIDATE_WORKFLOW = """name: Validate Nactopus Repository

on:
  push:
  pull_request:

jobs:
  validate-index:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Validate index.json
        run: |
          python3 - <<'PY'
          import json
          import re
          import sys
          from pathlib import Path

          ID_RE = re.compile(r"^[a-z][a-z0-9_]{0,63}\\Z")
          VER_RE = re.compile(r"^\\d+\\.\\d+\\.\\d+\\Z")
          SHA_RE = re.compile(r"^[0-9a-f]{64}\\Z")
          CATS = {"app", "interface", "audio", "camera", "utility"}

          data = json.loads(Path("index.json").read_text(encoding="utf-8"))
          assert data.get("schema_version") == 1, "schema_version must be 1"
          assert isinstance(data.get("packages"), list), "packages must be a list"

          seen = set()
          for pkg in data["packages"]:
              assert isinstance(pkg, dict), "each package must be an object"
              pid = pkg.get("id")
              assert isinstance(pid, str) and ID_RE.match(pid), f"bad id: {pid!r}"
              assert pid not in seen, f"duplicate package id: {pid}"
              seen.add(pid)
              assert isinstance(pkg.get("name"), str) and pkg["name"].strip(), f"{pid}: missing name"
              assert isinstance(pkg.get("author"), str) and pkg["author"].strip(), f"{pid}: missing author"
              assert isinstance(pkg.get("description"), str) and pkg["description"].strip(), f"{pid}: missing description"
              assert isinstance(pkg.get("version"), str) and VER_RE.match(pkg["version"]), f"{pid}: bad version"
              assert pkg.get("category") in CATS, f"{pid}: bad category"
              assert isinstance(pkg.get("firmware"), list) and pkg["firmware"], f"{pid}: firmware must be nonempty"
              assert isinstance(pkg.get("hardware"), list), f"{pid}: hardware must be list"
              assert isinstance(pkg.get("conflicts"), list), f"{pid}: conflicts must be list"
              assert isinstance(pkg.get("requires_reboot"), bool), f"{pid}: requires_reboot must be bool"
              assert isinstance(pkg.get("settings_schema"), list), f"{pid}: settings_schema must be list"
              is_example = bool(pkg.get("example", False))
              if not is_example:
                  url = pkg.get("url")
                  assert isinstance(url, str) and url.startswith("https://"), f"{pid}: url must be https://"
                  sha = pkg.get("sha256")
                  psha = pkg.get("payload_sha256")
                  assert isinstance(sha, str) and SHA_RE.match(sha) and sha != "0" * 64, f"{pid}: bad sha256"
                  assert isinstance(psha, str) and SHA_RE.match(psha) and psha != "0" * 64, f"{pid}: bad payload_sha256"

          print(f"index.json valid ({len(seen)} packages)")
          PY
"""


def _build_readme(name: str, maintainer: str, description: str, url: str) -> str:
    return (
        f"# {name}\n\n"
        f"{description}\n\n"
        f"Maintainer: {maintainer}\n\n"
        "## Adding this source in Nactopus\n\n"
        "- On the car: open **Applications › Connectivity › Nactopus › Sources › + Add Source** "
        f"and enter:\n\n"
        f"  `{url}`\n\n"
        "- From your PC over SSH:\n\n"
        "  ```sh\n"
        f"  python3 tools/deploy.py source add {url}\n"
        "  ```\n\n"
        "## Adding or updating a package\n\n"
        "1. Scaffold or edit your package directory with `tools/init_pkg.py`.\n"
        "2. Pack the release archive and update `index.json`:\n\n"
        "   ```sh\n"
        "   python3 tools/pack_pkg.py <pkg-dir> packages/<id>-<ver>.tar.gz \\\n"
        "     --update-index index.json \\\n"
        "     --url https://raw.githubusercontent.com/<user>/<repo>/main/packages/<id>-<ver>.tar.gz\n"
        "   ```\n\n"
        "## Optional OpenSSL signing\n\n"
        "Publisher releases are unsigned by default and still include\n"
        "`SHA256SUMS`; no signing key is required. You may optionally sign a\n"
        "legacy detached `index.json.sig` alongside `index.json`:\n\n"
        "```sh\n"
        "openssl dgst -sha256 -sign repo-private.pem -out index.json.sig index.json\n"
        "```\n\n"
        "## Publishing releases with the generic workflow\n\n"
        "This repository also includes `.github/workflows/publish.yml`, which uses\n"
        "the reusable Nactopus publisher action pinned by full commit SHA.\n\n"
        "1. Write each package source as `package.yml` (with `payload/` and\n"
        "   optional lifecycle hooks) and list every package directory in the\n"
        "   workflow's `packages` JSON array.\n"
        "2. Add a `CHANGELOG.md` section `## vX.Y.Z` with one `### ID X.Y.Z`\n"
        "   section for every package in the release.\n"
        "3. Push a matching `vX.Y.Z` tag. Configure the protected `release`\n"
        "   environment with required reviewers. Signing is optional: leave\n"
        "   `NACTOPUS_SIGNING_KEY_PEM` unset for unsigned releases, or add an\n"
        "   RSA-3072 secret to sign and publish `publisher.pub` /\n"
        "   `nactopus.json.sig`. An invalid key fails, and a signed catalog cannot\n"
        "   silently downgrade to unsigned. Use `dry_run: 'true'` (unsigned\n"
        "   unless a key is provided) and `initial_release: 'true'` for the\n"
        "   initial dry run; use `draft_only: 'true'` with `dry_run: 'false'` to\n"
        "   upload and verify a retained draft without publishing or changing\n"
        "   latest.\n\n"
        "Run the publisher locally with `python3 tools/publish.py` from the\n"
        "Nactopus checkout, or inspect `tools/publisher/README.md` for the\n"
        "complete caller workflow and optional key fingerprint commands.\n"
    )


def _build_publish_workflow(action_ref: str, packages_json: str) -> str:
    template_path = ROOT / "tools" / "publisher" / "publish.yml"
    if template_path.is_file():
        text = template_path.read_text(encoding="utf-8")
        text = text.replace(
            "rootedetc/Nactopus@0123456789abcdef0123456789abcdef01234567",
            f"rootedetc/Nactopus@{action_ref}",
        )
        text = text.replace(
            "'[\"packages/base\", \"packages/hello\"]'",
            repr(packages_json),
        )
        return text
    return (
        "name: Publish Nactopus Packages\n\n"
        "on:\n  push:\n    tags: [\"v*\"]\n\n"
        "permissions:\n  contents: read\n\n"
        "jobs:\n  publish:\n    runs-on: ubuntu-latest\n"
        "    environment: release\n    permissions:\n      contents: write\n"
        "    concurrency:\n      group: nactopus-publish-${{ github.repository }}\n"
        "      cancel-in-progress: false\n"
        "    steps:\n"
        "      - uses: actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683\n"
        "        with:\n          ref: ${{ github.ref }}\n          fetch-depth: 0\n"
        "      - name: Publish Nactopus release\n"
        f"        uses: rootedetc/Nactopus@{action_ref}\n"
        "        with:\n"
        f"          packages: {packages_json!r}\n"
        "          tag: ${{ github.ref_name }}\n"
        "          changelog: CHANGELOG.md\n"
        "          dry_run: 'false'\n"
        "          draft_only: 'false'\n"
        "        env:\n"
        "          GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n"
        "          # Optional: unset/empty publishes unsigned with SHA256SUMS.\n"
        "          NACTOPUS_SIGNING_KEY_PEM: ${{ secrets.NACTOPUS_SIGNING_KEY_PEM }}\n"
    )


def _build_changelog_template() -> str:
    return (
        "# Changelog\n\n"
        "<!-- Add one heading matching each release tag and one package section per selected package. -->\n\n"
        "## v0.1.0\n\n"
        "### example 0.1.0\n\n"
        "- Initial release.\n"
    )


def init_repo(
    out_dir: Path | str,
    *,
    name: str,
    maintainer: str,
    description: str | None = None,
    url: str = "https://raw.githubusercontent.com/<user>/<repo>/main/index.json",
    force: bool = False,
    action_ref: str = DEFAULT_ACTION_REF,
    packages_json: str = '["packages/hello"]',
) -> Path:
    if not name or not name.strip():
        raise InitRepoError("--name must be a nonempty string")
    if not maintainer or not maintainer.strip():
        raise InitRepoError("--maintainer must be a nonempty string")
    if not url or not url.startswith("https://"):
        raise InitRepoError("--url must start with https://")
    if not isinstance(action_ref, str) or not ACTION_REF_RE.match(action_ref):
        raise InitRepoError(
            "--action-ref must be a full 40-character lowercase hex commit SHA"
        )
    try:
        parsed_packages = json.loads(packages_json)
    except json.JSONDecodeError as exc:
        raise InitRepoError(f"--packages must be a JSON array: {exc}") from None
    if not isinstance(parsed_packages, list) or not all(
        isinstance(item, str) and item for item in parsed_packages
    ):
        raise InitRepoError("--packages must be a JSON array of nonempty relative directories")
    normalized_packages = json.dumps(parsed_packages, ensure_ascii=False)

    out = Path(out_dir)
    if out.exists():
        if not out.is_dir():
            raise InitRepoError(f"destination exists and is not a directory: {out}")
        if any(out.iterdir()) and not force:
            raise InitRepoError(
                f"destination directory is not empty: {out} (pass --force to overwrite)"
            )
    out.mkdir(parents=True, exist_ok=True)

    desc = (
        description.strip()
        if description and description.strip()
        else f"Third-party Nactopus package repository maintained by {maintainer.strip()}."
    )

    index = {
        "schema_version": 1,
        "repo": {
            "name": name.strip(),
            "description": desc,
            "maintainer": maintainer.strip(),
            "url": url.strip(),
        },
        "packages": [],
    }
    (out / "index.json").write_text(
        json.dumps(index, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )

    packages_dir = out / "packages"
    packages_dir.mkdir(parents=True, exist_ok=True)
    (packages_dir / ".gitkeep").write_text("", encoding="utf-8")

    wf_dir = out / ".github" / "workflows"
    wf_dir.mkdir(parents=True, exist_ok=True)
    (wf_dir / "validate.yml").write_text(VALIDATE_WORKFLOW, encoding="utf-8")

    (out / ".github" / "workflows" / "publish.yml").write_text(
        _build_publish_workflow(action_ref, normalized_packages),
        encoding="utf-8",
    )
    (out / "CHANGELOG.md").write_text(_build_changelog_template(), encoding="utf-8")

    (out / "README.md").write_text(
        _build_readme(name.strip(), maintainer.strip(), desc, url.strip()),
        encoding="utf-8",
    )
    return out


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Scaffold a Cydia-style third-party Nactopus GitHub repository."
    )
    parser.add_argument("out_dir", help="Destination directory for the repository")
    parser.add_argument("--name", required=True, help="Repository display name")
    parser.add_argument("--maintainer", required=True, help="Repository maintainer")
    parser.add_argument("--description", default=None, help="Repository description")
    parser.add_argument(
        "--url",
        default="https://raw.githubusercontent.com/<user>/<repo>/main/index.json",
        help="Public HTTPS URL of index.json",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Allow scaffolding into a non-empty directory",
    )
    parser.add_argument(
        "--action-ref",
        default=DEFAULT_ACTION_REF,
        help="Full 40-hex commit SHA used to pin rootedetc/Nactopus in the caller workflow",
    )
    parser.add_argument(
        "--packages",
        default='["packages/hello"]',
        help="JSON array of relative package directories for the generated publish workflow",
    )
    return parser


def main(argv=None) -> int:
    args = build_parser().parse_args(argv)
    try:
        out = init_repo(
            args.out_dir,
            name=args.name,
            maintainer=args.maintainer,
            description=args.description,
            url=args.url,
            force=args.force,
            action_ref=args.action_ref,
            packages_json=args.packages,
        )
    except (InitRepoError, OSError) as exc:
        print(f"init_repo: error: {exc}", file=sys.stderr)
        return 1
    print(f"Scaffolded Nactopus repository '{args.name}' in {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
