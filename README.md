<p align="center">
  <img src="ui/assets/nactopus-logo.svg" width="144" height="144" alt="Nactopus octopus crest">
</p>

# Nactopus

A homebrew app store and package manager for PSA NAC head units.

> **Version 0.1.0.** The documented target is PSA NAC Wave 4 firmware `44.07.33.32`. No public release or manager-update URL is published yet. Emulator results are not physical NAC results; vehicle installation and hardware compatibility remain unverified. See [release evidence](docs/RELEASE_EVIDENCE.md).

## Overview

- **Store** — Browse apps and tweaks from enabled sources, inspect package details and compatibility, review dependency plans, and follow download and update progress.
- **Sources** — Use **Check Source** for GitHub or HTTPS repositories before approval, with **Verified publisher** or **Not verified** states and an explicit **Add Source Anyway** action for unsigned sources. **Discover** provides a curated directory; inclusion is not verification or endorsement.
- **My Apps** — Launch enabled, compatible, healthy QML apps installed through Nactopus from the native Applications experience. Installed packages can be configured, enabled, disabled, updated, or removed in Nactopus.

## Interface gallery

Emulator captures with demo or fixture data; these are not physical NAC evidence.

<table width="100%">
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/demo-store-default.png" width="100%" alt="Store">
      <br><strong>Store</strong>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/demo-sources-default.png" width="100%" alt="Sources">
      <br><strong>Sources</strong>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/demo-discover-live.png" width="100%" alt="Discover sources">
      <br><strong>Discover</strong>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/demo-addsource-unsigned-preview.png" width="100%" alt="Add Source check with Not verified warning">
      <br><strong>Add Source</strong>
    </td>
  </tr>
</table>

## For developers

Build QML apps, utilities, and tweaks with `python3 tools/nactopus.py`, then publish a package catalog through GitHub Releases or any HTTPS host. Catalog signing is optional; an unsigned source requires explicit user trust and is not cryptographically verified. Signing authenticates a publisher but does not sandbox package code.

- [Package format](docs/PACKAGE_SPEC.md)
- [Create packages](docs/CREATING_PACKAGES.md)
- [Host and publish a repository](docs/HOSTING_A_REPO.md)
- [Sources, discovery, and trust](docs/SOURCES.md)

## Desktop installer

A separate native installer is being developed for a stationary, user-owned NAC with existing authorized root SSH access.

| Platform | Packaging target |
| --- | --- |
| Linux x86-64 | AppImage · **Alpha (work in progress)** |
| Windows x64 | Per-user setup executable · **Alpha (work in progress)** |
| macOS Apple silicon | App bundle in a disk image |

Windows and Linux installers still need testing on those platforms. If you run into trouble, [open an issue](https://github.com/rootedetc/Nactopus/issues/new) with your OS version, the step that failed, and any error message. Remove personal details before posting.

[Desktop installer documentation](desktop/README.md)

## More documentation

[Installation, `install --reinstall`, recovery, and removal](docs/OPERATIONS.md) · [Architecture](ARCHITECTURE.md) · [UI guide](ui/README.md) · [Daemon contract](daemon/README.md)

## Credits

Nactopus builds on ideas, research, and patterns from these projects and people:

- **[nac-garage](https://github.com/bogdancraciun67/nac-garage)** — the Applications menu overlay, boot rescue and recovery approach, deployment conventions, and native UiKit/ambiance interface patterns.
- **[nactwin](https://github.com/lloesche/nactwin)** — Wave 2 NAC research and boot, connectivity, and compatibility observations. These are reference notes; Wave 4 emulator evidence is recorded separately and physical behavior remains unverified.
- **[Flint Design System](https://flintsystem.design/)** and **[@daleanthony / NAC Unchained issue #128](https://github.com/Omelnyk55/nac_unchained/issues/128)** — the desktop installer's visual language and layout reference.
- **Third-party libraries and tools** — Rust, GPUI, Longbridge GPUI Kit, Lucide icons, and the static `curl`, `jq`, and CA bundle runtime dependencies. See [desktop/THIRD_PARTY_NOTICES.md](desktop/THIRD_PARTY_NOTICES.md) for the full notices.

## License

Nactopus is released under the [MIT License](LICENSE). Third-party components remain under their respective licenses.
