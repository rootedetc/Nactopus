# Sources, directory, keys and verification

This guide covers adding sources, the curated directory, publisher keys, signature verification, cache behavior and troubleshooting in **Nactopus 0.1.0**. The documented emulator target is Wave 4 `44.07.33.32`; it is not a physical-device compatibility claim. Nothing in this repository fabricates a publisher key, fingerprint, catalog signature or hardware measurement. Built-in source identities and URLs come from `etc/sources.json`; any official pins must be provisioned through trusted installation and independently verified before release.

## Built-in default sources

Nactopus 0.1.0 includes two different built-in source roles:

| ID | Source | Reference | Role and trust |
| --- | --- | --- | --- |
| `nactopus` | **Nactopus** | `https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json` | Non-removable manager/self-update source (`kind: "self_update"`). Its identity is separate from package publisher trust. |
| `official` | **Nactopus Demo Source** | `https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json` | Removable official demo/showcase repository with no core framework dependencies. It is bundled as `trusted_unsigned: true`, so it works without a publisher key; that explicit built-in trust is not cryptographic verification. |

The demo source can be disabled or removed. The main Nactopus source cannot be removed through the normal source UI. Static `official` or `verified` fields in configuration are not, by themselves, evidence of a real signature, a confirmed fingerprint or a physical NAC result.

The manager URL above is only a configured default. **No public release or manager-update URL is published yet.** `check-self-update` can therefore report no update or a download failure; direct `self-update` and `update_all` must not treat that as a verified release. Both `check-self-update` and `self-update` fail closed: they require a readable provisioned manager pin (`etc/self-update.pub`, `etc/keys/nactopus.pub` or `etc/publisher.pub`) and a valid detached OpenSSL signature, and refuse before the release archive is downloaded or any file changes when the pin is missing or the signature is bad/missing. New manager builds default to `requires_reinstall: true` and fail closed before an in-place archive swap; only certified in-place releases may use the explicit `--allow-self-update` builder opt-in. See [OPERATIONS.md](OPERATIONS.md#reinstall-and-manager-updates-010).

## Sources › Discover and the curated directory

**Sources › Discover** lists entries from the versioned `sources-directory.json` document at the repository root. The daemon fetches the default directory URL:

```text
https://raw.githubusercontent.com/rootedetc/Nactopus/main/sources-directory.json
```

The fetch is bounded (1 MiB and 30 seconds in the current implementation), validated, normalized and cached in RAM at `/tmp/nactopus/cache/directory.json`. The cache includes the fetch time and the allowed display fields. The Discover sheet shows each entry's name, author, description and optional tags; the schema also permits a `homepage` for the publisher's repository page. An already configured URL is marked **ADDED**.

Selecting **Add** on a directory entry opens **Add Source** with that entry's URL prefilled and automatically starts **Check Source**. This is a shortcut to the same check-and-confirm flow, not a one-tap trust decision or an automatic installation. Review the result and complete the applicable confirmation below. Unlisted, private and self-hosted sources can still be added manually through **Sources › Add Source**.

A directory listing is curation metadata, not publisher authentication. It does not verify a catalog signature, package contents, key fingerprint or device compatibility.

### Submitting a source to the directory

Community developers submit their own source by opening a Pull Request that adds an entry to `sources-directory.json`. Entries live under the `sources` array in a document with `schema_version: 1`:

```json
{
  "schema_version": 1,
  "sources": [
    {
      "id": "my-source",
      "name": "My Community Source",
      "author": "my-handle",
      "description": "Short description of what this source offers.",
      "url": "https://github.com/OWNER/REPO/releases/latest/download/nactopus.json",
      "homepage": "https://github.com/OWNER/REPO",
      "tags": ["apps", "utilities"]
    }
  ]
}
```

- Required: `id` (2–48 characters, matching `^[a-z0-9][a-z0-9_-]{1,47}$`, unique), `name` (nonempty, max 80), `author` (nonempty, max 60), `description` (nonempty, max 240) and `url` (unique, safe `https://` URL without credentials, whitespace, query or fragment; max 2048 characters).
- Optional: `homepage` (the same HTTPS rules) and `tags` (up to 5 nonempty strings, max 32 characters each, without control characters).
- Directory `url` values must be explicit HTTPS URLs. The `owner/repo` shorthand is accepted by the manual Add Source normalizer, but is not a valid directory `url` value. Use `homepage` for the repository page and `url` for the catalog feed.
- Keep entries accurate and submit only sources you are authorized to publish. Listing a source does not approve its packages or keys.

CI validates directory PRs with **Directory Check** (`.github/workflows/directory-check.yml`). The same check runs locally without network access:

```sh
python3 tools/validate_directory.py
# or validate another JSON file:
python3 tools/validate_directory.py --file /path/to/sources-directory.json
```

## Source URL forms

Manual Add Source and the source CLI accept these forms:

| Input | Normalized catalog |
| --- | --- |
| `owner/repo` | `https://github.com/OWNER/REPO/releases/latest/download/nactopus.json` |
| `https://github.com/OWNER/REPO` (optional trailing `/` or `.git`) | Same canonical GitHub release asset URL |
| Explicit `https://.../catalog.json` | Kept as entered; sibling `publisher.pub` and `<catalog-url>.sig` are used where supported |
| Legacy raw `index.json` URL or preserved stored GitHub shorthand | Existing legacy behavior retained |

Rules:

- Validate exactly two safe GitHub path segments for GitHub shorthand. Reject credentials, query strings, fragments, encoded separators (`%2f`, `%5c`) and traversal. Deduplicate GitHub identities case-insensitively.
- Never guess a branch and never silently fall back from a failed publisher catalog to a raw `index.json` URL.
- Saved source IDs, existing explicit HTTPS JSON URLs, raw `index.json` feeds, existing GitHub shorthand behavior for stored records and v1 catalogs remain preserved. Stored shorthand migrates using the old normalizer before new input rules apply.

## Check Source and confirmation flow

### Manual Add Source

1. Open **Sources › Add Source**. Enter a URL with the keyboard or paste it, then choose **Check Source**. The secondary **Advanced** page is only for a verification code supplied by a publisher; most sources do not need it.
2. Review the source name, canonical URL, package count and verification state. The daemon check can also return a fingerprint and a single-use `preview_token`; the normal touch flow does not require a separate fingerprint-typing step.
3. A signed source whose signature verifies shows **Verified publisher**. Choose **Add Source** to confirm it. The daemon checks the preview token and fingerprint and pins the publisher key atomically under `/opt/nactopus/etc/keys/SOURCE_ID.pub` when required.
4. An unsigned or unverified source shows **Not verified** and a plain-language warning. After reviewing the source and warning, the single **Add Source Anyway** action records explicit trust in that unsigned source; it does not make it signed or `verified`. **Back** returns without adding the source. Confirmation is one explicit action, not a separate trust switch or key-entry step. Without confirmation, an untrusted unsigned source remains **browse-only**.
5. For the bundled demo source, the built-in `trusted_unsigned` policy already applies. For an existing unsigned source, **Reapprove** uses the same explicit confirmation flow.

For signed publishers, independently compare the publisher fingerprint with a trusted channel before approval when using the CLI or when independent verification is required. Do not treat a fingerprint fetched from the same catalog as independent proof. The touch flow's plain-language confirmation is not a substitute for cryptographic verification.

### Discover

Choose **Sources › Discover › Refresh**, review the listing, then choose **Add** on an entry. Nactopus opens the prefilled Add Source sheet and starts **Check Source** automatically. Complete the same verified or unverified confirmation as above; no source is added merely by opening Discover or tapping **Add**.

Source checks are invalidated when the catalog, source state or pin changes. A preview token is single-use, bound to its inputs, source digest, pin, installed state and boot, and expires after five minutes by default. Confirmation rechecks the current bytes and state; stale or changed checks fail with an error such as `stale_preview`, `expired_token`, `fingerprint_mismatch` or `key_changed` instead of applying old approval.

## Compute a fingerprint yourself

For a PEM public key `publisher.pub`:

```sh
openssl pkey -pubin -outform DER -in publisher.pub | sha256sum
```

Check both command exit statuses; output must be 64 lowercase hex digits. On systems without `sha256sum`, use `shasum -a 256` or `openssl dgst -sha256`. The signature itself is binary detached RSA-3072 over the exact catalog bytes:

```sh
openssl dgst -sha256 -sign publisher-private.pem -out nactopus.json.sig nactopus.json
openssl dgst -sha256 -verify publisher.pub -signature nactopus.json.sig nactopus.json
```

Never commit private keys. Dry runs use disposable keys and local fixtures only. Signing authenticates a publisher and gives no isolation or sandbox: package hooks run with system privileges.

## Trust and key-change rules

- `verified` is derived from actual OpenSSL signature verification with the applicable pinned key, never from a remote flag or a static `official` label.
- The built-in `nactopus` self-update source follows the same rule: its row derives `verified`, `signature_verified`, `signature_status` and `install_allowed` from the recorded OpenSSL check and the current pin (including `etc/self-update.pub`). A successful no-pin HTTPS fetch remains `synced` for display but is never `verified` or `install_allowed`, and seed/migration configuration carries no static `verified: true` hint.
- Except for the explicitly bundled trusted demo source, unsigned or unpinned feeds are **browse-only** until a user explicitly trusts an unsigned third-party source through the confirmation flow, or a valid publisher key is deliberately provisioned and verified. Explicit unsigned trust permits installation but remains distinct from `verified`.
- A changed public key for an existing source is rejected (`key_changed`) until deliberate re-enrollment with independent verification. Key changes are never silently accepted; `bad_signature` and fingerprint mismatches also block approval.
- Installed packages remain bound to their originating `source_id` across source disable, removal and re-add. A source ID is never transferred to a different origin.
- The built-in `nactopus` manager source is non-removable; the built-in `official` demo source is removable and separately trusted as unsigned. Never edit `etc/sources.json` or bypass the **Check Source** confirmation to "fix" verification.

## Fetching, errors and retries

Fetches use bounded static curl with CA validation, HTTPS-only redirects, timeouts and size limits. System probes reject unsupported signature verification rather than downgrading to unchecked installs. Errors are reported separately with HTTP status when available, retry advice and sanitized detail; `Retry-After` is honored.

| Error code | Meaning / next step |
| --- | --- |
| `invalid_input` | URL is not a supported GitHub identity or HTTPS catalog URL, or contains forbidden credentials/query/fragment/encoded separator/traversal |
| `offline` | No route/DNS or network unavailable; reconnect and retry; cached data may show stale |
| `timeout` | Bounded fetch expired; retry later; check connectivity |
| `tls` | Certificate/TLS validation failed; fix clock/CA/URL or publisher host; never disable verification |
| `not_found` | Catalog/sibling asset returned 404; a missing latest asset names `nactopus.json` — check the publisher's release or enter an explicit catalog URL |
| `rate_limited` | HTTP 429/403 rate limit; honor `Retry-After` and retry later |
| `http` | Other HTTP failure; status is included when available |
| `too_large` | Response/archive/expanded size exceeded limit (32 MiB for package downloads and expansion; bounded catalogs, signatures and directory); check publisher asset or cache |
| `invalid_catalog` | Malformed JSON, wrong schema, duplicate IDs, unsafe URL or manifest mismatch; ask publisher to fix |
| `unsigned` | No usable signature/key for a feed requiring verification; remain browse-only, explicitly approve unsigned trust where offered, or provision/approve a key |
| `key_changed` | Pinned key differs from offered key; re-enroll only after independent fingerprint verification |
| `bad_signature` | Signature check failed; treat catalog as untrusted, report to publisher, retry only as a verified unit |

A mismatched latest catalog/signature pair is retried once as a unit. Verification is never bypassed for retries.

## Cache and offline behavior

- Each source validates independently into a temporary RAM file and atomically replaces `/tmp/nactopus/cache/sources/ID.json` on success, then rebuilds `/tmp/nactopus/cache/index.json` from enabled sources.
- The curated directory has its own validated RAM cache at `/tmp/nactopus/cache/directory.json`; directory availability is separate from source catalog availability.
- On refresh failure, keep the last good source data visibly marked `stale` within the current boot. Source rows expose `stale`, `last_success`, `last_attempt`, `error_code` and `http_status` (UTC timestamps or null).
- Stale data is excluded from new installs and updates; offline management of already installed packages remains available.
- After reboot the RAM cache is empty until a successful online refresh; show that state rather than pretending data is current.
- Remote icons/screenshots are fetched by the daemon only into the RAM LRU cache (`/tmp/nactopus/img/`, max 8 files, 2 MiB each).

## CLI and IPC reference

On-device/daemon commands:

```sh
sh daemon/nactopus-pkg.sh source-preview URL
sh daemon/nactopus-pkg.sh source-add URL [name]
sh daemon/nactopus-pkg.sh source-confirm URL TOKEN FINGERPRINT
sh daemon/nactopus-pkg.sh sources
```

`source-add` is the legacy CLI path and does not silently approve a new unsigned third-party source. Signed confirmation uses the preview token and fingerprint. The UI/IPC unsigned flow uses an explicit `trust_unsigned: true` confirmation with a valid preview token; it is not equivalent to signature verification.

IPC request shapes (full contract in [daemon/README.md](../daemon/README.md)):

```json
{"id":"r1","action":"source_preview","url":"owner/repo"}
{"id":"r2","action":"source_add","url":"owner/repo","preview_token":"opaque","fingerprint":"64hex"}
{"id":"r3","action":"source_add","url":"https://example.invalid/catalog.json","preview_token":"opaque","trust_unsigned":true}
{"id":"r4","action":"fetch_directory"}
```

Results are exposed in `state.json` under `last_result` as `{id, ok, code, message, data}`. `sources.sh` owns row enrichment via `source_rows` (JSON array on stdout).

## Verification status

Local acceptance tests exercise normalization, fixtures, error formatting and cache/stale behavior only where the local implementation exists. The 2027-01-01 emulator reports record a live default directory fetch, unsigned demo-source approval, local signed-fixture verification and changed-key rejection on Wave 4 `44.07.33.32`. These are point-in-time emulator/fixture results, not real publisher custody, physical NAC evidence or final-candidate validation. Real official pin provisioning, public manager release assets, anonymous latest/tagged downloads and physical on-device approval remain **unverified**. See [RELEASE_EVIDENCE.md](RELEASE_EVIDENCE.md) for the open UI and post-update findings.
