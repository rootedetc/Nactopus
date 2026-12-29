# Nactopus daemon

`nactopusd.sh` polls a single request mailbox and serializes actions, following Garage's file bridge (`for_pages`). Install both scripts in `/opt/nactopus/daemon/` and run `nactopusd.sh` as root (or the account owning `/opt/nactopus`). Both scripts are strictly POSIX `/bin/sh` (BusyBox 1.21.1) and `jq >= 1.5` compatible (no `jq --rawfile`).

## Configuration (`etc/nactopus.conf`)

Both `nactopusd.sh` and `nactopus-pkg.sh` safely load `$ROOT/etc/nactopus.conf` for unset `NACTOPUS_*` variables using a `while IFS='=' read -r` parser (never `source`/`.` or `eval`). Only allowlisted keys (`NACTOPUS_INDEX_URL`, `NACTOPUS_SELF_UPDATE_URL`, `NACTOPUS_BOOT_UPDATE_CHECK`, `NACTOPUS_BOOT_CHECK_DELAY`, `NACTOPUS_WAVE`, `NACTOPUS_HARDWARE`, `NACTOPUS_HOOK_TIMEOUT`, `NACTOPUS_MAX_DOWNLOAD_BYTES`, `NACTOPUS_MAX_ARCHIVE_BYTES`, `NACTOPUS_FIRMWARE`) are accepted, and existing environment variables take precedence.

## IPC contract

- **Runtime directory**: `$RUN` (default `/tmp/nactopus`), mode `0755`. Internal lock/staging files stay private under `umask 077`.
- **Request mailbox**: `$RUN/req`, pre-created empty and owned by `stdOVIPuser:stdOVIP` (fallback `chmod 666` on hosts without `stdOVIPuser`), matching `InternetApplication` (`ovip-sys-conn-internet-app`). The QML UI writes UTF-8 JSON via `XMLHttpRequest PUT`. Requests larger than **16 KiB (16384 bytes)** are rejected before parsing. Duplicate consecutive request `id`s are deduplicated without re-executing the action. If `$RUN/req` contains incomplete JSON on a poll tick, the daemon waits one tick before discarding it.
- **Broken marker**: `$RUN/broken`, pre-created writable alongside `$RUN/req` (`stdOVIPuser:stdOVIP` or `0666`).
- **State snapshot**: `$RUN/state.json`, atomically renamed from `$RUN/state.json.new` (explicitly `chmod 644` before `mv -f`). Published immediately on daemon startup (after `boot-init`), before an action starts (with `busy: true` and `busy_pkg` set), after the action completes (`busy: false`), and periodically every five idle ticks so rescue `boot_count` updates surface automatically.
The daemon rejects symlinks at `$RUN`, `req`, and `broken`. When the NAC account exists, both mailboxes require successful ownership assignment and mode `0660`. The daemon copies at most 16,385 bytes to a private file, validates exactly one JSON object within the size limit, and dispatches only that copy. An incomplete write gets one more poll.

The worker claims `worker.lock/pid` by linking a prepared PID file. A missing PID can be claimed only once. A live PID or invalid PID prevents startup. Recovery of a dead PID uses an exclusive reclaim directory and rechecks the owner before replacement. Shutdown removes the lock only if its PID still matches.

### Request JSON schema

```json
{
  "id": "r-1700000000",
  "action": "sync|status|install|update|uninstall|enable|disable|apply|set_config|create_backup|source_add|source_remove|source_enable|source_disable",
  "package": "pkg_id",
  "source_id": "official",
  "url": "https://github.com/user/repo",
  "values": { "key": true }
}
```

- `sync`, `status`, `create_backup`: no `package` required (`sync` refreshes all enabled sources).
- `install`: requires `package` and accepts optional `source_id`.
- `update`, `uninstall`, `enable`, `disable`, `apply`: require `package` (`update` is strictly bound to the installed package's originating `source_id`).
- `set_config`: requires `package` and typed JSON `values` object (or legacy single `key` + typed JSON `value`).
- `source_add`: requires `url` (supports GitHub shorthand `https://github.com/<user>/<repo>`, auto-expanded to `https://raw.githubusercontent.com/<user>/<repo>/main/index.json`).
- `source_remove`, `source_enable`, `source_disable`: require `id` (the official source cannot be removed).

### State snapshot schema (`state.json`)

```json
{
  "online": true,
  "daemon_alive": true,
  "heartbeat_ts": 1798502400,
  "nactopus_version": "0.2.0",
  "nand_minimal": true,
  "repo_url": "https://...",
  "device": { "wave": "Wave 4", "firmware": "44.07.33.32", "hardware": ["vp2"] },
  "rescue": {
    "available": true,
    "backup_available": false,
    "boot_count": 0,
    "overlay_disabled": false,
    "tweaks_disabled": false,
    "last_backup": "Disabled (minimal NAND)",
    "partition_ok": true
  },
  "sources": [],
  "catalog": [],
  "installed": [],
  "active_job": null,
  "queue": [],
  "self_update": { "current_version": "0.2.0", "available": false, "version": "", "changelog": "", "requires_reboot": false, "checked": false, "applied_version": "", "error": "" },
  "update_prompt": { "pending": false, "dismissed": false, "checked_this_boot": false, "self_update": { "available": false, "version": "", "changelog": "" }, "package_updates": [], "total_count": 0 },
  "media_cache": {},
  "last_ack_id": "",
  "busy": false,
  "busy_pkg": "",
  "last_status": "Ready.",
  "last_request": { "id": "", "action": "", "ok": true, "error": "" }
}
```

`catalog` and `installed` entries are enriched with `installed`, `enabled`, `reboot_needed`, `update_available`, and `settings_values`. For installed packages with a readable `payload/*.png` icon, `icon` is rewritten to `file://$ROOT/packages/<id>/<icon>` and `payload/` is made world-readable (`chmod -R a+rX`).

Each publication carries integer epoch seconds in `heartbeat_ts`. Check its age for liveness. A failed snapshot leaves the previous state intact. `rescue.backup_available` indicates a backup directory exists independently of rescue installation. Both package lists include `quarantined`, `compatible`, and `compat_reason`. The reason is empty when compatible and describes quarantine, firmware, hardware, or package conflicts otherwise.

## Boot lifecycle & Hook timeout

The engine checks `NACTOPUS_BOOT_ID_FILE`, then `/run/nactopus/boot-id` for the default root only, then `$ROOT/run/nactopus/boot-id`, `$RUN/boot-id`, `/proc/sys/kernel/random/boot_id`, and `NACTOPUS_BOOT_ID`. Empty values are skipped. A reboot-required enable, update, active settings change, or disable records this ID or `pending`. Only a different known ID clears a recorded boot ID.

Startup runs eligible hooks under `boot-applying` and renames it to `boot-applied` after the loop. Disabled, incomplete and quarantined packages are skipped. A failing package is quarantined and startup continues. Check `last_status` for boot errors. Successful explicit disable clears quarantine. Uninstall also permits recovery.

- **Hook timeout**: `run_hook` enforces `NACTOPUS_HOOK_TIMEOUT` (default `60`s) using a pure-POSIX watchdog loop (`SIGTERM`, then `SIGKILL`, exit `124`), avoiding BusyBox 1.21.1 vs GNU `timeout` flag incompatibilities.

Hooks receive a temporary mode `0444` copy in `NACTOPUS_CONFIG`. This protects against accidental edits. Hooks still run with daemon privileges. The watchdog uses a process group with `setsid` when available and otherwise enumerates descendants with `ps`.

Install and update stage `DISABLED` and `INSTALLING` before publication, using RAM tmpfs under `$RUN/stage/`. Successful installation clears `INSTALLING`. Updates validate existing values against the new schema, falling back to defaults for incompatible values. In-RAM rollback directories (`$RUN/stage/update-prev-<id>-<pid>`) are removed immediately on both success and failure so zero persistent backups or logs remain on NAND. Legacy `backup`/`create_backup` returns an error (`Backups disabled (minimal NAND).`).

## Tooling & OpenSSL 1.0.2k / HTTPS requirements

- `bin/jq`: required ARMv7 `jq` (`>= 1.5`).
- `bin/curl` and `etc/ca-bundle.crt`: **required for modern HTTPS (e.g. GitHub) on NAC**. NAC firmware ships OpenSSL 1.0.2k, which lacks modern TLS cipher suites and root certificates. Bundle a static ARMv7 `curl` built with modern TLS and a current CA bundle at `/opt/nactopus/bin/curl` and `/opt/nactopus/etc/ca-bundle.crt`. System `curl` is only a fallback for host testing. Certificate verification is never disabled.

If `$ROOT/etc/keys/<source_id>.pub` (or legacy `$ROOT/etc/publisher.pub`) contains a readable PEM public key, sync requires a detached binary SHA-256 signature at that source's URL plus `.sig`. OpenSSL verifies the downloaded bytes before cache replacement. Missing or invalid signatures fail sync for that source. Without a key, HTTPS and archive SHA-256 checks remain in effect. Download and expanded archive limits default to 32 MiB each.

## Layout & `PACKAGE_SPEC.md` compliance

- `VERSION`: installed Nactopus Store version string (default `0.2.0`).
- `etc/nactopus.conf`: default configuration (`NACTOPUS_INDEX_URL`, `NACTOPUS_SELF_UPDATE_URL`, `NACTOPUS_BOOT_UPDATE_CHECK`, `NACTOPUS_BOOT_CHECK_DELAY`, `NACTOPUS_WAVE`, `NACTOPUS_HOOK_TIMEOUT`).
- `etc/sources.json`: configured repository sources (pre-configured verified official source `https://raw.githubusercontent.com/rootedetc/nactopus-official-repo/main/index.json` plus user-added third-party sources). Sources expose `verified: true` only for `official`; third-party sources emit `verified: false`.
- `etc/keys/<source_id>.pub` / `etc/self-update.pub`: optional PEM public keys for OpenSSL signature verification.
- `firmware`, `wave`, `hardware`: device identifiers provisioned by integration (`NACTOPUS_FIRMWARE`, `NACTOPUS_WAVE`, `NACTOPUS_HARDWARE` override for testing).
- `$RUN/cache/sources/<source_id>.json` and `$RUN/cache/index.json` (in RAM tmpfs `/tmp/nactopus`): downloaded catalogs and merged cache; `$RUN/stage/*`: temporary install/update/self-update staging; `$RUN/img/*`: LRU-capped media cache (8 files, max 2 MiB each, magic-byte verified).
- `packages/<id>/`: installed package files (`manifest.json`, `metadata.json`, hooks, `payload/`); `DISABLED`, `QUARANTINED`, and `REBOOT_PENDING` (containing the boot ID) markers.
- `config/<id>.json`: typed JSON settings validated against `settings_schema` (`toggle`, `slider`, `select`), atomically replaced with rollback on failed `apply.sh`.
- `state/`: rescue flags only (`boot-count`, `overlay-disabled`, `tweaks-disabled`, `partition-error`, `rescue-available`). No `backups/`, `cache/`, or `.log` files are stored under `/opt/nactopus`.

`nactopus-pkg.sh` enforces `docs/PACKAGE_SPEC.md`: strict `^[a-z][a-z0-9_]{0,63}$` IDs, exact firmware match, hardware tag matching, refusal of `example: true` entries, archive SHA-256 + expanded size limit (`NACTOPUS_MAX_DOWNLOAD_BYTES`, `NACTOPUS_MAX_ARCHIVE_BYTES`, default 32 MiB) + path/link/duplicate/count checks, full embedded `manifest.json` vs catalog verification (including nonempty `name`, `author`, `description`), `payload_sha256` verification, and idempotent lifecycle hooks (`install.sh`, `enable.sh`, `apply.sh`, `disable.sh`, `uninstall.sh`).
