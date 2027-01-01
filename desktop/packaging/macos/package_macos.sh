#!/bin/sh
# Assemble Nactopus Installer.app, sign nested code inside-out when an identity
# is provided, optionally notarize/staple, and package a DMG containing the app
# and an Applications shortcut. Unsigned local builds are clearly labeled.
set -eu

usage() {
    cat >&2 <<'EOF'
usage: package_macos.sh --binary <nactopus-installer> --helper <nactopus-helper> \
       --resources <staged-repo-resources> --out <dist-dir> \
       [--identity "Developer ID Application: ..."] [--notary-profile <keychain-profile>]
EOF
    exit 2
}
BINARY=
HELPER=
RESOURCES=
OUT=
IDENTITY=
NOTARY_PROFILE=
while [ "$#" -gt 0 ]; do
    case "$1" in
        --binary) BINARY=$2; shift 2 ;;
        --helper) HELPER=$2; shift 2 ;;
        --resources) RESOURCES=$2; shift 2 ;;
        --out) OUT=$2; shift 2 ;;
        --identity) IDENTITY=$2; shift 2 ;;
        --notary-profile) NOTARY_PROFILE=$2; shift 2 ;;
        *) usage ;;
    esac
done
[ -n "$BINARY" ] && [ -f "$BINARY" ] || { echo "missing --binary executable" >&2; exit 1; }
[ -n "$HELPER" ] && [ -f "$HELPER" ] || { echo "missing --helper executable" >&2; exit 1; }
[ -n "$RESOURCES" ] && [ -d "$RESOURCES" ] || { echo "missing --resources directory" >&2; exit 1; }
[ -n "$OUT" ] || usage

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "$HERE/../../.." && pwd)
VERSION=$(tr -d '\r\n' < "$REPO_ROOT/VERSION")
mkdir -p "$OUT"
OUT=$(CDPATH= cd -- "$OUT" && pwd)
STAGE="$OUT/.app-stage"
rm -rf "$STAGE"
mkdir -p "$STAGE"
APP="$STAGE/Nactopus Installer.app"
CONTENTS="$APP/Contents"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources/helper" "$CONTENTS/Resources/nactopus" "$CONTENTS/Resources/en.lproj"

cp "$BINARY" "$CONTENTS/MacOS/nactopus-installer"
chmod 755 "$CONTENTS/MacOS/nactopus-installer"
cp "$HELPER" "$CONTENTS/Resources/helper/nactopus-helper"
chmod 755 "$CONTENTS/Resources/helper/nactopus-helper"
cp -R "$RESOURCES/." "$CONTENTS/Resources/nactopus/"
cp "$HERE/Info.plist" "$CONTENTS/Info.plist"
printf 'APPL????' > "$CONTENTS/PkgInfo"

# App icon from the Nactopus-owned logo (no third-party icon assets).
ICONSET="$STAGE/AppIcon.iconset"
mkdir -p "$ICONSET"
LOGO="$REPO_ROOT/ui/assets/nactopus-logo.png"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$LOGO" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$LOGO" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$CONTENTS/Resources/AppIcon.icns"

# Never ship signing material, stock pages or local build caches in resources.
if find "$CONTENTS/Resources/nactopus" -type f -name '*.pyc' | grep -q .; then
    find "$CONTENTS/Resources/nactopus" -type f -name '*.pyc' -delete
fi
if find "$CONTENTS/Resources/nactopus" -type l | grep -q .; then
    echo "refusing symlink in app resources" >&2; exit 1
fi
if grep -RIl -- '-----BEGIN.*PRIVATE KEY-----' "$CONTENTS/Resources/nactopus" 2>/dev/null | grep -q .; then
    echo "refusing private key material in app resources" >&2; exit 1
fi

if [ -n "$IDENTITY" ]; then
    echo "Signing nested helper and app with: $IDENTITY"
    xattr -cr "$APP"
    codesign --force --options runtime --timestamp --entitlements "$HERE/entitlements.plist" \
        --sign "$IDENTITY" "$CONTENTS/Resources/helper/nactopus-helper"
    codesign --force --options runtime --timestamp --entitlements "$HERE/entitlements.plist" \
        --sign "$IDENTITY" "$APP"
    codesign --verify --strict --verbose=2 "$APP"
    if [ -n "$NOTARY_PROFILE" ]; then
        echo "Submitting app for notarization"
        ZIP="$STAGE/Nactopus-Installer-notarize.zip"
        ditto -c -k --keepParent "$APP" "$ZIP"
        xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$APP"
        xcrun stapler validate "$APP"
        spctl --assess --type execute --verbose=4 "$APP" || true
    fi
else
    echo "WARNING: building an unsigned macOS app (local/fixture build only; not distributable)" >&2
    codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
fi

DMG_ROOT="$STAGE/dmg"
mkdir -p "$DMG_ROOT"
cp -R "$APP" "$DMG_ROOT/Nactopus Installer.app"
ln -s /Applications "$DMG_ROOT/Applications"
DMG="$OUT/Nactopus-Installer-${VERSION}-macOS-arm64.dmg"
rm -f "$DMG"
hdiutil create -volname "Nactopus Installer" -srcfolder "$DMG_ROOT" -ov -format UDZO "$DMG" >/dev/null
if [ -n "$IDENTITY" ]; then
    codesign --force --sign "$IDENTITY" --timestamp "$DMG"
    codesign --verify --verbose=2 "$DMG"
    if [ -n "$NOTARY_PROFILE" ]; then
        echo "Submitting DMG for notarization"
        xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$DMG"
        xcrun stapler validate "$DMG"
        spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG" || true
    fi
fi
# Copy the app next to the DMG only for local inspection; the DMG is the
# distributable artifact and contains the app plus Applications shortcut.
rm -rf "$OUT/Nactopus Installer.app"
cp -R "$APP" "$OUT/Nactopus Installer.app"
rm -rf "$STAGE"
( cd "$OUT" && shasum -a 256 "Nactopus-Installer-${VERSION}-macOS-arm64.dmg" "Nactopus Installer.app/Contents/MacOS/nactopus-installer" > SHA256SUMS )
echo "macOS artifacts in $OUT"
ls -l "$DMG"
