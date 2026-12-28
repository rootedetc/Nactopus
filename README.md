# Nactopus

A native homebrew store and tweak manager for PSA NAC. Open **Applications › Vehicle Apps › Nactopus** to browse the Store or manage installed packages.

**Design target** — Wave 4 firmware `44.07.33.32`. Wave 3 is planned and needs its own verified page fingerprints and compatibility tests. This is a development project. The example catalog contains no installable releases. Vehicle operation and recovery are unverified.

## What you can do in the proposed UI

- **Store, online** — Refresh the catalog, inspect compatibility and conflicts, then review the author, version and reboot requirement before installing.
- **Manage, online or offline** — View installed versions, configure settings, enable, disable or remove packages using local files. Disabling keeps preferences. Removal clears them after successful cleanup.
- **Configure** — A package declares its own toggles, sliders and choices. The manager renders them using NAC typography, accent colors, touch targets and back navigation.
- **Recover** — An independent boot guard can suppress the menu overlay and managed tweaks after repeated failed starts. Recovery stays active even if the manager cannot open.

## Add a package

Start with the [package specification](docs/PACKAGE_SPEC.md) and [example catalog](repo/index.json). Supply a manifest, icon, payload and reversible hooks. A new settings panel should require no changes to the store UI.

See the [architecture](ARCHITECTURE.md) for the trust boundary, boot sequence and offline behavior. The integration design follows `nac-garage`. No factory QML is included.
