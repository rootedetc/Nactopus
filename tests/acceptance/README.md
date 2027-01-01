# Local acceptance tests (QA and docs)

These checks run entirely on a host checkout with synthetic fixtures. They do **not** use the network, emulator, vehicle, real publisher keys, GitHub, commits or external actions.

```sh
# Fast static/local acceptance checks (docs, fixtures, package lifecycle, release builder,
# signing formula, and presence/smoke checks for 0.1.0 components).
python3 tests/acceptance/test_local_acceptance.py

# Every mandatory host suite listed in docs/FIRST_RELEASE.md, including missing-suite detection.
sh tests/acceptance/run_suites.sh
```

Output uses three distinct statuses:

- `[PASS]` — a local host assertion actually ran and succeeded.
- `[FAIL]` — a local assertion ran and failed (bug or regression).
- `[GAP]` / `[MISSING SUITE]` — a mandatory first-release artifact, component or suite is absent or unimplemented; this is **never** counted as a pass and exits nonzero so CI cannot silently accept missing coverage.

`run_suites.sh` fails if `tests/test_sdk.py`, `tests/test_publish.py`, `tests/test_launcher.py`, `tests/test_sources.sh`, `tests/test_resolver.sh` or `tests/test_ipc.sh` is missing, in addition to running the baseline suites (`tests/test_tools.py`, `tests/test_daemon.sh`, `tests/test_system.sh`, `tests/test_ui.js` and `unittest discover`).

## Evidence boundaries

- Host-local pass results are recorded in [docs/RELEASE_EVIDENCE.md](../../docs/RELEASE_EVIDENCE.md). They prove only what the commands exercised on this host environment (macOS, Python 3.x, host OpenSSL/jq/curl/bash, synthetic fixtures).
- Linux, target BusyBox 1.21.1/jq 1.7.1/curl/OpenSSL 1.0.2k behavior, real publisher signing custody, GitHub draft/public release flows, clean-room testing and physical NAC/vehicle runs are **unverified** unless separately recorded there with dates, environment and logs.
- Emulator and device evidence must stay separate. The 2027-01-01 emulator reports are point-in-time Wave 4 `44.07.33.32` evidence, not physical or final-candidate proof. Their label-fit and stale post-update launch findings remain open; simulated inputs and local fixture keys must never be presented as trust, signature or hardware proof.
- No public release or manager-update URL is published yet. Candidate commit/version/build hashes and reviewer sign-off are release-owner obligations; do not add fabricated sign-off or external verification claims.

## What `test_local_acceptance.py` covers

1. Repository invariants: `VERSION` stays `0.1.0`; the README names Wave 4 firmware `44.07.33.32`; `etc/sources.json` keeps the existing official raw URL; no private/fabricated key material; `repo/index.json` remains `example: true` display fixtures with null URLs/all-zero digests; no stock factory page in the checkout.
2. Shared fixture sanity for `tests/fixtures/first-release.json`.
3. Documentation and gallery checks: required guides exist, local Markdown links resolve, exactly the current four README screenshots exist as 1920×720 PNGs with demo/fixture and non-device provenance, and the removed historical gallery is not restored. Contract checks require the redesigned **Check Source** / **Verified publisher** / **Not verified** / **Add Source Anyway** flow, reject obsolete trust-toggle/key-action wording, and cover `check-self-update`, fail-closed `requires_reinstall`, certified `--allow-self-update`, `update_all` and the absence of a published public update URL.
4. Legacy-supported package workflow in a disposable isolated `NACTOPUS_ROOT`: deterministic `pack_pkg.py` build, archive hygiene rejection, fake-curl legacy sync, install/enable/settings disable/apply-failure rollback/uninstall, no NAND logs/backups/cache, no host/device access.
5. Manager release builder reproducibility/fail-closed behavior (`daemon/sources.sh`, `daemon/resolve.jq` included; `REINSTALL_REQUIRED.txt`; forbidden dirs excluded).
6. `system/install.sh --reinstall` / `tools/deploy.py install --reinstall` presence and preservation contract.
7. Local RSA-3072 detached signature and `openssl pkey -pubin -outform DER | SHA256` fingerprint formula with a disposable temporary key (never shipped/committed).
8. Component contract checks: SDK strict YAML flow, composite publisher action/catalog contract and protected `release` environment documentation, sources helper/CLI/error rows, planner/tokens/`last_result`, single `MyApps.qml`/`AppHost.qml` registry, and evidence wording that distinguishes host, emulator/fixture and device results while retaining the stale post-update launch finding as an open item.
