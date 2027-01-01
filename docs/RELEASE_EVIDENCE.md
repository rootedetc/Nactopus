# Release evidence and open gaps

Recorded for `VERSION=0.1.0` and documented emulator target Wave 4 firmware `44.07.33.32`. Tag `v0.1.0` exists at `c13f143`, and the current repository `HEAD` is `1664b12`. This evidence log was last updated on **2027-01-01 (UTC)**. **No public release or manager-update URL is published yet.**

## Evidence boundary

Every section below falls into exactly one class. Do not promote evidence from one class into another.

| Class | Recorded here | Does not establish |
| --- | --- | --- |
| **Host-local** | macOS runs against synthetic fixtures, disposable roots and local fakes. | Target BusyBox/jq/curl/OpenSSL, real publisher keys, public GitHub releases, target Qt or physical installation. |
| **Emulator / fixture** | Two point-in-time Wave 4 `44.07.33.32` emulator reports (`snapshot=on`, RAM-only) plus current README screenshots. | Clean final candidate build, physical NAC behavior, signing custody or public release. |
| **Physical NAC / device** | **None.** No physical NAC was accessed. | Touch, boot, rescue, radio, storage, firmware or vehicle compatibility. |
| **External release** | **None.** Anonymous manager-manifest and latest-release API checks returned HTTP 404. | Published artifact, official pin, signing custody or external release gate. |

## Open release blockers

- [ ] **Physical NAC validation:** No stationary target run, touch/keyboard check, cold boot, hardware rejection, rescue with daemon stopped, clean stock restoration or measured RAM/persistent-space budget. Tested hardware matrix is missing.
- [ ] **Final emulator candidate run:** Re-verify Add Source label-fit and post-update RAM-mirror launch fixes on a clean candidate; complete 30× launch/refresh, one-hour soak, destructive interruption series and full recovery matrix.
- [ ] **Linux and target toolchain:** Run host suites on Linux and shell suites with actual target BusyBox, jq, curl and OpenSSL.
- [ ] **Real signing and public sources:** Confirm official key fingerprint, signing custodian and official pin; publish signed manager release assets and verify anonymously.
- [ ] **Publisher end-to-end and review:** Complete live GitHub draft/publication flow, clean-room walkthrough, dependency-provenance review and release-owner sign-off.
- [ ] **Native desktop artifacts:** Build and sign Windows and Linux packages natively; Developer ID sign and notarize `Nactopus Installer.app` / DMG (current arm64 DMG is ad-hoc signed only).

---

## Historical point-in-time run logs

### Host environment (macOS)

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
| Repository | Tag `v0.1.0` at `c13f143`; current `HEAD` at `1664b12` |

### Host-local verification — 2027-01-01

| Command | Result |
| --- | --- |
| `python3 tests/acceptance/test_local_acceptance.py` | **exit 0 — 17 passed, 0 failed, 0 gaps** |
| `sh tests/acceptance/run_suites.sh` | **exit 0 — All mandatory host suites passed locally** |
| `python3 tools/validate_directory.py` | **exit 0** — `sources-directory.json valid (1 sources)` |
| `sh -n daemon/*.sh system/*.sh` | **exit 0** |
| `git diff --check` | **exit 0** |

Individual suites in `run_suites.sh`:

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

The daemon suite covers busy-state ordering race, canonical/out-of-range self-update versions, default reinstall refusal before download, legacy-guard refusal, signed allow-self-update download/swap/rollback, update-all ordering, daemon re-exec and zero staging leftovers.

### Release builder, self-update and desktop verification — 2027-01-01

- **Manager release archive:** Previously recorded default-mode hash `8eac5b5f08a5af8db762f25cb9d376d07572f814453957d93b45c5c3ed26d541` is **superseded**. The current local build `dist/manager-v0.1.0.vwprMFHZ/nactopus-update-0.1.0.tar.gz` has SHA-256 `49e981cb29c067e10f48bd6947bb86f1749d441b5` (note: payload files changed after that build).
- **Explicit in-place self-update mode:** `--allow-self-update` output built twice with a disposable local RSA key and was byte-for-byte identical (36 UI/daemon/VERSION-only entries, SHA-256 `082688b2e4b53411226944734eebd3d10375c1d01ec097d680b2ba58239f2da4`); OpenSSL verified the detached signature. Manifest and detached-signature hashes depend on the test URL base and disposable key.
- **Isolated daemon round-trip:** Default mode refused before archive download and changed nothing; legacy manifest handling rejected the reinstall guard before any swap; signed explicit self-update upgraded `0.0.9` to `0.1.0`; sentinels in `system`, `pages`, `etc`, `packages`, `config` and `state` were unchanged; a tampered archive was rejected on SHA-256.
- **Desktop installer:** Rust suite 62 tests passed; helper/packaging suites 76 tests passed; release/daemon integration tests 9 passed. An ad-hoc signed arm64 macOS DMG was built and verified locally at `/tmp/nactopus-dmg-verify.dnuG5O/dist/macos/Nactopus-Installer-0.1.0-macOS-arm64.dmg` (unretained local scratch path; SHA-256 `d06fb712ea855708021d3f9f6bb7060072223bfd2e650c4cbbdb2988588e7964`). It is **not Developer ID signed or notarized**. Linux and Windows packaging were fixture-tested only on macOS.

### Emulator reports — 2027-01-01

Both reports used RAM-only `snapshot=on` emulator sessions on Wave 4 `44.07.33.32` with `vehicle_tested=false`, `installable=false` and `installability_verified=false`, against dirty working trees at `d78210b0bcb858d49e0f15a091aa9c5ed6eca292`.

#### Add Source redesign report

Source: `/tmp/nac-nactopus-addsource-redesign/report.md` *(unretained local scratch log)* — cold boot, slot 4.

- **Observed:** Entry **Check Source** and **Advanced** opened and functioned; real default Discover directory fetched; live unsigned demo source showed **Not verified**, **Back** added nothing, and **Add Source Anyway** recorded `trusted_unsigned: true` (`verified: false`); disclosed local signed fixture showed **Verified publisher** and added through **Add Source**; changed fixture key was rejected.
- **Open finding — label fit:** Truncated `Advan...`, `Check So...`, `Check Sour...` observed. Buttons were widened afterwards; fresh emulator regression check is pending.
- **Not established:** Non-empty clipboard paste, Advanced fixture-input path, and the `Verification failed` / `Can't Add Source` branch.

#### Full UI and feature report

Source: `/tmp/nac-nactopus-full-ui-test/report.md` *(unretained local scratch log)* — cold boot, slot 5 (earlier Add Source snapshot).

- **Observed:** Default pages and live Discover exercised; disclosed local signed fixture covered source add and changed-key rejection; fixture package install, enable and rendered launch/return exercised; update detection and installation reported `1.1.0` in on-disk, state, package-detail and My Apps metadata.
- **Open finding — stale post-update launch:** After the fixture update, launching in the same long-lived UI process rendered cached `1.0.0` text. Leased, read-only, content-addressed RAM mirrors (hashing every package file) were added in response and pass host tests; fresh target Qt confirmation is still pending.
- **Other observations:** Post-update Demo Source sync timed out; self-update endpoint returned 404 (no public manager update published); stock Internet app abort and TCG/input/render lag occurred.

## Screenshot inventory

The README references 8 active screenshots in `docs/screenshots/`:

| File | Scope |
| --- | --- |
| `demo-store-default.png` | Store gallery image |
| `demo-sources-default.png` | Sources gallery image |
| `demo-discover-live.png` | Discover gallery image |
| `demo-addsource-unsigned-preview.png` | Add Source unsigned preview |
| `installer-welcome.png` | Desktop installer Welcome screen |
| `installer-prepare.png` | Desktop installer Step 1 Prepare screen |
| `installer-connect.png` | Desktop installer Step 3 Connect screen |
| `installer-finish.png` | Desktop installer Step 8 Finish screen |

11 unused/duplicate screenshots were pruned from `docs/screenshots/`.

## Scope and recovery

- See [archive/FIRST_RELEASE.md](archive/FIRST_RELEASE.md) for the original pre-implementation release checklist.
- If a future public asset or official feed check mismatches, stop rollout, preserve evidence and follow [OPERATIONS.md](OPERATIONS.md).
