# Operations: install, upgrade, recovery and removal

This operator guide covers Nactopus 0.1.0 on Wave 4 firmware `44.07.33.32`. Only host-local behavior has automated coverage in this checkout unless stated in [RELEASE_EVIDENCE.md](RELEASE_EVIDENCE.md). Confirm paths, permissions and boot ordering on target hardware before relying on them.

## Fresh install

Host prerequisites: Python 3.10+ (stdlib for SDK/acceptance; Pillow for the legacy Python tool suite), Git, `ssh`, and network access for dependencies/stock fetch. From the checkout:

```sh
python3 tools/fetch_deps.py        # optional pre-fetch on a host with internet
python3 tools/deploy.py setup --host 192.168.4.2 --reboot
```

`setup` verifies the stock Applications page checksum, fetches/verifies dependencies, generates pages and installs the full distribution. The default tile is **Applications › Nactopus** (`--tile tab`); `--tile connectivity` and `--tile vehicle` remain available. A fresh install refuses an existing `/opt/nactopus`; it never overwrites an installation in place.

The full distribution deploys `daemon/nactopusd.sh`, `daemon/nactopus-pkg.sh`, `daemon/sources.sh`, `daemon/resolve.jq`, `ui/`, `pages/`, `system/`, `etc/keys`, `etc/sources.json`, `etc/nactopus.conf`, `VERSION`, and optional dependencies/CA bundle. Never copy `repo/index.json` to NAND as a live feed; it contains display fixtures only. Before relying on signing, system probes target capabilities and rejects unsupported signature verification rather than silently downgrading.

## Reinstall and manager updates (0.1.0)

`check-self-update` checks the separate `nactopus-release.json` manager manifest, and `self-update` requests a direct manager update. **No public release or manager-update URL is published yet.** The configured default endpoint can therefore report no update or a download failure; that is not evidence of a published update or a verified release. Both commands fail closed: they require a readable provisioned pin (`etc/self-update.pub`, `etc/keys/nactopus.pub` or `etc/publisher.pub`) and a valid detached OpenSSL signature on the manifest, and refuse before the release archive is downloaded or any installation file changes when the pin is missing or the signature is bad/missing.

New manager builds default to `requires_reinstall: true` in `tools/build_release.py` (`--requires-reinstall` selects the policy explicitly). This failure-closed path returns `available: false` with reinstall instructions, and direct `self-update` refuses before downloading the release archive. The archive's root `REINSTALL_REQUIRED.txt` also makes legacy clients reject it during archive validation before any swap. The refusal leaves packages, sources, configuration, state, generated pages, overlay scripts and factory files untouched. `update_all` / **Update All** uses one approved package graph and does not queue a reinstall-required manager release; manager self-update remains a separate operation.

Only a release certified not to need page/overlay migration may be built with the explicit `--allow-self-update` opt-in. Its archive must use the strict allowlist: `VERSION`, `ui/**`, `daemon/nactopusd.sh`, `daemon/nactopus-pkg.sh`, `daemon/sources.sh`, `daemon/resolve.jq`, and optional `etc/ca-bundle.crt`, `bin/curl`, `bin/jq`. System files, pages, keys, configuration, packages, state and the reinstall guard are never in-place payload.

### Required reinstall procedure

1. Optionally back up `/opt/nactopus/packages`, `config`, `etc/sources.json`, `etc/keys`, `etc/nactopus.conf` and `state` to off-device storage as a precaution. An encrypted desktop backup is not yet a verified restore procedure.
2. From the 0.1.0 checkout run the explicit reinstall path:

   ```sh
   python3 tools/deploy.py install --reinstall --reboot
   # or when setup should also fetch/prepare stock and dependencies:
   python3 tools/deploy.py setup --reinstall --reboot
   ```

   For a directly uploaded bundle, run `system/install.sh --reinstall`. Reinstall performs a recoverable code swap and preserves `etc/sources.json`, `etc/keys`, `etc/nactopus.conf`, `packages`, `config` and `state`. Fresh install without `--reinstall` still refuses an existing destination.
3. Verify after reboot with `python3 tools/deploy.py status` and `python3 tools/deploy.py diag --lines 100`. Check that installed packages, sources, keys, settings and state survived.

Do not run `uninstall` as part of an upgrade: it removes `/opt/nactopus` entirely and there is no automatic migration or restore out of uninstall.

## Package operations and approval

- Mutations go through a plan preview: ordered steps with action, package, source, from/to versions and reason, plus reboot flag and warnings. Tokens are single-use, bound to inputs/state/pin/boot, expire after five minutes and are rechecked under the mutation lock. Drift returns `stale_plan`; unapproved extra changes return `confirmation_required`. On-device equivalents: `sh daemon/nactopus-pkg.sh plan OP [PKG [SOURCE]]` and `sh daemon/nactopus-pkg.sh apply-plan TOKEN` (or IPC `plan` / `apply_plan`); results appear under `state.json` `last_result`.
- Install/update stages and authenticates archives before hooks, checks space for staging/old files/configs, merges valid settings by key and requests approval before resetting removed/incompatible settings. Failures unwind completed steps in reverse, restore snapshots (including old settings), quarantine failed recovery/affected dependents and expose rescue steps.
- `update_all` / **Update All** uses one approved package graph and excludes reinstall-required manager releases. A manager update stays separate and replans after restart. Pending reboot state persists until the boot ID changes on a later boot.
- Cancel before commit is safe; serialized graph mutations never interleave.

## Recovery and safe mode

**Evidence boundary for the recorded host-local results below (2027-01-01).** These commands used synthetic files, disposable roots and stubs; those runs did not access an emulator, network target or physical NAC. The full-suite and separate fixture results are distinguished in [RELEASE_EVIDENCE.md](RELEASE_EVIDENCE.md), which also records separate point-in-time emulator reports and their open findings.

| Local command | Result and actual coverage |
| --- | --- |
| `bash tests/test_system.sh` | **184 passed, 0 failed**. Covers rescue thresholds, stubbed overlay unwind, reinstall preservation, injected swap/metadata failures, and a process-kill fixture followed by recovery on the next reinstall. |
| `sh tests/test_daemon.sh` | **235 assertions passed** in the final full-suite run after fixing the busy-state publication ordering. It covers canonical self-update versions, signed in-place update/swap/rollback/re-exec, reinstall refusal and update-all ordering, but does not interrupt a transaction with power loss. |
| `sh tests/test_resolver.sh` | **59 assertions passed**. Covers clean transaction rollback and safe mode after a manually seeded transaction marker; it is not a mid-transaction power-loss test. |
| `cargo test --locked --manifest-path desktop/Cargo.toml --lib backup::tests` | **4 passed**. Covers encrypted backup seal/reopen/entry-hash verification and rejection of wrong passphrases, tampering, unsafe paths and existing destinations using synthetic tar data. |
| `cargo test --locked --manifest-path desktop/Cargo.toml --test controller_tests` | **11 passed**. Covers controller fixtures including “outcome unknown” blocking automatic install/reboot retry; it does not establish an SSH or target recovery. |

### Preserve evidence before repair

Keep the NAC on stable power. Do not automatically retry an install or package mutation, reboot, reset rescue, or delete transaction/reinstall markers and their associated directories. On an authorized target, use an existing trusted SSH session with the expected pinned host identity and collect the read-only diagnostics below before attempting repair. Record the candidate build hash, firmware/hardware, boot ID, installed version, marker contents, package flags, mount ledger, logs and stock checksums. `diag` alone does not include every marker or the mount ledger.

The desktop installer's “Outcome unknown” state likewise requires reconnection to the same pinned target and read-only inspection, never an automatic resend. Its controller fixtures prove that UI policy only, not recovery of a target.

### Interrupted package mutations and quarantine

Before a package mutation, Nactopus writes `state/transaction-in-progress`; rollback snapshots are in RAM under `/tmp/nactopus`. A cleanly handled failure can restore package files, configuration and state in reverse order and remove the marker. If rollback itself fails, affected packages are quarantined and the failure marker is retained.

After power loss, the RAM snapshots are gone. The persistent marker contains transaction metadata, not a complete previous installation. `boot-init` then creates `state/tweaks-disabled`, refuses package activation and exits unsuccessfully; graph planning and the install/update/enable/disable/uninstall paths are also blocked. **The marker cannot by itself reconstruct the prior packages or settings.** This candidate has no verified automated repair/marker-clearing procedure. Do not delete the marker until a reviewed procedure for the exact candidate and target has established consistent package, configuration and state data. Reinstall preserves the existing data and markers, so it is not a repair for a corrupted transaction.

For a quarantined package with **no** outstanding transaction marker, the implemented recovery is to inspect the cause and explicitly disable or uninstall that package; successful disable clears quarantine and marks reboot as required. While the transaction marker exists, those package-lifecycle commands, including disable/uninstall, are refused rather than serving as a safe-mode repair; do not improvise a repair through settings edits.

### Interrupted reinstall

`system/install.sh --reinstall` preserves `etc/sources.json`, `etc/keys`, `etc/nactopus.conf`, `packages`, `config` and `state` in place. It stages replacement code and keeps old code, unit metadata and a journal under `/opt/nactopus/.nactopus-reinstall-*` until commit or recovery. On a handled error it attempts to restore the old code, units and etc changes.

If the installer is killed mid-swap, recovery occurs on the **next installer invocation**, not automatically at boot: that invocation attempts to restore the interrupted swap before validating and applying the requested reinstall. The local process-kill fixture verified this path and preservation of sentinel sources, packages, configuration and state. It did not test real power removal, target filesystems, read-only-root remounting or a vehicle boot. Preserve the journal and `.nactopus-reinstall-stage`, `.nactopus-reinstall-old` and `.nactopus-reinstall-meta` directories for that recovery; if restoration fails, the journal is retained and further manual recovery is required.

### Off-device backups are not yet a restore procedure

The desktop installer can create an encrypted off-device `nactopus-backup-v1` (`.nacback`) archive of only `etc/sources.json`, `etc/keys`, `etc/nactopus.conf`, `packages`, `config` and `state`. It uses Argon2id and XChaCha20-Poly1305, records entry hashes and a source-state digest, and reopens the archive before reporting success. The legacy on-device `backup`/`create_backup` commands intentionally refuse with `Backups disabled (minimal NAND).`

Local fixtures prove container creation and verification, not target restoration. No real target-derived backup or restore fixture is included, and this candidate implements **no backup-restore operation or reviewed end-to-end restore procedure**. Do not treat a “Backup verified” badge as proof that a NAC can be restored. Keep the archive and its passphrase secure and separate; the passphrase is not stored.

The archive is manager data, not a disk image: manager code, generated pages, the CA bundle, systemd units/links, overlay/mount state, stock files and desktop receipts are excluded. Only regular files and directories below the six managed paths are accepted; links and special files are rejected. Original ownership, permissions and timestamps are not preserved. Package hooks may also have changed files outside these paths, which the archive cannot undo. Any future restore must explicitly select a compatible archive, verify its passphrase and hashes, and follow a separately reviewed target-specific procedure; restore across identities is not supported.

### Boot rescue and overlay recovery

Boot rescue is independent of the daemon and self-update; `system/` and `state/` are not in the self-update allowlist. The thresholds are based on **unconfirmed boots**, not simply daemon start failures:

- The first and second unconfirmed boots only increment `boot-count`.
- On the third unconfirmed boot, rescue writes `state/overlay-disabled`.
- On the fourth, it also writes `state/tweaks-disabled`, suppressing managed package activation.

The watcher confirms a boot only after its uptime, HMI-runup and stable-process checks pass. Confirmation resets the counter but does not clear disable markers. `rescue reset` clears the counter, disable/crash markers and related rescue bookkeeping only after the cause has been inspected and resolved. It does **not** clear a transaction marker, reinstall journal or package quarantine, and it does not repair the underlying fault. It does not itself run package enable hooks, but normal boot processing can apply packages still marked enabled after `tweaks-disabled` is removed; never use reset as a generic cleanup.

Overlay removal rechecks checksums and unmounts in reverse manifest order. An unresolved mount preserves `/run/nactopus/mounts` for retry. The crash guard uncovers stock pages for a broken QML marker or process crash and latches overlay suppression on the second recorded crash. These behaviors have host-stub coverage, not physical HMI/mount proof.

### Emulator and physical evidence still missing

The README shows four current `demo-*.png` emulator captures with demo or fixture data; [RELEASE_EVIDENCE.md](RELEASE_EVIDENCE.md) inventories eight repository demo images and two separate point-in-time emulator reports. The install plan and rendered app use a synthetic test source and package. None of these images demonstrates safe mode, an interrupted transaction/reinstall, rescue with the daemon stopped, backup restoration, uninstall or stock restoration. A visible rescue status in a capture is not a rescue test, and the reported emulator runs do not close those recovery gates or provide physical measurements.

Before claiming recovery on hardware, record separate emulator and authorized stationary-vehicle evidence for each claimed configuration:

- Real interruption at package-transaction and reinstall swap/unit/remount boundaries, including failed rollback, subsequent boot, safe-mode behavior and next-invocation journal recovery.
- Rescue with the daemon absent, the third/fourth-boot thresholds, healthy-boot confirmation, clean shutdown versus crash handling, overlay unmount and unchanged stock checksums.
- A real target-to-off-device backup followed by reopen/decryption and a compatible restore once a reviewed restore procedure exists; do not substitute the synthetic container tests.
- Uninstall with real package hooks, mounts, units and root mount modes, followed by reboot and verification of clean stock restoration.
- Exact candidate/emulator/build hashes, target BusyBox/jq/curl/OpenSSL versions, redacted logs, boot time, RAM/free-space measurements and a clean-room run of the published recovery instructions. The tested physical hardware matrix is currently missing.

## Removal and clean stock restoration

```sh
python3 tools/deploy.py uninstall --reboot
```

Use removal only when you intend to delete all manager data and have preserved anything needed off-device. Resolve any outstanding transaction/reinstall state first; uninstall is not a verified safe-mode repair. It stops the five units, removes the overlay (aborting on unresolved mounts), disables enabled packages in dependency order (aborting on failure), removes unit files/activation links, reloads systemd, and then removes `/opt/nactopus`, `/tmp/nactopus` and `/run/nactopus`, including packages, configuration, sources/keys and state. There is no automatic migration or restore out of uninstall.

The host fixture verifies dependency-order disable, abort/preservation on an unresolved mount, and deletion with stubbed system tools. It does not prove physical stock restoration. After a successful target removal and reboot, verify stock checksums and the absence of Nactopus units, activation links and mounts; that physical check remains outstanding.

## Diagnostics and logs

```sh
python3 tools/deploy.py status --host 192.168.4.2
python3 tools/deploy.py rescue-status --host 192.168.4.2
python3 tools/deploy.py rescue-reset --host 192.168.4.2
python3 tools/deploy.py diag --lines 100 --host 192.168.4.2
python3 tools/deploy.py logs --lines 100 --host 192.168.4.2
```

`status`, `rescue-status`, `diag` and `logs` are read-only; `rescue-reset` mutates rescue state and must follow the inspection/resolution rules above. `diag` reports storage, version, volatile state, rescue status and unit logs. Inspect `state/transaction-in-progress`, `.nactopus-reinstall-journal` and `/run/nactopus/mounts` separately and read-only when present.

Normal runtime stores no persistent package-backup archives or log files under `/opt/nactopus`; staging and media caches live in RAM (`/tmp/nactopus`). A reinstall's journal/old/stage/metadata directories are temporary persistent recovery data until commit or recovery, and a desktop `.nacback` is a separate off-device archive—not an on-device backup or a restored installation.

## Target safety

- Only firmware `44.07.33.32` is documented here. Do not extrapolate host/emulator results to a vehicle configuration; record measured hardware, boot time, RAM and free-space budgets separately.
- Never modify factory files or stock page checksums. Never disable TLS verification, inject secrets into hooks/tests, or commit private keys.
- Signing authenticates a publisher and gives no isolation. Hooks run with system privileges.
