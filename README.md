<div align="center">
  <img src="ui/assets/nactopus-logo.svg" width="144" height="144" alt="Nactopus octopus crest">
  <h1>Nactopus</h1>
  <p>Homebrew store and tweak manager for PSA NAC head units</p>
</div>

Nactopus pairs a native Qt Quick interface with a shell daemon. The daemon fetches a catalog over HTTPS and keeps installed packages and settings on the head unit for offline use.

**Development target** — NAC Wave 4, firmware `44.07.33.32`. Wave 3 support is planned. The catalog contains examples only, and the system has yet to be validated in a vehicle.

## Features

- **Browse** packages on the touchscreen and open a detail view for each tweak.
- **Install** from a trusted catalog. The daemon checks firmware, package conflicts and the archive’s SHA-256 digest before extraction.
- **Manage offline** with separate commands to enable, disable, configure, apply or remove a package. Enabling changes a marker. Applying runs the package’s hook.
- **Configure** toggles, sliders and choices through each package’s `settings_schema`.

## Repository

| Path | Purpose |
| --- | --- |
| [ui/](ui/README.md) | QML application, NAC theme and settings controls |
| [daemon/](daemon/README.md) | Package manager and file-based request protocol |
| [system/](system/README.md) | Menu overlay, systemd units and boot recovery markers |
| [repo/index.json](repo/index.json) | Example catalog entries |
| [docs/PACKAGE_SPEC.md](docs/PACKAGE_SPEC.md) | Manifest fields, payload hashing and lifecycle hooks |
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

The menu overlay and boot recovery design draw on [nac-garage](https://github.com/bogdancraciun67/nac-garage).
