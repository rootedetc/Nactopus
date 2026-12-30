<p align="center">
  <img src="ui/assets/nactopus-logo.svg" width="144" height="144" alt="Nactopus octopus crest">
</p>

# Nactopus

Install Nactopus once on your PSA NAC Wave 4 (`44.07.33.32`), then install, configure and update homebrew apps and tweaks directly on your car screen.<br>
The **Official Nactopus Repository** comes preinstalled.

> **Work in progress:** Nactopus is under active development and is not yet verified for vehicle installation.

## Before you start

- A PSA NAC Wave 4 running `44.07.33.32` with root SSH access, for example via `open-my-nac` Wi-Fi at `192.168.4.2`.
- A PC or Mac with Python 3, Git and `ssh`. Keep internet access available for the first download.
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
