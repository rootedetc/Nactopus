# Hosting and publishing a Nactopus Repository

Anyone can publish packages for Nactopus on GitHub or any HTTPS host without changing Nactopus itself. The 0.1.0 path is the reusable composite GitHub publisher at the repository root (`action.yml`, implemented by `tools/publish.py`), pinned by full commit SHA. It produces a `nactopus.json` catalog plus release assets and works without signing keys by default; repository signing is optional. The legacy `init_repo.py` / `pack_pkg.py` raw `index.json` workflow remains supported for existing feeds.

Signing (when used) authenticates a publisher and gives no isolation: hooks run with system privileges on the car. Users should add sources only after **Check Source**; for signed releases, compare the source-check/CLI fingerprint over an independent channel when independent verification is required. The touch flow uses a plain-language **Add Source Anyway** confirmation for unsigned third-party sources, which is explicit trust rather than cryptographic verification. Never commit private keys, fabricate fingerprints or treat a remote flag or directory listing as proof of verification.

## 1. Publish with the reusable GitHub action

Copy the [sample workflow](../tools/publisher/publish.yml) into `.github/workflows/publish.yml` in your package repository. The sample runs validation through the Nactopus action, so your repository only needs the package files and changelog.

1. Replace the placeholder commit with `e4d2cd2e9d907ee0ad2057b3f150a0920a60deb2`, a published version of the Nactopus action. Set the package paths and add matching tag and package version headings to your changelog.
2. Set `initial_release: 'true'` for your first catalog. Leave `dry_run: 'true'` for the first check. The workflow builds and validates the packages without publishing.
3. When the check passes, use `dry_run: 'false'`. Use `draft_only: 'true'` if you want to inspect the uploaded files before making the release public. Set `initial_release: 'false'` for later releases.
4. After publication, add your GitHub repository as a source in Nactopus. See the [Sources guide](SOURCES.md) for adding it manually and submitting it to Discover.

The sample uses a protected `release` environment and `contents: write` for publication. See the [publisher workflow guide](../tools/publisher/README.md) for configuration.

Action inputs and outputs:

| Input | Meaning |
| --- | --- |
| `packages` | JSON array of relative package directories |
| `tag` | Existing `v`-prefixed release version, e.g. `v1.2.0` |
| `changelog` | Relative Markdown file with release notes |
| `dry_run` | Default `true`; builds/verifies locally with no network and no secrets; signs only when `NACTOPUS_SIGNING_KEY_PEM` is set |
| `initial_release` | Optional; default `false`; explicitly allows first publication when no prior catalog exists |
| `release_published` | Optional; default `false`; attaches to/verifies an existing published release without rewriting it |
| `draft_only` | Optional; default `false`; uploads and verifies assets on a retained draft without publishing or changing latest; requires `dry_run: 'false'` and conflicts with `release_published` and `--mode draft` |

Outputs are `catalog_path`, `assets_dir` and `release_url` (empty for dry runs and draft-only runs). Grant `contents: write` only to the protected publishing job. `GH_TOKEN` is needed only for live publication and is never used by dry runs. No signing key is required by default: omit or leave `NACTOPUS_SIGNING_KEY_PEM` empty for unsigned releases, or provide an RSA-3072 private key PEM from a protected environment to sign. Read both secrets only from that job's protected environment; never expose them to pull requests, hooks or publisher tests. Use the same `tools/publish.py` locally and in CI.

### Publication rules

1. **Exact tagged commit and complete snapshot.** Check out the exact tagged commit. Validate every selected directory, unique package IDs and asset names. Require a complete source snapshot including unchanged packages. The tag identifies the catalog release; package versions come independently from each `package.yml`. Require a matching Markdown heading `## vX.Y.Z` for release notes and `### ID X.Y.Z` sections for each package under it. Convert each nonempty section into a current `{version, notes}` changelog entry before building while preserving older notes. Reject contradictory metadata, version regression and changed archive bytes at an existing ID/version against the prior verified catalog. When no prior release exists, initial publication requires explicit opt-in (`initial_release: true` or `--initial-release`; false by default). `--release-published` (or `release_published: true`) attaches to an existing release without rewriting its published assets, in addition to the default draft flow.
2. **Build twice and compare bytes.** Produce `dist/ID-VERSION.tar.gz` and `dist/ID-VERSION.json` deterministically. Generate `nactopus.json` as UTF-8 v1 catalog with `schema_version: 1`, `repo` metadata and packages sorted by ID: copy every manifest field, rename `sha256` to `payload_sha256`, set `example: false`, set `sha256` to the compressed archive digest and `url` to `https://github.com/OWNER/REPO/releases/download/TAG/ID-VERSION.tar.gz`. Always include all archives, `nactopus.json` and `SHA256SUMS` covering every other asset. When signing is configured, also include `nactopus.json.sig` and `publisher.pub` (both are covered by `SHA256SUMS`); unsigned releases omit both signature assets. Keep manager `nactopus-release.json` entirely separate.
3. **Optional catalog signing.** No key is required by default. When `NACTOPUS_SIGNING_KEY_PEM` is unset or empty, build and verify unsigned assets with checksums. When it is set (nonempty), it must be a valid RSA-3072 private key PEM; invalid keys fail publication instead of silently producing unsigned output. Sign the exact catalog bytes with OpenSSL `dgst -sha256 -sign` and a binary detached signature, export the PEM public key, and display the fingerprint as SHA-256 of DER SubjectPublicKeyInfo — equivalently, pipe `openssl pkey -pubin -outform DER` output into SHA-256 — as 64 lowercase hex digits, checking both command exit statuses. Protect temporary key files with mode `0600` and cleanup traps. Dry runs need no key and never use `GH_TOKEN`; if a key is set locally it is validated and used for local signing. Refuse a signed-to-unsigned downgrade: when the prior verified catalog includes a signature, unsigned output fails and the release must be signed. Independently verify checksums, any signature, archive structure, manifest parity, references and dependency closure through consumer code.
4. **Draft, verify, publish, resume.** Create a draft, upload assets, download them through authenticated draft asset endpoints and verify again. Publish as latest stable only after all checks pass. With `draft_only: true` / `--draft-only` (requiring `dry_run: false`; conflicting with `release_published` and `--mode draft`), stop after authenticated draft upload and verification, retaining the draft without publishing or changing latest. Serialize releases per repository. Resume only an identical owned draft; reject collisions and never overwrite published assets. On failure retain the draft and report the failed asset. Confirm anonymous latest and tagged downloads resolve to the validated bytes. If public verification fails, stop announcements and flag the source unavailable. Never rewrite another publisher's release.

### Fingerprint verification

Signed releases publish `publisher.pub` alongside `nactopus.json.sig`. Given `publisher.pub` downloaded over an independent trusted channel, compute:

```sh
openssl pkey -pubin -outform DER -in publisher.pub | sha256sum
```

Check both command exit statuses; the result must be 64 lowercase hex digits. Compare it with the fingerprint returned by the source check/CLI before approving the source when independent verification is required. A provider's own web page or the same fetched catalog is not an independent channel. Unsigned releases publish no `publisher.pub` or fingerprint. They remain clearly labeled browse-only until the user explicitly trusts the unsigned source through **Add Source Anyway** or a publisher key is deliberately provided/pinned for a signed feed; explicit unsigned trust still does not make the feed verified.

## 2. Legacy: scaffold a raw `index.json` repository

For an existing Cydia-style repository, `tools/init_repo.py` still works:

```sh
python3 tools/init_repo.py ./my-nactopus-repo \
  --name "My Nactopus Repo" \
  --maintainer "you" \
  --url "https://raw.githubusercontent.com/<user>/<repo>/main/index.json"
```

This creates `index.json` (`schema_version: 1`, optional `repo` metadata, `packages: []`), `README.md`, `packages/.gitkeep` and `.github/workflows/validate.yml`. Push it to a public GitHub repository.

Pack a legacy package and update its catalog in one step:

```sh
python3 tools/pack_pkg.py /path/to/my_tweak packages/my_tweak-1.0.0.tar.gz \
  --update-index index.json \
  --url https://raw.githubusercontent.com/<user>/<repo>/main/packages/my_tweak-1.0.0.tar.gz
```

`pack_pkg.py` computes `payload_sha256` and archive `sha256`, sets `"example": false`, and atomically inserts or replaces the entry. Commit and push both files.

Optional metadata fields (`summary`, `changelog`, `screenshots` — up to 4 `https://` URLs — and `icon_url` — `https://` URL) enrich cards and detail sheets. Nactopus fetches remote images on demand via the daemon's static `curl` (`fetch_media`) into an LRU-capped RAM cache at `/tmp/nactopus/img/` (max 2 MB/file, cap 8 files).

### Legacy raw feed URLs and signatures

A raw `index.json` feed may be added by explicit HTTPS JSON URL or legacy GitHub shorthand where preserved. For compatibility, GitHub source input now normalizes to the publisher `nactopus.json` location; raw `index.json` feeds remain supported when entered explicitly or already stored. Nactopus never guesses a branch or silently falls back after a failed catalog fetch.

To sign a legacy feed, publish `index.json.sig` next to it:

```sh
openssl dgst -sha256 -sign repo-private.pem -out index.json.sig index.json
```

Users can provision the corresponding PEM public key at `/opt/nactopus/etc/keys/<source_id>.pub` (or obtain it through **Check Source** where supported). Without a pinned key or explicit unsigned approval, a legacy feed remains clearly labeled browse-only; with a key, Nactopus requires a valid detached SHA-256 signature at `<index_url>.sig` before replacing its cache. Explicit unsigned trust is separate from signature verification. Key changes require deliberate re-enrollment; existing source bindings never transfer to a different origin.

See [SOURCES.md](SOURCES.md) for the full source/trust workflow and error troubleshooting.

## 3. How users add your source

- **On the car touchscreen**: open **Applications › Nactopus › Sources › Add Source**, paste `owner/repo` or a bare `https://github.com/OWNER/REPO` URL (or an explicit HTTPS catalog URL), and choose **Check Source**. A verified signed source shows **Verified publisher** and an **Add Source** action. An unsigned source shows **Not verified**, a plain-language warning and the single **Add Source Anyway** action; that explicit trust is not signature verification. **Back** leaves the source unadded. The secondary **Advanced** page is only for a publisher-supplied verification code. Alternatively, **Sources › Discover › Add** prefills the URL and starts the same check automatically. Signed confirmation uses the preview token/fingerprint and pins the key under `etc/keys/SOURCE_ID.pub` where required.
- **From a PC over SSH**:
  ```sh
  python3 tools/deploy.py source add https://github.com/<user>/<repo>
  ```
  The on-device CLI exposes `source-preview URL`, legacy `source-add URL [name]`, and signed `source-confirm URL TOKEN FINGERPRINT`. The IPC `source_add` request uses the preview token and fingerprint for signed approval, or `trust_unsigned: true` with a valid preview token for the explicit unsigned UI flow. Legacy `source-add` does not silently approve a new unsigned third-party source.

Untrusted unsigned publisher catalogs remain clearly labeled browse-only. Signed feeds require deliberate **Check Source** confirmation and key pinning before becoming verified; explicitly trusted unsigned feeds remain distinct from verified feeds. Directory listings are discovery metadata, not trust approval.

## 4. Self-update releases (`nactopus-release.json`)

Nactopus itself uses `check-self-update` to check `NACTOPUS_SELF_UPDATE_URL` (default `https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json`) and `self-update` for a direct manager update. This manager release manifest is separate from package publisher catalogs. **No public release or manager-update URL is published yet**, so the default endpoint can report no update or a download failure; do not announce or treat that as a verified update. Generate a future manifest with:

```sh
python3 tools/build_release.py dist/release \
  --url-base https://github.com/<user>/<repo>/releases/latest/download \
  [--version X.Y.Z] [--changelog "..."] \
  [--requires-reinstall | --allow-self-update] [--reinstall-instructions "..."] \
  [--include-deps] [--sign-key <pem>]
```

`tools/build_release.py` defaults to `requires_reinstall: true`; `--requires-reinstall` selects that policy explicitly. Use it for 0.1.0 and any release containing generated-page or overlay changes. This path fails closed: a reinstall-required check returns `available: false` with instructions, direct `self-update` refuses before archive download, and `update_all` / **Update All** does not queue that manager release. Publish the generated `requires_reinstall: true` and `reinstall_instructions` metadata unchanged. The archive's root `REINSTALL_REQUIRED.txt` also makes legacy clients reject it during archive validation before any file swap. The guard is not an installable payload.

`--allow-self-update` is an explicit opt-in only for a certified in-place update after verifying that the archive needs no page/overlay migration. When `--sign-key` is supplied, upload the generated signature alongside the manifest; clients fail closed without a readable provisioned pin (`etc/self-update.pub`, `etc/keys/nactopus.pub` or `etc/publisher.pub`) and a valid detached signature, refusing before archive download or any mutation. Archives explicitly allowed for in-place update contain only `VERSION`, `ui/**`, `daemon/nactopusd.sh`, `daemon/nactopus-pkg.sh`, `daemon/sources.sh`, `daemon/resolve.jq`, and optional `etc/ca-bundle.crt`, `bin/curl`, `bin/jq`—never `system/*`, `pages/*`, `etc/sources.json`, `etc/keys/*`, `etc/nactopus.conf`, `packages/*`, `config/*`, `state/*`, or the reinstall guard.

## 5. Source binding & anti-hijack guarantees

- Installed packages remain bound to the `source_id` they were installed from.
- Updates for an installed package are checked **only** against its originating `source_id`, so a third-party repository cannot hijack updates for an official package (or another repository's package) by reusing the same package ID.
- The built-in `nactopus` source (`rootedetc/Nactopus`) is the non-removable manager/self-update source. The built-in `official` demo source (`rootedetc/nactopus-demo-source`) keeps its existing raw catalog URL, is explicitly trusted as unsigned, and can be disabled or removed. Third-party sources are marked **3RD-PARTY**; untrusted unsigned or unpinned legacy feeds remain browse-only, while explicit unsigned approval is not cryptographic verification.
- Signing authenticates a publisher but provides no sandbox. Hooks run with system privileges.
