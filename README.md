<p align="center">
  <img src="ui/assets/nactopus-logo.svg" width="144" height="144" alt="Nactopus octopus crest">
</p>

# Nactopus

Nactopus lets you install, configure and update homebrew apps and tweaks directly on your car screen. We’re targeting all firmware versions of PSA NAC Wave 3 and Wave 4.<br>
The **Official Nactopus Repository** comes preinstalled.

> **Work in progress:** Nactopus is under active development and is not yet verified for vehicle installation.

## Screenshots

<p align="center">
  <img src="docs/screenshots/nactopus-tab-store.png" width="49%" alt="Nactopus Store tab in Applications">
  <img src="docs/screenshots/nactopus-detail.png" width="49%" alt="Nactopus package detail view">
</p>

<details>
<summary>Installed packages and update notifications</summary>

<p align="center">
  <img src="docs/screenshots/nactopus-installed.png" width="49%" alt="Installed tab with no packages installed">
  <img src="docs/screenshots/nactopus-update-prompt.png" width="49%" alt="Example update prompt with Update Now and Skip for Now">
</p>

Nactopus checks for updates automatically at startup. You choose whether to install them. The emulator used simulated update data for this screenshot.

</details>

<details>
<summary>Earlier 0.2.1 emulator UI: Sources, Add Source and Settings</summary>

<p align="center">
  <img src="docs/screenshots/nactopus-sources.png" width="49%" alt="Sources tab showing the official source and source controls">
  <img src="docs/screenshots/nactopus-add-source.png" width="49%" alt="Add Source sheet with a repository URL field">
</p>
<p align="center">
  <img src="docs/screenshots/nactopus-settings.png" width="49%" alt="Settings tab with repository and device information">
</p>

These are **earlier 0.2.1 emulator UI** screenshots captured before the first-release source-trust changes. No source submission was performed, and the update prompt is a simulated update prompt using simulated update data. They show layout only, not verified signature/trust behavior or on-device behavior. See [docs/RELEASE_EVIDENCE.md](docs/RELEASE_EVIDENCE.md) for what has and has not been verified.

</details>

## Desktop installer

We're building a native installer for **Linux x86-64 (AppImage)**, **Windows x64 (.exe)** and **macOS on Apple silicon (.app in a .dmg)**. These installers are still in development.

## Before you start

- A PSA NAC Wave 3 or Wave 4 with authorized root SSH access. Compatibility depends on the exact firmware and hardware combination.
- If you use the command-line tools, you’ll need Python 3.10 or newer, Git and `ssh`.
- Wi-Fi or a phone hotspot for the car to browse and install from the Store.

## What you get

- The preinstalled **Official Nactopus Repository**.
- A download queue with live progress and **Update All**.
- Auto updates for both installed apps and Nactopus itself.
- Minimal storage use with no persistent local logs or backups.
- Boot-loop rescue and easy removal with `python3 tools/deploy.py uninstall --reboot`.

## Developers & Advanced Usage

<details>
<summary>Documentation, commands and tests</summary>

Current emulator testing uses Wave 4 firmware `44.07.33.32`. Other builds still need validation.

[Package specification](docs/PACKAGE_SPEC.md) · [Create packages](docs/CREATING_PACKAGES.md) · [Host a repository](docs/HOSTING_A_REPO.md) · [Architecture](ARCHITECTURE.md) · [Default sources](etc/sources.json)

`setup`, `bundle` and `install` default to `--tile tab`. For a tile inside an existing tab, use `--tile connectivity` or `--tile vehicle`.

```sh
python3 tools/fetch_deps.py
python3 tools/deploy.py fetch-stock stock/
python3 tools/deploy.py inspect-stock stock/
python3 tools/deploy.py bundle stock/ dist/nactopus-bundle.tar.gz
python3 tools/deploy.py install stock/
python3 tools/deploy.py diag --lines 100
python3 tools/deploy.py logs --lines 100
python3 tools/deploy.py source add https://github.com/OWNER/REPO
python3 tools/build_release.py dist/release --url-base https://github.com/rootedetc/Nactopus/releases/latest/download
```

Run the tests with Pillow installed for the Python suite.

```sh
bash tests/test_system.sh
bash tests/test_daemon.sh
node tests/test_ui.js
python3 tests/test_tools.py
```

The menu overlay, boot recovery, and native UI are based on [nac-garage](https://github.com/bogdancraciun67/nac-garage).

</details>
