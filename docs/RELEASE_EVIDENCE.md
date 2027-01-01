# Release evidence and open gaps

Recorded for the dirty candidate working tree with `VERSION=0.1.0` and documented emulator target Wave 4 firmware `44.07.33.32`. This evidence update was performed on **2027-01-01 (UTC)**. **No commit**, push, tag, GitHub release, external publication, physical NAC access or physical-device session was performed. **No public release or manager-update URL is published yet.** The candidate release commit and reviewer sign-off are not recorded.

No new emulator run was started for this evidence update; it incorporates the two separately produced emulator reports named below and the later host-local verification. The surrounding checkout is a dirty working tree containing reviewed swarm fixes and existing contributor work, and it is not yet a clean or published release candidate.

## Evidence classes

| Class | What is recorded here | What it does not establish |
| --- | --- | --- |
| **Host-local** | Commands actually run on this macOS host against synthetic fixtures, isolated temporary roots and local fakes. | Target BusyBox/jq/curl/OpenSSL behavior, real publisher keys, public GitHub release behavior, target Qt, vehicle compatibility or physical installation. |
| **Emulator / fixture** | Two point-in-time 2027-01-01 Wave 4 `44.07.33.32` emulator reports covering the redesigned Add Source flow and broader install/enable/launch/update flows. Live default Discover and unsigned demo-source interactions are distinguished from local signed fixtures. | A final clean candidate build, physical NAC behavior, real publisher signing custody, a public manager release or completion of the unresolved findings below. |
| **Physical NAC / device** | **None.** No physical NAC was accessed and no stationary authorized target was tested. | No physical touch, boot, rescue, radio, storage, firmware or hardware result is claimed. Emulator and host-local results must not be promoted to device evidence. |
| **External release** | **None.** No GitHub draft/public release, official-pin check, real signing-key verification or release-owner approval was performed. Anonymous manager-manifest and latest-release API checks returned HTTP 404; no public artifact was available to download. | No published artifact, public manager-update URL or external release gate is verified by this document. |

## Host environment for the earlier local runs

| Component | Observed value |
| --- | --- |
| Host | macOS 27.2.1, build 26B131, arm64 |
| Python | 3.15.3 |
| Node.js | v26.15.1 |
| OpenSSL (host) | 4.1.1 (1 Dec 2026) |
| jq (host) | jq-1.7.1-apple |
| curl (host) | 8.7.1, LibreSSL 3.3.6 |
| bash | GNU bash 3.2.57(1)-release |
| Pillow | 13.0.0 |
| Repository | `main`, dirty working tree; no candidate commit recorded |

These are host tool versions only. They do not establish the target NAC toolchain (including its BusyBox, jq, curl or OpenSSL builds) or any vehicle behavior.

## Final host-local verification — 2027-01-01

All commands below were run on the dirty `0.1.0` working tree after the release fixes. Expected negative-test messages in suite output are not failures; exit status and summaries determine the recorded result.

| Command | Result | Evidence class / limitation |
| --- | --- | --- |
| `python3 tests/acceptance/test_local_acceptance.py` | **exit 0 — 17 passed, 0 failed, 0 gaps** | Host-local synthetic and documentation checks only; not emulator, device or public-release evidence. |
| `sh tests/acceptance/run_suites.sh` | **exit 0 — All mandatory host suites passed locally** | Host-local synthetic fixtures, disposable roots and local fakes only; not target-toolchain, emulator, device or public-release evidence. |
| `python3 tools/validate_directory.py` | **exit 0** — `sources-directory.json valid (1 sources)` | Host-local schema validation only; no directory URL was fetched by this command. |
| `sh -n daemon/*.sh system/*.sh` | **exit 0** | POSIX shell syntax only. |
| `git diff --check` | **exit 0** | Whitespace/conflict check only. |

### Individual suites in the final `run_suites.sh` run

| Suite | Result |
| --- | --- |
| `python3 tests/test_tools.py` | **PASS** — 45 tests, `OK` |
| `sh tests/test_daemon.sh` | **PASS** — 235 assertions passed |
| `bash tests/test_system.sh` | **PASS** — 184 passed, 0 failed |
| `node tests/test_ui.js` | **PASS** — 21 UI files checked |
| `python3 -m unittest discover -s tests -p 'test_*.py'` | **PASS** — 112 tests, `OK` |
| `sh tests/test_sources.sh` | **PASS** — `PASS=158 FAIL=0` |
| `sh tests/test_resolver.sh` | **PASS** — `ALL RESOLVER TESTS PASSED (59 assertions)` |
| `sh tests/test_ipc.sh` | **PASS** — `ALL IPC TESTS PASSED (90 assertions)` |

These suites cover only their local fixtures. Source and resolver suites use synthetic catalogs, disposable keys and fake fetchers; they do not verify a real publisher, public release or physical NAC. The daemon suite now covers the busy-state ordering race, canonical/out-of-range self-update versions, default reinstall refusal before download, legacy-guard refusal, signed allow-self-update download/swap/rollback, update-all ordering, daemon re-exec and zero staging leftovers.

## Release builder, self-update and desktop verification — 2027-01-01

These are host-local checks on the dirty 0.1.0 tree; they do not establish a public release or signed/notarized distribution.

- **Manager release builder:** default `requires_reinstall` output built twice byte-for-byte identically (37 allowed regular-file entries, SHA-256 `8eac5b5f08a5af8db762f25cb9d376d07572f814453957d93b45c5c3ed26d541`), with matching manifest SHA-256, instructions and `REINSTALL_REQUIRED.txt`. A separate live-checkout reproduction and the independent GPT-6.3 Astra run matched this archive byte-for-byte.
- **Explicit in-place self-update mode:** `--allow-self-update` output built twice with a disposable local RSA key and was byte-for-byte identical (36 UI/daemon/VERSION-only entries, SHA-256 `082688b2e4b53411226944734eebd3d10375c1d01ec097d680b2ba58239f2da4`); OpenSSL verified the detached signature. The independent run and live-checkout reproduction matched this archive byte-for-byte.
- **Hash reconciliation:** the earlier evidence values `4b6dc5b4db4cadc9b5a01b0a5e8cde9549f87bffce1dffb7214715a268b24f6d` and `6ea83667d4af032c1a69c90f3d618a157bf6572feb67e1cf0a3b49864a528c7f` came from an older payload and are superseded. Diffing the old and current archives found changes only in `daemon/nactopus-pkg.sh`, `daemon/nactopusd.sh`, `ui/README.md`, and generated `REINSTALL_REQUIRED.txt`; every current archived payload file matches the live checkout byte-for-byte. Independent artifacts and logs are under `/tmp/nac-independent.gz5g67`; its disposable private key was deleted. Manifest and detached-signature hashes depend on the test URL base and disposable key and are not production release identifiers.
- **Isolated daemon round-trip:** default mode refused before archive download and changed nothing; legacy manifest handling rejected the reinstall guard before any swap; signed explicit self-update upgraded `0.0.9` to `0.1.0`; sentinels in `system`, `pages`, `etc`, `packages`, `config` and `state` were unchanged; a tampered archive was rejected on SHA-256. The independent run repeated these checks with 9 targeted builder/integration tests and 235 daemon assertions passing. No live endpoint or GitHub release was created.
- **Desktop installer:** Rust suite 62 tests passed; helper/packaging suites 76 tests passed; release/daemon integration tests 9 passed. An ad-hoc signed arm64 macOS DMG was built and verified locally at `/tmp/nactopus-dmg-verify.dnuG5O/dist/macos/Nactopus-Installer-0.1.0-macOS-arm64.dmg` (SHA-256 `d06fb712ea855708021d3f9f6bb7060072223bfd2e650c4cbbdb2988588e7964`). It is **not Developer ID signed or notarized**. Linux and Windows packaging were fixture-tested only on macOS; no native Linux/Windows build or signing was run. Existing strict clippy style warnings remain.

## Emulator evidence incorporated on 2027-01-01

Both reports used RAM-only `snapshot=on` emulator sessions on the documented Wave 4 `44.07.33.32` target and reported `vehicle_tested=false`, `installable=false` and `installability_verified=false`. Both snapshots identified dirty working trees at HEAD `d78210b0bcb858d49e0f15a091aa9c5ed6eca292`; neither is a clean final release candidate. The broader UI report froze an earlier Add Source implementation (SHA-256 beginning `547fbeed`), while the redesign report froze the newer implementation (SHA-256 beginning `3376f96d`). Their UI observations must not be mixed or treated as evidence for a later unchecked tree.

### Add Source redesign report

Report: `/tmp/nac-nactopus-addsource-redesign/report.md` — one cold boot, slot 4.

- **Observed in the emulator:** entry **Check Source** and the secondary **Advanced** page opened and functioned; the real default Discover directory fetched; the live unsigned demo source showed **Not verified**, **Back** added nothing, and **Add Source Anyway** recorded `trusted_unsigned: true` while remaining `verified: false`; a disclosed local signed fixture showed **Verified publisher** and added through **Add Source**; a changed fixture key was rejected and the existing source/key remained intact.
- **UI label-fit finding:** the original run observed truncated entry **Advanced** / **Check Source** and Advanced **Check Source** labels (`Advan...`, `Check So...`, `Check Sour...`). The current dirty tree widens those buttons; a fresh emulator regression check is pending, so label fit is not yet recorded as passing.
- **Not established:** non-empty clipboard paste and the Advanced fixture-input path were not tested; the `Verification failed` / `Can't Add Source` branch was not reached through the current daemon error path. Transient UI poll lag and an initial stock rendering recovery were also recorded. No physical approval or hardware result is inferred.

### Full UI and feature report

Report: `/tmp/nac-nactopus-full-ui-test/report.md` — one cold boot, slot 5, using the earlier Add Source snapshot noted above.

- **Observed in the emulator:** default pages and live Discover were exercised; a disclosed local signed fixture covered source add and changed-key rejection; fixture package install, enable and rendered launch/return were exercised; update detection and installation reported 1.1.0 in on-disk, state, package-detail and My Apps metadata.
- **Stale post-update launch finding — host fix implemented, target confirmation pending:** after the fixture update, the installed payload, manifest, state, package detail and My Apps row were 1.1.0, but launching in the same long-lived UI process rendered cached 1.0.0 text. The earlier per-launch query only refreshed the main entrypoint. The current dirty tree instead loads leased, read-only, content-addressed RAM mirrors whose generation hashes every package file, so relative imports receive a new base URL after updates and identical content reuses the cache. Host launcher and package-engine regressions cover generation reuse/invalidation, real package updates, unsafe trees, lease cleanup and IPC; these do **not** prove target Qt cache behavior. Fresh emulator confirmation of the actual rendered old/new relative components, RAM budget and lease cleanup remains required before closing this finding.
- **Other limitations:** the live Demo Source sync timed out after the update; the live self-update endpoint returned 404, consistent with no public manager update being published; a stock Internet application abort and TCG/input/render lag occurred. Disable/uninstall/reconfigure/rollback, offline reboot, reinstall, rescue, real official signed release installation and other listed flows were not exercised. This report's older Add Source captures predate the redesign and are not evidence for the current touch flow.

## Current screenshot and fixture inventory

The README references exactly four current repository images. Acceptance checks their PNG metadata as **1920×720**; dimensions are file metadata only, not proof of the behavior depicted.

- `demo-store-default.png` — Store gallery image.
- `demo-sources-default.png` — Sources gallery image.
- `demo-discover-live.png` — Discover gallery image; the filename alone does not prove a network fetch.
- `demo-addsource-unsigned-preview.png` — Add Source gallery image; current flow behavior comes from the redesign report above, not from the filename.

Four additional repository demo images are not referenced by the README: `demo-addsource-input.png`, `demo-myapps-list.png`, `demo-install-plan.png` and `demo-app-rendered.png`. The install plan and rendered app are synthetic fixture evidence, not physical installation or hardware proof. The README no longer references the seven-image historical gallery or its obsolete provenance labels.

All gallery images are emulator/fixture evidence, not host-local test results or physical-device evidence. Simulated inputs, synthetic packages, local fixture keys and live-network observations must remain explicitly separated.

## Unverified evidence and open release blockers

Every item below remains unverified or incomplete and must not be presented as a passed release gate:

- **Physical NAC and target hardware:** no physical NAC access, stationary target run, touch/keyboard validation, cold boot, hardware rejection, rescue with daemon stopped, clean stock restoration or measured RAM/persistent-space budget was performed. The tested hardware matrix is missing. Vehicle compatibility is **not verified**.
- **Final emulator candidate validation:** the two reports are dirty, point-in-time snapshots, not a final clean candidate. Fresh emulator confirmation of the label-fit and stale-launch fixes is pending, and the post-update live-source timeout remains an observation. No final-candidate 30× launch/refresh run, one-hour soak, destructive interruption series or complete recovery matrix was recorded.
- **Linux and target tools:** Linux host runs and shell suites with the actual target BusyBox, jq, curl and OpenSSL were not run. Host tool versions are not target evidence.
- **Real signing and public sources:** emulator reports record a live default directory fetch and live unsigned demo-source interaction, plus disclosed local fixture signatures and fingerprint/change-key checks. They do not independently confirm an official key fingerprint, signing custodian or official pin. Local disposable-key signing and isolated self-update round-trips passed, but real publisher signing custody, public manager release assets and anonymous latest/tagged asset checks remain unverified; no public manager-update URL is published.
- **Publisher end-to-end and clean-room review:** no live GitHub draft/publication flow, independent clean-room walkthrough, dependency-provenance review or release-owner sign-off was performed for this update.
- **Release artifacts and recovery:** reproducible manager archives and an ad-hoc arm64 macOS DMG were built and verified locally, but there is no candidate commit/tag, no detached signed public release, no fresh distribution install, no post-publication verification, no native Windows/Linux package build or signing, no physical reinstall, and no verified backup restore or physical stock restoration. Publication remains blocked by the external and device gates above.

## Scope and separation rules

This evidence record is documentation only; it does not itself edit runtime code, UI code, tests, screenshot images or emulator outputs. The surrounding dirty working tree also contains the reviewed swarm fixes and existing contributor work. No commit, tag or push was created.

- Record host-local commands with their actual exit status, environment and fixture limitations.
- Record emulator captures separately with image/firmware version, candidate commit/build hash, commands, logs and explicit fixture or simulated-input labels when those artifacts exist.
- Record physical-device evidence separately for each claimed NAC Wave, firmware and hardware configuration; never infer it from host or emulator results.
- If a future public asset or official feed check mismatches, stop rollout, preserve evidence and use the verified recovery procedure in [OPERATIONS.md](OPERATIONS.md). Never claim vehicle compatibility from host-local or emulator/fixture results alone.
