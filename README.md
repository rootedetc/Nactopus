<p align="center">
  <img src="ui/assets/nactopus-logo.svg" width="144" height="144" alt="Nactopus octopus crest">
</p>

# Nactopus

Install Nactopus once on your PSA NAC Wave 4 (`44.07.33.32`), then install, configure and update homebrew apps and tweaks directly on your car screen.<br>
The **Official Nactopus Repository** comes preinstalled, starting with **NAC DOOM**.

## Before you start

- A PSA NAC Wave 4 running `44.07.33.32` with root SSH access, for example via `open-my-nac` Wi-Fi at `192.168.4.2`.
- A PC or Mac with Python 3, Git and `ssh`. Keep internet access available for the first download.
- Wi-Fi or a phone hotspot for the car to browse and install from the Store.

## Option 1: Let your AI Agent install it (Copy & Paste)

Paste this into Claude Code, Codex, Cursor, Antigravity or a similar coding agent.

```text
Install Nactopus on my NAC Wave 4 running 44.07.33.32.
Clone https://github.com/rootedetc/Nactopus and enter the Nactopus folder.
Ask whether my NAC IP differs from 192.168.4.2 and use my IP in both commands.
Help me connect to the NAC's Wi-Fi, then run:
python3 tools/deploy.py setup --host 192.168.4.2
python3 tools/deploy.py status --host 192.168.4.2
Never overwrite factory files. Stop on any error and explain what happened.
After a successful install, remind me to reboot the NAC.
```

## Option 2: Manual Install (3 short steps)

1. Clone the repository in a terminal.

   ```sh
   git clone https://github.com/rootedetc/Nactopus.git && cd Nactopus
   ```

2. Connect your computer to the NAC’s Wi-Fi and run setup. Add `--host <ip>` if the address differs from `192.168.4.2`.

   ```sh
   python3 tools/deploy.py setup --reboot
   ```

   Setup downloads missing tools, verifies the factory page and installs Nactopus. If the NAC’s Wi-Fi has no internet, run `python3 tools/fetch_deps.py` before switching networks.

3. After reboot, open **Applications › Nactopus** using the bottom tab. Connect the car to Wi-Fi or a hotspot, tap **Refresh**, then install **NAC DOOM**. Add trusted community repositories under **Sources**.

## What you get

- The preinstalled **Official Nactopus Repository** with **NAC DOOM**.
- A download queue with live progress and **Update All**.
- One update prompt per boot when updates are available, plus Store self-updates.
- Minimal NAND use with no persistent local logs or backups.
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

The menu overlay and boot recovery design draw on [nac-garage](https://github.com/bogdancraciun67/nac-garage).

</details>
