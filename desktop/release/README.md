# Desktop installer release policy

The standard installer still blocks installation. The stock page is pinned.
The manager signing key, hardware list and resource minimums are still empty.
A custom build is a separate, explicitly unsigned path.

## Offline evidence, 2027-01-01

The local Wave 4 firmware tar matched the emulator project's recorded SHA-256
`5bb9de22b431c0cc1f2a74020ae3251d47ec30cc394baa2ff8cb19877c6e3d3c`.
UpdateInfo.xml identifies 44.07.33.32_NAC-r0. The previously extracted
`unpacked/ui/media/datastore/ui/HMIApplications/Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml`
was 19,523 bytes. Its MD5 matched the existing guard and its SHA-256 was
`daa0fd9bb71356280800cc36d4d7a1e8599754880086edc2c07a749bb5fee3f6`.
Both saved emulator stock copies matched. This check used the existing extraction.
No factory page was added to the checkout.

A local 0.1.0 build with dependencies and a disposable RSA key passed the
helper's signed manifest and archive checks. Using the pinned page and tab
placement, the helper then built the installation bundle. The temporary
key and outputs were deleted. These sizes describe this working tree only.

| Artifact | Regular files | Compressed bytes | Sum of file bytes |
| --- | ---: | ---: | ---: |
| Manager update | 40 | 3,243,074 | 6,164,381 |
| Installation bundle | 56 | 3,271,816 | 6,272,207 |

The signature authenticates the update manifest and its archive digest.
The helper builds the installation bundle separately from local resources.
The demo feed has no role in manager signing. No production key was available.

## Remaining release inputs

1. `pinned_signing_pubkey_pem` — the PEM public key for the manager release
   signing key. Build the signed manifest with the existing
   `python3 tools/build_release.py desktop/release/release --include-deps --url-base <url> --sign-key <key>`
   and ship `nactopus-release.json` plus `nactopus-release.json.sig` (and the
   matching archive) in `desktop/release/release/` relative to the repository root. Keep the private key outside the checkout.
2. Confirm the pinned page against the final release candidate.
3. `thresholds_kb` — measured minimum available RAM, temporary free space and
   persistent free space (including simultaneous old/new trees and rollback)
   for the tested configuration. Record peak use during fresh install, reinstall and rollback with a safety margin. Archive sizes alone cannot establish these limits.
4. `approved_matrix.hardware` — release-approved hardware tags that may be
   observed at `/opt/nactopus/hardware`. Firmware ECU types and test tags do not establish this value. Unknown hardware evidence remains
   `Unknown` and blocks Continue.
5. `open_my_nac_marker` (optional) — only a documented version-specific marker
   file and exact content may support “Detected”. Without it the installer
   shows `Unknown`; user-reported setup is always separate.
6. CI release gate — configure the `desktop-release` GitHub environment with
   required reviewers, then provision its macOS/Windows/Linux signing secrets
   as applicable. The workflow names this environment but this checkout does
   not establish that repository-side protection or contain those credentials.

Never commit private signing keys, fabricated public keys, factory pages or
device data. `desktop/release/inventory.sha256` may additionally pin local
release file hashes; when present the helper verifies every entry before Find
is enabled. Tests generate disposable keys in temporary directories only.
