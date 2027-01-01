# Publishing a manager release

The trusted full installer provisions `etc/keys/nactopus.pub`. The initial
RSA-3072 pin has SHA-256 fingerprint
`4402859fd23e830173dc4c62b880925cf887c4d001b15de5412f3c675bd761d6`
over DER SubjectPublicKeyInfo. Compare it with the release owner's record.
Reinstall preserves existing pins. Check for an older overriding
`etc/self-update.pub` before diagnosing a mismatch. A replacement key
requires a deliberate trusted migration. Never fetch a replacement pin
from the release being verified.

Keep the private PEM outside the checkout in an owner-only directory,
mode 0600, with an encrypted offline backup controlled by the release owner.
The local default is `~/.config/nactopus/manager/signing.pem`. Set
`NACTOPUS_MANAGER_KEY` to use another secure location. This key is separate
from desktop signing and package publishing.

## Prepare locally

From a clean reviewed checkout matching the intended tag, check VERSION
and CHANGELOG.md, then run `sh tools/prepare_manager_release.sh` with
Python 3, OpenSSL, jq, tar and shasum installed. The script signs two
builds, compares bytes, verifies the signature, version, URL, archive hash
and legacy guard, then runs the daemon against local fixtures. The script
writes verified output to `dist/manager-v<VERSION>.<rand>/`. Use only
the new output directory printed after success. A dirty build is rehearsal
evidence only. The first release requires full setup or reinstall because
generated pages and system overlays are outside the in-place archive.

## Release owner steps

1. Confirm the full installers (`.dmg`, `.AppImage`, Windows `.exe`; see
   [../desktop/README.md](../desktop/README.md) and
   [../.github/workflows/desktop.yml](../.github/workflows/desktop.yml)) contain
   the pinned key and satisfy the release gates in
   [archive/FIRST_RELEASE.md](archive/FIRST_RELEASE.md). Prepare one draft on
   rootedetc/Nactopus at the reviewed commit with tag `v0.1.0` (note: tag
   `v0.1.0` already exists at `c13f143`, so the build tag and commit must
   match; use the matching tag for future versions). Include the full
   installers and all three files from the verified directory, retaining their
   names. The update tarball alone cannot install the manager.
2. Download the three draft assets and compare them byte for byte with the
   local build. After approval, publish as the latest stable release.
   Every future latest release must also carry the manifest and signature.
3. From the same reviewed checkout, set `assets` to the verified directory
   and run the anonymous check below. Stop rollout on any mismatch.

```sh
set -eu
: "${assets:?set assets to the verified output directory}"
remote=$(mktemp -d)
base=https://github.com/rootedetc/Nactopus/releases
version=$(cat VERSION)
for name in nactopus-release.json nactopus-release.json.sig "nactopus-update-$version.tar.gz"; do
    case "$name" in
        *.tar.gz) url="$base/download/v$version/$name" ;;
        *) url="$base/latest/download/$name" ;;
    esac
    curl -q -fsSL --proto '=https' --proto-redir '=https' "$url" -o "$remote/$name"
    cmp "$assets/$name" "$remote/$name"
done
sh tests/test_manager_assets.sh "$remote"
```

Record hashes and test a clean installation from the published distribution.
