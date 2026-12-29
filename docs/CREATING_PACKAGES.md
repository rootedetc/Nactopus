# Creating Nactopus Packages

This guide walks through building, configuring, validating, and packing a tweak, app, or payload for **Nactopus** in accordance with [PACKAGE_SPEC.md](PACKAGE_SPEC.md).

## 1. Scaffold a package

Use `tools/init_pkg.py` to generate a compliant package skeleton:

```sh
python3 tools/init_pkg.py my_tweak ./my_tweak --kind tweak --name "My Tweak" --category utility
```

Supported `--kind` values are `tweak` (POSIX shell helper), `app` (QML starter), and `payload` (config file starter). Optional flags include `--author`, `--firmware` (default `44.07.33.32`), and `--force`.

## 2. Strict archive layout

A Nactopus package archive may contain **only** these entries at the root:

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

- `manifest.json` must be valid UTF-8 JSON with all required fields from [PACKAGE_SPEC.md](PACKAGE_SPEC.md). Do not include catalog-only fields (`payload_sha256`, `example`, `url`).
- Optional metadata fields (`summary`, `changelog`, `screenshots`, `icon_url`) may be included in `manifest.json` and mirrored in `index.json`:
  - `summary`: optional nonempty string.
  - `changelog`: optional nonempty string or array of nonempty strings / `{ "version": "1.0.0", "notes": "..." }` objects.
  - `screenshots`: optional array of up to 4 `https://` URLs.
  - `icon_url`: optional `https://` URL.
- `icon` must point to a relative PNG path under `payload/` (e.g. `payload/icon.png`). Note that remote `icon_url` / `screenshots` are fetched on demand by the daemon's static `curl` (`fetch_media`) into RAM (`/tmp/nactopus/img/`, max 2 MB/file, cap 8 files) because NAC Qt5 uses OpenSSL 1.0.2k and cannot negotiate modern GitHub TLS directly.
- **No undeclared root files**: extra files like `README.md`, `.DS_Store`, or subdirectories outside `payload/` are rejected by both `tools/pack_pkg.py` and the daemon.
- Symlinks, hardlinks, special files, path traversal (`..`), and CR/LF in paths are rejected.

## 3. Writing lifecycle hooks

All five hooks must be POSIX `/bin/sh` scripts compatible with **BusyBox 1.21.1** (no bashisms, no GNU-only flags). Each hook runs with the package directory as its working directory and must be idempotent, offline-safe, and exit `0` on success.

| Hook | Responsibility |
| --- | --- |
| `install.sh` | Prepare package-owned state/files. Leave the package disabled. |
| `enable.sh` | Activate reversible changes (the manager calls `apply.sh` next). |
| `apply.sh` | Apply validated settings on enable and whenever active settings change. |
| `disable.sh` | Undo active changes while keeping saved preferences. |
| `uninstall.sh` | Clean up package-owned resources after `disable.sh` succeeds. |

Rules for hooks:
- **Read settings safely**: the daemon passes a temporary read-only (`0444`) JSON file copy in RAM tmpfs via `$NACTOPUS_CONFIG`. Parse it with `jq` (e.g. `/opt/nactopus/bin/jq`) and **never** `source` or `eval` it.
- **No NAND logs or backups**: avoid writing log files or persistent backup snapshots to `/opt/nactopus`. Store scratch/temp state in `/tmp`.
- **Respect the timeout**: hooks are killed by the daemon watchdog after `NACTOPUS_HOOK_TIMEOUT` seconds (default `60`).
- **Stay reversible**: never modify factory files, touch rescue scripts/markers, or reboot the unit.

## 4. Declaring `settings_schema`

Controls listed in `settings_schema` are rendered automatically by `ui/components/DynamicSettingsView.qml`. Each control needs a unique `key` matching `^[a-z][a-z0-9_]{0,63}$`, a plain-text `label`, a `type`, and a typed `default`:

```json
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

Use `"settings_schema": []` if your package has no configurable settings.

## 5. Pack, validate, and test locally

1. **Syntax-check hooks** (and optionally scan with `nac-garage`'s `busybox_scan.py` for BusyBox 1.21.1 `awk`/`grep` pitfalls):

   ```sh
   for h in install.sh enable.sh apply.sh disable.sh uninstall.sh; do
     sh -n "./my_tweak/$h"
   done
   ```

2. **Pack deterministically** (computes `payload/` SHA-256, verifies layout & `sh -n`, and writes the archive):

   ```sh
   python3 tools/pack_pkg.py ./my_tweak dist/my_tweak-1.0.0.tar.gz
   ```

   Pass `--write-manifest` if you also want the recomputed payload digest written back into `./my_tweak/manifest.json`.

3. **Test lifecycle hooks against `daemon/nactopus-pkg.sh`** in an isolated temporary `NACTOPUS_ROOT`:

   ```sh
   TMP=$(mktemp -d)
   NACTOPUS_ROOT="$TMP" NACTOPUS_FIRMWARE="44.07.33.32" NACTOPUS_HARDWARE="vp2" \
     sh daemon/nactopus-pkg.sh status
   rm -rf "$TMP"
   ```

When you are ready to distribute your package, see [HOSTING_A_REPO.md](HOSTING_A_REPO.md). For updating Nactopus itself (not a package), see the `nactopus-release.json` self-update section in [PACKAGE_SPEC.md](PACKAGE_SPEC.md).
