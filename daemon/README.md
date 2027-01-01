# Nactopus daemon

`nactopusd.sh` polls the Store request mailbox plus a separate serialized app-launch mailbox, following Garage's file bridge (`for_pages`). Install the daemon scripts, `sources.sh` and `resolve.jq` in `/opt/nactopus/daemon/` and run `nactopusd.sh` as root (or the account owning `/opt/nactopus`). All shell scripts are strictly POSIX `/bin/sh` (BusyBox 1.21.1) and `jq >= 1.5` compatible (no `jq --rawfile`). See [docs/PACKAGE_SPEC.md](../docs/PACKAGE_SPEC.md), [docs/SOURCES.md](../docs/SOURCES.md) and [tests/fixtures/first-release.json](../tests/fixtures/first-release.json) for the shared first-release vectors.

## Configuration (`etc/nactopus.conf`)

Both `nactopusd.sh` and `nactopus-pkg.sh` safely load `$ROOT/etc/nactopus.conf` for unset `NACTOPUS_*` variables using a `while IFS='=' read -r` parser (never `source`/`.` or `eval`). Only allowlisted keys (`NACTOPUS_INDEX_URL`, `NACTOPUS_SELF_UPDATE_URL`, `NACTOPUS_BOOT_UPDATE_CHECK`, `NACTOPUS_BOOT_CHECK_DELAY`, `NACTOPUS_WAVE`, `NACTOPUS_HARDWARE`, `NACTOPUS_HOOK_TIMEOUT`, `NACTOPUS_MAX_DOWNLOAD_BYTES`, `NACTOPUS_MAX_ARCHIVE_BYTES`, `NACTOPUS_LAUNCH_MAX_BYTES`, `NACTOPUS_LAUNCH_MAX_MIRRORS`, `NACTOPUS_LAUNCH_MAX_LEASES`, `NACTOPUS_LAUNCH_LEASE_TTL`, `NACTOPUS_FIRMWARE`) are accepted, and existing environment variables take precedence.

## IPC contract

- **Runtime directory**: `$RUN` (default `/tmp/nactopus`), mode `0755`. Internal lock/staging files stay private under `umask 077`.
- **Request mailbox**: `$RUN/req`, pre-created empty and owned by `stdOVIPuser:stdOVIP` (fallback `chmod 666` on hosts without `stdOVIPuser`), matching `InternetApplication` (`ovip-sys-conn-internet-app`). The QML UI writes UTF-8 JSON via `XMLHttpRequest PUT`. Requests larger than **16 KiB (16384 bytes)** are rejected before parsing. Duplicate consecutive request `id`s are deduplicated without re-executing the action. If `$RUN/req` contains incomplete JSON on a poll tick, the daemon waits one tick before discarding it.
- **Broken marker**: `$RUN/broken`, intentionally pre-created empty and writable alongside `$RUN/req` (`stdOVIPuser:stdOVIP` or `0666`) so QML `XMLHttpRequest` `PUT` can write a broken marker when `Loader.Error` occurs, even with the daemon down.
- **App-launch mailbox**: `$RUN/launch-req` is a separate serialized channel for `prepare_launch`, `heartbeat_launch` and `release_launch`. Results are matched by opaque lease token under `$RUN/launch-results/` and do not overwrite the Store's `last_result`. Preparation revalidates the installed tree, then publishes a read-only content-generation mirror under `$RUN/launch/`; leases and mirrors are RAM-only and bounded by the launch configuration above.
- **State snapshot**: `$RUN/state.json`, atomically renamed from `$RUN/state.json.new` (explicitly `chmod 644` before `mv -f`). Published immediately on daemon startup (after `boot-init`), before an action starts (with `busy: true` and `busy_pkg` set), after the action completes (`busy: false`), and periodically every five idle ticks so rescue `boot_count` updates surface automatically.
The daemon rejects symlinks at `$RUN`, both request mailboxes, and the launch mirror/lease/result directories. When the NAC account exists, both mailboxes require successful ownership assignment and mode `0660`. The daemon copies at most 16,385 bytes to a private file, validates exactly one JSON object within the size limit, and dispatches only that copy. An incomplete write gets one more poll.

The worker claims `worker.lock/pid` by linking a prepared PID file. A missing PID can be claimed only once. A live PID or invalid PID prevents startup. Recovery of a dead PID uses an exclusive reclaim directory and rechecks the owner before replacement. Shutdown removes the lock only if its PID still matches.

### Request JSON schema

```json
{
  "id": "r-1700000000",
  "action": "sync|status|install|update|uninstall|enable|disable|apply|set_config|create_backup|source_preview|source_add|source_remove|source_enable|source_disable|plan|apply_plan",
  "package": "pkg_id",
  "pkg": "pkg_id",
  "source_id": "official",
  "url": "https://github.com/user/repo",
  "preview_token": "opaque",
  "fingerprint": "64hex",
  "operation": "install|update|update_all|enable|disable|uninstall",
  "plan_token": "opaque",
  "values": { "key": true }
}
```

- `sync`, `status`, `create_backup`: no `package` required (`sync` refreshes all enabled sources).
- `install`: requires `package` and accepts optional `source_id`; legacy mutation paths are planned through the same planner. Existing request fields and actions stay compatible.
- `update`, `uninstall`, `enable`, `disable`, `apply`: require `package` (`update` is strictly bound to the installed package's originating `source_id`).
- `set_config`: requires `package` and typed JSON `values` object (or legacy single `key` + typed JSON `value`).
- `source_preview`: requires `url`. Returns data `{preview_token,url,name,count,fingerprint,verified}`. Accepts `owner/repo` and bare HTTPS GitHub repository URLs, normalizing to `https://github.com/OWNER/REPO/releases/latest/download/nactopus.json`; explicit HTTPS JSON URLs and legacy raw feeds are preserved. Previews are invalidated on catalog or pin change.
- `source_add`: with `url`, `preview_token` and `fingerprint` performs the approved preview confirmation (mapped to the helper's `source-confirm`, pinning atomically to `etc/keys/SOURCE_ID.pub`); legacy `source_add` with just `url` (and optional `name`) remains accepted for compatibility. Never accepts a client-supplied path.
- `source_remove`, `source_enable`, `source_disable`: require `id` (the built-in `nactopus` source cannot be removed; the built-in `official` showcase source can be disabled or removed; installed source bindings survive disable/removal/re-add).
- `plan`: requires `operation` (`install|update|update_all|enable|disable|uninstall`) and `pkg`/`source_id` where applicable; omit `pkg` and `source_id` for `update_all`. Returns data `{plan_token,steps,requires_reboot,warnings}` where each step has `action,pkg,source_id,from_version,to_version,reason` (null for absent versions). Never accepts a client-supplied path or step list.
- `apply_plan`: requires `plan_token`. Tokens are opaque, single-use, bound to request inputs, source digest, pin, installed state and boot, expire after five minutes, and are rechecked under the mutation lock. Drift returns `stale_plan`; unapproved additional changes return `confirmation_required`.

Results for these actions are exposed under `state.json` `last_result` with `{id, ok, code, message, data}` (or `null` before any result). The top-level `last_request` shape is unchanged.

### State snapshot schema (`state.json`)

```json
{
  "online": true,
  "daemon_alive": true,
  "heartbeat_ts": 1798502400,
  "nactopus_version": "0.1.0",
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
  "self_update": { "current_version": "0.1.0", "available": false, "version": "", "changelog": "", "requires_reboot": false, "checked": false, "applied_version": "", "error": "" },
  "update_prompt": { "pending": false, "dismissed": false, "checked_this_boot": false, "self_update": { "available": false, "version": "", "changelog": "" }, "package_updates": [], "total_count": 0 },
  "media_cache": {},
  "last_ack_id": "",
  "busy": false,
  "busy_pkg": "",
  "last_status": "Ready.",
  "last_request": { "id": "", "action": "", "ok": true, "error": "" },
  "last_result": null
}
```

`catalog` and `installed` entries are enriched with `installed`, `enabled`, `reboot_needed`, `update_available`, and `settings_values`. Installed rows also include `launchable` and `entrypoint` (empty/absent for legacy packages without a valid entrypoint, so they have no launcher tile). Source rows include `stale`, `last_success`, `last_attempt` (UTC timestamps or null), `error_code` and `http_status`; `sources.sh` owns row enrichment via `source_rows` returning a JSON array on stdout, and the transactions layer includes that result in the snapshot. For installed packages with a readable `payload/*.png` icon, `icon` is rewritten to `file://$ROOT/packages/<id>/<icon>` and `payload/` is made world-readable (`chmod -R a+rX`).

Each publication carries integer epoch seconds in `heartbeat_ts`. Check its age for liveness. A failed snapshot leaves the previous state intact. `rescue.backup_available` indicates a backup directory exists independently of rescue installation. Both package lists include `quarantined`, `compatible`, and `compat_reason`. The reason is empty when compatible and describes quarantine, firmware, hardware, or package conflicts otherwise.

## Sources helper, planner and CLI

First-release ownership splits the helper responsibilities:

- **Sources (`sources.sh`)** owns URL normalization, fetching, signature/pin verification, cache replacement, `source_rows` enrichment, and sourced CLI handlers `source_preview URL` and `source_confirm URL TOKEN FINGERPRINT`. It overrides the old `normalize_source_url` / `sync_one_source` helpers by being sourced immediately before main dispatch. It reports `invalid_input, offline, timeout, tls, not_found, rate_limited, http, too_large, invalid_catalog, unsigned, key_changed, bad_signature` separately with HTTP status when available, retry advice and sanitized detail. Honor `Retry-After`. A missing latest asset names `nactopus.json` and suggests checking the publisher release or entering an explicit catalog URL; a mismatched latest catalog/signature pair is retried once as a unit. Never bypass verification. Stored GitHub shorthand is migrated using the old normalizer before new input rules apply; no branch guessing or silent fallback.
- **Transactions** own `resolve.jq`, dependency planning, tokens, staging, rollback, quarantine and safe mode. Planning solves all roots together against installed manifests and one current candidate per source/ID: prefer satisfying installed dependencies then the current candidate, intersect all constraints including reverse dependents, backtrack deterministically by ID, reject missing versions, cycles with path, cross-source ID collisions, implicit downgrades and either-direction conflicts, expand lockstep updates in both directions, check manager floor, exact firmware and detected hardware tags (unknown hardware fails restricted matches), and return blocking ID, required/available versions and remedy. Keep manager update separate and replan after restart.
- **IPC (`nactopusd.sh`)** maps request shapes to these commands, includes `source_rows` in snapshots, supervises the serialized worker and media worker, publishes snapshots atomically and enforces request validation/deduplication. Never accept a client-supplied path or step list.

CLI verbs provided by `nactopus-pkg.sh` (compatible with legacy verbs):

```sh
sh daemon/nactopus-pkg.sh source-preview URL
sh daemon/nactopus-pkg.sh source-add URL [name]
sh daemon/nactopus-pkg.sh source-confirm URL TOKEN FINGERPRINT
sh daemon/nactopus-pkg.sh plan OP [PKG [SOURCE]]
sh daemon/nactopus-pkg.sh apply-plan TOKEN
```

Staging authenticates every archive before hooks run: verify full archive hash, embedded manifest parity, payload tree, space for staging/old files/configs, and merge defaults with valid existing values by key. Show removed or incompatible settings and require approval before reset. Reject unknown submitted keys.

## Boot lifecycle, recovery & Hook timeout

The engine checks `NACTOPUS_BOOT_ID_FILE`, then `/run/nactopus/boot-id` for the default root only, then `$ROOT/run/nactopus/boot-id`, `$RUN/boot-id`, `/proc/sys/kernel/random/boot_id`, and `NACTOPUS_BOOT_ID`. Empty values are skipped. A reboot-required enable, update, active settings change, or disable records this ID or `pending`. Only a different known ID clears a recorded boot ID. Test boot-ID reboot tracking, hook timeouts including children, manager failure and independent rescue with the daemon absent.

Startup runs eligible hooks under `boot-applying` and renames it to `boot-applied` after the loop. Disabled, incomplete and quarantined packages are skipped. A failing package is quarantined and startup continues. Check `last_status` for boot errors. Successful explicit disable clears quarantine. Uninstall also permits recovery.

First-release mutations write a minimal persistent in-progress marker before mutation. Snapshot files, state, config and reboot flags in RAM; on failure unwind completed steps in reverse, restore snapshots and reapply old settings, quarantine failed recovery and affected dependents, expose the cause and rescue steps. After power loss RAM rollback is unavailable: startup guards against activation of an incomplete graph, enters safe mode and requires verified repair or removal. Clear the marker only after consistent state. No persistent backup archives or logs are written to NAND.

- **Hook timeout**: `run_hook` enforces `NACTOPUS_HOOK_TIMEOUT` (default `60`s) using a pure-POSIX watchdog loop (`SIGTERM`, then `SIGKILL`, exit `124`), avoiding BusyBox 1.21.1 vs GNU `timeout` flag incompatibilities.

Hooks receive a temporary mode `0444` copy in `NACTOPUS_CONFIG`. This protects against accidental edits. Hooks still run with daemon/system privileges; signing provides authentication but no isolation. The watchdog uses a process group with `setsid` when available and otherwise enumerates descendants with `ps`.

Install and update stage `DISABLED` and `INSTALLING` before publication, using RAM tmpfs under `$RUN/stage/`. Successful installation clears `INSTALLING`. Updates validate existing values against the new schema, merging valid existing values by key and falling back to defaults for incompatible values after approval. In-RAM rollback directories (`$RUN/stage/update-prev-<id>-<pid>`) are removed immediately on both success and failure so zero persistent backups or logs remain on NAND. Legacy `backup`/`create_backup` returns an error (`Backups disabled (minimal NAND).`).

## Tooling & Wave 4 BusyBox / OpenSSL 1.0.2k / HTTPS requirements

- **Wave 4 shell compatibility**: avoid `command -v` on the supported NAC shell (`command: not found`); scripts must use a POSIX `$PATH` walk helper (such as `find_cmd`) or explicit executable paths. This is a firmware-build limitation, not universal BusyBox 1.21.1 behavior—the ash `command` builtin is configurable.
- **Wave 4 utility compatibility**: BusyBox applet availability and flags are build-specific. Verify the required forms of `head -c`, `hexdump -ve '1/1 "%02x"'`, `od -An`, `ps -o pid,ppid`, `ps -A -o pid,ppid`, and `stat` on the actual firmware rather than assuming GNU behavior or generalizing one target's results. Host tests do not establish NAC applet support.
- `bin/jq`: `tools/fetch_deps.py` pins static ARMv7 `jq-1.7.1` (`jq >= 1.5` syntax compatible) and rejects binaries containing the glibc `cannot get entropy for arc4random` dependency. Do not substitute a build that requires entropy unavailable on the NAC kernel.
- `bin/curl` and `etc/ca-bundle.crt`: **required for modern HTTPS (e.g. GitHub) on NAC**. Do not rely on the target's old OpenSSL 1.0.2k, system `curl`, or system roots. Bundle the static ARMv7 `curl` downloaded by `tools/fetch_deps.py` and a current CA bundle at `/opt/nactopus/bin/curl` and `/opt/nactopus/etc/ca-bundle.crt`. The fetcher's curl URL tracks `latest`, so verify the actual downloaded version rather than assuming a fixed release. System `curl` is only a fallback for host testing. Certificate verification is never disabled.

If `$ROOT/etc/keys/<source_id>.pub` (or legacy `$ROOT/etc/publisher.pub`) contains a readable PEM public key, sync requires a detached binary SHA-256 signature at that source's URL plus `.sig`. For GitHub `nactopus.json` sources the sibling files are `nactopus.json.sig` and `publisher.pub`; for explicit catalog URLs the signature is appended as `.sig` and the public key is the sibling `publisher.pub` (or a manually provisioned pin for legacy feeds). OpenSSL verifies the downloaded bytes before cache replacement. Missing or invalid signatures fail sync for that source; signature verification is derived from actual OpenSSL checks, never a remote flag. Unsigned or unpinned legacy feeds stay browse-only. Key changes require deliberate re-enrollment with independent verification. Without a key, HTTPS and archive SHA-256 checks remain in effect for browse-only feeds. Download and expanded archive limits default to 32 MiB each. The live source preview and row enrichment contract is documented in [docs/SOURCES.md](../docs/SOURCES.md).

Manager self-update fails closed: `check-self-update` and `self-update` require a readable provisioned pin (`etc/self-update.pub`, `etc/keys/nactopus.pub` or `etc/publisher.pub`) and a valid detached OpenSSL signature on the release manifest; with no pin or a bad/missing signature they refuse before the release archive is downloaded or any installation file is mutated. The built-in `nactopus` source row derives `verified`, `signature_verified`, `signature_status` and `install_allowed` from that recorded check and the current pin: a successful no-pin HTTPS fetch stays `synced` for display but is never `verified` or `install_allowed`, and seed/migration configuration carries no static `verified: true` hint.

## Layout & `PACKAGE_SPEC.md` compliance

- `VERSION`: installed Nactopus Store version string (fallback `0.0.0` if missing).
- `etc/nactopus.conf`: default configuration (`NACTOPUS_INDEX_URL`, `NACTOPUS_SELF_UPDATE_URL`, `NACTOPUS_BOOT_UPDATE_CHECK`, `NACTOPUS_BOOT_CHECK_DELAY`, `NACTOPUS_WAVE`, `NACTOPUS_HOOK_TIMEOUT`).
- `etc/sources.json`: configured repository sources with two built-in pre-installed defaults: **Nactopus** (`id: "nactopus"`, `https://github.com/rootedetc/Nactopus`) is the official, non-removable main source delivering Nactopus self-updates directly on the NAC (its `verified` state is derived from the actual signed sync, not from configuration); **Nactopus Demo Source** (`id: "official"`, `https://github.com/rootedetc/nactopus-demo-source`, keeping its raw catalog URL `https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json`) is the official demo/showcase repository (for example DOOM and system info) with no core framework dependencies, serves as a source-building example, and can be disabled or removed. User-added third-party sources are appended here. Source identity is separate from manager trust; third-party/unpinned feeds are never derived as verified from a static flag.
- `etc/keys/<source_id>.pub` / `etc/self-update.pub`: PEM public keys for OpenSSL signature verification. Catalog-source pins are optional (unsigned feeds stay browse-only); the manager self-update pin (`etc/self-update.pub`, `etc/keys/nactopus.pub` or `etc/publisher.pub`) is required for `check-self-update`/`self-update`. The official pin is shipped by trusted installation; no key or fingerprint is fabricated in this repository.
- `firmware`, `wave`, `hardware`: device identifiers provisioned by integration (`NACTOPUS_FIRMWARE`, `NACTOPUS_WAVE`, `NACTOPUS_HARDWARE` override for testing).
- `$RUN/cache/sources/<source_id>.json` and `$RUN/cache/index.json` (in RAM tmpfs `/tmp/nactopus`): downloaded catalogs and merged cache; `$RUN/stage/*`: temporary install/update/self-update staging; `$RUN/img/*`: LRU-capped media cache (8 files, max 2 MiB each, magic-byte verified). Cache replacement is atomic per source; last good data stays visibly stale on failure, stale data is excluded from new installs/updates, and empty cache after reboot is shown as such.
- `packages/<id>/`: installed package files (`manifest.json`, `metadata.json`, hooks, `payload/`); `DISABLED`, `QUARANTINED`, and `REBOOT_PENDING` (containing the boot ID) markers. Legacy packages without `entrypoint` remain manageable without a launcher tile.
- `config/<id>.json`: typed JSON settings validated against `settings_schema` (`toggle`, `slider`, `select`), atomically replaced with rollback on failed `apply.sh`.
- `state/`: rescue flags only (`boot-count`, `overlay-disabled`, `tweaks-disabled`, `partition-error`, `rescue-available`) plus the minimal transaction in-progress marker. No `backups/`, `cache/`, or `.log` files are stored under `/opt/nactopus`.

`nactopus-pkg.sh` enforces `docs/PACKAGE_SPEC.md`: strict `^[a-z][a-z0-9_]{0,63}$` IDs, three-component numeric versions with canonical decimals, dependency constraints and lockstep validation, exact firmware match, hardware tag matching, refusal of `example: true` entries, archive SHA-256 + expanded size limit (`NACTOPUS_MAX_DOWNLOAD_BYTES`, `NACTOPUS_MAX_ARCHIVE_BYTES`, default 32 MiB) + path/link/special-file/duplicate/count/undeclared-member checks, full embedded `manifest.json` vs catalog verification (including nonempty `name`, `author`, `description`), `payload_sha256` verification, and idempotent lifecycle hooks (`install.sh`, `enable.sh`, `apply.sh`, `disable.sh`, `uninstall.sh`).
