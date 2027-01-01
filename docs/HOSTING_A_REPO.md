# Hosting and publishing a Nactopus Repository

Anyone can publish packages for Nactopus on GitHub or any HTTPS host without changing Nactopus itself. The canonical path is the reusable composite GitHub publisher at the repository root (`action.yml`, implemented by `tools/publish.py`), pinned by full commit SHA. It produces a `nactopus.json` catalog plus release assets and works unsigned by default; repository signing is optional.

> **Security caveat:** Signing (when used) authenticates a publisher and gives no isolation — hooks run with system privileges on the car. Explicit unsigned trust lets a user install from an unsigned source, but it is **not** cryptographic verification. Never commit private keys, fabricate fingerprints, or treat a remote flag or directory listing as proof of verification.

## Quickstart (3 steps)

1. Copy the [sample workflow](../tools/publisher/publish.yml) into `.github/workflows/publish.yml` in your package repository.
2. Keep the pinned commit `5a57b158ee49e41428a664d3ae3363ae1f981962` (or replace it with another reviewed 40-hex commit SHA), set `packages`, and add matching `## vX.Y.Z` and `### ID X.Y.Z` headings to `CHANGELOG.md`.
3. Push tag `vX.Y.Z`. For the **very first release**, run **workflow_dispatch** on tag `vX.Y.Z` with `initial_release: true` (first with `dry_run: true`, then `dry_run: false`, and optionally `draft_only: true` to inspect the draft first).

See the [publisher workflow guide](../tools/publisher/README.md) for protected `release` environment setup (`contents: write`, `GH_TOKEN`, and optional `NACTOPUS_SIGNING_KEY_PEM`).

## Action inputs and flag matrix

Outputs are `catalog_path`, `assets_dir`, and `release_url` (empty for dry runs and draft-only runs).

| Input | Default | Meaning |
| --- | --- | --- |
| `packages` | *(required)* | JSON array of relative package directories |
| `tag` | *(required)* | Existing `v`-prefixed release version, e.g. `v1.2.0` |
| `changelog` | *(required)* | Relative Markdown file with release notes |
| `dry_run` | `'true'` | Build/verify locally with no network or `GH_TOKEN`; signs only if `NACTOPUS_SIGNING_KEY_PEM` is set |
| `initial_release` | `'false'` | Explicitly allow first publication when no prior catalog exists |
| `release_published` | `'false'` | Attach to/verify an existing published release without rewriting it |
| `draft_only` | `'false'` | Upload and verify on a retained draft without publishing or changing latest; requires `dry_run: 'false'` and conflicts with `release_published` and `--mode draft` |

| Mode | `dry_run` | `initial_release` | `release_published` | `draft_only` |
| --- | --- | --- | --- | --- |
| Local dry run | `'true'` | `'false'` / `'true'` | `'false'` | `'false'` |
| First live release | `'false'` | `'true'` | `'false'` | `'false'` |
| Retained draft check | `'false'` | `'false'` / `'true'` | `'false'` | `'true'` |
| Subsequent release | `'false'` | `'false'` | `'false'` | `'false'` |
| Verify existing release | `'false'` | `'false'` | `'true'` | `'false'` |

Read `GH_TOKEN` and `NACTOPUS_SIGNING_KEY_PEM` only from the protected job environment; never expose them to pull requests, hooks, or publisher tests. Use the same `tools/publish.py` locally and in CI.

## Publication checklist

- **Exact tagged commit & snapshot:**
  - Check out the exact tagged commit and validate every selected directory, unique package ID, and asset name.
  - Include the complete source snapshot (including unchanged packages). Package versions come from each `package.yml`.
  - Match `## vX.Y.Z` and `### ID X.Y.Z` headings in `CHANGELOG.md`; reject contradictory metadata, version regressions, and changed archive bytes at an existing ID/version.
- **Deterministic build & catalog:**
  - Build twice and compare bytes (`dist/ID-VERSION.tar.gz`, `dist/ID-VERSION.json`).
  - Emit `nactopus.json` (`schema_version: 1`, `repo`, sorted `packages` with `payload_sha256`, `sha256`, `url`, `example: false`, plus auto-emitted `download_bytes`, `archive_bytes`, `installed_bytes`, and `file_count`) and `SHA256SUMS` covering every other asset.
  - Keep manager `nactopus-release.json` separate.
- **Optional RSA-3072 signing:**
  - Leave `NACTOPUS_SIGNING_KEY_PEM` empty for unsigned output (omits `nactopus.json.sig` and `publisher.pub`).
  - When set, it must be a valid RSA-3072 private key PEM; invalid keys fail publication.
  - Emit detached binary `nactopus.json.sig` (`openssl dgst -sha256 -sign`) and `publisher.pub`, both covered by `SHA256SUMS`.
  - Protect temp key files with mode `0600` and cleanup traps.
  - Signed-to-unsigned downgrades against a prior verified signed catalog are rejected.
- **Draft, verify, publish, resume:**
  - Create a draft, upload assets, download via authenticated draft endpoints, and re-verify before publishing as latest.
  - With `draft_only: 'true'` / `--draft-only`, stop after authenticated draft verification and retain the draft.
  - Serialize releases per repository; resume only an identical owned draft; never overwrite published assets.
  - Confirm anonymous latest and tagged downloads resolve to the validated bytes. On failure, retain the draft and report the failed asset.

## Fingerprint verification

Signed releases publish `publisher.pub` alongside `nactopus.json.sig`. Given `publisher.pub` obtained over an independent trusted channel, compute:

```sh
openssl pkey -pubin -outform DER -in publisher.pub | sha256sum
```

Check both command exit statuses; the result must be 64 lowercase hex digits. Compare it with the fingerprint returned by the source check/CLI before approving when independent verification is required. A provider's own web page or the same fetched catalog is not an independent channel.

## How users add your source

- **On the car touchscreen**: open **Applications › Nactopus › Sources › Add Source**, enter `owner/repo` or a bare `https://github.com/OWNER/REPO` URL (or an explicit HTTPS catalog URL), and choose **Check Source**.
  - Verified signed source: shows **Verified publisher** and **Add Source**.
  - New unsigned source needing trust: shows **Not verified** and **Add Source Anyway**.
  - Existing unsigned source needing trust: shows **Not verified** and **Approve Anyway**.
  - **Back** leaves the source unadded. **Advanced** is only for a publisher-supplied verification code.
  - Alternatively, **Sources › Discover › Add** prefills the URL and starts **Check Source** automatically.
- **From a PC over SSH / CLI**:
  ```sh
  python3 tools/deploy.py source add https://github.com/<user>/<repo>
  ```
  The on-device CLI (`daemon/nactopus-pkg.sh`) exposes `source-preview URL`, legacy `source-add URL [name]`, and `source-confirm URL TOKEN FINGERPRINT|--trust-unsigned`. The IPC `source_add` request uses `preview_token` + `fingerprint` for signed approval, or `preview_token` + `trust_unsigned: true` for explicit unsigned trust. Legacy `source-add` does not silently approve a new unsigned third-party source.

See [SOURCES.md](SOURCES.md) for the full source/trust workflow and error troubleshooting.

## Source binding & anti-hijack guarantees

- Installed packages remain bound to the `source_id` they were installed from.
- Updates for an installed package are checked **only** against its originating `source_id`, so a third-party repository cannot hijack updates for an official package (or another repository's package) by reusing the same package ID.
- The built-in `nactopus` source (`rootedetc/Nactopus`) is the non-removable manager/self-update source. The built-in `official` demo source (`rootedetc/nactopus-demo-source`) keeps its existing raw catalog URL, is explicitly trusted as unsigned, and can be disabled or removed. Third-party sources are marked **3RD-PARTY**.

## Self-update releases (`nactopus-release.json`)

Manager self-update releases are separate from package catalogs (built with `tools/build_release.py`). See [PACKAGE_SPEC.md](PACKAGE_SPEC.md#store-self-update-manifest-nactopus-releasejson) for the `nactopus-release.json` manifest contract.

## Appendix: Legacy raw `index.json` workflow

For an existing Cydia-style repository, `tools/init_repo.py` still works:

```sh
python3 tools/init_repo.py ./my-nactopus-repo \
  --name "My Nactopus Repo" \
  --maintainer "you" \
  --url "https://raw.githubusercontent.com/<user>/<repo>/main/index.json"
```

Pack a legacy package and update `index.json` in one step:

```sh
python3 tools/pack_pkg.py /path/to/my_tweak packages/my_tweak-1.0.0.tar.gz \
  --update-index index.json \
  --url https://raw.githubusercontent.com/<user>/<repo>/main/packages/my_tweak-1.0.0.tar.gz
```

To sign a legacy feed, publish `index.json.sig` next to it:

```sh
openssl dgst -sha256 -sign repo-private.pem -out index.json.sig index.json
```

Users can provision the corresponding PEM public key at `/opt/nactopus/etc/keys/<source_id>.pub`. Raw `index.json` feeds remain supported when entered explicitly or already stored; Nactopus never guesses a branch or silently falls back after a failed catalog fetch.
