<div align="center">
  <img src="ui/assets/nactopus-logo.svg" alt="Nactopus Logo" width="128" height="128" />

  <h1>Nactopus</h1>
  <p><strong>Native Homebrew Store &amp; Tweak Manager for PSA NAC Wave 3 / 4</strong></p>

  <p>
    <img src="https://img.shields.io/badge/Target%20FW-44.07.33.32-148FA3?style=flat-square" alt="Target Firmware" />
    <img src="https://img.shields.io/badge/Platform-PSA%20NAC%20ARMv7-222E3D?style=flat-square" alt="Platform" />
    <img src="https://img.shields.io/badge/UI-QtQuick%202.0%20%2F%20UiKit%201.0-38D9EB?style=flat-square" alt="UI" />
    <img src="https://img.shields.io/badge/Status-Early%20Development-D97706?style=flat-square" alt="Status" />
  </p>
</div>

---

**Nactopus** brings a native, touch-friendly homebrew store and tweak manager directly into your Peugeot / Citroën / DS / Opel NAC head unit under **Applications › Vehicle Apps › Nactopus**.

Browse and install community tweaks over your phone's hotspot when online—or disable, remove, and configure installed packages anytime when offline.

> [!WARNING]
> **Early development.** Currently targeting Wave 4 firmware `44.07.33.32` (Wave 3 support planned). The starter catalog contains placeholder entries and vehicle testing is still in progress.

---

## Features

| | Feature | Description |
|---|---|---|
| **Store** *(Online)* | **Browse & Install** | Fetch remote catalogs (`index.json`), check firmware/hardware compatibility (`vp1`, `vp2`, `visteon`, `cirocco`), detect conflicts, verify SHA-256 digests, and install tweaks right from the car screen. |
| **Manage** *(Offline)* | **Enable / Disable / Remove** | Works 100% offline. Toggle installed tweaks on/off (preserving settings), cleanly uninstall packages, and see when a NAC reboot is required. |
| **Configure** | **Plug-and-Play Settings** | Packages declare a `settings_schema` (toggles, sliders, choices) in `manifest.json`—Nactopus renders native NAC controls automatically with zero UI code changes. |
| **Rescue** | **Boot-Loop Protection** | Independent systemd rescue guard disables the UI overlay after **2** failed boots and all managed tweaks after **3** failed boots, keeping your head unit recoverable. |
| **Native UI** | **Built for In-Car Touch** | Native `QtQuick 2.0` + `UiKit 1.0` styling matching NAC `Style.ambiance` tokens, large touch targets, and clean PS5 Payload Manager / Homebrew Store-inspired navigation. |

---

## Repository Layout

| Path | Description |
|---|---|
| [`ui/`](ui/README.md) | Native NAC QML application (`NactopusApp.qml`), theme tokens, package cards, detail sheet, dynamic settings renderer, and SVG logo. |
| [`daemon/`](daemon/README.md) | BusyBox-compatible package manager engine (`nactopus-pkg.sh`) and atomic file-based IPC worker (`nactopusd.sh`). |
| [`system/`](system/README.md) | Reversible NAC installer/uninstaller, Applications menu overlay (`overlay.sh`), boot-loop rescue (`nactopus-rescue.sh`), and systemd units. |
| [`docs/PACKAGE_SPEC.md`](docs/PACKAGE_SPEC.md) | Plug-and-play package `manifest.json` specification, `settings_schema`, and lifecycle hooks (`install.sh`, `enable.sh`, `disable.sh`, `apply.sh`, `uninstall.sh`). |
| [`repo/index.json`](repo/index.json) | Starter catalog format with sample entries. |
| [`ARCHITECTURE.md`](ARCHITECTURE.md) | System architecture, IPC contract, trust boundaries, and boot sequence. |

---

## Plug-and-Play Package Format

Any tweak or app can plug into Nactopus with a `manifest.json` and reversible shell hooks:

```json
{
  "id": "example-tweak",
  "name": "Example Tweak",
  "version": "1.0.0",
  "category": "tweaks",
  "firmware": ["44.07.33.32"],
  "hardware": ["vp1", "visteon"],
  "conflicts": [],
  "requires_reboot": true,
  "settings_schema": [
    { "key": "ENABLED", "type": "toggle", "label": "Enable tweak", "default": true }
  ]
}
```

See [`docs/PACKAGE_SPEC.md`](docs/PACKAGE_SPEC.md) for the full schema and hook contract.

---

## Credits & Inspiration

- NAC HMI overlay and boot-loop rescue patterns inspired by [`nac-garage`](https://github.com/bogdancraciun67/nac-garage).
- Built for the PSA NAC modding community (`nac_unchained`, `AugmentedNacWave4`, `psa-nac-toolbox`, `open-my-nac`).
