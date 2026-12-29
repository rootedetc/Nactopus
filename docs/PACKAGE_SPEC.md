# Package format v1

A release is a gzip-compressed tar archive with one UTF-8 `manifest.json` at its root, an icon, a `payload/` directory and the five hooks below. Use regular files and directories only. Reject absolute paths, traversal, links, duplicate paths and entries outside the declared layout. Limit expanded size and file count before extraction.

## Manifest

All fields are required. The first object in [the catalog](../repo/index.json) is a complete example after removing the catalog-only fields and renaming payload_sha256 to sha256.

| Field | Type and rule |
| --- | --- |
| id | Stable string matching `^[a-z][a-z0-9_]{0,63}$` |
| name, author, description | Nonempty plain text strings |
| version | String of three decimal components, e.g. `1.0.0`. Compare numerically |
| category | One of `app`, `interface`, `audio`, `camera`, `utility` |
| icon | Relative PNG path under `payload/` |
| firmware | Nonempty array of exact firmware strings. No wildcard or range |
| hardware | Array of alternative compatible tags, e.g. `vp1`, `vp2`, `visteon`, `cirocco`. Empty means hardware-independent |
| conflicts | Array of other package IDs. Block installation if either installed or incoming manifest lists the other |
| sha256 | 64 lowercase hex characters identifying the payload tree, calculated below |
| requires_reboot | Boolean. When true, show pending changes until confirmed on a later boot |
| settings_schema | Array of controls in display order. Use an empty array for no settings |

Require an exact firmware match and at least one detected matching tag for a nonempty hardware list. Unknown hardware cannot satisfy a restriction. Use separate releases for incompatible variants. Example tags are illustrative and do not establish hardware support.

For each regular file under `payload/`, sort by archive-relative path in UTF-8 byte order. Append its lowercase SHA-256 hex digest, two ASCII spaces, the path including `payload/`, and LF to a byte stream. Reject CR and LF in paths. Hash that stream with SHA-256. This avoids hashing the manifest into itself.

### Optional metadata fields

Both `manifest.json` and catalog `packages` entries accept these optional fields:

| Field | Type and rule |
| --- | --- |
| `summary` | Optional nonempty string shown on cards and compact lists |
| `changelog` | Optional nonempty string, or array of nonempty strings / `{ "version": "...", "notes": "..." }` objects |
| `screenshots` | Optional array of up to 4 `https://` image URLs |
| `icon_url` | Optional `https://` icon URL (falls back to bundled `icon` when offline/installed) |

Remote images (`screenshots`, `icon_url`) are **never** fetched directly by Qt QML because NAC Qt5 ships OpenSSL 1.0.2k and cannot negotiate modern GitHub TLS. Instead, the UI asks the daemon (`fetch_media`) to download them via static `curl` into the LRU-capped RAM cache `/tmp/nactopus/img/` (max 2 MB/file, cap 8 files).

## Controls

Each object has a unique `key` using the ID syntax, a plain text `label`, a `type` and a typed `default`.

- `toggle` takes a boolean.
- `slider` requires integer `min`, `max` and positive `step`. Values must lie in the inclusive range and align with the step from min.
- `select` requires a nonempty `options` array of unique nonempty strings. The value must be one of them.

Validate defaults and submitted settings in the daemon. Reject unknown keys. Store a JSON object keyed by control key. Save changes for disabled packages without activating them.

## Lifecycle

Use idempotent POSIX shell hooks at the archive root. Run with the package directory as working directory and expose the absolute path of a temporary read-only settings JSON copy (stored in RAM tmpfs under `/tmp/nactopus`) in `NACTOPUS_CONFIG`. Never source settings as shell code. Hooks must work offline, finish within a daemon-enforced timeout and return zero on success. Use no-op hooks where appropriate.

| Hook | Contract |
| --- | --- |
| install.sh | Prepare package-owned files. Leave disabled |
| enable.sh | Activate reversible changes, then let the manager call apply.sh |
| apply.sh | Apply validated settings on enable and on active edits |
| disable.sh | Undo active changes and retain preferences |
| uninstall.sh | Clean up package-owned resources after disable succeeds |

On failed enable, call disable. On failed settings edits, restore the previous settings and reapply. If rollback fails, isolate the package and report the failure. No persistent backups or log files are written to NAND; staging and temporary recovery copies live only in RAM (`/tmp/nactopus/stage/*`). Hooks must never modify rescue, reboot the unit or overwrite factory files.

## Catalog

`repo/index.json` (and any third-party repository `index.json`) contains `schema_version: 1`, an optional `repo` metadata object, and a `packages` array with unique IDs.

Optional `repo` fields:

| Field | Type |
| --- | --- |
| `name` | Nonempty display name |
| `description` | Short repository description |
| `maintainer` | Maintainer name or handle |
| `url` | Public HTTPS URL of `index.json` |

Each entry in `packages` copies the embedded manifest, moving its payload digest from `sha256` to `payload_sha256` to reserve the catalog key `sha256` for the download. Add three catalog-only fields.

- `example` is a boolean. True means display only. All-zero digests and null URLs are reserved for these fixtures.
- `url` is the HTTPS archive URL for a release.
- `sha256` is the lowercase 64-digit SHA-256 of the exact compressed archive, including hooks.

For releases, verify publisher authentication and archive digest before extraction. Reverse the digest mapping and compare every embedded manifest field with the catalog entry and verify the payload digest before invoking any hook.

### Multi-source notes

Nactopus supports an official source (`etc/sources.json`) plus user-added third-party sources. Each source maintains its own RAM-cached catalog (`/tmp/nactopus/cache/sources/<source_id>.json`, merged into `/tmp/nactopus/cache/index.json`) and optional pinned OpenSSL public key (`etc/keys/<source_id>.pub`). Installed packages remain bound to their originating `source_id` so updates only come from the same source and third-party repos cannot hijack official packages.

## Store self-update manifest (`nactopus-release.json`)

Nactopus self-updates use a separate release manifest configured via `NACTOPUS_SELF_UPDATE_URL` (default `https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json`), with optional detached OpenSSL signature verification against `etc/self-update.pub` or `etc/publisher.pub`.

Self-update archives must follow a strict allowlist:
- **Allowed**: `VERSION`, `ui/**`, `daemon/nactopusd.sh`, `daemon/nactopus-pkg.sh`, and optional `etc/ca-bundle.crt`, `bin/curl`, `bin/jq`.
- **Rejected**: `system/*` (keeps rescue independent), `pages/*`, `etc/sources.json`, `etc/nactopus.conf`, `packages/*`, `config/*`, `state/*`.

Staging and mid-swap rollback run strictly in RAM (`/tmp/nactopus/stage/*`), with immediate cleanup (zero old version kept on NAND), followed by a daemon re-exec of `nactopusd.sh`. Build reproducible release artifacts with `tools/build_release.py`.
