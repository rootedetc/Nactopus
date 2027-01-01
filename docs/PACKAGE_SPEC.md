# Package format v1

A release is a gzip-compressed tar archive with one UTF-8 `manifest.json` at its root, an icon, a `payload/` directory and the five hooks below. Use regular files and directories only. Reject absolute paths, traversal, links, duplicate paths and entries outside the declared layout. Limit expanded size, file count and download size (32 MiB each) before extraction.

The canonical authoring format is `package.yml`, compiled by the Python 3.10+ stdlib SDK (`python3 tools/nactopus.py`) into this v1 archive plus `dist/ID-VERSION.json` containing the embedded manifest. The legacy direct-manifest tools (`tools/init_pkg.py`, `tools/pack_pkg.py`) remain supported and produce compatible v1 archives. `repo/index.json` contains display fixtures only (`example: true`, all-zero digests, null URLs) and is never a live feed.

## Manifest

All fields are required. The first object in [the catalog](../repo/index.json) is a complete example after removing the catalog-only fields and renaming payload_sha256 to sha256.

| Field | Type and rule |
| --- | --- |
| id | Stable string matching `^[a-z][a-z0-9_]{0,63}$` |
| name, author, description | Nonempty plain text strings |
| version | String of three decimal components, each 0–2147483647, e.g. `1.0.0`. Emit canonical decimals and compare numerically (`1.10.0` is newer than `1.9.9`) |
| category | One of `app`, `interface`, `audio`, `camera`, `utility` |
| icon | Relative PNG path under `payload/` |
| firmware | Nonempty array of exact opaque firmware strings. No wildcard or range |
| hardware | Array of alternative compatible tags, e.g. `vp1`, `vp2`, `visteon`, `cirocco`. Empty means hardware-independent |
| conflicts | Array of other package IDs. Block installation if either installed or incoming manifest lists the other |
| sha256 | 64 lowercase hex characters identifying the payload tree, calculated below |
| requires_reboot | Boolean. When true, show pending changes until confirmed on a later boot |
| settings_schema | Array of controls in display order. Use an empty array for no settings |

Require an exact firmware match and at least one detected matching tag for a nonempty hardware list. Unknown hardware cannot satisfy a restriction. Use separate releases for incompatible variants. Example tags are illustrative and do not establish hardware support. Firmware strings stay opaque.

### Optional first-release manifest fields

These fields use identical YAML spelling and semantics in `package.yml` and `manifest.json`. Omit absent fields on the wire; apply defaults only after the exact catalog comparison. Legacy packages without them remain manageable, and a legacy package without `entrypoint` simply has no launcher tile.

| Field | Contract |
| --- | --- |
| `entrypoint` | Regular `.qml` file below `payload/` for `app` packages only. Required for new SDK apps. Reject absolute paths, links, escapes and non-`.qml` files |
| `depends` | Array of unique objects such as `{"id":"base","version":">=1.2.0,<2.0.0"}`. Default empty. Resolve within the same source |
| `lockstep` | Array of direct dependency IDs requiring equality with the declaring package version in addition to `depends`. Default empty |
| `min_manager` | Inclusive numeric version floor, default `0.0.0` |

Version components are unsigned decimals `0`–`2147483647`, compared numerically. Constraints are comma-separated AND terms; each term has exactly one of `=`, `>`, `>=`, `<`, `<=` followed by a full three-component version. Reject spaces, ranges with no solution, wildcards, suffixes, self references and duplicates. Include boundary-equality and `1.10.0` versus `1.9.9` vectors. `lockstep` IDs must be direct dependencies declared in `depends`; the resolver expands lockstep updates in both directions.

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

Validate defaults and submitted settings identically in the SDK, daemon and QML (`DynamicSettingsView.qml`). Reject unknown keys. Store a JSON object keyed by control key. Save changes for disabled packages without activating them. On update, merge defaults with valid existing values by key; show removed or incompatible settings and require approval before resetting.

## Authoring YAML (`package.yml`)

The SDK (`python3 tools/nactopus.py`) parses a strict YAML subset with Python 3.10+ stdlib only (`tools/sdk/yaml_parser.py`): block maps/sequences, inline arrays/maps and explicit scalar types. Reject duplicate keys, aliases, custom tags, unknown fields and implicit type coercions; fail nonzero with file, field and reason. Required fields follow the manifest table above; optional fields use the exact spellings in the table above. Mapping to the archive:

- `settings` compiles to `settings_schema` using the same control rules (`toggle`, integer `slider`, `select`).
- Defaults: `icon` is `payload/icon.png`; `hardware`, `conflicts` and default settings are empty arrays; `requires_reboot` is `false`.
- Pass through `summary`, `screenshots`, `icon_url` and `changelog` under existing metadata rules.
- Optional root hooks `install.sh`, `enable.sh`, `apply.sh`, `disable.sh` and `uninstall.sh` are accepted; omissions are generated as executable POSIX no-ops.

Example `package.yml`:

```yaml
id: hello
name: Hello
version: "1.0.0"
author: Example
description: Show a local greeting.
category: app
firmware: ["44.07.33.32"]
entrypoint: payload/Main.qml
settings:
  - {key: friendly, label: Friendly greeting, type: toggle, default: true}
```

Validation and build never execute publisher code. Build writes deterministic `dist/ID-VERSION.tar.gz` with stable paths, modes, order, owner and timestamps, plus `dist/ID-VERSION.json` containing the embedded manifest. `nactopus test` exercises the lifecycle twice, invalid settings and hook failure in a disposable isolated root with synthetic config and no host/device access; it requires explicit isolation support and fails otherwise. Runnable examples cover a QML app, a configurable utility with reversible hooks, and a two-package lockstep bundle using synthetic data only.

## Lifecycle

Use idempotent POSIX shell hooks at the archive root. Run with the package directory as working directory and expose the absolute path of a temporary read-only settings JSON copy (stored in RAM tmpfs under `/tmp/nactopus`) in `NACTOPUS_CONFIG`. Never source settings as shell code. Hooks must work offline, finish within a daemon-enforced timeout and return zero on success. Use no-op hooks where appropriate.

| Hook | Contract |
| --- | --- |
| install.sh | Prepare package-owned files. Leave disabled |
| enable.sh | Activate reversible changes, then let the manager call apply.sh |
| apply.sh | Apply validated settings on enable and on active edits |
| disable.sh | Undo active changes and retain preferences |
| uninstall.sh | Clean up package-owned resources after disable succeeds |

Hooks run with system privileges and can modify the system. Publisher signing authenticates a publisher and gives no isolation or sandbox.

On failed enable, call disable. On failed settings edits, restore the previous settings and reapply. If rollback fails, isolate the package and report the failure. No persistent backups or log files are written to NAND; staging and temporary recovery copies live only in RAM (`/tmp/nactopus/stage/*`). Hooks must never modify rescue, reboot the unit or overwrite factory files.

## Catalog

Two catalog shapes are accepted:

1. **Publisher catalog `nactopus.json` (v1)** — produced by the GitHub publisher action (`tools/publish.py`). It contains `schema_version: 1`, `repo` metadata, and `packages` sorted by ID. Each entry copies every manifest field, renames `sha256` to `payload_sha256`, sets `example: false`, sets `sha256` to the compressed archive digest, and sets `url` to `https://github.com/OWNER/REPO/releases/download/TAG/ID-VERSION.tar.gz`. Signed bytes are exact catalog bytes with detached binary `nactopus.json.sig`, sibling `publisher.pub` and `SHA256SUMS`. Manager `nactopus-release.json` stays entirely separate.
2. **Legacy `index.json` catalog** — `repo/index.json` and third-party repositories using the original shape below. These remain readable; untrusted unsigned/unpinned feeds are browse-only. Explicit unsigned approval can permit installation but does not make a feed cryptographically verified.

`repo/index.json` contains `schema_version: 1`, an optional `repo` metadata object, and a `packages` array with unique IDs.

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

For releases, verify publisher authentication and archive digest before extraction. Reverse the digest mapping and compare every embedded manifest field with the catalog entry and verify the payload digest before invoking any hook. Reject changed archive bytes at an existing ID/version against the prior verified catalog, duplicate IDs in a source, unsafe archive paths, links, special files, duplicates, oversized expansion and undeclared members before extraction.

### Multi-source notes

Nactopus 0.1.0 supports two built-in sources (`etc/sources.json`) plus user-added third-party sources: the non-removable `nactopus` manager/self-update source and the removable, explicitly trusted-unsigned `official` demo source. Each package source maintains its own RAM-cached catalog (`/tmp/nactopus/cache/sources/<source_id>.json`, merged into `/tmp/nactopus/cache/index.json`) and optional pinned OpenSSL public key (`etc/keys/<source_id>.pub`). Installed packages remain bound to their originating `source_id` so updates only come from the same source and third-party repos cannot hijack official packages. **Sources › Discover** uses the separate curated `sources-directory.json` RAM cache; a directory listing is not trust approval. See [SOURCES.md](SOURCES.md) for normalization, the **Check Source** confirmation flow, pinning and troubleshooting.

## Golden fixtures

`tests/fixtures/first-release.json` defines the minimal shared cross-component vectors (valid dependency/lockstep/min_manager fields and invalid entries). Freeze passing and failing JSON fixtures before changing producers or consumers; changes require integrator approval and matching producer/consumer fixture updates.

## Store self-update manifest (`nactopus-release.json`)

`check-self-update` checks the separate manager release manifest configured via `NACTOPUS_SELF_UPDATE_URL` (default `https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json`), and `self-update` requests a direct manager update. Clients fail closed: both commands require a readable provisioned pin (`etc/self-update.pub`, `etc/keys/nactopus.pub` or `etc/publisher.pub`) and a valid detached OpenSSL signature on the manifest; with no pin or a bad/missing signature they refuse before the release archive is downloaded or any installation file is mutated. **No public release or manager-update URL is published yet**; a no-update or download-failure result from the configured default is not evidence of a verified release.

The manifest also accepts these release-policy fields:
- `requires_reboot`: optional boolean; when true, show pending changes until confirmed on a later boot.
- `requires_reinstall`: boolean release policy, defaulting to `true` in current 0.1.0 manager builds; when true, the release is not applicable to in-place self-update.
- `reinstall_instructions`: required when `requires_reinstall` is true; a nonempty single-line string of at most 4096 characters with no control characters. It is published in status and included in the direct `self-update` refusal.

A reinstall-required `check-self-update` returns `available: false`, `requires_reinstall: true`, and explicit error/instruction text. Direct `self-update` fails before downloading the release archive, and `update_all` / **Update All** does not queue it. No UI, daemon, package, source, configuration, state, page, overlay, or stock file is changed by the refusal.

Self-update archives for releases with `requires_reinstall: false` must follow a strict allowlist:
- **Allowed**: `VERSION`, `ui/**`, `daemon/nactopusd.sh`, `daemon/nactopus-pkg.sh`, `daemon/sources.sh`, `daemon/resolve.jq`, and optional `etc/ca-bundle.crt`, `bin/curl`, `bin/jq`.
- **Rejected**: `system/*` (keeps rescue independent), `pages/*`, `etc/sources.json`, `etc/keys/*`, `etc/nactopus.conf`, `packages/*`, `config/*`, `state/*`, and `REINSTALL_REQUIRED.txt` as payload.

Full setup (`tools/deploy.py install --reinstall` or `system/install.sh --reinstall`) is the explicit reinstall/upgrade path. It preserves `etc/sources.json`, `etc/keys`, `etc/nactopus.conf`, `packages`, `config` and `state` with a recoverable code swap; fresh installs still refuse existing destinations.

`tools/build_release.py` defaults to `requires_reinstall: true` (`--requires-reinstall` selects it explicitly); `--allow-self-update` is the explicit opt-in only for releases certified not to need page/overlay migration. Reinstall-required builder output additionally contains a root `REINSTALL_REQUIRED.txt` containing the instructions. This is only a legacy refusal guard: older updaters ignore unknown manifest fields but reject that root entry with their existing archive allowlist before extraction or any swap. New updaters refuse the metadata before archive download and also reject the guard if it appears in an otherwise applicable archive. The guard is never extracted or installed. This 0.1.0 documentation does not claim that a physical upgrade was performed.

For an allowed in-place update, staging and mid-swap rollback run strictly in RAM (`/tmp/nactopus/stage/*`), with immediate cleanup (zero old version kept on NAND), followed by a daemon re-exec of `nactopusd.sh`. Build reproducible release artifacts with `tools/build_release.py`.
