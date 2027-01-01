# Changelog

All notable changes to Nactopus are documented in this file.

## [0.1.0] - 2027-01-01

### Added
- **Core framework & package manager:** Multi-source Homebrew Store and Manager for PSA NAC Wave 3/4 with dependency resolution, version constraints, conflict detection, coordinated updates, dynamic package settings (`toggle`, `slider`, `select`), RAM-staged rollback, quarantine recovery, and minimal storage use (all caches, staging, queue/progress, and media live in `/tmp/nactopus`).
- **Two built-in default sources:** Non-removable main built-in **Nactopus** source (`rootedetc/Nactopus`) for Store self-updates, plus pre-installed removable **Nactopus Demo Source** (`rootedetc/nactopus-demo-source`) as the official demo/showcase source.
- **Curated community source directory:** **Sources › Discover** browses entries from `sources-directory.json` (fetched into RAM from `rootedetc/Nactopus`) with one-tap addition through the standard Preview → Confirm flow; directory PRs are validated by `tools/validate_directory.py` in the Directory Check CI workflow. Unlisted, private or self-hosted sources still work via **Add Source**.
- **Optional repository signing & one-time trust approval:** Built-in official demo repo works out of the box without keys; third-party unsigned sources can be approved once with a plain-language confirmation; pinned/signed sources retain full cryptographic verification and key-change protection.
- **Native in-car `UiKit 1.0` UI:** Dedicated **Applications › Nactopus** tab (`Tab.contentUrl` + `TabView.switchToTab`), Store, My Apps launcher (`AppHost`), Package Details with on-demand screenshots, Installed/Manage, Sources with compact verification badges and sync details sheet, Settings, Search keyboard, and once-per-boot update prompt.
- **Store self-updates & fail-closed upgrade handling:** `tools/build_release.py` with `VERSION` + `CHANGELOG.md` single source of truth, `requires_reinstall` / `REINSTALL_REQUIRED.txt` guard, atomic swap with RAM rollback, and daemon re-exec.
- **Developer SDK & GitHub Action:** `tools/nactopus.py`, `tools/publish.py`, and reusable `action.yml` for keyless or signed multi-package GitHub Release publishing.
- **Native desktop installer:** Rust + GPUI desktop installer (`desktop/`) with Flint-inspired 960×556 UI, discovery, SSH checks, deployment, backup/recovery, and macOS/Windows/Linux packaging.
- **Boot-loop rescue & BusyBox/ARMv7 hardening:** Systemd rescue/guard/overlay services, static ARMv7 `jq-1.7.1` + `curl` + Mozilla `ca-bundle.crt`, POSIX `find_cmd`/`has_cmd` (zero `command -v`), `hexdump`/portable `od` media validation, and `/proc` process-tree fallbacks.

### Fixed
- **UI fixes:** Correct self-update source display, accept `:` in the Add Source keyboard, and make the Enable toggle wait for daemon ACK before reflecting the change.
- **Qt 5.5 AppHost launch fix:** Defer `Loader` source changes via `deferTimer` to avoid stall during incubation when the source changes inside an XHR callback on Qt 5.5.
- **HMIApplications UI path fallback:** Installer and overlay now fall back to `/media/datastore/ui/HMIApplications` when `/mnt/mmc_ovip/media/datastore/ui/HMIApplications` does not exist (Wave 4 emulator layout).
- **Button truncation fixes:** Widened the Settings "Clear Cache" button and the Discover Sources "Refresh" button to prevent text ellipsis.
