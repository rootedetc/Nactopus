<div align="center">

<img src="ui/assets/nactopus-logo.svg" width="128" height="128" alt="Nactopus octopus crest">

# Nactopus

**A homebrew app store and package manager for PSA NAC head units.**<br>
Browse, verify, install, and manage native Qt Quick apps and tweaks on Wave 4 firmware `44.07.33.32`.

[![release](https://img.shields.io/github/v/release/rootedetc/Nactopus?label=release)](https://github.com/rootedetc/Nactopus/releases)
[![license](https://img.shields.io/badge/license-MIT-brightgreen)](LICENSE)

[Overview](#overview) · [Gallery](#interface-gallery) · [Developers](#for-developers) · [Installer](#desktop-installer) · [Docs](#more-documentation) · [Credits](#credits)

</div>

> **Early release.** Aiming to support all PSA NAC head units (all waves). Current emulator testing uses Wave 4 firmware `44.07.33.32`. Emulator results are not physical NAC results; vehicle installation and hardware compatibility remain unverified. **Install at your own risk** — modifying head-unit software can cause malfunction or leave the unit unbootable. See [VERSION](VERSION) and [CHANGELOG.md](CHANGELOG.md).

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

<p align="center">
  <img src="docs/screenshots/installer-welcome.png" width="720" alt="Nactopus desktop installer welcome screen">
</p>

<table align="center">
  <tr>
    <td align="center" width="33%">
      <img src="docs/screenshots/installer-prepare.png" alt="Nactopus desktop installer prepare step"><br>
      <sub>1. Prepare your NAC</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/installer-connect.png" alt="Nactopus desktop installer connect step"><br>
      <sub>2. Connect and verify</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/installer-finish.png" alt="Nactopus desktop installer finish step"><br>
      <sub>3. Finish</sub>
    </td>
  </tr>
</table>

<p align="center"><sub>Desktop installer UI preview captures (example target shown in steps 2–3; physical NAC installation remains unverified).</sub></p>

| Platform | Packaging target |
| --- | --- |
| Linux x86-64 | AppImage · **Alpha (work in progress)** |
| Windows x64 | Per-user setup executable · **Alpha (work in progress)** |
| macOS Apple silicon | App bundle in a disk image |

Windows and Linux installers still need testing on those platforms. If you run into trouble, [open an issue](https://github.com/rootedetc/Nactopus/issues/new) with your OS version, the step that failed, and any error message. Remove personal details before posting.

## More documentation

[Documentation index](docs/README.md) · [Installation, reinstall, recovery, and removal](docs/OPERATIONS.md) · [Changelog](CHANGELOG.md) · [Architecture](ARCHITECTURE.md) · [System services](system/README.md) · [UI guide](ui/README.md) · [Daemon contract](daemon/README.md) · [Examples](examples/README.md)

## Credits

Nactopus builds on research, tools, and patterns from the PSA NAC community and open-source ecosystem.

<details>
<summary>View credits and acknowledgements</summary>

- **[nac-garage](https://github.com/bogdancraciun67/nac-garage)** by bogdancraciun67 — the Applications menu overlay, boot rescue and recovery approach, deployment conventions (`deploy.py`), icon tile sizing, `file://` XHR IPC pattern, and native UiKit/ambiance interface patterns.
- **[nactwin](https://github.com/lloesche/nactwin)** by lloesche — Wave 2 NAC research and boot, connectivity, and compatibility reference notes.
- **[open-my-nac](https://github.com/ludwig-v/open-my-nac)** by ludwig-v, building on **[psa-nac-usbserial-overflow](https://github.com/jcmfernandes/psa-nac-usbserial-overflow)** by jcmfernandes — root and SSH access to PSA NAC head units, without which none of this would be possible. Also ludwig-v's **[psa-nac-firmware-reverse-engineering](https://github.com/ludwig-v/psa-nac-firmware-reverse-engineering)** for Continental OVIP firmware research.
- **[psa-nac-emulator](https://github.com/DrumSlayers/psa-nac-emulator)** by DrumSlayers and **[psa_NAC-emulator](https://github.com/mxtpasontop/psa_NAC-emulator)** by mxtpasontop — emulated NAC environments used to test UI, install/update flows, and capture screenshots.
- **[nachmi](https://github.com/RWL-Dittrich/nachmi)** by RWL-Dittrich — showed that custom native pages are possible on PSA NAC.
- **[psa-nac-toolbox](https://github.com/morcibacsi/psa-nac-toolbox)** by morcibacsi — reference for interacting with NAC services, opening custom screens, backups, and SSH tooling.
- **[PSA-RE](https://github.com/prototux/PSA-RE)** by prototux and contributors (Apache 2.0) — PSA electronics architecture and message reverse engineering.
- **[nac_unchained](https://github.com/Omelnyk55/nac_unchained)** by Omelnyk55 — NAC add-on and modding ecosystem reference, including **[@daleanthony's installer concept (issue #128)](https://github.com/Omelnyk55/nac_unchained/issues/128)** used as UI inspiration for Nactopus Installer.
- **[AugmentedNacWave4](https://github.com/smeukinou/AugmentedNacWave4)** by smeukinou — Wave 4 enhancement research.
- **Third-party libraries and runtime dependencies** — Rust, GPUI, Longbridge GPUI Kit, Lucide icons, [`jq`](https://github.com/jqlang/jq), static [`curl`](https://github.com/moparisthebest/static-curl), and the Mozilla CA bundle from [curl.se](https://curl.se/docs/caextract.html). See [desktop/THIRD_PARTY_NOTICES.md](desktop/THIRD_PARTY_NOTICES.md) for the full notices.

</details>

## License

Nactopus is released under the [MIT License](LICENSE). Third-party components remain under their respective licenses.
