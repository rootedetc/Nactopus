# Sources, directory, keys and verification

**Add a source (TL;DR):**
1. Open **Applications › Nactopus › Sources › Add Source** (or tap **Add** in **Sources › Discover**).
2. Enter `owner/repo` or an HTTPS catalog URL and tap **Check Source**.
3. Review the status: tap **Add Source** (verified), **Add Source Anyway** / **Approve Anyway** (explicit unsigned trust), or **Back** (cancel).

This guide covers adding sources, the curated directory, publisher keys, signature verification, cache behavior, and troubleshooting in **Nactopus 0.1.0**. The documented emulator target is Wave 4 `44.07.33.32`; it is not a physical-device compatibility claim.

## Built-in default sources

| ID | Source | Reference | Role and trust |
| --- | --- | --- | --- |
| `nactopus` | **Nactopus** | `https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json` | Non-removable manager/self-update source (`kind: "self_update"`). Separate from package publisher trust. |
| `official` | **Nactopus Demo Source** | `https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json` | Removable official demo/showcase repository bundled as `trusted_unsigned: true` (works without a publisher key; not cryptographic verification). |

Manager self-updates fail closed without a provisioned pin and valid signature, and default to `requires_reinstall: true`; see [OPERATIONS.md](OPERATIONS.md#reinstall-and-manager-updates-010).

## Trust levels

| Level | UI label | Install allowed? | Meaning |
| --- | --- | --- | --- |
| Verified publisher | **Verified publisher** | Yes | Actual OpenSSL signature verification passed against the pinned key. Signing authenticates a publisher and gives no sandbox — hooks run with system privileges. |
| Trusted unsigned | **Not verified** | Yes (explicit) | User tapped **Add Source Anyway** / **Approve Anyway** (or built-in `official` demo policy). Explicit trust, **not** cryptographic verification. |
| Browse-only | **Not verified** | No | Untrusted unsigned or unpinned feed. Catalog may be browsed, but installs are blocked. |
| Verification failed | **Verification failed** | No | Signature invalid (`bad_signature`) or pinned key changed (`key_changed`). Button reads **Can't Add Source**. |

## Sources › Discover and the curated directory

**Sources › Discover** lists entries from `sources-directory.json`:

```text
https://raw.githubusercontent.com/rootedetc/Nactopus/main/sources-directory.json
```

The fetch is bounded (1 MiB, 30 seconds), validated, normalized, and cached in RAM at `/tmp/nactopus/cache/directory.json`. Already configured URLs are marked **ADDED**. Tapping **Add** opens **Add Source** with the URL prefilled and automatically starts **Check Source** — a directory listing is curation metadata, not trust approval.

### Submitting a source to the directory

Open a Pull Request adding an entry to `sources-directory.json` (`schema_version: 1`):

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

- Required: `id` (2–48 chars, `^[a-z0-9][a-z0-9_-]{1,47}$`, unique), `name` (max 80), `author` (max 60), `description` (max 240), `url` (unique explicit `https://` URL, max 2048 chars; no credentials, whitespace, query, or fragment).
- Optional: `homepage` (same HTTPS rules) and `tags` (up to 5 strings, max 32 chars each).
- Validate locally with `python3 tools/validate_directory.py` (or `--file /path/to/sources-directory.json`). CI runs **Directory Check** (`.github/workflows/directory-check.yml`).

## Source URL forms

| Input | Normalized catalog |
| --- | --- |
| `owner/repo` | `https://github.com/OWNER/REPO/releases/latest/download/nactopus.json` |
| `https://github.com/OWNER/REPO` (optional trailing `/` or `.git`) | Same canonical GitHub release asset URL |
| Explicit `https://.../catalog.json` | Kept as entered; sibling `publisher.pub` and `<catalog-url>.sig` are used where supported |
| Legacy raw `index.json` URL or preserved stored GitHub shorthand | Existing legacy behavior retained |

- Validate exactly two safe GitHub path segments for shorthand. Reject credentials, query strings, fragments, encoded separators (`%2f`, `%5c`), and traversal. Deduplicate GitHub identities case-insensitively.
- Never guess a branch and never silently fall back from a failed publisher catalog to a raw `index.json` URL.

## Check Source and confirmation flow

1. Open **Sources › Add Source**, enter or paste a URL, and tap **Check Source**. (**Advanced** is only for a publisher-supplied verification code.)
2. Review the source name, canonical URL, package count, and verification status.
3. Primary button behavior (`ui/components/AddSourceSheet.qml`):
   - Verified signed source (`previewVerified`): **Add Source** — pins the publisher key atomically under `/opt/nactopus/etc/keys/SOURCE_ID.pub` when required.
   - New unsigned third-party source needing trust (`previewNeedsTrust && !previewExisting`): **Add Source Anyway**.
   - Existing unsigned third-party source needing trust (`previewNeedsTrust && previewExisting`): **Approve Anyway**.
   - Existing unsigned source already trusted (`!previewNeedsTrust && !previewVerified && previewExisting`): **Reapprove**.
   - Verification failure (`previewSignatureFailure`): **Can't Add Source** (disabled).
4. **Back** returns without adding the source.

Preview tokens are single-use, bound to inputs, source digest, pin, installed state, and boot, and expire after five minutes. Stale or changed checks fail with `stale_preview`, `expired_token`, `fingerprint_mismatch`, or `key_changed`.

For signed publishers, independently compare the fingerprint over a trusted channel when independent verification is required:

```sh
openssl pkey -pubin -outform DER -in publisher.pub | sha256sum
```

Check both exit statuses; output must be 64 lowercase hex digits.

## Trust and key-change rules

- `verified` is derived from actual OpenSSL signature verification with the applicable pinned key, never from a remote flag or static `official` label.
- The built-in `nactopus` self-update source derives `verified`, `signature_verified`, `signature_status`, and `install_allowed` from the recorded OpenSSL check and current pin (`etc/self-update.pub`).
- Changed public keys (`key_changed`) and bad signatures (`bad_signature`) block approval until deliberate re-enrollment with independent verification.
- Installed packages remain bound to their originating `source_id` across disable, removal, and re-add.

## Error codes

Fetches use bounded static `curl` with CA validation, HTTPS-only redirects, timeouts, and size limits (`Retry-After` is honored).

| Error code | Meaning | Fix |
| --- | --- | --- |
| `invalid_input` | Unsupported URL, or contains credentials/query/fragment/encoded separator/traversal | Enter `owner/repo` or a clean `https://` catalog URL |
| `offline` | No route/DNS or network unavailable | Reconnect and retry; cached data may show `stale` |
| `timeout` | Bounded fetch expired | Retry later and check connectivity |
| `tls` | Certificate/TLS validation failed | Fix clock, CA, URL, or host; never disable verification |
| `not_found` | Catalog or sibling asset returned 404 (missing latest asset names `nactopus.json`) | Check the publisher's release or enter an explicit catalog URL |
| `rate_limited` | HTTP 429/403 rate limit | Honor `Retry-After` and retry later |
| `http` | Other HTTP failure | Check the reported HTTP status and retry |
| `too_large` | Response, archive, or expanded size exceeded limit (32 MiB package / bounded catalog) | Ask the publisher to check asset size or cache |
| `invalid_catalog` | Malformed JSON, wrong schema, duplicate IDs, unsafe URL, or manifest mismatch | Ask the publisher to fix the catalog |
| `unsigned` | No usable signature/key for a feed requiring verification | Browse-only, explicitly approve unsigned trust where offered, or provision a key |
| `key_changed` | Pinned key differs from offered key | Re-enroll only after independent fingerprint verification |
| `bad_signature` | Signature check failed | Treat as untrusted, report to publisher, retry only as a verified unit |

A mismatched latest catalog/signature pair is retried once as a unit.

## Cache and offline behavior

- Each source atomically replaces `/tmp/nactopus/cache/sources/ID.json`, then rebuilds `/tmp/nactopus/cache/index.json` from enabled sources.
- Directory cache lives separately at `/tmp/nactopus/cache/directory.json`.
- On refresh failure, last good source data stays visibly marked `stale` for the current boot (`stale`, `last_success`, `last_attempt`, `error_code`, `http_status`).
- Stale data is excluded from new installs and updates; offline management of already installed packages remains available.
- After reboot, RAM caches are empty until an online refresh succeeds.
- Remote icons/screenshots are fetched by the daemon only into `/tmp/nactopus/img/` (max 8 files, 2 MiB each).

## CLI and IPC reference

On-device/daemon commands:

```sh
sh daemon/nactopus-pkg.sh source-preview URL
sh daemon/nactopus-pkg.sh source-add URL [name]
sh daemon/nactopus-pkg.sh source-confirm URL TOKEN FINGERPRINT|--trust-unsigned
sh daemon/nactopus-pkg.sh sources
```

- `source-add` is the legacy CLI path and does not silently approve a new unsigned third-party source.
- `source-confirm` accepts a 64-hex `FINGERPRINT` for signed approval, or `--trust-unsigned` as the 4th argument for explicit unsigned trust.

IPC request shapes (full contract in [daemon/README.md](../daemon/README.md)):

```json
{"id":"r1","action":"source_preview","url":"owner/repo"}
{"id":"r2","action":"source_add","url":"owner/repo","preview_token":"opaque","fingerprint":"64hex"}
{"id":"r3","action":"source_add","url":"https://example.invalid/catalog.json","preview_token":"opaque","trust_unsigned":true}
{"id":"r4","action":"fetch_directory"}
```

Results appear in `state.json` under `last_result` as `{id, ok, code, message, data}`. `sources.sh` owns row enrichment via `source_rows`.

## Verification status

See [RELEASE_EVIDENCE.md](RELEASE_EVIDENCE.md) for current verification results and open findings.
