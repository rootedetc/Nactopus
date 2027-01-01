# Creating Nactopus Packages

This guide walks through authoring, building, configuring, validating, and testing a tweak, app, or utility for **Nactopus** in accordance with [PACKAGE_SPEC.md](PACKAGE_SPEC.md). The first-release SDK is Python 3.10+ standard library only; no third-party packages or network access are needed to validate or build. The legacy direct-manifest tools remain available in the appendix below.

## 0. Quickstart with the SDK

From a publisher checkout, use Python 3.10 or newer:

```sh
python3 tools/nactopus.py init hello --type app
python3 tools/nactopus.py validate hello
python3 tools/nactopus.py build hello --out dist
python3 tools/nactopus.py test hello
```

- `init <id> [target]` flags and defaults:
  - `--type`: `app` or `utility` (default: `utility`). `--type app` generates `package.yml`, `payload/icon.png`, an app `entrypoint` (`.qml` under `payload/`), sample settings, and a starter test; `--type utility` starts a hook-free utility package.
  - `--dir`: destination directory (default: `./<id>`; cannot be combined with positional `target`).
  - `--name`: display name.
  - `--author`: package author (default: `Nactopus Developer`).
  - `--description`: package description.
  - `--firmware`: target firmware (default: `44.07.33.32`).
  - `--force`: overwrite into a non-empty directory.
- `validate` checks `package.yml` against the strict YAML subset and manifest rules. Failures exit nonzero with the file, field, and reason. Validation and build never execute publisher code.
- `build --out dist` writes deterministic `dist/ID-VERSION.tar.gz` (stable paths, modes, order, owner 0, timestamps 0) and `dist/ID-VERSION.json` containing the embedded manifest.
- `test [--timeout SECONDS]` exercises the lifecycle twice, invalid settings, and hook failure in a disposable isolated root with synthetic config and no host/device access. `--timeout` sets the per-hook timeout in seconds (default: `NACTOPUS_HOOK_TIMEOUT` or `60`). It requires explicit isolation support and fails rather than falling back to the host.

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

### Strict YAML subset

`tools/sdk/yaml_parser.py` accepts block maps/sequences, inline arrays/maps, and explicit scalar types.

- Reject duplicate keys, aliases, custom tags, unknown fields, and implicit type coercions. Quote version strings.
- `package.yml` and `manifest.json` cannot coexist in the same package directory.
- `settings_schema` is rejected in `package.yml`; use `settings` instead.
- Optional fields use the exact spellings `entrypoint`, `depends`, `lockstep`, and `min_manager` from [PACKAGE_SPEC.md](PACKAGE_SPEC.md); defaults are applied only after exact catalog comparison and absent fields are omitted on the wire.
- New SDK apps require `entrypoint`; legacy packages without it remain manageable and have no launcher tile.
- `icon` defaults to `payload/icon.png`; `hardware`, `conflicts`, and `settings` default to empty arrays; `requires_reboot` defaults to `false`.
- `summary`, `screenshots`, `icon_url`, and `changelog` pass through under the existing metadata rules.
- Optional root hooks (`install.sh`, `enable.sh`, `apply.sh`, `disable.sh`, `uninstall.sh`) are accepted; omitted hooks become executable POSIX no-ops.
- Dependency constraints are comma-separated AND terms with exactly one of `=`, `>`, `>=`, `<`, `<=` and a full version each. Reject spaces, unsatisfiable ranges, wildcards, suffixes, self references, and duplicates. Versions compare numerically (`1.10.0` > `1.9.9`); `lockstep` lists direct dependency IDs that must equal the declaring package version.

Runnable examples in `examples/` cover a QML app, a configurable utility with reversible hooks, and a two-package lockstep bundle. Use synthetic data only.

## 1. Source layout vs. strict archive layout

An SDK package directory may contain authoring-only files such as `package.yml` and `tests/`. Running `build` writes outputs to `dist/` (which is not archived) and produces a v1 archive containing **only** these entries at the root:

```text
my_tweak/
├── manifest.json
├── install.sh
├── enable.sh
├── apply.sh
├── disable.sh
├── uninstall.sh
└── payload/
    ├── icon.png
    └── ... (your package files)
```

- `manifest.json` must be valid UTF-8 JSON with all required fields from [PACKAGE_SPEC.md](PACKAGE_SPEC.md), plus any optional first-release fields (`entrypoint`, `depends`, `lockstep`, `min_manager`). Do not include catalog-only fields (`payload_sha256`, `example`, `url`).
- Optional metadata fields (`summary`, `changelog`, `screenshots`, `icon_url`) may be included in `manifest.json` and mirrored in the catalog:
  - `summary`: optional nonempty string.
  - `changelog`: optional nonempty string or array of nonempty strings / `{ "version": "1.0.0", "notes": "..." }` objects.
  - `screenshots`: optional array of up to 4 `https://` URLs.
  - `icon_url`: optional `https://` URL.
- `icon` must point to a relative PNG path under `payload/` (e.g. `payload/icon.png`). Remote `icon_url` / `screenshots` are fetched on demand by the daemon's static `curl` (`fetch_media`) into RAM (`/tmp/nactopus/img/`, max 2 MB/file, cap 8 files), rather than relying on NAC Qt5's old OpenSSL 1.0.2k and system roots.
- **No undeclared root files**: extra files like `README.md`, `.DS_Store`, or subdirectories outside `payload/` are rejected by both `tools/pack_pkg.py` and the daemon.
- Symlinks, hardlinks, special files, path traversal (`..`), CR/LF in paths, duplicate members, oversized expansion, and undeclared members are rejected before extraction.
- Archive limits: **32 MiB** download size, **32 MiB** expanded size, and **512** archive entries max.
- Archive timestamps, owner, order, and modes are stable so two builds from identical inputs produce identical bytes.

## 2. Writing lifecycle hooks

All five hooks must be POSIX `/bin/sh` scripts compatible with **BusyBox 1.21.1** (no bashisms, no GNU-only flags). Each hook runs with the package directory as its working directory and must be idempotent, offline-safe, and exit `0` on success. Hooks run with system privileges; repository signing (when used) authenticates a publisher and gives no isolation, so review packages you install.

| Hook | Responsibility |
| --- | --- |
| `install.sh` | Prepare package-owned state/files. Leave the package disabled. |
| `enable.sh` | Activate reversible changes (the manager calls `apply.sh` next). |
| `apply.sh` | Apply validated settings on enable and whenever active settings change. |
| `disable.sh` | Undo active changes while keeping saved preferences. |
| `uninstall.sh` | Clean up package-owned resources after `disable.sh` succeeds. |

Rules for hooks:
- **Wave 4 shell**: avoid `command -v` on the supported NAC shell (`command: not found`). Use explicit executable paths (e.g. `/opt/nactopus/bin/jq`, `/opt/nactopus/bin/curl`) or a POSIX `$PATH` walk helper such as `find_cmd`. This is target-build-specific; the BusyBox 1.21.1 ash `command` builtin is configurable.
- **Utility flags**: BusyBox applet availability is build-specific. Do not assume GNU behavior for `head -c`, `hexdump -ve '1/1 "%02x"'`, `od -An`, `ps -o pid,ppid`, `ps -A -o pid,ppid`, or `stat`; verify the required form on the target firmware.
- **Bundled tools**: use `/opt/nactopus/bin/curl` (static ARMv7 selected by `tools/fetch_deps.py`) with `/opt/nactopus/etc/ca-bundle.crt` for HTTPS rather than relying on the target's old OpenSSL `1.0.2k`, system curl, or system roots. The fetcher pins `/opt/nactopus/bin/jq` to static ARMv7 `jq-1.7.1` and rejects binaries containing glibc `cannot get entropy for arc4random`; do not substitute a build with that unavailable kernel dependency.
- **Read settings safely**: the daemon passes a temporary read-only (`0444`) JSON file copy in RAM tmpfs via `$NACTOPUS_CONFIG`. Parse it with `jq` (e.g. `/opt/nactopus/bin/jq`) and **never** `source` or `eval` it.
- **No NAND logs or backups**: avoid writing log files or persistent backup snapshots to `/opt/nactopus`. Store scratch/temp state in `/tmp`.
- **Respect the timeout**: hooks are killed by the daemon watchdog after `NACTOPUS_HOOK_TIMEOUT` seconds (default `60`), including child processes in the process tree.
- **Stay reversible**: never modify factory files, touch rescue scripts/markers, or reboot the unit.
- **Dependency metadata**: `depends` resolves within the same source; `lockstep` expands updates in both directions and requires matching declared versions. The planner rejects missing versions, cycles, cross-source ID collisions, implicit downgrades, and conflicts.

## 3. Declaring settings (`settings` vs `settings_schema`)

Controls are rendered automatically by `ui/components/DynamicSettingsView.qml`. Each control needs a unique `key` matching `^[a-z][a-z0-9_]{0,63}$`, a plain-text `label`, a `type`, and a typed `default`. Use `settings` in `package.yml` (compiled to `settings_schema` in `manifest.json`):

```yaml
# package.yml (YAML)
settings:
  - key: enabled_feature
    label: Enable feature
    type: toggle
    default: true
  - key: opacity
    label: Overlay opacity
    type: slider
    min: 0
    max: 100
    step: 10
    default: 80
  - key: layout
    label: View layout
    type: select
    options: ["Standard", "Wide"]
    default: "Standard"
```

```json
// manifest.json (JSON)
"settings_schema": [
  {
    "key": "enabled_feature",
    "label": "Enable feature",
    "type": "toggle",
    "default": true
  },
  {
    "key": "opacity",
    "label": "Overlay opacity",
    "type": "slider",
    "min": 0,
    "max": 100,
    "step": 10,
    "default": 80
  },
  {
    "key": "layout",
    "label": "View layout",
    "type": "select",
    "options": ["Standard", "Wide"],
    "default": "Standard"
  }
]
```

- `toggle`: boolean `default`.
- `slider`: integer `min`, `max`, positive `step`, and `default` aligned to `step` from `min`.
- `select`: nonempty array of unique nonempty `options` strings, with `default` in `options`.

Use `settings: []` (or `"settings_schema": []`) if your package has no configurable settings. SDK, daemon, and QML apply identical validation; unknown submitted keys are rejected.

## 4. Validate, build, and test locally

1. **Syntax-check hooks**:

   ```sh
   for h in install.sh enable.sh apply.sh disable.sh uninstall.sh; do
     sh -n "./my_tweak/$h"
   done
   ```

2. **Pack deterministically with the SDK**:

   ```sh
   python3 tools/nactopus.py build hello --out dist
   ```

3. **Test lifecycle hooks in an isolated synthetic root**:

   ```sh
   python3 tools/nactopus.py test hello
   # or directly against the daemon engine:
   TMP=$(mktemp -d)
   NACTOPUS_ROOT="$TMP" NACTOPUS_FIRMWARE="44.07.33.32" NACTOPUS_HARDWARE="vp2" \
     sh daemon/nactopus-pkg.sh status
   rm -rf "$TMP"
   ```

The SDK test requires explicit isolation support and uses synthetic config only; it never touches a host installation or vehicle. No emulator or device access is required by local validation.

## 5. Publishing repositories and optional signing

The shared publisher (`tools/publish.py` and `action.yml`) builds multi-package releases with `SHA256SUMS`:

- **Unsigned (default):** Omit `NACTOPUS_SIGNING_KEY_PEM` to publish archives, `nactopus.json`, and `SHA256SUMS` (no `.sig` or `publisher.pub`). Untrusted unsigned catalogs stay browse-only unless a user explicitly approves them.
- **Optional RSA-3072 signing:** Set `NACTOPUS_SIGNING_KEY_PEM` in a protected environment to sign `nactopus.json` and emit `nactopus.json.sig` and `publisher.pub`. Invalid keys or signed-to-unsigned downgrades fail publication.
- **Draft-only verification:** Pass `draft_only: 'true'` (or `--draft-only --no-dry-run`) to upload and verify a retained draft without publishing or changing latest.

See [HOSTING_A_REPO.md](HOSTING_A_REPO.md) for the reusable action workflow, publication rules, and fingerprint verification, and [SOURCES.md](SOURCES.md) for source keys and troubleshooting. For updating Nactopus itself, see the `nactopus-release.json` section in [PACKAGE_SPEC.md](PACKAGE_SPEC.md).

## Appendix: Legacy direct-manifest workflow

`tools/init_pkg.py` and `tools/pack_pkg.py` remain supported for direct `manifest.json` packages:

```sh
python3 tools/init_pkg.py my_tweak ./my_tweak --kind tweak --name "My Tweak"
python3 tools/pack_pkg.py ./my_tweak dist/my_tweak-1.0.0.tar.gz
```

- Supported `--kind` values are `tweak` (POSIX shell helper), `app` (QML starter), and `payload` (config file starter).
- Optional flags include `--category` (default: `utility`), `--author`, `--firmware` (default: `44.07.33.32`), and `--force`.
- Pass `--write-manifest` to `tools/pack_pkg.py` to write the recomputed payload digest back into `./my_tweak/manifest.json`.
