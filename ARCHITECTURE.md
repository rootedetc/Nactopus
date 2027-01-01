# Nactopus architecture

Architecture contracts for Wave 4 `44.07.33.32`. Confirm the paths, IPC permissions, launcher placement and boot ordering on each supported build before deployment. Only `44.07.33.32` is the documented firmware target; host tests and emulator screenshots never establish vehicle compatibility. See [docs/RELEASE_EVIDENCE.md](docs/RELEASE_EVIDENCE.md) for verified local evidence and open gaps.

```mermaid
flowchart TB
    HMI["Applications › Nactopus<br/>(default --tile tab; optional --tile connectivity | --tile vehicle)"]
    UI["ui/<br/>Qt Quick pages (Store, Installed, Sources, Settings, My Apps / AppHost)<br/>+ UpdatePromptDialog.qml + fault-isolated UpdateNotifier.qml"]
    IPC["/tmp/nactopus IPC (RAM tmpfs)<br/>validated requests, snapshots, last_result, plans, media cache"]
    DAEMON["daemon/<br/>nactopusd.sh poll loop + serialized worker + media worker (media.lock)<br/>sources.sh (normalize, fetch, verify, enrich) + resolve.jq (planner)"]
    HTTPS["HTTPS (bounded static curl)<br/>nactopus.json, legacy index.json, archives, nactopus-release.json"]
    NAND["/opt/nactopus (minimal persistent NAND)<br/>registry, config, keys, packages (no backups or logs)"]
    SYS["system/<br/>systemd units, bind mounts, independent rescue,<br/>recoverable --reinstall code swap"]
    TOOLS["tools/ (host & CI)<br/>nactopus.py SDK (strict YAML) + publish.py GitHub publisher<br/>+ build_release.py (manager release manifest)"]

    HMI --> UI
    UI <--> IPC
    IPC <--> DAEMON
    DAEMON <--> HTTPS
    DAEMON <--> NAND
    SYS --> NAND
    TOOLS -. builds & publishes .-> HTTPS
```

## Minimal storage use

To protect head-unit NAND endurance and free space, Nactopus keeps **no manual version rollback, no persistent backup snapshots (`/opt/nactopus/backups` removed), and no log files on NAND**.

- **Persistent on NAND (`/opt/nactopus`)**: `VERSION`, `system/`, `daemon/`, `ui/`, `pages/`, `etc/sources.json`, `etc/nactopus.conf`, `etc/ca-bundle.crt`, optional `etc/keys/*`, `bin/curl`, `bin/jq`, `firmware`, `wave`, `state/` (rescue markers only), `config/` (package settings JSON), and `packages/` (installed packages).
- **Volatile in RAM tmpfs (`/tmp/nactopus`)**: source caches (`/tmp/nactopus/cache/sources`), source sync status (`/tmp/nactopus/sources-status.json`), merged catalog (`/tmp/nactopus/cache/index.json`), staging (`/tmp/nactopus/stage/*`), temporary hook config copies, install queue and live progress (`queue.json`, `progress.json`), boot-check markers (`boot-update-checked`, `update-prompt-dismissed`), and LRU-capped on-demand screenshots/icons (`/tmp/nactopus/img/`, max 2 MB/file, cap 8 files).
- **Diagnostics & logs**: SSH-only via `python3 tools/deploy.py diag [--lines N]` and `python3 tools/deploy.py logs [--lines N]`.

## Menu integration

Follow the approach in nac-garage's `garage/car/run/garage.sh`. Generate the tile from the unit's own stock HMI page (`INTERNET_0006SkinLogic.qml`) after matching the firmware and stock file hashes. By default, **Applications › Nactopus** opens the app directly in a dedicated bottom tab (`--tile tab`). The embedded app hides its own Back button. Run `deploy.py inspect-stock <stock-dir>` to verify the stock UiKit `TabView` structure. Use `--tile connectivity` or `--tile vehicle` to add a launcher to an existing tab. Keep generated copies under `/opt`. Bind-mount only the expected pages before the host loads them. Verify each mounted hash and unwind partial mounts in reverse order. A changed or already overlaid page must leave the existing menu alone. Never overwrite factory QML.

On the overlaid Applications screen, a fault-isolated `ui/UpdateNotifier.qml` surfaces pending Store/package update alerts with `UpdatePromptDialog.qml` without risking the stock page if the notifier fails. For `--tile tab`, the generator derives the stock `TabView` id and appended tab index and calls `switchToTab(...)` so `TabView` activates the tab's loader instead of assigning `currentIndex` directly. Its Wave 4 `Tab` uses the binary-verified `UiKit 1.0` `Tab` properties directly (`name`, `unloadContentWhenHidden`, `showTabButton`, `asynchronousLoading: false`, `enableTransitions: false`, `contentUrl`) without nesting a second `Loader`.

## UI, async queue, and daemon

Garage's `Reader.qml` uses Qt XMLHttpRequest GET and PUT on local file URLs. For Nactopus, use a volatile mailbox under `/tmp/nactopus` with separate request and daemon-owned response files. Allow only the HMI account to submit requests. Poll while visible or waiting for a pending request. `/tmp/nactopus/broken` is intentionally pre-created empty and HMI-writable by the daemon and overlay so QML `XMLHttpRequest` `PUT` can write a broken marker when `Loader.Error` occurs, even when the daemon is down.

- **Non-blocking execution**: `nactopusd.sh` runs a non-blocking polling loop that delegates package/self-update jobs to a single serialized background worker child and remote image fetches to a separate non-blocking media worker (`media.lock`).
- **Quick IPC actions** accepted even while a job is running (ACKed via `last_ack_id`): `enqueue`, `update_all` (with `include_self: true` to run package updates first and `self_update` last), `queue_cancel`, `dismiss_update_prompt`, `fetch_media`, and `clear_media`.
- **Live progress & queue state**: `state.json` exposes `active_job` (`phase`, `percent`, `detail`), `queue`, and `update_prompt`, backed by `/tmp/nactopus/queue.json` and `/tmp/nactopus/progress.json`. The UI displays a live Job Progress Banner, per-card queued/progress indicators, and an **Update All (N)** button.
- **Safety rules**: Send one JSON request at a time, match replies by request ID / `last_ack_id`, and treat timeouts as unknown outcome until status is rechecked. Publish complete snapshots by atomic rename. Ignore incomplete writes, reject malformed or oversized input, and deduplicate request IDs. Accept only known actions and validated IDs/settings; resolve paths and hooks locally; QML cannot supply commands or arbitrary download URLs.

## First-release source, transaction and IPC contract

The top-level `state.json` fields remain compatible, including `last_request`. Add `last_result`: `null` or `{id, ok, code, message, data}`. For the full IPC request and response contract, see [daemon/README.md](daemon/README.md) as the single source of truth.

- Preview result data contains `preview_token,url,name,count,fingerprint,verified`. Plan data contains `plan_token,steps,requires_reboot,warnings`; each step has `action,pkg,source_id,from_version,to_version,reason` (null for absent versions). Operations are `install`, `update`, `update_all`, `enable`, `disable` and `uninstall`; `update_all` omits package and source. Existing mutation and enqueue paths use the same planner and refuse unapproved additional changes with `confirmation_required`; drift returns `stale_plan`. Never accept a client-supplied path or step list.
- Plan/apply tokens are opaque, single-use, bound to request inputs, source digest, pin, installed state and boot, expire after five minutes, and are rechecked under the mutation lock. The planner (`daemon/resolve.jq`) solves all roots together against installed manifests and one current candidate per source/ID, intersects constraints including reverse dependents, expands lockstep in both directions, rejects missing versions, cycles, cross-source ID collisions, implicit downgrades and conflicts, and checks manager floor, exact firmware and detected hardware tags. Unknown hardware fails restricted matches.
- Source rows include `stale,last_success,last_attempt,error_code,http_status` (UTC timestamps or null) and are enriched by `daemon/sources.sh` via `source_rows`. Installed rows add `launchable,entrypoint`.
- Staging authenticates every archive before hooks: full archive hash, embedded manifest parity, payload tree, space preflight, settings merge. Files, state, config and reboot flags are snapshotted in RAM; failures unwind in reverse, quarantine failed recovery and expose rescue steps. A minimal persistent in-progress marker triggers safe mode after power loss; startup refuses activation of an incomplete graph until verified repair or removal. Boot-ID tracking clears pending-reboot markers only on a new boot.

## Store browsing, media caching, and multi-source repos

Only refresh, download, and on-demand media fetches require networking. Nactopus ships with two built-in pre-installed sources (`etc/sources.json`): the main **Nactopus** source (`id: "nactopus"`, `https://github.com/rootedetc/Nactopus`), which is official and non-removable and delivers Nactopus self-updates directly on the NAC (its verified state is derived from the actual signed sync against the provisioned pin, not from configuration); and the **Nactopus Demo Source** (`id: "official"`, `https://github.com/rootedetc/nactopus-demo-source`), a pre-installed official demo/showcase repository (for example DOOM and system info) with no core framework dependencies that serves as an example for developers and can be disabled or removed. The `official` source keeps its existing raw URL `https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json` in this release. It supports user-added Cydia-style third-party sources and legacy `index.json` feeds (see [docs/SOURCES.md](docs/SOURCES.md), [docs/HOSTING_A_REPO.md](docs/HOSTING_A_REPO.md) and [docs/CREATING_PACKAGES.md](docs/CREATING_PACKAGES.md)). Each source has its own RAM cache (`/tmp/nactopus/cache/sources/<source_id>.json`) and optional pinned OpenSSL public key (`etc/keys/<source_id>.pub`). When a key is present, authenticate the catalog against it before trusting package hashes. Keep the last verified catalog on refresh failure (within the current boot) and mark it stale; stale data never feeds new installs or updates but offline management of installed packages keeps working. Never execute an example entry.

- **GitHub source inputs**: `owner/repo` and bare HTTPS GitHub repository URLs (optional trailing slash or `.git`) normalize to `https://github.com/OWNER/REPO/releases/latest/download/nactopus.json`. Validate exactly two safe GitHub path segments; reject credentials, query, fragments, encoded separators and traversal. Deduplicate GitHub identities case-insensitively. Preserve saved source IDs, explicit HTTPS JSON URLs, raw `index.json` feeds, existing GitHub shorthand behavior for stored records and v1 catalogs. Migrate stored shorthand with the old normalizer before enabling new input rules. Never guess a branch or silently fall back after failure.
- **Preview and pinning**: Preview shows canonical location, publisher, package count, fingerprint and signature status before saving. GitHub fetches sibling `publisher.pub` and `nactopus.json.sig`; explicit URLs use sibling `publisher.pub` and append `.sig`. Legacy feeds may use manual PEM provisioning. Compare fingerprints with an independent publisher channel before explicit approval; pin atomically under `etc/keys/SOURCE_ID.pub`. Verification comes from actual OpenSSL signature checks, never a remote flag. Unsigned or unpinned legacy feeds remain clearly labeled browse-only. Key changes require deliberate re-enrollment with independent verification; installed source bindings survive disable/removal/re-add, and IDs never transfer to another origin. Never fabricate keys or fingerprints in the repository; the official pin is provisioned by trusted installation.
- **Bounded fetching and errors**: use bounded static curl with CA validation, HTTPS-only redirects, timeouts and size limits. Report `invalid_input, offline, timeout, tls, not_found, rate_limited, http, too_large, invalid_catalog, unsigned, key_changed, bad_signature` separately with HTTP status when available, retry advice and sanitized detail. Honor `Retry-After`. Missing latest assets name `nactopus.json` and suggest checking the publisher release or entering an explicit catalog URL. Retry a mismatched latest catalog/signature pair once as a unit; never bypass verification.
- **Browsing**: In-memory search (`SearchKeyboardSheet.qml`), smart sorting (updates first → compatible installable → installed → incompatible/example), **Compatible Only** toggle, and **Grid/List** view switch.
- **Remote media**: To avoid relying on the NAC's old OpenSSL 1.0.2k and system roots, optional `icon_url` and `screenshots` (up to 4 `https://` URLs) are fetched on demand via the daemon's static `curl` (`fetch_media`) into `/tmp/nactopus/img/` with an LRU cap (max 2 MB/file, cap 8 files). Package download and expansion limits are 32 MiB each, with aggregate space preflight.

Installed packages remain bound to their originating `source_id` so third-party repositories cannot hijack official updates. Stage downloads in `/tmp/nactopus/stage/*`. Check the archive digest, safe extraction, manifest agreement, and available space before hooks run. Only installed manifests, icons, hooks, payloads (`packages/`), and validated settings (`config/`) persist on `/opt/nactopus`. On interrupted activation, quarantine the package until cleanup succeeds. Show pending reboot separately from effective state.

## Store and native My Apps

`ui/MyApps.qml` is the single shared model derived from installed rows, only listing enabled, compatible, healthy app packages with validated local entrypoints resolved from the installed root and ID (rejecting links and escapes). `ui/AppHost.qml` loads one local component from a leased, read-only, content-addressed RAM mirror, supplies read-only settings via a copy, and accepts a `closeRequested()` signal from the app. The daemon hashes every package file into the generation URL, so relative QML/JS imports also change cache keys after an update; identical content reuses the mirror/cache and all mirror writes stay in RAM. It unloads on back, disable, update, removal or error, restores native focus and shows useful empty/error states. The Store (`NactopusApp.qml`) embeds `MyApps.qml` with `property var snapshot` and `signal closeRequested()`; Launcher owns `MyApps.qml`, `AppHost.qml`, generated page integration and app lifecycle. There is no duplicate app registry. Arbitrary QML is trusted code; signing authenticates a publisher but provides no sandbox/isolation. My Apps is generated inside the native Applications experience beside Nactopus; preserve connectivity, vehicle and tab placements.

## Store self-update

Self-updates are driven by a dedicated release manifest (`nactopus-release.json`) configured via `NACTOPUS_SELF_UPDATE_URL` (default `https://github.com/rootedetc/Nactopus/releases/latest/download/nactopus-release.json`), with fail-closed OpenSSL signature verification: `check-self-update` and `self-update` require a readable provisioned pin (`etc/self-update.pub`, `etc/keys/nactopus.pub` or `etc/publisher.pub`) and a valid detached signature, refusing before archive download or any mutation otherwise. The built-in `nactopus` source is the non-removable main source that delivers these self-updates directly on the NAC; the `official` showcase source is separate and can be disabled or removed.

- **Strict archive allowlist for applicable updates**: `VERSION`, `ui/**`, `daemon/nactopusd.sh`, `daemon/nactopus-pkg.sh`, `daemon/sources.sh`, `daemon/resolve.jq`, and optional `etc/ca-bundle.crt`, `bin/curl`, `bin/jq`. Both helper files are included under the reviewed first-release amendment; keys, config, system, pages and state remain forbidden.
- **Explicit rejections**: `system/*` (keeps rescue independent), `pages/*`, `etc/sources.json`, `etc/keys/*`, `etc/nactopus.conf`, `packages/*`, `config/*`, `state/*`, and `REINSTALL_REQUIRED.txt` as an installable payload. Archive validation finishes before extraction or any swap.
- **Fail-closed reinstall metadata**: `requires_reinstall: true` requires a nonempty, single-line `reinstall_instructions` string. A check publishes the instructions and marks the release unavailable for in-place update; direct `self-update` fails before downloading the archive. Update All therefore cannot queue a partial UI/daemon update.
- **Fail-closed manager signature enforcement**: `check-self-update` and `self-update` require a readable provisioned pin (`etc/self-update.pub`, `etc/keys/nactopus.pub` or `etc/publisher.pub`) plus a valid detached OpenSSL signature on the release manifest; no pin or a bad/missing signature refuses before archive download or any mutation. Built-in source rows derive `verified`/`signature_status`/`install_allowed` from the recorded check and current pin, never from static configuration flags.
- **Legacy-client guard**: reinstall-required builder output includes a root `REINSTALL_REQUIRED.txt`. Older updaters ignore the new manifest fields but reject this entry with their existing allowlist before extraction or any swap. It is a refusal guard, never an installed file.
- **Full setup and `--reinstall`**: `tools/deploy.py install --reinstall` and `system/install.sh --reinstall` perform an explicit recoverable code swap while preserving `etc/sources.json`, `etc/keys`, `etc/nactopus.conf`, `packages`, `config` and `state`. A fresh install still refuses an existing destination. `tools/deploy.py` deploys `daemon/sources.sh`, `daemon/resolve.jq` and `etc/keys` with the rest of the full distribution.
- **Safe builder default**: `tools/build_release.py` defaults to `--requires-reinstall`. `--allow-self-update` is an explicit opt-in only for releases certified not to need generated-page or overlay migration.
- **RAM-only swap for allowed updates**: extraction, mid-swap rollback copies, and cleanup happen strictly in `/tmp/nactopus/stage/*` (zero old version kept on NAND). After committing the new files, the daemon re-execs `nactopusd.sh`.
- **Reproducible builds**: `python3 tools/build_release.py <out-dir> --url-base <https-url-base> [--version X.Y.Z] [--changelog "..."] [--requires-reinstall | --allow-self-update] [--include-deps] [--sign-key <pem>]`.

## Once-per-boot update check

Controlled by `NACTOPUS_BOOT_UPDATE_CHECK=1` and `NACTOPUS_BOOT_CHECK_DELAY=30` in `etc/nactopus.conf` and guarded by RAM marker `/tmp/nactopus/boot-update-checked`. If offline, the check retries without blocking user actions. When Store or package updates are available and not dismissed (`/tmp/nactopus/update-prompt-dismissed`), `state.json` publishes `update_prompt` and the UI presents the native `UpdatePromptDialog.qml` (**Update Now** / **Skip for Now**) both inside `NactopusApp.qml` and via the overlaid Applications screen's fault-isolated `ui/UpdateNotifier.qml`. A reinstall-required Store release is published with `available: false`, `requires_reinstall: true`, and explicit instructions/error text, so it does not create an Update Now prompt or an Update All self-update job.

## Boot and rescue

Model recovery on nac-garage's `garage/car/run/rescue.sh`. Keep the judge, watcher and persistent records outside the self-update allowlist (`system/*` and `state/*`).

1. Order the judge before overlay and package activation. Evaluate the previous boot once using a boot ID, health evidence and clean shutdown markers. Missing evidence is inconclusive. If the judge cannot run, skip activation.
2. Preceding unconfirmed boots `n` determine suppression: when `n >= 2` (3rd unconfirmed boot), write `state/overlay-disabled`; when `n >= 3` (4th unconfirmed boot), also write `state/tweaks-disabled` to suppress all Nactopus-managed package activation. Persist the decision before acting. Leave unrelated modifications alone.
3. Start the watcher independently of the UI. Require sustained HMI health before clearing the failure count. A daemon heartbeat alone cannot detect a black screen.
4. Keep suppression latched across healthy boots. Provide out-of-band status and explicit reset for service access. Never force a reboot or automatically re-enable packages.

## SDK and publisher pipeline

- **SDK (`tools/nactopus.py`, `tools/sdk/yaml_parser.py`)**: Python 3.10+ standard-library strict YAML subset (block maps/sequences, inline arrays/maps, explicit scalar types; ambiguous or unsupported constructs rejected, including duplicate keys, aliases, custom tags, unknown fields and implicit coercions). `init`, `validate`, `build` and `test` never execute publisher code during validation/build; `test` requires explicit disposable isolation support and uses synthetic config with no host/device access. Build writes deterministic `dist/ID-VERSION.tar.gz` plus `dist/ID-VERSION.json` containing the embedded manifest. Legacy tool CLIs and tests remain.
- **Publisher (`action.yml`, `tools/publish.py`)**: one reusable composite GitHub action pinned by full commit SHA, also runnable locally. Inputs: `packages` (JSON array of relative directories), `tag` (existing `v`-prefixed release version), `changelog` (relative Markdown file), `dry_run` (default true); outputs: `catalog_path`, `assets_dir`, `release_url` (empty for dry runs). Reads `GH_TOKEN` and `NACTOPUS_SIGNING_KEY_PEM` only from the protected release job environment; secrets never reach pull requests, hooks or publisher tests. Initial publication requires `initial_release: true` / `--initial-release` (false by default) when no prior release exists. Release-published mode attaches to an existing release without rewriting it; draft flow is the default. Catalog is `nactopus.json` v1, packages sorted by ID, manifest fields copied with `sha256` renamed `payload_sha256`, `example: false`, compressed digest in `sha256`, release download URL in `url`; `nactopus.json.sig`, `publisher.pub`, all archives and `SHA256SUMS` are released together. Manager `nactopus-release.json` stays separate.
- **Signing fingerprint**: SHA-256 of `openssl pkey -pubin -outform DER` output piped into SHA-256, lowercase hex, checking both command exit statuses. Signing authenticates a publisher and gives no isolation; hooks run with system privileges. Never commit private keys or fabricate fingerprints.

## Evidence boundaries

Host-local tests and static UI checks do not establish vehicle compatibility, target Qt behavior, RAM/disk budgets or boot behavior. Emulator and device evidence must stay separate and label simulated inputs explicitly. See [docs/RELEASE_EVIDENCE.md](docs/RELEASE_EVIDENCE.md) for the current evidence matrix and [tests/acceptance/README.md](tests/acceptance/README.md) for the local acceptance harness.

## Unverified Wave 2 observations to check on Wave 4

The following come from Wave 2 observations in `lloesche/nactwin` and are **not** verified Wave 4 facts; verify them on Wave 4 before relying on them:

- LUC boot cgroup throttling (`cpu:/luc` vs `cpu:/system` shares during boot).
- `usb+` outbound TCP `--connlimit-above 10` firewall rule and loopback DLT TCP `3490` rejection.
- EGLIBC 2.11 + `lld` `.ARM.exidx` linker caveat if native ARMv7 Rust/`lld` shared libraries are ever built.

Before vehicle trials, simulate interrupted installs, stale replies, mismatched page hashes, two and three failed starts, clean shutdown and recovery with the daemon absent. Review the final diff against the captured baseline for unrelated edits and reject publication if any required decision or measurement is missing.
