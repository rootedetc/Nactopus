# Nactopus desktop installer

**Implemented in `desktop/` • version tracked in `VERSION` / `desktop/Cargo.toml` • Wave 4 firmware 44.07.33.32 • unsigned alpha (unverified on physical hardware)**

The wizard installs the manager on one stationary, user-owned NAC with existing authorized root SSH. It runs locally as a standard desktop user, never provisions access or changes firmware, and includes no account, telemetry, background discovery, remote service or automatic reboot.

- Build scripts and packaging targets live in `desktop/packaging/` and `.github/workflows/desktop.yml`.
- The [archived first-release contract](archive/FIRST_RELEASE.md#reviewed-contract-amendments-take-precedence) documents the original payload amendments.
- This document establishes no tested physical hardware or signed/notarized public desktop release.

## Desktop stack

- **UI and platform:** Rust with [GPUI and gpui_platform](https://gpui.rs/docs/) and Longbridge [GPUI Kit](https://github.com/longbridge/gpui-kit) (formerly [GPUI Component](https://github.com/longbridge/gpui-component)) for inputs, dialogs, lists, themes and progress controls. The stepper and review summary are built locally.
- **Pinned toolchain:** Dependencies, GPUI/Kit revisions and the Rust toolchain are pinned in `desktop/Cargo.toml`, `desktop/Cargo.lock` and `desktop/rust-toolchain.toml`.
- **Target UI:** Qt/QML stays on the NAC. The in-car store depends on the target environment and does not provide a desktop deployment controller.
- **Platform support:** GPUI targets macOS, Windows and Linux (X11 and Wayland). Verify licenses, font/icon redistribution, GPU initialization, clipboard and accessibility before shipping each platform.

### Design reference and credit

- [@daleanthony's concept](https://github.com/Omelnyk55/nac_unchained/issues/128) explicitly invites adaptation; the [clickable mockup](https://github.com/user-attachments/files/37017208/nac-unchained-mockup.zip) informed the Welcome screen, vehicle selection and "Your NAC" compatibility summary.
- Feature selection was adapted into a manager installation review; third-party package selection remains in the in-car store.
- Detected facts are shown separately from user-selected vehicle details and tested configurations.
- Use Nactopus branding and text vehicle names only (no unverified automaker logos or third-party assets).

## Experience and state machine

- **Window:** One resizable window, `960 × 556` logical pixels (minimum `680 × 540`).
- **Chrome:** A narrow numbered rail shows completed and current steps; the content pane holds one task with concise instructions and inline corrective actions. A persistent target strip appears after selection, with a sticky footer containing Back, Cancel and one named primary action. At narrow widths the rail collapses to "Step n of m".
- **Accessibility:** Scrolling, system light/dark and high contrast, visible focus, keyboard traversal, accessible labels and announced status changes. Never rely on color alone. No default Enter on trust, write, reset or reboot dialogs.

A **Welcome** screen precedes Step 1. Changing address, interface, identity, release or mode invalidates downstream checks and consent. Back never replays an action. Closing during commit follows the same rules as Cancel.

| Step | Visible state and transition |
| --- | --- |
| Welcome | Entry screen introducing the installer before starting Step 1. |
| 1 Prepare | Show version, supported target, authorized access requirement and offline readiness. Require parked vehicle, stable power and permission. Verify local release before enabling Find my NAC. |
| 2 Find | Idle → listening → candidates or empty. Manual IP always available. Show interface, address, port, advertised name and last seen. Select one and confirm "Connect to this address". |
| 3 Connect | Connecting → verify identity → authenticate → read-only identification. Show reachability, SSH, authorization and setup evidence with targeted recovery below. |
| 4 Check | Pending → pass, blocked or recovery required per check. Show observed and expected values. Unknown mandatory evidence blocks Continue. |
| 5 Protect and review | Show fresh install or explicit reinstall, backup location and verification, launcher placement, affected files, space, restart and removal consequences. Repeat address, fingerprint, firmware and version. Require fresh confirmation. |
| 6 Install | Prepare pages → build → transfer → validate → commit → inspect. Display current action, elapsed time, expandable sanitized details, byte counts when known and indeterminate progress otherwise. |
| 7 Restart and verify | Await restart → reconnect → check services → confirm screen. Offer Restart later with a resumable receipt. Restart now needs separate consent. |
| 8 Finish | Verified, pending user check, or needs recovery. Offer tour, save report and close. Transfer alone never shows Installed and verified. |

### Connection decisions

- **Discovery:** On explicit request, browse local OS service advertisements (e.g., DNS-SD `_ssh._tcp`) for 15 seconds on the chosen private interface. Deduplicate endpoints, expire stale entries and sanitize names. Manual entry accepts literal on-link private or link-local unicast addresses (IPv6 scope where needed) and a validated port (default 22). No subnet sweeps, guesses, automatic login or fallback host.
- **Host key verification:** Current implementation uses quiet automatic trust-on-first-use (TOFU) and pins the host key per endpoint in a private application store. A **changed key still blocks** connection until separately reverified and deliberately replaced.
- **Authentication:** The current UI presents a single root password prompt (session-only, masked; no credential lists, automatic retries, forwarding, shell interpolation or secrets in arguments, environment, disk, receipts or logs). Key and SSH-agent branches remain in the controller and worker for future UI exposure. Rejected authentication returns to credential entry; non-root access stops at insufficient permissions.
- **open-my-nac tracking:** Only a documented version-specific marker read after authentication supports "Detected". Until validated, show "Unknown", with user-reported setup labeled separately. For missing access, link to the [upstream open-my-nac README](https://github.com/ludwig-v/open-my-nac#readme) externally; do not fetch or run provisioning code.

## Deployment boundary

- A Rust controller owns a typed state machine, one operation per target, deadlines and cancellation. GPUI observes immutable snapshots on the UI thread.
- A worker owns the pinned SSH session and exposes only predefined operations over a private, versioned framed pipe (`NACTHP`) to the bundled Python 3.10+ helper.
- Message sizes are bounded, unknown protocol versions are rejected and stale events are discarded by run ID. Credentials stay inside the transport; no arbitrary remote commands come from UI strings or helper output.

### Implemented

- `desktop/helper/nactopus_helper.py` implements the packaged helper behind the framed `NACTHP` protocol.
- `tools/deploy.py` and `system/install.sh` support `--reinstall` alongside `--no-reboot`, with a reinstall journal in `system/install.sh`.
- Local pre-install snapshot support lives in `desktop/src/backup.rs` (directory mode `0700`).

### Still open before shipping

- `tools/deploy.py`'s legacy SSH wrapper still uses `accept-new` (must not be used as the wizard's transport without pinned host-key verification).
- Reconcile the `system/install.sh` reinstall journal with the desktop receipt during recovery and verify crash safety end to end.
- Enforce signed release verification with independently pinned signing material, verified ARMv7 curl/jq/CA bundle, and full hardware/firmware matrix checks before mutation.
- Platform code signing and notarization (Developer ID / SignTool / AppImage detached signature).
- Physical NAC testing on each claimed configuration.

## Protection and recovery

- **Fresh install:** Requires absent `/opt/nactopus` and no conflicting units or links. `desktop/src/backup.rs` takes a local pre-install snapshot (mode `0700`) recording original hashes, unit inventory and mount state off-device.
- **Reinstall:** Existing recognized installs require explicit reinstall and a verified backup of `etc/sources.json`, `etc/keys`, `etc/nactopus.conf`, packages, config and state with metadata and hashes. Preserve those paths in place and compare after commit.
- **Scope:** Backups cover manager data only. Never silently uninstall, downgrade, overwrite unknown trees or restore across identities.

| Failure boundary | Required behavior |
| --- | --- |
| Before mutation | Cancel promptly, release lock, clean owned staging, resume writers and offer a fresh check. A transfer retry uses new staging. |
| During swap or unit changes | Disable immediate termination. Show "Finishing a safe step". Let the target complete or unwind in reverse and verify previous code, data, units and mount mode. |
| Disconnect, crash or power loss | Show "Outcome unknown". Reconnect to the same pin, inspect marker, boot ID, inventory and rescue status before any retry. Never resend install or reboot automatically. |
| Partial state or failed rollback | Block activation and normal retry. Enter recovery with independent rescue status, sanitized evidence and reviewed repair/removal instructions. Do not depend on RAM rollback after power loss. |

- Keep a bounded in-memory event log with allowlisted phase, duration, error code and safe measurements. Suppress raw stdout/stderr, credentials, keys, VIN, addresses, identifiers, private paths, source tokens and stock content.

## Verification and first use

- **Before restart:** Check deployed version and file hashes, service links, original root mount mode, preserved data and unchanged underlying stock.
- **After reboot:** Require a new boot ID, pinned target, expected overlay mount, healthy daemon, guard and rescue watcher, clean rescue status and a valid state snapshot. If offline or deferred, retain Pending.
- **User confirmation:** Ask the user to open Applications, launch Nactopus and return. Record this separately from automated evidence.
- **Guided tour:** Store → refresh → inspect source and permissions → review dependency plan → confirm an optional package → configure and launch from My Apps → Back. Keep the [official raw feed](https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json) (its built-in `trusted_unsigned` policy is explicit trust, not cryptographic verification).

## Native distribution and release gates

Build on native runners from a protected reviewed tag. Pin actions by full commit, toolchains, helper runtime, dependencies and packaging tools by digest. Promote immutable tested artifacts to isolated signing jobs; compare two clean unsigned payload builds before timestamping. Record SBOM, notices, provenance and checksums. Never bundle private signing keys, firmware, factory pages, device data or development fixtures.

| Platform | Packaging and proof |
| --- | --- |
| Windows 11 x64 | Per-user `setup.exe` with native GUI executable, bundled helper and runtime DLLs. Sign with [SignTool](https://learn.microsoft.com/en-us/windows/win32/seccrypto/signtool) (SHA-256 + RFC 3161 timestamp). Verify `/pa /all` on a clean machine. |
| macOS Apple silicon | Assemble `Nactopus Installer.app` with `Info.plist`, resources and embedded helper. Sign nested code inside out with Developer ID Application, hardened runtime and timestamp. Package in a signed DMG, [notarize](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) with `notarytool`, staple and validate. |
| Linux x86-64 | Build against the oldest validated glibc baseline. Assemble an [AppDir](https://docs.appimage.org/reference/appdir.html) and produce an executable AppImage with pinned `appimagetool`. Provide detached signature verification and test X11 and Wayland. |

Publish exact tested OS, GPU and architecture combinations only after real launch tests. Require release-owner approval and anonymous verification of published bytes per [archive/FIRST_RELEASE.md](archive/FIRST_RELEASE.md).

## Acceptance matrix

| Layer | Mandatory cases and pass condition |
| --- | --- |
| Controller and UI | Every transition, stale messages, double clicks, Back, close, suspend and restart. Keyboard-only and screen-reader completion, 200% scaling, long translations, dark mode and denied permissions on each packaged OS. |
| Connection fixtures | Empty, duplicate and spoofed advertisements, manual IPv4/IPv6, route change, wrong service, timeout, changed key, rejected credentials, non-root and unknown setup. Zero authentication before trust and zero writes before review. |
| Backend parity | Compare CLI and wizard inventories and generated bytes on identical fixtures. Reject altered release, wrong firmware/hardware, overlay-as-stock, insufficient space, unsupported signing, conflicting units and failed backup. |
| Disposable emulator | Inject failure at every transfer, backup, swap, unit, remount and restart boundary. Test rescue without daemon, backup restore, removal and unchanged stock. Run full suites, 30 launch cycles and one-hour soak. |
| Physical and release | On each authorized stationary claimed configuration verify cold boot, touch, launcher, tour, offline use, rescue, reinstall and stock restoration. Test each signed desktop artifact on clean hosts. |
