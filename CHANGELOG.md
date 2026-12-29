# Changelog

All notable changes to Nactopus are documented in this file.

## [0.2.0] - 2026-12-30

### Added
- **Store self-update:** Added `VERSION` (`0.2.0`), `tools/build_release.py` (deterministic USTAR `.tar.gz` release builder and `nactopus-release.json` manifest generator with optional OpenSSL signing), `check-self-update` / `self-update` daemon commands, strict archive allowlist (preserving `system/*`, `pages/*`, `etc/sources.json`, `etc/nactopus.conf`, `packages/*`, `config/*`, `state/*`), atomic swap with RAM-only rollback, and daemon re-exec.
- **Async install queue, live progress, and Update All:** Non-blocking `nactopusd.sh` main loop with immediate `last_ack_id` acknowledgment, request deduplication, serialized worker queue, live progress reporting (`active_job` / `queue`), `enqueue`, `queue_cancel`, and `update_all` (package updates first, Store self-update last).
- **Once-per-boot update check & native prompt:** Configurable `NACTOPUS_BOOT_UPDATE_CHECK` and `NACTOPUS_BOOT_CHECK_DELAY` with silent background checking and exponential retry backoff, plus `ui/components/UpdatePromptDialog.qml` and fault-isolated `ui/UpdateNotifier.qml` (defaults to hidden until shown).
- **Richer Store browsing & on-demand media cache:** Optional package metadata (`summary`, `changelog`, `screenshots` up to 4 `https://` URLs, `icon_url`) validated in `tools/pack_pkg.py` and the daemon. Remote images are fetched on demand via static ARMv7 `curl` (`fetch_media` / `clear_media`) into an LRU-capped RAM cache (`/tmp/nactopus/img/`, max 2 MB/file, cap 8 files) with magic-byte validation to work around NAC Qt5's OpenSSL 1.0.2k.
- **Touch search & smart filtering:** Added `ui/components/SearchKeyboardSheet.qml`, compatibility filter, smart sorting, and stable catalog list updates in `ui/NactopusApp.qml`.
- **One-command setup & SSH diagnostics:** Added `python3 tools/deploy.py setup --reboot` and read-only `python3 tools/deploy.py diag [--lines N]` for inspecting storage, version, state, rescue status, and logs over SSH without writing to NAND.
- **Dedicated `Applications › Nactopus` tab default:** Updated `tools/make_pages.py` and `tools/deploy.py` to default to `--tile tab`, directly embedding `NactopusApp.qml` (`embedded = true`) in a dedicated `Nactopus` tab while retaining `--tile connectivity` and `--tile vehicle`.

### Changed
- **Native NAC UI rebuild:** Rebuilt all 13 UI files around `UiKit 1.0` controls (`LabelButton`, `IconButton`, `IconHighlightButton`, `ToggleSwitch`, `Slider`, `BackButton`, `VerticalSeparator`), `Style.ambiance.*` tokens, flat 108px rows, full-screen sheets, and new helpers (`NacText.qml`, `NacScroller.qml`, `NacChoice.qml`, `NacSheet.qml`).
- **Minimal NAND footprint:** Moved all volatile caches, staging directories, source status, queue/progress files, boot-check markers, and media cache exclusively to RAM (`/tmp/nactopus`). Stopped creating `/opt/nactopus/backups` or `/opt/nactopus/cache`, stopped copying `repo/index.json` to NAND, removed local backup creation, and wrote no `.log` files under `/opt/nactopus`.
- **Hardening & security:** Added `--proto-redir '=https'` in `fetch()` to block HTTPS-to-HTTP redirect downgrades, POSIX `kill_tree()` descendant cleanup, immediate archive deletion during extraction to reduce `/tmp` peak RAM usage, and `uninstall` progress phases (`disabling` / `removing`).
- **Documentation & tests:** Simplified `README.md` with copy-paste AI agent and 3-step manual install instructions; updated `ARCHITECTURE.md`, `docs/*`, `system/README.md`, `daemon/README.md`, and `repo/index.json`; expanded tests (`test_system.sh`: 101 passed, `test_ui.js`: 13 UI files, `test_tools.py`: 36 OK, `test_daemon.sh`: 147 assertions passed).

### Fixed
- **NAC ARMv7 `jq` compatibility:** Pinned `tools/fetch_deps.py` to `jq-1.7.1` (`jq-linux-armhf`) and added `verify_jq_elf()` in `fetch_deps.py` and `deploy.py` to reject builds with glibc `arc4random` entropy dependencies incompatible with the NAC Linux 3.x kernel.
- **BusyBox 1.21.1 compatibility:** Prioritized `hexdump -ve '1/1 "%02x"'` ahead of `od -An` for image magic-byte checks and added POSIX `/proc/[0-9]*/stat` fallbacks in process-tree helpers (`daemon/nactopus-pkg.sh`, `daemon/nactopusd.sh`).

## [0.1.0] - 2026-12-29

### Added
- Initial Nactopus framework: multi-repo Homebrew Store and Manager for PSA NAC Wave 4 (`44.07.33.32`), pre-configured verified official repository source, `Connectivity` / `Vehicle` / `tab` menu integration, systemd rescue/guard/overlay hardening, static ARMv7 `jq`/`curl`/`ca-bundle.crt` staging, and package/repo scaffolding tools.
