# Third-party notices and design credits

Nactopus Installer is part of Nactopus. The desktop sources live under
`desktop/` and are distributed under the repository's [MIT License](../LICENSE).
Third-party components remain under their respective licenses.

## Design reference and credits

- **Designed with Flint Design System** — <https://flintsystem.design/>.
  The light/dark/high-contrast palettes and visual hierarchy in
  `desktop/src/ui/theme.rs` adapt the Flint Design System tokens exported in
  the @daleanthony clickable mockup referenced by `docs/NATIVE_INSTALLER.md`.
  No Flint native library, Geist font files or automaker logos are bundled.
- **@daleanthony / NAC Unchained issue #128** —
  <https://github.com/Omelnyk55/nac_unchained/issues/128>. The Welcome,
  vehicle-selection and "Your NAC" compatibility-summary visual language was
  used as a reference for Prepare, Find and Check; the feature selection
  screen was adapted into the manager install review. Nactopus branding and
  text vehicle names are used. The mockup's invitation does not establish
  redistribution rights for third-party fonts, automaker logos or other
  third-party assets, and none are redistributed here.
- **Nactopus crest** — `ui/assets/nactopus-logo.{png,svg}` (repository-owned).

## Runtime libraries

| Component | Version | License | Use |
| --- | --- | --- | --- |
| Rust standard library / toolchain | 1.100.1 | MIT OR Apache-2.0 | Native executable |
| GPUI (`gpui`, `gpui-platform`, platform crates) | 0.3.0 family pinned via GPUI Kit 1.2.0 | Apache-2.0 | GPU windowing, text, input, accessibility |
| GPUI Base / GPUI Component / GPUI Kit | 1.2.0 | Apache-2.0 | Controls, inputs, Kit dialogs, lists, themes, progress, live region |
| GPUI Kit Assets (Lucide icon set) | 1.2.0 | Apache-2.0 (code), ISC (Lucide icons) | Bundled SVG icons |
| russh / ssh-key / ssh-encoding | 0.67.1 / 0.7.1 family | Apache-2.0 | Pinned-host-key SSH transport, agent/key/password auth |
| tokio | 1.x | MIT | Async runtime for SSH worker |
| serde / serde_json | 1.x | MIT OR Apache-2.0 | Framed helper protocol, receipts, reports |
| sha2 / hex / base64 | 0.10 / 0.4 / 0.22 | MIT OR Apache-2.0 | Inventory, host key and backup digests |
| argon2 / chacha20poly1305 | 0.6 / 0.11 | MIT OR Apache-2.0 | Encrypted off-device backup (Argon2id + XChaCha20-Poly1305) |
| zeroize | 1.x | Apache-2.0 OR MIT | Clearing session-only passwords/passphrases/keys |
| tar / flate2 | 0.4 / 1.x | MIT OR Apache-2.0 | Backup stream validation and compression |
| getrandom / directories / image / smol / futures-lite | pinned in `desktop/Cargo.lock` | MIT OR Apache-2.0 | Random bytes, private data dir, packaging icon support, channels |
| Python helper runtime | CPython 3.10+ (PyInstaller 6.22.3 bundle) | PSF-2.0 | Bundled helper executable |
| appimagetool | continuous AppImage build pinned by SHA-256 in workflow | MIT | Linux AppImage packaging tool (not bundled in app) |
| Inno Setup | 6.3.2 | Inno Setup License | Windows per-user setup.exe packaging tool (not bundled in app) |

The complete Rust dependency graph and checksums are generated in CI as
`dist/sbom-cargo-metadata.json` and `dist/resources/resources.sha256`.

## Target-side components

The installed manager continues to bundle the repository's existing static
ARMv7 `curl` and `jq` binaries and CA bundle. Their provenance and license
notices are recorded by the Nactopus repository and `tools/fetch_deps.py`; the
desktop installer neither downloads nor replaces them at install time.
