# Nactopus UI (`ui/`)

Native QtQuick 2.0 / `UiKit 1.0` interface for **Nactopus**, designed to match the PSA NAC Wave 3/4 HMI chrome (dark ambiance, `Style.ambiance.*` tokens, `ScreenInfo.dpiPx`, and `u = body.height / 631` scaling) while taking layout cues from PS5 Payload Manager & Homebrew Store.

## Structure

- **`NactopusTheme.js`** — `.pragma library` design tokens (dark NAC chrome surfaces, oceanic teal-blue accent, semantic badges, automotive touch-target sizing, and safe `Style.ambiance` fallbacks).
- **`NactopusApp.qml`** — Main shell loaded from **Applications › Vehicle Apps** (`closeRequested()` signal, `shown` visibility flag, 120s background unload timer). Provides the left navigation sidebar and three views:
  - **Store**: 2-column package card grid with category filter pills and an offline banner (`"Offline — Connect Wi-Fi/Hotspot to browse Store"`).
  - **Manage**: Offline-ready list of installed tweaks/apps with native `ToggleSwitch`, **Configure**, **Remove**, and `REBOOT NEEDED` badges.
  - **Settings**: Repository URL, **Check for Updates**, **Rescue & Backup** status, and **About Nactopus**.
- **`components/PackageCard.qml`** — Dual-mode (`"store"` card / `"manage"` row) touch-friendly package component.
- **`components/PackageDetailSheet.qml`** — Modal sheet displaying description, firmware/hardware compatibility badges, installed-package conflict warnings, and Install/Update/Remove/Configure actions.
- **`components/DynamicSettingsView.qml`** — Dynamically renders native NAC controls (`ToggleSwitch`, `Slider`, and segmented choice bars) from a tweak's `settings_schema`.
- **`assets/nactopus-logo.svg`** — Minimal vector octopus + circuit-trace logo.

## IPC Binding (`/tmp/nactopus/`)

Because QML on NAC cannot spawn processes directly, `NactopusApp.qml` communicates with the background daemon using `XMLHttpRequest` over `file://` (matching the `nac-garage` pattern):

1. **Read State (`GET file:///tmp/nactopus/state.json`)**
   Polled every `2500 ms` while `shown` is `true` (and `450 ms` after issuing a request). Expected JSON shape:
   ```json
   {
     "online": true,
     "daemon_alive": true,
     "nactopus_version": "0.1.0",
     "repo_url": "https://repo.nactopus.org/index.json",
     "device": { "wave": "Wave 4", "firmware": "44.07.05.22_NAC-r0" },
     "rescue": { "available": true, "last_backup": "2026-12-28 21:00" },
     "busy_pkg": "",
     "last_status": "",
     "catalog": [ ... ],
     "installed": [ ... ]
   }
   ```

2. **Send Commands (`PUT file:///tmp/nactopus/req`)**
   Writes a single-line JSON request object:
   ```json
   { "id": "1735426162000", "action": "install", "payload": { "id": "vp2-camera" } }
   ```
   Supported actions emitted by the UI:
   - `sync_catalog`
   - `check_updates`
   - `create_backup`
   - `install` / `update` / `remove` (`{ "id": "<pkgId>" }`)
   - `enable` / `disable` (`{ "id": "<pkgId>" }`)
   - `set_config` (`{ "id": "<pkgId>", "values": { ... } }`)
