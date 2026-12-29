# Nactopus architecture

`v0.2.0` contracts for Wave 4 `44.07.33.32`. Confirm the paths, IPC permissions and boot ordering on each supported build before deployment.

```text
Applications › Nactopus  (optional: --tile connectivity | --tile vehicle)
  ui/  Qt Quick pages (Store, Manage, Sources, Settings)
       + UpdatePromptDialog.qml + fault-isolated UpdateNotifier.qml
   ↕   /tmp/nactopus IPC (requests, live progress, state snapshots, RAM media cache)
  daemon/  non-blocking poll loop + serialized worker + media worker (media.lock)
           ── HTTPS (static curl) ── Official + third-party index.json, archives, nactopus-release.json
   ↕   minimal persistent /opt/nactopus registry & config (no NAND backups or logs)
  system/  systemd units, bind mounts, independent rescue (never touched by self-update)
```

## Minimal NAND footprint

To protect head-unit NAND endurance and free space, Nactopus v0.2.0 keeps **no manual version rollback, no persistent backup snapshots (`/opt/nactopus/backups` removed), and no log files on NAND**.

- **Persistent on NAND (`/opt/nactopus`)**: `VERSION`, `system/`, `daemon/`, `ui/`, `pages/`, `etc/sources.json`, `etc/nactopus.conf`, `etc/ca-bundle.crt`, optional `etc/keys/*`, `bin/curl`, `bin/jq`, `firmware`, `wave`, `state/` (rescue markers only), `config/` (package settings JSON), and `packages/` (installed packages).
- **Volatile in RAM tmpfs (`/tmp/nactopus`)**: source caches (`/tmp/nactopus/cache/sources`), source sync status (`/tmp/nactopus/sources-status.json`), merged catalog (`/tmp/nactopus/cache/index.json`), staging (`/tmp/nactopus/stage/*`), temporary hook config copies, install queue and live progress (`queue.json`, `progress.json`), boot-check markers (`boot-update-checked`, `update-prompt-dismissed`), and LRU-capped on-demand screenshots/icons (`/tmp/nactopus/img/`, max 2 MB/file, cap 8 files).
- **Diagnostics & logs**: SSH-only via `python3 tools/deploy.py diag [--lines N]` and `python3 tools/deploy.py logs [--lines N]`.

## Menu integration

Follow the approach in nac-garage's `garage/car/run/garage.sh`. Generate the tile from the unit's own stock HMI page (`INTERNET_0006SkinLogic.qml`) after matching the firmware and stock file hashes. By default, **Applications › Nactopus** opens the app directly in a dedicated bottom tab (`--tile tab`). The embedded app hides its own Back button. Run `deploy.py inspect-stock <stock-dir>` to verify the stock UiKit `TabView` structure. Use `--tile connectivity` or `--tile vehicle` to add a launcher to an existing tab. Keep generated copies under `/opt`. Bind-mount only the expected pages before the host loads them. Verify each mounted hash and unwind partial mounts in reverse order. A changed or already overlaid page must leave the existing menu alone. Never overwrite factory QML.

On the overlaid Applications screen, a fault-isolated `ui/UpdateNotifier.qml` surfaces pending Store/package update alerts with `UpdatePromptDialog.qml` without risking the stock page if the notifier fails.

## UI, async queue, and daemon

Garage's `Reader.qml` uses Qt XMLHttpRequest GET and PUT on local file URLs. For Nactopus, use a volatile mailbox under `/tmp/nactopus` with separate request and daemon-owned response files. Allow only the HMI account to submit requests. Poll while visible or waiting for a pending request.

- **Non-blocking execution**: `nactopusd.sh` runs a non-blocking polling loop that delegates package/self-update jobs to a single serialized background worker child and remote image fetches to a separate non-blocking media worker (`media.lock`).
- **Quick IPC actions** accepted even while a job is running (ACKed via `last_ack_id`): `enqueue`, `update_all` (with `include_self: true` to run package updates first and `self_update` last), `queue_cancel`, `dismiss_update_prompt`, `fetch_media`, and `clear_media`.
- **Live progress & queue state**: `state.json` exposes `active_job` (`phase`, `percent`, `detail`), `queue`, and `update_prompt`, backed by `/tmp/nactopus/queue.json` and `/tmp/nactopus/progress.json`. The UI displays a live Job Progress Banner, per-card queued/progress indicators, and an **Update All (N)** button.
- **Safety rules**: Send one JSON request at a time, match replies by request ID / `last_ack_id`, and treat timeouts as unknown outcome until status is rechecked. Publish complete snapshots by atomic rename. Ignore incomplete writes, reject malformed or oversized input, and deduplicate request IDs. Accept only known actions and validated IDs/settings; resolve paths and hooks locally; QML cannot supply commands or arbitrary download URLs.

## Store browsing, media caching, and multi-source repos

Only refresh, download, and on-demand media fetches require networking. Nactopus ships with an official GitHub source (`etc/sources.json`) and supports user-added Cydia-style third-party sources (see [docs/HOSTING_A_REPO.md](docs/HOSTING_A_REPO.md) and [docs/CREATING_PACKAGES.md](docs/CREATING_PACKAGES.md)). Each source has its own RAM cache (`/tmp/nactopus/cache/sources/<source_id>.json`) and optional pinned OpenSSL public key (`etc/keys/<source_id>.pub`). When a key is present, authenticate the catalog against it before trusting package hashes. Keep the last verified catalog on refresh failure (within the current boot) and mark it stale. Never execute an example entry.

- **Browsing**: In-memory search (`SearchKeyboardSheet.qml`), smart sorting (updates first → compatible installable → installed → incompatible/example), **Compatible Only** toggle, and **Grid/List** view switch.
- **Remote media**: NAC Qt5 ships OpenSSL 1.0.2k and cannot negotiate modern GitHub TLS directly. Optional `icon_url` and `screenshots` (up to 4 `https://` URLs) are fetched on demand via the daemon's static `curl` (`fetch_media`) into `/tmp/nactopus/img/` with an LRU cap (max 2 MB/file, cap 8 files).

Installed packages remain bound to their originating `source_id` so third-party repositories cannot hijack official updates. Stage downloads in `/tmp/nactopus/stage/*`. Check the archive digest, safe extraction, manifest agreement, and available space before hooks run. Only installed manifests, icons, hooks, payloads (`packages/`), and validated settings (`config/`) persist on `/opt/nactopus`. On interrupted activation, quarantine the package until cleanup succeeds. Show pending reboot separately from effective state.

## Store self-update

Self-updates are driven by a dedicated release manifest (`nactopus-release.json`) configured via `NACTOPUS_SELF_UPDATE_URL` (default `https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json`), with optional OpenSSL signature verification using `etc/self-update.pub` or `etc/publisher.pub`.

- **Strict archive allowlist**: `VERSION`, `ui/**`, `daemon/nactopusd.sh`, `daemon/nactopus-pkg.sh`, and optional `etc/ca-bundle.crt`, `bin/curl`, `bin/jq`.
- **Explicit rejections**: `system/*` (keeps rescue independent), `pages/*`, `etc/sources.json`, `etc/nactopus.conf`, `packages/*`, `config/*`, `state/*`.
- **RAM-only swap**: extraction, mid-swap rollback copies, and cleanup happen strictly in `/tmp/nactopus/stage/*` (zero old version kept on NAND). After committing the new files, the daemon re-execs `nactopusd.sh`.
- **Reproducible builds**: `python3 tools/build_release.py <out-dir> --url-base <https-url-base> [--version X.Y.Z] [--changelog "..."] [--include-deps] [--sign-key <pem>]`.

## Once-per-boot update check

Controlled by `NACTOPUS_BOOT_UPDATE_CHECK=1` and `NACTOPUS_BOOT_CHECK_DELAY=30` in `etc/nactopus.conf` and guarded by RAM marker `/tmp/nactopus/boot-update-checked`. If offline, the check retries without blocking user actions. When Store or package updates are available and not dismissed (`/tmp/nactopus/update-prompt-dismissed`), `state.json` publishes `update_prompt` and the UI presents the native `UpdatePromptDialog.qml` (**Update Now** / **Skip for Now**) both inside `NactopusApp.qml` and via the overlaid Applications screen's fault-isolated `ui/UpdateNotifier.qml`.

## Boot and rescue

Model recovery on nac-garage's `garage/car/run/rescue.sh`. Keep the judge, watcher and persistent records outside the self-update allowlist (`system/*` and `state/*`).

1. Order the judge before overlay and package activation. Evaluate the previous boot once using a boot ID, health evidence and clean shutdown markers. Missing evidence is inconclusive. If the judge cannot run, skip activation.
2. After two consecutive confirmed failed starts, suppress the Nactopus tile. After three, also suppress all Nactopus-managed package activation. Persist the decision before acting. Leave unrelated modifications alone.
3. Start the watcher independently of the UI. Require sustained HMI health before clearing the failure count. A daemon heartbeat alone cannot detect a black screen.
4. Keep suppression latched across healthy boots. Provide out-of-band status and explicit reset for service access. Never force a reboot or automatically re-enable packages.

Before vehicle trials, simulate interrupted installs, stale replies, mismatched page hashes, two and three failed starts, clean shutdown and recovery with the daemon absent.
