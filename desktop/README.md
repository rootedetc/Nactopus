# Nactopus Desktop Installer

Native Rust + GPUI desktop wizard for installing the Nactopus manager on one
stationary, user-owned NAC over existing authorized root SSH. Firmware, wave
and hardware compatibility are deny-by-default and come only from the
release-approved policy. This checkout declares Wave 4 firmware 44.07.33.32,
but its approved hardware matrix is empty. Installation requires a validated
hardware and firmware match. It is a desktop companion to the on-device manager;
it does not provision access, change firmware, create accounts, collect telemetry,
run background discovery, contact a remote service or reboot automatically.

> **Work in progress / fail-closed by default.** This checkout has no
> release-approved signing key, stock SHA-256, measured resource thresholds or
> hardware matrix, so the shipped policy blocks release verification and
> installation at Prepare/Check; only the limited discovery exception described
> below is available. See `docs/NATIVE_INSTALLER.md` and
> `docs/FIRST_RELEASE.md`. No live NAC, emulator, release signing key or
> production hardware was used in this work.
> See [Remaining limitations and unverified platform work](#remaining-limitations-and-unverified-platform-work).

## Design reference and credits

- **Designed with Flint Design System** — <https://flintsystem.design/>.
  Light, dark, system-auto and high-contrast palettes adapt the Flint tokens
  from the reference mockup. No Flint font files, Geist files or automaker
  logos are bundled; the app uses the system UI font and the Nactopus-owned
  crest in `ui/assets/`.
- **@daleanthony / NAC Unchained issue #128** —
  <https://github.com/Omelnyk55/nac_unchained/issues/128>. The Welcome,
  vehicle-selection and “Your NAC” compatibility-summary visual language
  informed Prepare, Find and Check; the feature-selection screen became the
  manager install review (package selection stays in the in-car Store).
  Nactopus branding and text vehicle names are used. The mockup’s invitation
  does not establish redistribution rights for third-party fonts, automaker
  logos or other third-party assets, and none are redistributed.
- Built with **Rust, GPUI and Longbridge GPUI Kit** (`gpui-kit = 1.2.0`,
  `gpui = 0.3.0` family, Apache-2.0; Lucide icons ISC). See
  [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

The About view in the app includes the same credits.

## Experience implemented

One resizable window (900 × 620 initial, minimum 680 × 540) with:

- A numbered step rail (collapses to “Step n of 8” / progress dots below
  720 px), persistent target strip after selection, scrollable content pane
  and sticky footer with Back, Cancel and one named primary action.
- System light/dark following the OS appearance, explicit Auto/Light/Dark
  controls, a high-contrast palette, visible focus styling, screen-reader
  labels and a GPUI Kit `LiveRegion` announcing status changes.
- Eight steps matching `docs/NATIVE_INSTALLER.md`:
  1. **Prepare** — version/target, authorized-access requirement, offline
     readiness, release verification (signed manifest + pinned key + inventory
     + deps + install script + stock-digest policy), parked/power/permission
     acknowledgements. Find is disabled until the local release verifies.
  2. **Find** — interface selection, explicit 15-second DNS-SD `_ssh._tcp`
     discovery on the chosen private interface (deduplicated, private-only,
     30-second expiry), candidate list with interface/address/port/advertised
     name/last seen, and always-available literal manual IPv4/IPv6+scope entry
     with validation errors.
  3. **Connect** — read-only host key probe **before credentials** showing
     negotiated type and SHA-256 fingerprint; first-use independent comparison
     checkbox and private per-endpoint pin; changed-key block with explicit
     re-verify/replace dialog; agent identity list, key file, or session-only
     masked password; rejected auth returns to credential selection; non-root
     stops with no escalation; open-my-nac is `Unknown` unless a documented
     marker is configured and validated, with user-reported setup separate.
  4. **Check** — read-only observed/expected checks for root SSH, firmware
     suffix rules, hardware matrix, ARMv7 hard-float ABI, systemd target,
     mount/overlay state, utilities, signing capability with passing **and**
     failing vectors, RAM/temp/persistent thresholds, outstanding transactions,
     rescue state, original stock page MD5 and release-approved SHA-256,
     existing install/fresh destination, and open-my-nac evidence. Unknown,
     blocked or recovery-required mandatory evidence blocks Continue; checks
     expire and are re-requested before writes.
  5. **Protect and review** — fresh vs explicit reinstall + keep my data,
     backup destination/passphrase and verified backup status, placement choice
     (tab/connectivity/vehicle default tab), affected files, space values,
     restart/removal consequences, repeated address/fingerprint/firmware/
     version, and a fresh confirmation checkbox. Confirmation opens a custom
     dialog with no default Enter.
  6. **Install** — phase checklist (Prepare pages → Build → Transfer → Validate
     → Commit → Inspect), current action, elapsed time, real byte progress
     during transfer or indeterminate progress otherwise, expandable sanitized
     allowlisted details, safe pre-mutation Cancel and “Finishing a safe step”
     lock during commit. Closing during commit follows Cancel rules.
  7. **Restart and verify** — Hold the physical phone button below the screen
     for 10 seconds, then release it. Wait for the home screen to return.
     Select **My NAC has restarted** and reconnect. The installer checks the
     pinned host, new boot ID, deployed version and services before asking you
     to open Nactopus. **Restart later** keeps a private receipt for resuming.
  8. **Finish** — Verified, Pending user check or Needs recovery; automated
     evidence is never conflated with user confirmation; tour, report preview,
     local explicit export, credits, Start over and Close.
- **First-use tour** (six informational steps, performs no package changes):
  Store/refresh, source inspection/signature/key fingerprints, dependency plan,
  configure and launch from My Apps, offline cache/updates/restart indicators,
  removal (`uninstall` deletes the entire manager tree) and recovery.
- **Diagnostics and recovery** — bounded read-only facts modeled on
  `deploy.py status`/`rescue-status`/`diag`; reviewed recovery instructions;
  no raw logs/stdout/stderr, credentials, keys, VIN, addresses, identifiers,
  private paths, source tokens or stock content in the log, report or receipt;
  export is local and explicit only.

## Architecture

```text
GPUI view/entity (desktop/src/ui/**)
        │ immutable state + Effects
        ▼
Typed controller (desktop/src/controller.rs)  ── bounded allowlisted log, receipts, report
        │ WorkerCommand / WorkerEvent (run_id, seq)
        ▼
Worker thread (desktop/src/worker.rs) ──► russh SSH transport (desktop/src/ssh.rs)
        │    pinned host keys, agent/key/password auth, fixed scripts, cancel tokens
        │    backup encryption/verification (desktop/src/backup.rs)
        │
        └── private versioned framed pipe (desktop/src/protocol.rs, helper_process.rs)
                │  magic NACTHP + version 1 + bounded JSON frame (1 MiB max)
                ▼
        Bundled Python 3.10+ helper (desktop/helper/nactopus_helper.py)
          • release verification: RSA SHA-256 detached signature with pinned PEM,
            inventory/deps checks, fail-closed policy
          • packaging via existing tools/deploy.py: verify_stock,
            bundle_files, write_bundle + tools/make_pages.py + fetch_deps ELF checks
          • fixed remote script templates / parsing of untrusted target facts
          • OS integration: interfaces, DNS-SD browse, route validation
```

Key boundaries:

- **No arbitrary remote commands.** Fixed script templates come from the
  bundled helper (or `deploy.py` constants); parameters interpolated into them
  (run id, hex digests, version, mode, placement) are strictly validated.
- **Real SSH, no accept-new.** `russh` key exchange runs with a handler that
  captures and rejects the host key in the probe phase. Authentication only
  runs through a second handler that accepts exclusively the exact pinned key
  (fingerprint + public key) stored in the private `known_hosts.json` (0600).
  No `ssh` subprocess, shell interpolation, environment secrets, credential
  lists or automatic retries.
- **Secrets stay in the transport.** Password/key passphrase fields are
  masked, passed as `Zeroizing<String>` only into the session auth call, and
  cleared from the input after submission; `Method::Password` zeroizes on
  drop. No secrets enter commands, environment, logs, reports, receipts or
  helper frames.
- **Deployment boundary inside owned paths.** Because `tools/deploy.py`,
  `system/install.sh` and `tools/make_pages.py` are owned by other release
  rows, the desktop work adds the shared behavior under `desktop/**` instead
  of modifying those files: the helper reuses their packaging functions and
  the same `system/install.sh`; the worker adds the exclusive target lock,
  private run-owned staging directory, pre-mutation state/stock recheck,
  durable `/tmp/nactopus-desktop-op.json` marker, two-step stage/commit
  scripts, and post-commit marker finalization. Legacy CLI behavior is
  preserved.
- **Protection.** Fresh installs require absent `/opt/nactopus` with no
  conflicting units/links. Reinstall requires explicit confirmation plus an
  Argon2id + XChaCha20-Poly1305 encrypted off-device backup of
  `etc/sources.json`, `etc/keys`, `etc/nactopus.conf`, `packages`, `config`
  and `state`; every entry is manifest-hashed, reopened and verified before
  Install is enabled. Backup source digest must match the checked target
  state. Unknown outcome enters recovery/“Outcome unknown”, never resends
  install or reboot automatically, and never depends on RAM rollback.
- **Persistence.** Private application data: known-host pins, one resumable
  receipt (target pin fingerprint, run ID, release digest, stock SHA-256,
  optional state/install digests, expected version, firmware, mode, boot ID
  before, phase) and explicit local reports. No address, path, secret, key or
  stock bytes are stored in receipts.

## Build and run locally (fixture-only development)

Prerequisites: Rust toolchain pinned in `desktop/rust-toolchain.toml`
(`1.100.1`), Python 3.10+, OpenSSL CLI (signature verification), and the
repository `deps/` ARMv7 curl/jq/CA bundle already present for release
verification.

```sh
# Build and launch the app from the checkout
cargo run --manifest-path desktop/Cargo.toml --bin nactopus-installer

# Show version/help without a window
./desktop/target/release/nactopus-installer --version

# Run all desktop fixture tests
cargo test --locked --manifest-path desktop/Cargo.toml
python3 -m unittest -v desktop/helper/tests/test_helper.py
python3 -m unittest discover -v -s desktop/packaging/common/tests -p "test_*.py"
python3 -m py_compile desktop/helper/nactopus_helper.py
```

The helper is found automatically from the checkout (`desktop/helper/nactopus_helper.py`
via `python3`, or `python` on Windows); packaged apps bundle a PyInstaller executable and staged
resources as described below. `NACTOPUS_REPO_ROOT`, `NACTOPUS_HELPER`,
`NACTOPUS_PYTHON`, `NACTOPUS_RELEASE_POLICY` and `NACTOPUS_DESKTOP_DATA_DIR`
allow local/test path overrides; production discovery uses the packaged
layout.

### Provisioning a real verified release

Copy and complete `desktop/release/release-policy.json` per
[release/README.md](release/README.md), sign the manager release manifest with
`tools/build_release.py --sign-key`, and place the signed manifest/signature
(and optional archive/inventory) in `desktop/release/` or the policy
`release_dir`. Until then the app intentionally reports
`release_signing_unconfigured` and leaves Find disabled. Never commit private
keys, fabricate keys/windows/digests, or promote fixture releases.

## Packaging

All packaging assets are under `desktop/packaging/` and `.github/workflows/desktop.yml`.

- **Common staging** — `common/stage_resources.py` copies only runtime
  resources needed by the helper (existing tools, system/daemon/ui, etc public
  files/keys, static deps, VERSION, release policy) and writes
  `resources.sha256`; it refuses symlinks, private PEM key material and unsafe
  output paths that could replace source directories. `common/make_ico.py`
  wraps the Nactopus PNG into a Windows `.ico`. `common/checksum_artifacts.py`
  writes sorted, relative-path artifact checksums without shell-specific tools.
- **macOS Apple silicon** — `macos/package_macos.sh` assembles
  `Nactopus Installer.app` (`Info.plist`, icon, inner helper, staged
  resources), signs nested helper then app inside-out with hardened runtime,
  minimal empty entitlements and timestamp when `--identity` is passed,
  optionally notarizes/staples the app, creates a UDZO DMG containing the app
  and `/Applications` shortcut, signs/notarizes/staples the DMG, and writes
  `SHA256SUMS`. Without `--identity` it produces an ad-hoc signed unsigned
  local artifact with an explicit warning.
- **Windows 11 x64** — `windows/nactopus-installer.iss` (Inno Setup 6.3.2)
  produces a per-user `setup.exe` (`PrivilegesRequired=lowest`,
  `{localappdata}\Programs\Nactopus Installer`) with uninstaller, Start Menu
  shortcut and optional desktop shortcut. `windows/package_windows.ps1` stages
  `nactopus-installer.exe`, `Resources/helper/nactopus-helper.exe` and
  `nactopus-repo/`, optionally signs inner executables with SignTool
  (SHA-256 + RFC 3161 timestamp) then signs and validates the setup.
- **Linux x86-64** — `linux/package_linux.sh` builds an AppDir with `AppRun`,
  desktop entry, icon, private non-glibc libraries (leaving host GPU drivers to
  the OS), helper and resources, then runs a pinned `appimagetool` by SHA-256
  (pinned in the workflow) to make an executable `.AppImage`, optional detached
  GPG signature, `SHA256SUMS` and `VERIFY.txt` with FUSE/extracted-run
  instructions.
- **CI** — `.github/workflows/desktop.yml`:
  - unprivileged fixture tests on Ubuntu 22.04, macOS 14 and Windows with
    pinned actions by full commit, Python 3.12 and no signing secrets;
  - native packaging jobs on macOS 14 (arm64), Windows and Ubuntu 22.04 for
    non-PR events, using the `desktop-release` environment; repository owners
    must configure required reviewers before provisioning signing secrets.
    Optional signing/notarization paths execute only when credentials are
    provisioned; SBOM (`cargo metadata`), notices, resource hashes, provenance
    text, artifact checksums and build-provenance attestations on
    dispatch/release; no publishing.
  - No action workflow has been executed from this checkout; no GitHub
    release, signing key, tag or push was created.

CI system prerequisites on Ubuntu include X11/Wayland/XKB/fontconfig/ALSA/
EGL/GLES/Vulkan development packages (installed in the workflow). GPUI/Kit
versions are pinned in `desktop/Cargo.toml` and `desktop/Cargo.lock`.

## Test and build evidence recorded locally

Current re-verification on 2027-01-01: macOS 27.2.1 (arm64), Rust 1.100.1,
Python 3.15.3 and PyInstaller 6.22.3 (temporary venv). No NAC, emulator or live
target was accessed; only local builds/fixtures and package/tool downloads were used.

| Check | Result |
| --- | --- |
| `python3 -m unittest -v desktop/helper/tests/test_helper.py` | **12 passed** — endpoint and remote-fact validation; fail-closed checks and signed-release fixtures; custom-build labeling; bundle parity; DNS-SD parsing; script parameter validation; real helper framing/subprocess and shutdown. The earlier unclosed-pipe warnings are fixed. |
| `python3 -m unittest discover -v -s desktop/packaging/common/tests -p "test_*.py"` | **6 passed** — unsafe staging-path refusal; allowed build outputs; manifest hashes; private-key refusal; workflow logo/ICO container; relative, sorted artifact checksums with exclusions and no self-entry. |
| `cargo test --locked --manifest-path desktop/Cargo.toml` | **36 passed** — 17 library, 11 controller, 3 helper/worker and 5 headless UI tests; no failures. |
| `cargo build --locked --release --manifest-path desktop/Cargo.toml --bin nactopus-installer` | **Passed**; packaged and unpackaged binaries report `Nactopus Installer 0.1.0`. Seventeen existing unused/deprecated-code warnings remain. |
| Common packaging exercise | Staged **54 resources**; Windows ICO generation and relative-path artifact checksums verified with `shasum -a 256 -c`; the aggregate manifest verified all **64 packaged files**. |
| Actual local macOS packaging | PyInstaller helper built (8,788,672 bytes). Unsigned/ad-hoc `Nactopus-Installer-0.1.0-macOS-arm64.dmg` built (24,075,335 bytes, SHA-256 `5f6b69cd26b0735712cfb4dc0152ec213984f9020f48e28fc022d7f0fc1821bf`). App and helper `codesign --verify --strict`, `plutil -lint`, `SHA256SUMS`, read-only DMG mount/content comparison, packaged `--version`, helper `ping` and expected `release_signing_unconfigured` response all passed. A deterministic re-sign comparison confirmed the packaged executable corresponds to the final release input. No Developer ID, notarization, Gatekeeper or interactive-flow claim. |
| Linux script fixture — mocked, not native Linux evidence | `sh -n` passed. Mocked `ldd`/`appimagetool` exercised AppDir assembly, relative-path `SHA256SUMS` verification and missing-library refusal before packaging. The downloaded appimagetool is an x86-64 ELF whose SHA-256 matched the workflow pin (`e8c116…53b03`); it was not executed. |
| Workflow/shell syntax | Ruby YAML parsing and `sh -n` for Linux/macOS packaging scripts passed. This is not workflow execution, actionlint validation or PowerShell/Inno Setup validation. |
| `cargo fmt --check` | **Not clean** because of broad pre-existing formatting differences across desktop sources/tests. No wholesale reformat was applied. |

Not run / unverified: the CI workflow itself; native Windows compile,
PowerShell/Inno Setup and setup.exe; native Linux compile, real appimagetool,
FUSE/AppImage execution; real SSH against OpenSSH server/sshd or NAC; agent
and encrypted-key auth flows against a live agent; real DNS-SD discovery;
signing/notarization; screen-reader, 200% scaling, translation, GPU/driver and
long-soak tests on packaged OSes.

## Remaining limitations and unverified platform work

- **No live device or emulator run.** Target checks, release verification,
  SSH framing and UI steps were exercised with fixtures/unit tests only.
  Local macOS packaging was exercised on the host; Windows/Linux packaging
  has no native run. No physical NAC, HIL, OpenSSH server end-to-end handshake,
  real host key pin against a device, real install/reboot/rescue/rollback or
  cleanup/snapshot verification has been run.
- **Fail-closed release policy in this checkout.** Without provisioning
  `desktop/release/release-policy.json` (pinned signing key, signed manifest,
  approved stock SHA-256, measured thresholds, approved hardware matrix) the
  wizard blocks release verification and installation at Prepare/Check; the
  discovery-only exception never permits package changes. Hardware tags are
  read only from `/opt/nactopus/hardware`, so a fresh device without
  release-approved detection evidence reports Unknown and blocks Check. No signing keys,
  fingerprints, hardware matrix or measurements were fabricated.
- **Reinstall and active overlay.** The checks intentionally block reinstall
  while the generated overlay is mounted (to avoid treating the active
  generated page as underlying stock). A reviewed procedure to stop the
  overlay/verify underlying stock before reinstall is required; it is not
  automated here.
- **Backup restore is not automated.** Creation, encryption, reopen and
  entry-hash verification are implemented and tested; restoring a backup
  requires a separate compatible reviewed recovery procedure and explicit
  selection (as specified), which is not implemented in this wizard. There is
  no restore-across-identities path.
- **Target-side transaction internals remain in `system/install.sh`.** Lock,
  marker, staging, pre-mutation rechecks, stage/commit split and finalize are
  implemented in the desktop helper/worker around the unmodified
  `system/install.sh` (owned by the System row). Full crash-safety/rollback
  proof on an emulator/device is still required.
- **macOS.** Only Apple silicon was built locally, unsigned (ad-hoc). The
  packaged binary `--version` and helper pipe were checked, but no interactive
  flows were run. Developer ID signing, hardened runtime, notarization/staple,
  Gatekeeper/offline launch after quarantine, screen reader and 200% scaling on
  a clean host are unverified. Minimum macOS 13 is declared but not tested
  across OS/GPU versions.
- **Windows.** No local Windows host or workflow run was available; `cargo`
  Windows compile, PowerShell/Inno Setup per-user setup.exe, bundled PyInstaller
  helper DLL/runtime, SignTool/RFC 3161 timestamp, `/pa /all` clean-machine
  verification, install/upgrade/uninstall and SmartScreen behavior are
  unverified. CI now includes Windows tests and packaging, but has not run.
  Static fixes cover absolute Inno paths, passing the `.iss` file, the Windows
  Python command and exact imported-certificate selection. Windows
  agent auth targets the OpenSSH Authentication Agent named pipe (Pageant is
  not supported). Windows DNS-SD browsing is unavailable (manual literal IP
  entry remains usable) and scoped IPv6 uses no interface scope-id resolver.
- **Linux.** No local Linux host or workflow run was available; native
  `cargo` compilation, real AppImage assembly, pinned `appimagetool` execution,
  FUSE and `--appimage-extract` runs, X11/Wayland, libc baseline (Ubuntu 22.04
  in CI), GPU drivers, helper runtime and detached GPG signature are unverified.
  A mocked shell fixture checked AppDir layout, relative checksums and
  missing-library refusal; the downloaded x86-64 appimagetool matched its
  SHA-256 pin but was not executed. DNS-SD browsing requires `avahi-browse`.
- **Accessibility/localization/performance.** High contrast and LiveRegion are
  implemented, but no real screen-reader walkthrough, keyboard-only completion
  across packaged OSes, long translated strings, 200% scaling, denied
  permission paths, GPU initialization across drivers or frame-time checks
  have been recorded.
- **Connection edge behavior.** DNS-SD on macOS shells out to `dns-sd`; on
  Linux to `avahi-browse`; failures fall back to manual entry. Route validation
  is best-effort via OS route tables; ambiguous/no-route detection depends on
  host tools. SSH host key verification and key pinning are implemented with
  russh but have not been exercised against a live SSH server in this run.
- **Release/signing/distribution.** No protected tag, approval-gated signing
  run, notarization credentials, Windows certificate, GPG key, final checksum
  signature, clean-host packaged tests, publication or post-publication
  anonymous verification was performed. The workflow names the
  `desktop-release` environment, but required reviewers and environment secrets
  must still be provisioned and the workflow has not run. The release policy
  also still lacks its pinned public key/signed manifest, approved stock
  SHA-256, measured thresholds and hardware matrix. These inputs plus runtime
  redistribution/accessibility evidence still block a shipping release.

### Custom desktop builds

For a local fork, add `--custom-build` to the resource staging command.
From the repository root, use a fresh output directory with
`python3 desktop/packaging/common/stage_resources.py --repo-root . --out desktop/target/custom-resources --custom-build`.
Package that directory with the matching helper. This mode reports the local
package as unsigned and cannot override a configured signing key. Standard
(non-custom) installation still requires a signed release. Both modes may allow
discovery after the three readiness confirmations when the key or stock digest
is unconfigured; that does not verify a release or permit installation.
Installation still requires a verified standard or explicitly custom release,
approved stock SHA-256, hardware and measured resource limits, plus the normal
target checks.
