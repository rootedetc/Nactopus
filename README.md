<div align="center">
  <img src="ui/assets/nactopus-logo.svg" width="144" height="144" alt="Nactopus octopus crest">
  <h1>Nactopus</h1>
  <p>Homebrew store and tweak manager for PSA NAC head units</p>
</div>

Nactopus is a lightweight framework, Homebrew Store, and Homebrew Manager for PSA NAC head units. It pairs a native Qt Quick interface with a shell daemon that fetches catalogs over HTTPS from the official GitHub source (`etc/sources.json`) and any user-added third-party sources, while keeping installed packages and settings on the head unit for offline use.

**Development target** — NAC Wave 4, firmware `44.07.33.32`. Wave 3 support is planned. The default catalog contains examples only, and the system has yet to be validated in a vehicle.

## Features

- **Browse & filter** packages by category or source in **Applications › Connectivity › Nactopus** (pass `--tile vehicle` for Vehicle Apps, or `--tile tab` for a dedicated `Nactopus` tab after confirming the stock page's `TabView` structure with `inspect-stock`).
- **Multi-source repositories (Cydia-style)** — Official source ships in `etc/sources.json`; add, enable, disable, or remove third-party GitHub repos from the **Sources** tab or over SSH.
- **Install safely** — the daemon checks firmware, hardware tags, package conflicts, optional OpenSSL signatures, and archive SHA-256 before extraction. Installed packages stay bound to their originating source.
- **Manage offline** — enable, disable, configure, apply, or remove packages without Wi-Fi.
- **Configure** toggles, sliders, and choices dynamically from each package's `settings_schema`.

## Repository

| Path | Purpose |
| --- | --- |
| [ui/](ui/README.md) | QML application, NAC theme, 4-tab shell, and settings controls |
| [daemon/](daemon/README.md) | Multi-source package manager and file-based request protocol |
| [system/](system/README.md) | Menu overlay, systemd units, and boot recovery markers |
| [etc/sources.json](etc/sources.json) | Pre-configured verified official source (`rootedetc/nactopus-official-repo`) |
| [repo/index.json](repo/index.json) | Example catalog entries |
| [docs/CREATING_PACKAGES.md](docs/CREATING_PACKAGES.md) | Developer guide for building and packing tweaks, apps, and payloads |
| [docs/HOSTING_A_REPO.md](docs/HOSTING_A_REPO.md) | Guide for hosting a third-party Nactopus repository on GitHub |
| [docs/PACKAGE_SPEC.md](docs/PACKAGE_SPEC.md) | Manifest fields, payload hashing, lifecycle hooks, and catalog schema |
| [ARCHITECTURE.md](ARCHITECTURE.md) | Boot sequence and trust boundaries |

## Package manifest

The first catalog entry declares a choice between two camera layouts. Its archive would contain this `manifest.json` alongside the lifecycle hooks and `payload/` directory.

```json
{
  "id": "better_camera",
  "name": "Better Camera",
  "version": "1.0.0",
  "category": "camera",
  "author": "Nactopus examples",
  "description": "Adjust the camera view layout on a compatible display.",
  "icon": "payload/icon.png",
  "firmware": [
    "44.07.33.32"
  ],
  "hardware": [
    "vp2"
  ],
  "conflicts": [],
  "requires_reboot": true,
  "settings_schema": [
    {
      "key": "layout",
      "label": "View layout",
      "type": "select",
      "options": [
        "Standard",
        "Wide"
      ],
      "default": "Standard"
    }
  ],
  "sha256": "0000000000000000000000000000000000000000000000000000000000000000"
}
```

The zero digest marks an example. For a release, calculate the payload digest using the [package specification](docs/PACKAGE_SPEC.md). The catalog stores it as `payload_sha256` and reserves `sha256` for the compressed archive.

## Pre-car-test workflow

Refresh dependencies before bundling. Both `bundle` and `install` check the ARM binaries again, including the CPU architecture when declared. Older curl builds declaring ARMv8-A fail this check. Use `--allow-no-deps` only for fixtures with missing dependencies. It does not bypass verification of binaries present.

```sh
# 1. Regenerate PNG logo & tile icons (requires rsvg-convert + Pillow)
python3 tools/make_icons.py

# 2. Fetch & verify static ARMv7 dependencies (jq, curl, ca-bundle.crt)
python3 tools/fetch_deps.py

# 3. Run local checks
bash tests/test_system.sh
bash tests/test_daemon.sh
node tests/test_ui.js
python3 tests/test_tools.py

# 4. Pack a package and optionally update repo/index.json
python3 tools/pack_pkg.py <pkg-dir> dist/<id>-<ver>.tar.gz \
  --update-index repo/index.json --url https://example.com/<id>-<ver>.tar.gz

# 5. Pull stock HMI page from NAC, inspect placements, build bundle, and deploy over SSH
#    (defaults to Applications › Connectivity; --tile vehicle uses MD5-verified anchor;
#     --tile tab adds a dedicated Nactopus tab once inspect-stock confirms TabView structure)
python3 tools/deploy.py fetch-stock stock/
python3 tools/deploy.py inspect-stock stock/
python3 tools/deploy.py bundle stock/ dist/nactopus-bundle.tar.gz
python3 tools/deploy.py install stock/

# 6. Manage third-party sources over SSH
python3 tools/deploy.py source add https://github.com/<user>/<repo>
```

The menu overlay and boot recovery design draw on [nac-garage](https://github.com/bogdancraciun67/nac-garage).
